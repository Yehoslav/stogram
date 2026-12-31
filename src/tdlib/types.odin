#+feature dynamic-literals

package tdlib

import "core:encoding/json"
import "core:strconv"

// ---------------------------------------------------------------------------
// JSON helpers
// ---------------------------------------------------------------------------

get_type :: proc(obj: json.Object) -> (string, bool) {
	val, found := obj["@type"]
	if !found {return "", false}
	s, is_str := val.(json.String)
	return string(s), is_str
}

get_string :: proc(obj: json.Object, key: string) -> (string, bool) {
	val, found := obj[key]
	if !found {return "", false}
	s, is_str := val.(json.String)
	return string(s), is_str
}

get_int :: proc(obj: json.Object, key: string) -> (i64, bool) {
	val, found := obj[key]
	if !found {return 0, false}
	#partial switch v in val {
	case json.Integer:
		return i64(v), true
	case json.Float:
		return i64(v), true
	case json.String:
		// TDLib JSON serializes int64 fields as JSON strings.
		s := string(v)
		if n, ok := strconv.parse_i64(s); ok {return n, true}
		if f, ok := strconv.parse_f64(s); ok {return i64(f), true}
	}
	return 0, false
}

get_double :: proc(obj: json.Object, key: string) -> (f64, bool) {
	val, found := obj[key]
	if !found {return 0, false}
	#partial switch v in val {
	case json.Float:
		return f64(v), true
	case json.Integer:
		return f64(v), true
	}
	return 0, false
}

get_bool :: proc(obj: json.Object, key: string) -> (bool, bool) {
	val, found := obj[key]
	if !found {return false, false}
	b, ok := val.(json.Boolean)
	return bool(b), ok
}

get_object :: proc(obj: json.Object, key: string) -> (json.Object, bool) {
	val, found := obj[key]
	if !found {return nil, false}
	o, ok := val.(json.Object)
	return o, ok
}

get_array :: proc(obj: json.Object, key: string) -> (json.Array, bool) {
	val, found := obj[key]
	if !found {return nil, false}
	a, ok := val.(json.Array)
	return a, ok
}

// ---------------------------------------------------------------------------
// Auth-specific types
// ---------------------------------------------------------------------------

AuthState :: enum {
	WaitTdlibParameters,
	WaitPhoneNumber,
	WaitEmailAddress,
	WaitEmailCode,
	WaitCode,
	WaitOtherDeviceConfirmation,
	WaitRegistration,
	WaitPassword,
	Ready,
	LoggingOut,
	Closing,
	Closed,
}

@(private)
auth_state_map := map[string]AuthState {
	"authorizationStateWaitTdlibParameters"         = .WaitTdlibParameters,
	"authorizationStateWaitPhoneNumber"             = .WaitPhoneNumber,
	"authorizationStateWaitEmailAddress"            = .WaitEmailAddress,
	"authorizationStateWaitEmailCode"               = .WaitEmailCode,
	"authorizationStateWaitCode"                    = .WaitCode,
	"authorizationStateWaitOtherDeviceConfirmation" = .WaitOtherDeviceConfirmation,
	"authorizationStateWaitRegistration"            = .WaitRegistration,
	"authorizationStateWaitPassword"                = .WaitPassword,
	"authorizationStateReady"                       = .Ready,
	"authorizationStateLoggingOut"                  = .LoggingOut,
	"authorizationStateClosing"                     = .Closing,
	"authorizationStateClosed"                      = .Closed,
}

parse_auth_state :: proc(raw: json.Object) -> (AuthState, bool) {
	type, found := get_type(raw)
	if !found {return {}, false}
	state, mapped := auth_state_map[type]
	return state, mapped
}

// ---------------------------------------------------------------------------
// Connection state
// ---------------------------------------------------------------------------

ConnectionState :: enum {
	WaitingForNetwork,
	ConnectingToProxy,
	Connecting,
	Updating,
	Ready,
	Unknown,
}

@(private)
conn_state_map := map[string]ConnectionState {
	"connectionStateWaitingForNetwork" = .WaitingForNetwork,
	"connectionStateConnectingToProxy" = .ConnectingToProxy,
	"connectionStateConnecting"        = .Connecting,
	"connectionStateUpdating"          = .Updating,
	"connectionStateReady"             = .Ready,
}

parse_connection_state :: proc(raw: json.Object) -> (ConnectionState, bool) {
	type, found := get_type(raw)
	if !found {return .Unknown, false}
	state, mapped := conn_state_map[type]
	return state, mapped
}

// ---------------------------------------------------------------------------
// Update types (for dispatch)
// ---------------------------------------------------------------------------

Update :: enum {
	AuthorizationState,
	NewChat,
	NewMessage,
	ChatLastMessage,
	ChatPosition,
	ChatAddedToList,
	ChatRemovedFromList,
	ChatReadInbox,
	ChatReadOutbox,
	ChatUnreadMentionCount,
	ChatUnreadReactionCount,
	ChatAction,
	MessageSendSucceeded,
	MessageSendFailed,
	MessageContent,
	MessageInteractionInfo,
	MessageMentionRead,
	DeleteMessages,
	ConnectionState,
	File,
	User,
	UserStatus,
	Supergroup,
	SupergroupFullInfo,
	BasicGroup,
	BasicGroupFullInfo,
	UnreadMessageCount,
	ChatFolders,
	ForumTopicInfo,
	ForumTopic,
	Other,
}

parse_update_type :: proc(raw: json.Object) -> Update {
	type, found := get_type(raw)
	if !found {return .Other}

	switch type {
	case "updateAuthorizationState":
		return .AuthorizationState
	case "updateNewChat":
		return .NewChat
	case "updateNewMessage":
		return .NewMessage
	case "updateChatLastMessage":
		return .ChatLastMessage
	case "updateChatPosition":
		return .ChatPosition
	case "updateChatAddedToList":
		return .ChatAddedToList
	case "updateChatRemovedFromList":
		return .ChatRemovedFromList
	case "updateChatReadInbox":
		return .ChatReadInbox
	case "updateChatReadOutbox":
		return .ChatReadOutbox
	case "updateChatUnreadMentionCount":
		return .ChatUnreadMentionCount
	case "updateChatUnreadReactionCount":
		return .ChatUnreadReactionCount
	case "updateMessageSendSucceeded":
		return .MessageSendSucceeded
	case "updateMessageSendFailed":
		return .MessageSendFailed
	case "updateMessageContent":
		return .MessageContent
	case "updateMessageInteractionInfo":
		return .MessageInteractionInfo
	case "updateMessageMentionRead":
		return .MessageMentionRead
	case "updateDeleteMessages":
		return .DeleteMessages
	case "updateConnectionState":
		return .ConnectionState
	case "updateFile":
		return .File
	case "updateUser":
		return .User
	case "updateUserStatus":
		return .UserStatus
	case "updateSupergroup":
		return .Supergroup
	case "updateSupergroupFullInfo":
		return .SupergroupFullInfo
	case "updateBasicGroup":
		return .BasicGroup
	case "updateBasicGroupFullInfo":
		return .BasicGroupFullInfo
	case "updateUnreadMessageCount":
		return .UnreadMessageCount
	case "updateChatFolders":
		return .ChatFolders
	case "updateForumTopicInfo":
		return .ForumTopicInfo
	case "updateForumTopic":
		return .ForumTopic
	}
	return .Other
}

// ---------------------------------------------------------------------------
// Error type
// ---------------------------------------------------------------------------

is_error :: proc(raw: json.Object) -> bool {
	type, ok := get_type(raw)
	return ok && type == "error"
}

get_error_code :: proc(raw: json.Object) -> (i64, bool) {
	return get_int(raw, "code")
}

get_error_message :: proc(raw: json.Object) -> (string, bool) {
	return get_string(raw, "message")
}
