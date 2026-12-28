package main

import "core:testing"

@(test)
terminal_command_prefixes :: proc(t: ^testing.T) {
	cmd := make([dynamic]string, 0, 8, context.temp_allocator)
	defer delete(cmd)

	terminal_append_prefix(&cmd, "kitty")
	testing.expect_value(t, len(cmd), 1)
	testing.expect_value(t, cmd[0], "--wait-for-single-instance-window-close")

	clear(&cmd)
	terminal_append_prefix(&cmd, "/usr/bin/ghostty")
	testing.expect_value(t, len(cmd), 2)
	testing.expect_value(t, cmd[0], "--gtk-single-instance=false")
	testing.expect_value(t, cmd[1], "-e")

	clear(&cmd)
	terminal_append_prefix(&cmd, "foot")
	testing.expect_value(t, len(cmd), 1)
	testing.expect_value(t, cmd[0], "-e")

	clear(&cmd)
	terminal_append_prefix(&cmd, "wezterm")
	testing.expect_value(t, len(cmd), 2)
	testing.expect_value(t, cmd[0], "start")
	testing.expect_value(t, cmd[1], "--")
}
