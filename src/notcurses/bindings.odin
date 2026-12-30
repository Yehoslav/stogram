package notcurses

import "core:c"
import libc "core:c/libc"

foreign import lib "system:notcurses"

Notcurses :: struct {}
Plane :: struct {}

Notcurses_Options :: struct {
	termtype: cstring,
	loglevel: c.int,
	margin_t: c.uint,
	margin_r: c.uint,
	margin_b: c.uint,
	margin_l: c.uint,
	flags:    u64,
}

NCOPTION_NO_WINCH_SIGHANDLER :: u64(0x0004)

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

EventType :: enum c.int {
	Unknown = 0,
	Press   = 1,
	Repeat  = 2,
	Release = 3,
}

NcInput :: struct {
	id:        rune,
	y, x:      c.int,
	utf8:      [5]c.char,
	// Deprecated notcurses booleans: legacy input (notably ESC+key alt
	// combinations) sets these instead of `modifiers`.
	alt:       bool,
	shift:     bool,
	ctrl:      bool,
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

Style_Flag :: enum c.uint {
	Struck,
	Bold,
	Undercurl,
	Underline,
	Italic,
}

Style :: bit_set[Style_Flag;c.uint]

MouseEvents :: enum u32 {
	NoEvents   = 0,
	MoveEvents = 1,
	DragEvents = 2,
}

Nc_Capabilities :: struct {
	colors:            c.uint, // size of palette for indexed colors
	utf8:              bool,
	rgb:               bool, // 24-bit color supported?
	can_change_colors: bool,
	halfblocks:        bool,
	quadrants:         bool,
	sextants:          bool,
	octants:           bool,
	braille:           bool,
}

Ncvisual :: struct {
	details:    rawptr,
	data:       ^u32,
	pixx, pixy: c.uint,
	rowstride:  c.uint,
	owndata:    bool,
}

NcvisualOptions :: struct {
	n:              ^Plane,
	scaling:        c.int,
	y, x:           c.int,
	begy, begx:     c.uint,
	leny, lenx:     c.uint,
	blitter:        c.int,
	flags:          u64,
	transcolor:     u32,
	pxoffy, pxoffx: c.uint,
}

Ncscale :: enum c.int {
	None       = 0,
	Scale      = 1,
	Stretch    = 2,
	NoneHires  = 3,
	ScaleHires = 4,
}

Ncblitter :: enum c.int {
	Default = 0,
	_1x1    = 1,
	_2x1    = 2,
	_2x2    = 3,
	_3x2    = 4,
	_4x2    = 5,
	Braille = 6,
	Pixel   = 7,
	_4x1    = 8,
	_8x1    = 9,
}

Ncalign :: enum c.int {
	Unaligned = 0,
	Left      = 1,
	Center    = 2,
	Right     = 3,
}

NcvisualOption :: enum u64 {
	NoDegrade     = 0x0001,
	Blend         = 0x0002,
	HorAligned    = 0x0004,
	VerAligned    = 0x0008,
	AddAlpha      = 0x0010,
	ChildPlane    = 0x0020,
	NoInterpolate = 0x0040,
}

Ncvgeom :: struct {
	pixy, pixx:           c.uint,
	cdimy, cdimx:         c.uint,
	rpixy, rpixx:         c.uint,
	rcelly, rcellx:       c.uint,
	scaley, scalex:       c.uint,
	begy, begx:           c.uint,
	leny, lenx:           c.uint,
	maxpixely, maxpixelx: c.uint,
	blitter:              Ncblitter,
}

NcplaneOptions :: struct {
	y, x:               c.int,
	rows, cols:         c.uint,
	userptr:            rawptr,
	name:               cstring,
	resizecb:           rawptr,
	flags:              u64,
	margin_b, margin_r: c.uint,
}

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

	@(link_name = "notcurses_get")
	_get_timeout :: proc(nc: ^Notcurses, ts: ^libc.timespec, ni: ^NcInput) -> u32 ---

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

	@(link_name = "notcurses_check_pixel_support")
	_check_pixel_support :: proc(nc: ^Notcurses) -> c.int ---

	@(link_name = "notcurses_palette_size")
	_palette_size :: proc(nc: ^Notcurses) -> c.uint ---

	@(link_name = "notcurses_capabilities")
	_capabilities :: proc(nc: ^Notcurses) -> ^Nc_Capabilities ---

	@(link_name = "notcurses_canopen_images")
	_canopen_images :: proc(nc: ^Notcurses) -> bool ---

	@(link_name = "ncplane_destroy")
	_plane_destroy :: proc(p: ^Plane) ---

	@(link_name = "ncplane_create")
	_plane_create :: proc(parent: ^Plane, opts: ^NcplaneOptions) -> ^Plane ---

	@(link_name = "ncplane_move_yx")
	_plane_move_yx :: proc(p: ^Plane, y, x: c.int) -> c.int ---

	@(link_name = "ncplane_set_base")
	_set_base :: proc(p: ^Plane, egc: cstring, style: c.uint16_t, channels: u64) -> c.int ---

	@(link_name = "ncvisual_from_file")
	_visual_from_file :: proc(file: cstring) -> ^Ncvisual ---

	@(link_name = "ncvisual_from_rgba")
	_visual_from_rgba :: proc(rgba: rawptr, rows: c.int, rowstride: c.int, cols: c.int) -> ^Ncvisual ---

	@(link_name = "ncvisual_decode")
	_visual_decode :: proc(ncv: ^Ncvisual) -> c.int ---

	@(link_name = "ncvisual_blit")
	_visual_blit :: proc(nc: ^Notcurses, ncv: ^Ncvisual, vopts: ^NcvisualOptions) -> ^Plane ---

	@(link_name = "ncvisual_geom")
	_visual_geom :: proc(nc: ^Notcurses, ncv: ^Ncvisual, vopts: ^NcvisualOptions, geom: ^Ncvgeom) -> c.int ---

	@(link_name = "ncvisual_destroy")
	_visual_destroy :: proc(ncv: ^Ncvisual) ---
}

// clock_gettime on CLOCK_MONOTONIC, used to compute the absolute deadline that
// notcurses_get() expects. In libc since glibc 2.17 (no -lrt needed).
CLOCK_MONOTONIC :: c.int(1)

foreign import c_lib "system:c"

@(default_calling_convention = "c")
foreign c_lib {
	@(link_name = "clock_gettime")
	_clock_gettime :: proc(clock_id: c.int, tp: ^libc.timespec) -> c.int ---
}
