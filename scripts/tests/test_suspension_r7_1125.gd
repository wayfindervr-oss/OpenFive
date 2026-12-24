extends SceneTree
## Handling round 7 (11-25; FORMATS "Handling round 7"): the suspension fitted on the real game's rows.
##  * synthetic (no game data): the force arms (VehicleHandling.susp7_arm), the switch (QC_OLD_SUSPENSION);
##  * with gamedata/vehicles (tailgater, on a flat floor, 72 Hz): the rest pose (level, every wheel at its bone, the
##    springs carrying the weight), the spring / damper response (a heave released from 4 cm down settles without
##    bobbing), the pitch under a full brake (dive per g against the game's 0.50 deg), the roll in a steady turn (roll per
##    g against the game's 0.91 deg), the weight transfer into the tyres (the front axle's load and its brake limit rise
##    under the brake, the outer wheels' in a turn).
## QC_OLD_SUSPENSION=1: the same file checks the old behaviour (pitched rest, the old dive and roll).
## Run: Godot --headless --path . --fixed-fps 72 --script res://scripts/tests/test_suspension_r7_1125.gd

var fails := 0
var oks := 0
var old := OS.get_environment("QC_OLD_SUSPENSION") not in ["", "0"] or OS.get_environment("QC_OLD_HANDLING_R7") not in ["", "0"]

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		oks += 1
		print("ok   ", what)

func near(a: float, b: float, tol: float) -> bool:
	return absf(a - b) <= tol

func _init() -> void:
	_run.call_deferred()

func _frames(n: int) -> void:
	for i in n:
		await physics_frame

func _run() -> void:
	await process_frame
	var vh: GDScript = load("res://scripts/vehicles/vehicle_handling.gd")
	var vt: GDScript = load("res://scripts/vehicles/vehicle_telemetry.gd")
	check(vh.susp7() == (not old), "the switch: round 7's suspension %s" % ("off (QC_OLD_SUSPENSION=1)" if old else "on"))
	var rc: float = vh.s7("rc")
	check(near(vh.susp7_arm(0.74, 0.445, 1.0), 0.74 - rc * 0.445, 1e-6), "arm: the centre of mass's height less %.2f of the roll centre's" % rc)
	check(near(vh.susp7_arm(0.74, 0.445, 0.5), 0.5 * (0.74 - rc * 0.445), 1e-6), "arm: scaled")
	check(vh.susp7_arm(0.2, 2.0, 1.0) == 0.0, "arm: never below the road's side of the centre of mass")
	# (round 7b) the centre of mass's guard along the car: police3's fragment cg sits 0.09 of the wheelbase behind its
	# front axle; a cg at 0.4 is kept
	var wm := [{"pos": [-0.8, 0.0, -1.43], "front": true}, {"pos": [0.8, 0.0, -1.43], "front": true},
		{"pos": [-0.8, 0.0, 1.42], "front": false}, {"pos": [0.8, 0.0, 1.42], "front": false}]
	check(is_equal_approx(vh.com_z_guard(-1.176, 0.05, wm), 0.05), "com guard: a cg at the front axle takes the box's centre")
	check(is_equal_approx(vh.com_z_guard(-0.29, 0.05, wm), -0.29), "com guard: a cg 0.4 of the way back is kept")
	check(vh.susp7b() == (not old and OS.get_environment("QC_OLD_HANDLING_R7B") in ["", "0"]), "round 7b's switch")
	check(vh.susp7c() == (vh.susp7b() and OS.get_environment("QC_OLD_HANDLING_R7C") in ["", "0"]), "round 7c's switch")
	if not FileAccess.file_exists("res://gamedata/vehicles/tailgater/vehicle.json"):
		print("skip  (gamedata/vehicles/tailgater not exported): the vehicle checks")
		_done()
		return
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	if OS.get_environment("QC_S7_BENCH") == "1":
		await _bench(vt)
		_done()
		return
	var car := GtaVehicle.new()
	root.add_child(car)
	car.spawn("tailgater")
	await vt.place(self, car, Vector3(0, 0, 1500), 2.5)
	# -- the rest pose
	var pitch0: float = vt.pitch_deg(car)
	var load_sum := 0.0
	var max_travel := 0.0
	for w in car.wheels:
		load_sum += float(w["load"])
		max_travel = maxf(max_travel, absf(float(w["travel"])))
	var mg := car.mass * 9.81
	check(near(load_sum, mg, 0.02 * mg), "at rest the springs carry the weight (%.0f N of %.0f)" % [load_sum, mg])
	if old:
		check(absf(pitch0) > 0.1, "QC_OLD_SUSPENSION: the body pitches at rest with its load split (%.3f deg)" % pitch0)
	else:
		check(absf(pitch0) < 0.05, "the body stands level at rest (%.3f deg; the game's tailgater 0.02)" % pitch0)
		check(max_travel < 0.006, "every wheel at its bone at rest (largest travel %.4f m)" % max_travel)
	# -- the heave: released from 4 cm down, the body comes back without bobbing
	var y0 := car.global_position.y
	car.global_position.y = y0 - 0.04
	car.linear_velocity = Vector3.ZERO
	var y_max := -1.0
	var y_min_after := 1.0
	var passed := false
	for i in 108:
		await physics_frame
		var dy := car.global_position.y - y0
		y_max = maxf(y_max, dy)
		if dy > 0.0:
			passed = true
		if passed:
			y_min_after = minf(y_min_after, dy)
	check(y_max < 0.02, "the heave overshoots %.1f mm past the rest (released from 40 mm)" % (y_max * 1000.0))
	check(absf(car.global_position.y - y0) < 0.003, "and has settled 1.5 s on (%.1f mm)" % ((car.global_position.y - y0) * 1000.0))
	# -- the pitch under a full brake from 20 m/s, and the loads it moves
	await vt.place(self, car, Vector3(0, 0, 1500), 1.0)
	var fs := 0.0
	for w in car.wheels:
		if w["front"]:
			fs += float(w["load"])
	car.linear_velocity = -car.global_basis.z * 20.0
	await _frames(10)
	car.brake = 1.0
	var dives: Array[float] = []
	var fl_max := 0.0
	var v_prev := car.speed
	for i in 50:
		await physics_frame
		var a := (v_prev - car.speed) * 72.0 / 9.81
		v_prev = car.speed
		var fl := 0.0
		for w in car.wheels:
			if w["front"]:
				fl += float(w["load"])
		fl_max = maxf(fl_max, fl)
		if i >= 30 and a > 0.5:
			dives.append((pitch0 - vt.pitch_deg(car)) / a)
	car.brake = 0.0
	dives.sort()
	var dive: float = dives[dives.size() / 2] if not dives.is_empty() else NAN
	if old:
		check(dive > 0.55, "QC_OLD_SUSPENSION: the old dive %.2f deg per g" % dive)
	else:
		check(near(dive, 0.50, 0.15), "dive under the full brake %.2f deg per g (the game's tailgater 0.50)" % dive)
	check(fl_max > fs * 1.15, "the brake moves load to the front tyres (%.0f N from %.0f standing)" % [fl_max, fs])
	# -- the roll in a steady turn at ~12 m/s
	await vt.place(self, car, Vector3(0, 0, 1500), 1.0)
	car.linear_velocity = -car.global_basis.z * 12.0
	car.steer = 0.25
	var rolls: Array[float] = []
	var outer := 0.0
	var inner := 0.0
	for i in 288:
		vt.hold_speed(car, 12.0)
		await physics_frame
		if i >= 180:
			var lat := car.speed * car.angular_velocity.y / 9.81
			if absf(lat) > 0.3:
				rolls.append(vt.roll_deg(car) / -lat)
			for w in car.wheels:
				if w["front"]:
					if w["right"]:
						inner += float(w["load"])
					else:
						outer += float(w["load"])
	car.steer = 0.0
	rolls.sort()
	var roll: float = absf(rolls[rolls.size() / 2]) if not rolls.is_empty() else NAN
	if old:
		check(roll > 0.5 and roll < 1.6, "QC_OLD_SUSPENSION: the old roll %.2f deg per g" % roll)
	else:
		# (round 7b) the side force's lever across 11 cars (VehicleHandling.SUSP7B_LAT) puts the tailgater 24-35 % over the game's
		# own 0.91 (round 7: +12 %), the price of mending the picador, police3 and adder (FORMATS "Handling round 7b")
		# (round 7c: the lever from the box centre's height, 1.08 on the rows, +18 %)
		check(near(roll, 0.91, 0.4 if vh.susp7b() and not vh.susp7c() else 0.25), "roll in a steady turn %.2f deg per g (the game's tailgater 0.91)" % roll)
	check(outer > inner * 1.1, "the turn moves load to the outer front tyre (%.0f / %.0f N summed)" % [outer, inner])
	car.queue_free()
	_done()

## QC_S7_BENCH=1: the cost of the cars' physics step, 40 cars (traffic-like: nobody's the player's) weaving at 15 m/s
## on the floor, the mean of Performance's physics process time over 720 ticks after a warm-up; run it with and without
## QC_OLD_SUSPENSION=1.
func _bench(vt: GDScript) -> void:
	var cars: Array[GtaVehicle] = []
	for i in 40:
		var c := GtaVehicle.new()
		root.add_child(c)
		c.spawn(["tailgater", "infernus", "bodhi2", "mule"][i % 4])
		await vt.place(self, c, Vector3((i % 8) * 12.0 - 48.0, 0, 1500.0 - float(i / 8) * 30.0), 0.0)
		cars.append(c)
	await _frames(144)
	var total := 0.0
	var n := 0
	for f in 864:
		for i in cars.size():
			var c := cars[i]
			vt.hold_speed(c, 15.0)
			c.steer = 0.3 * sin(float(f) / 72.0 * 2.0 + float(i))
		await physics_frame
		if f >= 144:
			total += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)
			n += 1
	print("bench: %s, 40 cars, physics process %.3f ms a tick (mean of %d)" % ["old suspension" if old else "round 7 suspension", total / n * 1000.0, n])
	for c in cars:
		c.queue_free()

func _done() -> void:
	print("%d ok, %d failure(s)" % [oks, fails])
	quit(1 if fails > 0 else 0)
