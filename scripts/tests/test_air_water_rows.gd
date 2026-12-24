extends SceneTree
## Flying and boating fit (11-12): the real game's capture rows (bar/air_water_telemetry_rows.csv, run in GTA V by
## tools/gta5_capture/QuestCityVehTelemetry.3.cs) run on our side, headless: every row through the same phases and raw
## pad values (scripts/vehicles/air_water_telemetry.gd), written frame by frame in the logger's own format, for
## scripts/vehicles/tools/air_water_compare.py. Planes and helicopters fly over a flat floor (y 0), boats and the
## submersible on the open sea (no world loaded: flat water at sea level, no waves, no wind).
## Run: Godot --headless --fixed-fps 72 --path . --script res://scripts/tests/test_air_water_rows.gd
##   QC_AW_ROWS=<csv>          the rows file (default bar/air_water_telemetry_rows.csv)
##   QC_AW_ROWS_OUT=<dir>      where the CSVs go (default captures/air_water_telemetry)
##   QC_TEST_ONLY=lazer,dinghy these models only;  QC_AW_TESTS=psteps,baccel  these tests only;  QC_AW_MAX=n  n rows
## Checks (the pipeline, not the fit): every row of a known test whose model is exported is written with its phases,
## finite numbers and the header the logger writes.

## (loaded at run time, after the autoloads: a compile-time reference builds GtaVehicle's chain before the Game autoload
## exists and its static initialisers are skipped, as test_vehicle_sweep.gd notes)
var AW: GDScript
var VT: GDScript
var GV: GDScript
var VD: GDScript
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	await process_frame
	VT = load("res://scripts/vehicles/vehicle_telemetry.gd")
	AW = load("res://scripts/vehicles/air_water_telemetry.gd")
	GV = load("res://scripts/vehicles/gta_vehicle.gd")
	VD = load("res://scripts/vehicles/vehicle_dynamics.gd")
	if not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	var path := OS.get_environment("QC_AW_ROWS") if OS.has_environment("QC_AW_ROWS") else ProjectSettings.globalize_path("res://bar/air_water_telemetry_rows.csv")
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		check(false, "the rows file %s opens" % path)
		quit(1)
		return
	_floor()
	var dir := OS.get_environment("QC_AW_ROWS_OUT") if OS.has_environment("QC_AW_ROWS_OUT") else ProjectSettings.globalize_path("res://captures/air_water_telemetry")
	DirAccess.make_dir_recursive_absolute(dir)
	var only: PackedStringArray = OS.get_environment("QC_TEST_ONLY").split(",") if OS.has_environment("QC_TEST_ONLY") else PackedStringArray()
	var kinds: PackedStringArray = OS.get_environment("QC_AW_TESTS").split(",") if OS.has_environment("QC_AW_TESTS") else PackedStringArray()
	var max_rows := int(OS.get_environment("QC_AW_MAX")) if OS.has_environment("QC_AW_MAX") else 1000000
	var known: Array = AW.tests()
	var n := 0
	var skipped := 0
	while not f.eof_reached() and n < max_rows:
		var line := f.get_line().strip_edges()
		if line.is_empty() or line.begins_with("#") or line.begins_with("name,"):
			continue
		var c := line.split(",")
		if c.size() < 7:
			continue
		var kind := c[6].split(":")[0]
		if not (kind in known) or (not only.is_empty() and not (c[1] in only)) or (not kinds.is_empty() and not (kind in kinds)):
			continue
		if not FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % c[1]):
			print("skip  %s (%s not exported)" % [c[0], c[1]])
			skipped += 1
			continue
		var t0 := Time.get_ticks_msec()
		var v: RigidBody3D = GV.new()
		root.add_child(v)
		if not v.spawn(c[1]):
			check(false, "%s loads" % c[1])
			v.queue_free()
			continue
		var r: RefCounted = AW.new()
		r.tree = self
		r.v = v
		if kind in AW.AIR_TESTS:
			# in the air at the row's height over the floor, heading -Z, held until the row's own pose (the logger
			# holds the game's 2 s while the player is seated)
			r.origin = Transform3D(Basis(), Vector3(-3000.0, float(c[4]), 5500.0))
			v.wait_for_ground = false
			v.freeze = true
			v.global_transform = r.origin
			v.rider = true
			await VT.frames(self, int(2.0 * AW.HZ))
		elif kind in AW.WATER_TESTS:
			v.wait_for_ground = false
			# (round 3: the row starts with the hand-over of the float line done, as the game's rows start with the player
			# long seated; under the old switches: at buoyancy()'s own line, as before)
			v.global_transform = Transform3D(Basis(), Vector3(3000.0, VD.SEA_LEVEL + (VD.float_settled(v) if VD.float_fit(v) else VD.float_origin_above_water(v)), 3000.0))
			v.linear_velocity = Vector3.ZERO
			v.angular_velocity = Vector3.ZERO
			v.rider = true
			await VT.frames(self, int(2.0 * AW.HZ))
			r.origin = v.global_transform
		else:
			await VT.place(self, v, Vector3(-3000.0, 0.0, 5500.0), 0.5)
			if kind == "hspinup":
				v.rider = false
				v.rotor_spin = 0.0
			else:
				v.rider = true
			v.gear_down = true
			await VT.frames(self, int(2.0 * AW.HZ))
			r.origin = Transform3D(Basis(), v.global_position)
		var file := dir.path_join(c[0] + ".csv")
		var o := FileAccess.open(file, FileAccess.WRITE)
		o.store_line("# questcity_veh_telemetry v3 source=questcity")
		o.store_line("# model=%s test=%s" % [c[1], c[6]])
		o.store_line("# env pitch_sign=1 roll_sign=1 signs_probed=1 type=%s has_gear=%d" % [v.kind, 1 if v.retractable_gear() else 0])
		o.store_line("# handling mass=%s" % v.hd.mass)
		o.store_line(AW.HEADER)
		r.out = o
		var ok: bool = await r.run(c[6])
		if r.aborted or r.note != "":
			o.store_line("# note %s" % r.note)
		o.close()
		n += 1
		print("  row %s (%s %s): %.1f s of it in %.1f s%s" % [c[0], c[1], c[6], r.t, (Time.get_ticks_msec() - t0) / 1000.0,
			("; " + r.note) if r.note != "" else ""])
		check(ok, "%s: the test %s is known" % [c[0], kind])
		_check_file(c[0], file)
		v.queue_free()
		await process_frame
	print("%d rows -> %s (%d skipped: model not exported)" % [n, dir, skipped])
	check(n > 0, "at least one row ran")
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _check_file(name: String, file: String) -> void:
	var f := FileAccess.open(file, FileAccess.READ)
	var header := PackedStringArray()
	var rows := 0
	var bad := 0
	var phases := {}
	while not f.eof_reached():
		var line := f.get_line()
		if line.is_empty() or line.begins_with("#"):
			continue
		var c := line.split(",")
		if header.is_empty():
			header = c
			continue
		rows += 1
		if c.size() != header.size():
			bad += 1
			continue
		phases[c[1]] = true
		for i in c.size():
			if c[i].contains("nan") or c[i].contains("inf"):
				bad += 1
				break
	check(",".join(header) == AW.HEADER and rows > 30 and bad == 0 and phases.size() >= 1,
		"%s: %d frames, %d phases (%s), %d bad lines" % [name, rows, phases.size(), " ".join(phases.keys()), bad])

func _floor() -> void:
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(6000, 1, 14000)   # x -5000..1000 (the sea, no floor, beyond x 1000)
	cs.shape = box
	cs.position = Vector3(-2000, -0.5, 0)
	body.add_child(cs)
	root.add_child(body)
