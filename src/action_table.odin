package main

// Builtin action metadata table: canonical config/keymap names and help
// descriptions. Action remains the fast enum used by dispatch; this table is
// the stable string-facing registry for keymap config, help and future Lua.
Builtin_Action_Info :: struct {
	action:      Action,
	name:        string,
	description: string,
}

builtin_action_table := []Builtin_Action_Info{
	{action = .Quit, name = "quit", description = "quit"},
	{action = .ForceQuit, name = "force_quit", description = "force quit (abort blocking subprocesses)"},
	{action = .QuitCancel, name = "quit_cancel", description = "cancel quit, keep running"},
	{action = .SwitchFocus, name = "switch_focus", description = "switch focus pane"},
	{action = .ScrollDown, name = "scroll_down", description = "scroll/select down"},
	{action = .ScrollUp, name = "scroll_up", description = "scroll/select up"},
	{action = .ScrollPageDown, name = "scroll_page_down", description = "scroll page down"},
	{action = .ScrollPageUp, name = "scroll_page_up", description = "scroll page up"},
	{action = .ScrollFirst, name = "scroll_first", description = "go to first/top item"},
	{action = .ScrollLast, name = "scroll_last", description = "go to last/bottom item"},
	{action = .OpenChat, name = "open_chat", description = "open chat"},
	{action = .PreviousChat, name = "previous_chat", description = "switch to previous chat"},
	{action = .FocusChats, name = "focus_chats", description = "focus chat list"},
	{action = .JumpToReply, name = "jump_to_reply", description = "jump to replied-to message"},
	{action = .JumpToMessageTopic, name = "jump_to_message_topic", description = "jump to message's topic"},
	{action = .JumpToForwardSource, name = "jump_to_forward_source", description = "jump to forwarded message source"},
	{action = .JumpToFirstNew, name = "jump_to_first_new", description = "jump before first new message"},
	{action = .OpenMedia, name = "open_media", description = "open media"},
	{action = .ClearSelection, name = "clear_selection", description = "clear selection"},
	{action = .StartInsert, name = "start_insert", description = "compose message"},
	{action = .StartInsertEditor, name = "start_insert_editor", description = "compose message in editor"},
	{action = .Reply, name = "reply", description = "reply"},
	{action = .ReplyEditor, name = "reply_editor", description = "reply in editor"},
	{action = .EditMessage, name = "edit_message", description = "change (edit) message"},
	{action = .EditMessageEditor, name = "edit_message_editor", description = "change message in editor"},
	{action = .SaveMedia, name = "save_media", description = "save media"},
	{action = .ToggleChatInfo, name = "toggle_chat_info", description = "toggle chat info"},
	{action = .ToggleAutoscroll, name = "toggle_autoscroll", description = "toggle autoscroll"},
	{action = .ToggleSelection, name = "toggle_selection", description = "toggle selection"},
	{action = .SetMark, name = "set_mark", description = "set message mark"},
	{action = .JumpMark, name = "jump_mark", description = "jump to message mark"},
	{action = .OpenMarksPanel, name = "open_marks_panel", description = "open marks"},
	{action = .MarksClose, name = "marks_close", description = "close marks"},
	{action = .MarksSelect, name = "marks_select", description = "jump to selected mark"},
	{action = .Yank, name = "yank", description = "yank selected messages"},
	{action = .ForwardYank, name = "forward_yank", description = "forward yanked messages"},
	{action = .ExpandMessage, name = "expand_message", description = "expand/collapse message"},
	{action = .DeleteMessage, name = "delete_message", description = "delete message(s)"},
	{action = .RefreshChatInfo, name = "refresh_chat_info", description = "refresh chat info"},
	{action = .AttachFiles, name = "attach_files", description = "attach files"},
	{action = .PasteImage, name = "paste_image", description = "paste image"},
	{action = .Snapshot, name = "snapshot", description = "capture snapshot"},
	{action = .OpenProcsPanel, name = "open_procs_panel", description = "open subprocess panel"},
	{action = .ProcsClose, name = "procs_close", description = "close subprocess panel"},
	{action = .ProcsKill, name = "procs_kill", description = "kill selected subprocess"},
	{action = .OpenBusyPanel, name = "open_busy_panel", description = "open busy diagnostics"},
	{action = .OpenHelpPanel, name = "open_help_panel", description = "open keybind help"},
	{action = .HelpClose, name = "help_close", description = "close keybind help"},
	{action = .BusyClose, name = "busy_close", description = "close busy diagnostics"},
	{action = .BusyPause, name = "busy_pause", description = "pause/resume diagnostics"},
	{action = .BusyReset, name = "busy_reset", description = "reset diagnostics"},
	{action = .FolderPrev, name = "folder_prev", description = "previous folder"},
	{action = .FolderNext, name = "folder_next", description = "next folder"},
	{action = .ToggleTopics, name = "toggle_topics", description = "toggle topics panel"},
	{action = .TopicsClose, name = "topics_close", description = "close topics panel"},
	{action = .TopicsSelect, name = "topics_select", description = "select topic"},
	{action = .StartSearch, name = "start_search", description = "message search"},
	{action = .SearchSubmit, name = "search_submit", description = "submit search"},
	{action = .SearchCancel, name = "search_cancel", description = "cancel search"},
	{action = .SearchBackspace, name = "search_backspace", description = "search backspace"},
	{action = .SearchNext, name = "search_next", description = "next search match"},
	{action = .SearchPrev, name = "search_prev", description = "previous search match"},
	{action = .SaveSearchResults, name = "save_search_results", description = "save search results"},
	{action = .StartChatSearch, name = "start_chat_search", description = "chat-name search"},
	{action = .ChatSearchSubmit, name = "chat_search_submit", description = "submit chat search"},
	{action = .ChatSearchCancel, name = "chat_search_cancel", description = "cancel chat search"},
	{action = .ChatSearchBackspace, name = "chat_search_backspace", description = "chat search backspace"},
	{action = .ChatNavNext, name = "chat_nav_next", description = "next chat search match"},
	{action = .ChatNavPrev, name = "chat_nav_prev", description = "previous chat search match"},
	{action = .ModalConfirm, name = "modal_confirm", description = "confirm dialog"},
	{action = .ModalCancel, name = "modal_cancel", description = "cancel dialog"},
	{action = .ModalToggleRevoke, name = "modal_toggle_revoke", description = "toggle delete-for-everyone"},
	{action = .SaveAsConfirm, name = "save_as_confirm", description = "save file"},
	{action = .SaveAsCancel, name = "save_as_cancel", description = "cancel save"},
	{action = .SaveAsBackspace, name = "save_as_backspace", description = "backspace (before cursor)"},
	{action = .SaveAsDelete, name = "save_as_delete", description = "delete character at cursor"},
	{action = .SaveAsLeft, name = "save_as_left", description = "cursor left"},
	{action = .SaveAsRight, name = "save_as_right", description = "cursor right"},
	{action = .SaveAsHome, name = "save_as_home", description = "cursor to start"},
	{action = .SaveAsEnd, name = "save_as_end", description = "cursor to end"},
	{action = .InputSubmit, name = "input_submit", description = "send/submit"},
	{action = .InputNewline, name = "input_newline", description = "insert newline"},
	{action = .InputCancel, name = "input_cancel", description = "cancel input"},
	{action = .InputEditExternal, name = "input_edit_external", description = "edit current input in external editor"},
	{action = .InputBackspace, name = "input_backspace", description = "backspace"},
	{action = .InputDeleteWord, name = "input_delete_word", description = "delete previous word"},
	{action = .InputDelete, name = "input_delete", description = "delete character at cursor"},
	{action = .InputDeleteToStart, name = "input_delete_to_start", description = "delete to line start"},
	{action = .InputLeft, name = "input_left", description = "cursor left"},
	{action = .InputRight, name = "input_right", description = "cursor right"},
	{action = .InputUp, name = "input_up", description = "cursor up"},
	{action = .InputDown, name = "input_down", description = "cursor down"},
	{action = .InputHome, name = "input_home", description = "cursor to line start"},
	{action = .InputEnd, name = "input_end", description = "cursor to line end"},
	{action = .None, name = "none", description = ""},
}

action_name :: proc(a: Action) -> string {
	for info in builtin_action_table {
		if info.action == a {
			return info.name
		}
	}
	return ""
}

action_description :: proc(a: Action) -> string {
	for info in builtin_action_table {
		if info.action == a {
			return info.description
		}
	}
	return ""
}

action_from_name :: proc(name: string) -> (Action, bool) {
	for info in builtin_action_table {
		if info.name == name {
			return info.action, info.action != .None
		}
	}
	return .None, false
}
