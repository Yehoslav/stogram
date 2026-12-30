package main

import "core:strings"
import "core:unicode/utf8"

import tui "tui_layout"

InputLine :: struct {
	start:        int, // rune index (inclusive)
	end:          int, // rune index (exclusive)
	continuation: bool, // true = soft-wrapped continuation
	vis_w:        int, // visual width of this line
}

ReplyTarget :: struct {
	msg_id:    i64,
	sender:    string,
	snippet:   string, // first line shown in the compact input-box bar
	full_text: string, // full target message, used by the external editor quote
}

InputBox :: struct {
	text:                [dynamic]rune,
	cursor_pos:          int, // rune index into text
	scroll_offset:       int, // first visible wrapped-line index
	is_typing:           bool,
	chat_id:             i64, // chat this draft belongs to
	editing_msg_id:      i64,
	reply_target:        ReplyTarget,
	reply_target_owned:  bool, // true when reply_target strings are heap clones
}

// input_box_active reports whether the draft is open for the active chat.
input_box_active :: proc(app: ^App) -> bool {
	return app.input_box.is_typing && app.input_box.chat_id == app.active_chat
}

MAX_INPUT_VISIBLE_LINES :: 6
INPUT_PREFIX_WIDTH :: 5 // right-aligned line number + space
INPUT_RAIL_WIDTH :: 1 // left accent rail
INPUT_CHROME_WIDTH :: INPUT_PREFIX_WIDTH + INPUT_RAIL_WIDTH

input_box_init :: proc(box: ^InputBox) {
	box.cursor_pos = 0
	box.scroll_offset = 0
}

input_box_clear :: proc(box: ^InputBox) {
	clear(&box.text)
	box.cursor_pos = 0
	box.scroll_offset = 0
	box.chat_id = 0
}

input_box_clear_reply_target :: proc(box: ^InputBox) {
	if box.reply_target_owned {
		delete(box.reply_target.sender)
		delete(box.reply_target.snippet)
		delete(box.reply_target.full_text)
	}
	box.reply_target = {}
	box.reply_target_owned = false
}

input_box_text :: proc(box: ^InputBox, allocator := context.allocator) -> string {
	return utf8.runes_to_string(box.text[:], allocator)
}

// ── Grapheme-aware helpers ──

// Returns the rune index of the start of the grapheme cluster
// that is immediately before or contains `pos`.
grapheme_prev_boundary :: proc(text: []rune, pos: int) -> int {
	if pos <= 0 {return 0}
	s := utf8.runes_to_string(text)
	defer delete(s)
	graphemes, _, total_runes, _ := utf8.decode_grapheme_clusters(s, true, context.temp_allocator)
	ng := len(graphemes)
	if ng == 0 {return 0}
	for i := 0; i < ng; i += 1 {
		next_ri := total_runes if i + 1 >= ng else graphemes[i + 1].rune_index
		if pos > graphemes[i].rune_index && pos < next_ri {
			return graphemes[i].rune_index
		}
		if pos == graphemes[i].rune_index && i > 0 {
			return graphemes[i - 1].rune_index
		}
		if pos == graphemes[i].rune_index {
			return 0
		}
	}
	return graphemes[ng - 1].rune_index
}

// Returns the rune index of the end of the grapheme cluster
// that is immediately after or contains `pos`.
grapheme_next_boundary :: proc(text: []rune, pos: int) -> int {
	n := len(text)
	if pos >= n {return n}
	s := utf8.runes_to_string(text)
	defer delete(s)
	graphemes, _, total_runes, _ := utf8.decode_grapheme_clusters(s, true, context.temp_allocator)
	ng := len(graphemes)
	if ng == 0 {return n}
	for i := 0; i < ng; i += 1 {
		next_ri := total_runes if i + 1 >= ng else graphemes[i + 1].rune_index
		if pos >= graphemes[i].rune_index && pos < next_ri {
			return next_ri
		}
	}
	return n
}

// Returns (start, end) rune indices of the grapheme cluster
// immediately before or containing `pos`.
grapheme_before_or_at :: proc(text: []rune, pos: int) -> (int, int) {
	if pos <= 0 {return 0, 0}
	s := utf8.runes_to_string(text)
	defer delete(s)
	graphemes, _, total_runes, _ := utf8.decode_grapheme_clusters(s, true, context.temp_allocator)
	ng := len(graphemes)
	if ng == 0 {return 0, 0}
	for i := 0; i < ng; i += 1 {
		next_ri := total_runes if i + 1 >= ng else graphemes[i + 1].rune_index
		if pos > graphemes[i].rune_index && pos <= next_ri {
			return graphemes[i].rune_index, next_ri
		}
	}
	last := graphemes[ng - 1]
	last_end := total_runes
	return last.rune_index, last_end
}

input_box_add_rune :: proc(box: ^InputBox, ch: rune) {
	inject_at(&box.text, box.cursor_pos, ch)
	box.cursor_pos += 1
}

input_box_add_text :: proc(box: ^InputBox, text: string) {
	for r in text {
		input_box_add_rune(box, r)
	}
}

input_box_backspace :: proc(box: ^InputBox) {
	if box.cursor_pos == 0 {return}
	start, end := grapheme_before_or_at(box.text[:], box.cursor_pos)
	if start == end {return}
	for _ in start ..< end {
		ordered_remove(&box.text, start)
	}
	box.cursor_pos = start
}

input_box_delete :: proc(box: ^InputBox) {
	if box.cursor_pos >= len(box.text) {return}
	start := box.cursor_pos
	end := grapheme_next_boundary(box.text[:], start)
	for _ in start ..< end {
		ordered_remove(&box.text, start)
	}
}

input_box_delete_word_backward :: proc(box: ^InputBox) {
	if box.cursor_pos == 0 {return}
	pos := box.cursor_pos
	for pos > 0 && box.text[pos - 1] == ' ' {
		pos -= 1
	}
	for pos > 0 && box.text[pos - 1] != ' ' {
		prev := grapheme_prev_boundary(box.text[:], pos)
		if prev == pos {break}
		pos = prev
	}
	del_count := box.cursor_pos - pos
	for _ in 0 ..< del_count {
		ordered_remove(&box.text, pos)
	}
	box.cursor_pos = pos
}

input_box_delete_to_start :: proc(box: ^InputBox) {
	if box.cursor_pos == 0 {return}
	del_count := box.cursor_pos
	for _ in 0 ..< del_count {
		ordered_remove(&box.text, 0)
	}
	box.cursor_pos = 0
}

input_box_move_left :: proc(box: ^InputBox) {
	if box.cursor_pos > 0 {
		box.cursor_pos = grapheme_prev_boundary(box.text[:], box.cursor_pos)
	}
}

input_box_move_right :: proc(box: ^InputBox) {
	if box.cursor_pos < len(box.text) {
		box.cursor_pos = grapheme_next_boundary(box.text[:], box.cursor_pos)
	}
}

input_box_move_home :: proc(box: ^InputBox) {
	box.cursor_pos = 0
}

input_box_move_end :: proc(box: ^InputBox) {
	box.cursor_pos = len(box.text)
}

// ── Wrapping ──

// input_wrap returns the rows the layout solver draws for the input text
// (tui.wrap_input_lines), as rune ranges. Cursor movement and scrolling work
// on these, so they always agree with what is on screen.
input_wrap :: proc(text: []rune, max_w: int) -> (lines: [dynamic]InputLine) {
	lines = make([dynamic]InputLine, 0, 4)
	str := utf8.runes_to_string(text, context.temp_allocator)
	rows := tui.wrap_input_lines(str, max_w)

	// Rows are ascending byte ranges: one forward scan converts them to runes.
	byte_pos, rune_pos := 0, 0
	rune_at :: proc(str: string, byte_pos, rune_pos: ^int, target: int) -> int {
		for byte_pos^ < target {
			_, size := utf8.decode_rune_in_string(str[byte_pos^:])
			byte_pos^ += size
			rune_pos^ += 1
		}
		return rune_pos^
	}

	for row, i in rows {
		start := rune_at(str, &byte_pos, &rune_pos, row.start)
		end := rune_at(str, &byte_pos, &rune_pos, row.end)
		soft := !tui.wrap_row_starts_logical_line(str, rows[:], i)
		append(&lines, InputLine{start, end, soft, row.width})
	}
	return lines
}

// ── Cursor display position ──

line_visual_width :: proc(text: []rune) -> int {
	if len(text) == 0 {return 0}
	s := utf8.runes_to_string(text)
	defer delete(s)
	_, _, w := utf8.grapheme_count(s)
	return w
}

input_cursor_to_display :: proc(
	text: []rune,
	cursor_pos: int,
	max_w: int,
) -> (
	line_idx: int,
	col: int,
) {
	lines := input_wrap(text, max_w)
	defer delete(lines)

	// The cursor is on the last row that starts at or before it. Testing
	// against the row's own end would miss a cursor sitting right before a
	// newline, which is past the row's text but not yet on the next row.
	for line, i in lines {
		if i + 1 < len(lines) && cursor_pos >= lines[i + 1].start {continue}
		sub := text[line.start:clamp(cursor_pos, line.start, line.end)]
		if len(sub) > 0 {
			s := utf8.runes_to_string(sub)
			defer delete(s)
			_, _, col = utf8.grapheme_count(s)
		}
		return i, col
	}
	return 0, 0
}

input_display_to_cursor :: proc(text: []rune, line_idx: int, col: int, max_w: int) -> int {
	lines := input_wrap(text, max_w)
	defer delete(lines)
	if len(lines) == 0 {return 0}
	if line_idx < 0 {return lines[0].start}
	if line_idx >= len(lines) {
		return lines[len(lines) - 1].end
	}
	line := lines[line_idx]
	line_text := text[line.start:line.end]
	if len(line_text) == 0 {return line.start}

	s := utf8.runes_to_string(line_text)
	defer delete(s)

	graphemes, _, total_runes, _ := utf8.decode_grapheme_clusters(s, true, context.temp_allocator)
	ng := len(graphemes)

	vis := 0
	rune_offset := 0
	for i := 0; i < ng; i += 1 {
		g := graphemes[i]
		if vis + g.width > col {break}
		vis += g.width
		rc :=
			(graphemes[i + 1].rune_index - g.rune_index) if i + 1 < ng else (total_runes - g.rune_index)
		rune_offset += rc
	}

	result := line.start + rune_offset
	// The end of a soft-wrapped row is already the start of the next one: a
	// column past the text stays on this row's last grapheme.
	soft := line_idx + 1 < len(lines) && lines[line_idx + 1].start == line.end
	if soft && result >= line.end {
		result = line.start + graphemes[ng - 1].rune_index
	}
	return clamp(result, line.start, line.end)
}

// ── Cursor visibility ──

input_box_ensure_cursor_visible :: proc(box: ^InputBox, text_w: int) {
	line_idx, _ := input_cursor_to_display(box.text[:], box.cursor_pos, text_w)

	// Clamp scroll so cursor line is visible
	if line_idx < box.scroll_offset {
		box.scroll_offset = line_idx
	}
	if line_idx >= box.scroll_offset + MAX_INPUT_VISIBLE_LINES {
		box.scroll_offset = line_idx - MAX_INPUT_VISIBLE_LINES + 1
	}
	if box.scroll_offset < 0 {box.scroll_offset = 0}
}
