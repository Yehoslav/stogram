package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import nc "notcurses"

@(private = "file")
lua_test_cleanup :: proc(app: ^App) {
	for n in app.notifications do delete(n.text)
	delete(app.notifications)
	action_registry_destroy(app)
	lua_config_destroy(app)
	keybinds_destroy(&app.keybinds)
}

@(private = "file")
lua_write_temp_config :: proc(app: ^App, source: string) -> string {
	tmp := os.get_env("TMPDIR", context.temp_allocator)
	if len(tmp) == 0 do tmp = "/tmp"
	path := fmt.tprintf("%s/stogram_cfg_test_%x.lua", tmp, cast(uintptr)app)
	_ = os.remove(path)
	_ = os.write_entire_file(path, source)
	return path
}

@(test)
cli_parses_config_and_terminal_color_flags :: proc(t: ^testing.T) {
	opts := parse_cli_args({"--terminal-colors", "--config", "test.lua", "--busy"})
	testing.expect(t, opts.terminal_colors)
	testing.expect(t, opts.busy_open)
	testing.expect(t, opts.config_explicit)
	testing.expect_value(t, opts.config_path, "test.lua")
	testing.expect(t, !opts.config_missing_value)

	opts = parse_cli_args({"--config=other.lua"})
	testing.expect(t, opts.config_explicit)
	testing.expect_value(t, opts.config_path, "other.lua")
	testing.expect(t, !opts.busy_open)
	testing.expect(t, !opts.terminal_colors)

	opts = parse_cli_args({"--config"})
	testing.expect(t, opts.config_missing_value)
}

@(test)
lua_config_applies_options_keymaps_and_actions :: proc(t: ^testing.T) {
	app: App
	app.config = config_defaults()
	app.theme = stoogram_theme
	app.keybinds = default_keybinds()
	defer lua_test_cleanup(&app)

	testing.expect(t, lua_config_init(&app), "lua initialized")
	path := lua_write_temp_config(
		&app,
		`local st = require("stogram")
st.options.set("theme.mode", "terminal")
st.notify("from-config")
st.action.create("lua_custom", function(ctx)
    st.notify("custom:" .. tostring(ctx.chat_id) .. ":" .. tostring(ctx.key))
end, { description = "lua custom action" })
st.keymap.set("normal", "messages", "<C-r>", "lua_custom")
`,
	)
	defer _ = os.remove(path)

	testing.expect(t, config_load_file(&app, path), "config loaded")
	testing.expect_value(t, app.config.theme_mode, Theme_Mode.Terminal)
	testing.expect_value(t, app.theme.accent.mode, Alpha_Mode.Palette)
	user_ref, user_ok := action_ref_from_name(&app, "lua_custom")
	testing.expect(t, user_ok)
	testing.expect_value(t, action_ref_description(&app, user_ref), "lua custom action")

	kb := keymap_for(&app.keybinds, .Normal, .Messages)
	ref, kind := match_chord(kb, []KeyStroke{{key = 'r', mods = M_CTRL}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action_ref_name(&app, ref), "lua_custom")
	dispatch_action_ref(
		&app,
		ref,
		.Normal,
		.Messages,
		KeyStroke{key = 'r', mods = M_CTRL},
		nc.NcInput{},
	)

	have_from_config := false
	have_custom := false
	for n in app.notifications {
		if strings.contains(n.text, "from-config") do have_from_config = true
		if strings.contains(n.text, "custom:0:") do have_custom = true
	}
	testing.expect(t, have_from_config, "st.notify reached app notifications")
	testing.expect(t, have_custom, "Lua action callback ran with context")
}

@(test)
lua_config_error_rolls_back_partial_changes :: proc(t: ^testing.T) {
	app: App
	app.config = config_defaults()
	app.theme = stoogram_theme
	app.keybinds = default_keybinds()
	defer lua_test_cleanup(&app)

	testing.expect(t, lua_config_init(&app), "lua initialized")
	path := lua_write_temp_config(
		&app,
		`local st = require("stogram")
st.options.set("theme.mode", "terminal")
st.keymap.set("normal", "messages", "<C-r>", "reply")
st.action.create("partial", function() end)
error("boom")
`,
	)
	defer _ = os.remove(path)

	testing.expect(t, !config_load_file(&app, path), "bad config rejected")
	testing.expect_value(t, app.config.theme_mode, Theme_Mode.Default)
	testing.expect_value(t, app.theme.accent.mode, Alpha_Mode.Opaque)
	testing.expect_value(t, len(app.actions.user), 0)

	kb := keymap_for(&app.keybinds, .Normal, .Messages)
	ref, kind := match_chord(kb, []KeyStroke{{key = 'r', mods = M_CTRL}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, ref, Action_Ref(.RefreshChatInfo))

	have_error := false
	for n in app.notifications {
		if strings.contains(n.text, "Config error") do have_error = true
	}
	testing.expect(t, have_error, "config error surfaced as notification")
}

@(test)
lua_example_config_is_valid :: proc(t: ^testing.T) {
	app: App
	app.config = config_defaults()
	app.theme = stoogram_theme
	app.keybinds = default_keybinds()
	defer lua_test_cleanup(&app)

	testing.expect(t, lua_config_init(&app), "lua initialized")
	testing.expect(t, config_load_file(&app, "examples/init.lua"), "example config loads")
	user_ref, ok := action_ref_from_name(&app, "send_gm")
	testing.expect(t, ok, "example action registered")
	testing.expect_value(t, action_ref_description(&app, user_ref), "send GM <name> to the active chat")

	report_ref, report_ok := action_ref_from_name(&app, "reply_report")
	testing.expect(t, report_ok, "example reply action registered")
	testing.expect_value(
		t,
		action_ref_description(&app, report_ref),
		"reply /report to the message under cursor",
	)
	kb := keymap_for(&app.keybinds, .Normal, .Messages)
	ref, kind := match_chord(kb, []KeyStroke{{key = 'r', mods = M_ALT}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action_ref_name(&app, ref), "reply_report")
}

@(test)
lua_send_message_accepts_reply_argument :: proc(t: ^testing.T) {
	app: App
	app.config = config_defaults()
	app.theme = stoogram_theme
	app.keybinds = default_keybinds()
	app.chats = make([dynamic]ChatInfo)
	defer {
		delete(app.chats)
		lua_test_cleanup(&app)
	}
	append(&app.chats, ChatInfo{id = 100})
	app.active_chat = 100
	app.active_idx = 0

	testing.expect(t, lua_config_init(&app), "lua initialized")
	path := lua_write_temp_config(
		&app,
		`local st = require("stogram")
st.action.create("try_reply", function(ctx)
    local ok, err = pcall(st.send_message, "/report", ctx.chat_id, 55)
    st.notify("reply:" .. tostring(ok) .. ":" .. tostring(err))
end)
st.keymap.set("normal", "messages", "<M-r>", "try_reply")
`,
	)
	defer _ = os.remove(path)
	testing.expect(t, config_load_file(&app, path), "config loaded")

	ref, ok := action_ref_from_name(&app, "try_reply")
	testing.expect(t, ok)
	dispatch_action_ref(&app, ref, .Normal, .Messages, KeyStroke{}, nc.NcInput{})
	have_ok := false
	for n in app.notifications {
		if strings.contains(n.text, "reply:true:") do have_ok = true
	}
	testing.expect(t, have_ok, "Lua send_message accepted reply_to_message_id")
}

@(test)
lua_username_exposes_chat_user_username :: proc(t: ^testing.T) {
	app: App
	app.config = config_defaults()
	app.theme = stoogram_theme
	app.keybinds = default_keybinds()
	app.users = make(map[i64]UserInfo)
	app.chats = make([dynamic]ChatInfo)
	defer {
		delete(app.chats)
		delete(app.users)
		lua_test_cleanup(&app)
	}
	append(&app.chats, ChatInfo{id = 100, user_id = 42, title = "Alice"})
	append(&app.chats, ChatInfo{id = 101, user_id = 43, title = "Bob Title"})
	app.users[42] = UserInfo{id = 42, username = "alice", display_name = "Alice"}
	app.users[43] = UserInfo{id = 43, display_name = "Bob Display"}
	app.active_chat = 100
	app.active_idx = 0

	testing.expect(t, lua_config_init(&app), "lua initialized")
	path := lua_write_temp_config(
		&app,
		`local st = require("stogram")
st.action.create("check_username", function(ctx)
    st.notify("user:" .. st.username(ctx.chat_id) .. ":" .. st.username(101))
    st.notify("display:" .. st.display_name(101))
end)
st.keymap.set("normal", "messages", "<M-g>", "check_username")
`,
	)
	defer _ = os.remove(path)
	testing.expect(t, config_load_file(&app, path), "config loaded")

	ref, ok := action_ref_from_name(&app, "check_username")
	testing.expect(t, ok)
	dispatch_action_ref(&app, ref, .Normal, .Messages, KeyStroke{}, nc.NcInput{})
	have_username := false
	have_display := false
	for n in app.notifications {
		if strings.contains(n.text, "user:alice:") do have_username = true
		if strings.contains(n.text, "display:Bob Display") do have_display = true
	}
	testing.expect(t, have_username, "st.username returned chat user's @handle and empty for none")
	testing.expect(t, have_display, "st.display_name fell back to the user's display name")
}

@(test)
lua_send_message_rejects_forum_all_topics :: proc(t: ^testing.T) {
	app: App
	app.config = config_defaults()
	app.theme = stoogram_theme
	app.keybinds = default_keybinds()
	app.chats = make([dynamic]ChatInfo)
	defer {
		delete(app.chats)
		lua_test_cleanup(&app)
	}
	append(&app.chats, ChatInfo{id = 100, is_forum = true, active_topic_id = 0})
	app.active_chat = 100
	app.active_idx = 0

	testing.expect(t, lua_config_init(&app), "lua initialized")
	path := lua_write_temp_config(
		&app,
		`local st = require("stogram")
st.action.create("try_send", function(ctx)
    local ok, err = pcall(st.send_message, "GM", ctx.chat_id)
    st.notify("send:" .. tostring(ok) .. ":" .. tostring(err))
end)
st.keymap.set("normal", "messages", "<M-g>", "try_send")
`,
	)
	defer _ = os.remove(path)
	testing.expect(t, config_load_file(&app, path), "config loaded")

	ref, ok := action_ref_from_name(&app, "try_send")
	testing.expect(t, ok)
	dispatch_action_ref(&app, ref, .Normal, .Messages, KeyStroke{}, nc.NcInput{})
	have_error := false
	for n in app.notifications {
		if strings.contains(n.text, "select a topic before sending") do have_error = true
	}
	testing.expect(t, have_error, "Lua send_message rejected in all topics")
}
