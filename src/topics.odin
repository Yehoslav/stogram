package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:strings"

import tui "tui_layout"

import "tdlib"

TopicInfo :: struct {
	id:           i32,
	name:         string,
	unread_count: i64,
	is_general:   bool,
	is_closed:    bool,
}

TopicsState :: struct {
	chat_id:       i64,
	items:         [dynamic]TopicInfo,
	open:          bool,
	loading:       bool,
	loaded:        bool,
	sel:           int,
	request_token: string,
}

destroy_topics :: proc(t: ^TopicsState) {
	for item in t.items do delete(item.name)
	delete(t.items)
	delete(t.request_token)
	t^ = {}
}

topics_clear :: proc(app: ^App) {
	t := &app.topics
	for item in t.items do delete(item.name)
	clear(&t.items)
	if t.request_token != "" {
		delete(t.request_token)
		t.request_token = ""
	}
	t.chat_id = 0
	t.open = false
	t.loading = false
	t.loaded = false
	t.sel = 0
}

topics_on_chat_changed :: proc(app: ^App, ci: ^ChatInfo) {
	if app.topics.chat_id != ci.id {
		topics_clear(app)
		app.topics.chat_id = ci.id
	}
	if !ci.is_forum {
		app.topics.open = false
		return
	}
	if !app.topics.loaded && !app.topics.loading {
		topics_request(app, ci.id)
	}
}

topics_request :: proc(app: ^App, chat_id: i64) {
	t := &app.topics
	if t.chat_id != chat_id {
		topics_clear(app)
		t.chat_id = chat_id
	}
	if t.request_token != "" {
		delete(t.request_token)
		t.request_token = ""
	}
	app.next_history_token += 1
	token := fmt.aprintf("topics_%d", app.next_history_token)
	t.request_token = token
	t.loading = true
	t.loaded = false
	tdlib.send(app.td, tdlib.get_forum_topics(chat_id, token, 100))
}

topics_refresh_if_needed :: proc(app: ^App) {
	if app.active_idx < 0 {return}
	ci := &app.chats[app.active_idx]
	if ci.is_forum && !app.topics.loaded && !app.topics.loading {
		topics_request(app, ci.id)
	}
}

handle_topics_response :: proc(app: ^App, obj: json.Object, token: string) {
	t := &app.topics
	if token != t.request_token do return
	delete(t.request_token)
	t.request_token = ""
	t.loading = false
	t.loaded = true

	if tdlib.is_error(obj) {
		code, _ := tdlib.get_error_code(obj)
		message, _ := tdlib.get_error_message(obj)
		push_notification(app, fmt.aprintf("Topics request failed (%d): %s", code, message))
		return
	}

	for item in t.items do delete(item.name)
	clear(&t.items)

	if arr, ok := tdlib.get_array(obj, "topics"); ok {
		for val in arr {
			topic_obj, obj_ok := val.(json.Object)
			if !obj_ok do continue
			info_obj := topic_obj
			if nested, nested_ok := tdlib.get_object(topic_obj, "info"); nested_ok {
				info_obj = nested
			}
			id, id_ok := tdlib.get_int(info_obj, "forum_topic_id")
			if !id_ok || id == 0 do continue
			name, _ := tdlib.get_string(info_obj, "name")
			unread, _ := tdlib.get_int(topic_obj, "unread_count")
			is_general, _ := tdlib.get_bool(info_obj, "is_general")
			is_closed, _ := tdlib.get_bool(info_obj, "is_closed")
			append(
				&t.items,
				TopicInfo {
					id           = i32(id),
					name         = strings.clone(name),
					unread_count = unread,
					is_general   = is_general,
					is_closed    = is_closed,
				},
			)
		}
	}
	t.sel = clamp(t.sel, 0, len(t.items))
	log.infof("Loaded %d topics for chat %d", len(t.items), t.chat_id)
}

handle_forum_topic_info_update :: proc(app: ^App, obj: json.Object) {
	info_obj, ok := tdlib.get_object(obj, "info")
	if !ok do return
	chat_id, cid_ok := tdlib.get_int(info_obj, "chat_id")
	topic_id, tid_ok := tdlib.get_int(info_obj, "forum_topic_id")
	name, name_ok := tdlib.get_string(info_obj, "name")
	if !cid_ok || !tid_ok || !name_ok do return

	if app.topics.chat_id == chat_id {
		for &item in app.topics.items {
			if item.id == i32(topic_id) {
				delete(item.name)
				item.name = strings.clone(name)
				break
			}
		}
	}
	if app.active_idx >= 0 {
		ci := &app.chats[app.active_idx]
		if ci.id == chat_id && ci.active_topic_id == i32(topic_id) {
			delete(ci.active_topic_title)
			ci.active_topic_title = strings.clone(name)
		}
	}
}

handle_forum_topic_update :: proc(app: ^App, obj: json.Object) {
	chat_id, cid_ok := tdlib.get_int(obj, "chat_id")
	topic_id, tid_ok := tdlib.get_int(obj, "forum_topic_id")
	if !cid_ok || !tid_ok do return
	if app.topics.chat_id != chat_id do return
	if unread, ok := tdlib.get_int(obj, "unread_count"); ok {
		for &item in app.topics.items {
			if item.id == i32(topic_id) {
				item.unread_count = unread
				break
			}
		}
	}
}

open_topics_panel :: proc(app: ^App) {
	if app.active_idx < 0 {return}
	ci := &app.chats[app.active_idx]
	if !ci.is_forum {
		push_notification(app, "This chat has no topics")
		return
	}
	topics_refresh_if_needed(app)
	app.topics.open = true
	app.topics.sel = 0
	if ci.active_topic_id != 0 {
		for item, i in app.topics.items {
			if item.id == ci.active_topic_id {
				app.topics.sel = i + 1
				break
			}
		}
	}
}

select_topic :: proc(
	app: ^App,
	topic_id: i32,
	topic_name: string,
	around_msg_id: i64 = 0,
) {
	if app.active_idx < 0 {return}
	ci := &app.chats[app.active_idx]
	if ci.active_topic_id == topic_id {
		app.topics.open = false
		return
	}
	ci.active_topic_id = topic_id
	delete(ci.active_topic_title)
	if topic_id != 0 {
		ci.active_topic_title = strings.clone(topic_name)
	} else {
		ci.active_topic_title = ""
	}
	ci.msg_cursor_id = around_msg_id
	clear_chat_messages(ci)
	app.topics.open = false
	if around_msg_id != 0 {
		ci.recentre = true
		send_history_request(
			app,
			ci.id,
			50,
			around_msg_id,
			-25,
			.AroundReply,
			target_id = around_msg_id,
		)
	} else {
		send_history_request(app, ci.id, 50, 0, 0, .Initial, only_local = true)
	}
}

topics_select_current :: proc(app: ^App) {
	t := &app.topics
	t.sel = clamp(t.sel, 0, len(t.items))
	if t.sel == 0 {
		select_topic(app, 0, "")
		return
	}
	item := t.items[t.sel - 1]
	select_topic(app, item.id, item.name)
}

active_topic_id :: proc(app: ^App) -> i32 {
	if app.active_idx < 0 || app.active_idx >= len(app.chats) do return 0
	return app.chats[app.active_idx].active_topic_id
}

message_topic_name :: proc(app: ^App, topic_id: i32) -> string {
	for item in app.topics.items {
		if item.id == topic_id do return item.name
	}
	if topic_id == 0 do return "Topic"
	return fmt.tprintf("Topic %d", topic_id)
}

chat_in_all_topics :: proc(ci: ^ChatInfo) -> bool {
	return ci != nil && ci.is_forum && ci.active_topic_id == 0
}

active_chat_in_all_topics :: proc(app: ^App) -> bool {
	if app.active_idx < 0 || app.active_idx >= len(app.chats) do return false
	return chat_in_all_topics(&app.chats[app.active_idx])
}

// require_topic_for_send rejects sending from a forum's aggregate "All topics"
// view, where new messages would be posted into the wrong context, and opens
// the topic selector so the user can pick a concrete topic.
require_topic_for_send :: proc(app: ^App) -> bool {
	if !active_chat_in_all_topics(app) do return true
	open_topics_panel(app)
	return false
}

build_topics_panel :: proc(app: ^App) {
	t := &app.topics
	if !t.open do return

	n := len(t.items) + 1
	t.sel = clamp(t.sel, 0, max(n - 1, 0))
	w := 56
	tui.begin_floating(
		&app.ui,
		"topics_panel",
		.Center,
		w,
		0,
		opts = {bg = app.theme.modal_bg, fg = app.theme.text_primary, draw_border = true},
	)
	tui.text(
		&app.ui,
		"topics_hdr",
		tui.fixed_h(1),
		" Topics — j/k move, Enter open, Esc/t close",
		app.theme.accent,
		app.theme.modal_bg,
	)

	all_bg := t.sel == 0 ? app.theme.cursor_bg : app.theme.modal_bg
	all_fg := t.sel == 0 ? app.theme.cursor_fg : app.theme.text_primary
	all_marker := t.sel == 0 ? '>' : ' '
	tui.text(
		&app.ui,
		"topic_all",
		tui.fixed_h(1),
		fmt.tprintf("%c All topics", all_marker),
		all_fg,
		all_bg,
	)

	if t.loading && len(t.items) == 0 {
		tui.text(
			&app.ui,
			"topics_loading",
			tui.fixed_h(1),
			"  Loading topics...",
			app.theme.text_dim,
			app.theme.modal_bg,
		)
	} else {
		for item, i in t.items {
			row_sel := t.sel == i + 1
			row_bg := row_sel ? app.theme.cursor_bg : app.theme.modal_bg
			row_fg := row_sel ? app.theme.cursor_fg : app.theme.text_primary
			marker := row_sel ? '>' : ' '
			name := grapheme_truncate(item.name, w - 16)
			row := fmt.tprintf("%c %s", marker, name)
			if item.unread_count > 0 {
				row = fmt.tprintf("%s  (%d)", row, item.unread_count)
			}
			if item.is_closed {
				row = fmt.tprintf("%s [closed]", row)
			}
			tui.text(
				&app.ui,
				fmt.tprintf("topic_%d", i),
				tui.fixed_h(1),
				row,
				row_fg,
				row_bg,
			)
		}
	}
}
