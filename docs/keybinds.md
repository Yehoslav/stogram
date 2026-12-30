# Default keybindings

Bindings are canonical key chords: one or more strokes (`g g`, `d m`, `p y`)
resolved against the active mode's table plus the shared scroll bindings.
Bindings are pure data in `src/keymap.odin`; behavior lives in
`src/actions.odin` and `src/navigation.odin`.

## Shared scroll-view keys

Available in the chat list, messages, procs/topics/busy panels:

| Key | Action |
| --- | --- |
| `j` / `↓` | Scroll/select down |
| `k` / `↑` | Scroll/select up |
| `PgDn`, `Ctrl+f`, `Ctrl+d` | Page down |
| `PgUp`, `Ctrl+b`, `Ctrl+u` | Page up |
| `g g`, `Home` | First/top item |
| `G`, `End` | Last/bottom item |

## Chat list

| Key | Action |
| --- | --- |
| `l` / `→` / `Enter` | Open chat |
| `Tab` | Switch focus to messages |
| `/` | Chat-name search |
| `n` / `N` | Next / previous search match |
| `[` / `]` | Previous / next folder |
| `t` | Toggle topics panel |
| `P` | Open subprocess panel |
| `M` | Open marks registry |
| `b` | Open busy diagnostics |
| `?` | Open keybind help |
| `q` | Quit |

## Messages

| Key | Action |
| --- | --- |
| `Tab` | Switch focus to chat list |
| `h` / `←` | Focus chat list |
| `i` / `I` | Compose new message / compose in external editor |
| `r` / `R` | Reply / reply in external editor |
| `c` / `C` | Change (edit) message / change in external editor |
| `s` | Save media (bulk download/save when multiple messages selected) |
| `v` / `V` | Toggle message selection / clear selection |
| `m{a-z}` / `'{a-z}` / `` `{a-z} `` | Set / jump to named message mark |
| `M` | Open marks registry |
| `y` | Yank selected messages (or cursor message) |
| `p y` | Forward yanked messages |
| `o` | Expand/collapse message |
| `Enter` | Open media |
| `u` | Jump to message above first new message |
| `g r` | Jump to replied-to message |
| `g i` | Toggle chat info pane |
| `F` | Toggle autoscroll |
| `d m` | Delete message(s) — then confirm with `y` then `Enter` |
| `Ctrl+r` | Refresh chat info |
| `Alt+a` | Attach files |
| `Ctrl+v` | Paste image |
| `/` | Message search |
| `n` / `N` | Next / previous search match |
| `Ctrl+s` | Save search results |
| `P` | Open subprocess panel |
| `S` | Capture snapshot (capture builds) |
| `[` / `]` | Previous / next folder |
| `t` | Toggle topics panel |
| `b` | Open busy diagnostics |
| `?` | Open keybind help |
| `q` | Quit |

## Compose / edit input

| Key | Action |
| --- | --- |
| `Enter` | Send message / submit |
| `Shift+Enter` | Insert a newline |
| `Esc` | Cancel input |
| `Alt+e` | Edit current input buffer in external editor |
| `Alt+h` | Open keybind help |
| `Ctrl+v` | Paste image |
| `Alt+a` | Attach files |
| `Ctrl+u` / `Ctrl+w` | Delete to line start / previous word |
| `Ctrl+a` / `Ctrl+e` | Line start / end |

## Overlays / panels

- **Procs**: `Esc`/`P` close, `d p` kill selected process, shared scroll keys.
- **Topics**: `Esc`/`t` close, `Enter` select, shared scroll keys.
- **Marks**: `M` opens the mark registry; `j`/`k` select, `Enter` jump,
  `Esc`/`M`/`q` close.
- **Busy**: `Esc`/`b`/`q` close, `Space`/`p` pause, `r` reset, shared scroll keys.
- **Chat search**: `Enter` submit, `Esc` cancel, `j`/`k`/arrows move matches.
- **Keybind help**: `?` opens a scrollable window listing every binding;
  `?`/`Esc`/`q` closes, shared scroll keys navigate.
- **Delete confirmation**: `y` then `Enter` confirms, `n`/`Esc` cancels,
  `t` toggles “Delete for everyone”.
- **Download confirmation**: `y`/`Enter` confirms, `n`/`Esc` cancels.
- **Save As**: text entry; `Enter` save, `Esc` cancel, line-editing keys.

## Safety rules for dangerous actions

- Delete messages: `d m` chord (not `d d` or a single key), then a confirmation
  chord `y` + `Enter`. Bare `Enter` does **not** confirm deletion.
- Forward yanked messages: `p y` chord, not a single key.
- Kill subprocess: `d p` chord, not a single key.
- Clearing selection: `V` (Shift+v), not `Esc`, so leaving normal mode/overlays
  doesn't accidentally drop a selection.
- Marks: `m{letter}` sets an app-wide mark (letters `a-z`); `'{letter}` or
  `` `{letter} `` jumps to that chat/message, loading surrounding history if needed.
- `Ctrl+d` is reserved for generic page-down; it does not delete anything.

## Chord feedback

When a key chord prefix is pending (for example `g` or `d`), a small
kakoune-style popup appears above the bottom-left status area listing the
available continuations and their actions.
