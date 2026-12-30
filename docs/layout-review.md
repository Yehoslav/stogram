# Layout review: text wrap and line-count dependent UI

Review of `src/tui_layout` and its use in `src/messages.odin`, at `cf630b8`.
Every finding below is covered by a failing-first regression test when it was
fixed; the tests live in `src/tui_layout/*_test.odin` and
`src/input_box_test.odin`.

## The chicken-and-egg problem

Wrapping needs the container width, and the height of everything else needs
the wrapped line count. That is a cycle only if width and height are solved
together. They do not have to be: in this solver no width depends on a height
or on content (`Content` and `Fit_Text` take the parent's width), so the
order

1. resolve every width, top-down
2. wrap text at its resolved width
3. resolve heights, bottom-up then top-down

has no cycle. `solve()` already ran in this order, which is the same order
Clay uses. So the architecture was right for wrapping; what was broken was the
wrapper itself and two things around it.

The part that cannot be fixed by pass order is the builder. The tree is built
before `solve()`, so the builder can never know a width or a line count of the
frame it is building. It has only two honest options:

- **declare** the rule and let the solver apply it, or
- **read the previous frame** and accept being one frame late.

The second is what `was_clamped` and `query_rect` do. It works in a UI that
redraws 60 times a second. StoGram draws only when an event arrives, so "one
frame late" means "wrong until the next key press or update".

## Findings and fixes

| # | Problem | Fix |
|---|---------|-----|
| 1 | A word wider than the node (a URL) stayed on one row and the renderer cut the rest. | `wrap.odin`: `wrap_lines` splits such a word at grapheme boundaries. |
| 2 | The `...` row came from `was_clamped`, one frame late. A long message showed 5 rows and no hint until the next redraw. | `elastic_max(max_h = 5, clamp_h = 4)` plus `Box_Options.show_if_clamped`: the solver decides right after wrapping. `was_clamped` is gone. |
| 3 | An input taller than its 3-row viewport lost one row per scrolled row and was blank at the bottom. | An `Elastic` child of a scroll container keeps its content height. |
| 4 | Input text was drawn word-wrapped, while `input_box.odin` moved the cursor and scrolled by its own character wrap. | One wrapper: the solver uses `wrap_input_lines`, and `input_wrap` converts those same rows. |
| 5 | The solver found the input cursor row by wrapping the text before the cursor a second time; `input_cursor_to_display` reported a cursor right before a newline on the last row. | Both look the cursor up in the rows that are drawn. |
| 6 | `clip_offsets` was `[4096]int` indexed by node, read without a bounds guard; a visible text node past 4096 panicked. | The offset is a field of the node. |
| 7 | `clamp_h` and `show_if_clamped` could disagree under top-down sizing: fixed-height parents ignored `max_h`, and top-down passes set `clamped_h` after visibility had been decided in bottom-up. | One `max_h`/`clamp_h` limit; `clamped_h` means content exceeded `max_h`, set only in bottom-up; top-down only caps the allocated height. |
| 8 | `hidden` and `clamped_h` were sticky across repeated `solve()` passes, and floating auto-fit resolved at root width before resolving again at `float_w`. | `solve()` resets derived state per pass; floating auto-fit resolves once at its own width. |

`wrap_lines` returns rows as byte ranges into the source string. Each row has
`start`/`end` (what is drawn) and `next` (where the following row starts), and
the `[start, next)` ranges tile the text. That is what makes cursor lookup a
table lookup instead of a second wrap.

Solve time for 300 messages of ~330 bytes at 120 columns, best of 30:

| | `-o:speed` | `-debug` |
|---|---|---|
| `cf630b8` | 0.97 ms | 6.0 ms |
| this branch, with a hint box on every message | 0.41 ms | 1.8 ms |
| remediation branch, reproducible harness (300 one-block messages, 120 cols) | 0.32 ms | 2.06 ms |

The remediation baseline is produced by the committed test
`solve_benchmark_300_messages_120_columns` in `src/tui_layout/solver_test.odin`
(run with `-define:ODIN_TEST_NAMES=tui_layout.solve_benchmark_300_messages_120_columns`);
it measures solve only, best of 30. Record both debug and speed numbers when
changing the solver or builder.

## How to add the next line-count dependent thing

Do not ask the layout a question from the builder. Add the rule to the node:

```odin
body := tui.text(&ui, "content", tui.elastic_max(max_h = 5, clamp_h = 4), txt)
if tui.begin_box(&ui, "more", .Horizontal, tui.fixed_h(1),
                 opts = {show_if_clamped = body}) {
	tui.text(&ui, "hint", tui.fill(), "press o to read more")
}
```

The box is always built; the solver gives it zero rows when the text was not
cut. If a new case needs another condition (for example "more than N rows"
without cutting), add it next to `show_if_clamped` in `resolve_heights_bottom_up`:
the wrapped rows of every earlier node are known there.

One limit: a hidden box still takes its width in a horizontal group, because
widths are final before any text is wrapped. Use it for rows of a vertical
group.

## What is left (not done here)

In order of value:

1. **Scroll keeping still reads the previous frame.** `build_message_content`
   picks the offset from `query_rect`, then `sync_msg_scroll` corrects it and
   calls `solve()` up to two more times. "Keep this child visible" and "keep
   this child at this row" are rules the solver can apply in `resolve_scroll`
   (`scroll_focus_id` is a start, nothing sets it yet). That would make it
   one solve per frame and remove the mutation/anchor special cases.
2. **The input scroll is computed outside the layout**, from widths the app
   re-derives by hand: `input_text_w` and `insert_pasted_text` hard-code the
   25 and 30 column panes. The solver already knows the cursor row; letting
   it keep that row visible removes the duplicated numbers.
3. **Dead width plumbing in `messages.odin`.** `content_w` (the 100-column
   cap) is computed from last frame's rects and passed to `build_message`,
   which never reads it, so message text is no longer capped at 100 columns.
   If the cap is wanted it is `elastic_max(max_w = 100, ...)`.
4. **If a rule cannot be declared**, rebuild the frame instead of showing a
   stale one: build, solve, and if a value the builder read has changed,
   build and solve again (egui does this with `request_discard`). It needs a
   build pass without side effects; today the build updates `msg_scroll`,
   `msg_count_prev` and the scroll anchor.
5. **Package globals.** The builder stack and the command list are globals,
   so only one `Context` can be used at a time and tests need a lock
   (`frame_lock` in `solver_test.odin`). They belong in `Context`.
6. **Every frame builds and wraps all loaded messages**, though only a
   screenful is visible. At 0.4 ms this is fine; if it stops being fine,
   cache row heights per (message, width) and build only the visible window.

## Not verified

The app itself was not run (it needs a Telegram login). The checks are the
unit tests, a build of the whole app, and `ltest`. The message row in
`show_if_clamped_reveals_hint_in_the_same_frame` copies the node structure of
`build_message`, but it is a copy.
