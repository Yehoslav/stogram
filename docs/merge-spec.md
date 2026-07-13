# merge_messages specification

## Purpose

Given a chat's currently loaded messages (with optional placeholder markers for gaps),
and a batch of new messages from a TDLib response, update the chat's messages array
to include the new messages and correct placeholder boundaries.

## Inputs

- `ci: ^ChatInfo` — the chat state. `ci.messages` is `[dynamic]MessageInfo`.
  Messages are sorted newest-first (descending by `id`).
- `new_messages: []MessageInfo` — batch of new messages, sorted newest-first.
- `mode: HistoryMode` — the type of request that produced these messages.
- `boundary_id: i64` — the message ID that triggered this request (the `.End` or `.Start` anchor).
- `target_id: i64` — for `AroundReply`, the reply target message ID.

## Outputs (side effects on ci)

- `ci.messages` is updated with new messages inserted in sorted order (dedup by id).
- Placeholder boundaries are updated to reflect the new state of gaps.
- `ci.loaded_all` may be set to `true` if history is exhausted.
- `ci.msg_cursor_id` is restored or set to a reasonable default.
- `ci.loaded` is set to `true`.

## Types

```odin
Placeholder :: struct {
    older_id: i64,   // anchor: the real message ID this placeholder points to
    position: enum { End, Start },
}

Placeholder semantics:
    .End:   "there are older messages beyond this point"
            Clicking loads messages with ID < older_id (offset >= 0)
    .Start: "there are newer messages beyond this point"
            Clicking loads messages with ID > older_id (offset < 0)
```

## Placeholder invariants

1. Every placeholder's `older_id` must match a real message in `ci.messages`.
2. A placeholder's synthetic `MessageInfo.id` is only for list navigation. It
   must not participate in message deduplication or chronological ordering.
3. No two `.End` placeholders may be adjacent (no `End End`).
4. No two `.Start` placeholders may be adjacent (no `Start Start`).
5. Between two loaded ranges there must be exactly `.End` then `.Start` (upper bottom, lower top).
6. The youngest loaded range has no `.Start` before it (there might be newer messages but we haven't confirmed).
7. The oldest loaded range has an `.End` at its bottom if `!loaded_all`.

## Mode behavior

### .Initial

Load the newest messages. Always creates an `.End` at the bottom.

```
Before: []
After:  [new_msgs..., .End(oldest_new_msg_id)]
```

### .Older

Load messages older than the current oldest. Messages are inserted at the end (or middle if there's a gap).

**Gap crossing detection (critical):**
After inserting new messages, compare the last new message's ID with the `start_anchor` (the `.Start` placeholder's `older_id` that was present before the merge).

- If `last_new_id < start_anchor`: the loaded range has **crossed** into the lower range. The gap is fully filled. Do NOT re-add the intermediate `.End` or `.Start`.
- If `last_new_id >= start_anchor`: the gap **remains**. Preserve both the intermediate `.End` at the new upper range's bottom and the `.Start` at the lower range's top.

```
Before: [upper_msgs..., .End(upper_bottom), .Start(lower_top), lower_msgs..., .End(bottom)]
After (gap not crossed, last_new_id >= start_anchor):
  [upper_msgs..., new_msgs..., .End(new_upper_bottom), .Start(lower_top), lower_msgs..., .End(bottom)]
After (gap crossed, last_new_id < start_anchor):
  [upper_msgs..., lower_msgs..., .End(bottom)]
```

If `max_idx < 0` (no genuinely new messages inserted after dedup):
- Set `ci.loaded_all = true`
- If the request was made at an `.End` immediately followed by a `.Start`,
  remove both markers: the empty response closes that gap.
- Otherwise preserve an existing `.Start`.

### .Newer

Load messages newer than the current newest. Messages are inserted at the front.

```
Before: [.Start(upper_top), upper_msgs..., .End(bottom)]
After (more exist, len(new_msgs) >= 50):
  [new_msgs..., .Start(new_upper_top), upper_msgs..., .End(bottom)]
After (exhausted, len(new_msgs) < 50):
  [new_msgs..., upper_msgs..., .End(bottom)]  // .Start not re-added
```

### .AroundReply

Load messages centered around a reply target. Creates two new gap boundaries around the new range.

```
Before: [upper_msgs..., .End(upper_bottom), lower_msgs..., .End(bottom)]
After:
  [upper_msgs..., .End(upper_bottom), .Start(reply_range_top),
   new_msgs..., .End(reply_range_bottom), lower_msgs..., .End(bottom)]
```

### .ReplyPrefetch

Same behavior as `.AroundReply` for boundary creation. The only difference is cursor handling (not relevant to merge logic).

## Placeholder insertion rules (all modes)

Before any modification, record `had_start`, `start_anchor`, `had_end` from existing placeholders.

Insert new messages first (no placeholder removal yet). Then:

1. `sort_insert` compares and deduplicates only real messages. It inserts a
   new message immediately after the nearest newer real message, before any
   placeholder belonging to the next range.
2. Compute `min_idx`, `max_idx` = indices of first and last genuinely new messages.
3. Remove placeholders within `[min_idx - 1, max_idx + 1]` (the affected span plus edges).
4. Run mode-specific boundary logic.
5. Each insertion function checks for existing matching placeholder before adding:
   - `append_end_placeholder`: skip if last item is already `.End`.
   - `insert_start_placeholder`: skip if `.Start` with same `older_id` already exists.
   - `inject_end_after(ci, idx)`: skip if `.End` with anchor `ci.messages[idx].id` already at `idx + 1`.
   - `insert_start_before_anchor(ci, anchor)`: skip if `.Start` with `older_id == anchor` already exists.
6. If `ci.loaded_all` becomes true, remove ALL `.End` placeholders (history exhausted, no more loading possible in that direction).
7. Restore cursor (by cursor_id, then target_id for AroundReply, then first message as fallback).
8. Set `ci.loaded = true`.

## Example sequences

### Example 1: Short response preserves .End

```
1. Initial(ids=[102,101])
   → [102,101, .End(101)], ph=1, loaded_all=false

2. Older(ids=[100,99,98], boundary=101)
   last_new_id=98, no start_anchor
   → [102,101,100,99,98, .End(98)], ph=1, loaded_all=false
   (short: 3 < 50, but NOT exhausted — .End stays)
```

### Example 2: Gap between two ranges with partial fill

```
1. Initial(ids=[105,104,103,102,101])
   → [105,104,103,102,101, .End(101)], ph=1

2. AroundReply(ids=[55..45], target=50)
   → [105..101, .End(101), .Start(55), 55..45, .End(45)], ph=3
   (gap: IDs 100..56 missing)

3. Older(ids=[100,99,98], boundary=101)
   last_new_id=98, start_anchor=55, 98>=55 → gap NOT crossed
   → [105..101, 100,99,98, .End(98), .Start(55), 55..45, .End(45)], ph=3
   (gap partially filled, both boundaries preserved)

4. Older(ids=[97,96,..,56], boundary=98)
   last_new_id=56, start_anchor=55, 56>=55 → gap NOT crossed
   → same structure, .End(56), .Start(55), ph=3
   (gap content fully loaded but not crossed)

5. Older(ids=[], boundary=56) — empty response
   max_idx<0 → loaded_all=true
   → [105..101, 100..56, 55..45], ph=0
   (stale .End cleared)
```

### Example 3: Multiple consecutive AroundReply

```
1. Initial(ids=[100,99,98,97,96])
   → [100..96, .End(96)], ph=1

2. AroundReply(ids=[80..70], target=75)
   → [100..96, .End(96), .Start(80), 80..70, .End(70)], ph=3
   (gap 1: IDs 95..81)

3. AroundReply(ids=[60..50], target=55)
   → [100..96, .End(96), .Start(80), 80..70, .End(70), .Start(60), 60..50, .End(50)], ph=5
   (gap 2: IDs 69..61)
   (note: merge 2 preserved gap 1's boundaries because they're outside the insertion range)
```

## Gotchas

- Telegram message IDs are not consecutive. Gap detection uses ID comparison, not index adjacency.
- The `remove_placeholders` function from the original code is NOT used. Only placeholders within the insertion span are removed.
- Placeholder `id` values are synthetic navigation values. Always use
  `Placeholder.older_id` for the TDLib request anchor.
- `max_idx` is NOT updated after mode-specific insertions. The mode logic operates on the existing `max_idx` from `new_idxs`.
