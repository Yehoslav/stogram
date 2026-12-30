package tui_layout

import "core:strings"
import "core:unicode/utf8"

Wrap_Mode :: enum {
	Word, // break at whitespace; a word wider than the row is split
	Edit, // break after whitespace and keep it on the row (text editors)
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
// Edit mode also keeps words whole but drops nothing: a space stays on the row
// of the word before it, and a word moves down together with that space if both
// do not fit. Every character has a cell, so a cursor can be drawn on it.
//
// The result always has at least one row.
wrap_lines :: proc(
	text: string,
	max_w: int,
	mode := Wrap_Mode.Word,
	allocator := context.temp_allocator,
) -> [dynamic]Wrap_Line {
	lines := make([dynamic]Wrap_Line, 0, 4, allocator)
	limit := max(max_w, 1)

	pos := 0
	for {
		nl := strings.index_byte(text[pos:], '\n')
		stop := len(text) if nl < 0 else pos + nl
		next := len(text) if nl < 0 else stop + 1
		end := stop
		if end > pos && text[end - 1] == '\r' {end -= 1}

		wrap_paragraph(&lines, text, pos, end, limit, mode)
		lines[len(lines) - 1].next = next

		if nl < 0 {break}
		pos = next
	}
	return lines
}

// wrap_paragraph appends the rows of text[start:end], which holds no newline.
// It always appends at least one row; the caller sets the last row's `next`.
@(private = "file")
wrap_paragraph :: proc(
	lines: ^[dynamic]Wrap_Line,
	text: string,
	start, end, limit: int,
	mode: Wrap_Mode,
) {
	is_space :: proc(b: u8) -> bool {return b == ' ' || b == '\t'}

	row := Wrap_Line {
		start = start,
		end   = start,
	}
	i := start
	if mode == .Edit {
		for i < end {
			// One token: a word and the whitespace character after it.
			tok := i
			for i < end && !is_space(text[i]) {i += 1}
			tok_w := text_cells(text[tok:i])
			if i < end {
				i += 1
				tok_w += 1
			}

			if row.width + tok_w > limit {
				if row.end > row.start {
					row.next = tok
					append(lines, row)
				}
				// Splits only a token wider than a whole row.
				row.start, row.width = split_chunk(lines, text, tok, i, limit)
			} else {
				row.width += tok_w
			}
			row.end = i
		}
		append(lines, row)
		return
	}

	for i < end {
		// One token: a whitespace run and the word after it.
		ws := i
		for i < end && is_space(text[i]) {i += 1}
		word := i
		for i < end && !is_space(text[i]) {i += 1}
		ws_w := word - ws

		if word == i {
			// Whitespace that ends the paragraph: kept only if all of it fits.
			if row.width + ws_w <= limit {
				row.end = i
				row.width += ws_w
			}
			break
		}

		word_w := text_cells(text[word:i])
		if row.width + ws_w + word_w <= limit {
			row.end = i
			row.width += ws_w + word_w
			continue
		}

		chunk := ws // an empty row takes its leading whitespace with the word
		if row.end > row.start {
			// Soft break: the row ends before the whitespace, which is dropped.
			row.next = word
			append(lines, row)
			row = Wrap_Line {
				start = word,
				end   = word,
			}
			chunk = word
			if word_w <= limit {
				row.end = i
				row.width = word_w
				continue
			}
		}
		// Wider than a whole row: split it, the tail stays on the open row.
		row.start, row.width = split_chunk(lines, text, chunk, i, limit)
		row.end = i
	}
	append(lines, row)
}

// split_chunk appends full rows cut from text[start:end] at grapheme
// boundaries and returns the start and width of the tail that fits on a row.
// A grapheme wider than the limit still gets a row, so it always progresses.
@(private = "file")
split_chunk :: proc(
	lines: ^[dynamic]Wrap_Line,
	text: string,
	start, end, limit: int,
) -> (
	tail: int,
	tail_w: int,
) {
	tail = start
	if is_single_cell_ascii(text[start:end]) {
		for end - tail > limit {
			append(lines, Wrap_Line{tail, tail + limit, tail + limit, limit})
			tail += limit
		}
		return tail, end - tail
	}

	gs, _, _, _ := utf8.decode_grapheme_clusters(text[start:end], true, context.temp_allocator)
	for g in gs {
		at := start + g.byte_index
		gw := 1 if text[at] == '\t' else g.width
		if tail_w + gw > limit && at > tail {
			append(lines, Wrap_Line{tail, at, at, tail_w})
			tail = at
			tail_w = 0
		}
		tail_w += gw
	}
	return
}

// is_single_cell_ascii reports whether every byte is one terminal cell wide:
// printable ASCII, or a tab (drawn as one space, see wrap_line_text).
@(private = "file")
is_single_cell_ascii :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		b := s[i]
		if (b < 0x20 && b != '\t') || b >= 0x7f {return false}
	}
	return true
}

// text_cells is the width of s in terminal cells. Most words are plain ASCII
// and need no grapheme segmentation.
@(private = "file")
text_cells :: proc(s: string) -> int {
	if is_single_cell_ascii(s) {return len(s)}
	_, _, w := utf8.grapheme_count(s)
	return w
}

// wrap_input_lines wraps editable text: Edit mode, plus one empty row when the
// last row is full so a cursor at the end of the text always has a cell.
wrap_input_lines :: proc(
	text: string,
	max_w: int,
	allocator := context.temp_allocator,
) -> [dynamic]Wrap_Line {
	lines := wrap_lines(text, max_w, .Edit, allocator)
	last := lines[len(lines) - 1]
	if last.width >= max(max_w, 1) && last.start < len(text) {
		append(&lines, Wrap_Line{len(text), len(text), len(text), 0})
	}
	return lines
}

// wrap_row_starts_logical_line reports whether wrapped row i begins a new
// hard newline-delimited line (as opposed to continuing the previous row after
// a soft wrap).
wrap_row_starts_logical_line :: proc(text: string, lines: []Wrap_Line, i: int) -> bool {
	if i <= 0 do return true
	prev := lines[i - 1]
	row := lines[i]
	if row.start > prev.end {
		return strings.index_byte(text[prev.end:row.start], '\n') >= 0
	}
	return false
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
