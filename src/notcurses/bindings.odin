package notcurses

import "core:c"

foreign import lib "system:notcurses"

Notcurses :: struct {}
Plane :: struct {}

KEY_MOD :: enum {
	SHIFT,
	ALT,
	CTRL,
	SUPER,
	HYPER,
	META,
	CAPSLOCK,
	NUMLOCK,
}


// NcInput :: struct {
// 	utf8:      cstring,
// 	garb:      ^u8,
// 	id:        u32,
// 	y:         c.int,
// 	x:         c.int,
// 	evtype:    EventType,
// 	modifiers: u32,
// 	xpx:       c.int,
// 	ypx:       c.int,
// 	eff_text:  ^u32,
// }

NcInput :: struct {
	id:        rune,
	x, y:      c.int,
	utf8:      [5]c.char,
	evtype:    EventType,
	modifiers: bit_set[KEY_MOD;c.uint],
	ypx, xpy:  c.int,
	eff_text:  [4]c.uint32_t,
}


Flags :: enum u64 {
	NoWinchSighup     = 1 << 0,
	NoAltScreen       = 1 << 1,
	NoFontChanges     = 1 << 2,
	NoQuitSighandlers = 1 << 3,
	NoClearBitfields  = 1 << 4,
	DrainInput        = 1 << 5,
	Marginless        = 1 << 6,
	SuppressBanners   = 1 << 7,
	NoRefCount        = 1 << 8,
	ClickablePlanes   = 1 << 10,
}

Style :: enum u32 {
	Bold      = 0x0001,
	Italic    = 0x0002,
	Underline = 0x0004,
	Strike    = 0x0020,
}

MouseEvents :: enum u32 {
	NoEvents   = 0,
	MoveEvents = 1,
	DragEvents = 2,
}

@(default_calling_convention = "c")
foreign lib {
	@(link_name = "notcurses_init")
	_init :: proc(opts: rawptr, fp: rawptr) -> ^Notcurses ---

	@(link_name = "notcurses_stop")
	_stop :: proc(nc: ^Notcurses) -> c.int ---

	@(link_name = "notcurses_stdplane")
	_stdplane :: proc(nc: ^Notcurses) -> ^Plane ---

	@(link_name = "notcurses_render")
	_render :: proc(nc: ^Notcurses) -> c.int ---

	@(link_name = "notcurses_refresh")
	_refresh :: proc(nc: ^Notcurses, rows, cols: ^c.int) -> c.int ---

	@(link_name = "notcurses_get_nblock")
	_get_nblock :: proc(nc: ^Notcurses, ni: ^NcInput) -> u32 ---

	@(link_name = "notcurses_get_blocking")
	_get_blocking :: proc(nc: ^Notcurses, ni: ^NcInput) -> u32 ---

	@(link_name = "notcurses_mice_enable")
	_mice_enable :: proc(nc: ^Notcurses, events: u32) -> c.int ---

	@(link_name = "ncplane_putstr_yx")
	_putstr_yx :: proc(p: ^Plane, y, x: c.int, s: cstring) -> c.int ---

	@(link_name = "ncplane_putstr")
	_putstr :: proc(p: ^Plane, s: cstring) -> c.int ---

	@(link_name = "ncplane_erase")
	_erase :: proc(p: ^Plane) ---

	@(link_name = "ncplane_dim_yx")
	_dim_yx :: proc(p: ^Plane, rows, cols: ^c.int) ---

	@(link_name = "ncplane_set_fg_rgb8")
	_set_fg_rgb8 :: proc(p: ^Plane, r, g, b: c.uint) -> c.int ---

	@(link_name = "ncplane_set_bg_rgb8")
	_set_bg_rgb8 :: proc(p: ^Plane, r, g, b: c.uint) -> c.int ---

	@(link_name = "ncplane_set_fg_palindex")
	_set_fg_palindex :: proc(p: ^Plane, idx: c.int) -> c.int ---

	@(link_name = "ncplane_set_bg_palindex")
	_set_bg_palindex :: proc(p: ^Plane, idx: c.int) -> c.int ---

	@(link_name = "ncplane_set_styles")
	_set_styles :: proc(p: ^Plane, style: c.uint) -> c.int ---

	@(link_name = "ncplane_set_fg_default")
	_set_fg_default :: proc(p: ^Plane) ---

	@(link_name = "ncplane_set_bg_default")
	_set_bg_default :: proc(p: ^Plane) ---

	@(link_name = "ncplane_cursor_move_yx")
	_cursor_move_yx :: proc(p: ^Plane, y, x: c.int) -> c.int ---

	@(link_name = "ncpile_render")
	_pile_render :: proc(p: ^Plane) -> c.int ---

	@(link_name = "ncpile_rasterize")
	_pile_rasterize :: proc(p: ^Plane) -> c.int ---
}
