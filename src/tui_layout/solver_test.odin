package tui_layout

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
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
	for i in 0 ..< len(_ctx_commands) {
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

@(test)
horizontal_composer_rail_matches_body_height :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 20, 6})
	rail_id, body_id, root_id: UI_ID
	if begin_box(&ctx, "msg_input", .Horizontal, content()) {
		if begin_box(
			&ctx,
			"rail",
			.Vertical,
			fixed_w(1),
			opts = {fill_char = '▌'},
		) {}
		if begin_box(&ctx, "body", .Vertical, elastic()) {
			text(&ctx, "line", fixed_h(1), " > hello")
			text(&ctx, "meta", fixed_h(1), "Compose · Enter send")
		}
		rail_id = path_to_id(&ctx, {"msg_input", "rail"})
		body_id = path_to_id(&ctx, {"msg_input", "body"})
		root_id = path_to_id(&ctx, {"msg_input"})
	}
	end_frame(&ctx)
	solve(&ctx)

	testing.expect_value(t, node_of(&ctx, root_id).resolved_h, 2)
	testing.expect_value(t, node_of(&ctx, body_id).resolved_h, 2)
	testing.expect_value(t, node_of(&ctx, body_id).resolved_w, 19)
	testing.expect_value(t, node_of(&ctx, rail_id).resolved_h, 2)
}

// A 6-row input in a 3-row scroll container: every offset must show 3 rows.
@(test)
scrolled_input_keeps_filling_its_viewport :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	want := [][3]string {
		{"> l0", "· l1", "· l2"},
		{"· l1", "· l2", "· l3"},
		{"· l2", "· l3", "· l4"},
		{"· l3", "· l4", "· l5"},
	}
	for rows, offset in want {
		begin_frame(&ctx, {0, 0, 20, 3})
		if begin_box(
			&ctx,
			"input_text",
			.Vertical,
			fit_text(3),
			opts = {scroll = {vertical = true}},
		) {
			set_scroll(&ctx, current_id(&ctx), offset)
			input(&ctx, "editor", elastic(), "l0\nl1\nl2\nl3\nl4\nl5", 0)
		}
		end_frame(&ctx)
		solve(&ctx)

		screen := paint(&ctx, 20, 3)
		for row, y in rows {
			testing.expect_value(t, screen[y], row)
		}
	}
}

// Node count is unbounded (the arena is dynamic), so nothing indexed by node
// may live in a fixed array: this used to fail a bounds check past node 4096.
@(test)
text_past_node_4096_is_drawn :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 20, 4})
	if begin_box(&ctx, "list", .Vertical, fill(), opts = {scroll = {vertical = true}}) {
		set_scroll(&ctx, current_id(&ctx), 5000)
		for i in 0 ..< 5000 {
			text(&ctx, fmt.tprintf("r%d", i), content(), fmt.tprintf("row %d", i))
		}
	}
	end_frame(&ctx)
	solve(&ctx)

	screen := paint(&ctx, 20, 4)
	testing.expect_value(t, screen[0], "row 4996")
	testing.expect_value(t, screen[3], "row 4999")
}

@(private = "file")
numbered_lines :: proc(n: int) -> string {
	parts := make([dynamic]string, 0, n, context.temp_allocator)
	for i in 0 ..< n {
		append(&parts, fmt.tprintf("line %d", i))
	}
	return strings.join(parts[:], "\n", context.temp_allocator)
}

@(test)
clamp_h_cuts_only_text_taller_than_max_h :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	Case :: struct {
		lines, want_h: int,
		want_clamped:  bool,
	}
	cases := []Case{{3, 3, false}, {5, 5, false}, {6, 4, true}, {40, 4, true}}
	for c in cases {
		begin_frame(&ctx, {0, 0, 20, 10})
		id: UI_ID
		if begin_box(&ctx, "row", .Horizontal, content()) {
			id = text(&ctx, "body", elastic_max(max_h = 5, clamp_h = 4), numbered_lines(c.lines))
		}
		end_frame(&ctx)
		solve(&ctx)

		n := node_of(&ctx, id)
		testing.expect_value(t, n.calculated_rect.h, c.want_h)
		testing.expect_value(t, n.clamped_h, c.want_clamped)
	}
}

// The message row of the chat view: text cut to 4 rows plus a hint row when it
// has more than 5. Each case is the first frame of a fresh context, so the
// hint cannot come from anything remembered about an earlier frame.
@(test)
show_if_clamped_reveals_hint_in_the_same_frame :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)

	Case :: struct {
		lines:  int,
		screen: []string,
	}
	cases := []Case {
		{3, {"|  line 0", "|  line 1", "|  line 2", "next"}},
		{5, {"|  line 0", "|  line 1", "|  line 2", "|  line 3", "|  line 4", "next"}},
		{6, {"|  line 0", "|  line 1", "|  line 2", "|  line 3", "~  ...", "next"}},
	}
	for c in cases {
		ctx: Context
		defer destroy(&ctx)

		begin_frame(&ctx, {0, 0, 20, 8})
		if begin_box(&ctx, "list", .Vertical, fill(), opts = {scroll = {vertical = true}}) {
			if begin_box(&ctx, "msg", .Vertical, content()) {
				body: UI_ID
				if begin_box(&ctx, "cnt", .Horizontal, content()) {
					text(&ctx, "lig", elastic_w(3), "|  ")
					body = text(
						&ctx,
						"body",
						elastic_max(max_h = 5, clamp_h = 4),
						numbered_lines(c.lines),
					)
				}
				if begin_box(
					&ctx,
					"more",
					.Horizontal,
					fixed_h(1),
					opts = {show_if_clamped = body},
				) {
					text(&ctx, "lig", fixed_w(3), "~  ")
					text(&ctx, "hint", fill(), "...")
				}
			}
			text(&ctx, "next", fixed_h(1), "next")
		}
		end_frame(&ctx)
		solve(&ctx)

		screen := paint(&ctx, 20, 8)
		for row, y in c.screen {
			testing.expect_value(t, screen[y], row)
		}
	}
}

@(test)
show_if_clamped_hides_box_when_target_is_missing :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 20, 4})
	if begin_box(&ctx, "more", .Horizontal, fixed_h(1), opts = {show_if_clamped = UI_ID(42)}) {
		text(&ctx, "hint", fill(), "...")
	}
	text(&ctx, "next", fixed_h(1), "next")
	end_frame(&ctx)
	solve(&ctx)

	screen := paint(&ctx, 20, 4)
	testing.expect_value(t, screen[0], "next")
}

@(test)
elastic_max_clamp_holds_under_fixed_height_and_tall_sibling :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)

	// Fixed-height parent used to overwrite the leaf with inner_h, ignoring
	// both max_h and clamp_h.
	{
		ctx: Context
		defer destroy(&ctx)

		begin_frame(&ctx, {0, 0, 20, 10})
		id: UI_ID
		if begin_box(&ctx, "row", .Horizontal, fixed_h(10)) {
			id = text(&ctx, "body", elastic_max(max_h = 5, clamp_h = 4), numbered_lines(6))
		}
		end_frame(&ctx)
		solve(&ctx)

		n := node_of(&ctx, id)
		testing.expect_value(t, n.resolved_h, 4)
		testing.expect(t, n.clamped_h, "fixed-height parent must keep clamp_h")
	}

	// A taller sibling makes the top-down horizontal pass hand the leaf more
	// height than max_h; it must still clamp to clamp_h.
	{
		ctx: Context
		defer destroy(&ctx)

		begin_frame(&ctx, {0, 0, 20, 10})
		id: UI_ID
		if begin_box(&ctx, "row", .Horizontal, content()) {
			id = text(&ctx, "body", elastic_max(max_h = 5, clamp_h = 4), numbered_lines(6))
			text(&ctx, "tall", Pane_Size{kind = .Fixed, w = 4, h = 10}, "tall")
		}
		end_frame(&ctx)
		solve(&ctx)

		n := node_of(&ctx, id)
		testing.expect_value(t, n.resolved_h, 4)
		testing.expect(t, n.clamped_h, "tall sibling must keep clamp_h")
	}
}

@(test)
spare_parent_height_does_not_mark_text_clamped :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 20, 12})
	body, more: UI_ID
	if begin_box(&ctx, "msg", .Vertical, content()) {
		if begin_box(&ctx, "cnt", .Horizontal, content()) {
			body = text(&ctx, "body", elastic_max(max_h = 5, clamp_h = 4), numbered_lines(3))
			text(&ctx, "tall", Pane_Size{kind = .Fixed, w = 4, h = 10}, "tall")
		}
		if begin_box(&ctx, "more", .Horizontal, fixed_h(1), opts = {show_if_clamped = body}) {
			more = current_id(&ctx)
			text(&ctx, "hint", fill(), "...")
		}
	}
	end_frame(&ctx)
	solve(&ctx)

	body_node := node_of(&ctx, body)
	testing.expect_value(t, body_node.resolved_h, 5)
	testing.expect(t, !body_node.clamped_h, "spare parent height is not content clamping")
	testing.expect(t, node_of(&ctx, more).hidden, "hint stays hidden when content fits max_h")
}

// Same tree solved at three widths: clamp state and show_if visibility must be
// recomputed per solve, not carried over from the previous pass.
@(test)
solve_resets_clamp_and_visibility_when_width_changes :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 100, 10})
	body, more: UI_ID
	if begin_box(&ctx, "list", .Vertical, fill()) {
		if begin_box(&ctx, "msg", .Vertical, content()) {
			body = text(
				&ctx,
				"body",
				elastic_max(max_h = 5, clamp_h = 4),
				"aaaa bbbb cccc dddd eeee ffff",
			)
			if begin_box(
				&ctx,
				"more",
				.Horizontal,
				fixed_h(1),
				opts = {show_if_clamped = body},
			) {
				more = current_id(&ctx)
				text(&ctx, "hint", fill(), "...")
			}
		}
	}
	end_frame(&ctx)

	solve(&ctx)
	testing.expect(t, !node_of(&ctx, body).clamped_h, "one line at width 100 is not clamped")
	testing.expect(t, node_of(&ctx, more).hidden, "no hint at width 100")

	_ctx_root_rect.w = 4
	solve(&ctx)
	testing.expect(t, node_of(&ctx, body).clamped_h, "six wrapped rows at width 4 clamp")
	testing.expect(t, !node_of(&ctx, more).hidden, "hint appears at width 4")

	_ctx_root_rect.w = 100
	solve(&ctx)
	testing.expect(t, !node_of(&ctx, body).clamped_h, "unclamped again at width 100")
	testing.expect(t, node_of(&ctx, more).hidden, "hint hides again at width 100")
}

@(private = "file")
build_floating_clamp_fixture :: proc(ctx: ^Context, body, more: ^UI_ID) -> UI_ID {
	begin_floating(ctx, "float_panel", .Top_Left, 10, 0)
	panel := current_id(ctx)
	body^ = text(
		ctx,
		"body",
		elastic_max(max_h = 5, clamp_h = 4),
		"one two three four five six seven eight nine ten eleven twelve",
	)
	if begin_box(ctx, "more", .Horizontal, fixed_h(1), opts = {show_if_clamped = body^}) {
		more^ = current_id(ctx)
		text(ctx, "hint", fill(), "...")
	}
	return panel
}

// Auto-fit floating panels resolve once at their final width, so wrapped text
// contributes the right height and show_if_clamped sees that width's clamp.
@(test)
floating_auto_fit_uses_final_width_and_clamped_state :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 100, 20})
	body, more: UI_ID
	panel := build_floating_clamp_fixture(&ctx, &body, &more)
	end_frame(&ctx)
	solve(&ctx)

	body_node := node_of(&ctx, body)
	testing.expect_value(t, body_node.resolved_h, 4)
	testing.expect(t, body_node.clamped_h, "text wraps past max_h at float width 10")
	testing.expect(t, !node_of(&ctx, more).hidden, "hint shown in floating panel")
	testing.expect_value(t, node_of(&ctx, panel).calculated_rect.h, 5)
}

@(test)
deep_nesting_beyond_old_depth_limit_is_supported :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 20, 30})
	ids: [20]UI_ID
	for i in 0 ..< len(ids) {
		ok := begin_box(&ctx, "nest", .Vertical, content())
		testing.expect(t, ok, "nested box can be opened beyond the old depth cap")
		if !ok {break}
		ids[i] = current_id(&ctx)
	}
	text(&ctx, "leaf", fixed_w(5), "hello")
	end_frame(&ctx)

	solve(&ctx)
	testing.expect(t, node_of(&ctx, ids[len(ids) - 1]).calculated_rect.w > 0, "deepest node was laid out")
	clip_all(&ctx)
	testing.expect(t, node_of(&ctx, ids[len(ids) - 1]).calculated_rect.w > 0, "deep node survives scissor clipping")
}

@(test)
command_buffer_beyond_old_limit_is_not_dropped :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 10, 10})
	for i in 0 ..< 5000 {
		emit_putstr(&ctx, {0, 0, 1, 1}, "x", UI_Color{}, UI_Color{})
	}
	testing.expect_value(t, len(_ctx_commands), 5000)
	end_frame(&ctx)
}

@(test)
many_scissor_levels_are_supported :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 100, 100})
	for i in 0 ..< 24 {
		if !begin_box(&ctx, "s", .Vertical, fixed_w(90 - i), opts = {}) {break}
	}
	end_frame(&ctx)
	solve(&ctx)
	clip_all(&ctx)
	testing.expect(t, true, "clip_all completed with more than the old scissor depth cap")
}


// Reproducible solve benchmark matching docs/layout-review.md: 300 messages
// of ~330 bytes at 120 columns, best of 30. Run explicitly with
//   odin test src/tui_layout -define:ODIN_TEST_NAMES=tui_layout.solve_benchmark_300_messages_120_columns
// It prints timings and never asserts a machine-dependent threshold.
@(test)
solve_benchmark_300_messages_120_columns :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	body_text := strings.repeat("message body word ", 18) // ~342 bytes
	defer delete(body_text)

	begin_frame(&ctx, {0, 0, 120, 40})
	body_id: UI_ID
	if begin_box(&ctx, "body", .Vertical, fill()) {
		body_id = current_id(&ctx)
		for i in 0 ..< 300 {
			msg_id := ui_id_i64("box", i64(i), body_id)
			if begin_box_with_id(&ctx, msg_id, .Vertical, content()) {
				if begin_box(&ctx, "row", .Horizontal, content()) {
					text(&ctx, "content", elastic_max(max_h = 5, clamp_h = 4), body_text)
				}
			}
		}
	}
	end_frame(&ctx)

	best := f64(1e9)
	total := f64(0)
	for i in 0 ..< 30 {
		start := time.tick_now()
		solve(&ctx)
		ms := time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
		if ms < best do best = ms
		total += ms
	}
	fmt.printfln(
		"solve benchmark: 300 messages @ 120 cols, best %.3f ms, avg %.3f ms",
		best,
		total / 30.0,
	)
	testing.expect(t, true, "benchmark completed")
}

@(test)
input_numbered_lines_repeat_on_wraps :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 20, 8})
	id := input(
		&ctx,
		"editor",
		fixed_w(20),
		"hello world again\nsecond",
		0,
		{
			numbered_lines = true,
			line_number_width = 5,
			prefix_fg = UI_Color{{255, 255, 0, 255}, .Opaque, 0},
			cont_prefix_fg = UI_Color{{128, 128, 128, 255}, .Opaque, 0},
			cont_prefix = "· ",
		},
	)
	end_frame(&ctx)
	solve(&ctx)

	n := node_of(&ctx, id)
	testing.expect_value(t, len(n.row_line_no), 3)
	testing.expect_value(t, n.row_line_no[0], 1)
	testing.expect_value(t, n.row_line_no[1], 1)
	testing.expect_value(t, n.row_line_no[2], 2)

	screen := paint(&ctx, 20, 4)
	testing.expect_value(t, screen[0], "   1 hello world")
	testing.expect_value(t, screen[1], "   · again")
	testing.expect_value(t, screen[2], "   2 second")
}

@(test)
input_numbered_lines_sticky_top_wrapped_row :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 12, 3})
	box_id: UI_ID
	if begin_box(
		&ctx,
		"wrap",
		.Vertical,
		fit_text(2),
		opts = {scroll = {vertical = true}},
	) {
		box_id = current_id(&ctx)
		input(
			&ctx,
			"editor",
			elastic(),
			"one two three",
			0,
			{
				numbered_lines = true,
				line_number_width = 5,
				prefix_fg = UI_Color{{255, 255, 0, 255}, .Opaque, 0},
				cont_prefix_fg = UI_Color{{128, 128, 128, 255}, .Opaque, 0},
				cont_prefix = "· ",
			},
		)
	}
	end_frame(&ctx)
	set_scroll(&ctx, box_id, 1)
	solve(&ctx)

	screen := paint(&ctx, 12, 2)
	testing.expect_value(t, screen[0], "   1 two")
	testing.expect_value(t, screen[1], "   · three")
}

@(test)
input_number_prefix_grows_into_double_digits :: proc(t: ^testing.T) {
	sync.guard(&frame_lock)
	ctx: Context
	defer destroy(&ctx)

	begin_frame(&ctx, {0, 0, 20, 12})
	id := input(
		&ctx,
		"editor",
		fixed_w(20),
		"a\nb\nc\nd\ne\nf\ng\nh\ni\nj",
		0,
		{numbered_lines = true, line_number_width = 5, cont_prefix = "· "},
	)
	end_frame(&ctx)
	solve(&ctx)
	testing.expect_value(t, node_of(&ctx, id).row_line_no[9], 10)
	screen := paint(&ctx, 20, 11)
	testing.expect_value(t, screen[0], "   1 a")
	testing.expect_value(t, screen[9], "  10 j")
}
