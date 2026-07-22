package main

import "core:fmt"
import "core:strings"
import "core:time"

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

draw_chat_list :: proc(app: ^App, r: Rect) {
	chats := app.chats
	count := len(chats)

	if count > 0 && app.active_idx < 0 {preview_chat(app, app.chat_sel)}

	// separator along right edge
	if app.focus == .Messages {
		set_fg(app.pl, CYAN)
	} else {
		set_fg(app.pl, GRAY_DARK)
	}
	for y in r.y ..< r.y + r.h {
		nc.putstr_yx(app.pl, y, r.x + r.w - 1, "│")
	}
	base_fg(app.pl, app.focus == .Chats)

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
						set_fg(app.pl, ONLINE_GREEN)
						nc.putstr_yx(app.pl, ty, r.x, "●")
						reset_fg(app.pl)
					} else if user.last_seen == -1 ||
					   (user.last_seen > 0 && now - user.last_seen <= 900) {
						set_fg(app.pl, ONLINE_YELLOW)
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

			rune_count := 0
			for _ in ti {rune_count += 1}
			if rune_count > max_w {
				n := 0
				for _, offset in ti {
					if n >= max_w - 1 {
						ti = fmt.tprintf("%s…", ti[:offset])
						break
					}
					n += 1
				}
			}

			title_x := r.x + 2
			if i == app.chat_sel {
				set_bg(app.pl, SELECT_BG)
				nc.putstr_yx(app.pl, ty, title_x, fmt.tprintf("%*s", max_w, " "))
				nc.putstr_yx(app.pl, ty, title_x, ti)
				reset_bg(app.pl)
			} else {
				base_fg(app.pl, app.focus == .Chats)
				nc.putstr_yx(app.pl, ty, title_x, ti)
			}
		}
	}
	scroll_end(&sv)
	app.chat_scroll = sv.offset

}
