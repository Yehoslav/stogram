package main

import nc "notcurses"

Color :: struct {
	r, g, b: u8,
}

set_fg :: proc(pl: ^nc.Plane, c: Color) {nc.set_fg_rgb(pl, c.r, c.g, c.b)}
set_bg :: proc(pl: ^nc.Plane, c: Color) {nc.set_bg_rgb(pl, c.r, c.g, c.b)}
reset_fg :: proc(pl: ^nc.Plane) {nc.set_fg_default(pl)}
reset_bg :: proc(pl: ^nc.Plane) {nc.set_bg_default(pl)}

base_fg :: proc(pl: ^nc.Plane, focused: bool) {
	if focused {reset_fg(pl)} else {set_fg(pl, GRAY)}
}

// Arcoiris iTerm2 theme — https://github.com/mbadolato/iTerm2-Color-Schemes
ANSI_BLACK :: Color{51, 51, 51}
ANSI_RED :: Color{218, 39, 0}
ANSI_GREEN :: Color{18, 194, 88}
ANSI_YELLOW :: Color{255, 198, 86}
ANSI_BLUE :: Color{81, 139, 252}
ANSI_MAGENTA :: Color{227, 123, 217}
ANSI_CYAN :: Color{99, 250, 213}
ANSI_WHITE :: Color{186, 178, 178}
ANSI_BRIGHT_BLACK :: Color{119, 119, 119}
ANSI_BRIGHT_RED :: Color{255, 185, 185}
ANSI_BRIGHT_GREEN :: Color{227, 246, 170}
ANSI_BRIGHT_YELLOW :: Color{255, 221, 170}
ANSI_BRIGHT_BLUE :: Color{179, 232, 243}
ANSI_BRIGHT_MAGENTA :: Color{203, 186, 249}
ANSI_BRIGHT_CYAN :: Color{188, 255, 199}
ANSI_BRIGHT_WHITE :: Color{239, 239, 239}

BG :: Color{32, 31, 30}
FG :: Color{238, 228, 217}
BOLD :: Color{255, 255, 255}
CURSOR :: Color{122, 28, 28}
CURSOR_TEXT :: Color{255, 251, 242}
SELECTION :: Color{37, 82, 74}
SELECTED_TEXT :: Color{243, 255, 253}
BADGE :: Color{255, 38, 0}
CURSOR_GUIDE :: Color{179, 236, 255}
LINK :: Color{179, 232, 243}
TAB :: Color{59, 66, 82}
UNDERLINE :: Color{89, 97, 129}

// ── Incoming message palette (blue/cool family) ──
IN_NAME :: Color{123, 233, 129} // https://oklch.com/#0.8442,0.1743,144.77,100
IN_TEXT :: Color{181, 215, 181} // https://oklch.com/#0.8442,0.059,144.77,100
IN_REPLY :: Color{125, 157, 125} // https://oklch.com/#0.6642,0.059,144.77,100

// ── Outgoing message palette (neutral family) ──
OUT_NAME :: Color{208, 175, 141} // https://oklch.com/#0.7742,0.0593,67.67,100
OUT_TEXT :: Color{190, 179, 168} // https://oklch.com/#0.7742,0.02,67.67,100
OUT_REPLY :: Color{150, 139, 129} // even dimmer

// Legacy aliases (non-message uses)
CYAN :: ANSI_CYAN
CYAN_DIM :: ANSI_BLUE
PURPLE :: ANSI_BRIGHT_MAGENTA
PURPLE_DIM :: TAB
STATUS_GRAY :: ANSI_BRIGHT_BLACK
GRAY_DIM :: STATUS_GRAY
GRAY :: STATUS_GRAY
GRAY_LIGHT :: ANSI_WHITE
GRAY_DARK :: ANSI_BLACK
GRAY_DARKER :: GRAY_DARK
SELECT_BG :: SELECTION
CURSOR_BG :: Color{25, 55, 50}

ONLINE_GREEN  :: ANSI_GREEN
ONLINE_YELLOW :: ANSI_YELLOW
UNREAD_DOT    :: ANSI_CYAN
FORWARD_TEXT  :: GRAY
EDITED_TEXT   :: ANSI_BRIGHT_BLACK
STATUS_READ   :: ANSI_BRIGHT_BLACK
