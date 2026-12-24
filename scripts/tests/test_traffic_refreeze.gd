extends SceneTree
## Traffic re-freeze (11-08, after the police cars' jump: PoliceDispatch._parked, ba61f980). A struck traffic car is a
## free body until it rests; TrafficPopulation then freezes it again where it stands (_set_kinematic: a parked car after
## PARKED_REST_S, a lane car back on rails). A kinematic body keeps the last target it was given while it rode its rails,
## and the step after the freeze can put the body back there. Headless, flat floor, as test_traffic_knock: a tailgater
## driven at 10 m/s into a parked (frozen, placed every tick as the rails do) tailgater; once the struck car rests, it
## is frozen again and watched for 2 s: it must stay where it stopped. QC_OLD_TRAFFIC_REFREEZE=1: the freeze as before.
## Run: Godot --headless --path . --script res://scripts/tests/test_traffic_refreeze.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _spawn(m: String, at: Vector3):
	var car = (load("res://scripts/vehicles/gta_vehicle.gd") as GDScript).new()
	root.add_child(car)
	car.spawn(m)
	car.global_position = at + Vector3(0, 1, 0)
	return car

func _run() -> void:
	if not FileAccess.file_exists("res://gamedata/vehicles/tailgater/vehicle.json"):
		print("skip  (gamedata vehicles not exported)")
		quit(0)
		return
	var TP: GDScript = load("res://scripts/population/traffic_population.gd")
	TP.set("OLD_REFREEZE", OS.get_environment("QC_OLD_TRAFFIC_REFREEZE") == "1")
	var fl := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	fl.add_child(cs)
	root.add_child(fl)
	for target in ["parked", "traffic"]:
		var tp: Node = TP.new()
		root.add_child(tp)
		var car = _spawn("tailgater", Vector3(0, 0, 0) if target == "parked" else Vector3(200, 0, 0))
		for i in 90:
			await physics_frame
		tp.set("player_node", car)
		var fwd: Vector3 = -car.global_basis.z
		fwd.y = 0.0
		fwd = fwd.normalized()
		var front: Vector3 = car.global_position + fwd * (-float(car.hull_min.z))
		var other = _spawn("tailgater", Vector3(front.x, 0, front.z) + fwd * 13.0)
		other.global_basis = Basis(Vector3.UP, PI * 0.5) * car.global_basis
		for i in 90:
			await physics_frame
		other.set("controller", tp)

		var ag = load("res://scripts/population/traffic_population.gd").Agent.new()
		ag.car = other
		ag.model = "tailgater"
		ag.parked = target == "parked"
		if ag.parked:
			(tp.get("parked_cars") as Array).append(ag)
		else:
			(tp.get("agents") as Array).append(ag)
		var xf0: Transform3D = other.global_transform
		tp.call("_set_kinematic", other, true)
		var hit := false
		var hits0: int = car.impacts
		for i in 72 * 4:
			if not hit:
				car.linear_velocity = fwd * 10.0
				car.angular_velocity = Vector3.ZERO
			if other.freeze:
				other.global_transform = xf0   # (the rails place a frozen body every tick: its kinematic target)
			tp.call("_wake_step", 1.0 / 72.0)
			await physics_frame
			# (as test_traffic_knock: the contact itself, the player's car slowed or its impact counter up)
			if car.impacts > hits0 or (car.linear_velocity.dot(fwd) < 7.0 and i > 2):
				hit = true
			if hit:
				break
		# both cars brake; the struck car slides and rests
		for i in 72 * 4:
			car.brake = 1.0
			await physics_frame
		var rest: Vector3 = other.global_position
		var moved_off := rest.distance_to(xf0.origin)
		# frozen again where it stands, as _update_parked / _to_rails do
		tp.call("_set_kinematic", other, true)
		var worst := 0.0
		for i in 72 * 2:
			await physics_frame
			worst = maxf(worst, other.global_position.distance_to(rest))
		print("  %s: knocked %.1f m off its spot; after the re-freeze it moved %.2f m (%.2f m from its old spot)" % [target, moved_off,
			worst, other.global_position.distance_to(xf0.origin)])
		check(moved_off > 0.5, "%s: the struck car was pushed off its spot (%.1f m)" % [target, moved_off])
		check(worst < 0.05, "%s: frozen again, it stays where it stopped (moved %.2f m)" % [target, worst])
		car.queue_free()
		other.queue_free()
		tp.queue_free()
		await physics_frame
	print("test_traffic_refreeze: %d fail(s)" % fails)
	quit(1 if fails > 0 else 0)
