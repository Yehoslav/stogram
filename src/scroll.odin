package main

import "core:math"

ScrollAlign :: enum {
	Top,
	Bottom,
}

ScrollView :: struct {
	offset:       int,
	avail_height: int,
	cursor_y:     int,
	total_height: int,
	base_y:       int,
	align:        ScrollAlign,
}

scroll_begin :: proc(sv: ^ScrollView, avail_height: int, align := ScrollAlign.Top) {
	sv.avail_height = avail_height
	sv.cursor_y = 0
	sv.total_height = 0
	sv.align = align
	sv.base_y = 0
}

scroll_item :: proc(sv: ^ScrollView, height: int) -> int {
	item_top := sv.cursor_y
	sv.cursor_y += height
	sv.total_height = sv.cursor_y
	y := item_top - sv.offset + sv.base_y
	if y < 0 || y >= sv.avail_height {return -1}
	return y
}

scroll_end :: proc(sv: ^ScrollView) {
	max_offset := max(sv.total_height - sv.avail_height, 0)
	if sv.offset > max_offset {sv.offset = max_offset}
	if sv.offset < 0 {sv.offset = 0}
	if sv.align == .Bottom && sv.total_height < sv.avail_height {
		sv.base_y = sv.avail_height - sv.total_height
	}
}

scroll_render :: proc(sv: ^ScrollView) {
	sv.cursor_y = 0
	sv.total_height = 0
}

scroll_ensure_visible :: proc(sv: ^ScrollView, item_y: int, item_h: int, margin: int) {
	if item_y < sv.offset + margin {
		sv.offset = max(item_y - margin, 0)
	}
	if item_y + item_h > sv.offset + sv.avail_height - margin {
		sv.offset = item_y + item_h - sv.avail_height + margin
	}
}
