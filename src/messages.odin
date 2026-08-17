package main

import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:unicode/utf8"

import tui "tui_layout"

import nc "notcurses"
import "tdlib"

NCSTICKER_ROWS :: 5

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
		push_notification(app, "Input box opened")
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
			// Scroll toward newer — load more if near the newest loaded message.
			// Requesting from (newest + 1) with a negative offset makes TDLib
			// resolve newer messages from its DB/server; it returns an empty
			// page once the true end of history is reached.
			if cursor_idx - 1 == 0 &&
			   !ci.bot_loaded &&
			   !history_request_pending(app, ci.id, .Newer) {
				send_history_request(app, ci.id, 31, ci.messages[0].id, -30, .Newer)
			}
		}
		return true
	case 'k', nc.NCKEY_UP:
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < len(ci.messages) - 1 {
			ci.msg_cursor_id = ci.messages[cursor_idx + 1].id
			mark_cursor_seen(app, ci)
			// Scroll toward older — load more if near bottom of viewport.
			// Requesting from (oldest - 1) creates a cache gap that TDLib
			// resolves from its message DB / the server.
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

// count_message_rows iterates messages in the visible window and builds
// ci.msg_row_map (row index → message index), returning the total number of
// display cells.  Each text row = 1 cell; sticker = NCSTICKER_ROWS cells.
count_message_rows :: proc(app: ^App, ci: ^ChatInfo, content_w: int) -> int {
	clear(&ci.msg_row_map)
	msgs := ci.messages
	count := len(msgs)
	if count == 0 {return 0}
	cursor_idx := get_cursor_idx(ci)
	MAX_WIN_MSGS :: 300
	half := MAX_WIN_MSGS / 2
	from := min(cursor_idx + half, count - 1)
	to := max(cursor_idx - half, 0)

	total := 0
	for midx := from; midx >= to; midx -= 1 {
		msg := &msgs[midx]

		is_first := midx + 1 >= count || !same_group(msg, &msgs[midx + 1])
		if msg.forwarded {is_first = true}

		if is_first {
			append(&ci.msg_row_map, int(midx))
			total += 1
		}
		if msg.reply_to_msg_id != 0 {
			append(&ci.msg_row_map, int(midx))
			total += 1
		}

		if msg.media_type == .Sticker {
			for ri in 0 ..< NCSTICKER_ROWS {
				append(&ci.msg_row_map, int(midx))
			}
			total += NCSTICKER_ROWS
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
			for wi in 0 ..< len(wrapped) {
				append(&ci.msg_row_map, int(midx))
			}
			total += len(wrapped)
		}
	}
	return total
}

anchor_row_for :: proc(anchor_id: i64, ci: ^ChatInfo) -> int {
	anchor_idx := -1
	for i in 0 ..< len(ci.messages) {
		if ci.messages[i].id == anchor_id {
			anchor_idx = i
			break
		}
	}
	if anchor_idx < 0 {return -1}
	for ri in 0 ..< len(ci.msg_row_map) {
		if ci.msg_row_map[ri] == anchor_idx do return ri
	}
	return -1
}

build_messages :: proc(app: ^App) {
	if tui.begin_box(&app.ui, "msg_header", .Vertical, tui.fixed_h(1)) {
		node := tui.current_node(&app.ui)
		node.style.fg = app.theme.text_secondary
		node.style.fill_char = '─'
		if app.focus == .Messages {
			node.style.text = "Messages ◀"
			node.style.text_style = {.Bold}
			node.style.fg = app.theme.accent
		} else {
			node.style.text = "Messages"
		}
		tui.end_box(&app.ui)
	}

	if app.active_idx < 0 {
		if tui.begin_box(&app.ui, "msg_content", .Vertical, tui.fill()) {
			node := tui.current_node(&app.ui)
			node.scroll.vertical = true
			node.scroll.align = .Bottom
			node.style.text = "Select a chat"
			node.style.fg = app.theme.text_dim
			node.style.align = .Center
			node.style.valign = .Middle
			tui.end_box(&app.ui)
		}
		return
	}

	if tui.begin_box(&app.ui, "msg_content", .Vertical, tui.fill()) {
		node := tui.current_node(&app.ui)
		node.scroll.vertical = true
		node.scroll.align = .Bottom
		ci := &app.chats[app.active_idx]
		if len(ci.messages) == 0 {
			node.style.text = "No messages"
			node.style.fg = app.theme.text_dim
			node.style.align = .Center
			node.style.valign = .Middle
		}
		tui.end_box(&app.ui)
	}

	// Input box — only create when typing
	if !app.editor.waiting && app.input_box.is_typing {
		if tui.begin_box(&app.ui, "msg_input", .Vertical, tui.content()) {
			// Context bar (reply or edit)
			if app.input_box.editing_msg_id != 0 || app.input_box.reply_target.msg_id != 0 {
				if tui.begin_box(&app.ui, "input_ctx", .Horizontal, tui.fixed_h(1)) {
					node := tui.current_node(&app.ui)
					node.style.fg = app.theme.accent
					node.style.bg = app.theme.input_bg
					if app.input_box.editing_msg_id != 0 {
						node.style.text = "─ Editing message..."
					} else if app.input_box.reply_target.msg_id != 0 {
						avail_w := max(app.cached_root_width - 25, 40)
						max_vis_w := max(avail_w - 8, 1)
						snippet := grapheme_truncate(app.input_box.reply_target.snippet, max_vis_w)
						node.style.text = fmt.tprintf(
							"─  ↳%s: %s",
							app.input_box.reply_target.sender,
							snippet,
						)
					}
					tui.end_box(&app.ui)
				}
			}
			// Input text — scroll container sized by its wrapped lines
			if tui.begin_box(
				&app.ui,
				"input_text",
				.Vertical,
				tui.fit_text(MAX_INPUT_VISIBLE_LINES),
			) {
				input_box_content(app)
				tui.end_box(&app.ui)
			}
			tui.end_box(&app.ui)
		}
	}
}

// msg_content_content re-enters the msg_content scroll container (pass B),
// computes the scroll offset from the previous frame's anchor state, and
// emits tree nodes directly: horizontal boxes for text rows (with status marks),
// graphic leaves for stickers, plain text for headers and replies.
msg_content_content :: proc(app: ^App) {
	r := tui.get_node_rect_by_path(&app.ui, {"body", "messages", "msg_content"})
	if r.w == 0 {return}
	if app.active_idx < 0 {return}

	avail_w := r.w
	msg_rows := r.h
	if avail_w < 10 {return}

	ci := &app.chats[app.active_idx]
	msgs := ci.messages
	count := len(msgs)

	content_w := min(avail_w - 4, 100)
	if content_w < 1 {content_w = 1}

	// ── Counting pass ──
	row_count := count_message_rows(app, ci, content_w)
	if row_count == 0 {return}

	max_off := max(row_count - msg_rows, 0)

	// Recompute the scroll offset from the previous frame's state so that
	// newly loaded messages don't yank the viewport.
	if ci.scroll_at_bottom {
		ci.msg_scroll = max_off
	} else if ci.scroll_anchor_valid && ci.scroll_anchor_id != 0 {
		if ar := anchor_row_for(ci.scroll_anchor_id, ci); ar >= 0 {
			ci.msg_scroll = ar + ci.scroll_anchor_dy
		}
	}
	if ci.msg_scroll < 0 || ci.msg_scroll > max_off {
		ci.msg_scroll = max_off
	}

	cursor_idx := get_cursor_idx(ci)
	cursor_row := -1
	for ri in 0 ..< len(ci.msg_row_map) {
		if ci.msg_row_map[ri] == cursor_idx {
			cursor_row = ri
			break
		}
	}
	cursor_moved := ci.msg_cursor_id != ci.prev_cursor_id
	if cursor_row >= 0 && (cursor_moved || !ci.scroll_anchor_valid) {
		msg_h := 1
		for ri := cursor_row + 1; ri < len(ci.msg_row_map); ri += 1 {
			if ci.msg_row_map[ri] != ci.msg_row_map[cursor_row] {break}
			msg_h += 1
		}
		ci.msg_scroll = tui.scroll_ensure_visible(ci.msg_scroll, cursor_row, msg_h, msg_rows, 3)
		if ci.msg_scroll > max_off {ci.msg_scroll = max_off}
		if ci.msg_scroll < 0 {ci.msg_scroll = 0}
	}

	// Record scroll state for the next frame.
	ci.prev_cursor_id = ci.msg_cursor_id
	ci.scroll_at_bottom = ci.msg_scroll == max_off
	ci.scroll_anchor_valid = false
	if !ci.scroll_at_bottom {
		top_row := ci.msg_scroll
		if top_row >= 0 && top_row < len(ci.msg_row_map) {
			midx := ci.msg_row_map[top_row]
			if midx >= 0 && midx < len(ci.messages) {
				ci.scroll_anchor_id = ci.messages[midx].id
				dy := 0
				for rr := top_row - 1; rr >= 0 && ci.msg_row_map[rr] == midx; rr -= 1 {
					dy += 1
				}
				ci.scroll_anchor_dy = dy
				ci.scroll_anchor_valid = true
			}
		}
	}

	// ── Emit pass ──
	id := tui.begin_scroll(&app.ui, {"body", "messages", "msg_content"})
	if id == 0 {return}
	defer tui.end_scroll(&app.ui)

	tui.current_node(&app.ui).style.text = ""
	tui.set_scroll(&app.ui, id, ci.msg_scroll)

	sticker_clip := r
	sticker_clip.h = max(r.h - 1, 0)

	MAX_WIN_MSGS :: 300
	half := MAX_WIN_MSGS / 2
	from := min(cursor_idx + half, count - 1)
	to := max(cursor_idx - half, 0)

	for midx := from; midx >= to; midx -= 1 {
		msg := &msgs[midx]

		is_first := midx + 1 >= count || !same_group(msg, &msgs[midx + 1])
		is_last := midx <= 0 || !same_group(msg, &msgs[midx - 1])
		if msg.forwarded {is_first = true}

		is_cursor := midx == cursor_idx
		bg := UI_Color{}
		if is_cursor {bg = app.theme.cursor_bg}

		// ── Header row ──
		if is_first {
			header_text: string
			if msg.forwarded {
				header_text = fmt.tprintf("↻  %s", msg.forward_from_name)
			} else {
				who := get_sender_name(app, msg)
				header_text = fmt.tprintf("○  %s %s", format_time(msg.date), who)
			}
			fg := app.theme.in_name
			if msg.outgoing {
				fg = app.theme.out_name
			}
			if msg.forwarded {
				fg = app.theme.forwarded_text
			}
			if !is_cursor && app.focus != .Messages {
				fg = app.theme.text_dim
			}
			tui.text(&app.ui, fmt.tprintf("hdr_%d", midx), tui.fixed_h(1), header_text, fg, bg)
		}

		// ── Reply row ──
		if msg.reply_to_msg_id != 0 {
			reply_who := "Unknown"
			reply_snippet := ""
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
			fg := app.theme.in_reply
			if msg.outgoing {fg = app.theme.out_reply}
			if !is_cursor && app.focus != .Messages {
				fg = app.theme.text_dim
			}
			tui.text(
				&app.ui,
				fmt.tprintf("rpl_%d", midx),
				tui.fixed_h(1),
				fmt.tprintf("│  ↱%s: %s", reply_who, reply_snippet),
				fg,
				bg,
			)
		}

		// ── Sticker ──
		if msg.media_type == .Sticker {
			emoji := msg.content
			if emoji == "" {emoji = "🖼️"}
			if msg.file_local_path != "" {
				tui.graphic_leaf(
					&app.ui,
					fmt.tprintf("stk_%d", midx),
					tui.Pane_Size{.Fixed, content_w, NCSTICKER_ROWS},
					msg.file_local_path,
					sticker_clip,
				)
				// Add NCSTICKER_ROWS-1 empty entries to msg_row_map so the
				// counting pass and emit pass stay in sync — the counting
				// pass already added them.
			} else {
				for ri in 1 ..= NCSTICKER_ROWS {
					prefix: string
					if ri == 1 {
						if is_last {prefix = "╰─ "} else {prefix = "├─ "}
					} else {
						if is_last {prefix = "   "} else {prefix = "│  "}
					}
					fg := app.theme.in_text
					if msg.outgoing {fg = app.theme.out_text}
					if !is_cursor && app.focus != .Messages {
						fg = app.theme.text_dim
					}
					tui.text(
						&app.ui,
						fmt.tprintf("stk_%d_%d", midx, ri),
						tui.fixed_h(1),
						fmt.tprintf("%s [%s]", prefix, emoji if ri != 1 else "sticker"),
						fg,
						bg,
					)
				}
			}
		} else {
			// ── Text message ──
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

				fg := app.theme.in_text
				if msg.outgoing {
					fg = app.theme.out_text
				}
				if !is_cursor && app.focus != .Messages {
					fg = app.theme.text_dim
				}
				if msg.pending {
					fg = app.theme.text_dim
				}

				clipped := fmt.tprintf("%s%s", prefix, wrapped[wi])
				if avail_w >= 1 {
					clipped = grapheme_truncate(clipped, avail_w)
				}

				// Status marks (first line only)
				edited_mark := " "
				edited_fg := fg
				seen_mark := " "
				seen_fg := fg
				if wi == 0 {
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
				}

				row_seed := fmt.tprintf("row_%d_%d", midx, wi)
				if tui.begin_box(&app.ui, row_seed, .Horizontal, tui.fixed_h(1)) {
					tui.text(&app.ui, "t", tui.fill(), clipped, fg, bg)
					tui.text(&app.ui, "e", tui.fixed_w(1), edited_mark, edited_fg, bg)
					tui.text(&app.ui, "s", tui.fixed_w(1), seen_mark, seen_fg, bg)
					tui.end_box(&app.ui)
				}
			}
		}
	}
}
