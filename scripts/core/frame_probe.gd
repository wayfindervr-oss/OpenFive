class_name FrameProbe
extends Node
## Where a slow frame went (stability, 10-14: the headset's freezes while driving). Two of these nodes bracket
## every _process and _physics_process callback (process priority -1000 and +1000), the render step is timed
## from RenderingServer.frame_pre_draw to frame_post_draw, and named sections add their own time
## (FrameProbe.add / timed). A frame over SPIKE_MS prints one line:
##   [spike] 112 ms: process 96 (streamer.poll 80, population 9), physics 3, render 8, other 5
## ("other": the engine between those: idle-time resource frees, input, the frame wait). perf_hud.gd adds it;
## QC_SPIKE_MS sets the threshold (default 50; 0 = off).

const LAST := 1000
const SKIP_WARP_MS := 60.0

static var _sections: Dictionary = {}   ## name -> usec this frame
static var spike_ms := float(OS.get_environment("QC_SPIKE_MS")) if OS.has_environment("QC_SPIKE_MS") else 50.0
static var spikes := 0
## QC_MAIN_SPIKE_MS: also print frames whose process + physics went over it (perf round 2; default off)
static var main_spike_ms := float(OS.get_environment("QC_MAIN_SPIKE_MS")) if OS.has_environment("QC_MAIN_SPIKE_MS") else 0.0

var is_last := false
static var _p0 := 0
static var _p_us := 0
static var _ph0 := 0
static var _ph_us := 0
static var _r0 := 0
static var _r_us := 0
static var _frame0 := 0
static var _p_end := 0
static var _ph_end := 0

## Perf round 2: one heavy main-thread build per frame across the systems (a traffic car, a train carriage, a
## new ped, a collision body ...): the first caller of a frame gets true, the others wait for the next frame,
## so two 5-10 ms builds never land in one frame.
static var _heavy_frame := -1
static var _main_id := OS.get_main_thread_id()

static func claim_heavy() -> bool:
	if not installed:
		return true   # (tests and tools stepping the managers in a loop: no frames to spread over)
	var f := Engine.get_process_frames()
	if f == _heavy_frame:
		return false
	_heavy_frame = f
	return true

## Adds `usec` to a named section of this frame.
static func add(section: String, usec: int) -> void:
	if OS.get_thread_caller_id() != _main_id:
		return   # (a worker building something: not this frame's main-thread time)
	last_section = section
	_sections[section] = int(_sections.get(section, 0)) + usec

## WorkerThreadPool.wait_for_task_completion as a named section ("wait.<what>"): a main-thread wait for a task
## still queued behind a full pool is a stall the device log must name (stability round 12).
static func wait_task(task_id: int, what: String) -> void:
	var t0 := Time.get_ticks_usec()
	WorkerThreadPool.wait_for_task_completion(task_id)
	var us := Time.get_ticks_usec() - t0
	if us > 200:
		add("wait." + what, us)

## ResourceLoader.load_threaded_get as a named section ("wait.<what>"; it blocks while the load is in flight).
static func load_get(path: String, what: String) -> Resource:
	var t0 := Time.get_ticks_usec()
	var r := ResourceLoader.load_threaded_get(path)
	var us := Time.get_ticks_usec() - t0
	if us > 200:
		add("wait." + what, us)
	return r

## The pair of bracket nodes (first and last in the process order) and the render hooks, under `parent`.
static var installed := false

## Drive perf round (11-08): the per-section `totals` and `worst` (read by captures only: quest_bench, the probes, the
## soaks) are kept in captures, and in play left out of the frame's bookkeeping (~100 sections a frame, two dictionary
## updates each); the perf log's window sums, top and marks are kept always. QC_OLD_TOTALS=1: always kept.
static var totals_on := true
static var marks_on := true   ## (drive round 2) the subtree marks (install)

static func install(parent: Node) -> void:
	installed = true
	var game: Node = parent.get_node_or_null("/root/Game") if parent != null and parent.is_inside_tree() else null
	totals_on = OS.get_environment("QC_OLD_TOTALS") == "1" or game == null or str(game.get("capture_name")) != ""
	# (drive round 2, user OK 11-08) the subtree marks and their object counts only with --perf-log or in a capture (the
	# passive perf log of normal play keeps its fps, frame, main, GPU and section columns; its subtrees column reads "-").
	# QC_OLD_DIAG=1: always, as before; QC_PROC_MARKS=1 / QC_OBJ_MARKS=1 force each on
	var diag := OS.get_environment("QC_OLD_DIAG") == "1" or game == null or str(game.get("capture_name")) != "" \
		or "--perf-log" in (OS.get_cmdline_user_args() + LaunchGuard.file_args())
	marks_on = (diag and OS.get_environment("QC_PROC_MARKS") != "0") or OS.get_environment("QC_PROC_MARKS") == "1"
	_obj_on = (diag and OS.get_environment("QC_OBJ_MARKS") != "0") or OS.get_environment("QC_OBJ_MARKS") == "1"
	start_watchdog()
	start_pipe_sampler()
	# stability round 14: the physics step solves its islands on the pool at high priority, behind the pipeline
	# compilations (also high priority): project.godot gives the headset's pool more threads than cores
	print("[probe] %d cores, worker pool max_threads %s, low-priority ratio %s" % [OS.get_processor_count(),
		ProjectSettings.get_setting_with_override("threading/worker_pool/max_threads"), ProjectSettings.get_setting_with_override("threading/worker_pool/low_priority_thread_ratio")])
	# stability round 15: what the last sessions left compiled (the GPU driver's pipeline cache Godot saves in
	# user://vulkan, the compiled shaders in user://shader_cache): small or missing after a session means it was not
	# saved (the app killed before a save) and everything compiles again in play
	var pc := DirAccess.open("user://vulkan")
	var pcs: Array = []
	if pc != null:
		for f in pc.get_files():
			var fa := FileAccess.open("user://vulkan".path_join(f), FileAccess.READ)
			pcs.append("%s %.1f MB" % [f, fa.get_length() / 1048576.0 if fa != null else -1.0])
	print("[probe] pipeline cache: %s; shader cache %d files" % [", ".join(pcs) if not pcs.is_empty() else "none", _count_files("user://shader_cache", 2)])
	_baker_report_start()
	if ShaderCensus.wanted():
		var sc := ShaderCensus.new()
		sc.name = "ShaderCensus"
		parent.add_child(sc)
	# perf round 72 on High (5): the render thread's mode, decided on the main thread
	RenderThread.init()
	print(RenderThread.describe())
	if spike_ms <= 0.0:
		return
	var first := FrameProbe.new()
	first.name = "FrameProbeFirst"
	first.process_priority = -LAST
	first.process_physics_priority = -LAST
	parent.add_child(first)
	var last := FrameProbe.new()
	last.name = "FrameProbeLast"
	last.is_last = true
	last.process_priority = LAST
	last.process_physics_priority = LAST
	parent.add_child(last)
	# stability round 12: the marks are on by default (QC_PROC_MARKS=0 turns them off), so a slow frame's process time
	# is always named by the subtree it went to (the 10-20 headset session's 12,319 ms frame was "process 12297 ()":
	# no probed section). They print apart ("subtrees (...)") and stay out of the totals and the perf log's columns.
	if marks_on:
		install_marks.call_deferred(parent)
		# the nodes outside priority 0 (process order is by priority first): the vehicles' smoothed visuals run at
		# -10, the VR body and GFX screens at 100
		for pr in [[-1, "^priority<0"], [999, "^priority>0"]]:
			var pm := FrameProbe.new()
			pm.name = "Mark_priority_%d" % pr[0]
			pm.mark_of = str(pr[1])
			pm.process_priority = int(pr[0])
			pm.set_meta("qc_marked", true)
			parent.add_child(pm)
		var t := Timer.new()
		t.wait_time = 10.0
		t.autostart = true
		t.timeout.connect(func() -> void: install_marks(parent))
		parent.add_child(t)
	var tree := parent.get_tree()
	if tree != null:
		tree.process_frame.connect(func() -> void: _pf_us = Time.get_ticks_usec())
	RenderingServer.frame_pre_draw.connect(func() -> void: _r0 = Time.get_ticks_usec())
	# (perf round 72 on High (5): with a render thread the main thread only queues the draw, frame_post_draw comes later
	# as a deferred call, and the render step is not the main thread's: its time reads 0 here, the wait for the render
	# thread falls in "flush" (the render server's sync, before frame_pre_draw), and the perf log's render_cpu_ms /
	# rt_loop_ms come from the render thread itself: RenderThread)
	if not RenderThread.separate:
		RenderingServer.frame_post_draw.connect(func() -> void: _r_us = Time.get_ticks_usec() - _r0)

## Perf round 10 diagnostic (QC_PROC_MARKS=1): marker nodes after each child of the main scene and of its
## QuestWorld / Player (same process priority 0, so a marker runs right after its sibling's whole subtree): each adds
## "mark.<sibling>" = the time since the previous marker, i.e. what that subtree's unprobed _process cost.
## Re-armed every 10 s for children added later.
static var _mark_us := 0
var mark_of := ""
## Main-thread round 5 (11-11, measurement): a mark adds its subtree's time only above this (300 us: a subtree that costs
## 0.25 ms every frame reads 0, and marks inside a subtree (QC_PROC_MARKS_IN) lose most of it). QC_MARK_MIN_US=0: all of it.
static var MARK_MIN_US := int(OS.get_environment("QC_MARK_MIN_US")) if OS.has_environment("QC_MARK_MIN_US") else 300

static func install_marks(main: Node) -> void:
	var parents: Array[Node] = [main]
	for n in ["QuestWorld", "Player"] + Array(OS.get_environment("QC_PROC_MARKS_IN").split(",", false)):
		var c := main.get_node_or_null(n)
		if c != null:
			parents.append(c)
	# stability round 12: the root's children too (the autoloads before the main scene, nodes put on the root later:
	# PtfxManager, VehicleReflections ...): their time went to "Main/^self" or to no mark at all
	var root: Node = main.get_tree().root if main.is_inside_tree() else null
	if root != null and root != main:
		root.set_meta("qc_marked_self", true)
		parents.append(root)
	for p in parents:
		if not p.has_meta("qc_marked_self"):
			# the parent's own _process (before its first child)
			p.set_meta("qc_marked_self", true)
			var ms := FrameProbe.new()
			ms.name = "Mark_self"
			ms.mark_of = "%s/^self" % p.name
			ms.set_meta("qc_marked", true)
			p.add_child(ms)
			p.move_child(ms, 0)
		var kids := p.get_children()
		for i in kids.size():
			var k: Node = kids[i]
			if k is FrameProbe or k.has_meta("qc_marked"):
				continue
			k.set_meta("qc_marked", true)
			var m := FrameProbe.new()
			m.name = "Mark_%s" % k.name
			m.mark_of = "%s/%s" % [p.name, k.name]
			m.set_meta("qc_marked", true)
			p.add_child(m)
			p.move_child(m, k.get_index() + 1)

## Stability round 17 diagnostic: the net ObjectDB growth per mark (the 10-22 headset drive's `objects` column rose
## 46k -> 166k at ~75/s, flat on the desktop soak): every mark adds the objects created minus freed since the
## previous mark to its subtree; FrameProbeFirst's share ("^engine") is what happened outside the process pass
## (physics, render, XR, idle). Every OBJ_REPORT_MS one `[objs]` line lists the largest. QC_OBJ_MARKS=0: off.
const OBJ_REPORT_MS := 60000
static var _obj_on := OS.get_environment("QC_OBJ_MARKS") != "0"
static var _obj_prev := -1
static var _obj_delta := {}
static var _obj_t0 := 0

static func _obj_mark(key: String) -> void:
	var oc := int(Performance.get_monitor(Performance.OBJECT_COUNT))
	if _obj_prev >= 0 and oc != _obj_prev:
		_obj_delta[key] = int(_obj_delta.get(key, 0)) + oc - _obj_prev
	_obj_prev = oc

static func _obj_report() -> void:
	var now := Time.get_ticks_msec()
	if _obj_t0 == 0:
		_obj_t0 = now
		return
	if now - _obj_t0 < OBJ_REPORT_MS:
		return
	var keys := _obj_delta.keys()
	keys.sort_custom(func(a, b): return absi(int(_obj_delta[a])) > absi(int(_obj_delta[b])))
	var total := 0
	for k in keys:
		total += int(_obj_delta[k])
	var parts: PackedStringArray = []
	for k in keys.slice(0, 8):
		parts.append("%s %+d" % [k, int(_obj_delta[k])])
	print("[objs] %.0f s: %+d objects (%d now): %s" % [(now - _obj_t0) / 1000.0, total, _obj_prev, ", ".join(parts)])
	_obj_delta.clear()
	_obj_t0 = now

## Main-thread round (11-10): the probe's own lines ([spike]) are printed by a thread. A print on the main thread waits
## for whatever the log's sinks are doing (the file log's flush under its mutex before this round, a redirected stdout's
## pipe on the desktop): the "probe.self" frames of 15-69 ms in the 11-09 play log, 30-80 ms on the desktop with stdout
## in a file, each in the frame after a slow one, where the probe prints. The line is formatted on the main thread and
## handed over; it reaches the log a few ms later. QC_OLD_PROBE_PRINT=1: printed in the frame, as before.
static var OLD_PROBE_PRINT := OS.get_environment("QC_OLD_PROBE_PRINT") == "1"
static var _say_q := PackedStringArray()
static var _say_m := Mutex.new()
static var _say_sem := Semaphore.new()
static var _say_th: Thread
static var said := 0   ## (tests) lines the printer thread has printed

static func say(line: String) -> void:
	if OLD_PROBE_PRINT:
		print(line)
		return
	if _say_m == null:
		# (a --script run whose first compile of this class failed keeps its static vars at their defaults)
		_say_m = Mutex.new()
		_say_sem = Semaphore.new()
		_say_q = PackedStringArray()
	_say_m.lock()
	_say_q.append(line)
	var start := _say_th == null
	if start:
		_say_th = Thread.new()
	_say_m.unlock()
	if start:
		_say_th.start(_say_loop, Thread.PRIORITY_LOW)
	_say_sem.post()

static var _say_stop := false

static func _say_loop() -> void:
	while not _say_stop:
		_say_sem.wait()
		_say_m.lock()
		var lines := _say_q
		_say_q = PackedStringArray()
		_say_m.unlock()
		for l in lines:
			print(l)
			said += 1

## Stability round 19: the last section added and the last mark passed on the main thread (a stall watchdog, e.g.
## soak_drive's, reads them from another thread: the stuck code is what runs after them).
static var last_section := ""
static var last_mark := ""
## Stability round 20: a breadcrumb (no timing) set before an engine call that might not come back; the stall
## watchdog prints it next to the last section.
static var crumb := ""

static func at(where: String) -> void:
	if OS.get_thread_caller_id() == _main_id:
		crumb = where

## Lead 11-03 (the headset's loading screen froze right after `[mem] load warm-up wait`, the log silent until the app
## was closed): the stall watchdog in every session, not only soak_drive's. After STALL_S without a main-thread frame
## it prints the last section, mark and breadcrumb, again every STALL_REPEAT_S while the stall lasts.
## QC_STALL_WATCH=0 turns it off.
const STALL_S := 3
const STALL_REPEAT_S := 10
static var _wd: Thread

static func start_watchdog() -> void:
	if _wd != null or OS.get_environment("QC_STALL_WATCH") == "0":
		return
	_wd = Thread.new()
	_wd.start(_watchdog, Thread.PRIORITY_LOW)

static var _wd_stop := false

static func _watchdog() -> void:
	var last := -1
	var since := Time.get_ticks_msec()
	var told := 0
	while not _wd_stop:
		# (memory in play, 11-11: the second in tenths, so the quit's join returns within 0.1 s)
		for i in 10:
			OS.delay_msec(100)
			if _wd_stop:
				return
		var f := Engine.get_process_frames()
		var now := Time.get_ticks_msec()
		if f != last:
			if told > 0:
				print("[stall] over: frame %d after %d s" % [f, (now - since) / 1000])
			last = f
			since = now
			told = 0
			continue
		var s := (now - since) / 1000
		if s >= STALL_S and (told == 0 or s - told >= STALL_REPEAT_S):
			told = s
			print("[stall] no frame for %d s: last section %s, last mark %s, crumb %s (frame %d)" % [s, last_section,
				last_mark, crumb, f])
			# (lead 11-03: the load-screen deadlock with the separate render thread: our jobs and loads at the stall)
			if s < STALL_S + STALL_REPEAT_S + 1:
				print(LoaderWatch.stall_dump())
				print("[stall] ped worker at: %s" % PedMaterials.worker_crumb)

func _process(_d: float) -> void:
	var now := Time.get_ticks_usec()
	last_mark = mark_of if mark_of != "" else ("^tail" if is_last else "^first")
	if _obj_on:
		_obj_mark(mark_of if mark_of != "" else ("^tail" if is_last else "^engine"))
		if mark_of == "" and not is_last:
			_obj_report()
	if mark_of != "":
		if _mark_us > 0 and now - _mark_us > MARK_MIN_US:
			add("mark." + mark_of, now - _mark_us)
		_mark_us = now
		return
	_mark_us = now
	if is_last:
		_p_us = now - _p0
		_p_end = now
		return
	# first node of a new frame: report the previous one
	if _frame0 > 0:
		var total := (now - _frame0) / 1000.0
		# after a long frame the next one is submitted with SpaceWarp's skip flag: the runtime must not extrapolate
		# across the gap from motion vectors that are stale by then (G, the 10-14 freeway video at 2:08: the whole
		# upper view smeared into horizontal bands for ~0.4 s under an overpass, the look of ASW extrapolating
		# through a main-thread stall)
		if total > SKIP_WARP_MS:
			SpaceWarp.skip_frame()
		var main_now := (_p_us + _ph_us) / 1000.0
		if total > spike_ms or (main_spike_ms > 0.0 and main_now > main_spike_ms):
			if total > spike_ms:
				spikes += 1
			var parts: Array = []
			var marks: Array = []
			var keys := _sections.keys()
			keys.sort_custom(func(a, b): return _sections[a] > _sections[b])
			for k in keys:
				if int(_sections[k]) < 1000:
					break
				var is_mark := String(k).begins_with("mark.")
				if is_mark and marks.size() < 4:
					marks.append("%s %.0f" % [String(k).trim_prefix("mark."), _sections[k] / 1000.0])
				elif not is_mark and parts.size() < 10:
					parts.append("%s %.0f" % [k, _sections[k] / 1000.0])
			var other := total - (_p_us + _ph_us + _r_us) / 1000.0
			# of "other": deferred calls + queue_free + the render server's sync (process end -> render start),
			# and the physics server's steps (each tick's last physics callback -> the next tick / this frame's start)
			var flush := (_r0 - _p_end) / 1000.0 if _r0 > _p_end else 0.0
			# (stability round 12: the process_frame signal splits the last tick -> this frame's first node: the
			# physics step, then the signal's handlers, i.e. every `await process_frame` coroutine resumed this frame)
			var pf_ok := _pf_us > _ph_end and _pf_us <= now
			var step_end := _pf_us if pf_ok else now
			var step := ((step_end - _ph_end) if _ph_end > _r0 else 0) / 1000.0 + _step_us / 1000.0
			var awaits := (now - _pf_us) / 1000.0 if pf_ok else 0.0
			# stability round 12: what the engine was doing around the frame. "pool lag": a high-priority probe
			# task's wait for a WorkerThreadPool thread (the physics server solves its islands on the pool; pipeline
			# compilations run there too); "pipelines": compilations since the last frame; the physics server's
			# counts. (The 10-20 session's 10,841 ms physics step was neither: the loader threads' concave shape BVH
			# builds, which the physics server runs on the main thread: streamer.gd col_inflight.)
			var lag := pool_lag_ms()
			var pipes := _pipelines() - _pipes0
			# stability round 15: by source (draw = compiled at the draw: the render waited; surface / mesh = queued when
			# an instance or mesh came in; spec = background specialisations; canvas = 2D)
			var by := pipelines_by_source()
			say("[spike] %.0f ms: process %.0f (%s), physics %.0f, render %.0f, other %.0f (flush %.0f, physics step %.0f, pre-physics %.0f, awaits %.0f)%s | pool lag %.0f ms, pipelines +%d (draw %d, surface %d, mesh %d, spec %d, canvas %d), bodies %d pairs %d islands %d" % [
				total, _p_us / 1000.0, ", ".join(parts), _ph_us / 1000.0, _r_us / 1000.0, other, flush, step, _sync_us / 1000.0, awaits,
				(", subtrees (%s)" % ", ".join(marks)) if not marks.is_empty() else "", lag, pipes,
				by[0] - _by0[0], by[1] - _by0[1], by[2] - _by0[2], by[3] - _by0[3], by[4] - _by0[4],
				Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS), Performance.get_monitor(Performance.PHYSICS_3D_COLLISION_PAIRS),
				Performance.get_monitor(Performance.PHYSICS_3D_ISLAND_COUNT)])
		if _frame0 > 0:
			if total >= HITCH2_MS and ThreadTune.WATCH:
				# (QC_STALL_ATTR=1: what the main thread and the traffic's thread were doing over the long frame)
				var sa := ThreadTune.attribute(total, float(Time.get_ticks_msec()))
				if sa != "":
					say("[stall_attr] %.0f ms frame (%s): %s" % [total, hitch_source(_sections, total, 0.0, 0.0, 0.0), sa])
			if total >= HITCH_MS:
				_hitch_note(total, ((_r0 - _p_end) if _r0 > _p_end else 0) / 1000.0,
					((((_pf_us if (_pf_us > _ph_end and _pf_us <= now) else now) - _ph_end) if _ph_end > _r0 else 0) + _step_us) / 1000.0, _r_us / 1000.0,
					((now - _pf_us) / 1000.0) if (_pf_us > _ph_end and _pf_us <= now) else 0.0)
			if stats_on:
				# (freeway main thread 11-12) the frame's busy time as real_drive counts it: process + physics callbacks +
				# physics steps + process end -> render start
				var pf_ok3 := _pf_us > _ph_end and _pf_us <= now
				var ov_step := (((_pf_us if pf_ok3 else now) - _ph_end) if _ph_end > _r0 else 0) + _step_us
				var ov_sync := (_r0 - _p_end) if _r0 > _p_end else 0
				if OLD_PROBE_BOOK:
					_stats_note()
					over_note_frame(_sections, _p_us + _ph_us + ov_step + ov_sync, _p_us, _ph_us, ov_step, ov_sync, _ticks)
				else:
					# (handed over at the frame's end, after the window sums below have read the dictionary)
					_book_item = [_sections, (_p_us + _ph_us) / 1000.0, _p_us + _ph_us + ov_step + ov_sync, _p_us, _ph_us, ov_step, ov_sync, _ticks]
					_book_handed = true
			var keep := totals_on
			# (drive perf round 11-08: the marks' window sums here too, one pass over the sections)
			for k in _sections:
				if String(k).begins_with("mark."):
					_win_marks[k] = int(_win_marks.get(k, 0)) + int(_sections[k])
					continue
				var v := int(_sections[k])
				if keep:
					totals[k] = int(totals.get(k, 0)) + v
					if v > int(worst.get(k, 0)):
						worst[k] = v
				_win_sum[k] = int(_win_sum.get(k, 0)) + v
				if v > _win_top_us:
					_win_top_us = v
					_win_top = k
					_win_sub_frame = true
			if _win_sub_frame:
				_note_sub()
			for k in ["~process", "~physics", "~render"]:
				var v: int = _p_us if k == "~process" else (_ph_us if k == "~physics" else _r_us)
				if v > int(worst.get(k, 0)):
					worst[k] = v
			# main-thread work of the frame (process + physics; the render step's CPU side is counted apart)
			var main_ms := (_p_us + _ph_us) / 1000.0
			if main_ms > 8.0:
				main_over_8 += 1
			if total > 14.0:
				frames_over_14 += 1
			totals["~process"] = int(totals.get("~process", 0)) + _p_us
			totals["~physics"] = int(totals.get("~physics", 0)) + _ph_us
			totals["~render"] = int(totals.get("~render", 0)) + _r_us
			totals["~frame"] = int(totals.get("~frame", 0)) + (now - _frame0)
			total_frames += 1
			_win_frames += 1
			# perf round 72 on High (5): the frame's other main-thread parts for the perf log (as the spike line splits
			# them): the physics server's steps, process end -> render start (the render server's sync: with a render
			# thread, the wait for it), render end -> first physics tick (the XR frame wait), the ticks run
			_win_parts[0] += _p_us
			_win_parts[1] += _ph_us
			_win_parts[2] += _r_us
			_win_parts[3] += (_r0 - _p_end) if _r0 > _p_end else 0
			var pf_ok2 := _pf_us > _ph_end and _pf_us <= now
			_win_parts[4] += ((((_pf_us if pf_ok2 else now) - _ph_end) if _ph_end > _r0 else 0) + _step_us)
			_win_parts[5] += _sync_us
			_win_parts[6] += _ticks
			_win_parts[7] += now - _frame0
			if frame_log_on:
				# (real_drive.gd) per frame: total, process, physics callbacks, physics steps, process end -> render start,
				# render end -> first tick, ticks, the largest section (ms)
				var top_us := 0
				var top_k := ""
				for k in _sections:
					if int(_sections[k]) > top_us and not String(k).begins_with("mark."):
						top_us = int(_sections[k])
						top_k = k
				frame_log.append_array(PackedFloat32Array([(now - _frame0) / 1000.0, _p_us / 1000.0, _ph_us / 1000.0,
					((((_pf_us if pf_ok2 else now) - _ph_end) if _ph_end > _r0 else 0) + _step_us) / 1000.0,
					((_r0 - _p_end) if _r0 > _p_end else 0) / 1000.0, _sync_us / 1000.0, float(_ticks), top_us / 1000.0]))
				frame_log_top.append(top_k)
	if _book_handed:
		# (main-thread round 6) the frame's sections went to the book thread: a fresh dictionary for the next frame
		_book_handed = false
		_sections = {}
		_book_post(_book_item)
		_book_item = []
	else:
		_sections.clear()
	_ph_last = _ph_us
	_ph_us = 0
	_ticks = 0
	_step_us = 0
	_sync_us = 0
	_ph_tick_seen = false
	# (main-thread round 11-10: the parts of probe.self that can wait on something, named when they take over 0.5 ms)
	var tq0 := Time.get_ticks_usec()
	_pipes0 = _pipelines()
	_note_world_pipelines(now)
	var tq1 := Time.get_ticks_usec()
	_pool_probe()
	var tq2 := Time.get_ticks_usec()
	TaskReaper.reap()
	var tq3 := Time.get_ticks_usec()
	_frame0 = now
	_p0 = now
	# (drive perf round 11-08) this node's own work at the frame's start: the last frame's bookkeeping, the probes, the reaper
	add("probe.self", tq3 - now)
	if tq0 - now > 500:
		add("probe.self.book", tq0 - now)
	if tq1 - tq0 > 500:
		add("probe.self.pipes", tq1 - tq0)
	if tq2 - tq1 > 500:
		add("probe.self.pool", tq2 - tq1)
	if tq3 - tq2 > 500:
		add("probe.self.reap", tq3 - tq2)

## The physics steps of this frame's earlier ticks (a frame after a long one runs several)
static var _step_us := 0
## the last render's end -> the first physics callback (the physics server's sync: its command flush, where shapes
## the loader threads made get built; the frame wait / XR wait may also fall here)
static var _sync_us := 0
static var _pf_us := 0   ## the process_frame signal's emission this frame
static var _pipes0 := 0

static var _by0 := PackedInt32Array([0, 0, 0, 0, 0])

## Godot's pipeline-compilation counters: [draw, surface, mesh, specialization, canvas]
## Main-thread round (11-10): reading them waits while a pipeline is compiling on another thread (the renderer's
## counters sit behind the lock a compilation holds): the probe's own reads, every frame, were its "probe.self" frames
## (probe.self.pipes / .book 36-78 ms on the desktop while pipelines compiled; the play log's 15-69 ms). A sampler
## thread reads them every PIPE_SAMPLE_MS and the main thread takes its last sample (at most that old, so a spike
## line's "pipelines +N" can name a compilation one frame late). QC_OLD_PIPE_READ=1: read where asked, as before.
static var OLD_PIPE_READ := OS.get_environment("QC_OLD_PIPE_READ") == "1"
const PIPE_SAMPLE_MS := 8
static var _pipe_th: Thread
static var _pipe_m: Mutex
static var _pipe_last := PackedInt32Array([0, 0, 0, 0, 0])
static var pipe_samples := 0   ## (tests) samples taken by the thread

static func _pipes_read() -> PackedInt32Array:
	return PackedInt32Array([int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_DRAW)),
		int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_SURFACE)), int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_MESH)),
		int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_SPECIALIZATION)), int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_CANVAS))])

static func start_pipe_sampler() -> void:
	if _pipe_th != null or OLD_PIPE_READ:
		return
	_pipe_m = Mutex.new()
	_pipe_last = _pipes_read()
	_pipe_th = Thread.new()
	_pipe_th.start(_pipe_loop, Thread.PRIORITY_LOW)

## Memory in play (11-11): the sampler thread is stopped and joined when the probe's nodes leave the tree (the quit).
## It ran until the process ended: at a quit it called into the engine while that was torn down, a script error on the
## desktop (`Nonexistent function '_pipes_read'` at _pipe_loop, the last lines of a soak's log) and, on the headset's
## release template, the 11-11 bench's last line: `Fatal signal 11 (SIGSEGV) ... in tid (_pipe_loop)` 0.1 s before
## xrEndSession. QC_OLD_PIPE_STOP=1: left running, as before.
## The stall watchdog's thread goes the same way (the same soak logs end with `Cannot call method 'get_process_frames'
## on a null value`: its once-a-second read of the frame counter after the engine singleton was gone).
static var _pipe_stop := false
static func stop_pipe_sampler() -> void:
	if OS.get_environment("QC_OLD_PIPE_STOP") == "1":
		return
	if _pipe_th != null:
		_pipe_stop = true
		_pipe_th.wait_to_finish()
		_pipe_th = null
		_pipe_stop = false
	if _wd != null:
		_wd_stop = true
		_wd.wait_to_finish()
		_wd = null
		_wd_stop = false
	book_stop()
	if _say_th != null:   # (12-24: the printer too: a script thread must not outlive the script language)
		_say_stop = true
		_say_sem.post()
		_say_th.wait_to_finish()
		_say_th = null
		_say_stop = false

## (main-thread round 6) the book thread ends with the game: an empty item wakes it to leave.
static func book_stop() -> void:
	if _bk_th == null:
		return
	_bk_m.lock()
	_bk_q.append(["stop"])
	_bk_m.unlock()
	_bk_sem.post()
	_bk_th.wait_to_finish()
	_bk_th = null

func _exit_tree() -> void:
	if mark_of == "" and is_last:   # (the frame's closing bracket: it leaves with the game, the marks may come and go)
		stop_pipe_sampler()

static func _pipe_loop() -> void:
	while not _pipe_stop:
		OS.delay_msec(PIPE_SAMPLE_MS)
		var v := _pipes_read()   # (may wait for a compilation: here, not on the main thread)
		_pipe_m.lock()
		_pipe_last = v
		pipe_samples += 1
		_pipe_m.unlock()

static func pipelines_by_source() -> PackedInt32Array:
	if _pipe_th == null:
		return _pipes_read()
	_pipe_m.lock()
	var v := _pipe_last
	_pipe_m.unlock()
	return v

## Stability round 15: pipelines compiled in the world (after the first fade-in, QuestWorld calls world_in(); a fast
## travel's loading screen pauses it: world_hold(true / false)). Every WORLD_REPORT_S with new compilations one line:
##   [pipelines] in-world +N (draw a, surface b, mesh c, spec d, canvas e) in the last 30 s, total T since the fade-in;
##   worst render frame R ms (+k compiled in it)
## and at the session's end (perf log close) the totals. The headset's 1-2 s render frames came with +5..+107.
static var WORLD_REPORT_S := float(OS.get_environment("QC_PIPE_REPORT_S")) if OS.has_environment("QC_PIPE_REPORT_S") else 30.0
static var _world_on := false
static var _world_held := false
static var world_total := PackedInt32Array([0, 0, 0, 0, 0])
static var _world_win := PackedInt32Array([0, 0, 0, 0, 0])
static var world_worst_render_ms := 0.0
static var _win_worst_render_ms := 0.0
static var _win_worst_pipes := 0
static var _world_last_report := 0

static func world_in() -> void:
	if _world_on:
		return
	_world_on = true
	_world_last_report = Time.get_ticks_usec()
	MemStats.milestone("world in")   # (memory round 7)
	print("[pipelines] world in: %d compiled before it (draw %d, surface %d, mesh %d, spec %d, canvas %d)" % (
		[_pipelines()] + Array(pipelines_by_source())))
	_cache_scan_start()

## Shaders compiled (not pipelines): Godot writes each shader version it had to compile (a shader-cache miss: a code
## it has not compiled before on this device, i.e. after a new APK or a code made at run time) to user://shader_cache.
## A new shader's first draw waits for that compile (desktop: 130-270 ms a world shader, probe_shader_compile.gd);
## the files written since the fade-in are the in-world compiles. Counted on a worker (a few thousand files).
static var _cache_base := -1
static var _cache_now := -1
static var _cache_task := -1
static var _cache_reported := 0

static func _cache_scan_start() -> void:
	if _cache_task != -1 and not WorkerThreadPool.is_task_completed(_cache_task):
		return
	if _cache_task != -1:
		WorkerThreadPool.wait_for_task_completion(_cache_task)
	_cache_task = WorkerThreadPool.add_task(_cache_scan, false, "shader cache count")

static func _cache_scan() -> void:
	var n := _count_files("user://shader_cache", 2)
	if _cache_base < 0:
		_cache_base = n
	_cache_now = n
	_baker_scan()

## Shader baker (converter/FORMATS.md "Shader baker"): the export's baked shaders are in res://.godot/shader_cache
## (<shader>/<group sha256>/<code sha1>.vulkan.cache); Godot reads user://shader_cache first, then those, and
## compiles (and writes to user://shader_cache) only what neither has. At startup one line:
##   [shader_baker] baked: yes, N files (M scene shaders in G groups, K other) | baked: no
## then, with the in-world counts (every QC_PIPE_REPORT_S when it changed):
##   [shader_baker] t=.. compiled at run time since startup N: in baked groups a (codes not in the bake list),
##   in other groups b (<shader>/<group> ...: not baked, or the device's defines differ from the export's)
## b > 0 for SceneForwardMobileShaderRD means the bake's group hashes do not match the device: nothing baked is used.
static var _baked_groups := {}       ## "<shader>/<group>" -> files baked
static var _user_start := {}         ## user://shader_cache relative paths at startup
static var _user_start_done := false
static var baked_files := 0
static var _baker_line := ""
static var _baker_task := -1

static func _baker_report_start() -> void:
	var root := "res://.godot/shader_cache"
	var d := DirAccess.open(root)
	var scene := 0
	var groups := 0
	var other := 0
	if d != null:
		for sh in d.get_directories():
			var ds := DirAccess.open(root.path_join(sh))
			if ds == null:
				continue
			for g in ds.get_directories():
				var n := DirAccess.get_files_at(root.path_join(sh).path_join(g)).size()
				_baked_groups["%s/%s" % [sh, g]] = n
				baked_files += n
				if sh == "SceneForwardMobileShaderRD":
					scene += n
					groups += 1
				else:
					other += n
	if baked_files > 0:
		print("[shader_baker] baked: yes, %d files (%d scene shaders in %d groups, %d other)" % [baked_files, scene, groups, other])
	else:
		print("[shader_baker] baked: no (%s)" % ("no res://.godot/shader_cache" if d == null else "empty"))
	_baker_task = WorkerThreadPool.add_task(_baker_start_scan, false, "shader baker start scan")

static func _baker_start_scan() -> void:
	_user_start = _user_cache_paths()
	_user_start_done = true

static func _user_cache_paths() -> Dictionary:
	var out := {}
	var root := "user://shader_cache"
	var d := DirAccess.open(root)
	if d == null:
		return out
	for sh in d.get_directories():
		for g in DirAccess.get_directories_at(root.path_join(sh)):
			for f in DirAccess.get_files_at(root.path_join(sh).path_join(g)):
				out["%s/%s/%s" % [sh, g, f]] = true
	return out

## (on the cache-count worker) the run-time compiles since startup, by whether their group was baked
static func _baker_scan() -> void:
	if not _user_start_done:
		return
	var now := _user_cache_paths()
	var in_baked := 0
	var other := {}
	var n := 0
	for p in now:
		if _user_start.has(p):
			continue
		n += 1
		var sg := String(p).get_base_dir()
		if _baked_groups.has(sg):
			in_baked += 1
		else:
			other[sg] = int(other.get(sg, 0)) + 1
	var parts: Array = []
	for k in other:
		parts.append("%s x%d" % [k, other[k]])
	parts.sort()
	_baker_line = "compiled at run time since startup %d: in baked groups %d (codes not in the bake list), in other groups %d (%s)" % [
		n, in_baked, n - in_baked, ", ".join(parts.slice(0, 6)) if not parts.is_empty() else "-"]

static var _baker_printed := ""

static func _baker_print() -> void:
	if _baker_line != "" and _baker_line != _baker_printed:
		_baker_printed = _baker_line
		print("[shader_baker] t=%.1f %s" % [Time.get_ticks_msec() / 1000.0, _baker_line])

static func _count_files(dir: String, depth: int) -> int:
	var d := DirAccess.open(dir)
	if d == null:
		return 0
	var n := d.get_files().size()
	if depth > 0:
		for sub in d.get_directories():
			n += _count_files(dir.path_join(sub), depth - 1)
	return n

## shaders compiled since the fade-in (-1: not counted yet)
static func world_shader_compiles() -> int:
	return _cache_now - _cache_base if _cache_base >= 0 and _cache_now >= 0 else -1

static func world_hold(on: bool) -> void:
	_world_held = on

## In play: after the first fade-in and not behind a fast travel's loading screen.
static func world_is_in() -> bool:
	return _world_on and not _world_held

static func _note_world_pipelines(now: int) -> void:
	var by := pipelines_by_source()
	if _world_on and not _world_held and _frame0 > 0:
		var n := 0
		for i in 5:
			var d := by[i] - _by0[i]
			_world_win[i] += d
			world_total[i] += d
			n += d
		var r := _r_us / 1000.0
		if r > _win_worst_render_ms:
			_win_worst_render_ms = r
			_win_worst_pipes = n
		world_worst_render_ms = maxf(world_worst_render_ms, r)
		if now - _world_last_report > WORLD_REPORT_S * 1e6:
			_world_last_report = now
			var w := 0
			for v in _world_win:
				w += v
			var sc := world_shader_compiles()
			if w > 0 or sc > _cache_reported:
				print("[pipelines] t=%.1f in-world +%d (draw %d, surface %d, mesh %d, spec %d, canvas %d) in the last %.0f s, %d since the fade-in; worst render frame %.0f ms (+%d compiled in it); shaders compiled since the fade-in %d" % [
					Time.get_ticks_msec() / 1000.0, w, _world_win[0], _world_win[1], _world_win[2], _world_win[3], _world_win[4], WORLD_REPORT_S, world_total_sum(),
					_win_worst_render_ms, _win_worst_pipes, sc])
				_cache_reported = maxi(sc, 0)
			_baker_print()   # (the last scan's)
			_cache_scan_start()
			_world_win = PackedInt32Array([0, 0, 0, 0, 0])
			_win_worst_render_ms = 0.0
			_win_worst_pipes = 0
	_by0 = by

static func world_total_sum() -> int:
	var t := 0
	for v in world_total:
		t += v
	return t

static func _pipelines() -> int:
	var by := pipelines_by_source()
	return by[0] + by[1] + by[2] + by[3] + by[4]

## Pool lag: one tiny high-priority WorkerThreadPool task in flight at a time (submitted at a frame's start); the
## time it waited for a worker. While one is still waiting, the lag is how long it has waited so far.
static var _lag_submit := 0
static var _lag_started := 0      ## (written by the worker)
static var _lag_last_ms := 0.0
static var lag_worst_ms := 0.0    ## since window_reset (the perf log)

static func _pool_probe() -> void:
	if _lag_submit > 0 and _lag_started == 0:
		return   # the last one has not run yet
	if _lag_submit > 0:
		_lag_last_ms = (_lag_started - _lag_submit) / 1000.0
		lag_worst_ms = maxf(lag_worst_ms, _lag_last_ms)
	LoaderWatch.collect_probe(_lag_id)   # (12-24: one task a frame was left in the pool for the session)
	_lag_started = 0
	_lag_submit = Time.get_ticks_usec()
	_lag_id = WorkerThreadPool.add_task(_lag_task, true, "frame probe lag")

static var _lag_id := -1

static func _lag_task() -> void:
	_lag_started = Time.get_ticks_usec()

static func pool_lag_ms() -> float:
	if _lag_submit > 0 and _lag_started == 0:
		var w := (Time.get_ticks_usec() - _lag_submit) / 1000.0
		lag_worst_ms = maxf(lag_worst_ms, w)
		return w
	return _lag_last_ms

## Main-thread round (11-10): a per-frame log for a capture (real_drive.gd): FRAME_LOG_N floats a frame (the frame, process,
## physics callbacks, physics steps, process end -> render start, render end -> first tick, ticks, the largest section),
## and that section's name. Off in play.
const FRAME_LOG_N := 8
static var frame_log_on := false
static var frame_log := PackedFloat32Array()
static var frame_log_top := PackedStringArray()

## Per-section sums over frames (quest_bench: reset at a segment's start, averaged at its end).
static var totals: Dictionary = {}
static var total_frames := 0

## Per-section worst single frame (usec) since reset_totals; frames whose process + physics went over 8 ms,
## frames over 14 ms in all (quest_bench: the hitch gate on the desktop proxy).
static var worst: Dictionary = {}
static var main_over_8 := 0
static var frames_over_14 := 0

## The largest single-frame section since window_reset (PerfLog's rows): [name, usec]
static var _win_top := ""
static var _win_top_us := 0

## stability round 7: inside the frame that set the window's top, its largest part ("<top>.<part>", else the
## largest other section): which part of `weapons` / `population.physics` the device's long frames were
static var _win_sub := ""
static var _win_sub_us := 0
static var _win_sub_frame := false

static func _note_sub() -> void:
	_win_sub_frame = false
	_win_sub = ""
	_win_sub_us = 0
	var any := ""
	var any_us := 0
	for k in _sections:
		if k == _win_top or String(k).begins_with("mark."):
			continue
		var v := int(_sections[k])
		if String(k).begins_with(_win_top + ".") and v > _win_sub_us:
			_win_sub = k
			_win_sub_us = v
		elif v > any_us:
			any = k
			any_us = v
	if _win_sub == "":
		_win_sub = any
		_win_sub_us = any_us

## Main-thread ms of the last frame's process step plus this frame's physics ticks (read mid-frame by PerfLog;
## over a window it sums to the main thread's process + physics time). 0 when not installed.
## (perf round 72 on High (5): it read _ph_us, which the first node zeroes before PerfLog reads it in the same process
## pass, so the perf log's main_ms was the process time alone since perf round 10; _ph_last is that frame's physics)
static func main_ms_last() -> float:
	return (_p_us + _ph_last) / 1000.0

static var _ph_last := 0

## perf round 72 on High (3): every section's sum over the PerfLog window (usec) and the window's frames: the perf
## log's `sections` column (the window's mean per frame of the largest ones), so a passive session shows the
## steady-state split (radar, HUD movies, population, streamer, weather, lights ...) and not only the spikes
static var _win_sum: Dictionary = {}
static var _win_frames := 0

## "name:ms|name:ms|..." of the n largest window means per frame (ms, 2 decimals; no commas: one CSV field)
static func window_means(n: int = 12) -> String:
	if _win_frames == 0:
		return "-"
	var keys := _win_sum.keys()
	keys.sort_custom(func(a, b): return _win_sum[a] > _win_sum[b])
	var parts: PackedStringArray = []
	for k in keys.slice(0, n):
		parts.append("%s:%.2f" % [k, _win_sum[k] / 1000.0 / _win_frames])
	return "|".join(parts)

## perf round 72 on High (5): the window's main-thread parts, usec summed over its frames: process, physics callbacks,
## render step (pre -> post draw), process end -> render start (the sync: with a render thread, the wait for it),
## the physics server's steps, render end -> first tick (the XR frame wait), physics ticks, frame time
static var _win_parts := PackedInt64Array([0, 0, 0, 0, 0, 0, 0, 0])
## the subtree marks' sums over the window (usec; "mark.<subtree>")
static var _win_marks: Dictionary = {}

## "process,physics,render,sync,step,xr_wait,ticks" per frame over the window (ms; ticks as a mean count)
static func window_parts() -> String:
	if _win_frames == 0:
		return "-1,-1,-1,-1,-1,-1,-1"
	var f := float(_win_frames)
	return "%.2f,%.2f,%.2f,%.2f,%.2f,%.2f,%.2f" % [_win_parts[0] / 1000.0 / f, _win_parts[1] / 1000.0 / f,
		_win_parts[2] / 1000.0 / f, _win_parts[3] / 1000.0 / f, _win_parts[4] / 1000.0 / f, _win_parts[5] / 1000.0 / f,
		_win_parts[6] / f]

## "subtree:ms|..." of the n largest subtree marks' window means per frame (what each child of Main / QuestWorld /
## Player / the root cost in _process, its own probed sections included)
static func window_marks(n: int = 12) -> String:
	if _win_frames == 0 or _win_marks.is_empty():
		return "-"
	var keys := _win_marks.keys()
	keys.sort_custom(func(a, b): return _win_marks[a] > _win_marks[b])
	var parts: PackedStringArray = []
	for k in keys.slice(0, n):
		parts.append("%s:%.2f" % [String(k).trim_prefix("mark."), _win_marks[k] / 1000.0 / _win_frames])
	return "|".join(parts)

static func window_reset() -> void:
	_win_sum.clear()
	_win_marks.clear()
	_win_parts = PackedInt64Array([0, 0, 0, 0, 0, 0, 0, 0])
	_win_frames = 0
	_win_top = ""
	_win_top_us = 0
	_win_sub = ""
	_win_sub_us = 0

static func window_top() -> Array:
	return [_win_top if _win_top != "" else "-", _win_top_us]

static func window_sub() -> Array:
	return [_win_sub if _win_sub != "" else "-", _win_sub_us]

static func reset_totals() -> void:
	totals = {}
	total_frames = 0
	worst = {}
	main_over_8 = 0
	frames_over_14 = 0
	hitch_reset()

## -- Play-session hitches (11-10 night): the long frames of a leg by source ------------------------------------------
## A frame of HITCH_MS or more is counted under its source: the most specific main-thread section that explains it
## (of the sections with at least half of the largest one's time, the smallest: `population` 412 / `population.peds`
## 411 / `ped.dup` 380 counts as ped.dup), or, when no section holds a third of the frame, the frame's own part
## (~flush: the wait for the render thread, ~step: the physics server, ~render, ~awaits: coroutines, ~other). The `w.` sections (another
## thread's time) are never a source. hitch_report(): frames >= 50 / >= 100 ms, a minute, the worst, per source.
const HITCH_MS := 50.0
const HITCH2_MS := 100.0
static var hitch_t0 := 0
static var hitch_n := [0, 0]
static var hitch_worst_ms := 0.0
static var hitch_by := {}   ## source -> [frames >= 50 ms, frames >= 100 ms, worst ms]

static func hitch_reset() -> void:
	hitch_t0 = Time.get_ticks_msec()
	hitch_n = [0, 0]
	hitch_worst_ms = 0.0
	hitch_by = {}

## The source of a frame of `total_ms` with these sections (usec) and parts (ms).
static func hitch_source(sections: Dictionary, total_ms: float, flush_ms: float, step_ms: float, render_ms: float, awaits_ms: float = 0.0) -> String:
	var top_us := 0
	for k in sections:
		var ks := String(k)
		if ks.begins_with("mark.") or ks.begins_with("w."):
			continue
		if int(sections[k]) > top_us:
			top_us = int(sections[k])
	if top_us / 1000.0 < total_ms / 3.0:
		# (~awaits: the coroutines resumed by the frame signal; in a capture, the capture's own segment report)
		var parts := {"~flush": flush_ms, "~step": step_ms, "~render": render_ms, "~awaits": awaits_ms}
		var best := "~other"
		var best_ms := total_ms / 3.0
		for k in parts:
			if float(parts[k]) > best_ms:
				best_ms = float(parts[k])
				best = k
		return best
	var src := ""
	var src_us := 0
	for k in sections:
		var ks := String(k)
		if ks.begins_with("mark.") or ks.begins_with("w."):
			continue
		var v := int(sections[k])
		if v * 2 >= top_us and (src == "" or v < src_us or (v == src_us and ks.length() > src.length())):
			src = ks
			src_us = v
	return src

static func _hitch_note(total_ms: float, flush_ms: float, step_ms: float, render_ms: float, awaits_ms: float = 0.0) -> void:
	hitch_n[0] += 1
	if total_ms >= HITCH2_MS:
		hitch_n[1] += 1
	hitch_worst_ms = maxf(hitch_worst_ms, total_ms)
	var src := hitch_source(_sections, total_ms, flush_ms, step_ms, render_ms, awaits_ms)
	var e: Array = hitch_by.get(src, [0, 0, 0.0])
	e[0] += 1
	if total_ms >= HITCH2_MS:
		e[1] += 1
	e[2] = maxf(float(e[2]), total_ms)
	hitch_by[src] = e

## "secs=.. >=50ms: n (x a min) >=100ms: n (y a min) worst=.. | source n50/n100/worst, ..." since the last reset.
static func hitch_report(n: int = 16) -> String:
	var secs := maxf((Time.get_ticks_msec() - hitch_t0) / 1000.0, 0.001)
	var keys := hitch_by.keys()
	keys.sort_custom(func(a, b): return float(hitch_by[a][2]) > float(hitch_by[b][2]))
	var parts: Array = []
	for k in keys.slice(0, n):
		parts.append("%s %d/%d/%.0f" % [k, hitch_by[k][0], hitch_by[k][1], hitch_by[k][2]])
	return "secs=%.1f >=50ms: %d (%.1f a min) >=100ms: %d (%.1f a min) worst=%.0f | %s" % [secs, hitch_n[0], hitch_n[0] * 60.0 / secs,
		hitch_n[1], hitch_n[1] * 60.0 / secs, hitch_worst_ms, ", ".join(parts)]

## "name ms, ..." of the n sections with the largest single-frame cost.
static func worst_report(n: int = 12) -> String:
	var keys := worst.keys()
	keys.sort_custom(func(a, b): return worst[a] > worst[b])
	var parts: Array = []
	for k in keys.slice(0, n):
		parts.append("%s %.1f" % [k, worst[k] / 1000.0])
	return ", ".join(parts)

## "name ms, ..." of the n largest sections' mean per frame.
static func mean_report(n: int = 14) -> String:
	if total_frames == 0:
		return ""
	var keys := totals.keys()
	keys.sort_custom(func(a, b): return totals[a] > totals[b])
	var parts: Array = []
	for k in keys.slice(0, n):
		parts.append("%s %.2f" % [k, totals[k] / 1000.0 / total_frames])
	return ", ".join(parts)

## Frontload round (converter/FORMATS.md "Frontload: main thread and ready-made assets"): QC_FRONTLOAD=0 runs every
## change of that round as before it (A / B runs in one build: the desktop is shared with pack builds)
static var frontload := OS.get_environment("QC_FRONTLOAD") != "0"

## Frontload round: per-section mean and p95 per frame (the main-thread budget table). Off unless a capture turns it
## on (stats_on, quest_bench: --bench-sections=1, or QC_SECTION_STATS=1): every frame's sections (the subtree marks
## too, as "mark.<subtree>") and its main-thread ms are kept until stats_reset(); stats_report() ranks them.
static var stats_on := OS.get_environment("QC_SECTION_STATS") == "1"
static var _st_vals: Dictionary = {}     ## section -> Array of the frames' usec (frames it ran in)
static var _st_main := PackedFloat32Array()
static var _st_frames := 0

static func stats_reset() -> void:
	book_sync()
	over_reset()
	_st_vals = {}
	_st_main = PackedFloat32Array()
	_st_frames = 0

static func _stats_note() -> void:
	_stats_note_of(_sections, (_p_us + _ph_us) / 1000.0)

static func _stats_note_of(sections: Dictionary, main_ms: float) -> void:
	_st_frames += 1
	_st_main.append(main_ms)
	for k in sections:
		if not _st_vals.has(k):
			_st_vals[k] = []   # (an Array: a reference; a packed array in a dictionary is copied on read)
		(_st_vals[k] as Array).append(int(sections[k]))

## Main-thread round 6 (11-15): a capture's per-frame statistics (stats_on: the section table and the frames-over
## classes, two passes over the frame's ~120 sections with a dictionary update each: probe.self.book, 0.71 ms a frame
## on the headset's freeway) are kept by a thread of their own. The frame's sections dictionary is handed over whole
## (the main thread starts the next frame with a new one) and the thread adds it to the same tables in the same
## order; every reader (stats_rows, over_rows, over_report, stats_reset) first waits until the thread has taken every
## frame handed to it. The same numbers; only captures keep these statistics (play never did).
## QC_OLD_PROBE_BOOK=1: kept on the main thread in the frame, as before.
static var OLD_PROBE_BOOK := OS.get_environment("QC_OLD_PROBE_BOOK") == "1"
static var _book_handed := false
static var _book_item: Array = []
static var _bk_q: Array = []
static var _bk_m: Mutex
static var _bk_sem: Semaphore
static var _bk_th: Thread
static var _bk_pending := 0   ## frames handed over and not yet added (under _bk_m)
static var book_frames := 0    ## (tests) frames the thread has added

static func _book_post(item: Array) -> void:
	if _bk_m == null:
		_bk_m = Mutex.new()
		_bk_sem = Semaphore.new()
	if _bk_th == null:
		_bk_th = Thread.new()
		_bk_th.start(_book_loop, Thread.PRIORITY_LOW)
	_bk_m.lock()
	_bk_q.append(item)
	_bk_pending += 1
	_bk_m.unlock()
	_bk_sem.post()

static func _book_loop() -> void:
	while true:
		_bk_sem.wait()
		_bk_m.lock()
		var item: Array = _bk_q.pop_front() if not _bk_q.is_empty() else []
		_bk_m.unlock()
		if item.is_empty():
			continue
		if item.size() == 1:
			return   # (book_stop)
		var secs: Dictionary = item[0]
		_stats_note_of(secs, float(item[1]))
		over_note_frame(secs, int(item[2]), int(item[3]), int(item[4]), int(item[5]), int(item[6]), int(item[7]))
		_bk_m.lock()
		_bk_pending -= 1
		book_frames += 1
		_bk_m.unlock()

## Waits until the book thread has added every frame handed to it (the statistics' readers; a few ms at most).
static func book_sync() -> void:
	if _bk_m == null:
		return
	var t0 := Time.get_ticks_msec()
	while true:
		_bk_m.lock()
		var n := _bk_pending
		_bk_m.unlock()
		if n <= 0 or Time.get_ticks_msec() - t0 > 5000:
			return
		OS.delay_usec(200)

## Freeway main thread (11-12, measurement; with stats_on): what the frames over the 45 fps slot hold that the others
## do not. Every frame's sections are summed into one of two classes by the frame's busy time (process + physics
## callbacks and steps + the sync before the render: real_drive's busy_ms): over OVER_MS (22.2: the slot at 45 fps;
## QC_OVER_MS=<ms>) or not. over_report(): the count, each class's mean busy time, physics ticks, callbacks and sync, and
## per section its mean in the frames over minus its mean in the others, with the share of the frames over in which
## it took 1 ms or more ("streamer +1.90 (58 %)": the frames over hold 1.9 ms more streamer than the others, and
## 58 % of them hold a streamer part). The sections nest (population holds population.peds holds peds.spawn), so the
## excesses do not add up; the subtree marks ("mark.") do, with ~physics, ~step and ~sync.
static var OVER_MS := float(OS.get_environment("QC_OVER_MS")) if OS.has_environment("QC_OVER_MS") else 22.2
static var _ov_sum := [{}, {}]            ## [the others, the frames over]: section -> usec
static var _ov_hit := {}                  ## section -> frames over in which it took >= 1 ms
static var _ov_n := PackedInt64Array([0, 0])
static var _ov_parts := [PackedInt64Array([0, 0, 0, 0, 0, 0]), PackedInt64Array([0, 0, 0, 0, 0, 0])]   ## busy, process, physics, step, sync, ticks

static func over_reset() -> void:
	_ov_sum = [{}, {}]
	_ov_hit = {}
	_ov_n = PackedInt64Array([0, 0])
	_ov_parts = [PackedInt64Array([0, 0, 0, 0, 0, 0]), PackedInt64Array([0, 0, 0, 0, 0, 0])]

## One frame into its class (apart from the probe's own state: the test calls it with made-up frames).
static func over_note_frame(sections: Dictionary, busy_us: int, p_us: int, ph_us: int, step_us: int, sync_us: int, ticks: int) -> void:
	var c := 1 if busy_us > int(OVER_MS * 1000.0) else 0
	_ov_n[c] += 1
	var pt: PackedInt64Array = _ov_parts[c]
	pt[0] += busy_us
	pt[1] += p_us
	pt[2] += ph_us
	pt[3] += step_us
	pt[4] += sync_us
	pt[5] += ticks
	_ov_parts[c] = pt
	var d: Dictionary = _ov_sum[c]
	for k in sections:
		var v := int(sections[k])
		d[k] = int(d.get(k, 0)) + v
		if c == 1 and v >= 1000:
			_ov_hit[k] = int(_ov_hit.get(k, 0)) + 1

## [[section, excess ms, share of the frames over with >= 1 ms of it, mean ms in the frames over, mean ms in the others]]
## by excess, largest first (the n largest).
static func over_rows(n: int = 40) -> Array:
	book_sync()
	var rows: Array = []
	if _ov_n[1] == 0:
		return rows
	var keys := {}
	for k in _ov_sum[0]:
		keys[k] = true
	for k in _ov_sum[1]:
		keys[k] = true
	for k in keys:
		var a := int((_ov_sum[1] as Dictionary).get(k, 0)) / 1000.0 / _ov_n[1]
		var b := int((_ov_sum[0] as Dictionary).get(k, 0)) / 1000.0 / maxi(_ov_n[0], 1)
		rows.append([k, a - b, float(int(_ov_hit.get(k, 0))) / _ov_n[1], a, b])
	rows.sort_custom(func(x, y): return x[1] > y[1])
	return rows.slice(0, n)

static func over_report(n: int = 40) -> String:
	book_sync()
	if _ov_n[0] + _ov_n[1] == 0:
		return "no frames"
	var names := ["busy", "~process", "~physics", "~step", "~sync", "ticks"]
	var parts: PackedStringArray = []
	for i in names.size():
		parts.append("%s %.2f / %.2f" % [names[i], int(_ov_parts[1][i]) / (1.0 if i == 5 else 1000.0) / maxi(_ov_n[1], 1),
			int(_ov_parts[0][i]) / (1.0 if i == 5 else 1000.0) / maxi(_ov_n[0], 1)])
	var secs: PackedStringArray = []
	for r in over_rows(n):
		secs.append("%s %+.2f (%d %%)" % [r[0], r[1], roundi(float(r[2]) * 100.0)])
	return "%d of %d frames over %.1f ms (in them / in the others: %s); a section's ms in them minus in the others (share of them with 1 ms or more of it): %s" % [
		_ov_n[1], _ov_n[0] + _ov_n[1], OVER_MS, ", ".join(parts), ", ".join(secs)]

## p95 of `vals` over `frames` frames (the frames a section did not run in count as 0).
static func p95_of(vals: PackedInt32Array, frames: int) -> float:
	if vals.is_empty() or frames <= 0:
		return 0.0
	var s := vals.duplicate()
	s.sort()
	var rank := int(ceil(frames * 0.05))   # the rank-th largest of the frames
	if rank > s.size():
		return 0.0
	return float(s[s.size() - rank])

## [[section, mean ms, p95 ms, max ms, frames run]] by mean, plus "~main" (process + physics) first.
static func stats_rows(n: int = 30) -> Array:
	book_sync()
	var rows: Array = []
	if _st_frames == 0:
		return rows
	var m := _st_main.duplicate()
	m.sort()
	var tot := 0.0
	for v in _st_main:
		tot += v
	rows.append(["~main", tot / _st_frames, m[mini(int(m.size() * 0.95), m.size() - 1)], m[-1], _st_frames])
	var body: Array = []
	for k in _st_vals:
		var vals := PackedInt32Array(_st_vals[k] as Array)
		var sum := 0
		var mx := 0
		for v in vals:
			sum += v
			mx = maxi(mx, v)
		body.append([k, sum / 1000.0 / _st_frames, p95_of(vals, _st_frames) / 1000.0, mx / 1000.0, vals.size()])
	body.sort_custom(func(a, b): return a[1] > b[1])
	return rows + body.slice(0, n)

static func stats_report(n: int = 30) -> String:
	var parts: Array = []
	for r in stats_rows(n):
		parts.append("%s %.2f/%.2f/%.1f" % [r[0], r[1], r[2], r[3]])
	return ", ".join(parts)

## Perf round 72 on High (6): the subtree marks (~80 nodes) time `_process` only; their `_physics_process` returned at
## once, an empty script call each per physics tick. They no longer physics-process at all (the first / last probes
## still do). QC_MARK_PHYSICS=1: as before.
static var MARK_PHYSICS := OS.get_environment("QC_MARK_PHYSICS") == "1"

func _ready() -> void:
	if mark_of != "" and not MARK_PHYSICS:
		set_physics_process(false)

func _physics_process(_d: float) -> void:
	if mark_of != "":
		return
	var now := Time.get_ticks_usec()
	if is_last:
		_ph_us += now - _ph0
		_ph_end = now
	else:
		_ticks += 1
		if _ph_tick_seen:
			_step_us += now - _ph_end   # (the previous tick's step: a frame after a long one runs several ticks)
		else:
			# the first tick's sync (the physics server's command flush: shapes the loader threads made) since the
			# last frame's render
			var end := _r0 + _r_us if _r0 > _p_end else _p_end
			if end > 0 and now > end:
				_sync_us = now - end
		_ph_tick_seen = true
		_ph0 = now

static var _ph_tick_seen := false
static var _ticks := 0   ## physics ticks this frame
