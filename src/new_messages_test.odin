package main

import "core:strings"
import "core:testing"

@(private)
nm_mkmsg :: proc(id: i64) -> MessageInfo {
	return MessageInfo{id = id, content = strings.clone("")}
}

@(test)
new_messages_state_and_jump_target :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, {nm_mkmsg(300), nm_mkmsg(290), nm_mkmsg(280)})
	ci.msg_cursor_id = 290

	ci.new_msg_ids[310] = true
	viewport_prepend(&ci, {nm_mkmsg(310)})
	ci.new_msg_ids[320] = true
	viewport_prepend(&ci, {nm_mkmsg(320)})
	// Window (newest -> oldest): 320, 310, 300, 290, 280

	n_new, first_new_idx := new_message_state(&ci)
	testing.expect_value(t, n_new, 2)
	testing.expect_value(t, first_new_idx, 1) // 310, the oldest/topmost new

	// 300 is immediately above (older than) the first new message.
	testing.expect_value(t, new_message_jump_target_idx(&ci), 2)
}

@(test)
new_messages_jump_target_fallback_oldest :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, {nm_mkmsg(310)})
	ci.new_msg_ids[310] = true
	testing.expect_value(t, new_message_jump_target_idx(&ci), 0)
}

@(test)
new_messages_reconcile_with_cursor :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, {nm_mkmsg(320), nm_mkmsg(310), nm_mkmsg(300), nm_mkmsg(290)})
	ci.new_msg_ids[320] = true
	ci.new_msg_ids[310] = true

	// Cursor on an older read message: markers stay untouched.
	ci.msg_cursor_id = 290
	reconcile_new_messages(&ci)
	n_new, first_new_idx := new_message_state(&ci)
	testing.expect_value(t, n_new, 2)
	testing.expect_value(t, first_new_idx, 1)

	// Cursor lands on the oldest new message: it is marked read; 320 remains.
	ci.msg_cursor_id = 310
	reconcile_new_messages(&ci)
	n_new, first_new_idx = new_message_state(&ci)
	testing.expect_value(t, n_new, 1)
	testing.expect_value(t, first_new_idx, 0)

	// Cursor reaches newest: all remaining markers clear.
	ci.msg_cursor_id = 320
	reconcile_new_messages(&ci)
	testing.expect_value(t, len(ci.new_msg_ids), 0)
}

@(test)
new_messages_eviction_cleanup :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	msgs := make([dynamic]MessageInfo, 0, MAX_VIEWPORT_SIZE, context.temp_allocator)
	for i in 0 ..< MAX_VIEWPORT_SIZE {
		append(&msgs, nm_mkmsg(i64(MAX_VIEWPORT_SIZE - i)))
	}
	viewport_replace(&ci, msgs[:])

	ci.new_msg_ids[1] = true // oldest message, about to be evicted
	ci.new_msg_ids[300] = true
	viewport_prepend(&ci, {nm_mkmsg(301)})

	testing.expect(t, !(1 in ci.new_msg_ids), "evicted new-message id removed")
	testing.expect(t, 300 in ci.new_msg_ids, "loaded new-message id kept")
}
