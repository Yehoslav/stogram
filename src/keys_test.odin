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
effect_runes_fallback_id :: proc(t: ^testing.T) {
	ni := nc.NcInput{id = 'ę'}
	out: [4]rune
	n := effect_runes(ni, &out)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, out[0], 'ę')
}
