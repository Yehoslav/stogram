package tdlib

import "core:c"
import "core:encoding/json"
import "core:log"
import "core:mem"
import "core:strings"

Client :: distinct rawptr

create :: proc() -> Client {
	handle := _client_create()
	return Client(handle)
}

destroy :: proc(cl: Client) {
	_client_destroy(cl)
}

send :: proc(cl: Client, req: any) {
	if cl == nil do return
	data, err := json.marshal(req)
	if err != nil {
		log.errorf("tdlib send marshal: %v", err)
		return
	}
	defer delete(data)
	c_str := strings.clone_to_cstring(string(data))
	_client_send(cl, c_str)
	delete(c_str)
}

receive :: proc(cl: Client, timeout_secs: f64) -> (json.Value, bool) {
	return receive_owned(cl, timeout_secs, context.temp_allocator)
}

// receive_owned parses into the given allocator (caller owns the returned
// value and must free it with json.destroy_value(val, allocator)).
receive_owned :: proc(cl: Client, timeout_secs: f64, allocator: mem.Allocator) -> (json.Value, bool) {
	c_str := _client_receive(cl, c.double(timeout_secs))
	if c_str == nil {
		return nil, false
	}
	data := string(c_str)
	val: json.Value
	err: json.Error
	val, err = json.parse(transmute([]u8)data, allocator = allocator)
	if err != nil {
		log.errorf("tdlib receive parse: %v", err)
		return nil, false
	}
	return val, true
}

execute :: proc(cl: Client, req: any) -> (json.Value, bool) {
	data, marshal_err := json.marshal(req)
	if marshal_err != nil {
		log.errorf("tdlib execute marshal: %v", marshal_err)
		return nil, false
	}
	defer delete(data)
	req_cstr := strings.clone_to_cstring(string(data))
	defer delete(req_cstr)
	c_str := _client_execute(cl, req_cstr)
	if c_str == nil {
		return nil, false
	}
	val: json.Value
	err: json.Error
	val, err = json.parse(transmute([]u8)string(c_str), allocator = context.temp_allocator)
	if err != nil {
		log.errorf("tdlib execute parse: %v", err)
		return nil, false
	}
	return val, true
}

set_log_verbosity :: proc(level: int) {
	_set_log_verbosity(c.int(level))
}

set_log_file_path :: proc(path: string) {
	if len(path) == 0 {return}
	c_path := strings.clone_to_cstring(path)
	defer delete(c_path)
	_set_log_file_path(c_path)
}
