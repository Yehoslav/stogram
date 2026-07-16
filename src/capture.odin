package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:time"

import "tdlib"

session_dir:     string
session_seq:     int
session_started: time.Time
recording:       bool

capture_snapshot :: proc(app: ^App) -> bool {
	if app.active_idx < 0 do return false

	_ = os.make_directory(".captured")
	_ = os.make_directory(".captured/snapshots")

	ci := &app.chats[app.active_idx]
	now := time.now()

	obj := build_chat_state(ci)
	obj["captured_at"] = json.String(rfc3339(now))

	if data, err := json.marshal(obj); err == nil {
		defer delete(data)
		y, m, d := time.date(now)
		h, mi, s := time.clock(now)
		filename := fmt.aprintf(
			".captured/snapshots/chat-%d-%04d%02d%02d-%02d%02d%02d.json",
			ci.id, y, m, d, h, mi, s,
			allocator=context.temp_allocator,
		)
		if f, ferr := os.open(filename, {.Write, .Create, .Trunc}, os.Permissions_Default_File); ferr == nil {
			_, _ = os.write(f, data)
			_ = os.close(f)
			log.infof("capture: snapshot saved to %s", filename)
			return true
		}
	}
	return false
}

start_session :: proc() {
	if recording do return
	_ = os.make_directory(".captured")
	_ = os.make_directory(".captured/sessions")

	now := time.now()
	y, m, d := time.date(now)
	h, mi, s := time.clock(now)
	dir_name := fmt.aprintf(
		".captured/sessions/%04d%02d%02d-%02d%02d%02d",
		y, m, d, h, mi, s,
	)
	if err := os.make_directory(dir_name); err != nil {
		log.errorf("capture: mkdir %s: %v", dir_name, err)
		return
	}

	meta_obj := make(json.Object)
	meta_obj["started_at"] = json.String(rfc3339(now))
	if data, err := json.marshal(meta_obj); err == nil {
		_ = os.write_entire_file(fmt.tprintf("%s/meta.json", dir_name), data)
		delete(data)
	}

	session_dir = strings.clone(dir_name)
	session_seq = 1
	session_started = now
	recording = true
	log.infof("capture: session %s", session_dir)
}

capture_frame :: proc(app: ^App, event: json.Object) {
	if !recording || app.active_idx < 0 do return

	token, _ := tdlib.get_string(event, "@extra")
	request, has_req := app.pending_history[token]
	ci := &app.chats[app.active_idx]

	frame_obj := make(json.Object)
	frame_obj["seq"] = json.Integer(session_seq)
	frame_obj["captured_at"] = json.String(rfc3339(time.now()))
	frame_obj["chat_id"] = json.Integer(ci.id)
	frame_obj["extra"] = json.String(token)

	if ev_type, ok := tdlib.get_type(event); ok {
		frame_obj["event_type"] = json.String(ev_type)
	}
	if total, ok := tdlib.get_int(event, "total_count"); ok {
		frame_obj["total_count"] = json.Integer(total)
	}

	if has_req {
		req_obj := make(json.Object)
		req_obj["mode"] = json.String(history_mode_string(request.mode))
		req_obj["boundary_id"] = json.Integer(request.boundary_id)
		req_obj["target_id"] = json.Integer(request.target_id)
		frame_obj["request"] = req_obj
	}

	frame_obj["event"] = event
	frame_obj["state"] = build_chat_state(ci)

	if data, err := json.marshal(frame_obj); err == nil {
		filename := fmt.aprintf("%s/%08d.json", session_dir, session_seq, allocator=context.temp_allocator)
		_ = os.write_entire_file(filename, data)
		delete(data)
		session_seq += 1
	} else {
		log.errorf("capture: marshal frame %d: %v", session_seq, err)
	}
}

stop_session :: proc() {
	if !recording do return
	if session_dir != "" {
		meta_obj := make(json.Object)
		meta_obj["started_at"] = json.String(rfc3339(session_started))
		meta_obj["ended_at"] = json.String(rfc3339(time.now()))
		if data, err := json.marshal(meta_obj); err == nil {
			_ = os.write_entire_file(fmt.tprintf("%s/meta.json", session_dir), data)
			delete(data)
		}
	}
	delete(session_dir)
	session_dir = ""
	session_seq = 0
	recording = false
	log.info("capture: session stopped")
}

build_chat_state :: proc(ci: ^ChatInfo) -> json.Object {
	obj := make(json.Object)
	obj["chat_id"] = json.Integer(ci.id)

	msgs := make(json.Array, len(ci.messages))
	for msg, i in ci.messages {
		if ph, ok := msg.placeholder.?; ok {
			ph_obj := make(json.Object)
			ph_obj["type"] = json.String("placeholder")
			ph_obj["older_id"] = json.Integer(ph.older_id)
			pos := "End" if ph.position == .End else "Start"
			ph_obj["position"] = json.String(pos)
			msgs[i] = ph_obj
		} else {
			msg_obj := make(json.Object)
			msg_obj["type"] = json.String("message")
			msg_obj["id"] = json.Integer(msg.id)
			msg_obj["date"] = json.Integer(msg.date)
			msg_obj["sender_id"] = json.Integer(msg.sender_id)
			msg_obj["outgoing"] = json.Boolean(msg.outgoing)
			msg_obj["content"] = json.String(msg.content)
			msg_obj["reply_to_msg_id"] = json.Integer(msg.reply_to_msg_id)
			msg_obj["edited"] = json.Boolean(msg.edited)
			msg_obj["forwarded"] = json.Boolean(msg.forwarded)
			msgs[i] = msg_obj
		}
	}
	obj["messages"] = msgs
	obj["msg_cursor_id"] = json.Integer(ci.msg_cursor_id)
	obj["msg_scroll"] = json.Integer(ci.msg_scroll)
	obj["loaded_all"] = json.Boolean(ci.loaded_all)
	return obj
}

capture_merge_assert :: proc(
	ci: ^ChatInfo,
	original_ci: ^ChatInfo,
	new_messages: []MessageInfo,
	mode: HistoryMode,
	boundary_id, target_id: i64,
	crossed_lower, crossed_upper: bool,
	min_idx, max_idx: int,
	lo_msg_id, hi_msg_id: i64,
	min_existed, max_existed: bool,
	assert_condition: string,
) {
	_ = os.make_directory(".captured")

	now := time.now()
	obj := make(json.Object)
	obj["captured_at"] = json.String(rfc3339(now))
	obj["assert_condition"] = json.String(assert_condition)
	obj["mode"] = json.String(history_mode_string(mode))
	obj["boundary_id"] = json.Integer(boundary_id)
	obj["target_id"] = json.Integer(target_id)
	obj["crossed_lower"] = json.Boolean(crossed_lower)
	obj["crossed_upper"] = json.Boolean(crossed_upper)
	obj["min_idx"] = json.Integer(min_idx)
	obj["max_idx"] = json.Integer(max_idx)
	obj["lo_msg_id"] = json.Integer(lo_msg_id)
	obj["hi_msg_id"] = json.Integer(hi_msg_id)
	obj["min_existed"] = json.Boolean(min_existed)
	obj["max_existed"] = json.Boolean(max_existed)

	new_arr := make(json.Array, len(new_messages))
	for msg, i in new_messages {
		if ph, ok := msg.placeholder.?; ok {
			ph_obj := make(json.Object)
			ph_obj["type"] = json.String("placeholder")
			ph_obj["older_id"] = json.Integer(ph.older_id)
			pos := "End" if ph.position == .End else "Start"
			ph_obj["position"] = json.String(pos)
			new_arr[i] = ph_obj
		} else {
			msg_obj := make(json.Object)
			msg_obj["type"] = json.String("message")
			msg_obj["id"] = json.Integer(msg.id)
			msg_obj["date"] = json.Integer(msg.date)
			msg_obj["sender_id"] = json.Integer(msg.sender_id)
			msg_obj["outgoing"] = json.Boolean(msg.outgoing)
			msg_obj["content"] = json.String(msg.content)
			msg_obj["reply_to_msg_id"] = json.Integer(msg.reply_to_msg_id)
			msg_obj["edited"] = json.Boolean(msg.edited)
			msg_obj["forwarded"] = json.Boolean(msg.forwarded)
			new_arr[i] = msg_obj
		}
	}
	obj["new_messages"] = new_arr
	obj["state"] = build_chat_state(ci)
	obj["original_state"] = build_chat_state(original_ci)

	if data, err := json.marshal(obj); err == nil {
		defer delete(data)
		y, m, d := time.date(now)
		h, mi, s := time.clock(now)
		filename := fmt.aprintf(
			".captured/assert-fail-%s-%04d%02d%02d-%02d%02d%02d.json",
			assert_condition, y, m, d, h, mi, s,
			allocator=context.temp_allocator,
		)
		_ = os.write_entire_file(filename, data)
		log.infof("capture: merge assert saved to %s", filename)
	}
}

history_mode_string :: proc(mode: HistoryMode) -> string {
	switch mode {
	case .Initial:      return "Initial"
	case .Older:        return "Older"
	case .Newer:        return "Newer"
	case .AroundReply:  return "AroundReply"
	case .ReplyPrefetch: return "ReplyPrefetch"
	}
	return "Unknown"
}

rfc3339 :: proc(t: time.Time) -> string {
	y, m, d := time.date(t)
	h, mi, s := time.clock(t)
	return fmt.aprintf(
		"%04d-%02d-%02dT%02d:%02d:%02dZ",
		y, m, d, h, mi, s,
	)
}
