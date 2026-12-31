package main

import "core:fmt"

import tui "tui_layout"

// chat_has_new_messages reports whether a chat has unseen incoming messages
// (used for the chat-list '+' indicator and initial cursor placement).
chat_has_new_messages :: proc(ci: ^ChatInfo) -> bool {
	if ci.unread_count > 0 || len(ci.new_msg_ids) > 0 {
		return true
	}
	if ci.last_read_inbox_msg_id > 0 {
		for i in 0 ..< count(&ci.messages) {
			m := get(&ci.messages, i)
			if !m.outgoing && m.id > ci.last_read_inbox_msg_id {
				return true
			}
		}
	}
	return false
}

chat_has_unread_mentions :: proc(ci: ^ChatInfo) -> bool {
	return ci.unread_mention_count > 0
}

// chat_list_marker returns the chat-list activity marker: '@' for unread
// mentions/replies to the current user, '+' for other unread messages.
chat_list_marker :: proc(ci: ^ChatInfo) -> string {
	if chat_has_unread_mentions(ci) do return "@"
	if chat_has_new_messages(ci) do return "+"
	return " "
}

// last_seen_or_own_message_idx finds the newest loaded message that the user
// has already seen (incoming at/before last_read_inbox) or authored themselves.
last_seen_or_own_message_idx :: proc(ci: ^ChatInfo) -> int {
	for i in 0 ..< count(&ci.messages) {
		m := get(&ci.messages, i)
		if m.outgoing {
			return i
		}
		if ci.last_read_inbox_msg_id > 0 && m.id <= ci.last_read_inbox_msg_id {
			return i
		}
	}
	return -1
}

// position_cursor_at_last_seen moves a default (newest-positioned) cursor to
// the last seen/own message when the chat has unseen messages, and marks the
// newer incoming messages as new. Returns false if no reposition was needed.
position_cursor_at_last_seen :: proc(ci: ^ChatInfo) -> bool {
	if count(&ci.messages) == 0 || !chat_has_new_messages(ci) {
		return false
	}
	// Only reposition when the cursor is still in its default newest position;
	// respect any remembered/explicit position the user navigated to.
	if get_cursor_idx(ci) != 0 {
		return false
	}
	idx := last_seen_or_own_message_idx(ci)
	if idx <= 0 {
		return false
	}
	ci.msg_cursor_id = get(&ci.messages, idx).id
	ci.recentre = true
	for i in 0 ..< idx {
		m := get(&ci.messages, i)
		if !m.outgoing &&
		   (ci.last_read_inbox_msg_id == 0 || m.id > ci.last_read_inbox_msg_id) {
			ci.new_msg_ids[m.id] = true
		}
	}
	return true
}

// new_message_state scans the loaded window (index 0 = newest) and returns the
// number of messages marked as live-new plus the index of the oldest
// (visually topmost) new message, or -1 when none are loaded.
new_message_state :: proc(ci: ^ChatInfo) -> (n_new: int, first_new_idx: int) {
	first_new_idx = -1
	n := count(&ci.messages)
	if n == 0 || len(ci.new_msg_ids) == 0 {
		return 0, -1
	}
	for i in 0 ..< n {
		if get(&ci.messages, i).id in ci.new_msg_ids {
			n_new += 1
			first_new_idx = i
		}
	}
	return
}

// new_message_jump_target_idx returns the index of the message immediately
// above (older than) the first new message. When the first new message is the
// oldest loaded one there is no message above it, so select the new message
// itself. Returns -1 when there are no new messages.
new_message_jump_target_idx :: proc(ci: ^ChatInfo) -> int {
	n := count(&ci.messages)
	_, first_new_idx := new_message_state(ci)
	if first_new_idx < 0 {
		return -1
	}
	if first_new_idx + 1 < n {
		return first_new_idx + 1
	}
	return first_new_idx
}

// reconcile_new_messages drops stale IDs and marks a new message as read when
// the cursor lands on it. Reaching the newest message clears all markers.
reconcile_new_messages :: proc(ci: ^ChatInfo) {
	if len(ci.new_msg_ids) == 0 {return}
	n := count(&ci.messages)
	if n == 0 {
		clear(&ci.new_msg_ids)
		return
	}
	cursor_idx := get_cursor_idx(ci)
	if cursor_idx == 0 {
		// The cursor is on the newest message; everything newer has been seen.
		clear(&ci.new_msg_ids)
		return
	}
	cursor_id := get(&ci.messages, cursor_idx).id
	if cursor_id in ci.new_msg_ids {
		delete_key(&ci.new_msg_ids, cursor_id)
	}
	if _, first_new_idx := new_message_state(ci); first_new_idx < 0 {
		// All remaining IDs were evicted/deleted; drop stale map entries.
		clear(&ci.new_msg_ids)
	}
}

// msg_content_has_hidden_newer reports whether there are messages below the
// current viewport: either the measured timeline extends past the bottom edge
// of the viewport, or newer messages have not been loaded yet.
msg_content_has_hidden_newer :: proc(app: ^App, ci: ^ChatInfo) -> bool {
	if app.msg_content_id == 0 || count(&ci.messages) == 0 {
		return false
	}
	if ci.view_height <= 0 || ci.view.total_height <= 0 {
		return false
	}
	// While a .Newer probe is in flight we don't yet know if newer messages
	// exist, so don't claim they're available until it resolves.
	missing_newer := !ci.bot_loaded && !history_request_pending(app, ci.id, .Newer)
	hidden_below := ci.view.total_height > ci.msg_scroll + ci.view_height
	return hidden_below || missing_newer
}
