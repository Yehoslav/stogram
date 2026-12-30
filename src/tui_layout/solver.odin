package tui_layout

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

solve :: proc(ctx: ^Context) {
	if len(ctx.nodes) == 0 {return}

	reset_derived_state(ctx)
	resolve_widths(ctx, 0, _ctx_root_rect.w)
	resolve_heights_bottom_up(ctx, 0)
	resolve_heights_top_down(ctx, 0, _ctx_root_rect.h)
	resolve_scroll(ctx)
	resolve_positions(ctx, 0, _ctx_root_rect)
	resolve_floating(ctx)
	update_layout_cache(ctx)
}

// reset_derived_state clears everything the passes below compute from the tree
// so solving the same nodes again (for example after a scroll adjustment or a
// width change) starts from the same clean state as the first solve.
@(private)
reset_derived_state :: proc(ctx: ^Context) {
	for i in 0 ..< len(ctx.nodes) {
		node := &ctx.nodes[i]
		node.resolved_w = 0
		node.resolved_h = 0
		node.content_h = 0
		node.scroll_base = 0
		node.clamped_h = false
		node.hidden = false
		node.cursor_line = 0
		node.cursor_col = 0
	}
}

update_layout_cache :: proc(ctx: ^Context) {
	clear(&ctx.layout_cache)
	for i in 0 ..< len(ctx.nodes) {
		n := &ctx.nodes[i]
		if n.id != 0 {
			ctx.layout_cache[n.id] = n.calculated_rect
		}
	}
}

@(private)
visual_width :: proc(s: string) -> int {
	_, _, w := utf8.grapheme_count(s)
	return w
}

@(private)
input_line_number_prefix :: proc(line_no, width: int) -> string {
	digits := fmt.tprintf("%d", line_no)
	if width <= 1 {
		return digits
	}
	max_digits := width - 1
	if len(digits) > max_digits {
		digits = digits[len(digits) - max_digits:]
	}
	spaces := max(max_digits - len(digits), 0)
	pad := strings.repeat(" ", spaces, context.temp_allocator)
	return fmt.tprintf("%s%s ", pad, digits)
}

@(private)
input_cont_prefix_padded :: proc(prefix: string, width: int) -> string {
	pw := visual_width(prefix)
	if pw >= width {
		return prefix
	}
	pad := strings.repeat(" ", width - pw, context.temp_allocator)
	return fmt.tprintf("%s%s", pad, prefix)
}

// elastic_height_limit is the height an Elastic node may occupy. Once its
// content has been cut by max_h, a smaller clamp_h reserves room for UI
// revealed by show_if_clamped.
@(private)
elastic_height_limit :: proc(node: ^UI_Node) -> int {
	limit := node.size.max_h
	if limit > 0 && node.clamped_h && node.size.clamp_h > 0 {
		limit = min(node.size.clamp_h, limit)
	}
	return limit
}

// clamp_elastic_content cuts node.resolved_h after content is wrapped. This is
// the only place clamped_h is set: it means content exceeded max_h, not that a
// parent had spare height.
@(private)
clamp_elastic_content :: proc(node: ^UI_Node) {
	if node.size.kind != .Elastic || node.size.max_h <= 0 do return
	if node.resolved_h <= node.size.max_h do return
	node.clamped_h = true
	limit := node.size.max_h
	if node.size.clamp_h > 0 {
		limit = min(node.size.clamp_h, limit)
	}
	node.resolved_h = limit
}

// cap_elastic_height applies the same limit to a height allocated top-down,
// without changing clamped_h.
@(private)
cap_elastic_height :: proc(node: ^UI_Node, h: int) -> int {
	if node.size.kind != .Elastic do return h
	limit := elastic_height_limit(node)
	if limit > 0 && h > limit do return limit
	return h
}

// wrap_node_text fills node.wrapped_text with the rows of its text at the
// given width. Rows alias the node's text; nothing is copied.
@(private)
wrap_node_text :: proc(node: ^UI_Node, lines: []Wrap_Line) {
	node.wrapped_text = make([dynamic]string, 0, len(lines), context.temp_allocator)
	for l in lines {
		append(&node.wrapped_text, wrap_line_text(node.style.text, l))
	}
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
		case .Fill:
			fill_count += 1
		case .Elastic:
			if c.size.w > 0 {
				used += c.size.w
			} else {
				fill_count += 1
			}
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
		case .Fill:
			w = fill_w
		case .Elastic:
			if c.size.w > 0 {
				w = c.size.w
			} else {
				w = fill_w
			}
			if c.size.max_w > 0 && w > c.size.max_w {
				w = c.size.max_w
			}
		}
		resolve_widths(ctx, child, w)
		child = c.next_sibling
	}
}

// hide_subtree gives a node and everything under it zero height.
@(private)
hide_subtree :: proc(ctx: ^Context, node_idx: int) {
	node := &ctx.nodes[node_idx]
	node.hidden = true
	node.resolved_h = 0
	child := node.first_child
	for child != -1 {
		hide_subtree(ctx, child)
		child = ctx.nodes[child].next_sibling
	}
}

@(private)
resolve_heights_bottom_up :: proc(ctx: ^Context, node_idx: int) {
	node := &ctx.nodes[node_idx]

	// The target comes earlier in the tree, so its height is already resolved.
	if node.show_if != 0 && (node.show_if < 0 || !ctx.nodes[node.show_if].clamped_h) {
		hide_subtree(ctx, node_idx)
		return
	}

	if !node.is_group {
		// Input nodes: wrap text by words at resolved_w - prefix_w, compute
		// cursor position, and record logical-line starts for line numbers.
		if node.kind == .Input && node.resolved_w > 0 && !node.is_floating {
			prefix_w :=
				node.line_number_width if node.numbered_lines && node.line_number_width > 0 else visual_width(node.prefix)
			text_w := node.resolved_w - prefix_w
			if text_w < 1 {text_w = 1}

			// One wrap serves both the drawn rows and the cursor, so the
			// cursor can never land on a row the text is not drawn on.
			text := node.style.text
			lines := wrap_input_lines(text, text_w)
			wrap_node_text(node, lines[:])
			node.resolved_h = len(lines)
			if node.numbered_lines {
				node.row_line_no = make([dynamic]int, 0, len(lines), context.temp_allocator)
				line_no := 0
				for i in 0 ..< len(lines) {
					if wrap_row_starts_logical_line(text, lines[:], i) {
						line_no += 1
					}
					append(&node.row_line_no, line_no)
				}
			}

			cur := clamp(node.cursor_pos, 0, len(text))
			node.cursor_line = wrap_locate(lines[:], cur)
			row := lines[node.cursor_line]
			before := Wrap_Line {
				start = row.start,
				end   = min(cur, row.end),
			}
			node.cursor_col = visual_width(wrap_line_text(text, before))
		} else if len(node.style.text) > 0 && node.resolved_w > 0 && !node.is_floating {
			switch node.size.kind {
			case .Content, .Elastic:
				lines := wrap_lines(node.style.text, node.resolved_w)
				wrap_node_text(node, lines[:])
				node.resolved_h = len(lines)
				clamp_elastic_content(node)
			case .Fit_Text:
				lines := wrap_lines(node.style.text, node.resolved_w)
				wrap_node_text(node, lines[:])
				node.resolved_h = len(lines)
				if node.size.h > 0 {
					node.resolved_h = min(node.resolved_h, node.size.h)
				}
			case .Fixed:
				if node.size.h > 0 {
					node.resolved_h = node.size.h
				} else {
					node.resolved_h = 1
				}
			case .Fill:
				node.resolved_h = 0
			}
		} else {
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
	case .Content:
		node.resolved_h = node.content_h
	case .Elastic:
		node.resolved_h = node.content_h
		clamp_elastic_content(node)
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
	if node.hidden {return}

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
			if c.hidden {
				child = ctx.nodes[child].next_sibling
				continue
			}
			if !c.is_group && c.size.kind != .Fill {
				c.resolved_h = cap_elastic_height(c, inner_h)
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
		// A scroll container shows content taller than itself, so an Elastic
		// child keeps its content height there instead of being squeezed
		// into the viewport (rows past it would never be drawn).
		takes_share :: proc(parent, c: ^UI_Node) -> bool {
			if c.hidden {return false}
			return c.size.kind == .Fill || (c.size.kind == .Elastic && !parent.scroll.vertical)
		}

		fill_count := 0
		used := 0
		child := node.first_child
		for child != -1 {
			c := &ctx.nodes[child]
			if takes_share(node, c) {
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
				if takes_share(node, c) {
					h := base_h
					if extra > 0 {
						h += 1
						extra -= 1
					}
					h = cap_elastic_height(c, h)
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
			if c.hidden {
				child = c.next_sibling
				continue
			}
			// In horizontal groups, non-Fill leaves inherit the group's height
			// so that tall cells (e.g. sticker ligature) span the full row.
			if !c.is_group && c.size.kind != .Fill {
				c.resolved_h = cap_elastic_height(c, avail_h)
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

		// Focus: compute offset from focused child's position.
		if node.scroll_focus_id != 0 {
			child_top := 0
			child := node.first_child
			found := false
			for child != -1 {
				if ctx.nodes[child].id == node.scroll_focus_id {
					found = true
					break
				}
				child_top += ctx.nodes[child].resolved_h
				child = ctx.nodes[child].next_sibling
			}
			if found {
				child_h := ctx.nodes[child].resolved_h
				switch node.scroll.align {
				case .Bottom:
					// Anchor child's top at viewport top.
					node.scroll_offset = child_top
				case .Top:
					// Anchor child's bottom at viewport bottom.
					node.scroll_offset = child_top + child_h - node.resolved_h
				}
			}
		}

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
			// Resolve at the width the box will actually occupy so wrapped
			// text contributes its real height to the auto-fit height.
			resolve_widths(ctx, i, node.float_w)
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
		case .Bottom_Right:
			r = {
				_ctx_root_rect.x + _ctx_root_rect.w - node.float_w - node.offset_x,
				_ctx_root_rect.y + _ctx_root_rect.h - node.float_h - node.offset_y,
				node.float_w,
				node.float_h,
			}
		}

		node.calculated_rect = r
		node.resolved_w = r.w
		node.resolved_h = r.h

		if node.is_group && node.first_child != -1 {
			if !auto_fit_v {
				resolve_widths(ctx, i, r.w)
				resolve_heights_bottom_up(ctx, i)
			}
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
	if ctx.overlay_start < 0 {
		ctx.overlay_start = len(_ctx_commands)
	}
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
			if s.bg.channels.a > 0 {
				emit_fill(ctx, r, s.fg, s.bg)
			}
			emit_graphic(ctx, r, node.graphic_clip, node.graphic_path, s.bg)
		} else if s.bg.channels.a > 0 {
			emit_fill(ctx, r, s.fg, s.bg)
		}

		if s.fill_char != 0 && s.fg.channels.a > 0 {
			emit_fill(ctx, r, s.fg, s.bg, s.fill_char)
		}

		if s.draw_border {
			emit_border(ctx, r, s.fg, s.bg)
		}

		// Input nodes: render lines with per-row prefix / line number + cursor.
		if node.kind == .Input && len(node.wrapped_text) > 0 {
			pw := visual_width(node.prefix)
			cpw := visual_width(node.cont_prefix)
			if node.numbered_lines && node.line_number_width > 0 {
				pw = node.line_number_width
			}
			line_count := len(node.wrapped_text)
			co := node.clip_top
			for i in 0 ..< r.h {
				line_idx := co + i
				if line_idx >= line_count {line_idx = line_count - 1}
				line := node.wrapped_text[line_idx]

				p: string
				p_w: int
				use_prefix_fg := false
				if node.numbered_lines {
					p_w = pw
					line_no := 0
					if line_idx < len(node.row_line_no) {
						line_no = node.row_line_no[line_idx]
					}
					// Soft-wrapped rows normally leave the gutter blank. If
					// the logical line's first row scrolled out of the clipped
					// viewport, the top visible continuation row shows its
					// line number dimmed as a sticky indicator.
					is_cont :=
						line_idx > 0 &&
						line_idx < len(node.row_line_no) &&
						line_no == node.row_line_no[line_idx - 1]
					show_sticky := is_cont && i == 0
					if line_no > 0 && !is_cont {
						p = input_line_number_prefix(line_no, p_w)
						use_prefix_fg = true
					} else if line_no > 0 && show_sticky {
						p = input_line_number_prefix(line_no, p_w)
						use_prefix_fg = false
					} else {
						p = input_cont_prefix_padded(node.cont_prefix, p_w)
					}
				} else if line_idx == 0 {
					p = node.prefix
					p_w = pw
					use_prefix_fg = true
				} else {
					p = node.cont_prefix
					p_w = cpw
				}

				// Emit prefix.
				if p_w > 0 && len(p) > 0 {
					prefix_fg := node.cursor_fg
					if use_prefix_fg {
						if node.prefix_fg.channels.a > 0 {
							prefix_fg = node.prefix_fg
						}
					} else if node.cont_prefix_fg.channels.a > 0 {
						prefix_fg = node.cont_prefix_fg
					} else if node.prefix_fg.channels.a > 0 {
						prefix_fg = node.prefix_fg
					}
					emit_putstr(ctx, {r.x, r.y + i, p_w, 1}, p, prefix_fg, node.style.bg)
				}

				// Placeholder for an empty input: place it after the cursor cell.
				if len(node.style.text) == 0 &&
				   line_idx == 0 &&
				   len(node.placeholder) > 0 &&
				   r.w - p_w - 1 > 0 {
					placeholder_fg := node.placeholder_fg
					if placeholder_fg.channels.a == 0 {
						placeholder_fg = node.style.fg
					}
					emit_putstr(
						ctx,
						{r.x + p_w + 1, r.y + i, r.w - p_w - 1, 1},
						node.placeholder,
						placeholder_fg,
						node.style.bg,
					)
				}

				// Emit line text.
				if len(line) > 0 {
					emit_putstr(
						ctx,
						{r.x + p_w, r.y + i, r.w - p_w, 1},
						line,
						node.style.fg,
						node.style.bg,
						node.style.text_style,
					)
				}
			}

			// Emit cursor.
			cursor_vis := node.cursor_line - co
			if cursor_vis >= 0 && cursor_vis < r.h && node.cursor_line < line_count {
				cx := min(r.x + pw + node.cursor_col, r.x + r.w - 1)
				cy := r.y + cursor_vis
				line := node.wrapped_text[node.cursor_line]
				if node.cursor_col < visual_width(line) {
					// Find grapheme at cursor_col.
					graphemes, _, _, _ := utf8.decode_grapheme_clusters(
						line,
						true,
						context.temp_allocator,
					)
					byte_off := 0
					vis := 0
					gh_bytes := 0
					for gi in 0 ..< len(graphemes) {
						g := graphemes[gi]
						if vis + g.width > node.cursor_col {
							byte_off = g.byte_index
							gh_bytes =
								(graphemes[gi + 1].byte_index - g.byte_index) if gi + 1 < len(graphemes) else (len(line) - g.byte_index)
							break
						}
						vis += g.width
					}
					if gh_bytes > 0 && byte_off + gh_bytes <= len(line) {
						emit_putstr(
							ctx,
							{cx, cy, 1, 1},
							line[byte_off:byte_off + gh_bytes],
							node.cursor_fg,
							node.cursor_bg,
						)
					}
				} else {
					// Cursor at end of line — block.
					emit_putstr(ctx, {cx, cy, 1, 1}, " ", node.cursor_fg, node.cursor_bg)
				}

			}
		} else if len(node.wrapped_text) > 0 {
			line_count := len(node.wrapped_text)
			co := node.clip_top
			for i in 0 ..< r.h {
				// Repeat text for elastic nodes that have fewer lines than height.
				line_idx := co + i
				if line_idx >= line_count {
					line_idx = line_count - 1
				}
				line := node.wrapped_text[line_idx]
				if len(line) == 0 {continue}
				line_tw := visual_width(line)
				text_x := r.x
				switch s.align {
				case .Right:
					text_x = r.x + r.w - line_tw
				case .Center:
					text_x = r.x + (r.w - line_tw) / 2
				case .Left:
					text_x = r.x
				}
				clip_w := max(r.x + r.w - text_x, 0)
				emit_putstr(ctx, {text_x, r.y + i, clip_w, 1}, line, s.fg, s.bg, s.text_style)
			}
		} else if len(s.text) > 0 {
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
