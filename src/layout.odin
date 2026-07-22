package main

Rect :: struct {
	x, y, w, h: int,
}

Axis :: enum {
	Horizontal,
	Vertical,
}

Pane_ID :: enum {
	Root,
	Chats,
	Messages,
	Msg_Header,
	Msg_Content,
	Msg_Input,
	Chat_Info,
	Chat_Info_Top,
	Chat_Info_Bottom,
	Modal,
	Notification,
	Auth_Prompt,
	Auth_Input,
	Auth_Info,
}

Size_Kind :: enum {
	Fixed,
	Fill,
	Measured,
}

Pane_Size :: struct {
	kind:    Size_Kind,
	fixed:   int,
	measure: proc(data: any) -> int,
	data:    any,
}

fixed :: proc(n: int) -> Pane_Size {
	return {kind = .Fixed, fixed = n}
}

fill :: proc() -> Pane_Size {
	return {kind = .Fill}
}

measure :: proc(f: proc(data: any) -> int, data: any) -> Pane_Size {
	return {kind = .Measured, measure = f, data = data}
}

Anchor :: enum {
	Center,
	Top_Right,
	Top_Left,
	Bottom_Left,
}

Layout_Node :: struct {
	id:              Pane_ID,
	is_group:        bool,
	group_axis:      Axis,
	size:            Pane_Size,
	parent:          int,
	first_child:     int,
	next_sibling:    int,
}

Floating_Node :: struct {
	id:                 Pane_ID,
	anchor:             Anchor,
	w, h:               int,
	offset_x, offset_y: int,
}

MAX_NODES    :: 32
MAX_FLOATING :: 16
MAX_DEPTH    :: 8

LayoutBuilder :: struct {
	nodes:          [MAX_NODES]Layout_Node,
	node_count:     int,
	floating:       [MAX_FLOATING]Floating_Node,
	floating_count: int,
	stack:          [MAX_DEPTH]int,
	stack_top:      int,
	root_rect:      Rect,
	resolved:       [Pane_ID]Rect,
}

layout_begin :: proc(lo: ^LayoutBuilder, rect: Rect) {
	lo.node_count = 0
	lo.floating_count = 0
	lo.stack_top = 0
	lo.root_rect = rect

	idx := lo.node_count
	lo.nodes[idx] = Layout_Node{
		id = .Root, is_group = true, group_axis = .Horizontal,
		parent = -1, first_child = -1, next_sibling = -1,
	}
	lo.node_count += 1
	lo.stack[lo.stack_top] = idx
	lo.stack_top += 1
}

@(private)
push_node :: proc(lo: ^LayoutBuilder, id: Pane_ID, is_group: bool, axis: Axis, size: Pane_Size) -> int {
	idx := lo.node_count
	lo.nodes[idx] = Layout_Node{
		id = id, is_group = is_group, group_axis = axis, size = size,
		parent = -1, first_child = -1, next_sibling = -1,
	}
	lo.node_count += 1

	if lo.stack_top > 0 {
		parent_idx := lo.stack[lo.stack_top - 1]
		lo.nodes[idx].parent = parent_idx
		p := &lo.nodes[parent_idx]
		if p.first_child == -1 {
			p.first_child = idx
		} else {
			sib := p.first_child
			for lo.nodes[sib].next_sibling != -1 {
				sib = lo.nodes[sib].next_sibling
			}
			lo.nodes[sib].next_sibling = idx
		}
	}
	return idx
}

layout_group_begin :: proc(lo: ^LayoutBuilder, id: Pane_ID, axis: Axis, size: Pane_Size) {
	push_node(lo, id, true, axis, size)
	lo.stack[lo.stack_top] = lo.node_count - 1
	lo.stack_top += 1
}

layout_group_end :: proc(lo: ^LayoutBuilder) {
	lo.stack_top -= 1
}

layout_pane :: proc(lo: ^LayoutBuilder, id: Pane_ID, size: Pane_Size) {
	push_node(lo, id, false, .Horizontal, size)
}

layout_floating :: proc(
	lo: ^LayoutBuilder, id: Pane_ID, anchor: Anchor,
	w, h: int, offset_x := 0, offset_y := 0,
) {
	lo.floating[lo.floating_count] = Floating_Node{
		id, anchor, w, h, offset_x, offset_y,
	}
	lo.floating_count += 1
}

layout_solve :: proc(lo: ^LayoutBuilder) {
	root := lo.nodes[0]
	lo.resolved[root.id] = lo.root_rect
	if root.is_group {
		solve_children(lo, 0, lo.root_rect)
	}
	solve_floating(lo)
}

@(private)
solve_children :: proc(lo: ^LayoutBuilder, group_idx: int, r: Rect) {
	node := &lo.nodes[group_idx]
	axis := node.group_axis
	total := axis == .Horizontal ? r.w : r.h

	used := 0
	fill_count := 0
	child := node.first_child
	for child != -1 {
		c := &lo.nodes[child]
		switch c.size.kind {
		case .Fixed:    used += c.size.fixed
		case .Measured: used += c.size.measure(c.size.data)
		case .Fill:     fill_count += 1
		}
		child = c.next_sibling
	}

	remaining := max(total - used, 0)
	fill_size := fill_count > 0 ? remaining / fill_count : 0
	extra := fill_count > 0 ? remaining % fill_count : 0

	cursor := axis == .Horizontal ? r.x : r.y
	child = node.first_child
	fill_seen := 0
	for child != -1 {
		c := &lo.nodes[child]
		size: int
		switch c.size.kind {
		case .Fixed:    size = c.size.fixed
		case .Measured: size = c.size.measure(c.size.data)
		case .Fill:
			size = fill_size
			if fill_seen < extra { size += 1 }
			fill_seen += 1
		}

		child_rect: Rect
		if axis == .Horizontal {
			child_rect = {cursor, r.y, size, r.h}
		} else {
			child_rect = {r.x, cursor, r.w, size}
		}

		lo.resolved[c.id] = child_rect
		if c.is_group {
			solve_children(lo, child, child_rect)
		}

		cursor += size
		child = c.next_sibling
	}
}

@(private)
solve_floating :: proc(lo: ^LayoutBuilder) {
	for i in 0 ..< lo.floating_count {
		f := lo.floating[i]
		r: Rect
		switch f.anchor {
		case .Center:
			r = {
				lo.root_rect.x + lo.root_rect.w / 2 - f.w / 2,
				lo.root_rect.y + lo.root_rect.h / 2 - f.h / 2,
				f.w, f.h,
			}
		case .Top_Right:
			r = {
				lo.root_rect.x + lo.root_rect.w - f.w - f.offset_x,
				lo.root_rect.y + 1 + f.offset_y,
				f.w, f.h,
			}
		case .Top_Left:
			r = {lo.root_rect.x + f.offset_x, lo.root_rect.y + f.offset_y, f.w, f.h}
		case .Bottom_Left:
			r = {
				lo.root_rect.x + f.offset_x,
				lo.root_rect.y + lo.root_rect.h - f.h - f.offset_y,
				f.w, f.h,
			}
		}
		lo.resolved[f.id] = r
	}
}

layout_get :: proc(lo: ^LayoutBuilder, id: Pane_ID) -> Rect {
	return lo.resolved[id]
}
