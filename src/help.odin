package main

import "core:fmt"
import "core:strings"

import nc "notcurses"
import tui "tui_layout"

// ── Keybind presentation ──

format_key_stroke :: proc(s: KeyStroke) -> string {
	// Canonical shift+letter chords are uppercase letters (G, M, I, ...).
	if s.mods == M_SHIFT && s.key >= 'a' && s.key <= 'z' {
		return fmt.tprintf("%c", rune(s.key - 32))
	}

	name: string
	switch s.key {
	case ' ':
		name = "Space"
	case 8, 127, nc.NCKEY_BACKSPACE:
		name = "Backspace"
	case 9:
		name = "Tab"
	case 10, 13, nc.NCKEY_ENTER:
		name = "Enter"
	case 27:
		name = "Esc"
	case nc.NCKEY_DEL:
		name = "Del"
	case nc.NCKEY_UP:
		name = "↑"
	case nc.NCKEY_DOWN:
		name = "↓"
	case nc.NCKEY_LEFT:
		name = "←"
	case nc.NCKEY_RIGHT:
		name = "→"
	case nc.NCKEY_PGUP:
		name = "PgUp"
	case nc.NCKEY_PGDOWN:
		name = "PgDn"
	case nc.NCKEY_HOME:
		name = "Home"
	case nc.NCKEY_END:
		name = "End"
	case:
		if s.key >= 32 && s.key < 127 {
			name = fmt.tprintf("%c", rune(s.key))
		} else {
			name = fmt.tprintf("U+%04X", s.key)
		}
	}

	prefix := ""
	if .CTRL in s.mods {prefix = fmt.tprintf("%sCtrl+", prefix)}
	if .ALT in s.mods {prefix = fmt.tprintf("%sAlt+", prefix)}
	if .SUPER in s.mods {prefix = fmt.tprintf("%sSuper+", prefix)}
	if .HYPER in s.mods {prefix = fmt.tprintf("%sHyper+", prefix)}
	if .META in s.mods {prefix = fmt.tprintf("%sMeta+", prefix)}
	if .SHIFT in s.mods {prefix = fmt.tprintf("%sShift+", prefix)}
	return fmt.tprintf("%s%s", prefix, name)
}

format_chord :: proc(chord: KeyChord) -> string {
	result := ""
	for s, i in chord {
		if i > 0 {result = fmt.tprintf("%s ", result)}
		result = fmt.tprintf("%s%s", result, format_key_stroke(s))
	}
	return result
}

// ── Chord prefix continuations ──

Chord_Continuation :: struct {
	stroke:      KeyStroke,
	action:      Action_Ref,
	description: string,
}

@(private)
collect_binding_continuations :: proc(
	bindings: []Binding,
	prefix: []KeyStroke,
	app: ^App,
	out: ^[dynamic]Chord_Continuation,
) {
	for b in bindings {
		if len(b.chord) <= len(prefix) {continue}
		matches := true
		for i in 0 ..< len(prefix) {
			if b.chord[i] != prefix[i] {
				matches = false
				break
			}
		}
		if !matches {continue}
		next := b.chord[len(prefix)]
		seen := false
		for c in out^ {
			if c.stroke == next {
				seen = true
				break
			}
		}
		if seen {continue}
		append(
			out,
			Chord_Continuation {
				stroke = next,
				action = b.action,
				description = action_ref_description(app, b.action),
			},
		)
	}
}

collect_chord_continuations :: proc(
	kb: Keymap,
	prefix: []KeyStroke,
	app: ^App,
	out: ^[dynamic]Chord_Continuation,
) {
	clear(out)
	collect_binding_continuations(kb.bindings, prefix, app, out)
	collect_binding_continuations(kb.shared, prefix, app, out)
}

// ── Pending chord popup (kakoune-style) ──

build_chord_popup :: proc(app: ^App, cols, rows: int) {
	if app.key_state.len == 0 {return}
	mode, focus := active_mode(app)
	kb := keymap_for(&app.keybinds, mode, focus)
	prefix := app.key_state.strokes[:app.key_state.len]

	conts := make([dynamic]Chord_Continuation, 0, 8, context.temp_allocator)
	collect_chord_continuations(kb, prefix, app, &conts)
	if len(conts) == 0 {return}

	entries := make([dynamic]string, 0, len(conts) + 1, context.temp_allocator)
	header := fmt.tprintf(" %s …", format_chord(prefix))
	append(&entries, header)
	max_w := string_visual_width(header)
	for c in conts {
		line := fmt.tprintf(" %-8s %s", format_key_stroke(c.stroke), c.description)
		append(&entries, line)
		max_w = max(max_w, string_visual_width(line))
	}

	w := min(max_w + 3, max(cols - 4, 10))
	tui.begin_floating(
		&app.ui,
		"chord_popup",
		.Bottom_Right,
		w,
		0,
		1,
		1,
		opts = {bg = app.theme.modal_bg, fg = app.theme.modal_title, draw_border = true},
	)
	for line, i in entries {
		fg := app.theme.modal_title if i == 0 else app.theme.text_primary
		style := tui.Text_Style{.Bold} if i == 0 else tui.Text_Style{}
		tui.text(
			&app.ui,
			fmt.tprintf("cp_%d", i),
			tui.fixed_h(1),
			line,
			fg,
			app.theme.modal_bg,
			style,
		)
	}
}

// ── Full keybind help window ──

Help_Line :: struct {
	text:  string,
	fg:    UI_Color,
	style: tui.Text_Style,
}

@(private)
help_add_header :: proc(lines: ^[dynamic]Help_Line, title: string, app: ^App) {
	append(
		lines,
		Help_Line {
			text = fmt.tprintf("── %s ──", title),
			fg = app.theme.accent,
			style = {.Bold},
		},
	)
}

Help_Group :: struct {
	action: Action_Ref,
	keys:   [8]string,
	n:      int,
}

@(private)
help_add_bindings :: proc(lines: ^[dynamic]Help_Line, bindings: []Binding, app: ^App) {
	// Group equivalent encodings/aliases of the same action onto one line,
	// e.g. Enter/10/13 variants collapse to a single "Enter" entry and
	// Ctrl+h/Ctrl+b/Left combine as one cursor-left entry.
	groups := make([dynamic]Help_Group, 0, len(bindings), context.temp_allocator)
	for b in bindings {
		if len(action_ref_description(app, b.action)) == 0 {continue}
		key := format_chord(b.chord)
		gi := -1
		for g, i in groups {
			if g.action == b.action {
				gi = i
				break
			}
		}
		if gi < 0 {
			append(&groups, Help_Group{action = b.action})
			gi = len(groups) - 1
		}
		dup := false
		for j in 0 ..< groups[gi].n {
			if groups[gi].keys[j] == key {
				dup = true
				break
			}
		}
		if dup {continue}
		if groups[gi].n < len(groups[gi].keys) {
			groups[gi].keys[groups[gi].n] = key
			groups[gi].n += 1
		}
	}
	for gi in 0 ..< len(groups) {
		g := &groups[gi]
		joined := strings.join(g.keys[:g.n], ", ", context.temp_allocator)
		append(
			lines,
			Help_Line {
				text = fmt.tprintf(" %-24s %s", joined, action_ref_description(app, g.action)),
				fg = app.theme.text_primary,
			},
		)
	}
}

@(private)
help_add_note :: proc(lines: ^[dynamic]Help_Line, text: string, app: ^App) {
	append(
		lines,
		Help_Line {
			text = fmt.tprintf(" %s", text),
			fg = app.theme.text_primary,
		},
	)
}

@(private)
help_collect_lines :: proc(app: ^App) -> [dynamic]Help_Line {
	lines := make([dynamic]Help_Line, 0, 256, context.temp_allocator)

	if app.help_filtered && app.help_filter == .Insert {
		help_add_header(&lines, "Compose / edit input", app)
		help_add_bindings(&lines, keymap_for(&app.keybinds, .Insert, .Messages).bindings, app)
		return lines
	}

	chats_kb := keymap_for(&app.keybinds, .Normal, .Chats)
	msgs_kb := keymap_for(&app.keybinds, .Normal, .Messages)
	insert_kb := keymap_for(&app.keybinds, .Insert, .Messages)
	auth_kb := keymap_for(&app.keybinds, .AuthPrompt, .Auth)
	search_kb := keymap_for(&app.keybinds, .Search, .Messages)
	chat_search_kb := keymap_for(&app.keybinds, .ChatSearch, .Chats)
	modal_kb := keymap_for(&app.keybinds, .Modal, .Messages)
	delete_modal_kb := keymap_for(&app.keybinds, .DeleteModal, .Messages)
	save_as_kb := keymap_for(&app.keybinds, .SaveAs, .Messages)
	procs_kb := keymap_for(&app.keybinds, .ProcsPanel, .Messages)
	topics_kb := keymap_for(&app.keybinds, .TopicsPanel, .Messages)
	marks_kb := keymap_for(&app.keybinds, .MarksPanel, .Messages)
	help_kb := keymap_for(&app.keybinds, .HelpPanel, .Messages)
	quit_kb := keymap_for(&app.keybinds, .QuitWait, .Messages)

	help_add_header(&lines, "Shared scroll views (chats, messages, panels)", app)
	help_add_bindings(&lines, msgs_kb.shared, app)

	help_add_header(&lines, "Chat list", app)
	help_add_bindings(&lines, chats_kb.bindings, app)

	help_add_header(&lines, "Messages", app)
	help_add_bindings(&lines, msgs_kb.bindings, app)

	help_add_header(&lines, "Marks", app)
	help_add_note(&lines, "m{a-z}                  set message mark", app)
	help_add_note(&lines, "'{a-z} / `{a-z}         jump to message mark", app)

	help_add_header(&lines, "Compose / edit input", app)
	help_add_bindings(&lines, insert_kb.bindings, app)

	help_add_header(&lines, "Auth prompt", app)
	help_add_bindings(&lines, auth_kb.bindings, app)

	help_add_header(&lines, "Search prompt", app)
	help_add_bindings(&lines, search_kb.bindings, app)

	help_add_header(&lines, "Chat search prompt", app)
	help_add_bindings(&lines, chat_search_kb.bindings, app)

	help_add_header(&lines, "Download dialog", app)
	help_add_bindings(&lines, modal_kb.bindings, app)

	help_add_header(&lines, "Delete confirmation", app)
	help_add_bindings(&lines, delete_modal_kb.bindings, app)

	help_add_header(&lines, "Save-as dialog", app)
	help_add_bindings(&lines, save_as_kb.bindings, app)

	help_add_header(&lines, "Procs panel", app)
	help_add_bindings(&lines, procs_kb.bindings, app)

	help_add_header(&lines, "Topics panel", app)
	help_add_bindings(&lines, topics_kb.bindings, app)

	help_add_header(&lines, "Marks panel", app)
	help_add_bindings(&lines, marks_kb.bindings, app)

	when DIAGNOSTICS {
		help_add_header(&lines, "Busy diagnostics", app)
		help_add_bindings(&lines, keymap_for(&app.keybinds, .BusyPanel, .Messages).bindings, app)
	}

	help_add_header(&lines, "Keybind help", app)
	help_add_bindings(&lines, help_kb.bindings, app)

	help_add_header(&lines, "Quit wait dialog", app)
	help_add_bindings(&lines, quit_kb.bindings, app)
	return lines
}

build_help_panel :: proc(app: ^App, cols, rows: int) {
	if !app.help_open {return}

	w := min(cols - 2, 86)
	h := min(rows - 2, 42)
	if w < 24 || h < 6 {return}

	lines := help_collect_lines(app)
	body_view := max(h - 3, 1) // border(2) + header(1)
	max_scroll := max(len(lines) - body_view, 0)
	app.help_max_scroll = max_scroll
	app.help_page = max(body_view - 1, 1)
	app.help_scroll = clamp(app.help_scroll, 0, max_scroll)

	tui.begin_floating(
		&app.ui,
		"help_panel",
		.Center,
		w,
		h,
		0,
		0,
		opts = {bg = app.theme.modal_bg, fg = app.theme.modal_title, draw_border = true},
	)
	header_text :=
		" Keybinds · j/k scroll · PgUp/PgDn · gg/G · ?/Esc close "
	if app.help_filtered && app.help_filter == .Insert {
		header_text = " Input keybinds · j/k scroll · PgUp/PgDn · gg/G · ?/Esc close "
	}
	tui.text(
		&app.ui,
		"help_hdr",
		tui.fixed_h(1),
		header_text,
		app.theme.accent,
		app.theme.modal_bg,
		{.Bold},
	)

	first := app.help_scroll
	for i in 0 ..< body_view {
		idx := first + i
		if idx >= len(lines) {break}
		line := lines[idx]
		tui.text(
			&app.ui,
			fmt.tprintf("help_%d", i),
			tui.fixed_h(1),
			line.text,
			line.fg,
			app.theme.modal_bg,
			line.style,
		)
	}
}
