package main

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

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

chat_search_select :: proc(app: ^App, idx: int) {
	s := &app.chat_search
	n := len(s.matches)
	if n == 0 {return}
	target := clamp(idx, 0, n - 1)
	prev := app.chat_sel
	s.match_idx = target
	app.chat_sel = s.matches[target]
	if app.chat_sel != prev {
		preview_chat(app, app.chat_sel)
	}
}

chat_search_navigate :: proc(app: ^App, forward: bool) {
	s := &app.chat_search
	n := len(s.matches)
	if n == 0 {return}
	idx := s.match_idx
	if forward {
		idx += 1
		if idx >= n {idx = 0}
	} else {
		idx -= 1
		if idx < 0 {idx = n - 1}
	}
	chat_search_select(app, idx)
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
