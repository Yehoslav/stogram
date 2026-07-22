package layout

// ─────────────────────────────────────────────────────────────────────────
// LAYOUT SYSTEM SKETCH — unified tree for splits + measured panes + floats
//
// Assumptions (adjust to match your real code):
//   - Rect :: struct { x, y, w, h: int }  (matches your doc's Rect{x,y,w,h})
//   - Pane_ID below is illustrative — replace with your actual pane names,
//     including the ones currently computed inline (Msg_Header, Msg_Content,
//     Msg_Input, Chat_Info_Top, Chat_Info_Bottom, Modal, Notification, ...).
//   - This builder lives on App (`app.layout: LayoutBuilder`) and persists
//     across frames — no more separate FrameLayout struct, no destroy/rebuild
//     of a map each frame. Nodes are reset and re-declared each draw() call
//     (cheap: fixed arrays, no allocation), but `resolved` is just
//     overwritten in place, so anything holding a `^LayoutBuilder` can query
//     rects after draw() returns, same as during it.
// ─────────────────────────────────────────────────────────────────────────

Rect :: struct { x, y, w, h: int }

Pane_ID :: enum {
    Root,
    Chats,
    Messages,
    Msg_Header,
    Msg_Content,
    Msg_Input,
    Chat_Info,
    Chat_Info_Top,
    Chat_Info_Bottom,
    Modal,
    Notification,
    Auth_Prompt,
    Auth_Input,
    Auth_Info,
}

Axis :: enum { Horizontal, Vertical }

Size_Kind :: enum { Fixed, Fill, Measured }

Pane_Size :: struct {
    kind:    Size_Kind,
    fixed:   int,
    measure: proc(data: any) -> int,
    data:    any,   // context passed to `measure`, C-callback style (fn ptr + userdata)
}

fixed    :: proc(n: int) -> Pane_Size { return Pane_Size{kind = .Fixed, fixed = n} }
fill     :: proc() -> Pane_Size       { return Pane_Size{kind = .Fill} }
measured :: proc(f: proc(data: any) -> int, data: any) -> Pane_Size {
    return Pane_Size{kind = .Measured, measure = f, data = data}
}

Anchor :: enum { Center, Top_Right, Top_Left, Bottom_Left }

Layout_Node :: struct {
    id:                       Pane_ID,
    axis:                     Axis,   // only meaningful if is_group
    is_group:                 bool,
    size:                     Pane_Size,
    parent:                   int,    // -1 = root-level
    first_child, next_sibling: int,   // -1 = none
}

Floating_Node :: struct {
    id:                 Pane_ID,
    anchor:             Anchor,
    w, h:               int,
    offset_x, offset_y: int,
}

MAX_NODES     :: 32
MAX_FLOATING  :: 16
MAX_DEPTH     :: 8

LayoutBuilder :: struct {
    nodes:          [MAX_NODES]Layout_Node,
    node_count:     int,
    floating:       [MAX_FLOATING]Floating_Node,
    floating_count: int,
    stack:          [MAX_DEPTH]int,
    stack_top:      int,
    root_rect:      Rect,
    resolved:       [Pane_ID]Rect,   // <-- persists; query this anytime
}

// ── Building the tree ──────────────────────────────────────────────────

layout_begin :: proc(lo: ^LayoutBuilder, rect: Rect) {
    lo.node_count = 0
    lo.floating_count = 0
    lo.stack_top = 0
    lo.root_rect = rect
}

@(private)
push_node :: proc(lo: ^LayoutBuilder, id: Pane_ID, is_group: bool, axis: Axis, size: Pane_Size) -> int {
    idx := lo.node_count
    lo.nodes[idx] = Layout_Node{
        id = id, axis = axis, is_group = is_group, size = size,
        parent = -1, first_child = -1, next_sibling = -1,
    }
    lo.node_count += 1

    if lo.stack_top > 0 {
        parent_idx := lo.stack[lo.stack_top - 1]
        lo.nodes[idx].parent = parent_idx
        p := &lo.nodes[parent_idx]
        if p.first_child == -1 {
            p.first_child = idx
        } else {
            sib := p.first_child
            for lo.nodes[sib].next_sibling != -1 {
                sib = lo.nodes[sib].next_sibling
            }
            lo.nodes[sib].next_sibling = idx
        }
    }
    return idx
}

layout_group_begin :: proc(lo: ^LayoutBuilder, id: Pane_ID, axis: Axis, size := fill()) {
    idx := push_node(lo, id, true, axis, size)
    lo.stack[lo.stack_top] = idx
    lo.stack_top += 1
}

layout_group_end :: proc(lo: ^LayoutBuilder) {
    lo.stack_top -= 1
}

layout_pane :: proc(lo: ^LayoutBuilder, id: Pane_ID, size: Pane_Size) {
    push_node(lo, id, false, .Horizontal, size) // axis unused on leaves
}

layout_floating :: proc(lo: ^LayoutBuilder, id: Pane_ID, anchor: Anchor, w, h: int, offset_x := 0, offset_y := 0) {
    lo.floating[lo.floating_count] = Floating_Node{id, anchor, w, h, offset_x, offset_y}
    lo.floating_count += 1
}

// ── Solving ────────────────────────────────────────────────────────────

layout_solve :: proc(lo: ^LayoutBuilder) {
    for i in 0..<lo.node_count {
        if lo.nodes[i].parent == -1 {
            lo.resolved[lo.nodes[i].id] = lo.root_rect
            if lo.nodes[i].is_group {
                solve_children(lo, i, lo.root_rect)
            }
        }
    }
    solve_floating(lo)
}

@(private)
solve_children :: proc(lo: ^LayoutBuilder, group_idx: int, r: Rect) {
    node := lo.nodes[group_idx]
    total := node.axis == .Horizontal ? r.w : r.h

    // Pass 1: totals for Fixed + Measured, count Fill siblings.
    used := 0
    fill_count := 0
    child := node.first_child
    for child != -1 {
        c := lo.nodes[child]
        switch c.size.kind {
        case .Fixed:    used += c.size.fixed
        case .Measured: used += c.size.measure(c.size.data)
        case .Fill:     fill_count += 1
        }
        child = c.next_sibling
    }

    remaining := max(total - used, 0)
    fill_size := fill_count > 0 ? remaining / fill_count : 0
    extra     := fill_count > 0 ? remaining % fill_count : 0 // remainder -> first Fill children

    // Pass 2: assign rects.
    cursor := node.axis == .Horizontal ? r.x : r.y
    child = node.first_child
    fill_seen := 0
    for child != -1 {
        c := lo.nodes[child]
        size: int
        switch c.size.kind {
        case .Fixed:    size = c.size.fixed
        case .Measured: size = c.size.measure(c.size.data)
        case .Fill:
            size = fill_size
            if fill_seen < extra { size += 1 }
            fill_seen += 1
        }

        child_rect: Rect
        if node.axis == .Horizontal {
            child_rect = Rect{x = cursor, y = r.y, w = size, h = r.h}
        } else {
            child_rect = Rect{x = r.x, y = cursor, w = r.w, h = size}
        }

        lo.resolved[c.id] = child_rect
        if c.is_group {
            solve_children(lo, child, child_rect)
        }

        cursor += size
        child = c.next_sibling
    }
}

@(private)
solve_floating :: proc(lo: ^LayoutBuilder) {
    for i in 0..<lo.floating_count {
        f := lo.floating[i]
        r: Rect
        switch f.anchor {
        case .Center:
            r = Rect{x = lo.root_rect.w/2 - f.w/2, y = lo.root_rect.h/2 - f.h/2, w = f.w, h = f.h}
        case .Top_Right:
            r = Rect{x = lo.root_rect.w - f.w - f.offset_x, y = 1 + f.offset_y, w = f.w, h = f.h}
        case .Top_Left:
            r = Rect{x = f.offset_x, y = f.offset_y, w = f.w, h = f.h}
        case .Bottom_Left:
            r = Rect{x = f.offset_x, y = lo.root_rect.h - f.h - f.offset_y, w = f.w, h = f.h}
        }
        lo.resolved[f.id] = r
    }
}

// ── Querying ───────────────────────────────────────────────────────────

layout_get :: proc(lo: ^LayoutBuilder, id: Pane_ID) -> Rect {
    return lo.resolved[id]
}

// ─────────────────────────────────────────────────────────────────────────
// EXAMPLE: how draw() would build the tree each frame
// ─────────────────────────────────────────────────────────────────────────
/*
// The measure proc receives its context explicitly — no global/thread-local
// needed, and no assumption about what "current app" means:
input_box_height :: proc(data: any) -> int {
    app := data.(^App)   // panics if the wrong type was passed in — cheap safety net
    return compute_input_box_height(app.input_text, app.editor_active)
}

draw :: proc(app: ^App) {
    body_rect := Rect{x = 0, y = 1, w = cols, h = rows - 1}

    layout_begin(&app.layout, body_rect)

    layout_group_begin(&app.layout, .Root, .Horizontal)
        layout_pane(&app.layout, .Chats, fixed(25))

        layout_group_begin(&app.layout, .Messages, .Vertical)
            layout_pane(&app.layout, .Msg_Header, fixed(1))
            layout_pane(&app.layout, .Msg_Content, fill())
            layout_pane(&app.layout, .Msg_Input, measured(input_box_height, app))
        layout_group_end(&app.layout)

        if app.show_chat_info {
            layout_group_begin(&app.layout, .Chat_Info, .Vertical, fixed(30))
                layout_pane(&app.layout, .Chat_Info_Top, fill())
                layout_pane(&app.layout, .Chat_Info_Bottom, fill())
            layout_group_end(&app.layout)
        }
    layout_group_end(&app.layout)

    if app.modal.active {
        layout_floating(&app.layout, .Modal, .Center, 36, modal_height(app.modal.kind))
    }
    for i in 0..<len(app.notifications) {
        layout_floating(&app.layout, .Notification, .Top_Right, notif_w, 1, offset_x = 8, offset_y = i)
    }

    layout_solve(&app.layout)

    // draw procs now just query instead of receiving/re-deriving rects:
    draw_chats(app, layout_get(&app.layout, .Chats))
    draw_messages(app, layout_get(&app.layout, .Msg_Header), layout_get(&app.layout, .Msg_Content), layout_get(&app.layout, .Msg_Input))
    if app.show_chat_info {
        draw_chat_info(app, layout_get(&app.layout, .Chat_Info_Top), layout_get(&app.layout, .Chat_Info_Bottom))
    }
}

// Cross-frame consumers no longer need FrameLayout at all:
handle_key :: proc(app: ^App) {
    w := layout_get(&app.layout, .Msg_Input).w // was app.fl.messages.w
    ...
}
update_auth :: proc(app: ^App) {
    w := layout_get(&app.layout, .Root).w // was app.fl.body.w
    ...
}
*/
