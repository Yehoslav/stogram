package main

import "core:fmt"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

import tui "tui_layout"

import "tdlib"

preview_chat :: proc(app: ^App, idx: int) {
	if idx < 0 || idx >= len(app.chats) do return
	if idx == app.active_idx do return

	target_idx := idx
	target_id := app.chats[idx].id
	old_id: i64 = 0

	// Clear previous chat's messages to free memory.
	if app.active_idx >= 0 && app.active_idx < len(app.chats) {
		old_ci := &app.chats[app.active_idx]
		old_id = old_ci.id
		clear_chat_messages(old_ci)
	}

	// The previous active chat may have been retained in this folder solely
	// because it was active (e.g. it became read in the Unread folder). Now
	// that it is inactive, remove it if TDLib no longer lists it here.
	if old_id != 0 && old_id != target_id {
		if old_ci := find_chat_anywhere(app, old_id); old_ci != nil {
			if old_ci.folder_retained && old_ci.retained_folder_id == app.active_folder_id {
				old_ci.folder_retained = false
				if !(app.active_folder_id in old_ci.positions) {
					hide_chat(app, old_id)
					// hide_chat may shift indices; relookup the target chat.
					for c, i in app.chats {
						if c.id == target_id {
							target_idx = i
							break
						}
					}
				}
			}
		}
	}
	if target_idx < 0 || target_idx >= len(app.chats) do return

	app.active_idx = target_idx
	app.active_chat = app.chats[target_idx].id

	ci := &app.chats[target_idx]
	request_supergroup_info_if_needed(app, ci)
	if app.show_chat_info do request_chat_details_if_needed(app, ci)
	topics_on_chat_changed(app, ci)
	if ci.loaded do return

	tdlib.send(app.td, tdlib.get_chat(ci.id))
	// If we remember where the cursor was, load around that message.
	// Otherwise load the newest messages (initial open).
	if ci.msg_cursor_id != 0 {
		send_history_request(
			app,
			ci.id,
			50,
			ci.msg_cursor_id,
			-25,
			.AroundReply,
			target_id = ci.msg_cursor_id,
		)
	} else {
		send_history_request(app, ci.id, 50, 0, 0, .Initial, only_local = true)
	}
}

// chat_list_content emits chat rows directly inside the chats scroll container
// (single-pass, no begin_scroll re-entry).
chat_list_content :: proc(app: ^App, chats_h: int) {
	border_col := app.focus == .Messages ? app.theme.border_focused : app.theme.border
	narrow := is_narrow_layout(app)
	pane_size := narrow ? tui.fill() : tui.fixed_w(CHAT_LIST_WIDTH)
	if tui.begin_box(
		&app.ui,
		"chats",
		.Vertical,
		pane_size,
		opts = {
			scroll = {vertical = true},
			border_right = !narrow,
			border_right_fg = border_col,
		},
	) {
		id := tui.path_to_id(&app.ui, {"body", "chats"})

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

		app.chat_scroll = tui.scroll_ensure_visible(app.chat_scroll, app.chat_sel, 1, chats_h, 0)
		tui.set_scroll(&app.ui, id, app.chat_scroll)

		now := time.to_unix_seconds(time.now())
		max_w := narrow ? max(app.cached_root_width - 4, 1) : CHAT_LIST_WIDTH - 5
		for i in 0 ..< count {
			ti := chats[i].title
			ti = grapheme_truncate(ti, max_w)

			// Editor marker takes priority over the online dot so a chat with
			// an open external editor is clearly identifiable.
			dot := " "
			dot_col := app.focus == .Chats ? app.theme.text_primary : app.theme.text_secondary
			if app.editor.waiting && chats[i].id == app.editor.chat_id {
				dot = "✎"
				dot_col = app.theme.accent
			} else if chats[i].user_id > 0 {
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
			selected := i == app.chat_sel
			row_bg := selected ? app.theme.chat_selected_bg : UI_Color{}
			row_fg := app.focus == .Chats ? app.theme.text_primary : app.theme.text_secondary
			dot_fg := dot_col
			if selected {
				row_fg = app.theme.cursor_fg
				dot_fg = app.theme.cursor_fg
			}
			plus := chat_list_marker(&chats[i])
			plus_fg := selected ? app.theme.cursor_fg : app.theme.unread_dot
			if tui.begin_box(
				&app.ui,
				row_seed,
				.Horizontal,
				tui.fixed_h(1),
				opts = {bg = row_bg},
			) {
				tui.text(&app.ui, "dot", tui.fixed_w(2), dot, dot_fg, row_bg)
				tui.text(&app.ui, "new", tui.fixed_w(1), plus, plus_fg, row_bg)
				tui.text(&app.ui, "new_gap", tui.fixed_w(1), " ", row_fg, row_bg)
				tui.text(&app.ui, "title", tui.fixed_w(max_w), ti, row_fg, row_bg)
			}
		}
	}
}
