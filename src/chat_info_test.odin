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
