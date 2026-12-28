package main

import "core:testing"

import nc "notcurses"

@(test)
match_chord_single_prefix_and_sequence :: proc(t: ^testing.T) {
	bindings := []Binding{
		{chord = {{key = 'g'}, {key = 'g'}}, action = .ScrollFirst},
		{chord = {{key = 'g'}, {key = 'r'}}, action = .JumpToReply},
		{chord = {{key = 'j'}}, action = .ScrollDown},
	}
	kb := Keymap{bindings = bindings}

	action, kind := match_chord(kb, []KeyStroke{{key = 'g'}})
	testing.expect_value(t, kind, Match_Kind.Prefix)

	action, kind = match_chord(kb, []KeyStroke{{key = 'g'}, {key = 'g'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ScrollFirst)

	action, kind = match_chord(kb, []KeyStroke{{key = 'g'}, {key = 'r'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.JumpToReply)

	action, kind = match_chord(kb, []KeyStroke{{key = 'j'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ScrollDown)

	action, kind = match_chord(kb, []KeyStroke{{key = 'x'}})
	testing.expect_value(t, kind, Match_Kind.None)
	_ = action
}

@(test)
match_chord_specific_and_shared :: proc(t: ^testing.T) {
	specific := []Binding{
		{chord = {{key = 'g'}, {key = 'r'}}, action = .JumpToReply},
		{chord = {{key = 'j'}}, action = .Reply},
	}
	kb := Keymap{bindings = specific, shared = scroll_bindings}

	// Shared chord resolves when specific has no matching binding.
	action, kind := match_chord(kb, []KeyStroke{{key = 'g', mods = M_SHIFT}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ScrollLast)

	// Specific binding overrides a shared chord with the same keys.
	action, kind = match_chord(kb, []KeyStroke{{key = 'j'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.Reply)

	// A one-stroke prefix of both specific (`g r`) and shared (`g g`) chords.
	action, kind = match_chord(kb, []KeyStroke{{key = 'g'}})
	testing.expect_value(t, kind, Match_Kind.Prefix)
	action, kind = match_chord(kb, []KeyStroke{{key = 'g'}, {key = 'g'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, action, Action.ScrollFirst)
}

@(test)
handle_key_pending_chord_state :: proc(t: ^testing.T) {
	app: App
	app.focus = .Messages
	app.active_idx = -1
	app.keybinds = default_keybinds()
	app.busy.paused = true // avoid diagnostic allocations in this unit test

	// `g` is a chord prefix; it waits for the next stroke.
	handle_key(&app, nc.NcInput{id = 'g'})
	testing.expect_value(t, app.key_state.len, 1)

	// `g g` completes ScrollFirst and clears the pending state.
	handle_key(&app, nc.NcInput{id = 'g'})
	testing.expect_value(t, app.key_state.len, 0)

	// `g r` completes the view-specific JumpToReply chord.
	handle_key(&app, nc.NcInput{id = 'g'})
	testing.expect_value(t, app.key_state.len, 1)
	handle_key(&app, nc.NcInput{id = 'r'})
	testing.expect_value(t, app.key_state.len, 0)

	// A non-matching stroke cancels the prefix and is processed fresh.
	handle_key(&app, nc.NcInput{id = 'g'})
	testing.expect_value(t, app.key_state.len, 1)
	handle_key(&app, nc.NcInput{id = 'j'})
	testing.expect_value(t, app.key_state.len, 0)
}

@(test)
scroll_target_for_modes_and_focus :: proc(t: ^testing.T) {
	testing.expect_value(t, scroll_target_for(.Normal, .Chats), Scroll_Target.Chats)
	testing.expect_value(t, scroll_target_for(.Normal, .Messages), Scroll_Target.Messages)
	testing.expect_value(t, scroll_target_for(.Normal, .Auth), Scroll_Target.None)
	testing.expect_value(t, scroll_target_for(.Insert, .Messages), Scroll_Target.None)
	testing.expect_value(t, scroll_target_for(.ProcsPanel, .Messages), Scroll_Target.Procs)
	testing.expect_value(t, scroll_target_for(.TopicsPanel, .Messages), Scroll_Target.Topics)
	testing.expect_value(t, scroll_target_for(.BusyPanel, .Messages), Scroll_Target.Busy)
	testing.expect_value(t, scroll_target_for(.ChatSearch, .Chats), Scroll_Target.ChatSearch)
}
