package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"

import nc "notcurses"
import "tdlib"

ChatInfo :: struct {
	id:    i64,
	title: string,
	order: i64,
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

App :: struct {
	ncs:        ^nc.Notcurses,
	pl:         ^nc.Plane,
	td:         tdlib.Client,
	auth_step:  AuthStep,
	input:      [256]u8,
	input_len:  int,
	cursor_pos: int,
	prompt:     string,
	info:       string,
	status:     string,
	phone:      string,
	chats:      ^[dynamic]ChatInfo,
	chat_sel:   int,
	chat_scroll: int,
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
	tdlib.set_log_verbosity(5)

	td := tdlib.create()
	defer tdlib.destroy(&td)

	plane := nc.stdplane(ncs)

	app := App {
		ncs       = ncs,
		pl        = plane,
		td        = td,
		auth_step = .Init,
		chats     = new([dynamic]ChatInfo),
	}

	params := tdlib.set_tdlib_parameters(api_id, api_hash, "./tdlib_data", test_dc)
	tdlib.send(&td, params)
	app.auth_step = .WaitTdlibParams

	app_loop(&app)
}

app_loop :: proc(app: ^App) {
	for app.auth_step != .Closing {
		if val, ok := tdlib.receive(&app.td, 0.1); ok {
			obj, obj_ok := val.(json.Object)
			if obj_ok {
				handle_update(app, obj)
			}
		}

		if _, ni, ok := nc.get_nblock(app.ncs); ok {
			handle_key(app, ni)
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
		if !ok { return }
		add_chat_from_update(app, chat_obj)

	case .ChatPosition:
		chat_id, cid_ok := tdlib.get_int(obj, "chat_id")
		pos_obj, pos_ok := tdlib.get_object(obj, "position")
		if !cid_ok || !pos_ok { return }
		update_chat_position(app, chat_id, pos_obj)

	case .ConnectionState:
		conn_obj, _ := tdlib.get_object(obj, "state")
		if conn_state, ok := tdlib.parse_connection_state(conn_obj); ok {
			log.infof("Connection state: %v", conn_state)
			app.info = fmt.tprintf("Connection: %v", conn_state)
		}

	case .NewMessage:
		app.status = "New message received (handling not yet implemented)"

	case .File:
	// TODO: file download progress
	}
}

add_chat_from_update :: proc(app: ^App, chat: json.Object) {
	id, id_ok := tdlib.get_int(chat, "id")
	if !id_ok { return }
	title, title_ok := tdlib.get_string(chat, "title")
	if !title_ok { return }

	info := ChatInfo {
		id    = id,
		title = strings.clone(title),
		order = 0,
	}
	append(app.chats, info)
}

update_chat_position :: proc(app: ^App, chat_id: i64, position: json.Object) {
	list_obj, list_ok := tdlib.get_object(position, "list")
	if !list_ok { return }
	list_type, type_ok := tdlib.get_type(list_obj)
	if !type_ok || list_type != "chatListMain" { return }

	order, order_ok := tdlib.get_int(position, "order")
	if !order_ok { return }
	if order == 0 { return }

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
		app.input_len = 0
		app.cursor_pos = 0

	case .WaitCode:
		app.auth_step = .EnterCode
		app.prompt = "Enter authentication code:"
		app.input_len = 0
		app.cursor_pos = 0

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
		app.input_len = 0
		app.cursor_pos = 0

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
NCKEY_UP :: 1115091
NCKEY_DOWN :: 1115092

handle_key :: proc(app: ^App, ni: nc.NcInput) {
	if ni.evtype == nc.EventType.Release {
		return
	}
	key := ni.id
	#partial switch app.auth_step {
	case .EnterPhone, .EnterCode, .EnterPassword:
		if key == 10 || key == 13 || key == NCKEY_ENTER {
			submit_input(app)
			return
		}
		if key == 127 || key == 8 || key == NCKEY_BACKSPACE || key == NCKEY_DEL {
			if app.input_len > 0 {
				app.input_len -= 1
				app.cursor_pos -= 1
			}
			return
		}
		if key >= 32 && key < 127 && app.input_len < len(app.input) - 1 {
			app.input[app.input_len] = u8(key)
			app.input_len += 1
			app.cursor_pos += 1
		}

	case .Ready:
		if key == 'q' || key == 'Q' {
			tdlib.send(&app.td, tdlib.close())
			app.auth_step = .Closing
			return
		}
		if key == 'j' || key == NCKEY_DOWN {
			count := len(app.chats)
			if count > 0 && app.chat_sel < count - 1 {
				app.chat_sel += 1
			}
		}
		if key == 'k' || key == NCKEY_UP {
			if app.chat_sel > 0 {
				app.chat_sel -= 1
			}
		}
		if key == 10 || key == 13 || key == NCKEY_ENTER {
			if len(app.chats) > 0 {
				sel := app.chats[app.chat_sel]
				app.status = fmt.tprintf("Selected: %s", sel.title)
			}
		}
	}
}

submit_input :: proc(app: ^App) {
	input := string(app.input[:app.input_len])

	#partial switch app.auth_step {
	case .EnterPhone:
		app.phone = input
		app.auth_step = .WaitCode
		app.prompt = ""
		app.info = fmt.tprintf("Phone: %s", input)
		app.status = "Requesting code..."
		req := tdlib.set_authentication_phone_number(input)
		tdlib.send(&app.td, req)

	case .EnterCode:
		app.auth_step = .WaitPassword
		app.prompt = ""
		app.status = "Checking code..."
		req := tdlib.check_authentication_code(input)
		tdlib.send(&app.td, req)

	case .EnterPassword:
		app.prompt = ""
		app.status = "Checking password..."
		req := tdlib.check_authentication_password(input)
		tdlib.send(&app.td, req)
	}

	app.input_len = 0
	app.cursor_pos = 0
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
			input_line := fmt.tprintf("> %s", string(app.input[:app.input_len]))
			nc.putstr_yx(app.pl, rows / 2, 2, input_line)
		}
	}
}

draw_chat_list :: proc(app: ^App, rows: int, cols: int) {
	PANEL_W :: 25
	chat_rows := rows - 1
	chats := app.chats
	count := len(chats)

	// separator
	nc.set_fg_rgb(app.pl, 80, 80, 80)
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

	// right pane hint
	nc.set_fg_rgb(app.pl, 100, 100, 100)
	nc.putstr_yx(app.pl, rows / 2, PANEL_W + 4, "Select a chat")
	nc.set_fg_default(app.pl)
}

@(private)
api_id :: 24614464
@(private)
api_hash :: "492ccf98c3407bccda87a6f9f410bdde"
@(private)
test_dc :: false
