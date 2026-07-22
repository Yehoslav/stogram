package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"

import nc "notcurses"
import "tdlib"

DisplayRow :: struct {
	text:        string,
	curs:        bool,
	head:        bool,
	mine:        bool,
	reply:       bool,
	sticker:     int,
	msg_idx:     int,
	status:      string,
	edited_mark: string,
	seen_mark:   string,
	forwarded:   bool,
}

NCSTICKER_ROWS :: 5

input_box_measure :: proc(data: any) -> int {
	app := data.(^App)
	return input_box_height(&app.input_box, app.input_box_width, app.editor.waiting)
}

mark_cursor_seen :: proc(app: ^App, ci: ^ChatInfo) {
	if ci.msg_cursor_id == 0 {return}
	msg_idx := -1
	for i in 0 ..< len(ci.messages) {
		if ci.messages[i].id == ci.msg_cursor_id {
			msg_idx = i
			break
		}
	}
	if msg_idx < 0 {return}
	msg := ci.messages[msg_idx]
	if msg.outgoing {return}
	if ci.last_read_inbox_msg_id > 0 && msg.id <= ci.last_read_inbox_msg_id {return}
	tdlib.send(app.td, tdlib.view_messages(app.active_chat, {msg.id}))
}

update_messages :: proc(app: ^App, key: rune) -> bool {
	if app.focus != .Messages || app.active_idx < 0 {return false}
	ci := &app.chats[app.active_idx]
	switch key {
	case 'h', nc.NCKEY_LEFT:
		app.focus = .Chats
		return true
	case 'r':
		if app.editor.waiting {return true}
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
			msg := &ci.messages[cursor_idx]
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
		return true
	case 'e':
		if app.editor.waiting {return true}
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
			msg := &ci.messages[cursor_idx]
			app.input_box.editing_msg_id = msg.id
			input_box_clear(&app.input_box)
			input_box_add_text(&app.input_box, msg.content)
			app.input_box.is_typing = true
		}
		return true
	case 'E':
		launch_editor(app)
		return true
	case 'I':
		app.show_chat_info = !app.show_chat_info
		return true
	case 'y':
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
			text := ci.messages[cursor_idx].content
			if len(text) > 0 {
				r, w, err := os.pipe()
				if err == nil {
					_, _ = os.write(w, transmute([]byte)text)
					os.close(w)
					_, _ = os.process_start(os.Process_Desc{command = {"wl-copy"}, stdin = r})
					os.close(r)
				}
			}
		}
		return true
	case 'j', nc.NCKEY_DOWN:
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx > 0 {
			ci.msg_cursor_id = ci.messages[cursor_idx - 1].id
			mark_cursor_seen(app, ci)
		}
		return true
	case 'k', nc.NCKEY_UP:
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < len(ci.messages) - 1 {
			ci.msg_cursor_id = ci.messages[cursor_idx + 1].id
			mark_cursor_seen(app, ci)
			// Scroll toward older — load more if near bottom of viewport
			if cursor_idx + 1 == len(ci.messages) - 1 &&
			   !ci.top_loaded &&
			   !history_request_pending(app, ci.id, .Older) {
				send_history_request(
					app,
					ci.id,
					50,
					ci.messages[len(ci.messages) - 1].id,
					0,
					.Older,
				)
			}
		}
		return true
	case 'g':
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
			msg := &ci.messages[cursor_idx]
			if msg.reply_to_msg_id != 0 {
				// Jump to replied-to message
				found := false
				for m in ci.messages {
					if m.id == msg.reply_to_msg_id {
						ci.msg_cursor_id = msg.reply_to_msg_id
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
		if len(ci.messages) > 0 {
			ci.msg_cursor_id = ci.messages[0].id
		}
		if !ci.bot_loaded && !history_request_pending(app, ci.id, .Initial) {
			send_history_request(app, ci.id, 50, 0, 0, .Initial)
			push_notification(app, "Loading newest messages...")
		}
		return true
	case nc.NCKEY_ENTER, 10, 13:
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
			msg := &ci.messages[cursor_idx]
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

build_display_rows :: proc(
	app: ^App,
	ci: ^ChatInfo,
	content_w: int,
) -> (
	disp_rows: #soa[dynamic]DisplayRow,
) {
	msgs := ci.messages
	count := len(msgs)
	if count == 0 {return}
	cursor_idx := get_cursor_idx(ci)
	MAX_WIN_MSGS :: 300
	half := MAX_WIN_MSGS / 2
	from := min(cursor_idx + half, count - 1)
	to := max(cursor_idx - half, 0)

	for midx := from; midx >= to; midx -= 1 {
		msg := &msgs[midx]

		is_first := midx + 1 >= count || !same_group(msg, &msgs[midx + 1])
		is_last := midx <= 0 || !same_group(msg, &msgs[midx - 1])

		// Forwarded header — always breaks group
		if msg.forwarded {
			is_first = true
		}

		if is_first {
			// Status badge for header
			header_text: string
			if msg.forwarded {
				header_text = fmt.tprintf("↻  %s", msg.forward_from_name)
			} else {
				who := get_sender_name(app, msg)
				header_text = fmt.tprintf("○  %s %s", format_time(msg.date), who)
			}


			append(
				&disp_rows,
				DisplayRow {
					text = header_text,
					curs = midx == cursor_idx,
					head = true,
					mine = msg.outgoing,
					forwarded = msg.forwarded,
					msg_idx = int(midx),
				},
			)
		}

		if msg.reply_to_msg_id != 0 {
			reply_who := "Unknown"
			reply_snippet := ""
			// Try embedded reply info first (single-message fetch), then
			// fall back to searching the loaded messages array.
			if msg.reply_to_content != "" {
				reply_who = msg.reply_to_sender
				reply_snippet = msg.reply_to_content
			} else if rmsg := find_msg_by_id(msgs, msg.reply_to_msg_id); rmsg != nil {
				reply_who = get_sender_name(app, rmsg)
				reply_snippet = rmsg.content
			}
			if nl := strings.index_byte(reply_snippet, '\n'); nl >= 0 {
				reply_snippet = reply_snippet[:nl]
			}
			if reply_snippet == "" {reply_snippet = "Unknown message"}
			append(
				&disp_rows,
				DisplayRow {
					text = fmt.tprintf("│  ↳%s: %s", reply_who, reply_snippet),
					curs = midx == cursor_idx,
					mine = msg.outgoing,
					reply = true,
					msg_idx = int(midx),
				},
			)
		}

		if msg.media_type == .Sticker {
			emoji := msg.content
			if emoji == "" {emoji = "🖼️"}
			for ri in 1 ..= NCSTICKER_ROWS {
				prefix: string
				if ri == 1 {
					if is_last {prefix = "╰─ "} else {prefix = "├─ "}
				} else {
					if is_last {prefix = "   "} else {prefix = "│  "}
				}
				append(
					&disp_rows,
					DisplayRow {
						text = fmt.tprintf("%s [%s]", prefix, emoji if ri != 1 else "sticker"),
						curs = midx == cursor_idx,
						mine = msg.outgoing,
						sticker = ri,
						msg_idx = int(midx),
					},
				)
			}
		} else {
			txt := msg.content
			if txt == "" {txt = "[non-text message]"}
			if msg.media_type != .Text && msg.media_type != .Other {
				if msg.file_id != 0 &&
				   (msg.file_local_path == "" || !os.exists(msg.file_local_path)) {
					txt = fmt.tprintf("⬇ %s", txt)
				}
			}

			wrapped := wrap_text(txt, content_w - 2)

			for wi := 0; wi < len(wrapped); wi += 1 {
				prefix: string
				if wi == 0 {
					if is_last {prefix = "╰─ "} else {prefix = "├─ "}
				} else {
					if is_last {prefix = "   "} else {prefix = "│  "}
				}

				// Compute per-message status marks
				edited_mark := ""
				seen_mark := ""
				if wi == 0 {
					if msg.edited {edited_mark = "✎"}
					if msg.outgoing {
						if msg.id <= ci.last_read_outbox_msg_id {
							seen_mark = "●"
						} else {
							seen_mark = "○"
						}
					} else {
						if ci.last_read_inbox_msg_id > 0 && msg.id > ci.last_read_inbox_msg_id {
							seen_mark = "+"
						}
					}
				}

				append(
					&disp_rows,
					DisplayRow {
						text = fmt.tprintf("%s%s", prefix, wrapped[wi]),
						curs = midx == cursor_idx,
						mine = msg.outgoing,
						edited_mark = edited_mark,
						seen_mark = seen_mark,
						msg_idx = int(midx),
					},
				)
			}
		}
	}

	return
}

draw_messages :: proc(app: ^App, header_r, content_r, input_r: Rect) {
	r := content_r
	app.input_box_width = r.w

	if app.active_idx < 0 {
		set_fg(app.pl, GRAY_DIM)
		nc.putstr_yx(
			app.pl,
			r.y + r.h / 2,
			r.x + 4,
			"Select a chat",
		)
		reset_fg(app.pl)
		return
	}

	for p in app.sticker_planes {
		nc.plane_destroy(p)
	}
	clear(&app.sticker_planes)

	msg_x := r.x
	avail_w := r.w
	msg_rows := r.h
	if avail_w < 10 do return

	set_fg(app.pl, GRAY)
	if app.focus == .Messages {
		nc.putstr_yx(app.pl, header_r.y, header_r.x, "Messages ◀")
		set_fg(app.pl, CYAN)
	} else {
		nc.putstr_yx(app.pl, header_r.y, header_r.x, "Messages")
	}
	for x in header_r.x + 20 ..< header_r.x + header_r.w {
		nc.putstr_yx(app.pl, header_r.y, x, "─")
	}
	reset_fg(app.pl)

	ci := &app.chats[app.active_idx]
	msgs := ci.messages
	count := len(msgs)
	if count == 0 {
		set_fg(app.pl, GRAY_DIM)
		nc.putstr_yx(app.pl, r.y + r.h / 2, msg_x, "No messages")
		reset_fg(app.pl)
		return
	}

	// draw input box component
	if input_r.h > 0 {
		chat_name := "Unknown"
		for c in app.chats {
			if c.id == app.editor.chat_id {chat_name = c.title; break}
		}
		input_box_draw(
			&app.input_box,
			app.pl,
			input_r,
			input_r.w,
			app.editor.waiting,
			chat_name,
		)
	}

	content_w := min(avail_w - 4, 100)
	if content_w < 1 {content_w = 1}

	disp_rows := build_display_rows(app, ci, content_w)
	defer delete(disp_rows)
	if len(disp_rows) == 0 {return}

	sv: ScrollView
	if ci.msg_scroll < 0 || ci.msg_scroll > max(0, len(disp_rows) - msg_rows) {
		ci.msg_scroll = max(len(disp_rows) - msg_rows, 0)
	}
	sv.offset = ci.msg_scroll
	sv.avail_height = msg_rows

	// Compute full height of the cursor message so scroll keeps it entirely visible
	cursor_idx := get_cursor_idx(ci)
	cursor_row := -1
	for ri in 0 ..< len(disp_rows) {
		if disp_rows[ri].msg_idx == cursor_idx {
			cursor_row = ri
			break
		}
	}
	if cursor_row >= 0 {
		msg_h := 1
		for ri := cursor_row + 1; ri < len(disp_rows); ri += 1 {
			if disp_rows[ri].msg_idx != disp_rows[cursor_row].msg_idx {break}
			msg_h += 1
		}
		scroll_ensure_visible(&sv, cursor_row, msg_h, 3)
	}
	max_off := max(len(disp_rows) - msg_rows, 0)
	if sv.offset > max_off {sv.offset = max_off}
	if sv.offset < 0 {sv.offset = 0}
	ci.msg_scroll = sv.offset

	// Pass 1: measure — compute base_y for bottom alignment
	scroll_begin(&sv, msg_rows, .Bottom)
	for ri in 0 ..< len(disp_rows) {scroll_item(&sv, 1)}
	scroll_end(&sv)

	// Pass 2: render — draw with correct base_y
	scroll_render(&sv)

	DrawStickerJob :: struct {
		y, midx: int,
	}
	sticker_jobs := make([dynamic]DrawStickerJob)
	defer delete(sticker_jobs)
	for ri in 0 ..< len(disp_rows) {
		if y := scroll_item(&sv, 1); y >= 0 {
			row := disp_rows[ri]
			ty := y + r.y
			txt := row.text

			n := 0
			clipped := txt
			for _, off in txt {
				if n >= avail_w - 1 {
					clipped = fmt.tprintf("%s…", txt[:off])
					break
				}
				n += 1
			}

			if row.curs {
				set_bg(app.pl, CURSOR_BG)
			}
			if row.reply {
				if row.mine {
					set_fg(app.pl, OUT_REPLY)
				} else {
					set_fg(app.pl, IN_REPLY)
				}
			} else if row.forwarded {
				set_fg(app.pl, FORWARD_TEXT)
			} else if row.head {
				if row.mine {
					set_fg(app.pl, OUT_NAME)
				} else {
					set_fg(app.pl, IN_NAME)
				}
			} else {
				if row.mine {
					set_fg(app.pl, OUT_TEXT)
				} else {
					set_fg(app.pl, IN_TEXT)
				}
				if app.focus != .Messages {
					set_fg(app.pl, STATUS_GRAY)
				}
			}
			if row.msg_idx >= 0 && msgs[row.msg_idx].pending {
				set_fg(app.pl, GRAY_DIM)
			}

			if row.curs {
				nc.putstr_yx(app.pl, ty, msg_x, fmt.tprintf("%*s", avail_w, " "))
			}
			nc.putstr_yx(app.pl, ty, msg_x, clipped)

			// Draw status marks in dedicated right columns
			if len(row.edited_mark) > 0 || len(row.seen_mark) > 0 {
				edit_x := msg_x + avail_w - 2
				seen_x := msg_x + avail_w - 1
				if len(row.edited_mark) > 0 {
					set_fg(app.pl, EDITED_TEXT)
					nc.putstr_yx(app.pl, ty, edit_x, row.edited_mark)
				}
				if len(row.seen_mark) > 0 {
					if row.seen_mark == "●" {
						set_fg(app.pl, UNREAD_DOT)
					} else if row.seen_mark == "○" {
						set_fg(app.pl, STATUS_READ)
					} else {
						set_fg(app.pl, UNREAD_DOT)
					}
					nc.putstr_yx(app.pl, ty, seen_x, row.seen_mark)
				}
				reset_fg(app.pl)
			}
			if row.curs {
				reset_bg(app.pl)
			}

			if row.sticker == 1 && row.msg_idx >= 0 {
				append(&sticker_jobs, DrawStickerJob{ty, row.msg_idx})
			}
		}
	}

	// Render stickers
	has_pixel := nc.can_pixel(app.ncs)

	for job in sticker_jobs {
		if job.y + 1 + NCSTICKER_ROWS > r.y + r.h {continue}
		msg := &msgs[job.midx]
		if msg.file_local_path == "" {continue}
		if !os.exists(msg.file_local_path) {continue}
		v, v_ok := nc.visual_from_file(msg.file_local_path)
		if !v_ok {continue}

		child := nc.plane_create(
			app.pl,
			&nc.NcplaneOptions {
				y = c.int(job.y),
				x = c.int(msg_x + 3),
				rows = c.uint(NCSTICKER_ROWS),
				cols = c.uint(content_w),
			},
		)
		if child != nil {
			vopts: nc.NcvisualOptions
			if has_pixel {
				vopts = nc.NcvisualOptions {
					n       = child,
					scaling = c.int(nc.Ncscale.Scale),
					blitter = c.int(nc.Ncblitter.Pixel),
					flags   = u64(nc.NcvisualOption.NoDegrade),
				}
			} else {
				vopts = nc.NcvisualOptions {
					n       = child,
					scaling = c.int(nc.Ncscale.Scale),
					blitter = c.int(nc.Ncblitter.Default),
				}
			}
			nc.visual_blit(app.ncs, v, &vopts)
			append(&app.sticker_planes, child)
		}
		nc.visual_destroy(v)
	}
}
