extends SceneTree
## Vehicle damage round (10-22 headset: "when my car gets hit it just dies"). Headless, on a flat floor: a car
## (QC_TEST_MODEL, default tailgater, else asea) driven nose first at 3 / 8 / 15 / 25 / 40 m/s into a static wall,
## and into a parked car of the same model (unfrozen, free to move), a fresh car for each run. Each run prints the
## body / engine health after the hit and checks the game-like outcome (FORMATS "Vehicle damage round"):
##   3 m/s   nothing (a parking bump)              8 m/s  a scratch (< 40 body)
##   15 m/s  a dent (< 200 body), engine fine       25 m/s a hard crash: engine not yet smoking or just
##   40 m/s  heavy damage, still alive (engine > 0: no single wall hit at 144 km/h kills the car outright)
## and that the car only counted one hit per crash (repeated contact frames add nothing): pushing on into the wall
## under throttle for 2 s after the hit costs no more health. Then the damage states: an engine set to 150 stalls
## under throttle and restarts; at -1 it burns, cannot drive, and explodes on its own.
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_damage.gd

var fails := 0
var floor_body: StaticBody3D

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var m := OS.get_environment("QC_TEST_MODEL") if OS.has_environment("QC_TEST_MODEL") else "tailgater"
	if not FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % m):
		m = "asea"
	if not FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % m):
		print("skip  (gamedata vehicles not exported)")
		quit(0)
		return
	floor_body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var rows: Array[String] = []
	var x := 0.0
	for target in ["wall", "car"]:
		for v in [3.0, 8.0, 15.0, 25.0, 40.0]:
			var r: Dictionary = await _crash(m, target, v, Vector3(x, 0, 0))
			x += 60.0
			rows.append("%-4s %4.0f m/s: hits %d, body %4.0f, engine %5.0f (after pushing on: body %4.0f engine %5.0f)%s" % [
				target, v, r.hits, r.body, r.engine, r.body2, r.engine2,
				"" if target == "wall" else ", the other car: body %.0f engine %.0f" % [r.obody, r.oengine]])
			_judge(m, target, v, r)
	print("  %s (fCollisionDamageMult %.2f, fEngineDamageMult %.2f, mass %.0f):" % [m, _hd(m, "fCollisionDamageMult"), _hd(m, "fEngineDamageMult"), _hd(m, "fMass")])
	for s in rows:
		print("    ", s)
	await _states(m, Vector3(x, 0, 0))
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _hd(m: String, k: String) -> float:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/vehicles/%s/vehicle.json" % m))
	return float(((d as Dictionary).get("handling", {}) as Dictionary).get("values", {}).get(k, 0.0))

func _spawn(m: String, at: Vector3) -> GtaVehicle:
	var car := GtaVehicle.new()
	root.add_child(car)
	car.spawn(m)
	car.global_position = at + Vector3(0, 1, 0)
	return car

## One crash: the car set moving at v nose first (-z) at a wall / a parked car 12 m ahead; returned: the healths
## just after the hit, and again after 2 s more of full throttle against it.
func _crash(m: String, target: String, v: float, at: Vector3) -> Dictionary:
	var car := _spawn(m, at)
	var other: GtaVehicle = null
	var wall: StaticBody3D = null
	for i in 90:
		await physics_frame
	var fwd := -car.global_basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var front := car.global_position + fwd * (-car.hull_min.z)
	if target == "wall":
		wall = StaticBody3D.new()
		var cs := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(20, 4, 1)
		cs.shape = box
		wall.add_child(cs)
		root.add_child(wall)
		wall.global_transform = Transform3D(Basis.looking_at(fwd, Vector3.UP), front + fwd * 12.5 + Vector3.UP * 1.0)
	else:
		# the parked car broadside on (a T-bone: its door side takes the hit)
		other = _spawn(m, Vector3(front.x, 0, front.z) + fwd * (12.0 + 1.2))
		other.global_basis = Basis(Vector3.UP, PI * 0.5) * car.global_basis
	for i in 60:
		await physics_frame
	var b0 := car.body_health
	var e0 := car.engine_health
	var hits0 := car.impacts
	# held at v up to the hit (the throttle cannot reach 40 m/s in 12 m: the speed is set each step until contact)
	var hit := false
	for i in 72 * 4:
		if not hit:
			car.linear_velocity = fwd * v
			car.angular_velocity = Vector3.ZERO
		await physics_frame
		if car.impacts > hits0 or (car.linear_velocity.dot(fwd) < v * 0.7 and i > 2):
			hit = true
		if hit and i > 0:
			break
	for i in 36:
		await physics_frame   # the crash settles (bounce, rebound contacts)
	var r := {"hits": car.impacts - hits0, "body": car.body_health, "engine": car.engine_health,
		"obody": other.body_health if other != null else 0.0, "oengine": other.engine_health if other != null else 0.0,
		"dbody": b0 - car.body_health, "dengine": e0 - car.engine_health}
	# pushing on into it: repeated contact must not count again
	car.engine_on = true
	for i in 144:
		car.throttle = 1.0
		await physics_frame
	car.throttle = 0.0
	r["body2"] = car.body_health
	r["engine2"] = car.engine_health
	car.queue_free()
	if other != null:
		other.queue_free()
	if wall != null:
		wall.queue_free()
	await physics_frame
	return r

func _judge(m: String, target: String, v: float, r: Dictionary) -> void:
	var tag := "%s %s %.0f m/s" % [m, target, v]
	var db: float = r.dbody
	var de: float = r.dengine
	check(r.hits >= 1 or v <= 3.0, "%s: the crash is a hit" % tag)
	check(r.hits <= 3, "%s: one crash, at most a rebound or two counted (%d)" % [tag, r.hits])
	check(r.body2 >= r.body - 15.0 and r.engine2 >= r.engine - 25.0, "%s: pushing on costs ~nothing (body %.0f -> %.0f, engine %.0f -> %.0f)" % [tag, r.body, r.body2, r.engine, r.engine2])
	if v <= 3.0:
		check(db < 5.0 and de < 5.0, "%s: a bump costs nothing (body -%.0f engine -%.0f)" % [tag, db, de])
	elif v <= 8.0:
		check(db < 40.0 and de < 60.0, "%s: a scratch (body -%.0f engine -%.0f)" % [tag, db, de])
	elif v <= 15.0:
		check(db < 200.0 and float(r.engine) > 600.0, "%s: a dent, the engine fine (body -%.0f engine %.0f)" % [tag, db, r.engine])
	elif v <= 25.0:
		check(float(r.engine) > 300.0, "%s: a hard crash, the engine running (engine %.0f)" % [tag, r.engine])
		if target == "wall":
			check(db > 60.0, "%s: costs real health (body -%.0f)" % [tag, db])
	else:
		check(float(r.engine) > 0.0, "%s: heavy damage, still alive (engine %.0f)" % [tag, r.engine])
		if target == "wall":
			check(de > 400.0, "%s: heavy engine damage (engine -%.0f)" % [tag, de])

## The damage states: stalls at low engine health, then the fire and the explosion.
func _states(m: String, at: Vector3) -> void:
	var car := _spawn(m, at)
	for i in 90:
		await physics_frame
	var vd := VehicleDamage.of(car)
	car.engine_health = 150.0
	vd.set_process(true)
	car.engine_on = true
	var stalled_steps := 0
	for i in 72 * 20:
		car.throttle = 1.0
		await physics_frame
		if car.stalled:
			stalled_steps += 1
	print("  engine 150: %d stalls, stalled %.1f s of 20, power x%.2f" % [vd.stalls, stalled_steps / 72.0, car.engine_power_factor()])
	check(vd.stalls >= 1 and stalled_steps < 72 * 12, "engine 150: cuts out under throttle and restarts (%d stalls)" % vd.stalls)
	car.throttle = 0.0
	car.engine_health = -1.0
	vd.set_process(true)
	var t := 0
	while not vd.exploded and t < 72 * 30:
		await physics_frame
		t += 1
		if t == 36:
			check(vd.burning and not car.engine_running(), "engine below 0: burning, dead")
	print("  engine -1: exploded after %.1f s" % (t / 72.0))
	check(vd.exploded, "engine below 0: burns down and explodes")
