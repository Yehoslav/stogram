package tui_layout

import "core:strings"
import "core:unicode/utf8"

Wrap_Mode :: enum {
	Word, // break at whitespace; a word wider than the row is split
	Char, // fill every row grapheme by grapheme (text editors)
}

// Wrap_Line is one visual row of wrapped text, as byte offsets into the source
// string. The [start, next) ranges of consecutive rows tile the whole source,
// so any byte offset (a cursor, a selection edge) belongs to exactly one row.
Wrap_Line :: struct {
	start: int, // first byte drawn on this row
	end:   int, // one past the last byte drawn
	next:  int, // start of the following row: skips the newline or the whitespace a soft break ate
	width: int, // cells occupied by text[start:end]
}

// wrap_lines breaks text into rows at most max_w cells wide.
//
// Hard newlines always end a row; a trailing newline yields a final empty row.
// In Word mode a row ends at the last whitespace that fits and that whitespace
// is not carried onto the next row; a word wider than max_w starts on its own
// row and is split at grapheme boundaries, so no text is ever lost. Leading
// whitespace of a paragraph is kept. Widths are terminal cells, so wide
// graphemes (CJK, emoji) count as two.
//
// The result always has at least one row.
wrap_lines :: proc(
	text: string,
	max_w: int,
	mode := Wrap_Mode.Word,
	allocator := context.temp_allocator,
) -> [dynamic]Wrap_Line {
	lines := make([dynamic]Wrap_Line, 0, 4, allocator)
	if len(text) == 0 {
		append(&lines, Wrap_Line{})
		return lines
	}
	limit := max(max_w, 1)

	gs, _, _, _ := utf8.decode_grapheme_clusters(text, true, context.temp_allocator)
	n := len(gs)

	start_of :: proc(gs: []utf8.Grapheme, text: string, i: int) -> int {
		return gs[i].byte_index if i < len(gs) else len(text)
	}
	is_newline :: proc(gs: []utf8.Grapheme, text: string, i: int) -> bool {
		// "\r\n" is a single grapheme cluster, so test the cluster's last byte.
		return text[start_of(gs, text, i + 1) - 1] == '\n'
	}
	is_space :: proc(gs: []utf8.Grapheme, text: string, i: int) -> bool {
		b := text[gs[i].byte_index]
		return b == ' ' || b == '\t'
	}
	cells :: proc(gs: []utf8.Grapheme, text: string, i: int) -> int {
		// Tabs are drawn as a single space (see wrap_line_text).
		return 1 if text[gs[i].byte_index] == '\t' else gs[i].width
	}

	ended_on_newline := false
	i := 0
	for i < n {
		row := i
		w := 0
		brk := -1 // start of the latest whitespace run that follows a word on this row
		brk_w := 0
		j := i
		for j < n && !is_newline(gs[:], text, j) {
			gw := cells(gs[:], text, j)
			if w + gw > limit && j > row {break}
			if mode == .Word &&
			   j > row &&
			   is_space(gs[:], text, j) &&
			   !is_space(gs[:], text, j - 1) {
				brk = j
				brk_w = w
			}
			w += gw
			j += 1
		}

		end_g := j
		next_g := j
		ended_on_newline = false
		if j < n && !is_newline(gs[:], text, j) {
			// Grapheme j does not fit: soft break.
			if mode == .Word {
				if is_space(gs[:], text, j) {
					// The row is full and whitespace follows: drop the whole
					// run, including the part of it that fitted.
					if j > row && is_space(gs[:], text, j - 1) && brk >= 0 {
						end_g = brk
						w = brk_w
					}
				} else if brk >= 0 {
					// Mid-word: go back to the whitespace before the word.
					end_g = brk
					w = brk_w
				}
				// else: one word wider than the row, split it at j.
				next_g = end_g
				for next_g < n && is_space(gs[:], text, next_g) {
					next_g += 1
				}
			}
		}
		if next_g < n && is_newline(gs[:], text, next_g) {
			next_g += 1
			ended_on_newline = true
		}

		append(
			&lines,
			Wrap_Line {
				start = start_of(gs[:], text, row),
				end = start_of(gs[:], text, end_g),
				next = start_of(gs[:], text, next_g),
				width = w,
			},
		)
		i = next_g
	}

	if ended_on_newline {
		append(&lines, Wrap_Line{len(text), len(text), len(text), 0})
	}
	return lines
}

// wrap_input_lines wraps editable text: Char mode, plus one empty row when the
// last row is full so a cursor at the end of the text always has a cell.
wrap_input_lines :: proc(
	text: string,
	max_w: int,
	allocator := context.temp_allocator,
) -> [dynamic]Wrap_Line {
	lines := wrap_lines(text, max_w, .Char, allocator)
	last := lines[len(lines) - 1]
	if last.width >= max(max_w, 1) && last.start < len(text) {
		append(&lines, Wrap_Line{len(text), len(text), len(text), 0})
	}
	return lines
}

// wrap_locate returns the index of the row that holds byte offset pos.
// An offset on a soft break belongs to the row that starts there.
wrap_locate :: proc(lines: []Wrap_Line, pos: int) -> int {
	for l, i in lines {
		if pos < l.next {return i}
	}
	return max(len(lines) - 1, 0)
}

// wrap_line_text returns the drawable text of a row. It aliases the source
// string unless the row holds a tab, which is drawn as one space.
wrap_line_text :: proc(
	text: string,
	line: Wrap_Line,
	allocator := context.temp_allocator,
) -> string {
	s := text[line.start:line.end]
	if strings.index_byte(s, '\t') < 0 {return s}
	out, _ := strings.replace_all(s, "\t", " ", allocator)
	return out
}
