package notcurses

import "core:strings"
import "core:unicode/utf8"

// Sanitize text for notcurses rendering:
//   - Strip VS16 (U+FE0F) — causes rendering corruption in notcurses 3.0.17
//   - Strip skin tone modifiers (U+1F3FB–U+1F3FF) — not rendered by many terminals
//   - Replace ZWJ sequences (U+200D) with ☒ — composed emoji break notcurses
// If notcurses fixes these issues upstream, this function can be removed.
sanitize_text :: proc(s: string) -> string {
	REPLACEMENT :: "❌"
	clusters, _, _, _ := utf8.decode_grapheme_clusters(s, true, context.temp_allocator)
	defer delete(clusters)
	has_changes := false
	total := 0
	for i in 0 ..< len(clusters) {
		start := clusters[i].byte_index
		end := len(s)
		if i + 1 < len(clusters) {end = clusters[i + 1].byte_index}
		cl := s[start:end]
		if _has_zwj(cl) {
			total += len(REPLACEMENT)
			has_changes = true
		} else {
			for _, o in cl {
				r, sz := utf8.decode_rune_in_string(cl[o:])
				if sz == 0 {break}
				if r != 0xFE0F &&
				   (r < 0x1F3FB || r > 0x1F3FF) {total += sz} else {has_changes = true}
			}
		}
	}
	if !has_changes {return s}
	buf := make([]u8, total, context.temp_allocator)
	bo := 0
	for i in 0 ..< len(clusters) {
		start := clusters[i].byte_index
		end := len(s)
		if i + 1 < len(clusters) {end = clusters[i + 1].byte_index}
		cl := s[start:end]
		if _has_zwj(cl) {
			copy(buf[bo:], REPLACEMENT)
			bo += len(REPLACEMENT)
		} else {
			for _, o in cl {
				r, sz := utf8.decode_rune_in_string(cl[o:])
				if sz == 0 {break}
				if r != 0xFE0F && (r < 0x1F3FB || r > 0x1F3FF) {
					copy(buf[bo:], cl[o:o + sz])
					bo += sz
				}
			}
		}
	}
	return string(buf)
}

@(private)
_has_zwj :: proc(cl: string) -> bool {
	for _, o in cl {
		r, sz := utf8.decode_rune_in_string(cl[o:])
		if sz == 0 {break}
		if r == 0x200D {return true}
	}
	return false
}
