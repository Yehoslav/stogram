package main

import "core:fmt"
import "core:strings"

import nc "notcurses"

// Runtime action reference: built-in Action enum || a registered user action.
// Keymaps, future commands/autocmds and Lua bindings all resolve through this
// single dispatcher seam.
User_Action_ID :: distinct u32

Native_Action_Proc :: proc(app: ^App, ctx: Action_Context)

Action_Ref :: union {
	Action,
	User_Action_ID,
}

Action_Context :: struct {
	mode:       Mode,
	focus:      FocusPane,
	stroke:     KeyStroke,
	chat_id:    i64,
	message_id: i64,
}

User_Action :: struct {
	name:        string, // owned
	description: string, // owned
	native:      Native_Action_Proc,
	lua_ref:     u32, // future: Lua registry reference; 0 = none
}

Action_Registry :: struct {
	user:  [dynamic]User_Action,
	depth: int, // reentrancy guard for user actions
}

action_registry_destroy :: proc(app: ^App) {
	for &a in app.actions.user {
		delete(a.name)
		delete(a.description)
	}
	delete(app.actions.user)
	app.actions.user = nil
	app.actions.depth = 0
}

make_action_context :: proc(app: ^App, mode: Mode, focus: FocusPane, stroke: KeyStroke) -> Action_Context {
	ctx := Action_Context{mode = mode, focus = focus, stroke = stroke, chat_id = app.active_chat}
	if app.active_idx >= 0 && app.active_idx < len(app.chats) {
		ci := &app.chats[app.active_idx]
		if count(&ci.messages) > 0 {
			ctx.chat_id = ci.id
			ctx.message_id = get(&ci.messages, get_cursor_idx(ci)).id
		}
	}
	return ctx
}

// register_user_action adds a named callback action (native handler now; the
// same entry will hold a Lua registry ref once Lua is embedded).
register_user_action :: proc(
	app: ^App,
	name: string,
	description: string,
	native: Native_Action_Proc,
) -> (Action_Ref, bool) {
	if len(name) == 0 || name == "none" {
		return Action_Ref{}, false
	}
	if _, exists := action_from_name(name); exists {
		return Action_Ref{}, false
	}
	for a in app.actions.user {
		if a.name == name {
			return Action_Ref{}, false
		}
	}
	append(
		&app.actions.user,
		User_Action {
			name        = strings.clone(name),
			description = strings.clone(description),
			native      = native,
		},
	)
	return User_Action_ID(len(app.actions.user)), true
}

user_action_get :: proc(app: ^App, id: User_Action_ID) -> ^User_Action {
	idx := int(id) - 1
	if idx < 0 || idx >= len(app.actions.user) {
		return nil
	}
	return &app.actions.user[idx]
}

action_ref_from_name :: proc(app: ^App, name: string) -> (Action_Ref, bool) {
	if a, ok := action_from_name(name); ok {
		return a, true
	}
	for &a, i in app.actions.user {
		if a.name == name {
			return User_Action_ID(i + 1), true
		}
	}
	return Action_Ref{}, false
}

action_ref_name :: proc(app: ^App, ref: Action_Ref) -> string {
	switch v in ref {
	case Action:
		return action_name(v)
	case User_Action_ID:
		if a := user_action_get(app, v); a != nil {
			return a.name
		}
	}
	return ""
}

action_ref_description :: proc(app: ^App, ref: Action_Ref) -> string {
	switch v in ref {
	case Action:
		return action_description(v)
	case User_Action_ID:
		if a := user_action_get(app, v); a != nil {
			return a.description
		}
	}
	return ""
}

// dispatch_action_ref is the single runtime action dispatch boundary.
dispatch_action_ref :: proc(
	app: ^App,
	ref: Action_Ref,
	mode: Mode,
	focus: FocusPane,
	stroke: KeyStroke,
	ni: nc.NcInput,
) {
	switch v in ref {
	case Action:
		dispatch_action(app, v, mode, focus, stroke, ni)
	case User_Action_ID:
		a := user_action_get(app, v)
		if a == nil {
			push_notification(app, fmt.tprintf("Unknown action %v", u32(v)))
			return
		}
		if app.actions.depth >= 8 {
			push_notification(app, "Action recursion limit reached")
			return
		}
		ctx := make_action_context(app, mode, focus, stroke)
		if a.native != nil {
			app.actions.depth += 1
			defer app.actions.depth -= 1
			a.native(app, ctx)
		} else if a.lua_ref != 0 {
			// Future Lua callback dispatch plugs in here through pcall.
			push_notification(app, fmt.tprintf("Lua action '%s' unavailable", a.name))
		}
	}
}
