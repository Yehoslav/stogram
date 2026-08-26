package main

import nc "notcurses"
import tui "tui_layout"

UI_Color :: tui.UI_Color
Alpha_Mode :: tui.Alpha_Mode
color_rgb :: tui.color_rgb
color_transparent :: tui.color_transparent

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
	nc.set_fg_rgb(pl, c.channels.r, c.channels.g, c.channels.b)
}

apply_bg :: proc(pl: ^nc.Plane, c: UI_Color) {
	nc.set_bg_rgb(pl, c.channels.r, c.channels.g, c.channels.b)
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
	bg_base          = {{32, 31, 30, 255}, .Opaque},
	bg_surface       = {{32, 31, 30, 255}, .Opaque},
	bg_elevated      = {{51, 51, 51, 255}, .Opaque},
	text_primary     = {{238, 228, 217, 255}, .Opaque},
	text_secondary   = {{119, 119, 119, 255}, .Opaque},
	text_dim         = {{119, 119, 119, 255}, .Opaque},
	accent           = {{99, 250, 213, 255}, .Opaque},
	accent_dim       = {{81, 139, 252, 255}, .Opaque},
	border           = {{51, 51, 51, 255}, .Opaque},
	border_focused   = {{99, 250, 213, 255}, .Opaque},
	ligature         = {{80, 80, 80, 255}, .Opaque},
	selection_bg     = {{37, 82, 74, 255}, .Opaque},
	cursor_bg        = {{25, 55, 50, 255}, .Opaque},
	cursor_fg        = {{32, 31, 30, 255}, .Opaque},
	status_accent    = {{255, 185, 185, 255}, .Opaque},
	online_green     = {{18, 194, 88, 255}, .Opaque},
	online_yellow    = {{255, 198, 86, 255}, .Opaque},
	in_name          = {{123, 233, 129, 255}, .Opaque},
	in_text          = {{181, 215, 181, 255}, .Opaque},
	in_reply         = {{125, 157, 125, 255}, .Opaque},
	out_name         = {{208, 175, 141, 255}, .Opaque},
	out_text         = {{190, 179, 168, 255}, .Opaque},
	out_reply        = {{150, 139, 129, 255}, .Opaque},
	forwarded_text   = {{119, 119, 119, 255}, .Opaque},
	edited_text      = {{119, 119, 119, 255}, .Opaque},
	unread_dot       = {{99, 250, 213, 255}, .Opaque},
	status_read      = {{119, 119, 119, 255}, .Opaque},
	pending_text     = {{119, 119, 119, 255}, .Opaque},
	input_bg         = {{51, 51, 51, 255}, .Opaque},
	input_fg         = {{238, 228, 217, 255}, .Opaque},
	input_cursor_bg  = {{203, 186, 249, 255}, .Opaque},
	input_cursor_fg  = {{32, 31, 30, 255}, .Opaque},
	input_context    = {{203, 186, 249, 255}, .Opaque},
	modal_bg         = {{51, 51, 51, 255}, .Opaque},
	modal_title      = {{99, 250, 213, 255}, .Opaque},
	modal_option     = {{186, 178, 178, 255}, .Opaque},
	modal_hint       = {{119, 119, 119, 255}, .Opaque},
	chat_selected_bg = {{37, 82, 74, 255}, .Opaque},
}
