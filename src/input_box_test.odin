package main

import "core:fmt"
import "core:testing"
import "core:unicode/utf8"

// Helper: string → []rune using temp allocator
str_runes :: proc(s: string) -> []rune {
	n := 0
	for _ in s {n += 1}
	if n == 0 do return nil
	runes := make([dynamic]rune, 0, n, context.temp_allocator)
	for r in s {
		append(&runes, r)
	}
	return runes[:]
}

// Helper: fill an InputBox's text from a string
fill_text :: proc(box: ^InputBox, s: string) {
	clear(&box.text)
	for r in s {
		append(&box.text, r)
	}
}

// Helper: get the text slice for an InputLine
line_text :: proc(text: []rune, line: InputLine) -> string {
	return utf8.runes_to_string(text[line.start:line.end])
}

str_eq :: proc(a, b: string) -> bool {
	return a == b
}

// ── input_wrap tests ──

@(test)
wrap_empty :: proc(t: ^testing.T) {
	lines := input_wrap(nil, 10)
	testing.expect(t, len(lines) == 1, "empty input should produce 1 line")
	testing.expect(t, lines[0].start == 0, "line start should be 0")
	testing.expect(t, lines[0].end == 0, "line end should be 0")
	testing.expect(t, !lines[0].continuation, "empty line should not be continuation")
}

@(test)
wrap_single_word :: proc(t: ^testing.T) {
	text := str_runes("hello")
	lines := input_wrap(text, 10)
	testing.expect(t, len(lines) == 1, "single word within width → 1 line")
	testing.expect(t, lines[0].start == 0, "start 0")
	testing.expect(t, lines[0].end == 5, "end 5")
	testing.expect(t, !lines[0].continuation, "not continuation")
	testing.expect(t, str_eq(line_text(text, lines[0]), "hello"), "content is 'hello'")
}

@(test)
wrap_exact_width :: proc(t: ^testing.T) {
	text := str_runes("abcde")
	lines := input_wrap(text, 5)
	testing.expect(t, len(lines) == 2, "exact width → 1 line + trailing empty")
	testing.expect(t, str_eq(line_text(text, lines[0]), "abcde"), "content is 'abcde'")
	testing.expect(t, lines[1].start == lines[1].end, "trailing line is empty")
}

@(test)
wrap_soft_break :: proc(t: ^testing.T) {
	text := str_runes("abcdefghij")
	lines := input_wrap(text, 5)
	testing.expect(t, len(lines) == 3, "10 chars at width 5 → 2 lines + trailing empty")
	testing.expect(t, str_eq(line_text(text, lines[0]), "abcde"), "line 0 = 'abcde'")
	testing.expect(t, str_eq(line_text(text, lines[1]), "fghij"), "line 1 = 'fghij'")
	testing.expect(t, lines[2].start == lines[2].end, "trailing line is empty")
	testing.expect(t, !lines[0].continuation, "first line not continuation")
	testing.expect(t, lines[1].continuation, "second line IS continuation")
}

@(test)
wrap_three_lines :: proc(t: ^testing.T) {
	text := str_runes("abcdefghijklmnop")
	lines := input_wrap(text, 5)
	testing.expect(t, len(lines) == 4, "16 chars at width 5 → 4 lines")
	testing.expect(t, str_eq(line_text(text, lines[0]), "abcde"), "line 0")
	testing.expect(t, str_eq(line_text(text, lines[1]), "fghij"), "line 1")
	testing.expect(t, str_eq(line_text(text, lines[2]), "klmno"), "line 2")
	testing.expect(t, str_eq(line_text(text, lines[3]), "p"), "line 3")
	testing.expect(t, !lines[0].continuation)
	testing.expect(t, lines[1].continuation)
	testing.expect(t, lines[2].continuation)
	testing.expect(t, lines[3].continuation)
}

@(test)
wrap_newline_split :: proc(t: ^testing.T) {
	text := str_runes("ab\ncd")
	lines := input_wrap(text, 10)
	testing.expect(t, len(lines) == 2, "ab\\ncd → 2 lines")
	testing.expect(t, str_eq(line_text(text, lines[0]), "ab"), "line 0 = 'ab'")
	testing.expect(t, str_eq(line_text(text, lines[1]), "cd"), "line 1 = 'cd'")
	testing.expect(t, !lines[0].continuation, "first paragraph not continuation")
	testing.expect(t, !lines[1].continuation, "second paragraph not continuation")
}

@(test)
wrap_newline_not_in_content :: proc(t: ^testing.T) {
	text := str_runes("ab\ncd")
	lines := input_wrap(text, 10)
	for line in lines {
		lt := line_text(text, line)
		for ch in lt {
			testing.expect(t, ch != '\n', "newline should not be in line content")
		}
	}
}

@(test)
wrap_trailing_newline :: proc(t: ^testing.T) {
	text := str_runes("ab\n")
	lines := input_wrap(text, 10)
	testing.expect(t, len(lines) == 2, "ab\\n → 2 lines: 'ab' and empty")
	testing.expect(t, str_eq(line_text(text, lines[0]), "ab"), "line 0 = 'ab'")
	testing.expect(t, lines[0].end - lines[0].start == 2, "first line is 2 runes")
	testing.expect(t, lines[1].start == lines[1].end, "second line is empty")
	testing.expect(t, !lines[1].continuation, "trailing empty is new paragraph, not continuation")
}

@(test)
wrap_leading_newline :: proc(t: ^testing.T) {
	text := str_runes("\nab")
	lines := input_wrap(text, 10)
	testing.expect(t, len(lines) == 2, "\\nab → 2 lines: empty and 'ab'")
	testing.expect(t, lines[0].start == lines[0].end, "first line empty")
	testing.expect(t, !lines[0].continuation, "first line not continuation")
	testing.expect(t, str_eq(line_text(text, lines[1]), "ab"), "line 1 = 'ab'")
	testing.expect(t, !lines[1].continuation, "second paragraph not continuation")
}

@(test)
wrap_double_newline :: proc(t: ^testing.T) {
	text := str_runes("a\n\nb")
	lines := input_wrap(text, 10)
	testing.expect(t, len(lines) == 3, "a\\n\\nb → 3 lines")
	testing.expect(t, str_eq(line_text(text, lines[0]), "a"), "line 0 = 'a'")
	testing.expect(t, lines[1].start == lines[1].end, "middle line empty")
	testing.expect(t, str_eq(line_text(text, lines[2]), "b"), "line 2 = 'b'")
	testing.expect(t, !lines[0].continuation)
	testing.expect(t, !lines[1].continuation, "new paragraph, not continuation")
	testing.expect(t, !lines[2].continuation)
}

@(test)
wrap_newline_with_soft_wrap :: proc(t: ^testing.T) {
	text := str_runes("abcdefgh\nij")
	lines := input_wrap(text, 5)
	testing.expect(t, len(lines) == 3, "abcdefgh\\nij at w=5 → 3 lines")
	testing.expect(t, str_eq(line_text(text, lines[0]), "abcde"), "line 0")
	testing.expect(t, str_eq(line_text(text, lines[1]), "fgh"), "line 1")
	testing.expect(t, str_eq(line_text(text, lines[2]), "ij"), "line 2")
	testing.expect(t, !lines[0].continuation)
	testing.expect(t, lines[1].continuation, "soft wrap → continuation")
	testing.expect(t, !lines[2].continuation, "new paragraph → not continuation")
}

@(test)
wrap_width_one :: proc(t: ^testing.T) {
	text := str_runes("abc")
	lines := input_wrap(text, 1)
	testing.expect(t, len(lines) == 4, "3 chars at width 1 → 3 lines + trailing empty")
	testing.expect(t, str_eq(line_text(text, lines[0]), "a"))
	testing.expect(t, str_eq(line_text(text, lines[1]), "b"))
	testing.expect(t, str_eq(line_text(text, lines[2]), "c"))
	testing.expect(t, lines[3].start == lines[3].end, "trailing line is empty")
}

@(test)
wrap_prefers_word_boundaries :: proc(t: ^testing.T) {
	text := str_runes("hello world")
	lines := input_wrap(text, 8)
	testing.expect_value(t, len(lines), 2)
	testing.expect(t, str_eq(line_text(text, lines[0]), "hello "), "first line keeps whole word and space")
	testing.expect(t, str_eq(line_text(text, lines[1]), "world"), "second line keeps whole word")
	testing.expect(t, !lines[0].continuation)
	testing.expect(t, lines[1].continuation, "soft wrap is a continuation")
}

@(test)
wrap_new_logical_line_is_not_continuation :: proc(t: ^testing.T) {
	text := str_runes("hello world\nnext")
	lines := input_wrap(text, 8)
	testing.expect_value(t, len(lines), 3)
	testing.expect(t, str_eq(line_text(text, lines[0]), "hello "))
	testing.expect(t, lines[1].continuation, "wrapped word is continuation")
	testing.expect(t, str_eq(line_text(text, lines[2]), "next"))
	testing.expect(t, !lines[2].continuation, "hard newline starts a new logical line")
}

// ── input_cursor_to_display tests ──

@(test)
cursor_display_empty :: proc(t: ^testing.T) {
	text := str_runes("")
	line, col := input_cursor_to_display(text, 0, 10)
	testing.expect(t, line == 0, "empty: cursor line 0")
	testing.expect(t, col == 0, "empty: cursor col 0")
}

@(test)
cursor_display_start :: proc(t: ^testing.T) {
	text := str_runes("hello")
	line, col := input_cursor_to_display(text, 0, 10)
	testing.expect(t, line == 0, "at start → line 0")
	testing.expect(t, col == 0, "at start → col 0")
}

@(test)
cursor_display_end :: proc(t: ^testing.T) {
	text := str_runes("hello")
	line, col := input_cursor_to_display(text, 5, 10)
	testing.expect(t, line == 0, "past end → line 0")
	testing.expect(t, col == 5, "past end → col 5")
}

@(test)
cursor_display_middle :: proc(t: ^testing.T) {
	text := str_runes("hello")
	line, col := input_cursor_to_display(text, 3, 10)
	testing.expect(t, line == 0, "mid → line 0")
	testing.expect(t, col == 3, "mid → col 3")
}

@(test)
cursor_display_wrapped :: proc(t: ^testing.T) {
	text := str_runes("abcdefghij")
	// max_w=5 → lines: [0,5) [5,10)
	line, col := input_cursor_to_display(text, 7, 5)
	testing.expect(t, line == 1, "pos 7 at w=5 → line 1")
	testing.expect(t, col == 2, "pos 7 at w=5 → col 2")
}

@(test)
cursor_display_at_wrap_boundary :: proc(t: ^testing.T) {
	text := str_runes("abcdefghij")
	// lines: [0,5) [5,10)
	line, col := input_cursor_to_display(text, 5, 5)
	testing.expect(t, line == 1, "pos 5 at w=5 → line 1")
	testing.expect(t, col == 0, "pos 5 at w=5 → col 0")
}

@(test)
cursor_display_across_newline :: proc(t: ^testing.T) {
	text := str_runes("ab\ncd")
	// lines: [0,2) "ab", [3,5) "cd"
	line, col := input_cursor_to_display(text, 4, 10)
	testing.expect(t, line == 1, "pos 4 (in 'cd') → line 1")
	testing.expect(t, col == 1, "pos 4 (in 'cd') → col 1")
}

@(test)
cursor_display_before_newline :: proc(t: ^testing.T) {
	text := str_runes("ab\ncd\nef")
	// lines: [0,2) "ab", [3,5) "cd", [6,8) "ef"
	line, col := input_cursor_to_display(text, 2, 10)
	testing.expect(t, line == 0, "pos 2 (end of 'ab') → line 0")
	testing.expect(t, col == 2, "pos 2 (end of 'ab') → col 2")
	line, col = input_cursor_to_display(text, 5, 10)
	testing.expect(t, line == 1, "pos 5 (end of 'cd') → line 1")
	testing.expect(t, col == 2, "pos 5 (end of 'cd') → col 2")
}

// ── input_display_to_cursor tests ──

@(test)
display_cursor_roundtrip :: proc(t: ^testing.T) {
	text := str_runes("hello")
	for i in 0 ..= 5 {
		line, col := input_cursor_to_display(text, i, 10)
		cursor := input_display_to_cursor(text, line, col, 10)
		testing.expect(
			t,
			cursor == i,
			fmt.tprintf("roundtrip pos %d → (%d,%d) → %d", i, line, col, cursor),
		)
	}
}

@(test)
display_cursor_roundtrip_wrapped :: proc(t: ^testing.T) {
	text := str_runes("abcdefghij")
	for i in 0 ..= 10 {
		line, col := input_cursor_to_display(text, i, 5)
		cursor := input_display_to_cursor(text, line, col, 5)
		testing.expect(
			t,
			cursor == i,
			fmt.tprintf("roundtrip wrapped pos %d → (%d,%d) → %d", i, line, col, cursor),
		)
	}
}

// Every cursor position has a cell of its own, also around soft breaks.
@(test)
display_cursor_roundtrip_word_wrapped :: proc(t: ^testing.T) {
	text := str_runes("te anunț  mai tîrziu 😎 abcdefghijk")
	for w in 2 ..= 12 {
		for i in 0 ..= len(text) {
			line, col := input_cursor_to_display(text, i, w)
			testing.expect(t, col < w, fmt.tprintf("w=%d pos %d: col %d off the row", w, i, col))
			cursor := input_display_to_cursor(text, line, col, w)
			testing.expect(
				t,
				cursor == i,
				fmt.tprintf("w=%d pos %d → (%d,%d) → %d", w, i, line, col, cursor),
			)
		}
	}
}

@(test)
display_cursor_up_to_shorter_row :: proc(t: ^testing.T) {
	text := str_runes("ab longword")
	// max_w=8 → rows: "ab ", "longword"
	cursor := input_display_to_cursor(text, 0, 6, 8)
	testing.expect_value(t, cursor, 2)
}

@(test)
display_cursor_clamped :: proc(t: ^testing.T) {
	text := str_runes("ab")
	cursor := input_display_to_cursor(text, 0, 100, 10)
	testing.expect(t, cursor == 2, "col 100 on 2-char line → cursor 2")
}

@(test)
display_cursor_past_last_line :: proc(t: ^testing.T) {
	text := str_runes("ab")
	cursor := input_display_to_cursor(text, 99, 0, 10)
	testing.expect(t, cursor == 2, "line 99 on 1-line text → cursor at end")
}

// A wide grapheme that does not fit leaves its row one cell short. A column
// past that row's text must not fall through to the start of the next row.
@(test)
display_cursor_past_soft_row_stays_on_it :: proc(t: ^testing.T) {
	text := str_runes("ab日cd")
	// max_w=3 → rows: "ab", "日c", "d"
	cursor := input_display_to_cursor(text, 0, 2, 3)
	testing.expect_value(t, cursor, 1)
	line, _ := input_cursor_to_display(text, cursor, 3)
	testing.expect_value(t, line, 0)
}

// ── input_box_ensure_cursor_visible tests ──

@(test)
ensure_visible_no_scroll_needed :: proc(t: ^testing.T) {
	box: InputBox
	fill_text(&box, "hi")
	box.cursor_pos = 1
	box.scroll_offset = 0
	input_box_ensure_cursor_visible(&box, 10)
	testing.expect(t, box.scroll_offset == 0, "single line, no scroll needed")
}

@(test)
ensure_visible_cursor_above_viewport :: proc(t: ^testing.T) {
	box: InputBox
	fill_text(&box, "abcdefghijklmnopqrstuvw")
	box.cursor_pos = 2 // line 0, col 2
	box.scroll_offset = 3 // viewport shows lines 3-5
	input_box_ensure_cursor_visible(&box, 5)
	testing.expect(t, box.scroll_offset == 0, "scroll up to show cursor on line 0")
}

@(test)
ensure_visible_cursor_below_viewport :: proc(t: ^testing.T) {
	box: InputBox
	fill_text(&box, "abcdefghijklmnopqrstuvwxyz0123456789ABCD")
	// width 5 → 8 rows; viewport now shows rows 0-5.
	box.scroll_offset = 0
	box.cursor_pos = 38 // last row (row 7)
	input_box_ensure_cursor_visible(&box, 5)
	testing.expect_value(t, box.scroll_offset, 2)
}

@(test)
ensure_visible_uses_six_visible_lines :: proc(t: ^testing.T) {
	box: InputBox
	fill_text(&box, "abcdefghijklmnopqrstuvwxyz01234")
	// width 5 → 6 rows exactly (5 full rows + 4 chars): cursor on row 5 fits.
	box.cursor_pos = 25
	box.scroll_offset = 0
	input_box_ensure_cursor_visible(&box, 5)
	testing.expect_value(t, box.scroll_offset, 0)
}

@(test)
ensure_visible_empty_text :: proc(t: ^testing.T) {
	box: InputBox
	box.cursor_pos = 0
	box.scroll_offset = 5 // some stale scroll value
	input_box_ensure_cursor_visible(&box, 10)
	testing.expect(t, box.scroll_offset == 0, "empty text → scroll 0")
}
