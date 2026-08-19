package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:slice"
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
	user_id:                 i64,
	messages:                [dynamic]MessageInfo,
	msg_cursor_id:           i64,
	msg_scroll:              int,
	prev_cursor_id:          i64,
	scroll_anchor_id:        i64,
	scroll_anchor_dy:        int,
	scroll_anchor_valid:     bool,
	scroll_at_bottom:        bool,
	loaded:                  bool,
	last_read_outbox_msg_id: i64,
	last_read_inbox_msg_id:  i64,
	unread_count:            i64,
	top_loaded:              bool,
	bot_loaded:              bool,
	history_generation:      u64,
	msg_row_map:             [dynamic]int, // row index → message index for scroll anchoring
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
	caption:           string,
	pending:           bool,
	edited:            bool,
	forwarded:         bool,
	forward_from_name: string,
	reply_to_content:  string,
	reply_to_sender:   string,
}

destroy_message :: proc(msg: ^MessageInfo) {
	delete(msg.content)
	delete(msg.file_local_path)
	delete(msg.caption)
	delete(msg.forward_from_name)
	delete(msg.reply_to_content)
	delete(msg.reply_to_sender)
}

destroy_chat :: proc(chat: ^ChatInfo) {
	delete(chat.title)
	if chat.messages != nil {
		for &m in chat.messages {
			destroy_message(&m)
		}
		delete(chat.messages)
	}
	delete(chat.msg_row_map)
}

// clear_chat_messages frees all messages and resets viewport state but
// preserves msg_cursor_id so the user can return to where they left off.
clear_chat_messages :: proc(ci: ^ChatInfo) {
	if ci.messages != nil {
		for &m in ci.messages {
			destroy_message(&m)
		}
		delete(ci.messages)
	}
	ci.messages = make([dynamic]MessageInfo)
	delete(ci.msg_row_map)
	ci.msg_row_map = make([dynamic]int)
	ci.msg_scroll = 0
	ci.prev_cursor_id = 0
	ci.loaded = false
	ci.top_loaded = false
	ci.bot_loaded = false
	ci.history_generation = 0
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

	info := ChatInfo {
		id       = id,
		title    = strings.clone(title),
		order    = 0,
		user_id  = user_id,
		messages = make([dynamic]MessageInfo),
	}
	append(&app.chats, info)
}

update_chat_position :: proc(app: ^App, chat_id: i64, position: json.Object) {
	list_obj, list_ok := tdlib.get_object(position, "list")
	if !list_ok do return
	list_type, type_ok := tdlib.get_type(list_obj)
	if !type_ok || list_type != "chatListMain" do return

	order, order_ok := tdlib.get_int(position, "order")
	if !order_ok do return
	if order == 0 do return

	for _, i in app.chats {
		if app.chats[i].id == chat_id {
			app.chats[i].order = order
			break
		}
	}

	sort_chats(&app.chats)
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
			for c in app.chats {
				if c.id == fwd_chat_id {chat_name = c.title; break}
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
	if has_msg(ci.messages[:], id) {return}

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
		len(ci.messages),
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
		len(ci.messages),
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
				log.infof("History partial (%d < 50), filling from oldest-1 chat=%d", len(new_msgs), chat_id)
				oldest := slice.last(ci.messages[:])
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
		if rmsg := find_msg_by_id(ci.messages, rid); rmsg != nil {
			// Target already loaded — fill in the referring message's reply fields.
			if ref := find_msg_by_id(ci.messages, msg_id);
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
