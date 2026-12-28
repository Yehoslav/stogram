package main

import "core:testing"

@(test)
auth_password_input_is_masked :: proc(t: ^testing.T) {
	app: App
	defer delete(app.input_box.text)

	input_box_add_text(&app.input_box, "s3cret")

	app.auth.step = .EnterPassword
	masked := auth_input_display(&app, context.temp_allocator)
	testing.expect_value(t, masked, "******")

	app.auth.step = .EnterPhone
	plain := auth_input_display(&app, context.temp_allocator)
	testing.expect_value(t, plain, "s3cret")
}
