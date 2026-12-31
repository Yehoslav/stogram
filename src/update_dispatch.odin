package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strconv"
import "core:strings"

import "tdlib"

cache_my_user :: proc(app: ^App, user_obj: json.Object) {
	uid, _ := tdlib.get_int(user_obj, "id")
	if uid == 0 do return
	app.my_user_id = uid

	delete(app.my_username)
	if username, ok := tdlib.get_string(user_obj, "username"); ok && username != "" {
		app.my_username = strings.clone(username)
		return
	}

	fn, _ := tdlib.get_string(user_obj, "first_name")
	ln, _ := tdlib.get_string(user_obj, "last_name")
	dn := fn
	if ln != "" {
		dn = fmt.tprintf("%s %s", fn, ln) if dn != "" else ln
	}
	if dn == "" {
		dn = fmt.tprintf("User%d", uid)
	}
	app.my_username = strings.clone(dn)
}

@(private = "file")
parse_prefixed_id :: proc(token, prefix: string) -> (i64, bool) {
	if !strings.has_prefix(token, prefix) do return 0, false
	id, ok := strconv.parse_i64(token[len(prefix):])
	return id, ok
}

@(private = "file")
parse_forward_jump_token :: proc(
	token: string,
) -> (
	chat_id, message_id, after_chat_id: i64,
	ok: bool,
) {
	if !strings.has_prefix(token, "fwd_") do return 0, 0, 0, false
	rest := token[len("fwd_"):]
	first := strings.index_byte(rest, '_')
	if first < 0 do return 0, 0, 0, false
	cid, chat_ok := strconv.parse_i64(rest[:first])
	remainder := rest[first + 1:]
	mid_part := remainder
	if second := strings.index_byte(remainder, '_'); second >= 0 {
		mid_part = remainder[:second]
		anchor, anchor_ok := strconv.parse_i64(remainder[second + 1:])
		if !anchor_ok do return 0, 0, 0, false
		after_chat_id = anchor
	}
	mid, msg_ok := strconv.parse_i64(mid_part)
	return cid, mid, after_chat_id, chat_ok && msg_ok
}

handle_update :: proc(app: ^App, obj: json.Object) {
	capture_frame(app, obj)
	// History results are correlated through TDLib's application-defined @extra.
	// This must happen before generic update/error handling because several history
	// requests can be in flight at once.
	if token, ok := tdlib.get_string(obj, "@extra"); ok {
		if token == "getMe" {
			cache_my_user(app, obj)
			return
		}
		if strings.has_prefix(token, "fwd_") {
			if tdlib.is_error(obj) {
				push_notification(app, "Could not open forwarded source")
				return
			}
			chat_id, message_id, after_chat_id, ok := parse_forward_jump_token(token)
			if !ok do return
			add_chat_from_json(app, obj)
			if !open_chat_at_message(
				app,
				chat_id,
				message_id,
				after_chat_id = after_chat_id,
			) {
				push_notification(app, "Could not open forwarded source")
			}
			return
		}
		if strings.has_prefix(token, "sgfull_") {
			if id, ok := parse_prefixed_id(token, "sgfull_"); ok {
				if tdlib.is_error(obj) {
					if sg, exists := app.supergroups[id]; exists {
						sg.full_requested = false
						app.supergroups[id] = sg
					}
				} else {
					update_supergroup_full_info_from_json(app, id, obj)
				}
			}
			return
		}
		if strings.has_prefix(token, "sg_") {
			if !tdlib.is_error(obj) {
				update_supergroup_from_json(app, obj)
			}
			return
		}
		if strings.has_prefix(token, "bgfull_") {
			if id, ok := parse_prefixed_id(token, "bgfull_"); ok {
				if tdlib.is_error(obj) {
					if bg, exists := app.basic_groups[id]; exists {
						bg.full_requested = false
						app.basic_groups[id] = bg
					}
				} else {
					update_basic_group_full_info_from_json(app, id, obj)
				}
			}
			return
		}
		if strings.has_prefix(token, "bg_") {
			if !tdlib.is_error(obj) {
				update_basic_group_from_json(app, obj)
			}
			return
		}
		if strings.has_prefix(token, "topics_") {
			handle_topics_response(app, obj, token)
			return
		}
		if request, pending := app.pending_history[token]; pending {
			_, _ = delete_key(&app.pending_history, token)
			delete(request.token)
			if tdlib.is_error(obj) {
				code, _ := tdlib.get_error_code(obj)
				message, _ := tdlib.get_error_message(obj)
				push_notification(
					app,
					fmt.tprintf("History request failed (%d): %s", code, message),
				)
				log.errorf("History request failed %d: %s", code, message)
				return
			}
			load_messages(app, obj, request)
			return
		}
		if info, pending := app.pending_single_replies[token]; pending {
			_, _ = delete_key(&app.pending_single_replies, token)
			log.infof("%v", obj)
			if tdlib.is_error(obj) {return}
			if target, ok := parse_message_info(app, obj); ok {
				ci := find_chat_by_id(app.chats, info.chat_id)
				if ci == nil {return}
				if ref := find_msg_by_id(&ci.messages, info.referring_msg_id);
				   ref != nil && ref.reply_to_content == "" {
					delete(ref.reply_to_sender)
					ref.reply_to_sender = strings.clone(get_sender_name(app, &target))
					delete(ref.reply_to_content)
					ref.reply_to_content = strings.clone(target.content)
					message_touch(ref)
				}
			}
			return
		}
		if strings.has_prefix(token, "search_") && app.search.pending {
			app.search.pending = false
			if tdlib.is_error(obj) {
				app.search.active = false
				code, _ := tdlib.get_error_code(obj)
				message, _ := tdlib.get_error_message(obj)
				push_notification(app, fmt.aprintf("Search failed (%d): %s", code, message))
				return
			}
			app.search.total, _ = tdlib.get_int(obj, "total_count")
			for r in app.search.results {
				delete(r.sender)
				delete(r.content)
			}
			clear(&app.search.results)
			clear(&app.search.match_ids)
			if msgs_arr, ok := tdlib.get_array(obj, "messages"); ok {
				for msg_val in msgs_arr {
					msg_obj, ok := msg_val.(json.Object)
					if !ok do continue
					sr := SearchResult {
						chat_id = app.active_chat,
					}
					sr.msg_id, _ = tdlib.get_int(msg_obj, "id")
					sr.date, _ = tdlib.get_int(msg_obj, "date")
					sender_name := "Unknown"
					if sender_obj, ok := tdlib.get_object(msg_obj, "sender_id"); ok {
						if uid, ok := tdlib.get_int(sender_obj, "user_id"); ok {
							if uid == app.my_user_id {
								sender_name = "You"
							} else if u, found := app.users[uid]; found {
								sender_name = u.display_name
							} else {
								sender_name = fmt.tprintf("User%d", uid)
							}
						} else if cid, ok := tdlib.get_int(sender_obj, "chat_id"); ok {
							sender_name = fmt.tprintf("Chat%d", cid)
						}
					}
					sr.sender = strings.clone(sender_name)
					if content_obj, ok := tdlib.get_object(msg_obj, "content"); ok {
						if text_obj, ok := tdlib.get_object(content_obj, "text"); ok {
							if t, ok := tdlib.get_string(text_obj, "text"); ok {
								sr.content = strings.clone(t)
							}
						}
					}
					append(&app.search.results, sr)
					append(&app.search.match_ids, sr.msg_id)
				}
			}
			app.search.match_idx = 0
			n := len(app.search.match_ids)
			if n > 0 {
				push_notification(
					app,
					fmt.aprintf(
						"Found %d messages — n/N to navigate, Ctrl+S to save, Esc to dismiss",
						n,
					),
				)
			} else {
				push_notification(app, "No messages found")
			}
			return
		}
	}

	if tdlib.is_error(obj) {
		code, _ := tdlib.get_error_code(obj)
		msg, msg_ok := tdlib.get_error_message(obj)
		if msg_ok {
			push_notification(app, fmt.aprintf("Error %d: %s", code, msg))
			log.errorf("TDLib error %d: %s", code, msg)
		}
		return
	}

	#partial switch tdlib.parse_update_type(obj) {
	case .AuthorizationState:
		state_obj, ok := tdlib.get_object(obj, "authorization_state")
		if !ok {
			log.error("updateAuthorizationState missing authorization_state")
			return
		}
		handle_auth_state(app, state_obj)

	case .NewChat:
		chat_obj, ok := tdlib.get_object(obj, "chat")
		if !ok do return
		add_chat_from_json(app, chat_obj)

	case .ChatPosition:
		chat_id, cid_ok := tdlib.get_int(obj, "chat_id")
		pos_obj, pos_ok := tdlib.get_object(obj, "position")
		if !cid_ok || !pos_ok do return
		update_chat_position(app, chat_id, pos_obj)

	case .ChatLastMessage:
		chat_id, cid_ok := tdlib.get_int(obj, "chat_id")
		if !cid_ok do return
		if positions, ok := tdlib.get_array(obj, "positions"); ok {
			apply_chat_positions(app, chat_id, positions)
		} else if order, order_ok := tdlib.get_int(obj, "order"); order_ok {
			// Older TDLib payloads carry a single main-list order.
			set_chat_main_position(app, chat_id, order, false, order == 0)
		}

	case .ChatAddedToList:
		chat_id, cid_ok := tdlib.get_int(obj, "chat_id")
		list_obj, list_ok := tdlib.get_object(obj, "chat_list")
		if !cid_ok || !list_ok do return
		update_chat_list_membership(app, chat_id, list_obj, true)

	case .ChatRemovedFromList:
		chat_id, cid_ok := tdlib.get_int(obj, "chat_id")
		list_obj, list_ok := tdlib.get_object(obj, "chat_list")
		if !cid_ok || !list_ok do return
		update_chat_list_membership(app, chat_id, list_obj, false)

	case .ChatFolders:
		update_chat_folders_from_json(app, obj)

	case .Supergroup:
		sg_obj, ok := tdlib.get_object(obj, "supergroup")
		if !ok do return
		update_supergroup_from_json(app, sg_obj)

	case .SupergroupFullInfo:
		sg_id, id_ok := tdlib.get_int(obj, "supergroup_id")
		info_obj, info_ok := tdlib.get_object(obj, "supergroup_full_info")
		if !id_ok || !info_ok do return
		update_supergroup_full_info_from_json(app, sg_id, info_obj)

	case .BasicGroup:
		bg_obj, ok := tdlib.get_object(obj, "basic_group")
		if !ok do return
		update_basic_group_from_json(app, bg_obj)

	case .BasicGroupFullInfo:
		bg_id, id_ok := tdlib.get_int(obj, "basic_group_id")
		info_obj, info_ok := tdlib.get_object(obj, "basic_group_full_info")
		if !id_ok || !info_ok do return
		update_basic_group_full_info_from_json(app, bg_id, info_obj)

	case .ForumTopicInfo:
		handle_forum_topic_info_update(app, obj)

	case .ForumTopic:
		handle_forum_topic_update(app, obj)

	case .ChatReadOutbox:
		chat_id, _ := tdlib.get_int(obj, "chat_id")
		last_read, _ := tdlib.get_int(obj, "last_read_outbox_message_id")
		for i in 0 ..< len(app.chats) {
			if app.chats[i].id == chat_id {
				app.chats[i].last_read_outbox_msg_id = last_read
				break
			}
		}

	case .ChatReadInbox:
		chat_id, _ := tdlib.get_int(obj, "chat_id")
		last_read, _ := tdlib.get_int(obj, "last_read_inbox_message_id")
		unread, _ := tdlib.get_int(obj, "unread_count")
		for i in 0 ..< len(app.chats) {
			if app.chats[i].id == chat_id {
				app.chats[i].last_read_inbox_msg_id = last_read
				app.chats[i].unread_count = unread
				if chat_id == app.active_chat && unread == 0 {
					mark_chat_mentions_read(app, &app.chats[i])
				}
				break
			}
		}

	case .ChatUnreadMentionCount, .MessageMentionRead:
		chat_id, _ := tdlib.get_int(obj, "chat_id")
		mentions, has_mentions := tdlib.get_int(obj, "unread_mention_count")
		if has_mentions {
			if ci := find_chat_anywhere(app, chat_id); ci != nil {
				ci.unread_mention_count = mentions
			}
		}

	case .ChatUnreadReactionCount:
		chat_id, _ := tdlib.get_int(obj, "chat_id")
		reactions, has_reactions := tdlib.get_int(obj, "unread_reaction_count")
		if has_reactions {
			if ci := find_chat_anywhere(app, chat_id); ci != nil {
				ci.unread_reaction_count = reactions
			}
		}

	case .ConnectionState:
		conn_obj, _ := tdlib.get_object(obj, "state")
		if conn_state, ok := tdlib.parse_connection_state(conn_obj); ok {
			log.infof("Connection state: %v", conn_state)
			update_sb(&app.auth.info_buf, "Connection: %v", conn_state)
		}

	case .NewMessage:
		msg_obj, ok := tdlib.get_object(obj, "message")
		if ok {add_message_from_json(app, msg_obj)}

	case .MessageSendSucceeded:
		if app.active_idx < 0 {break}
		ci := &app.chats[app.active_idx]
		old_id, _ := tdlib.get_int(obj, "old_message_id")
		if msg_obj, ok := tdlib.get_object(obj, "message"); ok {
			new_id, _ := tdlib.get_int(msg_obj, "chat_id") // skip
			new_id, _ = tdlib.get_int(msg_obj, "id")
			for i in 0 ..< count(&ci.messages) {
				if get(&ci.messages, i).id == old_id {
					m := get(&ci.messages, i)
					m.id = new_id
					m.pending = false
					message_touch(m)
					if ci.msg_cursor_id == old_id {
						ci.msg_cursor_id = new_id
					}
					if old_id in ci.new_msg_ids {
						delete_key(&ci.new_msg_ids, old_id)
						ci.new_msg_ids[new_id] = true
					}
					for &mark in app.marks {
						if mark.valid && mark.chat_id == ci.id && mark.msg_id == old_id {
							mark.msg_id = new_id
						}
					}
					break
				}
			}
		}

	case .MessageSendFailed:
		if app.active_idx < 0 {break}
		ci := &app.chats[app.active_idx]
		old_id, _ := tdlib.get_int(obj, "old_message_id")
		error_msg, _ := tdlib.get_error_message(obj)
		for i in 0 ..< count(&ci.messages) {
			if get(&ci.messages, i).id == old_id {
				delete_key(&ci.new_msg_ids, old_id)
				destroy_message(get(&ci.messages, i))
				remove_at(&ci.messages, i)
				if ci.msg_cursor_id == old_id {
					ci.msg_cursor_id = 0
				}
				break
			}
		}
		if error_msg != "" {
			push_notification(app, fmt.aprintf("Send failed: %s", error_msg))
		} else {
			push_notification(app, "Failed to send message")
		}

	case .MessageContent:
		chat_id, _ := tdlib.get_int(obj, "chat_id")
		msg_id, _ := tdlib.get_int(obj, "message_id")
		if chat_id != app.active_chat || app.active_idx < 0 {break}
		ci := &app.chats[app.active_idx]
		for i in 0 ..< count(&ci.messages) {
			if get(&ci.messages, i).id == msg_id {
				content_obj, ok := tdlib.get_object(obj, "new_content")
				if !ok do break
				parsed := parse_message_content(content_obj)
				m := get(&ci.messages, i)
				delete(m.content)
				m.content = strings.clone(parsed.content_str)
				m.media_type = parsed.media_type
				if parsed.file_id != 0 {
					m.file_id = parsed.file_id
				}
				if parsed.file_local_path != "" {
					delete(m.file_local_path)
					m.file_local_path = strings.clone(parsed.file_local_path)
				}
				if parsed.thumbnail_file_id != 0 {
					m.thumbnail_file_id = parsed.thumbnail_file_id
				}
				if parsed.thumbnail_local_path != "" {
					delete(m.thumbnail_local_path)
					m.thumbnail_local_path = strings.clone(parsed.thumbnail_local_path)
				}
				m.prefer_thumbnail = parsed.prefer_thumbnail
				if parsed.file_name != "" {
					delete(m.file_name)
					m.file_name = strings.clone(parsed.file_name)
				}
				if parsed.caption != "" {
					delete(m.caption)
					m.caption = strings.clone(parsed.caption)
				}
				if parsed.file_local_path == "" && parsed.file_id != 0 {
					tdlib.send(app.td, tdlib.download_file(parsed.file_id))
				}
				if parsed.thumbnail_local_path == "" && parsed.thumbnail_file_id != 0 {
					tdlib.send(app.td, tdlib.download_file(parsed.thumbnail_file_id))
				}
				m.edited = true
				message_touch(m)
				break
			}
		}

	case .MessageInteractionInfo:
		chat_id, _ := tdlib.get_int(obj, "chat_id")
		msg_id, _ := tdlib.get_int(obj, "message_id")
		if chat_id != app.active_chat || app.active_idx < 0 {break}
		ci := &app.chats[app.active_idx]
		for i in 0 ..< count(&ci.messages) {
			if get(&ci.messages, i).id == msg_id {
				m := get(&ci.messages, i)
				if interaction_obj, ok := tdlib.get_object(obj, "interaction_info"); ok {
					update_message_reactions_from_interaction(m, interaction_obj)
				} else {
					delete(m.reactions)
					m.reactions = ""
					m.reaction_chosen = false
				}
				message_touch(m)
				break
			}
		}

	case .DeleteMessages:
		chat_id, _ := tdlib.get_int(obj, "chat_id")
		if chat_id != app.active_chat || app.active_idx < 0 {break}
		ci := &app.chats[app.active_idx]
		if ids_arr, ok := tdlib.get_array(obj, "message_ids"); ok {
			for id_val in ids_arr {
				msg_id, ok := id_val.(json.Integer)
				if !ok {continue}
				deleted := false
				for j := count(&ci.messages) - 1; j >= 0; j -= 1 {
					if get(&ci.messages, j).id == msg_id {
						delete_key(&ci.new_msg_ids, msg_id)
						delete_key(&ci.selected, msg_id)
						invalidate_marks_for_message(app, ci.id, msg_id)
						destroy_message(get(&ci.messages, j))
						remove_at(&ci.messages, j)
						if ci.msg_cursor_id == msg_id {
							ci.msg_cursor_id = 0
						}
						deleted = true
						break
					}
				}
				if deleted {
					push_notification(app, "Message deleted")
				}
			}
		}

	case .File:
		if file_obj, ok := tdlib.get_object(obj, "file"); ok {
			fid, _ := tdlib.get_int(file_obj, "id")
			if local_obj, ok := tdlib.get_object(file_obj, "local"); ok {
				path, _ := tdlib.get_string(local_obj, "path")
				completed, _ := tdlib.get_bool(local_obj, "is_downloading_completed")
				if path != "" {
					if completed && os.exists(path) {
						complete_bulk_saves_for_file(app, i32(fid), path)
					}
					if app.active_idx >= 0 {
						ci := &app.chats[app.active_idx]
						for i in 0 ..< count(&ci.messages) {
							m := get(&ci.messages, i)
							matched := false
							if m.file_id == i32(fid) {
								delete(m.file_local_path)
								m.file_local_path = strings.clone(path)
								matched = true
							}
							if m.thumbnail_file_id == i32(fid) {
								delete(m.thumbnail_local_path)
								m.thumbnail_local_path = strings.clone(path)
								matched = true
							}
							if matched {
								message_touch(m)
								break
							}
						}
					}
				}
			}
		}

	case .User:
		user_obj, ok := tdlib.get_object(obj, "user")
		if !ok do return
		uid, _ := tdlib.get_int(user_obj, "id")
		if uid == 0 do return
		username, _ := tdlib.get_string(user_obj, "username")
		fn, _ := tdlib.get_string(user_obj, "first_name")
		ln, _ := tdlib.get_string(user_obj, "last_name")
		dn := fn
		if ln != "" {
			if dn != "" {dn = fmt.tprintf("%s %s", fn, ln)} else {dn = ln}
		}
		if dn == "" {dn = fmt.tprintf("User%d", uid)}

		online := false
		last_seen: i64 = 0
		if status_obj, ok := tdlib.get_object(user_obj, "status"); ok {
			st, _ := tdlib.get_type(status_obj)
			switch st {
			case "userStatusOnline":
				online = true
			case "userStatusOffline":
				last_seen, _ = tdlib.get_int(status_obj, "was_online")
			case "userStatusRecently":
				last_seen = -1
			}
		}

		app.users[uid] = UserInfo {
			id           = uid,
			username     = username,
			display_name = strings.clone(dn),
			online       = online,
			last_seen    = last_seen,
		}
		if uid == app.my_user_id {
			cache_my_user(app, user_obj)
		}
		log.infof("Cached user %d: %s", uid, dn)

	case .UserStatus:
		uid, _ := tdlib.get_int(obj, "user_id")
		if uid == 0 {break}
		if uid in app.users {
			status_obj, ok := tdlib.get_object(obj, "status")
			if !ok {break}
			user := app.users[uid]
			st, _ := tdlib.get_type(status_obj)
			switch st {
			case "userStatusOnline":
				user.online = true
			case "userStatusOffline":
				user.online = false
				user.last_seen, _ = tdlib.get_int(status_obj, "was_online")
			case "userStatusRecently":
				user.online = false
				user.last_seen = -1
			}
			app.users[uid] = user
			log.infof("User %d status updated: online=%v", uid, user.online)
		}
	}

	if type_str, type_ok := tdlib.get_type(obj); type_ok && type_str == "chat" {
		id, _ := tdlib.get_int(obj, "id")
		positions, has_positions := parse_chat_positions(obj)
		if has_positions {
			if ci := find_chat_anywhere(app, id); ci != nil {
				replace_chat_positions(app, ci, positions, true)
				if chat_in_active_folder(app, ci) {
					if find_chat_by_id(app.chats, id) != nil {
						resort_chats(app)
					} else {
						show_chat(app, id)
					}
				} else if find_chat_by_id(app.chats, id) != nil {
					hide_chat(app, id)
				}
			} else {
				delete(positions)
			}
		} else {
			delete(positions)
		}
		for i in 0 ..< len(app.chats) {
			if app.chats[i].id == id {
				app.chats[i].last_read_inbox_msg_id, _ = tdlib.get_int(
					obj,
					"last_read_inbox_message_id",
				)
				app.chats[i].last_read_outbox_msg_id, _ = tdlib.get_int(
					obj,
					"last_read_outbox_message_id",
				)
				app.chats[i].unread_count, _ = tdlib.get_int(obj, "unread_count")
				log.infof(
					"Chat %d read status: in=%d out=%d unread=%d",
					id,
					app.chats[i].last_read_inbox_msg_id,
					app.chats[i].last_read_outbox_msg_id,
					app.chats[i].unread_count,
				)
				break
			}
		}
	}
}
