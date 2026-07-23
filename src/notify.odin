package main

import "core:fmt"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

import tui "tui_layout"

NOTIFY_DURATION :: 5 * time.Second

Notification :: struct {
	text: string,
	time: time.Time,
}

push_notification :: proc(app: ^App, text: string) {
	notif_text := strings.clone(text)
	append(&app.notifications, Notification{text = notif_text, time = time.now()})
}

build_notifications :: proc(app: ^App, cols: int) {
	now := time.now()
	to := 0
	for i in 0 ..< len(app.notifications) {
		if time.since(app.notifications[i].time) < NOTIFY_DURATION {
			if to != i {app.notifications[to] = app.notifications[i]}
			to += 1
		} else {
			delete(app.notifications[i].text)
		}
	}
	resize(&app.notifications, to)

	BORDER_W :: 1
	for n, i in app.notifications {
		txt := n.text
		max_w := cols - 6 - BORDER_W * 2
		if string_visual_width(txt) > max_w {
			graphemes, _, _, _ := utf8.decode_grapheme_clusters(txt, true, context.temp_allocator)
			ng := len(graphemes)
			byte_pos := 0
			vis := 0
			for i := 0; i < ng; i += 1 {
				g := graphemes[i]
				if vis + g.width > max_w - 1 {break}
				vis += g.width
				gb := (graphemes[i + 1].byte_index - g.byte_index) if i + 1 < ng else (len(txt) - g.byte_index)
				byte_pos += gb
			}
			txt = fmt.tprintf("%s…", txt[:byte_pos])
		}
		w := string_visual_width(txt) + BORDER_W * 2
		y := 1 + i

		id := fmt.tprintf("notif_%d", i)
		tui.floating(&app.ui, id, .Top_Right, w, 1, 0, y - 1)
		node := &app.ui.nodes[app.ui.node_count - 1]
		node.style.text = txt
		node.style.fg = {
			app.theme.status_accent.r,
			app.theme.status_accent.g,
			app.theme.status_accent.b,
			app.theme.status_accent.a,
		}
		node.style.bg = {
			app.theme.bg_elevated.r,
			app.theme.bg_elevated.g,
			app.theme.bg_elevated.b,
			app.theme.bg_elevated.a,
		}
	}
}
