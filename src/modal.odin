package main

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

import tui "tui_layout"

import nc "notcurses"
import "tdlib"

ModalType :: enum {
	Delete,
	Download,
	SaveAs,
}

Modal :: struct {
	active:      bool,
	type:        ModalType,
	chat_id:     i64,
	msg_id:      i64,
	msg_ids:     [dynamic]i64,
	revoke:      bool,
	name_buffer: [dynamic]rune,
	name_cursor: int,
}

close_modal :: proc(app: ^App) {
	app.modal.active = false
	delete(app.modal.msg_ids)
	app.modal.msg_ids = nil
	clear(&app.modal.name_buffer)
	app.modal.name_cursor = 0
}

handle_modal_key :: proc(app: ^App, key: rune, ch: rune) -> bool {
	if !app.modal.active do return false
	if app.modal.type == .SaveAs {
		return handle_save_as_key(app, key, ch)
	}
	if key == 27 || key == 'n' {
		close_modal(app)
		return true
	}
	if app.modal.type == .Delete && key == 't' {
		app.modal.revoke = !app.modal.revoke
		return true
	}
	if key == 'y' || key == 10 || key == 13 || key == nc.NCKEY_ENTER {
		#partial switch app.modal.type {
		case .Delete:
			if len(app.modal.msg_ids) > 0 {
				slice.sort(app.modal.msg_ids[:])
				tdlib.send(
					app.td,
					tdlib.delete_messages(
						app.modal.chat_id,
						app.modal.msg_ids[:],
						app.modal.revoke,
					),
				)
				n := len(app.modal.msg_ids)
				if app.active_chat == app.modal.chat_id && app.active_idx >= 0 {
					ci := &app.chats[app.active_idx]
					for id in app.modal.msg_ids {
						for i in 0 ..< count(&ci.messages) {
							if get(&ci.messages, i).id == id {
								destroy_message(get(&ci.messages, i))
								remove_at(&ci.messages, i)
								if ci.msg_cursor_id == id {
									ci.msg_cursor_id = 0
								}
								delete_key(&ci.marked, id)
								break
							}
						}
					}
				}
				delete(app.modal.msg_ids)
				app.modal.msg_ids = nil
				push_notification(app, fmt.aprintf("Deleted %d message(s)", n))
			} else {
				// Single-message fallback.
				tdlib.send(
					app.td,
					tdlib.delete_messages(app.modal.chat_id, {app.modal.msg_id}, app.modal.revoke),
				)
				close_modal(app)
				if app.active_chat == app.modal.chat_id && app.active_idx >= 0 {
					ci := &app.chats[app.active_idx]
					for i in 0 ..< count(&ci.messages) {
						if get(&ci.messages, i).id == app.modal.msg_id {
							destroy_message(get(&ci.messages, i))
							remove_at(&ci.messages, i)
							if ci.msg_cursor_id == app.modal.msg_id {
								ci.msg_cursor_id = 0
							}
							break
						}
					}
				}
				push_notification(app, "Message deleted")
			}
			close_modal(app)
		case .Download:
			if app.active_idx >= 0 {
				ci := &app.chats[app.active_idx]
				for i in 0 ..< count(&ci.messages) {
					if get(&ci.messages, i).id == app.modal.msg_id {
						msg := get(&ci.messages, i)
						if msg.file_id != 0 {
							tdlib.send(app.td, tdlib.download_file(msg.file_id))
							push_notification(app, "Downloading...")
						}
						break
					}
				}
			}
			close_modal(app)
		case:
			close_modal(app)
		}
		return true
	}
	return true
}

handle_save_as_key :: proc(app: ^App, key: rune, ch: rune) -> bool {
	m := &app.modal
	switch key {
	case 27:
		close_modal(app)
	case 10, 13, nc.NCKEY_ENTER:
		perform_save(app)
		close_modal(app)
	case 127, 8, nc.NCKEY_BACKSPACE:
		if m.name_cursor > 0 {
			m.name_cursor -= 1
			ordered_remove(&m.name_buffer, m.name_cursor)
		}
	case nc.NCKEY_DEL, 4:
		if m.name_cursor < len(m.name_buffer) {
			ordered_remove(&m.name_buffer, m.name_cursor)
		}
	case nc.NCKEY_LEFT, 2:
		if m.name_cursor > 0 {m.name_cursor -= 1}
	case nc.NCKEY_RIGHT, 6, 12:
		if m.name_cursor < len(m.name_buffer) {m.name_cursor += 1}
	case nc.NCKEY_HOME, 1:
		m.name_cursor = 0
	case nc.NCKEY_END, 5:
		m.name_cursor = len(m.name_buffer)
	case:
		// Only accept genuine text-producing keys. Modifier-only keypresses
		// (kitty protocol reports Shift/Ctrl/etc. as their own events, id in
		// the NCKEY range) must not leak into the filename.
		if unicode.is_graphic(ch) {
			inject_at(&m.name_buffer, m.name_cursor, ch)
			m.name_cursor += 1
		}
	}
	return true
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
			{text = "y=yes  n=no  t=toggle", color = app.theme.modal_hint},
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
