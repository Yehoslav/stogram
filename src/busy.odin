package main

import "core:encoding/json"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"

import tui "tui_layout"

import "tdlib"

// The diagnostics screen and its always-on instrumentation are compile-time
// optional. Build with `-define:DIAGNOSTICS=false` to strip the panel work;
// the call sites remain no-ops.
DIAGNOSTICS :: #config(DIAGNOSTICS, true)

// ── Busy / diagnostics screen ──
//
// Lightweight always-on instrumentation of the main loop. The overlay opened
// with `b` answers two questions:
//   - what is StoGram doing right now (loop phase, idle gap, last iteration)
//   - what has been expensive recently (per-phase peaks, recent iterations,
//     slowest operations, per-operation totals)
//
// All storage is fixed-size / bounded so the screen itself cannot become the
// leak or allocation spike it is meant to expose.

BUSY_REFRESH_MS :: 100 // refresh cadence while the live panel is open
BUSY_RECENT_DISPLAY :: 6 // recent iterations shown in the panel
BUSY_SLOW_DISPLAY :: 8 // slowest operations shown in the panel
BUSY_OPS_DISPLAY :: 8 // op rows shown in each operation table
DIAG_MAX_ITER_SAMPLES :: 120
DIAG_MAX_SLOW_OPS :: 24
DIAG_MAX_OP_STATS :: 192
DIAG_PANEL_MAX_W :: 116
DIAG_PANEL_MAX_H :: 42
DIAG_SLOW_MS :: 16.0 // highlight threshold (one 60Hz frame)

Phase :: enum {
	Wait,
	Prepare,
	Handle,
	Build,
	Solve,
	Emit,
	Rasterize,
	Present,
	Busy,
}

PHASE_COUNT :: 9

Phase_Stat :: struct {
	last_ms:  f64,
	total_ms: f64,
	max_ms:   f64,
	count:    int,
}

Iter_Sample :: struct {
	seq:          u64,
	events:       int,
	td_events:    int,
	key_events:   int,
	other_events: int,
	wait_ms:      f64,
	prepare_ms:   f64,
	handle_ms:    f64,
	build_ms:     f64,
	solve_ms:     f64,
	emit_ms:      f64,
	raster_ms:    f64,
	present_ms:   f64,
	busy_ms:      f64,
	max_op_ms:    f64,
}

Slow_Op :: struct {
	name:   string, // owned
	dur_ms: f64,
	seq:    u64,
	stamp:  time.Time,
}

Op_Stat :: struct {
	name:     string, // owned
	count:    int,
	total_ms: f64,
	max_ms:   f64,
	last_ms:  f64,
}

BusyState :: struct {
	open:       bool,
	paused:     bool,
	scroll:     int,
	page:       int,
	max_scroll: int,

	started_at:    time.Time,
	last_work_at:  time.Time,
	has_work:      bool,
	phase_started: time.Tick,
	active_phase:  Phase,

	iterations:    u64,
	accum_idle_ms: f64,

	last_op_buf: [64]u8,
	last_op_len: int,
	last_op_ms:  f64,
	last_op_at:  time.Time,

	samples:      [DIAG_MAX_ITER_SAMPLES]Iter_Sample,
	sample_head:  int, // next write slot
	sample_count: int,

	phases: [PHASE_COUNT]Phase_Stat,

	slow_ops:   [DIAG_MAX_SLOW_OPS]Slow_Op,
	slow_count: int,

	op_stats: [DIAG_MAX_OP_STATS]Op_Stat,
	op_count: int,
}

Draw_Timings :: struct {
	build_ms:  f64,
	solve_ms:  f64,
	emit_ms:   f64,
	raster_ms: f64,
}

Busy_Line :: struct {
	text:  string,
	fg:    UI_Color,
	style: tui.Text_Style,
}

busy_init :: proc(app: ^App) {
	when DIAGNOSTICS {
		app.busy.started_at = time.now()
		app.busy.phase_started = time.tick_now()
		app.busy.active_phase = .Wait
	}
}

busy_destroy :: proc(app: ^App) {
	when DIAGNOSTICS {
		b := &app.busy
		for i in 0 ..< b.slow_count {
			delete(b.slow_ops[i].name)
			b.slow_ops[i].name = ""
		}
		b.slow_count = 0
		for i in 0 ..< b.op_count {
			delete(b.op_stats[i].name)
			b.op_stats[i].name = ""
		}
		b.op_count = 0
	}
}

// busy_reset_stats clears all collected measurements while keeping the panel
// open (and unpaused) so the next seconds of activity can be observed cleanly.
busy_reset_stats :: proc(app: ^App) {
	when DIAGNOSTICS {
		b := &app.busy
		busy_destroy(app)
		for i in 0 ..< DIAG_MAX_ITER_SAMPLES {
			b.samples[i] = {}
		}
		b.sample_head = 0
		b.sample_count = 0
		for i in 0 ..< PHASE_COUNT {
			b.phases[i] = {}
		}
		b.iterations = 0
		b.accum_idle_ms = 0
		b.started_at = time.now()
		b.phase_started = time.tick_now()
		b.has_work = false
		b.last_work_at = {}
		b.last_op_len = 0
		b.last_op_ms = 0
		b.last_op_at = {}
		b.paused = false
		b.scroll = 0
		b.max_scroll = 0
	}
}

diag_ms_since :: proc(start: time.Tick) -> f64 {
	return time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
}

diag_ms_between :: proc(start, end: time.Tick) -> f64 {
	return time.duration_milliseconds(time.tick_diff(start, end))
}

diag_set_phase :: proc(app: ^App, phase: Phase) {
	when DIAGNOSTICS {
		app.busy.active_phase = phase
		app.busy.phase_started = time.tick_now()
	}
}

diag_record_phase :: proc(app: ^App, phase: Phase, ms: f64) {
	when DIAGNOSTICS {
		if app.busy.paused do return
		m := max(ms, 0)
		st := &app.busy.phases[int(phase)]
		st.last_ms = m
		st.total_ms += m
		if m > st.max_ms do st.max_ms = m
		st.count += 1
	}
}

// diag_record_op records a timed operation (TDLib update, action, poll, ...).
// Per-operation stats are bounded; slowest operations keep a fixed top-K list
// whose string labels are cloned (and freed by busy_destroy).
diag_record_op :: proc(app: ^App, name: string, ms: f64) {
	when DIAGNOSTICS {
		if app.busy.paused || len(name) == 0 do return
		m := max(ms, 0)
		b := &app.busy

		n := min(len(name), len(b.last_op_buf))
		copy(b.last_op_buf[:], name[:n])
		b.last_op_len = n
		b.last_op_ms = m
		b.last_op_at = time.now()

		found := false
		for i in 0 ..< b.op_count {
			st := &b.op_stats[i]
			if st.name == name {
				st.count += 1
				st.total_ms += m
				st.last_ms = m
				if m > st.max_ms do st.max_ms = m
				found = true
				break
			}
		}
		if !found && b.op_count < DIAG_MAX_OP_STATS {
			b.op_stats[b.op_count] = Op_Stat {
				name     = strings.clone(name),
				count    = 1,
				total_ms = m,
				max_ms   = m,
				last_ms  = m,
			}
			b.op_count += 1
		}

		seq := b.iterations + 1
		if b.slow_count < DIAG_MAX_SLOW_OPS {
			b.slow_ops[b.slow_count] = Slow_Op {
				name   = strings.clone(name),
				dur_ms = m,
				seq    = seq,
				stamp  = time.now(),
			}
			b.slow_count += 1
			return
		}
		min_idx := 0
		for i in 1 ..< b.slow_count {
			if b.slow_ops[i].dur_ms < b.slow_ops[min_idx].dur_ms {
				min_idx = i
			}
		}
		if m > b.slow_ops[min_idx].dur_ms {
			delete(b.slow_ops[min_idx].name)
			b.slow_ops[min_idx] = Slow_Op {
				name   = strings.clone(name),
				dur_ms = m,
				seq    = seq,
				stamp  = time.now(),
			}
		}
	}
}

diag_push_sample :: proc(app: ^App, sample: Iter_Sample) {
	when DIAGNOSTICS {
		if app.busy.paused do return
		b := &app.busy
		b.iterations += 1
		s := sample
		s.seq = b.iterations
		b.samples[b.sample_head] = s
		b.sample_head = (b.sample_head + 1) % DIAG_MAX_ITER_SAMPLES
		if b.sample_count < DIAG_MAX_ITER_SAMPLES {
			b.sample_count += 1
		}
	}
}

// diag_sample_at returns the sample `age` iterations back (0 = newest).
diag_sample_at :: proc(b: ^BusyState, age: int) -> ^Iter_Sample {
	idx := (b.sample_head + DIAG_MAX_ITER_SAMPLES - 1 - age) % DIAG_MAX_ITER_SAMPLES
	return &b.samples[idx]
}

phase_name :: proc(p: Phase) -> string {
	switch p {
	case .Wait:
		return "wait (blocked)"
	case .Prepare:
		return "prepare"
	case .Handle:
		return "handle events"
	case .Build:
		return "draw.build"
	case .Solve:
		return "draw.solve"
	case .Emit:
		return "draw.emit"
	case .Rasterize:
		return "draw.raster"
	case .Present:
		return "present"
	case .Busy:
		return "busy total"
	}
	return "?"
}

enum_phase_name :: proc(i: int) -> string {
	return phase_name(Phase(i))
}

// diag_td_event_name classifies an incoming TDLib object for the op tables.
// String literals are static; update type strings point into the JSON object
// and are cloned only when first inserted into a stat table.
diag_td_event_name :: proc(obj: json.Object) -> string {
	when DIAGNOSTICS {
		if extra, ok := tdlib.get_string(obj, "@extra"); ok && len(extra) > 0 {
			if extra == "getMe" do return "reply getMe"
			if strings.has_prefix(extra, "history-") do return "reply history"
			if strings.has_prefix(extra, "reply-") do return "reply message"
			if strings.has_prefix(extra, "search_") do return "reply search"
			if strings.has_prefix(extra, "topics_") do return "reply topics"
			return "reply other"
		}
		if typ, ok := tdlib.get_type(obj); ok && len(typ) > 0 {
			return typ
		}
		return "unknown update"
	}
	else {
		return ""
	}
}

fmt_age :: proc(d: time.Duration) -> string {
	sec := time.duration_seconds(d)
	if sec < 1 {
		return fmt.tprintf("%.0fms", sec * 1000)
	}
	if sec < 60 {
		return fmt.tprintf("%.1fs", sec)
	}
	total := int(sec)
	if total < 3600 {
		return fmt.tprintf("%dm%02ds", total / 60, total % 60)
	}
	return fmt.tprintf("%dh%02dm", total / 3600, (total % 3600) / 60)
}

fmt_uptime :: proc(d: time.Duration) -> string {
	total := max(int(time.duration_seconds(d)), 0)
	return fmt.tprintf("%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
}

busy_add_line :: proc(
	lines: ^[dynamic]Busy_Line,
	text: string,
	fg := UI_Color{},
	style := tui.Text_Style{},
) {
	append(lines, Busy_Line{text = text, fg = fg, style = style})
}

busy_collect_lines :: proc(app: ^App) -> [dynamic]Busy_Line {
	when DIAGNOSTICS {
		b := &app.busy
		theme := app.theme
		lines := make([dynamic]Busy_Line, 0, 96, context.temp_allocator)

		// ── NOW summary ──
		state_txt := b.paused ? "PAUSED (stats frozen)" : "LIVE"
		phase_txt := phase_name(b.active_phase)
		phase_elapsed := diag_ms_since(b.phase_started)
		busy_add_line(
			&lines,
			fmt.tprintf(
				" NOW   %s · phase %-15s %7.2fms · uptime %s · loops %d",
				state_txt,
				phase_txt,
				phase_elapsed,
				fmt_uptime(time.since(b.started_at)),
				int(b.iterations),
			),
			theme.accent,
			{.Bold},
		)
		idle_dur := b.has_work ? time.since(b.last_work_at) : time.since(b.started_at)
		last_iter_txt := "(none yet)"
		if b.sample_count > 0 {
			s := diag_sample_at(b, 0)
			last_iter_txt = fmt.tprintf(
				"#%d %d events · handle %.2fms · draw %.2fms+%.2fms+%.2fms+%.2fms · present %.2fms · busy %.2fms",
				int(s.seq),
				s.events,
				s.handle_ms,
				s.build_ms,
				s.solve_ms,
				s.emit_ms,
				s.raster_ms,
				s.present_ms,
				s.busy_ms,
			)
		}
		busy_add_line(
			&lines,
			fmt.tprintf(
				"       idle %s since last work · last iteration %s",
				fmt_age(idle_dur),
				last_iter_txt,
			),
			theme.text_primary,
		)
		if b.last_op_len > 0 {
			busy_add_line(
				&lines,
				fmt.tprintf(
					"       last op: %-32s %8.2fms  (%s ago)",
					string(b.last_op_buf[:b.last_op_len]),
					b.last_op_ms,
					fmt_age(time.since(b.last_op_at)),
				),
				theme.text_secondary,
			)
		} else {
			busy_add_line(&lines, "       last op: (none recorded yet)", theme.text_dim)
		}

		// ── PHASES table ──
		busy_add_line(&lines, "")
		busy_add_line(
			&lines,
			" PHASES              last(ms)  avg(ms)  max(ms)    count",
			theme.accent,
			{.Bold},
		)
		for i in 0 ..< PHASE_COUNT {
			st := b.phases[i]
			if st.count == 0 {
				busy_add_line(
					&lines,
					fmt.tprintf("  %-18s %8s %8s %8s %8d", enum_phase_name(i), "-", "-", "-", 0),
					theme.text_dim,
				)
				continue
			}
			avg := st.total_ms / f64(st.count)
			fg := st.max_ms >= DIAG_SLOW_MS ? theme.status_accent : theme.text_primary
			busy_add_line(
				&lines,
				fmt.tprintf(
					"  %-18s %8.2f %8.2f %8.2f %8d",
					enum_phase_name(i),
					st.last_ms,
					avg,
					st.max_ms,
					st.count,
				),
				fg,
			)
		}

		// ── RECENT ITERATIONS ──
		busy_add_line(&lines, "")
		busy_add_line(
			&lines,
			fmt.tprintf(" RECENT ITERATIONS (newest first, showing %d of %d)", min(b.sample_count, BUSY_RECENT_DISPLAY), b.sample_count),
			theme.accent,
			{.Bold},
		)
		busy_add_line(
			&lines,
			"     #   ev  td key oth      wait    handle     build     solve      emit    raster   present      busy",
			theme.text_dim,
		)
		if b.sample_count == 0 {
			busy_add_line(
				&lines,
				"  (no completed work iterations since reset)",
				theme.text_dim,
			)
		} else {
			shown := min(b.sample_count, BUSY_RECENT_DISPLAY)
			for age in 0 ..< shown {
				s := diag_sample_at(b, age)
				fg := theme.text_primary
				if s.busy_ms >= DIAG_SLOW_MS || s.max_op_ms >= DIAG_SLOW_MS {
					fg = theme.status_accent
				}
				busy_add_line(
					&lines,
					fmt.tprintf(
						"%6d %4d %3d %3d %3d %9.2f %9.2f %9.2f %9.2f %9.2f %9.2f %9.2f %9.2f",
						int(s.seq),
						s.events,
						s.td_events,
						s.key_events,
						s.other_events,
						s.wait_ms,
						s.handle_ms,
						s.build_ms,
						s.solve_ms,
						s.emit_ms,
						s.raster_ms,
						s.present_ms,
						s.busy_ms,
					),
					fg,
				)
			}
		}

		// ── SLOWEST OPS ──
		busy_add_line(&lines, "")
		busy_add_line(
			&lines,
			fmt.tprintf(
				" SLOWEST OPS (top %d of %d kept since reset)",
				min(b.slow_count, BUSY_SLOW_DISPLAY),
				b.slow_count,
			),
			theme.accent,
			{.Bold},
		)
		busy_add_line(&lines, "   duration  operation                          iter      age", theme.text_dim)
		if b.slow_count == 0 {
			busy_add_line(&lines, "  (no operations recorded yet)", theme.text_dim)
		} else {
			slow_sorted := make([]Slow_Op, b.slow_count, context.temp_allocator)
			copy(slow_sorted, b.slow_ops[:b.slow_count])
			slice.sort_by(
				slow_sorted,
				proc(a, b_op: Slow_Op) -> bool {return a.dur_ms > b_op.dur_ms},
			)
			for i in 0 ..< min(len(slow_sorted), BUSY_SLOW_DISPLAY) {
				op := slow_sorted[i]
				name := grapheme_truncate(op.name, 32)
				fg := op.dur_ms >= DIAG_SLOW_MS ? theme.status_accent : theme.text_primary
				busy_add_line(
					&lines,
					fmt.tprintf(
						"  %6.2fms  %-32s  #%6d  %s ago",
						op.dur_ms,
						name,
						int(op.seq),
						fmt_age(time.since(op.stamp)),
					),
					fg,
				)
			}
		}

		// ── OPS BY TOTAL TIME ──
		busy_add_line(&lines, "")
		busy_add_line(
			&lines,
			fmt.tprintf(" OPS BY TOTAL TIME (top %d of %d tracked)", min(b.op_count, BUSY_OPS_DISPLAY), b.op_count),
			theme.accent,
			{.Bold},
		)
		busy_add_line(&lines, "  total_ms  count     avg(ms)   max(ms)  operation", theme.text_dim)
		if b.op_count == 0 {
			busy_add_line(&lines, "  (no operations recorded yet)", theme.text_dim)
		} else {
			op_sorted := make([]Op_Stat, b.op_count, context.temp_allocator)
			copy(op_sorted, b.op_stats[:b.op_count])
			slice.sort_by(
				op_sorted,
				proc(a, b_op: Op_Stat) -> bool {return a.total_ms > b_op.total_ms},
			)
			for i in 0 ..< min(len(op_sorted), BUSY_OPS_DISPLAY) {
				op := op_sorted[i]
				name := grapheme_truncate(op.name, 40)
				avg := op.count > 0 ? op.total_ms / f64(op.count) : 0
				fg := op.max_ms >= DIAG_SLOW_MS ? theme.status_accent : theme.text_primary
				busy_add_line(
					&lines,
					fmt.tprintf(
						"%9.2f %6d %10.2f %9.2f  %s",
						op.total_ms,
						op.count,
						avg,
						op.max_ms,
						name,
					),
					fg,
				)
			}
		}

		// ── STATE / COUNTERS ──
		busy_add_line(&lines, "")
		busy_add_line(&lines, " STATE", theme.accent, {.Bold})
		active_msgs := 0
		if app.active_idx >= 0 && app.active_idx < len(app.chats) {
			active_msgs = count(&app.chats[app.active_idx].messages)
		}
		poll_ms := sync.atomic_load(&app.ev.poll_ms)
		busy_add_line(
			&lines,
			fmt.tprintf(
				"  chats %d (+%d hidden) · active msgs %d · focus %v · typing %v · folder %d · auth %v · poll %dms",
				len(app.chats),
				len(app.hidden_chats),
				active_msgs,
				app.focus,
				app.input_box.is_typing,
				app.active_folder_id,
				app.auth.step,
				poll_ms,
			),
			theme.text_secondary,
		)
		busy_add_line(
			&lines,
			fmt.tprintf(
				"  pending: history %d · replies %d · notifications %d · subprocesses %d · attachments %d",
				len(app.pending_history),
				len(app.pending_single_replies),
				len(app.notifications),
				len(app.subprocesses),
				len(app.attach.files),
			),
			theme.text_secondary,
		)
		busy_add_line(
			&lines,
			fmt.tprintf(
				"  flags: editor %s · attach %s · modal %s · search %s · chat_search %s · procs %s · topics %s",
				app.editor.waiting ? "waiting" : "idle",
				app.attach.waiting ? "waiting" : "idle",
				app.modal.active ? "open" : "closed",
				app.search.active ? "active" : "idle",
				app.chat_search.active ? "active" : "idle",
				app.procs_panel.open ? "open" : "closed",
				app.topics.open ? "open" : "closed",
			),
			theme.text_secondary,
		)
		return lines
	}
	else {
		return nil
	}
}

build_busy_panel :: proc(app: ^App, cols, rows: int) {
	when DIAGNOSTICS {
		if !app.busy.open do return

		w := min(cols - 2, DIAG_PANEL_MAX_W)
		h := min(rows - 2, DIAG_PANEL_MAX_H)
		if w < 24 || h < 6 do return

		lines := busy_collect_lines(app)
		body_view := max(h - 3, 1) // outer height - border(2) - header(1)
		max_scroll := max(len(lines) - body_view, 0)
		app.busy.max_scroll = max_scroll
		app.busy.page = max(body_view - 1, 1)
		app.busy.scroll = clamp(app.busy.scroll, 0, max_scroll)

		tui.begin_floating(
			&app.ui,
			"busy_panel",
			.Center,
			w,
			h,
			opts = {bg = app.theme.modal_bg, fg = app.theme.modal_title, draw_border = true},
		)

		state_txt := app.busy.paused ? "PAUSED" : "LIVE"
		header := fmt.tprintf(
			" Stogram Busy · %s · b/Esc close · j/k scroll · PgUp/PgDn · gg/G · Space pause · r reset ",
			state_txt,
		)
		tui.text(
			&app.ui,
			"busy_hdr",
			tui.fixed_h(1),
			header,
			app.theme.accent,
			app.theme.modal_bg,
			{.Bold},
		)

		first := app.busy.scroll
		for i in 0 ..< body_view {
			idx := first + i
			if idx >= len(lines) do break
			line := lines[idx]
			tui.text(
				&app.ui,
				fmt.tprintf("busy_%d", i),
				tui.fixed_h(1),
				line.text,
				line.fg,
				app.theme.modal_bg,
				line.style,
			)
		}
	}
}
