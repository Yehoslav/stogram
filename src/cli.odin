package main

import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"

Cli_Options :: struct {
	terminal_colors:      bool,
	busy_open:            bool,
	config_path:          string, // borrowed from os.args; empty means default
	config_explicit:      bool,
	config_missing_value: bool,
}

parse_cli_args :: proc(args: []string) -> (opts: Cli_Options) {
	for i := 0; i < len(args); i += 1 {
		arg := args[i]
		if arg == "--terminal-colors" {
			opts.terminal_colors = true
		} else if arg == "--busy" || arg == "--busy-screen" || arg == "-b" {
			opts.busy_open = true
		} else if arg == "--config" {
			if i + 1 < len(args) {
				i += 1
				opts.config_path = args[i]
				opts.config_explicit = true
			} else {
				opts.config_missing_value = true
			}
		} else if strings.has_prefix(arg, "--config=") {
			opts.config_path = arg[len("--config="):]
			opts.config_explicit = true
		}
	}
	return
}

default_config_path :: proc() -> string {
	if xdg := os.get_env("XDG_CONFIG_HOME", context.temp_allocator); len(xdg) > 0 {
		return fmt.tprintf("%s/stogram/init.lua", xdg)
	}
	if home := os.get_env("HOME", context.temp_allocator); len(home) > 0 {
		return fmt.tprintf("%s/.config/stogram/init.lua", home)
	}
	return ""
}

// config_load_file loads a Lua config transactionally: if the script fails,
// config values, keymaps and user actions are restored to their prior state.
config_load_file :: proc(app: ^App, path: string) -> bool {
	saved_config := app.config
	saved_theme := app.theme
	ok, err := lua_config_load_file(app, path)
	if ok do return true
	keybinds_reset(&app.keybinds)
	action_registry_clear(app)
	app.config = saved_config
	app.theme = saved_theme
	log.warnf("Config error in %s: %s", path, err)
	push_notification(app, fmt.tprintf("Config error: %s", err))
	return false
}

config_load_startup :: proc(app: ^App, opts: Cli_Options) {
	if opts.config_missing_value {
		log.warnf("--config requires a path")
		push_notification(app, "--config requires a path")
		return
	}
	path := opts.config_path
	if !opts.config_explicit {
		path = default_config_path()
		if len(path) == 0 || !os.exists(path) do return
	} else if !os.exists(path) {
		log.warnf("Config file not found: %s", path)
		push_notification(app, fmt.tprintf("Config file not found: %s", path))
		return
	}
	config_load_file(app, path)
}
