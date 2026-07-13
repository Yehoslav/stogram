# History Capture & Test Replay Plan

## Overview

Two components:

1. **`src/capture.odin`** — records every `@extra`-routed TDLib response + the active chat's state before processing. Runs automatically on app launch.

2. **`tools/history_replay/main.odin`** — standalone binary that loads captured sessions. Phase 1: display only. Phase 2: replay + assertion.

---

## 1. Capture — `src/capture.odin`

### Session lifecycle

| Event | Call |
|-------|------|
| App startup (`main()` before `app_loop`) | `start_session()` |
| Each `@extra`-routed response (`handle_update` TODO line) | `capture_frame(app, event)` |
| App shutdown (`main()` defer) | `stop_session()` |

### Globals

```odin
session_dir:     string   // e.g. ".captured/sessions/20260714-120000/"
session_seq:     int      // frame counter, starts at 1
session_started: time.Time
recording:       bool     // true from start_session() to stop_session()
```

### `start_session`

- Creates `.captured/` and `.captured/sessions/` if missing.
- Creates `.captured/sessions/<YYYYMMDD-HHMMSS>/`.
- Writes `meta.json`: `{"started_at": "...", "ended_at": null}`.

### `capture_frame(app, event)`

Called at the TODO point in `handle_update`, before `pending_history` lookup:

```odin
// In handle_update:
if token, ok := tdlib.get_string(obj, "@extra"); ok {
    capture_frame(app, obj)        // ← NEW
    if request, pending := app.pending_history[token]; pending {
        ...
    }
}
```

Guards:
- `if !recording` → return
- `if app.active_idx < 0` → return

Steps:
1. Look up `pending_history[token]` to get request metadata.
2. Build frame JSON object with:
   - `seq`, `captured_at`, `chat_id`
   - `request`: `{"mode": "Initial"|"Older"|..., "boundary_id": ..., "target_id": ...}`
   - `event`: raw TDLib JSON object (as received)
   - `state`: snapshot of active chat (see below)
3. Marshal to JSON, write to `<session_dir>/NNNNNNNN.json`.
4. Increment `session_seq`.

### `build_chat_state(ci) → json.Object`

Serializes only fields relevant to history loading:

```json
{
  "chat_id": 123456789,
  "messages": [
    {"type": "message", "id": 100, "date": 1721000000, "sender_id": 999, "outgoing": true, "content": "Hello", "reply_to_msg_id": 0, "edited": false, "forwarded": false},
    {"type": "placeholder", "older_id": 51, "position": "End"}
  ],
  "msg_cursor_id": 100,
  "msg_scroll": 0,
  "loaded_all": false
}
```

### `stop_session`

- If `session_dir != ""`, rewrite `meta.json` with `ended_at`.
- Clear globals.

---

## 2. Changes to `src/main.odin`

### In `main()` — before `app_loop`:

```odin
start_session()
app_loop(&app)
```

### In `main()` — defer cleanup:

```odin
defer {
    stop_session()
    // ... existing cleanup
}
```

### In `handle_update` — at TODO line:

```odin
// TODO: Capture the events here
capture_frame(app, obj)    // add this
if request, pending := app.pending_history[token]; pending {
```

---

## 3. Test Harness — `tools/history_replay/main.odin`

Standalone binary, own `package main`, no imports from app code.

### Phase 1: Load + Display

- Reads a session directory (passed as CLI arg).
- Lists and sorts `*.json` files (excluding `meta.json`).
- For each frame, deserializes it into local structs:

```odin
Frame :: struct {
    seq:          int,
    chat_id:      i64,
    request:      RequestMeta,
    event:        json.Object,
    state:        ChatState,
}

ChatState :: struct {
    messages:      []CaptureItem,   // union of MessageData | PlaceholderData
    msg_cursor_id: i64,
    msg_scroll:    int,
    loaded_all:    bool,
}

CaptureItem :: union {
    MessageData,
    PlaceholderData,
}
```

- Prints a summary of each frame (seq, mode, message count, cursor, loaded_all).
- Exits with 0 if all frames loaded successfully, 1 on error.

### Phase 2: Replay + Assertion (future)

- Will process each event through history loading logic and verify the resulting state.
- The assertion logic will be test-specific, written per captured scenario.

### Build

```sh
odin build tools/history_replay/ -out:history-replay
```

---

## 4. Build integration (`flake.nix`)

Add a second package:

```nix
packages.history-replay = pkgs.stdenv.mkDerivation {
  pname = "history-replay";
  version = "0.1.0";
  src = ./.;
  nativeBuildInputs = [ pkgs.odin ];
  buildPhase = ''
    odin build tools/history_replay/ -out:history-replay
  '';
  installPhase = ''
    install -Dm755 history-replay $out/bin/history-replay
  '';
};
```

---

## 5. Files changed/created

| File | Action |
|------|--------|
| `src/capture.odin` | **New** — session start, frame capture, stop |
| `src/main.odin` | **Modify** — add `capture_frame` call at TODO, `start_session`/`stop_session` in main |
| `tools/history_replay/main.odin` | **New** — standalone replay binary |
| `flake.nix` | **Modify** — add `history-replay` package (optional) |
