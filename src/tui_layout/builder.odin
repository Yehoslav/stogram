package tui_layout

import "core:fmt"

import nc "../notcurses"

init :: proc(ctx: ^Context) {
	ctx.node_count = 0
	ctx.stack_top = 0
	ctx.scissor.count = 0
	ctx.command_count = 0
	ctx.graphic_plane_count = 0
}

begin_frame :: proc(ctx: ^Context, screen_rect: Rect) {
	ctx.node_count = 0
	ctx.stack_top = 0
	ctx.scissor.count = 0
	ctx.root_rect = screen_rect
	ctx.command_count = 0
	ctx.graphic_plane_count = 0

	idx := ctx.node_count
	ctx.nodes[idx] = UI_Node {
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

end_frame :: proc(ctx: ^Context) {
	ctx.stack_top = 0
}

// Destroys and clears graphic planes produced by Render_Graphic commands in the
// previous frame. Call at the start of the draw pass, before begin_frame.
destroy_graphic_planes :: proc(ctx: ^Context) {
	for i in 0 ..< ctx.graphic_plane_count {
		if ctx.graphic_planes[i] != nil {
			nc.plane_destroy(ctx.graphic_planes[i])
		}
	}
	ctx.graphic_plane_count = 0
}

@(private)
push_node :: proc(ctx: ^Context, id: UI_ID, is_group: bool, axis: Axis, size: Pane_Size) -> int {
	if ctx.node_count >= MAX_NODES {
		return -1
	}
	idx := ctx.node_count
	ctx.nodes[idx] = UI_Node {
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

begin_box :: proc(ctx: ^Context, seed: string, axis: Axis, size: Pane_Size) -> bool {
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

end_box :: proc(ctx: ^Context) {
	if ctx.stack_top > 1 {
		ctx.stack_top -= 1
	}
}

leaf :: proc(ctx: ^Context, seed: string, size: Pane_Size) -> UI_ID {
	if ctx.stack_top == 0 {return UI_ID(0)}
	parent_idx := ctx.stack[ctx.stack_top - 1]
	parent_id := ctx.nodes[parent_idx].id
	id := ui_id(seed, parent_id)

	push_node(ctx, id, false, .Horizontal, size)
	return id
}

text :: proc(
	ctx: ^Context,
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
	ctx: ^Context,
	seed: string,
	anchor: Anchor,
	w, h: int,
	offset_x := 0,
	offset_y := 0,
) -> UI_ID {
	id := ui_id(seed, UI_ID(0))
	if ctx.node_count >= MAX_NODES {return UI_ID(0)}

	idx := ctx.node_count
	ctx.nodes[idx] = UI_Node {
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

begin_floating :: proc(ctx: ^Context, seed: string, anchor: Anchor, w, h: int, offset_x := 0, offset_y := 0) {
	id := ui_id(seed, UI_ID(0))
	if ctx.node_count >= MAX_NODES {return}

	idx := ctx.node_count
	ctx.nodes[idx] = UI_Node {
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

end_floating :: proc(ctx: ^Context) {
	if ctx.stack_top > 0 {
		ctx.stack_top -= 1
	}
}

text_lines :: proc(
	ctx: ^Context,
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

current_node :: proc(ctx: ^Context) -> ^UI_Node {
	if ctx.stack_top == 0 {return nil}
	return &ctx.nodes[ctx.stack[ctx.stack_top - 1]]
}

get_node_rect :: proc(ctx: ^Context, id: UI_ID) -> Rect {
	for i in 0 ..< ctx.node_count {
		if ctx.nodes[i].id == id {
			return ctx.nodes[i].calculated_rect
		}
	}
	return {}
}

// get_node_rect_by_path resolves a node's rect by walking the seed path from
// the root, e.g. {"messages", "msg_content"}. Returns {} if the node is absent.
get_node_rect_by_path :: proc(ctx: ^Context, path: []string) -> Rect {
	id := ui_id("root", UI_ID(0))
	for s in path {
		id = ui_id(s, id)
	}
	return get_node_rect(ctx, id)
}

// ── Render command emission ──

@(private)
emit_command :: proc(ctx: ^Context, c: Render_Command) {
	if ctx.command_count >= MAX_COMMANDS {return}
	ctx.commands[ctx.command_count] = c
	ctx.command_count += 1
}

emit_putstr :: proc(ctx: ^Context, rect: Rect, text: string, fg, bg: UI_Color, text_style := Text_Style{}) {
	emit_command(ctx, Render_Command{kind = .PutStr, rect = rect, text = text, fg = fg, bg = bg, text_style = text_style})
}

emit_fill :: proc(ctx: ^Context, rect: Rect, fg, bg: UI_Color, fill_char: rune = 0) {
	emit_command(ctx, Render_Command{kind = .Fill_Rect, rect = rect, fg = fg, bg = bg, fill_char = fill_char})
}

emit_border :: proc(ctx: ^Context, rect: Rect, fg, bg: UI_Color) {
	emit_command(ctx, Render_Command{kind = .Border, rect = rect, fg = fg, bg = bg})
}

emit_graphic :: proc(ctx: ^Context, rect: Rect, path: string) {
	emit_command(ctx, Render_Command{kind = .Render_Graphic, rect = rect, text = path})
}
