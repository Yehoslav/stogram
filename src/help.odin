package main

import "core:fmt"
import "core:strings"

import nc "notcurses"
import tui "tui_layout"

// ── Keybind presentation ──

action_description :: proc(a: Action) -> string {
	switch a {
	case .Quit: return "quit"
	case .ForceQuit: return "force quit (abort blocking subprocesses)"
	case .QuitCancel: return "cancel quit, keep running"
	case .SwitchFocus: return "switch focus pane"
	case .ScrollDown: return "scroll/select down"
	case .ScrollUp: return "scroll/select up"
	case .ScrollPageDown: return "scroll page down"
	case .ScrollPageUp: return "scroll page up"
	case .ScrollFirst: return "go to first/top item"
	case .ScrollLast: return "go to last/bottom item"
	case .OpenChat: return "open chat"
	case .FocusChats: return "focus chat list"
	case .JumpToReply: return "jump to replied-to message"
	case .JumpToFirstNew: return "jump before first new message"
	case .OpenMedia: return "open media"
	case .ClearSelection: return "clear selection"
	case .StartInsert: return "compose message"
	case .StartInsertEditor: return "compose message in editor"
	case .Reply: return "reply"
	case .ReplyEditor: return "reply in editor"
	case .EditMessage: return "change (edit) message"
	case .EditMessageEditor: return "change message in editor"
	case .SaveMedia: return "save media"
	case .ToggleChatInfo: return "toggle chat info"
	case .ToggleAutoscroll: return "toggle autoscroll"
	case .ToggleSelection: return "toggle selection"
	case .SetMark: return "set message mark"
	case .JumpMark: return "jump to message mark"
	case .OpenMarksPanel: return "open marks"
	case .MarksClose: return "close marks"
	case .MarksSelect: return "jump to selected mark"
	case .Yank: return "yank selected messages"
	case .ForwardYank: return "forward yanked messages"
	case .ExpandMessage: return "expand/collapse message"
	case .DeleteMessage: return "delete message(s)"
	case .RefreshChatInfo: return "refresh chat info"
	case .AttachFiles: return "attach files"
	case .PasteImage: return "paste image"
	case .Snapshot: return "capture snapshot"
	case .OpenProcsPanel: return "open subprocess panel"
	case .ProcsClose: return "close subprocess panel"
	case .ProcsKill: return "kill selected subprocess"
	case .OpenBusyPanel: return "open busy diagnostics"
	case .OpenHelpPanel: return "open keybind help"
	case .HelpClose: return "close keybind help"
	case .BusyClose: return "close busy diagnostics"
	case .BusyPause: return "pause/resume diagnostics"
	case .BusyReset: return "reset diagnostics"
	case .FolderPrev: return "previous folder"
	case .FolderNext: return "next folder"
	case .ToggleTopics: return "toggle topics panel"
	case .TopicsClose: return "close topics panel"
	case .TopicsSelect: return "select topic"
	case .StartSearch: return "message search"
	case .SearchSubmit: return "submit search"
	case .SearchCancel: return "cancel search"
	case .SearchBackspace: return "search backspace"
	case .SearchNext: return "next search match"
	case .SearchPrev: return "previous search match"
	case .SaveSearchResults: return "save search results"
	case .StartChatSearch: return "chat-name search"
	case .ChatSearchSubmit: return "submit chat search"
	case .ChatSearchCancel: return "cancel chat search"
	case .ChatSearchBackspace: return "chat search backspace"
	case .ChatNavNext: return "next chat search match"
	case .ChatNavPrev: return "previous chat search match"
	case .ModalConfirm: return "confirm dialog"
	case .ModalCancel: return "cancel dialog"
	case .ModalToggleRevoke: return "toggle delete-for-everyone"
	case .SaveAsConfirm: return "save file"
	case .SaveAsCancel: return "cancel save"
	case .SaveAsBackspace: return "backspace (before cursor)"
	case .SaveAsDelete: return "delete character at cursor"
	case .SaveAsLeft: return "cursor left"
	case .SaveAsRight: return "cursor right"
	case .SaveAsHome: return "cursor to start"
	case .SaveAsEnd: return "cursor to end"
	case .InputSubmit: return "send/submit"
	case .InputNewline: return "insert newline"
	case .InputCancel: return "cancel input"
	case .InputEditExternal: return "edit current input in external editor"
	case .InputBackspace: return "backspace"
	case .InputDeleteWord: return "delete previous word"
	case .InputDelete: return "delete character at cursor"
	case .InputDeleteToStart: return "delete to line start"
	case .InputLeft: return "cursor left"
	case .InputRight: return "cursor right"
	case .InputUp: return "cursor up"
	case .InputDown: return "cursor down"
	case .InputHome: return "cursor to line start"
	case .InputEnd: return "cursor to line end"
	case .None: return ""
	}
	return ""
}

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
	action:      Action,
	description: string,
}

@(private)
collect_binding_continuations :: proc(
	bindings: []Binding,
	prefix: []KeyStroke,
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
				description = action_description(b.action),
			},
		)
	}
}

collect_chord_continuations :: proc(
	kb: Keymap,
	prefix: []KeyStroke,
	out: ^[dynamic]Chord_Continuation,
) {
	clear(out)
	collect_binding_continuations(kb.bindings, prefix, out)
	collect_binding_continuations(kb.shared, prefix, out)
}

// ── Pending chord popup (kakoune-style) ──

build_chord_popup :: proc(app: ^App, cols, rows: int) {
	if app.key_state.len == 0 {return}
	mode, focus := active_mode(app)
	kb := keymap_for(&app.keybinds, mode, focus)
	prefix := app.key_state.strokes[:app.key_state.len]

	conts := make([dynamic]Chord_Continuation, 0, 8, context.temp_allocator)
	collect_chord_continuations(kb, prefix, &conts)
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
	action: Action,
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
		if len(action_description(b.action)) == 0 {continue}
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
				text = fmt.tprintf(" %-24s %s", joined, action_description(g.action)),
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
		help_add_bindings(&lines, insert_bindings, app)
		return lines
	}

	help_add_header(&lines, "Shared scroll views (chats, messages, panels)", app)
	help_add_bindings(&lines, scroll_bindings, app)

	help_add_header(&lines, "Chat list", app)
	help_add_bindings(&lines, chats_normal_bindings, app)

	help_add_header(&lines, "Messages", app)
	help_add_bindings(&lines, msg_normal_bindings, app)

	help_add_header(&lines, "Marks", app)
	help_add_note(&lines, "m{a-z}                  set message mark", app)
	help_add_note(&lines, "'{a-z} / `{a-z}         jump to message mark", app)

	help_add_header(&lines, "Compose / edit input", app)
	help_add_bindings(&lines, insert_bindings, app)

	help_add_header(&lines, "Auth prompt", app)
	help_add_bindings(&lines, auth_bindings, app)

	help_add_header(&lines, "Search prompt", app)
	help_add_bindings(&lines, search_bindings, app)

	help_add_header(&lines, "Chat search prompt", app)
	help_add_bindings(&lines, chat_search_bindings, app)

	help_add_header(&lines, "Download dialog", app)
	help_add_bindings(&lines, modal_bindings, app)

	help_add_header(&lines, "Delete confirmation", app)
	help_add_bindings(&lines, delete_modal_bindings, app)

	help_add_header(&lines, "Save-as dialog", app)
	help_add_bindings(&lines, save_as_bindings, app)

	help_add_header(&lines, "Procs panel", app)
	help_add_bindings(&lines, procs_bindings, app)

	help_add_header(&lines, "Topics panel", app)
	help_add_bindings(&lines, topics_bindings, app)

	help_add_header(&lines, "Marks panel", app)
	help_add_bindings(&lines, marks_bindings, app)

	when DIAGNOSTICS {
		help_add_header(&lines, "Busy diagnostics", app)
		help_add_bindings(&lines, busy_bindings, app)
	}

	help_add_header(&lines, "Keybind help", app)
	help_add_bindings(&lines, help_bindings, app)

	help_add_header(&lines, "Quit wait dialog", app)
	help_add_bindings(&lines, quit_wait_bindings, app)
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
