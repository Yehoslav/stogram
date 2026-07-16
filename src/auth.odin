package main

import "core:encoding/json"
import "core:time"
import "core:log"
import "core:strings"

import "tdlib"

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
		tdlib.send(&app.td, params)

	case .WaitPhoneNumber:
		app.auth_step = .EnterPhone
		write_sb(&app.prompt_buf, "Enter phone number (with country code, e.g. +1234567890):")
		input_box_clear(&app.input_box)

	case .WaitCode:
		app.auth_step = .EnterCode
		write_sb(&app.prompt_buf, "Enter authentication code:")
		input_box_clear(&app.input_box)

		if code_info, ok := tdlib.get_object(state, "code_info"); ok {
			if type_obj, ok := tdlib.get_object(code_info, "type"); ok {
				if type_name, ok := tdlib.get_type(type_obj); ok {
					update_sb(&app.info_buf, "Code type: %s", type_name)
				}
			}
		}

	case .WaitPassword:
		app.auth_step = .EnterPassword
		if hint, ok := tdlib.get_string(state, "password_hint"); ok && hint != "" {
			update_sb(&app.prompt_buf, "Enter 2FA password (hint: %s):", hint)
		} else {
			write_sb(&app.prompt_buf, "Enter 2FA password:")
		}
		input_box_clear(&app.input_box)

	case .Ready:
		app.auth_step = .Ready
		app.focus = .Chats
		strings.builder_reset(&app.prompt_buf)
		write_sb(&app.status_buf, "Connected! Fetching chats...")
		write_sb(&app.info_buf, "Ready")

		req := tdlib.get_chats(50)
		tdlib.send(&app.td, req)

	case .Closed:
		app.auth_step = .Closing
		write_sb(&app.status_buf, "Connection closed")
	}
}

submit_input :: proc(app: ^App) {
	text := input_box_text(&app.input_box)

	#partial switch app.auth_step {
	case .EnterPhone:
		app.phone = text
		app.auth_step = .WaitCode
		strings.builder_reset(&app.prompt_buf)
		update_sb(&app.info_buf, "Phone: %s", text)
		write_sb(&app.status_buf, "Requesting code...")
		req := tdlib.set_authentication_phone_number(text)
		tdlib.send(&app.td, req)

	case .EnterCode:
		app.auth_step = .WaitPassword
		strings.builder_reset(&app.prompt_buf)
		write_sb(&app.status_buf, "Checking code...")
		req := tdlib.check_authentication_code(text)
		tdlib.send(&app.td, req)

	case .EnterPassword:
		strings.builder_reset(&app.prompt_buf)
		write_sb(&app.status_buf, "Checking password...")
		req := tdlib.check_authentication_password(text)
		tdlib.send(&app.td, req)
	}

	input_box_clear(&app.input_box)
}
