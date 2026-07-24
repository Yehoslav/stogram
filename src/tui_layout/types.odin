package tui_layout

import nc "../notcurses"

Text_Style :: nc.Style

Alpha_Mode :: enum {
	Opaque,
	Transparent,
	Blend,
	Default,
}

UI_Color :: struct {
	channels: [4]u8,
	mode:     Alpha_Mode,
}

color_rgb :: proc(r, g, b: u8) -> UI_Color {
	return UI_Color{{r, g, b, 255}, .Opaque}
}

color_transparent :: proc() -> UI_Color {
	return UI_Color{mode = .Transparent}
}

UI_ID :: distinct u64

Rect :: struct {
	x, y, w, h: int,
}

Axis :: enum {
	Horizontal,
	Vertical,
}
Size_Kind :: enum {
	Fixed,
	Fill,
	Content,
	Fit_Text,
}
Anchor :: enum {
	Center,
	Top_Left,
	Top_Right,
	Bottom_Left,
}
Align :: enum {
	Left,
	Right,
	Center,
}
VAlign :: enum {
	Top,
	Middle,
	Bottom,
}

Pane_Size :: struct {
	kind: Size_Kind,
	w:    int, // Fixed: width constraint (0 = unset)
	h:    int, // Fixed: height constraint (0 = unset); Fit_Text: max_height
}

fixed :: proc(n: int) -> Pane_Size {
	return {kind = .Fixed, w = n, h = n}
}

fixed_w :: proc(w: int) -> Pane_Size {
	return {kind = .Fixed, w = w}
}

fixed_h :: proc(h: int) -> Pane_Size {
	return {kind = .Fixed, h = h}
}

fill :: proc() -> Pane_Size {
	return {kind = .Fill}
}

content :: proc() -> Pane_Size {
	return {kind = .Content}
}

fit_text :: proc(max_height := 0) -> Pane_Size {
	return {kind = .Fit_Text, h = max_height}
}

Measure_Text_Proc :: proc(text: string, avail_w: int) -> (width: int, height: int)

Node_Style :: struct($T: typeid) {
	fg:          UI_Color,
	bg:          UI_Color,
	text:        string,
	draw_border: bool,
	render_proc: proc(ctx: ^Context(T), node_idx: int, r: Rect, app: T),
	app_data:    rawptr,
	fill_char:   rune,
	text_style:  Text_Style,
	align:       Align,
	valign:      VAlign,
}

MAX_NODES :: 64
MAX_DEPTH :: 8
MAX_SCISSOR :: 16

UI_Node :: struct($T: typeid) {
	id:                 UI_ID,
	is_group:           bool,
	group_axis:         Axis,
	size:               Pane_Size,
	style:              Node_Style(T),
	resolved_w:         int,
	resolved_h:         int,
	calculated_rect:    Rect,
	parent:             int,
	first_child:        int,
	next_sibling:       int,
	is_floating:        bool,
	anchor:             Anchor,
	float_w, float_h:   int,
	offset_x, offset_y: int,
}

Scissor_Stack :: struct {
	rects: [MAX_SCISSOR]Rect,
	count: int,
}

Context :: struct($T: typeid) {
	measure_text_proc: Measure_Text_Proc,
	nodes:             [MAX_NODES]UI_Node(T),
	node_count:        int,
	stack:             [MAX_DEPTH]int,
	stack_top:         int,
	scissor:           Scissor_Stack,
	root_rect:         Rect,
}
