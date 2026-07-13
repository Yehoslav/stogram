package main

Rect :: struct {
	x, y, w, h: int,
}

LayoutAxis :: enum {
	Horizontal,
	Vertical,
}

LayoutNodeId :: distinct int

LayoutNodeKind :: enum {
	Pane,
	Group,
}

LayoutNode :: struct {
	id:       string,
	kind:     LayoutNodeKind,
	size:     int,
	axis:     LayoutAxis,
	children: [dynamic]LayoutNodeId,
}

LayoutBuilder :: struct {
	nodes:       [dynamic]LayoutNode,
	group_stack: [dynamic]LayoutNodeId,
	root:        LayoutNodeId,
	container:   Rect,
	rects:       map[string]Rect,
}

layout_begin :: proc(b: ^LayoutBuilder, axis: LayoutAxis, container: Rect) {
	b.container = container
	b.nodes = make([dynamic]LayoutNode, 0, 16)
	b.group_stack = make([dynamic]LayoutNodeId, 0, 8)
	b.rects = make(map[string]Rect)

	root_id := LayoutNodeId(0)
	append(&b.nodes, LayoutNode{
		kind     = .Group,
		axis     = axis,
		children = make([dynamic]LayoutNodeId, 0, 8),
	})
	b.root = root_id
	append(&b.group_stack, root_id)
}

layout_pane :: proc(b: ^LayoutBuilder, id: string, size: int) -> LayoutNodeId {
	assert(len(b.group_stack) > 0, "layout_pane called outside a group")

	node_id := LayoutNodeId(len(b.nodes))
	append(&b.nodes, LayoutNode{
		id   = id,
		kind = .Pane,
		size = size,
	})

	parent_idx := b.group_stack[len(b.group_stack) - 1]
	append(&b.nodes[parent_idx].children, node_id)

	return node_id
}

layout_group_begin :: proc(b: ^LayoutBuilder, axis: LayoutAxis) -> LayoutNodeId {
	assert(len(b.group_stack) > 0, "layout_group_begin called outside a group")

	node_id := LayoutNodeId(len(b.nodes))
	append(&b.nodes, LayoutNode{
		kind     = .Group,
		axis     = axis,
		children = make([dynamic]LayoutNodeId, 0, 8),
	})

	parent_idx := b.group_stack[len(b.group_stack) - 1]
	append(&b.nodes[parent_idx].children, node_id)

	append(&b.group_stack, node_id)
	return node_id
}

layout_group_end :: proc(b: ^LayoutBuilder) {
	assert(len(b.group_stack) > 1, "layout_group_end called on root group")
	pop(&b.group_stack)
}

layout_solve :: proc(b: ^LayoutBuilder) {
	layout_solve_node(b, b.root, b.container)
}

layout_solve_node :: proc(b: ^LayoutBuilder, node_id: LayoutNodeId, rect: Rect) {
	node := &b.nodes[node_id]

	if node.kind == .Pane {
		if len(node.id) > 0 {
			b.rects[node.id] = rect
		}
		return
	}

	total_fixed := 0
	fill_count := 0
	for child_id in node.children {
		child := &b.nodes[child_id]
		if child.size >= 0 {
			total_fixed += child.size
		} else {
			fill_count += 1
		}
	}

	available := node.axis == .Horizontal ? rect.w : rect.h
	fill_size := fill_count > 0 ? (available - total_fixed) / fill_count : 0

	pos := 0
	for child_id in node.children {
		child := &b.nodes[child_id]
		child_size := child.size >= 0 ? child.size : fill_size

		child_rect: Rect
		if node.axis == .Horizontal {
			child_rect = {rect.x + pos, rect.y, child_size, rect.h}
		} else {
			child_rect = {rect.x, rect.y + pos, rect.w, child_size}
		}

		layout_solve_node(b, child_id, child_rect)
		pos += child_size
	}
}

layout_get :: proc(b: ^LayoutBuilder, id: string) -> Rect {
	if r, ok := b.rects[id]; ok {
		return r
	}
	return Rect{}
}

layout_destroy :: proc(b: ^LayoutBuilder) {
	for node in b.nodes {
		delete(node.children)
	}
	delete(b.nodes)
	delete(b.group_stack)
	delete(b.rects)
}
