package main

// Generic scroll-view navigation.
//
// ScrollDown/Up/PageDown/PageUp/First/Last are bound once in the shared
// scroll_bindings table and routed here to whichever scrollable view currently
// owns input. Adding a new list/panel only needs a Scroll_Target case and its
// own small scroll implementation instead of duplicating keybind tables.

Scroll_Target :: enum {
	None,
	Chats,
	Messages,
	Procs,
	Topics,
	Marks,
	Busy,
	ChatSearch,
	Help,
}

scroll_target_for :: proc(mode: Mode, focus: FocusPane) -> Scroll_Target {
	switch mode {
	case .Normal:
		#partial switch focus {
		case .Chats:
			return .Chats
		case .Messages:
			return .Messages
		}
	case .ProcsPanel:
		return .Procs
	case .TopicsPanel:
		return .Topics
	case .MarksPanel:
		return .Marks
	case .BusyPanel:
		return .Busy
	case .ChatSearch:
		return .ChatSearch
	case .HelpPanel:
		return .Help
	case .Insert, .Search, .Modal, .DeleteModal, .SaveAs, .AuthPrompt, .QuitWait:
	}
	return .None
}

scroll_handle :: proc(app: ^App, a: Action, mode: Mode, focus: FocusPane) {
	switch scroll_target_for(mode, focus) {
	case .Chats:
		scroll_chats(app, a)
	case .Messages:
		scroll_messages(app, a)
	case .Procs:
		scroll_procs(app, a)
	case .Topics:
		scroll_topics(app, a)
	case .Marks:
		scroll_marks(app, a)
	case .Busy:
		scroll_busy(app, a)
	case .ChatSearch:
		scroll_chat_search(app, a)
	case .Help:
		scroll_help(app, a)
	case .None:
	}
}

@(private)
scroll_page_rows :: proc(app: ^App) -> int {
	return max(app.cached_root_height - 2, 1)
}

@(private)
scroll_messages_page :: proc(app: ^App) -> int {
	return max((app.cached_root_height - 2) / 4, 1)
}

@(private)
scroll_chats :: proc(app: ^App, a: Action) {
	n := len(app.chats)
	if n == 0 {return}
	idx := app.chat_sel
	#partial switch a {
	case .ScrollDown:
		idx += 1
	case .ScrollUp:
		idx -= 1
	case .ScrollPageDown:
		idx += scroll_page_rows(app)
	case .ScrollPageUp:
		idx -= scroll_page_rows(app)
	case .ScrollFirst:
		idx = 0
	case .ScrollLast:
		idx = n - 1
	case:
		return
	}
	idx = clamp(idx, 0, n - 1)
	if idx == app.chat_sel {return}
	app.chat_sel = idx
	preview_chat(app, idx)
}

@(private)
messages_select_idx :: proc(app: ^App, ci: ^ChatInfo, idx: int) {
	n := count(&ci.messages)
	if n == 0 {return}
	target := clamp(idx, 0, n - 1)
	if target == get_cursor_idx(ci) {return}
	ci.msg_cursor_id = get(&ci.messages, target).id
	mark_cursor_seen(app, ci)
	if target == 0 && !ci.bot_loaded && !history_request_pending(app, ci.id, .Newer) {
		send_history_request(app, ci.id, 31, front(&ci.messages).id, -30, .Newer)
	}
	if target == n - 1 && !ci.top_loaded && !history_request_pending(app, ci.id, .Older) {
		send_history_request(app, ci.id, 50, back(&ci.messages).id, 0, .Older)
	}
}

@(private)
scroll_messages :: proc(app: ^App, a: Action) {
	if app.active_idx < 0 {return}
	ci := &app.chats[app.active_idx]
	n := count(&ci.messages)
	if n == 0 {return}
	cur := get_cursor_idx(ci)
	#partial switch a {
	case .ScrollDown:
		messages_select_idx(app, ci, cur - 1)
	case .ScrollUp:
		messages_select_idx(app, ci, cur + 1)
	case .ScrollPageDown:
		messages_select_idx(app, ci, cur - scroll_messages_page(app))
	case .ScrollPageUp:
		messages_select_idx(app, ci, cur + scroll_messages_page(app))
	case .ScrollFirst:
		ci.msg_cursor_id = back(&ci.messages).id
		ci.recentre = true
		mark_cursor_seen(app, ci)
		if !ci.top_loaded && !history_request_pending(app, ci.id, .Older) {
			send_history_request(app, ci.id, 50, back(&ci.messages).id, 0, .Older)
		}
	case .ScrollLast:
		clear(&ci.new_msg_ids)
		ci.msg_cursor_id = front(&ci.messages).id
		ci.recentre = true
		mark_cursor_seen(app, ci)
		if !ci.bot_loaded && !history_request_pending(app, ci.id, .Initial) {
			send_history_request(app, ci.id, 50, 0, 0, .Initial)
			push_notification(app, "Loading newest messages...")
		}
	case:
	}
}

@(private)
scroll_procs :: proc(app: ^App, a: Action) {
	n := len(app.subprocesses)
	if n == 0 {return}
	p := &app.procs_panel
	idx := clamp(p.sel, 0, n - 1)
	#partial switch a {
	case .ScrollDown:
		idx += 1
	case .ScrollUp:
		idx -= 1
	case .ScrollPageDown:
		idx += scroll_page_rows(app)
	case .ScrollPageUp:
		idx -= scroll_page_rows(app)
	case .ScrollFirst:
		idx = 0
	case .ScrollLast:
		idx = n - 1
	case:
		return
	}
	p.sel = clamp(idx, 0, n - 1)
}

@(private)
scroll_marks :: proc(app: ^App, a: Action) {
	_, n := valid_mark_letters(app)
	if n == 0 {return}
	p := &app.marks_panel
	idx := clamp(p.sel, 0, n - 1)
	page := max(app.cached_root_height - 5, 1)
	#partial switch a {
	case .ScrollDown:
		idx += 1
	case .ScrollUp:
		idx -= 1
	case .ScrollPageDown:
		idx += page
	case .ScrollPageUp:
		idx -= page
	case .ScrollFirst:
		idx = 0
	case .ScrollLast:
		idx = n - 1
	case:
		return
	}
	p.sel = clamp(idx, 0, n - 1)
}

@(private)
scroll_topics :: proc(app: ^App, a: Action) {
	t := &app.topics
	max_idx := len(t.items) // 0 = All topics, 1..len = topic rows
	idx := clamp(t.sel, 0, max_idx)
	#partial switch a {
	case .ScrollDown:
		idx += 1
	case .ScrollUp:
		idx -= 1
	case .ScrollPageDown:
		idx += scroll_page_rows(app)
	case .ScrollPageUp:
		idx -= scroll_page_rows(app)
	case .ScrollFirst:
		idx = 0
	case .ScrollLast:
		idx = max_idx
	case:
		return
	}
	t.sel = clamp(idx, 0, max_idx)
}

@(private)
scroll_busy :: proc(app: ^App, a: Action) {
	when DIAGNOSTICS {
		b := &app.busy
		off := clamp(b.scroll, 0, b.max_scroll)
		#partial switch a {
		case .ScrollDown:
			off += 1
		case .ScrollUp:
			off -= 1
		case .ScrollPageDown:
			off += max(b.page, 1)
		case .ScrollPageUp:
			off -= max(b.page, 1)
		case .ScrollFirst:
			off = 0
		case .ScrollLast:
			off = b.max_scroll
		case:
			return
		}
		b.scroll = clamp(off, 0, b.max_scroll)
	}
}

@(private)
scroll_chat_search :: proc(app: ^App, a: Action) {
	s := &app.chat_search
	n := len(s.matches)
	if n == 0 {return}
	#partial switch a {
	case .ScrollDown:
		chat_search_navigate(app, true)
	case .ScrollUp:
		chat_search_navigate(app, false)
	case .ScrollPageDown:
		chat_search_select(app, s.match_idx + scroll_page_rows(app))
	case .ScrollPageUp:
		chat_search_select(app, s.match_idx - scroll_page_rows(app))
	case .ScrollFirst:
		chat_search_select(app, 0)
	case .ScrollLast:
		chat_search_select(app, n - 1)
	case:
	}
}

@(private)
scroll_help :: proc(app: ^App, a: Action) {
	max_off := max(app.help_max_scroll, 0)
	off := clamp(app.help_scroll, 0, max_off)
	#partial switch a {
	case .ScrollDown:
		off += 1
	case .ScrollUp:
		off -= 1
	case .ScrollPageDown:
		off += max(app.help_page, 1)
	case .ScrollPageUp:
		off -= max(app.help_page, 1)
	case .ScrollFirst:
		off = 0
	case .ScrollLast:
		off = max_off
	case:
		return
	}
	app.help_scroll = clamp(off, 0, max_off)
}
