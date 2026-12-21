package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

CLIPBOARD_IMAGE_TYPES :: []string {
	"image/png",
	"image/jpeg",
	"image/jpg",
	"image/webp",
	"image/gif",
	"image/bmp",
}

clipboard_run_capture :: proc(args: []string) -> ([]u8, bool) {
	state, stdout, stderr, err := os.process_exec(
		os.Process_Desc{command = args},
		context.temp_allocator,
	)
	if err != nil do return nil, false
	if !state.success || len(stdout) == 0 do return nil, false
	return stdout, true
}

clipboard_pick_image_type :: proc(types_text: string) -> string {
	lines := strings.split_lines(types_text, context.temp_allocator)
	for preferred in CLIPBOARD_IMAGE_TYPES {
		for line in lines {
			t := strings.trim_space(line)
			if t == preferred {return preferred}
		}
	}
	return ""
}

clipboard_mime_extension :: proc(mime: string) -> string {
	switch mime {
	case "image/png":
		return "png"
	case "image/jpeg", "image/jpg":
		return "jpg"
	case "image/webp":
		return "webp"
	case "image/gif":
		return "gif"
	case "image/bmp":
		return "bmp"
	}
	return "png"
}

save_clipboard_image :: proc(data: []u8, mime: string) -> (string, bool) {
	ext := clipboard_mime_extension(mime)
	stamp := time.to_unix_nanoseconds(time.now())
	path := fmt.aprintf(
		"/tmp/stogram_clipboard_%d_%d.%s",
		os.get_pid(),
		stamp,
		ext,
	)
	if err := os.write_entire_file(path, data); err != nil {
		delete(path)
		return "", false
	}
	return path, true
}

// clipboard_read_image saves an image from the system clipboard to a temporary
// file and returns its path. Supports Wayland (wl-paste) and X11 (xclip).
clipboard_read_image :: proc() -> (string, bool) {
	if types, ok := clipboard_run_capture({"wl-paste", "--list-types"}); ok {
		mime := clipboard_pick_image_type(string(types))
		if mime != "" {
			if data, dok := clipboard_run_capture(
				{"wl-paste", "--type", mime, "--no-newline"},
			); dok {
				if path, sok := save_clipboard_image(data, mime); sok {
					return path, true
				}
			}
		}
	}

	if types, ok := clipboard_run_capture(
		{"xclip", "-selection", "clipboard", "-t", "TARGETS", "-o"},
	); ok {
		mime := clipboard_pick_image_type(string(types))
		if mime != "" {
			if data, dok := clipboard_run_capture(
				{"xclip", "-selection", "clipboard", "-t", mime, "-o"},
			); dok {
				if path, sok := save_clipboard_image(data, mime); sok {
					return path, true
				}
			}
		}
	}

	return "", false
}
