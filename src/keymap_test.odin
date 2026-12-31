package main

import "core:strings"
import "core:testing"
import "core:time"

import nc "notcurses"

@(test)
match_chord_single_prefix_and_sequence :: proc(t: ^testing.T) {
	bindings := []Binding{
		{chord = {{key = 'g'}, {key = 'g'}}, action = .ScrollFirst},
		{chord = {{key = 'g'}, {key = 'r'}}, action = .JumpToReply},
		{chord = {{key = 'j'}}, action = .ScrollDown},
	}
	kb := Keymap{bindings = bindings}

	action, kind := match_chord(kb, []KeyStroke{{key = 'g'}})
	testing.expect_value(t, kind, Match_Kind.Prefix)

	action, kind = match_chord(kb, []KeyStroke{{key = 'g'}, {key = 'g'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ScrollFirst)

	action, kind = match_chord(kb, []KeyStroke{{key = 'g'}, {key = 'r'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.JumpToReply)

	action, kind = match_chord(kb, []KeyStroke{{key = 'j'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ScrollDown)

	action, kind = match_chord(kb, []KeyStroke{{key = 'x'}})
	testing.expect_value(t, kind, Match_Kind.None)
	_ = action
}

@(test)
match_chord_specific_and_shared :: proc(t: ^testing.T) {
	specific := []Binding{
		{chord = {{key = 'g'}, {key = 'r'}}, action = .JumpToReply},
		{chord = {{key = 'j'}}, action = .Reply},
	}
	kb := Keymap{bindings = specific, shared = scroll_bindings}

	// Shared chord resolves when specific has no matching binding.
	action, kind := match_chord(kb, []KeyStroke{{key = 'g', mods = M_SHIFT}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ScrollLast)

	// Specific binding overrides a shared chord with the same keys.
	action, kind = match_chord(kb, []KeyStroke{{key = 'j'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.Reply)

	// A one-stroke prefix of both specific (`g r`) and shared (`g g`) chords.
	action, kind = match_chord(kb, []KeyStroke{{key = 'g'}})
	testing.expect_value(t, kind, Match_Kind.Prefix)
	action, kind = match_chord(kb, []KeyStroke{{key = 'g'}, {key = 'g'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ScrollFirst)
}

@(test)
handle_key_pending_chord_state :: proc(t: ^testing.T) {
	app: App
	app.focus = .Messages
	app.active_idx = -1
	app.keybinds = default_keybinds()
	app.busy.paused = true // avoid diagnostic allocations in this unit test

	// `g` is a chord prefix; it waits for the next stroke.
	handle_key(&app, nc.NcInput{id = 'g'})
	testing.expect_value(t, app.key_state.len, 1)

	// `g g` completes ScrollFirst and clears the pending state.
	handle_key(&app, nc.NcInput{id = 'g'})
	testing.expect_value(t, app.key_state.len, 0)

	// `g r` completes the view-specific JumpToReply chord.
	handle_key(&app, nc.NcInput{id = 'g'})
	testing.expect_value(t, app.key_state.len, 1)
	handle_key(&app, nc.NcInput{id = 'r'})
	testing.expect_value(t, app.key_state.len, 0)

	// A non-matching stroke cancels the prefix and is processed fresh.
	handle_key(&app, nc.NcInput{id = 'g'})
	testing.expect_value(t, app.key_state.len, 1)
	handle_key(&app, nc.NcInput{id = 'j'})
	testing.expect_value(t, app.key_state.len, 0)
}

@(test)
previous_chat_bound_to_ctrl_caret_in_chats_and_messages :: proc(t: ^testing.T) {
	kbs := default_keybinds()
	for focus in ([]FocusPane{.Chats, .Messages}) {
		kb := keymap_for(&kbs, .Normal, focus)
		for key in ([]u32{'^', '6'}) {
			action, kind := match_chord(kb, []KeyStroke{{key = key, mods = M_CTRL}})
			testing.expect_value(t, kind, Match_Kind.Exact)
			testing.expect_value(t, action, Action.PreviousChat)
		}
	}
}

@(test)
dangerous_actions_use_explicit_chords :: proc(t: ^testing.T) {
	kbs := default_keybinds()
	msg := keymap_for(&kbs, .Normal, .Messages)

	// Ctrl+d is generic page-down, not delete.
	action, kind := match_chord(msg, []KeyStroke{{key = 'd', mods = M_CTRL}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ScrollPageDown)

	// Delete is the explicit `d m` chord; `d` alone is only a prefix and
	// `dd` is intentionally unbound.
	action, kind = match_chord(msg, []KeyStroke{{key = 'd'}})
	testing.expect_value(t, kind, Match_Kind.Prefix)
	action, kind = match_chord(msg, []KeyStroke{{key = 'd'}, {key = 'd'}})
	testing.expect_value(t, kind, Match_Kind.None)
	_ = action
	action, kind = match_chord(msg, []KeyStroke{{key = 'd'}, {key = 'm'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.DeleteMessage)

	// Forwarding yanked messages uses the `p y` chord, not bare `p`.
	action, kind = match_chord(msg, []KeyStroke{{key = 'p'}})
	testing.expect_value(t, kind, Match_Kind.Prefix)
	action, kind = match_chord(msg, []KeyStroke{{key = 'p'}, {key = 'y'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ForwardYank)

	action, kind = match_chord(msg, []KeyStroke{{key = 'g'}, {key = 'i'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ToggleChatInfo)

	// Lowercase acts inline; uppercase is the same action in the external
	// editor (i/I, c/C, r/R).
	action, kind = match_chord(msg, []KeyStroke{{key = 'i', mods = M_SHIFT}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.StartInsertEditor)
	action, kind = match_chord(msg, []KeyStroke{{key = 'c'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.EditMessage)
	action, kind = match_chord(msg, []KeyStroke{{key = 'c', mods = M_SHIFT}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.EditMessageEditor)
	action, kind = match_chord(msg, []KeyStroke{{key = 'r', mods = M_SHIFT}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ReplyEditor)

	// Process kill also requires a deliberate `d p` chord.
	procs := keymap_for(&kbs, .ProcsPanel, .Messages)
	action, kind = match_chord(procs, []KeyStroke{{key = 'd'}})
	testing.expect_value(t, kind, Match_Kind.Prefix)
	action, kind = match_chord(procs, []KeyStroke{{key = 'd'}, {key = 'p'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ProcsKill)

	// Delete confirmation cannot be accepted by a bare Enter; it requires
	// the `y` then Enter chord.
	del := keymap_for(&kbs, .DeleteModal, .Messages)
	action, kind = match_chord(del, []KeyStroke{{key = 13}})
	testing.expect_value(t, kind, Match_Kind.None)
	_ = action
	action, kind = match_chord(del, []KeyStroke{{key = 'y'}})
	testing.expect_value(t, kind, Match_Kind.Prefix)
	action, kind = match_chord(del, []KeyStroke{{key = 'y'}, {key = 13}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ModalConfirm)
}

@(test)
scroll_target_for_modes_and_focus :: proc(t: ^testing.T) {
	testing.expect_value(t, scroll_target_for(.Normal, .Chats), Scroll_Target.Chats)
	testing.expect_value(t, scroll_target_for(.Normal, .Messages), Scroll_Target.Messages)
	testing.expect_value(t, scroll_target_for(.Normal, .Auth), Scroll_Target.None)
	testing.expect_value(t, scroll_target_for(.Insert, .Messages), Scroll_Target.None)
	testing.expect_value(t, scroll_target_for(.ProcsPanel, .Messages), Scroll_Target.Procs)
	testing.expect_value(t, scroll_target_for(.TopicsPanel, .Messages), Scroll_Target.Topics)
	testing.expect_value(t, scroll_target_for(.BusyPanel, .Messages), Scroll_Target.Busy)
	testing.expect_value(t, scroll_target_for(.ChatSearch, .Chats), Scroll_Target.ChatSearch)
	testing.expect_value(t, scroll_target_for(.HelpPanel, .Chats), Scroll_Target.Help)
}

@(test)
chord_continuations_and_formatting :: proc(t: ^testing.T) {
	app: App
	app.keybinds = default_keybinds()
	kbs := app.keybinds
	msg := keymap_for(&kbs, .Normal, .Messages)

	conts := make([dynamic]Chord_Continuation, 0, 8, context.temp_allocator)
	defer delete(conts)
	collect_chord_continuations(msg, []KeyStroke{{key = 'g'}}, &app, &conts)
	testing.expect_value(t, len(conts), 4)

	have_reply := false
	have_info := false
	have_forward := false
	have_first := false
	for c in conts {
		if c.action == .JumpToReply do have_reply = true
		if c.action == .ToggleChatInfo do have_info = true
		if c.action == .JumpToForwardSource do have_forward = true
		if c.action == .ScrollFirst do have_first = true
		testing.expect(t, len(c.description) > 0, "continuation has description")
	}
	testing.expect(t, have_reply && have_info && have_forward && have_first, "all g-prefix actions listed")

	testing.expect_value(t, format_chord([]KeyStroke{{key = 'g'}, {key = 'g'}}), "g g")
	testing.expect_value(t, format_chord([]KeyStroke{{key = 'd'}, {key = 'm'}}), "d m")
	testing.expect_value(t, format_chord([]KeyStroke{{key = 'i', mods = M_SHIFT}}), "I")
	testing.expect_value(t, format_chord([]KeyStroke{{key = 'd', mods = M_CTRL}}), "Ctrl+d")
}

@(test)
legacy_alt_prefix_combines_stroke :: proc(t: ^testing.T) {
	app: App
	app.focus = .Messages
	app.input_box.is_typing = true
	app.keybinds = default_keybinds()
	app.keybinds.insert = {
		bindings = {{chord = {{key = 'a', mods = M_ALT}}, action = .ToggleChatInfo}},
		fallback = .InsertChar,
	}
	app.busy.paused = true
	defer paste_destroy(&app.paste)

	handle_paste_key(&app, KeyPress{id = 27})
	testing.expect_value(t, len(app.paste.prefix), 1)
	handle_paste_key(&app, KeyPress{id = 'a'})
	testing.expect_value(t, len(app.paste.prefix), 0)
	testing.expect(t, app.show_chat_info, "ESC+a is delivered as Alt+a")
}

@(test)
expired_esc_prefix_replays_once :: proc(t: ^testing.T) {
	app: App
	app.focus = .Messages
	app.input_box.is_typing = true
	app.keybinds = default_keybinds()
	app.busy.paused = true
	defer paste_destroy(&app.paste)

	handle_paste_key(&app, KeyPress{id = 27})
	testing.expect_value(t, len(app.paste.prefix), 1)
	app.paste.prefix_started = time.Time{}

	msgs := make([dynamic]Msg, 0, 4)
	defer delete(msgs)
	flush_expired_paste_prefix(&app, &msgs)
	testing.expect_value(t, len(msgs), 1)
	testing.expect_value(t, len(app.paste.prefix), 1) // replayed during Handle
	handle_msg(&app, msgs[0])
	testing.expect_value(t, len(app.paste.prefix), 0)
	testing.expect(t, !app.input_box.is_typing, "standalone Esc cancels input")
}

@(test)
help_lines_group_aliases_without_duplicates :: proc(t: ^testing.T) {
	app: App
	lines := make([dynamic]Help_Line, 0, 64, context.temp_allocator)
	defer delete(lines)
	help_add_bindings(&lines, insert_bindings, &app)

	submit_lines := 0
	left_text := ""
	for l in lines {
		if strings.contains(l.text, "send/submit") {submit_lines += 1}
		if strings.contains(l.text, "cursor left") {left_text = l.text}
	}
	testing.expect_value(t, submit_lines, 1)
	testing.expect(t, strings.contains(left_text, "←"), "left arrow listed")
	testing.expect(t, strings.contains(left_text, "Ctrl+h"), "Ctrl+h alias listed")
	testing.expect(t, strings.contains(left_text, "Ctrl+b"), "Ctrl+b alias listed")

	for i in 0 ..< len(lines) {
		for j in i + 1 ..< len(lines) {
			testing.expect(t, lines[i].text != lines[j].text, "no duplicate help rows")
		}
	}
}

@(test)
help_panel_bindings :: proc(t: ^testing.T) {
	kbs := default_keybinds()
	chats := keymap_for(&kbs, .Normal, .Chats)
	action, kind := match_chord(chats, []KeyStroke{{key = '?'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.OpenHelpPanel)

	help := keymap_for(&kbs, .HelpPanel, .Chats)
	action, kind = match_chord(help, []KeyStroke{{key = '?'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.HelpClose)
	action, kind = match_chord(help, []KeyStroke{{key = 'j'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ScrollDown)

	insert := keymap_for(&kbs, .Insert, .Messages)
	action, kind = match_chord(insert, []KeyStroke{{key = 'e', mods = M_ALT}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.InputEditExternal)
	action, kind = match_chord(insert, []KeyStroke{{key = 'h', mods = M_ALT}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.OpenHelpPanel)
}

@(test)
selection_and_mark_keys :: proc(t: ^testing.T) {
	kbs := default_keybinds()
	msg := keymap_for(&kbs, .Normal, .Messages)
	action, kind := match_chord(msg, []KeyStroke{{key = 'v'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ToggleSelection)
	action, kind = match_chord(msg, []KeyStroke{{key = 'v', mods = M_SHIFT}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ClearSelection)

	app: App
	app.focus = .Messages
	app.active_idx = -1
	app.keybinds = kbs
	app.busy.paused = true

	action, kind = match_chord(msg, []KeyStroke{{key = 'm', mods = M_SHIFT}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.OpenMarksPanel)
	marks_kb := keymap_for(&kbs, .MarksPanel, .Messages)
	action, kind = match_chord(marks_kb, []KeyStroke{{key = nc.NCKEY_ENTER}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.MarksSelect)
	action, kind = match_chord(marks_kb, []KeyStroke{{key = nc.NCKEY_ESC}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.MarksClose)

	// `m` enters mark-set prefix; the next letter is consumed as the mark name.
	handle_key(&app, nc.NcInput{id = 'm'})
	testing.expect_value(t, app.mark_prefix, Mark_Prefix.Set)
	handle_key(&app, nc.NcInput{id = 'a'})
	testing.expect_value(t, app.mark_prefix, Mark_Prefix.None)

	// `'` / backtick enter jump prefix; Esc cancels it and falls through.
	handle_key(&app, nc.NcInput{id = '\''})
	testing.expect_value(t, app.mark_prefix, Mark_Prefix.Jump)
	handle_key(&app, nc.NcInput{id = 27})
	testing.expect_value(t, app.mark_prefix, Mark_Prefix.None)

	idx, ok := mark_letter_index(KeyStroke{key = 'z'})
	testing.expect(t, ok && idx == 25, "z maps to mark index 25")
	_, ok = mark_letter_index(KeyStroke{key = 'a', mods = M_CTRL})
	testing.expect(t, !ok, "modified letters are not mark names")
}

@(test)
narrow_layout_reserves_pane_widths :: proc(t: ^testing.T) {
	app: App
	app.show_chat_info = true
	app.cached_root_width = NARROW_LAYOUT_WIDTH - 1
	testing.expect(t, is_narrow_layout(&app))
	testing.expect_value(t, chat_list_reserved_width(&app), 0)
	testing.expect_value(t, chat_info_reserved_width(&app), 0)

	app.cached_root_width = NARROW_LAYOUT_WIDTH
	testing.expect(t, !is_narrow_layout(&app))
	testing.expect_value(t, chat_list_reserved_width(&app), CHAT_LIST_WIDTH)
	testing.expect_value(t, chat_info_reserved_width(&app), CHAT_INFO_WIDTH)
}

@(test)
input_draft_is_scoped_to_its_chat :: proc(t: ^testing.T) {
	app: App
	app.keybinds = default_keybinds()
	app.busy.paused = true
	app.focus = .Messages
	app.active_idx = 0
	app.active_chat = 100
	app.input_box.is_typing = true
	app.input_box.chat_id = 100

	testing.expect(t, input_box_active(&app), "draft active in its chat")
	mode, _ := active_mode(&app)
	testing.expect_value(t, mode, Mode.Insert)

	app.active_chat = 200
	testing.expect(t, !input_box_active(&app), "draft hidden in another chat")
	mode, _ = active_mode(&app)
	testing.expect_value(t, mode, Mode.Normal)

	// Alt+h opens help from inside the input box and filters it to input keys.
	app.active_chat = 100
	handle_key(&app, nc.NcInput{id = 'h', modifiers = {.ALT}})
	testing.expect(t, app.help_open, "Alt+h opens help while typing")
	testing.expect(t, app.help_filtered, "input help is filtered")
	lines := help_collect_lines(&app)
	defer delete(lines)
	has_input_hint := false
	has_chat_list_hint := false
	for line in lines {
		if strings.contains(line.text, "edit current input in external editor") {
			has_input_hint = true
		}
		if strings.contains(line.text, "open chat") {
			has_chat_list_hint = true
		}
	}
	testing.expect(t, has_input_hint, "input bindings shown")
	testing.expect(t, !has_chat_list_hint, "chat list bindings filtered out")
}

@(test)
quit_wait_controls_and_blockers :: proc(t: ^testing.T) {
	app: App
	app.quitting = true
	app.keybinds = default_keybinds()
	app.busy.paused = true

	kb := keymap_for(&app.keybinds, .QuitWait, .Messages)
	action, kind := match_chord(kb, []KeyStroke{{key = 'q'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ForceQuit)

	action, kind = match_chord(kb, []KeyStroke{{key = nc.NCKEY_ESC}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.QuitCancel)

	testing.expect(t, quit_can_exit(&app), "no blockers means immediate quit")
	app.editor.waiting = true
	testing.expect(t, !quit_can_exit(&app), "editor blocks quit")
	app.editor.waiting = false
	app.attach.waiting = true
	testing.expect(t, !quit_can_exit(&app), "file picker blocks quit")
	app.attach.waiting = false
	app.subprocesses = make([dynamic]Proc_Entry)
	defer delete(app.subprocesses)
	append(&app.subprocesses, Proc_Entry{label = "mpv"})
	testing.expect(t, !quit_can_exit(&app), "tracked subprocess blocks quit")
}

@(test)
shift_enter_inserts_newline_in_input_box :: proc(t: ^testing.T) {
	kbs := default_keybinds()
	insert := keymap_for(&kbs, .Insert, .Messages)
	for key in ([]rune{nc.NCKEY_ENTER, 13, 10}) {
		action, kind := match_chord(insert, []KeyStroke{{key = u32(key), mods = M_SHIFT}})
		testing.expect_value(t, kind, Match_Kind.Exact)
		testing.expect_value(t, action, Action.InputNewline)
	}
	action, kind := match_chord(insert, []KeyStroke{{key = u32(nc.NCKEY_ENTER)}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.InputSubmit)

	app: App
	app.keybinds = kbs
	app.busy.paused = true
	app.focus = .Messages
	app.active_idx = 0
	app.active_chat = 100
	app.cached_root_width = 120
	app.cached_root_height = 40
	app.input_box.is_typing = true
	app.input_box.chat_id = 100
	defer delete(app.input_box.text)

	input_box_add_text(&app.input_box, "hello")
	handle_key(&app, nc.NcInput{id = 13, modifiers = {.SHIFT}})
	handle_key(&app, nc.NcInput{id = nc.NCKEY_ENTER, modifiers = {.SHIFT}})
	handle_key(&app, nc.NcInput{id = 'w'})

	text := input_box_text(&app.input_box, context.temp_allocator)
	testing.expect_value(t, text, "hello\n\nw")
	testing.expect_value(t, app.input_box.cursor_pos, len(app.input_box.text))
}
