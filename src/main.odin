package main

import "core:c"
import "core:c/libc"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

import nc "notcurses"
import "tdlib"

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
	Chats,
	Messages,
}

App :: struct {
	ncs:          ^nc.Notcurses,
	pl:           ^nc.Plane,
	td:           tdlib.Client,
	auth_step:    AuthStep,
	focus:        FocusPane,
	input:        [dynamic]rune,
	cursor_pos:   int,
	prompt:       string,
	info:         string,
	status:       string,
	phone:        string,
	chats:        ^[dynamic]ChatInfo,
	chat_sel:     int,
	chat_scroll:  int,
	active_idx:   int,
	active_chat:  i64,
	typing:       bool,
	users:        map[i64]UserInfo,
	reply_target: ReplyTarget,
	sticker_planes: ^[dynamic]rawptr,
	editor_waiting: bool,
	editor_proc:    os.Process,
	editor_path:    string,
	editor_chat_id: i64,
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
		focus          = .Chats,
		chats          = new([dynamic]ChatInfo),
		active_idx     = -1,
		users          = make(map[i64]UserInfo),
		sticker_planes = new([dynamic]rawptr),
	}

	params := tdlib.set_tdlib_parameters(api_id, api_hash, "./tdlib_data", test_dc)
	tdlib.send(&td, params)
	app.auth_step = .WaitTdlibParams

	app_loop(&app)
}

app_loop :: proc(app: ^App) {
	for app.auth_step != .Closing {
		if val, ok := tdlib.receive(&app.td, 0.02); ok {
			obj, obj_ok := val.(json.Object)
			if obj_ok {
				t, t_ok := tdlib.get_string(obj, "@type")
				handle_update(app, obj)
			}
		}

		if _, ni, ok := nc.get_nblock(app.ncs); ok {
			handle_key(app, ni)
		}

		if app.editor_waiting {
			state, w_err := os.process_wait(app.editor_proc, 0)
			if w_err == nil && state.exited {
				app.editor_waiting = false
				data, r_err := os.read_entire_file(app.editor_path, context.temp_allocator)
				chat_name := "Unknown"
				for c in app.chats {
					if c.id == app.editor_chat_id {chat_name = c.title; break}
				}
				same_chat := app.active_chat == app.editor_chat_id
				if r_err == nil && len(data) > 0 {
					content := strings.trim_space(string(data))
					if len(content) > 0 {
						input_clear(app)
						for r in content {
							input_add_rune(app, r)
						}
						app.typing = true
						if same_chat {
							app.status = fmt.tprintf("Edit done for %s — Enter to send, Esc to cancel", chat_name)
						} else {
							app.status = fmt.tprintf("Edit done for %s (now viewing %s) — navigate back to send", chat_name, app.chats[app.active_idx].title)
						}
					} else {
						app.status = fmt.tprintf("Editor returned empty message for %s, cancelled", chat_name)
					}
				} else {
					app.status = fmt.tprintf("Failed to read editor output for %s", chat_name)
				}
				_ = os.remove(app.editor_path)
				app.editor_path = ""
				app.editor_chat_id = 0
			}
		}

		draw(app)
		nc.render(app.ncs)
	}
}

handle_update :: proc(app: ^App, obj: json.Object) {
	if tdlib.is_error(obj) {
		code, _ := tdlib.get_error_code(obj)
		msg, msg_ok := tdlib.get_error_message(obj)
		if msg_ok {
			app.status = fmt.tprintf("Error %d: %s", code, msg)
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
			app.info = fmt.tprintf("Connection: %v", conn_state)
		}

	case .NewMessage:
		msg_obj, ok := tdlib.get_object(obj, "message")
		if ok {add_message_from_json(app, msg_obj, true)}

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

sort_chats :: proc(chats: ^[dynamic]ChatInfo) {
	n := len(chats)
	for i in 0 ..< n - 1 {
		max_idx := i
		for j in i + 1 ..< n {
			if chats[j].order > chats[max_idx].order {
				max_idx = j
			}
		}
		if max_idx != i {
			chats[i], chats[max_idx] = chats[max_idx], chats[i]
		}
	}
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
			content_str = fmt.tprintf("[%s]", ct)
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

handle_auth_state :: proc(app: ^App, state: json.Object) {
	auth_state, ok := tdlib.parse_auth_state(state)
	if !ok {
		log.errorf("Unknown authorization state")
		return
	}

	log.infof("Auth state: %v", auth_state)
	app.status = fmt.tprintf("Auth: %v", auth_state)

	#partial switch auth_state {
	case .WaitTdlibParameters:
		params := tdlib.set_tdlib_parameters(api_id, api_hash, "./tdlib_data", test_dc)
		tdlib.send(&app.td, params)

	case .WaitPhoneNumber:
		app.auth_step = .EnterPhone
		app.prompt = "Enter phone number (with country code, e.g. +1234567890):"
		input_clear(app)

	case .WaitCode:
		app.auth_step = .EnterCode
		app.prompt = "Enter authentication code:"
		input_clear(app)

		if code_info, ok := tdlib.get_object(state, "code_info"); ok {
			if type_obj, ok := tdlib.get_object(code_info, "type"); ok {
				if type_name, ok := tdlib.get_type(type_obj); ok {
					app.info = fmt.tprintf("Code type: %s", type_name)
				}
			}
		}

	case .WaitPassword:
		app.auth_step = .EnterPassword
		if hint, ok := tdlib.get_string(state, "password_hint"); ok && hint != "" {
			app.prompt = fmt.tprintf("Enter 2FA password (hint: %s):", hint)
		} else {
			app.prompt = "Enter 2FA password:"
		}
		input_clear(app)

	case .Ready:
		app.auth_step = .Ready
		app.prompt = ""
		app.status = "Connected! Fetching chats..."
		app.info = "Ready"

		req := tdlib.get_chats(50)
		tdlib.send(&app.td, req)

	case .Closed:
		app.auth_step = .Closing
		app.status = "Connection closed"
	}
}

NCKEY_BACKSPACE :: 1115008
NCKEY_DEL :: 1115007
NCKEY_ENTER :: 1115121
NCKEY_LEFT :: 1115090
NCKEY_UP :: 1115091
NCKEY_DOWN :: 1115092
NCKEY_RIGHT :: 1115093

input_add_rune :: proc(app: ^App, ch: rune) {
	inject_at(&app.input, app.cursor_pos, ch)
	app.cursor_pos += 1
}

input_backspace :: proc(app: ^App) {
	if app.cursor_pos == 0 {return}
	app.cursor_pos -= 1
	ordered_remove(&app.input, app.cursor_pos)
}

input_clear :: proc(app: ^App) {
	clear(&app.input)
	app.cursor_pos = 0
}

input_text :: proc(app: ^App) -> string {
	return utf8.runes_to_string(app.input[:])
}

launch_editor :: proc(app: ^App) {
	if app.editor_waiting {return}
	pid := os.get_pid()
	app.editor_path = fmt.tprintf("/tmp/stogram_edit_%d.txt", pid)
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
	p, err := os.process_start(os.Process_Desc{
		command = {term, "-e", editor_cmd, app.editor_path},
	})
	if err != nil {
		app.status = fmt.tprintf("Failed to launch editor: %s", os.error_string(err))
		_ = os.remove(app.editor_path)
		app.editor_path = ""
		return
	}
	app.editor_chat_id = app.active_chat
	chat_name := "Unknown"
	for c in app.chats {
		if c.id == app.active_chat {chat_name = c.title; break}
	}
	app.editor_proc = p
	app.editor_waiting = true
	input_clear(app)
	app.typing = false
	app.status = fmt.tprintf("Editing message for %s in %s (%s)...", chat_name, editor_cmd, term)
}

handle_key :: proc(app: ^App, ni: nc.NcInput) {
	if ni.evtype == nc.EventType.Release {
		return
	}
	key := ni.id
	ch := rune(ni.eff_text[0])
	if ch == 0 {ch = key}
	#partial switch app.auth_step {
	case .EnterPhone, .EnterCode, .EnterPassword:
		if key == 10 || key == 13 || key == NCKEY_ENTER {
			submit_input(app)
			return
		}
		if key == 127 || key == 8 || key == NCKEY_BACKSPACE || key == NCKEY_DEL {
			input_backspace(app)
			return
		}
		if unicode.is_graphic(ch) {
			input_add_rune(app, ch)
		}

	case .Ready:
		if key == 'q' || key == 'Q' {
			if app.editor_waiting {
				_ = os.process_kill(app.editor_proc)
				_ = os.remove(app.editor_path)
				app.editor_waiting = false
				app.editor_path = ""
				app.editor_chat_id = 0
			}
			tdlib.send(&app.td, tdlib.close())
			app.auth_step = .Closing
			return
		}
		if key == '\t' || key == 9 {
			if app.focus == .Chats {
				if app.active_idx >= 0 {
					app.focus = .Messages
				}
			} else {
				app.focus = .Chats
			}
			return
		}
		if app.focus == .Chats {
			if key == 'j' || key == NCKEY_DOWN {
				count := len(app.chats)
				if count > 0 && app.chat_sel < count - 1 {
					app.chat_sel += 1
					preview_chat(app, app.chat_sel)
				}
			}
			if key == 'k' || key == NCKEY_UP {
				if app.chat_sel > 0 {
					app.chat_sel -= 1
					preview_chat(app, app.chat_sel)
				}
			}
			if key == 'l' || key == NCKEY_RIGHT || key == 10 || key == 13 || key == NCKEY_ENTER {
				if len(app.chats) > 0 {
					sel := &app.chats[app.chat_sel]
					if app.active_idx != app.chat_sel {
						preview_chat(app, app.chat_sel)
					}
					tdlib.send(&app.td, tdlib.open_chat(sel.id))
					app.status = fmt.tprintf("Chat: %s", sel.title)
					app.focus = .Messages
				}
			}
		} else {
			if app.active_idx < 0 do return
			ci := &app.chats[app.active_idx]

			if app.typing {
				if key == 27 {
					app.typing = false
					app.reply_target.msg_id = 0
					return
				}
				if key == 10 || key == 13 || key == NCKEY_ENTER {
					text := input_text(app)
					if len(text) > 0 {
						if app.reply_target.msg_id != 0 {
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
					app.reply_target.msg_id = 0
					return
				}
				if key == 127 || key == 8 || key == NCKEY_BACKSPACE || key == NCKEY_DEL {
					input_backspace(app)
					return
				}
				if unicode.is_graphic(ch) {
					input_add_rune(app, ch)
				}
				return
			}

			if key == 'h' || key == NCKEY_LEFT {
				app.focus = .Chats
				return
			}
			if key == 'r' {
				if app.editor_waiting {return}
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
				return
			}
			if key == 'i' {
				if app.editor_waiting {return}
				app.typing = true
				input_clear(app)
				return
			}
			if key == 'E' {
				launch_editor(app)
				return
			}
			if key == 'j' || key == NCKEY_DOWN {
				cursor_idx := get_cursor_idx(ci)
				if cursor_idx > 0 {
					ci.msg_cursor_id = ci.messages[cursor_idx - 1].id
				}
			}
			if key == 'k' || key == NCKEY_UP {
				cursor_idx := get_cursor_idx(ci)
				if cursor_idx < len(ci.messages) - 1 {
					ci.msg_cursor_id = ci.messages[cursor_idx + 1].id
				}
			}
		}
	}
}

submit_input :: proc(app: ^App) {
	text := input_text(app)

	#partial switch app.auth_step {
	case .EnterPhone:
		app.phone = text
		app.auth_step = .WaitCode
		app.prompt = ""
		app.info = fmt.tprintf("Phone: %s", text)
		app.status = "Requesting code..."
		req := tdlib.set_authentication_phone_number(text)
		tdlib.send(&app.td, req)

	case .EnterCode:
		app.auth_step = .WaitPassword
		app.prompt = ""
		app.status = "Checking code..."
		req := tdlib.check_authentication_code(text)
		tdlib.send(&app.td, req)

	case .EnterPassword:
		app.prompt = ""
		app.status = "Checking password..."
		req := tdlib.check_authentication_password(text)
		tdlib.send(&app.td, req)
	}

	input_clear(app)
}

preview_chat :: proc(app: ^App, idx: int) {
	if idx == app.active_idx do return
	app.active_idx = idx
	app.active_chat = app.chats[idx].id

	ci := &app.chats[idx]
	app.status = fmt.tprintf("Chat: %s", ci.title)
	if ci.loaded do return

	tdlib.send(&app.td, tdlib.get_chat(ci.id))
	tdlib.send(&app.td, tdlib.get_chat_history(ci.id))
}

draw :: proc(app: ^App) {
	nc.erase(app.pl)
	rows, cols := nc.dim_yx(app.pl)

	nc.set_style(app.pl, .Bold)
	nc.set_fg_rgb(app.pl, 0, 200, 255)
	nc.putstr_yx(app.pl, 0, 0, "StoGram")
	nc.clear_style(app.pl)
	nc.set_fg_default(app.pl)

	nc.set_fg_rgb(app.pl, 128, 128, 128)
	nc.putstr_yx(app.pl, 0, cols - 20, app.status)
	nc.set_fg_default(app.pl)

	if app.auth_step == .Ready {
		draw_chat_list(app, rows, cols)
	} else {
		if app.info != "" {
			nc.set_fg_rgb(app.pl, 180, 180, 180)
			nc.putstr_yx(app.pl, rows - 2, 0, app.info)
			nc.set_fg_default(app.pl)
		}

		if app.prompt != "" {
			nc.putstr_yx(app.pl, rows / 2 - 1, 2, app.prompt)
			input_line := fmt.tprintf("> %s", input_text(app))
			nc.putstr_yx(app.pl, rows / 2, 2, input_line)
		}
	}
}

draw_chat_list :: proc(app: ^App, rows: int, cols: int) {
	PANEL_W :: 25
	chat_rows := rows - 1
	chats := app.chats
	count := len(chats)

	if count > 0 && app.active_idx < 0 {
		preview_chat(app, app.chat_sel)
	}

	// separator
	if app.focus == .Messages {
		nc.set_fg_rgb(app.pl, 0, 180, 220)
	} else {
		nc.set_fg_rgb(app.pl, 80, 80, 80)
	}
	for y in 1 ..< rows {
		nc.putstr_yx(app.pl, y, PANEL_W, "│")
	}
	nc.set_fg_default(app.pl)

	// ensure selection within bounds
	if count == 0 {
		nc.putstr_yx(app.pl, 2, 2, "No chats")
		return
	}
	if app.chat_sel >= count {
		app.chat_sel = count - 1
	}

	// clamp scroll
	max_visible := chat_rows
	if app.chat_scroll > count - max_visible {
		app.chat_scroll = max(count - max_visible, 0)
	}
	if app.chat_sel < app.chat_scroll {
		app.chat_scroll = app.chat_sel
	}
	if app.chat_sel >= app.chat_scroll + max_visible {
		app.chat_scroll = app.chat_sel - max_visible + 1
	}

	max_w := PANEL_W - 2
	for i in app.chat_scroll ..< min(count, app.chat_scroll + max_visible) {
		y := i - app.chat_scroll + 1
		ti := chats[i].title

		rune_count := 0
		for _ in ti {
			rune_count += 1
		}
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
			nc.set_bg_rgb(app.pl, 60, 60, 100)
			nc.putstr_yx(app.pl, y, 1, fmt.tprintf("%*s", max_w, " "))
			nc.putstr_yx(app.pl, y, 1, ti)
			nc.set_bg_default(app.pl)
		} else {
			nc.putstr_yx(app.pl, y, 1, ti)
		}
	}

	if app.active_idx < 0 {
		nc.set_fg_rgb(app.pl, 100, 100, 100)
		nc.putstr_yx(app.pl, rows / 2, PANEL_W + 4, "Select a chat")
		nc.set_fg_default(app.pl)
	} else {
		draw_messages(app, rows, cols, PANEL_W)
	}
}

adjust_msg_scroll :: proc(app: ^App, DispMsgIdx: ^[dynamic]int, msg_rows: int) {
	if app.active_idx < 0 do return
	ci := &app.chats[app.active_idx]
	if ci.msg_scroll < 0 do return
	MARGIN := 3

	cursor_idx := get_cursor_idx(ci)

	cursor_row := -1
	for i := 0; i < len(DispMsgIdx); i += 1 {
		if DispMsgIdx[i] == cursor_idx {
			cursor_row = i
			break
		}
	}
	if cursor_row < 0 do return

	max_row := len(DispMsgIdx) - 1
	scroll_start := max(ci.msg_scroll - msg_rows + 1, 0)

	if cursor_row < scroll_start + MARGIN {
		ci.msg_scroll = clamp(cursor_row + msg_rows - 1 - MARGIN, 0, max_row)
	}
	if cursor_row > ci.msg_scroll - MARGIN {
		ci.msg_scroll = clamp(cursor_row + MARGIN, 0, max_row)
	}
}

wrap_text :: proc(text: string, max_w: int) -> [dynamic]string {
	lines: [dynamic]string
	if max_w < 1 {append(&lines, text); return lines}

	rest := text
	for {
		nl := strings.index_byte(rest, '\n')
		para: string
		if nl < 0 {
			para = rest
			rest = ""
		} else {
			para = rest[:nl]
			rest = rest[nl + 1:]
		}

		// split para into words by space/tab
		words: [dynamic]string
		ws := 0
		for i := 0; i <= len(para); i += 1 {
			if i == len(para) || para[i] == ' ' || para[i] == '\t' {
				if i > ws {append(&words, para[ws:i])}
				ws = i + 1
			}
		}

		if len(words) == 0 {
			append(&lines, "")
			if len(rest) == 0 {break}
			continue
		}

		acc: [dynamic]string
		acc_rw := 0

		for wi := 0; wi < len(words); wi += 1 {
			wrd := words[wi]
			rw := 0
			for _ in wrd {rw += 1}
			need := rw
			if acc_rw > 0 {need += 1}

			if acc_rw + need > max_w && acc_rw > 0 {
				append(&lines, strings.join(acc[:], ""))
				clear(&acc)
				acc_rw = 0
			}

			if acc_rw > 0 {append(&acc, " ")}
			append(&acc, wrd)
			acc_rw += need
		}

		if len(acc) > 0 {
			append(&lines, strings.join(acc[:], ""))
		}

		if len(rest) == 0 {break}
	}
	return lines
}

same_group :: proc(a, b: ^MessageInfo) -> bool {
	GROUP_SECS :: 300
	if a.sender_id != b.sender_id {return false}
	diff := a.date - b.date
	if diff < 0 {diff = -diff}
	return diff <= GROUP_SECS
}

get_sender_name :: proc(app: ^App, msg: ^MessageInfo) -> string {
	if msg.outgoing {return "You"}
	if msg.sender_is_user {
		if msg.sender_id in app.users {
			return app.users[msg.sender_id].display_name
		}
		return fmt.tprintf("User%d", msg.sender_id)
	}
	for c in app.chats {
		if c.id == msg.sender_id {return c.title}
	}
	return fmt.tprintf("Chat%d", msg.sender_id)
}

get_cursor_idx :: proc(ci: ^ChatInfo) -> int {
	if ci.msg_cursor_id == 0 || len(ci.messages) == 0 {return 0}
	for i in 0 ..< len(ci.messages) {
		if ci.messages[i].id == ci.msg_cursor_id {return i}
	}
	return 0
}

find_msg_by_id :: proc(msgs: ^[dynamic]MessageInfo, id: i64) -> ^MessageInfo {
	for i in 0 ..< len(msgs) {
		if msgs[i].id == id {return &msgs[i]}
	}
	return nil
}

draw_messages :: proc(app: ^App, rows: int, cols: int, panel_w: int) {
	// Destroy leftover sticker child planes from last frame
	for p in app.sticker_planes {
		nc.plane_destroy(cast(^nc.Plane)p)
	}
	clear(app.sticker_planes)

	msg_x := panel_w + 2
	avail_w := cols - msg_x
	if avail_w < 10 {return}
	msg_rows := rows - 1
	bot := rows - 1
	if app.editor_waiting {
		msg_rows -= 1
		bot -= 1
	}
	if app.typing {
		msg_rows -= 1
		bot -= 1
	}
	replying := app.reply_target.msg_id != 0
	if replying {
		msg_rows -= 1
		bot -= 1
	}

	nc.set_fg_rgb(app.pl, 120, 120, 120)
	if app.focus == .Messages {
		nc.putstr_yx(app.pl, 0, msg_x, "Messages ◀")
		nc.set_fg_rgb(app.pl, 0, 180, 220)
	} else {
		nc.putstr_yx(app.pl, 0, msg_x, "Messages")
	}
	for x in msg_x + 20 ..< cols {
		nc.putstr_yx(app.pl, 0, x, "─")
	}
	nc.set_fg_default(app.pl)

	ci := &app.chats[app.active_idx]
	msgs := ci.messages
	count := len(msgs)
	if count == 0 {
		nc.set_fg_rgb(app.pl, 100, 100, 100)
		nc.putstr_yx(app.pl, rows / 2, msg_x, "No messages")
		nc.set_fg_default(app.pl)
		return
	}

	// draw reply bar
	if replying {
		snippet := app.reply_target.snippet
		if len(snippet) > 40 {
			snippet = fmt.tprintf("%s…", snippet[:40])
		}
		nc.set_bg_rgb(app.pl, 40, 30, 55)
		nc.putstr_yx(app.pl, rows - 2, msg_x, fmt.tprintf("%*s", avail_w, " "))
		nc.set_fg_rgb(app.pl, 180, 160, 220)
		nc.putstr_yx(
			app.pl,
			rows - 2,
			msg_x,
			fmt.tprintf("↰ Reply to %s: %s", app.reply_target.sender, snippet),
		)
		nc.set_bg_default(app.pl)
		nc.set_fg_default(app.pl)
	}

	// draw input line at bottom
	if app.editor_waiting {
		nc.set_bg_rgb(app.pl, 40, 30, 55)
		nc.putstr_yx(app.pl, rows - 1, msg_x, fmt.tprintf("%*s", avail_w, " "))
		nc.set_bg_default(app.pl)
		nc.set_fg_rgb(app.pl, 180, 160, 220)
		chat_name := "Unknown"
		for c in app.chats {
			if c.id == app.editor_chat_id {chat_name = c.title; break}
		}
		nc.putstr_yx(app.pl, rows - 1, msg_x, fmt.tprintf("Editing message for %s...", chat_name))
		nc.set_fg_default(app.pl)
	} else if app.typing {
		nc.set_bg_rgb(app.pl, 20, 20, 40)
		nc.putstr_yx(app.pl, rows - 1, msg_x, fmt.tprintf("%*s", avail_w, " "))
		nc.set_bg_default(app.pl)
		nc.putstr_yx(app.pl, rows - 1, msg_x, fmt.tprintf("> %s", input_text(app)))
	}

	// Build display rows for a window around the cursor message
	cursor_idx := get_cursor_idx(ci)
	MAX_WIN_MSGS :: 300
	half := MAX_WIN_MSGS / 2
	from := min(cursor_idx + half, count - 1)
	to := max(cursor_idx - half, 0)

	NCSTICKER_ROWS :: 5

	DispRows: [dynamic]string
	DispCurs: [dynamic]bool
	DispHead: [dynamic]bool
	DispMine: [dynamic]bool
	DispReply: [dynamic]bool
	DispSticker: [dynamic]int // 0 = not sticker, n = nth row of sticker (1-indexed)
	DispMsgIdx: [dynamic]int
	content_w := min(avail_w - 4, 100)
	if content_w < 1 {content_w = 1}

	for midx := from; midx >= to; midx -= 1 {
		msg := &msgs[midx]
		is_first := midx + 1 >= count || !same_group(msg, &msgs[midx + 1])
		is_last := midx <= 0 || !same_group(msg, &msgs[midx - 1])

		if is_first {
			who := get_sender_name(app, msg)
			// INFO: If the trailing space is removed than the header will have traling next line in some contexts
			append(&DispRows, fmt.tprintf("○  %s %s ", format_time(msg.date), who))
			append(&DispCurs, false)
			append(&DispHead, true)
			append(&DispMine, msg.outgoing)
			append(&DispReply, false)
			append(&DispSticker, 0)
			append(&DispMsgIdx, midx)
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
			append(&DispRows, fmt.tprintf("│ ↰ %s: %s", reply_who, reply_snippet))
			append(&DispCurs, false)
			append(&DispHead, false)
			append(&DispMine, msg.outgoing)
			append(&DispReply, true)
			append(&DispSticker, 0)
			append(&DispMsgIdx, midx)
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
				append(&DispRows, fmt.tprintf("%s%s", prefix, emoji))
				append(&DispCurs, midx == cursor_idx)
				append(&DispHead, false)
				append(&DispMine, msg.outgoing)
				append(&DispReply, false)
				append(&DispSticker, ri)
				append(&DispMsgIdx, midx)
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
				append(&DispRows, fmt.tprintf("%s%s", prefix, wrapped[wi]))
				append(&DispCurs, midx == cursor_idx)
				append(&DispHead, false)
				append(&DispMine, msg.outgoing)
				append(&DispReply, false)
				append(&DispSticker, 0)
				append(&DispMsgIdx, midx)
			}
		}
	}

	if len(DispRows) == 0 {return}

	// Initialize or clamp scroll to valid range
	if ci.msg_scroll < 0 || ci.msg_scroll >= len(DispRows) {
		ci.msg_scroll = len(DispRows) - 1
	}

	// Adjust scroll to keep cursor visible in viewport
	adjust_msg_scroll(app, &DispMsgIdx, msg_rows)

	// Compute viewport window
	scroll_start := max(ci.msg_scroll - msg_rows + 1, 0)

	// Draw rows from msg_scroll (bottom) down to scroll_start (top)
	y := bot
	DrawStickerJob :: struct {
		y, midx: int,
	}
	StickerJobs: [dynamic]DrawStickerJob
	for ri := ci.msg_scroll; ri >= scroll_start && y >= 1; ri -= 1 {
		txt := DispRows[ri]

		n := 0
		clipped := txt
		for _, off in txt {
			if n >= avail_w - 1 {
				clipped = fmt.tprintf("%s…", txt[:off])
				break
			}
			n += 1
		}

		if DispReply[ri] {
			nc.set_fg_rgb(app.pl, 130, 130, 130)
		} else if DispHead[ri] {
			if DispMine[ri] {
				nc.set_fg_rgb(app.pl, 100, 100, 100)
			} else {
				nc.set_fg_rgb(app.pl, 0, 200, 255)
			}
		} else {
			nc.set_fg_default(app.pl)
		}

		if DispCurs[ri] {
			nc.set_bg_rgb(app.pl, 50, 50, 80)
			nc.putstr_yx(app.pl, y, msg_x, fmt.tprintf("%*s", avail_w, " "))
			nc.putstr_yx(app.pl, y, msg_x, clipped)
			nc.set_bg_default(app.pl)
		} else {
			nc.putstr_yx(app.pl, y, msg_x, clipped)
		}

		if DispSticker[ri] == 1 {
			append(&StickerJobs, DrawStickerJob{y, DispMsgIdx[ri]})
		}

		y -= 1
	}

	// Render stickers
	has_pixel := nc.can_pixel(app.ncs)

	for job in StickerJobs {
		if job.y + 1 + NCSTICKER_ROWS > rows {continue}
		msg := &msgs[job.midx]
		if msg.file_local_path == "" {continue}
		if !os.exists(msg.file_local_path) {continue}
		v, v_ok := nc.visual_from_file(msg.file_local_path)
		if !v_ok {continue}

		child := nc.plane_create(app.pl, &nc.NcplaneOptions{
			y    = c.int(job.y),
			x    = c.int(msg_x + 4),
			rows = c.uint(NCSTICKER_ROWS),
			cols = c.uint(content_w),
		})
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

format_time :: proc(unix_ts: i64) -> string {
	ts := libc.time_t(unix_ts)
	tm := libc.localtime(&ts)
	return fmt.tprintf("%02d:%02d", tm.tm_hour, tm.tm_min)
}

@(private)
api_id :: 24614464
@(private)
api_hash :: "492ccf98c3407bccda87a6f9f410bdde"
@(private)
test_dc :: false
