package main

// Msg_Window is a fixed-capacity ring buffer used as a bounded deque for
// chat messages. Logical index 0 is the FRONT (newest message) and index
// count-1 is the BACK (oldest message).
//
// Pushing onto a full window evicts from the opposite end; the evicted
// element is returned so the caller can release its heap references before
// they are overwritten. The backing storage is allocated once and never
// reallocated or shifted — push/pop at either end is O(1), remove_at is O(n).
Msg_Window :: struct($T: typeid) {
	slots: []T,
	head:  int, // physical slot holding logical element 0
	count: int,
}

// window_init allocates the backing storage. Safe to call on an already
// initialized window only while it is empty.
window_init :: proc(w: ^Msg_Window($T), capacity: int, alloc := context.allocator) {
	w.slots = make([]T, capacity, alloc)
	w.head = 0
	w.count = 0
}

// window_ensure lazily allocates backing storage on a zero-value window.
window_ensure :: proc(w: ^Msg_Window($T), capacity: int, alloc := context.allocator) {
	if w.slots == nil do window_init(w, capacity, alloc)
}

// window_free releases the backing storage. Element contents must already
// have been destroyed by the caller (see destroy loops in chat_data.odin).
window_free :: proc(w: ^Msg_Window($T)) {
	delete(w.slots)
	w.slots = nil
	w.head = 0
	w.count = 0
}

// window_clear forgets all elements without releasing the storage. Element
// contents must already have been destroyed by the caller.
window_clear :: proc(w: ^Msg_Window($T)) {
	w.head = 0
	w.count = 0
}

count :: proc(w: ^Msg_Window($T)) -> int {
	return w.count
}

// get returns a pointer to the logical element at index i (0 = front/newest).
get :: proc(w: ^Msg_Window($T), i: int) -> ^T {
	assert(i >= 0 && i < w.count, "Msg_Window.get out of bounds")
	return &w.slots[(w.head + i) % len(w.slots)]
}

front :: proc(w: ^Msg_Window($T)) -> ^T {
	return get(w, 0)
}

back :: proc(w: ^Msg_Window($T)) -> ^T {
	return get(w, w.count - 1)
}

// push_front inserts v at the front. When the window is full the BACK
// (oldest) element is evicted and returned.
push_front :: proc(w: ^Msg_Window($T), v: T) -> (evicted: T, was_evicted: bool) {
	if len(w.slots) == 0 do return
	if w.count == len(w.slots) {
		evicted = w.slots[(w.head + w.count - 1) % len(w.slots)]
		was_evicted = true
	} else {
		w.count += 1
	}
	w.head = (w.head - 1 + len(w.slots)) % len(w.slots)
	w.slots[w.head] = v
	return
}

// push_back appends v at the back. When the window is full the FRONT
// (newest) element is evicted and returned.
push_back :: proc(w: ^Msg_Window($T), v: T) -> (evicted: T, was_evicted: bool) {
	if len(w.slots) == 0 do return
	if w.count == len(w.slots) {
		evicted = w.slots[w.head]
		was_evicted = true
		w.head = (w.head + 1) % len(w.slots)
	} else {
		w.count += 1
	}
	w.slots[(w.head + w.count - 1) % len(w.slots)] = v
	return
}

// remove_at removes logical element i, shifting later elements toward the
// front to preserve order.
remove_at :: proc(w: ^Msg_Window($T), i: int) {
	assert(i >= 0 && i < w.count, "Msg_Window.remove_at out of bounds")
	for j := i; j < w.count - 1; j += 1 {
		get(w, j)^ = get(w, j + 1)^
	}
	w.count -= 1
}
