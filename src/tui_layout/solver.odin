package tui_layout

import "core:strings"
import "core:unicode/utf8"

solve :: proc(ctx: ^Context) {
	if len(ctx.nodes) == 0 {return}

	resolve_widths(ctx, 0, _ctx_root_rect.w)
	resolve_heights_bottom_up(ctx, 0)
	resolve_heights_top_down(ctx, 0, _ctx_root_rect.h)
	resolve_scroll(ctx)
	resolve_positions(ctx, 0, _ctx_root_rect)
	resolve_floating(ctx)
	update_layout_cache(ctx)
}

update_layout_cache :: proc(ctx: ^Context) {
	clear(&ctx.layout_cache)
	clear(&ctx.clamped_cache)
	for i in 0 ..< len(ctx.nodes) {
		n := &ctx.nodes[i]
		if n.id != 0 {
			ctx.layout_cache[n.id] = n.calculated_rect
			ctx.clamped_cache[n.id] = n.clamped_h
		}
	}
}

@(private)
visual_width :: proc(s: string) -> int {
	_, _, w := utf8.grapheme_count(s)
	return w
}

// wrap_text wraps text to fit within max_w visual columns. Hard newlines
// are preserved as paragraph breaks. Returns one string per output line,
// joined with '\n' for rendering. The result is allocated on context.temp_allocator.
@(private)
wrap_text :: proc(text: string, max_w: int) -> string {
	if max_w < 1 || len(text) == 0 do return text

	lines := make([dynamic]string, 0, 8, context.temp_allocator)
	rest := text
	for {
		nl := strings.index_byte(rest, '\n')
		para: string
		if nl < 0 {
			para = rest
			rest = ""
		} else {
			para = rest[:nl]
			rest = rest[nl + 1:]
		}

		words := make([dynamic]string, 0, 8, context.temp_allocator)
		ws := 0
		for i := 0; i <= len(para); i += 1 {
			if i == len(para) || para[i] == ' ' || para[i] == '\t' {
				if i > ws do append(&words, para[ws:i])
				if i == ws do append(&words, "")
				ws = i + 1
			}
		}

		if len(words) == 0 {
			append(&lines, "")
			if len(rest) == 0 do break
			continue
		}

		acc := make([dynamic]string, 0, 8, context.temp_allocator)
		acc_rw := 0

		for wi := 0; wi < len(words); wi += 1 {
			wrd := words[wi]
			w_vis_w := visual_width(wrd)
			need := w_vis_w
			if acc_rw > 0 do need += 1

			if acc_rw + need > max_w && acc_rw > 0 {
				append(&lines, strings.join(acc[:], "", context.temp_allocator))
				clear(&acc)
				acc_rw = 0
			}

			if acc_rw > 0 do append(&acc, " ")
			append(&acc, wrd)
			acc_rw += need
		}

		if len(acc) > 0 {
			append(&lines, strings.join(acc[:], "", context.temp_allocator))
		}

		if len(rest) == 0 do break
	}
	// If text ended with \n, trailing newline was consumed by the split
	// but not preserved. Append an empty line so split_lines yields the
	// correct number of lines.
	if len(text) > 0 && text[len(text) - 1] == '\n' {
		append(&lines, "")
	}
	return strings.join(lines[:], "\n", context.temp_allocator)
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

@(private)
resolve_heights_bottom_up :: proc(ctx: ^Context, node_idx: int) {
	node := &ctx.nodes[node_idx]

	if !node.is_group {
		// Input nodes: wrap text at resolved_w - prefix_w, compute cursor position.
		if node.kind == .Input && node.resolved_w > 0 && !node.is_floating {
			prefix_w := visual_width(node.prefix)
			text_w := node.resolved_w - prefix_w
			if text_w < 1 {text_w = 1}

			if len(node.style.text) > 0 {
				// Wrap full text for rendering.
				parts := strings.split_lines(
					wrap_text(node.style.text, text_w),
					context.temp_allocator,
				)
				node.wrapped_text = make([dynamic]string, 0, len(parts), context.temp_allocator)
				for p in parts {append(&node.wrapped_text, p)}
			} else {
				node.wrapped_text = make([dynamic]string, 1, context.temp_allocator)
				node.wrapped_text[0] = ""
			}
			node.resolved_h = max(len(node.wrapped_text), 1)

			// Compute cursor line and column from cursor_pos.
			if node.cursor_pos > 0 && node.cursor_pos <= len(node.style.text) {
				before := node.style.text[:node.cursor_pos]
				wtext := wrap_text(before, text_w)
				bp := strings.split_lines(wtext, context.temp_allocator)
				node.cursor_line = len(bp) - 1
				if node.cursor_line < 0 {node.cursor_line = 0}
				if len(bp) > 0 {
					node.cursor_col = visual_width(bp[len(bp) - 1])
				}
			} else {
				node.cursor_line = 0
				node.cursor_col = 0
			}
		} else if len(node.style.text) > 0 && node.resolved_w > 0 && !node.is_floating {
			switch node.size.kind {
			case .Content, .Elastic:
				parts := strings.split_lines(
					wrap_text(node.style.text, node.resolved_w),
					context.temp_allocator,
				)
				node.wrapped_text = make([dynamic]string, 0, len(parts), context.temp_allocator)
				for p in parts {append(&node.wrapped_text, p)}
				node.resolved_h = max(len(node.wrapped_text), 1)
				if node.size.kind == .Elastic &&
				   node.size.max_h > 0 &&
				   node.resolved_h > node.size.max_h {
					node.resolved_h = node.size.max_h
					node.clamped_h = true
				}
			case .Fit_Text:
				parts := strings.split_lines(
					wrap_text(node.style.text, node.resolved_w),
					context.temp_allocator,
				)
				node.wrapped_text = make([dynamic]string, 0, len(parts), context.temp_allocator)
				for p in parts {append(&node.wrapped_text, p)}
				node.resolved_h = max(len(node.wrapped_text), 1)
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
		if node.size.max_h > 0 && node.resolved_h > node.size.max_h {
			node.resolved_h = node.size.max_h
			node.clamped_h = true
		}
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
					if c.size.kind == .Elastic && c.size.max_h > 0 && h > c.size.max_h {
						h = c.size.max_h
						c.clamped_h = true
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
			if !c.is_group && c.size.kind != .Fill {
				c.resolved_h = avail_h
				if c.size.kind == .Elastic && c.size.max_h > 0 && c.resolved_h > c.size.max_h {
					c.resolved_h = c.size.max_h
					c.clamped_h = true
				}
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
	if ctx.overlay_start < 0 {
		ctx.overlay_start = _ctx_command_count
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

		// Input nodes: render lines with prefix + cursor.
		if node.kind == .Input && len(node.wrapped_text) > 0 {
			pw := visual_width(node.prefix)
			cpw := visual_width(node.cont_prefix)
			line_count := len(node.wrapped_text)
			co := ctx.clip_offsets[node_idx]
			for i in 0 ..< r.h {
				line_idx := co + i
				if line_idx >= line_count {line_idx = line_count - 1}
				line := node.wrapped_text[line_idx]

				// Choose prefix: first line of text gets prefix, rest get cont_prefix.
				p: string
				p_w: int
				if line_idx == 0 {
					p = node.prefix
					p_w = pw
				} else {
					p = node.cont_prefix
					p_w = cpw
				}

				// Emit prefix.
				if p_w > 0 && len(p) > 0 {
					emit_putstr(ctx, {r.x, r.y + i, p_w, 1}, p, node.cursor_fg, node.style.bg)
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
			co := ctx.clip_offsets[node_idx]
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
