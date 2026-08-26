package main

import "core:fmt"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

import nc "notcurses"
import tui "tui_layout"

// Incremental chat-name search for the chat list pane. Typing jumps the
// selection between chats whose title contains the query (case-insensitive);
// matches stay available for n/N after the prompt closes.
ChatSearch :: struct {
	active:    bool,
	query:     [dynamic]rune,
	matches:   [dynamic]int, // indices into app.chats, ascending
	match_idx: int,
	prev_sel:  int,
}

start_chat_search :: proc(app: ^App) {
	s := &app.chat_search
	clear(&s.query)
	clear(&s.matches)
	s.active = true
	s.match_idx = 0
	s.prev_sel = app.chat_sel
}

cancel_chat_search :: proc(app: ^App) {
	s := &app.chat_search
	clear(&s.query)
	clear(&s.matches)
	s.active = false
	prev := app.chat_sel
	app.chat_sel = clamp(s.prev_sel, 0, max(len(app.chats) - 1, 0))
	if app.chat_sel != prev {
		preview_chat(app, app.chat_sel)
	}
}

// finish closes the prompt but keeps matches so n/N can still cycle.
finish_chat_search :: proc(app: ^App) {
	app.chat_search.active = false
}

chat_search_recompute :: proc(app: ^App) {
	s := &app.chat_search
	clear(&s.matches)

	q := utf8.runes_to_string(s.query[:])
	defer delete(q)
	ql := strings.to_lower(q)
	defer delete(ql)

	if len(ql) > 0 {
		for c, i in app.chats {
			tl := strings.to_lower(c.title)
			defer delete(tl)
			if strings.contains(tl, ql) {
				append(&s.matches, i)
			}
		}
	}

	// Jump selection: keep it if still a match, otherwise take the first.
	prev := app.chat_sel
	cur := -1
	for m, i in s.matches {
		if m == app.chat_sel {
			cur = i
			break
		}
	}
	if cur < 0 && len(s.matches) > 0 {
		cur = 0
		app.chat_sel = s.matches[0]
	}
	s.match_idx = max(cur, 0)
	if app.chat_sel != prev {
		preview_chat(app, app.chat_sel)
	}
}

chat_search_navigate :: proc(app: ^App, forward: bool) {
	s := &app.chat_search
	n := len(s.matches)
	if n == 0 {return}
	prev := app.chat_sel
	if forward {
		s.match_idx += 1
		if s.match_idx >= n {s.match_idx = 0}
	} else {
		s.match_idx -= 1
		if s.match_idx < 0 {s.match_idx = n - 1}
	}
	app.chat_sel = s.matches[s.match_idx]
	if app.chat_sel != prev {
		preview_chat(app, app.chat_sel)
	}
}

// Handles keys while the chat-name prompt is open. Swallows everything else
// so list navigation doesn't fight the editor.
handle_chat_search_key :: proc(app: ^App, ni: nc.NcInput) -> bool {
	s := &app.chat_search
	if !s.active {return false}
	key := ni.id
	ch := rune(ni.eff_text[0])
	if ch == 0 {ch = key}

	switch key {
	case 27:
		cancel_chat_search(app)
		return true
	case 10, 13, nc.NCKEY_ENTER:
		finish_chat_search(app)
		return true
	case 'j', nc.NCKEY_DOWN:
		chat_search_navigate(app, true)
		return true
	case 'k', nc.NCKEY_UP:
		chat_search_navigate(app, false)
		return true
	case nc.NCKEY_BACKSPACE, 8, 127:
		if len(s.query) > 0 {
			resize(&s.query, len(s.query) - 1)
			chat_search_recompute(app)
		}
		return true
	}
	if ni.evtype == nc.EventType.Press && ch != 0 && unicode.is_graphic(ch) {
		append(&s.query, ch)
		chat_search_recompute(app)
		return true
	}
	return true
}

build_chat_search_bar :: proc(app: ^App) {
	s := &app.chat_search
	if !s.active {return}

	query_str := utf8.runes_to_string(s.query[:], context.temp_allocator)
	prompt: string
	if len(s.matches) > 0 {
		prompt = fmt.tprintf("/ %s_  [%d/%d]", query_str, s.match_idx + 1, len(s.matches))
	} else if len(query_str) > 0 {
		prompt = fmt.tprintf("/ %s_  no match", query_str)
	} else {
		prompt = "/ "
	}

	w := len(prompt) + 4
	tui.begin_floating(
		&app.ui,
		"chat_search_bar",
		.Center,
		w,
		0,
		opts = {bg = app.theme.modal_bg, fg = app.theme.text_primary, draw_border = true},
	)
	tui.text(
		&app.ui,
		"chat_search_input",
		tui.fixed_h(1),
		prompt,
		app.theme.text_primary,
		app.theme.modal_bg,
	)
}
