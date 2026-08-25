package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:os"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

import nc "notcurses"
import "tdlib"
import tui "tui_layout"

TDLibEvent :: struct {
	obj: json.Object,
}
KeyPress :: nc.NcInput
EditorPoll :: struct {}
AttachPoll :: struct {}
PasteMsg :: struct {
	text: string,
}

Msg :: union {
	TDLibEvent,
	KeyPress,
	EditorPoll,
	AttachPoll,
	PasteMsg,
}

MAX_VIEWPORT_SIZE :: 300

UserInfo :: struct {
	id:           i64,
	username:     string,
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
	theme:                  UI_Theme,
	auth:                   Auth,
	focus:                  FocusPane,
	ui:                     tui.Context,
	cached_root_width:      int,
	input_box:              InputBox,
	status_buf:             strings.Builder,
	title_buf:              strings.Builder,
	chats:                  [dynamic]ChatInfo,
	chat_sel:               int,
	chat_scroll:            int,
	active_idx:             int,
	active_chat:            i64,
	users:                  map[i64]UserInfo,
	my_user_id:             i64,
	my_username:            string,
	editor:                 Editor,
	modal:                  Modal,
	show_chat_info:         bool,
	subprocesses:           [dynamic]Proc_Entry,
	procs_panel:            Procs_Panel,
	notifications:          [dynamic]Notification,
	next_history_token:     u64,
	pending_history:        map[string]HistoryRequest,
	pending_single_replies: map[string]struct {
		chat_id:          i64,
		referring_msg_id: i64,
	},
	search:                 SearchState,
	chat_search:            ChatSearch,
	yank_chat_id:           i64,
	yank_msg_ids:           [dynamic]i64,
	attach:                 Attach,
	msg_content_id:         tui.UI_ID,
	cursor_row_id:          tui.UI_ID,
	scroll_anchor_id:       i64,
	scroll_anchor_rel:      int,
	msg_count_prev:         int,
}


PID_FILE :: "/tmp/stogram.pid"

check_single_instance :: proc() -> bool {
	fd, err := os.open(PID_FILE, {.Write, .Create, .Excl})
	if err == nil {
		defer os.close(fd)
		pid_str := fmt.tprintf("%d\n", os.get_pid())
		_, _ = os.write(fd, transmute([]byte)pid_str)
		return true
	}
	data, read_err := os.read_entire_file(PID_FILE, context.temp_allocator)
	if read_err == nil && len(data) > 0 {
		pid := strings.trim_right(string(data), "\n\r")
		if len(pid) > 0 {
			comm_path := fmt.tprintf("/proc/%s/comm", pid)
			if comm_data, comm_err := os.read_entire_file(comm_path, context.temp_allocator); comm_err == nil {
				comm := strings.trim_right(string(comm_data), "\n\r")
				if comm == "stogram" {
					fmt.eprintfln(
						"WARNING: StoGram is already running (PID %s).\n" +
						"Close the other instance or remove %s",
						pid, PID_FILE,
					)
					return false
				}
			}
		}
	}
	os.remove(PID_FILE)
	fd2, err2 := os.open(PID_FILE, {.Write, .Create, .Trunc})
	if err2 != nil {return true}
	defer os.close(fd2)
	pid_str := fmt.tprintf("%d\n", os.get_pid())
	_, _ = os.write(fd2, transmute([]byte)pid_str)
	return true
}

cleanup_pid_file :: proc() {
	os.remove(PID_FILE)
}

main :: proc() {
	if !check_single_instance() {
		fmt.eprintln("WARNING: StoGram is already running in another terminal.")
		fmt.eprintln("Close the other instance or remove /tmp/stogram.pid")
		os.exit(1)
	}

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

	tdlib.set_log_file_path("stogram_td.log")
	tdlib.set_log_verbosity(3)

	td := tdlib.create()
	defer tdlib.destroy(td)

	ncs, ok := nc.init()
	if !ok {
		fmt.eprintln("ERROR: failed to initialize notcurses")
		os.exit(1)
	}
	defer nc.destroy(ncs)
	_, _ = os.write(os.stdout, []u8{0x1b, '[', '?', '2', '0', '0', '4', 'h'})

	plane := nc.stdplane(ncs)

	app := App {
		ncs                    = ncs,
		pl                     = plane,
		td                     = td,
		theme                  = stoogram_theme,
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
	}
	input_box_init(&app.input_box)
	strings.builder_init_len_cap(&app.status_buf, 0, 256)
	strings.builder_init_len_cap(&app.title_buf, 0, 128)
	strings.builder_init_len_cap(&app.auth.info_buf, 0, 256)
	strings.builder_init_len_cap(&app.auth.prompt_buf, 0, 256)

	defer {
		cleanup_pid_file()
		for &chat in &app.chats do destroy_chat(&chat)
		delete(app.chats)
		tui.destroy_graphic_planes(&app.ui)
		tui.destroy(&app.ui)
		for _, user in app.users do delete(user.display_name)
		delete(app.users)
		for token, _ in app.pending_history do delete(token)
		delete(app.pending_history)
		for token, _ in app.pending_single_replies do delete(token)
		delete(app.pending_single_replies)
		destroy_search(&app.search)
		delete(app.chat_search.query)
		delete(app.chat_search.matches)
		clear_attachments(&app)
		cleanup_attach_tmp(&app)
		delete(app.attach.files)
		delete(app.yank_msg_ids)
		strings.builder_destroy(&app.status_buf)
		strings.builder_destroy(&app.title_buf)
		strings.builder_destroy(&app.auth.info_buf)
		strings.builder_destroy(&app.auth.prompt_buf)
		delete(app.input_box.text)
	}


	app.auth.step = .WaitTdlibParams
	// start_session() // INFO: For debugging
	// defer stop_session()

	app_loop(&app)
}

app_loop :: proc(app: ^App) {
	msgs: [dynamic]Msg
	waiting: Editor
	defer delete(msgs)

	for app.auth.step != .Closing {
		free_all(context.temp_allocator)
		clear(&msgs)
		poll_events(app, &msgs)
		reap_subprocesses(app)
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
	if app.attach.waiting {
		append(msgs, Msg(AttachPoll{}))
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
	case AttachPoll:
		handle_attach_done(app)
	case PasteMsg:
		if app.focus == .Messages && app.active_idx >= 0 && app.input_box.is_typing {
			input_box_add_text(&app.input_box, m.text)
			input_box_ensure_cursor_visible(
				&app.input_box,
				max(app.cached_root_width - 25 - (app.show_chat_info ? 30 : 0) - INPUT_PREFIX_WIDTH, 1),
			)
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
		for &e in app.subprocesses {
			_ = os.process_kill(e.process)
			delete(e.label)
		}
		delete(app.subprocesses)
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
			if len(ci.marked) > 0 {
				app.modal.active = true
				app.modal.type = .Delete
				app.modal.chat_id = app.active_chat
				app.modal.msg_id = 0
				app.modal.msg_ids = make([dynamic]i64)
				for id, _ in ci.marked {
					append(&app.modal.msg_ids, id)
				}
				app.modal.revoke = true
			} else if cursor_idx < count(&ci.messages) {
				app.modal.active = true
				app.modal.type = .Delete
				app.modal.chat_id = app.active_chat
				app.modal.msg_id = get(&ci.messages, cursor_idx).id
				app.modal.msg_ids = nil
				app.modal.revoke = true
			}
		}
		return
	}

	if handle_modal_key(app, key) {return}
	if handle_search_key(app, ni) {return}
	if handle_chat_search_key(app, ni) {return}
	if update_auth(app, ni) {return}

	if app.procs_panel.open {
		if handle_procs_panel_key(app, ni) {return}
	} else if key == 'P' && !app.input_box.is_typing && !app.editor.waiting &&
	          !app.search.active && !app.chat_search.active &&
	          len(app.chats) > 0 {
		app.procs_panel.open = true
		app.procs_panel.sel = 0
		return
	}

	if ni.modifiers - {.NUMLOCK, .SHIFT} == {.ALT} && key == 'a' &&
	   !app.input_box.is_typing && !app.editor.waiting && !app.attach.waiting &&
	   !app.search.active && !app.chat_search.active && !app.procs_panel.open &&
	   app.focus == .Messages && app.active_idx >= 0 {
		launch_file_picker(app, true)
		return
	}

	if key == '/' && !app.search.active &&
	   app.focus == .Messages && app.active_idx >= 0 &&
	   !app.input_box.is_typing && !app.editor.waiting {
		app.search.active = true
		clear(&app.search.query)
		app.search.pending = false
		app.search.total = 0
		app.search.match_idx = 0
		clear(&app.search.match_ids)
		app.search.chat_id = app.active_chat
		return
	}

	if key == '/' && !app.chat_search.active &&
	   app.focus == .Chats && len(app.chats) > 0 &&
	   !app.input_box.is_typing && !app.editor.waiting {
		start_chat_search(app)
		return
	}

	if app.focus == .Messages && app.active_idx >= 0 &&
	   !app.input_box.is_typing && !app.editor.waiting && !app.search.active {
		if key == 'n' && len(app.search.match_ids) > 0 {
			search_navigate(app, true)
			return
		}
		if key == 'N' && len(app.search.match_ids) > 0 {
			search_navigate(app, false)
			return
		}
		if ni.modifiers - {.NUMLOCK} == {.CTRL} && (key == 's' || key == 'S') &&
		   len(app.search.results) > 0 {
			search_save_to_file(app)
			return
		}
	}

	if app.focus == .Chats && !app.chat_search.active &&
	   !app.input_box.is_typing && !app.editor.waiting {
		if key == 'n' && len(app.chat_search.matches) > 0 {
			chat_search_navigate(app, true)
			return
		}
		if key == 'N' && len(app.chat_search.matches) > 0 {
			chat_search_navigate(app, false)
			return
		}
	}

	if app.focus == .Messages && app.active_idx >= 0 && app.input_box.is_typing {
		if ni.modifiers - {.NUMLOCK, .SHIFT} == {.ALT} && key == 'a' {
			if app.input_box.editing_msg_id != 0 {
				push_notification(app, "Cannot attach while editing")
			} else {
				launch_file_picker(app, false)
			}
			return
		}
		avail_w := app.cached_root_width - 25 - (app.show_chat_info ? 30 : 0)
		#partial switch input_box_process_key(&app.input_box, ni, avail_w) {
		case .Submitted:
			text := input_box_text(&app.input_box)
			defer delete(text)
			n_attach := len(app.attach.files)
			if n_attach > 0 {
				reply_id := app.input_box.reply_target.msg_id
				send_attachments(app, app.active_chat, text, reply_id)
			} else if len(text) > 0 {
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
			clear_attachments(app)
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
	screen := tui.Rect{0, 0, cols, rows}
	tui.destroy_graphic_planes(&app.ui)
	tui.begin_frame(&app.ui, screen)
	app.cached_root_width = cols

	if app.focus == .Auth {
		build_auth(app)
	} else {
		build_header(app)
		if tui.begin_box(&app.ui, "body", .Horizontal, tui.fill()) {
			chat_list_content(app, rows - 1)
			build_messages_and_input(app)
			if app.show_chat_info do build_chat_info(app)
		}
		if len(app.search.match_ids) > 0 && !app.search.active &&
		   app.active_chat == app.search.chat_id {
			q := utf8.runes_to_string(app.search.query[:])
			defer delete(q)
			status := fmt.tprintf(" /%s  [%d/%d]", q, app.search.match_idx + 1, len(app.search.match_ids))
			tui.text(&app.ui, "title", tui.fixed_h(1), status, app.theme.text_dim, {}, {})
		} else if app.active_idx >= 0 && len(app.chats[app.active_idx].marked) > 0 {
			status := fmt.tprintf(" %d marked", len(app.chats[app.active_idx].marked))
			tui.text(&app.ui, "title", tui.fixed_h(1), status, app.theme.selection_bg, {}, {})
		} else {
			tui.text(&app.ui, "title", tui.fixed_h(1), "", app.theme.accent, {}, {})
		}
	}

	build_modal(app)
	build_search_bar(app)
	build_chat_search_bar(app)
	build_procs_panel(app)
	build_notifications(app, cols)

	tui.solve(&app.ui)
	sync_msg_scroll(app)
	tui.clip_all(&app.ui)
	tui.emit_tree(&app.ui)
	tui.emit_floating(&app.ui)

	tui.render_commands(&app.ui, app.pl, app.ncs)
}

build_header :: proc(app: ^App) {
	if tui.begin_box(&app.ui, "header", .Horizontal, tui.fixed_h(1)) {
		if tui.begin_box(&app.ui, "header_title", .Horizontal, tui.fill()) {
			strings.builder_reset(&app.title_buf)
			if app.my_username != "" {
				strings.write_string(&app.title_buf, app.my_username)
				strings.write_string(&app.title_buf, "@stogram")
			} else {
				strings.write_string(&app.title_buf, "StoGram")
			}
			if app.active_idx >= 0 {
				strings.write_string(&app.title_buf, ":")
				strings.write_string(&app.title_buf, app.chats[app.active_idx].title)
			}
			tui.text(&app.ui, "title", tui.fill(), strings.to_string(app.title_buf), app.theme.accent, {}, {.Bold})
		}
	}
}

build_chat_info :: proc(app: ^App) {
	if app.active_idx < 0 do return
	if tui.begin_box(&app.ui, "chat_info", .Horizontal, tui.fixed_w(30)) {
		if tui.begin_box(&app.ui, "info_content", .Vertical, tui.fill()) {
			ci := &app.chats[app.active_idx]

			tui.text(&app.ui, "hdr1", tui.fixed_h(1), "Chat Info", app.theme.accent)
			tui.text(&app.ui, "id", tui.fixed_h(1), fmt.tprintf("ID: %d", ci.id), app.theme.text_secondary)
			tui.text(&app.ui, "ri", tui.fixed_h(1), fmt.tprintf("read_inbox:  %d", ci.last_read_inbox_msg_id), app.theme.text_secondary)
			tui.text(&app.ui, "ro", tui.fixed_h(1), fmt.tprintf("read_outbox: %d", ci.last_read_outbox_msg_id), app.theme.text_secondary)
			tui.text(&app.ui, "ur", tui.fixed_h(1), fmt.tprintf("unread:      %d", ci.unread_count), app.theme.text_secondary)

			tui.leaf(&app.ui, "spacer", tui.fill())

			tui.text(&app.ui, "hdr2", tui.fixed_h(1), "Cursor Message", app.theme.accent)

			cursor_idx := get_cursor_idx(ci)
			if cursor_idx < count(&ci.messages) {
				msg := get(&ci.messages, cursor_idx)
				tui.text(&app.ui, "mid",   tui.fixed_h(1), fmt.tprintf("ID:      %d", msg.id), app.theme.text_secondary)
				tui.text(&app.ui, "mdate", tui.fixed_h(1), fmt.tprintf("date:    %d", msg.date), app.theme.text_secondary)
				tui.text(&app.ui, "msend", tui.fixed_h(1), fmt.tprintf("sender:  %d", msg.sender_id), app.theme.text_secondary)
				tui.text(&app.ui, "mout",  tui.fixed_h(1), fmt.tprintf("outgoing: %v", msg.outgoing), app.theme.text_secondary)
				tui.text(&app.ui, "medt",  tui.fixed_h(1), fmt.tprintf("edited:   %v", msg.edited), app.theme.text_secondary)
				tui.text(&app.ui, "mfwd",  tui.fixed_h(1), fmt.tprintf("forwarded:%v", msg.forwarded), app.theme.text_secondary)
				tui.text(&app.ui, "mrep",  tui.fixed_h(1), fmt.tprintf("reply_to: %d", msg.reply_to_msg_id), app.theme.text_secondary)
				tui.text(&app.ui, "mpnd",  tui.fixed_h(1), fmt.tprintf("pending:  %v", msg.pending), app.theme.text_secondary)
			}
		}
	}
}

@(private)
api_id :: 24614464
@(private)
api_hash :: "492ccf98c3407bccda87a6f9f410bdde"
@(private)
test_dc :: false
