# Complete Implementation Plan: Immediate-Mode TUI System & Notcurses Backend

This updated plan incorporates the standalone package design (`tui_layout`), the software scissor/clipping engine, and direct integration with the **Notcurses** backend.

---

## 1. Target Architecture Overview

The layout engine executes a **3-Phase Immediate-Mode Pipeline** every frame. Rendering writes directly to the Notcurses standard plane (`stdplane`) without managing intermediate subplane structures.

```
┌─────────────────────────────────────────────────────────────┐
│ 0. Frame Setup & Temp Allocator Reset                        │
├─────────────────────────────────────────────────────────────┤
│ 1. Input Translation & Hit-Testing Pass (Frame N-1 Bounds)  │
│    - Convert `ncinput` -> `ui.Input`                        │
│    - Test mouse/keys against Frame N-1 solved rects         │
│    - Update hovered_id, active_id, clicked_id, focused_id   │
├─────────────────────────────────────────────────────────────┤
│ 2. Phase 1: Immediate-Mode UI Tree Build & Command Queueing │
│    - Components build UI trees dynamically using `defer`    │
│    - Layout commands (`Text`, `Fill_Rect`, `Border`) queued │
├─────────────────────────────────────────────────────────────┤
│ 3. Phase 2: Recursive Layout Solve & Scissor Clipping Pass  │
│    - Recursively solve x, y, w, h for all nodes             │
│    - Intersect child bounds with Scissor Stack              │
│    - Truncate text & cull invisible nodes (w <= 0, h <= 0)  │
├─────────────────────────────────────────────────────────────┤
│ 4. Phase 3: Notcurses Command Rasterization & Render        │
│    - Erase `stdplane` and rasterize clipped commands        │
│    - Call `notcurses_render()` for differential output     │
│    - Cache current solved rects for Frame N+1 input testing │
└─────────────────────────────────────────────────────────────┘

```

---

## 2. Standalone Package & Directory Structure

The core layout library lives in a backend-agnostic package (`tui_layout`), with a sub-package dedicated to Notcurses glue code:

```
stogram/
└── src/
    ├── main.odin                     # Application loop & Notcurses init
    ├── chat_list.odin                # Component layout & logic
    ├── messages.odin                 # Component layout & logic
    ├── modal.odin                    # Floating overlay dialogs
    └── tui_layout/                   # Standalone Layout Engine Package
        ├── tui_layout.odin           # Package entry point & main API
        ├── types.odin                # Core Rect, Node, Size, Command types
        ├── id.odin                   # Stable Hash ID generation
        ├── builder.odin              # Immediate-mode tree construction
        ├── solver.odin               # 2-Pass solver algorithm
        ├── scissor.odin              # Scissor stack & command clipping math
        ├── input.odin                # Hit-testing, focus, lagged state tracking
        └── notcurses/                # Notcurses Backend Integration Layer
            ├── input_notcurses.odin  # Maps `ncinput` -> `tui_layout` input
            └── render_notcurses.odin # Rasterizes clipped commands to `ncplane`

```

---

## 3. Core Data Specifications

### Data Model (`tui_layout/types.odin`)

```odin
// Assisted-By: Gemini 2.5
package tui_layout

import "core:mem"

UI_ID :: distinct u64

Rect :: struct {
    x, y, w, h: int,
}

Axis      :: enum { Horizontal, Vertical }
Size_Kind :: enum { Fixed, Fill, Measured }
Anchor    :: enum { Center, Top_Left, Top_Right, Bottom_Left }

Pane_Size :: struct {
    kind:    Size_Kind,
    fixed:   int,
    measure: proc(data: rawptr) -> int,
    data:    rawptr,
}

fixed    :: proc(n: int) -> Pane_Size { return Pane_Size{kind = .Fixed, fixed = n} }
fill     :: proc() -> Pane_Size       { return Pane_Size{kind = .Fill} }
measured :: proc(f: proc(data: rawptr) -> int, data: rawptr) -> Pane_Size {
    return Pane_Size{kind = .Measured, measure = f, data = data}
}

Render_Cmd_Kind :: enum { Text, Fill_Rect, Border }

Render_Command :: struct {
    kind:     Render_Cmd_Kind,
    rect:     Rect,      // Absolute screen space rect (clipped)
    text:     string,    // Horizontally sliced string for Text commands
    fg_color: u32,
    bg_color: u32,
}

UI_Node :: struct {
    id:              UI_ID,
    axis:            Axis,
    size:            Pane_Size,
    calculated_rect: Rect,
    
    // Hierarchy (Allocated on context.temp_allocator)
    parent:          ^UI_Node,
    children:        [dynamic]^UI_Node,
    commands:        [dynamic]Render_Command,

    // Floating overlay properties
    is_floating:     bool,
    anchor:          Anchor,
    float_w, float_h: int,
    offset_x, offset_y: int,
}

Scissor_Stack :: struct {
    rects: [16]Rect,
    count: int,
}

UI_Interaction_State :: struct {
    hovered_id:      UI_ID,
    active_id:       UI_ID,
    clicked_id:      UI_ID,
    focused_id:      UI_ID,
    focusable_nodes: [dynamic]UI_ID,
}

Context :: struct {
    root:             ^UI_Node,
    stack:            [dynamic]^UI_Node,
    screen_rect:      Rect,
    interaction:      UI_Interaction_State,
    
    // Cached layout bounds for lagged input hit-testing
    prev_frame_rects: map[UI_ID]Rect,
    curr_frame_rects: map[UI_ID]Rect,
    
    // Persistent state across frames (scroll offsets, etc.)
    state_cache:      map[UI_ID]rawptr,
}

```

---

## 4. Detailed Implementation Roadmap

### Phase 1: Core Package & Memory Engine (`builder.odin`, `id.odin`)

* **Task 1.1:** Implement ID hash combiner based on parent ID and seed string.
* **Task 1.2:** Implement `begin_frame` and `end_frame` using `context.temp_allocator` for zero heap allocation during tree construction.
* **Task 1.3:** Implement `begin_box` and `end_box` to manage container nesting using Odin's `defer` statement.

### Phase 2: Recursive Layout Solver (`solver.odin`)

* **Task 2.1:** Implement two-pass recursive layout solver (`solve_node`):
* **Pass 1:** Calculate fixed/measured children sizes and count `Fill` siblings.
* **Pass 2:** Divide remaining space among `Fill` children, distribute remainder cells (`extra`) evenly, and assign `calculated_rect`.


* **Task 2.2:** Implement `solve_floating_node` to compute overlay coordinates (`Center`, `Top_Right`, etc.) relative to container or root screen space.

### Phase 3: Software Scissor & Clipping Engine (`scissor.odin`)

* **Task 3.1:** Implement Scissor Stack operations (`push_scissor`, `pop_scissor`) using bounding box intersections:

$$x_{\text{clip}} = \max(x_1, x_2), \quad y_{\text{clip}} = \max(y_1, y_2)$$


$$w_{\text{clip}} = \max(0, \min(x_1 + w_1, x_2 + w_2) - x_{\text{clip}})$$


$$h_{\text{clip}} = \max(0, \min(y_1 + h_1, y_2 + h_2) - y_{\text{clip}})$$


* **Task 3.2:** Implement command clipping:
* **Text Truncation:** Compute horizontal slice $[x_{\text{start}}, x_{\text{end}}]$ and slice string bytes accordingly.
* **Fills & Borders:** Clamp coordinates to clip bounds.
* **Invisible Node Culling:** Skip subtree if `clip.w == 0` or `clip.h == 0`.


* **Task 3.3:** Reset scissor stack to root screen rect when processing `is_floating = true` nodes.

### Phase 4: Interaction & Lagged Input State (`input.odin`)

* **Task 4.1:** Test incoming input events against `prev_frame_rects` (Frame $N-1$) to compute `hovered_id`, `active_id`, and `clicked_id`.
* **Task 4.2:** Track focusable widget IDs in `focusable_nodes` array during Phase 1. Cycle `focused_id` on `Tab` / `Shift+Tab`.
* **Task 4.3:** Transfer `curr_frame_rects` to `prev_frame_rects` at frame cleanup.

### Phase 5: Notcurses Integration Layer (`notcurses/`)

* **Task 5.1:** Implement `process_notcurses_inputs`:
* Read pending `ncinput` structs via `nc.get_nblock`.
* Translate mouse coordinates and keycodes to `tui_layout` events.


* **Task 5.2:** Implement `render_commands_to_ncplane`:
* Iterate over clipped `Render_Command` slice.
* Issue string output (`ncplane_putstr_yx`), color updates (`ncplane_set_fg_rgb`), and cell fills (`ncplane_putchar`) directly to Notcurses `stdplane`.



---

## 5. Complete Execution Example

### Component Architecture (`src/messages.odin`)

Components manage their layout subtrees completely locally without modifying external enums:

```odin
// Assisted-By: Gemini 2.5
package main

import ui "tui_layout"

draw_messages :: proc(app: ^App) {
    if ui.begin_box(&app.ui_ctx, { id_seed = "messages", axis = .Vertical, size = ui.fill() }) {
        defer ui.end_box(&app.ui_ctx)

        // 1. Header Row
        if ui.begin_box(&app.ui_ctx, { id_seed = "header", size = ui.fixed(1) }) {
            defer ui.end_box(&app.ui_ctx)
            ui.text(&app.ui_ctx, app.active_chat_title)
        }

        // 2. Message History Area
        if ui.begin_box(&app.ui_ctx, { id_seed = "content", size = ui.fill() }) {
            defer ui.end_box(&app.ui_ctx)
            for msg in app.messages {
                ui.text(&app.ui_ctx, msg.text)
            }
        }

        // 3. Dynamic Input Box (Measured size)
        if ui.begin_box(&app.ui_ctx, { id_seed = "input", size = ui.measured(input_box_measure, app) }) {
            defer ui.end_box(&app.ui_ctx)
            draw_input_editor(app)
        }
    }
}

```

### Main Application Loop (`src/main.odin`)

```odin
// Assisted-By: Gemini 2.5
package main

import nc "notcurses"
import ui "tui_layout"
import ui_nc "tui_layout/notcurses"

App :: struct {
    ui_ctx:            ui.Context,
    nc_ctx:            ^nc.notcurses,
    std_plane:         ^nc.plane,
    show_chat_info:    bool,
    active_chat_title: string,
    messages:          [dynamic]Message,
}

main :: proc() {
    nc_opts := nc.options{ flags = .INHIBIT_SETLOCALE }
    nc_ctx := nc.init(&nc_opts, nil)
    if nc_ctx == nil do return
    defer nc.stop(nc_ctx)

    std_plane := nc.stdplane(nc_ctx)

    app: App
    app.nc_ctx = nc_ctx
    app.std_plane = std_plane
    app.show_chat_info = true

    ui.init(&app.ui_ctx)
    defer ui.destroy(&app.ui_ctx)

    running := true
    for running {
        // Step 1: Poll Notcurses Input Events
        ui_nc.process_notcurses_inputs(&app.ui_ctx, nc_ctx)

        // Query terminal dimension
        dim_y, dim_x: u32
        nc.plane_dim_yx(std_plane, &dim_y, &dim_x)
        screen_rect := ui.Rect{x = 0, y = 0, w = int(dim_x), h = int(dim_y)}

        // Step 2: Phase 1 — UI Declaration
        ui.begin_frame(&app.ui_ctx, screen_rect)
        {
            if ui.begin_box(&app.ui_ctx, { axis = .Horizontal, size = ui.fill() }) {
                defer ui.end_box(&app.ui_ctx)

                // Left Chat List Pane
                if ui.begin_box(&app.ui_ctx, { id_seed = "chats", size = ui.fixed(25) }) {
                    defer ui.end_box(&app.ui_ctx)
                    ui.text(&app.ui_ctx, "Chat List")
                }

                // Messages Sub-Layout
                draw_messages(&app)

                // Optional Right Chat Info Pane
                if app.show_chat_info {
                    if ui.begin_box(&app.ui_ctx, { id_seed = "chat_info", size = ui.fixed(30) }) {
                        defer ui.end_box(&app.ui_ctx)
                        ui.text(&app.ui_ctx, "Chat Info")
                    }
                }
            }
        }
        ui.end_frame(&app.ui_ctx)

        // Step 3: Phase 2 — Solve Layout Geometry & Apply Scissor Clipping
        ui.solve(&app.ui_ctx)

        // Step 4: Phase 3 — Erase Standard Plane & Rasterize Commands
        nc.plane_erase(std_plane)
        
        cmds := ui.get_render_commands(&app.ui_ctx)
        ui_nc.render_commands_to_ncplane(std_plane, cmds)

        // Flush standard plane buffer to physical screen
        nc.render(nc_ctx)
    }
}

```

---

## 6. Verification & Validation Plan

1. **Clipping & Scissor Verification:**
* Deliberately render a 150-character string inside a 20-character box to ensure horizontal text truncation works cleanly without overflowing into adjacent panes.
* Verify vertical overflow (rendering items past the height of a container) is completely culled.


2. **Allocation Profiling:**
* Verify zero heap allocations occur during normal frame processing using `context.temp_allocator`.


3. **Modal Overlay Scissor Test:**
* Open a centered floating modal overlay over the messages panel to verify the scissor stack resets correctly and draws over the underlying UI without being clipped by child containers.


4. **Notcurses Rendering Stability:**
* Resize terminal dynamically during execution to verify layout auto-refreshes and `stdplane` differential rendering remains flicker-free.
