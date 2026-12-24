extends Node
## The cases of test_police_arrival.gd (see there).

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func run() -> int:
	_speed_profile()
	await _shed()
	_separation()
	await _exit_plans()
	return fails

## A point-mass car at 20 m/s, 80 m from its stop: full brake 9 m/s^2 (a car's handling brake_accel), throttle 3.
func _speed_profile() -> void:
	var brake_a := 9.0
	var decel := PoliceArrival.ARRIVE_DECEL
	var v := 20.0
	var x := 0.0
	var stop := 80.0
	var dt := 1.0 / 60.0
	var t := 0.0
	var brake_t := 0.0
	var max_dec := 0.0
	while t < 30.0:
		var vt := PoliceArrival.approach_speed(25.0, maxf(stop - x, 0.0), decel)
		var p := PoliceArrival.pedals(vt, v)
		var a := p.x * 3.0 - p.y * brake_a
		if p.y > 0.0:
			brake_t += dt
		var v2 := maxf(v + a * dt, 0.0)
		max_dec = maxf(max_dec, (v - v2) / dt)
		v = v2
		x += v * dt
		t += dt
		if vt <= 0.05 and v < PoliceArrival.STOPPED_V:
			break
	check(absf(x - stop) < 1.5, "the car stops at its stop point (%.2f m from it)" % (x - stop))
	check(brake_t > 1.5, "it slows down under the brake for a while, not a dead stop (%.2f s braking)" % brake_t)
	check(max_dec <= brake_a + 0.01, "never harder than the handling's brake (%.1f m/s^2)" % max_dec)
	check(PoliceArrival.approach_speed(25.0, 0.0, decel) == 0.0 and PoliceArrival.approach_speed(25.0, 1000.0, decel) == 25.0,
		"the profile: 0 at the stop, the pursuit speed far from it")

## A 4 x 3 x 6 m shed between an officer and its target: the steered officer goes round it.
func _shed() -> void:
	var w := Node3D.new()
	add_child(w)
	var shed := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4.0, 3.0, 6.0)
	cs.shape = box
	shed.add_child(cs)
	w.add_child(shed)
	shed.global_position = Vector3(0, 1.5, 0)
	var floor_b := StaticBody3D.new()
	var fcs := CollisionShape3D.new()
	var fbox := BoxShape3D.new()
	fbox.size = Vector3(60.0, 0.2, 60.0)
	fcs.shape = fbox
	floor_b.add_child(fcs)
	w.add_child(floor_b)
	floor_b.global_position = Vector3(0, -0.1, 0)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var space := get_viewport().world_3d.direct_space_state
	var ex: Array[RID] = []
	var target := Vector3(0.3, 0, 9.0)
	var p := Vector3(-0.2, 0, -9.0)
	# the old straight line runs through the shed
	var straight_hits := false
	for i in 50:
		var q := Vector3(-0.2, 0, -9.0).lerp(target, i / 49.0)
		if PoliceArrival.blocked_at(space, q, ex):
			straight_hits = true
	check(straight_hits, "the straight line (the old movement) passes through the shed")
	var inside := false
	var side := 0
	var det_t := 0.0
	var dt := 1.0 / 30.0
	var t := 0.0
	var yaw_dir := (target - p).normalized()
	while t < 20.0 and Vector2(p.x - target.x, p.z - target.z).length() > 0.6:
		var want := target - p
		want.y = 0.0
		want = want.normalized()
		det_t -= dt
		var r := PoliceArrival.heading(space, p, want, ex, side if det_t > 0.0 else 0)
		if int(r[1]) != 0:
			side = int(r[1])
			det_t = PoliceArrival.DETOUR_HOLD_S
		var h: Vector3 = r[0] if r[0] != Vector3.ZERO else want
		yaw_dir = yaw_dir.slerp(h, clampf(dt * 8.0, 0.0, 1.0)).normalized()
		var p0 := p
		p = PoliceArrival.slide(space, p, yaw_dir * 3.5 * dt, ex)
		if OS.get_environment("QC_DBG") == "1" and t > 3.0 and t < 3.6:
			var r0 := space.cast_motion(PoliceArrival._params(p0, yaw_dir * 3.5 * dt, ex))
			print("     t %.2f p0 %s -> %s h %s yaw %s sweep %s" % [t, p0, p, h, yaw_dir, r0])
		if PoliceArrival.blocked_at(space, p + Vector3.UP * 0.02, ex, 0.2):
			if not inside:
				print("     inside at %s (t %.2f)" % [p, t])
			inside = true
		t += dt
	check(not inside, "the steered officer is never inside the shed")
	check(Vector2(p.x - target.x, p.z - target.z).length() <= 0.6, "it gets round to the target (%.1f m off after %.1f s)" % [Vector2(p.x - target.x, p.z - target.z).length(), t])
	# against a wall straight on: the slide goes along it, not into it
	var p2 := PoliceArrival.slide(space, Vector3(-2.8, 0, 0), Vector3(1.0, 0, 0.6), ex)
	check(p2.x < -2.0 - PoliceArrival.CAP_R + 0.05 and p2.z > 0.3, "a step into the wall slides along it (%s)" % p2)
	w.queue_free()

func _separation() -> void:
	var push := PoliceArrival.separation(Vector3.ZERO, [Vector3(0.3, 0, 0)])
	check(push.x < 0.0 and absf(push.z) < 1e-4, "an officer 0.3 m to the right pushes this one left (%s)" % push)
	check(PoliceArrival.separation(Vector3.ZERO, [Vector3(2.0, 0, 0)]) == Vector3.ZERO, "none past SEP_M")

func _exit_plans() -> void:
	if not FileAccess.file_exists("res://gamedata/vehicles/police3/vehicle.json") \
			or not ResourceLoader.exists("res://gamedata/anims/veh@std@ps@enter_exit/get_out.tres"):
		print("skip  (police3 / veh@std@ps@enter_exit not exported: python -m gta5.seatclips)")
		return
	var car := GtaVehicle.new()
	add_child(car)
	if not car.spawn("police3"):
		print("skip  (police3 did not spawn)")
		car.queue_free()
		return
	car.freeze = true
	var d0 := PoliceArrival.plan(car, 0)
	var d1 := PoliceArrival.plan(car, 1)
	check(str(d0.get("exit", "")) == "veh@std@ds@enter_exit" and str(d0.get("door", "")) == "door_dside_f", "police3 driver: veh@std@ds@enter_exit, door_dside_f (%s)" % d0)
	check(str(d1.get("exit", "")) == "veh@std@ps@enter_exit" and str(d1.get("door", "")) == "door_pside_f", "police3 passenger: veh@std@ps@enter_exit, door_pside_f (%s)" % d1)
	check(str(d1.get("sit", "")) == "veh@std@ps@base", "the passenger sits with veh@std@ps@base sit")
	for seat in 2:
		var p := PoliceArrival.plan(car, seat)
		for c in ["get_out", "get_out_to_run"]:
			var a := PoliceArrival.clip(str(p["exit"]), c)
			if a == null:
				check(false, "%s %s exported" % [p["exit"], c])
				continue
			var seated := car.global_transform * PoliceArrival.seated_local(car, p, 1.0)
			var anc := PoliceArrival.anchor(seated, a)
			var end := car.global_transform.affine_inverse() * (anc * PoliceArrival.mover(a, a.length)).origin
			var out_side := end.x < -0.9 if seat == 0 else end.x > 0.9
			check(out_side, "seat %d %s ends outside its door's side (car frame x %.2f)" % [seat, c, end.x])
	car.queue_free()
