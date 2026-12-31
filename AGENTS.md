# StoGram — Project Plan

## Architecture

```
src/
  main.odin          — Entry point, app loop, auth flow, build/solve/emit/raster frame phases
  message_view.odin  — Per-chat measured timeline model: blocks, groups, revision cache, viewport
  messages.odin      — Message block drawing, input panel, windowed materialization
  input_box.odin     — InputBox component: text buffer, cursor, wrapping, scrolling
  chat_list.odin     — Chat list pane content and preview
  chat_data.odin     — Chat/message lifecycle: add, destroy, history loading
  content_parse.odin — ParsedContent + parse_message_content for JSON message extraction
  update_dispatch.odin — TDLib update dispatch
  event_loop.odin    — Threaded TDLib/key/timer readers feeding a unified channel
  modal.odin         — Modal dialogs
  subprocess.odin    — External process spawning: editor, media player, attach
  auth.odin          — Auth flow
  notify.odin        — Notifications
  style.odin         — UI_Color, UI_Style, UI_Theme, theme helpers
  helpers.odin       — shared helpers, same_group, formatting
  busy.odin          — Busy diagnostics screen (DIAGNOSTICS #config)
  config.odin        — Runtime option registry/config store (theme.mode, validation)
  action_table.odin  — Builtin action names/descriptions table
  action_registry.odin — Action_Ref union + user action registry/dispatcher
  chord_parse.odin   — Chord notation parser ("<C-r>", "g r")
  lua_config.odin    — Embedded Lua 5.4 config API (options/keymap/action/notify)
  cli.odin           — CLI option parsing (--terminal-colors, --config, --busy) + config startup/rollback
  capture.odin       — Session recording
  notcurses/         — Raw C FFI + idiomatic libnotcurses wrappers
  tdlib/             — Raw FFI bindings, client, request builders, JSON helpers
  tui_layout/
    types.odin       — UI_ID, Rect, Pane_Size, Render_Command, UI_Node, Context
    id.odin          — FNV-1a stable ID generation (strings + integer ids)
    builder.odin     — immediate tree builder, dynamic stack/commands/scissor/graphic caches
    solver.odin      — recursive width/height/scroll/position solver + command tree emit
    wrap.odin        — Word/Edit word wrapping, byte-range rows
    scissor.odin     — scissor clipping
    scroll.odin      — scroll_ensure_visible pure helper
    render.odin      — rasterize clipped Render_Commands to ncplane
```

## Build

```sh
nix build              # builds stogram binary
nix run                # runs stogram
```

## TDLib Integration Approach

### Phase 1 (current) — Manual JSON dispatch

All TDLib communication uses JSON-over-pipe (`td_json_client_send`/`_receive`).
Incoming JSON is parsed with `encoding/json.parse` and dispatched via a
`@type` switch manually. Outgoing requests are built as **typed Odin structs**
with `json` tags and marshaled via `json.marshal`.

Type definitions (structs, enums) are hand-written for the auth flow only.

### Phase 2 — Code generation

Goal: generate all TDLib types + dispatchers automatically from the canonical
schema, matching what go-tdlib does.

#### Pipeline

```
td_api.tl (TDLib repo)
    │
    ▼
tlparser (Go) ──→ td_api.json (intermediate JSON schema)
    │
    ▼
odin-codegen (Odin or Python)
    │
    ├── src/tdlib/gen/types_gen.odin
    │     — All constructor structs with @(json) tags
    │     — All type-category interface-like unions
    │
    ├── src/tdlib/gen/dispatch_gen.odin
    │     — Switch-on-@type dispatchers for each type category
    │     - e.g. unmarshal_AuthorizationState(raw) -> union{variants}
    │
    └── src/tdlib/gen/requests_gen.odin
          — Type-safe request builders for every TDLib function
```

#### Key design for Odin codegen

Each TDLib type category (e.g. `AuthorizationState`) becomes an Odin `union`:

```odin
AuthorizationState :: union {
    AuthorizationStateWaitTdlibParameters,
    AuthorizationStateWaitPhoneNumber,
    AuthorizationStateWaitCode,
    AuthorizationStateWaitPassword,
    AuthorizationStateReady,
    AuthorizationStateClosed,
}
```

Each constructor becomes a struct with `@(json)` tags:

```odin
AuthorizationStateWaitCode :: struct {
    type: string `json:"@type"`,
    code_info: AuthenticationCodeInfo `json:"code_info"`,
}
```

A dispatch function for each type category:

```odin
unmarshal_authorization_state :: proc(raw: json.Object) -> (AuthorizationState, bool) {
    type_str, ok := get_type(raw)
    if !ok { return nil, false }
    switch type_str {
    case "authorizationStateWaitTdlibParameters":
        result: AuthorizationStateWaitTdlibParameters
        json.unmarshal(...) // or manual field extraction
        return result, true
    case "authorizationStateWaitCode":
        // ...
    }
    return nil, false
}
```

#### Implementation options for the codegen tool

1. **Python** — simplest. Use `json` stdlib to read `td_api.json`, string
   templates to emit Odin source. Fast to write, no Odin bootstrapping.

2. **Odin** — Dogfood the language. Build `tools/codegen/main.odin` that
   reads `td_api.json` and writes Odin files. More aligned with project
   philosophy.

3. **Nix** — Wrap the codegen in the flake so `td_api.json` is fetched and
   codegen runs as a build step. Keeps generated code in-sync automatically.

## Critical Context

### TDLib JSON Interface Quirks
- **`setTdlibParameters` parameters are FLAT** — `tdlibParameters` fields go directly in the request JSON object, NOT nested under `"parameters"`. Other nested types (e.g. `input_message_content`) ARE nested. This is unique to `setTdlibParameters`.
- **Null-termination required** for C API. `json.marshal` returns non-terminated `[]u8`. Use `strings.clone_to_cstring()` + `delete()` before passing to C.
- **`strings.clone_to_cstring` is the safe way** to create null-terminated strings from `[]u8`. Don't use `cstring(raw_data(data))` on non-terminated slices.

### Auth Flow (Production DC)
- Set `use_test_dc: false` and use real API credentials from https://my.telegram.org
- Phone number in international format (e.g. `+1234567890`)
- SMS code is sent to the phone; enter it in the app
- If 2FA is enabled, password prompt follows

### Test DC Note
- **Test accounts (`99966XXXXX`) are broken** — they return `PHONE_CODE_INVALID` even with the correct code (`99966XYYYY` → `XXXXX`). This is a known Telegram server-side issue (GitHub #1830, #3083 — reported 2022–2024, unresolved).
- Real phone numbers on test DC don't receive SMS.
- Do not use the test DC; only production DC works reliably.

### Odin Gotchas
- `type` is a keyword — can't be used as struct field name. `type_` works with `json:"@type"` tag. `_type` is lexed as blank + keyword.
- Struct fields need **commas** between them (unlike Go). Trailing commas are allowed.
- `append` works on `^[dynamic]T`, not `[]T`. String `+` concatenation only for constant strings.
- `context.logger` assignment inside `if` blocks does **not persist** — must be at top procedure scope (Odin dev-2026-06).
- Empty Odin string `""` → `raw_data("")` returns nil → `cstring(nil)` segfaults in C. Guard with `len(s) == 0` before passing to C.
- `json.marshal` includes all struct fields in output, even empty strings. An empty `string` serializes as `""`, which can override TDLib's internal default.
- `transmute([]byte)string` converts string to []byte for `os.write` (same memory layout).
- `os.process_start` and `os.process_kill` return `Error` (union with `#shared_nil`, comparable to nil). Annotated with `@(require_results)` — must handle return values (`_ =` or `or_return`).
- `os.write` returns `(int, Error)` — use `_, _ = os.write(f, data)` to discard both.
- `os.process_wait(proc, 0)` polls non-blocking — `Process_State.exited` is true when done.
- `os.Error` is `union #shared_nil { General_Error, io.Error, runtime.Allocator_Error, Platform_Error }`. Compare with `nil` for no error.
- `os.open` returns `(^File, Error)` — File is a struct, not an fd.
- `enum_flags` doesn't exist — use `distinct bit_set[EnumType]` for bit flags.
- Constant struct initializers can't call procs — use inline struct literals `{r, g, b, a, .Mode}` instead.
- `for b in string` iterates `(int, rune)` pairs — use `data[i]` for byte access or `for _, r in data` for runes.
- `^=` is pointer dereference + assignment — use `~=` for XOR-assign.
- Separate packages define their own types — `Rect (package main)` ≠ `Rect (package tui_layout)`. Use one canonical definition.
- `enum_flags` doesn't exist — use `distinct bit_set[EnumType]` for bit flags.
- Constant struct initializers can't call procs — use inline struct literals `{r, g, b, a, .Mode}` instead.
- `for b in string` iterates `(int, rune)` pairs — use `data[i]` for byte access or `for _, r in data` for runes.
- `^=` is pointer dereference + assignment — use `~=` for XOR-assign.
- Separate packages define their own types — `Rect (package main)` ≠ `Rect (package tui_layout)`. Use one canonical definition.

### Notcurses Key Events
- Notcurses separates key events into: `Press`, `Release`, `Repeat`, `Unknown`.
- Always filter `Release` events: `if ni.evtype == .Release { return }`. Otherwise each keypress produces duplicate characters.
- Special key codes: `NCKEY_BACKSPACE=1115008`, `NCKEY_DEL=1115007`, `NCKEY_ENTER=1115121`. ASCII 8/127/10/13 also work on most terminals.

## Relevant Files
- `/src/main.odin` — Entry point, auth flow, UI drawing loop, logger setup, API credentials
- `/src/keys.odin` — KeyChord normalization + modifier canonicalization
- `/src/keymap.odin` — Mode enum, binding tables, active_mode, handle_key
- `/src/actions.odin` — Action enum, dispatch_action, key-action catalog
- `/src/messages.odin` — Message display, display rows, input_box_measure callback
- `/src/input_box.odin` — InputBox component: text buffer, cursor, wrapping, scrolling, drawing
- `/src/chat_list.odin` — Chat list pane: update, draw, preview
- `/src/chat_data.odin` — Chat/message lifecycle: add, destroy, history loading
- `/src/content_parse.odin` — ParsedContent + parse_message_content
- `/src/update_dispatch.odin` — TDLib handle_update dispatch
- `/src/modal.odin` — Modal dialog: ModalType, Modal, handle_modal_key, draw_modal
- `/src/subprocess.odin` — External process spawning: editor, media player
- `/src/auth.odin` — Auth flow: update_auth, draw_auth
- `/src/notify.odin` — Notifications: push, draw, expiry
- `/src/style.odin` — UI_Color, UI_Style, UI_Theme types, stoogram_theme, apply_fg/apply_bg helpers
- `/src/helpers.odin` — sort_chats, wrap_text, same_group, etc.
- `/src/busy.odin` — Live "Busy" diagnostics overlay: phase timings, iteration samples, slowest operations, op stats, state counters
- `/src/busy_test.odin` — Unit tests for diagnostics rings/stats/reset/poll cadence
- `/src/tui_layout/types.odin` — Core types: UI_ID, Rect, Pane_Size, Render_Command, UI_Node, Context
- `/src/tui_layout/id.odin` — FNV-1a hash-based stable ID generation
- `/src/tui_layout/builder.odin` — Immediate-mode tree: begin_frame, begin_box, end_box, leaf, floating, emit_*
- `/src/tui_layout/solver.odin` — 2-pass recursive layout solver with fill distribution
- `/src/tui_layout/wrap.odin` — Text wrapping: `wrap_lines` (Word/Edit), `wrap_input_lines`, `wrap_locate`; rows are byte ranges into the source
- `/src/tui_layout/scissor.odin` — Scissor stack & render command clipping
- `/src/tui_layout/notcurses/render.odin` — Rasterize clipped Render_Commands to ncplane
- `/src/notcurses/bindings.odin` — Raw C FFI to libnotcurses
- `/src/notcurses/lib.odin` — Idiomatic wrappers, `EventType` enum, empty-string guards
- `/src/tdlib/bindings.odin` — Raw C FFI to libtdjson
- `/src/tdlib/client.odin` — Synchronous TDLib client, `send()`/`execute()` accept `any`, use `strings.clone_to_cstring()`
- `/src/tdlib/types.odin` — JSON helpers, auth/connection/update enums, error detection
- `/src/tdlib/request.odin` — Typed struct request builders
- `/AGENTS.md` — This file

## Progress

### Done
- Chat list pane: left 25-col panel, sorted by `order` descending, navigation with `j`/`k`/`↑`/`↓`, selection highlight
- Messages rendered in right pane (newest at bottom, drawn upward), 100ch max-width
- Chat opening: `l`/`→`/Enter opens highlighted chat and focuses Messages pane, `h`/`←`/Tab switches panes
- Auth flow (phone → code → 2FA) tested to completion with production credentials
- Per-chat state: `ChatInfo` owns `messages[]`, `msg_cursor_id`, `msg_scroll`, `loaded` flag
- Message wrapping with grouping: `wrap_text` word-wraps, `same_group` groups same-sender within 300s, box-drawing (`├─`/`╰─`/`│`)
- InputBox component: self-contained `InputBox` struct with text buffer, cursor, wrapping, scrolling, drawing
- Free cursor movement: left/right arrows, up/down across wrapped lines, Home/End, Ctrl+A/E/B/F/W/U/D
- Input text wrapping: word-based at available width, fixed 5-column gutter; logical lines show right-aligned line numbers, wrapped rows show a muted `·`, and if a line's first row scrolls out of view the top visible wrapped row instead shows its line number dimmed (sticky)
- Input scrolling: max 6 visible wrapped lines, scroll viewport keeps cursor visible
- Input height calculation: `input_box_height()` returns rows needed (context bar + wrapped text)
- Input drawing: `input_box_draw()` renders reply/edit bar + wrapped text with cursor highlight
- Reply target and editing_msg_id owned by InputBox
- Display-row-based viewport: `msg_scroll` is `DispRows` index, windowed row building
- Sticker rendering via ncvisual + ffmpeg (WebP), with pixel-aware fallback (`NCBLIT_PIXEL` or `NCBLIT_DEFAULT`)
- External editor: press `E` in Messages pane → spawns `$TERMINAL -e $EDITOR` with temp file, shows "Waiting for editor...", polls with `os.process_wait(proc, 0)`, reads back content into input buffer on completion; the entire reply message is appended as `#>`-quoted lines at the bottom of the temp file and stripped when the editor closes (the compact input box still shows only the first-line snippet)
- Build flag: `-ignore-unknown-attributes` for odin dev-2026-06 compatibility
- `ModalType` enum (`.Delete`, `.Download`) for generalized modal dialogs
- Download status indicator: `⬇` prefix for media files not yet downloaded on disk
- Download confirmation modal: Enter on not-yet-downloaded media shows "Download this file?" dialog (y/n)
- Download trigger: confirming modal sends `download_file` to TDLib, push notification "Downloading..."
- `ParsedContent` struct + `parse_message_content` proc: unified content parsing for both `add_message_from_json` and `updateMessageContent`
- `MediaType` enum covering all message types (Text, Photo, Video, Audio, etc.)
- `launch_media` proc: spawns nsxiv/mpv/xdg-open based on media type
- `extract_file_from_obj` with empty sub_key for direct file objects
- `get_double` helper for JSON float extraction
- All media types parsed: photo, video, video note, audio, voice note, document, animation, location, contact, poll, dice, game
- `ViewMessages` request for marking messages as seen
- Status columns in message display: rightmost = seen mark (◆/✓), penultimate = edit mark (✎)
- Online dot for private chats, per-chat online indicator in chat list
- Forwarded message headers (`↻ Forwarded from Name`), break groups
- `Ctrl+R` refreshes chat info (getChat), shows notification
- Splash screen "Loading chats and messages..." until first chat loaded
- Removed unconditional `setTdlibParameters` from startup
- `updateMessageContent` handler now uses `parse_message_content` instead of catch-all
- Memory management: `destroy_message`/`destroy_chat` procs, cloned all string fields (`content`, `file_local_path`, `caption`, `forward_from_name`) in `add_message_from_json`, free-before-overwrite in `updateMessageContent` and file download handler, `destroy_message` before every `ordered_remove`
- **Viewport model**: `ci.messages` is a bounded ring window (`MAX_VIEWPORT_SIZE=300`), evicted from the opposite end as history loads. `top_loaded`/`bot_loaded` flags track history boundaries. `src/message_view.odin` owns the per-chat measured timeline: display blocks (oldest→newest), derived sender/time groups, per-message revision counters, and a dependency-scoped height cache (a changed block invalidates itself plus immediate neighbours when group flags change; async edits/media arrival bump `MessageInfo.revision`). `build_message_content` materializes only visible blocks between leading/trailing spacer leaves with the measured total height, so the solver's scroll container remains exact. Scroll anchors/cursor state (`msg_scroll`, `view_anchor_id/rel`, `view_cursor_id`) are per-chat; no previous-frame rect reads and no post-solve re-solve.
- **Scroll resolution**: `message_view_resolve_scroll` uses measured block offsets: autoscroll pins bottom, `recentre` centers the cursor block, cursor changes ensure visibility, and structural/height changes preserve the previously visible top block by message id + row offset with fallback to cursor ensure. `sync_msg_scroll` and the old global `App` scroll anchors were removed.
- **Layout system refactor**: replaced `FrameLayout` (4 hardcoded fields + string-keyed map) with enum-indexed `LayoutBuilder` (`Pane_ID` enum, `Fixed`/`Fill`/`Measured` size kinds, `Floating_Node` for overlays). Messages pane split into 3 sub-panes (`Msg_Header`, `Msg_Content`, `Msg_Input`). ChatInfo split into 2 sub-panes (`Chat_Info_Top`, `Chat_Info_Bottom`). Modal uses centered floating node. `draw_messages` takes 3 rects instead of 1. `input_box_measure` callback for dynamic sizing. Builder persists on `app.layout` — no alloc/free per frame.
- **Structured theme-based color system**: `style.odin` defines `UI_Color` (r,g,b,a,mode), `UI_Style` (fg,bg,text_style), `UI_Theme` (40+ semantic color slots). `stoogram_theme` constant maps all slots to current RGB values. Helper procs `apply_fg`/`apply_bg` take `^nc.Plane, UI_Color`. All draw procs migrated from old `CYAN`/`GRAY_DIM` constants to `app.theme.accent`/`app.theme.text_dim` etc. `input_box_draw` signature changed to `(app, box, r, avail_w)`.
- **Layout system**: standalone `tui_layout` package. `types.odin` defines `UI_ID`, `Rect`, `Pane_Size`, `Render_Command`, `UI_Node`, `Context` (dynamic node array). `id.odin` generates stable FNV-1a IDs from seed strings and `ui_id_i64` directly from integer ids. `builder.odin` provides `begin_frame`/`begin_box`/`begin_box_with_id`/`end_box`/`leaf`/`floating`/`emit_*`, dynamic stack/command/scissor/graphic caches, O(1) sibling append via `UI_Node.last_child`, and debug duplicate-sibling-ID warnings. `solver.odin` does width/bottom-up-height/top-down-height/scroll/position/floating passes and emits the command tree. `scissor.odin` clips; `render.odin` rasterizes clipped commands to ncplane. Components emit layout tree nodes; no custom render procs.
- **History loading reworked to rely on TDLib's own DB caching** (Telegram X pattern — no hand-rolled pagination): `getChatHistory` gains `only_local` param; `preview_chat` loads local-first (50), retries network from 0 on empty, marks `bot_loaded` on empty network page, chains `.Older` fill on short initial pages; scroll-triggered `.Older`/`.Newer` at viewport edges. Key insight: `GetChatHistoryRequest` uses `set_tries(4)` and TDLib asynchronously loads DB history ("Receive N history messages from database"), so repeated same-`from_message_id` requests drain the preload into results.
- **Critical gotcha — `from_message_id` must be a real loaded message ID**: telegram message IDs are non-consecutive, so `oldest - 1` / `newest + 1` are invalid IDs → 400 "Invalid value of parameter from_message_id specified". All `.Older`/`.Newer`/`.Initial`-fill calls pass the actual oldest/newest loaded message ID (`.Newer` also keeps `-30,31` offset/limit per Telegram X: `GetChatHistory(bottomMsgId=newestLoadedId, offset=-30, limit=31)`).
- **Scroll position preservation across message loads**: superseded by the measured `Message_View` model (`view_anchor_id`/`view_anchor_rel`, per-chat). Structural/height changes re-anchor the previous top block by id+row offset; cursor movement ensures visibility; missing anchors fall back to cursor ensure; per-chat state avoids cross-chat anchor/cache collisions on chat switch.
- **Testing/CI**: `nix build` runs flake checks: `odin test src` (126 tests, including message view model/fixture layout, invalidation, keymap, merge/new-message, diagnostics) and `odin test src/tui_layout` (39 tests including dynamic depth/command/scissor tests and the reproducible 300-message solve benchmark `solve_benchmark_300_messages_120_columns`). Current benchmark baseline: debug best ~2.06 ms, `-o:speed` best ~0.32 ms (fixture: 300 messages ~342 bytes @ 120 cols; record numbers when optimizing).
- **Lua configuration**: embedded Lua 5.4 via Odin's vendored binding (`vendor:lua/5.4`, statically linked); config path defaults to `$XDG_CONFIG_HOME/stogram/init.lua` or `~/.config/stogram/init.lua`, overridden by `--config PATH` / `--config=PATH`. API: `require("stogram")` exposing `options`/`opt` (`set/get`), `keymap` (`set/del`), `action.create(name, fn, {description})`, `notify`, `username([chat_id])`, `display_name([chat_id])`, and `send_message(text, [chat_id], [reply_to_message_id])`; Lua action dispatch passes a context table (`mode`, `focus`, `key`, `shift`, `ctrl`, `alt`, `chat_id`, `message_id`) through `pcall`. Failed config load rolls back config/keymaps/actions and surfaces a notification.
- **Forum topics**: new messages cannot be sent from the aggregate "All topics" view `(active_topic_id == 0)` in forum chats; compose/reply/attach/forward/send attempts open the topic selector instead (and Lua `send_message` raises an error), while editing an existing message remains allowed. `T` jumps from the message under the cursor to that message's topic, loading around the message. In All topics, grouping also breaks at topic boundaries (`same_group` requires matching `topic_id`) and each topic run starts with a separator row showing its topic name. Forum detection uses `supergroup.is_forum` (with `has_forum_tabs` recorded): chats in the Tabs layout can have `view_as_topics = false`, so `getSupergroup` is requested on first open and `updateSupergroup` responses update the cached flag.
- **Chat list mentions + chat info**: chat list markers show `@` instead of `+` when TDLib `unread_mention_count` > 0 (mentions/replies to the current user), updated via `updateChatUnreadMentionCount` / `updateMessageMentionRead` and cleared when opening/reading the chat through `readAllChatMentions`. Chat info panel (34-col bordered sidebar with card surfaces and `▸` section headers) shows type/forum layout, username/status, unread messages/mentions-replies/reactions, active topic, description/member/admin/slow-mode/linked-chat details fetched via `getSupergroup`/`getSupergroupFullInfo`/`getBasicGroup`/`getBasicGroupFullInfo` (refreshed with `Ctrl+R`) and a friendly current-message summary.
- **Reactions + forwarded messages**: messages parse reaction summaries from `interaction_info` (updated live via `updateMessageInteractionInfo`) and render a reactions row of padded pill chips on a distinct `reaction_bg` surface under the content (accented when the user has chosen one). Forwarded messages parse TDLib `forward_info` origins (plus legacy `forward_origin`) and render separate forwarder (`↻ <sender> forwarded · time`) and original author (`↪ from <author>`) rows; `g f` jumps to the source channel/group/message when possible, fetching the source chat via `getChat` if needed. A `getChat`/`updateNewChat` metadata refresh only carries the chat's list positions, so `replace_chat_positions` retains the currently active chat in the active folder when its position is absent (preventing `g f` from hiding the source and falling back to the last chat list entry). Forward sources opened with `g f` carry `temporary_after_id` and are sorted directly beneath the forwarding chat while active; `replace_chat_positions`/`open_chat_at_message` retain them in the active folder, and a departed visible chat drops its temporary anchor. `C-^`/`C-6` (`PreviousChat`, also accepting legacy RS 0x1e) toggles between the current and previous chats (vim alternate-buffer style), restoring hidden forward sources beneath their anchor when toggled back.
- **Config/action/keymap foundation**: `Config` option registry (`config_get_string`/`config_set_string`, validated `theme.mode`), builtin action name/description table replacing the help switch, `Action_Ref` dispatcher with user action registry (native handlers now, Lua refs reserved), `parse_chord_string`, and dynamic keymaps with immutable defaults + owned user/tombstone layers (`keymap_set`/`keymap_del`). Live help reads `app.keybinds`.
- **`--terminal-colors` flag**: selects `stoogram_theme_terminal` (terminal default fg/bg via `color_default()` + ANSI palette indexes) instead of fixed RGB, so the UI follows the terminal palette.
- **TDLib log path fix**: `set_log_file_path` clones to a NUL-terminated cstring and frees it after the FFI call.
- Header title format `username@stogram:Chat Name`: `get_me` on auth Ready → `cache_my_user` parses `username` (fallback: display name) into `app.my_username`; header fills width with `username@stogram:Chat Name`.
- **Dynamic node arena + scroll containers**: `Context.nodes` is now `[dynamic]UI_Node` (was `[MAX_NODES]` + `node_count`); `begin_frame` clears + appends root; `destroy(ctx)` frees nodes. Scroll containers are first-class: `Scroll_Config{vertical, align}` on `UI_Node` (`Scroll_Align.Top`/`.Bottom`). `solver.solve()` pipeline is widths → heights-bottom-up → heights-top-down → `resolve_scroll` → positions → floating. `resolve_scroll` clamps `scroll_offset` to `[0, max(content_h - resolved_h, 0)]` and computes `scroll_base` for Bottom-align (rows pushed to viewport bottom when content < viewport — chat message behavior). `resolve_positions` translates children by `scroll_base - scroll_offset`. `content_h` is computed for ALL groups before size-kind resolution; size kinds: Fixed (h>0→h, h==0→0 so top-down fills avail), Content→content_h, Fit_Text→min(content_h, size.h) (min 1) — the input box uses `fit_text(6)`, Fill→0.
- **Single-pass build / phased draw**: `main.draw()` composes `build_frame` (build tree, overlays, scroll containers), `solve_frame` (`tui.solve`), `footer_status` (before clipping), `emit_frame` (clip/emit tree/footer/floating), and `raster_frame` (`render_commands`). `msg_content`/chat list content are emitted in the build pass (no re-entry pass); `builder.odin` retains `begin_scroll` for other containers and scroll helpers (`set_scroll`, `get_scroll`, `path_to_id`, `find_node`). Dynamic arrays back builder stack, scissor stack, render commands, and graphic-plane cache; temp arena is per-loop-iteration scratch, persistent caches are heap-owned and freed on destroy.
- **Builder performance/safety**: `UI_Node.last_child` makes sibling append O(1); `ui_id_i64` hashes message ids directly; fixed depth/scissor/command/graphic caps were removed (deep nesting, >4096 commands, >16 scissor levels covered by tests). Debug builds (unless `TUI_DUP_ID_CHECK=false`) warn on duplicate sibling UI IDs. `DIAGNOSTICS :: #config(DIAGNOSTICS, true)` gates the busy screen and instrumentation no-op behavior.
- **ScrollView helpers folded**: `src/scroll.odin` deleted; `ScrollView`/`ensure_visible` replaced by pure `tui_layout/scroll.odin: scroll_ensure_visible(offset, item_y, item_h, avail_h, margin) -> int`. Chat list / message / input scroll logic all drives native container offsets. Message content is `align: .Bottom`; chat list and input box are `.Top`.
- **Overlays emitted after the tree** (not as render procs): status marks (edited ✎ / seen ◆✓) and stickers via `msg_content_overlays`, input cursor grapheme/block via `input_box_overlay` (recomputes wrapped lines from the resolved rect), chat-list separator via `chat_list_overlay`. Removed `measure_text_proc`/`measure_tui_text`/`text_lines`/`rune_count`/`input_box_width` dead code. Sticker frames use `ctx.graphic_planes` (destroyed at frame start, re-created during render).
- **Partial graphic rendering (crop-and-blit)**: stickers now render even when only partially scrolled into view instead of vanishing. `Render_Command` gains a `clip: Rect` (graphics only; w/h≤0 = no clip); `emit_graphic(ctx, rect, clip, path)`. `render_graphic` intersects the rect with the clip and, when partial, extracts the visible rows from the source pixel data (via the newly bound `Ncvisual.data` field + `ncvisual_from_rgba`), creates a cropped ncvisual, and blits it with `Ncscale.Scale` to the visible plane — this produces a faithful "window" into the full render without aspect distortion. The `ncvisual_options` subregion fields (`begy/begx/leny/lenx`) are not usable for viewport clipping because `scale_visual` resizes the whole image to the plane before the blitter runs. `msg_content_overlays` passes the pane rect as clip (with a 1-row bottom margin to avoid input-box overlap); fully-visible fast path (whole visual) is unchanged.
- Save media to disk: `s` on a media message opens a `SaveAs` modal pre-filled with the original filename (from a new `MessageInfo.file_name`, extracted in `content_parse.odin` for document/video/audio/voice/video-note/animation); not-yet-downloaded files open the existing Download modal first. The name prompt is a text-entry modal (`Modal.name_buffer`/`name_cursor`, Edit/Move keys, caret `▎` shown in `build_modal`). Enter copies the file from TDLib's cache into the current working directory via `os.copy_file` (`save_message_file` in `subprocess.odin`), with `default_save_name`/`save_ext_for_media` generating `download_<chat>_<msg>.<ext>` fallbacks.
- **Modal/mode-aware key system** (replaced the one big `handle_key` switch): every keypress is normalized in `keys.odin` into a canonical `KeyChord{key, mods}` (`canonicalize_key`: strips NUMLOCK/CAPSLOCK; uppercase ASCII implies SHIFT unless Ctrl held; legacy control chars 0x01..0x1a fold into Ctrl+letter, but BS(8)/Tab(9)/LF(10)/CR(13) keep plain identity). `keymap.odin` defines `Mode` (Normal/Insert/Search/ChatSearch/Modal/SaveAs/ProcsPanel/AuthPrompt), per-`FocusPane` Normal tables plus overlay tables, and `active_mode(app)` resolves the active table by overlay precedence: Modal → Search → ChatSearch → ProcsPanel → AuthPrompt (only during Enter* auth steps) → Insert (focus==Messages && is_typing) → Normal. `keybinds` live on `App` (`default_keybinds()`); bindings are exact-match chords → `Action` enum values (pure data, no modifier wildcarding — `i`, `S-i`, `C-i` are three different keys). New `handle_key` (keymap.odin) filters `.Release`, canonicalizes, looks up, and either dispatches to `dispatch_action` (actions.odin, a `#partial switch` over the ~70-action catalog) or routes printable text via `handle_unbound` into the focused field (input box / modal name / search / chat-search query). `insertable()` blocks Ctrl/Super/Hyper/Meta from ever inserting text. All old per-pane key handlers (`update_auth`, `update_chat_list`, `update_messages`, `handle_modal_key`, `handle_search_key`, `handle_chat_search_key`, `handle_procs_panel_key`, `input_box_process_key`, old `handle_key`) deleted; their bodies live on as `Action` cases. User-config basket: remapping = swapping `[]Binding` tables, no dispatch changes needed.
- **Busy diagnostics screen (`src/busy.odin`)**: compile-time gated by `DIAGNOSTICS :: #config(DIAGNOSTICS, true)` (build with `-define:DIAGNOSTICS=false` to no-op instrumentation/panel; busy tests are skipped under that config). With it enabled, press `b` from Chats/Messages/Auth-normal (or launch with `--busy` / `--busy-screen` / `-b`) to open a live overlay showing what StoGram is doing and what has been slow. Instrumentation is bounded (fixed arrays / top-K; labels cloned only for retained entries): `App.busy` holds per-phase last/avg/max/count (`wait`, `prepare`, `handle`, `draw.build/solve/emit/raster`, `present`, `busy total`), a 120-entry iteration ring (`Iter_Sample`), top-24 slowest ops, 192 per-op aggregate stats, last-op readout, and live state counters. `main.app_loop` times each message and `draw()` returns per-phase timings; the panel refreshes at 100ms only while open/unpaused (`next_poll_ms`), keys `j/k`/arrows, `PgUp/PgDn`/`C-b/C-f`, `g/G`/Home/End, `Space/p`, `r`, `b`/`q`/`Esc`. Modal/slow spans ≥16ms highlighted.

### In Progress
- **Approach C — threaded readers feeding a unified channel** (idle CPU / memory fix): done in `src/event_loop.odin` — three background readers (TDLib, keys, timer) feed one channel; main loop blocks on `chan.recv` with `free_all(context.temp_allocator)` at prepare. Verified idle = 0 CPU ticks, flat RSS (~4.2MB); tests/CI now run via flake checks (105 main + 39 layout tests).
- **Lua configuration**: embedded via Odin's vendored `vendor:lua/5.4` static binding; no external Lua package needed (`flake.nix` uses `-fuse-ld=gold` for Nix's linker wrapper, `build.py` passes `-L/` for GNU ld). Remaining config work: theme color overrides, transactional runtime reload with prior-config snapshot, `:set`/`:source` commands, autocmds/commands, sandboxing, and richer Lua option proxy (`st.opt.foo`).

### Blocked
- (none)

## Next Steps
1. More content types (photo, voice captions)
2. Vim-like modes on top of the mode system (add Visual/Command as new `Mode` values + tables)
3. Animated sticker formats (TGS Lottie, WebM)
4. User-configurable keybindings (swap `[]Binding` tables from a config file — pure data, no dispatch changes)
