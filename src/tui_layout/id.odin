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

ui_id_index :: proc(ctx: ^Context, id: UI_ID) -> int {
	for i in 0 ..< ctx.node_count {
		if ctx.nodes[i].id == id {
			return i
		}
	}
	return -1
}
