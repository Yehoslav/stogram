package main

import "core:testing"

@(test)
color_default_is_default_mode_with_visible_alpha :: proc(t: ^testing.T) {
	c := color_default()
	testing.expect_value(t, c.mode, Alpha_Mode.Default)
	testing.expect(t, c.channels.a > 0, "default color participates in emission checks")
}

@(test)
terminal_colors_theme_uses_terminal_defaults_and_palette :: proc(t: ^testing.T) {
	theme := stoogram_theme_terminal(256)
	testing.expect_value(t, theme.bg_base.mode, Alpha_Mode.Default)
	testing.expect_value(t, theme.bg_surface.mode, Alpha_Mode.Default)
	testing.expect_value(t, theme.text_primary.mode, Alpha_Mode.Default)
	testing.expect_value(t, theme.input_bg.mode, Alpha_Mode.Default)
	testing.expect_value(t, theme.input_fg.mode, Alpha_Mode.Default)
	testing.expect_value(t, theme.modal_bg.mode, Alpha_Mode.Default)
	testing.expect_value(t, theme.accent.mode, Alpha_Mode.Palette)
	testing.expect_value(t, theme.accent.palindex, u8(14))
	testing.expect_value(t, theme.cursor_bg.mode, Alpha_Mode.Palette)
	testing.expect_value(t, theme.cursor_bg.palindex, u8(6))
	testing.expect_value(t, theme.cursor_fg.palindex, u8(0))
	testing.expect_value(t, theme.chat_selected_bg.palindex, u8(6))

	basic := stoogram_theme_terminal(8)
	testing.expect_value(t, basic.accent.mode, Alpha_Mode.Palette)
	testing.expect_value(t, basic.accent.palindex, u8(6))
	testing.expect_value(t, basic.cursor_bg.palindex, u8(6))
	testing.expect_value(t, basic.cursor_fg.palindex, u8(0))
}
