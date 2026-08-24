package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import "core:time"
import "core:unicode"
import "core:c/libc"

import nc "notcurses"
import tui "tui_layout"
import "tdlib"

SearchResult :: struct {
	chat_id:  i64,
	msg_id:   i64,
	sender:   string,
	content:  string,
	date:     i64,
}

SearchState :: struct {
	active:    bool,
	query:     [dynamic]rune,
	total:     i64,
	results:   [dynamic]SearchResult,
	match_ids: [dynamic]i64,
	match_idx: int,
	pending:   bool,
	chat_id:   i64,
}

destroy_search :: proc(s: ^SearchState) {
	for r in s.results {
		delete(r.sender)
		delete(r.content)
	}
	delete(s.results)
	delete(s.match_ids)
	delete(s.query)
	s.active = false
	s.total = 0
	s.match_idx = 0
	s.pending = false
}

search_navigate :: proc(app: ^App, forward: bool) {
	if len(app.search.match_ids) == 0 {return}
	ci := &app.chats[app.active_idx]

	if forward {
		app.search.match_idx += 1
		if app.search.match_idx >= len(app.search.match_ids) {
			app.search.match_idx = 0
		}
	} else {
		app.search.match_idx -= 1
		if app.search.match_idx < 0 {
			app.search.match_idx = len(app.search.match_ids) - 1
		}
	}

	target_id := app.search.match_ids[app.search.match_idx]
	for msg in ci.messages {
		if msg.id == target_id {
			ci.msg_cursor_id = msg.id
			return
		}
	}
	if !history_request_pending(app, ci.id, .AroundReply) {
		send_history_request(
			app,
			ci.id,
			50,
			target_id,
			-25,
			.AroundReply,
			target_id = target_id,
		)
	}
}

handle_search_key :: proc(app: ^App, ni: nc.NcInput) -> bool {
	if !app.search.active {return false}
	key := ni.id
	ch := rune(ni.eff_text[0])
	if ch == 0 {ch = key}

	ctrl := ni.modifiers - {.NUMLOCK} == {.CTRL}

	if key == 27 {
		destroy_search(&app.search)
		return true
	}
	if ctrl && (key == 's' || key == 'S') {
		search_save_to_file(app)
		destroy_search(&app.search)
		return true
	}
	if key == 'n' && !app.search.pending {
		search_navigate(app, true)
		return true
	}
	if key == 'N' && !app.search.pending {
		search_navigate(app, false)
		return true
	}
	if key == 10 || key == 13 || key == nc.NCKEY_ENTER {
		if len(app.search.query) > 0 && !app.search.pending {
			query := utf8.runes_to_string(app.search.query[:], context.temp_allocator)
			app.search.chat_id = app.active_chat
			app.search.pending = true
			token := fmt.tprintf("search_%d", app.next_history_token)
			app.next_history_token += 1
			tdlib.send(app.td, tdlib.search_chat_messages(app.active_chat, query, token))
		}
		return true
	}
	if key == nc.NCKEY_BACKSPACE || key == 8 || key == 127 {
		if len(app.search.query) > 0 {
			new_len := len(app.search.query) - 1
			resize(&app.search.query, new_len)
		}
		return true
	}
	if ni.evtype == nc.EventType.Press && ch != 0 && unicode.is_graphic(ch) {
		append(&app.search.query, ch)
		return true
	}
	return true
}

search_save_to_file :: proc(app: ^App) {
	if len(app.search.results) == 0 {
		push_notification(app, "No results to save")
		return
	}

	chat_name := "chat"
	if app.active_idx >= 0 {
		chat_name = app.chats[app.active_idx].title
	}
	sanitized := make([]u8, len(chat_name), context.temp_allocator)
	for i in 0 ..< len(chat_name) {
		c := chat_name[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' || c == '-') {
			sanitized[i] = '_'
		} else {
			sanitized[i] = c
		}
	}
	now := time.now()
	y, m, d := time.date(now)
	h, mi, s := time.clock(now)
	filename := fmt.tprintf("search_%s_%04d%02d%02d_%02d%02d%02d.json",
		string(sanitized),
		y, m, d,
		h, mi, s,
	)

	SearchEntry :: struct {
		text:   string `json:"text"`,
		date:   string `json:"date"`,
		sender: string `json:"sender"`,
	}

	entries := make([dynamic]SearchEntry, 0, len(app.search.results), context.temp_allocator)
	for r in app.search.results {
		append(&entries, SearchEntry{
			text   = r.content,
			date   = format_date(r.date),
			sender = r.sender,
		})
	}

	if data, err := json.marshal(entries); err == nil {
		f, ferr := os.open(filename, {.Write, .Create, .Trunc})
		if ferr == nil {
			_, _ = os.write(f, transmute([]byte)string(data))
			os.close(f)
			push_notification(app, fmt.tprintf("Saved %d messages to %s", len(app.search.results), filename))
		} else {
			push_notification(app, fmt.tprintf("Failed to open %s", filename))
		}
		delete(data)
	} else {
		push_notification(app, "Failed to marshal search results")
	}
	delete(entries)
}

format_date :: proc(unix_ts: i64) -> string {
	ts := libc.time_t(unix_ts)
	tm := libc.localtime(&ts)
	return fmt.tprintf("%04d-%02d-%02d %02d:%02d:%02d",
		tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
		tm.tm_hour, tm.tm_min, tm.tm_sec,
	)
}

build_search_bar :: proc(app: ^App) {
	if !app.search.active {return}

	query_str := utf8.runes_to_string(app.search.query[:])
	defer delete(query_str)

	prompt: string
	if app.search.pending {
		prompt = fmt.tprintf("/ %s [searching...]", query_str)
	} else if len(app.search.match_ids) > 0 {
		prompt = fmt.tprintf("/ %s [%d/%d]", query_str, app.search.match_idx + 1, len(app.search.match_ids))
	} else if len(query_str) > 0 {
		prompt = fmt.tprintf("/ %s_", query_str)
	} else {
		prompt = "/ "
	}

	char_w := len(prompt) + 4
	tui.begin_floating(&app.ui, "search_bar", .Center, char_w, 0, opts={
		bg = app.theme.modal_bg,
		fg = app.theme.text_primary,
		draw_border = true,
	})
	tui.text(&app.ui, "search_input", tui.fixed_h(1), prompt, app.theme.text_primary, app.theme.modal_bg)
}
