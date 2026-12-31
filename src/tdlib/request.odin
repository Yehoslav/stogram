package tdlib

import "core:encoding/json"
import "core:fmt"
import "core:strings"

// ---------------------------------------------------------------------------
// TDLib request structs
// ---------------------------------------------------------------------------

SetTdlibParameters :: struct {
	type_:                  string `json:"@type"`,
	use_test_dc:            bool `json:"use_test_dc"`,
	api_id:                 i32 `json:"api_id"`,
	api_hash:               string `json:"api_hash"`,
	database_directory:     string `json:"database_directory"`,
	files_directory:        string `json:"files_directory"`,
	use_file_database:      bool `json:"use_file_database"`,
	use_message_database:   bool `json:"use_message_database"`,
	use_chat_info_database: bool `json:"use_chat_info_database"`,
	system_language_code:   string `json:"system_language_code"`,
	device_model:           string `json:"device_model"`,
	system_version:         string `json:"system_version"`,
	application_version:    string `json:"application_version"`,
}

SetAuthenticationPhoneNumber :: struct {
	type_:        string `json:"@type"`,
	phone_number: string `json:"phone_number"`,
}

CheckAuthenticationCode :: struct {
	type_: string `json:"@type"`,
	code:  string `json:"code"`,
}

CheckAuthenticationPassword :: struct {
	type_:    string `json:"@type"`,
	password: string `json:"password"`,
}

RequestQrCodeAuthentication :: struct {
	type_: string `json:"@type"`,
}

ChatListMain :: struct {
	type_: string `json:"@type"`,
}

ChatListFolder :: struct {
	type_:          string `json:"@type"`,
	chat_folder_id: i32 `json:"chat_folder_id"`,
}

GetChats :: struct {
	type_:     string `json:"@type"`,
	chat_list: ChatListMain `json:"chat_list"`,
	limit:     i32 `json:"limit"`,
}

GetChatsFolder :: struct {
	type_:     string `json:"@type"`,
	chat_list: ChatListFolder `json:"chat_list"`,
	limit:     i32 `json:"limit"`,
}

GetForumTopics :: struct {
	type_:                 string `json:"@type"`,
	extra:                 string `json:"@extra"`,
	chat_id:               i64 `json:"chat_id"`,
	query:                 string `json:"query"`,
	icon_custom_emoji_id:  string `json:"icon_custom_emoji_id"`,
	exclude_open:          bool `json:"exclude_open"`,
	exclude_closed:        bool `json:"exclude_closed"`,
	offset_date:           i32 `json:"offset_date"`,
	offset_message_id:     i64 `json:"offset_message_id"`,
	offset_forum_topic_id: i32 `json:"offset_forum_topic_id"`,
	limit:                 i32 `json:"limit"`,
}

GetForumTopicHistory :: struct {
	type_:           string `json:"@type"`,
	extra:           string `json:"@extra"`,
	chat_id:         i64 `json:"chat_id"`,
	forum_topic_id:  i32 `json:"forum_topic_id"`,
	from_message_id: i64 `json:"from_message_id"`,
	offset:          i32 `json:"offset"`,
	limit:           i32 `json:"limit"`,
}

GetChat :: struct {
	type_:   string `json:"@type"`,
	extra:   string `json:"@extra"`,
	chat_id: i64 `json:"chat_id"`,
}

GetSupergroup :: struct {
	type_:         string `json:"@type"`,
	extra:         string `json:"@extra"`,
	supergroup_id: i64 `json:"supergroup_id"`,
}

GetSupergroupFullInfo :: struct {
	type_:         string `json:"@type"`,
	extra:         string `json:"@extra"`,
	supergroup_id: i64 `json:"supergroup_id"`,
}

GetBasicGroup :: struct {
	type_:          string `json:"@type"`,
	extra:          string `json:"@extra"`,
	basic_group_id: i64 `json:"basic_group_id"`,
}

GetBasicGroupFullInfo :: struct {
	type_:          string `json:"@type"`,
	extra:          string `json:"@extra"`,
	basic_group_id: i64 `json:"basic_group_id"`,
}

GetUser :: struct {
	type_:   string `json:"@type"`,
	user_id: i64 `json:"user_id"`,
}

OpenChat :: struct {
	type_:   string `json:"@type"`,
	chat_id: i64 `json:"chat_id"`,
}

CloseChat :: struct {
	type_:   string `json:"@type"`,
	chat_id: i64 `json:"chat_id"`,
}

GetChatHistory :: struct {
	type_:           string `json:"@type"`,
	extra:           string `json:"@extra"`,
	chat_id:         i64 `json:"chat_id"`,
	from_message_id: i64 `json:"from_message_id"`,
	offset:          i32 `json:"offset"`,
	limit:           i32 `json:"limit"`,
	only_local:      bool `json:"only_local"`,
}

FormattedText :: struct {
	type_: string `json:"@type"`,
	text:  string `json:"text"`,
}

InputMessageText :: struct {
	type_: string `json:"@type"`,
	text:  FormattedText `json:"text"`,
}

InputMessageReplyTo :: struct {
	type_:             string `json:"@type"`,
	message_id:        i64 `json:"message_id"`,
	quote:             json.Value `json:"quote"`,
	checklist_task_id: i32 `json:"checklist_task_id"`,
}

SendMessage :: struct {
	type_:                 string `json:"@type"`,
	topic_id:              json.Value `json:"topic_id"`,
	chat_id:               i64 `json:"chat_id"`,
	input_message_content: InputMessageText `json:"input_message_content"`,
}

SendMessageWithReply :: struct {
	type_:                 string `json:"@type"`,
	topic_id:              json.Value `json:"topic_id"`,
	chat_id:               i64 `json:"chat_id"`,
	input_message_content: InputMessageText `json:"input_message_content"`,
	reply_to:              InputMessageReplyTo `json:"reply_to"`,
}

LogOut :: struct {
	type_: string `json:"@type"`,
}

Close :: struct {
	type_: string `json:"@type"`,
}

// ---------------------------------------------------------------------------
// Request builders
// ---------------------------------------------------------------------------

set_tdlib_parameters :: proc(
	api_id: i32,
	api_hash: string,
	db_dir: string,
	test_dc: bool,
) -> SetTdlibParameters {
	files_dir := fmt.tprintf("%s/files", db_dir)
	return SetTdlibParameters {
		type_ = "setTdlibParameters",
		use_test_dc = test_dc,
		api_id = api_id,
		api_hash = api_hash,
		database_directory = db_dir,
		files_directory = files_dir,
		use_file_database = true,
		use_message_database = true,
		use_chat_info_database = true,
		system_language_code = "en",
		device_model = "Desktop",
		system_version = "Linux",
		application_version = "0.1.0",
	}
}

set_authentication_phone_number :: proc(phone_number: string) -> SetAuthenticationPhoneNumber {
	return SetAuthenticationPhoneNumber {
		type_ = "setAuthenticationPhoneNumber",
		phone_number = phone_number,
	}
}

check_authentication_code :: proc(code: string) -> CheckAuthenticationCode {
	return CheckAuthenticationCode{type_ = "checkAuthenticationCode", code = code}
}

check_authentication_password :: proc(password: string) -> CheckAuthenticationPassword {
	return CheckAuthenticationPassword{type_ = "checkAuthenticationPassword", password = password}
}

request_qr_code_authentication :: proc() -> RequestQrCodeAuthentication {
	return RequestQrCodeAuthentication{type_ = "requestQrCodeAuthentication"}
}

get_chats :: proc(limit: i32 = 100) -> GetChats {
	return GetChats {
		type_ = "getChats",
		chat_list = ChatListMain{type_ = "chatListMain"},
		limit = limit,
	}
}

get_chats_for_folder :: proc(folder_id: i32, limit: i32 = 100) -> GetChatsFolder {
	return GetChatsFolder {
		type_ = "getChats",
		chat_list = ChatListFolder{type_ = "chatListFolder", chat_folder_id = folder_id},
		limit = limit,
	}
}

get_forum_topics :: proc(chat_id: i64, extra: string = "", limit: i32 = 100) -> GetForumTopics {
	return GetForumTopics {
		type_ = "getForumTopics",
		extra = extra,
		chat_id = chat_id,
		query = "",
		icon_custom_emoji_id = "0",
		exclude_open = false,
		exclude_closed = false,
		offset_date = 0,
		offset_message_id = 0,
		offset_forum_topic_id = 0,
		limit = limit,
	}
}

get_forum_topic_history :: proc(
	chat_id: i64,
	forum_topic_id: i32,
	limit: i32 = 50,
	from_message_id: i64 = 0,
	offset: i32 = 0,
	extra: string = "",
) -> GetForumTopicHistory {
	return GetForumTopicHistory {
		type_ = "getForumTopicHistory",
		extra = extra,
		chat_id = chat_id,
		forum_topic_id = forum_topic_id,
		from_message_id = from_message_id,
		offset = offset,
		limit = limit,
	}
}

message_topic_value :: proc(topic_id: i32) -> json.Value {
	if topic_id == 0 do return nil
	obj := make(json.Object, context.temp_allocator)
	obj["@type"] = json.String("messageTopicForum")
	obj["forum_topic_id"] = json.Integer(topic_id)
	return json.Value(obj)
}

get_chat :: proc(chat_id: i64, extra: string = "") -> GetChat {
	return GetChat{type_ = "getChat", extra = extra, chat_id = chat_id}
}

get_supergroup :: proc(supergroup_id: i64, extra: string = "") -> GetSupergroup {
	return GetSupergroup {
		type_ = "getSupergroup",
		extra = extra,
		supergroup_id = supergroup_id,
	}
}

get_supergroup_full_info :: proc(
	supergroup_id: i64,
	extra: string = "",
) -> GetSupergroupFullInfo {
	return GetSupergroupFullInfo {
		type_ = "getSupergroupFullInfo",
		extra = extra,
		supergroup_id = supergroup_id,
	}
}

get_basic_group :: proc(basic_group_id: i64, extra: string = "") -> GetBasicGroup {
	return GetBasicGroup {
		type_ = "getBasicGroup",
		extra = extra,
		basic_group_id = basic_group_id,
	}
}

get_basic_group_full_info :: proc(
	basic_group_id: i64,
	extra: string = "",
) -> GetBasicGroupFullInfo {
	return GetBasicGroupFullInfo {
		type_ = "getBasicGroupFullInfo",
		extra = extra,
		basic_group_id = basic_group_id,
	}
}

get_user :: proc(user_id: i64) -> GetUser {
	return GetUser{type_ = "getUser", user_id = user_id}
}

GetMe :: struct {
	type_: string `json:"@type"`,
	extra: string `json:"@extra"`,
}

get_me :: proc(extra: string = "") -> GetMe {
	return GetMe{type_ = "getMe", extra = extra}
}

open_chat :: proc(chat_id: i64) -> OpenChat {
	return OpenChat{type_ = "openChat", chat_id = chat_id}
}

get_chat_history :: proc(
	chat_id: i64,
	limit: i32 = 50,
	from_message_id: i64 = 0,
	offset: i32 = 0,
	extra: string = "",
	only_local: bool = false,
) -> GetChatHistory {
	return GetChatHistory {
		type_ = "getChatHistory",
		extra = extra,
		chat_id = chat_id,
		from_message_id = from_message_id,
		offset = offset,
		limit = limit,
		only_local = only_local,
	}
}

close_chat :: proc(chat_id: i64) -> CloseChat {
	return CloseChat{type_ = "closeChat", chat_id = chat_id}
}

send_message :: proc(chat_id: i64, text: string, topic_id: i32 = 0) -> SendMessage {
	return SendMessage {
		type_ = "sendMessage",
		topic_id = message_topic_value(topic_id),
		chat_id = chat_id,
		input_message_content = InputMessageText {
			type_ = "inputMessageText",
			text = FormattedText{type_ = "formattedText", text = text},
		},
	}
}

InputFileLocal :: struct {
	type_: string `json:"@type"`,
	path:  string `json:"path"`,
}

// inputDocument wraps the InputFile being uploaded; thumbnail omitted (null).
InputDocument :: struct {
	type_:                          string `json:"@type"`,
	document:                       InputFileLocal `json:"document"`,
	disable_content_type_detection: bool `json:"disable_content_type_detection"`,
}

// caption is omitted from JSON when text is empty, producing null per the spec.
InputMessageDocument :: struct {
	type_:    string `json:"@type"`,
	document: InputDocument `json:"document"`,
	caption:  FormattedText `json:"caption"`,
}

SendMessageDocument :: struct {
	type_:                 string `json:"@type"`,
	extra:                 string `json:"@extra"`,
	topic_id:              json.Value `json:"topic_id"`,
	chat_id:               i64 `json:"chat_id"`,
	input_message_content: InputMessageDocument `json:"input_message_content"`,
}

InputPhoto :: struct {
	type_: string `json:"@type"`,
	photo: InputFileLocal `json:"photo"`,
}

InputMessagePhoto :: struct {
	type_:    string `json:"@type"`,
	photo:    InputPhoto `json:"photo"`,
	caption:  FormattedText `json:"caption"`,
}

SendMessagePhoto :: struct {
	type_:                 string `json:"@type"`,
	extra:                 string `json:"@extra"`,
	topic_id:              json.Value `json:"topic_id"`,
	chat_id:               i64 `json:"chat_id"`,
	input_message_content: InputMessagePhoto `json:"input_message_content"`,
}

send_message_photo :: proc(
	chat_id: i64,
	path: string,
	caption: string,
	topic_id: i32 = 0,
) -> SendMessagePhoto {
	return SendMessagePhoto {
		type_ = "sendMessage",
		extra = "",
		topic_id = message_topic_value(topic_id),
		chat_id = chat_id,
		input_message_content = InputMessagePhoto {
			type_ = "inputMessagePhoto",
			photo = InputPhoto {
				type_ = "inputPhoto",
				photo = InputFileLocal{type_ = "inputFileLocal", path = path},
			},
			caption = FormattedText{type_ = "formattedText", text = caption},
		},
	}
}

SendMessagePhotoWithReply :: struct {
	type_:                 string `json:"@type"`,
	extra:                 string `json:"@extra"`,
	topic_id:              json.Value `json:"topic_id"`,
	chat_id:               i64 `json:"chat_id"`,
	input_message_content: InputMessagePhoto `json:"input_message_content"`,
	reply_to:              InputMessageReplyTo `json:"reply_to"`,
}

send_message_photo_with_reply :: proc(
	chat_id: i64,
	path: string,
	caption: string,
	reply_to_msg_id: i64,
	topic_id: i32 = 0,
) -> SendMessagePhotoWithReply {
	return SendMessagePhotoWithReply {
		type_ = "sendMessage",
		extra = "",
		topic_id = message_topic_value(topic_id),
		chat_id = chat_id,
		input_message_content = InputMessagePhoto {
			type_ = "inputMessagePhoto",
			photo = InputPhoto {
				type_ = "inputPhoto",
				photo = InputFileLocal{type_ = "inputFileLocal", path = path},
			},
			caption = FormattedText{type_ = "formattedText", text = caption},
		},
		reply_to = InputMessageReplyTo {
			type_ = "inputMessageReplyToMessage",
			message_id = reply_to_msg_id,
		},
	}
}

send_message_document :: proc(
	chat_id: i64,
	path: string,
	caption: string,
	topic_id: i32 = 0,
) -> SendMessageDocument {
	return SendMessageDocument {
		type_ = "sendMessage",
		extra = "",
		topic_id = message_topic_value(topic_id),
		chat_id = chat_id,
		input_message_content = InputMessageDocument {
			type_ = "inputMessageDocument",
			document = InputDocument {
				type_ = "inputDocument",
				document = InputFileLocal{type_ = "inputFileLocal", path = path},
				disable_content_type_detection = false,
			},
			caption = FormattedText{type_ = "formattedText", text = caption},
		},
	}
}

SendMessageDocumentWithReply :: struct {
	type_:                 string `json:"@type"`,
	extra:                 string `json:"@extra"`,
	topic_id:              json.Value `json:"topic_id"`,
	chat_id:               i64 `json:"chat_id"`,
	input_message_content: InputMessageDocument `json:"input_message_content"`,
	reply_to:              InputMessageReplyTo `json:"reply_to"`,
}

send_message_document_with_reply :: proc(
	chat_id: i64,
	path: string,
	caption: string,
	reply_to_msg_id: i64,
	topic_id: i32 = 0,
) -> SendMessageDocumentWithReply {
	return SendMessageDocumentWithReply {
		type_ = "sendMessage",
		extra = "",
		topic_id = message_topic_value(topic_id),
		chat_id = chat_id,
		input_message_content = InputMessageDocument {
			type_ = "inputMessageDocument",
			document = InputDocument {
				type_ = "inputDocument",
				document = InputFileLocal{type_ = "inputFileLocal", path = path},
				disable_content_type_detection = false,
			},
			caption = FormattedText{type_ = "formattedText", text = caption},
		},
		reply_to = InputMessageReplyTo {
			type_ = "inputMessageReplyToMessage",
			message_id = reply_to_msg_id,
		},
	}
}

send_message_with_reply :: proc(
	chat_id: i64,
	text: string,
	reply_to_msg_id: i64,
	topic_id: i32 = 0,
) -> SendMessageWithReply {
	return SendMessageWithReply {
		type_ = "sendMessage",
		topic_id = message_topic_value(topic_id),
		chat_id = chat_id,
		input_message_content = InputMessageText {
			type_ = "inputMessageText",
			text = FormattedText{type_ = "formattedText", text = text},
		},
		reply_to = InputMessageReplyTo {
			type_ = "inputMessageReplyToMessage",
			message_id = reply_to_msg_id,
			quote = nil,
			checklist_task_id = 0,
		},
	}
}

EditMessageText :: struct {
	type_:                 string `json:"@type"`,
	chat_id:               i64 `json:"chat_id"`,
	message_id:            i64 `json:"message_id"`,
	input_message_content: InputMessageText `json:"input_message_content"`,
}

DeleteMessages :: struct {
	type_:       string `json:"@type"`,
	chat_id:     i64 `json:"chat_id"`,
	message_ids: []i64 `json:"message_ids"`,
	revoke:      bool `json:"revoke"`,
}

DownloadFile :: struct {
	type_:    string `json:"@type"`,
	file_id:  i32 `json:"file_id"`,
	priority: i32 `json:"priority"`,
}

log_out :: proc() -> LogOut {
	return LogOut{type_ = "logOut"}
}

close :: proc() -> Close {
	return Close{type_ = "close"}
}

edit_message_text :: proc(chat_id: i64, message_id: i64, text: string) -> EditMessageText {
	return EditMessageText {
		type_ = "editMessageText",
		chat_id = chat_id,
		message_id = message_id,
		input_message_content = InputMessageText {
			type_ = "inputMessageText",
			text = FormattedText{type_ = "formattedText", text = text},
		},
	}
}

delete_messages :: proc(chat_id: i64, message_ids: []i64, revoke: bool) -> DeleteMessages {
	return DeleteMessages {
		type_ = "deleteMessages",
		chat_id = chat_id,
		message_ids = message_ids,
		revoke = revoke,
	}
}

download_file :: proc(file_id: i32, priority: i32 = 1) -> DownloadFile {
	return DownloadFile{type_ = "downloadFile", file_id = file_id, priority = priority}
}

ViewMessages :: struct {
	type_:       string `json:"@type"`,
	chat_id:     i64 `json:"chat_id`,
	message_ids: []i64 `json:"message_ids"`,
	force_read:  bool `json:"force_read"`,
}

view_messages :: proc(chat_id: i64, message_ids: []i64, force_read: bool = false) -> ViewMessages {
	return ViewMessages {
		type_ = "viewMessages",
		chat_id = chat_id,
		message_ids = message_ids,
		force_read = force_read,
	}
}

ReadAllChatMentions :: struct {
	type_:   string `json:"@type"`,
	chat_id: i64 `json:"chat_id"`,
}

read_all_chat_mentions :: proc(chat_id: i64) -> ReadAllChatMentions {
	return ReadAllChatMentions{type_ = "readAllChatMentions", chat_id = chat_id}
}

ForwardMessages :: struct {
	type_:        string `json:"@type"`,
	extra:        string `json:"@extra"`,
	topic_id:     json.Value `json:"topic_id"`,
	chat_id:      i64 `json:"chat_id"`,
	from_chat_id: i64 `json:"from_chat_id"`,
	message_ids:  []i64 `json:"message_ids"`,
	send_copy:    bool `json:"send_copy"`,
}

forward_messages :: proc(
	chat_id: i64,
	from_chat_id: i64,
	ids: []i64,
	topic_id: i32 = 0,
) -> ForwardMessages {
	cloned := make([]i64, len(ids), context.temp_allocator)
	copy(cloned, ids)
	return ForwardMessages {
		type_ = "forwardMessages",
		extra = "",
		topic_id = message_topic_value(topic_id),
		chat_id = chat_id,
		from_chat_id = from_chat_id,
		message_ids = cloned,
		send_copy = false,
	}
}

GetMessage :: struct {
	type_:      string `json:"@type"`,
	extra:      string `json:"@extra"`,
	chat_id:    i64 `json:"chat_id"`,
	message_id: i64 `json:"message_id"`,
}

get_message :: proc(chat_id: i64, message_id: i64, extra: string = "") -> GetMessage {
	return GetMessage {
		type_ = "getMessage",
		extra = extra,
		chat_id = chat_id,
		message_id = message_id,
	}
}

SearchMessagesFilterEmpty :: struct {
	type_: string `json:"@type"`,
}

SearchChatMessages :: struct {
	type_:           string `json:"@type"`,
	extra:           string `json:"@extra"`,
	topic_id:        json.Value `json:"topic_id"`,
	chat_id:         i64 `json:"chat_id"`,
	query:           string `json:"query"`,
	from_message_id: i64 `json:"from_message_id"`,
	offset:          i32 `json:"offset"`,
	limit:           i32 `json:"limit"`,
	filter:          SearchMessagesFilterEmpty `json:"filter"`,
}

search_chat_messages :: proc(
	chat_id: i64,
	query: string,
	extra: string,
	topic_id: i32 = 0,
) -> SearchChatMessages {
	return SearchChatMessages {
		type_ = "searchChatMessages",
		extra = extra,
		topic_id = message_topic_value(topic_id),
		chat_id = chat_id,
		query = query,
		from_message_id = 0,
		offset = 0,
		limit = 100,
		filter = SearchMessagesFilterEmpty{type_ = "searchMessagesFilterEmpty"},
	}
}
