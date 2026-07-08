package tdlib

import "core:c"

foreign import lib "system:tdjson"

@(default_calling_convention = "c")
foreign lib {
	@(link_name = "td_json_client_create")
	_client_create :: proc() -> rawptr ---

	@(link_name = "td_json_client_send")
	_client_send :: proc(client: rawptr, query: cstring) ---

	@(link_name = "td_json_client_receive")
	_client_receive :: proc(client: rawptr, timeout: c.double) -> cstring ---

	@(link_name = "td_json_client_execute")
	_client_execute :: proc(client: rawptr, query: cstring) -> cstring ---

	@(link_name = "td_json_client_destroy")
	_client_destroy :: proc(client: rawptr) ---

	@(link_name = "td_set_log_verbosity_level")
	_set_log_verbosity :: proc(level: c.int) ---

	@(link_name = "td_set_log_file_path")
	_set_log_file_path :: proc(path: cstring) ---
}
