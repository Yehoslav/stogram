package main

import "core:testing"

import nc "notcurses"

@(test)
effect_runes_associated_text_single :: proc(t: ^testing.T) {
	ni := nc.NcInput{id = 0, eff_text = {0x0119, 0, 0, 0}}
	out: [4]rune
	n := effect_runes(ni, &out)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, out[0], 'ę')
}

@(test)
effect_runes_associated_text_multi :: proc(t: ^testing.T) {
	// IME/Compose can report base + combining mark as multiple codepoints.
	ni := nc.NcInput{id = 0, eff_text = {u32('e'), 0x0328, 0, 0}}
	out: [4]rune
	n := effect_runes(ni, &out)
	testing.expect_value(t, n, 2)
	testing.expect_value(t, out[0], 'e')
	testing.expect_value(t, out[1], '\u0328')
}

@(test)
canonicalize_legacy_alt_flag :: proc(t: ^testing.T) {
	// notcurses' legacy ESC+key path sets the deprecated `alt` bool but
	// leaves `modifiers` empty.
	ni := nc.NcInput{id = 'e', alt = true}
	stroke := canonicalize_key(ni)
	testing.expect_value(t, stroke.key, u32('e'))
	testing.expect_value(t, stroke.mods, M_ALT)

	ni2 := nc.NcInput{id = 'a', alt = true}
	stroke2 := canonicalize_key(ni2)
	testing.expect_value(t, stroke2.key, u32('a'))
	testing.expect_value(t, stroke2.mods, M_ALT)
}

@(test)
canonicalize_ctrl_caret_legacy_char :: proc(t: ^testing.T) {
	// Legacy terminals send Ctrl+^ / Ctrl+6 as ASCII 0x1e.
	stroke := canonicalize_key(nc.NcInput{id = 0x1e})
	testing.expect_value(t, stroke.key, u32('^'))
	testing.expect_value(t, stroke.mods, M_CTRL)
}

@(test)
effect_runes_fallback_id :: proc(t: ^testing.T) {
	ni := nc.NcInput{id = 'ę'}
	out: [4]rune
	n := effect_runes(ni, &out)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, out[0], 'ę')
}

@(test)
canonicalize_shift_enter_variants :: proc(t: ^testing.T) {
	// Kitty keyboard protocol reports Shift+Enter as CSI 13;2u (or the
	// functional keypad code 57414;2u), which notcurses normalizes to
	// NCKEY_ENTER with the SHIFT modifier.
	for key in ([]rune{nc.NCKEY_ENTER, 13, 10}) {
		ni := nc.NcInput{id = key, modifiers = {.SHIFT}}
		stroke := canonicalize_key(ni)
		testing.expect_value(t, stroke.key, u32(key))
		testing.expect_value(t, stroke.mods, M_SHIFT)
	}

	// modifyOtherKeys (legacy terminals) sets the deprecated shift bool.
	ni := nc.NcInput{id = 13, shift = true}
	stroke := canonicalize_key(ni)
	testing.expect_value(t, stroke.key, u32(13))
	testing.expect_value(t, stroke.mods, M_SHIFT)
}
