package tui_layout

import "core:strings"
import "core:sync"
import "core:testing"
import "core:unicode/utf8"

// The builder stack and the command list are package globals, and the test
// runner is multi-threaded: every test that builds a frame holds this lock.
@(private = "file")
frame_lock: sync.Mutex

// paint clips, emits and rasterizes the solved tree into one string per screen
// row (trailing blanks trimmed), so tests can assert on what would be drawn.
@(private = "file")
paint :: proc(ctx: ^Context, w, h: int) -> []string {
	clip_all(ctx)
	emit_tree(ctx)
	grid := make([]rune, w * h, context.temp_allocator)
	for &cell in grid {cell = ' '}
	for i in 0 ..< _ctx_command_count {
		cmd := _ctx_commands[i]
		if cmd.kind != .PutStr {continue}
		y := cmd.rect.y
		x := cmd.rect.x
		for r in cmd.text {
			if x >= cmd.rect.x + cmd.rect.w || x >= w {break}
			if y >= 0 && y < h && x >= 0 {grid[y * w + x] = r}
			x += 1
		}
	}
	out := make([]string, h, context.temp_allocator)
	for y in 0 ..< h {
		row := utf8.runes_to_string(grid[y * w:(y + 1) * w], context.temp_allocator)
		out[y] = strings.trim_right_space(row)
	}
	return out
}

@(private = "file")
node_of :: proc(ctx: ^Context, id: UI_ID) -> ^UI_Node {
	return &ctx.nodes[find_node(ctx, id)]
}

@(test)
text_wider_than_node_wraps_onto_more_rows :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 12, 6})
	id := text(&ctx, "msg", content(), "see https://example.com/a/b now")
	end_frame(&ctx)
	solve(&ctx)

	testing.expect_value(t, node_of(&ctx, id).resolved_h, 4)
	screen := paint(&ctx, 12, 6)
	testing.expect_value(t, screen[0], "see")
	testing.expect_value(t, screen[1], "https://exam")
	testing.expect_value(t, screen[2], "ple.com/a/b")
	testing.expect_value(t, screen[3], "now")
}

@(test)
input_cursor_sits_on_the_row_its_text_is_drawn_on :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	// 7 cells: 2 for the prefix, 5 for text.
	begin_frame(&ctx, {0, 0, 7, 4})
	id := input(&ctx, "editor", elastic(), "abcdefgh", 6)
	end_frame(&ctx)
	solve(&ctx)

	n := node_of(&ctx, id)
	testing.expect_value(t, len(n.wrapped_text), 2)
	testing.expect_value(t, n.wrapped_text[1], "fgh")
	testing.expect_value(t, n.cursor_line, 1)
	testing.expect_value(t, n.cursor_col, 1)
}

@(test)
input_cursor_before_newline_stays_on_that_row :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 20, 4})
	id := input(&ctx, "editor", elastic(), "ab\ncd", 2)
	end_frame(&ctx)
	solve(&ctx)

	n := node_of(&ctx, id)
	testing.expect_value(t, n.cursor_line, 0)
	testing.expect_value(t, n.cursor_col, 2)
}

@(test)
input_full_last_row_gets_a_cursor_row :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 7, 4})
	id := input(&ctx, "editor", elastic(), "abcde", 5)
	end_frame(&ctx)
	solve(&ctx)

	n := node_of(&ctx, id)
	testing.expect_value(t, len(n.wrapped_text), 2)
	testing.expect_value(t, n.cursor_line, 1)
	testing.expect_value(t, n.cursor_col, 0)
}
