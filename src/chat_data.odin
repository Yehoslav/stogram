package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:strings"

import "tdlib"

HistoryMode :: enum {
	Initial,
	Older,
	Newer,
	AroundReply,
}

HistoryRequest :: struct {
	token:      string,
	chat_id:    i64,
	mode:       HistoryMode,
	target_id:  i64,
	generation: u64,
	only_local: bool,
}

ChatInfo :: struct {
	id:                      i64,
	title:                   string,
	order:                   i64,
	pinned:                  bool,
	user_id:                 i64,
	messages:                Msg_Window(MessageInfo),
	msg_cursor_id:           i64,
	msg_scroll:              int,
	msg_scroll_base:         int,
	recentre:                bool,
	autoscroll:              bool,
	loaded:                  bool,
	last_read_outbox_msg_id: i64,
	last_read_inbox_msg_id:  i64,
	unread_count:            i64,
	top_loaded:              bool,
	bot_loaded:              bool,
	history_generation:      u64,
	marked:                  map[i64]bool,
}

MediaType :: enum {
	Text,
	Photo,
	Video,
	VideoNote,
	Audio,
	VoiceNote,
	Document,
	Animation,
	Location,
	Contact,
	Poll,
	Dice,
	Game,
	Sticker,
	Other,
}

MessageInfo :: struct {
	id:                i64,
	chat_id:           i64,
	sender_id:         i64,
	content:           string,
	date:              i64,
	outgoing:          bool,
	sender_is_user:    bool,
	reply_to_msg_id:   i64,
	media_type:        MediaType,
	file_id:           i32,
	file_local_path:   string,
	file_name:         string,
	caption:           string,
	pending:           bool,
	edited:            bool,
	forwarded:         bool,
	forward_from_name: string,
	reply_to_content:  string,
	reply_to_sender:   string,
	expanded:          bool,
}

destroy_message :: proc(msg: ^MessageInfo) {
	delete(msg.content)
	delete(msg.file_local_path)
	delete(msg.file_name)
	delete(msg.caption)
	delete(msg.forward_from_name)
	delete(msg.reply_to_content)
	delete(msg.reply_to_sender)
}

destroy_chat :: proc(chat: ^ChatInfo) {
	delete(chat.title)
	for i in 0 ..< count(&chat.messages) {
		destroy_message(get(&chat.messages, i))
	}
	window_free(&chat.messages)
	delete(chat.marked)
}

// clear_chat_messages frees all messages and resets viewport state but
// preserves msg_cursor_id so the user can return to where they left off.
clear_chat_messages :: proc(ci: ^ChatInfo) {
	for i in 0 ..< count(&ci.messages) {
		destroy_message(get(&ci.messages, i))
	}
	window_clear(&ci.messages)
	ci.msg_scroll = 0
	ci.loaded = false
	ci.top_loaded = false
	ci.bot_loaded = false
	ci.history_generation = 0
	clear(&ci.marked)
}

add_chat_from_json :: proc(app: ^App, chat: json.Object) {
	id, id_ok := tdlib.get_int(chat, "id")
	if !id_ok do return
	title, title_ok := tdlib.get_string(chat, "title")
	if !title_ok do return

	user_id: i64 = 0
	if type_obj, ok := tdlib.get_object(chat, "type"); ok {
		type_type, _ := tdlib.get_type(type_obj)
		if type_type == "chatTypePrivate" {
			user_id, _ = tdlib.get_int(type_obj, "user_id")
		}
	}

	order, pinned, has_position := chat_order_from_json(chat)
	// If positions are present, membership in the main chat list is determined
	// by them; this filters out chats merely referenced by messages/forwards.
	// Legacy payloads without positions keep the old behavior.
	in_main_list := !has_position || order != 0

	if existing := find_chat_by_id(app.chats, id); existing != nil {
		delete(existing.title)
		existing.title = strings.clone(title)
		existing.user_id = user_id
		if has_position {
			existing.order = order
			existing.pinned = pinned
		}
		if !in_main_list {
			hide_chat(app, id)
		} else {
			resort_chats(app)
		}
		return
	}

	if hidden := find_hidden_chat_by_id(app.hidden_chats, id); hidden != nil {
		delete(hidden.title)
		hidden.title = strings.clone(title)
		hidden.user_id = user_id
		if has_position {
			hidden.order = order
			hidden.pinned = pinned
		}
		if in_main_list {
			show_chat(app, id)
		}
		return
	}

	info := ChatInfo {
		id      = id,
		title   = strings.clone(title),
		order   = order,
		pinned  = pinned,
		user_id = user_id,
	}
	if in_main_list {
		append(&app.chats, info)
		resort_chats(app)
	} else {
		append(&app.hidden_chats, info)
	}
}

find_hidden_chat_by_id :: proc(chats: [dynamic]ChatInfo, id: i64) -> ^ChatInfo {
	for i in 0 ..< len(chats) {
		if chats[i].id == id {return &chats[i]}
	}
	return nil
}

// find_chat_anywhere finds a chat in the visible main list or among hidden
// chats kept only for metadata (for example forwarded message senders).
find_chat_anywhere :: proc(app: ^App, id: i64) -> ^ChatInfo {
	if ci := find_chat_by_id(app.chats, id); ci != nil {return ci}
	return find_hidden_chat_by_id(app.hidden_chats, id)
}

Chat_List_State :: struct {
	old_ids:      []i64,
	active_id:    i64,
	has_active:   bool,
	selected_id:  i64,
	has_selected: bool,
}

capture_chat_list_state :: proc(app: ^App) -> Chat_List_State {
	state: Chat_List_State
	state.old_ids = make([]i64, len(app.chats), context.temp_allocator)
	for c, i in app.chats do state.old_ids[i] = c.id
	if app.active_idx >= 0 && app.active_idx < len(app.chats) {
		state.has_active = true
		state.active_id = app.chats[app.active_idx].id
	}
	if app.chat_sel >= 0 && app.chat_sel < len(app.chats) {
		state.has_selected = true
		state.selected_id = app.chats[app.chat_sel].id
	}
	return state
}

restore_chat_list_state :: proc(app: ^App, state: Chat_List_State) {
	if len(app.chats) == 0 {
		app.active_idx = -1
		app.active_chat = 0
		app.chat_sel = 0
		clear(&app.chat_search.matches)
		return
	}

	if state.has_active {
		app.active_idx = -1
		for c, i in app.chats {
			if c.id == state.active_id {
				app.active_idx = i
				app.active_chat = state.active_id
				break
			}
		}
		if app.active_idx < 0 {
			app.active_chat = 0
		}
	}

	if state.has_selected {
		for c, i in app.chats {
			if c.id == state.selected_id {
				app.chat_sel = i
				break
			}
		}
	}
	app.chat_sel = clamp(app.chat_sel, 0, len(app.chats) - 1)

	// Remap incremental chat-search matches from old indices to new ones and
	// keep them in display order.
	s := &app.chat_search
	if len(s.matches) > 0 {
		for old_idx, k in s.matches {
			new_idx := -1
			if old_idx >= 0 && old_idx < len(state.old_ids) {
				for c, i in app.chats {
					if c.id == state.old_ids[old_idx] {
						new_idx = i
						break
					}
				}
			}
			s.matches[k] = new_idx
		}
		// Drop stale entries and restore ascending index order.
		w := 0
		for m in s.matches {
			if m >= 0 {
				s.matches[w] = m
				w += 1
			}
		}
		resize(&s.matches, w)
		for i := 1; i < len(s.matches); i += 1 {
			j := i
			for j > 0 && s.matches[j] < s.matches[j - 1] {
				s.matches[j], s.matches[j - 1] = s.matches[j - 1], s.matches[j]
				j -= 1
			}
		}
		if len(s.matches) == 0 {
			s.match_idx = 0
		} else {
			found := false
			for m, i in s.matches {
				if m == app.chat_sel {
					s.match_idx = i
					found = true
					break
				}
			}
			if !found do s.match_idx = clamp(s.match_idx, 0, len(s.matches) - 1)
		}
	}
}

// resort_chats re-sorts the chat list while preserving the identity of the
// active/selected chat and any chat-search matches.
resort_chats :: proc(app: ^App) {
	state := capture_chat_list_state(app)
	sort_chats(&app.chats)
	restore_chat_list_state(app, state)
}

// hide_chat removes a chat from the visible main chat list without discarding
// its metadata/history.
hide_chat :: proc(app: ^App, chat_id: i64) {
	for i in 0 ..< len(app.chats) {
		if app.chats[i].id == chat_id {
			state := capture_chat_list_state(app)
			info := app.chats[i]
			ordered_remove(&app.chats, i)
			if hidden := find_hidden_chat_by_id(app.hidden_chats, chat_id); hidden != nil {
				destroy_chat(hidden)
				hidden^ = info
			} else {
				append(&app.hidden_chats, info)
			}
			restore_chat_list_state(app, state)
			return
		}
	}
}

// show_chat moves a previously hidden chat back into the visible main chat
// list and re-sorts it into position.
show_chat :: proc(app: ^App, chat_id: i64) -> bool {
	for i in 0 ..< len(app.hidden_chats) {
		if app.hidden_chats[i].id == chat_id {
			state := capture_chat_list_state(app)
			info := app.hidden_chats[i]
			ordered_remove(&app.hidden_chats, i)
			append(&app.chats, info)
			sort_chats(&app.chats)
			restore_chat_list_state(app, state)
			return true
		}
	}
	return false
}

// set_chat_main_position applies a main-list position, showing/hiding the chat
// as it enters/leaves the main chat list (order == 0 means removed).
set_chat_main_position :: proc(
	app: ^App,
	chat_id: i64,
	order: i64,
	pinned: bool,
	has_pinned: bool,
) {
	if ci := find_chat_by_id(app.chats, chat_id); ci != nil {
		if order == 0 {
			ci.order = 0
			ci.pinned = false
			hide_chat(app, chat_id)
		} else {
			ci.order = order
			if has_pinned do ci.pinned = pinned
			resort_chats(app)
		}
		return
	}
	if hidden := find_hidden_chat_by_id(app.hidden_chats, chat_id); hidden != nil {
		if order == 0 {
			hidden.order = 0
			hidden.pinned = false
		} else {
			hidden.order = order
			if has_pinned do hidden.pinned = pinned
			show_chat(app, chat_id)
		}
	}
}

// is_main_chat_list_position reports whether position refers to the main chat
// list (ignoring archive and custom folder lists).
is_main_chat_list_position :: proc(position: json.Object) -> bool {
	list_obj, list_ok := tdlib.get_object(position, "list")
	if !list_ok do return false
	list_type, type_ok := tdlib.get_type(list_obj)
	return type_ok && list_type == "chatListMain"
}

// chat_position_from_json extracts the main-list order and pin state from a
// chatPosition object. ok is false for non-main-list positions or malformed
// objects.
chat_position_from_json :: proc(position: json.Object) -> (order: i64, pinned: bool, has_pinned: bool, ok: bool) {
	if !is_main_chat_list_position(position) do return
	o, order_ok := tdlib.get_int(position, "order")
	if !order_ok do return
	order = o
	pinned, has_pinned = tdlib.get_bool(position, "is_pinned")
	return order, pinned, has_pinned, true
}

// chat_order_from_json extracts the main-list position from a chat object
// returned by updateNewChat. Newer TDLib versions expose positions as an array
// of chatPosition; fall back to a top-level order for older payloads.
chat_order_from_json :: proc(chat: json.Object) -> (order: i64, pinned: bool, found: bool) {
	if positions, arr_ok := tdlib.get_array(chat, "positions"); arr_ok {
		for pos_val in positions {
			pos_obj, obj_ok := pos_val.(json.Object)
			if !obj_ok do continue
			o, p, has_pinned, ok := chat_position_from_json(pos_obj)
			if !ok do continue
			return o, has_pinned && p, true
		}
		// The positions array is authoritative: no main-list entry means the
		// chat is not in the main chat list (order 0).
		return 0, false, true
	}
	if o, ok := tdlib.get_int(chat, "order"); ok {
		p, _ := tdlib.get_bool(chat, "is_pinned")
		return o, p, true
	}
	return 0, false, false
}

// apply_chat_positions replaces the chat's main-list position from a full
// positions array (updateChatLastMessage). A missing main-list entry means the
// chat was removed from the main list.
apply_chat_positions :: proc(app: ^App, chat_id: i64, positions: json.Array) {
	order: i64
	pinned: bool
	has_pinned: bool
	for pos_val in positions {
		pos_obj, obj_ok := pos_val.(json.Object)
		if !obj_ok do continue
		o, p, hp, ok := chat_position_from_json(pos_obj)
		if !ok do continue
		order = o
		pinned = p
		has_pinned = hp
		break
	}
	if order == 0 {
		pinned = false
		has_pinned = true
	}
	set_chat_main_position(app, chat_id, order, pinned, has_pinned)
}

update_chat_position :: proc(app: ^App, chat_id: i64, position: json.Object) {
	order, pinned, has_pinned, ok := chat_position_from_json(position)
	if !ok do return

	// order == 0 means the chat was removed from the main chat list.
	if order == 0 {
		pinned = false
		has_pinned = true
	}
	set_chat_main_position(app, chat_id, order, pinned, has_pinned)
}

send_history_request :: proc(
	app: ^App,
	chat_id: i64,
	limit: i32,
	from_message_id: i64,
	offset: i32,
	mode: HistoryMode,
	target_id: i64 = 0,
	only_local: bool = false,
) {
	app.next_history_token += 1
	token := fmt.aprintf("history-%d", app.next_history_token)
	ci := find_chat_by_id(app.chats, chat_id)
	if ci == nil {
		delete(token)
		return
	}
	app.pending_history[token] = HistoryRequest {
		token      = token,
		chat_id    = chat_id,
		mode       = mode,
		target_id  = target_id,
		generation = ci.history_generation,
		only_local = only_local,
	}
	log.infof(
		"History request token=%s chat=%d mode=%v limit=%d from=%d offset=%d local=%v",
		token,
		chat_id,
		mode,
		limit,
		from_message_id,
		offset,
		only_local,
	)
	tdlib.send(
		app.td,
		tdlib.get_chat_history(chat_id, limit, from_message_id, offset, token, only_local),
	)
}

history_request_pending :: proc(app: ^App, chat_id: i64, mode: HistoryMode) -> bool {
	for _, request in app.pending_history {
		if request.chat_id == chat_id && request.mode == mode {
			return true
		}
	}
	return false
}

// parse_message_info extracts all fields from a TDLib message JSON object
// and returns a MessageInfo. It does NOT insert into any ChatInfo.
// Side effects: may trigger file downloads or user lookups via app.td.
parse_message_info :: proc(app: ^App, msg_obj: json.Object) -> (msg: MessageInfo, ok: bool) {
	chat_id, _ := tdlib.get_int(msg_obj, "chat_id")

	id, id_ok := tdlib.get_int(msg_obj, "id")
	if !id_ok do return

	date, _ := tdlib.get_int(msg_obj, "date")
	outgoing, _ := tdlib.get_bool(msg_obj, "is_outgoing")

	sender_id: i64 = 0
	sender_is_user := false
	if sid_obj, ok := tdlib.get_object(msg_obj, "sender_id"); ok {
		sid, _ := tdlib.get_int(sid_obj, "user_id")
		if sid != 0 {
			sender_id = sid
			sender_is_user = true
		} else {
			sid, _ = tdlib.get_int(sid_obj, "chat_id")
			sender_id = sid
			sender_is_user = false
		}
	}

	parsed: ParsedContent
	if content_obj, ok := tdlib.get_object(msg_obj, "content"); ok {
		parsed = parse_message_content(content_obj)
		if parsed.file_local_path == "" && parsed.file_id != 0 {
			tdlib.send(app.td, tdlib.download_file(parsed.file_id))
		}
	}

	reply_to_msg_id: i64 = 0
	if reply_to_obj, ok := tdlib.get_object(msg_obj, "reply_to"); ok {
		reply_to_msg_id, _ = tdlib.get_int(reply_to_obj, "message_id")
	}

	edit_date, has_edit := tdlib.get_int(msg_obj, "edit_date")
	edited := has_edit && edit_date > 0

	forwarded := false
	forward_from_name := ""
	if fwd_obj, ok := tdlib.get_object(msg_obj, "forward_origin"); ok {
		fwd_type, _ := tdlib.get_type(fwd_obj)
		switch fwd_type {
		case "messageForwardOriginUser":
			fwd_uid, _ := tdlib.get_int(fwd_obj, "sender_user_id")
			if fwd_uid > 0 {
				forwarded = true
				if fwd_uid in app.users {
					forward_from_name = app.users[fwd_uid].display_name
				} else {
					forward_from_name = fmt.tprintf("User%d", fwd_uid)
					tdlib.send(app.td, tdlib.get_user(fwd_uid))
				}
			}
		case "messageForwardOriginChannel":
			fwd_chat_id, _ := tdlib.get_int(fwd_obj, "chat_id")
			chat_name := ""
			if c := find_chat_anywhere(app, fwd_chat_id); c != nil {
				chat_name = c.title
			}
			if chat_name == "" {chat_name = fmt.tprintf("Chat%d", fwd_chat_id)}
			forwarded = true
			forward_from_name = chat_name
		case "messageForwardOriginHiddenUser":
			fwd_name, _ := tdlib.get_string(fwd_obj, "sender_name")
			if fwd_name != "" {
				forwarded = true
				forward_from_name = fwd_name
			}
		}
	}

	info := MessageInfo {
		id                = id,
		date              = date,
		chat_id           = chat_id,
		sender_id         = sender_id,
		sender_is_user    = sender_is_user,
		content           = strings.clone(parsed.content_str),
		media_type        = parsed.media_type,
		outgoing          = outgoing,
		reply_to_msg_id   = reply_to_msg_id,
		file_id           = parsed.file_id,
		file_local_path   = strings.clone(parsed.file_local_path),
		file_name         = strings.clone(parsed.file_name),
		caption           = strings.clone(parsed.caption),
		pending           = id < 0,
		edited            = edited,
		forwarded         = forwarded,
		forward_from_name = strings.clone(forward_from_name),
	}
	if info.sender_is_user && info.sender_id > 0 && !(info.sender_id in app.users) {
		tdlib.send(app.td, tdlib.get_user(info.sender_id))
	}
	return info, true
}

add_message_from_json :: proc(
	app: ^App,
	msg_obj: json.Object,
) -> (
	msg: MessageInfo,
	msg_idx: int,
	ok: bool,
) {
	chat_id, _ := tdlib.get_int(msg_obj, "chat_id")
	ci := find_chat_by_id(app.chats, chat_id)
	if ci == nil do return

	id, id_ok := tdlib.get_int(msg_obj, "id")
	if !id_ok do return

	// Dedup: skip if already in viewport
	if has_msg(&ci.messages, id) {return}

	// Only add to active chat's viewport if we're at the bottom
	if ci.id != app.active_chat || !ci.bot_loaded {return}

	info, info_ok := parse_message_info(app, msg_obj)
	if !info_ok do return

	viewport_prepend(ci, []MessageInfo{info})
	return info, 0, true
}

load_messages :: proc(app: ^App, obj: json.Object, request := HistoryRequest{}) {
	msg_type, _ := tdlib.get_type(obj)
	if msg_type != "messages" do return

	chat_id, chat_ok := tdlib.get_int(obj, "chat_id")
	if !chat_ok {chat_id = request.chat_id}
	ci := find_chat_by_id(app.chats, chat_id)
	if ci == nil do return
	if request.generation != ci.history_generation do return

	msgs_arr, arr_ok := tdlib.get_array(obj, "messages")
	if !arr_ok do return
	log.infof(
		"History response token=%s chat=%d mode=%v messages=%d existing=%d",
		request.token,
		chat_id,
		request.mode,
		len(msgs_arr),
		count(&ci.messages),
	)

	// Parse TDLib JSON into MessageInfo values.
	new_msgs := make([dynamic]MessageInfo, context.temp_allocator)
	for msg_val in msgs_arr {
		msg_obj, obj_ok := msg_val.(json.Object)
		if !obj_ok do continue
		msg, msg_ok := parse_message_info(app, msg_obj)
		if msg_ok {
			append(&new_msgs, msg)
		}
	}
	log.infof(
		"History viewport token=%s chat=%d total=%d new_candidates=%d",
		request.token,
		chat_id,
		count(&ci.messages),
		len(new_msgs),
	)

	switch request.mode {
	case .Initial:
		viewport_replace(ci, new_msgs[:])
		if len(new_msgs) == 0 && request.only_local {
			// Nothing cached locally — let TDLib load from its DB/server.
			log.infof("History local-only empty, retrying from network chat=%d", chat_id)
			send_history_request(app, ci.id, 50, 0, 0, .Initial, only_local = false)
		} else if len(new_msgs) == 0 {
			ci.bot_loaded = true
		} else {
			// A from-the-end result includes the chat's latest message, so new
			// messages can stream in via updateNewMessage from here on.
			ci.bot_loaded = true
			// If the page is short, fill the window. Requesting from
			// (oldest - 1) creates a cache gap that TDLib resolves from its
			// own message database and/or the server.
			if len(new_msgs) < 50 {
				log.infof(
					"History partial (%d < 50), filling from oldest-1 chat=%d",
					len(new_msgs),
					chat_id,
				)
				oldest := back(&ci.messages)^
				send_history_request(app, ci.id, 50, oldest.id, 0, .Older)
			}
		}
	case .Older:
		viewport_append(ci, new_msgs[:])
		if len(new_msgs) == 0 &&
		   !request.only_local &&
		   !history_request_pending(app, ci.id, .Older) {
			ci.top_loaded = true
		}
	case .Newer:
		viewport_prepend(ci, new_msgs[:])
		if len(new_msgs) == 0 &&
		   !request.only_local &&
		   !history_request_pending(app, ci.id, .Newer) {
			ci.bot_loaded = true
		}
	case .AroundReply:
		viewport_replace(ci, new_msgs[:])
		// A jump into mid-history means newer messages may be missing.
		ci.bot_loaded = false
		if request.target_id != 0 {
			ci.msg_cursor_id = request.target_id
			ci.recentre = true
		}
	}

	// Fill reply_to fields for messages whose targets are already loaded,
	// and fetch single messages for targets that aren't loaded yet.
	reply_ids: map[i64]i64
	for msg_val in msgs_arr {
		msg_obj := msg_val.(json.Object) or_continue
		msg_id, id_ok := tdlib.get_int(msg_obj, "id")
		assert(msg_id != 0)
		reply_to_obj := tdlib.get_object(msg_obj, "reply_to") or_continue
		rid := tdlib.get_int(reply_to_obj, "message_id") or_continue
		if rid == 0 do continue
		if rmsg := find_msg_by_id(&ci.messages, rid); rmsg != nil {
			// Target already loaded — fill in the referring message's reply fields.
			if ref := find_msg_by_id(&ci.messages, msg_id);
			   ref != nil && ref.reply_to_content == "" {
				delete(ref.reply_to_sender)
				ref.reply_to_sender = strings.clone(get_sender_name(app, rmsg))
				delete(ref.reply_to_content)
				ref.reply_to_content = strings.clone(rmsg.content)
			}
		} else {
			reply_ids[rid] = msg_id
		}
	}
	for rid, msg_id in reply_ids {
		app.next_history_token += 1
		token := fmt.aprintf("reply-%d", app.next_history_token)
		app.pending_single_replies[token] = {
			chat_id          = ci.id,
			referring_msg_id = msg_id,
		}
		tdlib.send(app.td, tdlib.get_message(ci.id, rid, token))
	}
	delete(reply_ids)
	ci.loaded = true
}
