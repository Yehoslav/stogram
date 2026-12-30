package main

import "core:strings"
import "core:testing"

import nc "notcurses"

@(private = "file")
topics_test_cleanup :: proc(app: ^App) {
	for n in app.notifications do delete(n.text)
	delete(app.notifications)
	delete(app.input_box.text)
	input_box_clear_reply_target(&app.input_box)
	action_registry_destroy(app)
	if app.lua.state != nil do lua_config_destroy(app)
	keybinds_destroy(&app.keybinds)
}

@(test)
forum_all_topics_blocks_compose_and_submit :: proc(t: ^testing.T) {
	app: App
	app.config = config_defaults()
	app.theme = stoogram_theme
	app.keybinds = default_keybinds()
	app.chats = make([dynamic]ChatInfo)
	defer {
		delete(app.chats)
		topics_test_cleanup(&app)
	}

	append(&app.chats, ChatInfo{id = 10, is_forum = true, active_topic_id = 0})
	app.active_idx = 0
	app.active_chat = 10
	app.topics.loaded = true // avoid TDLib request when opening selector

	testing.expect(t, active_chat_in_all_topics(&app), "forum all-topics detected")
	testing.expect(t, !require_topic_for_send(&app), "send requires a concrete topic")
	testing.expect(t, app.topics.open, "topic selector opened for send")
	app.topics.open = false

	dispatch_action(&app, .StartInsert, .Normal, .Messages, KeyStroke{}, nc.NcInput{})
	testing.expect(t, !app.input_box.is_typing, "composer does not open in all topics")
	testing.expect(t, app.topics.open, "insert mode opens topic selector")
	app.topics.open = false

	input_box_add_text(&app.input_box, "hello")
	app.input_box.is_typing = true
	app.input_box.chat_id = app.active_chat
	input_submit(&app, .Insert)
	testing.expect(t, app.input_box.is_typing, "draft stays open after rejected send")
	testing.expect(t, app.topics.open, "submit in all topics opens topic selector")
	text := input_box_text(&app.input_box)
	defer delete(text)
	testing.expect_value(t, text, "hello")
	app.topics.open = false

	app.chats[0].active_topic_id = 5
	testing.expect(t, !active_chat_in_all_topics(&app), "concrete topic allows sending")
	testing.expect(t, require_topic_for_send(&app), "send allowed inside a topic")
}

@(test)
jump_to_message_topic_binding_and_validation :: proc(t: ^testing.T) {
	app: App
	app.config = config_defaults()
	app.theme = stoogram_theme
	app.keybinds = default_keybinds()
	app.chats = make([dynamic]ChatInfo)
	defer {
		delete(app.chats)
		topics_test_cleanup(&app)
	}

	append(&app.chats, ChatInfo{id = 10, is_forum = false})
	app.active_idx = 0
	app.active_chat = 10

	kb := keymap_for(&app.keybinds, .Normal, .Messages)
	ref, kind := match_chord(kb, []KeyStroke{{key = 't', mods = M_SHIFT}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, ref, Action_Ref(Action.JumpToMessageTopic))
	testing.expect_value(t, action_ref_name(&app, ref), "jump_to_message_topic")

	dispatch_action(&app, .JumpToMessageTopic, .Normal, .Messages, KeyStroke{}, nc.NcInput{})
	have_no_topics := false
	for n in app.notifications {
		if strings.contains(n.text, "no topics") do have_no_topics = true
	}
	testing.expect(t, have_no_topics, "non-forum chat reports no topics")
}
