package tui_layout

import "core:c"
import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

import nc "../notcurses"

// render_commands rasterizes the flat Render_Command list to a plane. It only
// draws what it is told; all geometry and alignment decisions were made by the
// solver or content emitters upstream.
//
// Overlay (floating) commands are rendered onto a transparent child plane
// created after all graphic planes, so modals and panels always sit above
// images/stickers while the rest of the screen still shows through.
render_commands :: proc(ctx: ^Context, pl: ^nc.Plane, ncs: ^nc.Notcurses) {
	split := ctx.overlay_start
	if split < 0 || split > _ctx_command_count {
		split = _ctx_command_count
	}

	// Cached graphic planes start unused; render_graphic marks the ones this
	// frame still references. Unreferenced entries are destroyed at the end.
	for i in 0 ..< _ctx_graphic_plane_count {
		_ctx_graphic_planes[i].used = false
	}

	if _ctx_overlay_plane != nil {
		nc.plane_destroy(_ctx_overlay_plane)
		_ctx_overlay_plane = nil
	}

	for i in 0 ..< split {
		render_command(ctx, pl, ncs, _ctx_commands[i])
	}

	if split < _ctx_command_count {
		rows, cols := nc.dim_yx(pl)
		overlay := nc.plane_create(
			pl,
			&nc.NcplaneOptions {
				y = 0,
				x = 0,
				rows = c.uint(rows),
				cols = c.uint(cols),
			},
		)
		target := overlay if overlay != nil else pl
		if overlay != nil {
			nc.set_base_transparent(overlay)
		}
		for i in split ..< _ctx_command_count {
			render_command(ctx, target, ncs, _ctx_commands[i])
		}
		if overlay != nil {
			_ctx_overlay_plane = overlay
		}
	}

	// Prune graphic planes that were not referenced this frame.
	i := 0
	for i < _ctx_graphic_plane_count {
		if _ctx_graphic_planes[i].used {
			i += 1
			continue
		}
		free_graphic_entry(&_ctx_graphic_planes[i])
		last := _ctx_graphic_plane_count - 1
		if i != last {
			_ctx_graphic_planes[i] = _ctx_graphic_planes[last]
		}
		_ctx_graphic_planes[last] = {}
		_ctx_graphic_plane_count -= 1
	}
}

@(private)
render_command :: proc(
	ctx: ^Context,
	pl: ^nc.Plane,
	ncs: ^nc.Notcurses,
	cmd: Render_Command,
) {
	switch cmd.kind {
	case .PutStr:
		render_putstr(pl, cmd)
	case .Fill_Rect:
		render_fill(pl, cmd)
	case .Border:
		render_border(pl, cmd)
	case .Render_Graphic:
		render_graphic(ctx, pl, ncs, cmd)
	}
}

@(private)
apply_cmd_fg :: proc(pl: ^nc.Plane, c: UI_Color) {
	if c.mode == .Palette {
		nc.set_fg_palindex(pl, int(c.palindex))
	} else {
		nc.set_fg_rgb(pl, c.channels[0], c.channels[1], c.channels[2])
	}
}

@(private)
apply_cmd_bg :: proc(pl: ^nc.Plane, c: UI_Color) {
	if c.mode == .Palette {
		nc.set_bg_palindex(pl, int(c.palindex))
	} else {
		nc.set_bg_rgb(pl, c.channels[0], c.channels[1], c.channels[2])
	}
}

@(private)
render_putstr :: proc(pl: ^nc.Plane, c: Render_Command) {
	if c.rect.w <= 0 || c.rect.h <= 0 {return}
	if c.rect.x < 0 || c.rect.y < 0 {return}

	if c.fg.channels.a > 0 {
		apply_cmd_fg(pl, c.fg)
	}
	if c.bg.channels.a > 0 {
		apply_cmd_bg(pl, c.bg)
	}
	if c.text_style != {} {
		nc.set_style(pl, c.text_style)
	}

	line_y := c.rect.y
	rest := c.text
	for line_y < c.rect.y + c.rect.h {
		nl := strings.index_byte(rest, '\n')
		line: string
		if nl < 0 {
			line = rest
			rest = ""
		} else {
			line = rest[:nl]
			rest = rest[nl + 1:]
		}
		text := truncate_to_width(line, c.rect.w)
		if len(text) > 0 {
			nc.putstr_yx(pl, line_y, c.rect.x, text)
		}
		line_y += 1
		if nl < 0 {break}
	}

	if c.text_style != {} {
		nc.clear_style(pl)
	}
	if c.fg.channels.a > 0 {
		nc.set_fg_default(pl)
	}
	if c.bg.channels.a > 0 {
		nc.set_bg_default(pl)
	}
}

@(private)
render_fill :: proc(pl: ^nc.Plane, c: Render_Command) {
	if c.rect.w <= 0 || c.rect.h <= 0 {return}
	if c.rect.x < 0 || c.rect.y < 0 {return}

	if c.fill_char == 0 {
		if c.bg.channels.a <= 0 {return}
		apply_cmd_bg(pl, c.bg)
		for dy in 0 ..< c.rect.h {
			nc.putstr_yx(pl, c.rect.y + dy, c.rect.x, fmt.tprintf("%*s", c.rect.w, " "))
		}
		nc.set_bg_default(pl)
		return
	}

	if c.fg.channels.a <= 0 {return}
	apply_cmd_fg(pl, c.fg)
	encoded, n_bytes := utf8.encode_rune(c.fill_char)
	fill_buf := make([]u8, c.rect.w * n_bytes, context.temp_allocator)
	for i in 0 ..< c.rect.w {
		copy(fill_buf[i * n_bytes:], encoded[:n_bytes])
	}
	line := string(fill_buf)
	for dy in 0 ..< c.rect.h {
		nc.putstr_yx(pl, c.rect.y + dy, c.rect.x, line)
	}
	nc.set_fg_default(pl)
}

@(private)
render_border :: proc(pl: ^nc.Plane, c: Render_Command) {
	r := c.rect
	if r.w < 2 || r.h < 2 {return}
	if r.x < 0 || r.y < 0 {return}

	if c.fg.channels.a > 0 {
		apply_cmd_fg(pl, c.fg)
	}
	if c.bg.channels.a > 0 {
		apply_cmd_bg(pl, c.bg)
	}

	for x in r.x ..< r.x + r.w {
		nc.putstr_yx(pl, r.y, x, "─")
		nc.putstr_yx(pl, r.y + r.h - 1, x, "─")
	}
	for y in r.y ..< r.y + r.h {
		nc.putstr_yx(pl, y, r.x, "│")
		nc.putstr_yx(pl, y, r.x + r.w - 1, "│")
	}
	nc.putstr_yx(pl, r.y, r.x, "┌")
	nc.putstr_yx(pl, r.y, r.x + r.w - 1, "┐")
	nc.putstr_yx(pl, r.y + r.h - 1, r.x, "└")
	nc.putstr_yx(pl, r.y + r.h - 1, r.x + r.w - 1, "┘")

	if c.fg.channels.a > 0 {
		nc.set_fg_default(pl)
	}
	if c.bg.channels.a > 0 {
		nc.set_bg_default(pl)
	}
}

@(private)
remove_graphic_slot :: proc(index: int) {
	free_graphic_entry(&_ctx_graphic_planes[index])
	last := _ctx_graphic_plane_count - 1
	if index != last {
		_ctx_graphic_planes[index] = _ctx_graphic_planes[last]
	}
	_ctx_graphic_planes[last] = {}
	_ctx_graphic_plane_count -= 1
}

@(private)
render_graphic :: proc(ctx: ^Context, pl: ^nc.Plane, ncs: ^nc.Notcurses, cmd: Render_Command) {
	if cmd.rect.w <= 0 || cmd.rect.h <= 0 {return}
	if cmd.rect.x < 0 || cmd.rect.y < 0 {return}
	path := cmd.text
	if len(path) == 0 {return}

	vis := cmd.rect
	if cmd.clip.w > 0 && cmd.clip.h > 0 {
		vis = intersect_rect(cmd.rect, cmd.clip)
	}
	if vis.w <= 0 || vis.h <= 0 {return}
	if vis.x < 0 || vis.y < 0 {return}

	full := vis == cmd.rect

	// Reuse an existing plane/sprixel when the graphic is unchanged, or move it
	// when the same fully-visible image just shifted (e.g. scrolling). Keeping
	// the sprixel quiescent avoids destroy/blit churn and stale sixel pixels.
	for i in 0 ..< _ctx_graphic_plane_count {
		e := &_ctx_graphic_planes[i]
		if e.used || e.plane == nil {continue}
		if e.path != path {continue}
		if e.rect == cmd.rect && e.vis == vis {
			e.used = true
			return
		}
		if full && e.rect == e.vis && e.rect.w == cmd.rect.w && e.rect.h == cmd.rect.h {
			if e.vis.x != vis.x || e.vis.y != vis.y {
				_ = nc.plane_move_yx(e.plane, vis.y, vis.x)
			}
			e.rect = vis
			e.vis = vis
			e.used = true
			return
		}
	}

	// A stale plane for the same path is replaced below; free it now so both
	// the old and new sprixel never overlap in the same render.
	i := 0
	for i < _ctx_graphic_plane_count {
		if !_ctx_graphic_planes[i].used && _ctx_graphic_planes[i].path == path {
			remove_graphic_slot(i)
			continue
		}
		i += 1
	}

	v, v_ok := nc.visual_from_file(path)
	if !v_ok {return}

	child := nc.plane_create(
		pl,
		&nc.NcplaneOptions {
			y = c.int(vis.y),
			x = c.int(vis.x),
			rows = c.uint(vis.h),
			cols = c.uint(vis.w),
		},
	)
	if child != nil {
		if vis == cmd.rect {
			vopts: nc.NcvisualOptions
			if nc.can_pixel(ncs) {
				vopts = nc.NcvisualOptions {
					n       = child,
					scaling = c.int(nc.Ncscale.Scale),
					blitter = c.int(nc.Ncblitter.Pixel),
					flags   = u64(nc.NcvisualOption.NoDegrade),
				}
			} else {
				vopts = nc.NcvisualOptions {
					n       = child,
					scaling = c.int(nc.Ncscale.Scale),
					blitter = c.int(nc.Ncblitter.Default),
				}
			}
			nc.visual_blit(ncs, v, &vopts)
		} else {
			// Partial visibility: crop the visible rows from the source image
			// and blit the cropped portion.  The subregion (begy/begx/leny/lenx)
			// fields in ncvisual_options are applied *after* scale_visual resizes
			// the image to the plane, so they can't be used for viewport
			// clipping.  We extract the visible rows manually and blit the
			// result with SCALE, which maps the cropped data to the vis cells.
			pixx := int(v.pixx)
			pixy := int(v.pixy)
			if pixx > 0 && pixy > 0 && v.data != nil {
				px_per_row := int(v.rowstride) / 4
				full_h := cmd.rect.h
				if full_h > 0 {
					vis_top := vis.y - cmd.rect.y
					vis_h := vis.h
					begy_px := vis_top * pixy / full_h
					endy_px := (vis_top + vis_h) * pixy / full_h
					if begy_px < 0 {begy_px = 0}
					if endy_px > pixy {endy_px = pixy}
					if endy_px > begy_px {
						crop_h := endy_px - begy_px
						dst := make([]u32, pixx * crop_h, context.temp_allocator)
						src := transmute([^]u32)v.data
						for row in 0 ..< crop_h {
							si := (begy_px + row) * px_per_row
							di := row * pixx
							for k in 0 ..< pixx {
								dst[di + k] = src[si + k]
							}
						}
						cropped := nc.visual_from_rgba(&dst[0], crop_h, pixx * 4, pixx)
						if cropped != nil {
							defer nc.visual_destroy(cropped)
							vopts: nc.NcvisualOptions
							if nc.can_pixel(ncs) {
								vopts = nc.NcvisualOptions {
									n       = child,
									scaling = c.int(nc.Ncscale.Scale),
									blitter = c.int(nc.Ncblitter.Pixel),
									flags   = u64(nc.NcvisualOption.NoDegrade),
								}
							} else {
								vopts = nc.NcvisualOptions {
									n       = child,
									scaling = c.int(nc.Ncscale.Scale),
									blitter = c.int(nc.Ncblitter.Default),
								}
							}
							nc.visual_blit(ncs, cropped, &vopts)
						}
					}
				}
			}
		}
		slot := -1
		for i in 0 ..< _ctx_graphic_plane_count {
			if !_ctx_graphic_planes[i].used {
				free_graphic_entry(&_ctx_graphic_planes[i])
				slot = i
				break
			}
		}
		if slot < 0 && _ctx_graphic_plane_count < MAX_GRAPHIC_PLANES {
			slot = _ctx_graphic_plane_count
			_ctx_graphic_plane_count += 1
		}
		if slot >= 0 {
			_ctx_graphic_planes[slot] = Graphic_Cache_Entry {
				plane = child,
				path  = strings.clone(path),
				rect  = cmd.rect,
				vis   = vis,
				used  = true,
			}
		} else {
			// Keep the plane count bounded: destroy any untracked plane
			// instead of leaking it until process exit.
			nc.plane_destroy(child)
		}
	}
	nc.visual_destroy(v)
}

// truncate_to_width returns a slice of s that fits within max_w visual cells.
// It never allocates: the result aliases s (graphemes are decoded on a temp
// allocator only when truncation is actually needed).
@(private)
truncate_to_width :: proc(s: string, max_w: int) -> string {
	if max_w < 1 || len(s) == 0 {return ""}
	_, _, w := utf8.grapheme_count(s)
	if w <= max_w {return s}

	graphemes, _, _, _ := utf8.decode_grapheme_clusters(s, true, context.temp_allocator)
	byte_pos := 0
	vis := 0
	for i := 0; i < len(graphemes); i += 1 {
		g := graphemes[i]
		if vis + g.width > max_w {break}
		vis += g.width
		gb :=
			(graphemes[i + 1].byte_index - g.byte_index) if i + 1 < len(graphemes) else (len(s) - g.byte_index)
		byte_pos += gb
	}
	return s[:byte_pos]
}
