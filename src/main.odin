package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode/utf8"
import "base:runtime"

import nc "notcurses"
import "tdlib"
import tui "tui_layout"

CAPTURE_SESSION :: #config(CAPTURE_SESSION, false)

TDLibEvent :: struct {
	obj:   json.Object,
	owned: json.Value, // full parsed value; freed after handle_msg
}
KeyPress :: nc.NcInput
EditorPoll :: struct {}
AttachPoll :: struct {}
PasteMsg :: struct {
	text: string,
}
PasteTimeout :: struct {}

Msg :: union {
	TDLibEvent,
	KeyPress,
	ResizeEvent,
	EditorPoll,
	AttachPoll,
	PasteMsg,
	PasteTimeout,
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
	ui:                     tui.Context,
	theme:                  UI_Theme,
	config:                 Config,
	lua:                    Lua_Config,
	auth:                   Auth,
	modal:                  Modal,
	help_open:              bool,
	help_scroll:            int,
	help_max_scroll:        int,
	help_page:              int,
	help_filtered:          bool,
	help_filter:            Mode,
	focus:                  FocusPane,
	input_box:              InputBox,
	cached_root_width:      int,
	cached_root_height:     int,
	title_buf:              strings.Builder,
	chats:                  [dynamic]ChatInfo,
	hidden_chats:           [dynamic]ChatInfo,
	folders:                [dynamic]Chat_Folder,
	main_list_position:     i32,
	active_folder_id:       i32, // 0 = main chat list
	topics:                 TopicsState,
	chat_sel:               int,
	chat_scroll:            int,
	active_idx:             int,
	active_chat:            i64,
	users:                  map[i64]UserInfo,
	my_user_id:             i64,
	my_username:            string,
	editor:                 Editor,
	show_chat_info:         bool,
	subprocesses:           [dynamic]Proc_Entry,
	procs_panel:            Procs_Panel,
	marks_panel:            Marks_Panel,
	notifications:          [dynamic]Notification,
	paste:                  PasteState,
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
	ev:                     EventCenter,
	msg_content_id:         tui.UI_ID,
	keybinds:               Keybinds,
	actions:                Action_Registry,
	key_state:              KeyState,
	mark_prefix:            Mark_Prefix,
	marks:                  [26]Message_Mark,
	bulk_saves:             [dynamic]Bulk_Save_Item,
	quitting:               bool,
	busy:                   BusyState,
}

clean_app :: proc(app: ^App) {
	event_center_shutdown(&app.ev)
	if app.editor.waiting {
		_ = os.process_kill(app.editor.process)
		app.editor.waiting = false
		cleanup_editor(app)
	}
	if app.attach.waiting {
		_ = os.process_kill(app.attach.process)
		app.attach.waiting = false
	}
	for &e in app.subprocesses {
		_ = os.process_kill(e.process)
		delete(e.label)
	}
	delete(app.subprocesses)
	for &chat in &app.chats do destroy_chat(&chat)
	delete(app.chats)
	for &chat in &app.hidden_chats do destroy_chat(&chat)
	delete(app.hidden_chats)
	for &f in &app.folders do delete(f.title)
	delete(app.folders)
	destroy_topics(&app.topics)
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
	clear_attachments(app)
	cleanup_attach_tmp(app)
	for f in app.attach.temp_files {
		_ = os.remove(f)
		delete(f)
	}
	delete(app.attach.temp_files)
	delete(app.attach.files)
	for item in app.bulk_saves do delete(item.dest)
	delete(app.bulk_saves)
	for &mark in app.marks {
		invalidate_mark(&mark)
	}
	delete(app.yank_msg_ids)
	paste_destroy(&app.paste)
	strings.builder_destroy(&app.title_buf)
	strings.builder_destroy(&app.auth.info_buf)
	strings.builder_destroy(&app.auth.prompt_buf)
	delete(app.input_box.text)
	input_box_clear_reply_target(&app.input_box)
	delete(app.modal.name_buffer)
	delete(app.modal.msg_ids)
	delete(app.modal.editor_text)
	delete(app.modal.editor_reply.sender)
	delete(app.modal.editor_reply.snippet)
	delete(app.modal.editor_reply.full_text)
	busy_destroy(app)
	action_registry_destroy(app)
	lua_config_destroy(app)
	keybinds_destroy(&app.keybinds)
}

main :: proc() {
	if !check_single_instance() {
		fmt.eprintln("WARNING: StoGram is already running in another terminal.")
		fmt.eprintln("Close the other instance or remove /tmp/stogram.pid")
		os.exit(1)
	}

	log_dir := log_dir()
	defer delete(log_dir, context.temp_allocator)

	now := time.now()
	session_stamp := time.to_unix_nanoseconds(now)
	log_file, log_err := os.open(
		fmt.tprintf("%s/stogram_%d_%d.log", log_dir, session_stamp, os.get_pid()),
		{.Write, .Create, .Excl},
	)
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
				log.infof("=== %v allocations not freed: ===", len(track.allocation_map))
				for _, entry in track.allocation_map {
					log.infof("- %v B	@ %v", entry.size, entry.location)
				}
			}
			mem.tracking_allocator_destroy(&track)
		}
	}

	tdlib.set_log_file_path(fmt.tprintf("%s/tdlib_%d_%d.log", log_dir, session_stamp, os.get_pid()))
	tdlib.set_log_verbosity(3)

	td := tdlib.create()

	ncs, ok := nc.init()
	if !ok {
		fmt.eprintln("ERROR: failed to initialize notcurses")
		os.exit(1)
	}
	defer nc.destroy(ncs)
	// Register after nc.destroy so LIFO teardown runs tdlib.destroy while the
	// terminal still shows the "Quitting…" frame on a slow shutdown.
	defer tdlib.destroy(td)
	unblock_resize_signal()
	// notcurses enables kitty keyboard protocol flags 27 (disambiguate +
	// event types + all keys as escape codes + report associated text).
	// Flag 16 ("report associated text") makes some terminals report
	// composed/IME text as a pure `CSI 0;;<codepoint>u` event with an empty
	// modifier field, which notcurses 3.0.17's input parser rejects.
	// Use only flag 1 ("disambiguate escape codes"): it reports modified
	// Enter/Tab/Backspace/Esc/Ctrl/Alt as CSI u (so Shift+Enter works) while
	// printable text still arrives as legacy UTF-8 with Shift/layout already
	// applied (so Shift+/ still inserts `?`). Flag 8 ("all keys as escape
	// codes") would send plain keys as unshifted CSI u codes without the
	// shifted text when associated-text reporting is off. Keep set-flags
	// rather than pop so notcurses' own pop on shutdown still restores the
	// terminal's previous flags from its stack.
	_, _ = os.write(os.stdout, []u8{0x1b, '[', '=', '1', 'u'})
	_, _ = os.write(os.stdout, []u8{0x1b, '[', '?', '2', '0', '0', '4', 'h'})
	defer {
		_, _ = os.write(os.stdout, []u8{0x1b, '[', '?', '2', '0', '0', '4', 'l'})
	}

	plane := nc.stdplane(ncs)
	cli := parse_cli_args(os.args[1:])

	app := App {
		ncs = ncs,
		pl = plane,
		td = td,
		theme = terminal_theme(ncs, cli.terminal_colors),
		config = config_defaults(),
		auth = {step = .WaitTdlibParams},
		focus = .Auth,
		chats = make([dynamic]ChatInfo),
		hidden_chats = make([dynamic]ChatInfo),
		folders = make([dynamic]Chat_Folder),
		topics = TopicsState{items = make([dynamic]TopicInfo)},
		active_idx = -1,
		users = make(map[i64]UserInfo),
		pending_history = make(map[string]HistoryRequest),
		pending_single_replies = make(map[string]struct {
				chat_id:          i64,
				referring_msg_id: i64,
			}),
	}
	if cli.terminal_colors {
		app.config.theme_mode = .Terminal
	}
	input_box_init(&app.input_box)
	busy_init(&app)
	when DIAGNOSTICS {
		if cli.busy_open {
			app.busy.open = true
		}
	}
	app.keybinds = default_keybinds()
	strings.builder_init_len_cap(&app.title_buf, 0, 128)
	strings.builder_init_len_cap(&app.auth.info_buf, 0, 256)
	strings.builder_init_len_cap(&app.auth.prompt_buf, 0, 256)
	if lua_config_init(&app) {
		config_load_startup(&app, cli)
	} else {
		log.errorf("Failed to initialize Lua")
		push_notification(&app, "Failed to initialize Lua")
	}

	event_center_init(&app.ev, td, ncs, runtime.heap_allocator())

	defer {
		cleanup_pid_file()
		clean_app(&app)
	}


	when CAPTURE_SESSION {
		start_session()
		defer stop_session()
	}

	app_loop(&app)
}

@(private)
process_msg :: proc(app: ^App, msg: Msg, sample: ^Iter_Sample, had_resize: ^bool) {
	op_start := time.tick_now()
	op_name := ""
	#partial switch m in msg {
	case TDLibEvent:
		sample.td_events += 1
		op_name = diag_td_event_name(m.obj)
	case KeyPress:
		sample.key_events += 1
	case ResizeEvent:
		had_resize^ = true
		sample.other_events += 1
		op_name = "resize"
	case EditorPoll:
		sample.other_events += 1
		op_name = "poll editor"
	case AttachPoll:
		sample.other_events += 1
		op_name = "poll attach"
	case PasteMsg:
		sample.other_events += 1
		op_name = "paste"
	case PasteTimeout:
		sample.other_events += 1
		op_name = "key timeout"
	}
	handle_msg(app, msg)
	op_ms := diag_ms_between(op_start, time.tick_now())
	if op_ms > sample.max_op_ms do sample.max_op_ms = op_ms
	if len(op_name) > 0 {
		diag_record_op(app, op_name, op_ms)
	}
	if ev, ok := msg.(TDLibEvent); ok {
		json.destroy_value(ev.owned, app.ev.alloc)
	}
}

app_loop :: proc(app: ^App) {
	msgs: [dynamic]Msg
	defer delete(msgs)

	for app.auth.step != .Closing {
		// Block until an event is queued, then drain high-priority events first.
		diag_set_phase(app, .Wait)
		wait_start := time.tick_now()
		event_center_wait(&app.ev)
		wait_ms := diag_ms_between(wait_start, time.tick_now())

		diag_set_phase(app, .Prepare)
		prep_start := time.tick_now()
		free_all(context.temp_allocator)
		event_center_drain(&app.ev, &msgs)
		flush_expired_paste_prefix(app, &msgs)
		reap_subprocesses(app)
		if app.editor.waiting {
			append(&msgs, Msg(EditorPoll{}))
		}
		if app.attach.waiting {
			append(&msgs, Msg(AttachPoll{}))
		}
		// If quitting and all blocking children finished during prepare, close
		// without waiting for any remaining queued updates.
		if app.quitting && quit_can_exit(app) {
			quit_finish(app)
		}
		prep_ms := diag_ms_between(prep_start, time.tick_now())

		had_work := len(msgs) > 0 || len(app.notifications) > 0 || app.quitting
		had_resize := false

		sample: Iter_Sample
		sample.prepare_ms = prep_ms
		sample.wait_ms = wait_ms + app.busy.accum_idle_ms
		if !app.busy.paused {
			if had_work {
				// Wait time includes idle gaps accumulated across refresh-only
				// timer ticks; start a fresh idle counter for the next work.
				app.busy.accum_idle_ms = 0
			} else {
				// Refresh-only loop (live panel timer tick with nothing to do):
				// carry this blocked time into the next real work iteration so
				// idle gaps stay accurate without cluttering recent samples.
				app.busy.accum_idle_ms += wait_ms
			}
		}

		if len(msgs) > 0 {
			diag_set_phase(app, .Handle)
			handle_start := time.tick_now()

			// First pass: keys/resizes/paste/editor polls preempt TDLib
			// updates, so a quit key is handled before any queued update.
			for msg in msgs {
				if _, is_td := msg.(TDLibEvent); is_td {continue}
				if app.auth.step == .Closing {break}
				process_msg(app, msg, &sample, &had_resize)
			}

			// Second pass: TDLib updates. Once quitting/closing, drop them
			// (freeing owned JSON) instead of delaying exit.
			for msg in msgs {
				ev, is_td := msg.(TDLibEvent)
				if !is_td {continue}
				if app.quitting || app.auth.step == .Closing {
					json.destroy_value(ev.owned, app.ev.alloc)
					continue
				}
				process_msg(app, msg, &sample, &had_resize)
			}
			if app.quitting && quit_can_exit(app) {
				quit_finish(app)
			}
			sample.handle_ms = diag_ms_between(handle_start, time.tick_now())
		}
		sample.events = sample.td_events + sample.key_events + sample.other_events

		draw_timings: Draw_Timings
		present_ms: f64
		if (had_work || app.busy.open) && (app.auth.step != .Closing || app.quitting) {
			if had_resize && app.auth.step != .Closing {
				// Refresh BEFORE drawing the new frame: notcurses_resize() inside
				// refresh() updates stdplane geometry, then the screen is cleared
				// and the previous text frame is repainted. The normal render
				// below then writes only the changed cells and emits fresh
				// sprixels. Graphic planes are dropped first because a terminal
				// clear can erase sixel pixels; they must be re-blitted from the
				// new frame (notcurses_refresh itself does not re-emit sprixels).
				tui.destroy_graphic_planes(&app.ui)
				nc.refresh(app.ncs)
			}
			draw_timings = draw(app)

			diag_set_phase(app, .Present)
			present_start := time.tick_now()
			nc.render(app.ncs)
			present_ms = diag_ms_between(present_start, time.tick_now())
		}

		if had_work {
			sample.build_ms = draw_timings.build_ms
			sample.solve_ms = draw_timings.solve_ms
			sample.emit_ms = draw_timings.emit_ms
			sample.raster_ms = draw_timings.raster_ms
			sample.present_ms = present_ms
			sample.busy_ms =
				sample.prepare_ms +
				sample.handle_ms +
				sample.build_ms +
				sample.solve_ms +
				sample.emit_ms +
				sample.raster_ms +
				sample.present_ms

			diag_record_phase(app, .Wait, sample.wait_ms)
			diag_record_phase(app, .Prepare, sample.prepare_ms)
			if sample.events > 0 {
				diag_record_phase(app, .Handle, sample.handle_ms)
			}
			diag_record_phase(app, .Build, sample.build_ms)
			diag_record_phase(app, .Solve, sample.solve_ms)
			diag_record_phase(app, .Emit, sample.emit_ms)
			diag_record_phase(app, .Rasterize, sample.raster_ms)
			diag_record_phase(app, .Present, sample.present_ms)
			diag_record_phase(app, .Busy, sample.busy_ms)
			diag_push_sample(app, sample)
			if !app.busy.paused {
				app.busy.has_work = true
				app.busy.last_work_at = time.now()
			}
		}
		clear(&msgs)

		// Set the timer cadence from current scheduled work before the next block.
		event_center_set_poll_ms(&app.ev, next_poll_ms(app))
	}
}

// collapse_paste scans the trailing KeyPress messages in msgs for a
// bracketed-paste sequence and replaces it with a single PasteMsg.
collapse_paste :: proc(app: ^App, msgs: ^[dynamic]Msg) {
	key_buf: [dynamic]rune
	key_idx: [dynamic]int
	defer delete(key_buf)
	defer delete(key_idx)
	for msg, i in msgs {
		if kp, ok := msg.(KeyPress); ok {
			append(&key_buf, kp.id)
			append(&key_idx, i)
		}
	}
	if len(key_buf) < 12 {
		return
	}

	MARKER_LEN :: 6 // esc + '[' + '2' + '0' + '0'/'1' + '~'
	start := -1
	for i := 0; i <= len(key_buf) - MARKER_LEN; i += 1 {
		if key_buf[i] == 27 &&
		   key_buf[i + 1] == '[' &&
		   key_buf[i + 2] == '2' &&
		   key_buf[i + 3] == '0' &&
		   key_buf[i + 4] == '0' &&
		   key_buf[i + 5] == '~' {
			start = i
			break
		}
	}
	if start < 0 {
		return
	}
	end := -1
	for i := start + MARKER_LEN; i <= len(key_buf) - MARKER_LEN; i += 1 {
		if key_buf[i] == 27 &&
		   key_buf[i + 1] == '[' &&
		   key_buf[i + 2] == '2' &&
		   key_buf[i + 3] == '0' &&
		   key_buf[i + 4] == '1' &&
		   key_buf[i + 5] == '~' {
			end = i
			break
		}
	}
	if end <= start {
		return
	}

	sb: strings.Builder
	defer strings.builder_destroy(&sb)
	for i := start + MARKER_LEN; i < end; i += 1 {
		r := key_buf[i]
		if r == nc.NCKEY_ENTER {
			r = '\n'
		}
		strings.write_rune(&sb, r)
	}
	paste_text := strings.clone(strings.to_string(sb), allocator = context.temp_allocator)

	// Remove the bracketed KeyPress msgs in reverse so indices stay valid.
	for i := end + MARKER_LEN - 1; i >= start; i -= 1 {
		ordered_remove(msgs, key_idx[i])
	}
	append(msgs, Msg(PasteMsg{paste_text}))
}

handle_msg :: proc(app: ^App, msg: Msg) {
	#partial switch m in msg {
	case TDLibEvent:
		handle_update(app, m.obj)
	case KeyPress:
		handle_paste_key(app, m)
	case EditorPoll:
		handle_editor_done(app)
	case AttachPoll:
		handle_attach_done(app)
	case PasteMsg:
		insert_pasted_text(app, m.text)
	case PasteTimeout:
		flush_paste_prefix(app)
	}
}

build_frame :: proc(app: ^App) -> (build_ms: f64) {
	diag_set_phase(app, .Build)
	build_start := time.tick_now()

	nc.erase(app.pl)
	rows, cols := nc.dim_yx(app.pl)
	screen := tui.Rect{0, 0, cols, rows}
	tui.begin_frame(&app.ui, screen)
	app.cached_root_width = cols
	app.cached_root_height = rows

	if app.focus == .Auth {
		build_auth(app)
	} else {
		build_header(app)
		if tui.begin_box(&app.ui, "body", .Horizontal, tui.fill()) {
			// Body occupies everything between the 1-row header and the
			// reserved 1-row bottom status footer.
			if is_narrow_layout(app) {
				// Narrow terminals show one pane at a time.
				if app.focus == .Messages && app.active_idx >= 0 {
					build_messages_and_input(app)
				} else {
					app.msg_content_id = 0
					chat_list_content(app, rows - 2)
				}
			} else {
				chat_list_content(app, rows - 2)
				build_messages_and_input(app)
				if app.show_chat_info do build_chat_info(app)
			}
		}
		// Reserve the bottom status row every frame so showing/clearing the
		// hint never changes the message viewport height. Its text is emitted
		// after solve so it can reflect post-layout viewport visibility.
		tui.text(&app.ui, "title", tui.fixed_h(1), "", app.theme.accent, {}, {})
	}

	build_modal(app)
	build_search_bar(app)
	build_chat_search_bar(app)
	build_procs_panel(app)
	build_topics_panel(app)
	build_marks_panel(app, cols, rows)
	build_busy_panel(app, cols, rows)
	build_help_panel(app, cols, rows)
	build_notifications(app, cols)
	build_chord_popup(app, cols, rows)
	build_quit_overlay(app, cols, rows)

	return diag_ms_between(build_start, time.tick_now())
}

solve_frame :: proc(app: ^App) -> (solve_ms: f64) {
	diag_set_phase(app, .Solve)
	solve_start := time.tick_now()
	tui.solve(&app.ui)
	return diag_ms_between(solve_start, time.tick_now())
}

emit_frame :: proc(app: ^App, footer_text: string, footer_fg: UI_Color) -> (emit_ms: f64) {
	diag_set_phase(app, .Emit)
	emit_start := time.tick_now()
	rows, cols := nc.dim_yx(app.pl)
	tui.clip_all(&app.ui)
	tui.emit_tree(&app.ui)
	if len(footer_text) > 0 {
		footer_w := string_visual_width(footer_text)
		footer_x := max(cols - footer_w, 0)
		tui.emit_putstr(
			&app.ui,
			{footer_x, rows - 1, cols - footer_x, 1},
			footer_text,
			footer_fg,
			{},
			{},
		)
	}
	tui.emit_floating(&app.ui)
	return diag_ms_between(emit_start, time.tick_now())
}

raster_frame :: proc(app: ^App) -> (raster_ms: f64) {
	diag_set_phase(app, .Rasterize)
	raster_start := time.tick_now()
	tui.render_commands(&app.ui, app.pl, app.ncs)
	return diag_ms_between(raster_start, time.tick_now())
}

draw :: proc(app: ^App) -> (timings: Draw_Timings) {
	timings.build_ms = build_frame(app)
	timings.solve_ms = solve_frame(app)
	// Compute the status row after solve (unclipped geometry) and before the
	// emit phase so emit only rasterizes commands.
	footer_text, footer_fg := footer_status(app)
	timings.emit_ms = emit_frame(app, footer_text, footer_fg)
	timings.raster_ms = raster_frame(app)
	return
}

footer_status :: proc(app: ^App) -> (status: string, fg: UI_Color) {
	fg = app.theme.accent
	if app.focus == .Auth {return "", fg}

	hidden_newer := false
	new_count := 0
	if app.active_idx >= 0 {
		ci := &app.chats[app.active_idx]
		hidden_newer = msg_content_has_hidden_newer(app, ci)
		new_count, _ = new_message_state(ci)
	}

	if len(app.search.match_ids) > 0 &&
	   !app.search.active &&
	   app.active_chat == app.search.chat_id {
		q := utf8.runes_to_string(app.search.query[:], context.temp_allocator)
		status = fmt.tprintf(
			"/%s  [%d/%d]",
			q,
			app.search.match_idx + 1,
			len(app.search.match_ids),
		)
		if hidden_newer {
			if new_count > 0 {
				status = fmt.tprintf("%s · ↓ %d new", status, new_count)
			} else {
				status = fmt.tprintf("%s · ↓ newer below", status)
			}
		}
		return status, app.theme.text_dim
	}

	if app.active_idx >= 0 {
		ci := &app.chats[app.active_idx]
		if hidden_newer {
			if new_count > 0 {
				word := new_count == 1 ? "message" : "messages"
				status = fmt.tprintf(
					"↓ %d new %s — %c: before first new · G: newest",
					new_count,
					word,
					KEY_JUMP_FIRST_NEW,
				)
				fg = app.theme.unread_dot
			} else if !ci.bot_loaded {
				status = "↓ newer messages available — G: load newest"
				fg = app.theme.unread_dot
			} else {
				status = "↓ newer messages below — G: newest"
				fg = app.theme.unread_dot
			}
			return status, fg
		}
		if ci.autoscroll {
			return "AUTO", app.theme.accent
		}
		if len(ci.selected) > 0 {
			return fmt.tprintf("%d selected", len(ci.selected)), app.theme.accent
		}
	}
	return "", fg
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
				ci := &app.chats[app.active_idx]
				strings.write_string(&app.title_buf, ":/")
				if app.active_folder_id != 0 {
					if f := find_folder(app, app.active_folder_id); f != nil {
						strings.write_string(&app.title_buf, f.title)
						strings.write_string(&app.title_buf, "/")
					}
				}
				strings.write_string(&app.title_buf, ci.title)
				if ci.active_topic_id != 0 && ci.active_topic_title != "" {
					strings.write_string(&app.title_buf, "/")
					strings.write_string(&app.title_buf, ci.active_topic_title)
				}
			} else if app.active_folder_id != 0 {
				strings.write_string(&app.title_buf, ":/")
				if f := find_folder(app, app.active_folder_id); f != nil {
					strings.write_string(&app.title_buf, f.title)
				}
			}
			if app.editor.waiting {
				strings.write_string(&app.title_buf, "  ✎ editor")
			}
			tui.text(
				&app.ui,
				"title",
				tui.fill(),
				strings.to_string(app.title_buf),
				app.theme.accent,
				{},
				{.Bold},
			)
		}
	}
}

build_chat_info :: proc(app: ^App) {
	if app.active_idx < 0 do return
	if tui.begin_box(&app.ui, "chat_info", .Horizontal, tui.fixed_w(30)) {
		if tui.begin_box(&app.ui, "info_content", .Vertical, tui.fill()) {
			ci := &app.chats[app.active_idx]

			tui.text(&app.ui, "hdr1", tui.fixed_h(1), "Chat Info", app.theme.accent)
			tui.text(
				&app.ui,
				"id",
				tui.fixed_h(1),
				fmt.tprintf("ID: %d", ci.id),
				app.theme.text_secondary,
			)
			tui.text(
				&app.ui,
				"ri",
				tui.fixed_h(1),
				fmt.tprintf("read_inbox:  %d", ci.last_read_inbox_msg_id),
				app.theme.text_secondary,
			)
			tui.text(
				&app.ui,
				"ro",
				tui.fixed_h(1),
				fmt.tprintf("read_outbox: %d", ci.last_read_outbox_msg_id),
				app.theme.text_secondary,
			)
			tui.text(
				&app.ui,
				"ur",
				tui.fixed_h(1),
				fmt.tprintf("unread:      %d", ci.unread_count),
				app.theme.text_secondary,
			)

			tui.leaf(&app.ui, "spacer", tui.fill())

			tui.text(&app.ui, "hdr2", tui.fixed_h(1), "Cursor Message", app.theme.accent)

			cursor_idx := get_cursor_idx(ci)
			if cursor_idx < count(&ci.messages) {
				msg := get(&ci.messages, cursor_idx)
				tui.text(
					&app.ui,
					"mid",
					tui.fixed_h(1),
					fmt.tprintf("ID:      %d", msg.id),
					app.theme.text_secondary,
				)
				tui.text(
					&app.ui,
					"mdate",
					tui.fixed_h(1),
					fmt.tprintf("date:    %d", msg.date),
					app.theme.text_secondary,
				)
				tui.text(
					&app.ui,
					"msend",
					tui.fixed_h(1),
					fmt.tprintf("sender:  %d", msg.sender_id),
					app.theme.text_secondary,
				)
				tui.text(
					&app.ui,
					"mout",
					tui.fixed_h(1),
					fmt.tprintf("outgoing: %v", msg.outgoing),
					app.theme.text_secondary,
				)
				tui.text(
					&app.ui,
					"medt",
					tui.fixed_h(1),
					fmt.tprintf("edited:   %v", msg.edited),
					app.theme.text_secondary,
				)
				tui.text(
					&app.ui,
					"mfwd",
					tui.fixed_h(1),
					fmt.tprintf("forwarded:%v", msg.forwarded),
					app.theme.text_secondary,
				)
				tui.text(
					&app.ui,
					"mrep",
					tui.fixed_h(1),
					fmt.tprintf("reply_to: %d", msg.reply_to_msg_id),
					app.theme.text_secondary,
				)
				tui.text(
					&app.ui,
					"mpnd",
					tui.fixed_h(1),
					fmt.tprintf("pending:  %v", msg.pending),
					app.theme.text_secondary,
				)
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
