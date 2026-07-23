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

render_to_plane :: proc(ctx: ^tui.Context(^App), pl: ^nc.Plane, app: ^App) {
	render_subtree(ctx, 0, pl, app)

	// Render floating nodes (modal, notifications)
	for i in 0 ..< ctx.node_count {
		n := &ctx.nodes[i]
		if n.is_floating {
			r := n.calculated_rect
			if r.w > 0 && r.h > 0 {
				if n.style.bg[3] > 0 {
					nc.set_bg_rgb(pl, n.style.bg[0], n.style.bg[1], n.style.bg[2])
					for dy in 0 ..< r.h {
						nc.putstr_yx(pl, r.y + dy, r.x, fmt.tprintf("%*s", r.w, " "))
					}
					nc.set_bg_default(pl)
				}
				if len(n.style.text) > 0 {
					nc.set_bg_rgb(pl, n.style.bg[0], n.style.bg[1], n.style.bg[2])
					nc.set_fg_rgb(pl, n.style.fg[0], n.style.fg[1], n.style.fg[2])
					if n.style.text_style != {} {
						nc.set_style(pl, n.style.text_style)
					}
					text_x := r.x
					switch n.style.align {
					case .Right:
						text_x = r.x + r.w - string_visual_width(n.style.text)
					case .Center:
						text_x = r.x + (r.w - string_visual_width(n.style.text)) / 2
					case .Left:
						text_x = r.x
					}
					text_y := r.y
					switch n.style.valign {
					case .Middle:
						text_y = r.y + r.h / 2
					case .Bottom:
						text_y = r.y + r.h - 1
					case .Top:
						text_y = r.y
					}
					nc.putstr_yx(pl, text_y, text_x, n.style.text)
					nc.set_fg_default(pl)
					nc.set_bg_default(pl)
					if n.style.text_style != {} {
						nc.clear_style(pl)
					}
				}
				if n.style.fill_char != 0 {
					if n.style.fg[3] > 0 {
						nc.set_fg_rgb(pl, n.style.fg[0], n.style.fg[1], n.style.fg[2])
					}
					encoded, n_bytes := utf8.encode_rune(n.style.fill_char)
					fill_buf := make([]u8, r.w * n_bytes, context.temp_allocator)
					for i in 0 ..< r.w {
						copy(fill_buf[i * n_bytes:], encoded[:n_bytes])
					}
					nc.putstr_yx(pl, r.y, r.x, string(fill_buf))
					if n.style.fg[3] > 0 {
						nc.set_fg_default(pl)
					}
				}
				if n.style.render_proc != nil {
					n.style.render_proc(ctx, i, r, app)
				}
			}
		}
	}
}

@(private)
render_subtree :: proc(ctx: ^tui.Context(^App), node_idx: int, pl: ^nc.Plane, app: ^App) {
	node := &ctx.nodes[node_idx]
	r := node.calculated_rect
	s := &node.style

	if r.w > 0 && r.h > 0 {
		if s.bg[3] > 0 {
			nc.set_bg_rgb(pl, s.bg[0], s.bg[1], s.bg[2])
			for dy in 0 ..< r.h {
				nc.putstr_yx(pl, r.y + dy, r.x, fmt.tprintf("%*s", r.w, " "))
			}
			nc.set_bg_default(pl)
		}

		if s.fill_char != 0 {
			if s.fg[3] > 0 {
				nc.set_fg_rgb(pl, s.fg[0], s.fg[1], s.fg[2])
			}
			encoded, n_bytes := utf8.encode_rune(s.fill_char)
			fill_buf := make([]u8, r.w * n_bytes, context.temp_allocator)
			for i in 0 ..< r.w {
				copy(fill_buf[i * n_bytes:], encoded[:n_bytes])
			}
			nc.putstr_yx(pl, r.y, r.x, string(fill_buf))
			if s.fg[3] > 0 {
				nc.set_fg_default(pl)
			}
		}

		if s.draw_border {
			render_border_clipped(pl, r, s.fg, s.bg)
		}

		if len(s.text) > 0 {
			if s.text_style != {} {
				nc.set_style(pl, s.text_style)
			}
			nc.set_fg_rgb(pl, s.fg[0], s.fg[1], s.fg[2])
			text_x := r.x
			switch s.align {
			case .Right:
				text_x = r.x + r.w - string_visual_width(s.text)
			case .Center:
				text_x = r.x + (r.w - string_visual_width(s.text)) / 2
			case .Left:
				text_x = r.x
			}
			text_y := r.y
			switch s.valign {
			case .Middle:
				text_y = r.y + r.h / 2
			case .Bottom:
				text_y = r.y + r.h - 1
			case .Top:
				text_y = r.y
			}
			nc.putstr_yx(pl, text_y, text_x, s.text)
			nc.set_fg_default(pl)
			if s.text_style != {} {
				nc.clear_style(pl)
			}
		}

		if s.render_proc != nil {
			s.render_proc(ctx, node_idx, r, app)
		}
	}

	child := node.first_child
	for child != -1 {
		render_subtree(ctx, child, pl, app)
		child = ctx.nodes[child].next_sibling
	}
}

@(private)
render_border_clipped :: proc(pl: ^nc.Plane, r: tui.Rect, fg, bg: [4]u8) {
	if r.w < 2 || r.h < 2 {return}

	nc.set_fg_rgb(pl, fg[0], fg[1], fg[2])
	if bg[3] > 0 {
		nc.set_bg_rgb(pl, bg[0], bg[1], bg[2])
	}

	for x in r.x ..< r.x + r.w {
		nc.putstr_yx(pl, r.y, x, "─")
		nc.putstr_yx(pl, r.y + r.h - 1, x, "─")
	}
	for y in r.y ..< r.y + r.h {
		nc.putstr_yx(pl, y, r.x, "│")
		nc.putstr_yx(pl, y, r.x + r.w - 1, "│")
	}
	nc.putstr_yx(pl, r.y, r.x, "┌")
	nc.putstr_yx(pl, r.y, r.x + r.w - 1, "┐")
	nc.putstr_yx(pl, r.y + r.h - 1, r.x, "└")
	nc.putstr_yx(pl, r.y + r.h - 1, r.x + r.w - 1, "┘")

	nc.set_fg_default(pl)
	nc.set_bg_default(pl)
}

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
	theme:                  UI_Theme,
	auth:                   Auth,
	focus:                  FocusPane,
	ui:                     tui.Context(^App),
	cached_input_width:     int,
	cached_root_width:      int,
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
	if read_err == nil {
		if len(data) > 0 {
			pid := string(data)
			pid = strings.trim_right(pid, "\n\r")
			proc_path := fmt.tprintf("/proc/%s/status", pid)
			if fi, fi_err := os.stat(proc_path, context.temp_allocator); fi_err == nil {
				_ = fi
				fmt.eprintfln(
					"WARNING: StoGram is already running (PID %s).\n" +
					"Close the other instance or remove %s",
					pid, PID_FILE,
				)
				return false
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
		sticker_planes         = make([dynamic]^nc.Plane),
	}
	input_box_init(&app.input_box)
	app.ui.measure_text_proc = measure_tui_text
	strings.builder_init_len_cap(&app.status_buf, 0, 256)
	strings.builder_init_len_cap(&app.auth.info_buf, 0, 256)
	strings.builder_init_len_cap(&app.auth.prompt_buf, 0, 256)

	defer {
		cleanup_pid_file()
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
	waiting: Editor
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
			input_box_ensure_cursor_visible(
				&app.input_box,
				app.cached_input_width - INPUT_PREFIX_WIDTH,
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
		avail_w := app.cached_input_width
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

	screen := tui.Rect{0, 0, cols, rows}
	tui.begin_frame(&app.ui, screen)

	if app.focus == .Auth {
		// Auth mode: single full-screen node with render proc
		if tui.begin_box(&app.ui, "auth", .Vertical, tui.fill()) {
			node := tui.current_node(&app.ui)
			node.style.render_proc = auth_render
			node.style.app_data = rawptr(app)
			tui.end_box(&app.ui)
		}
	} else {
		// Header row
		if tui.begin_box(&app.ui, "header", .Horizontal, tui.fixed_h(1)) {
			if tui.begin_box(&app.ui, "header_title", .Horizontal, tui.fixed_w(10)) {
				node := tui.current_node(&app.ui)
				node.style.text = "StoGram"
				node.style.text_style = {.Bold}
				node.style.fg = {
					app.theme.accent.r,
					app.theme.accent.g,
					app.theme.accent.b,
					app.theme.accent.a,
				}
				tui.end_box(&app.ui)
			}
			if tui.begin_box(&app.ui, "header_status", .Horizontal, tui.fill()) {
				node := tui.current_node(&app.ui)
				node.style.text = strings.to_string(app.status_buf)
				node.style.fg = {
					app.theme.text_secondary.r,
					app.theme.text_secondary.g,
					app.theme.text_secondary.b,
					app.theme.text_secondary.a,
				}
				node.style.align = .Right
				tui.end_box(&app.ui)
			}
			tui.end_box(&app.ui)
		}

		// Body: horizontal layout
		if tui.begin_box(&app.ui, "body", .Horizontal, tui.fill()) {
			// Chat list
			if tui.begin_box(&app.ui, "chats", .Vertical, tui.fixed_w(25)) {
				node := tui.current_node(&app.ui)
				node.style.render_proc = chat_list_render
				node.style.app_data = rawptr(app)
				tui.end_box(&app.ui)
			}

			// Messages
			if tui.begin_box(&app.ui, "messages", .Vertical, tui.fill()) {
				build_messages(app)
				tui.end_box(&app.ui)
			}

			// Chat info (debug)
			if app.show_chat_info {
				if tui.begin_box(&app.ui, "chat_info", .Vertical, tui.fixed_w(30)) {
					node := tui.current_node(&app.ui)
					node.style.render_proc = chat_info_render
					node.style.app_data = rawptr(app)
					tui.end_box(&app.ui)
				}
			}

			tui.end_box(&app.ui)
		}
	}

	// Modal
	build_modal(app)

	// Notifications
	build_notifications(app, cols)

	// Solve geometry (3-pass)
	tui.solve(&app.ui)

	app.cached_root_width = cols
	app.cached_input_width = tui.get_node_rect_by_seed(&app.ui, "msg_input", screen).w

	// Clip + Render
	tui.clip_all(&app.ui)
	render_to_plane(&app.ui, app.pl, app)
}

measure_tui_text :: proc(text: string, avail_w: int) -> (width: int, height: int) {
	if avail_w <= 0 || len(text) == 0 {return 0, 1}
	vis_w := string_visual_width(text)
	width = min(vis_w, avail_w)
	height = max(vis_w / avail_w + 1, 1)
	return
}

modal_height :: proc(t: ModalType) -> int {
	#partial switch t {
	case .Download:
		return 6
	case .Delete:
		return 7
	case:
		return 0
	}
}

chat_info_render :: proc(ctx: ^tui.Context(^App), node_idx: int, r: tui.Rect, app: ^App) {
	// separator along left edge
	apply_fg(app.pl, app.theme.border)
	for y in r.y ..< r.y + r.h {
		nc.putstr_yx(app.pl, y, r.x, "│")
	}
	reset_fg(app.pl)

	if app.active_idx < 0 {return}
	ci := &app.chats[app.active_idx]

	half := r.h / 2

	// ── top half: chat info ──
	apply_fg(app.pl, app.theme.accent)
	nc.putstr_yx(app.pl, r.y, r.x + 2, "Chat Info")
	reset_fg(app.pl)

	apply_fg(app.pl, app.theme.text_secondary)
	nc.putstr_yx(app.pl, r.y + 2, r.x + 2, fmt.tprintf("ID: %d", ci.id))
	nc.putstr_yx(
		app.pl,
		r.y + 3,
		r.x + 2,
		fmt.tprintf("read_inbox:  %d", ci.last_read_inbox_msg_id),
	)
	nc.putstr_yx(
		app.pl,
		r.y + 4,
		r.x + 2,
		fmt.tprintf("read_outbox: %d", ci.last_read_outbox_msg_id),
	)
	nc.putstr_yx(app.pl, r.y + 5, r.x + 2, fmt.tprintf("unread:      %d", ci.unread_count))
	reset_fg(app.pl)

	// ── bottom half: message under cursor ──
	bottom_y := r.y + half + 1
	apply_fg(app.pl, app.theme.accent)
	nc.putstr_yx(app.pl, bottom_y, r.x + 2, "Cursor Message")
	reset_fg(app.pl)

	cursor_idx := get_cursor_idx(ci)
	if cursor_idx >= 0 && cursor_idx < len(ci.messages) {
		msg := &ci.messages[cursor_idx]
		apply_fg(app.pl, app.theme.text_secondary)
		nc.putstr_yx(app.pl, bottom_y + 2, r.x + 2, fmt.tprintf("ID:      %d", msg.id))
		nc.putstr_yx(app.pl, bottom_y + 3, r.x + 2, fmt.tprintf("date:    %d", msg.date))
		nc.putstr_yx(app.pl, bottom_y + 4, r.x + 2, fmt.tprintf("sender:  %d", msg.sender_id))
		nc.putstr_yx(app.pl, bottom_y + 5, r.x + 2, fmt.tprintf("outgoing: %v", msg.outgoing))
		nc.putstr_yx(app.pl, bottom_y + 6, r.x + 2, fmt.tprintf("edited:   %v", msg.edited))
		nc.putstr_yx(app.pl, bottom_y + 7, r.x + 2, fmt.tprintf("forwarded:%v", msg.forwarded))
		nc.putstr_yx(
			app.pl,
			bottom_y + 8,
			r.x + 2,
			fmt.tprintf("reply_to: %d", msg.reply_to_msg_id),
		)
		nc.putstr_yx(app.pl, bottom_y + 9, r.x + 2, fmt.tprintf("pending:  %v", msg.pending))
		reset_fg(app.pl)
	}
}

@(private)
api_id :: 24614464
@(private)
api_hash :: "492ccf98c3407bccda87a6f9f410bdde"
@(private)
test_dc :: false
