package main

Rect :: struct {
	x, y, w, h: int,
}

LayoutAxis :: enum {
	Horizontal,
	Vertical,
}

LayoutFixed :: struct {
	size: int,
}
LayoutFill :: struct {}

LayoutConstraint :: union {
	LayoutFixed,
	LayoutFill,
}

LayoutItem :: struct {
	constraint: LayoutConstraint,
	rect:       Rect,
}

Layout :: struct {
	axis:  LayoutAxis,
	rect:  Rect,
	items: [dynamic]LayoutItem,
	idx:   int,
}

layout_begin :: proc(lo: ^Layout, axis: LayoutAxis, rect: Rect) {
	lo.axis = axis
	lo.rect = rect
	lo.idx = 0
	clear(&lo.items)
}

layout_add :: proc(lo: ^Layout, constraint: LayoutConstraint) {
	append(&lo.items, LayoutItem{constraint = constraint})
}

layout_solve :: proc(lo: ^Layout) {
	available := lo.axis == .Horizontal ? lo.rect.w : lo.rect.h
	fixed_total := 0
	fill_count := 0
	for item in lo.items {
		#partial switch c in item.constraint {
		case LayoutFixed:
			fixed_total += c.size
		case LayoutFill:
			fill_count += 1
		}
	}
	fill_size := fill_count > 0 ? (available - fixed_total) / fill_count : 0

	pos := 0
	for i in 0 ..< len(lo.items) {
		item := &lo.items[i]
		#partial switch c in item.constraint {
		case LayoutFixed:
			s := c.size
			if lo.axis == .Horizontal {
				item.rect = {lo.rect.x + pos, lo.rect.y, s, lo.rect.h}
			} else {
				item.rect = {lo.rect.x, lo.rect.y + pos, lo.rect.w, s}
			}
		case LayoutFill:
			if lo.axis == .Horizontal {
				item.rect = {lo.rect.x + pos, lo.rect.y, fill_size, lo.rect.h}
			} else {
				item.rect = {lo.rect.x, lo.rect.y + pos, lo.rect.w, fill_size}
			}
		}
		if lo.axis == .Horizontal {pos += item.rect.w} else {pos += item.rect.h}
	}
}

layout_next :: proc(lo: ^Layout) -> Rect {
	assert(lo.idx < len(lo.items))
	r := lo.items[lo.idx].rect
	lo.idx += 1
	return r
}

layout_check :: proc(lo: ^Layout) {
	assert(lo.idx == len(lo.items), "layout_next calls don't match layout_add calls")
}
