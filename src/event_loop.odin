package main

import "core:encoding/json"
import "core:mem"
import "core:sync"
import "core:sync/chan"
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

// RawEvent is a single unified message pushed to the event channel by
// background reader threads and consumed by the main loop.
//
// Approach C: instead of one thread + poll() on fds (Approach A), we run
// dedicated reader threads for TDLib and the keyboard, each blocking in its
// own blocking primitive. Both push into one buffered channel; the main loop
// does a single blocking chan.recv() which returns instantly on a keypress, a
// TDLib update, a resize signal, or a periodic tick. Idle CPU is ~0% (main
// blocked in recv, key thread sleeping between probes, TDLib thread blocked in
// receive).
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

EventCenter :: struct {
	rawq:              chan.Chan(RawEvent),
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

event_center_init :: proc(ec: ^EventCenter, td: tdlib.Client, ncs: ^nc.Notcurses, alloc: mem.Allocator, cap := 256) -> bool {
	ec.rawq, _ = chan.create(chan.Chan(RawEvent), cap, allocator = alloc)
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
	ec.stop = true
	// Wake the resize watcher's blocking pipe read so it can observe stop.
	if ec.resize_installed {
		wake := u8(1)
		_ = posix.write(ec.resize_pipe[1], cast([^]byte)&wake, 1)
	}
	// td_receive returns within 0.25s in the reader, so the td thread exits
	// promptly. The key thread probes at EVENT_KEY_SLEEP and the timer at
	// EVENT_IDLE_MS, so both also exit within a bounded time.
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
	chan.destroy(ec.rawq)
}

td_reader_proc :: proc(t: ^thread.Thread) {
	ec := cast(^EventCenter)t.data
	for !ec.stop {
		val, ok := tdlib.receive_owned(ec.td, 0.25, allocator = ec.alloc)
		if !ok {
			continue
		}
		// Buffered channel w/ blocking send -> backpressure: if the main loop
		// falls behind, this thread blocks instead of leaking memory.
		if !chan.send(ec.rawq, RawEvent(TDEvent{val})) {
			json.destroy_value(val, ec.alloc)
		}
	}
}

// Key reader thread. Uses notcurses_get() with a 1ms timeout: blocks inside
// notcurses' own input layer (keeps all key decoding), returns instantly on a
// key, and returns on timeout so the loop re-checks the stop flag for clean
// shutdown. Latency ~1ms at ~0% idle CPU.
key_reader_proc :: proc(t: ^thread.Thread) {
	ec := cast(^EventCenter)t.data
	// notcurses_get with a timeout: blocks inside notcurses' own input
	// layer (kept all key decoding), returns instantly on a key, and returns
	// on timeout so the loop re-checks the stop flag for clean shutdown.
	for !ec.stop {
		if _, ni, ok := nc.get_timeout(ec.ncs, 120); ok {
			chan.send(ec.rawq, RawEvent(KeyEvent{ni}))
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
		for !ec.stop {
			if chan.try_send(ec.rawq, RawEvent(ResizeEvent{})) {break}
			time.sleep(time.Millisecond)
		}
	}
}

timer_proc :: proc(t: ^thread.Thread) {
	ec := cast(^EventCenter)t.data
	idle_ms := EVENT_IDLE_MS * time.Millisecond
	for !ec.stop {
		ms := sync.atomic_load(&ec.poll_ms)
		if ms > 0 {
			// Scheduled work pending (subprocesses/editor/attach or a
			// notification to redraw): sleep the cadence, then wake the main
			// loop with a tick.
			time.sleep(time.Duration(ms) * time.Millisecond)
			if ec.stop { return }
			_ = chan.try_send(ec.rawq, RawEvent(TickEvent{}))
		} else {
			// Idle: no scheduled work. Sleep a stride just to re-read poll_ms
			// and check the stop flag, but emit NOTHING — the main loop stays
			// blocked in recv until a real keypress or TDLib update arrives.
			time.sleep(idle_ms)
		}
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

// non-blocking drain of the raw event channel into msgs; returns count.
event_center_drain :: proc(ec: ^EventCenter, msgs: ^[dynamic]Msg) -> int {
	n := 0
	for {
		ev, ok := chan.try_recv(ec.rawq)
		if !ok {
			break
		}
		push_raw(ec, msgs, ev)
		n += 1
	}
	return n
}

// blocking receive of a single raw event, pushed into msgs. Returns when the
// channel is non-empty (a keypress, TDLib update, or tick). This is the idle
// wait point: main blocks here, so idle CPU is ~0%.
event_center_wait :: proc(ec: ^EventCenter, msgs: ^[dynamic]Msg) {
	ev, ok := chan.recv(ec.rawq)
	if ok {
		push_raw(ec, msgs, ev)
	}
}

// Poll cadence (ms) for the next scheduled work, or <= 0 for idle.
next_poll_ms :: proc(app: ^App) -> i64 {
	base: i64 = -1
	if len(app.paste.prefix) > 0 {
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
	if app.busy.open && !app.busy.paused {
		if base < 0 || base > BUSY_REFRESH_MS {
			base = BUSY_REFRESH_MS
		}
	}
	return base
}
