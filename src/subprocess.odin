package main

import "core:fmt"
import "core:os"
import "core:strings"

import "tdlib"
import tui "tui_layout"


base_filename :: proc(path: string) -> string {
	if i := strings.last_index_byte(path, '/'); i >= 0 {
		return path[i + 1:]
	}
	return path
}

Subprocess :: struct {
	waiting: bool,
	process: os.Process,
	chat_id: i64,
}

Proc_Entry :: struct {
	process: os.Process,
	label:   string,
}

Editor :: struct {
	using subprocess: Subprocess,
	initial_text:     string,
	path:             string,
	name:             string,
}
cleanup_editor :: proc(app: ^App) {
	delete(app.editor.initial_text)
	app.editor.initial_text = ""
	delete(app.editor.name)
	app.editor.name = ""
	_ = os.remove(app.editor.path)
	app.editor.path = ""
	app.editor.chat_id = 0
}

handle_editor_done :: proc(app: ^App) {
	state, w_err := os.process_wait(app.editor.process, 0)
	if w_err != nil || !state.exited {return}
	app.editor.waiting = false
	defer cleanup_editor(app)

	if !state.success {
		push_notification(
			app,
			fmt.aprintf("'%s' failed (exit code %d)", app.editor.name, state.exit_code),
		)
		return
	}

	data, r_err := os.read_entire_file(app.editor.path, context.temp_allocator)
	chat_name := "Unknown"
	for c in app.chats {
		if c.id == app.editor.chat_id {
			chat_name = c.title
			break
		}
	}
	same_chat := app.active_chat == app.editor.chat_id
	if r_err == nil && len(data) > 0 {
		content := strings.trim_space(string(data))
		if len(content) > 0 {
			if content == app.editor.initial_text {
				push_notification(
					app,
					fmt.tprintf("Editor didn't modify the file for %s", chat_name),
				)
				return
			}
			input_box_clear(&app.input_box)
			input_box_add_text(&app.input_box, content)
			app.input_box.is_typing = true
			if same_chat {
				push_notification(
					app,
					fmt.tprintf("Editor done for %s — Enter to send, Esc to cancel", chat_name),
				)
			} else {
				push_notification(
					app,
					fmt.tprintf(
						"Edit done for %s — now viewing %s",
						chat_name,
						app.chats[app.active_idx].title,
					),
				)
			}
		} else {
			push_notification(app, fmt.aprintf("Editor returned empty message for %s", chat_name))
		}
	} else {
		push_notification(app, fmt.aprintf("Failed to read editor output for %s", chat_name))
	}
}

launch_editor :: proc(app: ^App) {
	if app.editor.waiting {return}
	pid := os.get_pid()
	app.editor.path = fmt.aprintf("/tmp/stogram_edit_%d.txt", pid)
	text := input_box_text(&app.input_box)
	defer delete(text)
	// Always create the temp file, even for an empty draft: editors may not
	// create it on save/quit, and handle_editor_done reads it back.
	f, ferr := os.open(
		app.editor.path,
		{.Write, .Create, .Trunc},
		os.Permissions_Default_File,
	)
	if ferr == nil {
		if len(text) > 0 {
			_, _ = os.write(f, transmute([]byte)text)
		}
		_ = os.close(f)
	}
	term := os.get_env("TERM", context.temp_allocator)
	if term == "" {term = "xterm"}
	editor_cmd := os.get_env("EDITOR", context.temp_allocator)
	if editor_cmd == "" {editor_cmd = "vi"}
	p, err := os.process_start(
		os.Process_Desc{command = {term, "-e", editor_cmd, app.editor.path}},
	)
	if err != nil {
		push_notification(app, fmt.aprintf("Failed to launch editor: %s", os.error_string(err)))
		_ = os.remove(app.editor.path)
		app.editor.path = ""
		return
	}
	app.editor.initial_text = strings.clone(text)
	app.editor.name = strings.clone(editor_cmd)
	app.editor.chat_id = app.active_chat
	chat_name := "Unknown"
	for c in app.chats {
		if c.id == app.active_chat {chat_name = c.title; break}
	}
	app.editor.process = p
	app.editor.waiting = true
	input_box_clear(&app.input_box)
	app.input_box.is_typing = false
	verb := "Composing"
	if app.input_box.editing_msg_id != 0 {
		verb = "Editing"
	} else if app.input_box.reply_target.msg_id != 0 {
		verb = "Replying"
	}
	push_notification(
		app,
		fmt.aprintf("%s in editor for %s (%s)...", verb, chat_name, os.get_env("EDITOR", context.temp_allocator)),
	)
}

// ── File attachment picker ──
//
// Spawns a TUI file manager (yazi > ranger > lf) in an external terminal.
// On exit the tool writes the selected paths to a temp file which we parse.

Attach :: struct {
	using subprocess: Subprocess,
	direct:           bool, // true = send immediately, false = stage for caption
	path:             string, // chooser output temp file
	files:            [dynamic]string,
	temp_files:       [dynamic]string, // pasted/created files to remove on exit
}

clear_attachments :: proc(app: ^App) {
	for f in app.attach.files do delete(f)
	clear(&app.attach.files)
}

launch_file_picker :: proc(app: ^App, direct: bool) {
	if app.attach.waiting {return}
	if direct && app.active_idx < 0 {return}
	pid := os.get_pid()
	app.attach.path = fmt.aprintf("/tmp/stogram_attach_%d.txt", pid)
	_ = os.remove(app.attach.path)

	term := os.get_env("TERM", context.temp_allocator)
	if term == "" {term = "xterm"}

	Candidate :: struct {
		prog: string,
		flag: string,
	}
	candidates := []Candidate {
		{"yazi", "--chooser-file"},
		{"lf", "-selection-path"},
		{"ranger", "--choosefiles"},
	}

	p: os.Process
	found := false
	picker_name := ""
	for c in candidates {
		args := []string{term, "-e", c.prog, c.flag, app.attach.path}
		pp, err := os.process_start(os.Process_Desc{command = args})
		if err == nil {
			p = pp
			found = true
			picker_name = c.prog
			break
		}
	}
	if !found {
		push_notification(app, "No file picker found (need yazi, ranger or lf)")
		_ = os.remove(app.attach.path)
		app.attach.path = ""
		return
	}

	app.attach.process = p
	app.attach.chat_id = app.active_chat
	app.attach.direct = direct
	app.attach.waiting = true
	if !direct {
		push_notification(
			app,
			fmt.aprintf("Selecting files with %s — typing continues...", picker_name),
		)
	} else {
		push_notification(app, fmt.aprintf("Selecting files with %s to send...", picker_name))
	}
}

cleanup_attach_tmp :: proc(app: ^App) {
	if app.attach.path != "" {
		_ = os.remove(app.attach.path)
		delete(app.attach.path)
		app.attach.path = ""
	}
	app.attach.chat_id = 0
	app.attach.direct = false
}

// read_chooser_paths parses the picker's output file into cloned path strings.
read_chooser_paths :: proc(app: ^App) -> [dynamic]string {
	result := make([dynamic]string)
	data, err := os.read_entire_file(app.attach.path, context.temp_allocator)
	if err != nil {return result}
	for line in strings.split_lines(string(data), context.temp_allocator) {
		trimmed := strings.trim_space(line)
		if len(trimmed) > 0 {
			append(&result, strings.clone(trimmed))
		}
	}
	return result
}

handle_attach_done :: proc(app: ^App) {
	state, w_err := os.process_wait(app.attach.process, 0)
	if w_err != nil || !state.exited {return}
	app.attach.waiting = false
	defer cleanup_attach_tmp(app)

	paths := read_chooser_paths(app)
	defer {
		for f in paths do delete(f)
		delete(paths)
	}
	if len(paths) == 0 {
		push_notification(app, "No files selected")
		return
	}

	if app.attach.direct {
		topic_id := active_topic_id(app)
		for f in paths {
			send_file_to_chat(app, app.attach.chat_id, f, "", 0, topic_id)
		}
		push_notification(app, fmt.aprintf("Sent %d file(s)", len(paths)))
	} else {
		clear_attachments(app)
		for f in paths {
			append(&app.attach.files, strings.clone(f))
		}
		push_notification(app, fmt.aprintf("Attached %d file(s)", len(paths)))
	}
}

is_photo_file :: proc(path: string) -> bool {
	base := base_filename(path)
	dot := strings.last_index_byte(base, '.')
	if dot < 0 do return false
	ext := strings.to_lower(base[dot + 1:])
	defer delete(ext)
	return ext == "png" || ext == "jpg" || ext == "jpeg"
}

send_file_to_chat :: proc(
	app: ^App,
	chat_id: i64,
	path: string,
	caption: string,
	reply_to_msg_id: i64,
	topic_id: i32,
) {
	if is_photo_file(path) {
		if reply_to_msg_id != 0 {
			tdlib.send(
				app.td,
				tdlib.send_message_photo_with_reply(
					chat_id,
					path,
					caption,
					reply_to_msg_id,
					topic_id,
				),
			)
		} else {
			tdlib.send(app.td, tdlib.send_message_photo(chat_id, path, caption, topic_id))
		}
		return
	}
	if reply_to_msg_id != 0 {
		tdlib.send(
			app.td,
			tdlib.send_message_document_with_reply(
				chat_id,
				path,
				caption,
				reply_to_msg_id,
				topic_id,
			),
		)
	} else {
		tdlib.send(app.td, tdlib.send_message_document(chat_id, path, caption, topic_id))
	}
}

send_attachments :: proc(app: ^App, chat_id: i64, caption: string, reply_to_msg_id: i64 = 0) {
	n := len(app.attach.files)
	topic_id := active_topic_id(app)
	for f, i in app.attach.files {
		cap := ""
		if i == 0 do cap = caption
		send_file_to_chat(app, chat_id, f, cap, reply_to_msg_id, topic_id)
	}
	push_notification(
		app,
		fmt.aprintf("Sending %d file(s)%s", n, caption != "" ? " with caption" : ""),
	)
	clear_attachments(app)
}

launch_media :: proc(app: ^App, msg: ^MessageInfo) {
	path := msg.file_local_path
	if msg.media_type == .Sticker &&
	   msg.prefer_thumbnail &&
	   msg.thumbnail_local_path != "" &&
	   os.exists(msg.thumbnail_local_path) {
		path = msg.thumbnail_local_path
	}
	if path == "" && msg.media_type == .Sticker && msg.thumbnail_local_path != "" {
		path = msg.thumbnail_local_path
	}
	if path == "" {
		push_notification(app, "File not downloaded yet")
		return
	}
	if !os.exists(path) {
		push_notification(app, "File not found on disk")
		return
	}
	args: [dynamic]string
	defer delete(args)
	#partial switch msg.media_type {
	case .Photo, .Sticker:
		append(&args, "nsxiv")
	case .Video, .VideoNote, .Animation:
		append(&args, "mpv", "--loop-file")
	case .Audio, .VoiceNote:
		append(&args, "mpv")
	case .Document:
		append(&args, "xdg-open")
	case:
		push_notification(app, "Cannot open this media type")
		return
	}
	append(&args, path)
	p, err := os.process_start(os.Process_Desc{command = args[:]})
	if err != nil {
		push_notification(app, fmt.aprintf("Failed to open media: %s", os.error_string(err)))
	} else {
		track_subprocess(app, p, fmt.tprintf("%s %s", args[0], base_filename(path)))
	}
}

// ── Save file as ──

save_ext_for_media :: proc(mt: MediaType) -> string {
	#partial switch mt {
	case .Photo:
		return "jpg"
	case .Sticker:
		return "webp"
	case .Video, .VideoNote, .Animation:
		return "mp4"
	case .Audio:
		return "mp3"
	case .VoiceNote:
		return "ogg"
	case:
		return "bin"
	}
}

// default_save_name returns the filename the Save-As modal is pre-filled
// with: the original remote filename when available, else a generated name.
default_save_name :: proc(msg: ^MessageInfo) -> string {
	if msg.file_name != "" {
		return strings.clone(base_filename(msg.file_name))
	}
	return fmt.aprintf("download_%d_%d.%s", msg.chat_id, msg.id, save_ext_for_media(msg.media_type))
}

// save_message_file copies a downloaded message's file from TDLib's cache
// into the current working directory under `name`. Returns true on success.
save_message_file :: proc(app: ^App, msg: ^MessageInfo, name: string) -> bool {
	if msg.file_local_path == "" {
		push_notification(app, "File not downloaded yet")
		return false
	}
	if !os.exists(msg.file_local_path) {
		push_notification(app, "File not found on disk")
		return false
	}
	cwd: string
	cwd_ok := false
	if wd, err := os.get_working_directory(context.allocator); err == nil {
		cwd = wd
		cwd_ok = true
	} else {
		cwd = "."
	}
	defer if cwd_ok do delete(cwd)

	dst := name
	own_dst := false
	defer if own_dst do delete(dst)
	if !strings.has_prefix(name, "/") {
		dst = fmt.aprintf("%s/%s", cwd, name)
		own_dst = true
	}

	if err := os.copy_file(dst, msg.file_local_path); err != nil {
		push_notification(app, fmt.aprintf("Save failed: %s", os.error_string(err)))
		return false
	}
	push_notification(app, fmt.aprintf("Saved to ./%s", base_filename(dst)))
	return true
}

reap_subprocesses :: proc(app: ^App) {
	i := 0
	for i < len(app.subprocesses) {
		state, w_err := os.process_wait(app.subprocesses[i].process, 0)
		if state.exited {
			delete(app.subprocesses[i].label)
			unordered_remove(&app.subprocesses, i)
		} else {
			i += 1
		}
	}
}

// ── Subprocess panel ──

Procs_Panel :: struct {
	open: bool,
	sel:  int,
}

track_subprocess :: proc(app: ^App, p: os.Process, label: string) {
	append(&app.subprocesses, Proc_Entry{process = p, label = strings.clone(label)})
}

kill_subprocess :: proc(app: ^App, idx: int) {
	if idx < 0 || idx >= len(app.subprocesses) {return}
	e := &app.subprocesses[idx]
	_ = os.process_kill(e.process)
	push_notification(app, fmt.aprintf("Killed %s", e.label))
}

build_procs_panel :: proc(app: ^App) {
	p := &app.procs_panel
	if !p.open do return

	n := len(app.subprocesses)
	p.sel = clamp(p.sel, 0, max(n - 1, 0))

	w := 46
	tui.begin_floating(
		&app.ui,
		"procs_panel",
		.Center,
		w,
		0,
		opts = {bg = app.theme.modal_bg, fg = app.theme.text_primary, draw_border = true},
	)
	tui.text(
		&app.ui,
		"p_hdr",
		tui.fixed_h(1),
		" subprocesses — x/d kill, Esc/P close",
		app.theme.accent,
		app.theme.modal_bg,
	)
	if n == 0 {
		tui.text(
			&app.ui,
			"p_empty",
			tui.fixed_h(1),
			" none running",
			app.theme.text_dim,
			app.theme.modal_bg,
		)
	}
	for i in 0 ..< n {
		e := &app.subprocesses[i]
		row_sel := i == p.sel
		row_bg := row_sel ? app.theme.cursor_bg : app.theme.modal_bg
		row_fg := row_sel ? app.theme.cursor_fg : app.theme.text_primary
		marker := row_sel ? '>' : ' '
		label := grapheme_truncate(e.label, w - 20)
		row := fmt.tprintf("%c %2d  %-16s pid %d", marker, i + 1, label, e.process.pid)
		tui.text(
			&app.ui,
			fmt.tprintf("p_%d", i),
			tui.fixed_h(1),
			row,
			row_fg,
			row_bg,
		)
	}
}
