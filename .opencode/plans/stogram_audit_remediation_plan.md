# StoGram audit remediation plan

30 Dec 2026

Source: static audit of `Yehoslav/stogram` at commit `e84c7f4`.

Implementation status (this pass, stopping before Lua):
- Phase 0 verified: baseline tests run; depth overflow and NUL-log-path bugs reproduced by inspection/tests; `MAX_VIEWPORT_SIZE` mismatch resolved.
- Phase 1 done: NUL-terminated log path, dynamic builder/scissor/command/graphic buffers with explicit ownership, cleanup, `DIAGNOSTICS` #config gating, tracked stray files removed. Historical `.opencode/plans/` files retained because they are unique, not duplicates.
- Phase 2 done with one deviation: fixture parity/layout tests were added instead of pre-change golden screenshots (change already in flight); measured timeline cache/groups, per-message revisions, per-chat scroll state, visible-window materialization, and deletion of `sync_msg_scroll`/global anchors are implemented.
- Phase 3 done: O(1) sibling append, integer id hashing, committed benchmark harness with recorded numbers.
- Phase 4 partially done: `dispatch_action` split into four handlers; `draw()` split into build/solve/emit/raster with footer moved before emit. Grouping `App` fields was deferred as invasive churn.
- Phase 5 done: flake checks for both test packages, debug duplicate sibling ID warning, updated `AGENTS.md`/`docs/layout-review.md`.
- Phase 6 not started: explicitly deferred to a separate PR.

## Decisions recorded

| Area | Decision |
| --- | --- |
| Message view | A grouped timeline with a virtualized viewport, not a generic list. Design doc first, as its own phase after the safety fixes |
| Fixed caps | Replace with dynamic buffers. Per-frame scratch may use the temp arena; persistent state stays heap-owned and is freed explicitly |
| Diagnostics | Gate behind `#config`, like `CAPTURE_SESSION`. Decide whether this gates only the panel or all instrumentation, and provide no-op stubs where disabled |
| Stray files | Remove the tracked editor temp file and browser-download sketch. Resolve the historical plans in `.opencode/plans/` before deleting anything; they are not exact duplicates. Leave the vendored `libtdjson` alone |

## Why the fixed caps exist, and why they are being removed

- The original design goal was zero heap allocation per frame. `docs/layout-system-claylike.md` asks for this, and `docs/layout_sketch(1).odin` uses fixed arrays to get it.
- The node tree itself is already dynamic (`Context.nodes` is `[dynamic]UI_Node`). The remaining caps are the builder stack (`MAX_DEPTH=8`), scissor stack (`MAX_SCISSOR=16`), render commands (`MAX_COMMANDS=4096`), and graphic-plane cache (`MAX_GRAPHIC_PLANES=32`).
- The temp allocator is an arena reset once per main-loop iteration in prepare (`main.odin: free_all(context.temp_allocator)`), not inside every `draw()`. Code paths and tests that call `draw()` directly do not get that reset.
- Therefore allocator ownership must be explicit:
  - Builder stack, scissor stack, and command list are frame-scoped and can use the temp arena, or retained heap arrays cleared each frame.
  - `ctx.nodes`, `layout_cache`, and graphic-plane cache entries persist across frames; the graphic cache owns notcurses planes and cloned paths. Those must stay heap-owned and be freed on prune/destroy.
  - "Zero allocation" becomes arena bump allocation for per-frame scratch, not literally zero allocation everywhere.
- Discrepancy: `AGENTS.md` says `MAX_VIEWPORT_SIZE=500`, the code says 300 (`main.odin:42`).
- `MAX_WIN_MSGS :: 300` (`messages.odin:456`) is a single duplicate *value* of `MAX_VIEWPORT_SIZE`, also used as sticker clip height. Decide whether to merge it or fix the clip-height semantics.

## Phases

### Phase 0: Verify

- Run baseline tests for both packages (`src` and `src/tui_layout`) with the same link flags as the build.
- Reproduce the stack overflow bug: note that `begin_box` and `begin_floating` write past `_ctx_stack` without a bounds check; `begin_scroll` only checks. Nest past 8 levels.
- Reproduce the unterminated log path in `set_log_file_path`.
- Reproduce the chat-switch scroll bug (manual, needs the running app). Static suspects: `scroll_anchor_id`, `scroll_anchor_rel`, and `msg_count_prev` live on `App` rather than per chat, and `layout_cache` is looked up with `box_<message_id>` seeds that can collide across chats.
- Measure real group nesting depth in the chat view (currently about 7 levels).
- Resolve the `MAX_VIEWPORT_SIZE` mismatch and the `MAX_WIN_MSGS` sticker-clip usage.
- Verify whether the pinned Odin/nixpkgs toolchain provides a usable Lua binding/library for Phase 6.

### Phase 1: Safety fixes

Behavioral fixes get regression tests where feasible; cleanup and file removal do not need a failing-first test.

1. TDLib log path: pass a NUL-terminated string via `strings.clone_to_cstring` and free it after the call. Extract the conversion into a testable helper if needed.
2. Dynamic buffers: replace the fixed builder stack, scissor stack, command list, and graphic-plane cache. Decide ownership up front as above, put `begin_box`/`begin_floating`/`begin_scroll` depth handling behind one checked mechanism, reset per-frame buffers at frame start, and free persistent buffers on destroy. Removes the overflow crash and silent command/graphic drops.
3. Cleanup: unused `cap` parameter in `event_center_init`, dead `if idx < 0` in `begin_box`, duplicate `MAX_WIN_MSGS`/`MAX_VIEWPORT_SIZE` value and sticker-clip semantics, `footer_status` indentation.
4. Gate the diagnostics panel (`busy.odin`) behind `#config`. Decide whether instrumentation (`diag_*` calls, `App.busy`, keymap/actions/help bindings, `--busy` CLI flag, tests) is also gated or only the UI panel; if all of it, add no-op stubs or `when` guards at every call site.
5. Remove the tracked stray files: `src/tdlib/.request.odin.kak.ErxuEm` and `docs/layout_sketch(1).odin`. For `.opencode/plans/clay-layout-plan.md` (differs from the docs copy, 548 vs 182 lines) and `.opencode/plans/eliminate-render-procs.md` (no docs counterpart), decide whether to archive or delete as historical plans — they are not duplicates.

### Phase 2: Data-driven message viewport (design doc first)

Terminology for the design doc:

- **Timeline**: ordered message entries keyed by stable message ID.
- **Group / run**: a derived contiguous span of entries sharing sender and time proximity; grouping decorations live here, not in per-message adjacency checks during drawing.
- **Block**: the complete heterogeneous visual unit produced by one message and its context (header, reply, gutter, content, media, marks, truncation row).
- **Row**: flattened measurable lines produced when a block is formatted at a given width.
- **Viewport**: computes visible blocks from measurements and materializes only those blocks into the render tree.

Design requirements:

- Block height is a pure function of the message's own fields/revision, width, and immediate neighbor/group context. Every height-affecting asynchronous change (edit, sender/date change, media/thumbnail arrival, expand/collapse, pending update) increments a per-message revision counter; the measurement cache keys on that revision plus width and neighbor flags, never on message ID/width alone.
- Height invalidation for structural changes (insert/delete/update) is local: the changed message and its immediate neighbors are invalidated, because only their group-start/end/connector decorations can change. If a grouping rule cannot be expressed with immediate-neighbor dependencies, simplify the grouping rule before building the measurement cache. Prefix sums/offset indices are maintained separately so one height change updates offsets without invalidating unrelated measurements.
- Derived groups are computed in the model, not reconstructed from adjacency checks during drawing. The timeline model owns measurements; the solver consumes measured spans for visible blocks instead of discovering heights from previous-frame rects. No reads of previous-frame rects.
- Scroll state becomes plain per-chat data: bottom-pinned/autoscroll mode, anchor block ID + row offset, cursor-reveal state, and missing/evicted-anchor fallback. Move `scroll_anchor_id`, `scroll_anchor_rel`, and `msg_count_prev` off `App` into per-chat/model state and reset layout-dependent state on chat switch. This should address the stale-cache/seed-collision chat-switch bug.
- Keep block and group identity first-class so selection/cursor can later grow to group-level and user-level scopes. Do not hard-code a flat message cursor that precludes nested selection; multi-level selection itself can land later.

Staged migration (no big-bang rewrite):

1. Capture deterministic golden renders from the current code for fixed fixtures: a long chat, grouped senders, a media message, and a message near the viewport edge. The capture must snapshot layout/display output deterministically (not rely on live time/terminal state) so each later stage can be diffed against it.
2. Introduce the measurement cache and derived groups behind the existing builder, with no change to what is drawn. Golden renders must be unchanged.
3. Switch windowing to the computed visible blocks. Diff against the golden renders again.
4. Delete the old scroll-anchoring code (`sync_msg_scroll`, app-global anchors, old mutation anchoring) and the post-solve `tui.solve` re-entry. Rewrite `build_messages_and_input` as needed.

Pick one scroll mechanism before migration starts:

- Do not keep a live bounded settle loop as a production fallback alongside the data-driven viewport. Prototype/validate direct windowing first; if it is not viable, decide on a different mechanism (for example a bounded settle loop instead of direct windowing) before starting the migration, and do not layer both.
- The final design has a single path for computing scroll offset; if the virtualized viewport works, remove the settle-loop idea entirely.

Existing merge and new-message tests carry over. Add unit tests for pure block measurement, revision-based cache invalidation, immediate-neighbor boundary invalidation, visible-window/offset calculation, missing anchors, chat-switch state reset, and golden-fixture diffs.

### Phase 3: Performance

- Keep a `last_child` index in `UI_Node`/`push_node` so sibling appends are O(1) instead of walking from `first_child`.
- Hash integer message IDs directly instead of formatting strings per frame. Update every lookup using `box_<id>` seeds, including `build_message_content` and `sync_msg_scroll`, so build and lookup agree.
- Commit a reproducible benchmark harness (300 messages, ~330 bytes, 120 columns) before measuring. `docs/layout-review.md` only records historical results; measure before and after in both `-debug` and `-o:speed`, with an explicit acceptance target.
- If the builder O(1)/ID changes are independent of the Phase 2 model, they may land earlier as separate commits; otherwise keep them in Phase 3.

### Phase 4: Structure

- Split `dispatch_action` (~709 lines) into per-group handlers, keeping the `Action` enum.
- Separate `draw()` into update, build, solve, and emit. After Phase 2 removes the post-solve re-solve, define the phase order explicitly; `sync_msg_scroll` and `footer_status` computations need solved, unclipped geometry, so they belong between solve and clip/emit rather than being naively moved.
- Group `App` (~60 fields) incrementally into sub-structs; do this last or as a separate opportunistic pass to limit churn.

### Phase 5: Tests and hygiene

- Add `odin test` checks to the flake for both `src` and `src/tui_layout`, with the same notcurses/tdjson link flags as the package build. This is the first real CI.
- In debug builds, detect duplicate sibling IDs and report them. Decide the gate (`#config` defaulting to `ODIN_DEBUG` vs always in test): `flake.nix` currently builds with `-debug`, which also enables the tracking allocator/leak report, so decide whether the shipped package should remain a debug build and ensure detection overhead does not ship unintentionally.
- Fix `AGENTS.md`: stale dispatch notes, `MAX_VIEWPORT_SIZE`, moved/removed file paths, outdated "In Progress" notes.

### Phase 6: Lua groundwork

Split this into two pieces with separate design docs/exit criteria:

- **6a — Config/keymap data (no Lua):** make keymaps dynamic data built at startup with defined string ownership and precedence/conflict resolution; add the action name table and chord-string parser producing the existing `KeyChord`/`KeyStroke` representation; generate the help screen from the live keymap, replacing the hand-written `action_description` switch; map a validated theme table onto `UI_Theme`; define config file location/discovery and reload semantics.
- **6b — Lua integration:** after verifying binding/library availability, embed Lua behind a build flag and update both `flake.nix` and `build.py` link/build flags; test both build configurations. Use `pcall` and never let Lua errors unwind through Odin frames; show config errors as notifications. Define the Lua API surface, sandbox/lifetime rules, and limits before implementation.

Layout control from Lua becomes possible once the message viewport's scroll state is plain data.

## Git

- One commit per phase, each reviewable on its own.
- Commit messages end with the required `Co-Authored-By` and `Claude-Session` lines.
- PR descriptions end with the Claude Code footer.
- Pushing needs either push access to `Yehoslav/stogram` (attach with push rights), or you pushing the branch yourself.

## Open items

- Phase 0 has not been run. The findings in the audit are static until then.
- The `set_log_file_path` and chat-switch items are suspected bugs, not confirmed; the chat-switch suspects above are static hints only.
- Allocator/ownership choices for the new dynamic buffers must be settled before Phase 1 implementation.
- Phase 6 assumptions are unverified: Lua binding/library availability, config discovery/runtime semantics, and the scope of the dynamic keymap refactor.
- Multi-level selection (group/user scopes) is a future feature; Phase 2 only needs to keep its identity model compatible.
