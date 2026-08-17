package tui_layout

import "core:unicode/utf8"

solve :: proc(ctx: ^Context) {
	if len(ctx.nodes) == 0 {return}

	resolve_widths(ctx, 0, _ctx_root_rect.w)
	resolve_heights_bottom_up(ctx, 0)
	resolve_heights_top_down(ctx, 0, _ctx_root_rect.h)
	resolve_scroll(ctx)
	resolve_positions(ctx, 0, _ctx_root_rect)
	resolve_floating(ctx)
}

@(private)
visual_width :: proc(s: string) -> int {
	_, _, w := utf8.grapheme_count(s)
	return w
}

@(private)
resolve_widths :: proc(ctx: ^Context, node_idx: int, avail_w: int) {
	node := &ctx.nodes[node_idx]
	node.resolved_w = avail_w

	if !node.is_group {return}

	axis := node.group_axis
	inner_w := avail_w - (node.style.draw_border ? 2 : 0)

	if axis == .Vertical {
		child := node.first_child
		for child != -1 {
			resolve_widths(ctx, child, inner_w)
			child = ctx.nodes[child].next_sibling
		}
		return
	}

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
				used += inner_w
			}
		case .Fit_Text:
			used += inner_w
		case .Content:
			used += inner_w
		case .Fill, .Elastic:
			fill_count += 1
		}
		child = c.next_sibling
	}

	remaining := max(inner_w - used, 0)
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
				w = inner_w
			}
		case .Fit_Text:
			w = inner_w
		case .Content:
			w = inner_w
		case .Fill, .Elastic:
			w = fill_w
		}
		resolve_widths(ctx, child, w)
		child = c.next_sibling
	}
}

@(private)
resolve_heights_bottom_up :: proc(ctx: ^Context, node_idx: int) {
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
			node.resolved_h = 1
		case .Content, .Elastic:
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

	if node.is_floating {return}

	// Compute content_h for all groups first; size-kind resolution below may
	// need it (Fit_Text cap, scroll clamp).
	axis := node.group_axis
	if axis == .Vertical {
		total := 0
		child = node.first_child
		for child != -1 {
			total += ctx.nodes[child].resolved_h
			child = ctx.nodes[child].next_sibling
		}
		node.content_h = total
	} else {
		max_h := 0
		child = node.first_child
		for child != -1 {
			max_h = max(max_h, ctx.nodes[child].resolved_h)
			child = ctx.nodes[child].next_sibling
		}
		node.content_h = max_h
	}

	switch node.size.kind {
	case .Fixed:
		if node.size.h > 0 {
			node.resolved_h = node.size.h
		} else {
			// fixed_w only: missing axis fills the available height (top-down).
			node.resolved_h = 0
		}
	case .Content, .Elastic:
		node.resolved_h = node.content_h
	case .Fit_Text:
		// Content height capped at size.h (max_height). A scroll container
		// sized this way shows at most max_height rows.
		if node.size.h > 0 {
			node.resolved_h = min(node.content_h, node.size.h)
		} else {
			node.resolved_h = node.content_h
		}
		if node.resolved_h < 1 {
			node.resolved_h = 1
		}
	case .Fill:
		node.resolved_h = 0
	}
}

@(private)
resolve_heights_top_down :: proc(ctx: ^Context, node_idx: int, avail_h: int) {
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
		inner_h := avail_h - (node.style.draw_border ? 2 : 0)
		child := node.first_child
		for child != -1 {
			c := &ctx.nodes[child]
			if !c.is_group && c.size.kind != .Fill {
				c.resolved_h = inner_h
			}
			resolve_heights_top_down(ctx, child, inner_h)
			child = ctx.nodes[child].next_sibling
		}
		return
	}

	if node.size.kind == .Fill {
		node.resolved_h = avail_h
	}

	axis := node.group_axis
	inner_h := avail_h - (node.style.draw_border ? 2 : 0)

	if axis == .Vertical {
		fill_count := 0
		used := 0
		child := node.first_child
		for child != -1 {
			c := &ctx.nodes[child]
			if c.size.kind == .Fill || c.size.kind == .Elastic {
				fill_count += 1
			} else {
				used += c.resolved_h
			}
			child = c.next_sibling
		}

		remaining := max(inner_h - used, 0)
		if fill_count > 0 {
			base_h := remaining / fill_count
			extra := remaining - base_h * fill_count
			child = node.first_child
			for child != -1 {
				c := &ctx.nodes[child]
				if c.size.kind == .Fill || c.size.kind == .Elastic {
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
			c := &ctx.nodes[child]
			// In horizontal groups, non-Fill leaves inherit the group's height
			// so that tall cells (e.g. sticker ligature) span the full row.
			if !c.is_group && c.size.kind != .Fill && c.size.kind != .Elastic {
				c.resolved_h = avail_h
			}
			resolve_heights_top_down(ctx, child, avail_h)
			child = c.next_sibling
		}
	}

	if node.resolved_h == 0 {
		node.resolved_h = avail_h
	}
}

// resolve_scroll clamps each scroll container's persisted offset to its valid
// range [0, max(content_h - viewport_h, 0)] now that both are known. It also
// computes scroll_base: when content is shorter than the viewport and the
// container is Bottom-aligned (chat messages), rows are pushed to the bottom
// of the viewport instead of the top.
@(private)
resolve_scroll :: proc(ctx: ^Context) {
	for i in 0 ..< len(ctx.nodes) {
		node := &ctx.nodes[i]
		if !node.scroll.vertical {continue}
		max_off := max(node.content_h - node.resolved_h, 0)
		node.scroll_offset = clamp(node.scroll_offset, 0, max_off)
		if node.scroll.align == .Bottom {
			node.scroll_base = max(node.resolved_h - node.content_h, 0)
		} else {
			node.scroll_base = 0
		}
	}
}

@(private)
resolve_positions :: proc(ctx: ^Context, node_idx: int, r: Rect) {
	node := &ctx.nodes[node_idx]
	node.calculated_rect = {r.x, r.y, node.resolved_w, node.resolved_h}

	if !node.is_group {return}

	border := node.style.draw_border ? 1 : 0
	axis := node.group_axis
	cursor := axis == .Horizontal ? r.x + border : r.y + border
	if node.scroll.vertical {
		cursor += node.scroll_base - node.scroll_offset
	}

	child := node.first_child
	for child != -1 {
		c := &ctx.nodes[child]
		child_r: Rect
		if axis == .Horizontal {
			child_r = {cursor, r.y + border, c.resolved_w, c.resolved_h}
		} else {
			child_r = {r.x + border, cursor, c.resolved_w, c.resolved_h}
		}
		resolve_positions(ctx, child, child_r)
		cursor += axis == .Horizontal ? c.resolved_w : c.resolved_h
		child = c.next_sibling
	}
}

@(private)
resolve_floating :: proc(ctx: ^Context) {
	for i in 0 ..< len(ctx.nodes) {
		node := &ctx.nodes[i]
		if !node.is_floating {continue}

		auto_fit_v := node.is_group && node.first_child != -1 && node.float_h == 0

		if auto_fit_v {
			resolve_widths(ctx, i, _ctx_root_rect.w)
			resolve_heights_bottom_up(ctx, i)

			total := 0
			child := node.first_child
			for child != -1 {
				total += ctx.nodes[child].resolved_h
				child = ctx.nodes[child].next_sibling
			}
			node.float_h = total + (node.style.draw_border ? 2 : 0)
		}

		r: Rect
		switch node.anchor {
		case .Center:
			r = {
				_ctx_root_rect.x + _ctx_root_rect.w / 2 - node.float_w / 2,
				_ctx_root_rect.y + _ctx_root_rect.h / 2 - node.float_h / 2,
				node.float_w,
				node.float_h,
			}
		case .Top_Right:
			r = {
				_ctx_root_rect.x + _ctx_root_rect.w - node.float_w - node.offset_x,
				_ctx_root_rect.y + 1 + node.offset_y,
				node.float_w,
				node.float_h,
			}
		case .Top_Left:
			r = {
				_ctx_root_rect.x + node.offset_x,
				_ctx_root_rect.y + node.offset_y,
				node.float_w,
				node.float_h,
			}
		case .Bottom_Left:
			r = {
				_ctx_root_rect.x + node.offset_x,
				_ctx_root_rect.y + _ctx_root_rect.h - node.float_h - node.offset_y,
				node.float_w,
				node.float_h,
			}
		}

		node.calculated_rect = r
		node.resolved_w = r.w
		node.resolved_h = r.h

		if node.is_group && node.first_child != -1 {
			resolve_widths(ctx, i, r.w)
			resolve_heights_bottom_up(ctx, i)
			resolve_heights_top_down(ctx, i, r.h)
			resolve_positions(ctx, i, r)
		}
	}
}

// ── Command emission ──
//
// The solver emits the flat Render_Command list from the resolved tree. All
// geometry — including text alignment/valignment — is computed here and baked
// into command rects. The renderer never does layout math.

emit_tree :: proc(ctx: ^Context) {
	emit_subtree(ctx, 0)
}

emit_floating :: proc(ctx: ^Context) {
	for i in 0 ..< len(ctx.nodes) {
		if ctx.nodes[i].is_floating {
			emit_subtree(ctx, i)
		}
	}
}

@(private)
emit_subtree :: proc(ctx: ^Context, node_idx: int) {
	node := &ctx.nodes[node_idx]
	r := node.calculated_rect
	s := &node.style

	if r.w > 0 && r.h > 0 {
		if len(node.graphic_path) > 0 {
			emit_graphic(ctx, r, node.graphic_clip, node.graphic_path)
		} else if s.bg.channels.a > 0 {
			emit_fill(ctx, r, s.fg, s.bg)
		}

		if s.fill_char != 0 && s.fg.channels.a > 0 {
			emit_fill(ctx, r, s.fg, s.bg, s.fill_char)
		}

		if s.draw_border {
			emit_border(ctx, r, s.fg, s.bg)
		}

		if len(s.text) > 0 {
			tw := visual_width(s.text)
			text_x := r.x
			switch s.align {
			case .Right:
				text_x = r.x + r.w - tw
			case .Center:
				text_x = r.x + (r.w - tw) / 2
			case .Left:
				text_x = r.x
			}

			text_y := r.y
			switch s.valign {
			case .Middle:
				text_y = r.y + r.h / 2
			case .Bottom:
				text_y = r.y + r.h - 1
			case .Top:
				text_y = r.y
			}

			clip_w := max(r.x + r.w - text_x, 0)
			emit_putstr(ctx, {text_x, text_y, clip_w, r.h}, s.text, s.fg, s.bg, s.text_style)
		}
	}

	child := node.first_child
	for child != -1 {
		emit_subtree(ctx, child)
		child = ctx.nodes[child].next_sibling
	}

	if s.border_right && r.w > 0 && r.h > 0 && s.border_right_fg.channels.a > 0 {
		emit_fill(ctx, {r.x + r.w - 1, r.y, 1, r.h}, s.border_right_fg, {}, '│')
	}
}
