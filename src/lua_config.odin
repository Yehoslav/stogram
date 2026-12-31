package main

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:log"
import "core:strings"

import lua "vendor:lua/5.4"
import "tdlib"

Lua_Config :: struct {
	state: ^lua.State,
	ctx:   runtime.Context,
}

@(private)
lua_app :: proc(L: ^lua.State) -> ^App {
	return cast(^App)lua.touserdata(L, lua.REGISTRYINDEX - 1)
}

@(private)
lua_to_string_copy :: proc(L: ^lua.State, idx: c.int) -> string {
	length: c.size_t
	p := lua.tolstring(L, idx, &length)
	if p == nil do return ""
	bytes := cast([^]u8)p
	return strings.clone(string(bytes[:int(length)]), context.temp_allocator)
}

@(private)
lua_push_odin_string :: proc(L: ^lua.State, s: string) {
	if len(s) == 0 {
		lua.pushstring(L, "")
		return
	}
	cs := strings.clone_to_cstring(s, context.temp_allocator)
	lua.pushstring(L, cs)
}

@(private)
lua_raise :: proc(L: ^lua.State, message: string) -> c.int {
	lua_push_odin_string(L, message)
	lua.error(L)
	return 0
}

@(private)
lua_register_fn :: proc(
	L: ^lua.State,
	table_idx: c.int,
	name: cstring,
	fn: lua.CFunction,
	app: ^App,
) {
	lua.pushlightuserdata(L, app)
	lua.pushcclosure(L, fn, 1)
	lua.setfield(L, table_idx, name)
}

@(private)
lua_push_string_field :: proc(L: ^lua.State, table_idx: c.int, name: cstring, value: string) {
	lua_push_odin_string(L, value)
	lua.setfield(L, table_idx, name)
}

@(private)
parse_mode_name :: proc(name: string) -> (Mode, bool) {
	switch name {
	case "normal":
		return .Normal, true
	case "insert":
		return .Insert, true
	case "search":
		return .Search, true
	case "chat_search", "chatsearch":
		return .ChatSearch, true
	case "modal":
		return .Modal, true
	case "delete_modal", "deletemodal":
		return .DeleteModal, true
	case "save_as", "saveas":
		return .SaveAs, true
	case "procs", "procs_panel", "procsp":
		return .ProcsPanel, true
	case "topics", "topics_panel", "topicsp":
		return .TopicsPanel, true
	case "marks", "marks_panel", "marksp":
		return .MarksPanel, true
	case "auth", "auth_prompt":
		return .AuthPrompt, true
	case "busy", "busy_panel":
		return .BusyPanel, true
	case "help", "help_panel":
		return .HelpPanel, true
	case "quit_wait", "quitwait":
		return .QuitWait, true
	}
	return .Normal, false
}

@(private)
parse_focus_name :: proc(name: string) -> (FocusPane, bool) {
	switch name {
	case "auth":
		return .Auth, true
	case "chats", "chat_list":
		return .Chats, true
	case "messages", "message":
		return .Messages, true
	}
	return .Messages, false
}

mode_name_str :: proc(mode: Mode) -> string {
	switch mode {
	case .Normal: return "normal"
	case .Insert: return "insert"
	case .Search: return "search"
	case .ChatSearch: return "chat_search"
	case .Modal: return "modal"
	case .DeleteModal: return "delete_modal"
	case .SaveAs: return "save_as"
	case .ProcsPanel: return "procs_panel"
	case .TopicsPanel: return "topics_panel"
	case .MarksPanel: return "marks_panel"
	case .AuthPrompt: return "auth_prompt"
	case .BusyPanel: return "busy_panel"
	case .HelpPanel: return "help_panel"
	case .QuitWait: return "quit_wait"
	}
	return "normal"
}

focus_name_str :: proc(focus: FocusPane) -> string {
	switch focus {
	case .Auth: return "auth"
	case .Chats: return "chats"
	case .Messages: return "messages"
	}
	return "messages"
}

// ── Lua API functions ──

@(private)
lua_options_set :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	app := lua_app(L)
	context = app.lua.ctx
	name := lua_to_string_copy(L, 1)
	value: string
	#partial switch lua.type(L, 2) {
	case .STRING:
		value = lua_to_string_copy(L, 2)
	case .BOOLEAN:
		value = "true" if lua.toboolean(L, 2) != false else "false"
	case .NUMBER:
		if lua.isinteger(L, 2) != false {
			value = fmt.tprintf("%d", lua.tointeger(L, 2))
		} else {
			value = fmt.tprintf("%g", lua.tonumber(L, 2))
		}
	case:
		return lua_raise(L, fmt.tprintf("option %s: unsupported value type", name))
	}
	if !config_set_string(app, name, value) {
		return lua_raise(L, fmt.tprintf("invalid option or value: %s = %s", name, value))
	}
	return 0
}

@(private)
lua_options_get :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	app := lua_app(L)
	context = app.lua.ctx
	name := lua_to_string_copy(L, 1)
	value, ok := config_get_string(app, name)
	if !ok {
		lua.pushnil(L)
		return 1
	}
	lua_push_odin_string(L, value)
	return 1
}

@(private)
lua_keymap_set :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	app := lua_app(L)
	context = app.lua.ctx
	nargs := lua.gettop(L)
	mode_name, focus_name, chord, action_name: string
	if nargs == 4 {
		mode_name = lua_to_string_copy(L, 1)
		focus_name = lua_to_string_copy(L, 2)
		chord = lua_to_string_copy(L, 3)
		action_name = lua_to_string_copy(L, 4)
	} else if nargs == 3 {
		mode_name = lua_to_string_copy(L, 1)
		focus_name = "messages"
		chord = lua_to_string_copy(L, 2)
		action_name = lua_to_string_copy(L, 3)
	} else {
		return lua_raise(L, "keymap.set expects (mode, [focus], chord, action)")
	}
	mode, mode_ok := parse_mode_name(mode_name)
	focus, focus_ok := parse_focus_name(focus_name)
	if !mode_ok do return lua_raise(L, fmt.tprintf("unknown mode: %s", mode_name))
	if !focus_ok do return lua_raise(L, fmt.tprintf("unknown focus: %s", focus_name))
	if !keymap_set_string(app, mode, focus, chord, action_name) {
		return lua_raise(L, fmt.tprintf("keymap.set failed: %s -> %s", chord, action_name))
	}
	return 0
}

@(private)
lua_keymap_del :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	app := lua_app(L)
	context = app.lua.ctx
	nargs := lua.gettop(L)
	mode_name, focus_name, chord: string
	if nargs == 3 {
		mode_name = lua_to_string_copy(L, 1)
		focus_name = lua_to_string_copy(L, 2)
		chord = lua_to_string_copy(L, 3)
	} else if nargs == 2 {
		mode_name = lua_to_string_copy(L, 1)
		focus_name = "messages"
		chord = lua_to_string_copy(L, 2)
	} else {
		return lua_raise(L, "keymap.del expects (mode, [focus], chord)")
	}
	mode, mode_ok := parse_mode_name(mode_name)
	focus, focus_ok := parse_focus_name(focus_name)
	if !mode_ok do return lua_raise(L, fmt.tprintf("unknown mode: %s", mode_name))
	if !focus_ok do return lua_raise(L, fmt.tprintf("unknown focus: %s", focus_name))
	deleted := keymap_del_string(app, mode, focus, chord)
	lua.pushboolean(L, b32(deleted))
	return 1
}

@(private)
lua_action_create :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	app := lua_app(L)
	context = app.lua.ctx
	nargs := lua.gettop(L)
	if nargs < 2 do return lua_raise(L, "action.create expects (name, function, [options])")
	name := lua_to_string_copy(L, 1)
	if lua.type(L, 2) != .FUNCTION {
		return lua_raise(L, fmt.tprintf("action %s: second argument must be a function", name))
	}
	description := name
	if nargs >= 3 && lua.type(L, 3) == .TABLE {
		lua.getfield(L, 3, "description")
		if lua.type(L, -1) == .STRING {
			description = lua_to_string_copy(L, -1)
		}
		lua.pop(L, 1)
	}
	lua.pushvalue(L, 2)
	ref := lua.L_ref(L, lua.REGISTRYINDEX)
	if _, ok := register_lua_action(app, name, description, u32(ref)); !ok {
		lua.L_unref(L, lua.REGISTRYINDEX, ref)
		return lua_raise(L, fmt.tprintf("action name already exists: %s", name))
	}
	lua.pushboolean(L, true)
	return 1
}

@(private)
lua_notify :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	app := lua_app(L)
	context = app.lua.ctx
	text := lua_to_string_copy(L, 1)
	push_notification(app, text)
	return 0
}

@(private)
lua_chat_username :: proc(app: ^App, chat_id: i64) -> string {
	if chat_id == 0 do return ""
	ci := find_chat_by_id(app.chats, chat_id)
	if ci == nil do return ""
	if ci.user_id > 0 {
		if user, ok := app.users[ci.user_id]; ok {
			return user.username
		}
	}
	return ""
}

@(private)
lua_chat_display_name :: proc(app: ^App, chat_id: i64) -> string {
	if chat_id == 0 do return ""
	ci := find_chat_by_id(app.chats, chat_id)
	if ci == nil do return ""
	if ci.user_id > 0 {
		if user, ok := app.users[ci.user_id]; ok && user.display_name != "" {
			return user.display_name
		}
	}
	return ci.title
}

@(private)
lua_chat_id_arg :: proc(L: ^lua.State, app: ^App) -> i64 {
	context = app.lua.ctx
	chat_id := app.active_chat
	if lua.gettop(L) >= 1 && lua.type(L, 1) == .NUMBER {
		chat_id = i64(lua.tointeger(L, 1))
	}
	return chat_id
}

@(private)
lua_username :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	app := lua_app(L)
	context = app.lua.ctx
	chat_id := lua_chat_id_arg(L, app)
	lua_push_odin_string(L, lua_chat_username(app, chat_id))
	return 1
}

@(private)
lua_display_name :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	app := lua_app(L)
	context = app.lua.ctx
	chat_id := lua_chat_id_arg(L, app)
	lua_push_odin_string(L, lua_chat_display_name(app, chat_id))
	return 1
}

@(private)
lua_send_message :: proc "c" (L: ^lua.State) -> c.int {
	context = runtime.default_context()
	app := lua_app(L)
	context = app.lua.ctx
	nargs := lua.gettop(L)
	if nargs < 1 || lua.type(L, 1) != .STRING {
		return lua_raise(L, "send_message expects (text, [chat_id], [reply_to_message_id])")
	}
	text := lua_to_string_copy(L, 1)
	chat_id := app.active_chat
	if nargs >= 2 && lua.type(L, 2) == .NUMBER {
		chat_id = i64(lua.tointeger(L, 2))
	}
	reply_to_id: i64 = 0
	if nargs >= 3 && lua.type(L, 3) == .NUMBER {
		reply_to_id = i64(lua.tointeger(L, 3))
	}
	if chat_id == 0 {
		return lua_raise(L, "send_message: no active chat")
	}
	topic_id: i32 = 0
	if ci := find_chat_by_id(app.chats, chat_id); ci != nil {
		if chat_in_all_topics(ci) {
			return lua_raise(L, "send_message: select a topic before sending")
		}
		topic_id = ci.active_topic_id
	}
	if reply_to_id != 0 {
		tdlib.send(
			app.td,
			tdlib.send_message_with_reply(chat_id, text, reply_to_id, topic_id),
		)
	} else {
		tdlib.send(app.td, tdlib.send_message(chat_id, text, topic_id))
	}
	lua.pushboolean(L, true)
	return 1
}

@(private)
lua_config_register_api :: proc(app: ^App) {
	L := app.lua.state
	lua.createtable(L, 0, 0)
	main_idx := lua.gettop(L)

	// st.options / st.opt
	lua.createtable(L, 0, 0)
	options_idx := lua.gettop(L)
	lua_register_fn(L, options_idx, "set", lua_options_set, app)
	lua_register_fn(L, options_idx, "get", lua_options_get, app)
	lua.setfield(L, main_idx, "options")
	lua.pushvalue(L, options_idx)
	lua.setfield(L, main_idx, "opt")

	// st.keymap
	lua.createtable(L, 0, 0)
	keymap_idx := lua.gettop(L)
	lua_register_fn(L, keymap_idx, "set", lua_keymap_set, app)
	lua_register_fn(L, keymap_idx, "del", lua_keymap_del, app)
	lua.setfield(L, main_idx, "keymap")

	// st.action
	lua.createtable(L, 0, 0)
	action_idx := lua.gettop(L)
	lua_register_fn(L, action_idx, "create", lua_action_create, app)
	lua.setfield(L, main_idx, "action")

	// st.notify
	lua_register_fn(L, main_idx, "notify", lua_notify, app)

	// st.username / st.display_name / st.send_message
	lua_register_fn(L, main_idx, "username", lua_username, app)
	lua_register_fn(L, main_idx, "display_name", lua_display_name, app)
	lua_register_fn(L, main_idx, "send_message", lua_send_message, app)

	lua_push_odin_string(L, "0.1.0")
	lua.setfield(L, main_idx, "version")

	// global stogram + package.loaded["stogram"] for require("stogram")
	lua.pushvalue(L, main_idx)
	lua.setglobal(L, "stogram")
	lua.getglobal(L, "package")
	if lua.istable(L, -1) != false {
		lua.getfield(L, -1, "loaded")
		if lua.istable(L, -1) != false {
			lua.pushvalue(L, main_idx)
			lua.setfield(L, -2, "stogram")
		}
		lua.pop(L, 1) // loaded
	}
	lua.settop(L, 0)
}

lua_config_init :: proc(app: ^App) -> bool {
	if app.lua.state != nil do return true
	L := lua.L_newstate()
	if L == nil do return false
	lua.L_openlibs(L)
	app.lua.state = L
	app.lua.ctx = context
	lua_config_register_api(app)
	return true
}

lua_config_destroy :: proc(app: ^App) {
	if app.lua.state != nil {
		lua.close(app.lua.state)
		app.lua.state = nil
	}
}

// lua_config_load_file executes a Lua config file. Returns (true, "") on
// success or (false, error message) on syntax/runtime errors.
lua_config_load_file :: proc(app: ^App, path: string) -> (bool, string) {
	L := app.lua.state
	if L == nil do return false, "Lua state not initialized"
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	status := lua.L_loadfile(L, cpath)
	if status != lua.OK {
		msg := lua_to_string_copy(L, -1)
		lua.pop(L, 1)
		return false, msg
	}
	result := lua.pcall(L, 0, 0, 0)
	if result != c.int(lua.OK) {
		msg := lua_to_string_copy(L, -1)
		lua.pop(L, 1)
		return false, msg
	}
	return true, ""
}

lua_invoke_action :: proc(app: ^App, ref: u32, ctx: Action_Context) {
	L := app.lua.state
	if L == nil {
		push_notification(app, "Lua: no active state")
		return
	}
	lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(ref))
	if lua.type(L, -1) != .FUNCTION {
		lua.pop(L, 1)
		push_notification(app, "Lua action callback is missing")
		return
	}
	lua.createtable(L, 0, 10)
	tbl_idx := lua.gettop(L)
	lua_push_string_field(L, tbl_idx, "mode", mode_name_str(ctx.mode))
	lua_push_string_field(L, tbl_idx, "focus", focus_name_str(ctx.focus))
	lua.pushinteger(L, lua.Integer(ctx.stroke.key))
	lua.setfield(L, tbl_idx, "key")
	lua.pushboolean(L, b32(.SHIFT in ctx.stroke.mods))
	lua.setfield(L, tbl_idx, "shift")
	lua.pushboolean(L, b32(.CTRL in ctx.stroke.mods))
	lua.setfield(L, tbl_idx, "ctrl")
	lua.pushboolean(L, b32(.ALT in ctx.stroke.mods))
	lua.setfield(L, tbl_idx, "alt")
	lua.pushinteger(L, lua.Integer(ctx.chat_id))
	lua.setfield(L, tbl_idx, "chat_id")
	lua.pushinteger(L, lua.Integer(ctx.message_id))
	lua.setfield(L, tbl_idx, "message_id")

	result := lua.pcall(L, 1, 0, 0)
	if result != c.int(lua.OK) {
		msg := lua_to_string_copy(L, -1)
		lua.pop(L, 1)
		log.errorf("Lua action error: %s", msg)
		push_notification(app, fmt.tprintf("Lua action error: %s", msg))
	}
}
