package main

import "core:c/libc"
import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:unicode/utf8"

// tdlib_data_dir returns the XDG-conformant location for the TDLib database
// (and files): $XDG_DATA_HOME/stogram, defaulting to ~/.local/share/stogram.
// TDLib requires the directory to exist (it does not create it).
tdlib_data_dir :: proc() -> string {
	buf: [4096]u8
	data_home := os.get_env_buf(buf[:], "XDG_DATA_HOME")
	if data_home == "" {
		home := os.get_env_buf(buf[:], "HOME")
		data_home, _ = filepath.join({home, ".local", "share"}, context.temp_allocator)
	}
	dir, _ := filepath.join({data_home, "stogram"}, context.temp_allocator)
	if !os.exists(dir) {
		os.make_directory_all(dir)
	}
	return dir
}

// log_dir returns the XDG-conformant directory for logs:
// $XDG_STATE_HOME/stogram, defaulting to ~/.local/state/stogram. It is created
// if missing and freed with context.temp_allocator.
log_dir :: proc() -> string {
	buf: [4096]u8
	state_home := os.get_env_buf(buf[:], "XDG_STATE_HOME")
	if state_home == "" {
		home := os.get_env_buf(buf[:], "HOME")
		state_home, _ = filepath.join({home, ".local", "state"}, context.temp_allocator)
	}
	dir, _ := filepath.join({state_home, "stogram"}, context.temp_allocator)
	if !os.exists(dir) {
		os.make_directory_all(dir)
	}
	return dir
}

NARROW_LAYOUT_WIDTH :: 80
CHAT_LIST_WIDTH :: 25
CHAT_INFO_WIDTH :: 34

is_narrow_layout :: proc(app: ^App) -> bool {
	return app.cached_root_width > 0 && app.cached_root_width < NARROW_LAYOUT_WIDTH
}

chat_list_reserved_width :: proc(app: ^App) -> int {
	return is_narrow_layout(app) ? 0 : CHAT_LIST_WIDTH
}

chat_info_reserved_width :: proc(app: ^App) -> int {
	return !is_narrow_layout(app) && app.show_chat_info ? CHAT_INFO_WIDTH : 0
}

string_visual_width :: proc(s: string) -> int {
	_, _, w := utf8.grapheme_count(s)
	return w
}

grapheme_truncate :: proc(s: string, max_vis_w: int) -> string {
	if max_vis_w < 1 || string_visual_width(s) <= max_vis_w {
		return s
	}
	graphemes, _, _, _ := utf8.decode_grapheme_clusters(s, true, context.temp_allocator)
	ng := len(graphemes)
	byte_pos := 0
	vis := 0
	for i := 0; i < ng; i += 1 {
		g := graphemes[i]
		if vis + g.width > max_vis_w - 1 {break}
		vis += g.width
		gb :=
			(graphemes[i + 1].byte_index - g.byte_index) if i + 1 < ng else (len(s) - g.byte_index)
		byte_pos += gb
	}
	return fmt.tprintf("%s…", s[:byte_pos])
}

// sort_chats orders chats as specified by TDLib's chatPosition: by the pair
// (order, chat id) in descending order. The sort is stable. Chats carrying a
// temporary_after_id are then moved directly beneath that anchor chat.
sort_chats :: proc(chats: ^[dynamic]ChatInfo) {
	n := len(chats)
	for i := 1; i < n; i += 1 {
		j := i
		for j > 0 {
			a := &chats[j]
			b := &chats[j - 1]
			before := a.order > b.order || (a.order == b.order && a.id > b.id)
			if !before {break}
			chats[j], chats[j - 1] = chats[j - 1], chats[j]
			j -= 1
		}
	}

	for {
		moved := false
		for i in 0 ..< len(chats) {
			anchor_id := chats[i].temporary_after_id
			if anchor_id == 0 do continue
			anchor_idx := -1
			for j in 0 ..< len(chats) {
				if j != i && chats[j].id == anchor_id {
					anchor_idx = j
					break
				}
			}
			if anchor_idx < 0 do continue
			// Guard against an anchor cycle (e.g. two chats temporarily
			// anchored to each other) so placement always terminates.
			cycle := false
			cur := anchor_id
			for _ in 0 ..< len(chats) {
				if cur == chats[i].id {
					cycle = true
					break
				}
				if cur == 0 do break
				next: i64 = 0
				found := false
				for chat in chats {
					if chat.id == cur {
						next = chat.temporary_after_id
						found = true
						break
					}
				}
				if !found do break
				cur = next
			}
			if cycle do continue
			target := anchor_idx + 1
			if i < anchor_idx do target -= 1
			if i == target do continue
			item := chats[i]
			ordered_remove(chats, i)
			inject_at(chats, target, item)
			moved = true
			break
		}
		if !moved do break
	}
}

wrap_text :: proc(
	text: string,
	max_w: int,
	allocator := context.temp_allocator,
) -> [dynamic]string {
	context.allocator = allocator
	lines := make([dynamic]string)
	if max_w < 1 {append(&lines, text); return lines}

	rest := text
	for {
		nl := strings.index_byte(rest, '\n')
		para: string
		if nl < 0 {
			para = rest
			rest = ""
		} else {
			para = rest[:nl]
			rest = rest[nl + 1:]
		}

		words: [dynamic]string
		ws := 0
		for i := 0; i <= len(para); i += 1 {
			if i == len(para) || para[i] == ' ' || para[i] == '\t' {
				if i > ws {append(&words, para[ws:i])}
				ws = i + 1
			}
		}

		if len(words) == 0 {
			append(&lines, "")
			if len(rest) == 0 {break}
			continue
		}

		acc: [dynamic]string
		acc_rw := 0

		for wi := 0; wi < len(words); wi += 1 {
			wrd := words[wi]
			w_vis_w := string_visual_width(wrd)
			need := w_vis_w
			if acc_rw > 0 {need += 1}

			if acc_rw + need > max_w && acc_rw > 0 {
				append(&lines, strings.join(acc[:], ""))
				clear(&acc)
				acc_rw = 0
			}

			if acc_rw > 0 {append(&acc, " ")}
			append(&acc, wrd)
			acc_rw += need
		}

		if len(acc) > 0 {
			append(&lines, strings.join(acc[:], ""))
		}

		if len(rest) == 0 {break}
	}
	return lines
}

same_group :: proc(a, b: ^MessageInfo) -> bool {
	GROUP_SECS :: 300
	if a.sender_id != b.sender_id {return false}
	if a.topic_id != b.topic_id {return false}
	if a.forwarded || b.forwarded {return false}
	diff := a.date - b.date
	if diff < 0 {diff = -diff}
	return diff <= GROUP_SECS
}

get_sender_name :: proc(app: ^App, msg: ^MessageInfo) -> string {
	if msg.outgoing {return "You"}
	if msg.sender_is_user {
		if msg.sender_id in app.users {
			return app.users[msg.sender_id].display_name
		}
		return fmt.tprintf("User%d", msg.sender_id)
	}
	if c := find_chat_anywhere(app, msg.sender_id); c != nil {return c.title}
	return fmt.tprintf("Chat%d", msg.sender_id)
}

forward_source_label :: proc(app: ^App, msg: ^MessageInfo) -> string {
	name := msg.forward_from_name
	if msg.forward_from_chat_id != 0 {
		if c := find_chat_anywhere(app, msg.forward_from_chat_id); c != nil && c.title != "" {
			name = c.title
		}
	} else if msg.forward_from_user_id != 0 {
		if user, ok := app.users[msg.forward_from_user_id]; ok && user.display_name != "" {
			name = user.display_name
		}
	}
	if name == "" do name = "Unknown"
	if msg.forward_from_user_id != 0 {
		if user, ok := app.users[msg.forward_from_user_id]; ok && user.username != "" {
			return fmt.tprintf("%s (@%s)", name, user.username)
		}
	}
	if msg.forward_author != "" {
		return fmt.tprintf("%s · %s", name, msg.forward_author)
	}
	return name
}

get_cursor_idx :: proc(ci: ^ChatInfo) -> int {
	if ci.msg_cursor_id == 0 || count(&ci.messages) == 0 {
		return 0
	}
	for i in 0 ..< count(&ci.messages) {
		if get(&ci.messages, i).id == ci.msg_cursor_id do return i
	}
	return 0
}

find_msg_by_id :: proc(msgs: ^Msg_Window(MessageInfo), id: i64) -> ^MessageInfo {
	for i in 0 ..< count(msgs) {
		if get(msgs, i).id == id {return get(msgs, i)}
	}
	return nil
}

find_chat_by_id :: proc(chats: [dynamic]ChatInfo, id: i64) -> ^ChatInfo {
	for i in 0 ..< len(chats) {
		if chats[i].id == id {return &chats[i]}
	}
	return nil
}


// TODO: Check the logs to see if clamping the strings is needed.
update_sb :: proc(sb: ^strings.Builder, fmt_str: string, args: ..any, loc := #caller_location) {
	strings.builder_reset(sb)
	old_cap := cap(sb.buf)
	fmt.sbprintf(sb, fmt_str, ..args)
	if cap(sb.buf) > old_cap && old_cap > 0 {
		log.warnf(
			"sb grew: %d → %d at %s:%d (format: %s)",
			old_cap,
			cap(sb.buf),
			loc.file_path,
			loc.line,
			fmt_str,
		)
	}
}

write_sb :: proc(sb: ^strings.Builder, s: string, loc := #caller_location) {
	strings.builder_reset(sb)
	old_cap := cap(sb.buf)
	strings.write_string(sb, s)
	if cap(sb.buf) > old_cap && old_cap > 0 {
		log.warnf(
			"sb grew: %d → %d at %s:%d (text: %s)",
			old_cap,
			cap(sb.buf),
			loc.file_path,
			loc.line,
			s,
		)
	}
}

format_time :: proc(unix_ts: i64) -> string {
	ts := libc.time_t(unix_ts)
	tm := libc.localtime(&ts)
	return fmt.tprintf("%02d:%02d", tm.tm_hour, tm.tm_min)
}

format_datetime_short :: proc(unix_ts: i64) -> string {
	ts := libc.time_t(unix_ts)
	tm := libc.localtime(&ts)
	return fmt.tprintf(
		"%04d-%02d-%02d %02d:%02d",
		tm.tm_year + 1900,
		tm.tm_mon + 1,
		tm.tm_mday,
		tm.tm_hour,
		tm.tm_min,
	)
}

print_message_infos :: proc(label: string, msgs: []MessageInfo) {
	fmt.printfln(label)
	for m, i in msgs {
		fmt.printf("%v MSG(%v)", i, m.id)
		fmt.println()
	}
}
