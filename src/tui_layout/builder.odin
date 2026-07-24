package tui_layout

import "core:fmt"

init :: proc(ctx: ^Context($T)) {
	ctx.node_count = 0
	ctx.stack_top = 0
	ctx.scissor.count = 0
}

begin_frame :: proc(ctx: ^Context($T), screen_rect: Rect) {
	ctx.node_count = 0
	ctx.stack_top = 0
	ctx.scissor.count = 0
	ctx.root_rect = screen_rect

	idx := ctx.node_count
	ctx.nodes[idx] = UI_Node(T) {
		id           = ui_id("root", UI_ID(0)),
		is_group     = true,
		group_axis   = .Vertical,
		parent       = -1,
		first_child  = -1,
		next_sibling = -1,
	}
	ctx.node_count += 1
	ctx.stack[ctx.stack_top] = idx
	ctx.stack_top += 1
}

end_frame :: proc(ctx: ^Context($T)) {
	ctx.stack_top = 0
}

@(private)
push_node :: proc(ctx: ^Context($T), id: UI_ID, is_group: bool, axis: Axis, size: Pane_Size) -> int {
	if ctx.node_count >= MAX_NODES {
		return -1
	}
	idx := ctx.node_count
	ctx.nodes[idx] = UI_Node(T) {
		id           = id,
		is_group     = is_group,
		group_axis   = axis,
		size         = size,
		parent       = -1,
		first_child  = -1,
		next_sibling = -1,
	}
	ctx.node_count += 1

	if ctx.stack_top > 0 {
		parent_idx := ctx.stack[ctx.stack_top - 1]
		ctx.nodes[idx].parent = parent_idx
		p := &ctx.nodes[parent_idx]
		if p.first_child == -1 {
			p.first_child = idx
		} else {
			sib := p.first_child
			for ctx.nodes[sib].next_sibling != -1 {
				sib = ctx.nodes[sib].next_sibling
			}
			ctx.nodes[sib].next_sibling = idx
		}
	}
	return idx
}

begin_box :: proc(ctx: ^Context($T), seed: string, axis: Axis, size: Pane_Size) -> bool {
	if ctx.stack_top == 0 do return false
	parent_idx := ctx.stack[ctx.stack_top - 1]
	parent_id := ctx.nodes[parent_idx].id
	id := ui_id(seed, parent_id)

	idx := push_node(ctx, id, true, axis, size)
	if idx < 0 do return false

	ctx.stack[ctx.stack_top] = idx
	ctx.stack_top += 1
	return true
}

end_box :: proc(ctx: ^Context($T)) {
	if ctx.stack_top > 1 {
		ctx.stack_top -= 1
	}
}

leaf :: proc(ctx: ^Context($T), seed: string, size: Pane_Size) -> UI_ID {
	if ctx.stack_top == 0 {return UI_ID(0)}
	parent_idx := ctx.stack[ctx.stack_top - 1]
	parent_id := ctx.nodes[parent_idx].id
	id := ui_id(seed, parent_id)

	push_node(ctx, id, false, .Horizontal, size)
	return id
}

text :: proc(
	ctx: ^Context($T),
	seed: string,
	size: Pane_Size,
	content: string,
	fg := UI_Color{},
	bg := UI_Color{},
	text_style := Text_Style{},
) -> UI_ID {
	id := leaf(ctx, seed, size)
	node := &ctx.nodes[ctx.node_count - 1]
	node.style.text = content
	node.style.fg = fg
	node.style.bg = bg
	node.style.text_style = text_style
	return id
}

floating :: proc(
	ctx: ^Context($T),
	seed: string,
	anchor: Anchor,
	w, h: int,
	offset_x := 0,
	offset_y := 0,
) -> UI_ID {
	id := ui_id(seed, UI_ID(0))
	if ctx.node_count >= MAX_NODES {return UI_ID(0)}

	idx := ctx.node_count
	ctx.nodes[idx] = UI_Node(T) {
		id           = id,
		is_group     = false,
		is_floating  = true,
		anchor       = anchor,
		float_w      = w,
		float_h      = h,
		offset_x     = offset_x,
		offset_y     = offset_y,
		parent       = -1,
		first_child  = -1,
		next_sibling = -1,
	}
	ctx.node_count += 1
	return id
}

begin_floating :: proc(ctx: ^Context($T), seed: string, anchor: Anchor, w, h: int, offset_x := 0, offset_y := 0) {
	id := ui_id(seed, UI_ID(0))
	if ctx.node_count >= MAX_NODES {return}

	idx := ctx.node_count
	ctx.nodes[idx] = UI_Node(T) {
		id           = id,
		is_group     = true,
		group_axis   = .Vertical,
		is_floating  = true,
		anchor       = anchor,
		float_w      = w,
		float_h      = h,
		offset_x     = offset_x,
		offset_y     = offset_y,
		parent       = -1,
		first_child  = -1,
		next_sibling = -1,
	}
	ctx.node_count += 1

	ctx.stack[ctx.stack_top] = idx
	ctx.stack_top += 1
}

end_floating :: proc(ctx: ^Context($T)) {
	if ctx.stack_top > 0 {
		ctx.stack_top -= 1
	}
}

text_lines :: proc(
	ctx: ^Context($T),
	seed: string,
	lines: []string,
	fg := UI_Color{},
	bg := UI_Color{},
	text_style := Text_Style{},
) {
	for line, i in lines {
		line_seed := fmt.tprintf("%s_%d", seed, i)
		text(ctx, line_seed, fixed_h(1), line, fg, bg, text_style)
	}
}

current_node :: proc(ctx: ^Context($T)) -> ^UI_Node(T) {
	if ctx.stack_top == 0 {return nil}
	return &ctx.nodes[ctx.stack[ctx.stack_top - 1]]
}

get_node_rect :: proc(ctx: ^Context($T), id: UI_ID) -> Rect {
	for i in 0 ..< ctx.node_count {
		if ctx.nodes[i].id == id {
			return ctx.nodes[i].calculated_rect
		}
	}
	return {}
}

get_node_rect_by_seed :: proc(ctx: ^Context($T), seed: string, parent_rect: Rect) -> Rect {
	parent_id := ui_id("root", UI_ID(0))
	for i in 0 ..< ctx.node_count {
		if ctx.nodes[i].calculated_rect == parent_rect && ctx.nodes[i].is_group {
			parent_id = ctx.nodes[i].id
			break
		}
	}
	id := ui_id(seed, parent_id)
	return get_node_rect(ctx, id)
}
