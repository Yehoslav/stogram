package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:strings"

import nc "notcurses"
import "tdlib"
import tui "tui_layout"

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

Auth :: struct {
	step:       AuthStep,
	prompt_buf: strings.Builder,
	info_buf:   strings.Builder,
	phone:      string,
}

handle_auth_state :: proc(app: ^App, state: json.Object) {
	auth_state, ok := tdlib.parse_auth_state(state)
	if !ok {
		log.errorf("Unknown authorization state")
		return
	}

	log.infof("Auth state: %v", auth_state)
	update_sb(&app.status_buf, "Auth: %v", auth_state)

	#partial switch auth_state {
	case .WaitTdlibParameters:
		params := tdlib.set_tdlib_parameters(api_id, api_hash, "./tdlib_data", test_dc)
		tdlib.send(app.td, params)

	case .WaitPhoneNumber:
		app.auth.step = .EnterPhone
		write_sb(&app.auth.prompt_buf, "Enter phone number (with country code, e.g. +1234567890):")
		input_box_clear(&app.input_box)

	case .WaitCode:
		app.auth.step = .EnterCode
		write_sb(&app.auth.prompt_buf, "Enter authentication code:")
		input_box_clear(&app.input_box)

		if code_info, ok := tdlib.get_object(state, "code_info"); ok {
			if type_obj, ok := tdlib.get_object(code_info, "type"); ok {
				if type_name, ok := tdlib.get_type(type_obj); ok {
					update_sb(&app.auth.info_buf, "Code type: %s", type_name)
				}
			}
		}

	case .WaitPassword:
		app.auth.step = .EnterPassword
		if hint, ok := tdlib.get_string(state, "password_hint"); ok && hint != "" {
			update_sb(&app.auth.prompt_buf, "Enter 2FA password (hint: %s):", hint)
		} else {
			write_sb(&app.auth.prompt_buf, "Enter 2FA password:")
		}
		input_box_clear(&app.input_box)

	case .Ready:
		app.auth.step = .Ready
		app.focus = .Chats
		strings.builder_reset(&app.auth.prompt_buf)
		write_sb(&app.status_buf, "Connected! Fetching chats...")
		write_sb(&app.auth.info_buf, "Ready")

		req := tdlib.get_chats(50)
		tdlib.send(app.td, req)

	case .Closed:
		app.auth.step = .Closing
		write_sb(&app.status_buf, "Connection closed")
	}
}

submit_input :: proc(app: ^App) {
	text := input_box_text(&app.input_box)

	#partial switch app.auth.step {
	case .EnterPhone:
		app.auth.phone = text
		app.auth.step = .WaitCode
		strings.builder_reset(&app.auth.prompt_buf)
		update_sb(&app.auth.info_buf, "Phone: %s", text)
		write_sb(&app.status_buf, "Requesting code...")
		req := tdlib.set_authentication_phone_number(text)
		tdlib.send(app.td, req)

	case .EnterCode:
		app.auth.step = .WaitPassword
		strings.builder_reset(&app.auth.prompt_buf)
		write_sb(&app.status_buf, "Checking code...")
		req := tdlib.check_authentication_code(text)
		tdlib.send(app.td, req)

	case .EnterPassword:
		strings.builder_reset(&app.auth.prompt_buf)
		write_sb(&app.status_buf, "Checking password...")
		req := tdlib.check_authentication_password(text)
		tdlib.send(app.td, req)
	}

	input_box_clear(&app.input_box)
}

update_auth :: proc(app: ^App, ni: nc.NcInput) -> bool {
	if app.focus != .Auth {return false}
	#partial switch app.auth.step {
	case .EnterPhone, .EnterCode, .EnterPassword:
		if input_box_process_key(&app.input_box, ni, app.cached_root_width) == .Submitted {
			submit_input(app)
		}
		return true
	}
	return false
}

build_auth :: proc(app: ^App) {
	if tui.begin_box(&app.ui, "auth", .Vertical, tui.fill()) {
		node := tui.current_node(&app.ui)
		node.style.render_proc = auth_render
		node.style.app_data = rawptr(app)
		tui.end_box(&app.ui)
	}
}

auth_render :: proc(ctx: ^tui.Context, node_idx: int, r: tui.Rect, app_raw: rawptr) {
	app := (^App)(app_raw)
	if app.auth.step == .Ready {return}
	rows := r.h
	if info := strings.to_string(app.auth.info_buf); info != "" {
		apply_fg(app.pl, app.theme.text_secondary)
		nc.putstr_yx(app.pl, r.y + rows - 2, r.x, info)
		reset_fg(app.pl)
	}
	if prompt := strings.to_string(app.auth.prompt_buf); prompt != "" {
		nc.putstr_yx(app.pl, r.y + rows / 2 - 1, r.x + 2, prompt)
		input_line := fmt.tprintf("> %s", input_box_text(&app.input_box))
		nc.putstr_yx(app.pl, r.y + rows / 2, r.x + 2, input_line)
	}
}
