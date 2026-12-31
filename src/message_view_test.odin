package main

import "core:strings"
import "core:sync"
import "core:testing"

import tui "tui_layout"

@(private = "file")
mv_test_lock: sync.Mutex

@(private = "file")
mv_msg :: proc(
	id: i64,
	content: string,
	sender: i64,
	date: i64,
) -> MessageInfo {
	return MessageInfo {
		id            = id,
		content       = strings.clone(content),
		sender_id     = sender,
		sender_is_user = true,
		date          = date,
		revision      = 1,
	}
}

@(private = "file")
mv_window_set_display :: proc(ci: ^ChatInfo, msgs: []MessageInfo) {
	// Caller passes messages in display order (oldest -> newest). The ring's
	// logical index 0 is newest, so push them from newest to oldest.
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	for i := len(msgs) - 1; i >= 0; i -= 1 {
		push_back(&ci.messages, msgs[i])
	}
}

@(test)
message_view_measurement_matches_layout :: proc(t: ^testing.T) {
	sync.guard(&mv_test_lock)
	app: App
	defer tui.destroy(&app.ui)

	graphic_path := "/proc/self/exe"

	cases := []struct {
		name: string,
		msg:  MessageInfo,
	} {
		{"short text", mv_msg(1, "hello", 1, 100)},
		{"wrapped reply", MessageInfo{id = 2, content = strings.clone("reply text"), sender_id = 1, date = 100, reply_to_msg_id = 5, revision = 1}},
		{"clamped long text", mv_msg(3, strings.repeat("word ", 60), 1, 100)},
		{"expanded long text", MessageInfo{id = 4, content = strings.repeat("word ", 60), sender_id = 1, date = 100, expanded = true, revision = 1}},
		{"graphic with caption", MessageInfo{id = 5, content = strings.clone(""), sender_id = 1, date = 100, media_type = .Photo, file_id = 1, file_local_path = strings.clone(graphic_path), caption = strings.repeat("cap ", 30), revision = 1}},
		{"sticker fallback text", MessageInfo{id = 6, content = strings.clone("🙂"), sender_id = 1, date = 100, media_type = .Sticker, revision = 1}},
		{"with reactions", MessageInfo{id = 7, content = strings.clone("hello"), sender_id = 1, date = 100, reactions = strings.clone("👍 2  ❤ 1"), revision = 1}},
		{"forwarded", MessageInfo{id = 8, content = strings.clone("forwarded text"), sender_id = 1, date = 100, forwarded = true, forward_from_name = strings.clone("Alice"), forward_author = strings.clone("Editor"), revision = 1}},
	}

	for tc in cases {
		ci: ChatInfo
		defer destroy_chat(&ci)
		mv_window_set_display(&ci, []MessageInfo{tc.msg})
		width := 40
		message_view_update(&ci, width)
		measured_h := ci.view.blocks[0].height

		tui.begin_frame(&app.ui, {0, 0, width, 500})
		box_id: tui.UI_ID
		if tui.begin_box(&app.ui, "box", .Vertical, tui.content()) {
			box_id = tui.current_id(&app.ui)
			build_message(&app, &ci, 0, false, tui.Rect{0, 0, width, 300})
		}
		tui.end_frame(&app.ui)
		tui.solve(&app.ui)
		actual_h := tui.get_node_rect(&app.ui, box_id).h
		testing.expect_value(t, measured_h, actual_h)
	}
}

@(test)
message_view_invalidation_is_revision_and_neighbour_bounded :: proc(t: ^testing.T) {
	sync.guard(&mv_test_lock)
	ci: ChatInfo
	defer destroy_chat(&ci)

	// Display order: id1..id4 all same sender/date (one group).
	msgs := []MessageInfo {
		mv_msg(1, "one", 1, 100),
		mv_msg(2, "two", 1, 100),
		mv_msg(3, "three", 1, 100),
		mv_msg(4, "four", 1, 100),
	}
	mv_window_set_display(&ci, msgs)
	width := 40

	first := message_view_update(&ci, width)
	testing.expect_value(t, first.measured_count, 4)
	h1 := ci.view.blocks[0].height
	h2 := ci.view.blocks[1].height
	h3 := ci.view.blocks[2].height

	stable := message_view_update(&ci, width)
	testing.expect_value(t, stable.measured_count, 0)
	testing.expect(t, !stable.changed, "stable frame is unchanged")

	// A content mutation without a revision bump must keep using the cache.
	id1 := get(&ci.messages, 3) // display index 0 (oldest)
	id1.content = strings.clone(strings.repeat("longer ", 30))
	stale := message_view_update(&ci, width)
	testing.expect_value(t, stale.measured_count, 0)
	testing.expect_value(t, ci.view.blocks[0].height, h1)

	// Bumping the revision invalidates only the changed message.
	message_touch(id1)
	revised := message_view_update(&ci, width)
	testing.expect_value(t, revised.measured_count, 1)
	testing.expect(t, ci.view.blocks[0].height > h1, "edited block grew")
	testing.expect_value(t, ci.view.blocks[1].height, h2)
	testing.expect_value(t, ci.view.blocks[2].height, h3)

	// Editing the middle message's sender changes groups and invalidates the
	// changed block plus its immediate neighbours, not the far block.
	id2 := get(&ci.messages, 2) // display index 1
	id2.sender_id = 2
	message_touch(id2)
	grouped := message_view_update(&ci, width)
	testing.expect_value(t, grouped.measured_count, 3)
	testing.expect_value(t, len(ci.view.groups), 3)
	testing.expect_value(t, ci.view.blocks[3].group_index, 2)
}

@(test)
message_view_all_topics_groups_by_topic_and_adds_separator :: proc(t: ^testing.T) {
	sync.guard(&mv_test_lock)
	ci: ChatInfo
	defer destroy_chat(&ci)
	ci.is_forum = true
	ci.active_topic_id = 0

	msgs := []MessageInfo {
		mv_msg(1, "topic one a", 1, 100),
		mv_msg(2, "topic one b", 1, 100),
		mv_msg(3, "topic two a", 1, 100),
		mv_msg(4, "topic two b", 1, 100),
	}
	msgs[0].topic_id = 1
	msgs[1].topic_id = 1
	msgs[2].topic_id = 2
	msgs[3].topic_id = 2
	mv_window_set_display(&ci, msgs)

	message_view_update(&ci, 40)
	testing.expect_value(t, len(ci.view.groups), 2)
	testing.expect(t, ci.view.blocks[0].topic_start, "first topic has separator")
	testing.expect(t, !ci.view.blocks[1].topic_start, "same topic is not split")
	testing.expect(t, ci.view.blocks[1].is_last, "topic change ends group")
	testing.expect(t, ci.view.blocks[2].topic_start, "different topic gets separator")
	testing.expect(t, ci.view.blocks[2].is_first, "topic change starts group")
	testing.expect(t, !ci.view.blocks[3].topic_start, "same topic stays together")
	testing.expect_value(t, ci.view.blocks[2].height, ci.view.blocks[1].height + 2)

	// A concrete topic view keeps normal grouping without topic separators.
	ci.active_topic_id = 1
	message_view_update(&ci, 40)
	for block in ci.view.blocks {
		testing.expect(t, !block.topic_start, "no topic separator outside All topics")
	}
}

@(test)
message_view_topic_separator_matches_layout :: proc(t: ^testing.T) {
	sync.guard(&mv_test_lock)
	app: App
	defer tui.destroy(&app.ui)
	ci: ChatInfo
	defer destroy_chat(&ci)
	ci.is_forum = true
	ci.active_topic_id = 0

	msg := mv_msg(1, "hello", 1, 100)
	msg.topic_id = 7
	mv_window_set_display(&ci, []MessageInfo{msg})
	width := 40
	message_view_update(&ci, width)
	measured_h := ci.view.blocks[0].height
	testing.expect_value(t, measured_h, 3) // topic row + sender header + content

	tui.begin_frame(&app.ui, {0, 0, width, 500})
	box_id: tui.UI_ID
	if tui.begin_box(&app.ui, "box", .Vertical, tui.content()) {
		box_id = tui.current_id(&app.ui)
		build_message(&app, &ci, 0, false, tui.Rect{0, 0, width, 300})
	}
	tui.end_frame(&app.ui)
	tui.solve(&app.ui)
	actual_h := tui.get_node_rect(&app.ui, box_id).h
	testing.expect_value(t, measured_h, actual_h)
}

@(test)
message_view_async_media_arrival_updates_height :: proc(t: ^testing.T) {
	sync.guard(&mv_test_lock)
	ci: ChatInfo
	defer destroy_chat(&ci)

	photo := MessageInfo {
		id             = 7,
		content        = strings.clone("caption"),
		sender_id      = 1,
		date           = 100,
		media_type     = .Photo,
		file_id        = 1,
		revision       = 1,
	}
	mv_window_set_display(&ci, []MessageInfo{photo})
	message_view_update(&ci, 40)
	before := ci.view.blocks[0].height

	m := get(&ci.messages, 0)
	m.file_local_path = strings.clone("/proc/self/exe")
	// No revision bump yet: cached height remains stale by design.
	message_view_update(&ci, 40)
	testing.expect_value(t, ci.view.blocks[0].height, before)

	message_touch(m)
	updated := message_view_update(&ci, 40)
	testing.expect_value(t, updated.measured_count, 1)
	testing.expect(t, ci.view.blocks[0].height > before, "media block grew when file arrived")
}

@(test)
message_view_window_and_chat_switch_are_per_chat :: proc(t: ^testing.T) {
	sync.guard(&mv_test_lock)
	ci1: ChatInfo
	ci2: ChatInfo
	defer destroy_chat(&ci1)
	defer destroy_chat(&ci2)

	// Same message id in two chats must not share cached geometry.
	mv_window_set_display(&ci1, []MessageInfo{mv_msg(10, "short", 1, 100)})
	mv_window_set_display(&ci2, []MessageInfo{mv_msg(10, strings.repeat("long ", 60), 1, 100)})
	message_view_update(&ci1, 40)
	message_view_update(&ci2, 40)
	testing.expect(t, ci1.view.blocks[0].height != ci2.view.blocks[0].height, "ids do not collide across chats")

	// Ten grouped blocks of equal height: offset (3 blocks + 1 row) with a
	// 2-block viewport must show blocks 3 and 4.
	ci3: ChatInfo
	defer destroy_chat(&ci3)
	msgs := make([dynamic]MessageInfo, 0, 10, context.temp_allocator)
	for i in 0 ..< 10 {
		m := mv_msg(i64(200 + i), strings.repeat("x", 200), 1, 100)
		append(&msgs, m)
	}
	mv_window_set_display(&ci3, msgs[:])
	message_view_update(&ci3, 40)
	block_h := ci3.view.blocks[3].height
	y3 := message_view_block_y(&ci3, 3)
	first, last := message_view_visible_range(&ci3, y3 + 1, block_h * 2 - 1)
	testing.expect_value(t, first, 3)
	testing.expect_value(t, last, 5)

	anchor_id, anchor_rel := message_view_top_anchor(&ci3, y3 + 1)
	testing.expect_value(t, anchor_id, i64(203))
	testing.expect_value(t, anchor_rel, 1)
}

@(test)
message_view_resolves_anchor_recentre_and_missing_anchor :: proc(t: ^testing.T) {
	sync.guard(&mv_test_lock)
	ci: ChatInfo
	defer destroy_chat(&ci)

	msgs := []MessageInfo {
		mv_msg(1, strings.repeat("a", 120), 1, 100),
		mv_msg(2, strings.repeat("b", 120), 1, 100),
		mv_msg(3, strings.repeat("c", 120), 1, 100),
		mv_msg(4, strings.repeat("d", 120), 1, 100),
	}
	mv_window_set_display(&ci, msgs)
	message_view_update(&ci, 30)
	ci.msg_cursor_id = 4
	ci.recentre = true
	offset := message_view_resolve_scroll(&ci, 10, true)
	testing.expect(t, offset >= 0, "recentre resolves a valid offset")
	testing.expect(t, !ci.recentre, "recentre consumed")

	// Pin an anchor to block 3 at row 1, then prepend an older message above
	// the viewport; the anchor must keep block 3 at row 1.
	ci.view_anchor_id = 3
	ci.view_anchor_rel = 1
	older := mv_msg(0, strings.repeat("z", 120), 1, 100)
	// push_back appends at display start (oldest).
	get(&ci.messages, count(&ci.messages) - 1)
	push_back(&ci.messages, older)
	message_view_update(&ci, 30)
	offset = message_view_resolve_scroll(&ci, 8, true)
	block3_display, _ := message_view_find_block(&ci, 3)
	block3_y := message_view_block_y(&ci, block3_display)
	testing.expect_value(t, offset, block3_y + 1)

	// Remove the anchored block: resolution falls back to keeping the cursor
	// visible rather than panicking or using a stale offset.
	ci.view_anchor_id = 9999
	ci.view_anchor_rel = 0
	ci.msg_cursor_id = 4
	ci.view_cursor_id = 4 // no cursor change; force the changed+anchor branch
	offset = message_view_resolve_scroll(&ci, 10, true)
	testing.expect(t, offset >= 0 && offset <= max(ci.view.total_height - 10, 0))
}

@(test)
message_viewport_builds_only_visible_blocks :: proc(t: ^testing.T) {
	sync.guard(&mv_test_lock)
	app: App
	defer tui.destroy(&app.ui)
	app.chats = make([dynamic]ChatInfo)
	defer {
		for &c in app.chats do destroy_chat(&c)
		delete(app.chats)
	}
	msg_count := 40
	ci: ChatInfo
	ci.id = 1
	ci.title = strings.clone("chat")
	ci.loaded = true
	ci.bot_loaded = true
	ci.top_loaded = true
	window_ensure(&ci.messages, MAX_VIEWPORT_SIZE)
	msgs := make([dynamic]MessageInfo, 0, msg_count, context.temp_allocator)
	for i in 0 ..< msg_count {
		append(&msgs, mv_msg(i64(i + 1), strings.repeat("line of message text ", 8), 1, 100))
	}
	mv_window_set_display(&ci, msgs[:])
	append(&app.chats, ci)
	app.active_idx = 0
	app.active_chat = 1
	app.focus = .Messages
	app.cached_root_width = 80
	app.cached_root_height = 24
	app.show_chat_info = false
	// The cursor defaults to the newest message; build_messages_and_input
	// should materialize the bottom of the timeline.
	tui.begin_frame(&app.ui, {0, 0, 80, 24})
	build_messages_and_input(&app)
	tui.end_frame(&app.ui)
	tui.solve(&app.ui)

	chat := &app.chats[0]
	testing.expect(t, app.msg_content_id != 0, "msg_content built")
	testing.expect(t, len(chat.view.blocks) == msg_count, "model has all blocks")
	testing.expect(t, chat.view.total_height > chat.view_height, "fixture overflows viewport")

	newest_id := tui.ui_id_i64("box", 40, app.msg_content_id)
	newest_rect := tui.get_node_rect(&app.ui, newest_id)
	testing.expect(t, newest_rect.h == chat.view.blocks[msg_count - 1].height, "newest block materialized")
	testing.expect_value(t, newest_rect.w, 80)
	testing.expect(
		t,
		newest_rect.y >= 0 && newest_rect.y + newest_rect.h <= 24,
		"newest block is inside the viewport",
	)
	oldest_id := tui.ui_id_i64("box", 1, app.msg_content_id)
	testing.expect_value(t, tui.get_node_rect(&app.ui, oldest_id).h, 0)
}
