package main

import "core:fmt"
import "core:os"
import "core:unicode/utf8"

import tui "tui_layout"

// ── Data-driven message viewport model ──
//
// The chat view is a vertically ordered timeline of heterogeneous message
// blocks grouped into local runs. A block's height is measured from the
// message's own revision, the content width, and its two immediate group
// flags, so a change invalidates only that block and its immediate neighbours
// (and async changes bump the revision to invalidate the block itself).
//
// Blocks are stored in display order: oldest (top) first, newest (bottom)
// last. ChatInfo.messages is still the ring with newest at logical index 0;
// display index d maps to get(&ci.messages, n - 1 - d).

Message_Block :: struct {
	msg_id:            i64,
	height:            int,
	measured:          bool,
	measured_revision: u64,
	measured_width:    int,
	is_first:          bool,
	is_last:           bool,
	topic_start:       bool,
	group_index:       int,
}

Message_Group :: struct {
	start:     int, // display index, inclusive
	end:       int, // display index, exclusive
	sender_id: i64,
}

Message_View :: struct {
	width:        int,
	blocks:       [dynamic]Message_Block,
	groups:       [dynamic]Message_Group,
	total_height: int,
}

Message_View_Update :: struct {
	structure_changed: bool,
	changed:           bool,
	measured_count:    int,
}

message_touch :: proc(msg: ^MessageInfo) {
	msg.revision += 1
	if msg.revision == 0 {msg.revision = 1}
}

message_view_destroy :: proc(ci: ^ChatInfo) {
	delete(ci.view.blocks)
	ci.view.blocks = nil
	delete(ci.view.groups)
	ci.view.groups = nil
	ci.view.width = 0
	ci.view.total_height = 0
	ci.view_height = 0
	ci.view_cursor_id = 0
	ci.view_anchor_id = 0
	ci.view_anchor_rel = 0
}

message_view_clear :: proc(ci: ^ChatInfo) {
	clear(&ci.view.blocks)
	clear(&ci.view.groups)
	ci.view.width = 0
	ci.view.total_height = 0
	ci.view_height = 0
	ci.view_cursor_id = 0
	ci.view_anchor_id = 0
	ci.view_anchor_rel = 0
}

@(private)
message_at_display_index :: proc(ci: ^ChatInfo, d: int) -> ^MessageInfo {
	n := count(&ci.messages)
	return get(&ci.messages, n - 1 - d)
}

Message_Display_Content :: struct {
	is_graphic:  bool,
	visual_path: string,
	media_rows:  int,
	text:        string,
}

// message_display_content derives the text/graphic presentation of a message.
// Shared by measurement and drawing so the block height cache can never drift
// from what build_message actually emits.
message_display_content :: proc(msg: ^MessageInfo) -> Message_Display_Content {
	result := Message_Display_Content {
		media_rows = NCSTICKER_ROWS,
		text       = msg.content if msg.content != "" else "[non-text message]",
	}
	if msg.media_type != .Text && msg.media_type != .Other {
		if msg.file_id != 0 &&
		   (msg.file_local_path == "" || !os.exists(msg.file_local_path)) {
			result.text = fmt.tprintf("⬇ %s", result.text)
		}
	}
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
		result.media_rows = msg.media_type == .Sticker ? NCSTICKER_ROWS : NCMEDIA_PREVIEW_ROWS
		#partial switch msg.media_type {
		case .Sticker:
			if msg.prefer_thumbnail {
				if thumb_ok {
					result.visual_path = msg.thumbnail_local_path
					result.is_graphic = true
				}
			} else if main_ok {
				result.visual_path = msg.file_local_path
				result.is_graphic = true
			} else if thumb_ok {
				result.visual_path = msg.thumbnail_local_path
				result.is_graphic = true
			}
			if !result.is_graphic {
				emoji := msg.content if msg.content != "" else "🖼️"
				result.text = fmt.tprintf("[sticker: %s]", emoji)
			}
		case .Photo:
			if main_ok {
				result.visual_path = msg.file_local_path
				result.is_graphic = true
			} else if thumb_ok {
				result.visual_path = msg.thumbnail_local_path
				result.is_graphic = true
			}
		case .Video, .Animation, .VideoNote:
			if msg.prefer_thumbnail && thumb_ok {
				result.visual_path = msg.thumbnail_local_path
				result.is_graphic = true
			} else if main_ok {
				result.visual_path = msg.file_local_path
				result.is_graphic = true
			} else if thumb_ok {
				result.visual_path = msg.thumbnail_local_path
				result.is_graphic = true
			}
		case:
		}
	}
	return result
}

@(private)
wrap_line_count :: proc(text: string, width: int) -> int {
	lines := tui.wrap_lines(text, max(width, 1), allocator = context.allocator)
	defer delete(lines)
	return len(lines)
}

// measure_message_block returns the exact row height build_message lays out
// for one block at content-pane width `width`.
measure_message_block :: proc(
	msg: ^MessageInfo,
	width: int,
	is_first: bool,
	is_last: bool,
	topic_start: bool = false,
) -> int {
	inner_w := max(width - 5, 1)
	height := 0
	if topic_start {
		height += 1
	}
	if is_first {
		height += 1
	}
	if msg.forwarded {
		height += 1 // forward source row
	}
	is_reply := msg.reply_to_msg_id != 0
	if is_reply {
		height += 1
	}
	display := message_display_content(msg)
	if display.is_graphic {
		media_h := display.media_rows
		if msg.caption != "" {
			media_h += wrap_line_count(msg.caption, inner_w)
		}
		height += max(media_h, 1)
		if msg.reactions != "" {
			height += 1
		}
		return height
	}

	lines := wrap_line_count(display.text, inner_w)
	content_h := lines
	clamped := false
	if !msg.expanded && lines > 5 {
		content_h = 4
		clamped = true
	}
	height += max(content_h, 1)
	if clamped {
		height += 1 // "..." row revealed by show_if_clamped
	}
	if msg.reactions != "" {
		height += 1
	}
	return height
}

// message_view_update reconciles the cached block layout with ci.messages.
// It preserves measurements by message id across structural changes,
// re-measures only blocks whose revision, width or immediate neighbour flags
// changed, and rebuilds derived groups when boundaries or membership moved.
message_view_update :: proc(ci: ^ChatInfo, width: int) -> Message_View_Update {
	n := count(&ci.messages)
	w := max(width, 1)
	view := &ci.view
	out: Message_View_Update

	old_width := view.width
	if old_width != w {
		out.changed = true
	}

	// Detect structure change (ids/order/count).
	structure_changed := len(view.blocks) != n
	if !structure_changed {
		for d in 0 ..< n {
			if view.blocks[d].msg_id != message_at_display_index(ci, d).id {
				structure_changed = true
				break
			}
		}
	}
	out.structure_changed = structure_changed

	if structure_changed {
		new_blocks := make([dynamic]Message_Block, 0, n)
		for d in 0 ..< n {
			msg := message_at_display_index(ci, d)
			block := Message_Block{msg_id = msg.id}
			for &old in view.blocks {
				if old.msg_id == msg.id {
					block = old
					break
				}
			}
			append(&new_blocks, block)
		}
		delete(view.blocks)
		view.blocks = new_blocks
		out.changed = true
	}

	group_flags_changed := structure_changed
	show_topic_headers := ci.is_forum && ci.active_topic_id == 0
	for d in 0 ..< n {
		msg := message_at_display_index(ci, d)
		older := message_at_display_index(ci, d - 1) if d > 0 else nil
		newer := message_at_display_index(ci, d + 1) if d + 1 < n else nil
		is_first := msg.forwarded || d == 0 || !same_group(msg, older)
		is_last := d == n - 1 || !same_group(msg, newer)
		topic_start := show_topic_headers && (d == 0 || msg.topic_id != older.topic_id)

		block := &view.blocks[d]
		flags_changed :=
			block.is_first != is_first ||
			block.is_last != is_last ||
			block.topic_start != topic_start
		if flags_changed do group_flags_changed = true
		block.msg_id = msg.id
		block.is_first = is_first
		block.is_last = is_last
		block.topic_start = topic_start

		dirty :=
			!block.measured ||
			block.measured_width != w ||
			block.measured_revision != msg.revision ||
			flags_changed
		if dirty {
			old_height := block.height
			was_measured := block.measured
			block.height = measure_message_block(msg, w, is_first, is_last, topic_start)
			block.measured = true
			block.measured_width = w
			block.measured_revision = msg.revision
			out.measured_count += 1
			if was_measured && block.height != old_height {
				out.changed = true
			}
		}
	}

	if group_flags_changed {
		clear(&view.groups)
		if n > 0 {
			group_start := 0
			for d in 1 ..< n {
				if view.blocks[d].is_first {
					append(
						&view.groups,
						Message_Group {
							start = group_start,
							end = d,
							sender_id = message_at_display_index(ci, group_start).sender_id,
						},
					)
					group_start = d
				}
			}
			append(
				&view.groups,
				Message_Group {
					start = group_start,
					end = n,
					sender_id = message_at_display_index(ci, group_start).sender_id,
				},
			)
			for group, gi in view.groups {
				for d in group.start ..< group.end {
					view.blocks[d].group_index = gi
				}
			}
		}
	}

	total := 0
	for d in 0 ..< n {
		total += view.blocks[d].height
	}
	if total != view.total_height {
		out.changed = true
	}
	view.total_height = total
	view.width = w
	return out
}

message_view_find_block :: proc(ci: ^ChatInfo, msg_id: i64) -> (int, bool) {
	for d in 0 ..< len(ci.view.blocks) {
		if ci.view.blocks[d].msg_id == msg_id {
			return d, true
		}
	}
	return -1, false
}

message_view_block_y :: proc(ci: ^ChatInfo, display_index: int) -> int {
	y := 0
	limit := min(display_index, len(ci.view.blocks))
	for d in 0 ..< limit {
		y += ci.view.blocks[d].height
	}
	return y
}

// message_view_visible_range returns the display-index range [first, last)
// overlapping the viewport [offset, offset + view_h).
message_view_visible_range :: proc(ci: ^ChatInfo, offset, view_h: int) -> (int, int) {
	n := len(ci.view.blocks)
	if n == 0 || view_h <= 0 {
		return 0, 0
	}
	start := clamp(offset, 0, max(ci.view.total_height - view_h, 0))
	end := start + view_h
	first := -1
	last := 0
	y := 0
	for d in 0 ..< n {
		h := ci.view.blocks[d].height
		block_end := y + h
		if first < 0 && block_end > start {
			first = d
		}
		if y < end && block_end > start {
			last = d + 1
		}
		y = block_end
		if y >= end && first >= 0 {
			break
		}
	}
	if first < 0 {
		return 0, 0
	}
	return first, last
}

message_view_top_anchor :: proc(ci: ^ChatInfo, offset: int) -> (msg_id: i64, rel: int) {
	n := len(ci.view.blocks)
	if n == 0 {
		return 0, 0
	}
	off := clamp(offset, 0, max(ci.view.total_height - 1, 0))
	y := 0
	for d in 0 ..< n {
		h := ci.view.blocks[d].height
		if off < y + h || d == n - 1 {
			return ci.view.blocks[d].msg_id, off - y
		}
		y += h
	}
	return 0, 0
}

// message_view_resolve_scroll computes the new top offset from pure model
// state and updates the per-chat scroll anchor for the next frame.
message_view_resolve_scroll :: proc(
	ci: ^ChatInfo,
	view_h: int,
	changed: bool,
) -> int {
	vh := max(view_h, 1)
	ci.view_height = vh
	n := len(ci.view.blocks)
	if n == 0 {
		ci.msg_scroll = 0
		ci.msg_scroll_base = max(vh, 0)
		ci.view_cursor_id = 0
		ci.view_anchor_id = 0
		ci.view_anchor_rel = 0
		return 0
	}

	max_off := max(ci.view.total_height - vh, 0)
	offset := clamp(ci.msg_scroll, 0, max_off)
	cursor_idx := get_cursor_idx(ci)
	cursor_display := n - 1 - cursor_idx
	cursor_block := &ci.view.blocks[cursor_display]
	cursor_y := message_view_block_y(ci, cursor_display)
	cursor_changed := ci.msg_cursor_id != ci.view_cursor_id

	if ci.autoscroll {
		offset = max_off
		ci.msg_cursor_id = 0
	} else if ci.recentre {
		offset = clamp(cursor_y + cursor_block.height / 2 - vh / 2, 0, max_off)
		ci.recentre = false
	} else if cursor_changed {
		offset = clamp(
			tui.scroll_ensure_visible(offset, cursor_y, cursor_block.height, vh, 0),
			0,
			max_off,
		)
	} else if changed && ci.view_anchor_id != 0 {
		if anchor_d, ok := message_view_find_block(ci, ci.view_anchor_id); ok {
			offset = clamp(
				message_view_block_y(ci, anchor_d) + ci.view_anchor_rel,
				0,
				max_off,
			)
		} else {
			offset = clamp(
				tui.scroll_ensure_visible(
					offset,
					cursor_y,
					cursor_block.height,
					vh,
					0,
				),
				0,
				max_off,
			)
		}
	} else {
		offset = clamp(
			tui.scroll_ensure_visible(offset, cursor_y, cursor_block.height, vh, 0),
			0,
			max_off,
		)
	}

	ci.msg_scroll = offset
	ci.msg_scroll_base = max(vh - ci.view.total_height, 0)
	ci.view_cursor_id = ci.msg_cursor_id
	ci.view_anchor_id, ci.view_anchor_rel = message_view_top_anchor(ci, offset)
	return offset
}

// message_input_height is the pure height of the composer panel, mirroring
// the nodes build_messages_and_input creates for the active input state.
message_input_height :: proc(app: ^App, msg_w: int) -> int {
	typing_here := input_box_active(app)
	in_editor := app.editor.waiting && app.editor.chat_id == app.active_chat
	in_attach := app.attach.waiting && app.attach.chat_id == app.active_chat
	if !(in_editor || in_attach || typing_here) {
		return 0
	}
	height := 1 // input_meta
	edit_id: i64
	reply: ReplyTarget
	if in_editor {
		edit_id = app.editor.editing_msg_id
		reply = app.editor.reply_target
	} else if typing_here {
		edit_id = app.input_box.editing_msg_id
		reply = app.input_box.reply_target
	}
	if edit_id != 0 || reply.msg_id != 0 {
		height += 1 // input_ctx
	}
	if in_attach && typing_here {
		height += 1 // attach_wait
	}
	if len(app.attach.files) > 0 {
		height += 1 // attach_ctx
	}
	if in_editor {
		height += 1 // input_editor
	} else if in_attach && !typing_here {
		height += 1 // input_attach_wait
	} else {
		line_w := max(msg_w - INPUT_CHROME_WIDTH, 1)
		full_text := utf8.runes_to_string(app.input_box.text[:], context.temp_allocator)
		lines := tui.wrap_input_lines(full_text, line_w)
		height += clamp(len(lines), 1, MAX_INPUT_VISIBLE_LINES)
	}
	return height
}

message_viewport_height :: proc(app: ^App, msg_w: int) -> int {
	body_h := max(app.cached_root_height - 2, 1)
	input_h := message_input_height(app, msg_w)
	return max(body_h - input_h, 1)
}
