package main

import "core:fmt"
import "core:slice"

import tui "tui_layout"

import nc "notcurses"
import "tdlib"

ModalType :: enum {
	Delete,
	Download,
}

Modal :: struct {
	active:  bool,
	type:    ModalType,
	chat_id: i64,
	msg_id:  i64,
	msg_ids: [dynamic]i64,
	revoke:  bool,
}

handle_modal_key :: proc(app: ^App, key: rune) -> bool {
	if !app.modal.active do return false
	if key == 27 || key == 'n' {
		app.modal.active = false
		delete(app.modal.msg_ids)
		app.modal.msg_ids = nil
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
				app.modal.active = false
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
			app.modal.active = false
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
			app.modal.active = false
		case:
			app.modal.active = false
		}
		return true
	}
	return true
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
