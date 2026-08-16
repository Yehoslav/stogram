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

chat_list_emit :: proc(app: ^App) {
	r := tui.get_node_rect_by_path(&app.ui, {"body", "chats"})
	if r.w == 0 {return}

	chats := app.chats
	count := len(chats)

	if count > 0 && app.active_idx < 0 {preview_chat(app, app.chat_sel)}

	// separator along right edge
	border_col := app.focus == .Messages ? app.theme.border_focused : app.theme.border
	tui.emit_fill(&app.ui, {r.x + r.w - 1, r.y, 1, r.h}, border_col, {}, '│')

	if count == 0 {
		tui.emit_putstr(
			&app.ui,
			{r.x + 2, r.y + 1, r.w, 1},
			"No chats",
			app.focus == .Chats ? app.theme.text_primary : app.theme.text_secondary,
			{},
		)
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
		y := scroll_item(&sv, 1)
		if y < 0 do continue
		ty := r.y + y
		ti := chats[i].title

		// Online dot for private chats
		online_char := " "
		online_color := app.focus == .Chats ? app.theme.text_primary : app.theme.text_secondary
		if chats[i].user_id > 0 {
			if user, ok := app.users[chats[i].user_id]; ok {
				if user.online {
					online_color = app.theme.online_green
					online_char = "●"
				} else if user.last_seen == -1 ||
				   (user.last_seen > 0 && now - user.last_seen <= 900) {
					online_color = app.theme.online_yellow
					online_char = "●"
				}
			}
		}
		tui.emit_putstr(&app.ui, {r.x, ty, r.w, 1}, online_char, online_color, {})

		ti = grapheme_truncate(ti, max_w)

		title_x := r.x + 2
		if i == app.chat_sel {
			tui.emit_fill(&app.ui, {title_x, ty, max_w, 1}, {}, app.theme.chat_selected_bg)
			tui.emit_putstr(&app.ui, {title_x, ty, max_w, 1}, ti, app.theme.text_primary, {})
		} else {
			tui.emit_putstr(
				&app.ui,
				{title_x, ty, max_w, 1},
				ti,
				app.focus == .Chats ? app.theme.text_primary : app.theme.text_secondary,
				{},
			)
		}
	}
	scroll_end(&sv)
	app.chat_scroll = sv.offset
}
