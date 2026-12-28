package main

import "core:fmt"
import "core:time"
import "core:unicode"

import nc "notcurses"

// ── Modes ──
//
// The active mode decides which binding table receives a keypress. Modal /
// search / procs overlays are modes themselves (they swallow input while
// open); text entry is Insert / AuthPrompt; everything else is Normal, which
// is further split by which pane has focus. Adding a vim-like Visual or
// Command mode later is a new enum value + one table.
Mode :: enum {
	Normal,
	Insert,
	Search,
	ChatSearch,
	Modal,
	SaveAs,
	ProcsPanel,
	TopicsPanel,
	AuthPrompt,
	BusyPanel,
}

// ── Binding tables ──
//
// Bindings are exact-match chords → actions. There is deliberately no
// modifier wildcarding: "i" only fires for Shift-neutral, Ctrl-neutral "i".
Binding :: struct {
	chord:  KeyChord,
	action: Action,
}

Precedence :: enum {
	None       = 0, // unhandled — the app ignores the key
	InsertChar = 1, // printable text lands in the focused text field
	Swallow    = 2, // consumed but meaningless in this mode (overlays)
}

Keymap :: struct {
	bindings:  []Binding,
	fallback:  Precedence,
}

Keybinds :: struct {
	normal:      [FocusPane]Keymap, // per-pane Normal-mode tables
	insert:      Keymap,
	search:      Keymap,
	chat_search: Keymap,
	modal:       Keymap,
	save_as:     Keymap,
	procs:       Keymap,
	topics:      Keymap,
	auth:        Keymap,
	busy:        Keymap,
}

// ── Default tables ──
// All chords are written in canonical form (lowercase letters + explicit
// modifier sets), mirroring what canonicalize_key produces at runtime.
@(private)
auth_normal_bindings := []Binding{
	{chord = {key = 'q'}, action = .Quit},
	{chord = {key = 'b'}, action = .OpenBusyPanel},
}

@(private)
chats_normal_bindings := []Binding{
	{chord = {key = 'j'}, action = .ChatListDown},
	{chord = {key = nc.NCKEY_DOWN}, action = .ChatListDown},
	{chord = {key = 'k'}, action = .ChatListUp},
	{chord = {key = nc.NCKEY_UP}, action = .ChatListUp},
	{chord = {key = 'l'}, action = .OpenChat},
	{chord = {key = nc.NCKEY_RIGHT}, action = .OpenChat},
	{chord = {key = 10}, action = .OpenChat},
	{chord = {key = 13}, action = .OpenChat},
	{chord = {key = nc.NCKEY_ENTER}, action = .OpenChat},
	{chord = {key = nc.NCKEY_TAB}, action = .SwitchFocus},
	{chord = {key = '/'}, action = .StartChatSearch},
	{chord = {key = 'n'}, action = .ChatNavNext},
	{chord = {key = 'n', mods = M_SHIFT}, action = .ChatNavPrev},
	{chord = {key = '['}, action = .FolderPrev},
	{chord = {key = ']'}, action = .FolderNext},
	{chord = {key = 't'}, action = .ToggleTopics},
	{chord = {key = 'p', mods = M_SHIFT}, action = .OpenProcsPanel},
	{chord = {key = 'b'}, action = .OpenBusyPanel},
	{chord = {key = 'q'}, action = .Quit},
}

@(private)
msg_normal_bindings := []Binding{
	{chord = {key = nc.NCKEY_TAB}, action = .SwitchFocus},
	{chord = {key = nc.NCKEY_ESC}, action = .ClearMarks},
	{chord = {key = 'h'}, action = .FocusChats},
	{chord = {key = nc.NCKEY_LEFT}, action = .FocusChats},
	{chord = {key = 'r'}, action = .Reply},
	{chord = {key = 'i'}, action = .StartInsert},
	{chord = {key = 'e'}, action = .EditMessage},
	{chord = {key = 'e', mods = M_SHIFT}, action = .LaunchEditor},
	{chord = {key = 's'}, action = .SaveMedia},
	{chord = {key = 'i', mods = M_SHIFT}, action = .ToggleChatInfo},
	{chord = {key = 'f', mods = M_SHIFT}, action = .ToggleAutoscroll},
	{chord = {key = 'm'}, action = .ToggleMark},
	{chord = {key = 'y'}, action = .Yank},
	{chord = {key = 'p'}, action = .ForwardYank},
	{chord = {key = 'x'}, action = .ExpandMessage},
	{chord = {key = 'j'}, action = .MsgDown},
	{chord = {key = nc.NCKEY_DOWN}, action = .MsgDown},
	{chord = {key = 'k'}, action = .MsgUp},
	{chord = {key = nc.NCKEY_UP}, action = .MsgUp},
	{chord = {key = 'g'}, action = .JumpToReply},
	{chord = {key = 'g', mods = M_SHIFT}, action = .JumpToNewest},
	{chord = {key = KEY_JUMP_FIRST_NEW}, action = .JumpToFirstNew},
	{chord = {key = 10}, action = .OpenMedia},
	{chord = {key = 13}, action = .OpenMedia},
	{chord = {key = nc.NCKEY_ENTER}, action = .OpenMedia},
	{chord = {key = 'd', mods = M_CTRL}, action = .DeleteMessage},
	{chord = {key = 'r', mods = M_CTRL}, action = .RefreshChatInfo},
	{chord = {key = 'a', mods = M_ALT}, action = .AttachFiles},
	{chord = {key = 'v', mods = M_CTRL}, action = .PasteImage},
	{chord = {key = '/'}, action = .StartSearch},
	{chord = {key = 'n'}, action = .SearchNext},
	{chord = {key = 'n', mods = M_SHIFT}, action = .SearchPrev},
	{chord = {key = 's', mods = M_CTRL}, action = .SaveSearchResults},
	{chord = {key = 'p', mods = M_SHIFT}, action = .OpenProcsPanel},
	{chord = {key = 's', mods = M_SHIFT}, action = .Snapshot},
	{chord = {key = '['}, action = .FolderPrev},
	{chord = {key = ']'}, action = .FolderNext},
	{chord = {key = 't'}, action = .ToggleTopics},
	{chord = {key = 'b'}, action = .OpenBusyPanel},
	{chord = {key = 'q'}, action = .Quit},
}

@(private)
insert_bindings := []Binding{
	{chord = {key = 10}, action = .InputSubmit},
	{chord = {key = 13}, action = .InputSubmit},
	{chord = {key = nc.NCKEY_ENTER}, action = .InputSubmit},
	{chord = {key = nc.NCKEY_ESC}, action = .InputCancel},
	{chord = {key = 127}, action = .InputBackspace},
	{chord = {key = 8}, action = .InputBackspace},
	{chord = {key = nc.NCKEY_BACKSPACE}, action = .InputBackspace},
	{chord = {key = 127, mods = M_CTRL}, action = .InputDeleteWord},
	{chord = {key = 8, mods = M_CTRL}, action = .InputDeleteWord},
	{chord = {key = nc.NCKEY_BACKSPACE, mods = M_CTRL}, action = .InputDeleteWord},
	{chord = {key = nc.NCKEY_DEL}, action = .InputDelete},
	{chord = {key = 'd', mods = M_CTRL}, action = .InputDelete},
	{chord = {key = nc.NCKEY_LEFT}, action = .InputLeft},
	{chord = {key = 'h', mods = M_CTRL}, action = .InputLeft},
	{chord = {key = 'b', mods = M_CTRL}, action = .InputLeft},
	{chord = {key = nc.NCKEY_RIGHT}, action = .InputRight},
	{chord = {key = 'l', mods = M_CTRL}, action = .InputRight},
	{chord = {key = 'f', mods = M_CTRL}, action = .InputRight},
	{chord = {key = nc.NCKEY_UP}, action = .InputUp},
	{chord = {key = 'k', mods = M_CTRL}, action = .InputUp},
	{chord = {key = nc.NCKEY_DOWN}, action = .InputDown},
	{chord = {key = 'j', mods = M_CTRL}, action = .InputDown},
	{chord = {key = nc.NCKEY_HOME}, action = .InputHome},
	{chord = {key = 'a', mods = M_CTRL}, action = .InputHome},
	{chord = {key = nc.NCKEY_END}, action = .InputEnd},
	{chord = {key = 'e', mods = M_CTRL}, action = .InputEnd},
	{chord = {key = 'u', mods = M_CTRL}, action = .InputDeleteToStart},
	{chord = {key = 'w', mods = M_CTRL}, action = .InputDeleteWord},
	{chord = {key = 'a', mods = M_ALT}, action = .AttachFiles},
	{chord = {key = 'v', mods = M_CTRL}, action = .PasteImage},
	{chord = {key = nc.NCKEY_TAB}, action = .SwitchFocus},
}

// Auth text prompts use the same editing table as Insert (without the
// focus-switching Tab), but InputSubmit means submit_input.
@(private)
auth_bindings := []Binding{
	{chord = {key = 10}, action = .InputSubmit},
	{chord = {key = 13}, action = .InputSubmit},
	{chord = {key = nc.NCKEY_ENTER}, action = .InputSubmit},
	{chord = {key = nc.NCKEY_ESC}, action = .InputCancel},
	{chord = {key = 127}, action = .InputBackspace},
	{chord = {key = 8}, action = .InputBackspace},
	{chord = {key = nc.NCKEY_BACKSPACE}, action = .InputBackspace},
	{chord = {key = 127, mods = M_CTRL}, action = .InputDeleteWord},
	{chord = {key = 8, mods = M_CTRL}, action = .InputDeleteWord},
	{chord = {key = nc.NCKEY_BACKSPACE, mods = M_CTRL}, action = .InputDeleteWord},
	{chord = {key = nc.NCKEY_DEL}, action = .InputDelete},
	{chord = {key = 'd', mods = M_CTRL}, action = .InputDelete},
	{chord = {key = nc.NCKEY_LEFT}, action = .InputLeft},
	{chord = {key = 'h', mods = M_CTRL}, action = .InputLeft},
	{chord = {key = 'b', mods = M_CTRL}, action = .InputLeft},
	{chord = {key = nc.NCKEY_RIGHT}, action = .InputRight},
	{chord = {key = 'l', mods = M_CTRL}, action = .InputRight},
	{chord = {key = 'f', mods = M_CTRL}, action = .InputRight},
	{chord = {key = nc.NCKEY_UP}, action = .InputUp},
	{chord = {key = 'k', mods = M_CTRL}, action = .InputUp},
	{chord = {key = nc.NCKEY_DOWN}, action = .InputDown},
	{chord = {key = 'j', mods = M_CTRL}, action = .InputDown},
	{chord = {key = nc.NCKEY_HOME}, action = .InputHome},
	{chord = {key = 'a', mods = M_CTRL}, action = .InputHome},
	{chord = {key = nc.NCKEY_END}, action = .InputEnd},
	{chord = {key = 'e', mods = M_CTRL}, action = .InputEnd},
	{chord = {key = 'u', mods = M_CTRL}, action = .InputDeleteToStart},
	{chord = {key = 'w', mods = M_CTRL}, action = .InputDeleteWord},
}

@(private)
search_bindings := []Binding{
	{chord = {key = nc.NCKEY_ESC}, action = .SearchCancel},
	{chord = {key = 10}, action = .SearchSubmit},
	{chord = {key = 13}, action = .SearchSubmit},
	{chord = {key = nc.NCKEY_ENTER}, action = .SearchSubmit},
	{chord = {key = 127}, action = .SearchBackspace},
	{chord = {key = 8}, action = .SearchBackspace},
	{chord = {key = nc.NCKEY_BACKSPACE}, action = .SearchBackspace},
}

@(private)
chat_search_bindings := []Binding{
	{chord = {key = nc.NCKEY_ESC}, action = .ChatSearchCancel},
	{chord = {key = 10}, action = .ChatSearchSubmit},
	{chord = {key = 13}, action = .ChatSearchSubmit},
	{chord = {key = nc.NCKEY_ENTER}, action = .ChatSearchSubmit},
	{chord = {key = 'j'}, action = .ChatSearchDown},
	{chord = {key = nc.NCKEY_DOWN}, action = .ChatSearchDown},
	{chord = {key = 'k'}, action = .ChatSearchUp},
	{chord = {key = nc.NCKEY_UP}, action = .ChatSearchUp},
	{chord = {key = 127}, action = .ChatSearchBackspace},
	{chord = {key = 8}, action = .ChatSearchBackspace},
	{chord = {key = nc.NCKEY_BACKSPACE}, action = .ChatSearchBackspace},
}

@(private)
modal_bindings := []Binding{
	{chord = {key = nc.NCKEY_ESC}, action = .ModalCancel},
	{chord = {key = 'n'}, action = .ModalCancel},
	{chord = {key = 't'}, action = .ModalToggleRevoke},
	{chord = {key = 'y'}, action = .ModalConfirm},
	{chord = {key = 10}, action = .ModalConfirm},
	{chord = {key = 13}, action = .ModalConfirm},
	{chord = {key = nc.NCKEY_ENTER}, action = .ModalConfirm},
}

@(private)
save_as_bindings := []Binding{
	{chord = {key = nc.NCKEY_ESC}, action = .SaveAsCancel},
	{chord = {key = 10}, action = .SaveAsConfirm},
	{chord = {key = 13}, action = .SaveAsConfirm},
	{chord = {key = nc.NCKEY_ENTER}, action = .SaveAsConfirm},
	{chord = {key = 127}, action = .SaveAsBackspace},
	{chord = {key = 8}, action = .SaveAsBackspace},
	{chord = {key = nc.NCKEY_BACKSPACE}, action = .SaveAsBackspace},
	{chord = {key = nc.NCKEY_DEL}, action = .SaveAsDelete},
	{chord = {key = 'd', mods = M_CTRL}, action = .SaveAsDelete},
	{chord = {key = nc.NCKEY_LEFT}, action = .SaveAsLeft},
	{chord = {key = 'b', mods = M_CTRL}, action = .SaveAsLeft},
	{chord = {key = nc.NCKEY_RIGHT}, action = .SaveAsRight},
	{chord = {key = 'f', mods = M_CTRL}, action = .SaveAsRight},
	{chord = {key = 'l', mods = M_CTRL}, action = .SaveAsRight},
	{chord = {key = nc.NCKEY_HOME}, action = .SaveAsHome},
	{chord = {key = 'a', mods = M_CTRL}, action = .SaveAsHome},
	{chord = {key = nc.NCKEY_END}, action = .SaveAsEnd},
	{chord = {key = 'e', mods = M_CTRL}, action = .SaveAsEnd},
}

@(private)
procs_bindings := []Binding{
	{chord = {key = nc.NCKEY_ESC}, action = .ProcsClose},
	{chord = {key = 'p', mods = M_SHIFT}, action = .ProcsClose},
	{chord = {key = 'j'}, action = .ProcsDown},
	{chord = {key = nc.NCKEY_DOWN}, action = .ProcsDown},
	{chord = {key = 'k'}, action = .ProcsUp},
	{chord = {key = nc.NCKEY_UP}, action = .ProcsUp},
	{chord = {key = 'x'}, action = .ProcsKill},
	{chord = {key = 'd'}, action = .ProcsKill},
}

@(private)
topics_bindings := []Binding{
	{chord = {key = nc.NCKEY_ESC}, action = .TopicsClose},
	{chord = {key = 't'}, action = .TopicsClose},
	{chord = {key = 'j'}, action = .TopicsDown},
	{chord = {key = nc.NCKEY_DOWN}, action = .TopicsDown},
	{chord = {key = 'k'}, action = .TopicsUp},
	{chord = {key = nc.NCKEY_UP}, action = .TopicsUp},
	{chord = {key = 10}, action = .TopicsSelect},
	{chord = {key = 13}, action = .TopicsSelect},
	{chord = {key = nc.NCKEY_ENTER}, action = .TopicsSelect},
}

@(private)
busy_bindings := []Binding{
	{chord = {key = nc.NCKEY_ESC}, action = .BusyClose},
	{chord = {key = 'b'}, action = .BusyClose},
	{chord = {key = 'q'}, action = .BusyClose},
	{chord = {key = 'j'}, action = .BusyDown},
	{chord = {key = nc.NCKEY_DOWN}, action = .BusyDown},
	{chord = {key = 'k'}, action = .BusyUp},
	{chord = {key = nc.NCKEY_UP}, action = .BusyUp},
	{chord = {key = nc.NCKEY_PGDOWN}, action = .BusyPageDown},
	{chord = {key = nc.NCKEY_PGUP}, action = .BusyPageUp},
	{chord = {key = 'f', mods = M_CTRL}, action = .BusyPageDown},
	{chord = {key = 'b', mods = M_CTRL}, action = .BusyPageUp},
	{chord = {key = 'g'}, action = .BusyTop},
	{chord = {key = nc.NCKEY_HOME}, action = .BusyTop},
	{chord = {key = 'g', mods = M_SHIFT}, action = .BusyBottom},
	{chord = {key = nc.NCKEY_END}, action = .BusyBottom},
	{chord = {key = ' '}, action = .BusyPause},
	{chord = {key = 'p'}, action = .BusyPause},
	{chord = {key = 'r'}, action = .BusyReset},
}

default_keybinds :: proc() -> Keybinds {
	return {
		normal = {
			.Auth     = {bindings = auth_normal_bindings,     fallback = .None},
			.Chats    = {bindings = chats_normal_bindings,    fallback = .None},
			.Messages = {bindings = msg_normal_bindings,      fallback = .None},
		},
		insert =      {bindings = insert_bindings,            fallback = .InsertChar},
		search =      {bindings = search_bindings,            fallback = .InsertChar},
		chat_search = {bindings = chat_search_bindings,       fallback = .InsertChar},
		modal =       {bindings = modal_bindings,             fallback = .Swallow},
		save_as =     {bindings = save_as_bindings,           fallback = .InsertChar},
		procs =       {bindings = procs_bindings,             fallback = .Swallow},
		topics =      {bindings = topics_bindings,            fallback = .Swallow},
		auth =        {bindings = auth_bindings,              fallback = .InsertChar},
		busy =        {bindings = busy_bindings,              fallback = .Swallow},
	}
}

// active_mode resolves which table should see a keypress this frame. Overlays
// (modal, search, procs) claim the input entirely; text entry only claims it
// while the message box is actually focused and typing.
active_mode :: proc(app: ^App) -> (mode: Mode, focus: FocusPane) {
	focus = app.focus
	if app.modal.active {
		if app.modal.type == .SaveAs {return .SaveAs, focus}
		return .Modal, focus
	}
	if app.busy.open {return .BusyPanel, focus}
	if app.search.active {return .Search, focus}
	if app.chat_search.active {return .ChatSearch, focus}
	if app.procs_panel.open {return .ProcsPanel, focus}
	if app.topics.open {return .TopicsPanel, focus}
	if app.focus == .Auth {
		#partial switch app.auth.step {
		case .EnterPhone, .EnterCode, .EnterPassword:
			return .AuthPrompt, .Auth
		case:
			return .Normal, .Auth
		}
	}
	if app.focus == .Messages && app.input_box.is_typing {
		return .Insert, .Messages
	}
	return .Normal, focus
}

keymap_for :: proc(kb: ^Keybinds, mode: Mode, focus: FocusPane) -> Keymap {
	switch mode {
	case .Normal:
		return kb.normal[focus]
	case .Insert:
		return kb.insert
	case .Search:
		return kb.search
	case .ChatSearch:
		return kb.chat_search
	case .Modal:
		return kb.modal
	case .SaveAs:
		return kb.save_as
	case .ProcsPanel:
		return kb.procs
	case .TopicsPanel:
		return kb.topics
	case .AuthPrompt:
		return kb.auth
	case .BusyPanel:
		return kb.busy
	}
	return kb.normal[focus]
}

// lookup finds the exact-match action for a canonical chord.
lookup :: proc(k: Keymap, chord: KeyChord) -> (Action, bool) {
	for b in k.bindings {
		if b.chord.key == chord.key && b.chord.mods == chord.mods {
			return b.action, true
		}
	}
	return .None, false
}

// handle_key is the single input entry point. Release events are ignored so
// releases never double-fire keys; everything else is normalized, resolved
// against the active mode's table and dispatched.
handle_key :: proc(app: ^App, ni: nc.NcInput) {
	if ni.evtype == .Release do return

	start := time.tick_now()
	chord := canonicalize_key(ni)

	mode, focus := active_mode(app)
	kb := keymap_for(&app.keybinds, mode, focus)

	if action, ok := lookup(kb, chord); ok {
		dispatch_action(app, action, mode, focus, chord, ni)
		#partial switch action {
		case .OpenBusyPanel,
		     .BusyClose,
		     .BusyDown,
		     .BusyUp,
		     .BusyPageDown,
		     .BusyPageUp,
		     .BusyTop,
		     .BusyBottom,
		     .BusyPause,
		     .BusyReset:
			// The diagnostics panel's own controls should not pollute its
			// operation tables (and reset would immediately record itself).
		case:
			diag_record_op(app, fmt.tprintf("act %v", action), diag_ms_since(start))
		}
		return
	}
	handle_unbound(app, mode, focus, kb.fallback, chord, ni)
	if kb.fallback == .InsertChar && insertable(chord) {
		ch := effect_rune(ni)
		if ch != 0 && unicode.is_graphic(ch) {
			diag_record_op(app, "input char", diag_ms_since(start))
		}
	}
}

// handle_unbound covers keys with no explicit binding in the active table:
// printable characters go into the focused text field, overlay modes swallow
// the rest, and Normal mode simply ignores unknown keys.
handle_unbound :: proc(
	app: ^App,
	mode: Mode,
	focus: FocusPane,
	prec: Precedence,
	chord: KeyChord,
	ni: nc.NcInput,
) {
	if prec == .Swallow {return}
	if prec != .InsertChar {return}
	if !insertable(chord) {return}

	typed: [4]rune
	n_typed := effect_runes(ni, &typed)
	if n_typed == 0 {return}

	switch mode {
	case .Insert, .AuthPrompt:
		for i in 0 ..< n_typed {
			ch := typed[i]
			if ch != 0 && unicode.is_graphic(ch) {
				input_box_add_rune(&app.input_box, ch)
			}
		}
		input_box_ensure_cursor_visible(&app.input_box, input_text_w(app, mode))
	case .SaveAs:
		for i in 0 ..< n_typed {
			ch := typed[i]
			if ch != 0 && unicode.is_graphic(ch) {
				inject_at(&app.modal.name_buffer, app.modal.name_cursor, ch)
				app.modal.name_cursor += 1
			}
		}
	case .Search:
		for i in 0 ..< n_typed {
			ch := typed[i]
			if ch != 0 && unicode.is_graphic(ch) {
				append(&app.search.query, ch)
			}
		}
	case .ChatSearch:
		for i in 0 ..< n_typed {
			ch := typed[i]
			if ch != 0 && unicode.is_graphic(ch) {
				append(&app.chat_search.query, ch)
			}
		}
		chat_search_recompute(app)
	case .Normal, .Modal, .ProcsPanel, .TopicsPanel, .BusyPanel:
		// no text field targeted
	}
}