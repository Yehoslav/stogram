package main

import "core:strings"
import "core:testing"

@(test)
editor_result_restores_edit_and_reply_context :: proc(t: ^testing.T) {
	app: App
	defer {
		input_box_clear_reply_target(&app.input_box)
		delete(app.input_box.text)
	}

	reply := ReplyTarget {
		msg_id  = 77,
		sender  = strings.clone("Alice"),
		snippet = strings.clone("hi"),
	}
	apply_editor_result(&app, "edited text", 55, reply, true)

	testing.expect(t, app.input_box.is_typing, "input becomes active")
	testing.expect_value(t, app.input_box.editing_msg_id, i64(55))
	testing.expect_value(t, app.input_box.reply_target.msg_id, i64(77))
	testing.expect_value(t, app.input_box.reply_target.sender, "Alice")
	testing.expect_value(t, app.input_box.reply_target.snippet, "hi")
	testing.expect(t, app.input_box.reply_target_owned, "clone ownership tracked")

	text := input_box_text(&app.input_box)
	defer delete(text)
	testing.expect_value(t, text, "edited text")

	input_box_clear_reply_target(&app.input_box)
	testing.expect(t, !app.input_box.reply_target_owned, "ownership cleared")
	testing.expect_value(t, len(app.input_box.reply_target.sender), 0)
}

@(test)
editor_unchanged_restores_draft_and_context :: proc(t: ^testing.T) {
	app: App
	defer {
		input_box_clear_reply_target(&app.input_box)
		delete(app.input_box.text)
		cleanup_editor(&app)
	}

	app.active_chat = 100
	app.editor.initial_text = strings.clone("draft message  \n")
	app.editor.chat_id = 100
	app.editor.editing_msg_id = 55
	app.editor.reply_target = {
		msg_id  = 77,
		sender  = strings.clone("Alice"),
		snippet = strings.clone("hi"),
	}

	// Editor closed without modifying the temp file.
	deliver_editor_result(&app, app.editor.initial_text, "Chat", true, true)

	testing.expect(t, app.input_box.is_typing, "input box restored active")
	testing.expect_value(t, app.input_box.chat_id, i64(100))
	testing.expect_value(t, app.input_box.editing_msg_id, i64(55))
	testing.expect_value(t, app.input_box.reply_target.msg_id, i64(77))
	testing.expect_value(t, app.input_box.reply_target.sender, "Alice")
	text := input_box_text(&app.input_box)
	defer delete(text)
	testing.expect_value(t, text, "draft message  \n")
}

@(test)
editor_unchanged_in_other_chat_keeps_draft_for_return_modal :: proc(t: ^testing.T) {
	app: App
	defer {
		delete(app.modal.editor_text)
		delete(app.modal.editor_reply.sender)
		delete(app.modal.editor_reply.snippet)
		cleanup_editor(&app)
	}

	app.active_chat = 200
	app.editor.initial_text = strings.clone("draft")
	app.editor.chat_id = 100
	app.editor.editing_msg_id = 55
	deliver_editor_result(&app, "draft", "Chat", true, false)

	testing.expect(t, app.modal.active, "return modal opened")
	testing.expect_value(t, app.modal.type, ModalType.EditorReturn)
	testing.expect_value(t, app.modal.chat_id, i64(100))
	testing.expect_value(t, app.modal.editor_text, "draft")
	testing.expect_value(t, app.modal.editor_editing_msg_id, i64(55))
}

@(test)
editor_file_appends_stripable_reply_quote :: proc(t: ^testing.T) {
	reply := ReplyTarget {
		msg_id    = 77,
		sender    = strings.clone("Alice", context.temp_allocator),
		snippet   = strings.clone("first line", context.temp_allocator),
		full_text = strings.clone("first line\nsecond line\nthird line", context.temp_allocator),
	}
	file := editor_compose_file("my draft", reply)
	testing.expect_value(
		t,
		file,
		"my draft\n\n#> Reply to Alice:\n#> first line\n#> second line\n#> third line\n",
	)
	stripped := editor_strip_quotes(file)
	testing.expect_value(t, strings.trim_space(stripped), "my draft")

	// An empty draft still restores as unchanged after quote stripping.
	empty_file := editor_compose_file("", reply)
	stripped_empty := editor_strip_quotes(empty_file)
	testing.expect_value(t, strings.trim_space(stripped_empty), "")
}

@(test)
editor_no_reply_file_is_plain_draft :: proc(t: ^testing.T) {
	reply := ReplyTarget{}
	file := editor_compose_file("plain draft", reply)
	testing.expect_value(t, file, "plain draft")
	testing.expect_value(t, editor_strip_quotes(file), "plain draft")
}

@(test)
reply_target_keeps_first_line_snippet_and_full_text :: proc(t: ^testing.T) {
	app: App
	defer {
		for &c in app.chats do destroy_chat(&c)
		delete(app.chats)
		delete(app.users)
	}

	app.chats = make([dynamic]ChatInfo)
	app.users = make(map[i64]UserInfo)
	app.users[1] = UserInfo{display_name = "Alice"}
	ci: ChatInfo
	ci.id = 1
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	push_back(
		&ci.messages,
		MessageInfo {
			id            = 5,
			content       = strings.clone("first line\nsecond line"),
			sender_id     = 1,
			sender_is_user = true,
		},
	)
	append(&app.chats, ci)
	app.active_idx = 0
	app.active_chat = 1

	testing.expect(t, reply_target_setup(&app), "reply target setup")
	testing.expect_value(t, app.chats[0].messages.count, 1)
	app.active_idx = 0
	// setup uses get_cursor_idx -> message id 0 picks newest (our only msg)
	testing.expect_value(t, app.input_box.reply_target.msg_id, i64(5))
	testing.expect_value(t, app.input_box.reply_target.snippet, "first line")
	testing.expect_value(t, app.input_box.reply_target.full_text, "first line\nsecond line")
}
