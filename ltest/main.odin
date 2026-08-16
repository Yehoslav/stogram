package main

import "core:fmt"
import "core:os"

import tui "../src/tui_layout"

main :: proc() {
	failures := 0
	check :: proc(cond: bool, msg: string, failures: ^int) {
		if !cond {
			fmt.eprintln("FAIL:", msg)
			failures^ += 1
		}
	}
	_ = check

	screen := tui.Rect{0, 0, 100, 30}
	ctx: tui.Context
	defer tui.destroy(&ctx)

	// ── Pass A: static shell ──
	tui.begin_frame(&ctx, screen)
	if !tui.begin_box(&ctx, "body", .Horizontal, tui.fill()) {check(false, "body", &failures)}
	if !tui.begin_box(&ctx, "chats", .Vertical, tui.fixed_w(25)) {check(false, "chats", &failures)}
	tui.current_node(&ctx).scroll.vertical = true
	tui.end_box(&ctx)
	if !tui.begin_box(&ctx, "messages", .Vertical, tui.fill()) {check(false, "messages", &failures)}
	if !tui.begin_box(&ctx, "msg_header", .Vertical, tui.fixed_h(1)) {check(false, "hdr", &failures)}
	tui.end_box(&ctx)
	if !tui.begin_box(&ctx, "msg_content", .Vertical, tui.fill()) {check(false, "content", &failures)}
	tui.current_node(&ctx).scroll.vertical = true
	tui.end_box(&ctx)
	tui.end_box(&ctx)
	tui.end_box(&ctx)
	tui.end_frame(&ctx)

	tui.solve(&ctx)

	content_r := tui.get_node_rect_by_path(&ctx, {"body", "messages", "msg_content"})
	chats_r := tui.get_node_rect_by_path(&ctx, {"body", "chats"})
	fmt.println("pass A content rect:", content_r)
	fmt.println("pass A chats rect:  ", chats_r)

	// ── Pass B: dynamic rows in scroll containers ──
	// chats: 50 rows, viewport should be 30 tall (fill height = screen.h)
	id_chats := tui.begin_scroll(&ctx, {"body", "chats"})
	check(id_chats != 0, "begin_scroll chats", &failures)
	for i in 0 ..< 50 {
		seed := fmt.tprintf("c%d", i)
		tui.text(&ctx, seed, tui.fixed_h(1), fmt.tprintf("chat row %d", i))
	}
	tui.set_scroll(&ctx, id_chats, 45) // clamp to 50 - 30 = 20
	tui.end_scroll(&ctx)

	// messages: 120 rows, viewport = 30 - 1 (header) = 29
	id_content := tui.begin_scroll(&ctx, {"body", "messages", "msg_content"})
	check(id_content != 0, "begin_scroll content", &failures)
	for i in 0 ..< 120 {
		seed := fmt.tprintf("r%d", i)
		tui.text(&ctx, seed, tui.fixed_h(1), fmt.tprintf("msg row %d", i))
	}
	tui.set_scroll(&ctx, id_content, 100) // clamp to 120 - 29 = 91
	tui.end_scroll(&ctx)

	tui.solve(&ctx)

	off_chats := tui.get_scroll(&ctx, id_chats)
	off_content := tui.get_scroll(&ctx, id_content)
	fmt.println("chats scroll (expect 20):", off_chats)
	fmt.println("content scroll (expect 91):", off_content)

	// Verify a visible row's y matches rect.y + ri - offset
	// content viewport: y = 1 (header), height = 29, x = 25
	check(content_r.y == 1, "content y", &failures)
	check(content_r.h == 29, "content h", &failures)
	check(chats_r.h == 30, "chats h", &failures)

	// Leaf at row 100 (offset 91) should be at y = 1 + 100 - 91 = 10
	row_id := tui.get_node_rect_by_path(&ctx, {"body", "messages", "msg_content", "r100"})
	fmt.println("row 100 rect:", row_id)
	check(row_id.y == 10, "row100 y", &failures)
	check(row_id.w == content_r.w, "row100 w", &failures)

	// Leaf at row 5 (offset 91) is above the viewport → clipped to h 0
	tui.clip_all(&ctx)
	row5 := tui.get_node_rect_by_path(&ctx, {"body", "messages", "msg_content", "r5"})
	fmt.println("row 5 after clip:", row5)
	check(row5.h == 0, "row5 clipped", &failures)

	// top chat row visible at y = 20
	tui.clip_all(&ctx)
	row20 := tui.get_node_rect_by_path(&ctx, {"body", "chats", "c20"})
	fmt.println("chat row 20 after clip:", row20)
	check(row20.y == 0, "chat row20 y", &failures)

	// row 5 is scrolled out (above viewport) → clipped to h 0
	row5c := tui.get_node_rect_by_path(&ctx, {"body", "chats", "c5"})
	fmt.println("chat row 5 after clip:", row5c)
	check(row5c.h == 0, "chat row5 clipped", &failures)

	// ── Fit_Text cap: input box with 6 lines, cap 3 ──
	tui.begin_frame(&ctx, screen)
	if !tui.begin_box(&ctx, "messages", .Vertical, tui.fill()) {check(false, "msgs", &failures)}
	if !tui.begin_box(&ctx, "msg_content", .Vertical, tui.fill()) {check(false, "mc", &failures)}
	tui.current_node(&ctx).scroll.vertical = true
	tui.end_box(&ctx)
	if !tui.begin_box(&ctx, "msg_input", .Vertical, tui.content()) {check(false, "mi", &failures)}
	if !tui.begin_box(&ctx, "input_text", .Vertical, tui.fit_text(3)) {check(false, "it", &failures)}
	tui.current_node(&ctx).scroll.vertical = true
	for i in 0 ..< 6 {
		seed := fmt.tprintf("l%d", i)
		tui.text(&ctx, seed, tui.fixed_h(1), fmt.tprintf("line %d", i))
	}
	tui.end_box(&ctx)
	tui.end_box(&ctx)
	tui.end_box(&ctx)
	tui.end_frame(&ctx)
	tui.solve(&ctx)

	input_r := tui.get_node_rect_by_path(&ctx, {"messages", "msg_input", "input_text"})
	content2_r := tui.get_node_rect_by_path(&ctx, {"messages", "msg_content"})
	fmt.println("input_text rect:", input_r)
	fmt.println("msg_content rect:", content2_r)
	check(input_r.h == 3, "input_text capped at 3", &failures)
	check(content2_r.h == screen.h - 3, "msg_content shrinks by 3", &failures)

	// input scroll: set 4 → clamp to 6-3 = 3
	id_it := tui.begin_scroll(&ctx, {"messages", "msg_input", "input_text"})
	tui.set_scroll(&ctx, id_it, 4)
	tui.end_scroll(&ctx)
	tui.solve(&ctx)
	off_it := tui.get_scroll(&ctx, id_it)
	fmt.println("input scroll (expect 3):", off_it)
	check(off_it == 3, "input scroll clamped to 3", &failures)

	// ── Bottom-align: few rows in a large viewport stick to the bottom ──
	tui.begin_frame(&ctx, screen)
	if !tui.begin_box(&ctx, "bals", .Vertical, tui.fill()) {check(false, "bals", &failures)}
	tui.current_node(&ctx).scroll.vertical = true
	tui.current_node(&ctx).scroll.align = .Bottom
	tui.end_box(&ctx)
	tui.end_frame(&ctx)
	tui.solve(&ctx)
	tui.begin_scroll(&ctx, {"bals"})
	for i in 0 ..< 3 {
		seed := fmt.tprintf("b%d", i)
		tui.text(&ctx, seed, tui.fixed_h(1), fmt.tprintf("row %d", i))
	}
	tui.end_scroll(&ctx)
	tui.solve(&ctx)
	// viewport 30, 3 rows, bottom-aligned → first row at y = 30 - 3 = 27
	b0 := tui.get_node_rect_by_path(&ctx, {"bals", "b0"})
	fmt.println("bottom-align b0:", b0)
	check(b0.y == 27, "bottom-align b0 at bottom", &failures)

	if failures == 0 {
		fmt.println("ALL OK")
	} else {
		fmt.println("FAILURES:", failures)
		os.exit(1)
	}
}
