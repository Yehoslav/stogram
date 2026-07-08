# StoGram — Project Plan

## Architecture

```
src/
  main.odin          — Entry point, app loop, auth flow, UI drawing
  notcurses/
    bindings.odin    — Raw C FFI to libnotcurses
    lib.odin         — Idiomatic Odin wrappers
  tdlib/
    bindings.odin    — Raw C FFI to libtdjson
    client.odin      — Client struct (create/send/receive/destroy)
    types.odin       — JSON helpers, enums for auth/connection/update types
    request.odin     — Request builders (setTdlibParameters, getChats, etc.)
    dispatch.odin    — (future) Generated @type dispatchers
    gen/             — (future) Generated type structs + unmarshalers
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

### Notcurses Key Events
- Notcurses separates key events into: `Press`, `Release`, `Repeat`, `Unknown`.
- Always filter `Release` events: `if ni.evtype == .Release { return }`. Otherwise each keypress produces duplicate characters.
- Special key codes: `NCKEY_BACKSPACE=1115008`, `NCKEY_DEL=1115007`, `NCKEY_ENTER=1115121`. ASCII 8/127/10/13 also work on most terminals.

## Relevant Files
- `/src/main.odin` — Entry point, auth flow, UI drawing loop, logger setup, API credentials
- `/src/notcurses/bindings.odin` — Raw C FFI to libnotcurses
- `/src/notcurses/lib.odin` — Idiomatic wrappers, `EventType` enum, empty-string guards
- `/src/tdlib/bindings.odin` — Raw C FFI to libtdjson
- `/src/tdlib/client.odin` — Synchronous TDLib client, `send()`/`execute()` accept `any`, use `strings.clone_to_cstring()`
- `/src/tdlib/types.odin` — JSON helpers, auth/connection/update enums, error detection
- `/src/tdlib/request.odin` — Typed struct request builders
- `/AGENTS.md` — This file

## Future Work

- Chat list pane (left panel, keyboard navigation)
- Message view pane (right panel)
- Vim-like key modes (normal, insert, visual, command)
- External tool integration (spawn $TERMINAL for editors)
- Lua/Umka configuration (post-prototype)
