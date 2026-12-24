class_name ThreadTune
extends RefCounted
## Main-thread round 3 (11-10): the game's threads on the headset's cores (converter/FORMATS.md "Main-thread round 3").
##
## What the device showed. The Quest 3 gives the game's process the cpuset `/immersive`: cores 3-5 up to CPU level 5,
## cores 4-5 only at CPU levels 6 and 7 (the headset's /vendor/etc/powerhint.cfg). Every thread of the game shares
## them. Godot's main thread is the Java thread the Vulkan view makes ("VkThread"): nice 0. The threads the engine
## starts from the activity's main thread (the render thread, the 12 pool workers) inherit that thread's foreground
## boost: nice -10, 9.3 x the main thread's weight in the scheduler.
##
## What this does (Android only; nothing on the desktop):
## * always: `report()` (every thread's name and nice value and the process's cpuset in the log, once the world is
##   up) and `sched_line()` (the main thread's time on a core and its time runnable without one, ms per second, from
##   /proc/self/task/<tid>/schedstat, for a 10 s log line: the passive measure of "is the main thread getting a core");
## * only with QC_THREAD_PRIO=1 (`--qc-env=QC_THREAD_PRIO=1`; OFF by default): the main thread to MAIN_NICE (-10, the
##   render thread's), the pool's workers to WORKER_NICE (-4), a script's own thread to what it asks for
##   (android.os.Process.setThreadPriority through JavaClassWrapper; `--main-nice=` / `--worker-nice=` set the two).
##   Measured on the headset at two cores it gained nothing (46.4 % of the frames on the 45 cadence against 46.8 %,
##   the main thread's wait for a core 177 against 129 ms/s): the main thread's waits there are its own preemption by
##   the render thread it wakes with every command, which equal priorities do not stop. Not measured apart from
##   the third core at three cores, so it stays a switch.

static var ON := OS.get_environment("QC_THREAD_PRIO") == "1"
static var MAIN_NICE := -10
static var WORKER_NICE := -4

static var _proc: Object = null
static var _tried := false
static var main_tid := -1
static var render_tid := -1
static var worker_tids: PackedInt32Array = PackedInt32Array()
static var applied := false
static var _mtx := Mutex.new()
static var _last_run := -1.0
static var _last_wait := -1.0
static var _last_ms := 0
## what was set, for the log and the tests: [[name, tid, nice before, nice after]]
static var changes: Array = []

static func available() -> bool:
	return _cls() != null

static func _cls() -> Object:
	if not _tried:
		_tried = true
		if OS.has_feature("android") and Engine.has_singleton("JavaClassWrapper"):
			_proc = Engine.get_singleton("JavaClassWrapper").call("wrap", "android.os.Process")
	return _proc

## The calling thread's kernel id (-1 off Android).
static func my_tid() -> int:
	var c := _cls()
	if c == null:
		return -1
	var v: Variant = c.call("myTid")
	return int(v) if v is int else -1

static func nice_of(tid: int) -> int:
	var c := _cls()
	if c == null or tid <= 0:
		return 0
	var v: Variant = c.call("getThreadPriority", tid)
	return int(v) if v is int else 0

static func set_nice(tid: int, nice: int, what: String) -> bool:
	var c := _cls()
	if c == null or tid <= 0:
		return false
	var before := nice_of(tid)
	if before != nice:
		c.call("setThreadPriority", tid, nice)
	var after := nice_of(tid)
	_mtx.lock()
	changes.append([what, tid, before, after])
	_mtx.unlock()
	return after == nice

## A thread a script started sets its own priority at its start (the traffic's step thread: on the frame's serial
## path at the join, so the main thread's value).
static func here(what: String, nice: int) -> void:
	if not ON or _cls() == null:
		return
	set_nice(my_tid(), nice, what)

## Stall frames (11-11; converter/FORMATS.md "Stall frames (11-11)"): QC_TRAFFIC_NICE=<n> (`--qc-env=`; unset by default:
## nothing changes; Android only) gives the traffic's thread alone that nice value, whatever QC_THREAD_PRIO says. The
## long frames of the 11-11 drive logs are the main thread spinning on an engine spin lock while its holder, the
## traffic's thread (nice 0), waits for a core behind the pool's workers and the render thread (nice -10). At -10 it
## waits for a core no longer than they do. A measurement switch until the headset says what it does: never run.
const NICE_UNSET := 99

static func nice_value(text: String) -> int:
	var s := text.strip_edges()
	return clampi(int(s), -19, 10) if s.is_valid_int() else NICE_UNSET

## A script's own thread, at its start: the nice value the named switch asks for, if it asks for one.
static func here_env(what: String, env_name: String) -> void:
	var n := nice_value(OS.get_environment(env_name))
	if n == NICE_UNSET or _cls() == null:
		return
	var ok := set_nice(my_tid(), n, what)
	print("[threads] %s thread nice %d (%s)%s" % [what, n, env_name, "" if ok else " REFUSED"])

## The arguments' values; call before apply().
static func configure(args: PackedStringArray) -> void:
	for a in args:
		if a.begins_with("--main-nice=") and a.substr(12).is_valid_int():
			MAIN_NICE = clampi(int(a.substr(12)), -19, 10)
		elif a.begins_with("--worker-nice=") and a.substr(14).is_valid_int():
			WORKER_NICE = clampi(int(a.substr(14)), -19, 10)

## Main thread only, once (the engine's threads exist from its start). The pool's workers are found by a group task
## of one short sleep per worker (each is held by its element, so every worker takes one).
static func apply() -> void:
	if applied or _cls() == null:
		return
	applied = true
	main_tid = my_tid()
	var mt: Variant = ProjectSettings.get_setting_with_override("threading/worker_pool/max_threads")
	var n := int(mt) if mt != null and int(mt) > 0 else OS.get_processor_count()
	var seen := {}
	var m := Mutex.new()
	var g := WorkerThreadPool.add_group_task(_mark.bind(seen, m), n * 2, n, true, "ThreadTune workers")
	WorkerThreadPool.wait_for_group_task_completion(g)
	for t in seen:
		if int(t) > 0 and int(t) != main_tid:
			worker_tids.append(int(t))
	RenderingServer.call_on_render_thread(func() -> void: render_tid = my_tid())
	watch_start()   # (QC_STALL_ATTR=1: the long frames' thread samples)
	if not ON:
		print("[threads] priorities as the platform set them (main tid %d nice %d, %d pool workers nice %s; QC_THREAD_PRIO=1 sets them)" % [
			main_tid, nice_of(main_tid), worker_tids.size(), str(nice_of(worker_tids[0])) if not worker_tids.is_empty() else "-"])
		return
	set_nice(main_tid, MAIN_NICE, "main")
	for t in worker_tids:
		set_nice(t, WORKER_NICE, "worker")
	var ok := nice_of(main_tid) == MAIN_NICE
	print("[threads] main tid %d nice %d -> %d%s; %d pool workers -> nice %d (now %s)" % [main_tid, int(changes[0][2]), nice_of(main_tid),
		"" if ok else " (REFUSED)", worker_tids.size(), WORKER_NICE, str(nice_of(worker_tids[0])) if not worker_tids.is_empty() else "-"])

static func _mark(_i: int, seen: Dictionary, m: Mutex) -> void:
	var t := my_tid()
	m.lock()
	seen[t] = true
	m.unlock()
	OS.delay_msec(4)

static func _read_line(path: String) -> String:
	# (the platform's FileAccess does not open /proc on Android; java.io does)
	var w: Object = Engine.get_singleton("JavaClassWrapper")
	var frc: Variant = w.call("wrap", "java.io.FileReader")
	var brc: Variant = w.call("wrap", "java.io.BufferedReader")
	if not frc is Object or not brc is Object:
		return ""
	var fr: Variant = (frc as Object).call("FileReader", path)
	if not fr is Object or fr == null:
		return ""
	var br: Variant = (brc as Object).call("BufferedReader", fr)
	if not br is Object or br == null:
		return ""
	var s: Variant = (br as Object).call("readLine")
	(br as Object).call("close")
	return str(s) if s is String else ""

## [time on a core, time runnable without one] of a thread since its start, in ms; [-1, -1] when not readable
static func schedstat(tid: int) -> Array:
	if _cls() == null or tid <= 0:
		return [-1.0, -1.0]
	return parse_schedstat(_read_line("/proc/self/task/%d/schedstat" % tid))

static func parse_schedstat(line: String) -> Array:
	var f := line.strip_edges().split(" ", false)
	if f.size() < 2 or not f[0].is_valid_int() or not f[1].is_valid_int():
		return [-1.0, -1.0]
	return [float(f[0]) / 1e6, float(f[1]) / 1e6]

## The main thread's "run R wait W ms/s" since the last call ("" when not readable or at the first call)
static func sched_line() -> String:
	if main_tid <= 0:
		return ""
	var s := schedstat(main_tid)
	var now := Time.get_ticks_msec()
	var out := ""
	if float(s[0]) >= 0.0 and _last_run >= 0.0 and now > _last_ms:
		var dt := float(now - _last_ms) / 1000.0
		out = "main thread on a core %.0f ms/s, runnable without one %.0f ms/s" % [(float(s[0]) - _last_run) / dt, (float(s[1]) - _last_wait) / dt]
	_last_run = float(s[0])
	_last_wait = float(s[1])
	_last_ms = now
	return out

## -- Play-session hitches (11-10 night): what the threads were doing in a long frame --------------------------------
## The 11-10 play log's 130-600 ms stalls stop the main thread and the traffic's thread together, in whatever each
## was doing; the log cannot say whether a stalled thread was on a core (page faults, real work), runnable without one
## (the game's other threads had the cores) or blocked (a lock, a wait). With QC_STALL_ATTR=1 (`--qc-env=`; Android
## only, OFF by default: never run on a device yet) a thread of its own reads /proc/self/task/<tid>/schedstat of the
## main thread and of the traffic's thread every WATCH_MS and keeps WATCH_KEEP samples with how late it woke itself
## (a sampler that oversleeps had no core either); FrameProbe prints one line for each frame of 100 ms or more:
##   [stall_attr] 268 ms frame (scripts.vm): over 310 ms the main thread was on a core 31 ms, runnable without one
##   262 ms, blocked 17 ms; the traffic thread 4 / 290 / 16; the sampler woke up to 120 ms late
## attribute() is plain arithmetic over the samples (tested on the desktop with made-up ones).
static var WATCH := OS.get_environment("QC_STALL_ATTR") == "1"
const WATCH_MS := 50
const WATCH_KEEP := 60
static var traffic_tid := -1
static var _w_th: Thread
static var _w_quit := false
static var _w_ring: Array = []   ## [t ms, main on a core ms, main runnable ms, traffic on a core ms, traffic runnable ms, the sampler's lateness ms]

static func watch_start() -> void:
	if not WATCH or _cls() == null or _w_th != null or main_tid <= 0:
		return
	_w_quit = false
	_w_th = Thread.new()
	_w_th.start(_watch_loop)

static func watch_stop() -> void:
	if _w_th == null:
		return
	_w_quit = true
	_w_th.wait_to_finish()
	_w_th = null

static func _watch_loop() -> void:
	while not _w_quit:
		var t0 := Time.get_ticks_usec()
		OS.delay_msec(WATCH_MS)
		var late := (Time.get_ticks_usec() - t0) / 1000.0 - WATCH_MS
		var m := schedstat(main_tid)
		var t := schedstat(traffic_tid) if traffic_tid > 0 else [-1.0, -1.0]
		watch_note([float(Time.get_ticks_msec()), float(m[0]), float(m[1]), float(t[0]), float(t[1]), late])

static func watch_note(sample: Array) -> void:
	_mtx.lock()
	_w_ring.append(sample)
	if _w_ring.size() > WATCH_KEEP:
		_w_ring.pop_front()
	_mtx.unlock()

## The threads over the frame of `frame_ms` that ended at `now_ms`: from the last sample before its start to the
## newest one. "" with fewer than two samples around it.
static func attribute(frame_ms: float, now_ms: float) -> String:
	_mtx.lock()
	var ring := _w_ring.duplicate()
	_mtx.unlock()
	if ring.size() < 2:
		return ""
	var start := now_ms - frame_ms
	var a := 0
	for i in ring.size():
		if float(ring[i][0]) <= start:
			a = i
	var b := ring.size() - 1
	if b <= a:
		return ""
	var sa: Array = ring[a]
	var sb: Array = ring[b]
	var span := float(sb[0]) - float(sa[0])
	var late := 0.0
	for i in range(a + 1, b + 1):
		late = maxf(late, float(ring[i][5]))
	var out := "over %.0f ms the main thread was on a core %.0f ms, runnable without one %.0f ms, blocked %.0f ms" % [span,
		float(sb[1]) - float(sa[1]), float(sb[2]) - float(sa[2]), maxf(span - (float(sb[1]) - float(sa[1])) - (float(sb[2]) - float(sa[2])), 0.0)]
	if float(sa[3]) >= 0.0 and float(sb[3]) >= 0.0:
		out += "; the traffic thread %.0f / %.0f / %.0f" % [float(sb[3]) - float(sa[3]), float(sb[4]) - float(sa[4]),
			maxf(span - (float(sb[3]) - float(sa[3])) - (float(sb[4]) - float(sa[4])), 0.0)]
	out += "; the sampler woke up to %.0f ms late" % late
	return out

## Every thread of the process by name and nice value, and the process's cpuset, in the log.
static func report() -> void:
	if _cls() == null:
		return
	var w: Object = Engine.get_singleton("JavaClassWrapper")
	var fc: Variant = w.call("wrap", "java.io.File")
	if not fc is Object:
		return
	var dir: Variant = (fc as Object).call("File", "/proc/self/task")
	if not dir is Object or dir == null:
		return
	var names: Variant = (dir as Object).call("list")
	if not (names is PackedStringArray or names is Array):
		return
	var by := {}
	for t in names:
		var tid := int(str(t))
		var nm := _read_line("/proc/self/task/%d/comm" % tid)
		var key := "%s nice %d" % [nm, nice_of(tid)]
		by[key] = int(by.get(key, 0)) + 1
	var parts := PackedStringArray()
	for k in by:
		parts.append("%s%s" % [k, (" x%d" % by[k]) if int(by[k]) > 1 else ""])
	parts.sort()
	print("[threads] %d threads, cpuset %s: %s" % [by.values().reduce(func(a: int, b: int) -> int: return a + b, 0), _read_line("/proc/self/cpuset"), ", ".join(parts)])
