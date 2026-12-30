package main

import "core:time"
import "core:unicode"
import "core:unicode/utf8"

import nc "notcurses"

// Bracketed-paste markers sent by the terminal around pasted text.
PASTE_START :: [6]rune{27, '[', '2', '0', '0', '~'}
PASTE_END :: [6]rune{27, '[', '2', '0', '1', '~'}

// How long an incomplete ESC prefix is held before being treated as a normal
// key sequence (allows the start marker to span multiple input reads).
PASTE_PREFIX_TIMEOUT :: 30 * time.Millisecond

PasteState :: struct {
	in_paste:       bool,
	text:           [dynamic]rune,
	prefix:         [dynamic]KeyPress,
	prefix_started: time.Time,
}

paste_destroy :: proc(p: ^PasteState) {
	delete(p.text)
	delete(p.prefix)
}

insert_pasted_text :: proc(app: ^App, text: string) {
	if app.focus != .Messages || app.active_idx < 0 || !input_box_active(app) do return
	if len(text) == 0 do return
	input_box_add_text(&app.input_box, text)
	input_box_ensure_cursor_visible(
		&app.input_box,
		max(
			app.cached_root_width -
				chat_list_reserved_width(app) -
				chat_info_reserved_width(app) -
				INPUT_CHROME_WIDTH,
			1,
		),
	)
}

flush_paste_prefix :: proc(app: ^App) {
	p := &app.paste
	for kp in p.prefix {
		handle_key(app, kp)
	}
	clear(&p.prefix)
}

flush_expired_paste_prefix :: proc(app: ^App, msgs: ^[dynamic]Msg) {
	p := &app.paste
	if p.in_paste || len(p.prefix) == 0 do return
	if time.since(p.prefix_started) < PASTE_PREFIX_TIMEOUT do return
	// Replay through the normal handler (not back into paste buffering) during
	// the Handle phase so standalone Esc/partial markers still take effect.
	append(msgs, Msg(PasteTimeout{}))
}

handle_paste_key :: proc(app: ^App, kp: KeyPress) {
	if kp.evtype == .Release do return

	p := &app.paste
	start_marker := PASTE_START
	if p.in_paste {
		r := kp.id
		if r == nc.NCKEY_ENTER || r == 13 {r = '\n'}
		append(&p.text, r)
		if len(p.text) >= len(PASTE_END) {
			base := len(p.text) - len(PASTE_END)
			match := true
			for er, i in PASTE_END {
				if p.text[base + i] != er {
					match = false
					break
				}
			}
			if match {
				if base > 0 {
					text := utf8.runes_to_string(p.text[:base], context.temp_allocator)
					insert_pasted_text(app, text)
				}
				clear(&p.text)
				p.in_paste = false
			}
		}
		return
	}

	if len(p.prefix) == 0 {
		if kp.id != PASTE_START[0] {
			handle_key(app, kp)
			return
		}
		append(&p.prefix, kp)
		p.prefix_started = time.now()
		return
	}

	// Legacy terminals report Alt+key as ESC followed immediately by the key.
	// Combine that pair into an Alt-modified event instead of delivering a
	// standalone Escape (which would cancel input/close overlays). '[' remains
	// reserved for the bracketed-paste prefix below.
	if len(p.prefix) == 1 && kp.id != '[' && unicode.is_graphic(rune(kp.id)) {
		alt := kp
		alt.modifiers = alt.modifiers + {.ALT}
		clear(&p.prefix)
		handle_key(app, alt)
		return
	}

	expected := start_marker[len(p.prefix)]
	if kp.id == expected {
		append(&p.prefix, kp)
		p.prefix_started = time.now()
		if len(p.prefix) == len(start_marker) {
			clear(&p.prefix)
			clear(&p.text)
			p.in_paste = true
		}
		return
	}

	// Not a paste marker after all: replay the held keys, then handle this one.
	flush_paste_prefix(app)
	handle_paste_key(app, kp)
}
