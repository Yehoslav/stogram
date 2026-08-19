package main

import "core:fmt"
import "core:os"
import "core:strings"


Subprocess :: struct {
	waiting: bool,
	process: os.Process,
	chat_id: i64,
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
			fmt.tprintf("'%s' failed (exit code %d)", app.editor.name, state.exit_code),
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
					fmt.tprintf("Edit done for %s — Enter to send, Esc to cancel", chat_name),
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
			push_notification(app, fmt.tprintf("Editor returned empty message for %s", chat_name))
		}
	} else {
		push_notification(app, fmt.tprintf("Failed to read editor output for %s", chat_name))
	}
}

launch_editor :: proc(app: ^App) {
	if app.editor.waiting {return}
	pid := os.get_pid()
	app.editor.path = fmt.aprintf("/tmp/stogram_edit_%d.txt", pid)
	text := input_box_text(&app.input_box)
	defer delete(text)
	if len(text) > 0 {
		f, err := os.open(app.editor.path, {.Write, .Create}, os.Permissions_Default_File)
		if err == nil {
			_, _ = os.write(f, transmute([]byte)text)
			_ = os.close(f)
		}
	}
	term := os.get_env("TERM", context.temp_allocator)
	if term == "" {term = "xterm"}
	editor_cmd := os.get_env("EDITOR", context.temp_allocator)
	if editor_cmd == "" {editor_cmd = "vi"}
	p, err := os.process_start(
		os.Process_Desc{command = {term, "-e", editor_cmd, app.editor.path}},
	)
	if err != nil {
		push_notification(app, fmt.tprintf("Failed to launch editor: %s", os.error_string(err)))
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
	update_sb(&app.status_buf, "Editing message for %s in %s (%s)...", chat_name, editor_cmd, term)
}

launch_media :: proc(app: ^App, msg: ^MessageInfo) {
	if msg.file_local_path == "" {
		push_notification(app, "File not downloaded yet")
		return
	}
	if !os.exists(msg.file_local_path) {
		push_notification(app, "File not found on disk")
		return
	}
	args: [dynamic]string
	defer delete(args)
	#partial switch msg.media_type {
	case .Photo, .Sticker:
		append(&args, "nsxiv")
	case .Video, .VideoNote, .Audio, .VoiceNote, .Animation:
		append(&args, "mpv", "--loop-file")
	case .Document:
		append(&args, "xdg-open")
	case:
		push_notification(app, "Cannot open this media type")
		return
	}
	append(&args, msg.file_local_path)
	p, err := os.process_start(os.Process_Desc{command = args[:]})
	if err != nil {
		push_notification(app, fmt.tprintf("Failed to open media: %s", os.error_string(err)))
	} else {
		append(&app.subprocesses, p)
	}
}

reap_subprocesses :: proc(app: ^App) {
	i := 0
	for i < len(app.subprocesses) {
		state, w_err := os.process_wait(app.subprocesses[i], 0)
		if state.exited {
			unordered_remove(&app.subprocesses, i)
		} else {
			i += 1
		}
	}
}
