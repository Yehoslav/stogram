package main

import "core:log"
import "core:testing"
import "core:strings"
import "core:slice"

mkmsg :: proc(id: i64) -> MessageInfo {
	return MessageInfo{id = id, content = strings.clone("")}
}

ph_count :: proc(ci: ^ChatInfo) -> int {
	n := 0
	for m in ci.messages {
		if m.placeholder != nil {n += 1}
	}
	return n
}

real_count :: proc(ci: ^ChatInfo) -> int {
	n := 0
	for m in ci.messages {
		if m.placeholder == nil {n += 1}
	}
	return n
}


@(test)
initial_creates_end_placeholder :: proc(t: ^testing.T) {
	ci := ChatInfo{messages = make([dynamic]MessageInfo)}
	defer destroy_chat(&ci)

	merge_messages(&ci, {mkmsg(1020), mkmsg(1010)}, .Initial, 0, 0)
	last_msg := slice.last(ci.messages[:])
	ph, ph_ok := last_msg.placeholder.?

	testing.expect_value(t, real_count(&ci), 2)
	testing.expect_value(t, ph_count(&ci), 1)
	testing.expect(t, ph_ok && ph.position == .End, "Last message is an .End placeholder")
	testing.expect(t, !ci.loaded_all, "not exhausted")
}

@(test)
short_response_preserves_end_placeholder :: proc(t: ^testing.T) {
	ci := ChatInfo{messages = make([dynamic]MessageInfo)}
	defer destroy_chat(&ci)

	merge_messages(&ci, {mkmsg(1050), mkmsg(1040), mkmsg(1030), mkmsg(1020), mkmsg(1010)}, .Initial, 0, 0)

	merge_messages(&ci, {mkmsg(1010), mkmsg(1000), mkmsg(990), mkmsg(980)}, .Older, 1009, 1010) 
	last_msg := slice.last(ci.messages[:])
	ph, ph_ok := last_msg.placeholder.?

	testing.expect_value(t, ph_count(&ci), 1)
	testing.expect(t, ph_ok && ph.position == .End, "Last message is an .End placeholder")
	testing.expect(t, !ci.loaded_all, "short response must NOT set loaded_all")
}

@(test)
older_exhausts_on_zero_new_messages :: proc(t: ^testing.T) {
	ci := ChatInfo{messages = make([dynamic]MessageInfo)}
	defer destroy_chat(&ci)

	merge_messages(&ci, {mkmsg(100)}, .Initial, 0, 0)

	// Older with boundary_id=100: no new messages (already have it)
	merge_messages(&ci, nil, .Older, 99, 100)
	testing.expect(t, ci.loaded_all, "zero new → exhausted")
	testing.expect_value(t, ph_count(&ci), 0)
	testing.expect_value(t, real_count(&ci), 1)
}

@(test)
reply_jump_preserves_gap_boundaries :: proc(t: ^testing.T) {
	ci := ChatInfo{messages = make([dynamic]MessageInfo)}
	defer destroy_chat(&ci)

	merge_messages(&ci, {mkmsg(1050), mkmsg(1040), mkmsg(1030), mkmsg(1020), mkmsg(1010)}, .Initial, 0, 0)

	// Jump to msg 500 — loads around it
	msgs := []MessageInfo{mkmsg(550), mkmsg(540), mkmsg(530), mkmsg(520), mkmsg(510),
	                      mkmsg(500), mkmsg(490), mkmsg(480), mkmsg(470), mkmsg(460), mkmsg(450)}
	merge_messages(&ci, msgs, .AroundReply, 0, 500)

	testing.expect_value(t, real_count(&ci), 16)
	testing.expect_value(t, ph_count(&ci), 3)
	testing.expect(t, !ci.loaded_all, "not exhausted")

	// Older partial fill: 3 messages into the gap (1000, 990, 980)
	merge_messages(&ci, {mkmsg(1010), mkmsg(1000), mkmsg(990), mkmsg(980)}, .Older, 1009, 0)
	// Gap NOT closed — 97..56 still missing. Intermediate .End must survive.
	testing.expect_value(t, real_count(&ci), 19)
	testing.expect_value(t, ph_count(&ci), 3)
	testing.expect(t, !ci.loaded_all, "not exhausted")
}

@(test)
reply_jump_gap_filled_from_both_sides :: proc(t: ^testing.T) {
	ci := ChatInfo{messages = make([dynamic]MessageInfo)}
	defer destroy_chat(&ci)

	merge_messages(&ci, {mkmsg(1050), mkmsg(1040), mkmsg(1030), mkmsg(1020), mkmsg(1010)}, .Initial, 0, 0)

	msgs := []MessageInfo{mkmsg(890), mkmsg(880), mkmsg(870), mkmsg(860), mkmsg(850),
	                      mkmsg(840), mkmsg(830), mkmsg(820), mkmsg(810), mkmsg(800)}
	merge_messages(&ci, msgs, .AroundReply, 0, 890)
	testing.expect_value(t, ph_count(&ci), 3)

	all_gap := make([]MessageInfo, 13, context.temp_allocator)
	for i := 0; i < 13; i += 1 {
		all_gap[i] = mkmsg(i64(1010 - i*10))
	}
	merge_messages(&ci, all_gap[:], .Older, 1009, 1010)

	testing.expect_value(t, ph_count(&ci), 1)
	testing.expect_value(t, real_count(&ci), 26)

	merge_messages(&ci, nil, .Older, 799, 800)
	testing.expect_value(t, ph_count(&ci), 0)
	testing.expect_value(t, real_count(&ci), 26)
}

@(test)
multiple_reply_jumps_merge_correctly :: proc(t: ^testing.T) {
	ci := ChatInfo{messages = make([dynamic]MessageInfo)}
	defer destroy_chat(&ci)

	merge_messages(&ci, {mkmsg(1000), mkmsg(990), mkmsg(980), mkmsg(970)}, .Initial, 0, 0)

	// Jump to msg 50
	merge_messages(&ci, {mkmsg(550), mkmsg(540), mkmsg(530), mkmsg(520), mkmsg(510),
	                     mkmsg(500), mkmsg(490), mkmsg(480), mkmsg(470), mkmsg(460), mkmsg(450)},
	               .AroundReply, 0, 500)
	testing.expect(t, ph_count(&ci) == 3, "3 placeholders after first jump")
	testing.expect(t, real_count(&ci) == 15, "15 real msgs")

	// Full older load — fills gap completely
	merge_messages(&ci, {mkmsg(960), mkmsg(950), mkmsg(940), mkmsg(930), mkmsg(920),
	                     mkmsg(910), mkmsg(900), mkmsg(890), mkmsg(880), mkmsg(870)},
	               .Older, 970, 0)
	testing.expect(t, real_count(&ci) == 25, "merged 25 real msgs")
	testing.expect(t, !ci.loaded_all, "not exhausted")
}

@(test)
reply_prefetch_preserves_intermediate_placeholder :: proc(t: ^testing.T) {
	// Reproduces the real-world bug: ReplyPrefetch loading centered messages
	// between two existing ranges must preserve the upper range's .End.
	ci := ChatInfo{messages = make([dynamic]MessageInfo)}
	defer destroy_chat(&ci)

	// Initial load: a few messages at top
	merge_messages(&ci, {mkmsg(1286105726976), mkmsg(1286104678400)}, .Initial, 0, 0)

	// Older load: 5 messages below
	merge_messages(&ci, {mkmsg(1286104678400), mkmsg(1286103628800), mkmsg(1286102579200), mkmsg(1286100482048),
	                     mkmsg(1286099433472), mkmsg(1286098384896)}, .Older, 1286104678399, 1286104678400)
	// State: 7 real msgs + 1 .End
	testing.expect_value(t, real_count(&ci), 7)
	testing.expect_value(t, ph_count(&ci), 1)

	// Simulate ReplyPrefetch: loads 21 messages centered on a target at ~1285775425536,
	// which is well BELOW the loaded 7 messages — creates a second loaded range.
	// The new range is at IDs 1285776472064..1285774376960 (21 msgs centered on target)
	target_id: i64 = 1285775425536
	lower_msgs := make([]MessageInfo, 21, context.temp_allocator)
	for i := 0; i < 21; i += 1 {
		lower_msgs[i] = mkmsg(target_id - 1048576 * i64(i - 10))
	}
	merge_messages(&ci, lower_msgs[:], .ReplyPrefetch, 0, target_id)
	// There are now two loaded ranges with a gap between them.
	// MUST have 3 placeholders: .End(upper), .Start(lower), .End(bottom)
	testing.expect_value(t, ph_count(&ci), 3)
	testing.expect(t, !ci.loaded_all, "not exhausted")
}

@(test)
consecutive_merges_with_gaps :: proc(t: ^testing.T) {
	// Each merge must preserve gap markers that belong to other ranges.
	ci := ChatInfo{messages = make([dynamic]MessageInfo)}
	defer destroy_chat(&ci)

	merge_messages(&ci, {mkmsg(1000), mkmsg(990), mkmsg(980), mkmsg(970), mkmsg(960)}, .Initial, 0, 0)
	testing.expect(t, ph_count(&ci) == 1, "1 placeholders across 1 range")



	// Gap 2: jump to msg 55 → creates range 60..50
	merge_messages(&ci, {mkmsg(600), mkmsg(590), mkmsg(580), mkmsg(570), mkmsg(560), mkmsg(550),
	                     mkmsg(540), mkmsg(530), mkmsg(520), mkmsg(510), mkmsg(500)},
	               .AroundReply, 0, 55)
	{
		msg := ci.messages[5]
		ph, ph_ok := msg.placeholder.?
		testing.expect(t, ph_ok && ph.position == .End, "the .End placeholder of the initial range is preserved")
	}

	{
		msg := ci.messages[6]
		ph, ph_ok := msg.placeholder.?
		testing.expect(t, ph_ok && ph.position == .Start, "the .Start placeholder of the secondary range is preserved")
	}
	{
		msg := ci.messages[18]
		ph, ph_ok := msg.placeholder.?
		testing.expect(t, ph_ok && ph.position == .End, "the .End placeholder of the secondary range is preserved")
	}
	testing.expect(t, ph_count(&ci) == 3, "3 placeholders across 2 ranges")

	// Gap 1: jump to msg 75 → creates range 80..70
	merge_messages(&ci, {mkmsg(900), mkmsg(890), mkmsg(880), mkmsg(870), mkmsg(860), mkmsg(850),
	                     mkmsg(840), mkmsg(830), mkmsg(820), mkmsg(810), mkmsg(800)},
	               .AroundReply, 0, 75)
	{
		msg := ci.messages[5]
		ph, ph_ok := msg.placeholder.?
		testing.expect(t, ph_ok && ph.position == .End, "the .End placeholder of the initial range is preserved")
	}
	{
		msg := ci.messages[19]
		ph, ph_ok := msg.placeholder.?
		testing.expect(t, ph_ok && ph.position == .Start, "the .Start placeholder of the secondary range is preserved")
	}
	{
		msg := ci.messages[31]
		ph, ph_ok := msg.placeholder.?
		testing.expect(t, ph_ok && ph.position == .End, "the .End placeholder of the secondary range is preserved")
	}
	{
		msg := ci.messages[6]
		ph, ph_ok := msg.placeholder.?
		testing.expect(t, ph_ok && ph.position == .Start, "the .Start placeholder of the third intermediate range is set")
		testing.expect(t, msg.id == 901, "The synthetic id of the .Start placholder of the third intermediate range is correct")
	}
	{
		msg := ci.messages[18]
		ph, ph_ok := msg.placeholder.?
		testing.expect(t, ph_ok && ph.position == .End, "the .End placeholder of the third intermediate range is set")
		testing.expect(t, msg.id == 799, "The synthetic id of the .End placholder of the third intermediate range is correct")
	}

	// After 4 consecutive AroundReply merges, we should have 5 loaded ranges
	// with 4 gaps between them, plus one bottom gap below range 5.
	// Each of the 4 between-range gaps needs an .End and .Start.
	// The bottom gap needs an .End.
	testing.expect(t, ph_count(&ci) == 5, "5 placeholders across 3 ranges")
	testing.expect(t, real_count(&ci) == 27, "27 real msgs")
	testing.expect(t, !ci.loaded_all, "not exhausted")
}

@(test)
fill_in_the_gap :: proc(t: ^testing.T) {
	// Each merge must preserve gap markers that belong to other ranges.
	ci := ChatInfo{messages = make([dynamic]MessageInfo)}
	defer destroy_chat(&ci)

	merge_messages(&ci, {mkmsg(1000), mkmsg(990), mkmsg(980), mkmsg(970), mkmsg(960)}, .Initial, 0, 0)

	// Gap 2: jump to msg 55 → creates range 60..50
	merge_messages(&ci, {mkmsg(900), mkmsg(890), mkmsg(880), mkmsg(870), mkmsg(860)},
	               .AroundReply, 0, 55)
	testing.expect(t, ph_count(&ci) == 3, "3 placeholders across 3 ranges")

	merge_messages(&ci, {mkmsg(960), mkmsg(950), mkmsg(940), mkmsg(930), mkmsg(920), mkmsg(910),
	                     mkmsg(900)},
		.AroundReply, 0, 35)

	testing.expect(t, real_count(&ci) == 15, "15 real msgs")
	testing.expect(t, ph_count(&ci) == 1, "1 placeholders across 1 range")
	testing.expect(t, !ci.loaded_all, "not exhausted")
}

// I don't yet know what scenario would this apply to
loaded_all_not_set_by_short_newer :: proc(t: ^testing.T) {
	ci := ChatInfo{messages = make([dynamic]MessageInfo)}
	defer destroy_chat(&ci)

	merge_messages(&ci, {mkmsg(50), mkmsg(49), mkmsg(48)}, .Initial, 0, 0)

	// Newer with only 2 returned (fewer than 50 — not exhausted upward)
	merge_messages(&ci, {mkmsg(52), mkmsg(51)}, .Newer, 0, 0)
	testing.expect(t, !ci.loaded_all, "short Newer must NOT affect loaded_all")
	testing.expect(t, ph_count(&ci) == 1, "1 placeholders across 1 range")
}

@(test)
load_message_by_newer :: proc(t: ^testing.T) {
	ci := ChatInfo{messages = make([dynamic]MessageInfo)}
	defer destroy_chat(&ci)

	merge_messages(&ci, {mkmsg(1000), mkmsg(990), mkmsg(980), mkmsg(970), mkmsg(960)}, .Initial, 0, 0)

	// Gap 2: jump to msg 55 → creates range 60..50
	merge_messages(&ci, {mkmsg(880), mkmsg(870), mkmsg(860)}, .AroundReply, 0, 55)
	// tested by consecutive_merges_with_gaps
	{ // Test just to be sure that the placeholder actually changes after the next merge
		msg := ci.messages[6]
		ph, ph_ok := msg.placeholder.?
		testing.expect(t, ph_ok && ph.position == .Start, "the .Start placeholder of the second the second range is set")
		testing.expect(t, msg.id == 881, "The synthetic id of the .Start placholder of the second range")
	}

	merge_messages(&ci, {mkmsg(920), mkmsg(910), mkmsg(900), mkmsg(900), mkmsg(890), mkmsg(880)}, .Newer, 0, 35)
	{
		msg := ci.messages[5]
		ph, ph_ok := msg.placeholder.?
		testing.expect(t, ph_ok && ph.position == .End, "the .End placeholder of the initial range is preserved")
	}
	{
		msg := ci.messages[6]
		ph, ph_ok := msg.placeholder.?
		testing.expect(t, ph_ok && ph.position == .Start, "the .Start placeholder after extending the second range is set")
		testing.expect(t, msg.id == 921, "The synthetic id of the .Start placholder of the third intermediate range is correct")
	}
	testing.expect(t, ph_count(&ci) == 3, "3 placeholders across 2 ranges")

	merge_messages(&ci, {mkmsg(960), mkmsg(950), mkmsg(940), mkmsg(930), mkmsg(920)}, .AroundReply, 0, 35)
	testing.expect(t, ph_count(&ci) == 1, "1 placeholders across 1 range (gap is closed)")
	testing.expect(t, !ci.loaded_all, "short Newer must NOT affect loaded_all")
}

