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

Bulk_Save_Item :: struct {
	file_id: i32,
	dest:    string, // full destination path, owned
}

Editor :: struct {
	using subprocess: Subprocess,
	initial_text:     string,
	path:             string,
	name:             string,
	editing_msg_id:   i64,
	reply_target:     ReplyTarget, // owned sender/snippet clones
}

cleanup_editor :: proc(app: ^App) {
	delete(app.editor.initial_text)
	app.editor.initial_text = ""
	delete(app.editor.name)
	app.editor.name = ""
	_ = os.remove(app.editor.path)
	app.editor.path = ""
	app.editor.chat_id = 0
	app.editor.editing_msg_id = 0
	delete(app.editor.reply_target.sender)
	delete(app.editor.reply_target.snippet)
	delete(app.editor.reply_target.full_text)
	app.editor.reply_target = {}
}

@(private)
apply_editor_result :: proc(
	app: ^App,
	content: string,
	editing_msg_id: i64,
	reply: ReplyTarget,
	reply_owned: bool,
) {
	input_box_clear(&app.input_box)
	input_box_clear_reply_target(&app.input_box)
	app.input_box.editing_msg_id = editing_msg_id
	app.input_box.reply_target = reply
	app.input_box.reply_target_owned = reply_owned
	input_box_add_text(&app.input_box, content)
	app.input_box.is_typing = true
	app.input_box.chat_id = app.active_chat
}

// Lines starting with EDITOR_QUOTE_PREFIX are quoted reply context appended
// to the editor file like an email reply. They are stripped when the editor
// closes; only the user's draft above them is sent/restored.
EDITOR_QUOTE_PREFIX :: "#>"

@(private)
editor_write_quote_line :: proc(b: ^strings.Builder, line: string) {
	strings.write_string(b, EDITOR_QUOTE_PREFIX)
	strings.write_byte(b, ' ')
	strings.write_string(b, line)
	strings.write_byte(b, '\n')
}

// editor_compose_file builds the initial temp-file contents: the draft, then
// (for replies) a quoted block at the bottom with every line prefixed by `#>`.
editor_compose_file :: proc(
	text: string,
	reply: ReplyTarget,
	allocator := context.temp_allocator,
) -> string {
	if reply.msg_id == 0 {
		return text
	}
	quote_text := reply.full_text if reply.full_text != "" else reply.snippet
	sb := strings.builder_make_len_cap(0, len(text) + len(quote_text) + 128, allocator)
	if len(text) > 0 {
		strings.write_string(&sb, text)
		if text[len(text) - 1] != '\n' {
			strings.write_byte(&sb, '\n')
		}
		strings.write_byte(&sb, '\n')
	} else {
		// Leave a blank draft line above the quote for an empty reply.
		strings.write_byte(&sb, '\n')
	}
	sender := reply.sender if reply.sender != "" else "Unknown"
	{
		line := fmt.tprintf("Reply to %s:", sender)
		// Avoid nesting temp allocations in a way that leaks when a caller
		// supplies a non-temp allocator; this line is short and transient.
		editor_write_quote_line(&sb, line)
	}
	if len(quote_text) == 0 {
		editor_write_quote_line(&sb, "")
	} else {
		rest := quote_text
		for {
			nl := strings.index_byte(rest, '\n')
			line := rest if nl < 0 else rest[:nl]
			editor_write_quote_line(&sb, line)
			if nl < 0 do break
			rest = rest[nl + 1:]
			if len(rest) == 0 do break
		}
	}
	return strings.to_string(sb)
}

// editor_strip_quotes removes quoted reply lines from editor output.
editor_strip_quotes :: proc(raw: string, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make_len_cap(0, len(raw), allocator)
	rest := raw
	for {
		nl := strings.index_byte(rest, '\n')
		line := rest if nl < 0 else rest[:nl]
		if !strings.has_prefix(line, EDITOR_QUOTE_PREFIX) {
			strings.write_string(&sb, line)
			if nl >= 0 {
				strings.write_byte(&sb, '\n')
			}
		}
		if nl < 0 do break
		rest = rest[nl + 1:]
	}
	return strings.to_string(sb)
}

@(private)
deliver_editor_result :: proc(
	app: ^App,
	content: string,
	chat_name: string,
	unchanged: bool,
	same_chat: bool,
) {
	reply := app.editor.reply_target
	app.editor.reply_target = {}
	if reply.msg_id == 0 {
		delete(reply.sender)
		delete(reply.snippet)
		delete(reply.full_text)
		reply = {}
	}
	if same_chat {
		apply_editor_result(
			app,
			content,
			app.editor.editing_msg_id,
			reply,
			reply.msg_id != 0,
		)
		if unchanged {
			push_notification(
				app,
				fmt.tprintf("Editor didn't modify the file for %s", chat_name),
			)
		} else {
			push_notification(
				app,
				fmt.tprintf("Editor done for %s — Enter to send, Esc to cancel", chat_name),
			)
		}
	} else {
		close_modal(app)
		app.modal.active = true
		app.modal.type = .EditorReturn
		app.modal.chat_id = app.editor.chat_id
		app.modal.editor_text = strings.clone(content)
		app.modal.editor_editing_msg_id = app.editor.editing_msg_id
		app.modal.editor_reply = reply
	}
}

handle_editor_done :: proc(app: ^App) {
	state, w_err := os.process_wait(app.editor.process, 0)
	if w_err != nil || !state.exited {return}
	app.editor.waiting = false
	defer cleanup_editor(app)
	if app.quitting {return}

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
	if r_err == nil {
		raw := string(data)
		if app.editor.reply_target.msg_id != 0 {
			raw = editor_strip_quotes(raw)
		}
		content := strings.trim_space(raw)
		unchanged := content == strings.trim_space(app.editor.initial_text)
		if unchanged {
			// Restore the exact original draft (including whitespace / empty
			// drafts with reply context) instead of dropping the input box.
			deliver_editor_result(app, app.editor.initial_text, chat_name, true, same_chat)
		} else if len(content) > 0 {
			deliver_editor_result(app, content, chat_name, false, same_chat)
		} else {
			push_notification(app, fmt.aprintf("Editor returned empty message for %s", chat_name))
		}
	} else {
		push_notification(app, fmt.aprintf("Failed to read editor output for %s", chat_name))
	}
}

@(private)
terminal_append_prefix :: proc(cmd: ^[dynamic]string, prog: string) {
	switch base_filename(prog) {
	case "kitty":
		append(cmd, "--wait-for-single-instance-window-close")
	case "ghostty":
		append(cmd, "--gtk-single-instance=false")
		append(cmd, "-e")
	case "wezterm":
		append(cmd, "start", "--")
	case:
		append(cmd, "-e")
	}
}

@(private)
terminal_add_candidate :: proc(cands: ^[dynamic]string, prog: string) {
	trimmed := strings.trim_space(prog)
	if len(trimmed) == 0 {return}
	for existing in cands^ {
		if existing == trimmed {return}
	}
	append(cands, trimmed)
}

@(private)
terminal_candidates :: proc() -> [dynamic]string {
	cands := make([dynamic]string, 0, 8, context.temp_allocator)

	terminal_add_candidate(&cands, os.get_env("TERMINAL", context.temp_allocator))
	terminal_add_candidate(&cands, os.get_env("WEZTERM_EXECUTABLE", context.temp_allocator))

	tp := strings.to_lower(os.get_env("TERM_PROGRAM", context.temp_allocator), context.temp_allocator)
	switch tp {
	case "ghostty":
		terminal_add_candidate(&cands, "ghostty")
	case "kitty":
		terminal_add_candidate(&cands, "kitty")
	case "wezterm":
		terminal_add_candidate(&cands, "wezterm")
	case "alacritty":
		terminal_add_candidate(&cands, "alacritty")
	}

	term := strings.to_lower(os.get_env("TERM", context.temp_allocator), context.temp_allocator)
	switch term {
	case "xterm-kitty":
		terminal_add_candidate(&cands, "kitty")
	case "xterm-ghostty":
		terminal_add_candidate(&cands, "ghostty")
	case "foot", "foot-extra":
		terminal_add_candidate(&cands, "foot")
	case "alacritty":
		terminal_add_candidate(&cands, "alacritty")
	case "wezterm":
		terminal_add_candidate(&cands, "wezterm")
	}

	if len(os.get_env("KITTY_WINDOW_ID", context.temp_allocator)) > 0 {
		terminal_add_candidate(&cands, "kitty")
	}
	if len(os.get_env("GHOSTTY_RESOURCES_DIR", context.temp_allocator)) > 0 {
		terminal_add_candidate(&cands, "ghostty")
	}

	// Fallbacks when TERM/TERMINAL don't identify a launchable emulator.
	terminal_add_candidate(&cands, "xterm")
	terminal_add_candidate(&cands, "kitty")
	terminal_add_candidate(&cands, "ghostty")
	terminal_add_candidate(&cands, "foot")
	terminal_add_candidate(&cands, "alacritty")
	return cands
}

// start_in_terminal launches program_args in a new terminal window, trying
// terminal binaries derived from $TERMINAL / $TERM_PROGRAM / $TERM and common
// fallbacks until one starts.
@(private)
start_in_terminal :: proc(program_args: []string) -> (proc_handle: os.Process, err: os.Error) {
	cands := terminal_candidates()
	for prog in cands {
		cmd := make([dynamic]string, 0, len(program_args) + 4, context.temp_allocator)
		append(&cmd, prog)
		terminal_append_prefix(&cmd, prog)
		for a in program_args {
			append(&cmd, a)
		}
		p, start_err := os.process_start(os.Process_Desc{command = cmd[:]})
		if start_err == nil {
			return p, nil
		}
		err = start_err
	}
	return {}, err
}

launch_editor :: proc(app: ^App) {
	if app.editor.waiting {return}
	pid := os.get_pid()
	app.editor.path = fmt.aprintf("/tmp/stogram_edit_%d.txt", pid)
	text := input_box_text(&app.input_box)
	defer delete(text)
	file_text := editor_compose_file(text, app.input_box.reply_target)
	// Always create the temp file, even for an empty draft: editors may not
	// create it on save/quit, and handle_editor_done reads it back.
	f, ferr := os.open(
		app.editor.path,
		{.Write, .Create, .Trunc},
		os.Permissions_Default_File,
	)
	if ferr == nil {
		if len(file_text) > 0 {
			_, _ = os.write(f, transmute([]byte)file_text)
		}
		_ = os.close(f)
	}
	editor_cmd := os.get_env("EDITOR", context.temp_allocator)
	if editor_cmd == "" {editor_cmd = "vi"}
	p, err := start_in_terminal({editor_cmd, app.editor.path})
	if err != nil {
		push_notification(app, fmt.aprintf("Failed to launch editor: %s", os.error_string(err)))
		_ = os.remove(app.editor.path)
		app.editor.path = ""
		return
	}
	app.editor.initial_text = strings.clone(text)
	app.editor.name = strings.clone(editor_cmd)
	app.editor.chat_id = app.active_chat
	app.editor.editing_msg_id = app.input_box.editing_msg_id
	if app.input_box.reply_target.msg_id != 0 {
		app.editor.reply_target = {
			msg_id    = app.input_box.reply_target.msg_id,
			sender    = strings.clone(app.input_box.reply_target.sender),
			snippet   = strings.clone(app.input_box.reply_target.snippet),
			full_text = strings.clone(app.input_box.reply_target.full_text),
		}
	} else {
		app.editor.reply_target = {}
	}
	chat_name := "Unknown"
	for c in app.chats {
		if c.id == app.active_chat {chat_name = c.title; break}
	}
	verb := "Composing"
	if app.editor.editing_msg_id != 0 {
		verb = "Editing"
	} else if app.editor.reply_target.msg_id != 0 {
		verb = "Replying"
	}
	app.editor.process = p
	app.editor.waiting = true
	input_box_clear(&app.input_box)
	input_box_clear_reply_target(&app.input_box)
	app.input_box.editing_msg_id = 0
	app.input_box.chat_id = 0
	app.input_box.is_typing = false
	push_notification(
		app,
		fmt.aprintf("%s in editor for %s (%s)...", verb, chat_name, editor_cmd),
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
	picker_name:      string, // owned name of the running picker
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
		pp, err := start_in_terminal({c.prog, c.flag, app.attach.path})
		if err == nil {
			p = pp
			found = true
			picker_name = c.prog
			break
		}
	}
	if !found {
		push_notification(app, "No file picker could be launched (need terminal + yazi, ranger or lf)")
		_ = os.remove(app.attach.path)
		app.attach.path = ""
		return
	}

	app.attach.process = p
	app.attach.chat_id = app.active_chat
	app.attach.direct = direct
	if len(app.attach.picker_name) > 0 {
		delete(app.attach.picker_name)
	}
	app.attach.picker_name = strings.clone(picker_name)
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
	if len(app.attach.picker_name) > 0 {
		delete(app.attach.picker_name)
		app.attach.picker_name = ""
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
	if app.quitting {return}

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
		attach_ci := find_chat_by_id(app.chats, app.attach.chat_id)
		if chat_in_all_topics(attach_ci) {
			push_notification(app, "Select a topic before sending messages")
			return
		}
		topic_id := attach_ci != nil ? attach_ci.active_topic_id : active_topic_id(app)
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

@(private)
unique_save_path :: proc(cwd, name: string, used: ^map[string]bool) -> string {
	base := base_filename(name)
	dot := strings.last_index_byte(base, '.')
	stem := base
	ext := ""
	if dot > 0 {
		stem = base[:dot]
		ext = base[dot:]
	}
	candidate := base
	n := 1
	for {
		full := fmt.aprintf("%s/%s", cwd, candidate)
		if !os.exists(full) && !(candidate in used^) {
			used^[strings.clone(candidate)] = true
			return full
		}
		delete(full)
		candidate = fmt.tprintf("%s (%d)%s", stem, n, ext)
		n += 1
	}
}

// bulk_save_selected starts downloading and/or saving every deliverable media
// message in the chat's current selection. Already-downloaded files are copied
// immediately; pending downloads are saved when updateFile reports completion.
bulk_save_selected :: proc(app: ^App, ci: ^ChatInfo) {
	cwd := "."
	own_cwd := false
	if wd, err := os.get_working_directory(context.allocator); err == nil {
		cwd = wd
		own_cwd = true
	}
	defer if own_cwd do delete(cwd)

	used := make(map[string]bool)
	defer {
		for k, _ in used do delete(k)
		delete(used)
	}
	for item in app.bulk_saves {
		bn := base_filename(item.dest)
		if !(bn in used) {
			used[strings.clone(bn)] = true
		}
	}

	saved := 0
	pending := 0
	failed := 0
	for i := count(&ci.messages) - 1; i >= 0; i -= 1 {
		msg := get(&ci.messages, i)
		if _, ok := ci.selected[msg.id]; !ok {continue}
		if msg.media_type == .Text || msg.media_type == .Other {continue}
		has_local := msg.file_local_path != "" && os.exists(msg.file_local_path)
		if !has_local && msg.file_id == 0 {continue}

		name := default_save_name(msg)
		dest := unique_save_path(cwd, name, &used)
		delete(name)

		if has_local {
			if os.copy_file(dest, msg.file_local_path) == nil {
				saved += 1
			} else {
				failed += 1
			}
			delete(dest)
		} else {
			append(&app.bulk_saves, Bulk_Save_Item{file_id = msg.file_id, dest = dest})
			tdlib.send(app.td, tdlib.download_file(msg.file_id))
			pending += 1
		}
	}

	if saved == 0 && pending == 0 && failed == 0 {
		push_notification(app, "No media in selection")
		return
	}
	if saved > 0 {
		push_notification(app, fmt.aprintf("Saved %d file(s) to ./", saved))
	}
	if failed > 0 {
		push_notification(app, fmt.aprintf("Failed to save %d file(s)", failed))
	}
	if pending > 0 {
		push_notification(app, fmt.aprintf("Downloading %d file(s) to save...", pending))
	}
}

// complete_bulk_saves_for_file saves any queued bulk-download items whose file
// has just finished downloading.
complete_bulk_saves_for_file :: proc(app: ^App, file_id: i32, path: string) {
	i := 0
	for i < len(app.bulk_saves) {
		item := &app.bulk_saves[i]
		if item.file_id == file_id {
			if os.copy_file(item.dest, path) == nil {
				push_notification(app, fmt.aprintf("Saved to ./%s", base_filename(item.dest)))
			} else {
				push_notification(app, fmt.aprintf("Save failed: %s", base_filename(item.dest)))
			}
			delete(item.dest)
			ordered_remove(&app.bulk_saves, i)
			continue
		}
		i += 1
	}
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
