package main

import "core:fmt"
import "core:os"
import "core:strings"

import nc "notcurses"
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
	append(&args, msg.file_local_path)
	p, err := os.process_start(os.Process_Desc{command = args[:]})
	if err != nil {
		push_notification(app, fmt.tprintf("Failed to open media: %s", os.error_string(err)))
	} else {
		track_subprocess(app, p, fmt.tprintf("%s %s", args[0], base_filename(msg.file_local_path)))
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
	push_notification(app, fmt.tprintf("Killed %s", e.label))
}

handle_procs_panel_key :: proc(app: ^App, ni: nc.NcInput) -> bool {
	p := &app.procs_panel
	if !p.open {return false}
	key := ni.id
	switch key {
	case 'j', nc.NCKEY_DOWN:
		if len(app.subprocesses) > 0 {
			p.sel = min(p.sel + 1, len(app.subprocesses) - 1)
		}
	case 'k', nc.NCKEY_UP:
		if p.sel > 0 do p.sel -= 1
	case 'x', 'd', nc.NCKEY_ENTER, 10, 13:
		kill_subprocess(app, p.sel)
	case 'q', 27, 'P':
		p.open = false
	}
	return true
}

build_procs_panel :: proc(app: ^App) {
	p := &app.procs_panel
	if !p.open {return}

	n := len(app.subprocesses)
	p.sel = clamp(p.sel, 0, max(n - 1, 0))

	w := 46
	tui.begin_floating(&app.ui, "procs_panel", .Center, w, 0, opts={
		bg = app.theme.modal_bg,
		fg = app.theme.text_primary,
		draw_border = true,
	})
	tui.text(
		&app.ui,
		"p_hdr",
		tui.fixed_h(1),
		" subprocesses — x/Enter kill, q/Esc close",
		app.theme.accent,
		app.theme.modal_bg,
	)
	if n == 0 {
		tui.text(&app.ui, "p_empty", tui.fixed_h(1), " none running", app.theme.text_dim, app.theme.modal_bg)
	}
	for i in 0 ..< n {
		e := &app.subprocesses[i]
		row_bg := i == p.sel ? app.theme.cursor_bg : UI_Color{}
		marker := i == p.sel ? '>' : ' '
		label := grapheme_truncate(e.label, w - 20)
		row := fmt.tprintf("%c %2d  %-16s pid %d", marker, i + 1, label, e.process.pid)
		tui.text(&app.ui, fmt.tprintf("p_%d", i), tui.fixed_h(1), row, app.theme.text_primary, row_bg)
	}
}
