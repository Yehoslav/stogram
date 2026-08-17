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

// chat_list_content re-enters the chats scroll container (pass B) and appends
// one row per chat. The selected row gets a highlight bg; the online dot keeps
// its own color via a dedicated leaf.
chat_list_content :: proc(app: ^App) {
	if id := tui.begin_scroll(&app.ui, {"body", "chats"}); id != 0 {

		r := tui.get_node_rect_by_path(&app.ui, {"body", "chats"})
		if r.w == 0 {return}

		chats := app.chats
		count := len(chats)

		if count > 0 && app.active_idx < 0 {preview_chat(app, app.chat_sel)}

		if count == 0 {
			tui.text(
				&app.ui,
				"no_chats",
				tui.fixed_h(1),
				"No chats",
				app.focus == .Chats ? app.theme.text_primary : app.theme.text_secondary,
				{},
			)
			return
		}
		if app.chat_sel >= count {app.chat_sel = count - 1}

		app.chat_scroll = tui.scroll_ensure_visible(app.chat_scroll, app.chat_sel, 1, r.h, 0)
		tui.set_scroll(&app.ui, id, app.chat_scroll)

		now := time.to_unix_seconds(time.now())
		max_w := r.w - 4
		for i in 0 ..< count {
			ti := chats[i].title
			ti = grapheme_truncate(ti, max_w)

			// Online dot for private chats
			dot := " "
			dot_col := app.focus == .Chats ? app.theme.text_primary : app.theme.text_secondary
			if chats[i].user_id > 0 {
				if user, ok := app.users[chats[i].user_id]; ok {
					if user.online {
						dot_col = app.theme.online_green
						dot = "●"
					} else if user.last_seen == -1 ||
					   (user.last_seen > 0 && now - user.last_seen <= 900) {
						dot_col = app.theme.online_yellow
						dot = "●"
					}
				}
			}

			row_seed := fmt.tprintf("chat_%d", i)
			if tui.begin_box(&app.ui, row_seed, .Horizontal, tui.fixed_h(1)) {
				tui.text(&app.ui, "dot", tui.fixed_w(2), dot, dot_col, {})
				if i == app.chat_sel {
					tui.text(
						&app.ui,
						"title",
						tui.fixed_w(max_w),
						ti,
						app.theme.text_primary,
						app.theme.chat_selected_bg,
					)
				} else {
					tui.text(
						&app.ui,
						"title",
						tui.fixed_w(max_w),
						ti,
						app.focus == .Chats ? app.theme.text_primary : app.theme.text_secondary,
						{},
					)
				}
			}
		}
	}
}

// chat_list_overlay draws the right-edge separator after tree emission so row
// backgrounds never paint over it.
chat_list_overlay :: proc(app: ^App) {
	r := tui.get_node_rect_by_path(&app.ui, {"body", "chats"})
	if r.w == 0 {return}

	border_col := app.focus == .Messages ? app.theme.border_focused : app.theme.border
	tui.emit_fill(&app.ui, {r.x + r.w - 1, r.y, 1, r.h}, border_col, {}, '│')
}
