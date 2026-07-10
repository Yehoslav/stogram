package main

import "core:fmt"
import "core:time"

import nc "notcurses"

NOTIFY_DURATION :: 5 * time.Second

Notification :: struct {
	text: string,
	time: time.Time,
}

push_notification :: proc(app: ^App, text: string) {
	append(&app.notifications, Notification{text = text, time = time.now()})
}

draw_notifications :: proc(app: ^App, cols: int) {
	now := time.now()
	keep := 0
	for n in app.notifications {
		if time.since(n.time) < NOTIFY_DURATION {
			app.notifications[keep] = n
			keep += 1
		}
	}
	resize(&app.notifications, keep)

	BORDER_W :: 1
	for n, i in app.notifications {
		y := 1 + i
		txt := n.text
		max_w := cols - 6 - BORDER_W * 2
		if len(txt) > max_w {
			txt = fmt.tprintf("%s…", txt[:max_w - 1])
		}
		start_x := cols - 4 - len(txt) - BORDER_W * 2

		set_fg(app.pl, PURPLE)
		set_bg(app.pl, PURPLE_DIM)
		nc.putstr_yx(app.pl, y, start_x, "│")
		nc.putstr_yx(app.pl, y, start_x + 1, fmt.tprintf("%*s", len(txt), " "))
		nc.putstr_yx(app.pl, y, start_x + 1, txt)
		reset_bg(app.pl)
	}
	reset_fg(app.pl)
}
