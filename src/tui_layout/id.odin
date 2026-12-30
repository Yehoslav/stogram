package tui_layout

@(private)
fnv1a_64 :: proc(data: string, seed: u64) -> u64 {
	hash := seed
	for i in 0 ..< len(data) {
		hash ~= u64(data[i])
		hash *= 0x100000001b3
	}
	return hash
}

ui_id :: proc(seed: string, parent: UI_ID) -> UI_ID {
	return UI_ID(fnv1a_64(seed, u64(parent) + 0xcbf29ce484222325))
}

// ui_id_i64 hashes an integer id directly (no formatting/parsing string
// allocation per frame) under the given tag and parent id.
ui_id_i64 :: proc(tag: string, value: i64, parent: UI_ID) -> UI_ID {
	hash := fnv1a_64(tag, u64(parent) + 0xcbf29ce484222325)
	v := u64(value)
	for i in 0 ..< 8 {
		hash ~= (v >> u64(i * 8)) & 0xff
		hash *= 0x100000001b3
	}
	return UI_ID(hash)
}

ui_id_index :: proc(ctx: ^Context, id: UI_ID) -> int {
	for i in 0 ..< len(ctx.nodes) {
		if ctx.nodes[i].id == id {
			return i
		}
	}
	return -1
}
