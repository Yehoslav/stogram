package main

// viewport_prepend adds newer messages (higher IDs) to the beginning of the
// window. Duplicates are skipped. When the ring exceeds MAX_VIEWPORT_SIZE,
// the oldest messages are evicted automatically by the ring.
viewport_prepend :: proc(ci: ^ChatInfo, new_msgs: []MessageInfo) {
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	to_add := filter_new(&ci.messages, new_msgs)
	defer delete(to_add)
	for i := len(to_add) - 1; i >= 0; i -= 1 {
		if ev, ok := push_front(&ci.messages, to_add[i]); ok {
			delete_key(&ci.new_msg_ids, ev.id)
			destroy_message(&ev)
		}
	}
	restore_cursor(ci)
	restore_scroll(ci)
}

// viewport_append adds older messages (lower IDs) to the end of the window.
// Duplicates are skipped. When the ring exceeds MAX_VIEWPORT_SIZE, the
// newest messages are evicted automatically by the ring.
viewport_append :: proc(ci: ^ChatInfo, new_msgs: []MessageInfo) {
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	to_add := filter_new(&ci.messages, new_msgs)
	defer delete(to_add)
	for msg in to_add {
		if ev, ok := push_back(&ci.messages, msg); ok {
			delete_key(&ci.new_msg_ids, ev.id)
			destroy_message(&ev)
		}
	}
	restore_cursor(ci)
	restore_scroll(ci)
}

// viewport_replace replaces the entire window with new messages.
// Used for jumps (AroundReply) and initial load.
viewport_replace :: proc(ci: ^ChatInfo, new_msgs: []MessageInfo) {
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	for i in 0 ..< count(&ci.messages) {
		destroy_message(get(&ci.messages, i))
	}
	window_clear(&ci.messages)
	clear(&ci.new_msg_ids)
	for msg in new_msgs {
		push_back(&ci.messages, msg)
	}
	restore_cursor(ci)
	restore_scroll(ci)
}

restore_cursor :: proc(ci: ^ChatInfo) {
	if count(&ci.messages) == 0 {
		ci.msg_cursor_id = 0
		return
	}
	if ci.msg_cursor_id == 0 {
		ci.msg_cursor_id = front(&ci.messages).id
		return
	}
	for i in 0 ..< count(&ci.messages) {
		if get(&ci.messages, i).id == ci.msg_cursor_id {return}
	}
	// Cursor was evicted — snap to nearest (newest)
	ci.msg_cursor_id = front(&ci.messages).id
}

// filter_new returns messages from `msgs` that don't already exist in the
// window. The caller owns the returned dynamic array.
filter_new :: proc(
	existing: ^Msg_Window(MessageInfo),
	msgs: []MessageInfo,
) -> [dynamic]MessageInfo {
	result := make([dynamic]MessageInfo, 0, len(msgs))
	for msg in msgs {
		if !has_msg(existing, msg.id) {
			append(&result, msg)
		}
	}
	return result
}

has_msg :: proc(w: ^Msg_Window(MessageInfo), id: i64) -> bool {
	for i in 0 ..< count(w) {
		if get(w, i).id == id {return true}
	}
	return false
}

restore_scroll :: proc(ci: ^ChatInfo) {
	if count(&ci.messages) == 0 {
		ci.msg_scroll = 0
		return
	}
	if ci.msg_scroll < 0 {
		ci.msg_scroll = 0
	}
}
