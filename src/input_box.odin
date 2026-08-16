package main

import "core:fmt"
import "core:log"
import "core:unicode"
import "core:unicode/utf8"

import tui "tui_layout"

import nc "notcurses"

InputResult :: enum {
	None,
	Submitted,
	Cancelled,
}

InputLine :: struct {
	start:        int, // rune index (inclusive)
	end:          int, // rune index (exclusive)
	continuation: bool, // true = soft-wrapped continuation
	vis_w:        int, // visual width of this line
}

ReplyTarget :: struct {
	msg_id:  i64,
	sender:  string,
	snippet: string,
}

InputBox :: struct {
	text:           [dynamic]rune,
	cursor_pos:     int, // rune index into text
	scroll_offset:  int, // first visible wrapped-line index
	is_typing:      bool,
	editing_msg_id: i64,
	reply_target:   ReplyTarget,
}

MAX_INPUT_VISIBLE_LINES :: 3
INPUT_PREFIX_WIDTH :: 2 // "> " or "· "

input_box_init :: proc(box: ^InputBox) {
	box.cursor_pos = 0
	box.scroll_offset = 0
}

input_box_clear :: proc(box: ^InputBox) {
	clear(&box.text)
	box.cursor_pos = 0
	box.scroll_offset = 0
}

input_box_text :: proc(box: ^InputBox) -> string {
	return utf8.runes_to_string(box.text[:])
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

input_wrap :: proc(text: []rune, max_w: int) -> (lines: [dynamic]InputLine) {
	lines = make([dynamic]InputLine, 0, 4)
	w := max_w
	if w < 1 {w = 1}
	if len(text) == 0 {
		append(&lines, InputLine{0, 0, false, 0})
		return
	}

	str := utf8.runes_to_string(text)
	defer delete(str)

	graphemes, _, total_runes, _ := utf8.decode_grapheme_clusters(str, true, context.temp_allocator)
	ng := len(graphemes)

	para_start := 0
	gi := 0
	for gi <= ng {
		is_end := gi == ng
		is_newline := false
		if !is_end {
			r, _ := utf8.decode_rune_in_string(str[graphemes[gi].byte_index:])
			is_newline = r == '\n'
		}
		if !is_end && !is_newline {
			gi += 1
			continue
		}

		para_end := gi
		first_line := true
		para_pos := para_start
		for para_pos < para_end {
			line_start := para_pos
			vis_w := 0
			line_end := para_pos
			for line_end < para_end {
				gw := graphemes[line_end].width
				if vis_w + gw > w {break}
				vis_w += gw
				line_end += 1
			}
			if line_end == line_start {
				line_end = line_start + 1
			}
			rune_start := graphemes[line_start].rune_index
			rune_end := total_runes if line_end >= ng else graphemes[line_end].rune_index
			append(&lines, InputLine{rune_start, rune_end, !first_line, vis_w})
			first_line = false
			para_pos = line_end
		}

		if para_pos == para_start {
			rs := total_runes if para_start >= ng else graphemes[para_start].rune_index
			append(&lines, InputLine{rs, rs, false, 0})
		}

		if is_newline {
			// \n is 1 rune; next paragraph starts after it
			para_start = graphemes[gi].rune_index + 1
		} else {
			para_start = total_runes
		}
		gi = para_end + 1
	}

	if len(lines) > 0 {
		last := lines[len(lines) - 1]
		if last.vis_w >= w && last.start < total_runes {
			append(&lines, InputLine{total_runes, total_runes, false, 0})
		}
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
	for line, i in lines {
		if cursor_pos >= line.start && cursor_pos < line.end {
			sub := text[line.start:cursor_pos]
			if len(sub) > 0 {
				s := utf8.runes_to_string(sub)
				defer delete(s)
				_, _, col = utf8.grapheme_count(s)
			}
			return i, col
		}
	}
	if len(lines) > 0 {
		last := lines[len(lines) - 1]
		col = last.vis_w
		return len(lines) - 1, col
	}
	return 0, 0
}

input_display_to_cursor :: proc(text: []rune, line_idx: int, col: int, max_w: int) -> int {
	lines := input_wrap(text, max_w)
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
		rc := (graphemes[i + 1].rune_index - g.rune_index) if i + 1 < ng else (total_runes - g.rune_index)
		rune_offset += rc
	}

	result := line.start + rune_offset
	if result < line.start {result = line.start}
	if result > line.end   {result = line.end}
	return result
}

// ── Key processing ──

input_box_process_key :: proc(box: ^InputBox, ni: nc.NcInput, avail_w: int) -> InputResult {
	text_w := avail_w - INPUT_PREFIX_WIDTH
	if text_w < 1 {text_w = 1}

	key := ni.id
	ch := rune(ni.eff_text[0])
	if ch == 0 {ch = key}

	if key == 10 || key == 13 || key == nc.NCKEY_ENTER {return .Submitted}
	if key == 27 {return .Cancelled}

	ctrl := ni.modifiers - {.NUMLOCK} == {.CTRL}

	switch key {
	case 127, 8, nc.NCKEY_BACKSPACE:
		if ctrl do input_box_delete_word_backward(box)
		else do input_box_backspace(box)
	case nc.NCKEY_DEL:
		input_box_delete(box)
	case nc.NCKEY_LEFT:
		input_box_move_left(box)
	case nc.NCKEY_RIGHT:
		input_box_move_right(box)
	case nc.NCKEY_UP:
		line_idx, col := input_cursor_to_display(box.text[:], box.cursor_pos, text_w)
		if line_idx > 0 {
			box.cursor_pos = input_display_to_cursor(box.text[:], line_idx - 1, col, text_w)
		}
	case nc.NCKEY_DOWN:
		line_idx, col := input_cursor_to_display(box.text[:], box.cursor_pos, text_w)
		box.cursor_pos = input_display_to_cursor(box.text[:], line_idx + 1, col, text_w)
	case:
		if ctrl {
			switch key {
			case 'A':
				// Ctrl+A — home
				input_box_move_home(box)
			case 'E':
				// Ctrl+E — end
				input_box_move_end(box)
			case 'U':
				// Ctrl+U — delete to start
				input_box_delete_to_start(box)
			case 'D':
				// Ctrl+D — delete forward
				input_box_delete(box)
			case 'H':
				// Ctrl+H — left
				input_box_move_left(box)
			case 'L':
				// Ctrl+L — right
				input_box_move_right(box)
			case 'J':
				// Ctrl+J — down
				line_idx, col := input_cursor_to_display(box.text[:], box.cursor_pos, text_w)
				box.cursor_pos = input_display_to_cursor(box.text[:], line_idx + 1, col, text_w)
				line_idx, col = input_cursor_to_display(box.text[:], box.cursor_pos, text_w)
				_ = col
			case 'K':
				// Ctrl+K — up
				line_idx, col := input_cursor_to_display(box.text[:], box.cursor_pos, text_w)
				if line_idx > 0 {
					box.cursor_pos = input_display_to_cursor(
						box.text[:],
						line_idx - 1,
						col,
						text_w,
					)
				}
			}
		} else if key < 32 {
			// Legacy: raw control characters (some terminals still send these)
			switch key {
			case 1:
				input_box_move_home(box)
			case 5:
				input_box_move_end(box)
			case 23:
				input_box_delete_word_backward(box)
			case 21:
				input_box_delete_to_start(box)
			case 4:
				input_box_delete(box)
			case 2:
				input_box_move_left(box)
			case 6:
				input_box_move_right(box)
			}
		} else if unicode.is_graphic(ch) {
			input_box_add_rune(box, ch)
		}
	}

	// Ensure cursor is visible in scroll viewport
	input_box_ensure_cursor_visible(box, text_w)
	return .None
}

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

// ── Drawing ──

// input_box_content appends one leaf per wrapped line to the input_text scroll
// container (pass A). It runs during tree building so the container's height
// (Fit_Text cap) and the messages viewport are correct in the same solve.
input_box_content :: proc(app: ^App) {
	box := &app.input_box
	node := tui.current_node(&app.ui)
	node.scroll.vertical = true
	node.scroll_offset = box.scroll_offset

	avail_w := app.cached_input_width
	line_w := avail_w - INPUT_PREFIX_WIDTH
	if line_w < 1 {line_w = 1}

	lines := input_wrap(box.text[:], line_w)
	defer delete(lines)

	max_scroll := max(len(lines) - MAX_INPUT_VISIBLE_LINES, 0)
	if box.scroll_offset > max_scroll {box.scroll_offset = max_scroll}
	if box.scroll_offset < 0 {box.scroll_offset = 0}
	input_box_ensure_cursor_visible(box, line_w)
	node.scroll_offset = box.scroll_offset

	for vi in 0 ..< len(lines) {
		line := lines[vi]
		line_text := ""
		if line.start < line.end && line.end <= len(box.text) {
			line_text = utf8.runes_to_string(box.text[line.start:line.end])
		}

		// Prefix
		prefix := line.continuation ? "· " : "> "

		line_seed := fmt.tprintf("il_%d", vi)
		tui.text(
			&app.ui,
			line_seed,
			tui.fixed_h(1),
			fmt.tprintf("%s%s", prefix, line_text),
			app.theme.input_fg,
			app.theme.input_bg,
		)
	}
}

// input_box_overlay draws the cursor block over the tree-emitted input lines.
input_box_overlay :: proc(app: ^App) {
	r := tui.get_node_rect_by_path(&app.ui, {"body", "messages", "msg_input", "input_text"})
	if r.w == 0 {return}
	box := &app.input_box

	if !box.is_typing {return}

	line_w := r.w - INPUT_PREFIX_WIDTH
	if line_w < 1 {line_w = 1}
	lines := input_wrap(box.text[:], line_w)
	defer delete(lines)

	cursor_line, cursor_col := input_cursor_to_display(box.text[:], box.cursor_pos, line_w)

	off := box.scroll_offset
	max_off := max(len(lines) - MAX_INPUT_VISIBLE_LINES, 0)
	if off > max_off {off = max_off}
	if off < 0 {off = 0}

	vi := cursor_line - off
	if vi < 0 || vi >= MAX_INPUT_VISIBLE_LINES {return}
	row := r.y + vi

	if cursor_line < 0 || cursor_line >= len(lines) {return}
	line := lines[cursor_line]
	line_text := ""
	if line.start < line.end && line.end <= len(box.text) {
		line_text = utf8.runes_to_string(box.text[line.start:line.end])
	}

	if cursor_col < line.vis_w {
		graphemes, _, _, _ := utf8.decode_grapheme_clusters(line_text, true, context.temp_allocator)
		ng := len(graphemes)
		byte_off := 0
		vis := 0
		gh_bytes := 0
		for i := 0; i < ng; i += 1 {
			g := graphemes[i]
			if vis + g.width > cursor_col {
				byte_off = g.byte_index
				gh_bytes = (graphemes[i + 1].byte_index - g.byte_index) if i + 1 < ng else (len(line_text) - g.byte_index)
				break
			}
			vis += g.width
		}
		if gh_bytes > 0 && byte_off + gh_bytes <= len(line_text) {
			cx := r.x + INPUT_PREFIX_WIDTH + cursor_col
			tui.emit_putstr(
				&app.ui,
				{cx, row, 1, 1},
				line_text[byte_off:byte_off + gh_bytes],
				app.theme.input_bg,
				app.theme.accent,
			)
		}
	} else {
		// Cursor at end of line — draw block
		cx := r.x + INPUT_PREFIX_WIDTH + line.vis_w
		tui.emit_putstr(&app.ui, {cx, row, 1, 1}, "█", app.theme.accent, app.theme.accent)
	}
}
