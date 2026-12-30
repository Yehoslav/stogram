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
active_chat_stays_in_folder_until_inactive :: proc(t: ^testing.T) {
	app: App
	app.chats = make([dynamic]ChatInfo)
	app.hidden_chats = make([dynamic]ChatInfo)
	defer {
		for &c in app.chats do destroy_chat(&c)
		for &c in app.hidden_chats do destroy_chat(&c)
		delete(app.chats)
		delete(app.hidden_chats)
	}

	one := ChatInfo {
		id         = 1,
		title      = strings.clone("One"),
		order      = 100,
		positions  = make(map[i32]Chat_Position),
	}
	one.positions[42] = Chat_Position{order = 100}
	two := ChatInfo {
		id         = 2,
		title      = strings.clone("Two"),
		order      = 90,
		positions  = make(map[i32]Chat_Position),
		loaded     = true,
	}
	two.positions[42] = Chat_Position{order = 90}
	append(&app.chats, one, two)

	app.active_folder_id = 42
	app.active_idx = 0
	app.active_chat = 1
	app.chat_sel = 0

	// Chat 1 becomes read and TDLib removes its Unread-folder position. Since
	// it is active, it must stay visible in the folder.
	set_chat_list_position(&app, 1, 42, 0, false, false)
	testing.expect_value(t, len(app.chats), 2)
	testing.expect_value(t, app.active_chat, i64(1))
	testing.expect_value(t, app.active_idx, 0)
	testing.expect(t, app.chats[0].folder_retained, "active chat retained")
	testing.expect_value(t, app.chats[0].order, i64(100))
	testing.expect(t, !(42 in app.chats[0].positions), "TDLib position removed")

	// Once another chat becomes active, the retained chat is moved out.
	preview_chat(&app, 1)
	testing.expect_value(t, len(app.chats), 1)
	testing.expect_value(t, app.chats[0].id, i64(2))
	testing.expect_value(t, app.active_chat, i64(2))
	testing.expect_value(t, len(app.hidden_chats), 1)
	testing.expect_value(t, app.hidden_chats[0].id, i64(1))
	testing.expect(t, !app.hidden_chats[0].folder_retained, "retention cleared")
}

@(test)
unseen_chat_positions_cursor_at_last_seen_or_own :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	m120 := nm_mkmsg(120)
	m110 := nm_mkmsg(110)
	m105 := nm_mkmsg(105)
	m100 := nm_mkmsg(100)
	m100.outgoing = true
	// Newest -> oldest: 120 unseen, 110 unseen, 105 last seen, 100 own.
	viewport_replace(&ci, {m120, m110, m105, m100})
	ci.last_read_inbox_msg_id = 105
	ci.unread_count = 2

	testing.expect(t, chat_has_new_messages(&ci), "unread chat is marked new")
	testing.expect(t, position_cursor_at_last_seen(&ci), "repositions default cursor")
	testing.expect_value(t, ci.msg_cursor_id, i64(105))
	testing.expect(t, ci.recentre, "recentre requested")
	testing.expect(t, 120 in ci.new_msg_ids, "newest unseen marked new")
	testing.expect(t, 110 in ci.new_msg_ids, "older unseen marked new")
	testing.expect(t, !(105 in ci.new_msg_ids), "last seen not marked new")

	// An outgoing message newer than last_read_inbox also counts as "last own".
	ci2: ChatInfo
	window_ensure(&ci2.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci2)
	o120 := nm_mkmsg(120) // unseen incoming
	o110 := nm_mkmsg(110)
	o110.outgoing = true // newest own
	o100 := nm_mkmsg(100)
	viewport_replace(&ci2, {o120, o110, o100})
	ci2.last_read_inbox_msg_id = 100
	ci2.unread_count = 1
	testing.expect(t, position_cursor_at_last_seen(&ci2), "moves to own message")
	testing.expect_value(t, ci2.msg_cursor_id, i64(110))
	testing.expect(t, 120 in ci2.new_msg_ids, "newer unseen marked new")

	// An explicitly older cursor is respected and not moved.
	ci3: ChatInfo
	window_ensure(&ci3.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci3)
	viewport_replace(&ci3, {nm_mkmsg(120), nm_mkmsg(110), nm_mkmsg(100)})
	ci3.last_read_inbox_msg_id = 110
	ci3.unread_count = 1
	ci3.msg_cursor_id = 100
	testing.expect(t, !position_cursor_at_last_seen(&ci3), "user cursor preserved")
	testing.expect_value(t, ci3.msg_cursor_id, i64(100))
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
