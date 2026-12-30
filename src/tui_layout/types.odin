package tui_layout

import nc "../notcurses"

Text_Style :: nc.Style

Alpha_Mode :: enum {
	Opaque,
	Transparent,
	Blend,
	Default,
	Palette,
}

UI_Color :: struct {
	channels: [4]u8,
	mode:     Alpha_Mode,
	palindex: u8, // indexed terminal color, valid when mode == .Palette
}

color_rgb :: proc(r, g, b: u8) -> UI_Color {
	return UI_Color{{r, g, b, 255}, .Opaque, 0}
}

color_palette :: proc(idx: u8) -> UI_Color {
	return UI_Color{{0, 0, 0, 255}, .Palette, idx}
}

color_transparent :: proc() -> UI_Color {
	return UI_Color{mode = .Transparent}
}

// color_default selects the terminal's own default foreground/background
// (not a fixed RGB value). Used by the --terminal-colors theme variant.
color_default :: proc() -> UI_Color {
	return UI_Color{channels = {0, 0, 0, 255}, mode = .Default}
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
	Elastic,
}

Node_Kind :: enum {
	Text,
	Input,
}
Anchor :: enum {
	Center,
	Top_Left,
	Top_Right,
	Bottom_Left,
	Bottom_Right,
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
	kind:    Size_Kind,
	w:       int, // Fixed: width constraint (0 = unset); Fit_Text: max_height
	h:       int, // Fixed: height constraint (0 = unset); Fit_Text: max_height
	max_w:   int, // Elastic: cap on fill width (0 = uncapped)
	max_h:   int, // Elastic: cap on height (0 = uncapped)
	clamp_h: int, // Elastic: height taken once content exceeds max_h (0 = max_h)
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

elastic :: proc() -> Pane_Size {
	return {kind = .Elastic}
}

elastic_w :: proc(w: int) -> Pane_Size {
	return {kind = .Elastic, w = w}
}

// elastic_max caps an Elastic node. Content taller than max_h is cut to
// clamp_h rows (max_h when 0); pass a smaller clamp_h to leave room for a
// "show more" row that Box_Options.show_if_clamped reveals, so a text of
// exactly max_h rows is never cut just to make space for the hint.
elastic_max :: proc(max_w := 0, max_h := 0, clamp_h := 0) -> Pane_Size {
	return {kind = .Elastic, max_w = max_w, max_h = max_h, clamp_h = clamp_h}
}

Scroll_Align :: enum {
	Top,
	Bottom,
}

Scroll_Config :: struct {
	vertical: bool,
	align:    Scroll_Align,
}

Box_Options :: struct {
	scroll:          Scroll_Config,
	fill_char:       rune,
	draw_border:     bool,
	fg:              UI_Color,
	bg:              UI_Color,
	text:            string,
	text_align:      Align,
	text_valign:     VAlign,
	text_style:      Text_Style,
	border_right:    bool,
	border_right_fg: UI_Color,
	// Show this box only if the given node, built earlier in this frame, had
	// its content cut by max_h; otherwise the box takes no rows. The solver
	// decides after wrapping, so the builder never needs a line count. Meant
	// for a row of a vertical group: a hidden box still keeps its width.
	show_if_clamped: UI_ID,
}

Floating_Options :: struct {
	bg:          UI_Color,
	fg:          UI_Color,
	draw_border: bool,
}

Input_Options :: struct {
	fg:              UI_Color,
	bg:              UI_Color,
	cursor_fg:       UI_Color,
	cursor_bg:       UI_Color,
	prefix_fg:       UI_Color,
	cont_prefix_fg:  UI_Color,
	prefix:          string, // first-line prefix, e.g. "> "
	cont_prefix:     string, // continuation prefix, e.g. "· "
	numbered_lines:  bool, // show logical line numbers; wraps get cont_prefix
	line_number_width: int, // fixed gutter width for numbered lines
	placeholder:     string,
	placeholder_fg:  UI_Color,
}

Node_Style :: struct {
	fg:              UI_Color,
	bg:              UI_Color,
	text:            string,
	draw_border:     bool,
	fill_char:       rune,
	text_style:      Text_Style,
	align:           Align,
	valign:          VAlign,
	border_right:    bool,
	border_right_fg: UI_Color,
}

UI_Node :: struct {
	id:                 UI_ID,
	is_group:           bool,
	kind:               Node_Kind,
	group_axis:         Axis,
	size:               Pane_Size,
	style:              Node_Style,
	scroll:             Scroll_Config,
	resolved_w:         int,
	resolved_h:         int,
	content_h:          int, // scroll containers: total content height (sum of children)
	scroll_offset:      int, // scroll containers: clamped viewport offset
	scroll_base:        int, // scroll containers: bottom-align shift when content < viewport
	scroll_focus_id:    UI_ID, // scroll containers: ID of child to keep visible
	calculated_rect:    Rect,
	parent:             int,
	first_child:        int,
	last_child:         int,
	next_sibling:       int,
	is_floating:        bool,
	anchor:             Anchor,
	float_w, float_h:   int,
	offset_x, offset_y: int,
	graphic_path:       string, // if non-empty, emit as Render_Graphic in emit_subtree
	graphic_clip:       Rect, // clip rect for graphic (w/h<=0 = no clip)
	wrapped_text:       [dynamic]string, // auto-wrapped lines (solver fills during bottom-up)
	clamped_h:          bool, // set by solver when max_h truncates resolved_h
	clip_top:           int, // rows the scissor cut off the top; the text emitter skips them
	show_if:            int, // 0 = always shown; else index of the node whose clamp shows this one (-1 = no such node)
	hidden:             bool, // set by solver when show_if does not hold: the subtree takes no rows
	// Input-specific fields
	cursor_pos:         int, // byte index into style.text
	cursor_line:        int, // computed by solver: line index of cursor
	cursor_col:         int, // computed by solver: column within cursor line
	prefix:             string, // first-line prefix (e.g. "> ")
	cont_prefix:        string, // continuation prefix (e.g. "· ")
	cursor_fg:          UI_Color, // cursor foreground (inverted)
	cursor_bg:          UI_Color, // cursor background (inverted)
	prefix_fg:          UI_Color,
	cont_prefix_fg:     UI_Color,
	numbered_lines:     bool,
	line_number_width:  int,
	row_line_no:        [dynamic]int, // logical line number for every wrapped row
	placeholder:        string,
	placeholder_fg:     UI_Color,
}

Scissor_Stack :: struct {
	rects: [dynamic]Rect,
}

Render_Command_Kind :: enum {
	PutStr,
	Fill_Rect,
	Border,
	Render_Graphic,
}

// Render_Command is a self-contained drawing signal. The solver (and app-side
// content emitters) produce these with fully resolved geometry; the renderer
// only rasterizes them to notcurses. It never does layout math.
Render_Command :: struct {
	kind:       Render_Command_Kind,
	rect:       Rect, // final post-clip box; PutStr draws at rect.x,rect.y clipped to w/h
	clip:       Rect, // Render_Graphic: viewport to clip the graphic to (w/h<=0 = no clip)
	text:       string, // PutStr: the text; Render_Graphic: file path
	fg:         UI_Color,
	bg:         UI_Color,
	text_style: Text_Style,
	fill_char:  rune, // Fill_Rect: 0 = plain background fill
}

Context :: struct {
	nodes:         [dynamic]UI_Node,
	layout_cache:  map[UI_ID]Rect, // previous frame's calculated_rects, queried during build
	overlay_start: int, // first overlay (floating) command in the frame's command list
}

Graphic_Cache_Entry :: struct {
	plane: ^nc.Plane,
	path:  string, // owned clone of the visual path
	rect:  Rect, // original (unclipped) graphic rect
	vis:   Rect, // visible intersection requested from notcurses
	used:  bool, // referenced by the current frame; false entries are pruned
}

// Package-private state: not part of Context so the consumer's stack frame
// stays small.  Only tui_layout procs touch these directly.
_ctx_root_rect: Rect
_ctx_stack: [dynamic]int
_ctx_commands: [dynamic]Render_Command
_ctx_graphic_planes: [dynamic]Graphic_Cache_Entry
_ctx_overlay_plane: ^nc.Plane
