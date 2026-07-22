package main

import "core:fmt"
import "core:strings"

import tui "tui_layout"

import nc "notcurses"
import "tdlib"

ModalType :: enum {
	None,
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

	h := modal_height(app.modal.type)
	w := 36

	id := tui.floating(&app.ui, "modal", .Center, w, h)
	node := &app.ui.nodes[app.ui.node_count - 1]
	node.style.bg = {
		app.theme.modal_bg.r,
		app.theme.modal_bg.g,
		app.theme.modal_bg.b,
		app.theme.modal_bg.a,
	}
	node.style.render_proc = modal_render
	node.style.app_data = rawptr(app)
}

modal_render :: proc(ctx: ^tui.Context, node_idx: int, r: tui.Rect, app_raw: rawptr) {
	app := (^App)(app_raw)
	if !app.modal.active {return}
	W := r.w
	H := r.h
	x := r.x
	y := r.y

	apply_fg(app.pl, app.theme.modal_title)
	horiz, _ := strings.repeat("─", W - 2, context.temp_allocator)
	nc.putstr_yx(app.pl, y, x, fmt.tprintf("┌%s┐", horiz))
	nc.putstr_yx(app.pl, y + H - 1, x, fmt.tprintf("└%s┘", horiz))
	for dy in 1 ..< H - 1 {
		nc.putstr_yx(app.pl, y + dy, x, "│")
		nc.putstr_yx(app.pl, y + dy, x + W - 1, "│")
	}
	reset_fg(app.pl)

	#partial switch app.modal.type {
	case .Delete:
		apply_fg(app.pl, app.theme.modal_title)
		nc.putstr_yx(app.pl, y + 1, x + 2, "Delete this message?")
		reset_fg(app.pl)

		check := " "
		if app.modal.revoke {check = "✓"}
		apply_fg(app.pl, app.theme.modal_option)
		nc.putstr_yx(app.pl, y + 3, x + 2, fmt.tprintf("[%s] Delete for everyone", check))
		reset_fg(app.pl)

		apply_fg(app.pl, app.theme.modal_hint)
		nc.putstr_yx(app.pl, y + 5, x + 2, "y=yes  n=no  t=toggle")
		reset_fg(app.pl)
	case .Download:
		apply_fg(app.pl, app.theme.modal_title)
		nc.putstr_yx(app.pl, y + 1, x + 2, "Download this file?")
		reset_fg(app.pl)

		apply_fg(app.pl, app.theme.modal_option)
		nc.putstr_yx(app.pl, y + 3, x + 2, "[y] Download   [n] Cancel")
		reset_fg(app.pl)

		apply_fg(app.pl, app.theme.modal_hint)
		nc.putstr_yx(app.pl, y + 4, x + 2, "y=yes  n=no")
		reset_fg(app.pl)
	case:
		{}
	}
}
