# Clay-style Three-Phase Layout System — Implementation Plan

## Problem

Currently `draw()` mixes tree building, geometry solving, and direct rendering.
Components call `nc.putstr_yx` directly. Render commands exist in the `tui_layout`
package but nothing uses them. Modal height is hardcoded instead of computed from
children. The header bar bypasses the layout system.

## Goal

1. Separate layout from rendering completely.
2. Components attach visual style to nodes during build. No direct `nc.putstr_yx`.
3. Modal height computed from children via `Content` sizing.
4. Header bar goes through the layout system.
5. No 1-frame latency — Frame N renders with Frame N geometry.

## Architecture

```
draw()
  1. tui.begin_frame()          — reset node tree
  2. layout_build(app)          — declare tree, attach styles to nodes
  3. tui.resolve()              — 3-pass solver: widths → heights → positions
  4. tui.clip_all()             — scissor clip nodes to parent bounds
  5. tui.render_to_plane()      — walk solved tree, rasterize to ncplane
```

No previous-frame rects. No separate emit phase. Styles are attached to nodes
during Phase 1. The solver computes Frame N geometry in Phase 2. The renderer
uses Frame N rects in Phase 3. Perfect render on frame 0.

## The 3-Pass Solver

### Why 3 passes?

Height depends on width (text wrapping). A bottom-up height pass without prior
width resolution calculates incorrect heights for wrapped content.

Example: modal body text "Download this file?" at width=30 → 1 line, height=1.
At width=15 → 2 lines, height=2. We need the width BEFORE measuring height.

### Pass 1: Widths (top-down)

Walk root→leaves. Each node receives its available width from its parent.

- **Horizontal container**: distributes width among children.
  - `Fixed(n)` → n
  - `Fill` → remaining / fill_count (+ distribute remainder)
  - `Measured` → gets full parent width (callback decides)
  - `Content` → gets full parent width (children decide)
- **Vertical container**: passes full parent width to all children.
- **Leaf**: receives parent's width.

### Pass 2: Heights (bottom-up)

Walk leaves→root. Each node computes its height.

- `Fixed(n)` → n
- `Measured` → call `measure(ctx, node_idx, avail_w)`. Callback can now use
  the node's resolved width (set in Pass 1) for text wrapping.
- `Content` → sum of children's resolved heights.
- `Fill` → in vertical context: 1 (minimum). In horizontal context: max
  child height (same as now).

### Pass 3: Positions (top-down)

Walk root→leaves. Assign x,y based on parent position and sibling offsets.

Same as current `solve_node` cursor logic, but with all sizes already known.

## Node Style System

Instead of emitting render commands during build, components attach visual
metadata to nodes. The renderer interprets this metadata.

```odin
Node_Style :: struct {
    fg:          UI_Color,
    bg:          UI_Color,
    text:        string,
    draw_border: bool,
    render_proc: proc(ctx: ^Context, node_idx: int, r: Rect, app: rawptr),
    app_data:    rawptr,  // passed to render_proc
}
```

**Simple nodes** (chat list background, modal background): set `bg`, renderer
fills the rect.

**Text nodes** (header title, chat info labels): set `text`, `fg`, renderer
puts text at node rect origin.

**Border nodes** (modal border): set `draw_border = true`, renderer draws
box-drawing characters around the rect.

**Complex nodes** (messages, input box, chat list): set `render_proc`. The
renderer calls this proc with the resolved rect. The proc handles all
notcurses drawing (scrolling, stickers, cursor highlighting, etc.).

### How the renderer uses styles

```odin
render_to_plane :: proc(ctx: ^Context, pl: ^nc.Plane, app: rawptr) {
    render_subtree(ctx, 0, pl, app)
}

render_subtree :: proc(ctx: ^Context, node_idx: int, pl: ^nc.Plane, app: rawptr) {
    node := &ctx.nodes[node_idx]
    r := node.calculated_rect
    s := &node.style

    if r.w > 0 && r.h > 0 {
        // 1. Background fill
        if s.bg.a > 0 {
            apply_bg(pl, s.bg)
            for dy in 0 ..< r.h {
                nc.putstr_yx(pl, r.y + dy, r.x, fmt.tprintf("%*s", r.w, " "))
            }
            reset_bg(pl)
        }

        // 2. Border
        if s.draw_border {
            render_border_clipped(pl, r, s.fg, s.bg)
        }

        // 3. Simple text
        if len(s.text) > 0 {
            apply_fg(pl, s.fg)
            nc.putstr_yx(pl, r.y, r.x, s.text)
            reset_fg(pl)
        }

        // 4. Custom render proc (messages, stickers, input, etc.)
        if s.render_proc != nil {
            s.render_proc(ctx, node_idx, r, s.app_data)
        }
    }

    // Render children
    child := node.first_child
    for child != -1 {
        render_subtree(ctx, child, pl, app)
        child = ctx.nodes[child].next_sibling
    }
}
```

## The Modal Example

```odin
build_modal :: proc(app: ^App) {
    if !app.modal.active {return}

    // Content sizing: height = sum of children
    if tui.begin_box(&app.ui, "modal", .Vertical, tui.fixed_w(30), tui.content()) {
        // Attach style to the box node itself
        node := tui.current_node(&app.ui)
        node.style.bg = app.theme.modal_bg
        node.style.draw_border = true
        node.style.fg = app.theme.border

        tui.leaf(&app.ui, "modal_title", tui.fixed(1))
        tui.current_node(&app.ui).style = {
            text = "Delete this message?",
            fg = app.theme.modal_title,
        }

        tui.leaf(&app.ui, "modal_body", tui.fixed(1))
        // ... etc

        tui.end_box(&app.ui)
    }
}
```

Solver:
- Pass 1: modal width = 30 (fixed). Children get width=30.
- Pass 2: title height = 1 (fixed). body = 1 (fixed). buttons = 1 (fixed).
  modal height = Content → 1+1+1 = 3.
- Pass 3: modal positioned at center of root rect.

## Changes to `tui_layout/types.odin`

```odin
Size_Kind :: enum { Fixed, Fill, Measured, Content }

Pane_Size :: struct {
    kind:    Size_Kind,
    fixed:   int,
    measure: proc(ctx: ^Context, node_idx: int, avail_w: int) -> int,
    data:    any,
}

Node_Style :: struct {
    fg:          UI_Color,
    bg:          UI_Color,
    text:        string,
    draw_border: bool,
    render_proc: proc(ctx: ^Context, node_idx: int, r: Rect, app: rawptr),
    app_data:    rawptr,
}

UI_Node :: struct {
    id:              UI_ID,
    is_group:        bool,
    group_axis:      Axis,
    size:            Pane_Size,
    style:           Node_Style,       // NEW
    resolved_w:      int,              // NEW (set by Pass 1)
    resolved_h:      int,              // NEW (set by Pass 2)
    calculated_rect: Rect,             // (set by Pass 3)
    parent:          int,
    first_child:     int,
    next_sibling:    int,
    is_floating:     bool,
    anchor:          Anchor,
    float_w, float_h: int,
    offset_x, offset_y: int,
}
```

Remove `Render_Command`, `Render_Cmd_Kind`, and the `commands`/`command_count`
fields from `Context`. Rendering walks the node tree directly.

## Changes to `tui_layout/builder.odin`

New constructors:
- `content()` → `Pane_Size{kind = .Content}`
- `fixed_w(w: int)` → `Pane_Size{kind = .Fixed, fixed = w}`
- `fixed_h(h: int)` → `Pane_Size{kind = .Fixed, fixed = h}`
- `measure(f, data)` → updated to new callback signature

New accessor:
- `current_node(ctx) -> ^UI_Node` — returns pointer to the node at the top
  of the stack (for attaching styles after `begin_box` or `leaf`)

Remove `emit_text`, `emit_fill`, `emit_border` procs (no longer needed).

## Changes to `tui_layout/solver.odin`

Replace the single `solve_node` with 3 passes:

```odin
solve :: proc(ctx: ^Context) {
    if ctx.node_count == 0 {return}

    // Pass 1: widths (top-down)
    resolve_widths(ctx, 0, ctx.root_rect.w)

    // Pass 2: heights (bottom-up)
    resolve_heights(ctx, 0)

    // Pass 3: positions (top-down)
    resolve_positions(ctx, 0, ctx.root_rect)

    // Floating nodes
    resolve_floating(ctx)
}
```

### resolve_widths (top-down)

```odin
resolve_widths :: proc(ctx: ^Context, node_idx: int, avail_w: int) {
    node := &ctx.nodes[node_idx]
    node.resolved_w = avail_w

    if !node.is_group {return}

    // Count fill children, sum fixed/measured
    fill_count, used := 0, 0
    child := node.first_child
    for child != -1 {
        c := &ctx.nodes[child]
        switch c.size.kind {
        case .Fixed:    used += c.size.fixed
        case .Measured: used += avail_w  // gets full width
        case .Content:  used += avail_w  // gets full width
        case .Fill:     fill_count += 1
        }
        child = c.next_sibling
    }

    remaining := max(avail_w - used, 0)
    fill_w := fill_count > 0 ? remaining / fill_count : 0

    child = node.first_child
    for child != -1 {
        c := &ctx.nodes[child]
        w: int
        switch c.size.kind {
        case .Fixed:    w = c.size.fixed
        case .Measured: w = avail_w
        case .Content:  w = avail_w
        case .Fill:     w = fill_w
        }
        resolve_widths(ctx, child, w)
        child = c.next_sibling
    }
}
```

### resolve_heights (bottom-up)

```odin
resolve_heights :: proc(ctx: ^Context, node_idx: int) {
    node := &ctx.nodes[node_idx]

    if !node.is_group {
        switch node.size.kind {
        case .Fixed:    node.resolved_h = node.size.fixed
        case .Measured:
            if node.size.measure != nil {
                node.resolved_h = node.size.measure(ctx, node_idx, node.resolved_w)
            }
        case .Fill:     node.resolved_h = 1  // minimum
        case .Content:  node.resolved_h = 1  // leaf content = 1
        }
        return
    }

    // Group: resolve children first (bottom-up)
    child := node.first_child
    for child != -1 {
        resolve_heights(ctx, child)
        child = ctx.nodes[child].next_sibling
    }

    // Now compute this group's height
    axis := node.group_axis
    if axis == .Vertical {
        total := 0
        child = node.first_child
        for child != -1 {
            total += ctx.nodes[child].resolved_h
            child = ctx.nodes[child].next_sibling
        }
        node.resolved_h = total
    } else {
        // Horizontal: max child height
        max_h := 0
        child = node.first_child
        for child != -1 {
            max_h = max(max_h, ctx.nodes[child].resolved_h)
            child = ctx.nodes[child].next_sibling
        }
        node.resolved_h = max_h
    }

    // Content override: sum children heights
    if node.size.kind == .Content && axis == .Vertical {
        node.resolved_h = 0
        child = node.first_child
        for child != -1 {
            node.resolved_h += ctx.nodes[child].resolved_h
            child = ctx.nodes[child].next_sibling
        }
    }
}
```

### resolve_positions (top-down)

```odin
resolve_positions :: proc(ctx: ^Context, node_idx: int, r: Rect) {
    node := &ctx.nodes[node_idx]
    node.calculated_rect = {r.x, r.y, node.resolved_w, node.resolved_h}

    if !node.is_group {return}

    axis := node.group_axis
    cursor := axis == .Horizontal ? r.x : r.y

    child := node.first_child
    for child != -1 {
        c := &ctx.nodes[child]
        child_r: Rect
        if axis == .Horizontal {
            child_r = {cursor, r.y, c.resolved_w, c.resolved_h}
        } else {
            child_r = {r.x, cursor, c.resolved_w, c.resolved_h}
        }
        resolve_positions(ctx, child, child_r)
        cursor += axis == .Horizontal ? c.resolved_w : c.resolved_h
        child = c.next_sibling
    }
}
```

## Changes to `tui_layout/scissor.odin`

Update to walk the node tree instead of a command buffer:

```odin
clip_all :: proc(ctx: ^Context) {
    sc: Scissor_Stack
    push_scissor(&sc, ctx.root_rect)
    clip_subtree(ctx, 0, &sc)
}

clip_subtree :: proc(ctx: ^Context, node_idx: int, sc: ^Scissor_Stack) {
    node := &ctx.nodes[node_idx]
    clip := current_scissor(sc)
    node.calculated_rect = intersect_rect(node.calculated_rect, clip)

    if node.is_group || node.first_child != -1 {
        push_scissor(sc, node.calculated_rect)
        child := node.first_child
        for child != -1 {
            clip_subtree(ctx, child, sc)
            child = ctx.nodes[child].next_sibling
        }
        pop_scissor(sc)
    }
}
```

## Changes to `tui_layout/notcurses/render.odin`

Replace command-buffer rendering with tree-walking renderer. Keep
`render_border_clipped` and `render_text_clipped` as helper procs.
See "How the renderer uses styles" section above for full code.

## Changes to Application Code

### `style.odin` — Add `color_to_u32`

```odin
color_to_u32 :: proc(c: UI_Color) -> u32 {
    return u32(c.r) << 16 | u32(c.g) << 8 | u32(c.b)
}
```

### `main.odin` — Restructure draw loop

```odin
draw :: proc(app: ^App) {
    nc.erase(app.pl)
    rows, cols := nc.dim_yx(app.pl)

    // Phase 1: Build tree, attach styles
    tui.begin_frame(&app.ui, {0, 0, cols, rows})
    layout_build(app)

    // Phase 2: Solve geometry
    tui.resolve(&app.ui)
    app.cached_root_width = cols
    app.cached_input_width = tui.get_node_rect(&app.ui, ...).w

    // Phase 3: Clip + render
    tui.clip_all(&app.ui)
    tui.render_to_plane(&app.ui, app.pl, rawptr(app))
}
```

`layout_build` calls each component's build proc. Build procs declare nodes
and attach styles. No direct rendering.

### Component Conversion

| File | Current | New | Notes |
|------|---------|-----|-------|
| `main.odin` | `draw()` header + `draw_chat_info` | `build_header(app)` + `build_chat_info(app)` | Node styles for simple text; render proc for debug info |
| `chat_list.odin` | `draw_chat_list(app, r)` | `build_chat_list(app)` | Render proc for scrolling chat titles + online dots |
| `modal.odin` | `draw_modal(app, r)` | `build_modal(app)` | Content sizing, border, text nodes |
| `notify.odin` | `draw_notifications(app, cols)` | `build_notifications(app)` | Render proc for toasts |
| `auth.odin` | `draw_auth(app, rows, cols)` | `build_auth(app)` | Render proc for auth prompt |
| `input_box.odin` | `input_box_draw(app, box, r, avail_w)` | `input_box_build(ctx, app, box, avail_w)` | Render proc for wrapped text + cursor |
| `messages.odin` | `draw_messages(app, h, c, i)` | `build_messages(app)` | Render proc for scrolling + stickers |

**Simple components** (modal, header): use `text`, `fg`, `bg`, `draw_border`
directly on nodes. No render proc needed.

**Complex components** (messages, chat list, input box): use `render_proc`
callback. The renderer calls it with the resolved rect. The proc handles
scrolling, stickers, cursor highlighting, etc.

### Input Box: Dynamic Height

`input_box_measure` callback signature changes:

```odin
// OLD
input_box_measure :: proc(data: any) -> int {
    app := data.(^App)
    return input_box_height(&app.input_box, app.input_box_width, app.editor.waiting)
}

// NEW
input_box_measure :: proc(ctx: ^tui.Context, node_idx: int, avail_w: int) -> int {
    node := &ctx.nodes[node_idx]
    app := node.size.data.(^App)
    return input_box_height(&app.input_box, avail_w, app.editor.waiting)
}
```

The callback receives `avail_w` (resolved width from Pass 1), so wrapping
is computed correctly. The `app` pointer is stored in `node.size.data`.

### Messages: Sticker Handling

Stickers use `render_proc` on the message content node. The proc receives
the resolved rect and draws stickers using ncvisual. The visual is created
and destroyed within the proc (same as now), or cached in `app.sticker_planes`
if performance is a concern. The render proc has access to `app` via
`app_data`, so it can read `app.pl`, `app.ncs`, `app.sticker_planes`, etc.

## Execution Order

1. `style.odin` — add `color_to_u32` (no deps)
2. `tui_layout/types.odin` — add `Node_Style`, `Content` kind, `resolved_w`/`resolved_h`
   fields to `UI_Node`, update `Pane_Size.measure` signature. Remove
   `Render_Command`/`Render_Cmd_Kind` and command buffer fields from `Context`.
3. `tui_layout/builder.odin` — add `content()`, `fixed_w()`/`fixed_h()`,
   `current_node()`. Update `measure()`. Remove `emit_text`/`emit_fill`/`emit_border`.
4. `tui_layout/solver.odin` — rewrite as 3-pass: `resolve_widths`,
   `resolve_heights`, `resolve_positions`. Remove old `solve_node`.
5. `tui_layout/scissor.odin` — update to walk node tree instead of command buffer.
6. `tui_layout/notcurses/render.odin` — rewrite as tree-walking renderer.
   Keep `render_border_clipped`/`render_text_clipped` helpers.
7. `main.odin` — restructure `draw()` into 3 phases. Convert header bar and
   `draw_chat_info` to build procs with node styles.
8. `chat_list.odin` — convert `draw_chat_list` to `build_chat_list` with
   render proc for scrolling.
9. `modal.odin` — convert `draw_modal` to `build_modal` with Content sizing.
   Test that modal height is computed from children.
10. `auth.odin` — convert `draw_auth` to `build_auth` with render proc.
11. `notify.odin` — convert `draw_notifications` to `build_notifications`.
12. `input_box.odin` — convert `input_box_draw` to `input_box_build`.
    Update `input_box_measure` signature.
13. `messages.odin` — convert `draw_messages` to `build_messages` with render
    proc handling scrolling, stickers, cursor.
14. Build, fix errors, run tests (42 must pass).

## Risks

- **3-pass solver complexity**: the width→height→position ordering is
  critical. Widths must resolve before heights for text wrapping to work.
- **Render proc coupling**: components with `render_proc` still call
  `nc.putstr_yx` directly. This is acceptable — the layout system handles
  geometry, components handle rendering within their resolved rects.
- **Sticker plane lifecycle**: ncvisual create/destroy per frame may be slow.
  Can cache planes in `app.sticker_planes` and only recreate when the
  message list changes.
- **Node_Style memory**: styles are stored on nodes (fixed array). With
  `MAX_NODES=64`, each `Node_Style` adds ~100 bytes. Total: ~6KB. Acceptable.
