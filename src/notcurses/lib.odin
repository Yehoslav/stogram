package notcurses

import "core:c"
import "core:fmt"

EventType :: enum c.int {
	Unknown = 0,
	Press   = 1,
	Repeat  = 2,
	Release = 3,
}

Result :: enum c.int {
	Ok  = 0,
	Err = -1,
}

init :: proc() -> (^Notcurses, bool) {
	nc := _init(nil, nil)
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

mice_enable :: proc(nc: ^Notcurses, events: MouseEvents) -> bool {
	return _mice_enable(nc, u32(events)) == 0
}

putstr :: proc(p: ^Plane, s: string) -> bool {
	if len(s) == 0 {return true}
	return _putstr(p, cstring(raw_data(s))) >= 0
}

putstr_yx :: proc(p: ^Plane, y, x: int, s: string) -> bool {
	if len(s) == 0 {return true}
	return _putstr_yx(p, c.int(y), c.int(x), cstring(raw_data(s))) >= 0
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
	return _set_styles(p, c.uint(style)) == 0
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
