package main

import "core:c"
import "core:c/libc"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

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

ChatInfo :: struct {
	id:            i64,
	title:         string,
	order:         i64,
	messages:      ^[dynamic]MessageInfo,
	msg_cursor_id: i64, // message ID the cursor is on (0 = unset/newest)
	msg_scroll:    int, // index into DispRows (display row at viewport bottom, -1 = unset)
	loaded:        bool,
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
	is_sticker:      bool,
	file_id:         i32,
	file_local_path: string,
	pending:         bool,
}

UserInfo :: struct {
	id:           i64,
	display_name: string,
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

App :: struct {
	ncs:                 ^nc.Notcurses,
	pl:                  ^nc.Plane,
	td:                  tdlib.Client,
	auth_step:           AuthStep,
	focus:               FocusPane,
	input:               [dynamic]rune,
	cursor_pos:          int,
	prompt_buf:          strings.Builder,
	info_buf:            strings.Builder,
	status_buf:          strings.Builder,
	phone:               string,
	chats:               ^[dynamic]ChatInfo,
	chat_sel:            int,
	chat_scroll:         int,
	active_idx:          int,
	active_chat:         i64,
	typing:              bool,
	users:               map[i64]UserInfo,
	reply_target:        ReplyTarget,
	sticker_planes:      ^[dynamic]rawptr,
	editor_waiting:      bool,
	editor_proc:         os.Process,
	editor_path:         string,
	editor_chat_id:      i64,
	editor_initial_text: string,
	editor_name:         string,
	editing_msg_id:      i64,
	modal_active:        bool,
	modal_chat_id:       i64,
	modal_msg_id:        i64,
	modal_revoke:        bool,
	notifications: [dynamic]Notification,
}

main :: proc() {
	log_file, log_err := os.open("stogram.log", {.Write, .Create, .Trunc})
	_logger := context.logger
	if log_err == nil {
		_logger = log.create_file_logger(log_file)
	}
	context.logger = _logger
	defer if log_err == nil do log.destroy_file_logger(context.logger)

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
		ncs            = ncs,
		pl             = plane,
		td             = td,
		auth_step      = .Init,
		focus          = .Auth,
		chats          = new([dynamic]ChatInfo),
		active_idx     = -1,
		users          = make(map[i64]UserInfo),
		sticker_planes = new([dynamic]rawptr),
	}

	strings.builder_init_len_cap(&app.status_buf, 0, 256)
	strings.builder_init_len_cap(&app.info_buf, 0, 256)
	strings.builder_init_len_cap(&app.prompt_buf, 0, 256)

	params := tdlib.set_tdlib_parameters(api_id, api_hash, "./tdlib_data", test_dc)
	tdlib.send(&td, params)
	app.auth_step = .WaitTdlibParams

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
				for i := start_idx + MARKER_LEN; i < end_idx; i += 1 {
					strings.write_rune(&sb, key_buf[i])
				}
				paste_text := strings.to_string(sb)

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
		if app.focus == .Messages && app.active_idx >= 0 && app.typing {
			input_add_text(app, m.text)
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
			input_clear(app)
			input_add_text(app, content)
			app.typing = true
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
		add_chat_from_update(app, chat_obj)

	case .ChatPosition:
		chat_id, cid_ok := tdlib.get_int(obj, "chat_id")
		pos_obj, pos_ok := tdlib.get_object(obj, "position")
		if !cid_ok || !pos_ok do return
		update_chat_position(app, chat_id, pos_obj)

	case .ConnectionState:
		conn_obj, _ := tdlib.get_object(obj, "state")
		if conn_state, ok := tdlib.parse_connection_state(conn_obj); ok {
			log.infof("Connection state: %v", conn_state)
			update_sb(&app.info_buf, "Connection: %v", conn_state)
		}

	case .NewMessage:
		msg_obj, ok := tdlib.get_object(obj, "message")
		if ok {add_message_from_json(app, msg_obj, true)}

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
				ordered_remove(ci.messages, i)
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
				ct, _ := tdlib.get_type(content_obj)
				switch ct {
				case "messageText":
					if text_obj, ok := tdlib.get_object(content_obj, "text"); ok {
						if text, ok := tdlib.get_string(text_obj, "text"); ok {
							ci.messages[i].content = strings.clone(text)
						}
					}
				case:
					ci.messages[i].content = fmt.aprintf("[%s]", ct)
				}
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
						ordered_remove(ci.messages, j)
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
							ci.messages[i].file_local_path = path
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
		app.users[uid] = UserInfo {
			id           = uid,
			display_name = strings.clone(dn),
		}
		log.infof("Cached user %d: %s", uid, dn)
	}

	if type_str, type_ok := tdlib.get_type(obj); type_ok && type_str == "messages" {
		load_messages(app, obj)
	}
}

add_chat_from_update :: proc(app: ^App, chat: json.Object) {
	id, id_ok := tdlib.get_int(chat, "id")
	if !id_ok do return
	title, title_ok := tdlib.get_string(chat, "title")
	if !title_ok do return

	info := ChatInfo {
		id       = id,
		title    = strings.clone(title),
		order    = 0,
		messages = new([dynamic]MessageInfo),
	}
	append(app.chats, info)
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

	sort_chats(app.chats)
}

add_message_from_json :: proc(app: ^App, msg: json.Object, prepend: bool = false) {
	chat_id, _ := tdlib.get_int(msg, "chat_id")
	if chat_id != app.active_chat || app.active_idx < 0 do return

	ci := &app.chats[app.active_idx]
	id, id_ok := tdlib.get_int(msg, "id")
	if !id_ok do return

	for existing in ci.messages {
		if existing.id == id do return
	}

	date, _ := tdlib.get_int(msg, "date")
	outgoing, _ := tdlib.get_bool(msg, "is_outgoing")

	sender_id: i64 = 0
	sender_is_user := false
	if sid_obj, ok := tdlib.get_object(msg, "sender_id"); ok {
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

	content_str := ""
	file_id: i32 = 0
	file_local_path := ""
	is_sticker := false
	if content_obj, ok := tdlib.get_object(msg, "content"); ok {
		ct, _ := tdlib.get_type(content_obj)
		switch ct {
		case "messageText":
			if text_obj, ok := tdlib.get_object(content_obj, "text"); ok {
				if text, ok := tdlib.get_string(text_obj, "text"); ok {
					content_str = text
				}
			}
		case "messageSticker":
			is_sticker = true
			if sticker_obj, ok := tdlib.get_object(content_obj, "sticker"); ok {
				if emoji, ok := tdlib.get_string(sticker_obj, "emoji"); ok {
					content_str = emoji
				} else {
					content_str = "🖼️"
				}
				if file_obj, ok := tdlib.get_object(sticker_obj, "sticker"); ok {
					fid, _ := tdlib.get_int(file_obj, "id")
					file_id = i32(fid)
					if local_obj, ok := tdlib.get_object(file_obj, "local"); ok {
						path, _ := tdlib.get_string(local_obj, "path")
						file_local_path = path
					}
				}
				if file_local_path == "" && file_id != 0 {
					tdlib.send(&app.td, tdlib.download_file(file_id))
				}
			}
		case:
			content_str = fmt.aprintf("[%s]", ct)
		}
	}

	reply_to_msg_id: i64 = 0
	if reply_to_obj, ok := tdlib.get_object(msg, "reply_to"); ok {
		reply_to_msg_id, _ = tdlib.get_int(reply_to_obj, "message_id")
	}

	info := MessageInfo {
		id              = id,
		chat_id         = chat_id,
		sender_id       = sender_id,
		content         = content_str,
		date            = date,
		outgoing        = outgoing,
		sender_is_user  = sender_is_user,
		reply_to_msg_id = reply_to_msg_id,
		is_sticker      = is_sticker,
		file_id         = file_id,
		file_local_path = file_local_path,
		pending         = id < 0,
	}
	if info.sender_is_user && info.sender_id > 0 && !(info.sender_id in app.users) {
		tdlib.send(&app.td, tdlib.get_user(info.sender_id))
	}
	if prepend {
		inject_at(ci.messages, 0, info)
	} else {
		append(ci.messages, info)
	}
}

load_messages :: proc(app: ^App, obj: json.Object) {
	msg_type, _ := tdlib.get_type(obj)
	if msg_type != "messages" do return

	if app.active_idx < 0 do return

	ci := &app.chats[app.active_idx]
	msgs_arr, arr_ok := tdlib.get_array(obj, "messages")
	if !arr_ok do return

	clear(ci.messages)
	for msg_val in msgs_arr {
		msg_obj, obj_ok := msg_val.(json.Object)
		if !obj_ok do continue
		add_message_from_json(app, msg_obj)
	}
	if len(ci.messages) > 0 {
		ci.msg_cursor_id = ci.messages[0].id
	} else {
		ci.msg_cursor_id = 0
	}
	ci.msg_scroll = -1
	ci.loaded = true

	if len(ci.messages) == 1 {
		tdlib.send(&app.td, tdlib.get_chat_history(app.active_chat))
	}
}

NCKEY_BACKSPACE :: 1115008
NCKEY_DEL :: 1115007
NCKEY_ENTER :: 1115121
NCKEY_LEFT :: 1115090
NCKEY_UP :: 1115091
NCKEY_DOWN :: 1115092
NCKEY_RIGHT :: 1115093

NCSTICKER_ROWS :: 5

launch_editor :: proc(app: ^App) {
	if app.editor_waiting {return}
	pid := os.get_pid()
	app.editor_path = fmt.aprintf("/tmp/stogram_edit_%d.txt", pid)
	text := input_text(app)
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
	input_clear(app)
	app.typing = false
	update_sb(&app.status_buf, "Editing message for %s in %s (%s)...", chat_name, editor_cmd, term)
}

update_auth :: proc(app: ^App, key: rune, ch: rune) -> bool {
	if app.focus != .Auth {return false}
	#partial switch app.auth_step {
	case .EnterPhone, .EnterCode, .EnterPassword:
		if process_input(app, key, ch) == .Submitted {
			submit_input(app)
		}
		return true
	}
	return false
}

update_chat_list :: proc(app: ^App, key: rune) -> bool {
	if app.focus != .Chats {return false}
	switch key {
	case 'j', NCKEY_DOWN:
		count := len(app.chats)
		if count > 0 && app.chat_sel < count - 1 {
			app.chat_sel += 1
			preview_chat(app, app.chat_sel)
		}
		return true
	case 'k', NCKEY_UP:
		if app.chat_sel > 0 {
			app.chat_sel -= 1
			preview_chat(app, app.chat_sel)
		}
		return true
	case 'l', NCKEY_RIGHT, 10, 13, NCKEY_ENTER:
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
	case 'h', NCKEY_LEFT:
		app.focus = .Chats
		return true
	case 'r':
		if app.editor_waiting {return true}
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
			msg := &ci.messages[cursor_idx]
			app.reply_target.msg_id = msg.id
			app.reply_target.sender = get_sender_name(app, msg)
			app.reply_target.snippet = msg.content
			if nl := strings.index_byte(app.reply_target.snippet, '\n'); nl >= 0 {
				app.reply_target.snippet = app.reply_target.snippet[:nl]
			}
		}
		app.typing = true
		input_clear(app)
		return true
	case 'i':
		if app.editor_waiting {return true}
		app.typing = true
		input_clear(app)
		return true
	case 'e':
		if app.editor_waiting {return true}
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
			msg := &ci.messages[cursor_idx]
			app.editing_msg_id = msg.id
			input_clear(app)
			input_add_text(app, msg.content)
			app.typing = true
		}
		return true
	case 'E':
		launch_editor(app)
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
	case 'j', NCKEY_DOWN:
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx > 0 {
			ci.msg_cursor_id = ci.messages[cursor_idx - 1].id
		}
		return true
	case 'k', NCKEY_UP:
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < len(ci.messages) - 1 {
			ci.msg_cursor_id = ci.messages[cursor_idx + 1].id
		}
		return true
	}
	return false
}

handle_key :: proc(app: ^App, ni: nc.NcInput) {
	if ni.evtype == nc.EventType.Release {return}
	key := ni.id
	ch := rune(ni.eff_text[0])
	if ch == 0 {ch = key}

	if key == 'q' || key == 'Q' {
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
		if app.focus == .Messages && app.active_idx >= 0 && !app.typing && !app.editor_waiting {
			ci := &app.chats[app.active_idx]
			cursor_idx := get_cursor_idx(ci)
			if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
				app.modal_active = true
				app.modal_chat_id = app.active_chat
				app.modal_msg_id = ci.messages[cursor_idx].id
				app.modal_revoke = true
			}
		}
		return
	}

	if app.modal_active {
		if key == 27 || key == 'n' {app.modal_active = false; return}
		if key == 't' {app.modal_revoke = !app.modal_revoke; return}
		if key == 'y' || key == 10 || key == 13 || key == NCKEY_ENTER {
			tdlib.send(
				&app.td,
				tdlib.delete_messages(app.modal_chat_id, {app.modal_msg_id}, app.modal_revoke),
			)
			app.modal_active = false
			if app.active_chat == app.modal_chat_id && app.active_idx >= 0 {
				ci := &app.chats[app.active_idx]
				for i in 0 ..< len(ci.messages) {
					if ci.messages[i].id == app.modal_msg_id {
						ordered_remove(ci.messages, i)
						if ci.msg_cursor_id == app.modal_msg_id {
							ci.msg_cursor_id = 0
						}
						break
					}
				}
			}
			push_notification(app, "Message deleted")
		}
		return
	}

	if update_auth(app, key, ch) {return}
	if app.focus == .Messages && app.active_idx >= 0 && app.typing {
		#partial switch process_input(app, key, ch) {
		case .Submitted:
			text := input_text(app)
			if len(text) > 0 {
				if app.editing_msg_id != 0 {
					tdlib.send(
						&app.td,
						tdlib.edit_message_text(app.active_chat, app.editing_msg_id, text),
					)
				} else if app.reply_target.msg_id != 0 {
					tdlib.send(
						&app.td,
						tdlib.send_message_with_reply(
							app.active_chat,
							text,
							app.reply_target.msg_id,
						),
					)
				} else {
					tdlib.send(&app.td, tdlib.send_message(app.active_chat, text))
				}
			}
			input_clear(app)
			app.typing = false
			app.editing_msg_id = 0
			app.reply_target.msg_id = 0
		case .Cancelled:
			app.typing = false
			app.editing_msg_id = 0
			app.reply_target.msg_id = 0
		}
		return
	}
	if update_chat_list(app, key) {return}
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
	tdlib.send(&app.td, tdlib.get_chat_history(ci.id))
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
		input_line := fmt.tprintf("> %s", input_text(app))
		nc.putstr_yx(app.pl, rows / 2, 2, input_line)
	}
}

draw_modal :: proc(app: ^App, rows: int, cols: int) {
	if !app.modal_active {return}
	W :: 36
	H :: 7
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

	lo: Layout
	layout_begin(&lo, .Horizontal, Rect{0, 1, cols, rows - 1})
	layout_add(&lo, LayoutFixed{25})
	layout_add(&lo, LayoutFill{})
	layout_solve(&lo)

	r_chats := layout_next(&lo)
	r_msgs := layout_next(&lo)
	layout_check(&lo)

	draw_chat_list(app, r_chats)
	if app.active_idx >= 0 {
		draw_messages(app, r_msgs)
	} else {
		set_fg(app.pl, GRAY_DIM)
		nc.putstr_yx(app.pl, r_msgs.y + r_msgs.h / 2, r_msgs.x + 4, "Select a chat")
		reset_fg(app.pl)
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

	max_w := r.w - 2
	for i in 0 ..< count {
		if y := scroll_item(&sv, 1); y >= 0 {
			ty := r.y + y
			ti := chats[i].title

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

			if i == app.chat_sel {
				set_bg(app.pl, SELECT_BG)
				nc.putstr_yx(app.pl, ty, r.x + 1, fmt.tprintf("%*s", max_w, " "))
				nc.putstr_yx(app.pl, ty, r.x + 1, ti)
				reset_bg(app.pl)
			} else {
				nc.putstr_yx(app.pl, ty, 1, ti)
			}
		}
	}
	scroll_end(&sv)
	app.chat_scroll = sv.offset

}


build_display_rows :: proc(
	app: ^App,
	msgs: ^[dynamic]MessageInfo,
	cursor_idx: int,
	content_w: int,
) -> (
	disp_rows: #soa[dynamic]DisplayRow,
) {
	count := len(msgs)
	if count == 0 {return}
	MAX_WIN_MSGS :: 300
	half := MAX_WIN_MSGS / 2
	from := min(cursor_idx + half, count - 1)
	to := max(cursor_idx - half, 0)
	for midx := from; midx >= to; midx -= 1 {
		msg := &msgs[midx]
		is_first := midx + 1 >= count || !same_group(msg, &msgs[midx + 1])
		is_last := midx <= 0 || !same_group(msg, &msgs[midx - 1])

		if is_first {
			who := get_sender_name(app, msg)
			append(
				&disp_rows,
				DisplayRow {
					text = fmt.tprintf("○  %s %s", format_time(msg.date), who),
					curs = false,
					head = true,
					mine = msg.outgoing,
					msg_idx = int(midx),
				},
			)
		}

		if msg.reply_to_msg_id != 0 {
			reply_who := "Unknown"
			reply_snippet := ""
			if rmsg := find_msg_by_id(msgs, msg.reply_to_msg_id); rmsg != nil {
				reply_who = get_sender_name(app, rmsg)
				reply_snippet = rmsg.content
				if nl := strings.index_byte(reply_snippet, '\n'); nl >= 0 {
					reply_snippet = reply_snippet[:nl]
				}
			}
			if reply_snippet == "" {reply_snippet = "Unknown message"}
			append(
				&disp_rows,
				DisplayRow {
					text = fmt.tprintf("│  ↳%s: %s", reply_who, reply_snippet),
					curs = false,
					mine = msg.outgoing,
					reply = true,
					msg_idx = int(midx),
				},
			)
		}

		if msg.is_sticker {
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
			wrapped := wrap_text(txt, content_w)

			for wi := 0; wi < len(wrapped); wi += 1 {
				prefix: string
				if wi == 0 {
					if is_last {prefix = "╰─ "} else {prefix = "├─ "}
				} else {
					if is_last {prefix = "   "} else {prefix = "│  "}
				}
				append(
					&disp_rows,
					DisplayRow {
						text = fmt.tprintf("%s%s", prefix, wrapped[wi]),
						curs = midx == cursor_idx,
						mine = msg.outgoing,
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
		nc.plane_destroy(cast(^nc.Plane)p)
	}
	clear(app.sticker_planes)

	msg_x := r.x
	avail_w := r.w
	msg_rows := r.h - 1
	if avail_w < 10 do return

	replying := app.reply_target.msg_id != 0
	if app.editor_waiting do msg_rows -= 1
	if app.typing do msg_rows -= 1
	if replying do msg_rows -= 1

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

	// draw action bar
	if app.editing_msg_id != 0 {
		set_fg(app.pl, GRAY_DARK)
		nc.putstr_yx(app.pl, r.y + r.h - 2, msg_x, "─── ")
		set_fg(app.pl, PURPLE)
		nc.putstr_yx(app.pl, r.y + r.h - 2, msg_x + 4, "Editing message...")
		reset_fg(app.pl)
	} else if replying {
		snippet := app.reply_target.snippet
		if len(snippet) > 40 {
			snippet = fmt.tprintf("%s…", snippet[:40])
		}
		set_fg(app.pl, GRAY_DARK)
		nc.putstr_yx(app.pl, r.y + r.h - 2, msg_x, "─── ")
		set_fg(app.pl, PURPLE)
		nc.putstr_yx(
			app.pl,
			r.y + r.h - 2,
			msg_x + 4,
			fmt.tprintf(" ↳%s: %s", app.reply_target.sender, snippet),
		)
		reset_fg(app.pl)
	}

	// draw input line at bottom
	if app.editor_waiting {
		set_fg(app.pl, GRAY_DARK)
		nc.putstr_yx(app.pl, r.y + r.h - 1, msg_x, "─── ")
		set_fg(app.pl, PURPLE)
		chat_name := "Unknown"
		for c in app.chats {
			if c.id == app.editor_chat_id {chat_name = c.title; break}
		}
		nc.putstr_yx(
			app.pl,
			r.y + r.h - 1,
			msg_x + 4,
			fmt.tprintf("Editing message for %s...", chat_name),
		)
		reset_fg(app.pl)
	} else if app.typing {
		text := input_text(app)
		pre := "> "
		nc.putstr_yx(app.pl, r.y + r.h - 1, msg_x, pre)
		// Find byte offset of the character at cursor_pos
		byte_off := 0
		for i in 0 ..< app.cursor_pos {
			_, size := utf8.decode_rune_in_string(text[byte_off:])
			if size == 0 {break}
			byte_off += size
		}
		pre_len := len(pre)
		// Text before cursor
		if byte_off > 0 {
			nc.putstr_yx(app.pl, r.y + r.h - 1, msg_x + pre_len, text[:byte_off])
		}
		// Character at cursor — highlighted
		_, rune_size := utf8.decode_rune_in_string(text[byte_off:])
		if rune_size > 0 {
			cx := msg_x + pre_len + app.cursor_pos
			set_fg(app.pl, BG)
			set_bg(app.pl, SELECT_BG)
			nc.putstr_yx(app.pl, r.y + r.h - 1, cx, text[byte_off:byte_off + rune_size])
			reset_fg(app.pl)
			reset_bg(app.pl)
		} else {
			// Cursor at end — draw block
			cx := msg_x + pre_len + app.cursor_pos
			set_fg(app.pl, PURPLE)
			nc.putstr_yx(app.pl, r.y + r.h - 1, cx, "█")
			reset_fg(app.pl)
		}
		// Text after cursor
		if byte_off + rune_size < len(text) {
			nc.putstr_yx(app.pl, r.y + r.h - 1, msg_x + pre_len + app.cursor_pos + 1, text[byte_off + rune_size:])
		}
	}

	content_w := min(avail_w - 4, 100)
	if content_w < 1 {content_w = 1}

	disp_rows := build_display_rows(app, msgs, get_cursor_idx(ci), content_w)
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
	StickerJobs: [dynamic]DrawStickerJob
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

			if row.reply {
				if row.mine {
					set_fg(app.pl, OUT_REPLY)
				} else {
					set_fg(app.pl, IN_REPLY)
				}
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
			if msgs[row.msg_idx].pending {
				set_fg(app.pl, GRAY_DIM)
			}

			if row.curs {
				set_bg(app.pl, CURSOR_BG)
				nc.putstr_yx(app.pl, ty, msg_x, fmt.tprintf("%*s", avail_w, " "))
				nc.putstr_yx(app.pl, ty, msg_x, clipped)
				reset_bg(app.pl)
			} else {
				nc.putstr_yx(app.pl, ty, msg_x, clipped)
			}

			if row.sticker == 1 {
				append(&StickerJobs, DrawStickerJob{ty, row.msg_idx})
			}
		}
	}

	// Render stickers
	has_pixel := nc.can_pixel(app.ncs)

	for job in StickerJobs {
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
			append(app.sticker_planes, rawptr(child))
		}
		nc.visual_destroy(v)
	}
}

@(private)
api_id :: 24614464
@(private)
api_hash :: "492ccf98c3407bccda87a6f9f410bdde"
@(private)
test_dc :: false
