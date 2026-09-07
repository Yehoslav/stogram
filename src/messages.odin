package main

import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

import tui "tui_layout"

import nc "notcurses"
import "tdlib"

NCSTICKER_ROWS :: 5

mark_cursor_seen :: proc(app: ^App, ci: ^ChatInfo) {
	if ci.msg_cursor_id == 0 {return}
	if count(&ci.messages) == 0 {return}
	msg_idx := -1
	for i in 0 ..< count(&ci.messages) {
		if get(&ci.messages, i).id == ci.msg_cursor_id {
			msg_idx = i
			break
		}
	}
	if msg_idx < 0 {return}
	msg := get(&ci.messages, msg_idx)^
	if msg.outgoing {return}
	if ci.last_read_inbox_msg_id > 0 && msg.id <= ci.last_read_inbox_msg_id {return}
	tdlib.send(app.td, tdlib.view_messages(app.active_chat, {msg.id}))
}

update_messages :: proc(app: ^App, key: rune) -> bool {
	if app.focus != .Messages || app.active_idx < 0 {return false}
	ci := &app.chats[app.active_idx]
	switch key {
	case 27:
		if len(ci.marked) > 0 {
			clear(&ci.marked)
			push_notification(app, "Marks cleared")
			return true
		}
	case 'h', nc.NCKEY_LEFT:
		app.focus = .Chats
		return true
	case 'r':
		if app.editor.waiting {return true}
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < count(&ci.messages) {
			msg := get(&ci.messages, cursor_idx)
			app.input_box.reply_target.msg_id = msg.id
			app.input_box.reply_target.sender = get_sender_name(app, msg)
			app.input_box.reply_target.snippet = msg.content
			if nl := strings.index_byte(app.input_box.reply_target.snippet, '\n'); nl >= 0 {
				app.input_box.reply_target.snippet = app.input_box.reply_target.snippet[:nl]
			}
		}
		app.input_box.is_typing = true
		input_box_clear(&app.input_box)
		return true
	case 'i':
		if app.editor.waiting {return true}
		app.input_box.is_typing = true
		input_box_clear(&app.input_box)
		push_notification(app, "Input box opened")
		return true
	case 'e':
		if app.editor.waiting {return true}
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < count(&ci.messages) {
			msg := get(&ci.messages, cursor_idx)
			app.input_box.editing_msg_id = msg.id
			input_box_clear(&app.input_box)
			input_box_add_text(&app.input_box, msg.content)
			app.input_box.is_typing = true
		}
		return true
	case 'E':
		launch_editor(app)
		return true
	case 's':
		if app.editor.waiting {return true}
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < count(&ci.messages) {
			msg := get(&ci.messages, cursor_idx)
			if msg.media_type != .Text && msg.media_type != .Other {
				if msg.file_id != 0 &&
				   (msg.file_local_path == "" || !os.exists(msg.file_local_path)) {
					app.modal.active = true
					app.modal.type = .Download
					app.modal.chat_id = app.active_chat
					app.modal.msg_id = msg.id
				} else {
					open_save_as_modal(app, msg)
				}
			}
		}
		return true
	case 'I':
		app.show_chat_info = !app.show_chat_info
		return true
	case 'F':
		if ci.autoscroll {
			ci.autoscroll = false
			if count(&ci.messages) > 0 {
				ci.msg_cursor_id = front(&ci.messages).id
				ci.recentre = true
			}
			push_notification(app, "Auto-scroll off")
		} else {
			ci.autoscroll = true
			ci.msg_cursor_id = 0
			ci.msg_scroll = 0
			push_notification(app, "Auto-scroll on — F to stop")
		}
		return true
	case 'm':
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < count(&ci.messages) {
			msg_id := get(&ci.messages, cursor_idx).id
			if _, exists := ci.marked[msg_id]; exists {
				delete_key(&ci.marked, msg_id)
			} else {
				ci.marked[msg_id] = true
			}
		}
		return true
	case 'y':
		clear(&app.yank_msg_ids)
		app.yank_chat_id = app.active_chat
		if len(ci.marked) > 0 {
			// Collect all marked message ids (newest-first window order).
			texts: [dynamic]string
			for i in 0 ..< count(&ci.messages) {
				msg := get(&ci.messages, i)
				if _, ok := ci.marked[msg.id]; ok {
					append(&app.yank_msg_ids, msg.id)
					if len(msg.content) > 0 {
						append(&texts, msg.content)
					}
				}
			}
			n := len(app.yank_msg_ids)
			// Copy text to clipboard.
			joined := strings.join(texts[:], "\n", context.temp_allocator)
			if len(joined) > 0 {
				r, w, err := os.pipe()
				if err == nil {
					_, _ = os.write(w, transmute([]byte)joined)
					os.close(w)
					p, p_err := os.process_start(os.Process_Desc{command = {"wl-copy"}, stdin = r})
					os.close(r)
					if p_err == nil {
						track_subprocess(app, p, "wl-copy")
					}
				}
			}
			push_notification(app, fmt.aprintf("Yanked %d messages — p pastes (forwards)", n))
		} else {
			cursor_idx := get_cursor_idx(ci)
			if cursor_idx < count(&ci.messages) {
				msg := get(&ci.messages, cursor_idx)
				append(&app.yank_msg_ids, msg.id)
				if len(msg.content) > 0 {
					r, w, err := os.pipe()
					if err == nil {
						_, _ = os.write(w, transmute([]byte)msg.content)
						os.close(w)
						p, p_err := os.process_start(
							os.Process_Desc{command = {"wl-copy"}, stdin = r},
						)
						os.close(r)
						if p_err == nil {
							track_subprocess(app, p, "wl-copy")
						}
					}
				}
				push_notification(app, "Yanked — p pastes (forwards)")
			}
		}
		return true
	case 'p':
		if app.editor.waiting {return true}
		if len(app.yank_msg_ids) == 0 {
			push_notification(app, "Nothing yanked")
			return true
		}
		slice.sort(app.yank_msg_ids[:])
		tdlib.send(
			app.td,
			tdlib.forward_messages(app.active_chat, app.yank_chat_id, app.yank_msg_ids[:]),
		)
		push_notification(
			app,
			fmt.aprintf("Forwarding %d message(s) to %s", len(app.yank_msg_ids), ci.title),
		)
		return true
	case 'x':
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < count(&ci.messages) {
			m := get(&ci.messages, cursor_idx); m.expanded = !m.expanded
		}
		return true
	case 'j', nc.NCKEY_DOWN:
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx > 0 {
			ci.msg_cursor_id = get(&ci.messages, cursor_idx - 1).id
			mark_cursor_seen(app, ci)
			// Scroll toward newer — load more if near the newest loaded message.
			// Requesting from (newest + 1) with a negative offset makes TDLib
			// resolve newer messages from its DB/server; it returns an empty
			// page once the true end of history is reached.
			if cursor_idx - 1 == 0 &&
			   !ci.bot_loaded &&
			   !history_request_pending(app, ci.id, .Newer) {
				send_history_request(app, ci.id, 31, front(&ci.messages).id, -30, .Newer)
			}
		}
		return true
	case 'k', nc.NCKEY_UP:
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < count(&ci.messages) - 1 {
			ci.msg_cursor_id = get(&ci.messages, cursor_idx + 1).id
			mark_cursor_seen(app, ci)
			// Scroll toward older — load more if near bottom of viewport.
			// Requesting from (oldest - 1) creates a cache gap that TDLib
			// resolves from its message DB / the server.
			if cursor_idx + 1 == count(&ci.messages) - 1 &&
			   !ci.top_loaded &&
			   !history_request_pending(app, ci.id, .Older) {
				send_history_request(app, ci.id, 50, back(&ci.messages).id, 0, .Older)
			}
		}
		return true
	case 'g':
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < count(&ci.messages) {
			msg := get(&ci.messages, cursor_idx)
			if msg.reply_to_msg_id != 0 {
				// Jump to replied-to message
				found := false
				for i in 0 ..< count(&ci.messages) {
					if get(&ci.messages, i).id == msg.reply_to_msg_id {
						ci.msg_cursor_id = msg.reply_to_msg_id
						ci.recentre = true
						found = true
						break
					}
				}
				if !found && !history_request_pending(app, ci.id, .AroundReply) {
					send_history_request(
						app,
						ci.id,
						21,
						msg.reply_to_msg_id,
						-10,
						.AroundReply,
						target_id = msg.reply_to_msg_id,
					)
				}
			}
		}
		return true
	case 'G':
		if count(&ci.messages) > 0 {
			ci.msg_cursor_id = front(&ci.messages).id
			ci.recentre = true
		}
		if !ci.bot_loaded && !history_request_pending(app, ci.id, .Initial) {
			send_history_request(app, ci.id, 50, 0, 0, .Initial)
			push_notification(app, "Loading newest messages...")
		}
		return true
	case nc.NCKEY_ENTER, 10, 13:
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < count(&ci.messages) {
			msg := get(&ci.messages, cursor_idx)
			if msg.media_type != .Text && msg.media_type != .Other {
				if msg.file_id != 0 &&
				   (msg.file_local_path == "" || !os.exists(msg.file_local_path)) {
					app.modal.active = true
					app.modal.type = .Download
					app.modal.chat_id = app.active_chat
					app.modal.msg_id = msg.id
				} else {
					launch_media(app, msg)
				}
			}
		}
		return true
	}
	return false
}

// open_save_as_modal pops up the Save-As name prompt pre-filled with the
// original filename (or a sensible default) for the cursor message.
open_save_as_modal :: proc(app: ^App, msg: ^MessageInfo) {
	app.modal.active = true
	app.modal.type = .SaveAs
	app.modal.chat_id = app.active_chat
	app.modal.msg_id = msg.id
	clear(&app.modal.name_buffer)
	name := default_save_name(msg)
	defer delete(name)
	for r in name {
		append(&app.modal.name_buffer, r)
	}
	app.modal.name_cursor = len(app.modal.name_buffer)
}

build_messages_and_input :: proc(app: ^App) {
	if app.active_idx < 0 do return
	ci := &app.chats[app.active_idx]
	ci_seed := fmt.tprintf("ci_%d", ci.id)
	if tui.begin_box(&app.ui, ci_seed, .Vertical, tui.fill()) {
		if app.active_idx < 0 {
			if tui.begin_box(
				&app.ui,
				"msg_content",
				.Vertical,
				tui.fill(),
				opts = {
					scroll = {vertical = true, align = .Bottom},
					text = "Select a chat",
					text_align = .Center,
					text_valign = .Middle,
					text_style = {},
				},
			) {}
			return
		}

		if tui.begin_box(
			&app.ui,
			"msg_content",
			.Vertical,
			tui.fill(),
			opts = {scroll = {vertical = true, align = .Bottom}},
		) {
			app.msg_content_id = tui.current_id(&app.ui)
			ci := &app.chats[app.active_idx]
			if count(&ci.messages) == 0 {
				tui.text(
					&app.ui,
					"no_msg",
					tui.fill(),
					"No messages",
					app.theme.accent,
					app.theme.input_bg,
				)
			} else {
				chat_w := 25
				if chats_r, ok := tui.query_rect(
					&app.ui,
					tui.path_to_id(&app.ui, {"body", "chats"}),
				); ok {
					chat_w = chats_r.w
				}
				chat_info_w := 0
				if app.show_chat_info {
					chat_info_w = 30
					if ci_r, ok := tui.query_rect(
						&app.ui,
						tui.path_to_id(&app.ui, {"body", "chat_info"}),
					); ok {
						chat_info_w = ci_r.w
					}
				}
				msg_w := app.cached_root_width - chat_w - chat_info_w
				build_message_content(app, ci, msg_w)
			}
		}

		// Input box — only create when typing
		if !app.editor.waiting && app.input_box.is_typing {
			if tui.begin_box(&app.ui, "msg_input", .Vertical, tui.content()) {
				// Context bar (reply or edit)
				if app.input_box.editing_msg_id != 0 || app.input_box.reply_target.msg_id != 0 {
					if tui.begin_box(
						&app.ui,
						"input_ctx",
						.Horizontal,
						tui.fixed_h(1),
						opts = {fg = app.theme.accent, bg = app.theme.input_bg},
					) {
						if app.input_box.editing_msg_id != 0 {
							tui.text(
								&app.ui,
								"ctx",
								tui.fill(),
								"─ Editing message...",
								app.theme.accent,
								app.theme.input_bg,
							)
						} else if app.input_box.reply_target.msg_id != 0 {
							chat_w := 25
							if chats_r, ok := tui.query_rect(
								&app.ui,
								tui.path_to_id(&app.ui, {"body", "chats"}),
							); ok {
								chat_w = chats_r.w
							}
							avail_w := max(app.cached_root_width - chat_w, 40)
							max_vis_w := max(avail_w - 8, 1)
							snippet := grapheme_truncate(
								app.input_box.reply_target.snippet,
								max_vis_w,
							)
							reply_line := fmt.tprintf(
								"─  ↳%s: %s",
								app.input_box.reply_target.sender,
								snippet,
							)
							tui.text(
								&app.ui,
								"ctx",
								tui.fill(),
								reply_line,
								app.theme.accent,
								app.theme.input_bg,
							)
						}
					}
				}
				// Attachment indicator bar
				if len(app.attach.files) > 0 {
					if tui.begin_box(
						&app.ui,
						"attach_ctx",
						.Horizontal,
						tui.fixed_h(1),
						opts = {fg = app.theme.accent, bg = app.theme.input_bg},
					) {
						joined := make(
							[dynamic]string,
							0,
							len(app.attach.files),
							context.temp_allocator,
						)
						for f in app.attach.files {
							append(&joined, base_filename(f))
						}
						names := strings.join(joined[:], ", ", context.temp_allocator)
						snippet := grapheme_truncate(names, max(app.cached_root_width - 40, 10))
						line := fmt.tprintf(
							"─ 📎 %d attached: %s",
							len(app.attach.files),
							snippet,
						)
						tui.text(
							&app.ui,
							"attach",
							tui.fill(),
							line,
							app.theme.accent,
							app.theme.input_bg,
						)
					}
				}
				// Input text — scroll container sized by its wrapped lines
				if tui.begin_box(
					&app.ui,
					"input_text",
					.Vertical,
					tui.fit_text(MAX_INPUT_VISIBLE_LINES),
					opts = {scroll = {vertical = true}},
				) {
					input_text_id := tui.current_id(&app.ui)
					// Compute scroll offset from estimated width
					chat_w := 25
					if chats_r, ok := tui.query_rect(
						&app.ui,
						tui.path_to_id(&app.ui, {"body", "chats"}),
					); ok {
						chat_w = chats_r.w
					}
					chat_info_w := 0
					if app.show_chat_info {
						chat_info_w = 30
						if ci_r, ok := tui.query_rect(
							&app.ui,
							tui.path_to_id(&app.ui, {"body", "chat_info"}),
						); ok {
							chat_info_w = ci_r.w
						}
					}
					input_line_w := max(
						app.cached_root_width - chat_w - chat_info_w - INPUT_PREFIX_WIDTH,
						1,
					)
					lines := input_wrap(app.input_box.text[:], input_line_w)
					max_scroll := max(len(lines) - MAX_INPUT_VISIBLE_LINES, 0)
					delete(lines)
					if app.input_box.scroll_offset >
					   max_scroll {app.input_box.scroll_offset = max_scroll}
					if app.input_box.scroll_offset < 0 {app.input_box.scroll_offset = 0}
					input_box_ensure_cursor_visible(&app.input_box, input_line_w)
					tui.set_scroll(&app.ui, input_text_id, app.input_box.scroll_offset)

					// Input primitive
					full_text := utf8.runes_to_string(
						app.input_box.text[:],
						context.temp_allocator,
					)
					cursor_byte := 0
					if app.input_box.cursor_pos > 0 {
						cursor_str := utf8.runes_to_string(
							app.input_box.text[:app.input_box.cursor_pos],
							context.temp_allocator,
						)
						cursor_byte = len(cursor_str)
					}
					tui.input(
						&app.ui,
						"editor",
						tui.elastic(),
						full_text,
						cursor_byte,
						{
							fg = app.theme.input_fg,
							bg = app.theme.input_bg,
							cursor_fg = app.theme.input_bg,
							cursor_bg = app.theme.accent,
						},
					)
				}
			}
		}
	}
}

// build_message_content emits message rows directly inside the msg_content
// scroll container (single-pass, no begin_scroll re-entry).
build_message_content :: proc(app: ^App, ci: ^ChatInfo, avail_w: int) {
	if avail_w < 10 {
		tui.text(&app.ui, "width_warn", tui.elastic(), "too narrow", app.theme.in_text, UI_Color{})
		return
	}

	n := count(&ci.messages)

	content_w := min(avail_w - 5, 100)
	if content_w < 1 {content_w = 1}

	MAX_WIN_MSGS :: 300
	from := (n - 1)
	to := (0)

	sticker_clip := tui.Rect{0, 0, avail_w, MAX_WIN_MSGS}

	cursor_idx := get_cursor_idx(ci)
	mutated := n != app.msg_count_prev

	// On stable frames choose this frame's viewport offset from last frame's
	// cached geometry: keep the offset while the cursor row stays inside the
	// viewport, shift minimally when it leaves, centre on jump requests.
	// On mutation frames (history load, eviction) the cached rects are stale —
	// keep the previous offset verbatim and let scroll anchoring in
	// sync_msg_scroll hold the view steady instead.
	if ci.autoscroll {
		ci.msg_scroll = 0
		ci.msg_cursor_id = 0
	} else if !mutated {
		if C, ok_c := tui.query_rect(&app.ui, app.msg_content_id); ok_c {
			if R, ok_r := tui.query_rect(&app.ui, app.cursor_row_id); ok_r {
				content_y := R.y - C.y - ci.msg_scroll_base + ci.msg_scroll
				if ci.recentre {
					ci.msg_scroll = max(content_y + R.h / 2 - C.h / 2, 0)
					ci.recentre = false
				} else if R.h >= C.h {
					ci.msg_scroll = max(content_y, 0)
				} else {
					ci.msg_scroll = tui.scroll_ensure_visible(
						ci.msg_scroll,
						content_y,
						R.h,
						C.h,
						0,
					)
				}
			} else {
				ci.recentre = false
			}
		}
	}
	tui.set_scroll(&app.ui, app.msg_content_id, ci.msg_scroll)

	for midx := from; midx >= to; midx -= 1 {
		box_seed := fmt.tprintf("box_%d", get(&ci.messages, midx).id)
		if tui.begin_box(&app.ui, box_seed, .Vertical, tui.content()) {
			is_cursor := midx == cursor_idx
			if is_cursor {
				app.cursor_row_id = tui.current_id(&app.ui)
			}
			if mutated && app.scroll_anchor_id == 0 {
				// Anchor to the topmost row that was visible last frame so
				// the viewport can be re-based onto the new layout.
				if C, ok_c := tui.query_rect(&app.ui, app.msg_content_id); ok_c {
					if R, ok_r := tui.query_rect(&app.ui, tui.current_id(&app.ui)); ok_r {
						rel := R.y - C.y
						if rel < C.h && rel + R.h > 0 {
							app.scroll_anchor_id = get(&ci.messages, midx).id
							app.scroll_anchor_rel = rel
						}
					}
				}
			}
			build_message(app, ci, midx, is_cursor, sticker_clip, content_w)
		}
	}

	app.msg_count_prev = n
}

// sync_msg_scroll runs after tui.solve: on mutation frames it re-bases the
// viewport onto an anchored row so loaded/evicted history doesn't shift the
// view; then it verifies the cursor row is fully visible and corrects
// minimally when not. Stamps the settled offset/base back onto ChatInfo.
sync_msg_scroll :: proc(app: ^App) {
	if app.active_idx < 0 {return}
	if app.msg_content_id == 0 {return}
	ci := &app.chats[app.active_idx]
	if count(&ci.messages) == 0 {return}

	C, ok_c := tui.query_rect(&app.ui, app.msg_content_id)
	if !ok_c || C.h <= 0 {return}

	O := tui.get_scroll(&app.ui, app.msg_content_id)
	B := tui.get_scroll_base(&app.ui, app.msg_content_id)

	// Re-base onto the mutation anchor: shift the offset by how far the
	// anchored row moved between frames so the viewport shows the same
	// content despite rows added/removed above it (history loads, evictions).
	if app.scroll_anchor_id != 0 {
		anchor_seed := fmt.tprintf("box_%d", app.scroll_anchor_id)
		app.scroll_anchor_id = 0
		if Ra, ok_a := tui.query_rect(&app.ui, tui.child_id(app.msg_content_id, anchor_seed));
		   ok_a {
			fresh_rel := Ra.y - C.y
			tui.set_scroll(&app.ui, app.msg_content_id, O + fresh_rel - app.scroll_anchor_rel)
			tui.solve(&app.ui)
			O = tui.get_scroll(&app.ui, app.msg_content_id)
			B = tui.get_scroll_base(&app.ui, app.msg_content_id)
		}
	}

	cursor_idx := get_cursor_idx(ci)
	box_seed := fmt.tprintf("box_%d", get(&ci.messages, cursor_idx).id)
	R, ok_r := tui.query_rect(&app.ui, tui.child_id(app.msg_content_id, box_seed))
	if !ok_r {return}

	if !(R.y >= C.y && R.y + R.h <= C.y + C.h) {
		content_y := R.y - C.y - B + O
		new_off: int
		if R.h >= C.h {
			new_off = max(content_y, 0)
		} else {
			new_off = tui.scroll_ensure_visible(O, content_y, R.h, C.h, 0)
		}
		tui.set_scroll(&app.ui, app.msg_content_id, new_off)
		tui.solve(&app.ui)
		O = tui.get_scroll(&app.ui, app.msg_content_id)
		B = tui.get_scroll_base(&app.ui, app.msg_content_id)
	}

	ci.msg_scroll = O
	ci.msg_scroll_base = B
}

build_message :: proc(
	app: ^App,
	ci: ^ChatInfo,
	midx: int,
	is_cursor: bool,
	sticker_clip: tui.Rect,
	content_w: int,
) {
	n := count(&ci.messages)
	msg := get(&ci.messages, midx)

	is_first := msg.forwarded || midx + 1 >= n || !same_group(msg, get(&ci.messages, midx + 1))
	is_last := midx <= 0 || !same_group(msg, get(&ci.messages, midx - 1))
	is_reply := msg.reply_to_msg_id != 0

	bg: UI_Color
	if !ci.autoscroll && is_cursor {
		bg = app.theme.cursor_bg
	} else if _, marked := ci.marked[msg.id]; marked {
		bg = app.theme.selection_bg
	}

	// ── Header row ──
	if is_first {
		name_fg := app.theme.in_name
		if msg.outgoing {name_fg = app.theme.out_name}
		if msg.forwarded {name_fg = app.theme.forwarded_text}
		if !is_cursor && app.focus != .Messages {name_fg = app.theme.text_dim}

		lig := msg.forwarded ? "↻  " : "○  "
		name_text: string
		if msg.forwarded {
			name_text = msg.forward_from_name
		} else {
			who := get_sender_name(app, msg)
			name_text = fmt.tprintf("%s %s", format_time(msg.date), who)
		}
		hdr_seed := fmt.tprintf("hdr_%d", midx)
		if tui.begin_box(&app.ui, hdr_seed, .Horizontal, tui.fixed_h(1)) {
			tui.text(&app.ui, "lig", tui.fixed_w(3), lig, app.theme.ligature, bg)
			tui.text(&app.ui, "name", tui.fill(), name_text, name_fg, bg)
		}
	}

	// ── Reply row ──
	if is_reply {
		reply_who := "Unknown"
		reply_snippet := ""
		if msg.reply_to_content != "" {
			reply_who = msg.reply_to_sender
			reply_snippet = msg.reply_to_content
		} else if rmsg := find_msg_by_id(&ci.messages, msg.reply_to_msg_id); rmsg != nil {
			reply_who = get_sender_name(app, rmsg)
			reply_snippet = rmsg.content
		}
		if nl := strings.index_byte(reply_snippet, '\n'); nl >= 0 {
			reply_snippet = reply_snippet[:nl]
		}
		if reply_snippet == "" {
			reply_snippet = "Unknown message"
		}

		reply_fg := app.theme.in_reply
		if msg.outgoing {
			reply_fg = app.theme.out_reply
		}
		if !is_cursor && app.focus != .Messages {
			reply_fg = app.theme.text_dim
		}

		rpl_lig := is_last ? "╰─ " : "├─ "
		rpl_cnt := fmt.tprintf("↳%s: %s", reply_who, reply_snippet)
		rpl_seed := fmt.tprintf("rpl_%d", midx)
		if tui.begin_box(&app.ui, rpl_seed, .Horizontal, tui.fixed_h(1)) {
			tui.text(&app.ui, "lig", tui.fixed_w(3), rpl_lig, app.theme.ligature, bg)
			tui.text(&app.ui, "txt", tui.fill(), rpl_cnt, reply_fg, bg)
		}
	}

	// ── Content row ──
	content_fg := app.theme.in_text

	if msg.outgoing {content_fg = app.theme.out_text}
	if !is_cursor && app.focus != .Messages {content_fg = app.theme.text_dim}
	if msg.pending {content_fg = app.theme.text_dim}

	// Status marks (first line only)
	edited_mark := " "
	edited_fg := content_fg
	seen_mark := " "
	seen_fg := content_fg

	if msg.edited {
		edited_mark = "✎"
		edited_fg = app.theme.edited_text
	}
	if msg.outgoing {
		if msg.id <= ci.last_read_outbox_msg_id {
			seen_mark = "●"
			seen_fg = app.theme.unread_dot
		} else {
			seen_mark = "○"
			seen_fg = app.theme.status_read
		}
	} else {
		if ci.last_read_inbox_msg_id > 0 && msg.id > ci.last_read_inbox_msg_id {
			seen_mark = "+"
			seen_fg = app.theme.unread_dot
		}
	}

	txt := msg.content != "" ? msg.content : "[non-text message]"
	if msg.media_type != .Text && msg.media_type != .Other {
		if msg.file_id != 0 && (msg.file_local_path == "" || !os.exists(msg.file_local_path)) {
			txt = fmt.tprintf("⬇ %s", txt)
		}
	}
	is_graphic := false
	if msg.media_type == .Sticker {
		if msg.file_local_path != "" {
			is_graphic = true
		} else {
			emoji := msg.content if msg.content != "" else "🖼️"
			txt = fmt.tprintf("[sticker: %s]", emoji)
		}
	}

	content_seed := fmt.tprintf("cnt_%d", midx)
	content_id: tui.UI_ID
	if tui.begin_box(&app.ui, content_seed, .Horizontal, tui.content(), opts = {bg = bg}) {
		content_id = tui.child_id(tui.current_id(&app.ui), "content")
		if tui.begin_box(&app.ui, "lig", .Vertical, tui.fixed_w(3)) {
			if !is_reply {
				tui.text(
					&app.ui,
					"head",
					tui.fixed_h(1),
					is_last ? "╰─ " : "├─ ",
					app.theme.ligature,
					bg,
				)
			}
			tui.text(
				&app.ui,
				"con",
				tui.elastic_w(3),
				is_last ? "   " : "│  ",
				app.theme.ligature,
				bg,
			)
		}
		if is_graphic {
			tui.graphic_leaf(
				&app.ui,
				"img",
				tui.Pane_Size{kind = .Fixed, w = content_w, h = NCSTICKER_ROWS},
				msg.file_local_path,
				sticker_clip,
				bg = bg,
			)
		} else {
			size :=
				msg.expanded ? tui.elastic() : tui.elastic_max(max_h = 4 if tui.was_clamped(&app.ui, content_id) else 5)
			tui.text(&app.ui, "content", size, txt, content_fg, bg)
		}
		tui.text(&app.ui, "e", tui.fixed_w(1), edited_mark, edited_fg, bg)
		tui.text(&app.ui, "s", tui.fixed_w(1), seen_mark, seen_fg, bg)
		content_id = tui.child_id(tui.current_id(&app.ui), "content")
	}
	if !msg.expanded && tui.was_clamped(&app.ui, content_id) {
		content_seed := fmt.tprintf("hellip_%d", midx)
		if tui.begin_box(&app.ui, content_seed, .Horizontal, tui.fixed_h(1)) {
			tui.text(&app.ui, "l", tui.fixed_w(3), "~  ", app.theme.ligature, bg)
			tui.text(&app.ui, "s", tui.fill(), "...", app.theme.text_dim, bg)
		}
	}
}
