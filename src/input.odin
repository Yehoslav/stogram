package main

import "core:unicode"
import "core:unicode/utf8"

InputResult :: enum {
	None,
	Submitted,
	Cancelled,
}

process_input :: proc(app: ^App, key: rune, ch: rune) -> InputResult {
	if key == 10 || key == 13 || key == NCKEY_ENTER {return .Submitted}
	if key == 27 {return .Cancelled}
	if key == 127 || key == 8 || key == NCKEY_BACKSPACE || key == NCKEY_DEL {
		input_backspace(app)
		return .None
	}
	if unicode.is_graphic(ch) {
		input_add_rune(app, ch)
	}
	return .None
}

input_add_rune :: proc(app: ^App, ch: rune) {
	inject_at(&app.input, app.cursor_pos, ch)
	app.cursor_pos += 1
}

input_add_text :: proc(app: ^App, text: string) {
	for r in text {
		input_add_rune(app, r)
	}
}

input_backspace :: proc(app: ^App) {
	if app.cursor_pos == 0 {return}
	app.cursor_pos -= 1
	ordered_remove(&app.input, app.cursor_pos)
}

input_clear :: proc(app: ^App) {
	clear(&app.input)
	app.cursor_pos = 0
}

input_text :: proc(app: ^App) -> string {
	return utf8.runes_to_string(app.input[:])
}
