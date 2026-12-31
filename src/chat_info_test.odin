package main

import "core:encoding/json"
import "core:strings"
import "core:testing"

import "tdlib"
import tui "tui_layout"

@(test)
chat_list_marker_prefers_mentions :: proc(t: ^testing.T) {
	ci: ChatInfo
	ci.unread_count = 2
	testing.expect_value(t, chat_list_marker(&ci), "+")
	ci.unread_mention_count = 1
	testing.expect_value(t, chat_list_marker(&ci), "@")
	ci.unread_count = 0
	ci.unread_mention_count = 0
	testing.expect_value(t, chat_list_marker(&ci), " ")
	ci.unread_mention_count = 1
	testing.expect_value(t, chat_list_marker(&ci), "@")
}

@(test)
read_all_chat_mentions_request_is_built :: proc(t: ^testing.T) {
	req := tdlib.read_all_chat_mentions(123)
	testing.expect_value(t, req.type_, "readAllChatMentions")
	testing.expect_value(t, req.chat_id, i64(123))
}

@(test)
chat_info_helpers_resolve_kind_and_username :: proc(t: ^testing.T) {
	app: App
	app.users = make(map[i64]UserInfo)
	app.supergroups = make(map[i64]Supergroup_Info)
	defer {
		for _, sg in app.supergroups do delete(sg.username)
		delete(app.supergroups)
		delete(app.users)
	}
	app.users[1] = UserInfo{id = 1, username = "alice", display_name = "Alice"}
	app.supergroups[42] = Supergroup_Info {
		known          = true,
		is_forum       = true,
		has_forum_tabs = true,
		username       = strings.clone("groupname"),
	}

	private := ChatInfo{id = 100, user_id = 1}
	testing.expect_value(t, chat_info_kind(&app, &private), "Private chat")
	testing.expect_value(t, chat_info_username(&app, &private), "alice")

	forum := ChatInfo{id = 101, supergroup_id = 42, is_forum = true}
	testing.expect_value(t, chat_info_kind(&app, &forum), "Forum · Tabs")
	testing.expect_value(t, chat_info_username(&app, &forum), "groupname")

	channel := ChatInfo{id = 102, supergroup_id = 43, is_channel = true}
	testing.expect_value(t, chat_info_kind(&app, &channel), "Channel")

	basic := ChatInfo{id = 103, basic_group_id = 7}
	testing.expect_value(t, chat_info_kind(&app, &basic), "Basic group")
}

@(test)
parse_reactions_formats_counts_and_chosen_state :: proc(t: ^testing.T) {
	src := `{"reactions":{"@type":"messageReactions","reactions":[{"@type":"messageReaction","type":{"@type":"reactionTypeEmoji","emoji":"👍"},"total_count":2,"is_chosen":true},{"@type":"messageReaction","type":{"@type":"reactionTypeEmoji","emoji":"❤"},"total_count":1,"is_chosen":false}]}}`
	val, _ := json.parse(transmute([]byte)src)
	defer json.destroy_value(val)
	text, chosen := parse_message_reactions(val.(json.Object))
	testing.expect_value(t, text, "👍 2  ❤ 1")
	testing.expect(t, chosen, "chosen reaction tracked")
}

@(test)
parse_forward_origin_resolves_user_and_channel :: proc(t: ^testing.T) {
	app: App
	app.users = make(map[i64]UserInfo)
	app.chats = make([dynamic]ChatInfo)
	defer {
		delete(app.users)
		for &c in app.chats do destroy_chat(&c)
		delete(app.chats)
	}
	app.users[7] = UserInfo{id = 7, display_name = "Alice", username = "alice"}
	append(&app.chats, ChatInfo{id = 42, title = strings.clone("News")})

	user_src := `{"@type":"messageOriginUser","sender_user_id":7}`
	user_val, _ := json.parse(transmute([]byte)user_src)
	defer json.destroy_value(user_val)
	name, chat_id, user_id, message_id, author := parse_message_forward_origin(
		&app,
		user_val.(json.Object),
	)
	testing.expect_value(t, name, "Alice")
	testing.expect_value(t, chat_id, i64(0))
	testing.expect_value(t, user_id, i64(7))
	testing.expect_value(t, message_id, i64(0))
	testing.expect_value(t, author, "")

	channel_src := `{"@type":"messageOriginChannel","chat_id":42,"message_id":77,"author_signature":"Editor"}`
	channel_val, _ := json.parse(transmute([]byte)channel_src)
	defer json.destroy_value(channel_val)
	name, chat_id, user_id, message_id, author = parse_message_forward_origin(
		&app,
		channel_val.(json.Object),
	)
	testing.expect_value(t, name, "News")
	testing.expect_value(t, chat_id, i64(42))
	testing.expect_value(t, user_id, i64(0))
	testing.expect_value(t, message_id, i64(77))
	testing.expect_value(t, author, "Editor")
}

@(test)
chat_json_and_full_info_parse_details :: proc(t: ^testing.T) {
	app: App
	app.active_idx = -1
	app.chats = make([dynamic]ChatInfo)
	app.hidden_chats = make([dynamic]ChatInfo)
	app.supergroups = make(map[i64]Supergroup_Info)
	app.basic_groups = make(map[i64]Basic_Group_Info)
	defer {
		for &c in app.chats do destroy_chat(&c)
		delete(app.chats)
		for &c in app.hidden_chats do destroy_chat(&c)
		delete(app.hidden_chats)
		for _, sg in app.supergroups {
			delete(sg.username)
			delete(sg.description)
		}
		delete(app.supergroups)
		for _, bg in app.basic_groups do delete(bg.description)
		delete(app.basic_groups)
	}

	chat_src := `{"@type":"chat","id":200,"title":"Group","type":{"@type":"chatTypeBasicGroup","basic_group_id":77},"unread_count":4,"unread_mention_count":2,"unread_reaction_count":1}`
	chat_val, _ := json.parse(transmute([]byte)chat_src)
	defer json.destroy_value(chat_val)
	add_chat_from_json(&app, chat_val.(json.Object))
	testing.expect_value(t, len(app.chats), 1)
	testing.expect_value(t, app.chats[0].basic_group_id, i64(77))
	testing.expect_value(t, app.chats[0].unread_mention_count, i64(2))
	testing.expect_value(t, app.chats[0].unread_reaction_count, i64(1))

	sg_src := `{"@type":"supergroupFullInfo","description":"About this group","member_count":123,"administrator_count":4,"slow_mode_delay":10,"linked_chat_id":999,"can_get_members":true}`
	sg_val, _ := json.parse(transmute([]byte)sg_src)
	defer json.destroy_value(sg_val)
	update_supergroup_full_info_from_json(&app, 42, sg_val.(json.Object))
	testing.expect_value(t, app.supergroups[42].description, "About this group")
	testing.expect_value(t, app.supergroups[42].member_count, i64(123))
	testing.expect_value(t, app.supergroups[42].administrator_count, i64(4))
	testing.expect_value(t, app.supergroups[42].slow_mode_delay, i64(10))
	testing.expect_value(t, app.supergroups[42].linked_chat_id, i64(999))
	testing.expect(t, app.supergroups[42].full_known, "supergroup full info marked known")

	bg_src := `{"@type":"basicGroupFullInfo","description":"Basic about","creator_user_id":5,"members":[{},{},{}]}`
	bg_val, _ := json.parse(transmute([]byte)bg_src)
	defer json.destroy_value(bg_val)
	update_basic_group_full_info_from_json(&app, 77, bg_val.(json.Object))
	testing.expect_value(t, app.basic_groups[77].description, "Basic about")
	testing.expect_value(t, app.basic_groups[77].member_count, i64(3))
	testing.expect_value(t, app.basic_groups[77].creator_user_id, i64(5))
	testing.expect(t, app.basic_groups[77].full_known, "basic group full info marked known")
}

@(test)
open_chat_at_message_shows_hidden_source_chat :: proc(t: ^testing.T) {
	app: App
	app.chats = make([dynamic]ChatInfo)
	app.hidden_chats = make([dynamic]ChatInfo)
	defer {
		for &c in app.chats do destroy_chat(&c)
		delete(app.chats)
		for &c in app.hidden_chats do destroy_chat(&c)
		delete(app.hidden_chats)
	}
	one := ChatInfo{id = 1, title = strings.clone("One"), order = 100, loaded = true}
	two := ChatInfo{id = 2, title = strings.clone("Two"), order = 50, loaded = true}
	source := ChatInfo{id = 3, title = strings.clone("Normie Pipeline"), loaded = true}
	append(&app.chats, one, two)
	append(&app.hidden_chats, source)
	app.active_idx = 0
	app.active_chat = 1
	app.chat_sel = 0

	testing.expect(t, open_chat_at_message(&app, 3, 0), "source chat opened")
	testing.expect_value(t, app.active_chat, i64(3))
	testing.expect_value(t, app.chats[app.active_idx].id, i64(3))
	testing.expect_value(t, app.chat_sel, app.active_idx)
}

@(test)
get_chat_response_keeps_active_forward_source_visible :: proc(t: ^testing.T) {
	app: App
	app.chats = make([dynamic]ChatInfo)
	app.hidden_chats = make([dynamic]ChatInfo)
	defer {
		for &c in app.chats do destroy_chat(&c)
		delete(app.chats)
		for &c in app.hidden_chats do destroy_chat(&c)
		delete(app.hidden_chats)
	}
	one := ChatInfo{id = 1, title = strings.clone("One"), order = 100, loaded = true}
	two := ChatInfo{id = 2, title = strings.clone("Two"), order = 50, loaded = true}
	source := ChatInfo{id = 3, title = strings.clone("Normie Pipeline"), loaded = true}
	append(&app.chats, one, two)
	append(&app.hidden_chats, source)
	app.active_idx = 0
	app.active_chat = 1
	app.chat_sel = 0

	testing.expect(t, open_chat_at_message(&app, 3, 0), "source chat opened")
	testing.expect_value(t, app.active_chat, i64(3))

	// A getChat response for a chat outside the active folder carries an empty
	// positions array; it must not hide the source chat we're viewing.
	chat_src := `{"@type":"chat","id":3,"title":"Normie Pipeline","type":{"@type":"chatTypeSupergroup","supergroup_id":3,"is_channel":true},"positions":[]}`
	val, _ := json.parse(transmute([]byte)chat_src)
	defer json.destroy_value(val)
	handle_update(&app, val.(json.Object))

	testing.expect_value(t, app.active_chat, i64(3))
	testing.expect_value(t, app.chats[app.active_idx].id, i64(3))
	testing.expect(t, app.chats[app.active_idx].folder_retained, "active source retained")
	testing.expect(t, find_chat_by_id(app.chats, 3) != nil, "source remains visible")

	// updateNewChat-style refresh via add_chat_from_json must do the same.
	add_chat_from_json(&app, val.(json.Object))
	testing.expect_value(t, app.active_chat, i64(3))
	testing.expect_value(t, app.chats[app.active_idx].id, i64(3))
	testing.expect(t, find_chat_by_id(app.chats, 3) != nil, "source still visible")
}

@(test)
forward_source_sits_beneath_anchor_and_previous_chat_toggles :: proc(t: ^testing.T) {
	app: App
	app.chats = make([dynamic]ChatInfo)
	app.hidden_chats = make([dynamic]ChatInfo)
	defer {
		for &c in app.chats do destroy_chat(&c)
		delete(app.chats)
		for &c in app.hidden_chats do destroy_chat(&c)
		delete(app.hidden_chats)
	}
	one := ChatInfo{id = 1, title = strings.clone("One"), order = 100, loaded = true}
	one.positions = make(map[i32]Chat_Position)
	one.positions[0] = Chat_Position{order = 100}
	two := ChatInfo{id = 2, title = strings.clone("Two"), order = 50, loaded = true}
	two.positions = make(map[i32]Chat_Position)
	two.positions[0] = Chat_Position{order = 50}
	source := ChatInfo{id = 3, title = strings.clone("Source"), loaded = true}
	append(&app.chats, one, two)
	append(&app.hidden_chats, source)
	app.active_idx = 0
	app.active_chat = 1
	app.chat_sel = 0

	testing.expect(
		t,
		open_chat_at_message(&app, 3, 0, after_chat_id = 1),
		"source chat opened",
	)
	testing.expect_value(t, len(app.chats), 3)
	testing.expect_value(t, app.chats[0].id, i64(1))
	testing.expect_value(t, app.chats[1].id, i64(3))
	testing.expect_value(t, app.chats[2].id, i64(2))
	testing.expect_value(t, app.active_chat, i64(3))
	testing.expect_value(t, app.previous_chat_id, i64(1))

	toggle_previous_chat(&app)
	testing.expect_value(t, app.active_chat, i64(1))
	testing.expect_value(t, app.previous_chat_id, i64(3))
	testing.expect(t, find_chat_by_id(app.chats, 3) == nil, "source hidden when left")

	toggle_previous_chat(&app)
	testing.expect_value(t, app.active_chat, i64(3))
	testing.expect_value(t, app.chats[1].id, i64(3))
	testing.expect_value(t, app.chats[2].id, i64(2))
}

@(test)
parse_message_info_keeps_own_chat_and_forward_source :: proc(t: ^testing.T) {
	app: App
	app.users = make(map[i64]UserInfo)
	app.chats = make([dynamic]ChatInfo)
	defer {
		delete(app.users)
		for &c in app.chats do destroy_chat(&c)
		delete(app.chats)
	}
	app.users[7] = UserInfo{id = 7, display_name = "Alice"}
	append(&app.chats, ChatInfo{id = 999, title = strings.clone("Source Channel")})
	msg_src := `{"@type":"message","id":55,"chat_id":100,"date":100,"is_outgoing":false,"sender_id":{"@type":"messageSenderUser","user_id":7},"content":{"@type":"messageText","text":{"@type":"formattedText","text":"hello"}},"forward_info":{"@type":"messageForwardInfo","origin":{"@type":"messageOriginChannel","chat_id":999,"message_id":77,"author_signature":"Editor"},"date":50}}`
	val, _ := json.parse(transmute([]byte)msg_src)
	defer json.destroy_value(val)
	info, ok := parse_message_info(&app, val.(json.Object))
	defer destroy_message(&info)
	testing.expect(t, ok, "message parsed")
	testing.expect_value(t, info.chat_id, i64(100))
	testing.expect(t, info.forwarded, "forwarded flag set")
	testing.expect_value(t, info.forward_from_chat_id, i64(999))
	testing.expect_value(t, info.forward_from_message_id, i64(77))
	testing.expect_value(t, info.forward_from_name, "Source Channel")
	testing.expect_value(t, info.forward_author, "Editor")
}

@(test)
chat_info_panel_uses_bordered_surface_layout :: proc(t: ^testing.T) {
	app: App
	defer tui.destroy(&app.ui)
	app.theme = stoogram_theme
	app.chats = make([dynamic]ChatInfo)
	app.supergroups = make(map[i64]Supergroup_Info)
	app.show_chat_info = true
	app.cached_root_width = 120
	app.cached_root_height = 40
	defer {
		for &c in app.chats do destroy_chat(&c)
		delete(app.chats)
		for _, sg in app.supergroups {
			delete(sg.username)
			delete(sg.description)
		}
		delete(app.supergroups)
	}
	append(
		&app.chats,
		ChatInfo {
			id = 1,
			title = strings.clone("Cozy Time"),
			supergroup_id = 42,
			is_forum = true,
		},
	)
	app.supergroups[42] = Supergroup_Info {
		known = true,
		is_forum = true,
		description = strings.clone("A friendly group"),
		member_count = 57,
	}
	app.active_idx = 0
	app.active_chat = 1

	tui.begin_frame(&app.ui, {0, 0, 120, 40})
	body_id: tui.UI_ID
	if tui.begin_box(&app.ui, "body", .Horizontal, tui.fill()) {
		body_id = tui.current_id(&app.ui)
		build_chat_info(&app)
	}
	tui.end_frame(&app.ui)
	tui.solve(&app.ui)

	panel_id := tui.ui_id("chat_info", body_id)
	panel_rect := tui.get_node_rect(&app.ui, panel_id)
	testing.expect_value(t, panel_rect.w, CHAT_INFO_WIDTH)
	testing.expect_value(t, panel_rect.h, 40)
	content_id := tui.ui_id("ci_content", panel_id)
	content_rect := tui.get_node_rect(&app.ui, content_id)
	testing.expect_value(t, content_rect.w, CHAT_INFO_WIDTH - 2)
	testing.expect(t, content_rect.h > 0, "panel content has a viewport")
}
