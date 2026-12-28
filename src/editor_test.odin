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
