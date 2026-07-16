package main

import "core:log"
import "core:slice"

has_contiguous_subarray :: proc(sup, sub: []MessageInfo) -> bool {
    if len(sub) == 0 {
        return true
    }
    if len(sub) > len(sup) {
        return false
    }

    // Try every starting position where sub could fit
    for start := 0; start <= len(sup) - len(sub); start += 1 {
        matched := true
        for j := 0; j < len(sub); j += 1 {
            if sup[start + j].id != sub[j].id {
                matched = false
                break
            }
        }
        if matched {
            return true
        }
    }
    return false
}

// merge_messages is the core message insertion and boundary logic.
// It takes already-parsed MessageInfo values (no JSON, no TDLib, no App).
// The caller must clone content strings if ownership is needed.
//
// It assumes certain things about the telegram ids to work. First that the
// ids are not incremented by 1, which allows the creation of synthetic placeholder ids
// (otherwise the placeholders could be overwritten by new messages).
//
// It also assumes that the response of the tdlib includes messages that are already
// in the list of messages. Only in this way we could really detect gaps!
merge_messages :: proc(
	ci: ^ChatInfo,
	new_messages: []MessageInfo,
	mode: HistoryMode,
	boundary_id: i64, // The id of the placeholder that caused the load
	target_id: i64, // TODO: the id of the message to focus after load
) {

	// INFO: check if the new_messages are already fully contained in the old ones
	if has_contiguous_subarray(ci.messages[:], new_messages[:]) do return

	cursor_id := ci.msg_cursor_id
	for msg in ci.messages {
		if msg.id == cursor_id {
			if ph, ph_ok := msg.placeholder.?; ph_ok {
				cursor_id = ph.older_id
			}
			break
		}
	}

	original_ci := new_clone(ci^)

	// Insert all new messages first, then remove only the placeholders
	// that sit within the span of newly inserted messages.
	new_idxs := make([dynamic]int)
	existed_idxs := make([dynamic]bool)
	defer delete(new_idxs)
	for msg in new_messages {
		inserted, existed := sort_insert(ci, msg)
		if inserted >= 0 {
			append(&new_idxs, inserted)
			append(&existed_idxs, existed)

		}
	}

	// slice.sort_by_key(ci.messages[:], proc(msg: MessageInfo) -> i64 { return msg.id })

	if len(new_messages) == 0 {
		// INFO: No messages were returned, we should behave differently depending
		//   on what caused the request

		switch mode {
		case .Newer:
			// TODO: remove the triggering placeholder
		case .Older:
			last_msg := slice.last(ci.messages[:])
			if ph, ph_ok := last_msg.placeholder.?; ph_ok {
				if last_msg.id == boundary_id {
					// INFO: The .Older history fetch was caused by last message in the messages.
					//   We reached the end of the history.
					unordered_remove(&ci.messages, len(ci.messages)-1)
					// INFO: There are no more placeholders, i.e no more gaps, thus it's safe to assume
					//   we loaded all the messages
					ci.loaded_all = ph_count(ci) == 0
				}
			}
		case .Initial:
			ci.loaded_all = true
		case .AroundReply, .ReplyPrefetch:
			log.error("It doesn't make sense to get 0 messages arround a reply!")
			log.assert(false)
		}

	} else {

		crossed_upper: bool
		crossed_lower: bool
		min_idx := new_idxs[0]
		max_idx := new_idxs[len(new_idxs)-1]
		min_existed := existed_idxs[0]
		max_existed := existed_idxs[len(existed_idxs)-1]
		// Expand removal range by 1 on each side to catch boundaries
		// that sit right at the edges of the insertion span and need
		// to be replaced by the mode-specific logic below.
		// Remove placeholders within or adjacent to the insertion span.
		lo := max(0, min_idx)
		lo_msg_id := ci.messages[lo].id
		hi := min(max_idx, len(ci.messages)-1)
		hi_msg_id := ci.messages[hi].id
		for i := len(ci.messages) - 1; i >= 0; i -= 1 {
			if ph, ok := ci.messages[i].placeholder.?; ok {
				if ph.older_id <= lo_msg_id && hi_msg_id <= ph.older_id {
					if ph.position == .End do crossed_upper = true
					else do crossed_lower = true
					ordered_remove(&ci.messages, i)

					max_idx -= 1
				}
			}
		}

		if !crossed_lower && max_existed {
			capture_merge_assert(ci, original_ci, new_messages, mode, boundary_id, target_id,
				crossed_lower, crossed_upper, min_idx, max_idx,
				lo_msg_id, hi_msg_id, min_existed, max_existed, "lower")
			log.assert(false, "If a lower bound isn't crossed but the top bound of new messages has encountered an existing message than a placeholder wasn't properly set or it was deleted")
		}
		if !crossed_upper && min_existed {
			capture_merge_assert(ci, original_ci, new_messages, mode, boundary_id, target_id,
				crossed_lower, crossed_upper, min_idx, max_idx,
				lo_msg_id, hi_msg_id, min_existed, max_existed, "upper")
			log.assert(false, "If a upper bound isn't crossed but the bottom bound of new messages has encountered an existing message than a placeholder wasn't properly set or it was deleted")
		}

		switch mode {
		case .Initial:
			append_end_placeholder(ci)

		case .Older:
			if !crossed_lower /* || max_idx == len(ci.messages) - 1 */ {
				inject_end_after(ci, max_idx)
			} else {
				// TODO: Check if it was a history load
			}

		case .Newer:
			if !crossed_upper {
				insert_start_placeholder(ci, min_idx)
			}

		case .AroundReply, .ReplyPrefetch:
			if !crossed_upper {
				insert_start_placeholder(ci, min_idx)
				max_idx += 1
			}

			if !crossed_lower {
				if max_idx < len(ci.messages) - 1 {
					inject_end_after(ci, max_idx)
				} else if !ci.loaded_all {
					append_end_placeholder(ci)
				}
			}
		}
	}

	// Cleanup: if loaded_all, remove any lingering placeholders
	if ci.loaded_all {
		for i := len(ci.messages) - 1; i >= 0; i -= 1 {
			if ph, ok := ci.messages[i].placeholder.?; ok {
				ordered_remove(&ci.messages, i)
			}
		}
	}

	cursor_restored := false
	if cursor_id != 0 {
		for msg in ci.messages {
			if msg.id == cursor_id {
				ci.msg_cursor_id = cursor_id
				cursor_restored = true
				break
			}
		}
	}
	if mode == .AroundReply && target_id != 0 {
		for msg in ci.messages {
			if msg.id == target_id {
				ci.msg_cursor_id = target_id
				cursor_restored = true
				break
			}
		}
	}
	if !cursor_restored && len(ci.messages) > 0 {
		ci.msg_cursor_id = ci.messages[0].id
	}

	ci.loaded = true
}

// An empty request at an intermediate .End proves that the adjacent .Start
// is the other side of the same gap, not an independent history boundary.
close_empty_older_gap :: proc(ci: ^ChatInfo, boundary_id: i64) -> bool {
	for i := 0; i < len(ci.messages); i += 1 {
		ph, ok := ci.messages[i].placeholder.?
		if !ok || ph.position != .End || ph.older_id != boundary_id {continue}
		if i + 1 < len(ci.messages) {
			if next, next_ok := ci.messages[i + 1].placeholder.?; next_ok && next.position == .Start {
				ordered_remove(&ci.messages, i + 1)
			}
		}
		return true
	}
	return false
}

// sort_insert inserts msg into ci.messages in descending ID order.
// Returns the index where it was inserted, or the existing index if duplicate.
sort_insert :: proc(ci: ^ChatInfo, msg: MessageInfo) -> (idx: int, existed: bool) {
	if msg.id == 1286147670016 {
		log.info("For debug breakpoint only!")
	}
	last_greater := -1
	for m, i in ci.messages {
		// if ci.messages[i].placeholder != nil {continue}
		if msg.id == 1286147670016 && m.id == 1286147670016 {
			log.info("For debug breakpoint only!")
		}
		if msg.id == m.id {return i, true}
		if msg.id >  m.id {
			break
		}
		last_greater = i
	}

	// Insert immediately after the newest real message older than `msg`.
	// This keeps a newly loaded range together, instead of placing its
	// messages on the far side of an existing gap marker.
	insertion_idx := min(last_greater + 1, len(ci.messages))
	inject_at(&ci.messages, insertion_idx, msg)
	return insertion_idx, false
}

append_end_placeholder :: proc(ci: ^ChatInfo) {
	if len(ci.messages) == 0 do return
	// Don't add if the last item is already an .End placeholder
	if ph, ok := ci.messages[len(ci.messages)-1].placeholder.?; ok && ph.position == .End {return}
	oldest_id: i64 = 0
	for i := len(ci.messages) - 1; i >= 0; i -= 1 {
		if ci.messages[i].placeholder == nil {
			oldest_id = ci.messages[i].id
			break
		}
	}
	if oldest_id == 0 do return
	append(&ci.messages, MessageInfo{
		id = oldest_id - 1,
		placeholder = Placeholder{older_id = oldest_id, position = .End},
	})
}

insert_start_placeholder :: proc(ci: ^ChatInfo, idx: int) {
	if len(ci.messages) == 0 do return
	at := clamp(idx, 0, len(ci.messages))
	anchor: i64 = 0
	if at < len(ci.messages) {anchor = ci.messages[at].id}
	// Don't add if a .Start with the same anchor already exists at this position
	for msg in ci.messages {
		if ph, ok := msg.placeholder.?; ok && ph.position == .Start && ph.older_id == anchor {return}
	}
	inject_at(&ci.messages, at, MessageInfo{
		id = anchor + 1,
		placeholder = Placeholder{older_id = anchor, position = .Start},
	})
}

insert_start_before_anchor :: proc(ci: ^ChatInfo, anchor: i64) {
	// Don't add if a .Start with this anchor already exists
	for msg in ci.messages {
		if ph, ok := msg.placeholder.?; ok && ph.position == .Start && ph.older_id == anchor {return}
	}
	for msg, i in ci.messages {
		if msg.id == anchor {
			insert_start_placeholder(ci, i)
			return
		}
	}
}

// inject_end_after inserts an .End placeholder after the message at index idx.
// Returns true if inserted, false if a matching .End already exists.
inject_end_after :: proc(ci: ^ChatInfo, idx: int) -> bool {
	if idx < 0 || idx >= len(ci.messages) do return false
	anchor := ci.messages[idx].id
	// Don't add if an .End with this anchor already exists adjacent
	if idx + 1 < len(ci.messages) {
		if ph, ok := ci.messages[idx + 1].placeholder.?; ok && ph.position == .End && ph.older_id == anchor {return false}
	}
	inject_at(&ci.messages, idx + 1, MessageInfo{
		id = anchor - 1,
		placeholder = Placeholder{older_id = anchor, position = .End},
	})
	return true
}
