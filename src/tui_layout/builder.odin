package tui_layout

import "core:fmt"
import "core:log"

import nc "../notcurses"

// Debug-only duplicate sibling id check. Set TUI_DUP_ID_CHECK=false to disable
// even in debug builds.
TUI_DUP_ID_CHECK :: #config(TUI_DUP_ID_CHECK, true)

init :: proc(ctx: ^Context) {
	clear(&ctx.nodes)
	clear(&_ctx_stack)
	clear(&_ctx_commands)
	clear(&_ctx_graphic_planes)
}

destroy :: proc(ctx: ^Context) {
	destroy_graphic_planes(ctx)
	delete(_ctx_graphic_planes)
	_ctx_graphic_planes = nil
	delete(_ctx_stack)
	_ctx_stack = nil
	delete(_ctx_commands)
	_ctx_commands = nil
	delete(ctx.nodes)
	ctx.nodes = nil
	delete(ctx.layout_cache)
	ctx.layout_cache = nil
}

begin_frame :: proc(ctx: ^Context, screen_rect: Rect) {
	clear(&ctx.nodes)
	clear(&_ctx_stack)
	clear(&_ctx_commands)
	_ctx_root_rect = screen_rect
	ctx.overlay_start = -1

	append(
		&ctx.nodes,
		UI_Node {
			id = ui_id("root", UI_ID(0)),
			is_group = true,
			group_axis = .Vertical,
			parent = -1,
			first_child = -1,
			last_child = -1,
			next_sibling = -1,
		},
	)
	append(&_ctx_stack, 0)
}

end_frame :: proc(ctx: ^Context) {
	clear(&_ctx_stack)
}

// query_rect returns the previous frame's calculated_rect for a node by ID.
// Returns false on the first frame (no cache yet) or if the ID was never seen.
query_rect :: proc(ctx: ^Context, id: UI_ID) -> (Rect, bool) {
	if r, ok := ctx.layout_cache[id]; ok {
		return r, true
	}
	return {}, false
}

// Destroys and clears all cached graphic/overlay planes. Called on app
// shutdown and before a full refresh/resize (which invalidates the physical
// screen contents, including sixel pixels).
destroy_graphic_planes :: proc(ctx: ^Context) {
	for i in 0 ..< len(_ctx_graphic_planes) {
		free_graphic_entry(&_ctx_graphic_planes[i])
	}
	clear(&_ctx_graphic_planes)
	if _ctx_overlay_plane != nil {
		nc.plane_destroy(_ctx_overlay_plane)
		_ctx_overlay_plane = nil
	}
}

@(private)
free_graphic_entry :: proc(entry: ^Graphic_Cache_Entry) {
	if entry.plane != nil {
		nc.plane_destroy(entry.plane)
	}
	if len(entry.path) > 0 {
		delete(entry.path)
	}
	entry^ = {}
}

@(private)
push_node :: proc(ctx: ^Context, id: UI_ID, is_group: bool, axis: Axis, size: Pane_Size) -> int {
	idx := len(ctx.nodes)
	append(
		&ctx.nodes,
		UI_Node {
			id = id,
			is_group = is_group,
			group_axis = axis,
			size = size,
			parent = -1,
			first_child = -1,
			last_child = -1,
			next_sibling = -1,
		},
	)

	if len(_ctx_stack) > 0 {
		parent_idx := _ctx_stack[len(_ctx_stack) - 1]
		ctx.nodes[idx].parent = parent_idx
		p := &ctx.nodes[parent_idx]
		if p.first_child == -1 {
			p.first_child = idx
			p.last_child = idx
		} else {
			when ODIN_DEBUG && TUI_DUP_ID_CHECK {
				sib := p.first_child
				for sib != -1 {
					if ctx.nodes[sib].id == id {
						log.warnf(
							"duplicate sibling UI_ID %v under parent %v (seed/index %d)",
							id,
							p.id,
							idx,
						)
						break
					}
					sib = ctx.nodes[sib].next_sibling
				}
			}
			ctx.nodes[p.last_child].next_sibling = idx
			p.last_child = idx
		}
	}
	return idx
}

@(require_results, deferred_none = end_box)
begin_box :: proc(
	ctx: ^Context,
	seed: string,
	axis: Axis,
	size: Pane_Size,
	opts := Box_Options{},
) -> bool {
	if len(_ctx_stack) == 0 do return false
	parent_idx := _ctx_stack[len(_ctx_stack) - 1]
	parent_id := ctx.nodes[parent_idx].id
	id := ui_id(seed, parent_id)
	return begin_box_with_id_impl(ctx, id, axis, size, opts)
}

// begin_box_with_id is begin_box for callers that already computed the
// stable UI_ID (for example directly hashing a message id without formatting
// a per-frame seed string).
@(require_results, deferred_none = end_box)
begin_box_with_id :: proc(
	ctx: ^Context,
	id: UI_ID,
	axis: Axis,
	size: Pane_Size,
	opts := Box_Options{},
) -> bool {
	return begin_box_with_id_impl(ctx, id, axis, size, opts)
}

@(private)
begin_box_with_id_impl :: proc(
	ctx: ^Context,
	id: UI_ID,
	axis: Axis,
	size: Pane_Size,
	opts := Box_Options{},
) -> bool {
	if len(_ctx_stack) == 0 do return false
	idx := push_node(ctx, id, true, axis, size)
	node := &ctx.nodes[idx]
	node.scroll = opts.scroll
	node.style.fill_char = opts.fill_char
	node.style.draw_border = opts.draw_border
	node.style.fg = opts.fg
	node.style.bg = opts.bg
	node.style.text = opts.text
	node.style.align = opts.text_align
	node.style.valign = opts.text_valign
	node.style.text_style = opts.text_style
	node.style.border_right = opts.border_right
	node.style.border_right_fg = opts.border_right_fg
	if opts.show_if_clamped != 0 {
		// The target was built just before this box, so search backwards.
		node.show_if = -1
		for i := idx - 1; i > 0; i -= 1 {
			if ctx.nodes[i].id == opts.show_if_clamped {
				node.show_if = i
				break
			}
		}
	}

	append(&_ctx_stack, idx)
	return true
}

end_box :: proc() {
	if len(_ctx_stack) > 1 {
		pop(&_ctx_stack)
	}
}

leaf :: proc(ctx: ^Context, seed: string, size: Pane_Size) -> UI_ID {
	if len(_ctx_stack) == 0 {return UI_ID(0)}
	parent_idx := _ctx_stack[len(_ctx_stack) - 1]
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
	align := Align{},
	valign := VAlign{},
) -> UI_ID {
	effective_size := size
	if size.kind == .Fixed && size.h == 0 && len(content) > 0 {
		lines := 1
		for i in 0 ..< len(content) {
			if content[i] == '\n' {lines += 1}
		}
		effective_size.h = lines
	}
	id := leaf(ctx, seed, effective_size)
	node := &ctx.nodes[len(ctx.nodes) - 1]
	node.style.text = content
	node.style.fg = fg
	node.style.bg = bg
	node.style.text_style = text_style
	node.style.align = align
	node.style.valign = valign
	return id
}

graphic_leaf :: proc(
	ctx: ^Context,
	seed: string,
	size: Pane_Size,
	path: string,
	clip := Rect{},
	bg := UI_Color{},
) -> UI_ID {
	id := leaf(ctx, seed, size)
	node := &ctx.nodes[len(ctx.nodes) - 1]
	node.graphic_path = path
	node.graphic_clip = clip
	node.style.bg = bg
	return id
}

input :: proc(
	ctx: ^Context,
	seed: string,
	size: Pane_Size,
	text: string,
	cursor_pos: int,
	opts := Input_Options{},
) -> UI_ID {
	id := leaf(ctx, seed, size)
	node := &ctx.nodes[len(ctx.nodes) - 1]
	node.kind = .Input
	node.style.text = text
	node.style.fg = opts.fg
	node.style.bg = opts.bg
	node.cursor_pos = cursor_pos
	node.prefix = "> "
	if len(opts.prefix) > 0 {node.prefix = opts.prefix}
	node.cont_prefix = "· "
	if len(opts.cont_prefix) > 0 {node.cont_prefix = opts.cont_prefix}
	node.cursor_fg = opts.cursor_fg
	node.cursor_bg = opts.cursor_bg
	node.prefix_fg = opts.prefix_fg
	node.cont_prefix_fg = opts.cont_prefix_fg
	node.numbered_lines = opts.numbered_lines
	node.line_number_width = opts.line_number_width
	node.placeholder = opts.placeholder
	node.placeholder_fg = opts.placeholder_fg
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

	append(
		&ctx.nodes,
		UI_Node {
			id = id,
			is_group = false,
			is_floating = true,
			anchor = anchor,
			float_w = w,
			float_h = h,
			offset_x = offset_x,
			offset_y = offset_y,
			parent = -1,
			first_child = -1,
			last_child = -1,
			next_sibling = -1,
		},
	)
	return id
}

@(deferred_none = end_floating)
begin_floating :: proc(
	ctx: ^Context,
	seed: string,
	anchor: Anchor,
	w, h: int,
	offset_x := 0,
	offset_y := 0,
	opts := Floating_Options{},
) {
	id := ui_id(seed, UI_ID(0))

	append(
		&ctx.nodes,
		UI_Node {
			id = id,
			is_group = true,
			group_axis = .Vertical,
			is_floating = true,
			anchor = anchor,
			float_w = w,
			float_h = h,
			offset_x = offset_x,
			offset_y = offset_y,
			style = {fg = opts.fg, bg = opts.bg, draw_border = opts.draw_border},
			parent = -1,
			first_child = -1,
			last_child = -1,
			next_sibling = -1,
		},
	)
	idx := len(ctx.nodes) - 1

	append(&_ctx_stack, idx)
}

end_floating :: proc() {
	if len(_ctx_stack) > 0 {
		pop(&_ctx_stack)
	}
}

current_node :: proc(ctx: ^Context) -> ^UI_Node {
	if len(_ctx_stack) == 0 {return nil}
	return &ctx.nodes[_ctx_stack[len(_ctx_stack) - 1]]
}

get_node_rect :: proc(ctx: ^Context, id: UI_ID) -> Rect {
	for i in 0 ..< len(ctx.nodes) {
		if ctx.nodes[i].id == id {
			return ctx.nodes[i].calculated_rect
		}
	}
	return {}
}

path_to_id :: proc(ctx: ^Context, path: []string) -> UI_ID {
	id := ui_id("root", UI_ID(0))
	for s in path {
		id = ui_id(s, id)
	}
	return id
}

// current_id returns the UI_ID of the innermost open group (top of the builder
// stack). Use with child_id to query nodes without threading seed strings.
current_id :: proc(ctx: ^Context) -> UI_ID {
	if len(_ctx_stack) == 0 {return UI_ID(0)}
	return ctx.nodes[_ctx_stack[len(_ctx_stack) - 1]].id
}

// child_id hashes a seed onto a parent UI_ID, equivalent to what path_to_id
// does for one step but composable with any base ID.
child_id :: proc(parent: UI_ID, seed: string) -> UI_ID {
	return ui_id(seed, parent)
}

@(private)
find_node :: proc(ctx: ^Context, id: UI_ID) -> int {
	for i in 0 ..< len(ctx.nodes) {
		if ctx.nodes[i].id == id {
			return i
		}
	}
	return -1
}

// get_node_rect_by_path resolves a node's rect by walking the seed path from
// the root, e.g. {"messages", "msg_content"}. Returns {} if the node is absent.
get_node_rect_by_path :: proc(ctx: ^Context, path: []string) -> Rect {
	return get_node_rect(ctx, path_to_id(ctx, path))
}

// begin_scroll re-enters an existing scroll container (created in the earlier
// build pass) by path and pushes it onto the builder stack. Subsequent leaf
// calls append rows to it. Returns the container's id, or UI_ID(0) on failure.
@(require_results, deferred_none = end_scroll)
begin_scroll :: proc(ctx: ^Context, path: []string) -> UI_ID {
	id := path_to_id(ctx, path)
	idx := find_node(ctx, id)
	if idx < 0 {return UI_ID(0)}
	node := &ctx.nodes[idx]
	if !node.is_group || !node.scroll.vertical {return UI_ID(0)}
	node.style.text = "" // clear empty-state text on re-entry
	append(&_ctx_stack, idx)
	return id
}

// end_scroll pops the stack after begin_scroll.
end_scroll :: proc() {
	end_box()
}

// set_scroll persists the viewport offset for a scroll container. The solver
// clamps it against the content height during the next solve.
set_scroll :: proc(ctx: ^Context, id: UI_ID, offset: int) {
	if idx := find_node(ctx, id); idx >= 0 {
		ctx.nodes[idx].scroll_offset = offset
	}
}

// get_scroll returns the last clamped viewport offset for a scroll container.
get_scroll :: proc(ctx: ^Context, id: UI_ID) -> int {
	if idx := find_node(ctx, id); idx >= 0 {
		return ctx.nodes[idx].scroll_offset
	}
	return 0
}

// get_scroll_base returns the Bottom-align base translation (rows pushed to
// viewport bottom when content is shorter than the container). Zero for
// Top-aligned containers.
get_scroll_base :: proc(ctx: ^Context, id: UI_ID) -> int {
	if idx := find_node(ctx, id); idx >= 0 {
		return ctx.nodes[idx].scroll_base
	}
	return 0
}

// set_scroll_focus marks a child as focused inside its scroll container parent.
// The solver will compute scroll_offset to keep this child visible:
//   - .Top: child's top edge anchored to viewport top
//   - .Bottom: child's bottom edge anchored to viewport bottom
set_scroll_focus :: proc(ctx: ^Context, child_id: UI_ID) {
	if idx := find_node(ctx, child_id); idx >= 0 {
		parent_idx := ctx.nodes[idx].parent
		if parent_idx >= 0 && ctx.nodes[parent_idx].scroll.vertical {
			ctx.nodes[parent_idx].scroll_focus_id = child_id
		}
	}
}

// ── Render command emission ──

@(private)
emit_command :: proc(ctx: ^Context, c: Render_Command) {
	append(&_ctx_commands, c)
}

emit_putstr :: proc(
	ctx: ^Context,
	rect: Rect,
	text: string,
	fg, bg: UI_Color,
	text_style := Text_Style{},
) {
	emit_command(
		ctx,
		Render_Command {
			kind = .PutStr,
			rect = rect,
			text = text,
			fg = fg,
			bg = bg,
			text_style = text_style,
		},
	)
}

emit_fill :: proc(ctx: ^Context, rect: Rect, fg, bg: UI_Color, fill_char: rune = 0) {
	emit_command(
		ctx,
		Render_Command{kind = .Fill_Rect, rect = rect, fg = fg, bg = bg, fill_char = fill_char},
	)
}

emit_border :: proc(ctx: ^Context, rect: Rect, fg, bg: UI_Color) {
	emit_command(ctx, Render_Command{kind = .Border, rect = rect, fg = fg, bg = bg})
}

emit_graphic :: proc(ctx: ^Context, rect: Rect, clip: Rect, path: string, bg := UI_Color{}) {
	emit_command(
		ctx,
		Render_Command{kind = .Render_Graphic, rect = rect, clip = clip, text = path, bg = bg},
	)
}
