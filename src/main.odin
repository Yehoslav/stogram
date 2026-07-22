package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:time"
import "core:mem"

import nc "notcurses"
import "tdlib"

TDLibEvent :: struct {
	obj: json.Object,
}
KeyPress :: nc.NcInput
EditorPoll :: struct {}
PasteMsg   :: struct { text: string }

Msg :: union {
	TDLibEvent,
	KeyPress,
	EditorPoll,
	PasteMsg,
}

MAX_VIEWPORT_SIZE :: 500

ChatInfo :: struct {
	id:                       i64,
	title:                    string,
	order:                    i64,
	user_id:                  i64,
	messages:                 [dynamic]MessageInfo,
	msg_cursor_id:            i64,
	msg_scroll:               int,
	loaded:                   bool,
	last_read_outbox_msg_id:  i64,
	last_read_inbox_msg_id:   i64,
	unread_count:             i64,
	top_loaded:               bool,
	bot_loaded:               bool,
	history_generation:       u64,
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
	id:              i64,
	chat_id:         i64,
	sender_id:       i64,
	content:         string,
	date:            i64,
	outgoing:        bool,
	sender_is_user:  bool,
	reply_to_msg_id: i64,
	media_type:      MediaType,
	file_id:         i32,
	file_local_path: string,
	caption:         string,
	pending:         bool,
	edited:          bool,
	forwarded:       bool,
	forward_from_name: string,
	reply_to_content: string,
	reply_to_sender:  string,
}

HistoryMode :: enum {
	Initial,
	Older,
	Newer,
	AroundReply,
	ReplyPrefetch,
}

HistoryRequest :: struct {
	token:       string,
	chat_id:     i64,
	mode:        HistoryMode,
	target_id:   i64,
	generation:  u64,
	only_local:  bool,
}

UserInfo :: struct {
	id:           i64,
	display_name: string,
	online:       bool,
	last_seen:    i64,
}

ReplyTarget :: struct {
	msg_id:  i64,
	sender:  string,
	snippet: string,
}

AuthStep :: enum {
	Init,
	WaitTdlibParams,
	EnterPhone,
	WaitCode,
	EnterCode,
	WaitPassword,
	EnterPassword,
	Ready,
	Closing,
}

FocusPane :: enum {
	Auth,
	Chats,
	Messages,
}

FrameLayout :: struct {
	body:      Rect,
	chats:     Rect,
	messages:  Rect,
	chat_info: Rect,
}

ModalType :: enum {
	None,
	Delete,
	Download,
}

App :: struct {
	ncs:                 ^nc.Notcurses,
	pl:                  ^nc.Plane,
	td:                  tdlib.Client,
	auth_step:           AuthStep,
	focus:               FocusPane,
	fl:                  FrameLayout,
	input_box:           InputBox,
	prompt_buf:          strings.Builder,
	info_buf:            strings.Builder,
	status_buf:          strings.Builder,
	phone:               string,
	chats:               [dynamic]ChatInfo,
	chat_sel:            int,
	chat_scroll:         int,
	active_idx:          int,
	active_chat:         i64,
	users:               map[i64]UserInfo,
	sticker_planes:      [dynamic]^nc.Plane,
	editor_waiting:      bool,
	editor_proc:         os.Process,
	editor_path:         string,
	editor_chat_id:      i64,
	editor_initial_text: string,
	editor_name:         string,
	modal_type:          ModalType,
	modal_active:        bool,
	modal_chat_id:       i64,
	modal_msg_id:        i64,
	modal_revoke:        bool,
	show_chat_info:      bool,
	notifications: [dynamic]Notification,
	splash_shown: bool,
	next_history_token: u64,
	pending_history: map[string]HistoryRequest,
	pending_single_replies: map[string]struct{chat_id: i64, referring_msg_id: i64},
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
		mem.tracking_allocator_init(&track,	context.allocator)
		context.allocator =	mem.tracking_allocator(&track)

		defer {
			if len(track.allocation_map) > 0 {
				log.infof("=== %v	allocations	not	freed: ===\n", len(track.allocation_map))
				for	_, entry in	track.allocation_map {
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
	defer tdlib.destroy(&td)

	plane := nc.stdplane(ncs)

	app := App {
		ncs             = ncs,
		pl              = plane,
		td              = td,
		auth_step       = .Init,
		focus           = .Auth,
		chats           = make([dynamic]ChatInfo),
		active_idx      = -1,
		users           = make(map[i64]UserInfo),
		pending_history = make(map[string]HistoryRequest),
		pending_single_replies = make(map[string]struct{chat_id: i64, referring_msg_id: i64}),
		sticker_planes  = make([dynamic]^nc.Plane),
	}
	input_box_init(&app.input_box)
	strings.builder_init_len_cap(&app.status_buf, 0, 256)
	strings.builder_init_len_cap(&app.info_buf, 0, 256)
	strings.builder_init_len_cap(&app.prompt_buf, 0, 256)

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
		strings.builder_destroy(&app.info_buf)
		strings.builder_destroy(&app.prompt_buf)
		delete(app.input_box.text)
	}


	app.auth_step = .WaitTdlibParams
	// start_session() // INFO: For debugging

	app_loop(&app)
}

app_loop :: proc(app: ^App) {
	msgs: [dynamic]Msg
	defer delete(msgs)

	for app.auth_step != .Closing {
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
	val, ok := tdlib.receive(&app.td, 0)
	if ok {
		if obj, obj_ok := val.(json.Object); obj_ok {
			append(msgs, Msg(TDLibEvent{obj}))
		}
		for {
			val, ok := tdlib.receive(&app.td, 0)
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
				_ = 2+2
			}
			append(&key_buf, ni.id)
			append(msgs, Msg(KeyPress(ni)))
		} else {
			break
		}
	}
	key_start := len(msgs) - len(key_buf)

	if len(key_buf) >= 12 {
		MARKER_LEN :: 6  // esc + '[' + '2' + '0' + '0'/'1' + '~'
		start_idx := -1
		for i := 0; i <= len(key_buf) - MARKER_LEN; i += 1 {
			if key_buf[i] == 27 && key_buf[i+1] == '[' &&
			   key_buf[i+2] == '2' && key_buf[i+3] == '0' &&
			   key_buf[i+4] == '0' && key_buf[i+5] == '~' {
				start_idx = i
				break
			}
		}
		if start_idx >= 0 {
			end_idx := -1
			for i := start_idx + MARKER_LEN; i <= len(key_buf) - MARKER_LEN; i += 1 {
				if key_buf[i] == 27 && key_buf[i+1] == '[' &&
				   key_buf[i+2] == '2' && key_buf[i+3] == '0' &&
				   key_buf[i+4] == '1' && key_buf[i+5] == '~' {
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
				paste_text := strings.clone(strings.to_string(sb), allocator=context.temp_allocator)

				// Remove paste key events from msgs
				rem_start := key_start + start_idx
				rem_end   := key_start + end_idx + MARKER_LEN
				for i := rem_end - 1; i >= rem_start; i -= 1 {
					ordered_remove(msgs, i)
				}
				append(msgs, Msg(PasteMsg{paste_text}))
			}
		}
	}

	if app.editor_waiting {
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
			input_box_ensure_cursor_visible(&app.input_box, app.fl.messages.w - INPUT_PREFIX_WIDTH)
		}
	}
}

handle_key :: proc(app: ^App, ni: nc.NcInput) {
	if ni.evtype == nc.EventType.Release {return}
	key := ni.id
	ch := rune(ni.eff_text[0])
	if ch == 0 {ch = key}

	if key == 'q' && !app.input_box.is_typing {
		if app.editor_waiting {
			_ = os.process_kill(app.editor_proc)
			app.editor_waiting = false
			cleanup_editor(app)
		}
		tdlib.send(&app.td, tdlib.close())
		app.auth_step = .Closing
		return
	}
	if key == '\t' || key == 9 {
		if app.focus == .Chats && app.active_idx >= 0 {app.focus = .Messages; return}
		if app.focus == .Messages {app.focus = .Chats; return}
		return
	}

	if key == 4 || (key == 68 && ni.modifiers - {.NUMLOCK} == {.CTRL}) {
		if app.focus == .Messages && app.active_idx >= 0 && !app.input_box.is_typing && !app.editor_waiting {
			ci := &app.chats[app.active_idx]
			cursor_idx := get_cursor_idx(ci)
			if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
				app.modal_active = true
				app.modal_type = .Delete
				app.modal_chat_id = app.active_chat
				app.modal_msg_id = ci.messages[cursor_idx].id
				app.modal_revoke = true
			}
		}
		return
	}

	if app.modal_active {
		if key == 27 || key == 'n' {app.modal_active = false; return}
		if app.modal_type == .Delete && key == 't' {app.modal_revoke = !app.modal_revoke; return}
		if key == 'y' || key == 10 || key == 13 || key == nc.NCKEY_ENTER {
			#partial switch app.modal_type {
			case .Delete:
				tdlib.send(
					&app.td,
					tdlib.delete_messages(app.modal_chat_id, {app.modal_msg_id}, app.modal_revoke),
				)
				app.modal_active = false
				if app.active_chat == app.modal_chat_id && app.active_idx >= 0 {
					ci := &app.chats[app.active_idx]
					for i in 0 ..< len(ci.messages) {
						if ci.messages[i].id == app.modal_msg_id {
							destroy_message(&ci.messages[i])
							ordered_remove(&ci.messages, i)
							if ci.msg_cursor_id == app.modal_msg_id {
								ci.msg_cursor_id = 0
							}
							break
						}
					}
				}
				push_notification(app, "Message deleted")
			case .Download:
				if app.active_idx >= 0 {
					ci := &app.chats[app.active_idx]
					for i in 0 ..< len(ci.messages) {
						if ci.messages[i].id == app.modal_msg_id {
							msg := &ci.messages[i]
							if msg.file_id != 0 {
								tdlib.send(&app.td, tdlib.download_file(msg.file_id))
								push_notification(app, "Downloading...")
							}
							break
						}
					}
				}
				app.modal_active = false
			case:
				app.modal_active = false
			}
			return
		}
		return
	}

	if update_auth(app, ni) {return}
	if app.focus == .Messages && app.active_idx >= 0 && app.input_box.is_typing {
		avail_w := app.fl.messages.w
		#partial switch input_box_process_key(&app.input_box, ni, avail_w) {
		case .Submitted:
			text := input_box_text(&app.input_box)
			if len(text) > 0 {
				if app.input_box.editing_msg_id != 0 {
					tdlib.send(
						&app.td,
						tdlib.edit_message_text(app.active_chat, app.input_box.editing_msg_id, text),
					)
				} else if app.input_box.reply_target.msg_id != 0 {
					tdlib.send(
						&app.td,
						tdlib.send_message_with_reply(
							app.active_chat,
							text,
							app.input_box.reply_target.msg_id,
						),
					)
				} else {
					tdlib.send(&app.td, tdlib.send_message(app.active_chat, text))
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
	if key == 'r' && ni.modifiers - {.NUMLOCK} == {.CTRL} && app.focus == .Messages && app.active_idx >= 0 {
		push_notification(app, "Refreshing chat info...")
		tdlib.send(&app.td, tdlib.get_chat(app.active_chat))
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
	nc.clear_style(app.pl)
	reset_fg(app.pl)

	set_fg(app.pl, GRAY)
	nc.putstr_yx(app.pl, 0, cols - 20, strings.to_string(app.status_buf))
	reset_fg(app.pl)

	if app.focus == .Auth {
		draw_auth(app, rows, cols)
		return
	}

	if len(app.chats) > 0 && app.active_idx < 0 {preview_chat(app, app.chat_sel)}
	show_splash := len(app.chats) == 0 || app.active_idx < 0 || !app.chats[app.active_idx].loaded
	// Splash screen while chats are loading
	if !app.splash_shown && show_splash {
		set_fg(app.pl, CYAN)
		nc.putstr_yx(app.pl, rows / 2 - 1, cols / 2 - 15, "Loading chats and messages...")
		reset_fg(app.pl)
		draw_notifications(app, cols)
		return
	}
	app.splash_shown = true

	lo: LayoutBuilder
	layout_begin(&lo, .Horizontal, Rect{0, 1, cols, rows - 1})
	layout_pane(&lo, "chats", 25)
	layout_pane(&lo, "messages", -1)
	if app.show_chat_info {
		layout_pane(&lo, "chat_info", 30)
	}
	layout_solve(&lo)

	app.fl.body = Rect{0, 1, cols, rows - 1}
	app.fl.chats = layout_get(&lo, "chats")
	app.fl.messages = layout_get(&lo, "messages")
	if app.show_chat_info {
		app.fl.chat_info = layout_get(&lo, "chat_info")
	}
	layout_destroy(&lo)

	draw_chat_list(app, app.fl.chats)
	if app.active_idx >= 0 {
		draw_messages(app, app.fl.messages)
	} else {
		set_fg(app.pl, GRAY_DIM)
		nc.putstr_yx(app.pl, app.fl.messages.y + app.fl.messages.h / 2, app.fl.messages.x + 4, "Select a chat")
		reset_fg(app.pl)
	}
	if app.show_chat_info {
		draw_chat_info(app, app.fl.chat_info)
	}

	draw_notifications(app, cols)
	draw_modal(app, rows, cols)

}

draw_modal :: proc(app: ^App, rows: int, cols: int) {
	if !app.modal_active {return}
	W :: 36
	H: int
	if app.modal_type == .Download {
		H = 6
	} else {
		H = 7
	}
	x := cols / 2 - W / 2
	y := rows / 2 - H / 2

	set_bg(app.pl, GRAY_DARKER)
	for dy in 0 ..< H {
		nc.putstr_yx(app.pl, y + dy, x, fmt.tprintf("%*s", W, " "))
	}

	set_fg(app.pl, CYAN)
	horiz, _ := strings.repeat("─", W - 2, context.temp_allocator)
	nc.putstr_yx(app.pl, y, x, fmt.tprintf("┌%s┐", horiz))
	nc.putstr_yx(app.pl, y + H - 1, x, fmt.tprintf("└%s┘", horiz))
	for dy in 1 ..< H - 1 {
		nc.putstr_yx(app.pl, y + dy, x, "│")
		nc.putstr_yx(app.pl, y + dy, x + W - 1, "│")
	}
	reset_fg(app.pl)

	#partial switch app.modal_type {
	case .Delete:
		set_fg(app.pl, CYAN)
		nc.putstr_yx(app.pl, y + 1, x + 2, "Delete this message?")
		reset_fg(app.pl)

		check := " "
		if app.modal_revoke {check = "✓"}
		set_fg(app.pl, GRAY_LIGHT)
		nc.putstr_yx(app.pl, y + 3, x + 2, fmt.tprintf("[%s] Delete for everyone", check))
		reset_fg(app.pl)

		set_fg(app.pl, GRAY_DIM)
		nc.putstr_yx(app.pl, y + 5, x + 2, "y=yes  n=no  t=toggle")
		reset_fg(app.pl)
	case .Download:
		set_fg(app.pl, CYAN)
		nc.putstr_yx(app.pl, y + 1, x + 2, "Download this file?")
		reset_fg(app.pl)

		set_fg(app.pl, GRAY_LIGHT)
		nc.putstr_yx(app.pl, y + 3, x + 2, "[y] Download   [n] Cancel")
		reset_fg(app.pl)

		set_fg(app.pl, GRAY_DIM)
		nc.putstr_yx(app.pl, y + 4, x + 2, "y=yes  n=no")
		reset_fg(app.pl)
	case:
		{}
	}
	reset_bg(app.pl)
}

draw_chat_info :: proc(app: ^App, r: Rect) {
	// separator along left edge
	set_fg(app.pl, GRAY_DARK)
	for y in r.y ..< r.y + r.h {
		nc.putstr_yx(app.pl, y, r.x, "│")
	}
	reset_fg(app.pl)

	if app.active_idx < 0 {return}
	ci := &app.chats[app.active_idx]
	mid := r.y + r.h / 2

	// ── top half: chat info ──
	set_fg(app.pl, PURPLE)
	nc.putstr_yx(app.pl, r.y, r.x + 2, "Chat Info")
	reset_fg(app.pl)

	set_fg(app.pl, GRAY)
	nc.putstr_yx(app.pl, r.y + 2, r.x + 2, fmt.tprintf("ID: %d", ci.id))
	nc.putstr_yx(app.pl, r.y + 3, r.x + 2, fmt.tprintf("read_inbox:  %d", ci.last_read_inbox_msg_id))
	nc.putstr_yx(app.pl, r.y + 4, r.x + 2, fmt.tprintf("read_outbox: %d", ci.last_read_outbox_msg_id))
	nc.putstr_yx(app.pl, r.y + 5, r.x + 2, fmt.tprintf("unread:      %d", ci.unread_count))
	reset_fg(app.pl)

	// ── horizontal separator ──
	set_fg(app.pl, GRAY_DARK)
	for x in r.x + 1 ..< r.x + r.w {
		nc.putstr_yx(app.pl, mid, x, "─")
	}
	reset_fg(app.pl)

	// ── bottom half: message under cursor ──
	set_fg(app.pl, PURPLE)
	nc.putstr_yx(app.pl, mid + 1, r.x + 2, "Cursor Message")
	reset_fg(app.pl)

	cursor_idx := get_cursor_idx(ci)
	if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
		msg := &ci.messages[cursor_idx]
		set_fg(app.pl, GRAY)
		nc.putstr_yx(app.pl, mid + 3, r.x + 2, fmt.tprintf("ID:      %d", msg.id))
		nc.putstr_yx(app.pl, mid + 4, r.x + 2, fmt.tprintf("date:    %d", msg.date))
		nc.putstr_yx(app.pl, mid + 5, r.x + 2, fmt.tprintf("sender:  %d", msg.sender_id))
		nc.putstr_yx(app.pl, mid + 6, r.x + 2, fmt.tprintf("outgoing: %v", msg.outgoing))
		nc.putstr_yx(app.pl, mid + 7, r.x + 2, fmt.tprintf("edited:   %v", msg.edited))
		nc.putstr_yx(app.pl, mid + 8, r.x + 2, fmt.tprintf("forwarded:%v", msg.forwarded))
		nc.putstr_yx(app.pl, mid + 9, r.x + 2, fmt.tprintf("reply_to: %d", msg.reply_to_msg_id))
		nc.putstr_yx(app.pl, mid + 10, r.x + 2, fmt.tprintf("pending:  %v", msg.pending))
		reset_fg(app.pl)
	}
}

@(private)
api_id :: 24614464
@(private)
api_hash :: "492ccf98c3407bccda87a6f9f410bdde"
@(private)
test_dc :: false
