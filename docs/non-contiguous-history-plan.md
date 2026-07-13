# Non-Contiguous History Loading Plan

## Goals

- Load the latest 50 messages initially.
- Load older or newer history only when the user activates the corresponding boundary.
- Jump to a reply target without loading every message between the current view and the target.
- Keep message ordering, cursor identity, and placeholders stable when responses overlap or arrive late.

## Core Invariants

- Real messages are the source of truth and remain sorted newest-first by message ID.
- Placeholder rows are UI boundary markers, not sortable messages.
- Placeholder IDs must never participate in message ordering.
- Message IDs are not assumed to be consecutive.
- A response is merged according to the request that produced it, never according to the currently active pane.
- The cursor is preserved by message ID, not by array index.
- Duplicate, empty, stale, and overlapping responses are harmless.

## Request Correlation

Every `getChatHistory` request carries an application-generated `@extra` token. TDLib returns the same token on the `messages` result or on an error.

The application keeps pending history metadata keyed by token. Metadata includes:

- chat ID
- loading mode: initial, older, newer, around-reply, or reply prefetch
- boundary or target message ID
- gap ID when the request fills a known gap
- chat generation, used to reject stale responses

History responses are routed by `@extra`. Responses are not matched using global loading flags or `active_idx`.

## Loading Modes

- `Initial`: latest messages, creates the initial older boundary.
- `Older`: fills an `.End` boundary using an older-history offset.
- `Newer`: fills a `.Start` boundary using a newer-history offset.
- `AroundReply`: loads a centered range and merges it into the loaded message set.
- `ReplyPrefetch`: optionally enriches reply data without changing the visible loading state.

Only `Older` requests may update the exhausted-history flag. A short centered response does not prove that the chat has no older messages.

## Gap Handling

The long-term representation is a set of loaded ranges separated by unknown gaps. A gap has two independently actionable boundaries:

- `.Start`: request messages newer than the boundary anchor.
- `.End`: request messages older than the boundary anchor.

Consecutive `.Start` and `.End` rows are valid when both directions of the same unknown gap must remain available. Each boundary has an explicit anchor and gap ID.

For the first implementation, existing `MessageInfo` placeholder rows may remain as a compatibility representation, but all merge operations must remove placeholders before sorting real messages and recreate boundary rows afterward.

## Merge Algorithm

1. Save the cursor message ID and remove or ignore all placeholder rows while merging.
2. Insert returned real messages with duplicate detection and newest-first ordering.
3. Use request metadata to merge the returned range with the relevant existing range.
4. Remove only boundaries filled by this request; do not remove unrelated gaps.
5. Recreate `.Start` and `.End` boundaries where the loaded range still has an unknown side.
6. Restore the cursor by ID, or select the target/boundary message when the previous cursor was a placeholder.

## Async Safety

- Pending requests are tracked per token and can coexist.
- Chat switching does not redirect an old response into the newly active chat.
- Chat resets increment a generation counter; responses from older generations are ignored.
- A pending request for the same gap and direction is not sent twice.
- Errors resolve and remove the matching pending request.

## Implementation Order

1. Add `@extra` support to `GetChatHistory` and request construction.
2. Add application request metadata, token generation, and response routing.
3. Separate initial, older, newer, around-reply, and prefetch handling.
4. Remove the broken initial `.Start` insertion and synthetic-ID sorting behavior.
5. Implement directional boundary activation for keyboard navigation and Enter.
6. Merge centered reply ranges and rebuild affected boundaries.
7. Verify compilation and inspect the diff for unrelated changes.
