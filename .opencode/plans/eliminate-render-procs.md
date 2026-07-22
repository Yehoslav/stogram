# Eliminate Per-Component Render Procs

## Problem

The TUI layout system required every component to set a `render_proc` callback for custom rendering,
even for simple styled text. This coupled layout to rendering and created boilerplate
(e.g., `input_ctx_render` was 15 lines for "render styled text").

**What was solved**: Replaced procedural render callbacks with declarative style properties
(`text`, `fg`, `bg`, `fill_char`, `text_style`, `align`) so the engine renders them automatically.
Eliminated 3 render procs (~70 lines of boilerplate).

## Changes

### 1. Extended `Node_Style` — `src/tui_layout/types.odin`

- Added `import nc "../notcurses"` and `Text_Style :: nc.Style`
- Added `Align` enum (`Left`, `Right`, `Center`)
- Added fields to `Node_Style`: `fill_char: rune`, `text_style: Text_Style`, `align: Align`

### 2. Added `text()` helper — `src/tui_layout/builder.odin`

Convenience proc for creating styled leaf nodes with text, colors, and text_style in one call.

### 3. Updated `render_subtree` — `src/main.odin`

- **fill_char**: Renders fill character across full node width using temp allocator (single alloc per frame)
- **text_style**: Wraps text in `nc.set_style`/`nc.clear_style` (supports Bold, Italic, etc.)
- **align**: Positions text at Left/Right/Center using `utf8.rune_count_in_string` for correct visual width
- Same handling added for floating nodes in `render_to_plane`

### 4. Eliminated `input_ctx_render`

Context bar text ("─ Editing message..." / "─ ↳sender: snippet") now set as `node.style.text` directly
in `build_messages`. Safe UTF-8 truncation using `utf8.decode_rune_in_string`.

### 5. Eliminated `msg_header_render`

"Messages ◀" text and `─` fill line now use `node.style.fill_char = '─'` with `text_style = {.Bold}`.
Bold applied only when Messages pane is focused.

### 6. Eliminated `header_render`

Header split into two inline boxes: `header_title` (fixed_w(10), bold "StoGram") and
`header_status` (fill(), right-aligned status text). Removed ~13 lines.

### 7. Verified

```sh
odin build src/ -out:/tmp/stogram_test -debug -ignore-unknown-attributes -extra-linker-flags:"$(pkg-config --libs notcurses notcurses-ffi)"
odin test src/ -ignore-unknown-attributes
# 42 tests passed, build succeeded
```

## Remaining render procs (kept intentionally)

- `msg_content_render` — scrolling, stickers, per-character color
- `chat_list_render` — selection, online dots, multi-line
- `modal_render` — checkboxes, multi-option
- `input_box_render` — cursor positioning, scrolling
- `auth_render` — dynamic layout based on auth step
- `chat_info_render` — multi-line debug info
