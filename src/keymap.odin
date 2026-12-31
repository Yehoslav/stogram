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
	DeleteModal,
	SaveAs,
	ProcsPanel,
	TopicsPanel,
	MarksPanel,
	AuthPrompt,
	BusyPanel,
	HelpPanel,
	QuitWait,
}

// ── Binding tables ──
//
// Bindings are exact-match key chords (one or more canonical KeyStrokes) →
// actions. There is deliberately no modifier wildcarding: "i" only fires for
// Shift-neutral, Ctrl-neutral "i". Each Keymap may also carry a shared table
// (e.g. generic scroll-view navigation) checked alongside its own bindings;
// view-specific bindings win when both define the same chord.
Binding :: struct {
	chord:  KeyChord,
	action: Action_Ref,
}

Precedence :: enum {
	None       = 0, // unhandled — the app ignores the key
	InsertChar = 1, // printable text lands in the focused text field
	Swallow    = 2, // consumed but meaningless in this mode (overlays)
}

Keymap :: struct {
	bindings:        []Binding, // effective bindings (defaults + user layer)
	shared:          []Binding, // generic bindings shared across multiple views
	fallback:        Precedence,
	bindings_owned:  bool,
	shared_owned:    bool,
	base_bindings:   []Binding, // immutable default layer
	base_shared:     []Binding,
	user_bindings:   [dynamic]Binding, // owned user overrides/additions
	user_removed:    [dynamic]KeyChord, // owned tombstones for default chords
}

// KeyState tracks an in-progress multi-stroke chord (prefix of a longer chord).
KeyState :: struct {
	strokes: [MAX_CHORD_STROKES]KeyStroke,
	len:     int,
	mode:    Mode,
	focus:   FocusPane,
}

Mark_Prefix :: enum {
	None,
	Set,
	Jump,
}

Keybinds :: struct {
	normal:      [FocusPane]Keymap, // per-pane Normal-mode tables
	insert:      Keymap,
	search:      Keymap,
	chat_search: Keymap,
	modal:       Keymap,
	delete_modal: Keymap,
	save_as:     Keymap,
	procs:       Keymap,
	topics:      Keymap,
	marks:       Keymap,
	auth:        Keymap,
	busy:        Keymap,
	help:        Keymap,
	quit_wait:   Keymap,
	owned_chords: [dynamic]KeyChord, // user chords owned until keybinds_destroy
}

// ── Default tables ──
// All chords are written in canonical form (lowercase letters + explicit
// modifier sets), mirroring what canonicalize_key produces at runtime.
@(private)
auth_normal_bindings := []Binding{
	{chord = {{key = 'q'}}, action = .Quit},
	{chord = {{key = 'b'}}, action = .OpenBusyPanel},
	{chord = {{key = '?'}}, action = .OpenHelpPanel},
}

// Generic scroll-view navigation. Shared by every scrollable non-text view
// (chat list, messages, procs/topics/busy panels) so adding a new view only
// needs its own scroll target/uplink, not a fresh copy of these bindings.
@(private)
scroll_bindings := []Binding{
	{chord = {{key = 'j'}}, action = .ScrollDown},
	{chord = {{key = nc.NCKEY_DOWN}}, action = .ScrollDown},
	{chord = {{key = 'k'}}, action = .ScrollUp},
	{chord = {{key = nc.NCKEY_UP}}, action = .ScrollUp},
	{chord = {{key = nc.NCKEY_PGDOWN}}, action = .ScrollPageDown},
	{chord = {{key = nc.NCKEY_PGUP}}, action = .ScrollPageUp},
	{chord = {{key = 'f', mods = M_CTRL}}, action = .ScrollPageDown},
	{chord = {{key = 'b', mods = M_CTRL}}, action = .ScrollPageUp},
	{chord = {{key = 'd', mods = M_CTRL}}, action = .ScrollPageDown},
	{chord = {{key = 'u', mods = M_CTRL}}, action = .ScrollPageUp},
	{chord = {{key = 'g'}, {key = 'g'}}, action = .ScrollFirst},
	{chord = {{key = nc.NCKEY_HOME}}, action = .ScrollFirst},
	{chord = {{key = 'g', mods = M_SHIFT}}, action = .ScrollLast},
	{chord = {{key = nc.NCKEY_END}}, action = .ScrollLast},
}

@(private)
chats_normal_bindings := []Binding{
	{chord = {{key = 'l'}}, action = .OpenChat},
	{chord = {{key = nc.NCKEY_RIGHT}}, action = .OpenChat},
	{chord = {{key = 10}}, action = .OpenChat},
	{chord = {{key = 13}}, action = .OpenChat},
	{chord = {{key = nc.NCKEY_ENTER}}, action = .OpenChat},
	{chord = {{key = nc.NCKEY_TAB}}, action = .SwitchFocus},
	{chord = {{key = '^', mods = M_CTRL}}, action = .PreviousChat},
	{chord = {{key = '6', mods = M_CTRL}}, action = .PreviousChat},
	{chord = {{key = '6', mods = {.CTRL, .SHIFT}}}, action = .PreviousChat},
	{chord = {{key = '/'}}, action = .StartChatSearch},
	{chord = {{key = 'n'}}, action = .ChatNavNext},
	{chord = {{key = 'n', mods = M_SHIFT}}, action = .ChatNavPrev},
	{chord = {{key = '['}}, action = .FolderPrev},
	{chord = {{key = ']'}}, action = .FolderNext},
	{chord = {{key = 't'}}, action = .ToggleTopics},
	{chord = {{key = 'm', mods = M_SHIFT}}, action = .OpenMarksPanel},
	{chord = {{key = 'p', mods = M_SHIFT}}, action = .OpenProcsPanel},
	{chord = {{key = 'b'}}, action = .OpenBusyPanel},
	{chord = {{key = '?'}}, action = .OpenHelpPanel},
	{chord = {{key = 'q'}}, action = .Quit},
}

@(private)
msg_normal_bindings := []Binding{
	{chord = {{key = nc.NCKEY_TAB}}, action = .SwitchFocus},
	{chord = {{key = '^', mods = M_CTRL}}, action = .PreviousChat},
	{chord = {{key = '6', mods = M_CTRL}}, action = .PreviousChat},
	{chord = {{key = '6', mods = {.CTRL, .SHIFT}}}, action = .PreviousChat},
	{chord = {{key = 'h'}}, action = .FocusChats},
	{chord = {{key = nc.NCKEY_LEFT}}, action = .FocusChats},
	{chord = {{key = 'r'}}, action = .Reply},
	{chord = {{key = 'r', mods = M_SHIFT}}, action = .ReplyEditor},
	{chord = {{key = 'i'}}, action = .StartInsert},
	{chord = {{key = 'i', mods = M_SHIFT}}, action = .StartInsertEditor},
	{chord = {{key = 'c'}}, action = .EditMessage},
	{chord = {{key = 'c', mods = M_SHIFT}}, action = .EditMessageEditor},
	{chord = {{key = 's'}}, action = .SaveMedia},
	{chord = {{key = 'g'}, {key = 'i'}}, action = .ToggleChatInfo},
	{chord = {{key = 'f', mods = M_SHIFT}}, action = .ToggleAutoscroll},
	{chord = {{key = 'v'}}, action = .ToggleSelection},
	{chord = {{key = 'v', mods = M_SHIFT}}, action = .ClearSelection},
	{chord = {{key = 'y'}}, action = .Yank},
	{chord = {{key = 'p'}, {key = 'y'}}, action = .ForwardYank},
	{chord = {{key = 'o'}}, action = .ExpandMessage},
	{chord = {{key = 'g'}, {key = 'r'}}, action = .JumpToReply},
	{chord = {{key = 'g'}, {key = 'f'}}, action = .JumpToForwardSource},
	{chord = {{key = KEY_JUMP_FIRST_NEW}}, action = .JumpToFirstNew},
	{chord = {{key = 10}}, action = .OpenMedia},
	{chord = {{key = 13}}, action = .OpenMedia},
	{chord = {{key = nc.NCKEY_ENTER}}, action = .OpenMedia},
	{chord = {{key = 'd'}, {key = 'm'}}, action = .DeleteMessage},
	{chord = {{key = 'r', mods = M_CTRL}}, action = .RefreshChatInfo},
	{chord = {{key = 'a', mods = M_ALT}}, action = .AttachFiles},
	{chord = {{key = 'v', mods = M_CTRL}}, action = .PasteImage},
	{chord = {{key = '/'}}, action = .StartSearch},
	{chord = {{key = 'n'}}, action = .SearchNext},
	{chord = {{key = 'n', mods = M_SHIFT}}, action = .SearchPrev},
	{chord = {{key = 's', mods = M_CTRL}}, action = .SaveSearchResults},
	{chord = {{key = 'p', mods = M_SHIFT}}, action = .OpenProcsPanel},
	{chord = {{key = 's', mods = M_SHIFT}}, action = .Snapshot},
	{chord = {{key = '['}}, action = .FolderPrev},
	{chord = {{key = ']'}}, action = .FolderNext},
	{chord = {{key = 't'}}, action = .ToggleTopics},
	{chord = {{key = 't', mods = M_SHIFT}}, action = .JumpToMessageTopic},
	{chord = {{key = 'm', mods = M_SHIFT}}, action = .OpenMarksPanel},
	{chord = {{key = 'b'}}, action = .OpenBusyPanel},
	{chord = {{key = '?'}}, action = .OpenHelpPanel},
	{chord = {{key = 'q'}}, action = .Quit},
}

@(private)
insert_bindings := []Binding{
	{chord = {{key = 10}}, action = .InputSubmit},
	{chord = {{key = 13}}, action = .InputSubmit},
	{chord = {{key = nc.NCKEY_ENTER}}, action = .InputSubmit},
	{chord = {{key = 10, mods = M_SHIFT}}, action = .InputNewline},
	{chord = {{key = 13, mods = M_SHIFT}}, action = .InputNewline},
	{chord = {{key = nc.NCKEY_ENTER, mods = M_SHIFT}}, action = .InputNewline},
	{chord = {{key = nc.NCKEY_ESC}}, action = .InputCancel},
	{chord = {{key = 'e', mods = M_ALT}}, action = .InputEditExternal},
	{chord = {{key = 127}}, action = .InputBackspace},
	{chord = {{key = 8}}, action = .InputBackspace},
	{chord = {{key = nc.NCKEY_BACKSPACE}}, action = .InputBackspace},
	{chord = {{key = 127, mods = M_CTRL}}, action = .InputDeleteWord},
	{chord = {{key = 8, mods = M_CTRL}}, action = .InputDeleteWord},
	{chord = {{key = nc.NCKEY_BACKSPACE, mods = M_CTRL}}, action = .InputDeleteWord},
	{chord = {{key = nc.NCKEY_DEL}}, action = .InputDelete},
	{chord = {{key = 'd', mods = M_CTRL}}, action = .InputDelete},
	{chord = {{key = nc.NCKEY_LEFT}}, action = .InputLeft},
	{chord = {{key = 'h', mods = M_CTRL}}, action = .InputLeft},
	{chord = {{key = 'b', mods = M_CTRL}}, action = .InputLeft},
	{chord = {{key = nc.NCKEY_RIGHT}}, action = .InputRight},
	{chord = {{key = 'l', mods = M_CTRL}}, action = .InputRight},
	{chord = {{key = 'f', mods = M_CTRL}}, action = .InputRight},
	{chord = {{key = nc.NCKEY_UP}}, action = .InputUp},
	{chord = {{key = 'k', mods = M_CTRL}}, action = .InputUp},
	{chord = {{key = nc.NCKEY_DOWN}}, action = .InputDown},
	{chord = {{key = 'j', mods = M_CTRL}}, action = .InputDown},
	{chord = {{key = nc.NCKEY_HOME}}, action = .InputHome},
	{chord = {{key = 'a', mods = M_CTRL}}, action = .InputHome},
	{chord = {{key = nc.NCKEY_END}}, action = .InputEnd},
	{chord = {{key = 'e', mods = M_CTRL}}, action = .InputEnd},
	{chord = {{key = 'u', mods = M_CTRL}}, action = .InputDeleteToStart},
	{chord = {{key = 'w', mods = M_CTRL}}, action = .InputDeleteWord},
	{chord = {{key = 'a', mods = M_ALT}}, action = .AttachFiles},
	{chord = {{key = 'h', mods = M_ALT}}, action = .OpenHelpPanel},
	{chord = {{key = 'v', mods = M_CTRL}}, action = .PasteImage},
	{chord = {{key = nc.NCKEY_TAB}}, action = .SwitchFocus},
}

// Auth text prompts use the same editing table as Insert (without the
// focus-switching Tab), but InputSubmit means submit_input.
@(private)
auth_bindings := []Binding{
	{chord = {{key = 10}}, action = .InputSubmit},
	{chord = {{key = 13}}, action = .InputSubmit},
	{chord = {{key = nc.NCKEY_ENTER}}, action = .InputSubmit},
	{chord = {{key = nc.NCKEY_ESC}}, action = .InputCancel},
	{chord = {{key = 127}}, action = .InputBackspace},
	{chord = {{key = 8}}, action = .InputBackspace},
	{chord = {{key = nc.NCKEY_BACKSPACE}}, action = .InputBackspace},
	{chord = {{key = 127, mods = M_CTRL}}, action = .InputDeleteWord},
	{chord = {{key = 8, mods = M_CTRL}}, action = .InputDeleteWord},
	{chord = {{key = nc.NCKEY_BACKSPACE, mods = M_CTRL}}, action = .InputDeleteWord},
	{chord = {{key = nc.NCKEY_DEL}}, action = .InputDelete},
	{chord = {{key = 'd', mods = M_CTRL}}, action = .InputDelete},
	{chord = {{key = nc.NCKEY_LEFT}}, action = .InputLeft},
	{chord = {{key = 'h', mods = M_CTRL}}, action = .InputLeft},
	{chord = {{key = 'b', mods = M_CTRL}}, action = .InputLeft},
	{chord = {{key = nc.NCKEY_RIGHT}}, action = .InputRight},
	{chord = {{key = 'l', mods = M_CTRL}}, action = .InputRight},
	{chord = {{key = 'f', mods = M_CTRL}}, action = .InputRight},
	{chord = {{key = nc.NCKEY_UP}}, action = .InputUp},
	{chord = {{key = 'k', mods = M_CTRL}}, action = .InputUp},
	{chord = {{key = nc.NCKEY_DOWN}}, action = .InputDown},
	{chord = {{key = 'j', mods = M_CTRL}}, action = .InputDown},
	{chord = {{key = nc.NCKEY_HOME}}, action = .InputHome},
	{chord = {{key = 'a', mods = M_CTRL}}, action = .InputHome},
	{chord = {{key = nc.NCKEY_END}}, action = .InputEnd},
	{chord = {{key = 'e', mods = M_CTRL}}, action = .InputEnd},
	{chord = {{key = 'u', mods = M_CTRL}}, action = .InputDeleteToStart},
	{chord = {{key = 'w', mods = M_CTRL}}, action = .InputDeleteWord},
}

@(private)
search_bindings := []Binding{
	{chord = {{key = nc.NCKEY_ESC}}, action = .SearchCancel},
	{chord = {{key = 10}}, action = .SearchSubmit},
	{chord = {{key = 13}}, action = .SearchSubmit},
	{chord = {{key = nc.NCKEY_ENTER}}, action = .SearchSubmit},
	{chord = {{key = 127}}, action = .SearchBackspace},
	{chord = {{key = 8}}, action = .SearchBackspace},
	{chord = {{key = nc.NCKEY_BACKSPACE}}, action = .SearchBackspace},
}

@(private)
chat_search_bindings := []Binding{
	{chord = {{key = nc.NCKEY_ESC}}, action = .ChatSearchCancel},
	{chord = {{key = 10}}, action = .ChatSearchSubmit},
	{chord = {{key = 13}}, action = .ChatSearchSubmit},
	{chord = {{key = nc.NCKEY_ENTER}}, action = .ChatSearchSubmit},
	{chord = {{key = 'j'}}, action = .ScrollDown},
	{chord = {{key = nc.NCKEY_DOWN}}, action = .ScrollDown},
	{chord = {{key = 'k'}}, action = .ScrollUp},
	{chord = {{key = nc.NCKEY_UP}}, action = .ScrollUp},
	{chord = {{key = 127}}, action = .ChatSearchBackspace},
	{chord = {{key = 8}}, action = .ChatSearchBackspace},
	{chord = {{key = nc.NCKEY_BACKSPACE}}, action = .ChatSearchBackspace},
}

@(private)
modal_bindings := []Binding{
	{chord = {{key = nc.NCKEY_ESC}}, action = .ModalCancel},
	{chord = {{key = 'n'}}, action = .ModalCancel},
	{chord = {{key = 'q'}}, action = .ModalCancel},
	{chord = {{key = 't'}}, action = .ModalToggleRevoke},
	{chord = {{key = 'y'}}, action = .ModalConfirm},
	{chord = {{key = 10}}, action = .ModalConfirm},
	{chord = {{key = 13}}, action = .ModalConfirm},
	{chord = {{key = nc.NCKEY_ENTER}}, action = .ModalConfirm},
}

// Destructive confirmations need an explicit two-stroke chord: bare Enter
// (habitually pressed after sending/opening) does nothing; the user must
// deliberately type y then Enter.
@(private)
delete_modal_bindings := []Binding{
	{chord = {{key = nc.NCKEY_ESC}}, action = .ModalCancel},
	{chord = {{key = 'n'}}, action = .ModalCancel},
	{chord = {{key = 'q'}}, action = .ModalCancel},
	{chord = {{key = 't'}}, action = .ModalToggleRevoke},
	{chord = {{key = 'y'}, {key = 10}}, action = .ModalConfirm},
	{chord = {{key = 'y'}, {key = 13}}, action = .ModalConfirm},
	{chord = {{key = 'y'}, {key = nc.NCKEY_ENTER}}, action = .ModalConfirm},
}

@(private)
save_as_bindings := []Binding{
	{chord = {{key = nc.NCKEY_ESC}}, action = .SaveAsCancel},
	{chord = {{key = 10}}, action = .SaveAsConfirm},
	{chord = {{key = 13}}, action = .SaveAsConfirm},
	{chord = {{key = nc.NCKEY_ENTER}}, action = .SaveAsConfirm},
	{chord = {{key = 127}}, action = .SaveAsBackspace},
	{chord = {{key = 8}}, action = .SaveAsBackspace},
	{chord = {{key = nc.NCKEY_BACKSPACE}}, action = .SaveAsBackspace},
	{chord = {{key = nc.NCKEY_DEL}}, action = .SaveAsDelete},
	{chord = {{key = 'd', mods = M_CTRL}}, action = .SaveAsDelete},
	{chord = {{key = nc.NCKEY_LEFT}}, action = .SaveAsLeft},
	{chord = {{key = 'b', mods = M_CTRL}}, action = .SaveAsLeft},
	{chord = {{key = nc.NCKEY_RIGHT}}, action = .SaveAsRight},
	{chord = {{key = 'f', mods = M_CTRL}}, action = .SaveAsRight},
	{chord = {{key = 'l', mods = M_CTRL}}, action = .SaveAsRight},
	{chord = {{key = nc.NCKEY_HOME}}, action = .SaveAsHome},
	{chord = {{key = 'a', mods = M_CTRL}}, action = .SaveAsHome},
	{chord = {{key = nc.NCKEY_END}}, action = .SaveAsEnd},
	{chord = {{key = 'e', mods = M_CTRL}}, action = .SaveAsEnd},
}

@(private)
procs_bindings := []Binding{
	{chord = {{key = nc.NCKEY_ESC}}, action = .ProcsClose},
	{chord = {{key = 'p', mods = M_SHIFT}}, action = .ProcsClose},
	{chord = {{key = 'd'}, {key = 'p'}}, action = .ProcsKill},
	{chord = {{key = '?'}}, action = .OpenHelpPanel},
}

@(private)
topics_bindings := []Binding{
	{chord = {{key = nc.NCKEY_ESC}}, action = .TopicsClose},
	{chord = {{key = 't'}}, action = .TopicsClose},
	{chord = {{key = 10}}, action = .TopicsSelect},
	{chord = {{key = 13}}, action = .TopicsSelect},
	{chord = {{key = nc.NCKEY_ENTER}}, action = .TopicsSelect},
	{chord = {{key = '?'}}, action = .OpenHelpPanel},
}

@(private)
marks_bindings := []Binding{
	{chord = {{key = nc.NCKEY_ESC}}, action = .MarksClose},
	{chord = {{key = 'q'}}, action = .MarksClose},
	{chord = {{key = 'm', mods = M_SHIFT}}, action = .MarksClose},
	{chord = {{key = 10}}, action = .MarksSelect},
	{chord = {{key = 13}}, action = .MarksSelect},
	{chord = {{key = nc.NCKEY_ENTER}}, action = .MarksSelect},
}

@(private)
busy_bindings := []Binding{
	{chord = {{key = nc.NCKEY_ESC}}, action = .BusyClose},
	{chord = {{key = 'b'}}, action = .BusyClose},
	{chord = {{key = 'q'}}, action = .BusyClose},
	{chord = {{key = ' '}}, action = .BusyPause},
	{chord = {{key = 'p'}}, action = .BusyPause},
	{chord = {{key = 'r'}}, action = .BusyReset},
	{chord = {{key = '?'}}, action = .OpenHelpPanel},
}

@(private)
help_bindings := []Binding{
	{chord = {{key = nc.NCKEY_ESC}}, action = .HelpClose},
	{chord = {{key = '?'}}, action = .HelpClose},
	{chord = {{key = 'q'}}, action = .HelpClose},
}

@(private)
quit_wait_bindings := []Binding{
	{chord = {{key = 'q'}}, action = .ForceQuit},
	{chord = {{key = 'q', mods = M_SHIFT}}, action = .ForceQuit},
	{chord = {{key = 10}}, action = .ForceQuit},
	{chord = {{key = 13}}, action = .ForceQuit},
	{chord = {{key = nc.NCKEY_ENTER}}, action = .ForceQuit},
	{chord = {{key = nc.NCKEY_ESC}}, action = .QuitCancel},
}

default_keybinds :: proc() -> Keybinds {
	return {
		normal = {
			.Auth     = {bindings = auth_normal_bindings, base_bindings = auth_normal_bindings,     fallback = .None},
			.Chats    = {bindings = chats_normal_bindings, base_bindings = chats_normal_bindings,    shared = scroll_bindings, base_shared = scroll_bindings, fallback = .None},
			.Messages = {bindings = msg_normal_bindings, base_bindings = msg_normal_bindings,      shared = scroll_bindings, base_shared = scroll_bindings, fallback = .None},
		},
		insert =      {bindings = insert_bindings, base_bindings = insert_bindings,            fallback = .InsertChar},
		search =      {bindings = search_bindings, base_bindings = search_bindings,            fallback = .InsertChar},
		chat_search = {bindings = chat_search_bindings, base_bindings = chat_search_bindings,       fallback = .InsertChar},
		modal =       {bindings = modal_bindings, base_bindings = modal_bindings,             fallback = .Swallow},
		delete_modal = {bindings = delete_modal_bindings, base_bindings = delete_modal_bindings,    fallback = .Swallow},
		save_as =     {bindings = save_as_bindings, base_bindings = save_as_bindings,           fallback = .InsertChar},
		procs =       {bindings = procs_bindings, base_bindings = procs_bindings,             shared = scroll_bindings, base_shared = scroll_bindings, fallback = .Swallow},
		topics =      {bindings = topics_bindings, base_bindings = topics_bindings,            shared = scroll_bindings, base_shared = scroll_bindings, fallback = .Swallow},
		marks =       {bindings = marks_bindings, base_bindings = marks_bindings,             shared = scroll_bindings, base_shared = scroll_bindings, fallback = .Swallow},
		auth =        {bindings = auth_bindings, base_bindings = auth_bindings,              fallback = .InsertChar},
		busy =        {bindings = busy_bindings, base_bindings = busy_bindings,              shared = scroll_bindings, base_shared = scroll_bindings, fallback = .Swallow},
		help =        {bindings = help_bindings, base_bindings = help_bindings,              shared = scroll_bindings, base_shared = scroll_bindings, fallback = .Swallow},
		quit_wait =   {bindings = quit_wait_bindings, base_bindings = quit_wait_bindings,         fallback = .Swallow},
	}
}

// keymap_for_ptr returns a pointer to the live keymap table for a mode/focus
// pair, for runtime keymap editing.
keymap_for_ptr :: proc(kb: ^Keybinds, mode: Mode, focus: FocusPane) -> ^Keymap {
	switch mode {
	case .Normal:
		return &kb.normal[focus]
	case .Insert:
		return &kb.insert
	case .Search:
		return &kb.search
	case .ChatSearch:
		return &kb.chat_search
	case .Modal:
		return &kb.modal
	case .DeleteModal:
		return &kb.delete_modal
	case .SaveAs:
		return &kb.save_as
	case .ProcsPanel:
		return &kb.procs
	case .TopicsPanel:
		return &kb.topics
	case .MarksPanel:
		return &kb.marks
	case .AuthPrompt:
		return &kb.auth
	case .BusyPanel:
		return &kb.busy
	case .HelpPanel:
		return &kb.help
	case .QuitWait:
		return &kb.quit_wait
	}
	return &kb.normal[focus]
}

chord_equal :: proc(a, b: KeyChord) -> bool {
	if len(a) != len(b) do return false
	for i in 0 ..< len(a) {
		if a[i] != b[i] do return false
	}
	return true
}

@(private)
keymap_has_chord_in :: proc(bindings: []Binding, chord: KeyChord) -> bool {
	for b in bindings {
		if chord_equal(b.chord, chord) do return true
	}
	return false
}

@(private)
keymap_has_chord_list :: proc(chords: []KeyChord, chord: KeyChord) -> bool {
	for c in chords {
		if chord_equal(c, chord) do return true
	}
	return false
}

@(private)
keymap_rebuild_effective :: proc(kb: ^Keybinds, km: ^Keymap) {
	if km.base_bindings == nil && len(km.bindings) > 0 {
		km.base_bindings = km.bindings
	}
	// Base defaults minus user overrides/tombstones, then user bindings.
	effective_count := 0
	for b in km.base_bindings {
		if keymap_has_chord_in(km.user_bindings[:], b.chord) ||
		   keymap_has_chord_list(km.user_removed[:], b.chord) {
			continue
		}
		effective_count += 1
	}
	new_bindings := make([]Binding, effective_count + len(km.user_bindings))
	out_idx := 0
	for b in km.base_bindings {
		if keymap_has_chord_in(km.user_bindings[:], b.chord) ||
		   keymap_has_chord_list(km.user_removed[:], b.chord) {
			continue
		}
		new_bindings[out_idx] = b
		out_idx += 1
	}
	for b in km.user_bindings {
		new_bindings[out_idx] = b
		out_idx += 1
	}
	if km.bindings_owned do delete(km.bindings)
	km.bindings = new_bindings
	km.bindings_owned = len(new_bindings) > 0
	_ = kb
}

// keymap_set installs or replaces a user binding in the selected table.
// Defaults stay immutable: changes live in the user layer and are compiled
// into the effective bindings slice, so deleting an override restores the
// default automatically.
keymap_set :: proc(
	kb: ^Keybinds,
	mode: Mode,
	focus: FocusPane,
	chord: KeyChord,
	action: Action_Ref,
) -> bool {
	if len(chord) == 0 || len(chord) > MAX_CHORD_STROKES || action == nil do return false
	km := keymap_for_ptr(kb, mode, focus)
	for &b in km.user_bindings {
		if chord_equal(b.chord, chord) {
			b.action = action
			keymap_rebuild_effective(kb, km)
			return true
		}
	}
	owned := make([]KeyStroke, len(chord))
	copy(owned, chord)
	append(&kb.owned_chords, owned)
	append(&km.user_bindings, Binding{chord = owned, action = action})
	// Setting a chord explicitly clears any tombstone for it.
	for i := len(km.user_removed) - 1; i >= 0; i -= 1 {
		if chord_equal(km.user_removed[i], chord) {
			ordered_remove(&km.user_removed, i)
		}
	}
	keymap_rebuild_effective(kb, km)
	return true
}

// keymap_del removes a user override first (falling back to the default), or
// tombstones a default chord if no user override exists. Returns true when
// something changed.
keymap_del :: proc(kb: ^Keybinds, mode: Mode, focus: FocusPane, chord: KeyChord) -> bool {
	km := keymap_for_ptr(kb, mode, focus)
	for i in 0 ..< len(km.user_bindings) {
		if chord_equal(km.user_bindings[i].chord, chord) {
			ordered_remove(&km.user_bindings, i)
			keymap_rebuild_effective(kb, km)
			return true
		}
	}
	if keymap_has_chord_in(km.base_bindings, chord) && !keymap_has_chord_list(km.user_removed[:], chord) {
		owned := make([]KeyStroke, len(chord))
		copy(owned, chord)
		append(&kb.owned_chords, owned)
		append(&km.user_removed, owned)
		keymap_rebuild_effective(kb, km)
		return true
	}
	return false
}

// keymap_set_string parses a chord notation string ("<C-r>", "g r", "G") and
// resolves an action name, then installs the binding. This is the entry point
// shared by config loading and future Lua st.keymap.set.
keymap_set_string :: proc(
	app: ^App,
	mode: Mode,
	focus: FocusPane,
	chord_str: string,
	action_name_str: string,
) -> bool {
	chord, ok := parse_chord_string(chord_str, context.temp_allocator)
	if !ok do return false
	ref, ref_ok := action_ref_from_name(app, action_name_str)
	if !ref_ok do return false
	ok = keymap_set(&app.keybinds, mode, focus, chord, ref)
	if ok do app.key_state.len = 0
	return ok
}

keymap_del_string :: proc(
	app: ^App,
	mode: Mode,
	focus: FocusPane,
	chord_str: string,
) -> bool {
	chord, ok := parse_chord_string(chord_str, context.temp_allocator)
	if !ok do return false
	ok = keymap_del(&app.keybinds, mode, focus, chord)
	if ok do app.key_state.len = 0
	return ok
}

keybinds_reset :: proc(kb: ^Keybinds) {
	reset_map :: proc(km: ^Keymap) {
		if km.bindings_owned do delete(km.bindings)
		if km.shared_owned do delete(km.shared)
		delete(km.user_bindings)
		delete(km.user_removed)
		km.user_bindings = nil
		km.user_removed = nil
		km.bindings = km.base_bindings
		km.shared = km.base_shared
		km.bindings_owned = false
		km.shared_owned = false
	}
	for i in 0 ..< len(kb.normal) do reset_map(&kb.normal[FocusPane(i)])
	reset_map(&kb.insert)
	reset_map(&kb.search)
	reset_map(&kb.chat_search)
	reset_map(&kb.modal)
	reset_map(&kb.delete_modal)
	reset_map(&kb.save_as)
	reset_map(&kb.procs)
	reset_map(&kb.topics)
	reset_map(&kb.marks)
	reset_map(&kb.auth)
	reset_map(&kb.busy)
	reset_map(&kb.help)
	reset_map(&kb.quit_wait)
	for chord in kb.owned_chords do delete(chord)
	clear(&kb.owned_chords)
}

keybinds_destroy :: proc(kb: ^Keybinds) {
	destroy_map :: proc(km: ^Keymap) {
		if km.bindings_owned do delete(km.bindings)
		if km.shared_owned do delete(km.shared)
		delete(km.user_bindings)
		delete(km.user_removed)
		km^ = {}
	}
	for i in 0 ..< len(kb.normal) do destroy_map(&kb.normal[FocusPane(i)])
	destroy_map(&kb.insert)
	destroy_map(&kb.search)
	destroy_map(&kb.chat_search)
	destroy_map(&kb.modal)
	destroy_map(&kb.delete_modal)
	destroy_map(&kb.save_as)
	destroy_map(&kb.procs)
	destroy_map(&kb.topics)
	destroy_map(&kb.marks)
	destroy_map(&kb.auth)
	destroy_map(&kb.busy)
	destroy_map(&kb.help)
	destroy_map(&kb.quit_wait)
	for chord in kb.owned_chords do delete(chord)
	delete(kb.owned_chords)
	kb.owned_chords = nil
}

// active_mode resolves which table should see a keypress this frame. Overlays
// (modal, search, procs) claim the input entirely; text entry only claims it
// while the message box is actually focused and typing.
active_mode :: proc(app: ^App) -> (mode: Mode, focus: FocusPane) {
	focus = app.focus
	if app.quitting {return .QuitWait, focus}
	if app.modal.active {
		if app.modal.type == .SaveAs {return .SaveAs, focus}
		if app.modal.type == .Delete {return .DeleteModal, focus}
		return .Modal, focus
	}
	if app.help_open {return .HelpPanel, focus}
	when DIAGNOSTICS {
		if app.busy.open {return .BusyPanel, focus}
	}
	if app.search.active {return .Search, focus}
	if app.chat_search.active {return .ChatSearch, focus}
	if app.procs_panel.open {return .ProcsPanel, focus}
	if app.topics.open {return .TopicsPanel, focus}
	if app.marks_panel.open {return .MarksPanel, focus}
	if app.focus == .Auth {
		#partial switch app.auth.step {
		case .EnterPhone, .EnterCode, .EnterPassword:
			return .AuthPrompt, .Auth
		case:
			return .Normal, .Auth
		}
	}
	if app.focus == .Messages && input_box_active(app) {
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
	case .DeleteModal:
		return kb.delete_modal
	case .SaveAs:
		return kb.save_as
	case .ProcsPanel:
		return kb.procs
	case .TopicsPanel:
		return kb.topics
	case .MarksPanel:
		return kb.marks
	case .AuthPrompt:
		return kb.auth
	case .BusyPanel:
		return kb.busy
	case .HelpPanel:
		return kb.help
	case .QuitWait:
		return kb.quit_wait
	}
	return kb.normal[focus]
}

Match_Kind :: enum {
	None,
	Prefix,
	Exact,
}

@(private)
match_bindings :: proc(bindings: []Binding, seq: []KeyStroke) -> (action: Action_Ref, kind: Match_Kind) {
	has_prefix := false
	for b in bindings {
		if len(b.chord) < len(seq) {continue}
		matches := true
		for i in 0 ..< len(seq) {
			if b.chord[i] != seq[i] {
				matches = false
				break
			}
		}
		if !matches {continue}
		if len(b.chord) == len(seq) {
			return b.action, .Exact
		}
		has_prefix = true
	}
	if has_prefix {return nil, .Prefix}
	return nil, .None
}

// match_chord resolves a stroke sequence against a Keymap's view-specific
// bindings first, then its shared bindings. Exact matches win over prefixes;
// otherwise a matching prefix means the caller should wait for more strokes.
match_chord :: proc(kb: Keymap, seq: []KeyStroke) -> (action: Action_Ref, kind: Match_Kind) {
	action, kind = match_bindings(kb.bindings, seq)
	if kind == .Exact {return}
	shared_action, shared_kind := match_bindings(kb.shared, seq)
	if shared_kind == .Exact {return shared_action, .Exact}
	if kind == .Prefix || shared_kind == .Prefix {return nil, .Prefix}
	return nil, .None
}

// handle_key is the single input entry point. Release events are ignored so
// releases never double-fire keys; everything else is normalized into strokes,
// accumulated into multi-key chords, resolved against the active mode's table
// (plus shared bindings) and dispatched.
handle_key :: proc(app: ^App, ni: nc.NcInput) {
	if ni.evtype == .Release do return

	start := time.tick_now()
	stroke := canonicalize_key(ni)

	mode, focus := active_mode(app)
	kb := keymap_for(&app.keybinds, mode, focus)

	if mode != .Normal || focus == .Auth {
		app.mark_prefix = .None
	} else if app.mark_prefix != .None {
		if _, ok := mark_letter_index(stroke); ok {
			action := app.mark_prefix == .Set ? Action.SetMark : Action.JumpMark
			app.mark_prefix = .None
			app.key_state.len = 0
			dispatch_action_ref(app, action, mode, focus, stroke, ni)
			when DIAGNOSTICS {
				diag_record_op(app, fmt.tprintf("act %s", action_ref_name(app, action)), diag_ms_since(start))
			}
			return
		}
		app.mark_prefix = .None
	} else if app.key_state.len == 0 && stroke.mods == {} {
		switch stroke.key {
		case 'm':
			app.mark_prefix = .Set
			return
		case '\'', '`':
			app.mark_prefix = .Jump
			return
		}
	}

	if app.key_state.len > 0 &&
	   (app.key_state.mode != mode || app.key_state.focus != focus) {
		app.key_state.len = 0
	}

	seq: [MAX_CHORD_STROKES]KeyStroke
	seq_len := app.key_state.len
	for i in 0 ..< seq_len {seq[i] = app.key_state.strokes[i]}
	if seq_len >= MAX_CHORD_STROKES {seq_len = 0}
	seq[seq_len] = stroke
	seq_len += 1

	action, kind := match_chord(kb, seq[:seq_len])
	if kind == .None && app.key_state.len > 0 {
		// Pending prefix + this stroke wasn't a chord: cancel the prefix and
		// interpret the new stroke as the start of a fresh chord.
		app.key_state.len = 0
		seq[0] = stroke
		seq_len = 1
		action, kind = match_chord(kb, seq[:seq_len])
	}

	switch kind {
	case .Prefix:
		app.key_state.len = seq_len
		for i in 0 ..< seq_len {app.key_state.strokes[i] = seq[i]}
		app.key_state.mode = mode
		app.key_state.focus = focus
		return
	case .Exact:
		app.key_state.len = 0
		dispatch_action_ref(app, action, mode, focus, stroke, ni)
		record := true
		if builtin, ok := action.(Action); ok {
			#partial switch builtin {
			case .OpenBusyPanel,
			     .BusyClose,
			     .BusyPause,
			     .BusyReset:
				// The diagnostics panel's own controls should not pollute its
				// operation tables (and reset would immediately record itself).
				record = false
			case .ScrollDown,
			     .ScrollUp,
			     .ScrollPageDown,
			     .ScrollPageUp,
			     .ScrollFirst,
			     .ScrollLast:
				if mode == .BusyPanel {record = false}
			}
		}
		when DIAGNOSTICS {
			if record {
				diag_record_op(app, fmt.tprintf("act %s", action_ref_name(app, action)), diag_ms_since(start))
			}
		}
		return
	case .None:
		app.key_state.len = 0
	}
	handle_unbound(app, mode, focus, kb.fallback, stroke, ni)
	if kb.fallback == .InsertChar && insertable(stroke) {
		ch := effect_rune(ni)
		when DIAGNOSTICS {
			if ch != 0 && unicode.is_graphic(ch) {
				diag_record_op(app, "input char", diag_ms_since(start))
			}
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
	stroke: KeyStroke,
	ni: nc.NcInput,
) {
	if prec == .Swallow {return}
	if prec != .InsertChar {return}
	if !insertable(stroke) {return}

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
	case .Normal, .Modal, .DeleteModal, .ProcsPanel, .TopicsPanel, .MarksPanel, .BusyPanel, .HelpPanel, .QuitWait:
		// no text field targeted
	}
}