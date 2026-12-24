extends SceneTree
## GPU and jet round (11-12): an ambient train's carriages wait apart while the train is built (TrainTraffic._build_step;
## QC_OLD_TRAIN_BUILD_SPOT=1: all at one point). Builds the same train (the freight main line by Mission Row, seed 7)
## both ways through the running game's path (one carriage a physics tick) and reads the physics server's collision
## pairs and the wall time of each tick while the carriages wait: apart, no pair among them; at one point, a pair for
## every two built so far. The train that appears is the same (carriages, positions).
## Needs gamedata/vehicles (trains.json, the carriage models): skips without. Synthetic otherwise.
## Run: Godot --headless --path . --script res://scripts/tests/test_train_build_1112.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _initialize() -> void:
	_run.call_deferred()

## [carriages, the build's ticks, most pairs seen while building, the build ticks' wall ms (sum), the worst tick ms,
## the carriages' positions once placed]
func _build(data: Dictionary, apart: bool) -> Array:
	var tt_script: GDScript = load("res://scripts/vehicles/train_traffic.gd")
	tt_script.set("build_apart", apart)
	var focus := Node3D.new()
	root.add_child(focus)
	focus.global_position = Vector3(664.6, 20.9, 948.8)   # GTA (664.6, -948.8, 20.9), track 0
	var tt: Node = tt_script.new()
	root.add_child(tt)
	tt.call("setup", data, focus, 7)
	var pairs_max := 0
	var ms_sum := 0.0
	var ms_worst := 0.0
	var ticks := 0
	var waited := 0
	var last := Time.get_ticks_usec()
	# the templates load on workers; then one carriage a tick; then the train is placed
	while int(tt.call("train_count")) == 0 and waited < 72 * 120:
		await physics_frame
		waited += 1
		var now := Time.get_ticks_usec()
		var building: Dictionary = tt.get("_building")
		if not building.is_empty() and not (building["built"] as Array).is_empty():
			ticks += 1
			var ms := (now - last) / 1000.0
			ms_sum += ms
			ms_worst = maxf(ms_worst, ms)
			pairs_max = maxi(pairs_max, int(PhysicsServer3D.get_process_info(PhysicsServer3D.INFO_COLLISION_PAIRS)))
		last = now
	var pos := PackedVector3Array()
	var n := 0
	var trains: Dictionary = tt.get("trains")
	for i in trains:
		for ts in trains[i]:
			for c in ts.carriages:
				n += 1
				pos.append((c["vehicle"] as Node3D).global_position)
	tt.queue_free()
	focus.queue_free()
	for i in 4:
		await physics_frame
	return [n, ticks, pairs_max, ms_sum, ms_worst, pos]

func _run() -> void:
	await process_frame
	var f := FileAccess.open("res://gamedata/vehicles/trains.json", FileAccess.READ)
	if f == null or not GtaVehicleModel.exists("freightcar"):
		print("skip  train build (no gamedata/vehicles/trains.json or carriage models)")
		quit(0)
		return
	var data: Dictionary = JSON.parse_string(f.get_as_text())
	# a first build warms the templates and shared dials (not measured)
	await _build(data, true)
	var a: Array = await _build(data, true)
	var b: Array = await _build(data, false)
	var a2: Array = await _build(data, true)
	print("  apart:        %d carriages, %d ticks waiting, pairs %d at most, %.1f ms in all, worst tick %.1f ms" % [a[0], a[1], a[2], a[3], a[4]])
	print("  at one point: %d carriages, %d ticks waiting, pairs %d at most, %.1f ms in all, worst tick %.1f ms" % [b[0], b[1], b[2], b[3], b[4]])
	print("  apart again:  %d carriages, %d ticks waiting, pairs %d at most, %.1f ms in all, worst tick %.1f ms" % [a2[0], a2[1], a2[2], a2[3], a2[4]])
	check(int(a[0]) >= 2 and int(a[0]) == int(b[0]), "the same train both ways (%d carriages)" % int(a[0]))
	check(int(a[2]) == 0, "apart: no collision pair while the carriages wait (%d)" % int(a[2]))
	check(int(b[2]) >= int(b[0]) - 1, "at one point: %d pairs among %d waiting carriages" % [int(b[2]), int(b[0])])
	var same := (a[5] as PackedVector3Array).size() == (b[5] as PackedVector3Array).size()
	if same:
		for i in (a[5] as PackedVector3Array).size():
			if (a[5] as PackedVector3Array)[i].distance_to((b[5] as PackedVector3Array)[i]) > 0.01:
				same = false
	check(same, "the placed carriages are where they were")
	check(float(a[3]) < float(b[3]) and float(a2[3]) < float(b[3]), "the build's ticks are cheaper apart (%.1f / %.1f ms against %.1f)" % [float(a[3]), float(a2[3]), float(b[3])])
	check(FileAccess.get_file_as_string("res://scripts/vehicles/train_traffic.gd").contains("OS.get_environment(\"QC_OLD_TRAIN_BUILD_SPOT\") != \"1\""), "QC_OLD_TRAIN_BUILD_SPOT=1 switches it off")
	print("train build tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)
