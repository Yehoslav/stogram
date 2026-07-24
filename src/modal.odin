package main

import "core:fmt"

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
	revoke:  bool,
}

handle_modal_key :: proc(app: ^App, key: rune) -> bool {
	if !app.modal.active {return false}
	if key == 27 || key == 'n' {app.modal.active = false; return true}
	if app.modal.type == .Delete && key == 't' {app.modal.revoke = !app.modal.revoke; return true}
	if key == 'y' || key == 10 || key == 13 || key == nc.NCKEY_ENTER {
		#partial switch app.modal.type {
		case .Delete:
			tdlib.send(
				app.td,
				tdlib.delete_messages(app.modal.chat_id, {app.modal.msg_id}, app.modal.revoke),
			)
			app.modal.active = false
			if app.active_chat == app.modal.chat_id && app.active_idx >= 0 {
				ci := &app.chats[app.active_idx]
				for i in 0 ..< len(ci.messages) {
					if ci.messages[i].id == app.modal.msg_id {
						destroy_message(&ci.messages[i])
						ordered_remove(&ci.messages, i)
						if ci.msg_cursor_id == app.modal.msg_id {
							ci.msg_cursor_id = 0
						}
						break
					}
				}
			}
			push_notification(app, "Message deleted")
		case .Download:
			if app.active_idx >= 0 {
				ci := &app.chats[app.active_idx]
				for i in 0 ..< len(ci.messages) {
					if ci.messages[i].id == app.modal.msg_id {
						msg := &ci.messages[i]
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

	lines: []struct{
		text: string,
		color: UI_Color,
	}
	switch app.modal.type {
	case .Delete:
		check := app.modal.revoke ? "✓" : " "
		option := fmt.tprintf("[%s] Delete for everyone", check)
		lines = {
			{text="Delete this message?", color=app.theme.modal_title},
			{text=""},
			{text=option, color=app.theme.modal_option},
			{text=""},
			{text="y=yes  n=no  t=toggle", color=app.theme.modal_hint},
		}
	case .Download:
		lines = {
			{text="Download this file?", color=app.theme.modal_title},
			{text=""},
			{text="y=yes  n=no", color=app.theme.modal_hint}
		}
	}

	w := 0
	for line in lines {
		w = max(w, string_visual_width(line.text))
	}
	w += 4

	tui.begin_floating(&app.ui, "modal", .Center, w, 0) // TODO: Make 'fit_v' more explicit
 	defer tui.end_floating(&app.ui)

	node := tui.current_node(&app.ui)
	node.style.bg = app.theme.modal_bg
	node.style.fg = app.theme.modal_title
	node.style.draw_border = true

	for line, i in lines {
		seed := fmt.tprintf("m_%d", i)
		tui.text(&app.ui, seed, tui.fixed_h(1), line.text, line.color)
	}
}
