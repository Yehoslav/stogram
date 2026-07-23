package main

import "core:fmt"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

import tui "tui_layout"

import nc "notcurses"
import "tdlib"

preview_chat :: proc(app: ^App, idx: int) {
	if idx == app.active_idx do return
	app.active_idx = idx
	app.active_chat = app.chats[idx].id

	ci := &app.chats[idx]
	update_sb(&app.status_buf, "Chat: %s", ci.title)
	if ci.loaded do return

	tdlib.send(app.td, tdlib.get_chat(ci.id))
	send_history_request(app, ci.id, 50, 0, 0, .Initial, only_local = true)
}

update_chat_list :: proc(app: ^App, key: rune) -> bool {
	if app.focus != .Chats {return false}
	switch key {
	case 'j', nc.NCKEY_DOWN:
		count := len(app.chats)
		if count > 0 && app.chat_sel < count - 1 {
			app.chat_sel += 1
			preview_chat(app, app.chat_sel)
		}
		return true
	case 'k', nc.NCKEY_UP:
		if app.chat_sel > 0 {
			app.chat_sel -= 1
			preview_chat(app, app.chat_sel)
		}
		return true
	case 'l', nc.NCKEY_RIGHT, 10, 13, nc.NCKEY_ENTER:
		if len(app.chats) > 0 {
			sel := &app.chats[app.chat_sel]
			if app.active_idx != app.chat_sel {
				preview_chat(app, app.chat_sel)
			}
			tdlib.send(app.td, tdlib.open_chat(sel.id))
			update_sb(&app.status_buf, "Chat: %s", sel.title)
			app.focus = .Messages
		}
		return true
	}
	return false
}

chat_list_render :: proc(ctx: ^tui.Context(^App), node_idx: int, r: tui.Rect, app: ^App) {
	chats := app.chats
	count := len(chats)

	if count > 0 && app.active_idx < 0 {preview_chat(app, app.chat_sel)}

	// separator along right edge
	if app.focus == .Messages {
		apply_fg(app.pl, app.theme.border_focused)
	} else {
		apply_fg(app.pl, app.theme.border)
	}
	for y in r.y ..< r.y + r.h {
		nc.putstr_yx(app.pl, y, r.x + r.w - 1, "│")
	}
	apply_fg(app.pl, app.focus == .Chats ? app.theme.text_primary : app.theme.text_secondary)

	if count == 0 {
		nc.putstr_yx(app.pl, r.y + 1, r.x + 2, "No chats")
		return
	}
	if app.chat_sel >= count {app.chat_sel = count - 1}

	sv: ScrollView
	sv.offset = app.chat_scroll
	sv.avail_height = r.h
	scroll_ensure_visible(&sv, app.chat_sel, 1, 0)
	scroll_begin(&sv, r.h)

	now := time.to_unix_seconds(time.now())
	max_w := r.w - 4
	for i in 0 ..< count {
		if y := scroll_item(&sv, 1); y >= 0 {
			ty := r.y + y
			ti := chats[i].title

			// Online dot for private chats
			if chats[i].user_id > 0 {
				if user, ok := app.users[chats[i].user_id]; ok {
					if user.online {
						apply_fg(app.pl, app.theme.online_green)
						nc.putstr_yx(app.pl, ty, r.x, "●")
						reset_fg(app.pl)
					} else if user.last_seen == -1 ||
					   (user.last_seen > 0 && now - user.last_seen <= 900) {
						apply_fg(app.pl, app.theme.online_yellow)
						nc.putstr_yx(app.pl, ty, r.x, "●")
						reset_fg(app.pl)
					} else {
						nc.putstr_yx(app.pl, ty, r.x, " ")
					}
				} else {
					nc.putstr_yx(app.pl, ty, r.x, " ")
				}
			} else {
				nc.putstr_yx(app.pl, ty, r.x, " ")
			}

			if string_visual_width(ti) > max_w {
				graphemes, _, _, _ := utf8.decode_grapheme_clusters(ti, true, context.temp_allocator)
				ng := len(graphemes)
				byte_pos := 0
				vis := 0
				for i := 0; i < ng; i += 1 {
					g := graphemes[i]
					if vis + g.width > max_w - 1 {break}
					vis += g.width
					gb := (graphemes[i + 1].byte_index - g.byte_index) if i + 1 < ng else (len(ti) - g.byte_index)
					byte_pos += gb
				}
				ti = fmt.tprintf("%s…", ti[:byte_pos])
			}

			title_x := r.x + 2
			if i == app.chat_sel {
				apply_bg(app.pl, app.theme.chat_selected_bg)
				nc.putstr_yx(app.pl, ty, title_x, fmt.tprintf("%*s", max_w, " "))
				nc.putstr_yx(app.pl, ty, title_x, ti)
				reset_bg(app.pl)
			} else {
				apply_fg(
					app.pl,
					app.focus == .Chats ? app.theme.text_primary : app.theme.text_secondary,
				)
				nc.putstr_yx(app.pl, ty, title_x, ti)
			}
		}
	}
	scroll_end(&sv)
	app.chat_scroll = sv.offset

}
