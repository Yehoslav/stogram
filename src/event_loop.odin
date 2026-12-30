package main

import "core:encoding/json"
import "core:mem"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"

import nc "notcurses"
import "tdlib"

// SIGWINCH is delivered through a self-pipe to the event loop. Notcurses'
// built-in handler only queues an NCKEY_RESIZE when its input thread notices
// it (on input or ppoll interruption), so process-directed SIGWINCH can land on
// any other worker thread (notably TDLib's) and be lost until the next keypress.
// We ask notcurses not to install its SIGWINCH handler and own the signal here:
// the async-signal-safe handler writes one byte to a nonblocking pipe, and a
// watcher thread turns that into a ResizeEvent.
RESIZE_SIGNAL :: posix.Signal(posix.SIGWINCH)

// Written by resize_signal_handler; set before the handler is installed and
// cleared after it is restored.
@(private)
g_resize_write_fd: posix.FD = posix.FD(-1)

@(private)
resize_signal_handler :: proc "c" (sig: posix.Signal) {
	fd := g_resize_write_fd
	if fd < 0 {
		return
	}
	b := u8(1)
	saved_errno := posix.get_errno()
	_ = posix.write(fd, cast([^]byte)&b, 1)
	posix.set_errno(saved_errno)
}

// Ensure the main thread (and any child processes / threads created later)
// does not inherit a blocked SIGWINCH mask from library initialization.
unblock_resize_signal :: proc() {
	set: posix.sigset_t
	_ = posix.sigemptyset(&set)
	_ = posix.sigaddset(&set, RESIZE_SIGNAL)
	_ = posix.pthread_sigmask(.UNBLOCK, &set, nil)
}

// RawEvent is a single unified message pushed by background reader threads
// and consumed by the main loop.
//
// Events are split into two priority queues: keys/resizes are high priority
// and always drained before TDLib updates. This lets a quit key preempt a burst
// of queued updates instead of waiting behind them. Main blocks on a condition
// variable while both queues are empty, so idle CPU remains ~0%.
RawEvent :: union {
	TDEvent,
	KeyEvent,
	ResizeEvent,
	TickEvent,
}

TDEvent :: struct {
	val: json.Value, // owned; freed by main via json.destroy_value
}

KeyEvent :: struct {
	key: KeyPress, // nc.NcInput
}

ResizeEvent :: struct {}

TickEvent :: struct {}

EVENT_HIGH_CAP :: 128
EVENT_LOW_CAP :: 256
EVENT_LOW_BATCH :: 16 // max TDLib/tick events drained per loop iteration

EventQueue :: struct {
	mu:         sync.Mutex,
	has_events: sync.Cond,
	space:      sync.Cond,
	timer_cond: sync.Cond,
	high:       [EVENT_HIGH_CAP]RawEvent,
	high_head:  int,
	high_len:   int,
	low:        [EVENT_LOW_CAP]RawEvent,
	low_head:   int,
	low_len:    int,
}

EventCenter :: struct {
	q:                 EventQueue,
	stop:              b32,
	started:           bool,
	poll_ms:           i64, // atomic; timer cadence (<=0 means slow idle cadence)
	alloc:             mem.Allocator,
	td:                tdlib.Client,
	ncs:               ^nc.Notcurses,
	t_td:              ^thread.Thread,
	t_key:             ^thread.Thread,
	t_timer:           ^thread.Thread,
	t_resize:          ^thread.Thread,
	resize_pipe:       [2]posix.FD,
	resize_installed:  bool,
	old_resize_action: posix.sigaction_t,
}

// idle cadence for the timer thread when poll_ms <= 0 (ms).
EVENT_IDLE_MS :: 200

// Reader poll timeouts. They bound how long shutdown can spend joining the
// TDLib/key threads, since those calls are not directly interruptible.
TD_RECEIVE_TIMEOUT :: 0.1
KEY_POLL_TIMEOUT_MS :: 80

event_center_init :: proc(ec: ^EventCenter, td: tdlib.Client, ncs: ^nc.Notcurses, alloc: mem.Allocator) -> bool {
	ec.td = td
	ec.ncs = ncs
	ec.alloc = alloc
	ec.started = true
	ec.poll_ms = i64(EVENT_IDLE_MS)
	ec.resize_pipe = {-1, -1}

	if posix.pipe(&ec.resize_pipe) == .OK {
		_ = posix.fcntl(ec.resize_pipe[0], .SETFD, posix.FD_CLOEXEC)
		_ = posix.fcntl(ec.resize_pipe[1], .SETFD, posix.FD_CLOEXEC)
		flags := posix.fcntl(ec.resize_pipe[1], .GETFL)
		if flags >= 0 {
			_ = posix.fcntl(ec.resize_pipe[1], .SETFL, flags | posix.O_NONBLOCK)
		}
		act: posix.sigaction_t
		act.sa_handler = resize_signal_handler
		_ = posix.sigemptyset(&act.sa_mask)
		act.sa_flags = {.RESTART}
		g_resize_write_fd = ec.resize_pipe[1]
		if posix.sigaction(RESIZE_SIGNAL, &act, &ec.old_resize_action) == .OK {
			ec.resize_installed = true
		} else {
			g_resize_write_fd = posix.FD(-1)
			_ = posix.close(ec.resize_pipe[0])
			_ = posix.close(ec.resize_pipe[1])
		}
	}

	ec.t_td = thread.create(td_reader_proc)
	ec.t_td.data = ec
	thread.start(ec.t_td)

	ec.t_key = thread.create(key_reader_proc)
	ec.t_key.data = ec
	thread.start(ec.t_key)

	ec.t_timer = thread.create(timer_proc)
	ec.t_timer.data = ec
	thread.start(ec.t_timer)

	if ec.resize_installed {
		ec.t_resize = thread.create(resize_watcher_proc)
		ec.t_resize.data = ec
		thread.start(ec.t_resize)
	}
	return true
}

event_center_shutdown :: proc(ec: ^EventCenter) {
	if !ec.started {
		return
	}
	ec.started = false
	// Wake any producer blocked on a full queue and all waiters, then join.
	sync.lock(&ec.q.mu)
	ec.stop = true
	sync.broadcast(&ec.q.has_events)
	sync.broadcast(&ec.q.space)
	sync.broadcast(&ec.q.timer_cond)
	sync.unlock(&ec.q.mu)
	// Wake the resize watcher's blocking pipe read so it can observe stop.
	if ec.resize_installed {
		wake := u8(1)
		_ = posix.write(ec.resize_pipe[1], cast([^]byte)&wake, 1)
	}
	// td_receive returns within TD_RECEIVE_TIMEOUT and the key reader within
	// KEY_POLL_TIMEOUT_MS; the timer waits on timer_cond and is woken by the
	// shutdown broadcast. All joins therefore stay short.
	thread.destroy(ec.t_td)
	thread.destroy(ec.t_key)
	thread.destroy(ec.t_timer)
	if ec.t_resize != nil {
		thread.destroy(ec.t_resize)
	}
	if ec.resize_installed {
		_ = posix.sigaction(RESIZE_SIGNAL, &ec.old_resize_action, nil)
		g_resize_write_fd = posix.FD(-1)
		_ = posix.close(ec.resize_pipe[0])
		_ = posix.close(ec.resize_pipe[1])
		ec.resize_installed = false
	}
	// Free any TDLib JSON values still sitting in the queues.
	sync.lock(&ec.q.mu)
	for {
		ev, ok := event_queue_pop_locked(&ec.q)
		if !ok {break}
		if td, is_td := ev.(TDEvent); is_td {
			json.destroy_value(td.val, ec.alloc)
		}
	}
	sync.unlock(&ec.q.mu)
}

@(private)
event_queue_push_locked :: proc(q: ^EventQueue, ev: RawEvent, high: bool) -> bool {
	if high {
		if q.high_len >= EVENT_HIGH_CAP {return false}
		idx := (q.high_head + q.high_len) % EVENT_HIGH_CAP
		q.high[idx] = ev
		q.high_len += 1
	} else {
		if q.low_len >= EVENT_LOW_CAP {return false}
		idx := (q.low_head + q.low_len) % EVENT_LOW_CAP
		q.low[idx] = ev
		q.low_len += 1
	}
	return true
}

@(private)
event_queue_pop_locked :: proc(q: ^EventQueue) -> (RawEvent, bool) {
	if q.high_len > 0 {
		ev := q.high[q.high_head]
		q.high_head = (q.high_head + 1) % EVENT_HIGH_CAP
		q.high_len -= 1
		return ev, true
	}
	if q.low_len > 0 {
		ev := q.low[q.low_head]
		q.low_head = (q.low_head + 1) % EVENT_LOW_CAP
		q.low_len -= 1
		return ev, true
	}
	return {}, false
}

// event_queue_push enqueues with backpressure (blocking while the target queue
// is full), returning false if the event loop is shutting down.
event_queue_push :: proc(ec: ^EventCenter, ev: RawEvent, high: bool) -> bool {
	sync.lock(&ec.q.mu)
	defer sync.unlock(&ec.q.mu)
	for !ec.stop {
		if event_queue_push_locked(&ec.q, ev, high) {
			sync.signal(&ec.q.has_events)
			return true
		}
		sync.wait(&ec.q.space, &ec.q.mu)
	}
	return false
}

// event_queue_try_push enqueues without blocking (for optional timer ticks).
event_queue_try_push :: proc(ec: ^EventCenter, ev: RawEvent, high: bool) -> bool {
	sync.lock(&ec.q.mu)
	defer sync.unlock(&ec.q.mu)
	if ec.stop || !event_queue_push_locked(&ec.q, ev, high) {
		return false
	}
	sync.signal(&ec.q.has_events)
	return true
}

td_reader_proc :: proc(t: ^thread.Thread) {
	ec := cast(^EventCenter)t.data
	for !ec.stop {
		val, ok := tdlib.receive_owned(ec.td, TD_RECEIVE_TIMEOUT, allocator = ec.alloc)
		if !ok {
			continue
		}
		// Blocking push gives backpressure: if the main loop falls behind,
		// this thread blocks instead of leaking unbounded memory.
		if !event_queue_push(ec, RawEvent(TDEvent{val}), false) {
			json.destroy_value(val, ec.alloc)
		}
	}
}

// Key reader thread. Uses notcurses_get() with a 120ms timeout: blocks inside
// notcurses' own input layer (keeps all key decoding), returns instantly on a
// key, and returns on timeout so the loop re-checks the stop flag for clean
// shutdown. Key events are pushed to the high-priority queue.
key_reader_proc :: proc(t: ^thread.Thread) {
	ec := cast(^EventCenter)t.data
	for !ec.stop {
		if _, ni, ok := nc.get_timeout(ec.ncs, KEY_POLL_TIMEOUT_MS); ok {
			_ = event_queue_push(ec, RawEvent(KeyEvent{ni}), true)
		}
	}
}

// Watcher thread turns self-pipe resize bytes into a ResizeEvent. Coalesces
// bursts of SIGWINCH signals (e.g. while dragging a window edge) into one
// redraw request per read.
resize_watcher_proc :: proc(t: ^thread.Thread) {
	ec := cast(^EventCenter)t.data
	buf: [64]u8
	for !ec.stop {
		n := posix.read(ec.resize_pipe[0], &buf[0], len(buf))
		if n < 0 {
			if posix.errno() == .EINTR {continue}
			if ec.stop {break}
			time.sleep(5 * time.Millisecond)
			continue
		}
		if n == 0 {
			if ec.stop {break}
			time.sleep(5 * time.Millisecond)
			continue
		}
		if ec.stop {break}
		_ = event_queue_push(ec, RawEvent(ResizeEvent{}), true)
	}
}

timer_proc :: proc(t: ^thread.Thread) {
	ec := cast(^EventCenter)t.data
	for !ec.stop {
		ms := sync.atomic_load(&ec.poll_ms)
		wait_ms := ms > 0 ? ms : EVENT_IDLE_MS
		// Waiting on timer_cond lets shutdown wake the timer immediately
		// instead of sleeping out the full cadence.
		sync.lock(&ec.q.mu)
		if ec.stop {
			sync.unlock(&ec.q.mu)
			return
		}
		timed_out := !sync.cond_wait_with_timeout(
			&ec.q.timer_cond,
			&ec.q.mu,
			time.Duration(wait_ms) * time.Millisecond,
		)
		stop := ec.stop
		sync.unlock(&ec.q.mu)
		if stop {return}
		if timed_out && ms > 0 {
			// Scheduled work pending (subprocesses/editor/attach or a
			// notification to redraw): wake the main loop with a tick.
			_ = event_queue_try_push(ec, RawEvent(TickEvent{}), false)
		}
	}
}

// event_center_set_poll_ms updates the timer cadence and wakes the timer so a
// newly shortened cadence takes effect immediately.
event_center_set_poll_ms :: proc(ec: ^EventCenter, ms: i64) {
	old := sync.atomic_load(&ec.poll_ms)
	sync.atomic_store(&ec.poll_ms, ms)
	if ms != old {
		sync.lock(&ec.q.mu)
		sync.signal(&ec.q.timer_cond)
		sync.unlock(&ec.q.mu)
	}
}

// push a single raw event into msgs as a Msg.
push_raw :: proc(ec: ^EventCenter, msgs: ^[dynamic]Msg, ev: RawEvent) {
	#partial switch e in ev {
	case TDEvent:
		if obj, ok := e.val.(json.Object); ok {
			append(msgs, Msg(TDLibEvent{obj = obj, owned = e.val}))
		} else {
			json.destroy_value(e.val, ec.alloc)
		}
	case KeyEvent:
		append(msgs, Msg(KeyPress(e.key)))
	case ResizeEvent:
		append(msgs, Msg(ResizeEvent{}))
	case TickEvent:
	// periodic wake; synthesized elsewhere
	}
}

// Drain queued events into msgs, always taking all high-priority events first,
// then at most EVENT_LOW_BATCH normal-priority events. Bounding the low batch
// keeps key/quit responsiveness while still batching ordinary TDLib updates.
event_center_drain :: proc(ec: ^EventCenter, msgs: ^[dynamic]Msg) -> int {
	sync.lock(&ec.q.mu)
	defer sync.unlock(&ec.q.mu)
	n := 0
	for ec.q.high_len > 0 {
		ev, _ := event_queue_pop_locked(&ec.q)
		push_raw(ec, msgs, ev)
		n += 1
	}
	low_n := 0
	for low_n < EVENT_LOW_BATCH && ec.q.low_len > 0 {
		ev, _ := event_queue_pop_locked(&ec.q)
		push_raw(ec, msgs, ev)
		n += 1
		low_n += 1
	}
	if n > 0 {
		sync.broadcast(&ec.q.space)
	}
	return n
}

// event_center_wait blocks until either priority queue is non-empty (or the
// loop is stopping). This is the idle wait point: main sleeps here, so idle
// CPU is ~0%. Call event_center_drain afterwards to collect events.
event_center_wait :: proc(ec: ^EventCenter) {
	sync.lock(&ec.q.mu)
	defer sync.unlock(&ec.q.mu)
	for ec.q.high_len == 0 && ec.q.low_len == 0 && !ec.stop {
		sync.wait(&ec.q.has_events, &ec.q.mu)
	}
}

// Poll cadence (ms) for the next scheduled work, or <= 0 for idle.
next_poll_ms :: proc(app: ^App) -> i64 {
	base: i64 = -1
	if app.quitting {
		base = 50
	} else if len(app.paste.prefix) > 0 {
		remaining := PASTE_PREFIX_TIMEOUT - time.since(app.paste.prefix_started)
		if remaining < 0 {remaining = 0}
		ms := i64(time.duration_milliseconds(remaining))
		if ms < 1 {ms = 1}
		base = ms
	} else if app.editor.waiting || app.attach.waiting || len(app.subprocesses) > 0 {
		base = 50
	} else if len(app.notifications) > 0 {
		rem := NOTIFY_DURATION - time.since(app.notifications[0].time)
		if rem > 0 {
			ms := i64(time.duration_milliseconds(rem))
			if ms < 1 {ms = 1}
			base = ms
		}
	}
	// While the live busy screen is open (and not paused), wake periodically
	// so its "now"/idle readouts keep moving even when nothing else happens.
	when DIAGNOSTICS {
		if app.busy.open && !app.busy.paused {
			if base < 0 || base > BUSY_REFRESH_MS {
				base = BUSY_REFRESH_MS
			}
		}
	}
	return base
}
