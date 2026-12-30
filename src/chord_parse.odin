package main

import "core:strings"
import "core:unicode/utf8"

import nc "notcurses"

@(private)
chord_lower :: proc(s: string, allocator := context.temp_allocator) -> string {
	b :=strings.builder_make_len_cap(0, len(s), allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= 'A' && c <= 'Z' do c += 32
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

@(private)
parse_named_key :: proc(name: string) -> (u32, bool) {
	switch name {
	case "enter", "return":
		return 13, true
	case "esc", "escape":
		return nc.NCKEY_ESC, true
	case "tab":
		return 9, true
	case "space":
		return ' ', true
	case "backspace", "bs":
		return 127, true
	case "del", "delete":
		return nc.NCKEY_DEL, true
	case "up":
		return nc.NCKEY_UP, true
	case "down":
		return nc.NCKEY_DOWN, true
	case "left":
		return nc.NCKEY_LEFT, true
	case "right":
		return nc.NCKEY_RIGHT, true
	case "pgup", "pageup":
		return nc.NCKEY_PGUP, true
	case "pgdn", "pagedown":
		return nc.NCKEY_PGDOWN, true
	case "home":
		return nc.NCKEY_HOME, true
	case "end":
		return nc.NCKEY_END, true
	}
	return 0, false
}

@(private)
parse_key_token :: proc(raw: string) -> (KeyStroke, bool) {
	if len(raw) == 0 do return {}, false
	tok := raw
	mods: Mods = {}
	// Parse leading Mod- prefixes (C-, S-, M-/Alt-, Super-, Hyper-, Meta-).
	for {
		dash := strings.index_byte(tok, '-')
		if dash <= 0 || dash == len(tok) - 1 do break
		prefix := chord_lower(tok[:dash])
		mod: Mods
		matched := true
		switch prefix {
		case "c", "ctrl", "control":
			mod = {.CTRL}
		case "s", "shift":
			mod = {.SHIFT}
		case "m", "a", "alt":
			mod = {.ALT}
		case "meta":
			mod = {.META}
		case "super", "d":
			mod = {.SUPER}
		case "hyper":
			mod = {.HYPER}
		case:
			matched = false
		}
		if !matched do break
		mods += mod
		tok = tok[dash + 1:]
	}
	lower := chord_lower(tok)
	if key, ok := parse_named_key(lower); ok {
		return {key = key, mods = mods}, true
	}
	// Single rune key (UTF-8 aware).
	r, size := utf8.decode_rune_in_string(tok)
	if size == 0 || size != len(tok) do return {}, false
	key := u32(r)
	if key >= 'A' && key <= 'Z' {
		if !(.SHIFT in mods) && !(.CTRL in mods) {
			mods += {.SHIFT}
		}
		key += 32
	}
	return {key = key, mods = mods}, true
}

// parse_chord_string parses config/Lua key notation such as "g r", "<C-r>",
// "<S-Enter>", "G", "?" or "<Space>". The result is allocated with allocator;
// the caller owns it.
parse_chord_string :: proc(
	s: string,
	allocator := context.allocator,
) -> (chord: KeyChord, ok: bool) {
	strokes := make([dynamic]KeyStroke, 0, 4, context.temp_allocator)
	i := 0
	for i < len(s) {
		for i < len(s) && (s[i] == ' ' || s[i] == '\t') {i += 1}
		if i >= len(s) do break
		token: string
		if s[i] == '<' {
			close := strings.index_byte(s[i + 1:], '>')
			if close < 0 do return nil, false
			token = s[i + 1:i + 1 + close]
			i = i + 1 + close + 1
		} else {
			start := i
			for i < len(s) && s[i] != ' ' && s[i] != '\t' {i += 1}
			token = s[start:i]
		}
		stroke, stroke_ok := parse_key_token(token)
		if !stroke_ok do return nil, false
		if len(strokes) >= MAX_CHORD_STROKES do return nil, false
		append(&strokes, stroke)
	}
	if len(strokes) == 0 do return nil, false
	result := make([]KeyStroke, len(strokes), allocator)
	copy(result, strokes[:])
	return result, true
}
