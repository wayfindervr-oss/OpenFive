extends SceneTree
## Simulation LOD (11-15): the ambient trains' carriages.
##   1. no contact reports (TrainSet.quiet_contacts; QC_OLD_TRAIN_CONTACTS=1): a placed train's carriages report none,
##      and the physics server's pairs / step time with them, old against new;
##   2. built in steps (TrainTraffic._stage_run; QC_OLD_TRAIN_BUILD=1): the same train, the dearest build tick lower;
##   3. the carriage pool (TrainTraffic._retire / _pool_take; QC_OLD_TRAIN_POOL=1): a train that leaves puts its
##      undamaged carriages in the pool, the next train of those models takes them, and it is placed where the same
##      train built from nothing is (every carriage's transform); a dented carriage is freed, not pooled.
## Needs gamedata/vehicles (trains.json, the carriage models): skips without. Synthetic otherwise.
## Run: Godot --headless --path . --script res://scripts/tests/test_simlod_1115.gd

var fails := 0
const A := Vector3(664.6, 20.9, 948.8)    # GTA (664.6, -948.8, 20.9), track 0 by Mission Row
const FAR := Vector3(30000.0, 0.0, 30000.0)   # off the map: every track out of range

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _initialize() -> void:
	_run.call_deferred()

func _tt_script() -> GDScript:
	return load("res://scripts/vehicles/train_traffic.gd")

func _carriages(tt: Node) -> Array:
	var out: Array = []
	var trains: Dictionary = tt.get("trains")
	for i in trains:
		for ts in trains[i]:
			for c in ts.carriages:
				out.append(c["vehicle"])
	return out

## Builds a train at once (update_now without spreading) once the templates are in.
func _spawn_now(tt: Node) -> bool:
	for i in 72 * 120:
		tt.call("update_now", false)
		if int(tt.call("train_count")) > 0:
			return true
		await physics_frame
	return false

## Every train put at one distance along its track and placed again (the frames between a train's placement and the
## read differ between two runs, and it moves every frame), so two runs compare the same placement.
func _pin(tt: Node) -> void:
	var trains: Dictionary = tt.get("trains")
	for i in trains:
		for ts in trains[i]:
			ts.set("distance", 1500.0)
			ts.call("_place")

func _xfs(cars: Array) -> Array:
	var out: Array = []
	for v in cars:
		out.append((v as Node3D).global_transform)
	return out

func _same_xfs(a: Array, b: Array) -> bool:
	if a.size() != b.size() or a.is_empty():
		return false
	for i in a.size():
		var x: Transform3D = a[i]
		var y: Transform3D = b[i]
		if x.origin.distance_to(y.origin) > 0.001 or (x.basis.x - y.basis.x).length() > 0.001 or (x.basis.z - y.basis.z).length() > 0.001:
			return false
	return true

## [first train's carriages, second train's transforms, second train's carriages, pool size after the leave, stats]
func _cycle(data: Dictionary, pool: bool, dent_one := false) -> Array:
	_tt_script().set("OLD_POOL", not pool)
	var focus := Node3D.new()
	root.add_child(focus)
	focus.global_position = A
	var tt: Node = _tt_script().new()
	root.add_child(tt)
	tt.call("setup", data, focus, 7)
	var ok: bool = await _spawn_now(tt)
	var first: Array = _carriages(tt)
	if dent_one and not first.is_empty():
		(first[0] as Node).get("model").add_dent(Vector3.ZERO, 0.5, Vector3.DOWN, 0.05)
	focus.global_position = FAR
	tt.call("update_now", false)
	await physics_frame
	var pooled: int = tt.call("pool_size")
	focus.global_position = A
	ok = ok and await _spawn_now(tt)
	await physics_frame
	var second: Array = _carriages(tt)
	_pin(tt)
	var xf := _xfs(second)
	var st: Dictionary = (tt.get("stats") as Dictionary).duplicate()
	var ids := {}
	for v in first:
		if is_instance_valid(v):
			ids[(v as Object).get_instance_id()] = true
	var shared := 0
	var names: PackedStringArray = []
	for v in second:
		var mine := ids.has((v as Object).get_instance_id())
		shared += 1 if mine else 0
		names.append("%s%s" % [(v as Node).name, "*" if mine else ""])
	var nfirst := first.size()
	var flags := []
	for v in second:
		var g: RigidBody3D = v
		flags.append([g.is_in_group("gta_vehicles"), g.visible, g.process_mode, g.freeze, g.max_contacts_reported, g.contact_monitor])
	tt.queue_free()
	focus.queue_free()
	for i in 4:
		await physics_frame
	return [nfirst, xf, second.size(), pooled, st, flags, ok, shared, ", ".join(names)]

## [carriages, worst build tick ms, transforms once placed, staged frames]
func _spread_build(data: Dictionary, staged: bool) -> Array:
	_tt_script().set("OLD_BUILD", not staged)
	_tt_script().set("OLD_POOL", true)
	var focus := Node3D.new()
	root.add_child(focus)
	focus.global_position = A
	var tt: Node = _tt_script().new()
	root.add_child(tt)
	tt.call("setup", data, focus, 7)
	var worst := 0.0
	var waited := 0
	while int(tt.call("train_count")) == 0 and waited < 72 * 120:
		var t0 := Time.get_ticks_usec()
		await physics_frame
		waited += 1
		var building: Dictionary = tt.get("_building")
		if not building.is_empty():
			worst = maxf(worst, (Time.get_ticks_usec() - t0) / 1000.0)
	await physics_frame
	var cars := _carriages(tt)
	_pin(tt)
	var out := [cars.size(), float((tt.get("stats") as Dictionary)["stage_worst_us"]) / 1000.0, _xfs(cars),
		int((tt.get("stats") as Dictionary)["stage_frames"]), worst]
	tt.queue_free()
	focus.queue_free()
	for i in 4:
		await physics_frame
	return out

## [pairs, physics step ms mean over 60 ticks, contacts reported by the carriages] with a placed train
func _contacts(data: Dictionary, old: bool) -> Array:
	load("res://scripts/vehicles/train_set.gd").set("OLD_CONTACTS", old)
	_tt_script().set("OLD_POOL", true)
	var focus := Node3D.new()
	root.add_child(focus)
	focus.global_position = A
	var tt: Node = _tt_script().new()
	root.add_child(tt)
	tt.call("setup", data, focus, 7)
	await _spawn_now(tt)
	# the train crawls (0.5 m/s) over a synthetic ground: under each carriage a 40 m trimesh patch through its body
	# (a 1 m grid, 3,200 triangles), as the track's and the terrain's streamed collision is in the game
	var ground: Array = []
	var trains: Dictionary = tt.get("trains")
	for i in trains:
		for ts in trains[i]:
			ts.set("target_speed", 0.5)
			ts.set("speed", 0.5)
	for v in _carriages(tt):
		var sb := StaticBody3D.new()
		var cs := CollisionShape3D.new()
		var sh := ConcavePolygonShape3D.new()
		var tri := PackedVector3Array()
		for gx in 40:
			for gz in 40:
				var a := Vector3(gx - 20, 0, gz - 20)
				tri.append_array([a, a + Vector3(1, 0, 0), a + Vector3(0, 0, 1), a + Vector3(1, 0, 0), a + Vector3(1, 0, 1), a + Vector3(0, 0, 1)])
		sh.set_faces(tri)
		cs.shape = sh
		sb.add_child(cs)
		root.add_child(sb)
		sb.global_position = (v as Node3D).global_position + Vector3.UP * 0.8
		ground.append(sb)
	for i in 10:
		await physics_frame
	var pairs := 0
	var reported := 0
	var t_sum := 0.0
	for i in 240:
		await physics_frame
		pairs = maxi(pairs, int(PhysicsServer3D.get_process_info(PhysicsServer3D.INFO_COLLISION_PAIRS)))
		t_sum += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
	for g in ground:
		(g as Node).queue_free()
	for v in _carriages(tt):
		reported += (v as RigidBody3D).max_contacts_reported
	tt.queue_free()
	focus.queue_free()
	for i in 4:
		await physics_frame
	load("res://scripts/vehicles/train_set.gd").set("OLD_CONTACTS", false)
	return [pairs, t_sum / 240.0, reported]

## Under --script the first compile of the scripts that name the Game autoload fails (it is registered later), and
## the vehicle scripts that depend on them are left with their static state unset (GtaVehicleModel._tpl_mutex null:
## no template ever loads; test_train_build_1112 timed out on this). Compiled again here, with the autoload in.
const RECOMPILE := ["res://scripts/core/perf_log.gd", "res://scripts/combat/melee.gd", "res://scripts/combat/player_weapons.gd",
	"res://scripts/core/frame_probe.gd", "res://scripts/core/launch_guard.gd", "res://scripts/core/perf_hud.gd",
	"res://scripts/ui/quest_prefs.gd", "res://scripts/chars/ped_materials.gd", "res://scripts/combat/weapon_data.gd",
	"res://scripts/combat/combat_hits.gd", "res://scripts/combat/combat_explosion.gd", "res://scripts/combat/ped_reactions.gd",
	"res://scripts/combat/ped_combat.gd", "res://scripts/fx/ptfx_library.gd", "res://scripts/fx/ptfx_instance.gd",
	"res://scripts/fx/ptfx_manager.gd", "res://scripts/fx/ptfx_vehicle.gd", "res://scripts/vehicles/vehicle_materials.gd",
	"res://scripts/vehicles/vehicle_merge.gd", "res://scripts/vehicles/vehicle_model.gd", "res://scripts/vehicles/vehicle_headlight.gd",
	"res://scripts/vehicles/vehicle_damage.gd", "res://scripts/vehicles/vehicle_rocket.gd", "res://scripts/vehicles/vehicle_weapons.gd",
	"res://scripts/vehicles/gta_vehicle.gd", "res://scripts/vehicles/vehicle_driver.gd", "res://scripts/population/ambient_animals.gd",
	"res://scripts/population/ped_population.gd", "res://scripts/vehicles/train_set.gd", "res://scripts/vehicles/train_traffic.gd"]

func _recompile() -> void:
	for pass_i in 2:
		for p: String in RECOMPILE:
			var s := load(p) as GDScript
			if s != null:
				s.reload(false)

func _run() -> void:
	await process_frame
	_recompile()
	await process_frame
	var f := FileAccess.open("res://gamedata/vehicles/trains.json", FileAccess.READ)
	if f == null or not load("res://scripts/vehicles/vehicle_model.gd").call("exists", "freightcar"):
		print("skip  simulation LOD trains (no gamedata/vehicles/trains.json or carriage models)")
		quit(0)
		return
	var data: Dictionary = JSON.parse_string(f.get_as_text())
	# warm the templates and shared dials (not measured)
	await _cycle(data, false)

	# 1. contacts
	var c_old: Array = await _contacts(data, true)
	var c_new: Array = await _contacts(data, false)
	var c_old2: Array = await _contacts(data, true)
	var c_new2: Array = await _contacts(data, false)
	print("  contacts (physics frame ms, mean of 240) old: pairs %d, %.3f / %.3f ms, reported %d | new: pairs %d, %.3f / %.3f ms, reported %d" % [
		c_old[0], c_old[1], c_old2[1], c_old[2], c_new[0], c_new[1], c_new2[1], c_new[2]])
	check(float(c_new[1]) + float(c_new2[1]) < float(c_old[1]) + float(c_old2[1]), "the physics frame cheaper without the carriages' reports")
	check(int(c_new[2]) == 0 and int(c_old[2]) > 0, "a placed train's carriages report no contacts (old %d)" % int(c_old[2]))
	check(int(c_new[0]) <= int(c_old[0]), "pairs no more than before (%d against %d)" % [int(c_new[0]), int(c_old[0])])

	# 2. built in steps
	var b_old: Array = await _spread_build(data, false)
	var b_new: Array = await _spread_build(data, true)
	print("  build (the build's own ms in one frame, worst; the tick's wall ms, worst): one go %d carriages, %.1f / %.1f ms | steps %d carriages, %.1f / %.1f ms, %d staged frames" % [
		b_old[0], b_old[1], b_old[4], b_new[0], b_new[1], b_new[4], b_new[3]])
	check(int(b_new[0]) >= 2 and int(b_new[0]) == int(b_old[0]), "the same train built in steps (%d carriages)" % int(b_new[0]))
	check(_same_xfs(b_old[2], b_new[2]), "placed where the one-go build places it")
	check(float(b_new[1]) < float(b_old[1]), "the dearest build tick lower (%.1f against %.1f ms)" % [float(b_new[1]), float(b_old[1])])
	check(int(b_new[3]) > int(b_new[0]), "spread over more frames than carriages (%d)" % int(b_new[3]))
	_tt_script().set("OLD_BUILD", false)

	# 3. the pool
	var p_old: Array = await _cycle(data, false)
	var p_new: Array = await _cycle(data, true)
	var st: Dictionary = p_new[4]
	print("  pool: first train %d carriages, pooled %d, second train %d carriages, reused %d, built %d" % [
		int(p_new[0]), p_new[3], int(p_new[2]), st["reused"], st["built"]])
	check(bool(p_old[6]) and bool(p_new[6]), "both trains spawned both ways")
	check(int(p_new[3]) == mini(int(p_new[0]), 14) and int(p_old[3]) == 0, "the leaving train's carriages pooled (%d)" % int(p_new[3]))
	check(int(st["reused"]) > 0, "the next train takes pooled carriages (%d)" % int(st["reused"]))
	var shared: int = p_new[7]
	print("  second train's carriages (* = the first train's): %s" % p_new[8])
	check(shared > 0 and shared >= int(st["reused"]), "the reused ones are the first train's carriages (%d, reused %d)" % [shared, int(st["reused"])])
	check(_same_xfs(p_old[1], p_new[1]), "the second train placed as the one built from nothing (%d carriages)" % (p_new[1] as Array).size())
	var flags_ok := true
	for fl in p_new[5]:
		if not (bool(fl[0]) and bool(fl[1]) and int(fl[2]) == Node.PROCESS_MODE_INHERIT and bool(fl[3]) and int(fl[4]) == 0 and not bool(fl[5])):
			flags_ok = false
	check(flags_ok, "a reused carriage: in the vehicle group, shown, processing, kinematic, no contact reports")
	var p_dent: Array = await _cycle(data, true, true)
	check(int(p_dent[3]) == int(p_dent[0]) - 1, "a dented carriage is freed, not pooled (%d of %d)" % [int(p_dent[3]), int(p_dent[0])])
	_tt_script().set("OLD_POOL", false)
	var src := FileAccess.get_file_as_string("res://scripts/vehicles/train_traffic.gd")
	check(src.contains("QC_OLD_TRAIN_BUILD\") == \"1\"") and src.contains("QC_OLD_TRAIN_POOL\") == \"1\""), "QC_OLD_TRAIN_BUILD / QC_OLD_TRAIN_POOL switch them off")
	check(FileAccess.get_file_as_string("res://scripts/vehicles/train_set.gd").contains("QC_OLD_TRAIN_CONTACTS\") == \"1\""), "QC_OLD_TRAIN_CONTACTS switches it off")
	print("simulation LOD tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)
