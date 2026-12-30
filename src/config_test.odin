package main

import "core:testing"

import nc "notcurses"

@(test)
config_option_registry_roundtrips_theme_mode :: proc(t: ^testing.T) {
	app: App
	app.config = config_defaults()
	defer keybinds_destroy(&app.keybinds)
	defer action_registry_destroy(&app)

	name, ok := config_get_string(&app, "theme.mode")
	testing.expect(t, ok)
	testing.expect_value(t, name, "default")
	testing.expect(t, !config_set_string(&app, "theme.mode", "nonsense"), "invalid enum rejected")
	testing.expect(t, config_set_string(&app, "theme.mode", "terminal"), "valid enum accepted")
	testing.expect_value(t, app.config.theme_mode, Theme_Mode.Terminal)
	testing.expect_value(t, app.theme.accent.mode, Alpha_Mode.Palette)
	testing.expect(t, !config_set_string(&app, "no.such.option", "1"))
}

@(test)
action_registry_dispatches_builtin_and_user_actions :: proc(t: ^testing.T) {
	app: App
	app.keybinds = default_keybinds()
	defer {
		keybinds_destroy(&app.keybinds)
		action_registry_destroy(&app)
		delete(app.notifications)
	}

	builtin, ok := action_ref_from_name(&app, "refresh_chat_info")
	testing.expect(t, ok)
	testing.expect(t, builtin == .RefreshChatInfo)

	handler :: proc(app: ^App, ctx: Action_Context) {
		_ = ctx
		app.show_chat_info = true
	}
	user_ref, registered := register_user_action(&app, "custom_test", "test action", handler)
	testing.expect(t, registered)
	_, dup := register_user_action(&app, "custom_test", "dup", handler)
	testing.expect(t, !dup, "duplicate name rejected")
	_, name_ok := action_ref_from_name(&app, "custom_test")
	testing.expect(t, name_ok)
	testing.expect_value(t, action_ref_description(&app, user_ref), "test action")
	dispatch_action_ref(&app, user_ref, .Normal, .Messages, KeyStroke{key = 'x'}, nc.NcInput{})
	testing.expect(t, app.show_chat_info, "user action callback ran")
}

@(test)
chord_parser_handles_sequences_modifiers_and_named_keys :: proc(t: ^testing.T) {
	chord, ok := parse_chord_string("g r")
	testing.expect(t, ok)
	defer delete(chord)
	testing.expect_value(t, len(chord), 2)
	testing.expect_value(t, chord[0], KeyStroke{key = 'g'})
	testing.expect_value(t, chord[1], KeyStroke{key = 'r'})

	ctrl, ok2 := parse_chord_string("<C-r>")
	testing.expect(t, ok2)
	defer delete(ctrl)
	testing.expect_value(t, ctrl[0], KeyStroke{key = 'r', mods = M_CTRL})

	upper, ok3 := parse_chord_string("G")
	testing.expect(t, ok3)
	defer delete(upper)
	testing.expect_value(t, upper[0], KeyStroke{key = 'g', mods = M_SHIFT})

	enter, ok4 := parse_chord_string("<S-Enter>")
	testing.expect(t, ok4)
	defer delete(enter)
	testing.expect_value(t, enter[0], KeyStroke{key = 13, mods = M_SHIFT})

	bad, ok5 := parse_chord_string("<C->")
	testing.expect(t, !ok5)
	_ = bad
}

@(test)
dynamic_keymap_set_and_delete_overrides_default :: proc(t: ^testing.T) {
	app: App
	app.keybinds = default_keybinds()
	app.actions = Action_Registry{}
	defer {
		keybinds_destroy(&app.keybinds)
		action_registry_destroy(&app)
	}

	testing.expect(t, keymap_set_string(&app, .Normal, .Messages, "<C-r>", "reply"))
	kb := keymap_for(&app.keybinds, .Normal, .Messages)
	ref, kind := match_chord(kb, []KeyStroke{{key = 'r', mods = M_CTRL}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, ref, Action_Ref(.Reply))

	testing.expect(t, keymap_del_string(&app, .Normal, .Messages, "<C-r>"))
	kb = keymap_for(&app.keybinds, .Normal, .Messages)
	ref, kind = match_chord(kb, []KeyStroke{{key = 'r', mods = M_CTRL}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, ref, Action_Ref(.RefreshChatInfo))
	// Deleting a default chord without a user override hides it.
	testing.expect(t, keymap_del_string(&app, .Normal, .Messages, "<C-r>"))
	kb = keymap_for(&app.keybinds, .Normal, .Messages)
	_, kind = match_chord(kb, []KeyStroke{{key = 'r', mods = M_CTRL}})
	testing.expect_value(t, kind, Match_Kind.None)
	kb = keymap_for(&app.keybinds, .Normal, .Messages)
	ref, kind = match_chord(kb, []KeyStroke{{key = 'g'}, {key = 'r'}})
	testing.expect_value(t, kind, Match_Kind.Exact)
	testing.expect_value(t, ref, Action_Ref(.JumpToReply))
}
