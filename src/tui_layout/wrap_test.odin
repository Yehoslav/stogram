package tui_layout

import "core:fmt"
import "core:strings"
import "core:testing"

// rows joins the drawable text of every wrapped row with '|'.
@(private = "file")
rows :: proc(text: string, max_w: int, mode := Wrap_Mode.Word) -> string {
	lines := wrap_lines(text, max_w, mode)
	parts := make([dynamic]string, 0, len(lines), context.temp_allocator)
	for l in lines {
		append(&parts, wrap_line_text(text, l))
	}
	return strings.join(parts[:], "|", context.temp_allocator)
}

@(private = "file")
expect_rows :: proc(
	t: ^testing.T,
	text: string,
	max_w: int,
	want: string,
	mode := Wrap_Mode.Word,
	loc := #caller_location,
) {
	got := rows(text, max_w, mode)
	testing.expect(
		t,
		got == want,
		fmt.tprintf("wrap(%q, %d): got %q, want %q", text, max_w, got, want),
		loc = loc,
	)
}

@(test)
wrap_empty_text_is_one_row :: proc(t: ^testing.T) {
	lines := wrap_lines("", 10)
	testing.expect_value(t, len(lines), 1)
	testing.expect_value(t, lines[0], Wrap_Line{})
}

@(test)
wrap_fits_on_one_row :: proc(t: ^testing.T) {
	expect_rows(t, "hello world", 11, "hello world")
	expect_rows(t, "hello world", 80, "hello world")
}

@(test)
wrap_breaks_at_whitespace :: proc(t: ^testing.T) {
	expect_rows(t, "hello world", 10, "hello|world")
	expect_rows(t, "hello world", 5, "hello|world")
	expect_rows(t, "one two three four", 9, "one two|three|four")
}

@(test)
wrap_drops_whitespace_at_soft_break :: proc(t: ^testing.T) {
	expect_rows(t, "aaa   bbb", 6, "aaa|bbb")
	expect_rows(t, "aa  b", 3, "aa|b")
	expect_rows(t, "hello   ", 5, "hello")
}

@(test)
wrap_keeps_inner_and_leading_whitespace :: proc(t: ^testing.T) {
	expect_rows(t, "a  b", 10, "a  b")
	expect_rows(t, "  indented line", 10, "  indented|line")
}

// The bug this module replaces: a word wider than the row used to stay on one
// row and lose everything past the right edge.
@(test)
wrap_splits_word_wider_than_row :: proc(t: ^testing.T) {
	expect_rows(t, "abcdefghij", 4, "abcd|efgh|ij")
	expect_rows(t, "see https://example.com/a/b now", 10, "see|https://ex|ample.com/|a/b now")
}

@(test)
wrap_long_word_starts_on_its_own_row :: proc(t: ^testing.T) {
	expect_rows(t, "hi aaaaaaaaaa", 5, "hi|aaaaa|aaaaa")
}

@(test)
wrap_hard_newlines :: proc(t: ^testing.T) {
	expect_rows(t, "ab\ncd", 10, "ab|cd")
	expect_rows(t, "ab\n\ncd", 10, "ab||cd")
	expect_rows(t, "ab\n", 10, "ab|")
	expect_rows(t, "\n\n", 10, "||")
	expect_rows(t, "ab\r\ncd", 10, "ab|cd")
}

@(test)
wrap_soft_break_before_newline_adds_no_blank_row :: proc(t: ^testing.T) {
	expect_rows(t, "hello \nworld", 5, "hello|world")
	expect_rows(t, "hello\nworld", 5, "hello|world")
}

@(test)
wrap_counts_wide_graphemes_as_two_cells :: proc(t: ^testing.T) {
	expect_rows(t, "日本語のテキスト", 6, "日本語|のテキ|スト")
	lines := wrap_lines("日本語", 6)
	testing.expect_value(t, lines[0].width, 6)
}

@(test)
wrap_width_below_one_still_progresses :: proc(t: ^testing.T) {
	expect_rows(t, "abc", 0, "a|b|c")
	expect_rows(t, "日本", 1, "日|本")
}

@(test)
wrap_tab_is_one_space :: proc(t: ^testing.T) {
	expect_rows(t, "a\tb", 10, "a b")
	expect_rows(t, "aaa\tbbb", 4, "aaa|bbb")
}

@(test)
wrap_edit_mode_keeps_words_whole :: proc(t: ^testing.T) {
	expect_rows(t, "hello world", 8, "hello |world", .Edit)
	expect_rows(t, "te anunț 😎", 7, "te |anunț |😎", .Edit)
	expect_rows(t, "ab\ncd", 10, "ab|cd", .Edit)
}

@(test)
wrap_edit_mode_keeps_every_space :: proc(t: ^testing.T) {
	expect_rows(t, "aa   b", 4, "aa  | b", .Edit)
	expect_rows(t, "  ab", 3, "  |ab", .Edit)
	expect_rows(t, "ab ", 10, "ab ", .Edit)
	// "world" fits after "hi " only without its space, so both move down.
	expect_rows(t, "hi world", 8, "hi world", .Edit)
	expect_rows(t, "hi world ", 8, "hi |world ", .Edit)
}

@(test)
wrap_edit_mode_splits_word_wider_than_row :: proc(t: ^testing.T) {
	expect_rows(t, "abcdefgh", 5, "abcde|fgh", .Edit)
	expect_rows(t, "hi abcdefgh ij", 6, "hi |abcdef|gh ij", .Edit)
}

// Every byte must belong to exactly one row so cursors can be located.
@(test)
wrap_rows_tile_the_source :: proc(t: ^testing.T) {
	texts := []string {
		"hello world",
		"aaa   bbb",
		"hello \nworld\n",
		"see https://example.com/a/b now",
		"  lead\n\n\ttab 日本語 x",
	}
	for text in texts {
		for mode in Wrap_Mode {
			for w in 1 ..= 12 {
				lines := wrap_lines(text, w, mode)
				pos := 0
				for l in lines {
					ok := l.start == pos && l.start <= l.end && l.end <= l.next
					testing.expect(
						t,
						ok,
						fmt.tprintf("%q w=%d %v: row %v does not follow byte %d", text, w, mode, l, pos),
					)
					pos = l.next
				}
				testing.expect(
					t,
					pos == len(text),
					fmt.tprintf("%q w=%d %v: rows end at %d", text, w, mode, pos),
				)
			}
		}
	}
}

@(test)
wrap_locate_maps_offsets_to_rows :: proc(t: ^testing.T) {
	text := "aaa bbbbbb"
	lines := wrap_lines(text, 8)
	testing.expect_value(t, len(lines), 2)
	testing.expect_value(t, wrap_locate(lines[:], 0), 0)
	testing.expect_value(t, wrap_locate(lines[:], 3), 0) // before the eaten space
	testing.expect_value(t, wrap_locate(lines[:], 4), 1) // start of "bbbbbb"
	testing.expect_value(t, wrap_locate(lines[:], 6), 1)
	testing.expect_value(t, wrap_locate(lines[:], len(text)), 1)
}

@(test)
wrap_input_adds_cursor_row_after_full_last_row :: proc(t: ^testing.T) {
	full := wrap_input_lines("abcde", 5)
	testing.expect_value(t, len(full), 2)
	testing.expect_value(t, wrap_locate(full[:], 5), 1)

	partial := wrap_input_lines("abcd", 5)
	testing.expect_value(t, len(partial), 1)

	after_newline := wrap_input_lines("abcde\n", 5)
	testing.expect_value(t, len(after_newline), 2)
}
