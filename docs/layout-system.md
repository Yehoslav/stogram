# StoGram Layout System

## Current Architecture

The layout is computed once per frame in `draw()` (`src/main.odin`). The `LayoutBuilder` persists on `app.layout` — no alloc/free per frame. Nodes are reset and re-declared each frame (cheap: fixed arrays), and `resolved` is overwritten in place, so anything holding a `^LayoutBuilder` can query rects after `draw()` returns.

### Layout Builder (`src/layout.odin`)

Enum-indexed, fixed-array layout tree with three size kinds:

```
Pane_Size: Fixed(n) | Fill | Measure(fn, data)
```

- `Fixed(n)` — exact pixel/col count
- `Fill` — distribute remaining space equally among all Fill siblings
- `Measure(fn, data)` — dynamic size computed by callback (e.g., input box height)

Usage:
```
layout_begin(&app.layout, body_rect)
    layout_group_begin(&app.layout, .Messages, .Vertical, fill())
        layout_pane(&app.layout, .Msg_Header, fixed(1))
        layout_pane(&app.layout, .Msg_Content, fill())
        layout_pane(&app.layout, .Msg_Input, measure(input_box_measure, app))
    layout_group_end(&app.layout)

    layout_pane(&app.layout, .Chats, fixed(25))

    if show_chat_info {
        layout_group_begin(&app.layout, .Chat_Info, .Vertical, fixed(30))
            layout_pane(&app.layout, .Chat_Info_Top, fill())
            layout_pane(&app.layout, .Chat_Info_Bottom, fill())
        layout_group_end(&app.layout)
    }
layout_solve(&app.layout)

// Query results:
r := layout_get(&app.layout, .Msg_Input)
```

### Key Types

```odin
Pane_ID :: enum {
    Root, Chats, Messages,
    Msg_Header, Msg_Content, Msg_Input,
    Chat_Info, Chat_Info_Top, Chat_Info_Bottom,
    Modal, Notification,
    Auth_Prompt, Auth_Input, Auth_Info,
}

Anchor :: enum { Center, Top_Right, Top_Left, Bottom_Left }
```

### Floating Nodes

Overlays (modal, notifications) are first-class via `layout_floating()`:
```
layout_floating(&app.layout, .Modal, .Center, 36, modal_height(app.modal.type))
```

Resolved rects are stored in `app.layout.resolved[.Modal]` — queryable anytime.

### Cross-Frame Dependencies

The `LayoutBuilder` persists on `App`, so resolved rects are available between frames:

| Query | Used in | Purpose |
|-------|---------|---------|
| `layout_get(&app.layout, .Msg_Input).w` | `handle_key` (typing, paste) | Input box wrapping width |
| `layout_get(&app.layout, .Root).w` | `update_auth` | Auth input wrapping width |

## Layout Zones

### 1. Top-level split (horizontal)
```
┌──────────┬─────────────────────┬───────────┐
│  Chats   │     Messages        │ Chat_Info │  ← body rect (row 1 to rows-1)
│ fixed 25 │  Vertical group     │ fixed 30  │
└──────────┴─────────────────────┴───────────┘
```

### 2. Messages pane (Vertical group)
```
┌─ Messages ◀──────────────────┐  ← Msg_Header: fixed 1 row
│                              │
│  message content area        │  ← Msg_Content: fill
│                              │
├──────────────────────────────┤
│ > input text...              │  ← Msg_Input: measured (1..4 rows)
└──────────────────────────────┘
```

### 3. ChatInfo pane (Vertical group, when visible)
```
┌─ Chat Info ─────────────────┐  ← Chat_Info_Top: fill
│  ID: ...                    │
│  Inbox: ...                 │
│  Outbox: ...                │
│  Unread: ...                │
├─────────────────────────────┤  ← Chat_Info_Bottom: fill
│  Cursor Message             │
│  ID: ...                    │
│  Text: ...                  │
└─────────────────────────────┘
```

### 4. Floating overlays
```
Modal:      Center-anchored, 36 cols × 6/7 rows
```

## Hardcoded Constants

| Value | Location | Meaning |
|-------|----------|---------|
| Status bar: 1 row | main.odin | Top bar height |
| Chat list: 25 cols | main.odin | Left panel width |
| Chat info: 30 cols | main.odin | Right panel width |
| Message header: 1 row | messages.odin | "Messages" bar |
| Content max width: 100 cols | messages.odin | Text wrap cap |
| Content margin: 4 cols | messages.odin | Status columns space |
| Input prefix: 2 cols | input_box.odin | `"> "` or `"· "` |
| Input max visible: 3 lines | input_box.odin | Scrollable text lines |
| Sticker height: 5 rows | messages.odin | NCSTICKER_ROWS |
| Modal width: 36 cols | modal.odin | Dialog width |
| Notification margin: 8 cols | notify.odin | Right-side spacing |
| Chat item height: 1 row | chat_list.odin | Per-item rows |
