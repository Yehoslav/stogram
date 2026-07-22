# Clay-style Two-Pass Layout System — Implementation Plan

## Problem

Currently `draw()` mixes tree building, geometry solving, and direct rendering.
Components call `nc.putstr_yx` directly. Render commands exist in the `tui_layout`
package but nothing uses them. Modal height is hardcoded instead of computed from
children. The header bar bypasses the layout system.

## Goal

Separate layout from rendering. Components emit render commands using fully-resolved
rects. No draw proc calls `nc.putstr_yx` directly. Modal height computed from
children via `Content` sizing. Header bar goes through the layout system.

## Architecture

```
draw()
  1. tui.begin_frame()          — reset command buffer, clear resolved state
  2. layout_build(app)          — declare tree + emit render commands (interleaved)
  3. tui.resolve()              — two-pass solver: bottom-up measured/content, top-down fill
  4. tui.clip_all()             — scissor clip all commands to parent bounds
  5. tui.render_to_plane()      — single generic renderer → ncplane
```

Render commands are emitted **during** `layout_build` using previous frame's
resolved rects. On frame 0, rects are zero (commands get clipped, nothing renders).
After frame 0, rects are correct since layout is similar frame-to-frame. This is
how Clay works — `CLAY()` both declares the node AND pushes the render command.

## The Modal Example

```odin
build_modal :: proc(app: ^App) {
    if !app.modal.active {return}

    // Declare subtree — Content sizing means height = sum of children
    if tui.begin_box(&app.ui, "modal", .Vertical, tui.fixed_w(30), tui.content()) {
        tui.leaf(&app.ui, "modal_title", tui.fixed(1))
        tui.leaf(&app.ui, "modal_body", tui.fixed(1))
        tui.leaf(&app.ui, "modal_buttons", tui.fixed(1))
        tui.end_box(&app.ui)
    }

    // Emit render commands using previous frame's resolved rects
    modal_r := tui.get_rect(&app.ui, "modal")
    tui.emit_fill(&app.ui, modal_r, " ", 0, color_to_u32(app.theme.modal_bg))
    title_r := tui.get_rect(&app.ui, "modal_title")
    tui.emit_text(&app.ui, title_r, title, color_to_u32(app.theme.modal_title))
    // ... body, buttons, border
}
```

Solver: modal is `Content` → sums children heights (1+1+1=3). Modal positioned
at center of screen. On next frame, `modal_r` has correct position and size.

## Changes to `tui_layout`

### `types.odin`

```odin
Size_Kind :: enum { Fixed, Fill, Measured, Content }

Pane_Size :: struct {
    kind:    Size_Kind,
    fixed:   int,
    measure: proc(ctx: ^Context, node_idx: int) -> int,  // NEW: full tree context
    data:    any,
}

Render_Cmd_Kind :: enum { Text, Fill_Rect, Border, Visual }

Render_Command :: struct {
    kind:      Render_Cmd_Kind,
    rect:      Rect,
    text:      string,
    fg_color:  u32,
    bg_color:  u32,
    file_path: string,  // for Visual (stickers)
}
```

### `builder.odin`

New constructors:
- `content()` → `Pane_Size{kind = .Content}`
- `fixed_w(w: int)` / `fixed_h(h: int)` → clarity helpers
- `measure(f, data)` → updated to new callback signature

### `solver.odin` — Two-pass resolve

**Pass A (bottom-up)**: Walk leaves→root.
- `Fixed` → use fixed value
- `Measured` → call `measure(ctx, node_idx)` — callback can query children
- `Content` → sum of children's resolved sizes
- `Fill` → deferred

**Pass B (top-down)**: Walk root→leaves.
- `Fill` nodes get remaining space distributed evenly among siblings

### `notcurses/render.odin` — Add Visual kind

Add `Visual` case: create ncvisual from `file_path`, create child plane at
rect, blit. Same code currently in `draw_messages`, moved to generic renderer.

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
    body := tui.Rect{0, 1, cols, rows - 1}

    // Phase 1: Build tree + emit render commands
    tui.begin_frame(&app.ui, body)
    layout_build(app)

    // Phase 2: Resolve geometry
    tui.resolve(&app.ui)
    app.cached_root_width = body.w
    app.cached_input_width = tui.get_rect(&app.ui, "msg_input").w

    // Phase 3: Clip + render
    tui.clip_all(&app.ui)
    tui.render_to_plane(&app.ui, app.pl)
}
```

`layout_build` calls each component's build proc. Each build proc declares
its subtree AND emits render commands using previous frame's rects.

### Component Conversion

Each draw proc becomes a build proc that both declares nodes and emits commands:

| File | Current | New |
|------|---------|-----|
| `main.odin` | `draw_chat_info(app, top, bottom)` | `build_chat_info(app)` |
| `chat_list.odin` | `draw_chat_list(app, r)` | `build_chat_list(app)` |
| `modal.odin` | `draw_modal(app, r)` | `build_modal(app)` |
| `notify.odin` | `draw_notifications(app, cols)` | `build_notifications(app)` |
| `auth.odin` | `draw_auth(app, rows, cols)` | `build_auth(app)` |
| `input_box.odin` | `input_box_draw(app, box, r, avail_w)` | `input_box_build(ctx, app, box, avail_w)` |
| `messages.odin` | `draw_messages(app, h, c, i)` | `build_messages(app)` |

Each replaces `nc.putstr_yx`/`apply_fg`/`apply_bg` with `tui.emit_text`/
`tui.emit_fill`/`tui.emit_border`/`tui.emit_visual` using `color_to_u32()`.

## Execution Order

1. `style.odin` — add `color_to_u32` (no deps)
2. `tui_layout/types.odin` — `Content` kind, new callback signature, `Visual` kind
3. `tui_layout/builder.odin` — `content()`, `fixed_w()`/`fixed_h()`, updated `measure()`
4. `tui_layout/solver.odin` — two-pass bottom-up + top-down rewrite
5. `tui_layout/notcurses/render.odin` — `Visual` kind handling
6. `main.odin` — restructure draw loop into `layout_build` + resolve + clip + render
7. `chat_list.odin` — simplest component, convert first to validate approach
8. `modal.odin` — test `Content` sizing
9. Remaining: `auth.odin`, `notify.odin`, `input_box.odin`, `messages.odin`
10. Build, fix errors, run tests (42 must pass)

## Risks

- Two-pass solver is the most complex piece. Bottom-up + top-down traversal
  needs careful ordering.
- `input_box_measure` callback needs app pointer. Store in `Pane_Size.data`
  or `ctx.data`.
- Stickers (ncvisual) need `app.pl` accessible during render. The generic
  renderer receives `^nc.Plane` — this works.
- First frame renders nothing (zero-size rects). Acceptable for a terminal app
  that starts and immediately gets frame 1.
