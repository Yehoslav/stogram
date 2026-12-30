package main

import "core:encoding/json"
import "core:fmt"
import "core:strings"

import "tdlib"

Chat_Folder :: struct {
	id:    i32,
	title: string,
}

find_folder :: proc(app: ^App, id: i32) -> ^Chat_Folder {
	for i in 0 ..< len(app.folders) {
		if app.folders[i].id == id {return &app.folders[i]}
	}
	return nil
}

active_folder_name :: proc(app: ^App) -> string {
	if app.active_folder_id == 0 {return ""}
	if f := find_folder(app, app.active_folder_id); f != nil {return f.title}
	return ""
}

chat_folder_name_from_json :: proc(obj: json.Object) -> string {
	if name_obj, ok := tdlib.get_object(obj, "name"); ok {
		if text_obj, ok := tdlib.get_object(name_obj, "text"); ok {
			if s, ok := tdlib.get_string(text_obj, "text"); ok {return s}
		}
		if s, ok := tdlib.get_string(name_obj, "text"); ok {return s}
	}
	if s, ok := tdlib.get_string(obj, "name"); ok {return s}
	return ""
}

update_chat_folders_from_json :: proc(app: ^App, obj: json.Object) {
	folders := make([dynamic]Chat_Folder)
	if arr, ok := tdlib.get_array(obj, "chat_folders"); ok {
		for val in arr {
			f_obj, obj_ok := val.(json.Object)
			if !obj_ok do continue
			id, id_ok := tdlib.get_int(f_obj, "id")
			if !id_ok || id == 0 do continue
			name := chat_folder_name_from_json(f_obj)
			append(&folders, Chat_Folder{id = i32(id), title = strings.clone(name)})
		}
	}
	for &f in &app.folders do delete(f.title)
	delete(app.folders)
	app.folders = folders
	if pos, ok := tdlib.get_int(obj, "main_chat_list_position"); ok {
		app.main_list_position = i32(pos)
	}

	if app.active_folder_id != 0 && find_folder(app, app.active_folder_id) == nil {
		app.active_folder_id = 0
	}
	rebuild_visible_chats(app)
}

// rebuild_visible_chats recollects the visible chat list for the active folder
// from each chat's stored per-list positions, then sorts it using the active
// list's order.
rebuild_visible_chats :: proc(app: ^App) {
	state := capture_chat_list_state(app)
	active_key := app.active_folder_id

	visible := make([dynamic]ChatInfo)
	hidden := make([dynamic]ChatInfo)

	for c in app.chats {
		chat := c
		if pos, ok := chat.positions[active_key]; ok {
			chat.order = pos.order
			chat.pinned = pos.pinned
			append(&visible, chat)
		} else if chat.folder_retained &&
		   chat.retained_folder_id == active_key &&
		   app.active_idx >= 0 &&
		   chat.id == app.active_chat {
			chat.order = chat.retained_order
			chat.pinned = chat.retained_pinned
			append(&visible, chat)
		} else {
			chat.order = 0
			chat.pinned = false
			append(&hidden, chat)
		}
	}
	for c in app.hidden_chats {
		chat := c
		if pos, ok := chat.positions[active_key]; ok {
			chat.order = pos.order
			chat.pinned = pos.pinned
			append(&visible, chat)
		} else if chat.folder_retained &&
		   chat.retained_folder_id == active_key &&
		   app.active_idx >= 0 &&
		   chat.id == app.active_chat {
			chat.order = chat.retained_order
			chat.pinned = chat.retained_pinned
			append(&visible, chat)
		} else {
			chat.order = 0
			chat.pinned = false
			append(&hidden, chat)
		}
	}

	delete(app.chats)
	delete(app.hidden_chats)
	app.chats = visible
	app.hidden_chats = hidden

	sort_chats(&app.chats)
	restore_chat_list_state(app, state)
	if app.active_idx < 0 && app.topics.chat_id != 0 {
		topics_clear(app)
	}
}

request_folder_chats :: proc(app: ^App, folder_id: i32) {
	if folder_id == 0 {
		tdlib.send(app.td, tdlib.get_chats(100))
	} else {
		tdlib.send(app.td, tdlib.get_chats_for_folder(folder_id, 100))
	}
}

switch_folder :: proc(app: ^App, folder_id: i32) {
	if folder_id == app.active_folder_id do return
	if folder_id != 0 && find_folder(app, folder_id) == nil do return

	// Folder retention only applies while staying in the same folder.
	for &chat in app.chats do chat.folder_retained = false
	for &chat in app.hidden_chats do chat.folder_retained = false

	app.active_folder_id = folder_id
	// Switching list invalidates the active chat if it is not in the new list.
	rebuild_visible_chats(app)
	request_folder_chats(app, folder_id)

	if folder_id == 0 {
		push_notification(app, "Folder: all chats")
	} else if f := find_folder(app, folder_id); f != nil {
		push_notification(app, fmt.aprintf("Folder: %s", f.title))
	}
}

folder_order_ids :: proc(app: ^App) -> [dynamic]i32 {
	result := make([dynamic]i32, 0, len(app.folders) + 1, context.temp_allocator)
	total := len(app.folders) + 1
	main_pos := clamp(int(app.main_list_position), 0, total - 1)
	fi := 0
	for i in 0 ..< total {
		if i == main_pos {
			append(&result, 0)
		} else if fi < len(app.folders) {
			append(&result, app.folders[fi].id)
			fi += 1
		}
	}
	return result
}

cycle_folder :: proc(app: ^App, delta: int) {
	ids := folder_order_ids(app)
	if len(ids) <= 1 do return
	cur := 0
	for id, i in ids {
		if id == app.active_folder_id {
			cur = i
			break
		}
	}
	n := len(ids)
	next := ((cur + delta) % n + n) % n
	switch_folder(app, ids[next])
}
