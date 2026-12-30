package main

import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:unicode/utf8"

import tui "tui_layout"

import "tdlib"

NCSTICKER_ROWS :: 5
NCMEDIA_PREVIEW_ROWS :: 10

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
				chat_w := chat_list_reserved_width(app)
				if !is_narrow_layout(app) {
					if chats_r, ok := tui.query_rect(
						&app.ui,
						tui.path_to_id(&app.ui, {"body", "chats"}),
					); ok {
						chat_w = chats_r.w
					}
				}
				chat_info_w := chat_info_reserved_width(app)
				if !is_narrow_layout(app) && app.show_chat_info {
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

		// Input box — visible while composing, editing, waiting on the
		// external editor, or waiting for the attachment picker.
		typing_here := input_box_active(app)
		in_editor := app.editor.waiting && app.editor.chat_id == app.active_chat
		in_attach := app.attach.waiting && app.attach.chat_id == app.active_chat
		if in_editor || in_attach || typing_here {
			if tui.begin_box(&app.ui, "msg_input", .Horizontal, tui.content()) {
				rail_fg := app.focus == .Messages ? app.theme.accent : app.theme.accent_dim
				if in_editor || (in_attach && !typing_here) {
					rail_fg = app.theme.accent_dim
				}
				if tui.begin_box(
					&app.ui,
					"input_rail",
					.Vertical,
					tui.fixed_w(INPUT_RAIL_WIDTH),
					opts = {fill_char = '▌', fg = rail_fg, bg = app.theme.input_bg},
				) {}
				if tui.begin_box(
					&app.ui,
					"input_body",
					.Vertical,
					tui.elastic(),
					opts = {bg = app.theme.input_bg},
				) {
				edit_id: i64
				reply: ReplyTarget
				if in_editor {
					edit_id = app.editor.editing_msg_id
					reply = app.editor.reply_target
				} else if typing_here {
					edit_id = app.input_box.editing_msg_id
					reply = app.input_box.reply_target
				}
				// Context bar (reply or edit)
				if edit_id != 0 || reply.msg_id != 0 {
					if tui.begin_box(
						&app.ui,
						"input_ctx",
						.Horizontal,
						tui.fixed_h(1),
						opts = {fg = app.theme.input_context, bg = app.theme.input_bg},
					) {
						if edit_id != 0 {
							tui.text(
								&app.ui,
								"ctx",
								tui.fill(),
								in_editor ? "  ✎ Editing message (external editor)" : "  ✎ Editing message",
								app.theme.input_context,
								app.theme.input_bg,
							)
						} else if reply.msg_id != 0 {
							chat_w := chat_list_reserved_width(app)
							if !is_narrow_layout(app) {
								if chats_r, ok := tui.query_rect(
									&app.ui,
									tui.path_to_id(&app.ui, {"body", "chats"}),
								); ok {
									chat_w = chats_r.w
								}
							}
							avail_w := max(app.cached_root_width - chat_w, 40)
							max_vis_w := max(avail_w - 8, 1)
							snippet := grapheme_truncate(reply.snippet, max_vis_w)
							reply_line := fmt.tprintf(
								"  ↳ Reply · %s: %s",
								reply.sender,
								snippet,
							)
							tui.text(
								&app.ui,
								"ctx",
								tui.fill(),
								reply_line,
								app.theme.input_context,
								app.theme.input_bg,
							)
						}
					}
				}
				// Attachment indicator bar (while typing, keep the picker
				// indicator above the editable input; direct mode uses the
				// main hint line below instead).
				if in_attach && typing_here {
					picker := app.attach.picker_name != "" ? app.attach.picker_name : "file picker"
					if tui.begin_box(
						&app.ui,
						"attach_wait",
						.Horizontal,
						tui.fixed_h(1),
						opts = {fg = app.theme.input_context, bg = app.theme.input_bg},
					) {
						tui.text(
							&app.ui,
							"attach_wait_txt",
							tui.fill(),
							fmt.tprintf("  📎 Waiting for attachment selection (%s)…", picker),
							app.theme.input_context,
							app.theme.input_bg,
						)
					}
				}
				if len(app.attach.files) > 0 {
					if tui.begin_box(
						&app.ui,
						"attach_ctx",
						.Horizontal,
						tui.fixed_h(1),
						opts = {fg = app.theme.input_context, bg = app.theme.input_bg},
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
							"  📎 %d attached: %s",
							len(app.attach.files),
							snippet,
						)
						tui.text(
							&app.ui,
							"attach",
							tui.fill(),
							line,
							app.theme.input_context,
							app.theme.input_bg,
						)
					}
				}
				if in_editor {
					editor_name := app.editor.name != "" ? app.editor.name : "editor"
					if tui.begin_box(
						&app.ui,
						"input_editor",
						.Horizontal,
						tui.fixed_h(1),
						opts = {bg = app.theme.input_bg},
					) {
						tui.text(
							&app.ui,
							"prefix",
							tui.fixed_w(INPUT_PREFIX_WIDTH),
							" > ",
							app.theme.accent_dim,
							app.theme.input_bg,
						)
						tui.text(
							&app.ui,
							"txt",
							tui.fill(),
							fmt.tprintf(
								"Content is in external editor (%s) — waiting…",
								editor_name,
							),
							app.theme.text_secondary,
							app.theme.input_bg,
						)
					}
				} else if in_attach && !typing_here {
					picker := app.attach.picker_name != "" ? app.attach.picker_name : "file picker"
					if tui.begin_box(
						&app.ui,
						"input_attach_wait",
						.Horizontal,
						tui.fixed_h(1),
						opts = {bg = app.theme.input_bg},
					) {
						tui.text(
							&app.ui,
							"prefix",
							tui.fixed_w(INPUT_PREFIX_WIDTH),
							" > ",
							app.theme.accent_dim,
							app.theme.input_bg,
						)
						tui.text(
							&app.ui,
							"txt",
							tui.fill(),
							fmt.tprintf(
								"Waiting for attachment selection (%s)…",
								picker,
							),
							app.theme.text_secondary,
							app.theme.input_bg,
						)
					}
				} else {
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
					chat_w := chat_list_reserved_width(app)
					if !is_narrow_layout(app) {
						if chats_r, ok := tui.query_rect(
							&app.ui,
							tui.path_to_id(&app.ui, {"body", "chats"}),
						); ok {
							chat_w = chats_r.w
						}
					}
					chat_info_w := chat_info_reserved_width(app)
					if !is_narrow_layout(app) && app.show_chat_info {
						if ci_r, ok := tui.query_rect(
							&app.ui,
							tui.path_to_id(&app.ui, {"body", "chat_info"}),
						); ok {
							chat_info_w = ci_r.w
						}
					}
					input_line_w := max(
						app.cached_root_width - chat_w - chat_info_w - INPUT_CHROME_WIDTH,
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
							fg             = app.theme.input_fg,
							bg             = app.theme.input_bg,
							cursor_fg      = app.theme.input_cursor_fg,
							cursor_bg      = app.theme.input_cursor_bg,
							prefix         = " > ",
							cont_prefix    = " · ",
							prefix_fg      = app.theme.accent,
							cont_prefix_fg = app.theme.accent_dim,
							placeholder    = "Type a message…",
							placeholder_fg = app.theme.text_dim,
						},
					)
				}
				}
				// Composer metadata/hint line, inside the input panel.
				if tui.begin_box(
					&app.ui,
					"input_meta",
					.Horizontal,
					tui.fixed_h(1),
					opts = {bg = app.theme.input_bg},
				) {
					label := "Compose"
					if in_editor {
						label = "Editor"
					} else if in_attach {
						label = "Attach"
					} else if app.input_box.editing_msg_id != 0 {
						label = "Edit"
					} else if app.input_box.reply_target.msg_id != 0 {
						label = "Reply"
					}
					tui.text(
						&app.ui,
						"meta_label",
						tui.fixed_w(9),
						fmt.tprintf(" %-7s", label),
						app.theme.accent,
						app.theme.input_bg,
					)
					hint_line := "· Alt+h help · Alt+e editor · Alt+a attach"
					if in_editor {
						hint_line = "· content is in the external editor — close it to return to chat"
					} else if in_attach {
						picker := app.attach.picker_name != "" ? app.attach.picker_name : "file picker"
						if typing_here {
							hint_line = fmt.tprintf(
								"· waiting for %s · Alt+h help",
								picker,
							)
						} else {
							hint_line = fmt.tprintf(
								"· waiting for %s — close it to return to chat",
								picker,
							)
						}
					}
					tui.text(
						&app.ui,
						"meta_hint",
						tui.fill(),
						hint_line,
						app.theme.text_dim,
						app.theme.input_bg,
					)
				}
				}
			}
		}
	}
}

// build_message_content emits message rows directly inside the msg_content
// scroll container (single-pass, no begin_scroll re-entry).
build_message_content :: proc(app: ^App, ci: ^ChatInfo, avail_w: int) {
	reconcile_new_messages(ci)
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
			cursor_seed := fmt.tprintf("box_%d", get(&ci.messages, cursor_idx).id)
			cursor_id := tui.child_id(app.msg_content_id, cursor_seed)
			if R, ok_r := tui.query_rect(&app.ui, cursor_id); ok_r {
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

// pick_row_fg forces the cursor-row foreground to the theme's selection
// foreground so the highlighted message stays legible (important on palette
// TTYs where the cursor background is a bright ANSI color).
pick_row_fg :: proc(is_cursor_row: bool, fg, cursor_fg: UI_Color) -> UI_Color {
	if is_cursor_row do return cursor_fg
	return fg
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

	is_cursor_row := !ci.autoscroll && is_cursor
	bg: UI_Color
	if is_cursor_row {
		bg = app.theme.cursor_bg
	} else if _, selected := ci.selected[msg.id]; selected {
		bg = app.theme.selection_bg
	}
	row_lig_fg := pick_row_fg(is_cursor_row, app.theme.ligature, app.theme.cursor_fg)

	// ── Header row ──
	if is_first {
		name_fg := app.theme.in_name
		if msg.outgoing {name_fg = app.theme.out_name}
		if msg.forwarded {name_fg = app.theme.forwarded_text}
		if !is_cursor && app.focus != .Messages {name_fg = app.theme.text_dim}
		name_fg = pick_row_fg(is_cursor_row, name_fg, app.theme.cursor_fg)

		lig := msg.forwarded ? "↻  " : "○  "
		name_text: string
		if msg.forwarded {
			name_text = msg.forward_from_name
		} else {
			who := get_sender_name(app, msg)
			name_text = fmt.tprintf("%s %s", format_time(msg.date), who)
		}
		hdr_seed := fmt.tprintf("hdr_%d", midx)
		if tui.begin_box(
			&app.ui,
			hdr_seed,
			.Horizontal,
			tui.fixed_h(1),
			opts = {bg = bg},
		) {
			tui.text(&app.ui, "lig", tui.fixed_w(3), lig, row_lig_fg, bg)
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
		reply_fg = pick_row_fg(is_cursor_row, reply_fg, app.theme.cursor_fg)

		rpl_lig := is_last ? "╰─ " : "├─ "
		rpl_cnt := fmt.tprintf("↳%s: %s", reply_who, reply_snippet)
		rpl_seed := fmt.tprintf("rpl_%d", midx)
		if tui.begin_box(
			&app.ui,
			rpl_seed,
			.Horizontal,
			tui.fixed_h(1),
			opts = {bg = bg},
		) {
			tui.text(&app.ui, "lig", tui.fixed_w(3), rpl_lig, row_lig_fg, bg)
			tui.text(&app.ui, "txt", tui.fill(), rpl_cnt, reply_fg, bg)
		}
	}

	// ── Content row ──
	content_fg := app.theme.in_text

	if msg.outgoing {content_fg = app.theme.out_text}
	if !is_cursor && app.focus != .Messages {content_fg = app.theme.text_dim}
	if msg.pending {content_fg = app.theme.text_dim}
	content_fg = pick_row_fg(is_cursor_row, content_fg, app.theme.cursor_fg)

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
	edited_fg = pick_row_fg(is_cursor_row, edited_fg, app.theme.cursor_fg)
	seen_fg = pick_row_fg(is_cursor_row, seen_fg, app.theme.cursor_fg)

	txt := msg.content != "" ? msg.content : "[non-text message]"
	if msg.media_type != .Text && msg.media_type != .Other {
		if msg.file_id != 0 && (msg.file_local_path == "" || !os.exists(msg.file_local_path)) {
			txt = fmt.tprintf("⬇ %s", txt)
		}
	}
	is_graphic := false
	visual_path := ""
	media_rows := NCSTICKER_ROWS
	if msg.media_type == .Sticker ||
	   msg.media_type == .Photo ||
	   msg.media_type == .Video ||
	   msg.media_type == .Animation ||
	   msg.media_type == .VideoNote {
		thumb_ok :=
			msg.thumbnail_local_path != "" &&
			msg.thumbnail_file_id != 0 &&
			os.exists(msg.thumbnail_local_path)
		main_ok := msg.file_local_path != "" && os.exists(msg.file_local_path)
		media_rows = msg.media_type == .Sticker ? NCSTICKER_ROWS : NCMEDIA_PREVIEW_ROWS
		#partial switch msg.media_type {
		case .Sticker:
			if msg.prefer_thumbnail {
				if thumb_ok {
					visual_path = msg.thumbnail_local_path
					is_graphic = true
				}
			} else if main_ok {
				visual_path = msg.file_local_path
				is_graphic = true
			} else if thumb_ok {
				visual_path = msg.thumbnail_local_path
				is_graphic = true
			}
			if !is_graphic {
				emoji := msg.content if msg.content != "" else "🖼️"
				txt = fmt.tprintf("[sticker: %s]", emoji)
			}
		case .Photo:
			if main_ok {
				visual_path = msg.file_local_path
				is_graphic = true
			} else if thumb_ok {
				visual_path = msg.thumbnail_local_path
				is_graphic = true
			}
		case .Video, .Animation, .VideoNote:
			if msg.prefer_thumbnail && thumb_ok {
				visual_path = msg.thumbnail_local_path
				is_graphic = true
			} else if main_ok {
				visual_path = msg.file_local_path
				is_graphic = true
			} else if thumb_ok {
				visual_path = msg.thumbnail_local_path
				is_graphic = true
			}
		case:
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
					row_lig_fg,
					bg,
				)
			}
			tui.text(
				&app.ui,
				"con",
				tui.elastic_w(3),
				is_last ? "   " : "│  ",
				row_lig_fg,
				bg,
			)
		}
		if is_graphic {
			if tui.begin_box(&app.ui, "media", .Vertical, tui.elastic()) {
				tui.graphic_leaf(
					&app.ui,
					"img",
					tui.fixed_h(media_rows),
					visual_path,
					sticker_clip,
					bg = bg,
				)
				if msg.caption != "" {
					tui.text(&app.ui, "caption", tui.content(), msg.caption, content_fg, bg)
				}
			}
		} else {
			size := msg.expanded ? tui.elastic() : tui.elastic_max(max_h = 5, clamp_h = 4)
			tui.text(&app.ui, "content", size, txt, content_fg, bg)
		}
		tui.text(&app.ui, "e", tui.fixed_w(1), edited_mark, edited_fg, bg)
		tui.text(&app.ui, "s", tui.fixed_w(1), seen_mark, seen_fg, bg)
		content_id = tui.child_id(tui.current_id(&app.ui), "content")
	}
	if !is_graphic && !msg.expanded {
		content_seed := fmt.tprintf("hellip_%d", midx)
		more_fg := pick_row_fg(is_cursor_row, app.theme.text_dim, app.theme.cursor_fg)
		if tui.begin_box(
			&app.ui,
			content_seed,
			.Horizontal,
			tui.fixed_h(1),
			opts = {bg = bg, show_if_clamped = content_id},
		) {
			tui.text(&app.ui, "l", tui.fixed_w(3), "~  ", row_lig_fg, bg)
			tui.text(&app.ui, "s", tui.fill(), "...", more_fg, bg)
		}
	}
}
