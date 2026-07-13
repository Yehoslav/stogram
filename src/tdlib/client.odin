package tdlib

import "core:c"
import "core:encoding/json"
import "core:log"
import "core:strings"

Client :: struct {
	handle: rawptr,
}

create :: proc() -> Client {
	handle := _client_create()
	return Client{handle = handle}
}

destroy :: proc(cl: ^Client) {
	_client_destroy(cl.handle)
}

send :: proc(cl: ^Client, req: any) {
	data, err := json.marshal(req)
	if err != nil {
		log.errorf("tdlib send marshal: %v", err)
		return
	}
	defer delete(data)
	c_str := strings.clone_to_cstring(string(data))
	_client_send(cl.handle, c_str)
	delete(c_str)
}

receive :: proc(cl: ^Client, timeout_secs: f64) -> (json.Value, bool) {
	c_str := _client_receive(cl.handle, c.double(timeout_secs))
	if c_str == nil {
		return nil, false
	}
	data := string(c_str)
	val: json.Value
	err: json.Error
	val, err = json.parse(transmute([]u8)data, allocator=context.temp_allocator)
	if err != nil {
		log.errorf("tdlib receive parse: %v", err)
		return nil, false
	}
	return val, true
}

execute :: proc(cl: ^Client, req: any) -> (json.Value, bool) {
	data, marshal_err := json.marshal(req)
	if marshal_err != nil {
		log.errorf("tdlib execute marshal: %v", marshal_err)
		return nil, false
	}
	defer delete(data)
	req_cstr := strings.clone_to_cstring(string(data))
	defer delete(req_cstr)
	c_str := _client_execute(cl.handle, req_cstr)
	if c_str == nil {
		return nil, false
	}
	val: json.Value
	err: json.Error
	val, err = json.parse(transmute([]u8)string(c_str), allocator=context.temp_allocator)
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
	_set_log_file_path(cstring(raw_data(path)))
}
