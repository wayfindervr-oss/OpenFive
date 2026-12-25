class_name MemBudget
extends Node
## The Quest memory budget (stability round 7). The 10-19 headset session was killed by the system's memory
## limit ("Process com.questcity.game has died: fg TOP", no tombstone) ~9 min in, after a drive from the city past
## Bolingbroke; the Quest 3 gives an app roughly 5-6 GB of its 8 GB before the low-memory killer takes the
## foreground app. Every CHECK_S this node measures MemStats.total_mb() (Godot's static allocations + the
## renderer's GPU memory, or the resident set when larger) and:
##   - always: the audio cache stays a byte-capped LRU (GtaAudioBank.trim, 96 MB);
##   - over SOFT_MB (pressure 1): a smaller audio cap, the traffic drops vehicle models out of the schedule and idle
##     for 45 s (TrafficPopulation.trim_models: pooled cars, template, textures, engine banks), the streamer drops the units it keeps warm
##     but does not show at once (Streamer.memory_pressure);
##   - over HARD_MB (pressure 2): the audio cap a quarter, idle vehicle models after 5 s.
## Leaves a margin under the kill: SOFT 3.6 GB, HARD 4.3 GB (QC_MEM_SOFT / QC_MEM_HARD or `--mem-soft=` /
## `--mem-hard=` in MB). Each pressure change prints one `[mem]` line; the perf log carries the counters
## (MemStats.COLUMNS, `mem_trims`).

## Perf round 10: the headset's own numbers. The 10-20 sessions (release ff850a0, the first with working device
## memory columns) ran at a proportional set (MemStats.rss_mb: android.os.Debug.getPss, GPU memory included on the
## Quest's unified memory) of 4.8 -> 5.9-6.2 GB for 18 min of free roam without being killed, while static (native
## heap) + video read 5.1 GB: the old 3.6 / 4.3 GB lines (fitted to the desktop's static + video) kept the game in
## hard trimming in 126 of 142 rows, churning vehicle models and units. On Android the lines are on the PSS:
## soft 5.4 GB, hard 6.0 GB (under the 6.2 GB the sessions survived; the 10-19 kill had no memory column, so
## the kill line itself is still unmeasured). The desktop keeps the static + video lines.
const CHECK_S := 2.0
const SOFT_MB := 3600.0
const HARD_MB := 4300.0
## Stability round 19: the 10-24 session was killed by the OS ("swap low") at a PSS of ~5.95 GB after 20 min at pressure 1,
## never reaching the 6.0 GB hard line: the kill line is under it. Soft 5.0 / hard 5.6 GB now.
const SOFT_MB_ANDROID := 5000.0
const HARD_MB_ANDROID := 5600.0

static var trims := 0
static var pressure := 0
static var soft_mb := SOFT_MB
static var hard_mb := HARD_MB
static var last_total_mb := 0.0

var _t := 0.0
var _trim_task := -1
var _trim_n := 0
var _trim_main := OS.get_environment("QC_MEM_TRIM_MAIN") == "1" or not FrameProbe.frontload

func _exit_tree() -> void:
	if _trim_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_trim_task)
		_trim_task = -1

func _ready() -> void:
	var args := OS.get_cmdline_user_args() + LaunchGuard.file_args()
	var android := OS.has_feature("android")
	soft_mb = float(OS.get_environment("QC_MEM_SOFT")) if OS.has_environment("QC_MEM_SOFT") else (SOFT_MB_ANDROID if android else SOFT_MB)
	hard_mb = float(OS.get_environment("QC_MEM_HARD")) if OS.has_environment("QC_MEM_HARD") else (HARD_MB_ANDROID if android else HARD_MB)
	soft_mb = LaunchGuard.num(args, "--mem-soft=", soft_mb, 500.0, 16000.0)
	hard_mb = maxf(LaunchGuard.num(args, "--mem-hard=", hard_mb, 500.0, 16000.0), soft_mb)
	if "--no-mem-purge" in args:
		_purge_on = false
	# memory round 4 (11-01): `--mem-deep=<s>`: once, at that time, the script-held memory by holder (mem_deep.gd;
	# seconds of main thread on the headset: a diagnostics session only)
	# (memory in play, 11-11: `--mem-deep=240,1200`: at each of those times, for what a session's holders grew by)
	for part in LaunchGuard.raw(args, "--mem-deep=").split(",", false):
		if part.strip_edges().is_valid_float():
			_deep_times.append(int(clampf(float(part), 0.0, 100000.0) * 1000.0))
	_deep_at_ms = int(_deep_times.pop_front()) if not _deep_times.is_empty() else -1
	process_mode = Node.PROCESS_MODE_ALWAYS
	# memory in play (11-11): the renderer allocator's A/B file named in the log, and retired when it is days old
	preload("res://scripts/core/vma_cfg_guard.gd").check()

func _process(dt: float) -> void:
	_t -= dt
	if _t > 0.0:
		return
	_t = CHECK_S
	var t0 := Time.get_ticks_usec()
	var total := MemStats.total_mb()
	last_total_mb = total
	FrameProbe.add("mem_budget.measure", Time.get_ticks_usec() - t0)
	var p := 2 if total > hard_mb else (1 if total > soft_mb else 0)
	# hysteresis: back down only 5 % under the line
	if p < pressure and total > (soft_mb if pressure == 1 else hard_mb) * 0.95:
		p = pressure
	if p != pressure:
		print("[mem] %.0f MB (static %.0f, video %.0f, rss %.0f): pressure %d -> %d" % [total, MemStats.static_mb(),
			MemStats.video_mb(), MemStats.rss_mb(), pressure, p])
		pressure = p
	_apply()
	_breakdown_line()
	_effect_line(total)
	_objects_line()
	FrameProbe.add("mem_budget", Time.get_ticks_usec() - t0)

## Memory round 10-31: once a minute on the headset, where the PSS is (MemStats' getMemoryInfo summary and the native heap).
var _bd_next := 0
func _breakdown_line() -> void:
	if not OS.has_feature("android") or Time.get_ticks_msec() < _bd_next or MemStats.breakdown_mb("summary.graphics") < 0.0:
		return
	_bd_next = Time.get_ticks_msec() + 60000
	print("[mem] pss %.0f MB: native heap %.0f (malloc allocated %.0f of %.0f mapped; Godot static %s), graphics %.0f (renderer %.0f), code %.0f, java %.0f, other %.0f, system %.0f, stack %.0f; swap %.0f; pressure %d, trims %d" % [
		MemStats.rss_mb(), MemStats.breakdown_mb("summary.native-heap"), MemStats.native_mb(), MemStats.native_size_mb(),
		MemStats.static_text(), MemStats.breakdown_mb("summary.graphics"), MemStats.video_mb(),
		MemStats.breakdown_mb("summary.code"), MemStats.breakdown_mb("summary.java-heap"), MemStats.breakdown_mb("summary.private-other"),
		MemStats.breakdown_mb("summary.system"), MemStats.breakdown_mb("summary.stack"), MemStats.breakdown_mb("summary.total-swap"),
		pressure, trims])
	# memory round 4 (11-01): "system" is getTotalPss minus the resident private rows, i.e. mostly the swapped-out pages
	# (zram) of the native heap; this line says what the native heap and the graphics mappings hold
	print("[mem] native: %s" % MemStats.native_line())

## Memory round (11-02): once a minute (every platform), what the object count is made of and the counters of this
## round's leaks: `[mem] objects O (+d/min; nodes N, orphan nodes X); untaken loads U now (counted C: by
## owner; last: paths); ptfx effects E, curves K`. The 11-01 headset session's objects went 27k -> 61k with nodes and
## resources flat: the desktop census (tools/obj_census) named finished threaded loads nobody took (the engine's
## request tokens, each holding its resource) and the particle library's curves. A few counters read: < 0.05 ms.
const OBJECTS_LINE_MS := 60000
var _obj_next := 0
var _obj_prev := -1
func _objects_line() -> void:
	var now := Time.get_ticks_msec()
	if now < _obj_next:
		return
	var t0 := Time.get_ticks_usec()
	_obj_next = now + OBJECTS_LINE_MS
	var objs := int(Performance.get_monitor(Performance.OBJECT_COUNT))
	var d := objs - _obj_prev if _obj_prev >= 0 else 0
	_obj_prev = objs
	var by := PackedStringArray()
	for k in LoaderWatch.untaken_by:
		by.append("%s %d" % [k, LoaderWatch.untaken_by[k]])
	# (not the resource count: Performance's OBJECT_RESOURCE_COUNT takes ResourceCache's lock, which the loader threads
	# hold for milliseconds: this line took 4-17 ms with it; the perf log row has the count)
	print("[mem] objects %d (%+d/min; nodes %d, orphan nodes %d); untaken loads %d now (counted %d%s%s); ptfx effects %d, curves %d (%d made)" % [
		objs, d, int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
		int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)), LoaderWatch.untaken_now(), LoaderWatch.untaken,
		(": " + ", ".join(by)) if not by.is_empty() else "",
		("; last: " + ", ".join(LoaderWatch.untaken_paths)) if not LoaderWatch.untaken_paths.is_empty() else "",
		PtfxLibrary.effects_count(), PtfxCurve.live_shared(), PtfxCurve.made])
	print("[mem] %s" % growth_line(now))
	FrameProbe.add("mem_budget.objects", Time.get_ticks_usec() - t0)

## Memory round 7 (11-02): once a minute with the objects line, the counters the next headset log needs: the native heap
## (malloc in use on Android, the sampler's last value; Godot static elsewhere) and the pipelines compiled, each with its
## change per minute (the 11-02 session's malloc grew +25 MB/min with objects flat; windows with pipeline compiles grew
## ~8x the others: the driver's share, if any, shows as MB per pipeline), and the vehicle templates (held, metas still
## carrying the unmerged CPU meshes: 0 unless QC_VEH_UNMERGED=1, models whose cut parts are held). Counters only.
var _gr_prev := []   ## [msec, native MB, pipelines]
func growth_line(now: int) -> String:
	var nat := MemStats.native_mb() if OS.has_feature("android") else OS.get_static_memory_usage() / 1048576.0
	var pipes := FrameProbe._pipelines()
	var dn := 0.0
	var dp := 0.0
	if _gr_prev.size() == 3 and now > int(_gr_prev[0]):
		var mins := (now - int(_gr_prev[0])) / 60000.0
		dn = (nat - float(_gr_prev[1])) / mins
		dp = (pipes - int(_gr_prev[2])) / mins
	_gr_prev = [now, nat, pipes]
	return "growth: native %.0f MB (%+.0f/min), pipelines %d (%+.0f/min); vehicle templates %d (unmerged metas %d), cut parts held %d models" % [
		nat, dn, pipes, dp, GtaVehicleModel._templates.size(), GtaVehicleModel.unmerged_kept, GtaVehicleModel._part_data.size()]

## Memory round 10-31: does trimming free anything? The 10-29 session sat at pressure 2 from 142 s to its kill (861 s)
## with 929 trims and the PSS flat at 6.0-6.2 GB. Once a minute while under pressure: the trims by kind since the last
## line and the measured total then and now.
var _fx_next := 0
var _fx_total := -1.0
var _fx_counts := {}   ## kind -> trims since the last line
var _p_since := 0
var _fx_refetched := 0

func _count(kind: String, n: int) -> int:
	if n > 0:
		_fx_counts[kind] = int(_fx_counts.get(kind, 0)) + n
	return n

func _effect_line(total: float) -> void:
	var now := Time.get_ticks_msec()
	if pressure == 0:
		_p_since = now
		_fx_total = -1.0
		_fx_counts.clear()
		return
	if _fx_total < 0.0:
		_fx_total = total
		_fx_next = now + 60000
		return
	if now < _fx_next:
		return
	var parts := PackedStringArray()
	for k in _fx_counts:
		parts.append("%s %d" % [k, int(_fx_counts[k])])
	# memory round 2 (10-31): the held streams now (the old figure was a running sum of every pass's keeps, which read like
	# a growing list) and the audio re-reads after an eviction in the last minute (the churn GtaAudioBank's hot files stop)
	print("[mem] budget: pressure %d for %.0f s; trims in the last minute: %s (audio streams held by players: %d, re-read after eviction: %d); total %.0f -> %.0f MB (%+.0f)" % [
		pressure, (now - _p_since) / 1000.0, ", ".join(parts) if not parts.is_empty() else "none", GtaAudioBank.held_now,
		GtaAudioBank.refetched - _fx_refetched, _fx_total, total, total - _fx_total])
	# memory round 3 (10-31): what the audio cache's bytes are (the 10-31 session: +165 MB at a radio tune)
	print("[mem] audio cache %.0f MB, largest: %s" % [GtaAudioBank.cached_bytes() / 1048576.0, GtaAudioBank.largest(3)])
	_fx_refetched = GtaAudioBank.refetched
	_fx_total = total
	_fx_counts.clear()
	_fx_next = now + 60000

func _apply() -> void:
	# the audio cache: a byte-capped LRU (GtaAudioBank.trim); under pressure a smaller cap and idle time
	var idle := GtaAudioBank.IDLE_MS if pressure == 0 else (60000 if pressure == 1 else 15000)
	var cap := GtaAudioBank.CAP_BYTES / (1 if pressure == 0 else (2 if pressure == 1 else 4))
	# frontload round: the LRU pass on a worker (one at a time; the evicted streams are freed there), the pending
	# prefetch tasks collected here (QC_MEM_TRIM_MAIN=1: all of it on the main thread, before)
	GtaAudioBank.trim_pending()
	if _trim_main:
		trims += _count("audio", GtaAudioBank.trim_lru(idle, cap))
	elif _trim_task < 0 or WorkerThreadPool.is_task_completed(_trim_task):
		if _trim_task >= 0:
			FrameProbe.wait_task(_trim_task, "mem_budget")
		trims += _count("audio", _trim_n)   # (the last pass's, finished)
		_trim_n = 0
		_trim_task = LoaderWatch.add_task(func() -> void: _trim_n = GtaAudioBank.trim_lru(idle, cap), false, "audio cache trim")
	if pressure > 0:
		trims += _count("weapon models", HeldWeapon.trim_cache(pressure))
	# memory round 10-31: script ped models no ScriptPed uses any more (their textures and part templates)
	trims += _count("script ped models", ScriptPed.trim(120000 if pressure == 0 else (30000 if pressure == 1 else 10000)))
	# memory round 10-31: vehicle models no vehicle uses that the traffic does not pool (parked, air / sea, trains, ...)
	var pop := get_parent().get_node_or_null("Population")
	var traffic: Object = pop.get("traffic") if pop != null else null
	var keep: Dictionary = traffic.get("_pool") if traffic != null and traffic.get("_pool") is Dictionary else {}
	CutsceneData._reap()   # (a finished cutscene's let-go read holds its data)
	trims += _count("vehicle models", GtaVehicleModel.trim_idle(get_tree(), 180000 if pressure == 0 else (60000 if pressure == 1 else 30000), keep))
	var qw := get_parent().get_node_or_null("QuestWorld")
	var sm: Node = qw.get("streamer") if qw != null else null
	if sm != null and "memory_pressure" in sm:
		sm.set("memory_pressure", pressure)
	_purge()
	if _deep_at_ms > 0 and Time.get_ticks_msec() >= _deep_at_ms:
		_deep_at_ms = int(_deep_times.pop_front()) if not _deep_times.is_empty() else -1
		print("[mem] deep: %s" % preload("res://scripts/core/mem_deep.gd").report(get_tree().root, 60))
		var m := get_parent()
		if m != null:
			MemCensus.dump(m, "mem-deep")

var _deep_at_ms := -1
var _deep_times: Array = []   ## the later `--mem-deep=` times (ms)

## Memory round 4 (11-01): under pressure, at most once every PURGE_S, the allocator returns its free pages to the
## system (NativeMem.purge: scudo's M_PURGE_ALL / M_PURGE) on a worker. The trims above free memory into the
## allocator, which keeps the pages for reuse (and the kernel keeps them, swapped out, in the session's PSS).
## QC_MEM_PURGE=0: off.
const PURGE_S := 60.0
var _purge_task := -1
var _purge_next := 0
static var purges := 0
static var purge_freed_mb := 0.0
var _purge_on := OS.get_environment("QC_MEM_PURGE") != "0" and ClassDB.class_exists("NativeMem")

func _purge() -> void:
	if _purge_task >= 0:
		if not WorkerThreadPool.is_task_completed(_purge_task):
			return
		FrameProbe.wait_task(_purge_task, "mem_budget.purge")
		_purge_task = -1
	if not _purge_on or pressure == 0 or Time.get_ticks_msec() < _purge_next:
		return
	_purge_next = Time.get_ticks_msec() + int(PURGE_S * 1000.0)
	_purge_task = LoaderWatch.add_task(func() -> void:
		var a: Dictionary = ClassDB.class_call_static("NativeMem", "mallinfo_stats")
		var t0 := Time.get_ticks_usec()
		var r := int(ClassDB.class_call_static("NativeMem", "purge"))
		var b: Dictionary = ClassDB.class_call_static("NativeMem", "mallinfo_stats")
		purges += 1
		var d := (int(a.get("fordblks", 0)) - int(b.get("fordblks", 0))) / 1048576.0
		purge_freed_mb += d
		print("[mem] purge %d: result %d in %.1f ms, allocator free %.0f -> %.0f MB" % [purges, r, (Time.get_ticks_usec() - t0) / 1000.0,
			int(a.get("fordblks", 0)) / 1048576.0, int(b.get("fordblks", 0)) / 1048576.0]), false, "malloc purge")
	# (the traffic trims its idle vehicle models itself while pressure > 0: TrafficPopulation.trim_models)
