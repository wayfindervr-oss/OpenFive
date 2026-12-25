extends SceneTree
## Struck traffic (TrafficKnock; user 10-24: "motorcycles are solid bricks and damaged my car"). Headless, flat floor:
## the player's car (tailgater, else asea) driven nose first at 10 / 20 m/s into a frozen traffic bike (bati, on rails
## at a stop, broadside on), a frozen parked car (broadside) and a frozen traffic car stopped on its lane (broadside),
## each held by a TrafficPopulation node (its _wake_step every physics step, as update() runs it). Printed: who moves,
## the struck vehicle's speed after the hit, the bike's roll, both healths. QC_TRAFFIC_KNOCK=0: the old behaviour (no
## wake: a frozen body is a wall) for the before numbers. Gameplay fixes 10-25: a struck parked car slides a short way
## (handbrake on, its wheels held: no self-reversing), and a bati with a seated ped rider (a_m_y_hipster_01, skipped
## when not exported) struck at 10 m/s throws the rider clear. QC_TK_TRACE=1 prints the struck body every 0.25 s.
## Run: Godot --headless --path . --script res://scripts/tests/test_traffic_knock.gd

var fails := 0
var off := OS.get_environment("QC_TRAFFIC_KNOCK") == "0"

func check(cond: bool, what: String) -> void:
	if off:
		print("     ", what)
		return
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _model(names: Array) -> String:
	for n in names:
		if FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % n):
			return n
	return ""

func _run() -> void:
	var m := _model(["tailgater", "asea"])
	var bike := _model(["bati", "akuma", "bagger", "faggio2"])
	if m.is_empty() or bike.is_empty():
		print("skip  (gamedata vehicles not exported)")
		quit(0)
		return
	var fl := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	fl.add_child(cs)
	root.add_child(fl)
	var rows: Array[String] = []
	var x := 0.0
	for target in ["bike", "parked", "traffic", "rider"]:
		for v in ([10.0] if target == "rider" else [10.0, 20.0]):
			var r: Dictionary = await _crash(m, bike if target in ["bike", "rider"] else m, target, v, Vector3(x, 0, 0))
			if target == "rider":
				if r.rider == "":
					print("skip  rider: no ped exported (%s)" % RIDER_PED)
					continue
				rows.append("rider   %2.0f m/s: %s, %.1f m from the seat, bike moved %.1f m" % [v, r.rider, r.rider_dist, r.moved])
				check(r.rider != "seated", "rider %.0f m/s: the rider comes off the struck bike (%s)" % [v, r.rider])
				check(r.rider_dist > 1.0, "rider %.0f m/s: thrown clear of the seat (%.1f m)" % [v, r.rider_dist])
				continue
			x += 80.0
			rows.append("%-7s %2.0f m/s: player %s body %4.0f engine %4.0f, dv %.1f | struck %s moved %.1f m, speed %.1f m/s, roll %3.0f deg, body %4.0f engine %4.0f, woken %s" % [
				target, v, m, r.body, r.engine, r.dv, r.model, r.moved, r.ospeed, r.roll, r.obody, r.oengine, r.woken])
			var tag := "%s %.0f m/s" % [target, v]
			if target == "parked":
				# a parked GTA V car: handbrake on, the tyres' side grip (INFERRED target: a 10 m/s T-bone slides it 2-5 m)
				check(r.moved < (5.5 if v < 15.0 else 9.0), "%s: the struck parked car slides a short way (%.1f m)" % [tag, r.moved])
			check(r.moved > 0.5, "%s: the struck vehicle moves (%.1f m)" % [tag, r.moved])
			check(r.woken, "%s: woken before / at the contact" % tag)
			if target == "bike":
				check(r.body > 990.0, "%s: a 200 kg bike barely dents the car (body %.0f)" % [tag, r.body])
				check(r.roll > 45.0, "%s: the bike goes down (roll %.0f deg)" % [tag, r.roll])
				check(r.ospeed > v * 0.4 or r.moved > 3.0, "%s: the bike is thrown (%.1f m/s)" % [tag, r.ospeed])
			else:
				check(r.body >= r.obody - 60.0, "%s: equal masses share the damage (player %.0f, struck %.0f)" % [tag, r.body, r.obody])
	print("  player %s (mass %.0f) into %s (mass %.0f)%s:" % [m, _hd(m, "fMass"), bike, _hd(bike, "fMass"), " [QC_TRAFFIC_KNOCK=0: no wake]" if off else ""])
	for s in rows:
		print("    ", s)
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

const RIDER_PED := "a_m_y_hipster_01"
var _pop: PedPopulation

## A seated rider for the bike (the population's driver seat: seat_f less the ped's root height), or null.
func _rider(bike: GtaVehicle) -> AmbientPed:
	if not FileAccess.file_exists("res://gamedata/peds/%s/0/ped.json" % RIDER_PED) and not DirAccess.dir_exists_absolute("res://gamedata/peds/%s" % RIDER_PED):
		return null
	if _pop == null:
		_pop = PedPopulation.new()
		_pop.name = "Peds"
		_pop.data = PopData.new()
		_pop.set_process(false)
		root.add_child(_pop)
	var p := AmbientPed.new()
	_pop.add_child(p)
	if not p.setup(RIDER_PED, "peds/%s/0" % RIDER_PED, false, "move_m@generic"):
		p.queue_free()
		return null
	p.set_lod(0)
	p.state = AmbientPed.DRIVER
	_pop.peds.append(p)
	p.reparent(bike)
	var bone := "seat_f" if bike.model.bone_index("seat_f") >= 0 else "seat_dside_f"
	p.transform = Transform3D(Basis(), bike.model.bone_position(bone) - Vector3(0, p.root_height, 0))
	return p

func _hd(m: String, k: String) -> float:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/vehicles/%s/vehicle.json" % m))
	return float(((d as Dictionary).get("handling", {}) as Dictionary).get("values", {}).get(k, 0.0))

func _spawn(m: String, at: Vector3) -> GtaVehicle:
	var car := GtaVehicle.new()
	root.add_child(car)
	car.spawn(m)
	car.global_position = at + Vector3(0, 1, 0)
	return car

func _crash(m: String, om: String, target: String, v: float, at: Vector3) -> Dictionary:
	var tp := TrafficPopulation.new()
	root.add_child(tp)
	var car := _spawn(m, at)
	for i in 90:
		await physics_frame
	tp.player_node = car
	var fwd := -car.global_basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var front := car.global_position + fwd * (-car.hull_min.z)
	var other := _spawn(om, Vector3(front.x, 0, front.z) + fwd * 13.0)
	other.global_basis = Basis(Vector3.UP, PI * 0.5) * car.global_basis
	for i in 90:
		await physics_frame   # (settled on its wheels, then frozen as the traffic holds it)
	other.controller = tp
	var ag := TrafficPopulation.Agent.new()
	ag.car = other
	ag.model = om
	ag.bike = other.wheels.size() == 2
	ag.parked = target == "parked"
	var rider: AmbientPed = null
	if target == "rider":
		rider = _rider(other)
		ag.driver = rider
		tp.peds = _pop
	if ag.parked:
		tp.parked_cars.append(ag)
	else:
		tp.agents.append(ag)
	var xf0 := other.global_transform
	tp._set_kinematic(other, true)
	var p0 := xf0.origin
	var hits0 := car.impacts
	var hit := false
	var woken := false
	for i in 72 * 4:
		if not hit:
			car.linear_velocity = fwd * v
			car.angular_velocity = Vector3.ZERO
		if other.freeze:
			other.global_transform = xf0   # (on rails: the traffic places its frozen bodies every tick, TrafficPopulation._place)
		tp._wake_step(1.0 / 72.0)
		await physics_frame
		woken = woken or not other.freeze
		if car.impacts > hits0 or (car.linear_velocity.dot(fwd) < v * 0.7 and i > 2):
			hit = true
		if hit:
			break
	var ospeed := 0.0
	for i in 8:
		await physics_frame
		ospeed = maxf(ospeed, other.linear_velocity.length())
	var dv := v - car.linear_velocity.dot(fwd)
	for i in 72 * 3:
		car.brake = 1.0
		await physics_frame
		if OS.get_environment("QC_TK_TRACE") == "1" and i % 18 == 0:
			var nc := 0
			for w in other.wheels:
				nc += 1 if w["contact"] else 0
			print("  trace %s t %.2f moved %.2f v %s y %.2f contacts %d hb %s brake %.1f freeze %s player v %.1f gap %.2f" % [target,
				i / 72.0, other.global_position.distance_to(p0), other.linear_velocity, other.global_position.y - p0.y, nc,
				other.handbrake, other.brake, other.freeze, car.linear_velocity.length(), car.global_position.distance_to(other.global_position)])
	var roll := rad_to_deg(acos(clampf(other.global_basis.y.dot(Vector3.UP), -1.0, 1.0)))
	var rider_how := ""
	var rider_dist := 0.0
	if rider != null and is_instance_valid(rider):
		var on_bike := rider.get_parent() == other
		var rag := rider.get_node_or_null("PedRagdoll") != null
		rider_how = "seated" if on_bike else ("ragdoll" if rag else "off (state %d)" % rider.state)
		var bone := "seat_f" if other.model.bone_index("seat_f") >= 0 else "seat_dside_f"
		var hips := rider.skeleton.find_bone("SKEL_Pelvis") if rider.skeleton != null else -1
		var rp := rider.skeleton.global_transform * rider.skeleton.get_bone_global_pose(hips).origin if hips >= 0 else rider.global_position
		# (Jolt round 2) a live ragdoll: its pelvis body (the skeleton's pose read outside the simulator's write is the
		# animation's, where the ped was when it came off: 0.9 m from the seat under Jolt, whose ragdoll was still live)
		var pr := rider.get_node_or_null("PedRagdoll")
		if pr != null and pr.has_method("body_point"):
			var bp: Vector3 = pr.call("body_point", "SKEL_Pelvis")
			if bp != Vector3.INF:
				rp = bp
		rider_dist = rp.distance_to(other.global_transform * other.model.bone_position(bone))
	var r := {"body": car.body_health, "engine": car.engine_health, "dv": dv, "model": om, "moved": other.global_position.distance_to(p0),
		"ospeed": ospeed, "roll": roll, "obody": other.body_health, "oengine": other.engine_health, "woken": woken, "rider": rider_how, "rider_dist": rider_dist}
	car.queue_free()
	other.queue_free()
	tp.queue_free()
	await physics_frame
	return r
