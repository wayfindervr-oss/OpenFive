extends RefCounted
## The cases of test_long_session_vehicles.gd (loaded by it once the autoloads are up).

const VehicleUpkeep := preload("res://scripts/vehicles/vehicle_upkeep.gd")
const M := "tailgater"
var fails := 0
var oks := 0
var tree: SceneTree
var root: Window
var floor_b: StaticBody3D

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		oks += 1
		print("ok   ", what)

class Host:
	extends Node
	var claimed := []
	var forgotten := 0
	func vehicle_claimed(v: Node) -> bool:
		return claimed.has(v)
	func forget_vehicle(_v: Node) -> void:
		forgotten += 1

class Traffic:
	extends Node3D
	var parked_cars: Array = []

class Slot:
	extends RefCounted
	var car: GtaVehicle

func _statics() -> void:
	# (a --script run may skip the classes' static initialisers)
	if GtaVehicleModel._tpl_mutex == null:
		GtaVehicleModel._tpl_mutex = Mutex.new()
	if GtaVehicleModel._parts_mutex == null:
		GtaVehicleModel._parts_mutex = Mutex.new()
	if VehicleMaterials._cache_lock == null:
		VehicleMaterials._cache_lock = Mutex.new()
	if GtaVehicleModel.VehicleMerge._lock == null:
		GtaVehicleModel.VehicleMerge._lock = Mutex.new()
	if LoaderWatch._mtx == null:
		LoaderWatch._mtx = Mutex.new()
	if GtaEngineAudio._slist_mtx == null:
		GtaEngineAudio._slist_mtx = Mutex.new()
	if GtaEngineAudio._prep_lock == null:
		GtaEngineAudio._prep_lock = Mutex.new()
	GtaVehicle.OLD_REST = OS.get_environment("QC_OLD_VEHICLE_REST") == "1"
	VehicleUpkeep.OLD_UPKEEP = OS.get_environment("QC_OLD_VEHICLE_UPKEEP") == "1"
	GtaEngineAudio.OLD_CAP = OS.get_environment("QC_OLD_ENGINE_CAP") == "1"

func run(t: SceneTree) -> int:
	tree = t
	root = t.root
	_statics()
	await tree.process_frame
	var engines := GtaEngineAudio.load_engines()
	if not GtaVehicleModel.exists(M) or not engines.has(M):
		print("skip  gamedata/vehicles/%s or its engine is not exported" % M)
		print("[test_long_session_vehicles] PASS (skipped)")
		return 0
	print("physics engine: ", ProjectSettings.get_setting("physics/3d/physics_engine"))
	var dir := GtaVehicleModel.VEH_DIR.path_join(M)
	var tex := ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGBA8))
	for f in RegEx.create_from_string("\"([^\"/]+\\.png)\"").search_all(FileAccess.get_file_as_string(dir.path_join("vehicle.json"))):
		VehicleMaterials.cache_texture(dir.path_join("tex").path_join(f.get_string(1)), tex)
	_floor()
	await _rest()
	await _left_cars()
	await _engines(engines)
	print("[test_long_session_vehicles] %s (%d ok, %d failed)" % ["PASS" if fails == 0 else "FAIL", oks, fails])
	return fails

func _floor() -> void:
	floor_b = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var bx := BoxShape3D.new()
	bx.size = Vector3(400, 2, 400)
	cs.shape = bx
	floor_b.add_child(cs)
	floor_b.position = Vector3(0, -1, 0)
	root.add_child(floor_b)

func _car(at: Vector3) -> GtaVehicle:
	var v := GtaVehicle.new()
	root.add_child(v)
	v.spawn(M)
	v.global_position = at + Vector3.UP
	return v

func _phys(secs: float) -> void:
	for i in int(secs * Engine.physics_ticks_per_second):
		await tree.physics_frame

func _until_rest(v: GtaVehicle, secs := 12.0) -> bool:
	for i in int(secs * Engine.physics_ticks_per_second):
		await tree.physics_frame
		if v.resting:
			return true
	return false

func _rest() -> void:
	var a := _car(Vector3.ZERO)
	check(await _until_rest(a), "a car nobody drives comes to rest (%d steps)" % a.steps)
	var y := a.global_position.y
	var s0 := a.steps
	await _phys(2.0)
	check(a.steps == s0, "asleep: %d physics steps in 2 s" % (a.steps - s0))
	check(absf(a.global_position.y - y) < 0.002, "and it stays where it stood (%.4f m)" % (a.global_position.y - y))
	# the throttle
	a.throttle = 0.5
	await _phys(1.0)
	check(not a.resting and a.speed > 0.5, "the throttle wakes it (%.1f m/s)" % a.speed)
	a.throttle = 0.0
	a.handbrake = true
	check(await _until_rest(a), "stopped again, asleep again")
	# somebody gets in
	a.rider = true
	await _phys(0.1)
	check(not a.resting, "its driver wakes it")
	a.rider = false
	await _until_rest(a)
	# a shove
	a.linear_velocity = Vector3(3, 0, 0)
	await _phys(0.1)
	check(not a.resting and a.linear_velocity.length() > 0.2, "a velocity wakes it")
	await _until_rest(a)
	# a moved one
	a.global_position += Vector3(4, 0.5, 0)
	await _phys(0.6)
	check(absf(a.global_position.y - y) < 0.05, "moved by a script it drops onto its wheels (%.3f m)" % (a.global_position.y - y))
	await _until_rest(a)
	# struck by another body
	var hit := RigidBody3D.new()
	hit.mass = 1500.0
	var cs := CollisionShape3D.new()
	cs.shape = BoxShape3D.new()
	hit.add_child(cs)
	root.add_child(hit)
	hit.global_position = a.global_position + Vector3(4.0, 0.6, 0)
	hit.linear_velocity = Vector3(-12, 0, 0)
	var p0 := a.global_position
	await _phys(0.6)
	check(not a.resting and a.global_position.distance_to(p0) > 0.1, "a car driven into moves (%.2f m)" % a.global_position.distance_to(p0))
	hit.free()
	await _until_rest(a)
	# the ground streams out
	p0 = a.global_position
	GtaVehicle.ground_ready = func(_p: Vector3) -> bool: return false
	floor_b.process_mode = Node.PROCESS_MODE_DISABLED
	await _phys(3.0)
	check(a.global_position.distance_to(p0) < 0.1, "asleep, its ground gone: it stays (%.2f m)" % a.global_position.distance_to(p0))
	a.wake()
	s0 = a.steps
	await _phys(3.0)
	check(a.global_position.distance_to(p0) < 0.1 and a.steps - s0 < 40, "awake, its ground gone: back where it stood (%.2f m, %d steps)" % [a.global_position.distance_to(p0), a.steps - s0])
	floor_b.process_mode = Node.PROCESS_MODE_INHERIT
	# left on a hill (12 deg), a light handbrake: it stands, and sleeps
	floor_b.rotation.x = deg_to_rad(12.0)
	floor_b.position = -floor_b.basis.y
	await _phys(0.1)
	var hb: float = a.hd.handbrake
	a.hd.handbrake = 0.1
	a.wake()
	a.global_transform = Transform3D(floor_b.basis, floor_b.basis.y * 0.6)
	a.linear_velocity = Vector3.ZERO
	a.angular_velocity = Vector3.ZERO
	a.handbrake = true
	p0 = a.global_position
	check(await _until_rest(a) and a.global_position.distance_to(p0) < 0.5, "left on a hill it stands and sleeps (%.2f m)" % a.global_position.distance_to(p0))
	a.hd.handbrake = hb
	floor_b.rotation.x = 0.0
	floor_b.position = Vector3(0, -1, 0)
	GtaVehicle.ground_ready = Callable()
	a.free()

func _left_cars() -> void:
	var main := Node3D.new()
	root.add_child(main)
	var rig := CharacterBody3D.new()
	rig.set_script(load("res://scripts/tests/_rig_stub.gd"))
	var cam := Camera3D.new()
	rig.add_child(cam)
	rig.set_meta("head", cam)
	main.add_child(rig)
	cam.make_current()
	var host := Host.new()
	host.name = "ScriptHost"
	main.add_child(host)
	var drv := VehicleDriver.new()
	drv.player = rig
	main.add_child(drv)
	var cars: Array = []
	for i in 3:
		var v := _car(Vector3(i * 6.0, 0, 0))
		cars.append(v)
		drv.enter_vehicle(v, true)
		await tree.process_frame
		v.engine_on = true
		if i == 0:
			v.linear_velocity = Vector3(0, 0, -6)
		drv.exit_vehicle(true)
		await tree.process_frame
	check(drv.upkeep.left.size() == 3, "three cars left behind")
	GtaAudio.engine_off_on_exit(cars[2])
	check(cars[0].engine_on, "left on the move, the engine still runs")
	await _phys(5.0)
	for i in 30:
		await tree.process_frame
	drv.upkeep.tick()
	check(not cars[0].engine_on, "and stops once the car has")
	host.claimed = [cars[1]]
	# near: all stay; 300 m away: the first goes, a script's and the last one stay; 500 m: the last goes too
	drv.upkeep.tick()
	check(drv.upkeep.left.size() == 3, "near them nothing goes")
	rig.global_position = Vector3(0, 0, 300)
	cam.look_at(Vector3(0, 0, 0))
	await tree.process_frame
	for i in 3:
		drv.upkeep.tick()
	check(drv.upkeep.left.size() == 3, "300 m away, looking at them: nothing goes")
	cam.look_at(Vector3(0, 0, 900))
	await tree.process_frame
	for i in 3:
		drv.upkeep.tick()
	check(not drv.upkeep.left.has(cars[0]) and drv.upkeep.left.size() == 2, "looking away: the first goes, a script's and the last one stay (%d)" % drv.upkeep.left.size())
	rig.global_position = Vector3(0, 0, 7000)
	await tree.process_frame
	for i in 3:
		drv.upkeep.tick()
	check(is_instance_valid(cars[1]) and drv.upkeep.left == [cars[1]], "7 km away the last one goes too, the script's stays")
	host.claimed = []
	drv.upkeep.tick()
	check(drv.upkeep.left.is_empty() and host.forgotten == 3, "and goes once the script lets it go (%d handles forgotten)" % host.forgotten)
	for i in 400:
		await tree.process_frame
		if cars.all(func(c: Variant) -> bool: return not is_instance_valid(c)):
			break
	check(cars.all(func(c: Variant) -> bool: return not is_instance_valid(c)), "their nodes are freed")
	# a crowd of left cars near the player: the oldest beyond CROWD_M goes
	rig.global_position = Vector3(0, 0, 120)
	cam.look_at(Vector3(0, 0, 900))
	for i in VehicleUpkeep.LEFT_MAX + 1:
		var v := _car(Vector3(-20.0 + i * 5.0, 0, 0))
		drv.upkeep._on_exited(v)
		cars.append(v)
	await tree.process_frame
	for i in 3:
		drv.upkeep.tick()
	check(drv.upkeep.left.size() == VehicleUpkeep.LEFT_MAX, "%d left cars about at most (%d)" % [VehicleUpkeep.LEFT_MAX, drv.upkeep.left.size()])
	for l in drv.upkeep.minute_lines():
		print("     ", l)
	check("left %d" % VehicleUpkeep.LEFT_MAX in drv.upkeep.minute_lines()[1], "the minute line counts the vehicles by owner")
	main.free()
	for c in cars:
		if is_instance_valid(c):
			c.free()

func _engines(engines: Dictionary) -> void:
	var cars: Array = []
	for i in 6:
		var v := _car(Vector3(-15.0 + i * 5.0, 0, 0))
		GtaAudio.attach_engine_to(v, M, false, engines)
		v.engine_on = true
		cars.append(v)
	var eng := func(i: int) -> GtaEngineAudio: return cars[i].get_node("EngineAudio") as GtaEngineAudio
	var lp := Vector3(-15, 1, 0)
	await _settle(lp)
	var on := 0
	for i in 6:
		on += 0 if eng.call(i)._pub_silent else 1
	check(on == GtaEngineAudio.ENGINES_MAX and eng.call(0).allowed and not eng.call(5).allowed, "six engines running near: the %d nearest synthesise (%d)" % [GtaEngineAudio.ENGINES_MAX, on])
	GtaEngineAudio.arbitrate(lp, cars[5])
	check(eng.call(5).allowed, "the player's own car always does")
	print("     ", GtaEngineAudio.minute_report(lp))
	# 7 km away: none
	var far := Vector3(7000, 0, 0)
	await _settle(far)
	var us := GtaEngineAudio.synth_total_us
	await _settle(far)
	check(GtaEngineAudio.synth_total_us == us, "7 km away: no synthesis at all (%d us)" % (GtaEngineAudio.synth_total_us - us))
	# back: they go on running, no ignition
	var e0: GtaEngineAudio = eng.call(0)
	var kids := e0.get_child_count()
	await _settle(lp)
	check(not e0._pub_silent and e0._fade >= 1.0 and e0.rpm <= GtaEngineAudio.IDLE_RPM + 0.01, "near again: it runs on")
	check(e0.get_child_count() <= kids + 1, "without an ignition (%d new sounds)" % (e0.get_child_count() - kids))
	# off: nothing to do either
	for c in cars:
		c.engine_on = false
	await _settle(lp)
	us = GtaEngineAudio.synth_total_us
	await _settle(lp)
	check(GtaEngineAudio.synth_total_us == us, "engines off: no synthesis")
	for c in cars:
		c.free()
	# the traffic layer: a parked car gets no engine
	var tr := Traffic.new()
	root.add_child(tr)
	for i in 2:
		var v := GtaVehicle.new()
		tr.add_child(v)
		v.spawn(M)
		v.wait_for_ground = false
		v.freeze = true
		v.global_position = Vector3(4.0 + i * 6.0, 0, 0)
	var sl := Slot.new()
	sl.car = tr.get_child(0)
	tr.parked_cars.append(sl)
	GtaAudio.update_traffic(tr, Vector3.ZERO, engines, 2, 35.0)
	check(tr.get_child(0).get_node_or_null("EngineAudio") == null, "a parked car makes no engine sound")
	check(tr.get_child(1).get_node_or_null("EngineAudio") != null, "the traffic car beside it does")
	tr.free()
	await tree.process_frame

## 1.5 s of frames with GtaAudio's 0.25 s pass.
func _settle(lp: Vector3) -> void:
	var t := Time.get_ticks_msec()
	var last := 0
	while Time.get_ticks_msec() - t < 1500:
		if Time.get_ticks_msec() - last > 250:
			last = Time.get_ticks_msec()
			GtaEngineAudio.arbitrate(lp, null)
		await tree.process_frame
