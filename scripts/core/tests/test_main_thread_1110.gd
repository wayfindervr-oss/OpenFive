extends SceneTree
## Headless checks of the main-thread round (11-10) besides the frame budget's own (test_frame_budget.gd):
## * the file log's two locks (file_log.gd: the write and flush outside the queue's mutex): every line written once,
##   each thread's lines in its own order, with QC_OLD_LOG_LOCK both ways, and the queue's mutex never held across
##   the file's flush;
## * FrameProbe.say: the probe's lines printed by its thread, all of them;
## * the radar's tiles made ahead (GfxRadar.tile_to_prebuild) and the natively made index array;
## * the vehicle hull reduction of the QC_HULL_DIRS proposal (GtaVehicle.hull_reduce): a box keeps its corners, the
##   reduced points are the hull's own, the reported error bounds what is dropped.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_main_thread_1110.gd

const FileLogger := preload("res://scripts/core/file_log.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _tmp_dir() -> String:
	# (nothing on C:: the builders' TEMP is on the project's drive; else beside the project)
	var t := OS.get_environment("TEMP")
	if t.is_empty() or not DirAccess.dir_exists_absolute(t):
		t = ProjectSettings.globalize_path("res://build")
		DirAccess.make_dir_recursive_absolute(t)
	return t

func _log_case(old_lock: bool) -> void:
	var path := _tmp_dir().path_join("qc_test_file_log_%d_%d.log" % [OS.get_process_id(), 1 if old_lock else 0])
	var lg = FileLogger.new()
	lg.set("path", path)
	lg.set("_file", FileAccess.open(path, FileAccess.WRITE))
	lg.set("_t0", Time.get_ticks_msec())
	FileLogger.OLD_LOG_LOCK = old_lock
	var threads: Array[Thread] = []
	for k in 3:
		var th := Thread.new()
		th.start(func() -> void:
			for i in 400:
				lg.call("_write", "T%d line %04d" % [k, i], i % 97 == 0))
		threads.append(th)
	for i in 400:
		lg.call("_write", "M line %04d" % i, false)
		if i % 50 == 0:
			lg.call("flush")
	for th in threads:
		th.wait_to_finish()
	lg.call("stop")
	var hold := int(lg.get("io_hold_us"))
	(lg.get("_file") as FileAccess).close()
	var seen := {"M": -1, "T0": -1, "T1": -1, "T2": -1}
	var n := 0
	var ordered := true
	for ln in FileAccess.get_file_as_string(path).split("\n", false):
		var parts := ln.strip_edges().split(" ", false)
		if parts.size() < 4 or parts[2] != "line":
			continue
		n += 1
		var idx := int(parts[3])
		ordered = ordered and idx == int(seen[parts[1]]) + 1
		seen[parts[1]] = idx
	DirAccess.remove_absolute(path)
	var mode := "QC_OLD_LOG_LOCK" if old_lock else "two locks"
	check(n == 1600, "file log (%s): all 1600 lines written once (%d)" % [mode, n])
	check(ordered and int(seen["M"]) == 399 and int(seen["T2"]) == 399, "file log (%s): each thread's lines in order" % mode)
	if not old_lock:
		# the queue's mutex is held for the swap only (never across the store / flush)
		check(hold < 5000, "file log: the queue's mutex held %d us at most by a drain" % hold)

func _process(_delta: float) -> bool:
	_log_case(false)
	_log_case(true)
	FileLogger.OLD_LOG_LOCK = false

	# FrameProbe.say
	var before := FrameProbe.said
	FrameProbe.OLD_PROBE_PRINT = false
	for i in 20:
		FrameProbe.say("[test] probe line %d" % i)
	var t0 := Time.get_ticks_msec()
	while FrameProbe.said - before < 20 and Time.get_ticks_msec() - t0 < 3000:
		OS.delay_msec(5)
	check(FrameProbe.said - before == 20, "FrameProbe.say: 20 lines printed by the probe's thread")

	# the radar's tiles ahead
	var tiles: Array = []
	for y in 4:
		for x in 4:
			tiles.append([Rect2(x * 100.0, y * 100.0, 100.0, 100.0), false, true, []])
	var view := Rect2(110.0, 110.0, 80.0, 80.0)   # inside tile 5
	tiles[5][1] = true
	var order: Array = []
	for k in 16:
		var ti := GfxRadar.tile_to_prebuild(tiles, view, 0.75)
		if ti < 0:
			break
		order.append(ti)
		tiles[ti][1] = true
	order.sort()
	# the ring: the view grown by 60 m -> x and y in 50..250: tiles of columns / rows 0..2, without the built one
	check(order == [0, 1, 2, 4, 6, 8, 9, 10], "radar: the tiles around the view are made ahead, each once (%s)" % [order])
	check(GfxRadar.tile_to_prebuild(tiles, view, 0.0) == -1, "radar: nothing to make when the view's tiles are made")
	var a := PackedInt32Array()
	a.resize(1000)
	for i in 1000:
		a[i] = i
	check(PackedInt32Array(range(1000)) == a and PackedInt32Array(range(0)).is_empty(), "radar: the native index array is the loop's")

	# the radar's blips: made again only when the sprites differ
	var b0 := [["radar_waypoint", Vector2(230.0, -900.0), "HUD_COLOUR_YELLOW", false, 1.0], ["radar_gun_shop", Vector2(20.0, -1100.0), "", true, 1.0]]
	var b1 := [["radar_waypoint", Vector2(231.5, -903.0), "HUD_COLOUR_YELLOW", false, 1.2], ["radar_gun_shop", Vector2(20.0, -1100.0), "", false, 1.0]]
	var b2 := [["radar_waypoint", Vector2(231.5, -903.0), "HUD_COLOUR_RED", false, 1.2], ["radar_gun_shop", Vector2(20.0, -1100.0), "", false, 1.0]]
	var b3 := [["radar_gun_shop", Vector2(20.0, -1100.0), "", true, 1.0], ["radar_waypoint", Vector2(230.0, -900.0), "HUD_COLOUR_YELLOW", false, 1.0]]
	check(not GfxRadar.blips_differ(b0, b1), "radar blips: a moved / rescaled blip keeps the sprites")
	check(GfxRadar.blips_differ(b0, b2) and GfxRadar.blips_differ(b0, b3) and GfxRadar.blips_differ(b0, b0.slice(0, 1)),
		"radar blips: another colour, order or count makes them again")

	# hull reduction (proposal)
	check(GtaVehicle.hull_dirs(1).size() == 26 and GtaVehicle.hull_dirs(2).size() == 98, "hull: 26 / 98 directions")
	var box := PackedVector3Array()
	for sx in [-1.0, 1.0]:
		for sy in [-0.7, 0.7]:
			for sz in [-2.3, 2.3]:
				box.append(Vector3(sx, sy, sz))
	for i in 200:   # points inside the box
		box.append(Vector3(sin(i * 1.7) * 0.9, cos(i * 2.3) * 0.6, sin(i * 0.37) * 2.0))
	var red := GtaVehicle.hull_reduce(box, 1)
	check(red.size() == 8 and GtaVehicle.hull_reduce_error(box, red, 1) < 1e-5, "hull: a box keeps its 8 corners, nothing lost")
	var ball := PackedVector3Array()
	for i in 600:
		var th := i * 2.399963
		var z := 1.0 - 2.0 * (i + 0.5) / 600.0
		var r := sqrt(1.0 - z * z)
		ball.append(Vector3(cos(th) * r * 0.9, z * 0.7, sin(th) * r * 2.3))
	var r1 := GtaVehicle.hull_reduce(ball, 1)
	var r2 := GtaVehicle.hull_reduce(ball, 2)
	var own := true
	for q in r2:
		own = own and ball.has(q)
	var e1 := GtaVehicle.hull_reduce_error(ball, r1, 1)
	var e2 := GtaVehicle.hull_reduce_error(ball, r2, 2)
	print("     hull: an ellipsoid of 600 points -> %d (error %.3f m) / %d (error %.3f m)" % [r1.size(), e1, r2.size(), e2])
	check(own and r1.size() <= 26 and r2.size() <= 98 and r2.size() > r1.size(), "hull: the reduced points are the hull's own, at most one per direction")
	check(e2 <= e1 and e2 < 0.15, "hull: the finer direction set loses less (%.3f <= %.3f m)" % [e2, e1])
	print("main-thread round tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)
	return true
