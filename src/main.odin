package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:os"
import "core:strings"
import "core:time"

import nc "notcurses"
import "tdlib"

TDLibEvent :: struct {
	obj: json.Object,
}
KeyPress :: nc.NcInput
EditorPoll :: struct {}
PasteMsg :: struct {
	text: string,
}

Msg :: union {
	TDLibEvent,
	KeyPress,
	EditorPoll,
	PasteMsg,
}

MAX_VIEWPORT_SIZE :: 500

UserInfo :: struct {
	id:           i64,
	display_name: string,
	online:       bool,
	last_seen:    i64,
}

FocusPane :: enum {
	Auth,
	Chats,
	Messages,
}

App :: struct {
	ncs:                    ^nc.Notcurses,
	pl:                     ^nc.Plane,
	td:                     tdlib.Client,
	auth:                   Auth,
	focus:                  FocusPane,
	layout:                 LayoutBuilder,
	input_box:              InputBox,
	input_box_width:        int,
	status_buf:             strings.Builder,
	chats:                  [dynamic]ChatInfo,
	chat_sel:               int,
	chat_scroll:            int,
	active_idx:             int,
	active_chat:            i64,
	users:                  map[i64]UserInfo,
	sticker_planes:         [dynamic]^nc.Plane,
	editor:                 Editor,
	modal:                  Modal,
	show_chat_info:         bool,
	notifications:          [dynamic]Notification,
	next_history_token:     u64,
	pending_history:        map[string]HistoryRequest,
	pending_single_replies: map[string]struct {
		chat_id:          i64,
		referring_msg_id: i64,
	},
}


main :: proc() {
	log_file, log_err := os.open("stogram.log", {.Write, .Create, .Trunc})
	_logger := context.logger
	if log_err == nil {
		_logger = log.create_file_logger(log_file)
	}
	context.logger = _logger
	defer if log_err == nil do log.destroy_file_logger(context.logger)

	when ODIN_DEBUG {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		context.allocator = mem.tracking_allocator(&track)

		defer {
			if len(track.allocation_map) > 0 {
				log.infof("=== %v	allocations	not	freed: ===\n", len(track.allocation_map))
				for _, entry in track.allocation_map {
					log.infof("- %v bytes	@ %v\n", entry.size, entry.location)
				}
			}
			mem.tracking_allocator_destroy(&track)
		}
	}

	ncs, ok := nc.init()
	if !ok {
		fmt.eprintln("ERROR: failed to initialize notcurses")
		os.exit(1)
	}
	defer nc.destroy(ncs)
	_, _ = os.write(os.stdout, []u8{0x1b, '[', '?', '2', '0', '0', '4', 'h'})

	tdlib.set_log_file_path("stogram_td.log")
	tdlib.set_log_verbosity(3)

	td := tdlib.create()
	defer tdlib.destroy(td)

	plane := nc.stdplane(ncs)

	app := App {
		ncs                    = ncs,
		pl                     = plane,
		td                     = td,
		auth                   = {},
		focus                  = .Auth,
		chats                  = make([dynamic]ChatInfo),
		active_idx             = -1,
		users                  = make(map[i64]UserInfo),
		pending_history        = make(map[string]HistoryRequest),
		pending_single_replies = make(map[string]struct {
				chat_id:          i64,
				referring_msg_id: i64,
			}),
		sticker_planes         = make([dynamic]^nc.Plane),
	}
	input_box_init(&app.input_box)
	strings.builder_init_len_cap(&app.status_buf, 0, 256)
	strings.builder_init_len_cap(&app.auth.info_buf, 0, 256)
	strings.builder_init_len_cap(&app.auth.prompt_buf, 0, 256)

	defer {
		stop_session()
		for &chat in &app.chats do destroy_chat(&chat)
		delete(app.chats)
		for p in app.sticker_planes {
			nc.plane_destroy(p)
		}
		delete(app.sticker_planes)
		for _, user in app.users do delete(user.display_name)
		delete(app.users)
		for token, _ in app.pending_history do delete(token)
		delete(app.pending_history)
		for token, _ in app.pending_single_replies do delete(token)
		delete(app.pending_single_replies)
		strings.builder_destroy(&app.status_buf)
		strings.builder_destroy(&app.auth.info_buf)
		strings.builder_destroy(&app.auth.prompt_buf)
		delete(app.input_box.text)
	}


	app.auth.step = .WaitTdlibParams
	// start_session() // INFO: For debugging

	app_loop(&app)
}

app_loop :: proc(app: ^App) {
	msgs: [dynamic]Msg
	defer delete(msgs)

	for app.auth.step != .Closing {
		free_all(context.temp_allocator)
		clear(&msgs)
		poll_events(app, &msgs)
		if len(msgs) > 0 || len(app.notifications) > 0 {
			for msg in msgs {
				handle_msg(app, msg)
			}
			draw(app)
			nc.render(app.ncs)
		}
	}
}

poll_events :: proc(app: ^App, msgs: ^[dynamic]Msg) {
	val, ok := tdlib.receive(app.td, 0)
	if ok {
		if obj, obj_ok := val.(json.Object); obj_ok {
			append(msgs, Msg(TDLibEvent{obj}))
		}
		for {
			val, ok := tdlib.receive(app.td, 0)
			if !ok {break}
			if obj, obj_ok := val.(json.Object); obj_ok {
				append(msgs, Msg(TDLibEvent{obj}))
			}
		}
	} else {
		time.sleep(15 * time.Millisecond)
	}

	// ── Collect keys and scan for bracketed paste ──
	key_buf: [dynamic]rune
	defer delete(key_buf)
	for {
		if _, ni, ok := nc.get_nblock(app.ncs); ok {
			if ni.id == nc.NCKEY_RESIZE {
				_ = 2 + 2
			}
			append(&key_buf, ni.id)
			append(msgs, Msg(KeyPress(ni)))
		} else {
			break
		}
	}
	key_start := len(msgs) - len(key_buf)

	if len(key_buf) >= 12 {
		MARKER_LEN :: 6 // esc + '[' + '2' + '0' + '0'/'1' + '~'
		start_idx := -1
		for i := 0; i <= len(key_buf) - MARKER_LEN; i += 1 {
			if key_buf[i] == 27 &&
			   key_buf[i + 1] == '[' &&
			   key_buf[i + 2] == '2' &&
			   key_buf[i + 3] == '0' &&
			   key_buf[i + 4] == '0' &&
			   key_buf[i + 5] == '~' {
				start_idx = i
				break
			}
		}
		if start_idx >= 0 {
			end_idx := -1
			for i := start_idx + MARKER_LEN; i <= len(key_buf) - MARKER_LEN; i += 1 {
				if key_buf[i] == 27 &&
				   key_buf[i + 1] == '[' &&
				   key_buf[i + 2] == '2' &&
				   key_buf[i + 3] == '0' &&
				   key_buf[i + 4] == '1' &&
				   key_buf[i + 5] == '~' {
					end_idx = i
					break
				}
			}
			if end_idx > start_idx {
				sb: strings.Builder
				defer strings.builder_destroy(&sb)
				for i := start_idx + MARKER_LEN; i < end_idx; i += 1 {
					r := key_buf[i]
					if r == nc.NCKEY_ENTER {
						r = '\n'
					}
					strings.write_rune(&sb, r)
				}
				paste_text := strings.clone(
					strings.to_string(sb),
					allocator = context.temp_allocator,
				)

				// Remove paste key events from msgs
				rem_start := key_start + start_idx
				rem_end := key_start + end_idx + MARKER_LEN
				for i := rem_end - 1; i >= rem_start; i -= 1 {
					ordered_remove(msgs, i)
				}
				append(msgs, Msg(PasteMsg{paste_text}))
			}
		}
	}

	if app.editor.waiting {
		append(msgs, Msg(EditorPoll{}))
	}
}

handle_msg :: proc(app: ^App, msg: Msg) {
	#partial switch m in msg {
	case TDLibEvent:
		handle_update(app, m.obj)
	case KeyPress:
		handle_key(app, m)
	case EditorPoll:
		handle_editor_done(app)
	case PasteMsg:
		if app.focus == .Messages && app.active_idx >= 0 && app.input_box.is_typing {
			input_box_add_text(&app.input_box, m.text)
			input_box_ensure_cursor_visible(&app.input_box, layout_get(&app.layout, .Msg_Input).w - INPUT_PREFIX_WIDTH)
		}
	}
}

handle_key :: proc(app: ^App, ni: nc.NcInput) {
	if ni.evtype == nc.EventType.Release {return}
	key := ni.id
	ch := rune(ni.eff_text[0])
	if ch == 0 {ch = key}

	if key == 'q' && !app.input_box.is_typing {
		if app.editor.waiting {
			_ = os.process_kill(app.editor.process)
			app.editor.waiting = false
			cleanup_editor(app)
		}
		tdlib.send(app.td, tdlib.close())
		app.auth.step = .Closing
		return
	}
	if key == '\t' || key == 9 {
		if app.focus == .Chats && app.active_idx >= 0 {app.focus = .Messages; return}
		if app.focus == .Messages {app.focus = .Chats; return}
		return
	}

	if key == 4 || (key == 68 && ni.modifiers - {.NUMLOCK} == {.CTRL}) {
		if app.focus == .Messages &&
		   app.active_idx >= 0 &&
		   !app.input_box.is_typing &&
		   !app.editor.waiting {
			ci := &app.chats[app.active_idx]
			cursor_idx := get_cursor_idx(ci)
			if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
				app.modal.active = true
				app.modal.type = .Delete
				app.modal.chat_id = app.active_chat
				app.modal.msg_id = ci.messages[cursor_idx].id
				app.modal.revoke = true
			}
		}
		return
	}

	if handle_modal_key(app, key) {return}

	if update_auth(app, ni) {return}
	if app.focus == .Messages && app.active_idx >= 0 && app.input_box.is_typing {
		avail_w := layout_get(&app.layout, .Msg_Input).w
		#partial switch input_box_process_key(&app.input_box, ni, avail_w) {
		case .Submitted:
			text := input_box_text(&app.input_box)
			if len(text) > 0 {
				if app.input_box.editing_msg_id != 0 {
					tdlib.send(
						app.td,
						tdlib.edit_message_text(
							app.active_chat,
							app.input_box.editing_msg_id,
							text,
						),
					)
				} else if app.input_box.reply_target.msg_id != 0 {
					tdlib.send(
						app.td,
						tdlib.send_message_with_reply(
							app.active_chat,
							text,
							app.input_box.reply_target.msg_id,
						),
					)
				} else {
					tdlib.send(app.td, tdlib.send_message(app.active_chat, text))
				}
			}
			input_box_clear(&app.input_box)
			app.input_box.is_typing = false
			app.input_box.editing_msg_id = 0
			app.input_box.reply_target.msg_id = 0
		case .Cancelled:
			app.input_box.is_typing = false
			app.input_box.editing_msg_id = 0
			app.input_box.reply_target.msg_id = 0
		}
		return
	}
	if update_chat_list(app, key) {return}
	if key == 'r' &&
	   ni.modifiers - {.NUMLOCK} == {.CTRL} &&
	   app.focus == .Messages &&
	   app.active_idx >= 0 {
		push_notification(app, "Refreshing chat info...")
		tdlib.send(app.td, tdlib.get_chat(app.active_chat))
		return
	}
	if key == 'S' && ni.modifiers - {.NUMLOCK} == {.SHIFT} && app.active_idx >= 0 {
		if capture_snapshot(app) {
			chat_name := app.chats[app.active_idx].title
			push_notification(app, fmt.tprintf("Snapshot saved for %s", chat_name))
		} else {
			push_notification(app, "Failed to save snapshot")
		}
		return
	}
	if update_messages(app, key) {return}
}

draw :: proc(app: ^App) {
	nc.erase(app.pl)
	rows, cols := nc.dim_yx(app.pl)

	nc.set_style(app.pl, {.Bold})
	set_fg(app.pl, CYAN)
	nc.putstr_yx(app.pl, 0, 0, "StoGram")
	reset_fg(app.pl)
	nc.clear_style(app.pl)

	set_fg(app.pl, GRAY)
	nc.putstr_yx(app.pl, 0, cols - 20, strings.to_string(app.status_buf))
	reset_fg(app.pl)

	body := Rect{0, 1, cols, rows - 1}
	layout_begin(&app.layout, body)

	if app.focus == .Auth {
		layout_solve(&app.layout)
		draw_auth(app, rows, cols)
	} else {
		layout_pane(&app.layout, .Chats, fixed(25))

		layout_group_begin(&app.layout, .Messages, .Vertical, fill())
			layout_pane(&app.layout, .Msg_Header, fixed(1))
			layout_pane(&app.layout, .Msg_Content, fill())
			layout_pane(&app.layout, .Msg_Input, measure(input_box_measure, app))
		layout_group_end(&app.layout)

		if app.show_chat_info {
			layout_group_begin(&app.layout, .Chat_Info, .Vertical, fixed(30))
				layout_pane(&app.layout, .Chat_Info_Top, fill())
				layout_pane(&app.layout, .Chat_Info_Bottom, fill())
			layout_group_end(&app.layout)
		}

		layout_solve(&app.layout)

		draw_chat_list(app, layout_get(&app.layout, .Chats))

		draw_messages(
			app,
			layout_get(&app.layout, .Msg_Header),
			layout_get(&app.layout, .Msg_Content),
			layout_get(&app.layout, .Msg_Input),
		)

		if app.show_chat_info {
			draw_chat_info(
				app,
				layout_get(&app.layout, .Chat_Info_Top),
				layout_get(&app.layout, .Chat_Info_Bottom),
			)
		}
	}

	if app.modal.active {
		layout_floating(&app.layout, .Modal, .Center, 36, modal_height(app.modal.type))
		layout_solve(&app.layout)
		draw_modal(app, layout_get(&app.layout, .Modal))
	}

	draw_notifications(app, cols)
}

modal_height :: proc(t: ModalType) -> int {
	#partial switch t {
	case .Download: return 6
	case .Delete:   return 7
	case:           return 0
	}
}

draw_chat_info :: proc(app: ^App, top: Rect, bottom: Rect) {
	// separator along left edge of entire pane
	set_fg(app.pl, GRAY_DARK)
	for y in top.y ..< top.y + top.h {
		nc.putstr_yx(app.pl, y, top.x, "│")
	}
	for y in bottom.y ..< bottom.y + bottom.h {
		nc.putstr_yx(app.pl, y, bottom.x, "│")
	}
	reset_fg(app.pl)

	if app.active_idx < 0 {return}
	ci := &app.chats[app.active_idx]

	// ── top half: chat info ──
	set_fg(app.pl, PURPLE)
	nc.putstr_yx(app.pl, top.y, top.x + 2, "Chat Info")
	reset_fg(app.pl)

	set_fg(app.pl, GRAY)
	nc.putstr_yx(app.pl, top.y + 2, top.x + 2, fmt.tprintf("ID: %d", ci.id))
	nc.putstr_yx(
		app.pl,
		top.y + 3,
		top.x + 2,
		fmt.tprintf("read_inbox:  %d", ci.last_read_inbox_msg_id),
	)
	nc.putstr_yx(
		app.pl,
		top.y + 4,
		top.x + 2,
		fmt.tprintf("read_outbox: %d", ci.last_read_outbox_msg_id),
	)
	nc.putstr_yx(app.pl, top.y + 5, top.x + 2, fmt.tprintf("unread:      %d", ci.unread_count))
	reset_fg(app.pl)

	// ── bottom half: message under cursor ──
	set_fg(app.pl, PURPLE)
	nc.putstr_yx(app.pl, bottom.y + 1, bottom.x + 2, "Cursor Message")
	reset_fg(app.pl)

	cursor_idx := get_cursor_idx(ci)
	if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
		msg := &ci.messages[cursor_idx]
		set_fg(app.pl, GRAY)
		nc.putstr_yx(app.pl, bottom.y + 3, bottom.x + 2, fmt.tprintf("ID:      %d", msg.id))
		nc.putstr_yx(app.pl, bottom.y + 4, bottom.x + 2, fmt.tprintf("date:    %d", msg.date))
		nc.putstr_yx(app.pl, bottom.y + 5, bottom.x + 2, fmt.tprintf("sender:  %d", msg.sender_id))
		nc.putstr_yx(app.pl, bottom.y + 6, bottom.x + 2, fmt.tprintf("outgoing: %v", msg.outgoing))
		nc.putstr_yx(app.pl, bottom.y + 7, bottom.x + 2, fmt.tprintf("edited:   %v", msg.edited))
		nc.putstr_yx(app.pl, bottom.y + 8, bottom.x + 2, fmt.tprintf("forwarded:%v", msg.forwarded))
		nc.putstr_yx(app.pl, bottom.y + 9, bottom.x + 2, fmt.tprintf("reply_to: %d", msg.reply_to_msg_id))
		nc.putstr_yx(app.pl, bottom.y + 10, bottom.x + 2, fmt.tprintf("pending:  %v", msg.pending))
		reset_fg(app.pl)
	}
}

@(private)
api_id :: 24614464
@(private)
api_hash :: "492ccf98c3407bccda87a6f9f410bdde"
@(private)
test_dc :: false
