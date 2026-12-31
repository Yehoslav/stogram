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
FORWARD_SOURCE_GLYPH :: "↪"

mark_chat_mentions_read :: proc(app: ^App, ci: ^ChatInfo) {
	if ci.unread_mention_count == 0 do return
	ci.unread_mention_count = 0
	tdlib.send(app.td, tdlib.read_all_chat_mentions(ci.id))
}

mark_cursor_seen :: proc(app: ^App, ci: ^ChatInfo) {
	mark_chat_mentions_read(app, ci)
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
				msg_w := app.cached_root_width -
					chat_list_reserved_width(app) -
					chat_info_reserved_width(app)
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
					chat_info_w := chat_info_reserved_width(app)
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
							fg                = app.theme.input_fg,
							bg                = app.theme.input_bg,
							cursor_fg         = app.theme.input_cursor_fg,
							cursor_bg         = app.theme.input_cursor_bg,
							prefix            = " > ",
							cont_prefix       = "· ",
							numbered_lines    = true,
							line_number_width = INPUT_PREFIX_WIDTH,
							prefix_fg         = app.theme.text_dim,
							cont_prefix_fg    = app.theme.ligature,
							placeholder       = "Type a message…",
							placeholder_fg    = app.theme.text_dim,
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

// build_message_content materializes only the visible slice of the measured
// message timeline inside the msg_content scroll container. Leading/trailing
// spacer leaves preserve the full content height so the solver's scroll offset
// and clipping stay exact without building all messages every frame.
build_message_content :: proc(app: ^App, ci: ^ChatInfo, avail_w: int) {
	reconcile_new_messages(ci)
	if avail_w < 10 {
		tui.text(&app.ui, "width_warn", tui.elastic(), "too narrow", app.theme.in_text, UI_Color{})
		return
	}

	n := count(&ci.messages)
	if n == 0 {
		ci.msg_scroll = 0
		return
	}

	update := message_view_update(ci, avail_w)
	view_h := message_viewport_height(app, avail_w)
	offset := message_view_resolve_scroll(ci, view_h, update.changed)
	tui.set_scroll(&app.ui, app.msg_content_id, offset)

	first, last := message_view_visible_range(ci, offset, view_h)
	if first >= last do return

	lead_h := message_view_block_y(ci, first)
	if lead_h > 0 {
		tui.leaf(&app.ui, "msgs_above", tui.fixed_h(lead_h))
	}

	sticker_clip := tui.Rect{0, 0, avail_w, MAX_VIEWPORT_SIZE}
	cursor_idx := get_cursor_idx(ci)
	for d := first; d < last; d += 1 {
		block := &ci.view.blocks[d]
		midx := n - 1 - d
		box_id := tui.ui_id_i64("box", block.msg_id, app.msg_content_id)
		if tui.begin_box_with_id(
			&app.ui,
			box_id,
			.Vertical,
			tui.fixed_h(block.height),
		) {
			build_message(app, ci, midx, midx == cursor_idx, sticker_clip)
		}
	}

	tail_start := message_view_block_y(ci, last)
	tail_h := ci.view.total_height - tail_start
	if tail_h > 0 {
		tui.leaf(&app.ui, "msgs_below", tui.fixed_h(tail_h))
	}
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
) {
	n := count(&ci.messages)
	msg := get(&ci.messages, midx)

	is_first := msg.forwarded || midx + 1 >= n || !same_group(msg, get(&ci.messages, midx + 1))
	is_last := midx <= 0 || !same_group(msg, get(&ci.messages, midx - 1))
	is_reply := msg.reply_to_msg_id != 0
	is_topic_start := false
	if ci.is_forum && ci.active_topic_id == 0 {
		is_topic_start =
			midx + 1 >= n || msg.topic_id != get(&ci.messages, midx + 1).topic_id
	}

	is_cursor_row := !ci.autoscroll && is_cursor
	bg: UI_Color
	if is_cursor_row {
		bg = app.theme.cursor_bg
	} else if _, selected := ci.selected[msg.id]; selected {
		bg = app.theme.selection_bg
	}
	row_lig_fg := pick_row_fg(is_cursor_row, app.theme.ligature, app.theme.cursor_fg)

	// ── Topic separator row (All topics view) ──
	if is_topic_start {
		topic_fg := app.theme.accent_dim
		if !is_cursor && app.focus != .Messages {topic_fg = app.theme.text_dim}
		topic_fg = pick_row_fg(is_cursor_row, topic_fg, app.theme.cursor_fg)

		line_w := max(sticker_clip.w, 1)
		topic_label := fmt.tprintf("── %s ", message_topic_name(app, msg.topic_id))
		used := string_visual_width(topic_label)
		topic_row := topic_label
		if used >= line_w {
			topic_row = grapheme_truncate(topic_label, line_w)
		} else {
			topic_row = fmt.tprintf(
				"%s%s",
				topic_label,
				strings.repeat("─", line_w - used, context.temp_allocator),
			)
		}
		if tui.begin_box(
			&app.ui,
			"topic_hdr",
			.Horizontal,
			tui.fixed_h(1),
			opts = {bg = bg},
		) {
			tui.text(&app.ui, "topic", tui.fill(), topic_row, topic_fg, bg)
		}
	}

	// ── Header row(s) ──
	if is_first {
		if msg.forwarded {
			fwd_fg := app.theme.forwarded_text
			if !is_cursor && app.focus != .Messages {fwd_fg = app.theme.text_dim}
			fwd_fg = pick_row_fg(is_cursor_row, fwd_fg, app.theme.cursor_fg)
			forwarder := get_sender_name(app, msg)
			fwd_text := fmt.tprintf(
				"%s forwarded · %s",
				forwarder,
				format_time(msg.date),
			)
			if tui.begin_box(
				&app.ui,
				"hdr",
				.Horizontal,
				tui.fixed_h(1),
				opts = {bg = bg},
			) {
				tui.text(&app.ui, "lig", tui.fixed_w(3), "↻  ", row_lig_fg, bg)
				tui.text(&app.ui, "name", tui.fill(), fwd_text, fwd_fg, bg)
			}

			author_fg := msg.outgoing ? app.theme.out_reply : app.theme.in_reply
			if !is_cursor && app.focus != .Messages {author_fg = app.theme.text_dim}
			author_fg = pick_row_fg(is_cursor_row, author_fg, app.theme.cursor_fg)
			author_text := fmt.tprintf(
				"%s from %s",
				FORWARD_SOURCE_GLYPH,
				forward_source_label(app, msg),
			)
			author_lig := is_reply ? "├─ " : "╰─ "
			if tui.begin_box(
				&app.ui,
				"fwd_src",
				.Horizontal,
				tui.fixed_h(1),
				opts = {bg = bg},
			) {
				tui.text(&app.ui, "lig", tui.fixed_w(3), author_lig, row_lig_fg, bg)
				tui.text(&app.ui, "name", tui.fill(), author_text, author_fg, bg)
			}
		} else {
			name_fg := app.theme.in_name
			if msg.outgoing {name_fg = app.theme.out_name}
			if !is_cursor && app.focus != .Messages {name_fg = app.theme.text_dim}
			name_fg = pick_row_fg(is_cursor_row, name_fg, app.theme.cursor_fg)

			who := get_sender_name(app, msg)
			name_text := fmt.tprintf("%s %s", format_time(msg.date), who)
			if tui.begin_box(
				&app.ui,
				"hdr",
				.Horizontal,
				tui.fixed_h(1),
				opts = {bg = bg},
			) {
				tui.text(&app.ui, "lig", tui.fixed_w(3), "○  ", row_lig_fg, bg)
				tui.text(&app.ui, "name", tui.fill(), name_text, name_fg, bg)
			}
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
		if tui.begin_box(
			&app.ui,
			"rpl",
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

	display := message_display_content(msg)
	txt := display.text
	is_graphic := display.is_graphic
	visual_path := display.visual_path
	media_rows := display.media_rows

	content_id: tui.UI_ID
	if tui.begin_box(&app.ui, "cnt", .Horizontal, tui.content(), opts = {bg = bg}) {
		content_id = tui.child_id(tui.current_id(&app.ui), "content")
		if tui.begin_box(&app.ui, "lig", .Vertical, tui.fixed_w(3)) {
			if !is_reply && !msg.forwarded {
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
		more_fg := pick_row_fg(is_cursor_row, app.theme.text_dim, app.theme.cursor_fg)
		if tui.begin_box(
			&app.ui,
			"hellip",
			.Horizontal,
			tui.fixed_h(1),
			opts = {bg = bg, show_if_clamped = content_id},
		) {
			tui.text(&app.ui, "l", tui.fixed_w(3), "~  ", row_lig_fg, bg)
			tui.text(&app.ui, "s", tui.fill(), "...", more_fg, bg)
		}
	}
	if msg.reactions != "" {
		react_fg := msg.reaction_chosen ? app.theme.accent : app.theme.text_primary
		if !is_cursor && app.focus != .Messages {
			react_fg = app.theme.text_dim
		}
		react_fg = pick_row_fg(is_cursor_row, react_fg, app.theme.cursor_fg)
		pill_bg := app.theme.reaction_bg
		if tui.begin_box(
			&app.ui,
			"react",
			.Horizontal,
			tui.fixed_h(1),
			opts = {bg = bg},
		) {
			react_lig := is_last ? "   " : "│  "
			tui.text(&app.ui, "l", tui.fixed_w(3), react_lig, row_lig_fg, bg)

			avail := max(sticker_clip.w - 3, 1)
			used := 0
			pills := strings.split(msg.reactions, "  ", context.temp_allocator)
			for token, i in pills {
				if len(token) == 0 do continue
				pill_text := fmt.tprintf(" %s ", token)
				pill_w := string_visual_width(pill_text)
				if used > 0 {
					if used + 1 + pill_w > avail do break
					tui.text(
						&app.ui,
						fmt.tprintf("gap_%d", i),
						tui.fixed_w(1),
						" ",
						react_fg,
						bg,
					)
					used += 1
				}
				if used + pill_w > avail {
					if used == 0 {
						tui.text(
							&app.ui,
							"pill_0",
							tui.fixed_w(avail),
							grapheme_truncate(pill_text, avail),
							react_fg,
							pill_bg,
						)
					}
					break
				}
				tui.text(
					&app.ui,
					fmt.tprintf("pill_%d", i),
					tui.fixed_w(pill_w),
					pill_text,
					react_fg,
					pill_bg,
				)
				used += pill_w
			}
		}
	}
}
