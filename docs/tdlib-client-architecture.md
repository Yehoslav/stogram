In a TUI client, you don't need to implement database interval tracking or gap-merging logic—**TDLib handles that storage layer entirely**. Your client's job is **State Synchronization**: maintaining an in-memory sliding window buffer (`Viewport`) driven by an asynchronous event loop.

---

### High-Level Architecture

```
┌────────────────────────────────────────────────────────┐
│               TDLib C Engine (Process)                 │
│   (Manages MTProto, SQLite DB, and Gap Interval Map)   │
└──────────────────────────┬─────────────────────────────┘
                           │ Async C Channels / JSON API
                           ▼
┌────────────────────────────────────────────────────────┐
│             Odin Async Event Receiver Loop             │
│    (Pulls updates: TdApi.UpdateChatHistory, etc.)      │
└──────────────────────────┬─────────────────────────────┘
                           │ Internal Message Queue
                           ▼
┌────────────────────────────────────────────────────────┐
│                 Client State Manager                   │
│  • Manages [dynamic]Message buffer                     │
│  • Performs negative-offset requests for jumps         │
│  • Handles slice re-sorting and boundary checks        │
└──────────────────────────┬─────────────────────────────┘
                           │ Re-render Signal
                           ▼
┌────────────────────────────────────────────────────────┐
│                   TUI Render Engine                    │
│      (Translates Message Buffer -> Terminal Lines)     │
└────────────────────────────────────────────────────────┘

```

---

### Data Model Structure (Odin Logic)

To manage this cleanly in Odin, separate your **raw cache/buffer** from the **active window view**:

```odin
// Assisted-By: Gemini 2.5
package client_state

Message_ID :: distinct i64

Message :: struct {
    id:        Message_ID,
    sender_id: i64,
    text:      string,
    timestamp: i32,
}

// Active UI window state for a chat buffer
Chat_Viewport :: struct {
    chat_id:          i64,
    messages:         [dynamic]Message, // Currently active slice rendered on screen
    anchor_msg_id:    Message_ID,       // Target message during a jump/reply click
    is_loading:       bool,             // Prevents duplicate network requests
    top_reached:      bool,             // Set true if TDLib returns 0 older msgs
    bottom_reached:   bool,             // Set true if sitting at latest chat live message
}

// Triggers a centered jump request to TDLib
request_centered_slice :: proc(vp: ^Chat_Viewport, target_id: Message_ID) {
    vp.is_loading = true
    vp.anchor_msg_id = target_id
    
    // TDLib Call: target_id, offset = -15 (get 15 newer), limit = 30 (total)
    tdlib_get_chat_history(vp.chat_id, target_id, -15, 30)
}

```

---

### Handling Jump Logic Step-by-Step

1. **1. Trigger Jump & Mark Loading:** User selects reply link or search result.
When the user triggers a jump to `target_id` (e.g., Msg #250), set `vp.is_loading = true`. You can either clear `vp.messages` or freeze render updates so the terminal doesn't flicker while waiting.


2. **2. Request Centered Window:** Dispatches -15 offset request.
Send a `GetChatHistory` request to TDLib with `from_message_id = target_id`, `offset = -15`, and `limit = 30`. This requests 15 messages sent *after* #250, #250 itself, and 14 messages *before* #250.


3. **3. Ingest Slice Update:** Background event loop receives payload.
The main Odin event loop receives `TdApi.Messages` from TDLib. If this batch corresponds to an active jump request, clear the existing `vp.messages` array and overwrite it with this 30-message slice.


4. **4. Position Cursor & Render:** Map buffer index to terminal height.
Find the index of `target_id` inside `vp.messages`. Calculate the terminal line offset so that `target_id` renders directly in the middle of the screen height, then trigger a redraw.


---

### What Happens When Continuous Scrolling Hits a Gap?

1. **User Scrolls Up to Top of Current Slice (`vp.messages[0]`):**
* Client sends `GetChatHistory(from_message_id = vp.messages[0].id, offset = 0, limit = 30)`.


2. **TDLib Returns Next Batch:**
* **If a gap was NOT bridged:** TDLib returns older messages. Prepend them to `vp.messages`.
* **If a gap WAS bridged:** TDLib seamlessly pulls across its internal boundary and returns the connected messages. Your client simply prepends them to `vp.messages`—you treat both cases identically!


3. **Buffer Capping (Memory Safety):**
* If `len(vp.messages)` exceeds a max threshold (e.g., 500 messages), drop items from the *opposite* end of the dynamic array to keep memory and rendering fast in the terminal.

---

### Why TDLib Only Returns 1 Message Initially

TDLib prioritizes UI responsiveness and zero-latency rendering.

When you make your very first `GetChatHistory` call for a chat:

1. **Instant Local Cache Return:** TDLib checks its local SQLite database. If the chat hasn't been loaded in history yet, the database usually only contains **1 message** (the `last_message` object attached to the chat preview).
2. **Non-Blocking Delivery:** Rather than making your client wait on a network request, TDLib immediately returns that single cached message to your callback.
3. **Background Sync:** In the background, TDLib asynchronously triggers an MTProto network request to Telegram's servers to fetch the remaining history chunk.

---

### How Telegram X Handles It: The Paging Accumulator

Telegram X (and all standard TDLib clients) never expects `GetChatHistory` to fulfill a `limit = 30` request in a single call.

Instead, Telegram X’s history loader uses an **asynchronous accumulation state machine**:

1. **Receive Chunk:** When the callback for `GetChatHistory` receives `TdApi.Messages`, it appends those messages to the viewport list.
2. **Check Desired vs. Received:** It compares the number of received messages against the requested limit.
3. **Follow-Up Query:** If `received_count < target_limit` AND `received_count > 0`:
* It updates `from_message_id` to the ID of the **oldest message received so far**.
* It immediately fires a second `GetChatHistory` request.


4. **Cache Hit:** By the time that second request reaches TDLib, the background MTProto network fetch has completed, and TDLib returns the remaining 29 messages from local storage.

---

### Handling This Cleanly in Odin

Since you are handling TDLib callbacks asynchronously in Odin, structure your state machine so that your history fetcher automatically re-triggers until the viewport buffer reaches your desired size or history runs out.

```odin
// Assisted-By: Gemini 2.5
package client_state

import "core:fmt"

Message_ID :: distinct i64

History_Request_State :: struct {
    chat_id:         i64,
    target_count:    int,        // e.g. 30 messages desired
    accumulated:     [dynamic]Message,
    current_from_id: Message_ID, // Moves as batches arrive
    is_active:       bool,
}

// Called when TDLib responds to a GetChatHistory request
on_get_chat_history_response :: proc(req: ^History_Request_State, received_messages: []Message) {
    if !req.is_active do return

    // 1. Append whatever TDLib gave us (even if it's just 1 message)
    for msg in received_messages {
        append(&req.accumulated, msg)
    }

    // 2. Check if we still need more messages
    needed := req.target_count - len(req.accumulated)

    if needed > 0 && len(received_messages) > 0 {
        // TDLib returned fewer messages than requested.
        // Update our anchor to the last (oldest) message received...
        last_msg := received_messages[len(received_messages) - 1]
        req.current_from_id = last_msg.id

        // ...and immediately request the remaining balance.
        // TDLib's background server fetch will have populated the cache by now.
        tdlib_send_get_chat_history(
            chat_id         = req.chat_id,
            from_message_id = req.current_from_id,
            offset          = 0,
            limit           = min(needed, 100),
        )
    } else {
        // Desired size reached OR history exhausted (received_messages == 0)
        req.is_active = false
        commit_history_to_viewport(req.chat_id, req.accumulated)
    }
}

```

> **Key Takeaway:** Treat `GetChatHistory` as a *stream accumulator request* rather than a single database lookup. If you get 1 message back, shift your `from_message_id` anchor to that message's ID and query again.
