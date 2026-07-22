package main

import "core:fmt"
import "core:unicode"
import "core:unicode/utf8"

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
	box.cursor_pos -= 1
	ordered_remove(&box.text, box.cursor_pos)
}

input_box_delete :: proc(box: ^InputBox) {
	if box.cursor_pos >= len(box.text) {return}
	ordered_remove(&box.text, box.cursor_pos)
}

input_box_delete_word_backward :: proc(box: ^InputBox) {
	if box.cursor_pos == 0 {return}
	// Skip whitespace
	pos := box.cursor_pos
	for pos > 0 && box.text[pos - 1] == ' ' {
		pos -= 1
	}
	// Skip word
	for pos > 0 && box.text[pos - 1] != ' ' {
		pos -= 1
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
		box.cursor_pos -= 1
	}
}

input_box_move_right :: proc(box: ^InputBox) {
	if box.cursor_pos < len(box.text) {
		box.cursor_pos += 1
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
		append(&lines, InputLine{0, 0, false})
		return
	}

	// Split into paragraphs by \n, wrap each paragraph at w columns.
	// '\n' itself is NOT included in paragraph content.
	para_start := 0
	para_count := 0

	for i := 0; i <= len(text); i += 1 {
		is_end := i == len(text)
		is_newline := !is_end && text[i] == '\n'

		if !is_end && !is_newline do continue

		para_end := i // exclusive, excludes the \n

		// Wrap this paragraph
		para_pos := para_start
		first_line := true
		for para_pos < para_end {
			line_start := para_pos
			col := 0
			line_end := para_pos
			for line_end < para_end && col < w {
				col += 1
				line_end += 1
			}
			if line_end == line_start {
				line_end = line_start + 1 // prevent infinite loop on wide chars
			}
			append(&lines, InputLine{line_start, line_end, !first_line})
			first_line = false
			para_pos = line_end
		}

		// Empty paragraph (consecutive \n or leading \n)
		if para_start == para_end {
			append(&lines, InputLine{para_start, para_start, false})
		}

		para_start = i + 1
		para_count += 1
	}

	// If the last line is exactly full, add a trailing empty line so the
	// cursor past end sits at col 0 of a new line instead of going off-screen.
	if len(lines) > 0 {
		last := lines[len(lines) - 1]
		if last.end - last.start >= w {
			append(&lines, InputLine{len(text), len(text), false})
		}
	}

	return lines
}

// ── Cursor display position ──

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
			return i, cursor_pos - line.start
		}
	}
	// Cursor between lines (e.g. at a \n character) — show at end of previous line
	for i in 0 ..< len(lines) - 1 {
		if cursor_pos >= lines[i].end && cursor_pos < lines[i + 1].start {
			return i, lines[i].end - lines[i].start
		}
	}
	// Cursor past end
	if len(lines) > 0 {
		last := lines[len(lines) - 1]
		return len(lines) - 1, last.end - last.start
	}
	return 0, 0
}

input_display_to_cursor :: proc(text: []rune, line_idx: int, col: int, max_w: int) -> int {
	lines := input_wrap(text, max_w)
	li := line_idx
	if li < 0 {li = 0}
	if li >= len(lines) {
		if len(lines) > 0 {
			last := lines[len(lines) - 1]
			return last.end
		}
		return 0
	}
	line := lines[li]
	cursor := line.start + col
	if cursor < line.start {cursor = line.start}
	if cursor > line.end {cursor = line.end}
	return cursor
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

// ── Height calculation ──

// input_box_height returns the total number of rows the input box needs.
// editor_waiting is passed separately since it's not owned by InputBox.
input_box_height :: proc(box: ^InputBox, avail_w: int, editor_waiting: bool) -> int {
	if editor_waiting {return 1}
	if !box.is_typing {return 0}

	h := 0
	if box.editing_msg_id != 0 || box.reply_target.msg_id != 0 {
		h += 1 // context bar
	}
	text_w := avail_w - INPUT_PREFIX_WIDTH
	if text_w < 1 {text_w = 1}
	lines: [dynamic]InputLine
	if len(box.text) > 0 {
		lines = input_wrap(box.text[:], text_w)
	}
	visible := min(len(lines), MAX_INPUT_VISIBLE_LINES)
	h += max(visible, 1)
	return h
}

// ── Drawing ──

input_box_draw :: proc(
	box: ^InputBox,
	pl: ^nc.Plane,
	r: Rect,
	avail_w: int,
	editor_waiting: bool,
	editor_chat_name: string,
) {
	msg_x := r.x
	row := r.y

	set_bg(pl, GRAY_DARK)
	// 1. Context bar (reply or edit)
	if box.editing_msg_id != 0 {
		nc.putstr_yx(pl, row, msg_x, fmt.tprintf("%*s", avail_w, " "))
		nc.putstr_yx(pl, row, msg_x, "─ ")
		set_fg(pl, PURPLE)
		nc.putstr_yx(pl, row, msg_x + 2, "Editing message...")
		reset_fg(pl)
		row += 1
	} else if box.reply_target.msg_id != 0 {
		snippet := box.reply_target.snippet
		if len(snippet) > avail_w - 8 {
			snippet = fmt.tprintf("%.*s…", avail_w - 9, snippet)
		}
		nc.putstr_yx(pl, row, msg_x, fmt.tprintf("%*s", avail_w, " "))
		nc.putstr_yx(pl, row, msg_x, "─ ")
		set_fg(pl, PURPLE)
		nc.putstr_yx(
			pl,
			row,
			msg_x + 2,
			fmt.tprintf(" ↳%s: %s", box.reply_target.sender, snippet),
		)
		reset_fg(pl)
		row += 1
	}

	// 2. Editor waiting status (not owned by InputBox, but drawn here for layout)
	if editor_waiting {
		nc.putstr_yx(pl, row, msg_x, fmt.tprintf("%*s", avail_w, " "))
		nc.putstr_yx(pl, row, msg_x, "─ ")
		set_fg(pl, PURPLE)
		nc.putstr_yx(
			pl,
			row,
			msg_x + 2,
			fmt.tprintf("Editing message for %s...", editor_chat_name),
		)
		reset_fg(pl)
		return
	}

	if !box.is_typing {return}

	// 3. Wrapped text with scrolling and cursor
	line_w := avail_w - INPUT_PREFIX_WIDTH
	if line_w < 1 {line_w = 1}
	lines := input_wrap(box.text[:], line_w)

	// Ensure scroll is valid
	max_scroll := max(len(lines) - MAX_INPUT_VISIBLE_LINES, 0)
	if box.scroll_offset > max_scroll {box.scroll_offset = max_scroll}
	if box.scroll_offset < 0 {box.scroll_offset = 0}

	input_box_ensure_cursor_visible(box, line_w)
	cursor_line, cursor_col := input_cursor_to_display(box.text[:], box.cursor_pos, line_w)

	for vi in 0 ..< MAX_INPUT_VISIBLE_LINES {
		li := vi + box.scroll_offset
		if li >= len(lines) {break}

		line := lines[li]
		line_text := ""
		if line.start < line.end && line.end <= len(box.text) {
			line_text = utf8.runes_to_string(box.text[line.start:line.end])
		}

		// Prefix
		prefix: string
		if line.continuation {
			prefix = "· "
		} else {
			prefix = "> "
		}

		// Fill the full width
		nc.putstr_yx(pl, row, msg_x, fmt.tprintf("%*s", avail_w, " "))
		nc.putstr_yx(pl, row, msg_x, prefix)
		nc.putstr_yx(pl, row, msg_x + INPUT_PREFIX_WIDTH, line_text)

		// Draw cursor
		if li == cursor_line {
			if cursor_col < len(line_text) {
				// Find byte offset of the character at cursor_col
				byte_off := 0
				for i in 0 ..< cursor_col {
					_, size := utf8.decode_rune_in_string(line_text[byte_off:])
					if size == 0 {break}
					byte_off += size
				}
				_, rune_size := utf8.decode_rune_in_string(line_text[byte_off:])
				if rune_size > 0 {
					cx := msg_x + INPUT_PREFIX_WIDTH + cursor_col
					set_fg(pl, BG)
					set_bg(pl, PURPLE)
					nc.putstr_yx(pl, row, cx, line_text[byte_off:byte_off + rune_size])
					reset_fg(pl)
					set_bg(pl, GRAY_DARK)
				}
			} else {
				// Cursor at end of line — draw block
				cx := msg_x + INPUT_PREFIX_WIDTH + rune_count(line_text)
				set_fg(pl, PURPLE)
				nc.putstr_yx(pl, row, cx, "█")
				reset_fg(pl)
			}
		}

		row += 1
	}
	reset_bg(pl)
}

rune_count :: proc(s: string) -> int {
	n := 0
	for _ in s {n += 1}
	return n
}
