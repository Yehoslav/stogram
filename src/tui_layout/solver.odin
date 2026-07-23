package tui_layout

solve :: proc(ctx: ^Context($T)) {
	if ctx.node_count == 0 {return}

	// Pass 1: widths (top-down)
	resolve_widths(ctx, 0, ctx.root_rect.w)

	// Pass 2: heights (bottom-up measure, top-down fill distribution)
	resolve_heights_bottom_up(ctx, 0)
	resolve_heights_top_down(ctx, 0, ctx.root_rect.h)

	// Pass 3: positions (top-down)
	resolve_positions(ctx, 0, ctx.root_rect)

	// Floating nodes
	resolve_floating(ctx)
}

@(private)
resolve_widths :: proc(ctx: ^Context($T), node_idx: int, avail_w: int) {
	node := &ctx.nodes[node_idx]
	node.resolved_w = avail_w

	if !node.is_group {return}

	axis := node.group_axis

	// For vertical groups: all children get full parent width.
	// For horizontal groups: distribute width among children.
	if axis == .Vertical {
		child := node.first_child
		for child != -1 {
			resolve_widths(ctx, child, avail_w)
			child = ctx.nodes[child].next_sibling
		}
		return
	}

	// Horizontal: distribute width
	fill_count := 0
	used := 0
	child := node.first_child
	for child != -1 {
		c := &ctx.nodes[child]
		switch c.size.kind {
		case .Fixed:
			if c.size.w > 0 {
				used += c.size.w
			} else {
				used += avail_w
			}
		case .Fit_Text:
			used += avail_w
		case .Content:
			used += avail_w
		case .Fill:
			fill_count += 1
		}
		child = c.next_sibling
	}

	remaining := max(avail_w - used, 0)
	fill_w := fill_count > 0 ? remaining / fill_count : 0

	child = node.first_child
	for child != -1 {
		c := &ctx.nodes[child]
		w: int
		switch c.size.kind {
		case .Fixed:
			if c.size.w > 0 {
				w = c.size.w
			} else {
				w = avail_w
			}
		case .Fit_Text:
			w = avail_w
		case .Content:
			w = avail_w
		case .Fill:
			w = fill_w
		}
		resolve_widths(ctx, child, w)
		child = c.next_sibling
	}
}

@(private)
resolve_heights_bottom_up :: proc(ctx: ^Context($T), node_idx: int) {
	node := &ctx.nodes[node_idx]

	if !node.is_group {
		switch node.size.kind {
		case .Fixed:
			if node.size.h > 0 {
				node.resolved_h = node.size.h
			} else {
				node.resolved_h = 1
			}
		case .Fit_Text:
			if ctx.measure_text_proc != nil && len(node.style.text) > 0 {
				_, h := ctx.measure_text_proc(node.style.text, node.resolved_w)
				if node.size.h > 0 {h = min(h, node.size.h)}
				node.resolved_h = max(h, 1)
			} else {
				node.resolved_h = 1
			}
		case .Content:
			node.resolved_h = 1
		case .Fill:
			node.resolved_h = 0
		}
		return
	}

	child := node.first_child
	for child != -1 {
		resolve_heights_bottom_up(ctx, child)
		child = ctx.nodes[child].next_sibling
	}

	if node.size.kind == .Fixed {
		if node.size.h > 0 {
			node.resolved_h = node.size.h
			return
		}
		// h == 0 (fixed_w): fall through to axis-based sum
	}

	if node.size.kind == .Fit_Text {
		if ctx.measure_text_proc != nil && len(node.style.text) > 0 {
			_, h := ctx.measure_text_proc(node.style.text, node.resolved_w)
			if node.size.h > 0 {
				h = min(h, node.size.h)
			}
			node.resolved_h = max(h, 1)
		} else {
			node.resolved_h = 1
		}
		return
	}

	axis := node.group_axis

	if axis == .Vertical {
		total := 0
		child = node.first_child
		for child != -1 {
			total += ctx.nodes[child].resolved_h
			child = ctx.nodes[child].next_sibling
		}
		node.resolved_h = total
	} else {
		max_h := 0
		child = node.first_child
		for child != -1 {
			max_h = max(max_h, ctx.nodes[child].resolved_h)
			child = ctx.nodes[child].next_sibling
		}
		node.resolved_h = max_h
	}
}

@(private)
resolve_heights_top_down :: proc(ctx: ^Context($T), node_idx: int, avail_h: int) {
	node := &ctx.nodes[node_idx]

	if node_idx == 0 {
		node.resolved_h = avail_h
	}

	if !node.is_group {
		if node.size.kind == .Fill {
			node.resolved_h = avail_h
		}
		return
	}

	if node.size.kind == .Fixed && node.size.h > 0 {
		child := node.first_child
		for child != -1 {
			resolve_heights_top_down(ctx, child, avail_h)
			child = ctx.nodes[child].next_sibling
		}
		return
	}

	// Fill groups get the available height
	if node.size.kind == .Fill {
		node.resolved_h = avail_h
	}

	axis := node.group_axis

	if axis == .Vertical {
		fill_count := 0
		used := 0
		child := node.first_child
		for child != -1 {
			c := &ctx.nodes[child]
			if c.size.kind == .Fill {
				fill_count += 1
			} else {
				used += c.resolved_h
			}
			child = c.next_sibling
		}

		remaining := max(avail_h - used, 0)
		if fill_count > 0 {
			base_h := remaining / fill_count
			extra := remaining - base_h * fill_count
			child = node.first_child
			for child != -1 {
				c := &ctx.nodes[child]
				if c.size.kind == .Fill {
					h := base_h
					if extra > 0 {
						h += 1
						extra -= 1
					}
					c.resolved_h = h
					resolve_heights_top_down(ctx, child, h)
				} else {
					resolve_heights_top_down(ctx, child, c.resolved_h)
				}
				child = c.next_sibling
			}
		} else {
			child = node.first_child
			for child != -1 {
				resolve_heights_top_down(ctx, child, ctx.nodes[child].resolved_h)
				child = ctx.nodes[child].next_sibling
			}
		}
	} else {
		child := node.first_child
		for child != -1 {
			resolve_heights_top_down(ctx, child, avail_h)
			child = ctx.nodes[child].next_sibling
		}
	}

	// Groups without children and no resolved height get the available height
	if node.resolved_h == 0 {
		node.resolved_h = avail_h
	}
}

@(private)
resolve_positions :: proc(ctx: ^Context($T), node_idx: int, r: Rect) {
	node := &ctx.nodes[node_idx]
	node.calculated_rect = {r.x, r.y, node.resolved_w, node.resolved_h}

	if !node.is_group {return}

	axis := node.group_axis
	cursor := axis == .Horizontal ? r.x : r.y

	child := node.first_child
	for child != -1 {
		c := &ctx.nodes[child]
		child_r: Rect
		if axis == .Horizontal {
			child_r = {cursor, r.y, c.resolved_w, c.resolved_h}
		} else {
			child_r = {r.x, cursor, c.resolved_w, c.resolved_h}
		}
		resolve_positions(ctx, child, child_r)
		cursor += axis == .Horizontal ? c.resolved_w : c.resolved_h
		child = c.next_sibling
	}
}

@(private)
resolve_floating :: proc(ctx: ^Context($T)) {
	for i in 0 ..< ctx.node_count {
		node := &ctx.nodes[i]
		if !node.is_floating {continue}

		r: Rect
		switch node.anchor {
		case .Center:
			r = {
				ctx.root_rect.x + ctx.root_rect.w / 2 - node.float_w / 2,
				ctx.root_rect.y + ctx.root_rect.h / 2 - node.float_h / 2,
				node.float_w,
				node.float_h,
			}
		case .Top_Right:
			r = {
				ctx.root_rect.x + ctx.root_rect.w - node.float_w - node.offset_x,
				ctx.root_rect.y + 1 + node.offset_y,
				node.float_w,
				node.float_h,
			}
		case .Top_Left:
			r = {
				ctx.root_rect.x + node.offset_x,
				ctx.root_rect.y + node.offset_y,
				node.float_w,
				node.float_h,
			}
		case .Bottom_Left:
			r = {
				ctx.root_rect.x + node.offset_x,
				ctx.root_rect.y + ctx.root_rect.h - node.float_h - node.offset_y,
				node.float_w,
				node.float_h,
			}
		}

		node.calculated_rect = r
	}
}
