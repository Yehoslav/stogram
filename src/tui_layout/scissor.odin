package tui_layout

@(private)
intersect_rect :: proc(a, b: Rect) -> Rect {
	x := max(a.x, b.x)
	y := max(a.y, b.y)
	x2 := min(a.x + a.w, b.x + b.w)
	y2 := min(a.y + a.h, b.y + b.h)
	w := max(0, x2 - x)
	h := max(0, y2 - y)
	return {x, y, w, h}
}

@(private)
push_scissor :: proc(s: ^Scissor_Stack, r: Rect) {
	if s.count >= MAX_SCISSOR {return}
	if s.count == 0 {
		s.rects[0] = r
	} else {
		s.rects[s.count] = intersect_rect(s.rects[s.count - 1], r)
	}
	s.count += 1
}

@(private)
pop_scissor :: proc(s: ^Scissor_Stack) {
	if s.count > 0 {
		s.count -= 1
	}
}

current_scissor :: proc(s: ^Scissor_Stack) -> Rect {
	if s.count == 0 {
		return {0, 0, 9999, 9999}
	}
	return s.rects[s.count - 1]
}

clip_all :: proc(ctx: ^Context) {
	sc: Scissor_Stack
	sc.count = 0
	push_scissor(&sc, _ctx_root_rect)
	clip_subtree(ctx, 0, &sc)
}

@(private)
clip_subtree :: proc(ctx: ^Context, node_idx: int, sc: ^Scissor_Stack) {
	node := &ctx.nodes[node_idx]
	clip := current_scissor(sc)
	orig_y := node.calculated_rect.y
	node.calculated_rect = intersect_rect(node.calculated_rect, clip)
	if node_idx < MAX_COMMANDS {
		ctx.clip_offsets[node_idx] = node.calculated_rect.y - orig_y
	}

	child := node.first_child
	for child != -1 {
		push_scissor(sc, node.calculated_rect)
		clip_subtree(ctx, child, sc)
		pop_scissor(sc)
		child = ctx.nodes[child].next_sibling
	}
}
