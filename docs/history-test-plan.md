# History Loading — Test Plan

## Philosophy

Tests define **narratives** (what SHOULD happen), not reproductions of buggy captured data. The 074107 snapshot provides realistic message IDs; the test scenarios define the expected behavior.

## Test Harness

```
tools/history_test/
  main.odin          — runner, loads scenarios, prints results
  reference.odin     — loads 074107 snapshot, sorted ID index
  mock_tdlib.odin    — generates TDLib responses from reference data
  process.odin       — independent process_event() implementation
  scenarios.odin     — scenario definitions
  check.odin         — assertion helpers
```

Build: `odin build tools/history_test/ -out:history-test`

Fully standalone. No imports from app code.

---

## Scenarios

### Scenario 1: Short Response Doesn't Trigger loaded_all

**Narrative**: TDLib may return fewer messages than requested (local cache partial).  
The app must not set loaded_all based on response size alone.  
Only a response with ZERO new messages proves exhaustion.

Reference = 100 messages (from 074107 subset). Initial returns 20.

| Step | Action | Returns | State after | Assertion |
|------|--------|---------|-------------|-----------|
| 1 | Initial(limit=20) | 20 | 20 msgs + .End | ph=1, loaded_all=F |
| 2 | Older(limit=20) | 20 | 40 msgs + .End | ph=1 |
| 3 | Older(limit=20) | 20 | 60 msgs + .End | ph=1 |
| 4 | Older(limit=20) | **5** (bnd+4) | **64 msgs + .End** | **ph=1, loaded_all=F** |
| 5 | Older(limit=20) | 20 | 84 msgs + .End | ph=1 |
| 6 | Older(limit=20) | 16 | 100 msgs + .End | ph=1 |
| 7 | Older(limit=20) | **1** (empty) | 100 msgs | **loaded_all=T, ph=0** |

Step 4 is the critical test: response has 5 messages (boundary + 4 new), which is fewer than the requested 20, but `.End` MUST remain because new data arrived. Only step 7 (zero net new) proves exhaustion.

### Scenario 2: Reply Jump + Partial Fill

**Narrative**: Jumping to a reply splits the loaded range in two.  
Loading from the upper .End must preserve the .End if the gap isn't fully filled.

Reference = 100 messages. Initial = 20 newest.

| Step | Action | State after |
|------|--------|-------------|
| 1 | Initial(limit=20) | 20 msgs + .End |
| 2 | AroundReply(target=50) | ~41 msgs, .End(upper), .End(mid), .Start(lower) |
| 3 | Older(from=upper_end, limit=15) | ~56 msgs, .End(upper') re-added if gap remains |
| 4..N | Repeat Older until gap closed | Mid .End disappears |
| N+1 | Older to exhaustion | loaded_all=T |

Step 3 assertion: after loading 15 new messages, if the upper range's bottom and the lower range's top are NOT adjacent, `.End` must appear at the new upper boundary and `.Start` must remain on the lower range.

### Scenario 3: Multiple Reply Jumps

**Narrative**: Three loaded islands merge correctly.

| Step | Action | State after |
|------|--------|-------------|
| 1 | Initial(limit=20) | 20 msgs, .End |
| 2 | AroundReply(target=30) | 3-island boundaries |
| 3 | AroundReply(target=70) | 3-island boundaries |
| 4..N | Fill from all boundaries | 1 range, loaded_all=T |

### Scenario 4: Newer Direction Exhaustion

**Narrative**: Loading newer from .Start returns fewer than limit → newer exhausted, older still open.

| Step | Action | State after |
|------|--------|-------------|
| 1 | Initial(limit=20) | 20 msgs + .End |
| 2 | AroundReply(target=bottom_third) | .End(upper), .End(mid), .Start(lower) |
| 3 | Newer(from=start, limit=20, short=5) | .Start NOT re-added (exhausted), .End stays |

---

## Mock TDLib

```
generate_response(ref, from_id, limit, offset) → json.Object
generate_around_reply(ref, target_id, limit) → json.Object
```

**Older (offset >= 0)**: Return up to `limit` messages with `id <= from_id`, newest first.  
Includes `from_id` as first item (matches TDLib).

**Newer (offset < 0)**: Return up to `limit` messages with `id >= from_id`, newest first.  
Does NOT include `from_id` (matches TDLib negative offset).

**Short responses**: If the scenario specifies returning fewer than `limit` messages (e.g., 5 instead of 20), the mock returns `min(limit, available)` but where `available < limit`. This simulates TDLib returning partial cache.

---

## Independent process_event

The test harness implements its own merge logic, mirroring the corrected `load_messages`:

1. Remove all placeholders from state
2. Get new messages from reference via mock
3. Insert sorted descending, deduplicate
4. Apply mode-specific boundaries

| Mode | .End at bottom | .Start at top | Gap .End | Gap .Start |
|------|---------------|--------------|----------|------------|
| Initial | Always | Never | N/A | N/A |
| Older | If max_idx>=0 | If had_start+gap | If had_start+gap | N/A |
| Newer | If had_end | If len>=limit, min_idx>0 | N/A | If had_end+gap |
| AroundReply | If not loaded_all | If min_idx>0 | If min_idx>0 | If min_idx>0 |

---

## Assertions

- **No premature loaded_all**: after each response with 1 < count < limit, `.End` must exist and loaded_all=false
- **Boundary integrity**: every placeholder's `older_id` exists among current messages
- **No consecutive same-type**: no `.End .End` or `.Start .Start` adjacent
- **Full resolution**: all reference messages loaded → loaded_all=T, ph=0
- **Gap fill detection**: after loading from an intermediate boundary, if new messages don't reach the opposite boundary, both boundaries persist
