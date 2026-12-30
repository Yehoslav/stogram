package main

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

import tui "tui_layout"

ModalType :: enum {
	Delete,
	Download,
	SaveAs,
	EditorReturn,
}

Modal :: struct {
	active:                bool,
	type:                  ModalType,
	chat_id:               i64,
	msg_id:                i64,
	msg_ids:               [dynamic]i64,
	revoke:                bool,
	name_buffer:           [dynamic]rune,
	name_cursor:           int,
	editor_text:           string, // owned pending result from external editor
	editor_editing_msg_id: i64,
	editor_reply:          ReplyTarget, // owned sender/snippet clones
}

close_modal :: proc(app: ^App) {
	app.modal.active = false
	delete(app.modal.msg_ids)
	app.modal.msg_ids = nil
	clear(&app.modal.name_buffer)
	app.modal.name_cursor = 0
	delete(app.modal.editor_text)
	app.modal.editor_text = ""
	delete(app.modal.editor_reply.sender)
	delete(app.modal.editor_reply.snippet)
	delete(app.modal.editor_reply.full_text)
	app.modal.editor_reply = {}
	app.modal.editor_editing_msg_id = 0
}

perform_save :: proc(app: ^App) {
	raw_name := utf8.runes_to_string(app.modal.name_buffer[:])
	defer delete(raw_name)
	name := strings.trim_space(raw_name)
	if len(name) == 0 {
		push_notification(app, "No filename entered")
		return
	}
	ci := find_chat_by_id(app.chats, app.modal.chat_id)
	if ci == nil {
		push_notification(app, "Chat not found")
		return
	}
	msg := find_msg_by_id(&ci.messages, app.modal.msg_id)
	if msg == nil {
		push_notification(app, "Message not found")
		return
	}
	save_message_file(app, msg, name)
}


build_modal :: proc(app: ^App) {
	if !app.modal.active {return}

	lines: []struct {
		text:  string,
		color: UI_Color,
	}
	switch app.modal.type {
	case .Delete:
		n := len(app.modal.msg_ids)
		if n == 0 {n = 1}
		title_text := n == 1 ? "Delete this message?" : fmt.tprintf("Delete %d messages?", n)
		check := app.modal.revoke ? "✓" : " "
		option := fmt.tprintf("[%s] Delete for everyone", check)
		lines = {
			{text = title_text, color = app.theme.modal_title},
			{text = ""},
			{text = option, color = app.theme.modal_option},
			{text = ""},
			{text = "y then Enter=confirm  n/Esc=cancel  t=toggle", color = app.theme.modal_hint},
		}
	case .Download:
		lines = {
			{text = "Download this file?", color = app.theme.modal_title},
			{text = ""},
			{text = "y=yes  n=no", color = app.theme.modal_hint},
		}
	case .SaveAs:
		name_before := utf8.runes_to_string(
			app.modal.name_buffer[:app.modal.name_cursor],
			context.temp_allocator,
		)
		name_after := utf8.runes_to_string(
			app.modal.name_buffer[app.modal.name_cursor:],
			context.temp_allocator,
		)
		display := fmt.tprintf("%s\u258e%s", name_before, name_after)
		lines = {
			{text = "Save file as:", color = app.theme.modal_title},
			{text = fmt.tprintf(" ./%s", display), color = app.theme.text_primary},
			{text = "Enter=save  Esc=cancel", color = app.theme.modal_hint},
		}
	case .EditorReturn:
		chat_name := "the chat"
		if c := find_chat_anywhere(app, app.modal.chat_id); c != nil {
			chat_name = c.title
		}
		lines = {
			{text = fmt.tprintf("Message ready for %s", chat_name), color = app.theme.modal_title},
			{text = ""},
			{text = "Return to that chat and continue?", color = app.theme.modal_option},
			{text = ""},
			{text = "Enter/y=return  n/Esc=stay", color = app.theme.modal_hint},
		}
	}

	w := 0
	for line in lines {
		w = max(w, string_visual_width(line.text))
	}
	w += 4

	tui.begin_floating(
		&app.ui,
		"modal",
		.Center,
		w,
		0,
		opts = {bg = app.theme.modal_bg, fg = app.theme.modal_title, draw_border = true},
	)

	for line, i in lines {
		seed := fmt.tprintf("m_%d", i)
		tui.text(&app.ui, seed, tui.fixed_h(1), line.text, line.color, app.theme.modal_bg)
	}
}

// build_quit_overlay explains which child processes are keeping shutdown
// pending and exposes force-quit/cancel controls (or shows a finalizing
// message while background workers are being stopped).
build_quit_overlay :: proc(app: ^App, cols, rows: int) {
	if !app.quitting {return}
	lines := make([dynamic]string, 0, 16, context.temp_allocator)
	finalizing := quit_can_exit(app) || app.auth.step == .Closing
	if finalizing {
		append(&lines, "Quitting…")
		append(&lines, "")
		append(&lines, "  Stopping background workers and closing session…")
	} else {
		append(&lines, "Quitting — waiting for subprocesses to finish")
		append(&lines, "")
		if app.editor.waiting {
			editor_name := app.editor.name != "" ? app.editor.name : "editor"
			append(
				&lines,
				fmt.tprintf("  • external editor: %s (pid %d)", editor_name, app.editor.process.pid),
			)
		}
		if app.attach.waiting {
			append(&lines, fmt.tprintf("  • file picker (pid %d)", app.attach.process.pid))
		}
		for &e in app.subprocesses {
			append(&lines, fmt.tprintf("  • %s (pid %d)", e.label, e.process.pid))
		}
		append(&lines, "")
		append(&lines, "q / Enter: force quit (abort blockers)    Esc: cancel")
	}

	w := 0
	for line in lines {
		w = max(w, string_visual_width(line))
	}
	w = min(w + 4, max(cols - 2, 20))
	if rows < 4 {return}

	tui.begin_floating(
		&app.ui,
		"quit_overlay",
		.Center,
		w,
		0,
		opts = {bg = app.theme.modal_bg, fg = app.theme.modal_title, draw_border = true},
	)
	for line, i in lines {
		text := line
		if string_visual_width(text) > w - 4 {
			text = grapheme_truncate(text, w - 4)
		}
		fg := app.theme.text_primary
		if i == 0 {
			fg = app.theme.modal_title
		} else if i == len(lines) - 1 {
			fg = app.theme.modal_hint
		}
		tui.text(&app.ui, fmt.tprintf("qw_%d", i), tui.fixed_h(1), text, fg, app.theme.modal_bg)
	}
}

Marks_Panel :: struct {
	open: bool,
	sel:  int,
}

// build_marks_panel displays the app-wide message mark registry. The selection
// follows valid marks (a-z), and Enter jumps to the highlighted mark.
build_marks_panel :: proc(app: ^App, cols, rows: int) {
	p := &app.marks_panel
	if !p.open {return}

	letters, n := valid_mark_letters(app)
	p.sel = clamp(p.sel, 0, max(n - 1, 0))

	body_rows := max(min(max(n, 1), max(rows - 5, 1)), 1)
	first := 0
	if n > body_rows {
		first = clamp(p.sel - body_rows / 2, 0, n - body_rows)
	}
	w := min(max(cols - 2, 10), 82)
	h := body_rows + 3

	tui.begin_floating(
		&app.ui,
		"marks_panel",
		.Center,
		w,
		h,
		opts = {bg = app.theme.modal_bg, fg = app.theme.modal_title, draw_border = true},
	)
	tui.text(
		&app.ui,
		"marks_hdr",
		tui.fixed_h(1),
		" marks — j/k select · Enter jump · Esc/M close ",
		app.theme.accent,
		app.theme.modal_bg,
		{.Bold},
	)

	if n == 0 {
		tui.text(
			&app.ui,
			"marks_empty",
			tui.fixed_h(1),
			" no marks set (m{a-z} to set)",
			app.theme.text_dim,
			app.theme.modal_bg,
		)
		return
	}

	for row in 0 ..< body_rows {
		idx := first + row
		if idx >= n {break}
		letter := letters[idx]
		mark := app.marks[letter]
		chat_title := "Unknown chat"
		if c := find_chat_anywhere(app, mark.chat_id); c != nil {
			chat_title = c.title
		}
		when_str := mark.date != 0 ? format_time(mark.date) : "          "
		snippet := mark.snippet != "" ? mark.snippet : "[message]"
		selected := idx == p.sel
		marker := selected ? '>' : ' '
		line := fmt.tprintf(
			"%c %c  %s  %s  %s",
			marker,
			rune('a' + letter),
			chat_title,
			when_str,
			snippet,
		)
		line = grapheme_truncate(line, max(w - 4, 1))
		fg := selected ? app.theme.cursor_fg : app.theme.text_primary
		bg := selected ? app.theme.cursor_bg : app.theme.modal_bg
		tui.text(&app.ui, fmt.tprintf("mp_%d", row), tui.fixed_h(1), line, fg, bg)
	}
}
