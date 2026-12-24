class_name MemStats
extends RefCounted
## Memory counters (stability round 7: the 10-19 headset session was killed by the Quest's memory limit ~6 min
## into a drive from the city to Sandy Shores, and the perf log had no memory columns). One sample = the process
## (resident set on Android / Linux, Godot's own static allocations, the GPU memory the renderer allocated) and
## what the systems hold that can grow on a long drive: streamed units / texture pages / collision, population
## tiles, pooled peds and cars, the ped / vehicle templates and their texture caches, audio and engine PCM caches,
## weapon models. perf_log.gd writes it every row; MemBudget (mem_budget.gd) reads `total_mb()`.

## Resident set (MB) from /proc/self/statm (Linux); -1 elsewhere (the desktop harness samples the process from
## outside: tools/soak.ps1). Android: the 10-19 headset logs read -1 here: Godot's Android FileAccess opens an
## absolute path only inside the app's own storage (the Java side's StorageScope: /proc is UNKNOWN, so the open
## fails). There the sampler below reads the process's proportional set (android.os.Debug.getPss(), the same
## kernel accounting as the resident set, shared pages split) on a worker every SAMPLE_MS.
static func rss_mb() -> float:
	if OS.has_feature("android"):
		_refresh_android()
		return _rss_cache
	if not OS.has_feature("linuxbsd"):
		return -1.0
	return _statm_mb()

static func _statm_mb() -> float:
	var f := FileAccess.open("/proc/self/statm", FileAccess.READ)
	if f == null:
		return -1.0
	var parts := f.get_line().split(" ", false)
	if parts.size() < 2:
		return -1.0
	return float(parts[1]) * 4096.0 / 1048576.0

## Godot's own allocations (MB): every Memory::alloc_static, i.e. the engine's CPU-side memory. Builds without
## memory tracking report 0 (the headset logs' static_mb 0): on Android then the native heap in use
## (android.os.Debug.getNativeHeapAllocatedSize(): Godot allocates through malloc).
static func static_mb() -> float:
	var s := OS.get_static_memory_usage()
	if s <= 0 and OS.has_feature("android"):
		_refresh_android()
		return maxf(_native_cache, 0.0)
	return s / 1048576.0

## Android sampler: the JNI calls (getPss walks the process's page tables: milliseconds for a multi-GB process)
## run on a WorkerThreadPool task (engine threads are attached to the JVM), at most one every SAMPLE_MS; the
## counters read the last sample. android.os.Debug is wrapped once on the main thread (JavaClassWrapper's class
## cache is not locked).
const SAMPLE_MS := 2000
static var _rss_cache := -1.0
static var _native_cache := -1.0
static var _avail_cache := -1.0
static var _sample_ms := -SAMPLE_MS
static var _task := -1
static var _debug_cls: Object = null
static var _jni_tried := false
## Memory round 10-31: where the PSS goes on the headset (the 10-29 session: PSS 6.1 GB against Godot's static 1.7 GB +
## the renderer's 1.5 GB). Every sample: the native heap (malloc: Godot's own allocations, the drivers', the GDExtensions',
## the allocator's free pages) allocated and mapped; every BREAKDOWN_MS the process's dumpsys-meminfo summary
## (android.os.Debug.getMemoryInfo: native heap / graphics / code / Java / other PSS, swap), read on the worker.
const BREAKDOWN_MS := 30000
static var _meminfo_cls: Object = null
static var _native_size_cache := -1.0
static var _breakdown := {}            ## summary key -> MB (last read)
static var _breakdown_ms := -BREAKDOWN_MS
const BREAKDOWN_KEYS := ["summary.native-heap", "summary.graphics", "summary.code", "summary.java-heap",
	"summary.private-other", "summary.system", "summary.stack", "summary.total-swap"]

static func _refresh_android() -> void:
	if _task >= 0:
		if not WorkerThreadPool.is_task_completed(_task):
			return
		FrameProbe.wait_task(_task, "mem_stats")
		_task = -1
	var now := Time.get_ticks_msec()
	if now - _sample_ms < SAMPLE_MS:
		return
	_sample_ms = now
	if not _jni_tried:
		_jni_tried = true
		if Engine.has_singleton("JavaClassWrapper"):
			_debug_cls = Engine.get_singleton("JavaClassWrapper").call("wrap", "android.os.Debug")
			_meminfo_cls = Engine.get_singleton("JavaClassWrapper").call("wrap", "android.os.Debug$MemoryInfo")
		if _debug_cls == null:
			push_warning("[mem] android.os.Debug not reachable through JavaClassWrapper: rss / static columns stay -1")
	_task = LoaderWatch.add_task(_sample_android, false, "MemStats sample")

static func _sample_android() -> void:
	var rss := _statm_mb()   # (in case the platform's FileAccess opens /proc after all)
	if _debug_cls != null:
		if rss < 0.0:
			rss = float(_debug_cls.call("getPss")) / 1024.0   # KB
		_native_cache = float(_debug_cls.call("getNativeHeapAllocatedSize")) / 1048576.0
		_native_size_cache = float(_debug_cls.call("getNativeHeapSize")) / 1048576.0
		var now := Time.get_ticks_msec()
		if _meminfo_cls != null and now - _breakdown_ms >= BREAKDOWN_MS:
			_breakdown_ms = now
			# (JavaClassWrapper names a class's constructor after the part of its name past the last dot)
			var mi: Variant = _meminfo_cls.call("Debug$MemoryInfo")
			if not mi is Object:
				_meminfo_cls = null   # (not constructible here: no breakdown, and no error every 30 s)
				print("[mem] android.os.Debug.MemoryInfo not constructible: no PSS breakdown columns")
			else:
				_debug_cls.call("getMemoryInfo", mi)
				var b := {}
				for k in BREAKDOWN_KEYS:
					b[k] = float(str((mi as Object).call("getMemoryStat", k))) / 1024.0   # KB
				_breakdown = b
			_sample_native()   # (memory round 4)
	_rss_cache = rss
	_avail_cache = _meminfo_avail_mb()

## MemAvailable from /proc/meminfo (MB), -1 when not readable.
static func _meminfo_avail_mb() -> float:
	var f := FileAccess.open("/proc/meminfo", FileAccess.READ)
	if f == null:
		return -1.0
	while not f.eof_reached():
		var line := f.get_line()
		if line.begins_with("MemAvailable:"):
			return float(line.split(" ", false)[1]) / 1024.0
	return -1.0

## Android: the native heap's allocated / mapped MB (-1 elsewhere or before the first sample).
static func native_mb() -> float:
	if not OS.has_feature("android"):
		return -1.0
	_refresh_android()
	return _native_cache

static func native_size_mb() -> float:
	if not OS.has_feature("android"):
		return -1.0
	_refresh_android()
	return _native_size_cache

## Android: one summary row of the last getMemoryInfo (MB), -1 when not read.
static func breakdown_mb(key: String) -> float:
	return float(_breakdown.get(key, -1.0))

## Memory round 4 (11-01): the native heap beyond Godot's (the 10-31 16:40 session: malloc 3.6-3.9 GB against Godot's
## static 1.5-1.65 GB). Read on the sampler's worker every BREAKDOWN_MS on Android (NativeMem, libysc: the process's
## smaps summed by mapping kind, mallinfo, scudo's malloc_info by size class) and from the libraries' own counters
## (YscVmNative / Avm1Native mem_stats: their C++ heaps), every sample.
static var _smaps := {}                ## kind -> [rss, pss, private_dirty, swap, swap_pss, mappings] KB (last read)
static var _mallinfo := {}
static var _alloc_hist := PackedInt64Array()   ## scudo: [count, bytes] for <=32, <=64, <=128, <=256, <=1K, <=4K, <=64K, more
static var _alloc_total := PackedInt64Array([-1, -1])
static var _native_mem_ok := -1
const HIST_EDGES := [32, 64, 128, 256, 1024, 4096, 65536]

static func _has_native_mem() -> bool:
	if _native_mem_ok < 0:
		_native_mem_ok = 1 if ClassDB.class_exists("NativeMem") else 0
	return _native_mem_ok == 1

## scudo's malloc_info: `<alloc size="S" count="N"/>` lines (bionic) -> the histogram and totals.
static func _parse_malloc_info(t: String) -> void:
	if t.is_empty():
		return
	var h := PackedInt64Array()
	h.resize(16)
	var re := RegEx.create_from_string("<alloc size=\"(\\d+)\" count=\"(\\d+)\"")
	var n := 0
	var b := 0
	for m in re.search_all(t):
		var s := int(m.get_string(1))
		var c := int(m.get_string(2))
		var k := 0
		while k < HIST_EDGES.size() and s > int(HIST_EDGES[k]):
			k += 1
		h[k * 2] += c
		h[k * 2 + 1] += c * s
		n += c
		b += c * s
	if n > 0:
		_alloc_hist = h
		_alloc_total = PackedInt64Array([n, b])

## Android, the sampler's worker: smaps by kind, mallinfo, malloc_info.
static func _sample_native() -> void:
	if not _has_native_mem():
		return
	_smaps = ClassDB.class_call_static("NativeMem", "smaps_by_kind")
	_mallinfo = ClassDB.class_call_static("NativeMem", "mallinfo_stats")
	_parse_malloc_info(str(ClassDB.class_call_static("NativeMem", "malloc_info_text")))

## A library's C++ heap (MB) from its mem_stats (-1 when the library is older than round 4).
static func ysc_heap_mb() -> float:
	if _ysc_host == null or not is_instance_valid(_ysc_host):
		_ysc_host = null
		var ml := Engine.get_main_loop() as SceneTree
		var scene: Node = ml.current_scene if ml != null else null
		if scene != null:
			_ysc_host = scene.get_node_or_null("ScriptHost")
	var host := _ysc_host
	var vm: Variant = host.get("vm") if host != null else null
	if vm is Object and (vm as Object).has_method("mem_stats"):
		var d: Dictionary = (vm as Object).call("mem_stats")
		return float(d.get("heap_bytes", -1048576)) / 1048576.0
	return -1.0
static var _ysc_host: Node = null

static func avm1_heap_mb() -> float:
	if ClassDB.class_has_method("Avm1Native", "mem_stats"):
		var a: Dictionary = ClassDB.class_call_static("Avm1Native", "mem_stats")
		return float(a.get("heap_bytes", -1048576)) / 1048576.0
	return -1.0

## smaps: the sum (MB) of one field (0 rss, 1 pss, 2 private dirty, 3 swap, 4 swap pss) over the kinds whose name
## starts with any of `prefixes`; -1 when not read.
static func smaps_mb(prefixes: Array, field: int) -> float:
	if _smaps.is_empty():
		return -1.0
	var s := 0
	for k: String in _smaps:
		for p: String in prefixes:
			if k.begins_with(p):
				s += int((_smaps[k] as PackedInt64Array)[field])
				break
	return s / 1024.0

## The renderer's own split (MB): RenderingDevice's texture / buffer bytes and the VMA allocation total.
static func rd_mb(kind: int) -> float:
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		return -1.0
	return rd.get_memory_usage(kind) / 1048576.0

## Memory round 5 (11-01): the device memory the renderer's allocator (VMA) holds: its memory blocks and dedicated
## allocations, of which `rd_vma_mb` (MEMORY_TOTAL) is the part in use. The custom engine's patch 0003 reports it
## (RenderingDevice MEMORY_QC_DEVICE_BLOCKS = 3); the stock engine answers 0.
const MEMORY_QC_DEVICE_BLOCKS := 3
static func vma_blocks_mb() -> float:
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		return -1.0
	return rd.get_memory_usage(MEMORY_QC_DEVICE_BLOCKS as RenderingDevice.MemoryType) / 1048576.0

## Memory round 7 (11-02): one `[mem] load <step> at <s>: native <MB> (+<MB>), Godot static <MB|n/a>, pipelines <n>
## (+<n>), objects <n>` line at the load's steps (QuestWorld: packs mounted, manifest, world built; the loading
## screen's warm-up start and end, the fade-in). The 11-02 headset log's malloc was 1.4 GB (a sample from the first
## 20-48 s) and 2.75 GB at 52 s, with nothing in between: these lines place the jump. Android reads malloc in use now
## (android.os.Debug.getNativeHeapAllocatedSize on the main thread: a mallinfo, about a millisecond; a few calls a
## session); elsewhere it is Godot's static memory.
static var _ms_prev := -1.0
static var _ms_pipes := 0
static func milestone(step: String) -> void:
	var nat := -1.0
	if OS.has_feature("android"):
		if _debug_cls == null and not _jni_tried and Engine.has_singleton("JavaClassWrapper"):
			_refresh_android()   # (wraps android.os.Debug on this, the main thread, and starts the sampler)
		if _debug_cls != null:
			# Crash round (11-06, FORMATS "Engine FPS round (11-06)"): JavaClassWrapper calls are not thread-safe; two
			# SIGBUS tombstones (Ref<JavaObject>::unref in JavaClass::_call_method on a pool thread, 17:37 / 21:10)
			# had this main-thread call racing the sampler task's. While the task runs, its last value is used.
			# QC_OLD_MEM_JNI=1: the call regardless, as before.
			if _task >= 0 and not WorkerThreadPool.is_task_completed(_task) and OS.get_environment("QC_OLD_MEM_JNI") != "1":
				nat = _native_cache
			else:
				nat = float(_debug_cls.call("getNativeHeapAllocatedSize")) / 1048576.0
	else:
		nat = OS.get_static_memory_usage() / 1048576.0
	var pipes := FrameProbe._pipelines()
	print("[mem] load %s at %.1f s: native %.0f MB (%+.0f), Godot static %s, pipelines %d (%+d), objects %d" % [step,
		Time.get_ticks_msec() / 1000.0, nat, nat - _ms_prev if _ms_prev >= 0.0 else 0.0, static_text(), pipes, pipes - _ms_pipes,
		int(Performance.get_monitor(Performance.OBJECT_COUNT))])
	_ms_prev = nat
	_ms_pipes = pipes

## Godot's static allocations for the log lines: a release template does not track them (always 0): "n/a".
static func static_text() -> String:
	var s := OS.get_static_memory_usage()
	return "%.0f MB" % (s / 1048576.0) if s > 0 else "n/a (release build)"

## One line: where the native heap goes. `walk` (desktop diagnostic) also walks every Windows process heap.
static func native_line(walk := false) -> String:
	var parts := PackedStringArray()
	parts.append("Godot static %s" % static_text())
	parts.append("libysc heap %.1f MB, libavm1 heap %.1f MB" % [ysc_heap_mb(), avm1_heap_mb()])
	parts.append("renderer: textures %.0f, buffers %.0f, VMA allocations %.0f MB, VMA blocks %.0f MB" % [rd_mb(RenderingDevice.MEMORY_TEXTURES),
		rd_mb(RenderingDevice.MEMORY_BUFFERS), rd_mb(RenderingDevice.MEMORY_TOTAL), vma_blocks_mb()])
	parts.append("audio cache %.1f MB, engine PCM %.1f MB" % [GtaAudioBank.cached_bytes() / 1048576.0, GtaEngineAudio.pcm_cache_mb()])
	if not _mallinfo.is_empty():
		parts.append("mallinfo allocated %.0f, free %.0f, mapped %.0f MB" % [int(_mallinfo.get("uordblks", 0)) / 1048576.0,
			int(_mallinfo.get("fordblks", 0)) / 1048576.0, (int(_mallinfo.get("arena", 0)) + int(_mallinfo.get("hblkhd", 0))) / 1048576.0])
	if _alloc_total[0] > 0:
		var hp := PackedStringArray()
		for k in HIST_EDGES.size() + 1:
			if _alloc_hist[k * 2] > 0:
				hp.append("%s %dk/%.0f MB" % [("<=%d" % HIST_EDGES[k]) if k < HIST_EDGES.size() else "more", _alloc_hist[k * 2] / 1000,
					_alloc_hist[k * 2 + 1] / 1048576.0])
		parts.append("malloc blocks %dk (%.0f MB, mean %d B): %s" % [_alloc_total[0] / 1000, _alloc_total[1] / 1048576.0,
			_alloc_total[1] / maxi(_alloc_total[0], 1), " ".join(hp)])
	if not _smaps.is_empty():
		var keys := _smaps.keys()
		keys.sort_custom(func(a, b): return int(_smaps[a][0]) + int(_smaps[a][3]) > int(_smaps[b][0]) + int(_smaps[b][3]))
		var sp := PackedStringArray()
		for k in keys.slice(0, 14):
			var e: PackedInt64Array = _smaps[k]
			sp.append("%s rss %.0f swap %.0f pss %.0f" % [k, e[0] / 1024.0, e[3] / 1024.0, (e[1] + e[4]) / 1024.0])
		parts.append("smaps (MB, resident / swapped / pss incl. swap): " + ", ".join(sp))
	if walk and _has_native_mem():
		var w: Dictionary = ClassDB.class_call_static("NativeMem", "heap_walk")
		if not w.is_empty():
			var bp := PackedStringArray()
			var by: Dictionary = w["by_size"]
			for k in by:
				var e: PackedInt64Array = by[k]
				if e[0] > 0:
					bp.append("<=%s %dk/%.0f MB" % [k, e[0] / 1000, e[1] / 1048576.0])
			parts.append("process heaps: %dk busy blocks %.0f MB (+%.0f MB headers), %.0f MB free; by size: %s" % [int(w["busy"]) / 1000,
				int(w["busy_bytes"]) / 1048576.0, int(w["overhead_bytes"]) / 1048576.0, int(w["free_bytes"]) / 1048576.0, " ".join(bp)])
	return "; ".join(parts)

## Diagnostic (QC_MEMTRACE=1, Game): a thread printing `[memtrace] <s> static <MB> (+<MB>) objects <n>` every 0.5 s
## while static memory moved by over 8 MB; the log lines between two prints are what it went to (the load's steps
## block the main thread for seconds, so a main-loop sampler would miss them).
static var _trace: Thread
static func start_trace() -> void:
	if _trace != null:
		return
	_trace = Thread.new()
	_trace.start(func() -> void:
		var last := 0.0
		while Engine.get_main_loop() != null:
			OS.delay_msec(500)
			var s := OS.get_static_memory_usage() / 1048576.0
			if absf(s - last) > 8.0:
				print("[memtrace] %.1f s static %.0f MB (%+.0f) objects %d" % [Time.get_ticks_msec() / 1000.0, s, s - last,
					int(Performance.get_monitor(Performance.OBJECT_COUNT))])
				last = s)

## GPU memory the renderer allocated (MB): textures, buffers, render targets.
static func video_mb() -> float:
	return Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0

## What the budget measures (MB): Godot's static + the renderer's GPU memory (on the Quest both live in the
## same 8 GB), or the resident set when that is larger (driver and native heaps Godot does not count).
static func total_mb() -> float:
	return maxf(static_mb() + video_mb(), rss_mb())

## System memory still available to apps (MB), -1 when unknown.
static func avail_mb() -> float:
	var mi := OS.get_memory_info()
	var a := int(mi.get("available", -1))
	if a >= 0:
		return a / 1048576.0
	if OS.has_feature("android"):
		_refresh_android()
		return _avail_cache
	return -1.0

## The perf log's memory columns (perf_log.gd HEADER_MEM), in that order.
const COLUMNS := "rss_mb,static_mb,video_mb,tex_mb,buf_mb,sys_avail_mb,objects,resources,nodes,orphans," \
	+ "units,unit_tex_mb,cols,pop_tiles,peds_pool,cars_pool,ped_tpl,ped_tex,veh_tpl,veh_tex,audio_cache,audio_mb,pcm_mb,weapon_models,mem_trims,mem_pressure,bare_surfaces," 	+ "native_mb,native_size_mb,pss_native_mb,pss_graphics_mb,pss_code_mb,pss_java_mb,pss_other_mb,pss_system_mb,swap_mb," \
	+ "ysc_heap_mb,avm1_heap_mb,rd_vma_mb,scudo_rss_mb,scudo_swap_mb,kgsl_rss_mb,so_rss_mb,malloc_blocks_k,rd_blocks_mb"

static func row(main: Node) -> String:
	var qw: Node = main.get_node_or_null("QuestWorld") if main else null
	var sm: Node = qw.get("streamer") if qw != null else null
	var pop: Node = main.get_node_or_null("Population") if main else null
	var units := -1
	var unit_tex := -1.0
	var cols := -1
	if sm != null:
		units = (sm.get("_st") as Dictionary).size()
		unit_tex = float(sm.get("_tex_mb"))
		cols = (sm.get("_cols") as Dictionary).size()
	var tiles := -1
	var peds_pool := -1
	var cars_pool := -1
	if pop != null:
		var d: Variant = pop.get("data")
		if d is PopData:
			tiles = (d as PopData).tiles_loaded.size()
		var pp: Node = pop.get("peds")
		if pp != null:
			peds_pool = pooled_count(pp.get("_pool")) + (pp.get("peds") as Array).size()
		var tp: Node = pop.get("traffic")
		if tp != null:
			cars_pool = pooled_count(tp.get("_pool")) + (tp.get("agents") as Array).size()
	return "%.0f,%.0f,%.0f,%.0f,%.0f,%.0f,%d,%d,%d,%d,%d,%.0f,%d,%d,%d,%d,%d,%d,%d,%d,%d,%.0f,%.1f,%d,%d,%d,%d,%.0f,%.0f,%.0f,%.0f,%.0f,%.0f,%.0f,%.0f,%.0f,%.1f,%.1f,%.0f,%.0f,%.0f,%.0f,%.0f,%d,%.0f" % [
		rss_mb(), static_mb(), video_mb(),
		Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) / 1048576.0,
		Performance.get_monitor(Performance.RENDER_BUFFER_MEM_USED) / 1048576.0, avail_mb(),
		int(Performance.get_monitor(Performance.OBJECT_COUNT)), int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT)),
		int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)), int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)),
		units, unit_tex, cols, tiles, peds_pool, cars_pool,
		AmbientPed._templates.size(), PedMaterials._textures.size(),
		GtaVehicleModel._templates.size(), VehicleMaterials._textures.size(),
		GtaAudioBank.cache_size(), GtaAudioBank.cached_bytes() / 1048576.0, GtaEngineAudio.pcm_cache_mb(), HeldWeapon._models.size(), MemBudget.trims,
		MemBudget.pressure, preload("res://scripts/world/streamer.gd").bare_surfaces,
		native_mb(), native_size_mb(), breakdown_mb("summary.native-heap"), breakdown_mb("summary.graphics"),
		breakdown_mb("summary.code"), breakdown_mb("summary.java-heap"), breakdown_mb("summary.private-other"),
		breakdown_mb("summary.system"), breakdown_mb("summary.total-swap"),
		ysc_heap_mb(), avm1_heap_mb(), rd_mb(RenderingDevice.MEMORY_TOTAL), smaps_mb(["[anon:scudo"], 0), smaps_mb(["[anon:scudo"], 3),
		smaps_mb(["/dev/kgsl"], 0), smaps_mb(["so:"], 0), _alloc_total[0] / 1000 if _alloc_total[0] >= 0 else -1, vma_blocks_mb()]

## Pooled objects in a {key: [objects]} pool.
static func pooled_count(pool: Variant) -> int:
	var n := 0
	if pool is Dictionary:
		for k in pool:
			n += (pool[k] as Array).size()
	return n
