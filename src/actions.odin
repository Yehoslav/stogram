package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

import nc "notcurses"
import "tdlib"

// Canonical key for the "jump above first new message" action. Shared with the
// keymap and the bottom status-row hint so they can't drift apart.
KEY_JUMP_FIRST_NEW :: 'u'

// ── Action catalog ──
//
// Action is the stable contract between the (configurable) keymap tables and
// the (fixed) application behavior. Remapping a key, or binding a new one, is
// always "chord → Action"; the handler bodies below never change shape.
Action :: enum {
	// global
	Quit,
	ForceQuit,
	QuitCancel,

	// navigation / focus
	SwitchFocus,
	ScrollDown,
	ScrollUp,
	ScrollPageDown,
	ScrollPageUp,
	ScrollFirst,
	ScrollLast,
	OpenChat,
	PreviousChat,
	FocusChats,
	JumpToReply,
	JumpToMessageTopic,
	JumpToForwardSource,
	JumpToFirstNew,
	OpenMedia,
	ClearSelection,

	// messaging (Normal · Messages)
	StartInsert,
	StartInsertEditor,
	Reply,
	ReplyEditor,
	EditMessage,
	EditMessageEditor,
	SaveMedia,
	ToggleChatInfo,
	ToggleAutoscroll,
	ToggleSelection,
	SetMark,
	JumpMark,
	OpenMarksPanel,
	MarksClose,
	MarksSelect,
	Yank,
	ForwardYank,
	ExpandMessage,
	DeleteMessage,
	RefreshChatInfo,
	AttachFiles,
	PasteImage,
	Snapshot,

	// panels / overlays
	OpenProcsPanel,
	ProcsClose,
	ProcsKill,
	OpenBusyPanel,
	OpenHelpPanel,
	HelpClose,
	BusyClose,
	BusyPause,
	BusyReset,
	FolderPrev,
	FolderNext,
	ToggleTopics,
	TopicsClose,
	TopicsSelect,

	// message search prompt + post-prompt navigation
	StartSearch,
	SearchSubmit,
	SearchCancel,
	SearchBackspace,
	SearchNext,
	SearchPrev,
	SaveSearchResults,

	// chat-name search prompt + post-prompt navigation
	StartChatSearch,
	ChatSearchSubmit,
	ChatSearchCancel,
	ChatSearchBackspace,
	ChatNavNext,
	ChatNavPrev,

	// modal dialogs
	ModalConfirm,
	ModalCancel,
	ModalToggleRevoke,
	SaveAsConfirm,
	SaveAsCancel,
	SaveAsBackspace,
	SaveAsDelete,
	SaveAsLeft,
	SaveAsRight,
	SaveAsHome,
	SaveAsEnd,

	// input box / auth text entry
	InputSubmit,
	InputNewline,
	InputCancel,
	InputEditExternal,
	InputBackspace,
	InputDeleteWord,
	InputDelete,
	InputDeleteToStart,
	InputLeft,
	InputRight,
	InputUp,
	InputDown,
	InputHome,
	InputEnd,

	None,
}

// input_text_w is the available text width for the input box / auth prompts,
// after the chat-list and chat-info panes are accounted for.
input_text_w :: proc(app: ^App, mode: Mode) -> int {
	avail := app.cached_root_width
	if mode != .AuthPrompt {
		avail -= chat_list_reserved_width(app)
		avail -= chat_info_reserved_width(app)
	}
	return max(avail - INPUT_CHROME_WIDTH, 1)
}

// Message_Mark is a named jump target, analogous to a Neovim mark. Marks are
// app-wide (keyed by a-z) and remember the chat, message id, date, and a
// snippet for the marks panel.
Message_Mark :: struct {
	valid:   bool,
	chat_id: i64,
	msg_id:  i64,
	date:    i64,
	snippet: string, // owned
}

invalidate_mark :: proc(mark: ^Message_Mark) {
	if len(mark.snippet) > 0 {
		delete(mark.snippet)
	}
	mark^ = {}
}

invalidate_marks_for_message :: proc(app: ^App, chat_id, msg_id: i64) {
	for &mark in app.marks {
		if mark.valid && mark.chat_id == chat_id && mark.msg_id == msg_id {
			invalidate_mark(&mark)
		}
	}
}

mark_letter_index :: proc(stroke: KeyStroke) -> (int, bool) {
	if (stroke.mods & {.CTRL, .ALT, .SUPER, .HYPER, .META}) != {} {return 0, false}
	if stroke.key >= 'a' && stroke.key <= 'z' {
		return int(stroke.key - 'a'), true
	}
	return 0, false
}

valid_mark_letters :: proc(app: ^App) -> ([26]int, int) {
	letters: [26]int
	n := 0
	for i in 0 ..< 26 {
		if app.marks[i].valid {
			letters[n] = i
			n += 1
		}
	}
	return letters, n
}

jump_to_mark :: proc(app: ^App, letter: int) {
	if letter < 0 || letter >= 26 {return}
	mark := app.marks[letter]
	if !mark.valid {
		push_notification(app, fmt.tprintf("Mark '%c' is not set", rune('a' + letter)))
		return
	}
	target_idx := -1
	for c, i in app.chats {
		if c.id == mark.chat_id {
			target_idx = i
			break
		}
	}
	if target_idx < 0 {
		push_notification(app, "Marked chat is not in the current list")
		return
	}
	if target_idx != app.active_idx {
		target_ci := &app.chats[target_idx]
		target_ci.msg_cursor_id = mark.msg_id
		target_ci.recentre = true
		preview_chat(app, target_idx)
		app.chat_sel = app.active_idx
		app.focus = .Messages
	} else if app.focus == .Chats {
		app.focus = .Messages
	}
	ci := &app.chats[app.active_idx]
	found := false
	for i in 0 ..< count(&ci.messages) {
		if get(&ci.messages, i).id == mark.msg_id {
			found = true
			break
		}
	}
	if found {
		ci.msg_cursor_id = mark.msg_id
		ci.recentre = true
		mark_cursor_seen(app, ci)
	} else if !ci.loaded ||
	   (!history_request_pending(app, ci.id, .AroundReply) &&
		   !history_request_pending(app, ci.id, .Initial)) {
		send_history_request(
			app,
			ci.id,
			50,
			mark.msg_id,
			-25,
			.AroundReply,
			target_id = mark.msg_id,
		)
	}
	push_notification(app, fmt.tprintf("Jumped to mark '%c'", rune('a' + letter)))
}

// quit_can_exit reports whether all child processes that should finish before
// exit have completed.
quit_can_exit :: proc(app: ^App) -> bool {
	return !app.editor.waiting && !app.attach.waiting && len(app.subprocesses) == 0
}

// quit_abort_blockers forcibly terminates child processes that are blocking
// shutdown (used by force quit).
quit_abort_blockers :: proc(app: ^App) {
	if app.editor.waiting {
		_ = os.process_kill(app.editor.process)
		app.editor.waiting = false
		cleanup_editor(app)
	}
	if app.attach.waiting {
		_ = os.process_kill(app.attach.process)
		app.attach.waiting = false
		cleanup_attach_tmp(app)
	}
	for &e in app.subprocesses {
		_ = os.process_kill(e.process)
		delete(e.label)
	}
	clear(&app.subprocesses)
}

// quit_finish transitions the app into closing; no further TDLib updates are
// processed and the main loop exits promptly.
quit_finish :: proc(app: ^App) {
	if app.auth.step == .Closing {return}
	app.quitting = true
	tdlib.send(app.td, tdlib.close())
	app.auth.step = .Closing
}

// reply_target_setup fills the input box's reply context from the cursor
// message. Shared by the inline `r` and external-editor `R` actions.
@(private)
reply_target_setup :: proc(app: ^App) -> bool {
	if app.editor.waiting {return false}
	if app.active_idx < 0 {return false}
	ci := &app.chats[app.active_idx]
	cursor_idx := get_cursor_idx(ci)
	if cursor_idx < count(&ci.messages) {
		msg := get(&ci.messages, cursor_idx)
		app.input_box.reply_target.msg_id = msg.id
		app.input_box.reply_target.sender = get_sender_name(app, msg)
		app.input_box.reply_target.snippet = msg.content
		app.input_box.reply_target.full_text = msg.content
		if nl := strings.index_byte(app.input_box.reply_target.snippet, '\n'); nl >= 0 {
			app.input_box.reply_target.snippet = app.input_box.reply_target.snippet[:nl]
		}
	}
	return true
}

// edit_message_setup loads the cursor message into the input box for editing.
// Shared by the inline `e` and external-editor `E` actions.
@(private)
edit_message_setup :: proc(app: ^App) -> bool {
	if app.editor.waiting {return false}
	if app.active_idx < 0 {return false}
	ci := &app.chats[app.active_idx]
	cursor_idx := get_cursor_idx(ci)
	if cursor_idx >= count(&ci.messages) {return false}
	msg := get(&ci.messages, cursor_idx)
	app.input_box.editing_msg_id = msg.id
	input_box_clear(&app.input_box)
	input_box_clear_reply_target(&app.input_box)
	input_box_add_text(&app.input_box, msg.content)
	return true
}

dispatch_action :: proc(
	app: ^App,
	a: Action,
	mode: Mode,
	focus: FocusPane,
	stroke: KeyStroke,
	ni: nc.NcInput,
) {
	if dispatch_navigation_action(app, a, mode, focus, stroke, ni) {return}
	if dispatch_message_action(app, a, mode, focus, stroke, ni) {return}
	if dispatch_panel_action(app, a, mode, focus, stroke, ni) {return}
	_ = dispatch_input_modal_action(app, a, mode, focus, stroke, ni)
}

@(private)
dispatch_navigation_action :: proc(
	app: ^App,
	a: Action,
	mode: Mode,
	focus: FocusPane,
	stroke: KeyStroke,
	ni: nc.NcInput,
) -> bool {
	#partial switch a {
	case .ScrollDown,
	     .ScrollUp,
	     .ScrollPageDown,
	     .ScrollPageUp,
	     .ScrollFirst,
	     .ScrollLast:
		scroll_handle(app, a, mode, focus)

	case .Quit:
		if input_box_active(app) || app.auth.step == .Closing {return true}
		if app.quitting {return true}
		if quit_can_exit(app) {
			quit_finish(app)
			return true
		}
		// Wait for subprocesses (editor, file picker, tracked children) while
		// showing an overlay that explains why and offers force quit/cancel.
		app.quitting = true
		app.key_state.len = 0

	case .ForceQuit:
		if !app.quitting || app.auth.step == .Closing {return true}
		quit_abort_blockers(app)
		quit_finish(app)

	case .QuitCancel:
		if app.quitting && app.auth.step != .Closing {
			app.quitting = false
			app.key_state.len = 0
		}

	case .SwitchFocus:
		if app.focus == .Chats && app.active_idx >= 0 {
			app.focus = .Messages
		} else if app.focus == .Messages {
			app.focus = .Chats
		}

	case .OpenChat:
		if app.focus != .Chats {return true}
		if len(app.chats) > 0 {
			if app.active_idx != app.chat_sel {
				preview_chat(app, app.chat_sel)
			}
			if app.active_idx >= 0 && app.active_idx < len(app.chats) {
				sel := &app.chats[app.active_idx]
				// Opening a chat with unseen messages should continue at the last
				// seen/own message rather than the newest received one.
				if sel.loaded {
					_ = position_cursor_at_last_seen(sel)
				}
				mark_chat_mentions_read(app, sel)
				tdlib.send(app.td, tdlib.open_chat(sel.id))
			}
			app.focus = .Messages
		}

	case .PreviousChat:
		toggle_previous_chat(app)

	case .FocusChats:
		if app.active_idx < 0 {return true}
		app.focus = .Chats

	case .ClearSelection:
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		if len(ci.selected) > 0 {
			clear(&ci.selected)
			push_notification(app, "Selection cleared")
		}

	case .StartInsert:
		if app.editor.waiting {return true}
		if app.active_idx < 0 {return true}
		if !require_topic_for_send(app) {return true}
		input_box_clear(&app.input_box)
		input_box_clear_reply_target(&app.input_box)
		app.input_box.editing_msg_id = 0
		app.input_box.is_typing = true
		app.input_box.chat_id = app.active_chat
		push_notification(app, "Input box opened")

	case .StartInsertEditor:
		if app.editor.waiting {return true}
		if app.active_idx < 0 {return true}
		if !require_topic_for_send(app) {return true}
		input_box_clear(&app.input_box)
		input_box_clear_reply_target(&app.input_box)
		app.input_box.editing_msg_id = 0
		launch_editor(app)

	case .Reply:
		if app.editor.waiting {return true}
		if app.active_idx < 0 {return true}
		if !require_topic_for_send(app) {return true}
		input_box_clear(&app.input_box)
		input_box_clear_reply_target(&app.input_box)
		reply_target_setup(app)
		app.input_box.is_typing = true
		app.input_box.chat_id = app.active_chat

	case .ReplyEditor:
		if app.editor.waiting {return true}
		if app.active_idx < 0 {return true}
		if !require_topic_for_send(app) {return true}
		input_box_clear(&app.input_box)
		input_box_clear_reply_target(&app.input_box)
		reply_target_setup(app)
		launch_editor(app)

	case .EditMessage:
		if !edit_message_setup(app) {return true}
		app.input_box.is_typing = true
		app.input_box.chat_id = app.active_chat

	case .EditMessageEditor:
		if !edit_message_setup(app) {return true}
		launch_editor(app)

	case:
		return false
	}
	return true
}

@(private)
dispatch_message_action :: proc(
	app: ^App,
	a: Action,
	mode: Mode,
	focus: FocusPane,
	stroke: KeyStroke,
	ni: nc.NcInput,
) -> bool {
	#partial switch a {
	case .SaveMedia:
		if app.editor.waiting {return true}
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		if len(ci.selected) > 1 {
			bulk_save_selected(app, ci)
			return true
		}
		msg: ^MessageInfo = nil
		if len(ci.selected) == 1 {
			for i in 0 ..< count(&ci.messages) {
				candidate := get(&ci.messages, i)
				if _, ok := ci.selected[candidate.id]; ok {
					msg = candidate
					break
				}
			}
			if msg == nil {
				push_notification(app, "Selected message is not loaded")
				return true
			}
		} else {
			cursor_idx := get_cursor_idx(ci)
			if cursor_idx < count(&ci.messages) {
				msg = get(&ci.messages, cursor_idx)
			}
		}
		if msg != nil && msg.media_type != .Text && msg.media_type != .Other {
			if msg.file_id != 0 &&
			   (msg.file_local_path == "" || !os.exists(msg.file_local_path)) {
				app.modal.active = true
				app.modal.type = .Download
				app.modal.chat_id = app.active_chat
				app.modal.msg_id = msg.id
			} else {
				open_save_as_modal(app, msg)
			}
		}

	case .ToggleChatInfo:
		app.show_chat_info = !app.show_chat_info
		if app.show_chat_info &&
		   app.active_idx >= 0 &&
		   app.active_idx < len(app.chats) {
			request_chat_details_if_needed(app, &app.chats[app.active_idx])
		}

	case .ToggleAutoscroll:
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		if ci.autoscroll {
			ci.autoscroll = false
			if count(&ci.messages) > 0 {
				ci.msg_cursor_id = front(&ci.messages).id
				ci.recentre = true
			}
			push_notification(app, "Auto-scroll off")
		} else {
			ci.autoscroll = true
			ci.msg_cursor_id = 0
			ci.msg_scroll = 0
			clear(&ci.new_msg_ids)
			push_notification(app, "Auto-scroll on — F to stop")
		}

	case .ToggleSelection:
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < count(&ci.messages) {
			msg_id := get(&ci.messages, cursor_idx).id
			if _, exists := ci.selected[msg_id]; exists {
				delete_key(&ci.selected, msg_id)
			} else {
				ci.selected[msg_id] = true
			}
		}

	case .SetMark:
		if app.active_idx < 0 {return true}
		letter, ok := mark_letter_index(stroke)
		if !ok {return true}
		ci := &app.chats[app.active_idx]
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= count(&ci.messages) {return true}
		msg := get(&ci.messages, cursor_idx)
		snippet := msg.content
		if snippet == "" {
			snippet = msg.caption
		}
		if snippet == "" {
			snippet = "[media]"
		}
		if nl := strings.index_byte(snippet, '\n'); nl >= 0 {
			snippet = snippet[:nl]
		}
		mark := &app.marks[letter]
		if len(mark.snippet) > 0 {
			delete(mark.snippet)
		}
		mark^ = Message_Mark {
			valid   = true,
			chat_id = ci.id,
			msg_id  = msg.id,
			date    = msg.date,
			snippet = strings.clone(snippet),
		}
		push_notification(app, fmt.tprintf("Mark '%c' set", rune('a' + letter)))

	case .JumpMark:
		letter, ok := mark_letter_index(stroke)
		if !ok {return true}
		jump_to_mark(app, letter)

	case .OpenMarksPanel:
		app.marks_panel.open = true
		app.marks_panel.sel = 0

	case .MarksClose:
		app.marks_panel.open = false

	case .MarksSelect:
		letters, n := valid_mark_letters(app)
		if n == 0 {
			app.marks_panel.open = false
			return true
		}
		idx := clamp(app.marks_panel.sel, 0, n - 1)
		letter := letters[idx]
		app.marks_panel.open = false
		jump_to_mark(app, letter)

	case .Yank:
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		clear(&app.yank_msg_ids)
		app.yank_chat_id = app.active_chat
		if len(ci.selected) > 0 {
			texts: [dynamic]string
			for i in 0 ..< count(&ci.messages) {
				msg := get(&ci.messages, i)
				if _, ok := ci.selected[msg.id]; ok {
					append(&app.yank_msg_ids, msg.id)
					if len(msg.content) > 0 {
						append(&texts, msg.content)
					}
				}
			}
			n := len(app.yank_msg_ids)
			joined := strings.join(texts[:], "\n", context.temp_allocator)
			if len(joined) > 0 {
				r, w, err := os.pipe()
				if err == nil {
					_, _ = os.write(w, transmute([]byte)joined)
					os.close(w)
					p, p_err := os.process_start(os.Process_Desc{command = {"wl-copy"}, stdin = r})
					os.close(r)
					if p_err == nil {
						track_subprocess(app, p, "wl-copy")
					}
				}
			}
			delete(texts)
			push_notification(app, fmt.aprintf("Yanked %d messages — p pastes (forwards)", n))
		} else {
			cursor_idx := get_cursor_idx(ci)
			if cursor_idx < count(&ci.messages) {
				msg := get(&ci.messages, cursor_idx)
				append(&app.yank_msg_ids, msg.id)
				if len(msg.content) > 0 {
					r, w, err := os.pipe()
					if err == nil {
						_, _ = os.write(w, transmute([]byte)msg.content)
						os.close(w)
						p, p_err := os.process_start(
							os.Process_Desc{command = {"wl-copy"}, stdin = r},
						)
						os.close(r)
						if p_err == nil {
							track_subprocess(app, p, "wl-copy")
						}
					}
				}
				push_notification(app, "Yanked — p pastes (forwards)")
			}
		}

	case .ForwardYank:
		if app.editor.waiting {return true}
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		if len(app.yank_msg_ids) == 0 {
			push_notification(app, "Nothing yanked")
			return true
		}
		if !require_topic_for_send(app) {return true}
		slice.sort(app.yank_msg_ids[:])
		tdlib.send(
			app.td,
			tdlib.forward_messages(
				app.active_chat,
				app.yank_chat_id,
				app.yank_msg_ids[:],
				active_topic_id(app),
			),
		)
		push_notification(
			app,
			fmt.aprintf("Forwarding %d message(s) to %s", len(app.yank_msg_ids), ci.title),
		)

	case .ExpandMessage:
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < count(&ci.messages) {
			m := get(&ci.messages, cursor_idx)
			m.expanded = !m.expanded
			message_touch(m)
		}

	case .JumpToReply:
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < count(&ci.messages) {
			msg := get(&ci.messages, cursor_idx)
			if msg.reply_to_msg_id != 0 {
				found := false
				for i in 0 ..< count(&ci.messages) {
					if get(&ci.messages, i).id == msg.reply_to_msg_id {
						ci.msg_cursor_id = msg.reply_to_msg_id
						ci.recentre = true
						found = true
						break
					}
				}
				if !found && !history_request_pending(app, ci.id, .AroundReply) {
					send_history_request(
						app,
						ci.id,
						21,
						msg.reply_to_msg_id,
						-10,
						.AroundReply,
						target_id = msg.reply_to_msg_id,
					)
				}
			}
		}

	case .JumpToMessageTopic:
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		if !ci.is_forum {
			push_notification(app, "This chat has no topics")
			return true
		}
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= count(&ci.messages) {return true}
		msg := get(&ci.messages, cursor_idx)
		topic_id := msg.topic_id
		msg_id := msg.id
		if topic_id == 0 {
			push_notification(app, "Message is not in a topic")
			return true
		}
		topic_name := ""
		for item in app.topics.items {
			if item.id == topic_id {
				topic_name = item.name
				break
			}
		}
		select_topic(app, topic_id, topic_name, around_msg_id = msg_id)

	case .JumpToForwardSource:
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx >= count(&ci.messages) {return true}
		msg := get(&ci.messages, cursor_idx)
		if !msg.forwarded {
			push_notification(app, "Message is not forwarded")
			return true
		}
		anchor_chat_id := ci.id
		source_chat_id := msg.forward_from_chat_id
		source_msg_id := msg.forward_from_message_id
		if source_chat_id == 0 && msg.forward_from_user_id != 0 {
			for c in app.chats {
				if c.user_id == msg.forward_from_user_id {
					source_chat_id = c.id
					break
				}
			}
			if source_chat_id == 0 {
				for c in app.hidden_chats {
					if c.user_id == msg.forward_from_user_id {
						source_chat_id = c.id
						break
					}
				}
			}
		}
		if source_chat_id == 0 {
			push_notification(app, "Forward source is not available")
			return true
		}
		if !open_chat_at_message(
			app,
			source_chat_id,
			source_msg_id,
			after_chat_id = anchor_chat_id,
		) {
			tdlib.send(
				app.td,
				tdlib.get_chat(
					source_chat_id,
					fmt.tprintf(
						"fwd_%d_%d_%d",
						source_chat_id,
						source_msg_id,
						anchor_chat_id,
					),
				),
			)
			push_notification(app, "Opening forwarded source...")
		}

	case .JumpToFirstNew:
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		target_idx := new_message_jump_target_idx(ci)
		if target_idx < 0 {return true}
		ci.msg_cursor_id = get(&ci.messages, target_idx).id
		ci.recentre = true
		mark_cursor_seen(app, ci)

	case .OpenMedia:
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		cursor_idx := get_cursor_idx(ci)
		if cursor_idx < count(&ci.messages) {
			msg := get(&ci.messages, cursor_idx)
			if msg.media_type != .Text && msg.media_type != .Other {
				if msg.file_id != 0 &&
				   (msg.file_local_path == "" || !os.exists(msg.file_local_path)) {
					app.modal.active = true
					app.modal.type = .Download
					app.modal.chat_id = app.active_chat
					app.modal.msg_id = msg.id
				} else {
					launch_media(app, msg)
				}
			}
		}

	case .DeleteMessage:
		if app.active_idx < 0 {return true}
		ci := &app.chats[app.active_idx]
		cursor_idx := get_cursor_idx(ci)
		if len(ci.selected) > 0 {
			app.modal.active = true
			app.modal.type = .Delete
			app.modal.chat_id = app.active_chat
			app.modal.msg_id = 0
			app.modal.msg_ids = make([dynamic]i64)
			for id, _ in ci.selected {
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

	case .RefreshChatInfo:
		if app.active_idx < 0 {return true}
		push_notification(app, "Refreshing chat info...")
		tdlib.send(app.td, tdlib.get_chat(app.active_chat))
		if app.active_idx < len(app.chats) {
			request_chat_details_if_needed(app, &app.chats[app.active_idx], force = true)
		}

	case .AttachFiles:
		if app.attach.waiting {return true}
		if mode == .Insert {
			if app.input_box.editing_msg_id != 0 {
				push_notification(app, "Cannot attach while editing")
			} else {
				launch_file_picker(app, false)
			}
		} else if focus == .Messages && app.active_idx >= 0 {
			if app.editor.waiting {return true}
			if !require_topic_for_send(app) {return true}
			launch_file_picker(app, true)
		}

	case .PasteImage:
		if app.editor.waiting || app.attach.waiting {return true}
		if app.active_idx < 0 {return true}
		if app.input_box.editing_msg_id != 0 {
			push_notification(app, "Cannot attach while editing")
			return true
		}
		if !require_topic_for_send(app) {return true}
		path, ok := clipboard_read_image()
		if !ok {
			push_notification(app, "No image in clipboard")
			return true
		}
		append(&app.attach.files, strings.clone(path))
		append(&app.attach.temp_files, path)
		app.input_box.is_typing = true
		app.input_box.chat_id = app.active_chat
		push_notification(app, "Image pasted — Enter to send")

	case:
		return false
	}
	return true
}

@(private)
dispatch_panel_action :: proc(
	app: ^App,
	a: Action,
	mode: Mode,
	focus: FocusPane,
	stroke: KeyStroke,
	ni: nc.NcInput,
) -> bool {
	#partial switch a {
	case .Snapshot:
		when CAPTURE_SESSION {
			if app.active_idx >= 0 {
				if capture_snapshot(app) {
					chat_name := app.chats[app.active_idx].title
					push_notification(app, fmt.aprintf("Snapshot saved for %s", chat_name))
				} else {
					push_notification(app, "Failed to save snapshot")
				}
			}
		}

	case .OpenProcsPanel:
		if input_box_active(app) {return true}
		if app.editor.waiting {return true}
		if app.search.active || app.chat_search.active {return true}
		if len(app.chats) == 0 {return true}
		app.procs_panel.open = true
		app.procs_panel.sel = 0

	case .ProcsClose:
		app.procs_panel.open = false

	case .ProcsKill:
		kill_subprocess(app, app.procs_panel.sel)

	case .OpenBusyPanel:
		when DIAGNOSTICS {
			if input_box_active(app) || app.editor.waiting {return true}
			if app.modal.active || app.search.active || app.chat_search.active {return true}
			if app.procs_panel.open || app.topics.open {return true}
			app.busy.open = true
			app.busy.scroll = 0
		}

	case .OpenHelpPanel:
		if app.editor.waiting {return true}
		app.help_open = true
		app.help_scroll = 0
		app.help_filtered = mode == .Insert
		app.help_filter = mode

	case .HelpClose:
		app.help_open = false

	case .BusyClose:
		when DIAGNOSTICS {
			app.busy.open = false
		}

	case .BusyPause:
		when DIAGNOSTICS {
			app.busy.paused = !app.busy.paused
		}

	case .BusyReset:
		when DIAGNOSTICS {
			busy_reset_stats(app)
		}

	case .FolderPrev:
		if !input_box_active(app) {
			cycle_folder(app, -1)
		}

	case .FolderNext:
		if !input_box_active(app) {
			cycle_folder(app, 1)
		}

	case .ToggleTopics:
		if app.topics.open {
			app.topics.open = false
		} else {
			open_topics_panel(app)
		}

	case .TopicsClose:
		app.topics.open = false

	case .TopicsSelect:
		topics_select_current(app)

	case .StartSearch:
		if app.editor.waiting {return true}
		if app.search.active || input_box_active(app) {return true}
		if app.active_idx < 0 {return true}
		app.search.active = true
		clear(&app.search.query)
		app.search.pending = false
		app.search.total = 0
		app.search.match_idx = 0
		clear(&app.search.match_ids)
		app.search.chat_id = app.active_chat

	case .SearchSubmit:
		if !app.search.pending {
			search_execute(app)
			app.search.active = false
		}

	case .SearchCancel:
		clear(&app.search.query)
		app.search.active = false

	case .SearchBackspace:
		if len(app.search.query) > 0 {
			resize(&app.search.query, len(app.search.query) - 1)
		}

	case .SearchNext:
		if app.editor.waiting {return true}
		search_navigate(app, true)

	case .SearchPrev:
		if app.editor.waiting {return true}
		search_navigate(app, false)

	case .SaveSearchResults:
		search_save_to_file(app)

	case .StartChatSearch:
		if app.editor.waiting {return true}
		if app.chat_search.active || input_box_active(app) {return true}
		if len(app.chats) == 0 {return true}
		start_chat_search(app)

	case .ChatSearchSubmit:
		finish_chat_search(app)

	case .ChatSearchCancel:
		cancel_chat_search(app)

	case .ChatSearchBackspace:
		s := &app.chat_search
		if len(s.query) > 0 {
			resize(&s.query, len(s.query) - 1)
			chat_search_recompute(app)
		}

	case .ChatNavNext:
		if app.editor.waiting {return true}
		if !app.chat_search.active && app.focus == .Chats {
			chat_search_navigate(app, true)
		}

	case .ChatNavPrev:
		if app.editor.waiting {return true}
		if !app.chat_search.active && app.focus == .Chats {
			chat_search_navigate(app, false)
		}

	case:
		return false
	}
	return true
}

@(private)
dispatch_input_modal_action :: proc(
	app: ^App,
	a: Action,
	mode: Mode,
	focus: FocusPane,
	stroke: KeyStroke,
	ni: nc.NcInput,
) -> bool {
	#partial switch a {
	case .ModalConfirm:
		confirm_modal(app)

	case .ModalCancel:
		close_modal(app)

	case .ModalToggleRevoke:
		app.modal.revoke = !app.modal.revoke

	case .SaveAsConfirm:
		perform_save(app)
		close_modal(app)

	case .SaveAsCancel:
		close_modal(app)

	case .SaveAsBackspace:
		m := &app.modal
		if m.name_cursor > 0 {
			m.name_cursor -= 1
			ordered_remove(&m.name_buffer, m.name_cursor)
		}

	case .SaveAsDelete:
		m := &app.modal
		if m.name_cursor < len(m.name_buffer) {
			ordered_remove(&m.name_buffer, m.name_cursor)
		}

	case .SaveAsLeft:
		if app.modal.name_cursor > 0 {app.modal.name_cursor -= 1}

	case .SaveAsRight:
		if app.modal.name_cursor < len(app.modal.name_buffer) {app.modal.name_cursor += 1}

	case .SaveAsHome:
		app.modal.name_cursor = 0

	case .SaveAsEnd:
		app.modal.name_cursor = len(app.modal.name_buffer)

	case .InputSubmit:
		input_submit(app, mode)

	case .InputNewline:
		if mode != .Insert {return true}
		input_box_add_rune(&app.input_box, '\n')
		input_box_ensure_cursor_visible(&app.input_box, input_text_w(app, mode))

	case .InputCancel:
		if mode == .AuthPrompt {return true}
		app.input_box.is_typing = false
		app.input_box.chat_id = 0
		app.input_box.editing_msg_id = 0
		input_box_clear_reply_target(&app.input_box)
		clear_attachments(app)

	case .InputEditExternal:
		if mode != .Insert {return true}
		if app.editor.waiting {return true}
		if app.active_idx < 0 {return true}
		launch_editor(app)

	case .InputBackspace:
		input_box_backspace(&app.input_box)
		input_box_ensure_cursor_visible(&app.input_box, input_text_w(app, mode))

	case .InputDeleteWord:
		input_box_delete_word_backward(&app.input_box)
		input_box_ensure_cursor_visible(&app.input_box, input_text_w(app, mode))

	case .InputDelete:
		input_box_delete(&app.input_box)
		input_box_ensure_cursor_visible(&app.input_box, input_text_w(app, mode))

	case .InputDeleteToStart:
		input_box_delete_to_start(&app.input_box)
		input_box_ensure_cursor_visible(&app.input_box, input_text_w(app, mode))

	case .InputLeft:
		input_box_move_left(&app.input_box)
		input_box_ensure_cursor_visible(&app.input_box, input_text_w(app, mode))

	case .InputRight:
		input_box_move_right(&app.input_box)
		input_box_ensure_cursor_visible(&app.input_box, input_text_w(app, mode))

	case .InputUp:
		text_w := input_text_w(app, mode)
		line_idx, col := input_cursor_to_display(app.input_box.text[:], app.input_box.cursor_pos, text_w)
		if line_idx > 0 {
			app.input_box.cursor_pos = input_display_to_cursor(app.input_box.text[:], line_idx - 1, col, text_w)
		}
		input_box_ensure_cursor_visible(&app.input_box, text_w)

	case .InputDown:
		text_w := input_text_w(app, mode)
		line_idx, col := input_cursor_to_display(app.input_box.text[:], app.input_box.cursor_pos, text_w)
		app.input_box.cursor_pos = input_display_to_cursor(app.input_box.text[:], line_idx + 1, col, text_w)
		input_box_ensure_cursor_visible(&app.input_box, text_w)

	case .InputHome:
		input_box_move_home(&app.input_box)
		input_box_ensure_cursor_visible(&app.input_box, input_text_w(app, mode))

	case .InputEnd:
		input_box_move_end(&app.input_box)
		input_box_ensure_cursor_visible(&app.input_box, input_text_w(app, mode))

	case .None:
		// no-op
	case:
		return false
	}
	return true
}

input_submit :: proc(app: ^App, mode: Mode) {
	if mode == .AuthPrompt {
		submit_input(app)
		return
	}
	text := input_box_text(&app.input_box)
	defer delete(text)
	n_attach := len(app.attach.files)
	is_editing := app.input_box.editing_msg_id != 0
	if !is_editing && (len(text) > 0 || n_attach > 0) && !require_topic_for_send(app) {
		return
	}
	topic_id := active_topic_id(app)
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
					topic_id,
				),
			)
		} else {
			tdlib.send(app.td, tdlib.send_message(app.active_chat, text, topic_id))
		}
	}
	input_box_clear(&app.input_box)
	app.input_box.is_typing = false
	app.input_box.editing_msg_id = 0
	input_box_clear_reply_target(&app.input_box)
}

// confirm_modal executes the confirm action of the open Delete/Download modal
// (the SaveAs modal is handled by the SaveAs* actions).
confirm_modal :: proc(app: ^App) {
	#partial switch app.modal.type {
	case .Delete:
		if len(app.modal.msg_ids) > 0 {
			slice.sort(app.modal.msg_ids[:])
			tdlib.send(
				app.td,
				tdlib.delete_messages(
					app.modal.chat_id,
					app.modal.msg_ids[:],
					app.modal.revoke,
				),
			)
			n := len(app.modal.msg_ids)
			if app.active_chat == app.modal.chat_id && app.active_idx >= 0 {
				ci := &app.chats[app.active_idx]
				for id in app.modal.msg_ids {
					for i in 0 ..< count(&ci.messages) {
						if get(&ci.messages, i).id == id {
							delete_key(&ci.new_msg_ids, id)
							invalidate_marks_for_message(app, ci.id, id)
							destroy_message(get(&ci.messages, i))
							remove_at(&ci.messages, i)
							if ci.msg_cursor_id == id {
								ci.msg_cursor_id = 0
							}
							delete_key(&ci.selected, id)
							break
						}
					}
				}
			}
			delete(app.modal.msg_ids)
			app.modal.msg_ids = nil
			push_notification(app, fmt.aprintf("Deleted %d message(s)", n))
		} else {
			tdlib.send(
				app.td,
				tdlib.delete_messages(app.modal.chat_id, {app.modal.msg_id}, app.modal.revoke),
			)
			close_modal(app)
			if app.active_chat == app.modal.chat_id && app.active_idx >= 0 {
				ci := &app.chats[app.active_idx]
				for i in 0 ..< count(&ci.messages) {
					if get(&ci.messages, i).id == app.modal.msg_id {
						delete_key(&ci.new_msg_ids, app.modal.msg_id)
						invalidate_marks_for_message(app, ci.id, app.modal.msg_id)
						destroy_message(get(&ci.messages, i))
						remove_at(&ci.messages, i)
						if ci.msg_cursor_id == app.modal.msg_id {
							ci.msg_cursor_id = 0
						}
						break
					}
				}
			}
			push_notification(app, "Message deleted")
		}
		close_modal(app)
	case .Download:
		if app.active_idx >= 0 {
			ci := &app.chats[app.active_idx]
			for i in 0 ..< count(&ci.messages) {
				if get(&ci.messages, i).id == app.modal.msg_id {
					msg := get(&ci.messages, i)
					if msg.file_id != 0 {
						tdlib.send(app.td, tdlib.download_file(msg.file_id))
						push_notification(app, "Downloading...")
					}
					break
				}
			}
		}
		close_modal(app)
	case .EditorReturn:
		target_idx := -1
		for c, i in app.chats {
			if c.id == app.modal.chat_id {
				target_idx = i
				break
			}
		}
		if target_idx >= 0 {
			app.chat_sel = target_idx
			if app.active_idx != target_idx {
				preview_chat(app, target_idx)
			}
			app.focus = .Messages
			text := app.modal.editor_text
			app.modal.editor_text = ""
			editing_id := app.modal.editor_editing_msg_id
			reply := app.modal.editor_reply
			app.modal.editor_reply = {}
			apply_editor_result(app, text, editing_id, reply, reply.msg_id != 0)
			delete(text)
		} else {
			push_notification(app, "Chat for the editor message no longer exists")
		}
		close_modal(app)
	case:
		close_modal(app)
	}
}