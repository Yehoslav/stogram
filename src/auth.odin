package main

import "core:encoding/json"
import "core:fmt"
import "core:log"

import "tdlib"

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
		app.focus = .Chats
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
