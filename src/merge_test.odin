package main

import "core:strings"
import "core:testing"

mkmsg :: proc(id: i64) -> MessageInfo {
	return MessageInfo{id = id, content = strings.clone("")}
}

@(test)
viewport_replace_basic :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, {mkmsg(100), mkmsg(90), mkmsg(80)})
	testing.expect_value(t, count(&ci.messages), 3)
	testing.expect_value(t, front(&ci.messages).id, i64(100))
	testing.expect_value(t, get(&ci.messages, 1).id, i64(90))
	testing.expect_value(t, get(&ci.messages, 2).id, i64(80))
	testing.expect_value(t, ci.msg_cursor_id, i64(100))
}

@(test)
viewport_replace_destroys_old :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, {mkmsg(110), mkmsg(105), mkmsg(100)})
	old_len := count(&ci.messages)

	viewport_replace(&ci, {mkmsg(50)})
	testing.expect_value(t, count(&ci.messages), 1)
	testing.expect_value(t, front(&ci.messages).id, i64(50))
	testing.expect(t, old_len > 1, "old viewport had messages")
}

@(test)
viewport_append_basic :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, {mkmsg(100), mkmsg(90), mkmsg(80)})
	viewport_append(&ci, {mkmsg(70), mkmsg(60), mkmsg(50)})
	testing.expect_value(t, count(&ci.messages), 6)
	testing.expect_value(t, front(&ci.messages).id, i64(100))
	testing.expect_value(t, get(&ci.messages, 5).id, i64(50))
}

@(test)
viewport_append_dedup :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, {mkmsg(100), mkmsg(90), mkmsg(80)})
	viewport_append(&ci, {mkmsg(90), mkmsg(80), mkmsg(70)})
	testing.expect_value(t, count(&ci.messages), 4)
	testing.expect_value(t, get(&ci.messages, 3).id, i64(70))
}

@(test)
viewport_prepend_basic :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, {mkmsg(100), mkmsg(90), mkmsg(80)})
	viewport_prepend(&ci, {mkmsg(120), mkmsg(110)})
	testing.expect_value(t, count(&ci.messages), 5)
	testing.expect_value(t, front(&ci.messages).id, i64(120))
	testing.expect_value(t, get(&ci.messages, 1).id, i64(110))
	testing.expect_value(t, get(&ci.messages, 2).id, i64(100))
	testing.expect_value(t, get(&ci.messages, 4).id, i64(80))
}

@(test)
viewport_prepend_dedup :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, {mkmsg(100), mkmsg(90), mkmsg(80)})
	viewport_prepend(&ci, {mkmsg(110), mkmsg(100)})
	testing.expect_value(t, count(&ci.messages), 4)
	testing.expect_value(t, front(&ci.messages).id, i64(110))
	testing.expect_value(t, get(&ci.messages, 1).id, i64(100))
}

@(test)
viewport_append_evicts_top :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, {mkmsg(104), mkmsg(103), mkmsg(102), mkmsg(101), mkmsg(100)})
	viewport_append(&ci, {mkmsg(90), mkmsg(80), mkmsg(70)})

	testing.expect_value(t, count(&ci.messages), 8)
	testing.expect_value(t, front(&ci.messages).id, i64(104))
	testing.expect_value(t, get(&ci.messages, 7).id, i64(70))
}

@(test)
viewport_prepend_evicts_bottom :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, {mkmsg(104), mkmsg(103), mkmsg(102), mkmsg(101), mkmsg(100)})
	viewport_prepend(&ci, {mkmsg(120), mkmsg(110), mkmsg(105)})

	testing.expect_value(t, count(&ci.messages), 8)
	testing.expect_value(t, front(&ci.messages).id, i64(120))
	testing.expect_value(t, get(&ci.messages, 7).id, i64(100))
}

@(test)
viewport_restore_cursor_after_eviction :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, {mkmsg(100), mkmsg(90), mkmsg(80)})
	ci.msg_cursor_id = 80

	viewport_prepend(&ci, {mkmsg(120), mkmsg(110)})
	testing.expect_value(t, ci.msg_cursor_id, i64(80))

	viewport_replace(&ci, {mkmsg(200), mkmsg(190)})
	testing.expect_value(t, ci.msg_cursor_id, i64(200))
}

@(test)
filter_new_removes_duplicates :: proc(t: ^testing.T) {
	existing: Msg_Window(MessageInfo)
	window_init(&existing, 8)
	defer window_free(&existing)
	ids := []i64{100, 90, 80}
	for id in ids {
		push_back(&existing, mkmsg(id))
	}
	new_msgs := []MessageInfo{mkmsg(90), mkmsg(85), mkmsg(80), mkmsg(70)}
	result := filter_new(&existing, new_msgs)
	defer delete(result)

	testing.expect_value(t, len(result), 2)
	testing.expect_value(t, result[0].id, i64(85))
	testing.expect_value(t, result[1].id, i64(70))
}

@(test)
filter_new_empty_input :: proc(t: ^testing.T) {
	existing: Msg_Window(MessageInfo)
	window_init(&existing, 4)
	defer window_free(&existing)
	push_back(&existing, mkmsg(100))
	result := filter_new(&existing, nil)
	defer delete(result)
	testing.expect_value(t, len(result), 0)
}

@(test)
filter_new_all_new :: proc(t: ^testing.T) {
	existing: Msg_Window(MessageInfo)
	window_init(&existing, 4)
	defer window_free(&existing)
	push_back(&existing, mkmsg(100))
	new_msgs := []MessageInfo{mkmsg(200), mkmsg(150)}
	result := filter_new(&existing, new_msgs)
	defer delete(result)
	testing.expect_value(t, len(result), 2)
}

@(test)
viewport_replace_empty :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_replace(&ci, nil)
	testing.expect_value(t, count(&ci.messages), 0)
	testing.expect_value(t, ci.msg_cursor_id, i64(0))
}

@(test)
viewport_append_empty :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_append(&ci, {mkmsg(100), mkmsg(90)})
	testing.expect_value(t, count(&ci.messages), 2)
	testing.expect_value(t, front(&ci.messages).id, i64(100))
	testing.expect_value(t, ci.msg_cursor_id, i64(100))
}

@(test)
viewport_prepend_empty :: proc(t: ^testing.T) {
	ci: ChatInfo
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	defer destroy_chat(&ci)

	viewport_prepend(&ci, {mkmsg(100), mkmsg(90)})
	testing.expect_value(t, count(&ci.messages), 2)
	testing.expect_value(t, front(&ci.messages).id, i64(100))
	testing.expect_value(t, ci.msg_cursor_id, i64(100))
}
