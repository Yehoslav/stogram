package main

import nc "notcurses"

Color :: struct { r, g, b: u8 }

set_fg :: proc(pl: ^nc.Plane, c: Color) { nc.set_fg_rgb(pl, c.r, c.g, c.b) }
set_bg :: proc(pl: ^nc.Plane, c: Color) { nc.set_bg_rgb(pl, c.r, c.g, c.b) }
reset_fg :: proc(pl: ^nc.Plane) { nc.set_fg_default(pl) }
reset_bg :: proc(pl: ^nc.Plane) { nc.set_bg_default(pl) }

base_fg :: proc(pl: ^nc.Plane, focused: bool) {
	if focused {reset_fg(pl)} else {set_fg(pl, GRAY)}
}

CYAN        :: Color{0, 200, 255}
CYAN_DIM    :: Color{0, 180, 220}
PURPLE      :: Color{180, 160, 220}
PURPLE_DIM  :: Color{45, 25, 65}
STATUS_GRAY :: Color{130, 130, 130}
GRAY_DIM    :: Color{100, 100, 100}
GRAY        :: Color{120, 120, 120}
GRAY_LIGHT  :: Color{180, 180, 180}
GRAY_DARK   :: Color{80, 80, 80}
GRAY_DARKER :: Color{50, 50, 50}
SELECT_BG   :: Color{60, 60, 100}
CURSOR_BG   :: Color{50, 50, 80}
