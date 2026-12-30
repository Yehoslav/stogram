package main

import "core:fmt"
import "core:testing"

when DIAGNOSTICS {

@(test)
busy_phase_stats_record_and_pause :: proc(t: ^testing.T) {
	app: App
	busy_init(&app)
	defer busy_destroy(&app)

	diag_record_phase(&app, .Handle, 2.0)
	diag_record_phase(&app, .Handle, 6.0)
	st := app.busy.phases[int(Phase.Handle)]
	testing.expect(t, st.count == 2, "two samples counted")
	testing.expect(t, st.last_ms == 6.0, "last is updated")
	testing.expect(t, st.total_ms == 8.0, "total accumulates")
	testing.expect(t, st.max_ms == 6.0, "max is tracked")

	app.busy.paused = true
	diag_record_phase(&app, .Handle, 100.0)
	testing.expect(t, app.busy.phases[int(Phase.Handle)].count == 2, "paused ignores samples")
	testing.expect(t, app.busy.phases[int(Phase.Handle)].max_ms == 6.0, "paused keeps max")
}

@(test)
busy_op_stats_aggregate :: proc(t: ^testing.T) {
	app: App
	busy_init(&app)
	defer busy_destroy(&app)

	diag_record_op(&app, "updateNewMessage", 5.0)
	diag_record_op(&app, "updateNewMessage", 2.0)
	diag_record_op(&app, "act OpenChat", 1.5)

	testing.expect(t, app.busy.op_count == 2, "two distinct operations tracked")
	found := false
	for i in 0 ..< app.busy.op_count {
		st := app.busy.op_stats[i]
		if st.name == "updateNewMessage" {
			found = true
			testing.expect(t, st.count == 2, "count aggregates")
			testing.expect(t, st.total_ms == 7.0, "total aggregates")
			testing.expect(t, st.max_ms == 5.0, "max aggregates")
			testing.expect(t, st.last_ms == 2.0, "last updates")
		}
	}
	testing.expect(t, found, "stat entry exists")
	testing.expect(t, app.busy.slow_count == 3, "all ops kept in slow list while not full")
}

@(test)
busy_slow_ops_keep_top_k :: proc(t: ^testing.T) {
	app: App
	busy_init(&app)
	defer busy_destroy(&app)

	for i in 0 ..< DIAG_MAX_SLOW_OPS {
		diag_record_op(&app, fmt.tprintf("op%d", i), f64(i))
	}
	testing.expect(t, app.busy.slow_count == DIAG_MAX_SLOW_OPS, "slow list fills to cap")

	// Larger than the current minimum (0) -> replaces it.
	diag_record_op(&app, "big", 1000.0)
	// Smaller than every retained entry -> ignored.
	diag_record_op(&app, "tiny", 0.01)

	testing.expect(t, app.busy.slow_count == DIAG_MAX_SLOW_OPS, "cap stays fixed")
	has_big := false
	has_tiny := false
	has_zero := false
	for i in 0 ..< app.busy.slow_count {
		switch app.busy.slow_ops[i].name {
		case "big":
			has_big = true
		case "tiny":
			has_tiny = true
		case "op0":
			has_zero = true
		}
	}
	testing.expect(t, has_big, "slowest op is retained")
	testing.expect(t, !has_tiny, "too-fast op is not retained")
	testing.expect(t, !has_zero, "previous minimum was evicted")
}

@(test)
busy_sample_ring_wraps :: proc(t: ^testing.T) {
	app: App
	busy_init(&app)
	defer busy_destroy(&app)

	total := DIAG_MAX_ITER_SAMPLES + 5
	for i in 0 ..< total {
		diag_push_sample(&app, Iter_Sample{busy_ms = f64(i + 1)})
	}
	testing.expect(t, app.busy.sample_count == DIAG_MAX_ITER_SAMPLES, "ring capped")
	testing.expect(t, app.busy.iterations == u64(total), "iteration counter keeps growing")
	testing.expect(t, diag_sample_at(&app.busy, 0).busy_ms == f64(total), "newest sample first")
	testing.expect(
		t,
		diag_sample_at(&app.busy, DIAG_MAX_ITER_SAMPLES - 1).busy_ms == 6.0,
		"oldest retained sample is 6",
	)
	testing.expect(
		t,
		diag_sample_at(&app.busy, 0).seq == u64(total),
		"sample stores iteration number",
	)
}

@(test)
busy_reset_clears_state :: proc(t: ^testing.T) {
	app: App
	busy_init(&app)
	defer busy_destroy(&app)

	app.busy.open = true
	app.busy.paused = true
	diag_record_op(&app, "op", 1.0)
	app.busy.paused = false
	diag_record_phase(&app, .Build, 2.0)
	diag_push_sample(&app, Iter_Sample{busy_ms = 3.0})

	busy_reset_stats(&app)
	testing.expect(t, app.busy.open, "reset keeps panel open")
	testing.expect(t, !app.busy.paused, "reset unpauses")
	testing.expect(t, app.busy.iterations == 0, "iterations reset")
	testing.expect(t, app.busy.sample_count == 0, "samples reset")
	testing.expect(t, app.busy.op_count == 0, "op stats reset")
	testing.expect(t, app.busy.slow_count == 0, "slow ops reset")
	testing.expect(t, app.busy.phases[int(Phase.Build)].count == 0, "phases reset")
	testing.expect(t, app.busy.scroll == 0, "scroll reset")
}

@(test)
busy_poll_cadence :: proc(t: ^testing.T) {
	app: App
	testing.expect(t, next_poll_ms(&app) <= 0, "idle by default")

	app.busy.open = true
	testing.expect(t, next_poll_ms(&app) == BUSY_REFRESH_MS, "live panel refreshes")

	app.busy.paused = true
	testing.expect(t, next_poll_ms(&app) <= 0, "paused panel does not wake")
	app.busy.paused = false

	app.editor.waiting = true
	testing.expect(t, next_poll_ms(&app) == 50, "editor poll cadence still wins")
}

}
