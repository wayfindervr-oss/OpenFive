extends Node
## Passive perf logging during normal play (perf round 2): every ROW_S seconds one CSV row with the active
## settings, where the player is and what they are doing, and the frame statistics of that window, appended to
## <files>/perf/session_<yyyymmdd_hhmmss>.csv (headset: /sdcard/Android/data/com.questcity.game/files/perf/,
## desktop: user://perf/). Pull with `adb pull /sdcard/Android/data/com.questcity.game/files/perf`.
## Format: converter/FORMATS.md "Perf round 2: passive perf log".
## Cheap: frame times go into a preallocated array, one row is formatted every ROW_S s and written through one
## open file; a session stops writing at MAX_BYTES. On by default (not during scripted captures unless
## `--perf-log`); `--no-perf-log` turns it off.

const ROW_S := 5.0
const MAX_BYTES := 4 * 1024 * 1024
const BUDGET_MS := 1000.0 / 72.0
const DEVICE_DIR := "/sdcard/Android/data/com.questcity.game/files/perf"
const HEADER := "t_s,quality,render_scale,foveation,msaa,pop_density,dist_scale,tex_min,shadows,reflections,spacewarp," \
	+ "gta_x,gta_y,gta_z,mode,speed_ms,peds,cars,fps,mean_ms,p95_ms,worst_ms,hitches,gpu_ms,gpu_pct,draws,prims," \
	+ "top_section,top_section_ms,perf_level,hour,depth_water,upscaler,ped_merge,veh_probe,ped_surfaces,scripts,script_ms," \
	+ "top2_section,top2_section_ms," + MemStats.COLUMNS + ",veh_entry,main_ms,main_p95_ms,render_cpu_ms,near_peds,realism_fuel,occluders," \
	+ "shadow_draws,shadow_prims,gpu_shadow_ms,gpu_main_ms,lod_groups,sections," \
	+ "render_thread,rt_loop_ms,process_ms,physics_ms,render_ms,sync_ms,step_ms,xr_wait_ms,ticks,subtrees"

var _file: FileAccess
var _ft := PackedFloat32Array()
var _n := 0
var _gpu := 0.0
var _draws := 0.0
var _prims := 0.0
var _last_us := 0
var _t := 0.0
var _t0 := 0
var _prev_pos := Vector3.INF
var _bytes := 0
var _sorted := PackedFloat32Array()
var _probe_prev := 0
## perf round 10: the main thread's process + physics time per frame (FrameProbe) and the render step's CPU time:
## with gpu_ms they tell a CPU-bound window from a GPU-bound one (the 10-19 log: mean 36.8 ms, GPU 25.5 ms)
var _main := PackedFloat32Array()
var _rcpu := 0.0
## perf round 72 on High: the sun's shadow pass apart. shadow_draws / shadow_prims: the XR viewport's shadow-pass
## draws and primitives per frame (Godot's render info, free; the draws / prims columns include them). gpu_shadow_ms /
## gpu_main_ms: the GPU time of the renderer's "Render Shadows" and "Render Opaque..." spans, from the renderer's own
## timestamps, which Godot captures only with the engine argument `--gpu-profile` (-1 without it)
var _sh_draws := 0.0
var _sh_prims := 0.0
var _ts_shadow := 0.0
var _ts_main := 0.0
var _ts_n := 0

static func wanted() -> bool:
	var args := OS.get_cmdline_user_args() + preload("res://scripts/world/quest_world.gd").extra_args()
	if "--no-perf-log" in args:
		return false
	return Game.capture_name.is_empty() or "--perf-log" in args

func _ready() -> void:
	_ft.resize(1024)
	_sorted.resize(1024)
	_main.resize(1024)
	var dir := DEVICE_DIR if OS.has_feature("android") else ProjectSettings.globalize_path("user://perf")
	DirAccess.make_dir_recursive_absolute(dir)
	var d := Time.get_datetime_dict_from_system()
	var path := dir.path_join("session_%04d%02d%02d_%02d%02d%02d.csv" % [d["year"], d["month"], d["day"], d["hour"], d["minute"], d["second"]])
	_file = FileAccess.open(path, FileAccess.WRITE)
	if _file == null:
		push_warning("perf log: cannot write %s (%d)" % [path, FileAccess.get_open_error()])
		set_process(false)
		return
	_file.store_line(HEADER + HL_COLUMNS + ",physical_reload," + GOV_COLUMNS)
	_file.flush()
	_t0 = Time.get_ticks_msec()
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	FrameProbe.window_reset()
	print("[perf_log] %s" % path)

func _process(delta: float) -> void:
	var now := Time.get_ticks_usec()
	if _last_us > 0 and _n < _ft.size():
		_ft[_n] = (now - _last_us) / 1000.0
		_main[_n] = FrameProbe.main_ms_last()
		_n += 1
		_draws += Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
		_prims += Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
		# (perf round 72 on High (5): the render step's CPU / GPU time and the shadow pass's draws / primitives are read
		# by RenderThread: on the render thread when there is one, so the log never makes the main thread wait for it)
		RenderThread.sample(get_viewport().get_viewport_rid())
	_hl_frame((now - _last_us) / 1000.0 if _last_us > 0 else 0.0)
	_last_us = now
	_t += delta
	if _t >= ROW_S and _n > 0:
		_row(_t)
		_t = 0.0

func _row(window_s: float) -> void:
	var rt := RenderThread.take()
	var rn := maxi(int(rt[4]), 1)
	# (the sums are over the samples the render thread ran: per sample, scaled to the window's frames as before)
	_rcpu = float(rt[0]) / rn * _n
	_gpu = float(rt[1]) / rn * _n
	_sh_draws = float(rt[2]) / rn * _n
	_sh_prims = float(rt[3]) / rn * _n
	_ts_shadow = float(rt[6])
	_ts_main = float(rt[7])
	_ts_n = int(rt[8])
	var rt_loop := float(rt[5]) / maxi(int(rt[4]) - 1, 1)
	var total := 0.0
	var worst := 0.0
	var hitches := 0
	for i in _n:
		var v := _ft[i]
		total += v
		worst = maxf(worst, v)
		if v > 2.0 * BUDGET_MS:
			hitches += 1
		_sorted[i] = v
	var s := _sorted.slice(0, _n)
	s.sort()
	var mean := total / _n
	var p95 := s[mini(int(_n * 0.95), _n - 1)]
	var gpu := _gpu / _n
	# where and how the player moves
	var main := get_parent()
	var qw: Node = main.get_node_or_null("QuestWorld") if main else null
	var player := main.get_node_or_null("Player") as Node3D if main else null
	var pos := player.global_position if player else Vector3.ZERO
	var cam := get_viewport().get_camera_3d()
	if cam:
		pos = cam.global_position
	var speed := pos.distance_to(_prev_pos) / window_s if _prev_pos != Vector3.INF else 0.0
	_prev_pos = pos
	var seated: bool = qw != null and "guard_paused" in qw and bool(qw.get("guard_paused"))
	var mode := "driving" if seated else ("flying" if qw != null and bool(qw.get("flying")) else "on_foot")
	var peds := 0
	var cars := 0
	var pop := main.get_node_or_null("Population") if main else null
	if pop != null and pop.has_method("stats"):
		var st: Dictionary = pop.call("stats")
		var pc: Dictionary = st.get("peds", {}) if st.get("peds") is Dictionary else {}
		peds = int(pc.get("lod0", 0)) + int(pc.get("lod1", 0)) + int(pc.get("lod2", 0))
		var tc: Dictionary = st.get("traffic", {}) if st.get("traffic") is Dictionary else {}
		cars = int(tc.get("cars", 0))
	var top := FrameProbe.window_top()
	var sub := FrameProbe.window_sub()
	# perf round 6: the game clock (the night GPU differs from the day's: lamps, interior lights)
	var wt: Node = qw.get("weather") if qw != null and "weather" in qw else null
	var hour: float = float(wt.hour()) if wt != null and wt.has_method("hour") else -1.0
	# perf round 7: water units drawn with the depth read (> 0: the frame splits into three render passes), the 3D
	# upscaler (mode:internal scale, "off" = native), the merged high-LOD peds (PedMerge)
	var sm: Node = qw.get("streamer") if qw != null else null
	var dw := int(sm.get("water_depth_units")) if sm != null and "water_depth_units" in sm else -1
	var up := Quality.upscaler_label(get_viewport())
	# perf round 8: the vehicle reflection probe's refreshes in the window (each one six probe faces, rendered one
	# per frame; -1: no probe), and the visible ambient peds' surfaces now (each a real draw call: Godot's draws
	# column counts objects, one per mesh instance whatever its surfaces)
	var vp_ref := -1
	if VehicleReflections._instance != null and is_instance_valid(VehicleReflections._instance):
		vp_ref = VehicleReflections.refreshes - _probe_prev
	_probe_prev = VehicleReflections.refreshes
	var ped_surf := _ped_surfaces(pop)
	# the story scripts (`--scripts`): off / native / gdscript (the VM), and the last frame's VM time
	var sh := main.get_node_or_null("ScriptHost") if main else null
	var scripts := "off" if sh == null else ("native" if bool(sh.get("native_vm")) else "gdscript")
	var script_ms := float(sh.get("tick_ms")) if sh != null else 0.0
	var line := "%.0f,%s,%.1f,%.1f,%.1f,%s,%.1f,%d,%d,%.1f,%.2f,%.2f,%.1f,%d,%.2f,%.0f,%.0f,%.0f,%s,%.1f,%d,%.2f,%d,%s,%d,%d,%d" % [
		(Time.get_ticks_msec() - _t0) / 1000.0, _settings(qw, pop), pos.x, -pos.z, pos.y, mode, speed, peds, cars,
		1000.0 / mean, mean, p95, worst, hitches, gpu, 100.0 * gpu / BUDGET_MS, _draws / _n, _prims / _n,
		str(top[0]), float(top[1]) / 1000.0, Quality.perf_level_set, hour, dw, up, ((3 if PedMerge.shared_skin else 2) if PedMerge.mixed else 1) if PedMerge.enabled else 0,
		vp_ref, ped_surf] + ",%s,%.2f" % [scripts, script_ms] + ",%s,%.1f," % [str(sub[0]), float(sub[1]) / 1000.0] + MemStats.row(main) \
		+ ",%s" % ("animated" if VehicleDriver.entry_animated else "fade") \
		+ ",%s" % _main_cols(pop) \
		+ ",%d" % (1 if RealismFuel.enabled else 0) 		+ ",%d" % _occluder_tiles(qw) \
		+ ",%.0f,%.0f,%s,%s" % [_sh_draws / _n, _sh_prims / _n, ("%.2f" % (_ts_shadow / _ts_n)) if _ts_n > 0 else "-1",
			("%.2f" % (_ts_main / _ts_n)) if _ts_n > 0 else "-1"] \
		+ ",%d" % _lod_groups_shown(sm) 		+ "," + FrameProbe.window_means(14) \
		+ ",%d,%.2f,%s,%s" % [1 if RenderThread.separate else 0, rt_loop, FrameProbe.window_parts(), FrameProbe.window_marks(12)] 		+ "," + _hl_col() 		+ ",%d" % (1 if bool(Engine.get_meta(&"qc_physical_reload", false)) else 0) \
		+ "," + _gov_row()
	# (physical_reload: the optional Physical reloading mode, on by default; PhysicalReload.set_enabled sets the meta.
	# gov_*: the GPU governor's window, scripts/core/gpu_governor.gd; -1 = off)
	# (sections, perf round 72 on High (3): the window's mean ms per frame of its 14 largest FrameProbe sections,
	# "name:ms|..."; the pause menu's Animated Vehicle Entry row; perf round 10's main-thread columns; the optional Realism: Fuel
	# mode's pause row, off by default)
	_n = 0
	_gpu = 0.0
	_rcpu = 0.0
	_draws = 0.0
	_prims = 0.0
	_sh_draws = 0.0
	_sh_prims = 0.0
	_ts_shadow = 0.0
	_ts_main = 0.0
	_ts_n = 0
	FrameProbe.window_reset()
	if _bytes + line.length() > MAX_BYTES:
		return
	_bytes += line.length() + 1
	_store(line)

## Main-thread round 3 (11-10): the row's write and flush on a pool worker. On the headset the file is under /sdcard:
## a flush is a call into Java and an fdatasync, 30-54 ms of the main thread in the device profile (one of the frame's
## "main thread not running" stalls, every row). The rows queue under a mutex and one task at a time writes them, in
## order; the node's end waits for it. QC_OLD_PERF_FLUSH=1: written and flushed on the main thread as before.
static var OLD_FLUSH := OS.get_environment("QC_OLD_PERF_FLUSH") == "1"
var _wq: PackedStringArray = PackedStringArray()
var _wmtx := Mutex.new()
var _wtask := -1
var rows_async := 0

func _store(line: String) -> void:
	if OLD_FLUSH:
		_file.store_line(line)
		_file.flush()
		return
	_wmtx.lock()
	_wq.append(line)
	_wmtx.unlock()
	if _wtask >= 0 and not WorkerThreadPool.is_task_completed(_wtask):
		return   # (the running task takes this row too, or the next row's task does)
	if _wtask >= 0:
		WorkerThreadPool.wait_for_task_completion(_wtask)
	_wtask = WorkerThreadPool.add_task(_write_rows, false, "PerfLog rows")

func _write_rows() -> void:
	while true:
		_wmtx.lock()
		var rows := _wq
		_wq = PackedStringArray()
		_wmtx.unlock()
		if rows.is_empty():
			return
		for r in rows:
			_file.store_line(r)
		_file.flush()
		rows_async += rows.size()

## perf round 72 on High (2): the merged LOD cell groups shown now (-1: none in the pack, or `--no-lod-groups`): the
## perf log's A/B of the groups pack on the headset
## Headlight slowdown (10-31): the head lamps in the log. Column `headlights` = "player:lamps:switches:worst_ms":
## the player's lamp on (1) or off (0) at the row, the real head-lamp lights on (player + traffic, VehicleHeadlight),
## the player's on / off switches in the window, and the worst frame (ms) within HL_AFTER frames of one (-1: none).
## Each switch also prints `[headlight] on|off at hh:mm: worst X ms / mean Y ms over the next N frames (mean Z ms
## over the N before), pipelines +P` once those frames are in.
const HL_COLUMNS := ",headlights"
const HL_AFTER := 30
const VehicleHeadlightScript := preload("res://scripts/vehicles/vehicle_headlight.gd")
## the GPU governor's window (scripts/core/gpu_governor.gd COLUMNS / take_row; the running node is the Engine meta
## qc_gpu_governor; -1 = off)
const GOV_COLUMNS := "gov_scale,gov_scale_min,gov_shadow,gov_gpu_ms,gov_over_pct,gov_target_ms,gov_mono"

static func _gov_row() -> String:
	var gov: Variant = Engine.get_meta(&"qc_gpu_governor") if Engine.has_meta(&"qc_gpu_governor") else null
	if gov == null or not is_instance_valid(gov):
		return "-1,-1,-1,-1,-1,-1,-1"
	return str((gov as Object).call("take_row"))
var _hl_seen := 0
var _hl_n := -1          ## frames since the last switch (-1: none being followed)
var _hl_worst := 0.0
var _hl_sum := 0.0
var _hl_before := 0.0
var _hl_pipes := 0
var _hl_ring := PackedFloat32Array()
var _hl_ri := 0
var _hl_win_sw := 0
var _hl_win_worst := -1.0

func _hl_frame(ft: float) -> void:
	if _hl_ring.is_empty():
		_hl_ring.resize(HL_AFTER)
	if VehicleHeadlightScript.switches != _hl_seen:
		_hl_seen = VehicleHeadlightScript.switches
		_hl_win_sw += 1
		var b := 0.0
		for v in _hl_ring:
			b += v
		_hl_before = b / HL_AFTER
		_hl_n = 0
		_hl_worst = 0.0
		_hl_sum = 0.0
		_hl_pipes = FrameProbe._pipelines()
	elif _hl_n >= 0:
		_hl_n += 1
		_hl_worst = maxf(_hl_worst, ft)
		_hl_sum += ft
		if _hl_n >= HL_AFTER:
			_hl_win_worst = maxf(_hl_win_worst, _hl_worst)
			var qw: Node = get_parent().get_node_or_null("QuestWorld") if get_parent() else null
			var wt: Node = qw.get("weather") if qw != null and "weather" in qw else null
			var h: float = float(wt.hour()) if wt != null and wt.has_method("hour") else -1.0
			print("[headlight] %s at %02d:%02d: worst %.1f ms / mean %.1f ms over the next %d frames (mean %.1f ms over the %d before), pipelines +%d, lamps lit %d" % [
				"on" if VehicleHeadlightScript.player_lit else "off", int(h), int(fposmod(h * 60.0, 60.0)), _hl_worst,
				_hl_sum / HL_AFTER, HL_AFTER, _hl_before, HL_AFTER, FrameProbe._pipelines() - _hl_pipes, VehicleHeadlightScript.lamps_lit])
			_hl_n = -1
	_hl_ring[_hl_ri] = ft
	_hl_ri = (_hl_ri + 1) % HL_AFTER

func _hl_col() -> String:
	var s := "%d:%d:%d:%.1f" % [1 if VehicleHeadlightScript.player_lit else 0, VehicleHeadlightScript.lamps_lit, _hl_win_sw, _hl_win_worst]
	_hl_win_sw = 0
	_hl_win_worst = -1.0
	return s

func _lod_groups_shown(sm: Node) -> int:
	if sm == null or not "groups_loaded" in sm or int(sm.get("groups_loaded")) == 0:
		return -1
	var n := 0
	var shown: Dictionary = sm.get("_shown")
	for g in (sm.get("g_members") as Dictionary):
		if shown.has(g):
			n += 1
	return n

## frame-rate round: the GTA occluder tiles loaded around the camera (quest_occluders.gd; -1: off / no occluders.bin)
func _occluder_tiles(qw: Node) -> int:
	var o: Variant = qw.get("occluders") if qw != null and "occluders" in qw else null
	return int((o as Node).get("tiles_loaded")) if o != null and is_instance_valid(o) else -1

## perf round 10: main_ms (mean process + physics main-thread time per frame), main_p95_ms, render_cpu_ms (the
## render step's CPU time, mean), near_peds (ambient peds at the high LOD, within 25 m)
func _main_cols(pop: Node) -> String:
	var tot := 0.0
	for i in _n:
		tot += _main[i]
		_sorted[i] = _main[i]
	var s := _sorted.slice(0, _n)
	s.sort()
	var near := 0
	if pop != null and pop.has_method("stats"):
		var pc: Variant = (pop.call("stats") as Dictionary).get("peds")
		if pc is Dictionary:
			near = int((pc as Dictionary).get("lod0", 0))
	return "%.2f,%.2f,%.2f,%d" % [tot / _n, s[mini(int(_n * 0.95), _n - 1)], _rcpu / _n, near]

## the visible ambient peds' drawn surfaces (perf round 8)
func _ped_surfaces(pop: Node) -> int:
	var pp: Node = pop.get("peds") if pop != null and "peds" in pop else null
	if pp == null:
		return 0
	var n := 0
	for p in (pp.get("peds") as Array):
		var ped := p as AmbientPed
		if ped == null or not ped.visible:
			continue
		for ms in ped.mesh_lods:
			for m in ms:
				var mi := m as MeshInstance3D
				if mi != null and mi.visible and mi.mesh != null:
					n += mi.mesh.get_surface_count()
	return n

## quality,render_scale,foveation,msaa,pop_density,dist_scale,tex_min,shadows,reflections,spacewarp
func _settings(qw: Node, pop: Node) -> String:
	var vp := get_viewport()
	var fov := -1
	var scale := vp.scaling_3d_scale
	var xr := XRServer.primary_interface
	if xr != null and xr.is_initialized() and "foveation_level" in xr:
		fov = int(xr.get("foveation_level"))
		# perf round 3: dynamic foveation as level + 10 (12 = level 2, dynamic)
		if "foveation_dynamic" in xr and bool(xr.get("foveation_dynamic")):
			fov += 10
	# perf round 3: on the headset the eye buffers' size is the XR render target multiplier (the 10-18 log's
	# render_scale 1.00 was the window's scaling_3d_scale, not the multiplier)
	if xr != null and xr.is_initialized() and "render_target_size_multiplier" in xr:
		scale = float(xr.get("render_target_size_multiplier"))
	var args := OS.get_cmdline_user_args() + preload("res://scripts/world/quest_world.gd").extra_args()
	var dist := LaunchGuard.raw(args, "--dist-scale=")
	var tex := -1
	var sm: Node = qw.get("streamer") if qw != null else null
	if sm != null:
		tex = int(sm.get("tex_min_size"))
	var shadows := "off" if "--no-shadows" in args else LaunchGuard.raw(args, "--shadow-atlas=")
	var refl := LaunchGuard.raw(args, "--reflections=")
	return "%s,%.2f,%d,%d,%.2f,%s,%d,%s,%s,%d" % [str(Engine.get_meta("quality", "")), scale, fov, int(vp.msaa_3d),
		float(pop.get("density")) if pop != null else 0.0, dist if dist != "" else "preset", tex,
		shadows if shadows != "" else "preset", refl if refl != "" else "preset", 1 if SpaceWarp.active else 0]

func _exit_tree() -> void:
	if _wtask >= 0:
		WorkerThreadPool.wait_for_task_completion(_wtask)
		_wtask = -1
	if _file != null and not _wq.is_empty():
		_write_rows()
	if _file != null:
		_file.close()
		_file = null
