package main

import "core:c"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:time"
import "core:mem"
import "core:slice"

import nc "notcurses"
import "tdlib"

TDLibEvent :: struct {
	obj: json.Object,
}
KeyPress :: nc.NcInput
EditorPoll :: struct {}
PasteMsg   :: struct { text: string }

Msg :: union {
	TDLibEvent,
	KeyPress,
	EditorPoll,
	PasteMsg,
}

MAX_VIEWPORT_SIZE :: 500

ChatInfo :: struct {
	id:                       i64,
	title:                    string,
	order:                    i64,
	user_id:                  i64,
	messages:                 [dynamic]MessageInfo,
	msg_cursor_id:            i64,
	msg_scroll:               int,
	loaded:                   bool,
	last_read_outbox_msg_id:  i64,
	last_read_inbox_msg_id:   i64,
	unread_count:             i64,
	top_loaded:               bool,
	bot_loaded:               bool,
	history_generation:       u64,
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
}

MessageInfo :: struct {
	id:              i64,
	chat_id:         i64,
	sender_id:       i64,
	content:         string,
	date:            i64,
	outgoing:        bool,
	sender_is_user:  bool,
	reply_to_msg_id: i64,
	media_type:      MediaType,
	file_id:         i32,
	file_local_path: string,
	caption:         string,
	pending:         bool,
	edited:          bool,
	forwarded:       bool,
	forward_from_name: string,
	reply_to_content: string,
	reply_to_sender:  string,
}

HistoryMode :: enum {
	Initial,
	Older,
	Newer,
	AroundReply,
	ReplyPrefetch,
}

HistoryRequest :: struct {
	token:       string,
	chat_id:     i64,
	mode:        HistoryMode,
	target_id:   i64,
	generation:  u64,
	only_local:  bool,
}

UserInfo :: struct {
	id:           i64,
	display_name: string,
	online:       bool,
	last_seen:    i64,
}

ReplyTarget :: struct {
	msg_id:  i64,
	sender:  string,
	snippet: string,
}

DisplayRow :: struct {
	text:    string,
	curs:    bool,
	head:    bool,
	mine:    bool,
	reply:   bool,
	sticker: int,
	msg_idx: int,
	status:  string,
	edited_mark: string,
	seen_mark:   string,
	forwarded: bool,
}

AuthStep :: enum {
	Init,
	WaitTdlibParams,
	EnterPhone,
	WaitCode,
	EnterCode,
	WaitPassword,
	EnterPassword,
	Ready,
	Closing,
}

FocusPane :: enum {
	Auth,
	Chats,
	Messages,
}

FrameLayout :: struct {
	body:      Rect,
	chats:     Rect,
	messages:  Rect,
	chat_info: Rect,
}

ModalType :: enum {
	None,
	Delete,
	Download,
}

App :: struct {
	ncs:                 ^nc.Notcurses,
	pl:                  ^nc.Plane,
	td:                  tdlib.Client,
	auth_step:           AuthStep,
	focus:               FocusPane,
	fl:                  FrameLayout,
	input_box:           InputBox,
	prompt_buf:          strings.Builder,
	info_buf:            strings.Builder,
	status_buf:          strings.Builder,
	phone:               string,
	chats:               [dynamic]ChatInfo,
	chat_sel:            int,
	chat_scroll:         int,
	active_idx:          int,
	active_chat:         i64,
	users:               map[i64]UserInfo,
	sticker_planes:      [dynamic]^nc.Plane,
	editor_waiting:      bool,
	editor_proc:         os.Process,
	editor_path:         string,
	editor_chat_id:      i64,
	editor_initial_text: string,
	editor_name:         string,
	modal_type:          ModalType,
	modal_active:        bool,
	modal_chat_id:       i64,
	modal_msg_id:        i64,
	modal_revoke:        bool,
	show_chat_info:      bool,
	notifications: [dynamic]Notification,
	splash_shown: bool,
	next_history_token: u64,
	pending_history: map[string]HistoryRequest,
	pending_single_replies: map[string]struct{chat_id: i64, referring_msg_id: i64},
}


main :: proc() {
	log_file, log_err := os.open("stogram.log", {.Write, .Create, .Trunc})
	_logger := context.logger
	if log_err == nil {
		_logger = log.create_file_logger(log_file)
	}
	context.logger = _logger
	defer if log_err == nil do log.destroy_file_logger(context.logger)

	when ODIN_DEBUG {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track,	context.allocator)
		context.allocator =	mem.tracking_allocator(&track)

		defer {
			if len(track.allocation_map) > 0 {
				log.infof("=== %v	allocations	not	freed: ===\n", len(track.allocation_map))
				for	_, entry in	track.allocation_map {
					log.infof("- %v bytes	@ %v\n", entry.size, entry.location)
				}
			}
			mem.tracking_allocator_destroy(&track)
		}
	}

	ncs, ok := nc.init()
	if !ok {
		fmt.eprintln("ERROR: failed to initialize notcurses")
		os.exit(1)
	}
	defer nc.destroy(ncs)
	_, _ = os.write(os.stdout, []u8{0x1b, '[', '?', '2', '0', '0', '4', 'h'})

	tdlib.set_log_file_path("stogram_td.log")
	tdlib.set_log_verbosity(3)

	td := tdlib.create()
	defer tdlib.destroy(&td)

	plane := nc.stdplane(ncs)

	app := App {
		ncs             = ncs,
		pl              = plane,
		td              = td,
		auth_step       = .Init,
		focus           = .Auth,
		chats           = make([dynamic]ChatInfo),
		active_idx      = -1,
		users           = make(map[i64]UserInfo),
		pending_history = make(map[string]HistoryRequest),
		pending_single_replies = make(map[string]struct{chat_id: i64, referring_msg_id: i64}),
		sticker_planes  = make([dynamic]^nc.Plane),
	}
	input_box_init(&app.input_box)
	strings.builder_init_len_cap(&app.status_buf, 0, 256)
	strings.builder_init_len_cap(&app.info_buf, 0, 256)
	strings.builder_init_len_cap(&app.prompt_buf, 0, 256)

	defer {
		stop_session()
		for &chat in &app.chats do destroy_chat(&chat)
		delete(app.chats)
		for p in app.sticker_planes {
			nc.plane_destroy(p)
		}
		delete(app.sticker_planes)
		for _, user in app.users do delete(user.display_name)
		delete(app.users)
		for token, _ in app.pending_history do delete(token)
		delete(app.pending_history)
		for token, _ in app.pending_single_replies do delete(token)
		delete(app.pending_single_replies)
		strings.builder_destroy(&app.status_buf)
		strings.builder_destroy(&app.info_buf)
		strings.builder_destroy(&app.prompt_buf)
		delete(app.input_box.text)
	}


	app.auth_step = .WaitTdlibParams
	start_session()

	app_loop(&app)
}

app_loop :: proc(app: ^App) {
	msgs: [dynamic]Msg
	defer delete(msgs)

	for app.auth_step != .Closing {
		free_all(context.temp_allocator)
		clear(&msgs)
		poll_events(app, &msgs)
		if len(msgs) > 0 || len(app.notifications) > 0 {
			for msg in msgs {
				handle_msg(app, msg)
			}
			draw(app)
			nc.render(app.ncs)
		}
	}
}

poll_events :: proc(app: ^App, msgs: ^[dynamic]Msg) {
	val, ok := tdlib.receive(&app.td, 0)
	if ok {
		if obj, obj_ok := val.(json.Object); obj_ok {
			append(msgs, Msg(TDLibEvent{obj}))
		}
		for {
			val, ok := tdlib.receive(&app.td, 0)
			if !ok {break}
			if obj, obj_ok := val.(json.Object); obj_ok {
				append(msgs, Msg(TDLibEvent{obj}))
			}
		}
	} else {
		time.sleep(15 * time.Millisecond)
	}

	// ── Collect keys and scan for bracketed paste ──
	key_buf: [dynamic]rune
	defer delete(key_buf)
	for {
		if _, ni, ok := nc.get_nblock(app.ncs); ok {
			if ni.id == nc.NCKEY_RESIZE {
				_ = 2+2
			}
			append(&key_buf, ni.id)
			append(msgs, Msg(KeyPress(ni)))
		} else {
			break
		}
	}
	key_start := len(msgs) - len(key_buf)

	if len(key_buf) >= 12 {
		MARKER_LEN :: 6  // esc + '[' + '2' + '0' + '0'/'1' + '~'
		start_idx := -1
		for i := 0; i <= len(key_buf) - MARKER_LEN; i += 1 {
			if key_buf[i] == 27 && key_buf[i+1] == '[' &&
			   key_buf[i+2] == '2' && key_buf[i+3] == '0' &&
			   key_buf[i+4] == '0' && key_buf[i+5] == '~' {
				start_idx = i
				break
			}
		}
		if start_idx >= 0 {
			end_idx := -1
			for i := start_idx + MARKER_LEN; i <= len(key_buf) - MARKER_LEN; i += 1 {
				if key_buf[i] == 27 && key_buf[i+1] == '[' &&
				   key_buf[i+2] == '2' && key_buf[i+3] == '0' &&
				   key_buf[i+4] == '1' && key_buf[i+5] == '~' {
					end_idx = i
					break
				}
			}
			if end_idx > start_idx {
				sb: strings.Builder
				defer strings.builder_destroy(&sb)
				for i := start_idx + MARKER_LEN; i < end_idx; i += 1 {
					r := key_buf[i]
					if r == nc.NCKEY_ENTER {
						r = '\n'
					}
					strings.write_rune(&sb, r)
				}
				paste_text := strings.clone(strings.to_string(sb), allocator=context.temp_allocator)

				// Remove paste key events from msgs
				rem_start := key_start + start_idx
				rem_end   := key_start + end_idx + MARKER_LEN
				for i := rem_end - 1; i >= rem_start; i -= 1 {
					ordered_remove(msgs, i)
				}
				append(msgs, Msg(PasteMsg{paste_text}))
			}
		}
	}

	if app.editor_waiting {
		append(msgs, Msg(EditorPoll{}))
	}
}

handle_msg :: proc(app: ^App, msg: Msg) {
	#partial switch m in msg {
	case TDLibEvent:
		handle_update(app, m.obj)
	case KeyPress:
		handle_key(app, m)
	case EditorPoll:
		handle_editor_done(app)
	case PasteMsg:
		if app.focus == .Messages && app.active_idx >= 0 && app.input_box.is_typing {
			input_box_add_text(&app.input_box, m.text)
			input_box_ensure_cursor_visible(&app.input_box, app.fl.messages.w - INPUT_PREFIX_WIDTH)
		}
	}
}

cleanup_editor :: proc(app: ^App) {
	delete(app.editor_initial_text)
	app.editor_initial_text = ""
	delete(app.editor_name)
	app.editor_name = ""
	_ = os.remove(app.editor_path)
	app.editor_path = ""
	app.editor_chat_id = 0
}

handle_editor_done :: proc(app: ^App) {
	state, w_err := os.process_wait(app.editor_proc, 0)
	if w_err != nil || !state.exited {return}
	app.editor_waiting = false
	defer cleanup_editor(app)

	if !state.success {
		push_notification(
			app,
			fmt.tprintf("'%s' failed (exit code %d)", app.editor_name, state.exit_code),
		)
		return
	}

	data, r_err := os.read_entire_file(app.editor_path, context.temp_allocator)
	chat_name := "Unknown"
	for c in app.chats {
		if c.id == app.editor_chat_id {
			chat_name = c.title
			break
		}
	}
	same_chat := app.active_chat == app.editor_chat_id
	if r_err == nil && len(data) > 0 {
		content := strings.trim_space(string(data))
		if len(content) > 0 {
			if content == app.editor_initial_text {
				push_notification(
					app,
					fmt.tprintf("Editor didn't modify the file for %s", chat_name),
				)
				return
			}
		input_box_clear(&app.input_box)
		input_box_add_text(&app.input_box, content)
		app.input_box.is_typing = true
			if same_chat {
				push_notification(
					app,
					fmt.tprintf("Edit done for %s — Enter to send, Esc to cancel", chat_name),
				)
			} else {
				push_notification(
					app,
					fmt.tprintf(
						"Edit done for %s — now viewing %s",
						chat_name,
						app.chats[app.active_idx].title,
					),
				)
			}
		} else {
			push_notification(app, fmt.tprintf("Editor returned empty message for %s", chat_name))
		}
	} else {
		push_notification(app, fmt.tprintf("Failed to read editor output for %s", chat_name))
	}
}

handle_update :: proc(app: ^App, obj: json.Object) {
	capture_frame(app, obj)
	// History results are correlated through TDLib's application-defined @extra.
	// This must happen before generic update/error handling because several history
	// requests can be in flight at once.
	if token, ok := tdlib.get_string(obj, "@extra"); ok {
		if request, pending := app.pending_history[token]; pending {
			_, _ = delete_key(&app.pending_history, token)
			delete(request.token)
			if tdlib.is_error(obj) {
				code, _ := tdlib.get_error_code(obj)
				message, _ := tdlib.get_error_message(obj)
				push_notification(app, fmt.tprintf("History request failed (%d): %s", code, message))
				log.errorf("History request failed %d: %s", code, message)
				return
			}
			load_messages(app, obj, request)
			return
		}
		if info, pending := app.pending_single_replies[token]; pending {
			_, _ = delete_key(&app.pending_single_replies, token)
			log.infof("%v", obj)
			if tdlib.is_error(obj) {return}
			if target, ok := parse_message_info(app, obj); ok {
				ci := find_chat_by_id(app.chats, info.chat_id)
				if ci == nil {return}
				if ref := find_msg_by_id(ci.messages, info.referring_msg_id); ref != nil && ref.reply_to_content == "" {
					delete(ref.reply_to_sender)
					ref.reply_to_sender = strings.clone(get_sender_name(app, &target))
					delete(ref.reply_to_content)
					ref.reply_to_content = strings.clone(target.content)
				}
			}
			return
		}
	}

	if tdlib.is_error(obj) {
		code, _ := tdlib.get_error_code(obj)
		msg, msg_ok := tdlib.get_error_message(obj)
		if msg_ok {
			push_notification(app, fmt.tprintf("Error %d: %s", code, msg))
			log.errorf("TDLib error %d: %s", code, msg)
		}
		return
	}

	#partial switch tdlib.parse_update_type(obj) {
	case .AuthorizationState:
		state_obj, ok := tdlib.get_object(obj, "authorization_state")
		if !ok {
			log.error("updateAuthorizationState missing authorization_state")
			return
		}
		handle_auth_state(app, state_obj)

	case .NewChat:
		chat_obj, ok := tdlib.get_object(obj, "chat")
		if !ok do return
		add_chat_from_json(app, chat_obj)

	case .ChatPosition:
		chat_id, cid_ok := tdlib.get_int(obj, "chat_id")
		pos_obj, pos_ok := tdlib.get_object(obj, "position")
		if !cid_ok || !pos_ok do return
		update_chat_position(app, chat_id, pos_obj)

	case .ChatReadOutbox:
		chat_id, _ := tdlib.get_int(obj, "chat_id")
		last_read, _ := tdlib.get_int(obj, "last_read_outbox_message_id")
		for i in 0 ..< len(app.chats) {
			if app.chats[i].id == chat_id {
				app.chats[i].last_read_outbox_msg_id = last_read
				break
			}
		}

	case .ChatReadInbox:
		chat_id, _ := tdlib.get_int(obj, "chat_id")
		last_read, _ := tdlib.get_int(obj, "last_read_inbox_message_id")
		unread, _ := tdlib.get_int(obj, "unread_count")
		for i in 0 ..< len(app.chats) {
			if app.chats[i].id == chat_id {
				app.chats[i].last_read_inbox_msg_id = last_read
				app.chats[i].unread_count = unread
				break
			}
		}

	case .ConnectionState:
		conn_obj, _ := tdlib.get_object(obj, "state")
		if conn_state, ok := tdlib.parse_connection_state(conn_obj); ok {
			log.infof("Connection state: %v", conn_state)
			update_sb(&app.info_buf, "Connection: %v", conn_state)
		}

	case .NewMessage:
		msg_obj, ok := tdlib.get_object(obj, "message")
		if ok {add_message_from_json(app, msg_obj)}

	case .MessageSendSucceeded:
		if app.active_idx < 0 {break}
		ci := &app.chats[app.active_idx]
		old_id, _ := tdlib.get_int(obj, "old_message_id")
		if msg_obj, ok := tdlib.get_object(obj, "message"); ok {
			new_id, _ := tdlib.get_int(msg_obj, "chat_id") // skip
			new_id, _ = tdlib.get_int(msg_obj, "id")
			for i in 0 ..< len(ci.messages) {
				if ci.messages[i].id == old_id {
					ci.messages[i].id = new_id
					ci.messages[i].pending = false
					if ci.msg_cursor_id == old_id {
						ci.msg_cursor_id = new_id
					}
					break
				}
			}
		}

	case .MessageSendFailed:
		if app.active_idx < 0 {break}
		ci := &app.chats[app.active_idx]
		old_id, _ := tdlib.get_int(obj, "old_message_id")
		error_msg, _ := tdlib.get_error_message(obj)
		for i in 0 ..< len(ci.messages) {
			if ci.messages[i].id == old_id {
				destroy_message(&ci.messages[i])
				ordered_remove(&ci.messages, i)
				if ci.msg_cursor_id == old_id {
					ci.msg_cursor_id = 0
				}
				break
			}
		}
		if error_msg != "" {
			push_notification(app, fmt.tprintf("Send failed: %s", error_msg))
		} else {
			push_notification(app, "Failed to send message")
		}

	case .MessageContent:
		chat_id, _ := tdlib.get_int(obj, "chat_id")
		msg_id, _ := tdlib.get_int(obj, "message_id")
		if chat_id != app.active_chat || app.active_idx < 0 {break}
		ci := &app.chats[app.active_idx]
		for i in 0 ..< len(ci.messages) {
			if ci.messages[i].id == msg_id {
				content_obj, ok := tdlib.get_object(obj, "new_content")
				if !ok {break}
				parsed := parse_message_content(content_obj)
				delete(ci.messages[i].content)
				ci.messages[i].content = strings.clone(parsed.content_str)


				ci.messages[i].media_type = parsed.media_type
				if parsed.file_id != 0 {
					ci.messages[i].file_id = parsed.file_id
				}
				if parsed.file_local_path != "" {
					delete(ci.messages[i].file_local_path)
					ci.messages[i].file_local_path = strings.clone(parsed.file_local_path)
				}
				if parsed.caption != "" {
					delete(ci.messages[i].caption)
					ci.messages[i].caption = strings.clone(parsed.caption)
				}
				if parsed.file_local_path == "" && parsed.file_id != 0 {
					tdlib.send(&app.td, tdlib.download_file(parsed.file_id))
				}
				ci.messages[i].edited = true
				break
			}
		}

	case .DeleteMessages:
		chat_id, _ := tdlib.get_int(obj, "chat_id")
		if chat_id != app.active_chat || app.active_idx < 0 {break}
		ci := &app.chats[app.active_idx]
		if ids_arr, ok := tdlib.get_array(obj, "message_ids"); ok {
			for id_val in ids_arr {
				msg_id, ok := id_val.(json.Integer)
				if !ok {continue}
				deleted := false
				for j := len(ci.messages) - 1; j >= 0; j -= 1 {
					if ci.messages[j].id == msg_id {
						destroy_message(&ci.messages[j])
						ordered_remove(&ci.messages, j)
						if ci.msg_cursor_id == msg_id {
							ci.msg_cursor_id = 0
						}
						deleted = true
						break
					}
				}
				if deleted {
					push_notification(app, "Message deleted")
				}
			}
		}

	case .File:
		if file_obj, ok := tdlib.get_object(obj, "file"); ok {
			fid, _ := tdlib.get_int(file_obj, "id")
			if local_obj, ok := tdlib.get_object(file_obj, "local"); ok {
				path, _ := tdlib.get_string(local_obj, "path")
				if path != "" && app.active_idx >= 0 {
					ci := &app.chats[app.active_idx]
					for i in 0 ..< len(ci.messages) {
						if ci.messages[i].file_id == i32(fid) {
							delete(ci.messages[i].file_local_path)
							ci.messages[i].file_local_path = strings.clone(path)
							break
						}
					}
				}
			}
		}

	case .User:
		user_obj, ok := tdlib.get_object(obj, "user")
		if !ok do return
		uid, _ := tdlib.get_int(user_obj, "id")
		if uid == 0 do return
		fn, _ := tdlib.get_string(user_obj, "first_name")
		ln, _ := tdlib.get_string(user_obj, "last_name")
		dn := fn
		if ln != "" {
			if dn != "" {dn = fmt.tprintf("%s %s", fn, ln)} else {dn = ln}
		}
		if dn == "" {dn = fmt.tprintf("User%d", uid)}

		online := false
		last_seen: i64 = 0
		if status_obj, ok := tdlib.get_object(user_obj, "status"); ok {
			st, _ := tdlib.get_type(status_obj)
			switch st {
			case "userStatusOnline":
				online = true
			case "userStatusOffline":
				last_seen, _ = tdlib.get_int(status_obj, "was_online")
			case "userStatusRecently":
				last_seen = -1
			}
		}

		app.users[uid] = UserInfo {
			id           = uid,
			display_name = strings.clone(dn),
			online       = online,
			last_seen    = last_seen,
		}
		log.infof("Cached user %d: %s", uid, dn)

	case .UserStatus:
		uid, _ := tdlib.get_int(obj, "user_id")
		if uid == 0 {break}
		if uid in app.users {
			status_obj, ok := tdlib.get_object(obj, "status")
			if !ok {break}
			user := app.users[uid]
			st, _ := tdlib.get_type(status_obj)
			switch st {
			case "userStatusOnline":
				user.online = true
			case "userStatusOffline":
				user.online = false
				user.last_seen, _ = tdlib.get_int(status_obj, "was_online")
			case "userStatusRecently":
				user.online = false
				user.last_seen = -1
			}
			app.users[uid] = user
			log.infof("User %d status updated: online=%v", uid, user.online)
		}
	}

	if type_str, type_ok := tdlib.get_type(obj); type_ok && type_str == "chat" {
		id, _ := tdlib.get_int(obj, "id")
		for i in 0 ..< len(app.chats) {
			if app.chats[i].id == id {
				app.chats[i].last_read_inbox_msg_id, _ = tdlib.get_int(obj, "last_read_inbox_message_id")
				app.chats[i].last_read_outbox_msg_id, _ = tdlib.get_int(obj, "last_read_outbox_message_id")
				app.chats[i].unread_count, _ = tdlib.get_int(obj, "unread_count")
				log.infof("Chat %d read status: in=%d out=%d unread=%d", id, app.chats[i].last_read_inbox_msg_id, app.chats[i].last_read_outbox_msg_id, app.chats[i].unread_count)
				break
			}
		}
	}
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
		id      = id,
		title   = strings.clone(title),
		order   = 0,
		user_id = user_id,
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

extract_file_from_obj :: proc(obj: json.Object, sub_key: string) -> (file_id: i32, path: string) {
	target: json.Object
	if len(sub_key) > 0 {
		sub, ok := tdlib.get_object(obj, sub_key)
		if !ok {return}
		target = sub
	} else {
		target = obj
	}
	if fid, _ := tdlib.get_int(target, "id"); fid != 0 {
		file_id = i32(fid)
	}
	if loc, ok := tdlib.get_object(target, "local"); ok {
		path, _ = tdlib.get_string(loc, "path")
	}
	return
}

extract_caption :: proc(content_obj: json.Object) -> string {
	if cap_obj, ok := tdlib.get_object(content_obj, "caption"); ok {
		if t, ok := tdlib.get_string(cap_obj, "text"); ok && t != "" {
			return t
		}
	}
	return ""
}

ParsedContent :: struct {
	content_str:    string,
	media_type:     MediaType,
	file_id:        i32,
	file_local_path: string,
	caption:        string,
}

parse_message_content :: proc(content_obj: json.Object) -> ParsedContent {
	result: ParsedContent
	ct, _ := tdlib.get_type(content_obj)
	switch ct {
	case "messageText":
		if text_obj, ok := tdlib.get_object(content_obj, "text"); ok {
			if text, ok := tdlib.get_string(text_obj, "text"); ok {
				result.content_str = text
			}
		}
	case "messageSticker":
		result.media_type = .Sticker
		if sticker_obj, ok := tdlib.get_object(content_obj, "sticker"); ok {
			if emoji, ok := tdlib.get_string(sticker_obj, "emoji"); ok {
				result.content_str = emoji
			} else {
				result.content_str = "🖼️"
			}
			result.file_id, result.file_local_path = extract_file_from_obj(sticker_obj, "sticker")
		}
	case "messagePhoto":
		result.media_type = .Photo
		if photo_obj, ok := tdlib.get_object(content_obj, "photo"); ok {
			if sizes_arr, ok := tdlib.get_array(photo_obj, "sizes"); ok {
				for i := len(sizes_arr) - 1; i >= 0; i -= 1 {
					if sz, ok := sizes_arr[i].(json.Object); ok {
						if sz_file, ok := tdlib.get_object(sz, "photo"); ok {
							result.file_id, result.file_local_path = extract_file_from_obj(sz_file, "")
							if result.file_id != 0 {break}
						}
					}
				}
			}
		}
		result.caption = extract_caption(content_obj)
		result.content_str = "[Photo]"
		if result.caption != "" {result.content_str = fmt.tprintf("[Photo] %s", result.caption)}
	case "messageVideo":
		result.media_type = .Video
		if video_obj, ok := tdlib.get_object(content_obj, "video"); ok {
			if dur, _ := tdlib.get_int(video_obj, "duration"); dur > 0 {
				mins := dur / 60
				secs := dur % 60
				result.content_str = fmt.tprintf("[Video %d:%02d]", mins, secs)
			} else {
				result.content_str = "[Video]"
			}
			result.file_id, result.file_local_path = extract_file_from_obj(video_obj, "video")
		}
		result.caption = extract_caption(content_obj)
		if result.caption != "" {result.content_str = fmt.tprintf("%s %s", result.content_str, result.caption)}
	case "messageVideoNote":
		result.media_type = .VideoNote
		if vn_obj, ok := tdlib.get_object(content_obj, "video_note"); ok {
			if dur, _ := tdlib.get_int(vn_obj, "duration"); dur > 0 {
				mins := dur / 60
				secs := dur % 60
				result.content_str = fmt.tprintf("[Video Note %d:%02d]", mins, secs)
			} else {
				result.content_str = "[Video Note]"
			}
			result.file_id, result.file_local_path = extract_file_from_obj(vn_obj, "video")
		}
	case "messageAudio":
		result.media_type = .Audio
		if audio_obj, ok := tdlib.get_object(content_obj, "audio"); ok {
			title, _ := tdlib.get_string(audio_obj, "title")
			performer, _ := tdlib.get_string(audio_obj, "performer")
			if title != "" && performer != "" {
				result.content_str = fmt.tprintf("[Audio: %s — %s]", performer, title)
			} else if title != "" {
				result.content_str = fmt.tprintf("[Audio: %s]", title)
			} else {
				result.content_str = "[Audio]"
			}
			result.file_id, result.file_local_path = extract_file_from_obj(audio_obj, "audio")
		}
		result.caption = extract_caption(content_obj)
		if result.caption != "" {result.content_str = fmt.tprintf("%s %s", result.content_str, result.caption)}
	case "messageVoiceNote":
		result.media_type = .VoiceNote
		if vn_obj, ok := tdlib.get_object(content_obj, "voice_note"); ok {
			if dur, _ := tdlib.get_int(vn_obj, "duration"); dur > 0 {
				mins := dur / 60
				secs := dur % 60
				result.content_str = fmt.tprintf("[Voice %d:%02d]", mins, secs)
			} else {
				result.content_str = "[Voice]"
			}
			result.file_id, result.file_local_path = extract_file_from_obj(vn_obj, "voice")
		}
		result.caption = extract_caption(content_obj)
		if result.caption != "" {result.content_str = fmt.tprintf("%s %s", result.content_str, result.caption)}
	case "messageDocument":
		result.media_type = .Document
		if doc_obj, ok := tdlib.get_object(content_obj, "document"); ok {
			if fn, ok := tdlib.get_string(doc_obj, "file_name"); ok && fn != "" {
				result.content_str = fmt.tprintf("[Document: %s]", fn)
			} else {
				result.content_str = "[Document]"
			}
			result.file_id, result.file_local_path = extract_file_from_obj(doc_obj, "document")
		}
		result.caption = extract_caption(content_obj)
		if result.caption != "" {result.content_str = fmt.tprintf("%s %s", result.content_str, result.caption)}
	case "messageAnimation":
		result.media_type = .Animation
		if anim_obj, ok := tdlib.get_object(content_obj, "animation"); ok {
			result.content_str = "[GIF]"
			result.file_id, result.file_local_path = extract_file_from_obj(anim_obj, "animation")
		}
		result.caption = extract_caption(content_obj)
		if result.caption != "" {result.content_str = fmt.tprintf("[GIF] %s", result.caption)}
	case "messageLocation":
		result.media_type = .Location
		if loc_obj, ok := tdlib.get_object(content_obj, "location"); ok {
			lat, _ := tdlib.get_double(loc_obj, "latitude")
			lng, _ := tdlib.get_double(loc_obj, "longitude")
			result.content_str = fmt.tprintf("[📍 %.4f, %.4f]", lat, lng)
		}
	case "messageContact":
		result.media_type = .Contact
		if contact_obj, ok := tdlib.get_object(content_obj, "contact"); ok {
			first, _ := tdlib.get_string(contact_obj, "first_name")
			last, _ := tdlib.get_string(contact_obj, "last_name")
			name := first
			if last != "" {name = fmt.tprintf("%s %s", first, last)}
			result.content_str = fmt.tprintf("[Contact: %s]", name)
		}
	case "messagePoll":
		result.media_type = .Poll
		if poll_obj, ok := tdlib.get_object(content_obj, "poll"); ok {
			if q_obj, ok := tdlib.get_object(poll_obj, "question"); ok {
				if q, ok := tdlib.get_string(q_obj, "text"); ok && q != "" {
					result.content_str = fmt.tprintf("[Poll: %s]", q)
				} else {
					result.content_str = "[Poll]"
				}
			} else {
				result.content_str = "[Poll]"
			}
		}
	case "messageDice":
		result.media_type = .Dice
		if emoji, ok := tdlib.get_string(content_obj, "emoji"); ok {
			if val, _ := tdlib.get_int(content_obj, "value"); val > 0 {
				result.content_str = fmt.tprintf("%s %d", emoji, val)
			} else {
				result.content_str = emoji
			}
		}
	case "messageGame":
		result.media_type = .Game
		if game_obj, ok := tdlib.get_object(content_obj, "game"); ok {
			if title, ok := tdlib.get_string(game_obj, "title"); ok && title != "" {
				result.content_str = fmt.tprintf("[Game: %s]", title)
			} else {
				result.content_str = "[Game]"
			}
		}
	case:
		result.content_str = fmt.aprintf("[%s]", ct)
	}
	return result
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
		token       = token,
		chat_id     = chat_id,
		mode        = mode,
		target_id   = target_id,
		generation  = ci.history_generation,
		only_local  = only_local,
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
		&app.td,
		tdlib.get_chat_history(chat_id, limit, from_message_id, offset, token, only_local),
	)
}

history_request_pending :: proc(
	app: ^App,
	chat_id: i64,
	mode: HistoryMode,
) -> bool {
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
			tdlib.send(&app.td, tdlib.download_file(parsed.file_id))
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
					tdlib.send(&app.td, tdlib.get_user(fwd_uid))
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
		tdlib.send(&app.td, tdlib.get_user(info.sender_id))
	}
	return info, true
}

add_message_from_json :: proc(app: ^App, msg_obj: json.Object) -> (msg: MessageInfo, msg_idx: int, ok: bool) {
	chat_id, _ := tdlib.get_int(msg_obj, "chat_id")
	ci := find_chat_by_id(app.chats, chat_id)
	if ci == nil do return

	id, id_ok := tdlib.get_int(msg_obj, "id")
	if !id_ok do return

	// Dedup: skip if already in viewport
	if has_msg(ci.messages[:], id) { return }

	// Only add to active chat's viewport if we're at the bottom
	if ci.id != app.active_chat || !ci.bot_loaded { return }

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
		request.token, chat_id, request.mode, len(msgs_arr), len(ci.messages),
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
	log.infof("History viewport token=%s chat=%d total=%d new_candidates=%d", request.token, chat_id, len(ci.messages), len(new_msgs))

	switch request.mode {
	case .Initial:
		viewport_replace(ci, new_msgs[:])
		if len(new_msgs) == 0 && request.only_local {
			// Local cache empty — retry from network
			log.infof("History local-only empty, retrying from network chat=%d", chat_id)
			send_history_request(app, ci.id, 50, 0, 0, .Initial, only_local = false)
		} else if len(new_msgs) < 50 && request.only_local {
			// Partial local result — fetch more from network
			log.infof("History local-only partial (%d < 50), fetching more chat=%d", len(new_msgs), chat_id)
			send_history_request(app, ci.id, 50 - i32(len(new_msgs)), 0, 0, .Initial, only_local = false)
		} else if len(new_msgs) < 50 {
			// Network returned fewer than limit — we have everything
			ci.bot_loaded = true
		} else {
			// Full page — chain an older load
			ci.bot_loaded = true
			oldest := slice.last(ci.messages[:])
			send_history_request(app, ci.id, 50, oldest.id, 0, .Older)
		}
	case .Older:
		viewport_append(ci, new_msgs[:])
		if len(new_msgs) == 0 && !request.only_local && !history_request_pending(app, ci.id, .Older) {
			ci.top_loaded = true
		}
	case .Newer:
		viewport_prepend(ci, new_msgs[:])
		if len(new_msgs) == 0 && !request.only_local && !history_request_pending(app, ci.id, .Newer) {
			ci.bot_loaded = true
		}
	case .AroundReply, .ReplyPrefetch:
		viewport_replace(ci, new_msgs[:])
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
			if ref := find_msg_by_id(ci.messages, msg_id); ref != nil && ref.reply_to_content == "" {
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
		app.pending_single_replies[token] = {chat_id = ci.id, referring_msg_id = msg_id}
		tdlib.send(&app.td, tdlib.get_message(ci.id, rid, token))
	}
	delete(reply_ids)
	ci.loaded = true
}

NCSTICKER_ROWS :: 5

launch_editor :: proc(app: ^App) {
	if app.editor_waiting {return}
	pid := os.get_pid()
	app.editor_path = fmt.aprintf("/tmp/stogram_edit_%d.txt", pid)
	text := input_box_text(&app.input_box)
	if len(text) > 0 {
		f, err := os.open(app.editor_path, {.Write, .Create}, os.Permissions_Default_File)
		if err == nil {
			_, _ = os.write(f, transmute([]byte)text)
			_ = os.close(f)
		}
	}
	term := os.get_env("TERM", context.temp_allocator)
	if term == "" {term = "xterm"}
	editor_cmd := os.get_env("EDITOR", context.temp_allocator)
	if editor_cmd == "" {editor_cmd = "vi"}
	p, err := os.process_start(
		os.Process_Desc{command = {term, "-e", editor_cmd, app.editor_path}},
	)
	if err != nil {
		push_notification(app, fmt.tprintf("Failed to launch editor: %s", os.error_string(err)))
		_ = os.remove(app.editor_path)
		app.editor_path = ""
		return
	}
	app.editor_initial_text = strings.clone(text)
	app.editor_name = strings.clone(editor_cmd)
	app.editor_chat_id = app.active_chat
	chat_name := "Unknown"
	for c in app.chats {
		if c.id == app.active_chat {chat_name = c.title; break}
	}
	app.editor_proc = p
	app.editor_waiting = true
	input_box_clear(&app.input_box)
	app.input_box.is_typing = false
	update_sb(&app.status_buf, "Editing message for %s in %s (%s)...", chat_name, editor_cmd, term)
}

launch_media :: proc(app: ^App, msg: ^MessageInfo) {
	if msg.file_local_path == "" {
		push_notification(app, "File not downloaded yet")
		return
	}
	if !os.exists(msg.file_local_path) {
		push_notification(app, "File not found on disk")
		return
	}
	args: [dynamic]string
	defer delete(args)
	#partial switch msg.media_type {
	case .Photo, .Sticker:
		append(&args, "nsxiv")
	case .Video, .VideoNote, .Audio, .VoiceNote, .Animation:
		append(&args, "mpv", "--loop-file")
	case .Document:
		append(&args, "xdg-open")
	case:
		push_notification(app, "Cannot open this media type")
		return
	}
	append(&args, msg.file_local_path)
	_, err := os.process_start(os.Process_Desc{command = args[:]})
	if err != nil {
		push_notification(app, fmt.tprintf("Failed to open media: %s", os.error_string(err)))
	}
}

update_auth :: proc(app: ^App, ni: nc.NcInput) -> bool {
	if app.focus != .Auth {return false}
	#partial switch app.auth_step {
	case .EnterPhone, .EnterCode, .EnterPassword:
		if input_box_process_key(&app.input_box, ni, app.fl.body.w) == .Submitted {
			submit_input(app)
		}
		return true
	}
	return false
}

update_chat_list :: proc(app: ^App, key: rune) -> bool {
	if app.focus != .Chats {return false}
	switch key {
	case 'j', nc.NCKEY_DOWN:
		count := len(app.chats)
		if count > 0 && app.chat_sel < count - 1 {
			app.chat_sel += 1
			preview_chat(app, app.chat_sel)
		}
		return true
	case 'k', nc.NCKEY_UP:
		if app.chat_sel > 0 {
			app.chat_sel -= 1
			preview_chat(app, app.chat_sel)
		}
		return true
	case 'l', nc.NCKEY_RIGHT, 10, 13, nc.NCKEY_ENTER:
		if len(app.chats) > 0 {
			sel := &app.chats[app.chat_sel]
			if app.active_idx != app.chat_sel {
				preview_chat(app, app.chat_sel)
			}
			tdlib.send(&app.td, tdlib.open_chat(sel.id))
			update_sb(&app.status_buf, "Chat: %s", sel.title)
			app.focus = .Messages
		}
		return true
	}
	return false
}

update_messages :: proc(app: ^App, key: rune) -> bool {
	if app.focus != .Messages || app.active_idx < 0 {return false}
	ci := &app.chats[app.active_idx]
	switch key {
	case 'h', nc.NCKEY_LEFT:
		app.focus = .Chats
		return true
	case 'r':
		if app.editor_waiting {return true}
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
			msg := &ci.messages[cursor_idx]
			app.input_box.reply_target.msg_id = msg.id
			app.input_box.reply_target.sender = get_sender_name(app, msg)
			app.input_box.reply_target.snippet = msg.content
			if nl := strings.index_byte(app.input_box.reply_target.snippet, '\n'); nl >= 0 {
				app.input_box.reply_target.snippet = app.input_box.reply_target.snippet[:nl]
			}
		}
		app.input_box.is_typing = true
		input_box_clear(&app.input_box)
		return true
	case 'i':
		if app.editor_waiting {return true}
		app.input_box.is_typing = true
		input_box_clear(&app.input_box)
		return true
	case 'e':
		if app.editor_waiting {return true}
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
			msg := &ci.messages[cursor_idx]
			app.input_box.editing_msg_id = msg.id
			input_box_clear(&app.input_box)
			input_box_add_text(&app.input_box, msg.content)
			app.input_box.is_typing = true
		}
		return true
	case 'E':
		launch_editor(app)
		return true
	case 'I':
		app.show_chat_info = !app.show_chat_info
		return true
	case 'y':
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
			text := ci.messages[cursor_idx].content
			if len(text) > 0 {
				r, w, err := os.pipe()
				if err == nil {
					_, _ = os.write(w, transmute([]byte)text)
					os.close(w)
					_, _ = os.process_start(os.Process_Desc{command = {"wl-copy"}, stdin = r})
					os.close(r)
				}
			}
		}
		return true
	case 'j', nc.NCKEY_DOWN:
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx > 0 {
			ci.msg_cursor_id = ci.messages[cursor_idx - 1].id
			mark_cursor_seen(app, ci)
		}
		return true
	case 'k', nc.NCKEY_UP:
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < len(ci.messages) - 1 {
			ci.msg_cursor_id = ci.messages[cursor_idx + 1].id
			mark_cursor_seen(app, ci)
			// Scroll toward older — load more if near bottom of viewport
			if cursor_idx + 1 == len(ci.messages) - 1 && !ci.top_loaded && !history_request_pending(app, ci.id, .Older) {
				send_history_request(app, ci.id, 50, ci.messages[len(ci.messages)-1].id, 0, .Older)
			}
		}
		return true
	case 'g':
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
			msg := &ci.messages[cursor_idx]
			if msg.reply_to_msg_id != 0 {
				// Jump to replied-to message
				found := false
				for m in ci.messages {
					if m.id == msg.reply_to_msg_id {
						ci.msg_cursor_id = msg.reply_to_msg_id
						found = true
						break
					}
				}
				if !found && !history_request_pending(app, ci.id, .AroundReply) {
					send_history_request(app, ci.id, 21, msg.reply_to_msg_id, -10, .AroundReply, target_id = msg.reply_to_msg_id)
				}
			}
		}
		return true
	case 'G':
		if len(ci.messages) > 0 {
			ci.msg_cursor_id = ci.messages[0].id
		}
		if !ci.bot_loaded && !history_request_pending(app, ci.id, .Initial) {
			send_history_request(app, ci.id, 50, 0, 0, .Initial)
			push_notification(app, "Loading newest messages...")
		}
		return true
	case nc.NCKEY_ENTER, 10, 13:
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
			msg := &ci.messages[cursor_idx]
			if msg.media_type != .Text && msg.media_type != .Other {
				if msg.file_id != 0 && (msg.file_local_path == "" || !os.exists(msg.file_local_path)) {
					app.modal_active = true
					app.modal_type = .Download
					app.modal_chat_id = app.active_chat
					app.modal_msg_id = msg.id
				} else {
					launch_media(app, msg)
				}
			}
		}
		return true
	}
	return false
}

mark_cursor_seen :: proc(app: ^App, ci: ^ChatInfo) {
	if ci.msg_cursor_id == 0 {return}
	msg_idx := -1
	for i in 0 ..< len(ci.messages) {
		if ci.messages[i].id == ci.msg_cursor_id {
			msg_idx = i
			break
		}
	}
	if msg_idx < 0 {return}
	msg := ci.messages[msg_idx]
	if msg.outgoing {return}
	if ci.last_read_inbox_msg_id > 0 && msg.id <= ci.last_read_inbox_msg_id {return}
	tdlib.send(&app.td, tdlib.view_messages(app.active_chat, {msg.id}))
}

handle_key :: proc(app: ^App, ni: nc.NcInput) {
	if ni.evtype == nc.EventType.Release {return}
	key := ni.id
	ch := rune(ni.eff_text[0])
	if ch == 0 {ch = key}

	if key == 'q' && !app.input_box.is_typing {
		if app.editor_waiting {
			_ = os.process_kill(app.editor_proc)
			app.editor_waiting = false
			cleanup_editor(app)
		}
		tdlib.send(&app.td, tdlib.close())
		app.auth_step = .Closing
		return
	}
	if key == '\t' || key == 9 {
		if app.focus == .Chats && app.active_idx >= 0 {app.focus = .Messages; return}
		if app.focus == .Messages {app.focus = .Chats; return}
		return
	}

	if key == 4 || (key == 68 && ni.modifiers - {.NUMLOCK} == {.CTRL}) {
		if app.focus == .Messages && app.active_idx >= 0 && !app.input_box.is_typing && !app.editor_waiting {
			ci := &app.chats[app.active_idx]
			cursor_idx := get_cursor_idx(ci)
			if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
				app.modal_active = true
				app.modal_type = .Delete
				app.modal_chat_id = app.active_chat
				app.modal_msg_id = ci.messages[cursor_idx].id
				app.modal_revoke = true
			}
		}
		return
	}

	if app.modal_active {
		if key == 27 || key == 'n' {app.modal_active = false; return}
		if app.modal_type == .Delete && key == 't' {app.modal_revoke = !app.modal_revoke; return}
		if key == 'y' || key == 10 || key == 13 || key == nc.NCKEY_ENTER {
			#partial switch app.modal_type {
			case .Delete:
				tdlib.send(
					&app.td,
					tdlib.delete_messages(app.modal_chat_id, {app.modal_msg_id}, app.modal_revoke),
				)
				app.modal_active = false
				if app.active_chat == app.modal_chat_id && app.active_idx >= 0 {
					ci := &app.chats[app.active_idx]
					for i in 0 ..< len(ci.messages) {
						if ci.messages[i].id == app.modal_msg_id {
							destroy_message(&ci.messages[i])
							ordered_remove(&ci.messages, i)
							if ci.msg_cursor_id == app.modal_msg_id {
								ci.msg_cursor_id = 0
							}
							break
						}
					}
				}
				push_notification(app, "Message deleted")
			case .Download:
				if app.active_idx >= 0 {
					ci := &app.chats[app.active_idx]
					for i in 0 ..< len(ci.messages) {
						if ci.messages[i].id == app.modal_msg_id {
							msg := &ci.messages[i]
							if msg.file_id != 0 {
								tdlib.send(&app.td, tdlib.download_file(msg.file_id))
								push_notification(app, "Downloading...")
							}
							break
						}
					}
				}
				app.modal_active = false
			case:
				app.modal_active = false
			}
			return
		}
		return
	}

	if update_auth(app, ni) {return}
	if app.focus == .Messages && app.active_idx >= 0 && app.input_box.is_typing {
		avail_w := app.fl.messages.w
		#partial switch input_box_process_key(&app.input_box, ni, avail_w) {
		case .Submitted:
			text := input_box_text(&app.input_box)
			if len(text) > 0 {
				if app.input_box.editing_msg_id != 0 {
					tdlib.send(
						&app.td,
						tdlib.edit_message_text(app.active_chat, app.input_box.editing_msg_id, text),
					)
				} else if app.input_box.reply_target.msg_id != 0 {
					tdlib.send(
						&app.td,
						tdlib.send_message_with_reply(
							app.active_chat,
							text,
							app.input_box.reply_target.msg_id,
						),
					)
				} else {
					tdlib.send(&app.td, tdlib.send_message(app.active_chat, text))
				}
			}
			input_box_clear(&app.input_box)
			app.input_box.is_typing = false
			app.input_box.editing_msg_id = 0
			app.input_box.reply_target.msg_id = 0
		case .Cancelled:
			app.input_box.is_typing = false
			app.input_box.editing_msg_id = 0
			app.input_box.reply_target.msg_id = 0
		}
		return
	}
	if update_chat_list(app, key) {return}
	if key == 'r' && ni.modifiers - {.NUMLOCK} == {.CTRL} && app.focus == .Messages && app.active_idx >= 0 {
		push_notification(app, "Refreshing chat info...")
		tdlib.send(&app.td, tdlib.get_chat(app.active_chat))
		return
	}
	if key == 'S' && ni.modifiers - {.NUMLOCK} == {.SHIFT} && app.active_idx >= 0 {
		if capture_snapshot(app) {
			chat_name := app.chats[app.active_idx].title
			push_notification(app, fmt.tprintf("Snapshot saved for %s", chat_name))
		} else {
			push_notification(app, "Failed to save snapshot")
		}
		return
	}
	if update_messages(app, key) {return}
}

preview_chat :: proc(app: ^App, idx: int) {
	if idx == app.active_idx do return
	app.active_idx = idx
	app.active_chat = app.chats[idx].id

	ci := &app.chats[idx]
	update_sb(&app.status_buf, "Chat: %s", ci.title)
	if ci.loaded do return

	tdlib.send(&app.td, tdlib.get_chat(ci.id))
	send_history_request(app, ci.id, 50, 0, 0, .Initial, only_local = true)
}

draw_auth :: proc(app: ^App, rows: int, cols: int) {
	if app.auth_step == .Ready {return}
	if info := strings.to_string(app.info_buf); info != "" {
		set_fg(app.pl, GRAY_LIGHT)
		nc.putstr_yx(app.pl, rows - 2, 0, info)
		reset_fg(app.pl)
	}
	if prompt := strings.to_string(app.prompt_buf); prompt != "" {
		nc.putstr_yx(app.pl, rows / 2 - 1, 2, prompt)
		input_line := fmt.tprintf("> %s", input_box_text(&app.input_box))
		nc.putstr_yx(app.pl, rows / 2, 2, input_line)
	}
}

draw_modal :: proc(app: ^App, rows: int, cols: int) {
	if !app.modal_active {return}
	W :: 36
	H: int
	if app.modal_type == .Download {
		H = 6
	} else {
		H = 7
	}
	x := cols / 2 - W / 2
	y := rows / 2 - H / 2

	set_bg(app.pl, GRAY_DARKER)
	for dy in 0 ..< H {
		nc.putstr_yx(app.pl, y + dy, x, fmt.tprintf("%*s", W, " "))
	}

	set_fg(app.pl, CYAN)
	horiz, _ := strings.repeat("─", W - 2, context.temp_allocator)
	nc.putstr_yx(app.pl, y, x, fmt.tprintf("┌%s┐", horiz))
	nc.putstr_yx(app.pl, y + H - 1, x, fmt.tprintf("└%s┘", horiz))
	for dy in 1 ..< H - 1 {
		nc.putstr_yx(app.pl, y + dy, x, "│")
		nc.putstr_yx(app.pl, y + dy, x + W - 1, "│")
	}
	reset_fg(app.pl)

	#partial switch app.modal_type {
	case .Delete:
		set_fg(app.pl, CYAN)
		nc.putstr_yx(app.pl, y + 1, x + 2, "Delete this message?")
		reset_fg(app.pl)

		check := " "
		if app.modal_revoke {check = "✓"}
		set_fg(app.pl, GRAY_LIGHT)
		nc.putstr_yx(app.pl, y + 3, x + 2, fmt.tprintf("[%s] Delete for everyone", check))
		reset_fg(app.pl)

		set_fg(app.pl, GRAY_DIM)
		nc.putstr_yx(app.pl, y + 5, x + 2, "y=yes  n=no  t=toggle")
		reset_fg(app.pl)
	case .Download:
		set_fg(app.pl, CYAN)
		nc.putstr_yx(app.pl, y + 1, x + 2, "Download this file?")
		reset_fg(app.pl)

		set_fg(app.pl, GRAY_LIGHT)
		nc.putstr_yx(app.pl, y + 3, x + 2, "[y] Download   [n] Cancel")
		reset_fg(app.pl)

		set_fg(app.pl, GRAY_DIM)
		nc.putstr_yx(app.pl, y + 4, x + 2, "y=yes  n=no")
		reset_fg(app.pl)
	case:
		{}
	}
	reset_bg(app.pl)
}

draw :: proc(app: ^App) {
	nc.erase(app.pl)
	rows, cols := nc.dim_yx(app.pl)

	nc.set_style(app.pl, {.Bold})
	set_fg(app.pl, CYAN)
	nc.putstr_yx(app.pl, 0, 0, "StoGram")
	nc.clear_style(app.pl)
	reset_fg(app.pl)

	set_fg(app.pl, GRAY)
	nc.putstr_yx(app.pl, 0, cols - 20, strings.to_string(app.status_buf))
	reset_fg(app.pl)

	if app.focus == .Auth {
		draw_auth(app, rows, cols)
		return
	}

	if len(app.chats) > 0 && app.active_idx < 0 {preview_chat(app, app.chat_sel)}
	show_splash := len(app.chats) == 0 || app.active_idx < 0 || !app.chats[app.active_idx].loaded
	// Splash screen while chats are loading
	if !app.splash_shown && show_splash {
		set_fg(app.pl, CYAN)
		nc.putstr_yx(app.pl, rows / 2 - 1, cols / 2 - 15, "Loading chats and messages...")
		reset_fg(app.pl)
		draw_notifications(app, cols)
		return
	}
	app.splash_shown = true

	lo: LayoutBuilder
	layout_begin(&lo, .Horizontal, Rect{0, 1, cols, rows - 1})
	layout_pane(&lo, "chats", 25)
	layout_pane(&lo, "messages", -1)
	if app.show_chat_info {
		layout_pane(&lo, "chat_info", 30)
	}
	layout_solve(&lo)

	app.fl.body = Rect{0, 1, cols, rows - 1}
	app.fl.chats = layout_get(&lo, "chats")
	app.fl.messages = layout_get(&lo, "messages")
	if app.show_chat_info {
		app.fl.chat_info = layout_get(&lo, "chat_info")
	}
	layout_destroy(&lo)

	draw_chat_list(app, app.fl.chats)
	if app.active_idx >= 0 {
		draw_messages(app, app.fl.messages)
	} else {
		set_fg(app.pl, GRAY_DIM)
		nc.putstr_yx(app.pl, app.fl.messages.y + app.fl.messages.h / 2, app.fl.messages.x + 4, "Select a chat")
		reset_fg(app.pl)
	}
	if app.show_chat_info {
		draw_chat_info(app, app.fl.chat_info)
	}

	draw_notifications(app, cols)
	draw_modal(app, rows, cols)

}

draw_chat_list :: proc(app: ^App, r: Rect) {
	chats := app.chats
	count := len(chats)

	if count > 0 && app.active_idx < 0 {preview_chat(app, app.chat_sel)}

	// separator along right edge
	if app.focus == .Messages {
		set_fg(app.pl, CYAN)
	} else {
		set_fg(app.pl, GRAY_DARK)
	}
	for y in r.y ..< r.y + r.h {
		nc.putstr_yx(app.pl, y, r.x + r.w - 1, "│")
	}
	base_fg(app.pl, app.focus == .Chats)

	if count == 0 {
		nc.putstr_yx(app.pl, r.y + 1, r.x + 2, "No chats")
		return
	}
	if app.chat_sel >= count {app.chat_sel = count - 1}

	sv: ScrollView
	sv.offset = app.chat_scroll
	sv.avail_height = r.h
	scroll_ensure_visible(&sv, app.chat_sel, 1, 0)
	scroll_begin(&sv, r.h)

	now := time.to_unix_seconds(time.now())
	max_w := r.w - 4
	for i in 0 ..< count {
		if y := scroll_item(&sv, 1); y >= 0 {
			ty := r.y + y
			ti := chats[i].title

			// Online dot for private chats
			if chats[i].user_id > 0 {
				if user, ok := app.users[chats[i].user_id]; ok {
					if user.online {
						set_fg(app.pl, ONLINE_GREEN)
						nc.putstr_yx(app.pl, ty, r.x, "●")
						reset_fg(app.pl)
					} else if user.last_seen == -1 || (user.last_seen > 0 && now - user.last_seen <= 900) {
						set_fg(app.pl, ONLINE_YELLOW)
						nc.putstr_yx(app.pl, ty, r.x, "●")
						reset_fg(app.pl)
					} else {
						nc.putstr_yx(app.pl, ty, r.x, " ")
					}
				} else {
					nc.putstr_yx(app.pl, ty, r.x, " ")
				}
			} else {
				nc.putstr_yx(app.pl, ty, r.x, " ")
			}

			rune_count := 0
			for _ in ti {rune_count += 1}
			if rune_count > max_w {
				n := 0
				for _, offset in ti {
					if n >= max_w - 1 {
						ti = fmt.tprintf("%s…", ti[:offset])
						break
					}
					n += 1
				}
			}

			title_x := r.x + 2
			if i == app.chat_sel {
				set_bg(app.pl, SELECT_BG)
				nc.putstr_yx(app.pl, ty, title_x, fmt.tprintf("%*s", max_w, " "))
				nc.putstr_yx(app.pl, ty, title_x, ti)
				reset_bg(app.pl)
			} else {
				base_fg(app.pl, app.focus == .Chats)
				nc.putstr_yx(app.pl, ty, title_x, ti)
			}
		}
	}
	scroll_end(&sv)
	app.chat_scroll = sv.offset

}


build_display_rows :: proc(
	app: ^App,
	ci: ^ChatInfo,
	content_w: int,
) -> (
	disp_rows: #soa[dynamic]DisplayRow,
) {
	msgs := ci.messages
	count := len(msgs)
	if count == 0 {return}
	cursor_idx := get_cursor_idx(ci)
	MAX_WIN_MSGS :: 300
	half := MAX_WIN_MSGS / 2
	from := min(cursor_idx + half, count - 1)
	to := max(cursor_idx - half, 0)

	for midx := from; midx >= to; midx -= 1 {
		msg := &msgs[midx]

		is_first := midx + 1 >= count || !same_group(msg, &msgs[midx + 1])
		is_last := midx <= 0 || !same_group(msg, &msgs[midx - 1])

		// Forwarded header — always breaks group
		if msg.forwarded {
			is_first = true
		}

		if is_first {
			// Status badge for header
			header_text: string
			if msg.forwarded {
				header_text = fmt.tprintf("↻  %s", msg.forward_from_name)
			} else {
				who := get_sender_name(app, msg)
				header_text = fmt.tprintf("○  %s %s", format_time(msg.date), who)
			}


			append(
				&disp_rows,
				DisplayRow {
					text      = header_text,
					curs      = midx == cursor_idx,
					head      = true,
					mine      = msg.outgoing,
					forwarded = msg.forwarded,
					msg_idx   = int(midx),
				},
			)
		}

		if msg.reply_to_msg_id != 0 {
			reply_who := "Unknown"
			reply_snippet := ""
			// Try embedded reply info first (single-message fetch), then
			// fall back to searching the loaded messages array.
			if msg.reply_to_content != "" {
				reply_who = msg.reply_to_sender
				reply_snippet = msg.reply_to_content
			} else if rmsg := find_msg_by_id(msgs, msg.reply_to_msg_id); rmsg != nil {
				reply_who = get_sender_name(app, rmsg)
				reply_snippet = rmsg.content
			}
			if nl := strings.index_byte(reply_snippet, '\n'); nl >= 0 {
				reply_snippet = reply_snippet[:nl]
			}
			if reply_snippet == "" {reply_snippet = "Unknown message"}
			append(
				&disp_rows,
				DisplayRow {
					text = fmt.tprintf("│  ↳%s: %s", reply_who, reply_snippet),
					curs = midx == cursor_idx,
					mine = msg.outgoing,
					reply = true,
					msg_idx = int(midx),
				},
			)
		}

		if msg.media_type == .Sticker {
			emoji := msg.content
			if emoji == "" {emoji = "🖼️"}
			for ri in 1 ..= NCSTICKER_ROWS {
				prefix: string
				if ri == 1 {
					if is_last {prefix = "╰─ "} else {prefix = "├─ "}
				} else {
					if is_last {prefix = "   "} else {prefix = "│  "}
				}
				append(
					&disp_rows,
					DisplayRow {
						text = fmt.tprintf("%s [%s]", prefix, emoji if ri != 1 else "sticker"),
						curs = midx == cursor_idx,
						mine = msg.outgoing,
						sticker = ri,
						msg_idx = int(midx),
					},
				)
			}
		} else {
			txt := msg.content
			if txt == "" {txt = "[non-text message]"}
			if msg.media_type != .Text && msg.media_type != .Other {
				if msg.file_id != 0 && (msg.file_local_path == "" || !os.exists(msg.file_local_path)) {
					txt = fmt.tprintf("⬇ %s", txt)
				}
			}

			wrapped := wrap_text(txt, content_w - 2)

			for wi := 0; wi < len(wrapped); wi += 1 {
				prefix: string
				if wi == 0 {
					if is_last {prefix = "╰─ "} else {prefix = "├─ "}
				} else {
					if is_last {prefix = "   "} else {prefix = "│  "}
				}

				// Compute per-message status marks
				edited_mark := ""
				seen_mark := ""
				if wi == 0 {
					if msg.edited {edited_mark = "✎"}
					if msg.outgoing {
						if msg.id <= ci.last_read_outbox_msg_id {
							seen_mark = "●"
						} else {
							seen_mark = "○"
						}
					} else {
						if ci.last_read_inbox_msg_id > 0 && msg.id > ci.last_read_inbox_msg_id {
							seen_mark = "+"
						}
					}
				}

				append(
					&disp_rows,
					DisplayRow {
						text = fmt.tprintf("%s%s", prefix, wrapped[wi]),
						curs = midx == cursor_idx,
						mine = msg.outgoing,
						edited_mark = edited_mark,
						seen_mark   = seen_mark,
						msg_idx = int(midx),
					},
				)
			}
		}
	}

	return
}

draw_messages :: proc(app: ^App, r: Rect) {
	for p in app.sticker_planes {
		nc.plane_destroy(p)
	}
	clear(&app.sticker_planes)

	msg_x := r.x
	avail_w := r.w
	msg_rows := r.h - 1
	if avail_w < 10 do return

	ib_h := input_box_height(&app.input_box, avail_w, app.editor_waiting)
	if ib_h > 0 do msg_rows -= ib_h

	set_fg(app.pl, GRAY)
	if app.focus == .Messages {
		nc.putstr_yx(app.pl, r.y, msg_x, "Messages ◀")
		set_fg(app.pl, CYAN)
	} else {
		nc.putstr_yx(app.pl, r.y, msg_x, "Messages")
	}
	for x in msg_x + 20 ..< r.x + r.w {
		nc.putstr_yx(app.pl, r.y, x, "─")
	}
	reset_fg(app.pl)

	ci := &app.chats[app.active_idx]
	msgs := ci.messages
	count := len(msgs)
	if count == 0 {
		set_fg(app.pl, GRAY_DIM)
		nc.putstr_yx(app.pl, r.y + r.h / 2, msg_x, "No messages")
		reset_fg(app.pl)
		return
	}

	// draw input box component at bottom
	if ib_h > 0 {
		chat_name := "Unknown"
		for c in app.chats {
			if c.id == app.editor_chat_id {chat_name = c.title; break}
		}
		input_box_draw(
			&app.input_box,
			app.pl,
			Rect{msg_x, r.y + r.h - ib_h, avail_w, ib_h},
			avail_w,
			app.editor_waiting,
			chat_name,
		)
	}

	content_w := min(avail_w - 4, 100)
	if content_w < 1 {content_w = 1}

	disp_rows := build_display_rows(app, ci, content_w)
	defer delete(disp_rows)
	if len(disp_rows) == 0 {return}

	sv: ScrollView
	if ci.msg_scroll < 0 || ci.msg_scroll > max(0, len(disp_rows) - msg_rows) {
		ci.msg_scroll = max(len(disp_rows) - msg_rows, 0)
	}
	sv.offset = ci.msg_scroll
	sv.avail_height = msg_rows

	// Compute full height of the cursor message so scroll keeps it entirely visible
	cursor_idx := get_cursor_idx(ci)
	cursor_row := -1
	for ri in 0 ..< len(disp_rows) {
		if disp_rows[ri].msg_idx == cursor_idx {
			cursor_row = ri
			break
		}
	}
	if cursor_row >= 0 {
		msg_h := 1
		for ri := cursor_row + 1; ri < len(disp_rows); ri += 1 {
			if disp_rows[ri].msg_idx != disp_rows[cursor_row].msg_idx {break}
			msg_h += 1
		}
		scroll_ensure_visible(&sv, cursor_row, msg_h, 3)
	}
	max_off := max(len(disp_rows) - msg_rows, 0)
	if sv.offset > max_off {sv.offset = max_off}
	if sv.offset < 0 {sv.offset = 0}
	ci.msg_scroll = sv.offset

	// Pass 1: measure — compute base_y for bottom alignment
	scroll_begin(&sv, msg_rows, .Bottom)
	for ri in 0 ..< len(disp_rows) {scroll_item(&sv, 1)}
	scroll_end(&sv)

	// Pass 2: render — draw with correct base_y
	scroll_render(&sv)

	DrawStickerJob :: struct {
		y, midx: int,
	}
	sticker_jobs := make([dynamic]DrawStickerJob)
	defer delete(sticker_jobs)
	for ri in 0 ..< len(disp_rows) {
		if y := scroll_item(&sv, 1); y >= 0 {
			row := disp_rows[ri]
			ty := y + r.y + 1
			txt := row.text

			n := 0
			clipped := txt
			for _, off in txt {
				if n >= avail_w - 1 {
					clipped = fmt.tprintf("%s…", txt[:off])
					break
				}
				n += 1
			}

			if row.curs {
				set_bg(app.pl, CURSOR_BG)
			}
			if row.reply {
				if row.mine {
					set_fg(app.pl, OUT_REPLY)
				} else {
					set_fg(app.pl, IN_REPLY)
				}
			} else if row.forwarded {
				set_fg(app.pl, FORWARD_TEXT)
			} else if row.head {
				if row.mine {
					set_fg(app.pl, OUT_NAME)
				} else {
					set_fg(app.pl, IN_NAME)
				}
			} else {
				if row.mine {
					set_fg(app.pl, OUT_TEXT)
				} else {
					set_fg(app.pl, IN_TEXT)
				}
				if app.focus != .Messages {
					set_fg(app.pl, STATUS_GRAY)
				}
			}
			if row.msg_idx >= 0 && msgs[row.msg_idx].pending {
				set_fg(app.pl, GRAY_DIM)
			}

			if row.curs {
				nc.putstr_yx(app.pl, ty, msg_x, fmt.tprintf("%*s", avail_w, " "))
			}
			nc.putstr_yx(app.pl, ty, msg_x, clipped)

			// Draw status marks in dedicated right columns
			if len(row.edited_mark) > 0 || len(row.seen_mark) > 0 {
				edit_x := msg_x + avail_w - 2
				seen_x := msg_x + avail_w - 1
				if len(row.edited_mark) > 0 {
					set_fg(app.pl, EDITED_TEXT)
					nc.putstr_yx(app.pl, ty, edit_x, row.edited_mark)
				}
				if len(row.seen_mark) > 0 {
					if row.seen_mark == "●" {
						set_fg(app.pl, UNREAD_DOT)
					} else if row.seen_mark == "○" {
						set_fg(app.pl, STATUS_READ)
					} else {
						set_fg(app.pl, UNREAD_DOT)
					}
					nc.putstr_yx(app.pl, ty, seen_x, row.seen_mark)
				}
				reset_fg(app.pl)
			}
			if row.curs {
				reset_bg(app.pl)
			}

			if row.sticker == 1 && row.msg_idx >= 0 {
				append(&sticker_jobs, DrawStickerJob{ty, row.msg_idx})
			}
		}
	}

	// Render stickers
	has_pixel := nc.can_pixel(app.ncs)

	for job in sticker_jobs {
		if job.y + 1 + NCSTICKER_ROWS > r.y + r.h {continue}
		msg := &msgs[job.midx]
		if msg.file_local_path == "" {continue}
		if !os.exists(msg.file_local_path) {continue}
		v, v_ok := nc.visual_from_file(msg.file_local_path)
		if !v_ok {continue}

		child := nc.plane_create(
			app.pl,
			&nc.NcplaneOptions {
				y = c.int(job.y),
				x = c.int(msg_x + 3),
				rows = c.uint(NCSTICKER_ROWS),
				cols = c.uint(content_w),
			},
		)
		if child != nil {
			vopts: nc.NcvisualOptions
			if has_pixel {
				vopts = nc.NcvisualOptions {
					n       = child,
					scaling = c.int(nc.Ncscale.Scale),
					blitter = c.int(nc.Ncblitter.Pixel),
					flags   = u64(nc.NcvisualOption.NoDegrade),
				}
			} else {
				vopts = nc.NcvisualOptions {
					n       = child,
					scaling = c.int(nc.Ncscale.Scale),
					blitter = c.int(nc.Ncblitter.Default),
				}
			}
			nc.visual_blit(app.ncs, v, &vopts)
			append(&app.sticker_planes, child)
		}
		nc.visual_destroy(v)
	}
}

draw_chat_info :: proc(app: ^App, r: Rect) {
	// separator along left edge
	set_fg(app.pl, GRAY_DARK)
	for y in r.y ..< r.y + r.h {
		nc.putstr_yx(app.pl, y, r.x, "│")
	}
	reset_fg(app.pl)

	if app.active_idx < 0 {return}
	ci := &app.chats[app.active_idx]
	mid := r.y + r.h / 2

	// ── top half: chat info ──
	set_fg(app.pl, PURPLE)
	nc.putstr_yx(app.pl, r.y, r.x + 2, "Chat Info")
	reset_fg(app.pl)

	set_fg(app.pl, GRAY)
	nc.putstr_yx(app.pl, r.y + 2, r.x + 2, fmt.tprintf("ID: %d", ci.id))
	nc.putstr_yx(app.pl, r.y + 3, r.x + 2, fmt.tprintf("read_inbox:  %d", ci.last_read_inbox_msg_id))
	nc.putstr_yx(app.pl, r.y + 4, r.x + 2, fmt.tprintf("read_outbox: %d", ci.last_read_outbox_msg_id))
	nc.putstr_yx(app.pl, r.y + 5, r.x + 2, fmt.tprintf("unread:      %d", ci.unread_count))
	reset_fg(app.pl)

	// ── horizontal separator ──
	set_fg(app.pl, GRAY_DARK)
	for x in r.x + 1 ..< r.x + r.w {
		nc.putstr_yx(app.pl, mid, x, "─")
	}
	reset_fg(app.pl)

	// ── bottom half: message under cursor ──
	set_fg(app.pl, PURPLE)
	nc.putstr_yx(app.pl, mid + 1, r.x + 2, "Cursor Message")
	reset_fg(app.pl)

	cursor_idx := get_cursor_idx(ci)
	if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
		msg := &ci.messages[cursor_idx]
		set_fg(app.pl, GRAY)
		nc.putstr_yx(app.pl, mid + 3, r.x + 2, fmt.tprintf("ID:      %d", msg.id))
		nc.putstr_yx(app.pl, mid + 4, r.x + 2, fmt.tprintf("date:    %d", msg.date))
		nc.putstr_yx(app.pl, mid + 5, r.x + 2, fmt.tprintf("sender:  %d", msg.sender_id))
		nc.putstr_yx(app.pl, mid + 6, r.x + 2, fmt.tprintf("outgoing: %v", msg.outgoing))
		nc.putstr_yx(app.pl, mid + 7, r.x + 2, fmt.tprintf("edited:   %v", msg.edited))
		nc.putstr_yx(app.pl, mid + 8, r.x + 2, fmt.tprintf("forwarded:%v", msg.forwarded))
		nc.putstr_yx(app.pl, mid + 9, r.x + 2, fmt.tprintf("reply_to: %d", msg.reply_to_msg_id))
		nc.putstr_yx(app.pl, mid + 10, r.x + 2, fmt.tprintf("pending:  %v", msg.pending))
		reset_fg(app.pl)
	}
}

@(private)
api_id :: 24614464
@(private)
api_hash :: "492ccf98c3407bccda87a6f9f410bdde"
@(private)
test_dc :: false
