package main

import "core:fmt"
import "core:strings"
import "core:time"

import nc "notcurses"

NOTIFY_DURATION :: 5 * time.Second

Notification :: struct {
	text: string,
	time: time.Time,
}

push_notification :: proc(app: ^App, text: string) {
	notif_text := strings.clone(text)
	append(&app.notifications, Notification{text = notif_text, time = time.now()})
}

draw_notifications :: proc(app: ^App, cols: int) {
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
