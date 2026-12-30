package notcurses

import "core:c"
import libc "core:c/libc"
import "core:fmt"
import "core:strings"

Result :: enum c.int {
	Ok  = 0,
	Err = -1,
}

init :: proc() -> (^Notcurses, bool) {
	// We handle SIGWINCH ourselves via a self-pipe (see event_loop.odin);
	// notcurses' own handler can lose resize events when the process-directed
	// signal lands on a thread other than its input thread.
	opts := Notcurses_Options{flags = NCOPTION_NO_WINCH_SIGHANDLER}
	nc := _init(&opts, nil)
	return nc, nc != nil
}

destroy :: proc(nc: ^Notcurses) {
	_stop(nc)
}

stdplane :: proc(nc: ^Notcurses) -> ^Plane {
	return _stdplane(nc)
}

render :: proc(nc: ^Notcurses) -> bool {
	return _render(nc) == 0
}

refresh :: proc(nc: ^Notcurses) -> (int, int) {
	rows, cols: c.int
	_refresh(nc, &rows, &cols)
	return int(rows), int(cols)
}

get_nblock :: proc(nc: ^Notcurses) -> (u32, NcInput, bool) {
	ni: NcInput
	id := _get_nblock(nc, &ni)
	return id, ni, id != 0
}

get_blocking :: proc(nc: ^Notcurses) -> (u32, NcInput) {
	ni: NcInput
	id := _get_blocking(nc, &ni)
	return id, ni
}

// get_timeout blocks up to timeout_ms inside notcurses' own input layer for a
// codepoint or special key. Returns (id, input, ok) where ok is true on a real
// key, false on timeout. Unlike get_blocking, it returns on timeout so a
// reader loop can still check its own stop flag (clean shutdown).
get_timeout :: proc(nc: ^Notcurses, timeout_ms: u64) -> (u32, NcInput, bool) {
	ni: NcInput

	// notcurses_get() expects an ABSOLUTE deadline against CLOCK_MONOTONIC,
	// so read the current monotonic time and add the timeout to it.
	ts: libc.timespec
	_clock_gettime(CLOCK_MONOTONIC, &ts)

	ns := c.long((timeout_ms % 1000) * 1_000_000)
	ts.tv_nsec += ns
	if ts.tv_nsec >= 1_000_000_000 {
		ts.tv_sec += 1
		ts.tv_nsec -= 1_000_000_000
	}
	ts.tv_sec += libc.time_t(timeout_ms / 1000)

	id := _get_timeout(nc, &ts, &ni)
	if id == 0 {
		return 0, {}, false // timeout
	}
	return id, ni, true
}

mice_enable :: proc(nc: ^Notcurses, events: MouseEvents) -> bool {
	return _mice_enable(nc, u32(events)) == 0
}

putstr :: proc(p: ^Plane, s: string) -> bool {
	if len(s) == 0 {return true}
	cstr := strings.clone_to_cstring(sanitize_text(s), context.temp_allocator)
	return _putstr(p, cstr) >= 0
}

putstr_yx :: proc(p: ^Plane, y, x: int, s: string) -> bool {
	if len(s) == 0 {return true}
	cstr := strings.clone_to_cstring(sanitize_text(s), context.temp_allocator)
	return _putstr_yx(p, c.int(y), c.int(x), cstr) >= 0
}

erase :: proc(p: ^Plane) {
	_erase(p)
}

dim_yx :: proc(p: ^Plane) -> (rows: int, cols: int) {
	crows, ccols: c.int
	_dim_yx(p, &crows, &ccols)
	rows, cols = int(crows), int(ccols)
	return
}

set_fg_rgb :: proc(p: ^Plane, r, g, b: u8) -> bool {
	return _set_fg_rgb8(p, c.uint(r), c.uint(g), c.uint(b)) == 0
}

set_bg_rgb :: proc(p: ^Plane, r, g, b: u8) -> bool {
	return _set_bg_rgb8(p, c.uint(r), c.uint(g), c.uint(b)) == 0
}

set_fg_palindex :: proc(p: ^Plane, idx: int) -> bool {
	return _set_fg_palindex(p, c.int(idx)) == 0
}

set_bg_palindex :: proc(p: ^Plane, idx: int) -> bool {
	return _set_bg_palindex(p, c.int(idx)) == 0
}

set_style :: proc(p: ^Plane, style: Style) -> bool {
	return _set_styles(p, transmute(c.uint)style) == 0
}

clear_style :: proc(p: ^Plane) {
	_set_styles(p, 0)
}

set_fg_default :: proc(p: ^Plane) {
	_set_fg_default(p)
}

set_bg_default :: proc(p: ^Plane) {
	_set_bg_default(p)
}

cursor_move_yx :: proc(p: ^Plane, y, x: int) -> bool {
	return _cursor_move_yx(p, c.int(y), c.int(x)) == 0
}

pile_render :: proc(p: ^Plane) -> bool {
	return _pile_render(p) == 0
}

pile_rasterize :: proc(p: ^Plane) -> bool {
	return _pile_rasterize(p) == 0
}

plane_destroy :: proc(p: ^Plane) {
	_plane_destroy(p)
}

plane_create :: proc(parent: ^Plane, opts: ^NcplaneOptions) -> ^Plane {
	return _plane_create(parent, opts)
}

plane_move_yx :: proc(p: ^Plane, y, x: int) -> bool {
	return _plane_move_yx(p, c.int(y), c.int(x)) == 0
}

// set_base_transparent makes untouched cells of a plane fully transparent
// (empty glyph, transparent foreground and background) so lower planes and
// graphics show through.
set_base_transparent :: proc(p: ^Plane) -> bool {
	// channel bit pair: bg transparent | bg-default, fg transparent | fg-default
	channels := u64(0x6000000060000000)
	empty := strings.clone_to_cstring("", context.temp_allocator)
	return _set_base(p, empty, 0, channels) == 0
}

visual_from_file :: proc(file: string) -> (^Ncvisual, bool) {
	if len(file) == 0 {return nil, false}
	cstr := strings.clone_to_cstring(file, context.temp_allocator)
	v := _visual_from_file(cstr)
	return v, v != nil
}

visual_from_rgba :: proc(data: ^u32, rows, rowstride, cols: int) -> ^Ncvisual {
	return _visual_from_rgba(cast(rawptr)data, c.int(rows), c.int(rowstride), c.int(cols))
}

visual_decode :: proc(ncv: ^Ncvisual) -> bool {
	return _visual_decode(ncv) == 0
}

visual_blit :: proc(nc: ^Notcurses, ncv: ^Ncvisual, vopts: ^NcvisualOptions) -> (^Plane, bool) {
	p := _visual_blit(nc, ncv, vopts)
	return p, p != nil
}

visual_geom :: proc(ncv: ^Ncvisual) -> (Ncvgeom, bool) {
	geom: Ncvgeom
	// nc==nil fills only pixy/pixx with the true pixel geometry of ncv
	if _visual_geom(nil, ncv, nil, &geom) != 0 {
		return geom, false
	}
	return geom, true
}

visual_destroy :: proc(ncv: ^Ncvisual) {
	_visual_destroy(ncv)
}

can_pixel :: proc(nc: ^Notcurses) -> bool {
	return _check_pixel_support(nc) != 0
}

palette_size :: proc(nc: ^Notcurses) -> int {
	return int(_palette_size(nc))
}

capabilities :: proc(nc: ^Notcurses) -> Nc_Capabilities {
	caps := _capabilities(nc)
	if caps == nil {return {}}
	return caps^
}

canopen_images :: proc(nc: ^Notcurses) -> bool {
	return _canopen_images(nc)
}
