extends SceneTree
## Memory round 2 (10-31) probe: what a repeated operation leaves behind. Each case runs CYCLES times; after the first
## (warm-up: caches fill) every cycle should leave ObjectDB, Godot's static memory and the orphan nodes where they were.
## Prints `[probe_memleak] <case> cycle <i>: objects <n> (<+d>) static <MB> (<+d>) orphans <n>` and a per-cycle slope.
## QC_PROBE_LEAK=movies (default; the script-requested GFX movies, as REQUEST_SCALEFORM_MOVIE / _AS_NO_LONGER_NEEDED do)
## | all. Skips without gamedata/ui.
## Run: Godot --headless --path . --script res://scripts/tests/probe_memleak.gd

const CYCLES := 6
const MOVIES := ["instructional_buttons", "midsized_message", "mp_big_message_freemode", "shop_menu",
	"hud_mission_passed_message", "mission_complete", "app_todo_list"]

var _vp: SubViewport

func _initialize() -> void:
	_run.call_deferred()

func _snap() -> Array:
	return [int(Performance.get_monitor(Performance.OBJECT_COUNT)), OS.get_static_memory_usage() / 1048576.0,
		int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))]

func _native() -> String:
	return str(ClassDB.class_call_static("Avm1Native", "mem_stats")) if ClassDB.class_exists("Avm1Native") else "-"

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _run() -> void:
	if not GfxLibrary.has_movie("instructional_buttons"):
		print("[probe_memleak] skip: no gamedata/ui")
		quit(0)
		return
	_vp = SubViewport.new()
	_vp.size = Vector2i(1280, 720)
	_vp.disable_3d = true
	root.add_child(_vp)
	await _frames(3)
	if OS.get_environment("QC_PROBE_LEAK") == "dashpix":
		# (rendering, not --headless) an at-rest dashboard's picture with its movie released equals one with it kept
		var imgs: Array = []
		for release in [false, true]:
			VehicleDials.RELEASE_AT_REST = release
			var d := VehicleDials.new()
			root.add_child(d)
			d._setup("VDT_BANSHEE", Vector2i(512, 256))
			d.at_rest = true
			d.update_car(0.0, 0.0, VehicleDials.REST_FUEL, VehicleDials.REST_TEMP, 0)
			await _frames(30)
			print("[probe_memleak] dashpix release=%s: movie %s" % [release, "freed" if d.player == null else "kept"])
			imgs.append(d.viewport.get_texture().get_image())
		var a: Image = imgs[0]
		var b: Image = imgs[1]
		var diff := 0
		var lit := 0
		for y in a.get_height():
			for x in a.get_width():
				var ca := a.get_pixel(x, y)
				if ca.a > 0.0:
					lit += 1
				if not ca.is_equal_approx(b.get_pixel(x, y)):
					diff += 1
		print("[probe_memleak] dashpix: %d of %d pixels differ (%d drawn)" % [diff, a.get_width() * a.get_height(), lit])
		quit(0)
		return
	if OS.get_environment("QC_PROBE_LEAK") == "dash":
		# what one at-rest dashboard costs (VehicleDials' shared render: a dashboard.gfx player in a 512x256 viewport)
		var s0 := _snap()
		var v0 := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED) / 1048576.0
		var keep: Array = []
		for i in 8:
			var vp := SubViewport.new()
			vp.size = Vector2i(512, 256)
			vp.transparent_bg = true
			vp.disable_3d = true
			vp.msaa_2d = Viewport.MSAA_4X
			vp.render_target_update_mode = SubViewport.UPDATE_ONCE
			root.add_child(vp)
			var p := GfxPlayer.new()
			vp.add_child(p)
			p.load_movie("dashboard")
			keep.append(vp)
		await _frames(10)
		var s1 := _snap()
		var v1 := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED) / 1048576.0
		print("[probe_memleak] dash: per at-rest dashboard %+.0f objects, %+.2f MB static, %+.2f MB video, native %s" % [
			(s1[0] - s0[0]) / 8.0, (s1[1] - s0[1]) / 8.0, (v1 - v0) / 8.0, _native()])
		quit(0)
		return
	var worst := 0.0
	for m: String in MOVIES:
		if not GfxLibrary.has_movie(m):
			continue
		var s0: Array = []
		var prev: Array = []
		for c in CYCLES:
			var p := GfxPlayer.new()
			_vp.add_child(p)
			p.load_movie(m)
			await _frames(10)
			p.queue_free()
			await _frames(3)
			var s := _snap()
			if c == 0:
				s0 = s
			print("[probe_memleak] movie %s cycle %d: objects %d (%+d) static %.1f MB (%+.2f) orphans %d native %s" % [m, c, s[0],
				s[0] - (prev[0] if not prev.is_empty() else s[0]), s[1], s[1] - (prev[1] if not prev.is_empty() else s[1]), s[2],
				_native()])
			prev = s
		var per := float(prev[0] - s0[0]) / float(CYCLES - 1)
		worst = maxf(worst, per)
		print("[probe_memleak] movie %s: %+.1f objects, %+.3f MB static per load after the first" % [m, per,
			(prev[1] - s0[1]) / float(CYCLES - 1)])
	# what the loads left: every AS / display object made during two more loads of each movie, alive after the frees
	AsObject.leak_tracking = true
	for m: String in MOVIES:
		if not GfxLibrary.has_movie(m):
			continue
		for c in 2:
			var p := GfxPlayer.new()
			_vp.add_child(p)
			p.load_movie(m)
			await _frames(10)
			p.queue_free()
			await _frames(3)
	AsObject.leak_tracking = false
	await _frames(3)
	var by := {}
	var alive := 0
	for w: WeakRef in AsObject.leak_track:
		var o: Object = w.get_ref()
		if o == null:
			continue
		alive += 1
		var k := (o.get_script() as Script).resource_path.get_file()
		if o is AsFunction:
			k += ":" + (o as AsFunction).fname
		elif o is AsObject:
			k += ":" + (o as AsObject).cls
		elif o is GfxDisplayObject:
			k += ":" + (o as GfxDisplayObject).name
		by[k] = int(by.get(k, 0)) + 1
	var keys := by.keys()
	keys.sort_custom(func(a, b): return int(by[a]) > int(by[b]))
	print("[probe_memleak] census: %d of %d tracked objects alive after %d loads; %s" % [alive, AsObject.leak_track.size(),
		2 * MOVIES.size(), ", ".join(keys.slice(0, 40).map(func(k): return "%s %d" % [k, by[k]]))])
	AsObject.leak_track.clear()
	print("[probe_memleak] done; worst %+.1f objects per movie load" % worst)
	quit(0)
