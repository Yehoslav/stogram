package main

import "core:fmt"

// Runtime configuration service. Values live as typed fields in Config;
// the option registry is the string-facing validated front end used by CLI
// flags, config loading and future Lua/runtime :set commands.

Theme_Mode :: enum {
	Default,
	Terminal,
}

Option_ID :: enum {
	Theme_Mode,
}

Option_Kind :: enum {
	Bool,
	Int,
	Enum,
	String,
}

Option_Value :: union {
	bool,
	int,
	string,
}

Option_Spec :: struct {
	id:      Option_ID,
	name:    string,
	kind:    Option_Kind,
	choices: []string,
	min:     int,
	max:     int,
}

option_specs := []Option_Spec {
	{id = .Theme_Mode, name = "theme.mode", kind = .Enum, choices = {"default", "terminal"}},
}

Config :: struct {
	theme_mode: Theme_Mode,
}

config_defaults :: proc() -> Config {
	return Config{theme_mode = .Default}
}

option_by_name :: proc(name: string) -> (Option_Spec, bool) {
	for spec in option_specs {
		if spec.name == name {
			return spec, true
		}
	}
	return {}, false
}

option_by_id :: proc(id: Option_ID) -> ^Option_Spec {
	for &spec in option_specs {
		if spec.id == id {
			return &spec
		}
	}
	return nil
}

@(private)
config_get_value :: proc(c: ^Config, id: Option_ID) -> Option_Value {
	switch id {
	case .Theme_Mode:
		return theme_mode_name(c.theme_mode)
	}
	return nil
}

@(private)
config_set_value :: proc(c: ^Config, id: Option_ID, value: Option_Value) -> bool {
	switch id {
	case .Theme_Mode:
		name, ok := value.(string)
		if !ok do return false
		mode, mode_ok := theme_mode_from_name(name)
		if !mode_ok do return false
		c.theme_mode = mode
		return true
	}
	return false
}

theme_mode_name :: proc(mode: Theme_Mode) -> string {
	switch mode {
	case .Default:
		return "default"
	case .Terminal:
		return "terminal"
	}
	return "default"
}

theme_mode_from_name :: proc(name: string) -> (Theme_Mode, bool) {
	switch name {
	case "default":
		return .Default, true
	case "terminal":
		return .Terminal, true
	}
	return .Default, false
}

@(private)
config_apply :: proc(app: ^App, id: Option_ID) {
	switch id {
	case .Theme_Mode:
		terminal := app.config.theme_mode == .Terminal
		if app.ncs != nil {
			app.theme = terminal_theme(app.ncs, terminal)
		} else {
			app.theme = stoogram_theme_terminal(16) if terminal else stoogram_theme
		}
	}
}

config_get :: proc(app: ^App, name: string) -> (Option_Value, bool) {
	spec, ok := option_by_name(name)
	if !ok do return nil, false
	return config_get_value(&app.config, spec.id), true
}

config_get_string :: proc(app: ^App, name: string) -> (string, bool) {
	value, ok := config_get(app, name)
	if !ok do return "", false
	switch v in value {
	case bool:
		return "true" if v else "false", true
	case int:
		return fmt.tprintf("%d", v), true
	case string:
		return v, true
	}
	return "", false
}

@(private)
config_parse_value :: proc(spec: ^Option_Spec, value: string) -> (Option_Value, bool) {
	switch spec.kind {
	case .Bool:
		switch value {
		case "true", "1", "yes", "on":
			return true, true
		case "false", "0", "no", "off":
			return false, true
		}
		return nil, false
	case .Int:
		// Keep numeric option parsing minimal until more numeric options exist.
		return nil, false
	case .String:
		return value, true
	case .Enum:
		for choice in spec.choices {
			if choice == value {
				return value, true
			}
		}
		return nil, false
	}
	return nil, false
}

config_set_string :: proc(app: ^App, name: string, value: string) -> bool {
	spec, ok := option_by_name(name)
	if !ok do return false
	if spec.kind == .Enum && len(spec.choices) > 0 {
		valid := false
		for choice in spec.choices {
			if choice == value {
				valid = true
				break
			}
		}
		if !valid do return false
	}
	parsed, parsed_ok := config_parse_value(&spec, value)
	if !parsed_ok do return false
	if !config_set_value(&app.config, spec.id, parsed) do return false
	config_apply(app, spec.id)
	return true
}
