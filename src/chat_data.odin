package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:strings"

import "tdlib"

HistoryMode :: enum {
	Initial,
	Older,
	Newer,
	AroundReply,
}

HistoryRequest :: struct {
	token:      string,
	chat_id:    i64,
	mode:       HistoryMode,
	target_id:  i64,
	generation: u64,
	only_local: bool,
	topic_id:   i32,
}

Chat_Position :: struct {
	order:  i64,
	pinned: bool,
}

ChatInfo :: struct {
	id:                      i64,
	title:                   string,
	order:                   i64,
	pinned:                  bool,
	user_id:                 i64,
	basic_group_id:          i64,
	supergroup_id:           i64,
	is_channel:              bool,
	is_forum:                bool,
	active_topic_id:         i32,
	active_topic_title:      string,
	positions:               map[i32]Chat_Position,
	messages:                Msg_Window(MessageInfo),
	msg_cursor_id:           i64,
	msg_scroll:              int,
	msg_scroll_base:         int,
	recentre:                bool,
	autoscroll:              bool,
	loaded:                  bool,
	last_read_outbox_msg_id: i64,
	last_read_inbox_msg_id:  i64,
	unread_count:            i64,
	unread_mention_count:    i64,
	unread_reaction_count:   i64,
	top_loaded:              bool,
	bot_loaded:              bool,
	history_generation:      u64,
	selected:                map[i64]bool,
	new_msg_ids:             map[i64]bool,
	// While active in a folder, a chat is kept visible even if TDLib removes
	// its folder position (for example after it becomes read in the Unread
	// folder). It is removed when it ceases to be active.
	folder_retained:         bool,
	retained_folder_id:      i32,
	retained_order:          i64,
	retained_pinned:         bool,
	// Temporary chat-list placement used by `g f`: while this chat is visible,
	// sort it directly beneath the chat it was opened from.
	temporary_after_id:      i64,
	// Message viewport model/state (see message_view.odin). Per-chat so
	// switching chats never reuses another chat's anchor or layout.
	view:                    Message_View,
	view_height:             int,
	view_cursor_id:          i64,
	view_anchor_id:          i64,
	view_anchor_rel:         int,
}

MediaType :: enum {
	Text,
	Photo,
	Video,
	VideoNote,
	Audio,
	VoiceNote,
	Document,
	Animation,
	Location,
	Contact,
	Poll,
	Dice,
	Game,
	Sticker,
	Other,
}

MessageInfo :: struct {
	id:                i64,
	chat_id:           i64,
	sender_id:         i64,
	content:           string,
	date:              i64,
	outgoing:          bool,
	sender_is_user:    bool,
	reply_to_msg_id:   i64,
	media_type:        MediaType,
	file_id:                  i32,
	file_local_path:          string,
	thumbnail_file_id:    i32,
	thumbnail_local_path: string,
	prefer_thumbnail:     bool,
	file_name:                string,
	caption:                  string,
	pending:                  bool,
	edited:                 bool,
	forwarded:              bool,
	forward_from_name:      string,
	forward_from_chat_id:   i64,
	forward_from_user_id:   i64,
	forward_from_message_id: i64,
	forward_author:         string,
	reactions:              string,
	reaction_chosen:        bool,
	reply_to_content:       string,
	reply_to_sender:        string,
	expanded:               bool,
	topic_id:               i32,
	revision:               u64, // bumped on every height-affecting mutation
}

destroy_message :: proc(msg: ^MessageInfo) {
	delete(msg.content)
	delete(msg.file_local_path)
	delete(msg.thumbnail_local_path)
	delete(msg.file_name)
	delete(msg.caption)
	delete(msg.forward_from_name)
	delete(msg.forward_author)
	delete(msg.reactions)
	delete(msg.reply_to_content)
	delete(msg.reply_to_sender)
}

destroy_chat :: proc(chat: ^ChatInfo) {
	delete(chat.title)
	delete(chat.active_topic_title)
	delete(chat.positions)
	for i in 0 ..< count(&chat.messages) {
		destroy_message(get(&chat.messages, i))
	}
	window_free(&chat.messages)
	message_view_destroy(chat)
	delete(chat.selected)
	delete(chat.new_msg_ids)
}

// clear_chat_messages frees all messages and resets viewport state but
// preserves msg_cursor_id so the user can return to where they left off.
clear_chat_messages :: proc(ci: ^ChatInfo) {
	for i in 0 ..< count(&ci.messages) {
		destroy_message(get(&ci.messages, i))
	}
	window_clear(&ci.messages)
	message_view_clear(ci)
	ci.msg_scroll = 0
	ci.loaded = false
	ci.top_loaded = false
	ci.bot_loaded = false
	ci.history_generation += 1
	clear(&ci.selected)
	clear(&ci.new_msg_ids)
}

parse_chat_positions :: proc(
	chat: json.Object,
) -> (
	positions: map[i32]Chat_Position,
	has_position_data: bool,
) {
	positions = make(map[i32]Chat_Position)
	if arr, ok := tdlib.get_array(chat, "positions"); ok {
		has_position_data = true
		for val in arr {
			pos_obj, obj_ok := val.(json.Object)
			if !obj_ok do continue
			key, order, pinned, has_pinned, pos_ok := chat_position_entry_from_json(pos_obj)
			if !pos_ok do continue
			if order != 0 {
				if !has_pinned {
					if old, found := positions[key]; found {
						pinned = old.pinned
					}
				}
				positions[key] = Chat_Position{order = order, pinned = pinned}
			}
		}
		return
	}
	if order, ok := tdlib.get_int(chat, "order"); ok {
		has_position_data = true
		if order != 0 {
			pinned, _ := tdlib.get_bool(chat, "is_pinned")
			positions[0] = Chat_Position{order = order, pinned = pinned}
		}
		return
	}
	// Legacy payloads without positioning info are treated as main-list chats.
	positions[0] = Chat_Position{order = 0, pinned = false}
	return
}

chat_is_forum_from_json :: proc(chat: json.Object) -> (is_forum: bool, found: bool) {
	if v, ok := tdlib.get_bool(chat, "is_forum"); ok {return v, true}
	if v, ok := tdlib.get_bool(chat, "view_as_topics"); ok {return v, true}
	return false, false
}

@(private = "file")
parse_supergroup_username :: proc(sg: json.Object) -> string {
	if username, ok := tdlib.get_string(sg, "username"); ok && username != "" {
		return username
	}
	if usernames_obj, ok := tdlib.get_object(sg, "usernames"); ok {
		if arr, ok := tdlib.get_array(usernames_obj, "active_usernames"); ok {
			for val in arr {
				if username, is_str := val.(json.String); is_str && username != "" {
					return string(username)
				}
			}
		}
		if username, ok := tdlib.get_string(usernames_obj, "editable_username");
		   ok && username != "" {
			return username
		}
	}
	return ""
}

// request_supergroup_info_if_needed fetches the supergroup object for chats
// whose forum flag is not known yet. Chat.view_as_topics reflects the user's
// "View as topics" preference, not whether the supergroup is a forum (forums
// using the Tabs layout can have view_as_topics = false), so the authoritative
// is_forum flag comes from supergroup.
request_supergroup_info_if_needed :: proc(
	app: ^App,
	ci: ^ChatInfo,
	force: bool = false,
) {
	if ci.supergroup_id == 0 do return
	if app.supergroups == nil do app.supergroups = make(map[i64]Supergroup_Info)
	info := app.supergroups[ci.supergroup_id]
	if !force && (info.known || info.requested) do return
	info.requested = true
	app.supergroups[ci.supergroup_id] = info
	tdlib.send(
		app.td,
		tdlib.get_supergroup(
			ci.supergroup_id,
			fmt.tprintf("sg_%d", ci.supergroup_id),
		),
	)
}

request_supergroup_full_info_if_needed :: proc(
	app: ^App,
	ci: ^ChatInfo,
	force: bool = false,
) {
	if ci.supergroup_id == 0 do return
	if app.supergroups == nil do app.supergroups = make(map[i64]Supergroup_Info)
	info := app.supergroups[ci.supergroup_id]
	if !force && (info.full_known || info.full_requested) do return
	info.full_requested = true
	app.supergroups[ci.supergroup_id] = info
	tdlib.send(
		app.td,
		tdlib.get_supergroup_full_info(
			ci.supergroup_id,
			fmt.tprintf("sgfull_%d", ci.supergroup_id),
		),
	)
}

request_basic_group_info_if_needed :: proc(
	app: ^App,
	ci: ^ChatInfo,
	force: bool = false,
) {
	if ci.basic_group_id == 0 do return
	if app.basic_groups == nil do app.basic_groups = make(map[i64]Basic_Group_Info)
	info := app.basic_groups[ci.basic_group_id]
	if !force && (info.known || info.requested) do return
	info.requested = true
	app.basic_groups[ci.basic_group_id] = info
	tdlib.send(
		app.td,
		tdlib.get_basic_group(
			ci.basic_group_id,
			fmt.tprintf("bg_%d", ci.basic_group_id),
		),
	)
}

request_basic_group_full_info_if_needed :: proc(
	app: ^App,
	ci: ^ChatInfo,
	force: bool = false,
) {
	if ci.basic_group_id == 0 do return
	if app.basic_groups == nil do app.basic_groups = make(map[i64]Basic_Group_Info)
	info := app.basic_groups[ci.basic_group_id]
	if !force && (info.full_known || info.full_requested) do return
	info.full_requested = true
	app.basic_groups[ci.basic_group_id] = info
	tdlib.send(
		app.td,
		tdlib.get_basic_group_full_info(
			ci.basic_group_id,
			fmt.tprintf("bgfull_%d", ci.basic_group_id),
		),
	)
}

// request_chat_details_if_needed fetches basic/full group details for the
// chat-info panel. force is used by the refresh action.
request_chat_details_if_needed :: proc(
	app: ^App,
	ci: ^ChatInfo,
	force: bool = false,
) {
	if ci.supergroup_id != 0 {
		request_supergroup_info_if_needed(app, ci, force)
		request_supergroup_full_info_if_needed(app, ci, force)
	}
	if ci.basic_group_id != 0 {
		request_basic_group_info_if_needed(app, ci, force)
		request_basic_group_full_info_if_needed(app, ci, force)
	}
}

@(private = "file")
apply_supergroup_forum_flag :: proc(
	app: ^App,
	chats: ^[dynamic]ChatInfo,
	supergroup_id: i64,
	is_forum: bool,
) {
	for i in 0 ..< len(chats) {
		ci := &chats[i]
		if ci.supergroup_id != supergroup_id do continue
		was_forum := ci.is_forum
		ci.is_forum = is_forum
		if ci.id != app.active_chat || was_forum == is_forum do continue
		if is_forum {
			topics_on_chat_changed(app, ci)
		} else {
			topics_clear(app)
			ci.active_topic_id = 0
			delete(ci.active_topic_title)
			ci.active_topic_title = ""
		}
	}
}

update_supergroup_from_json :: proc(app: ^App, sg: json.Object) {
	id, ok := tdlib.get_int(sg, "id")
	if !ok || id == 0 do return
	is_forum, _ := tdlib.get_bool(sg, "is_forum")
	has_forum_tabs, _ := tdlib.get_bool(sg, "has_forum_tabs")
	if app.supergroups == nil do app.supergroups = make(map[i64]Supergroup_Info)
	info := app.supergroups[id]
	info.is_forum = is_forum
	info.has_forum_tabs = has_forum_tabs
	if member_count, ok := tdlib.get_int(sg, "member_count"); ok {
		info.member_count = member_count
	}
	if date, ok := tdlib.get_int(sg, "date"); ok do info.date = date
	username := parse_supergroup_username(sg)
	if username != "" {
		delete(info.username)
		info.username = strings.clone(username)
	}
	info.known = true
	info.requested = true
	app.supergroups[id] = info
	apply_supergroup_forum_flag(app, &app.chats, id, is_forum)
	apply_supergroup_forum_flag(app, &app.hidden_chats, id, is_forum)
}

update_supergroup_full_info_from_json :: proc(
	app: ^App,
	supergroup_id: i64,
	info_obj: json.Object,
) {
	if supergroup_id == 0 do return
	if app.supergroups == nil do app.supergroups = make(map[i64]Supergroup_Info)
	info := app.supergroups[supergroup_id]
	delete(info.description)
	if description, ok := tdlib.get_string(info_obj, "description"); ok {
		info.description = strings.clone(description)
	}
	if member_count, ok := tdlib.get_int(info_obj, "member_count");
	   ok && member_count > 0 {
		info.member_count = member_count
	}
	info.administrator_count, _ = tdlib.get_int(info_obj, "administrator_count")
	info.restricted_count, _ = tdlib.get_int(info_obj, "restricted_count")
	info.banned_count, _ = tdlib.get_int(info_obj, "banned_count")
	info.slow_mode_delay, _ = tdlib.get_int(info_obj, "slow_mode_delay")
	info.linked_chat_id, _ = tdlib.get_int(info_obj, "linked_chat_id")
	info.can_get_members, _ = tdlib.get_bool(info_obj, "can_get_members")
	info.has_hidden_members, _ = tdlib.get_bool(info_obj, "has_hidden_members")
	info.full_known = true
	info.full_requested = true
	app.supergroups[supergroup_id] = info
}

update_basic_group_from_json :: proc(app: ^App, bg: json.Object) {
	id, ok := tdlib.get_int(bg, "id")
	if !ok || id == 0 do return
	if app.basic_groups == nil do app.basic_groups = make(map[i64]Basic_Group_Info)
	info := app.basic_groups[id]
	if member_count, ok := tdlib.get_int(bg, "member_count"); ok {
		info.member_count = member_count
	}
	info.known = true
	info.requested = true
	app.basic_groups[id] = info
}

update_basic_group_full_info_from_json :: proc(
	app: ^App,
	basic_group_id: i64,
	info_obj: json.Object,
) {
	if basic_group_id == 0 do return
	if app.basic_groups == nil do app.basic_groups = make(map[i64]Basic_Group_Info)
	info := app.basic_groups[basic_group_id]
	delete(info.description)
	if description, ok := tdlib.get_string(info_obj, "description"); ok {
		info.description = strings.clone(description)
	}
	info.creator_user_id, _ = tdlib.get_int(info_obj, "creator_user_id")
	if arr, ok := tdlib.get_array(info_obj, "members"); ok && info.member_count == 0 {
		info.member_count = i64(len(arr))
	}
	info.full_known = true
	info.full_requested = true
	app.basic_groups[basic_group_id] = info
}

sync_chat_active_position :: proc(app: ^App, ci: ^ChatInfo) {
	if pos, ok := ci.positions[app.active_folder_id]; ok {
		ci.order = pos.order
		ci.pinned = pos.pinned
		if ci.folder_retained && ci.retained_folder_id == app.active_folder_id {
			ci.folder_retained = false
		}
	} else if ci.folder_retained &&
	   ci.retained_folder_id == app.active_folder_id &&
	   app.active_idx >= 0 &&
	   ci.id == app.active_chat {
		ci.order = ci.retained_order
		ci.pinned = ci.retained_pinned
	} else {
		ci.order = 0
		ci.pinned = false
	}
}

// replace_chat_positions swaps a chat's positions with a fresh snapshot from a
// TDLib chat object. If the currently active chat has no position in the active
// folder, retain it there (like set_chat_list_position does) so a metadata
// refresh such as a getChat response doesn't hide the open chat.
replace_chat_positions :: proc(
	app: ^App,
	ci: ^ChatInfo,
	positions: map[i32]Chat_Position,
	has_position_data: bool,
) {
	if !has_position_data {
		delete(positions)
		return
	}
	old_order := ci.order
	old_pinned := ci.pinned
	if old_pos, ok := ci.positions[app.active_folder_id]; ok {
		old_order = old_pos.order
		old_pinned = old_pos.pinned
	}
	active_here := app.active_idx >= 0 && ci.id == app.active_chat
	delete(ci.positions)
	ci.positions = positions
	if !active_here && app.active_folder_id in ci.positions {
		ci.temporary_after_id = 0
	}
	if active_here && !(app.active_folder_id in ci.positions) {
		ci.folder_retained = true
		ci.retained_folder_id = app.active_folder_id
		ci.retained_order = old_order
		ci.retained_pinned = old_pinned
	}
	sync_chat_active_position(app, ci)
}

// chat_in_active_folder reports whether a chat should currently be visible in
// the active folder: either TDLib has a position for it there, or it is the
// active chat retained after losing its folder position.
chat_in_active_folder :: proc(app: ^App, ci: ^ChatInfo) -> bool {
	if app.active_folder_id in ci.positions {
		return true
	}
	return ci.folder_retained &&
		ci.retained_folder_id == app.active_folder_id &&
		app.active_idx >= 0 &&
		ci.id == app.active_chat
}

add_chat_from_json :: proc(app: ^App, chat: json.Object) {
	id, id_ok := tdlib.get_int(chat, "id")
	if !id_ok do return
	title, title_ok := tdlib.get_string(chat, "title")
	if !title_ok do return

	user_id: i64 = 0
	basic_group_id: i64 = 0
	supergroup_id: i64 = 0
	is_channel := false
	if type_obj, ok := tdlib.get_object(chat, "type"); ok {
		type_type, _ := tdlib.get_type(type_obj)
		if type_type == "chatTypePrivate" {
			user_id, _ = tdlib.get_int(type_obj, "user_id")
		} else if type_type == "chatTypeBasicGroup" {
			basic_group_id, _ = tdlib.get_int(type_obj, "basic_group_id")
		} else if type_type == "chatTypeSupergroup" {
			supergroup_id, _ = tdlib.get_int(type_obj, "supergroup_id")
			is_channel, _ = tdlib.get_bool(type_obj, "is_channel")
		}
	}

	positions, has_position_data := parse_chat_positions(chat)
	is_forum, has_forum_flag := chat_is_forum_from_json(chat)
	if supergroup_id != 0 && app.supergroups != nil {
		if info, ok := app.supergroups[supergroup_id]; ok && info.known {
			is_forum = info.is_forum
			has_forum_flag = true
		}
	}
	last_read_inbox, has_read_inbox := tdlib.get_int(chat, "last_read_inbox_message_id")
	last_read_outbox, has_read_outbox := tdlib.get_int(chat, "last_read_outbox_message_id")
	unread, has_unread := tdlib.get_int(chat, "unread_count")
	unread_mentions, has_unread_mentions := tdlib.get_int(chat, "unread_mention_count")
	unread_reactions, has_unread_reactions := tdlib.get_int(chat, "unread_reaction_count")

	if existing := find_chat_anywhere(app, id); existing != nil {
		delete(existing.title)
		existing.title = strings.clone(title)
		existing.user_id = user_id
		if basic_group_id != 0 do existing.basic_group_id = basic_group_id
		if supergroup_id != 0 {
			existing.supergroup_id = supergroup_id
			existing.is_channel = is_channel
		}
		if has_forum_flag do existing.is_forum = is_forum
		if has_read_inbox do existing.last_read_inbox_msg_id = last_read_inbox
		if has_read_outbox do existing.last_read_outbox_msg_id = last_read_outbox
		if has_unread do existing.unread_count = unread
		if has_unread_mentions do existing.unread_mention_count = unread_mentions
		if has_unread_reactions do existing.unread_reaction_count = unread_reactions
		replace_chat_positions(app, existing, positions, has_position_data)
		if existing.id != app.active_chat && app.active_folder_id in existing.positions {
			existing.temporary_after_id = 0
		}
		in_active := chat_in_active_folder(app, existing)
		in_visible := find_chat_by_id(app.chats, id) != nil
		if in_active {
			if in_visible {
				resort_chats(app)
			} else {
				show_chat(app, id)
			}
		} else if in_visible {
			hide_chat(app, id)
		}
		return
	}

	order: i64
	pinned: bool
	if pos, ok := positions[app.active_folder_id]; ok {
		order = pos.order
		pinned = pos.pinned
	}
	info := ChatInfo {
		id                      = id,
		title                   = strings.clone(title),
		order                   = order,
		pinned                  = pinned,
		user_id                 = user_id,
		basic_group_id          = basic_group_id,
		supergroup_id           = supergroup_id,
		is_channel              = is_channel,
		is_forum                = is_forum,
		positions               = positions,
		last_read_inbox_msg_id  = last_read_inbox,
		last_read_outbox_msg_id = last_read_outbox,
		unread_count            = unread,
		unread_mention_count    = unread_mentions,
		unread_reaction_count   = unread_reactions,
	}
	if app.active_folder_id in positions {
		append(&app.chats, info)
		resort_chats(app)
	} else {
		append(&app.hidden_chats, info)
	}
}

find_hidden_chat_by_id :: proc(chats: [dynamic]ChatInfo, id: i64) -> ^ChatInfo {
	for i in 0 ..< len(chats) {
		if chats[i].id == id {return &chats[i]}
	}
	return nil
}

// find_chat_anywhere finds a chat in the visible main list or among hidden
// chats kept only for metadata (for example forwarded message senders).
find_chat_anywhere :: proc(app: ^App, id: i64) -> ^ChatInfo {
	if ci := find_chat_by_id(app.chats, id); ci != nil {return ci}
	return find_hidden_chat_by_id(app.hidden_chats, id)
}

Chat_List_State :: struct {
	old_ids:      []i64,
	active_id:    i64,
	has_active:   bool,
	selected_id:  i64,
	has_selected: bool,
}

capture_chat_list_state :: proc(app: ^App) -> Chat_List_State {
	state: Chat_List_State
	state.old_ids = make([]i64, len(app.chats), context.temp_allocator)
	for c, i in app.chats do state.old_ids[i] = c.id
	if app.active_idx >= 0 && app.active_idx < len(app.chats) {
		state.has_active = true
		state.active_id = app.chats[app.active_idx].id
	}
	if app.chat_sel >= 0 && app.chat_sel < len(app.chats) {
		state.has_selected = true
		state.selected_id = app.chats[app.chat_sel].id
	}
	return state
}

restore_chat_list_state :: proc(app: ^App, state: Chat_List_State) {
	if len(app.chats) == 0 {
		app.active_idx = -1
		app.active_chat = 0
		app.chat_sel = 0
		clear(&app.chat_search.matches)
		return
	}

	if state.has_active {
		app.active_idx = -1
		for c, i in app.chats {
			if c.id == state.active_id {
				app.active_idx = i
				app.active_chat = state.active_id
				break
			}
		}
		if app.active_idx < 0 {
			app.active_chat = 0
		}
	}

	if state.has_selected {
		for c, i in app.chats {
			if c.id == state.selected_id {
				app.chat_sel = i
				break
			}
		}
	}
	app.chat_sel = clamp(app.chat_sel, 0, len(app.chats) - 1)

	// Remap incremental chat-search matches from old indices to new ones and
	// keep them in display order.
	s := &app.chat_search
	if len(s.matches) > 0 {
		for old_idx, k in s.matches {
			new_idx := -1
			if old_idx >= 0 && old_idx < len(state.old_ids) {
				for c, i in app.chats {
					if c.id == state.old_ids[old_idx] {
						new_idx = i
						break
					}
				}
			}
			s.matches[k] = new_idx
		}
		// Drop stale entries and restore ascending index order.
		w := 0
		for m in s.matches {
			if m >= 0 {
				s.matches[w] = m
				w += 1
			}
		}
		resize(&s.matches, w)
		for i := 1; i < len(s.matches); i += 1 {
			j := i
			for j > 0 && s.matches[j] < s.matches[j - 1] {
				s.matches[j], s.matches[j - 1] = s.matches[j - 1], s.matches[j]
				j -= 1
			}
		}
		if len(s.matches) == 0 {
			s.match_idx = 0
		} else {
			found := false
			for m, i in s.matches {
				if m == app.chat_sel {
					s.match_idx = i
					found = true
					break
				}
			}
			if !found do s.match_idx = clamp(s.match_idx, 0, len(s.matches) - 1)
		}
	}
}

// resort_chats re-sorts the chat list while preserving the identity of the
// active/selected chat and any chat-search matches.
resort_chats :: proc(app: ^App) {
	state := capture_chat_list_state(app)
	sort_chats(&app.chats)
	restore_chat_list_state(app, state)
}

// hide_chat removes a chat from the visible main chat list without discarding
// its metadata/history.
hide_chat :: proc(app: ^App, chat_id: i64) {
	for i in 0 ..< len(app.chats) {
		if app.chats[i].id == chat_id {
			state := capture_chat_list_state(app)
			info := app.chats[i]
			ordered_remove(&app.chats, i)
			if hidden := find_hidden_chat_by_id(app.hidden_chats, chat_id); hidden != nil {
				destroy_chat(hidden)
				hidden^ = info
			} else {
				append(&app.hidden_chats, info)
			}
			restore_chat_list_state(app, state)
			return
		}
	}
}

// show_chat moves a previously hidden chat back into the visible main chat
// list and re-sorts it into position.
show_chat :: proc(app: ^App, chat_id: i64) -> bool {
	for i in 0 ..< len(app.hidden_chats) {
		if app.hidden_chats[i].id == chat_id {
			state := capture_chat_list_state(app)
			info := app.hidden_chats[i]
			ordered_remove(&app.hidden_chats, i)
			append(&app.chats, info)
			sort_chats(&app.chats)
			restore_chat_list_state(app, state)
			return true
		}
	}
	return false
}

chat_list_key_from_json :: proc(list_obj: json.Object) -> (key: i32, ok: bool) {
	list_type, type_ok := tdlib.get_type(list_obj)
	if !type_ok do return
	switch list_type {
	case "chatListMain":
		return 0, true
	case "chatListArchive":
		return -1, true
	case "chatListFolder":
		fid, fid_ok := tdlib.get_int(list_obj, "chat_folder_id")
		if !fid_ok || fid <= 0 do return
		return i32(fid), true
	}
	return 0, false
}

chat_position_entry_from_json :: proc(
	position: json.Object,
) -> (
	key: i32,
	order: i64,
	pinned: bool,
	has_pinned: bool,
	ok: bool,
) {
	list_obj, list_ok := tdlib.get_object(position, "list")
	if !list_ok do return
	k, key_ok := chat_list_key_from_json(list_obj)
	if !key_ok do return
	key = k
	o, order_ok := tdlib.get_int(position, "order")
	if !order_ok do return
	order = o
	pin, pin_ok := tdlib.get_bool(position, "is_pinned")
	pinned = pin
	has_pinned = pin_ok
	return key, order, pinned, has_pinned, true
}

// set_chat_list_position applies a position update for one chat list and
// toggles visibility when the list is the currently active folder.
set_chat_list_position :: proc(
	app: ^App,
	chat_id: i64,
	list_key: i32,
	order: i64,
	pinned: bool,
	has_pinned: bool,
) {
	ci := find_chat_anywhere(app, chat_id)
	if ci == nil do return

	was_active_here :=
		app.active_idx >= 0 && app.active_chat == chat_id && app.active_folder_id == list_key
	old_pos, had_old_pos := ci.positions[list_key]
	pin := pinned
	if order == 0 {
		delete_key(&ci.positions, list_key)
		if was_active_here {
			// Keep the active chat visible in this folder until it is
			// inactivated, even though TDLib removed its folder position.
			if moved := find_chat_by_id(app.chats, chat_id); moved != nil {
				old_order := moved.order
				old_pinned := moved.pinned
				if had_old_pos {
					old_order = old_pos.order
					old_pinned = old_pos.pinned
				}
				moved.folder_retained = true
				moved.retained_folder_id = list_key
				moved.retained_order = old_order
				moved.retained_pinned = old_pinned
				moved.order = old_order
				moved.pinned = old_pinned
			}
			return
		}
	} else {
		if !has_pinned {
			if old, ok := ci.positions[list_key]; ok {
				pin = old.pinned
			}
		}
		if chat_id != app.active_chat && list_key == app.active_folder_id {
			ci.temporary_after_id = 0
		}
		ci.positions[list_key] = Chat_Position{order = order, pinned = pin}
		if ci.folder_retained && ci.retained_folder_id == list_key && list_key == app.active_folder_id {
			ci.folder_retained = false
		}
	}

	if list_key != app.active_folder_id do return

	in_visible := find_chat_by_id(app.chats, chat_id) != nil
	if order == 0 {
		if in_visible {
			// Refresh fields before moving it out of the visible list.
			if moved := find_chat_by_id(app.chats, chat_id); moved != nil {
				moved.order = 0
				moved.pinned = false
			}
			hide_chat(app, chat_id)
		}
		return
	}
	if moved := find_chat_anywhere(app, chat_id); moved != nil {
		moved.order = order
		if has_pinned {
			moved.pinned = pin
		} else if old, ok := moved.positions[list_key]; ok {
			moved.pinned = old.pinned
		}
	}
	if in_visible {
		resort_chats(app)
	} else {
		show_chat(app, chat_id)
	}
}

// set_chat_main_position applies a main-list position (compatibility wrapper).
set_chat_main_position :: proc(
	app: ^App,
	chat_id: i64,
	order: i64,
	pinned: bool,
	has_pinned: bool,
) {
	set_chat_list_position(app, chat_id, 0, order, pinned, has_pinned)
}

update_chat_list_membership :: proc(
	app: ^App,
	chat_id: i64,
	list_obj: json.Object,
	added: bool,
) {
	key, ok := chat_list_key_from_json(list_obj)
	if !ok do return
	ci := find_chat_anywhere(app, chat_id)
	if ci == nil do return
	if added {
		// Position updates carry the actual order; just ensure the chat is
		// retained in its known metadata.
		return
	}
	if app.active_idx >= 0 && app.active_chat == chat_id && app.active_folder_id == key {
		if moved := find_chat_by_id(app.chats, chat_id); moved != nil {
			moved.folder_retained = true
			moved.retained_folder_id = key
			moved.retained_order = moved.order
			moved.retained_pinned = moved.pinned
			delete_key(&ci.positions, key)
			return
		}
	}
	delete_key(&ci.positions, key)
	if key != app.active_folder_id do return
	if in_visible := find_chat_by_id(app.chats, chat_id); in_visible != nil {
		in_visible.order = 0
		in_visible.pinned = false
		hide_chat(app, chat_id)
	}
}

// is_main_chat_list_position reports whether position refers to the main chat
// list (ignoring archive and custom folder lists).
is_main_chat_list_position :: proc(position: json.Object) -> bool {
	list_obj, list_ok := tdlib.get_object(position, "list")
	if !list_ok do return false
	list_type, type_ok := tdlib.get_type(list_obj)
	return type_ok && list_type == "chatListMain"
}

// chat_position_from_json extracts the main-list order and pin state from a
// chatPosition object. ok is false for non-main-list positions or malformed
// objects.
chat_position_from_json :: proc(position: json.Object) -> (order: i64, pinned: bool, has_pinned: bool, ok: bool) {
	key, o, p, hp, entry_ok := chat_position_entry_from_json(position)
	if !entry_ok || key != 0 do return
	return o, p, hp, true
}

// chat_order_from_json extracts the main-list position from a chat object
// returned by updateNewChat. Newer TDLib versions expose positions as an array
// of chatPosition; fall back to a top-level order for older payloads.
chat_order_from_json :: proc(chat: json.Object) -> (order: i64, pinned: bool, found: bool) {
	if positions, arr_ok := tdlib.get_array(chat, "positions"); arr_ok {
		for pos_val in positions {
			pos_obj, obj_ok := pos_val.(json.Object)
			if !obj_ok do continue
			o, p, has_pinned, ok := chat_position_from_json(pos_obj)
			if !ok do continue
			return o, has_pinned && p, true
		}
		return 0, false, true
	}
	if o, ok := tdlib.get_int(chat, "order"); ok {
		p, _ := tdlib.get_bool(chat, "is_pinned")
		return o, p, true
	}
	return 0, false, false
}

// apply_chat_positions applies positions from updateChatLastMessage. Newer
// TDLib versions may send an empty list when list membership is tracked via
// updateChatAddedToList/updateChatPosition, so only explicit entries are
// applied here.
apply_chat_positions :: proc(app: ^App, chat_id: i64, positions: json.Array) {
	for pos_val in positions {
		pos_obj, obj_ok := pos_val.(json.Object)
		if !obj_ok do continue
		key, order, pinned, has_pinned, ok := chat_position_entry_from_json(pos_obj)
		if !ok do continue
		set_chat_list_position(app, chat_id, key, order, pinned, has_pinned)
	}
}

update_chat_position :: proc(app: ^App, chat_id: i64, position: json.Object) {
	key, order, pinned, has_pinned, ok := chat_position_entry_from_json(position)
	if !ok do return
	set_chat_list_position(app, chat_id, key, order, pinned, has_pinned)
}

send_history_request :: proc(
	app: ^App,
	chat_id: i64,
	limit: i32,
	from_message_id: i64,
	offset: i32,
	mode: HistoryMode,
	target_id: i64 = 0,
	only_local: bool = false,
) {
	app.next_history_token += 1
	token := fmt.aprintf("history-%d", app.next_history_token)
	ci := find_chat_by_id(app.chats, chat_id)
	if ci == nil {
		delete(token)
		return
	}
	topic_id := ci.active_topic_id
	use_only_local := only_local && topic_id == 0
	app.pending_history[token] = HistoryRequest {
		token      = token,
		chat_id    = chat_id,
		mode       = mode,
		target_id  = target_id,
		generation = ci.history_generation,
		only_local = use_only_local,
		topic_id   = topic_id,
	}
	log.infof(
		"History request token=%s chat=%d topic=%d mode=%v limit=%d from=%d offset=%d local=%v",
		token,
		chat_id,
		topic_id,
		mode,
		limit,
		from_message_id,
		offset,
		use_only_local,
	)
	if topic_id != 0 {
		tdlib.send(
			app.td,
			tdlib.get_forum_topic_history(
				chat_id,
				topic_id,
				limit,
				from_message_id,
				offset,
				token,
			),
		)
	} else {
		tdlib.send(
			app.td,
			tdlib.get_chat_history(
				chat_id,
				limit,
				from_message_id,
				offset,
				token,
				use_only_local,
			),
		)
	}
}

history_request_pending :: proc(app: ^App, chat_id: i64, mode: HistoryMode) -> bool {
	for _, request in app.pending_history {
		if request.chat_id == chat_id && request.mode == mode {
			return true
		}
	}
	return false
}

@(private = "file")
reaction_type_emoji :: proc(type_obj: json.Object) -> string {
	reaction_type, _ := tdlib.get_type(type_obj)
	switch reaction_type {
	case "reactionTypeEmoji":
		if emoji, ok := tdlib.get_string(type_obj, "emoji"); ok && emoji != "" {
			return emoji
		}
	case "reactionTypeCustomEmoji":
		return "◈"
	case "reactionTypePaid":
		return "⭐"
	}
	return "·"
}

// parse_message_reactions formats the reactions stored in a message's
// interaction_info object. Returns a temp-allocated string and whether the
// current user has chosen any of the reactions.
parse_message_reactions :: proc(interaction_obj: json.Object) -> (text: string, chosen: bool) {
	reactions_obj, ok := tdlib.get_object(interaction_obj, "reactions")
	if !ok do return
	arr, arr_ok := tdlib.get_array(reactions_obj, "reactions")
	if !arr_ok do return

	parts := make([dynamic]string, 0, len(arr), context.temp_allocator)
	for val in arr {
		reaction_obj, obj_ok := val.(json.Object)
		if !obj_ok do continue
		count, _ := tdlib.get_int(reaction_obj, "total_count")
		if count <= 0 do continue
		is_chosen, _ := tdlib.get_bool(reaction_obj, "is_chosen")
		if is_chosen do chosen = true
		emoji := "·"
		if type_obj, type_ok := tdlib.get_object(reaction_obj, "type"); type_ok {
			emoji = reaction_type_emoji(type_obj)
		}
		append(&parts, fmt.tprintf("%s %d", emoji, count))
	}
	if len(parts) > 0 {
		text = strings.join(parts[:], "  ", context.temp_allocator)
	}
	return
}

update_message_reactions_from_interaction :: proc(
	msg: ^MessageInfo,
	interaction_obj: json.Object,
) {
	text, chosen := parse_message_reactions(interaction_obj)
	delete(msg.reactions)
	msg.reactions = strings.clone(text)
	msg.reaction_chosen = chosen
}

parse_message_forward_origin :: proc(
	app: ^App,
	origin: json.Object,
) -> (
	name: string,
	chat_id: i64,
	user_id: i64,
	message_id: i64,
	author_signature: string,
) {
	origin_type, _ := tdlib.get_type(origin)
	switch origin_type {
	case "messageOriginUser", "messageForwardOriginUser":
		user_id, _ = tdlib.get_int(origin, "sender_user_id")
		if user_id == 0 do return
		if user, ok := app.users[user_id]; ok && user.display_name != "" {
			name = user.display_name
		} else {
			name = fmt.tprintf("User%d", user_id)
			tdlib.send(app.td, tdlib.get_user(user_id))
		}
	case "messageOriginChat", "messageForwardOriginChat":
		chat_id, _ = tdlib.get_int(origin, "sender_chat_id")
		if chat_id == 0 do chat_id, _ = tdlib.get_int(origin, "chat_id")
		author_signature, _ = tdlib.get_string(origin, "author_signature")
		if chat_id == 0 do return
		if c := find_chat_anywhere(app, chat_id); c != nil && c.title != "" {
			name = c.title
		} else {
			name = fmt.tprintf("Chat%d", chat_id)
			tdlib.send(app.td, tdlib.get_chat(chat_id))
		}
	case "messageOriginChannel", "messageForwardOriginChannel":
		chat_id, _ = tdlib.get_int(origin, "chat_id")
		message_id, _ = tdlib.get_int(origin, "message_id")
		author_signature, _ = tdlib.get_string(origin, "author_signature")
		if chat_id == 0 do return
		if c := find_chat_anywhere(app, chat_id); c != nil && c.title != "" {
			name = c.title
		} else {
			name = fmt.tprintf("Chat%d", chat_id)
			tdlib.send(app.td, tdlib.get_chat(chat_id))
		}
	case "messageOriginHiddenUser", "messageForwardOriginHiddenUser":
		name, _ = tdlib.get_string(origin, "sender_name")
		if name == "" do name = "Unknown"
	case "messageForwardOriginMessageImport":
		name, _ = tdlib.get_string(origin, "sender_name")
		if name == "" do name = "Unknown"
	}
	return
}

// parse_message_info extracts all fields from a TDLib message JSON object
// and returns a MessageInfo. It does NOT insert into any ChatInfo.
// Side effects: may trigger file downloads or user lookups via app.td.
parse_message_info :: proc(app: ^App, msg_obj: json.Object) -> (msg: MessageInfo, ok: bool) {
	chat_id, _ := tdlib.get_int(msg_obj, "chat_id")

	id, id_ok := tdlib.get_int(msg_obj, "id")
	if !id_ok do return

	date, _ := tdlib.get_int(msg_obj, "date")
	outgoing, _ := tdlib.get_bool(msg_obj, "is_outgoing")

	sender_id: i64 = 0
	sender_is_user := false
	if sid_obj, ok := tdlib.get_object(msg_obj, "sender_id"); ok {
		sid, _ := tdlib.get_int(sid_obj, "user_id")
		if sid != 0 {
			sender_id = sid
			sender_is_user = true
		} else {
			sid, _ = tdlib.get_int(sid_obj, "chat_id")
			sender_id = sid
			sender_is_user = false
		}
	}

	parsed: ParsedContent
	if content_obj, ok := tdlib.get_object(msg_obj, "content"); ok {
		parsed = parse_message_content(content_obj)
		if parsed.file_local_path == "" && parsed.file_id != 0 {
			tdlib.send(app.td, tdlib.download_file(parsed.file_id))
		}
		if parsed.thumbnail_local_path == "" && parsed.thumbnail_file_id != 0 {
			tdlib.send(app.td, tdlib.download_file(parsed.thumbnail_file_id))
		}
	}

	reply_to_msg_id: i64 = 0
	if reply_to_obj, ok := tdlib.get_object(msg_obj, "reply_to"); ok {
		reply_to_msg_id, _ = tdlib.get_int(reply_to_obj, "message_id")
	}

	edit_date, has_edit := tdlib.get_int(msg_obj, "edit_date")
	edited := has_edit && edit_date > 0

	topic_id: i32 = 0
	if topic_obj, ok := tdlib.get_object(msg_obj, "topic_id"); ok {
		topic_type, _ := tdlib.get_type(topic_obj)
		if topic_type == "messageTopicForum" {
			tid, _ := tdlib.get_int(topic_obj, "forum_topic_id")
			topic_id = i32(tid)
		}
	}

	forwarded := false
	forward_from_name := ""
	forward_from_chat_id: i64 = 0
	forward_from_user_id: i64 = 0
	forward_from_message_id: i64 = 0
	forward_author := ""
	if fwd_info, ok := tdlib.get_object(msg_obj, "forward_info"); ok {
		if origin, origin_ok := tdlib.get_object(fwd_info, "origin"); origin_ok {
			name, chat_id, user_id, message_id, author := parse_message_forward_origin(
				app,
				origin,
			)
			if name != "" || chat_id != 0 || user_id != 0 {
				forwarded = true
				forward_from_name = name
				forward_from_chat_id = chat_id
				forward_from_user_id = user_id
				forward_from_message_id = message_id
				forward_author = author
			}
		}
		if forward_from_chat_id == 0 && forward_from_message_id == 0 {
			if source, source_ok := tdlib.get_object(fwd_info, "source"); source_ok {
				forward_from_chat_id, _ = tdlib.get_int(source, "chat_id")
				forward_from_message_id, _ = tdlib.get_int(source, "message_id")
			}
		}
	} else if fwd_origin, origin_ok := tdlib.get_object(msg_obj, "forward_origin"); origin_ok {
		name, chat_id, user_id, message_id, author := parse_message_forward_origin(
			app,
			fwd_origin,
		)
		if name != "" || chat_id != 0 || user_id != 0 {
			forwarded = true
			forward_from_name = name
			forward_from_chat_id = chat_id
			forward_from_user_id = user_id
			forward_from_message_id = message_id
			forward_author = author
		}
	}

	reactions := ""
	reaction_chosen := false
	if interaction_obj, ok := tdlib.get_object(msg_obj, "interaction_info"); ok {
		reactions, reaction_chosen = parse_message_reactions(interaction_obj)
	}

	info := MessageInfo {
		id                = id,
		date              = date,
		chat_id           = chat_id,
		sender_id         = sender_id,
		sender_is_user    = sender_is_user,
		content           = strings.clone(parsed.content_str),
		media_type        = parsed.media_type,
		outgoing          = outgoing,
		reply_to_msg_id   = reply_to_msg_id,
		file_id                  = parsed.file_id,
		file_local_path          = strings.clone(parsed.file_local_path),
		thumbnail_file_id    = parsed.thumbnail_file_id,
		thumbnail_local_path = strings.clone(parsed.thumbnail_local_path),
		prefer_thumbnail     = parsed.prefer_thumbnail,
		file_name                = strings.clone(parsed.file_name),
		caption           = strings.clone(parsed.caption),
		pending           = id < 0,
		edited            = edited,
		forwarded         = forwarded,
		forward_from_name = strings.clone(forward_from_name),
		forward_from_chat_id = forward_from_chat_id,
		forward_from_user_id = forward_from_user_id,
		forward_from_message_id = forward_from_message_id,
		forward_author    = strings.clone(forward_author),
		reactions         = strings.clone(reactions),
		reaction_chosen   = reaction_chosen,
		topic_id          = topic_id,
		revision          = 1,
	}
	if info.sender_is_user && info.sender_id > 0 && !(info.sender_id in app.users) {
		tdlib.send(app.td, tdlib.get_user(info.sender_id))
	}
	return info, true
}

add_message_from_json :: proc(
	app: ^App,
	msg_obj: json.Object,
) -> (
	msg: MessageInfo,
	msg_idx: int,
	ok: bool,
) {
	chat_id, _ := tdlib.get_int(msg_obj, "chat_id")
	ci := find_chat_by_id(app.chats, chat_id)
	if ci == nil do return

	id, id_ok := tdlib.get_int(msg_obj, "id")
	if !id_ok do return

	// Dedup: skip if already in viewport
	if has_msg(&ci.messages, id) {return}

	// Only add to active chat's viewport if we're at the bottom
	if ci.id != app.active_chat || !ci.bot_loaded {return}

	info, info_ok := parse_message_info(app, msg_obj)
	if !info_ok do return
	if ci.active_topic_id != 0 && info.topic_id != ci.active_topic_id {
		destroy_message(&info)
		return
	}

	if !ci.autoscroll && !info.outgoing {
		ci.new_msg_ids[info.id] = true
	}
	viewport_prepend(ci, []MessageInfo{info})
	return info, 0, true
}

load_messages :: proc(app: ^App, obj: json.Object, request := HistoryRequest{}) {
	msg_type, _ := tdlib.get_type(obj)
	if msg_type != "messages" do return

	chat_id, chat_ok := tdlib.get_int(obj, "chat_id")
	if !chat_ok {chat_id = request.chat_id}
	ci := find_chat_by_id(app.chats, chat_id)
	if ci == nil do return
	if request.generation != ci.history_generation do return

	msgs_arr, arr_ok := tdlib.get_array(obj, "messages")
	if !arr_ok do return
	log.infof(
		"History response token=%s chat=%d mode=%v messages=%d existing=%d",
		request.token,
		chat_id,
		request.mode,
		len(msgs_arr),
		count(&ci.messages),
	)

	// Parse TDLib JSON into MessageInfo values. History fill requests
	// (.Older/.Newer) can echo messages already in the window; skip those
	// before parsing so they don't allocate/lose strings and so an all-known
	// response is correctly treated as reaching the boundary.
	skip_existing := request.mode == .Older || request.mode == .Newer
	new_msgs := make([dynamic]MessageInfo, context.temp_allocator)
	for msg_val in msgs_arr {
		msg_obj, obj_ok := msg_val.(json.Object)
		if !obj_ok do continue
		if skip_existing {
			if id, id_ok := tdlib.get_int(msg_obj, "id"); id_ok && has_msg(&ci.messages, id) {
				continue
			}
		}
		msg, msg_ok := parse_message_info(app, msg_obj)
		if msg_ok {
			append(&new_msgs, msg)
		}
	}
	log.infof(
		"History viewport token=%s chat=%d total=%d new_candidates=%d",
		request.token,
		chat_id,
		count(&ci.messages),
		len(new_msgs),
	)

	switch request.mode {
	case .Initial:
		viewport_replace(ci, new_msgs[:])
		if len(new_msgs) == 0 && request.only_local {
			// Nothing cached locally — let TDLib load from its DB/server.
			log.infof("History local-only empty, retrying from network chat=%d", chat_id)
			send_history_request(app, ci.id, 50, 0, 0, .Initial, only_local = false)
		} else if len(new_msgs) == 0 {
			ci.bot_loaded = true
		} else {
			// A from-the-end result includes the chat's latest message, so new
			// messages can stream in via updateNewMessage from here on.
			ci.bot_loaded = true
			// If the chat has unseen messages, continue at the last seen/own
			// message instead of starting on the newest received one.
			_ = position_cursor_at_last_seen(ci)
			// If the page is short, fill the window. Requesting from
			// (oldest - 1) creates a cache gap that TDLib resolves from its
			// own message database and/or the server.
			if len(new_msgs) < 50 {
				log.infof(
					"History partial (%d < 50), filling from oldest-1 chat=%d",
					len(new_msgs),
					chat_id,
				)
				oldest := back(&ci.messages)^
				send_history_request(app, ci.id, 50, oldest.id, 0, .Older)
			}
		}
	case .Older:
		viewport_append(ci, new_msgs[:])
		if len(new_msgs) == 0 &&
		   !request.only_local &&
		   !history_request_pending(app, ci.id, .Older) {
			ci.top_loaded = true
		}
	case .Newer:
		viewport_prepend(ci, new_msgs[:])
		if len(new_msgs) == 0 &&
		   !request.only_local &&
		   !history_request_pending(app, ci.id, .Newer) {
			ci.bot_loaded = true
		}
	case .AroundReply:
		viewport_replace(ci, new_msgs[:])
		// A jump into mid-history means newer messages may be missing.
		ci.bot_loaded = false
		if request.target_id != 0 {
			ci.msg_cursor_id = request.target_id
			ci.recentre = true
		}
		if len(new_msgs) > 0 {
			// TDLib may return a shorter page than requested, especially on the
			// first load of a chat. Fill the older side just like .Initial does
			// so revisiting a chat doesn't leave only the remembered message.
			if len(new_msgs) < 50 && !history_request_pending(app, ci.id, .Older) {
				oldest := back(&ci.messages)^
				send_history_request(app, ci.id, 50, oldest.id, 0, .Older)
			}
			// Probe for newer messages right away: if there are none, the .Newer
			// response marks bot_loaded and removes the stale footer hint even
			// when the jump actually landed on the chat's newest message.
			if !history_request_pending(app, ci.id, .Newer) {
				send_history_request(app, ci.id, 31, front(&ci.messages).id, -30, .Newer)
			}
		}
	}

	// Fill reply_to fields for messages whose targets are already loaded,
	// and fetch single messages for targets that aren't loaded yet.
	reply_ids: map[i64]i64
	for msg_val in msgs_arr {
		msg_obj := msg_val.(json.Object) or_continue
		msg_id, id_ok := tdlib.get_int(msg_obj, "id")
		assert(msg_id != 0)
		reply_to_obj := tdlib.get_object(msg_obj, "reply_to") or_continue
		rid := tdlib.get_int(reply_to_obj, "message_id") or_continue
		if rid == 0 do continue
		if rmsg := find_msg_by_id(&ci.messages, rid); rmsg != nil {
			// Target already loaded — fill in the referring message's reply fields.
			if ref := find_msg_by_id(&ci.messages, msg_id);
			   ref != nil && ref.reply_to_content == "" {
				delete(ref.reply_to_sender)
				ref.reply_to_sender = strings.clone(get_sender_name(app, rmsg))
				delete(ref.reply_to_content)
				ref.reply_to_content = strings.clone(rmsg.content)
				message_touch(ref)
			}
		} else {
			reply_ids[rid] = msg_id
		}
	}
	for rid, msg_id in reply_ids {
		app.next_history_token += 1
		token := fmt.aprintf("reply-%d", app.next_history_token)
		app.pending_single_replies[token] = {
			chat_id          = ci.id,
			referring_msg_id = msg_id,
		}
		tdlib.send(app.td, tdlib.get_message(ci.id, rid, token))
	}
	delete(reply_ids)
	ci.loaded = true
}
