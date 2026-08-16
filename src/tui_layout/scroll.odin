package tui_layout

// scroll_ensure_visible returns an updated viewport offset that keeps the item
// [item_y, item_y+item_h) inside a viewport of height avail_h, leaving a margin
// of `margin` cells at the edges. Pure helper for scroll containers; the solver
// owns the final clamp against content height.
scroll_ensure_visible :: proc(offset, item_y, item_h, avail_h, margin: int) -> int {
	if item_y < offset + margin {
		return max(item_y - margin, 0)
	}
	if item_y + item_h > offset + avail_h - margin {
		return max(item_y + item_h - avail_h + margin, 0)
	}
	return offset
}
