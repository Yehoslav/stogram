# StoGram Color System — Implementation Plan

## Overview

Replace the current flat `Color` struct + hardcoded constants with a structured
`UI_Color` + `UI_Theme` system. The theme lives in `style.odin` at the application
level. This refactor is independent of the Clay-like layout rewrite — the new
types work with the current imperative draw system.

## Phase 1: Define types in `style.odin`

### 1.1 `UI_Color`

```odin
Alpha_Mode :: enum {
    Opaque,
    Transparent,
    Blend,
    Default,
}

UI_Color :: struct {
    r, g, b: u8,
    a:       u8,       // 0..255, default 255
    mode:    Alpha_Mode,
}
```

### 1.2 `UI_Style`

```odin
Text_Style :: enum_flags {
    Bold,
    Italic,
    Underline,
    Strikethrough,
}

UI_Style :: struct {
    fg:         UI_Color,
    bg:         UI_Color,
    text_style: Text_Style,
}
```

### 1.3 `UI_Theme`

All semantic color slots organized by usage domain:

```odin
UI_Theme :: struct {
    // ── Base UI ──
    bg_base:        UI_Color,
    bg_surface:     UI_Color,
    bg_elevated:    UI_Color,    // input box, modal bg
    text_primary:   UI_Color,
    text_secondary: UI_Color,
    text_dim:       UI_Color,
    accent:         UI_Color,    // titles, borders, focused state
    accent_dim:     UI_Color,    // unfocused titles

    // ── Borders & Separators ──
    border:         UI_Color,
    border_focused: UI_Color,

    // ── Selection & Cursor ──
    selection_bg:   UI_Color,
    cursor_bg:      UI_Color,
    cursor_fg:      UI_Color,

    // ── Status ──
    status_accent:  UI_Color,    // notification border
    online_green:   UI_Color,
    online_yellow:  UI_Color,

    // ── Message Bubbles ──
    in_name:        UI_Color,
    in_text:        UI_Color,
    in_reply:       UI_Color,
    out_name:       UI_Color,
    out_text:       UI_Color,
    out_reply:      UI_Color,

    // ── Message Meta ──
    forwarded_text: UI_Color,
    edited_text:    UI_Color,
    unread_dot:     UI_Color,
    status_read:    UI_Color,
    pending_text:   UI_Color,

    // ── Input Box ──
    input_bg:       UI_Color,
    input_fg:       UI_Color,
    input_cursor_bg: UI_Color,
    input_cursor_fg: UI_Color,
    input_context:  UI_Color,    // reply/edit context bar text

    // ── Modal ──
    modal_bg:       UI_Color,
    modal_title:    UI_Color,
    modal_option:   UI_Color,
    modal_hint:     UI_Color,

    // ── Chat List ──
    chat_selected_bg: UI_Color,
}
```

## Phase 2: Define StoGram theme in `style.odin`

Map every slot to the current color constants:

```odin
stoogram_theme :: UI_Theme = {
    bg_base        = color_rgb(32, 31, 30),          // was BG
    bg_surface     = color_rgb(32, 31, 30),
    bg_elevated    = color_rgb(51, 51, 51),           // was GRAY_DARK
    text_primary   = color_rgb(238, 228, 217),        // was FG
    text_secondary = color_rgb(119, 119, 119),        // was GRAY
    text_dim       = color_rgb(119, 119, 119),        // was GRAY_DIM
    accent         = color_rgb(99, 250, 213),          // was CYAN
    accent_dim     = color_rgb(81, 139, 252),          // was CYAN_DIM

    border         = color_rgb(51, 51, 51),            // was GRAY_DARK
    border_focused = color_rgb(99, 250, 213),          // was CYAN

    selection_bg   = color_rgb(37, 82, 74),            // was SELECTION
    cursor_bg      = color_rgb(25, 55, 50),            // was CURSOR_BG
    cursor_fg      = color_rgb(32, 31, 30),            // was BG (used as fg)

    status_accent  = color_rgb(255, 185, 185),         // was ANSI_BRIGHT_RED
    online_green   = color_rgb(18, 194, 88),           // was ANSI_GREEN
    online_yellow  = color_rgb(255, 198, 86),          // was ANSI_YELLOW

    in_name        = color_rgb(123, 233, 129),
    in_text        = color_rgb(181, 215, 181),
    in_reply       = color_rgb(125, 157, 125),
    out_name       = color_rgb(208, 175, 141),
    out_text       = color_rgb(190, 179, 168),
    out_reply      = color_rgb(150, 139, 129),

    forwarded_text = color_rgb(119, 119, 119),         // was GRAY
    edited_text    = color_rgb(119, 119, 119),         // was ANSI_BRIGHT_BLACK
    unread_dot     = color_rgb(99, 250, 213),          // was ANSI_CYAN
    status_read    = color_rgb(119, 119, 119),         // was ANSI_BRIGHT_BLACK
    pending_text   = color_rgb(119, 119, 119),         // was GRAY_DIM

    input_bg       = color_rgb(51, 51, 51),            // was GRAY_DARK
    input_fg       = color_rgb(238, 228, 217),         // default text
    input_cursor_bg = color_rgb(203, 186, 249),        // was PURPLE
    input_cursor_fg = color_rgb(32, 31, 30),           // was BG (inverted)
    input_context  = color_rgb(203, 186, 249),         // was PURPLE

    modal_bg       = color_rgb(51, 51, 51),            // was GRAY_DARKER
    modal_title    = color_rgb(99, 250, 213),          // was CYAN
    modal_option   = color_rgb(186, 178, 178),         // was GRAY_LIGHT
    modal_hint     = color_rgb(119, 119, 119),         // was GRAY_DIM

    chat_selected_bg = color_rgb(37, 82, 74),          // was SELECTION
}
```

## Phase 3: Helper procs in `style.odin`

```odin
// ── Construction ──
color_rgb :: proc(r, g, b: u8) -> UI_Color { ... }
color_transparent :: proc() -> UI_Color { ... }

// ── Notcurses application ──
apply_style :: proc(pl: ^nc.Plane, s: UI_Style) {
    nc.set_fg_rgb(pl, s.fg.r, s.fg.g, s.fg.b)
    nc.set_bg_rgb(pl, s.bg.r, s.bg.g, s.bg.b)
    // apply text_style flags via nc.set_style
}

apply_fg :: proc(pl: ^nc.Plane, c: UI_Color) {
    nc.set_fg_rgb(pl, c.r, c.g, c.b)
}

apply_bg :: proc(pl: ^nc.Plane, c: UI_Color) {
    nc.set_bg_rgb(pl, c.r, c.g, c.b)
}

reset_fg :: proc(pl: ^nc.Plane) { nc.set_fg_default(pl) }
reset_bg :: proc(pl: ^nc.Plane) { nc.set_bg_default(pl) }

// ── Convenience: quick style from theme ──
style_fg :: proc(theme: UI_Theme, fg: UI_Color) -> UI_Style {
    return {fg = fg, bg = theme.bg_base}
}

// ── Auto-contrast ──
auto_contrast_fg :: proc(bg: UI_Color) -> UI_Color {
    luminance := 0.2126 * f32(bg.r) + 0.7152 * f32(bg.g) + 0.0722 * f32(bg.b)
    if luminance > 128 {
        return color_rgb(20, 20, 20)
    } else {
        return color_rgb(240, 240, 240)
    }
}
```

## Phase 4: Migrate draw procs

Each draw proc changes from `set_fg(app.pl, CONSTANT)` to
`apply_fg(app.pl, app.theme.SLOT)`. The pattern:

**Before:**
```odin
set_fg(app.pl, CYAN)
nc.putstr_yx(app.pl, 0, 0, "StoGram")
reset_fg(app.pl)
```

**After:**
```odin
apply_fg(app.pl, app.theme.accent)
nc.putstr_yx(app.pl, 0, 0, "StoGram")
reset_fg(app.pl)
```

### Migration map per file:

**`main.odin` — `draw()`**
| Before | After |
|--------|-------|
| `set_fg(app.pl, CYAN)` | `apply_fg(app.pl, app.theme.accent)` |
| `set_fg(app.pl, GRAY)` | `apply_fg(app.pl, app.theme.text_secondary)` |

**`main.odin` — `draw_chat_info()`**
| Before | After |
|--------|-------|
| `set_fg(app.pl, GRAY_DARK)` | `apply_fg(app.pl, app.theme.border)` |
| `set_fg(app.pl, PURPLE)` | `apply_fg(app.pl, app.theme.accent)` |
| `set_fg(app.pl, GRAY)` | `apply_fg(app.pl, app.theme.text_secondary)` |

**`messages.odin` — `draw_messages()`**
| Before | After |
|--------|-------|
| `set_fg(app.pl, GRAY_DIM)` | `apply_fg(app.pl, app.theme.text_dim)` |
| `set_fg(app.pl, GRAY)` | `apply_fg(app.pl, app.theme.text_secondary)` |
| `set_fg(app.pl, CYAN)` | `apply_fg(app.pl, app.theme.accent)` |
| `set_bg(app.pl, CURSOR_BG)` | `apply_bg(app.pl, app.theme.cursor_bg)` |
| `set_fg(app.pl, IN_NAME)` | `apply_fg(app.pl, app.theme.in_name)` |
| `set_fg(app.pl, IN_TEXT)` | `apply_fg(app.pl, app.theme.in_text)` |
| `set_fg(app.pl, IN_REPLY)` | `apply_fg(app.pl, app.theme.in_reply)` |
| `set_fg(app.pl, OUT_NAME)` | `apply_fg(app.pl, app.theme.out_name)` |
| `set_fg(app.pl, OUT_TEXT)` | `apply_fg(app.pl, app.theme.out_text)` |
| `set_fg(app.pl, OUT_REPLY)` | `apply_fg(app.pl, app.theme.out_reply)` |
| `set_fg(app.pl, STATUS_GRAY)` | `apply_fg(app.pl, app.theme.text_dim)` |
| `set_fg(app.pl, GRAY_DIM)` (pending) | `apply_fg(app.pl, app.theme.pending_text)` |
| `set_fg(app.pl, EDITED_TEXT)` | `apply_fg(app.pl, app.theme.edited_text)` |
| `set_fg(app.pl, UNREAD_DOT)` | `apply_fg(app.pl, app.theme.unread_dot)` |
| `set_fg(app.pl, STATUS_READ)` | `apply_fg(app.pl, app.theme.status_read)` |
| `set_fg(app.pl, FORWARD_TEXT)` | `apply_fg(app.pl, app.theme.forwarded_text)` |

**`chat_list.odin` — `draw_chat_list()`**
| Before | After |
|--------|-------|
| `set_fg(app.pl, CYAN)` | `apply_fg(app.pl, app.theme.border_focused)` |
| `set_fg(app.pl, GRAY_DARK)` | `apply_fg(app.pl, app.theme.border)` |
| `set_fg(app.pl, ONLINE_GREEN)` | `apply_fg(app.pl, app.theme.online_green)` |
| `set_fg(app.pl, ONLINE_YELLOW)` | `apply_fg(app.pl, app.theme.online_yellow)` |
| `set_bg(app.pl, SELECT_BG)` | `apply_bg(app.pl, app.theme.chat_selected_bg)` |
| `base_fg(app.pl, ...)` | `apply_fg(app.pl, focused ? app.theme.text_primary : app.theme.text_secondary)` |

**`modal.odin` — `draw_modal()`**
| Before | After |
|--------|-------|
| `set_bg(app.pl, GRAY_DARKER)` | `apply_bg(app.pl, app.theme.modal_bg)` |
| `set_fg(app.pl, CYAN)` | `apply_fg(app.pl, app.theme.modal_title)` |
| `set_fg(app.pl, GRAY_LIGHT)` | `apply_fg(app.pl, app.theme.modal_option)` |
| `set_fg(app.pl, GRAY_DIM)` | `apply_fg(app.pl, app.theme.modal_hint)` |

**`notify.odin` — `draw_notifications()`**
| Before | After |
|--------|-------|
| `set_fg(app.pl, ANSI_BRIGHT_RED)` | `apply_fg(app.pl, app.theme.status_accent)` |
| `set_bg(app.pl, GRAY_DARK)` | `apply_bg(app.pl, app.theme.bg_elevated)` |

**`auth.odin` — `draw_auth()`**
| Before | After |
|--------|-------|
| `set_fg(app.pl, GRAY_LIGHT)` | `apply_fg(app.pl, app.theme.text_primary)` |

**`input_box.odin` — `input_box_draw()`**
| Before | After |
|--------|-------|
| `set_bg(pl, GRAY_DARK)` | `apply_bg(pl, app.theme.input_bg)` |
| `set_fg(pl, PURPLE)` | `apply_fg(pl, app.theme.input_context)` |
| `set_fg(pl, BG)` (cursor fg) | `apply_fg(pl, app.theme.input_cursor_fg)` |
| `set_bg(pl, PURPLE)` (cursor bg) | `apply_bg(pl, app.theme.input_cursor_bg)` |

Note: `input_box_draw` currently takes `pl: ^nc.Plane` but not `app`. The signature
needs to change to `input_box_draw(box, pl, r, avail_w, theme, ...)` so it can
access theme colors. Alternatively, pass the theme directly.

## Phase 5: Remove old `Color` struct and constants

After all draw procs are migrated:

1. Remove `Color :: struct { r, g, b: u8 }` — replaced by `UI_Color`
2. Remove all `ANSI_*` constants — inlined in theme
3. Remove all `IN_*`, `OUT_*` constants — moved to theme
4. Remove all `GRAY_*`, `CYAN`, `PURPLE` aliases — replaced by theme slots
5. Remove old `set_fg(pl, c: Color)` and `set_bg(pl, c: Color)` — replaced by `apply_fg`/`apply_bg`
6. Remove `base_fg` — inlined in callers

## Phase 6: Add `theme` to App struct

```odin
App :: struct {
    ...
    theme: UI_Theme,
    ...
}
```

Initialize in `main()`:
```odin
app.theme = stoogram_theme
```

## Files affected

- `src/style.odin` — complete rewrite (types + theme + helpers)
- `src/main.odin` — add `theme` to App, update `draw()` and `draw_chat_info()`
- `src/messages.odin` — update `draw_messages()` color calls
- `src/chat_list.odin` — update `draw_chat_list()` color calls
- `src/modal.odin` — update `draw_modal()` color calls
- `src/notify.odin` — update `draw_notifications()` color calls
- `src/auth.odin` — update `draw_auth()` color calls
- `src/input_box.odin` — update `input_box_draw()` signature and color calls

## Verification

After each phase, run:
```sh
odin build src/ -out:/tmp/stogram_test -debug -ignore-unknown-attributes \
  -extra-linker-flags:"$(pkg-config --libs notcurses notcurses-ffi)"
odin test src/ -ignore-unknown-attributes
```

Visual verification: the app should look identical after the migration.
