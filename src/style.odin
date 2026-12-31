package main

import nc "notcurses"
import tui "tui_layout"

UI_Color :: tui.UI_Color
Alpha_Mode :: tui.Alpha_Mode
color_rgb :: tui.color_rgb
color_palette :: tui.color_palette
color_transparent :: tui.color_transparent
color_default :: tui.color_default

Text_Style_Bit :: enum {
	Bold,
	Italic,
	Underline,
	Strikethrough,
}

Text_Style :: distinct bit_set[Text_Style_Bit]

UI_Style :: struct {
	fg:         UI_Color,
	bg:         UI_Color,
	text_style: Text_Style,
}

UI_Theme :: struct {
	// ── Base UI ──
	bg_base:          UI_Color,
	bg_surface:       UI_Color,
	bg_elevated:      UI_Color,
	text_primary:     UI_Color,
	text_secondary:   UI_Color,
	text_dim:         UI_Color,
	accent:           UI_Color,
	accent_dim:       UI_Color,

	// ── Borders & Separators ──
	border:           UI_Color,
	border_focused:   UI_Color,
	ligature:         UI_Color,

	// ── Selection & Cursor ──
	selection_bg:     UI_Color,
	cursor_bg:        UI_Color,
	cursor_fg:        UI_Color,

	// ── Status ──
	status_accent:    UI_Color,
	online_green:     UI_Color,
	online_yellow:    UI_Color,

	// ── Message Bubbles ──
	in_name:          UI_Color,
	in_text:          UI_Color,
	in_reply:         UI_Color,
	out_name:         UI_Color,
	out_text:         UI_Color,
	out_reply:        UI_Color,

	// ── Message Meta ──
	forwarded_text:   UI_Color,
	edited_text:      UI_Color,
	unread_dot:       UI_Color,
	status_read:      UI_Color,
	pending_text:     UI_Color,
	reaction_bg:      UI_Color,

	// ── Input Box ──
	input_bg:         UI_Color,
	input_fg:         UI_Color,
	input_cursor_bg:  UI_Color,
	input_cursor_fg:  UI_Color,
	input_context:    UI_Color,

	// ── Modal ──
	modal_bg:         UI_Color,
	modal_title:      UI_Color,
	modal_option:     UI_Color,
	modal_hint:       UI_Color,

	// ── Chat List ──
	chat_selected_bg: UI_Color,
}

// ── Notcurses application ──

apply_fg :: proc(pl: ^nc.Plane, c: UI_Color) {
	switch c.mode {
	case .Default, .Transparent:
		nc.set_fg_default(pl)
	case .Palette:
		nc.set_fg_palindex(pl, int(c.palindex))
	case .Opaque, .Blend:
		nc.set_fg_rgb(pl, c.channels.r, c.channels.g, c.channels.b)
	}
}

apply_bg :: proc(pl: ^nc.Plane, c: UI_Color) {
	switch c.mode {
	case .Default, .Transparent:
		nc.set_bg_default(pl)
	case .Palette:
		nc.set_bg_palindex(pl, int(c.palindex))
	case .Opaque, .Blend:
		nc.set_bg_rgb(pl, c.channels.r, c.channels.g, c.channels.b)
	}
}

reset_fg :: proc(pl: ^nc.Plane) {nc.set_fg_default(pl)}
reset_bg :: proc(pl: ^nc.Plane) {nc.set_bg_default(pl)}

apply_style :: proc(pl: ^nc.Plane, s: UI_Style) {
	apply_fg(pl, s.fg)
	apply_bg(pl, s.bg)
	if s.text_style != {} {
		ns: nc.Style
		if .Bold in s.text_style {ns |= {.Bold}}
		if .Italic in s.text_style {ns |= {.Italic}}
		if .Underline in s.text_style {ns |= {.Underline}}
		if .Strikethrough in s.text_style {ns |= {.Struck}}
		nc.set_style(pl, ns)
	}
}

style_fg :: proc(fg: UI_Color, bg: UI_Color) -> UI_Style {
	return {fg = fg, bg = bg}
}

// ── Auto-contrast ──

auto_contrast_fg :: proc(bg: UI_Color) -> UI_Color {
	if bg.mode == .Transparent || bg.mode == .Default {
		return color_rgb(240, 240, 240)
	}
	luminance :=
		0.2126 * f32(bg.channels.r) + 0.7152 * f32(bg.channels.g) + 0.0722 * f32(bg.channels.b)
	if luminance > 128 {
		return color_rgb(20, 20, 20)
	} else {
		return color_rgb(240, 240, 240)
	}
}

// ── StoGram Theme ──

stoogram_theme :: UI_Theme {
	bg_base          = {{32, 31, 30, 255}, .Opaque, 0},
	bg_surface       = {{32, 31, 30, 255}, .Opaque, 0},
	bg_elevated      = {{51, 51, 51, 255}, .Opaque, 0},
	text_primary     = {{238, 228, 217, 255}, .Opaque, 0},
	text_secondary   = {{119, 119, 119, 255}, .Opaque, 0},
	text_dim         = {{119, 119, 119, 255}, .Opaque, 0},
	accent           = {{99, 250, 213, 255}, .Opaque, 0},
	accent_dim       = {{64, 170, 148, 255}, .Opaque, 0},
	border           = {{51, 51, 51, 255}, .Opaque, 0},
	border_focused   = {{99, 250, 213, 255}, .Opaque, 0},
	ligature         = {{80, 80, 80, 255}, .Opaque, 0},
	selection_bg     = {{40, 88, 79, 255}, .Opaque, 0},
	cursor_bg        = {{35, 110, 96, 255}, .Opaque, 0},
	cursor_fg        = {{238, 228, 217, 255}, .Opaque, 0},
	status_accent    = {{255, 185, 185, 255}, .Opaque, 0},
	online_green     = {{18, 194, 88, 255}, .Opaque, 0},
	online_yellow    = {{255, 198, 86, 255}, .Opaque, 0},
	in_name          = {{123, 233, 129, 255}, .Opaque, 0},
	in_text          = {{181, 215, 181, 255}, .Opaque, 0},
	in_reply         = {{125, 157, 125, 255}, .Opaque, 0},
	out_name         = {{208, 175, 141, 255}, .Opaque, 0},
	out_text         = {{190, 179, 168, 255}, .Opaque, 0},
	out_reply        = {{150, 139, 129, 255}, .Opaque, 0},
	forwarded_text   = {{119, 119, 119, 255}, .Opaque, 0},
	edited_text      = {{119, 119, 119, 255}, .Opaque, 0},
	unread_dot       = {{99, 250, 213, 255}, .Opaque, 0},
	status_read      = {{119, 119, 119, 255}, .Opaque, 0},
	pending_text     = {{119, 119, 119, 255}, .Opaque, 0},
	reaction_bg      = {{51, 51, 51, 255}, .Opaque, 0},
	input_bg         = {{39, 47, 45, 255}, .Opaque, 0},
	input_fg         = {{238, 228, 217, 255}, .Opaque, 0},
	input_cursor_bg  = {{99, 250, 213, 255}, .Opaque, 0},
	input_cursor_fg  = {{32, 31, 30, 255}, .Opaque, 0},
	input_context    = {{99, 250, 213, 255}, .Opaque, 0},
	modal_bg         = {{51, 51, 51, 255}, .Opaque, 0},
	modal_title      = {{99, 250, 213, 255}, .Opaque, 0},
	modal_option     = {{186, 178, 178, 255}, .Opaque, 0},
	modal_hint       = {{119, 119, 119, 255}, .Opaque, 0},
	chat_selected_bg = {{35, 110, 96, 255}, .Opaque, 0},
}

// ── ANSI palette theme for 8/16-color TTYs ──
//
// Real terminals (Linux console, framebuffer TTY, TERM=linux) expose only a
// tiny indexed palette and no 24-bit color. RGB colors get quantized there and
// subtle dark-teal backgrounds collapse into the default background, hiding
// the selection. Use explicit palette indexes instead, and reserve bright
// cyan + black (or cyan + black on 8-color consoles) for the cursor/message
// selection and chat selection so they are always visible.

stoogram_theme_ansi :: proc(colors: int) -> UI_Theme {
	hi := colors >= 16
	black := color_palette(0)
	white := color_palette(7)
	primary := color_palette(u8(hi ? 15 : 7))
	dim := color_palette(u8(hi ? 8 : 7))
	accent := color_palette(u8(hi ? 14 : 6))
	highlight := color_palette(6) // cyan block, black text
	elevated := color_palette(u8(hi ? 8 : 0))
	return UI_Theme {
		bg_base          = black,
		bg_surface       = black,
		bg_elevated      = elevated,
		text_primary     = primary,
		text_secondary   = white,
		text_dim         = dim,
		accent           = accent,
		accent_dim       = color_palette(u8(hi ? 6 : 6)),
		border           = color_palette(u8(hi ? 8 : 4)),
		border_focused   = accent,
		ligature         = color_palette(u8(hi ? 8 : 4)),
		selection_bg     = color_palette(4),
		cursor_bg        = highlight,
		cursor_fg        = black,
		status_accent    = color_palette(u8(hi ? 9 : 1)),
		online_green     = color_palette(u8(hi ? 10 : 2)),
		online_yellow    = color_palette(u8(hi ? 11 : 3)),
		in_name          = color_palette(u8(hi ? 10 : 2)),
		in_text          = white,
		in_reply         = dim,
		out_name         = color_palette(u8(hi ? 11 : 3)),
		out_text         = white,
		out_reply        = dim,
		forwarded_text   = dim,
		edited_text      = dim,
		unread_dot       = accent,
		status_read      = dim,
		pending_text     = dim,
		reaction_bg      = elevated,
		input_bg         = elevated,
		input_fg         = primary,
		input_cursor_bg  = accent,
		input_cursor_fg  = black,
		input_context    = accent,
		modal_bg         = elevated,
		modal_title      = accent,
		modal_option     = white,
		modal_hint       = dim,
		chat_selected_bg = highlight,
	}
}

// stoogram_theme_terminal is the --terminal-colors variant: it uses the
// terminal's default foreground/background plus ANSI palette indexes, so the
// app follows the terminal emulator's configured colors instead of fixed RGB.
stoogram_theme_terminal :: proc(colors: int) -> UI_Theme {
	hi := colors >= 16
	default_fg := color_default()
	default_bg := color_default()
	black := color_palette(0)
	dim := color_palette(u8(hi ? 8 : 7))
	cyan := color_palette(6)
	bright_cyan := color_palette(u8(hi ? 14 : 6))
	// Selection/cursor use the terminal's cyan slot with dark text, which
	// looked best across the terminal palettes tried.
	highlight := cyan
	return UI_Theme {
		bg_base          = default_bg,
		bg_surface       = default_bg,
		bg_elevated      = default_bg,
		text_primary     = default_fg,
		text_secondary   = dim,
		text_dim         = dim,
		accent           = bright_cyan,
		accent_dim       = cyan,
		border           = dim,
		border_focused   = bright_cyan,
		ligature         = dim,
		selection_bg     = color_palette(4),
		cursor_bg        = highlight,
		cursor_fg        = black,
		status_accent    = color_palette(u8(hi ? 9 : 1)),
		online_green     = color_palette(u8(hi ? 10 : 2)),
		online_yellow    = color_palette(u8(hi ? 11 : 3)),
		in_name          = color_palette(u8(hi ? 10 : 2)),
		in_text          = default_fg,
		in_reply         = dim,
		out_name         = color_palette(u8(hi ? 11 : 3)),
		out_text         = default_fg,
		out_reply        = dim,
		forwarded_text   = dim,
		edited_text      = dim,
		unread_dot       = bright_cyan,
		status_read      = dim,
		pending_text     = dim,
		reaction_bg      = color_palette(u8(hi ? 8 : 0)),
		input_bg         = default_bg,
		input_fg         = default_fg,
		input_cursor_bg  = bright_cyan,
		input_cursor_fg  = black,
		input_context    = bright_cyan,
		modal_bg         = default_bg,
		modal_title      = bright_cyan,
		modal_option     = default_fg,
		modal_hint       = dim,
		chat_selected_bg = highlight,
	}
}

// terminal_theme picks the theme the terminal can actually display: RGB /
// 256-color terminals keep the truecolor theme, 8/16-color TTYs get indexed
// ANSI colors instead of RGB that would quantize unpredictably. With
// force_terminal_colors (--terminal-colors), always use the terminal-default
// + palette theme.
terminal_theme :: proc(ncs: ^nc.Notcurses, force_terminal_colors := false) -> UI_Theme {
	caps := nc.capabilities(ncs)
	colors := nc.palette_size(ncs)
	if force_terminal_colors {
		return stoogram_theme_terminal(colors)
	}
	if caps.rgb || colors >= 256 {
		return stoogram_theme
	}
	if colors >= 8 {
		return stoogram_theme_ansi(colors)
	}
	return stoogram_theme
}
