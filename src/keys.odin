package main

import nc "notcurses"

// ── Normalized key representation ──
//
// handle_key never inspects raw notcurses fields directly. Every event is first
// reduced to a canonical KeyStroke — a base key plus an exact modifier set.
// Bindings map a sequence of strokes (a chord, e.g. `g g`) to an Action. A
// single-stroke chord is just a one-element sequence. This is what makes "i",
// "S-i" and "C-i" three distinct keys instead of three ways to hit one handler,
// and lets multi-key chords share the same pure-data binding tables.
//
// Because bindings are pure data (keymatch tables), a user-config layer can
// later swap/override tables without touching any dispatch logic.

MAX_CHORD_STROKES :: 4

Mods :: bit_set[nc.KEY_MOD; u32]

KeyStroke :: struct {
	key:  u32,
	mods: Mods,
}

// KeyChord is an ordered sequence of strokes matched against a Binding.
KeyChord :: []KeyStroke

// Pre-built modifier sets for default bindings.
M_SHIFT :: Mods{nc.KEY_MOD.SHIFT}
M_CTRL :: Mods{nc.KEY_MOD.CTRL}
M_ALT :: Mods{nc.KEY_MOD.ALT}

// canonicalize_key normalizes a raw notcurses event into a KeyStroke:
//   - CAPSLOCK / NUMLOCK never change the meaning of a binding and are
//     stripped from the modifier set.
//   - Upper-case ASCII letters imply the SHIFT modifier unless Ctrl is held
//     (classic terminal mode reports "I" with no modifier bits; kitty-style
//     protocols report modifiers explicitly, but Ctrl+letter can surface as
//     an upper-case id without a shift bit — treat that as plain Ctrl+letter).
//   - Legacy control characters (0x01..0x1a) fold into their Ctrl+letter
//     form so both legacy and kitty keyboard protocol reach the same
//     binding. The values that double as real keys — BS(8), Tab(9), LF(10),
//     CR(13) — keep their plain identities.
canonicalize_key :: proc(ni: nc.NcInput) -> KeyStroke {
	mods := ni.modifiers - {.NUMLOCK, .CAPSLOCK}
	// Legacy terminal handling fills the deprecated booleans instead of
	// `modifiers` (e.g. ESC+key Alt combinations); fold them in.
	if ni.alt {mods += {.ALT}}
	if ni.shift {mods += {.SHIFT}}
	if ni.ctrl {mods += {.CTRL}}
	key := u32(ni.id)

	if key >= u32('A') && key <= u32('Z') {
		if !(.SHIFT in mods) && !(.CTRL in mods) {
			mods = mods + {.SHIFT}
		}
		key += 32
	}

	if mods == {} && key >= 1 && key <= 26 {
		switch key {
		case 8, 9, 10, 13:
			// Backspace / Tab / Enter double as Ctrl letters — keep as-is.
		case:
			mods = mods + {.CTRL}
			key += 96 // 0x01 -> 'a', 0x12 -> 'r', ...
		}
	}
	if mods == {} && key == 30 {
		// Terminal Ctrl+^ / Ctrl+6 (Record Separator).
		mods = mods + {.CTRL}
		key = '^'
	}

	return {key = key, mods = mods}
}

// effect_rune is the rune the key would produce as text (trusting eff_text,
// falling back to the id for plain presses). It is 0 for non-text events.
effect_rune :: proc(ni: nc.NcInput) -> rune {
	if r := rune(ni.eff_text[0]); r != 0 {
		return r
	}
	return ni.id
}

// effect_runes extracts all text codepoints reported for an event into dst and
// returns the count. Prefers associated text (which may contain multiple
// codepoints for composed/IME input); falls back to the key id on legacy
// terminals that report no associated text.
effect_runes :: proc(ni: nc.NcInput, dst: ^[4]rune) -> int {
	if ni.eff_text[0] != 0 {
		n := 0
		for v in ni.eff_text {
			if v == 0 {break}
			dst^[n] = rune(v)
			n += 1
		}
		return n
	}
	if r := rune(ni.id); r != 0 {
		dst^[0] = r
		return 1
	}
	return 0
}

// insertable reports whether a stroke may be treated as plain text. Only SHIFT
// and ALT are safe companions for a printable char; Ctrl/Super/Hyper/Meta are
// always structural and must be explicit bindings to do anything.
insertable :: proc(stroke: KeyStroke) -> bool {
	return stroke.mods & {.CTRL, .SUPER, .HYPER, .META} == {}
}