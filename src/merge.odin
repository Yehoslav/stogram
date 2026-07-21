package main

import "core:log"
import "core:slice"

// viewport_prepend adds newer messages (higher IDs) to the beginning of the
// viewport. Duplicates are skipped. If the viewport exceeds MAX_VIEWPORT_SIZE,
// the oldest messages (at the end) are evicted.
viewport_prepend :: proc(ci: ^ChatInfo, new_msgs: []MessageInfo) {
	to_add := filter_new(ci.messages[:], new_msgs)
	defer delete(to_add)
	if len(to_add) == 0 { return }

	total := len(to_add) + len(ci.messages)
	if total <= MAX_VIEWPORT_SIZE {
		// Insert in reverse order so descending ID order is preserved
		for i := len(to_add) - 1; i >= 0; i -= 1 {
			inject_at(&ci.messages, 0, to_add[i])
		}
	} else {
		keep_from_start := len(ci.messages) - (total - MAX_VIEWPORT_SIZE)
		for i in keep_from_start ..< len(ci.messages) {
			destroy_message(&ci.messages[i])
		}
		new_vp := make([dynamic]MessageInfo, 0, MAX_VIEWPORT_SIZE)
		for msg in to_add { append(&new_vp, msg) }
		for i in 0 ..< keep_from_start { append(&new_vp, ci.messages[i]) }
		delete(ci.messages)
		ci.messages = new_vp
	}
	restore_cursor(ci)
	restore_scroll(ci)
}

// viewport_append adds older messages (lower IDs) to the end of the viewport.
// Duplicates are skipped. If the viewport exceeds MAX_VIEWPORT_SIZE, the
// newest messages (at the beginning) are evicted.
viewport_append :: proc(ci: ^ChatInfo, new_msgs: []MessageInfo) {
	to_add := filter_new(ci.messages[:], new_msgs)
	defer delete(to_add)
	if len(to_add) == 0 { return }

	total := len(to_add) + len(ci.messages)
	if total <= MAX_VIEWPORT_SIZE {
		for msg in to_add { append(&ci.messages, msg) }
	} else {
		evict_count := total - MAX_VIEWPORT_SIZE
		for i in 0 ..< evict_count {
			destroy_message(&ci.messages[i])
		}
		new_vp := make([dynamic]MessageInfo, 0, MAX_VIEWPORT_SIZE)
		for i in evict_count ..< len(ci.messages) { append(&new_vp, ci.messages[i]) }
		for msg in to_add { append(&new_vp, msg) }
		delete(ci.messages)
		ci.messages = new_vp
	}
	restore_cursor(ci)
	restore_scroll(ci)
}

// viewport_replace replaces the entire viewport with new messages.
// Used for jumps (AroundReply, ReplyPrefetch) and initial load.
viewport_replace :: proc(ci: ^ChatInfo, new_msgs: []MessageInfo) {
	for &m in ci.messages { destroy_message(&m) }
	delete(ci.messages)
	ci.messages = make([dynamic]MessageInfo, 0, len(new_msgs))
	for msg in new_msgs { append(&ci.messages, msg) }
	restore_cursor(ci)
	restore_scroll(ci)
}

restore_cursor :: proc(ci: ^ChatInfo) {
	if len(ci.messages) == 0 {
		ci.msg_cursor_id = 0
		return
	}
	if ci.msg_cursor_id == 0 {
		ci.msg_cursor_id = ci.messages[0].id
		return
	}
	for msg in ci.messages {
		if msg.id == ci.msg_cursor_id { return }
	}
	// Cursor was evicted — snap to nearest (newest)
	ci.msg_cursor_id = ci.messages[0].id
}

// filter_new returns messages from `msgs` that don't already exist in `existing`.
// The caller owns the returned dynamic array.
filter_new :: proc(existing: []MessageInfo, msgs: []MessageInfo) -> [dynamic]MessageInfo {
	result := make([dynamic]MessageInfo, 0, len(msgs))
	for msg in msgs {
		dup := false
		for e in existing {
			if e.id == msg.id { dup = true; break }
		}
		if !dup { append(&result, msg) }
	}
	return result
}

has_msg :: proc(msgs: []MessageInfo, id: i64) -> bool {
	for m in msgs {
		if m.id == id { return true }
	}
	return false
}

restore_scroll :: proc(ci: ^ChatInfo) {
	if len(ci.messages) == 0 {
		ci.msg_scroll = 0
		return
	}
	if ci.msg_scroll < 0 {
		ci.msg_scroll = 0
	}
}
