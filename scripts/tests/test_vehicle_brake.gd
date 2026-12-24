extends SceneTree
## Braking and the brake / reverse hand-over against the game (the 10-19 headset note: "going from reverse to
## forward and vice versa ... just a gradual slow, no real effect of braking"):
##  * from 25 m/s, full brake in a straight line: the mean deceleration from 23 to 12 m/s within BRAKE_TOL_G of
##    the game's (bar/audio_ref/aud_veh_*_steer_hs_log.csv brake rows on level road: buffalo2 1.94-2.12 g with
##    no / some steering, tailgater 1.76-1.81 g, infernus 1.66 g at full lock), the stopping distance logged,
##    the nose dives (pitch down while braking; the game's -0.9 .. -1.6 deg);
##  * the brake held never selects reverse while moving forward; at a standstill it does, and the car backs
##    off; the throttle while reversing brakes just as hard, then drives forward again.
## Without gamedata/vehicles: skipped. QC_TEST_ONLY=a,b picks the models (default tailgater, buffalo2, infernus).
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_brake.gd

const GAME_G := {"buffalo2": 2.0, "tailgater": 1.9, "infernus": 1.9}   # straight-line estimates (see above)
const BRAKE_TOL_G := 0.25

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	if not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var models := ["tailgater", "buffalo2", "infernus"]
	if OS.has_environment("QC_TEST_ONLY"):
		models = Array(OS.get_environment("QC_TEST_ONLY").split(","))
	var x := -150.0
	for m in models:
		await _one(m, x)
		x += 40.0
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _hold(car: GtaVehicle) -> void:
	# straight down -Z
	var f := -car.global_basis.z
	car.steer = clampf(-atan2(f.x, -f.z) * 4.0, -1.0, 1.0) if car.speed >= 0.0 else 0.0

func _pitch(car: GtaVehicle) -> float:
	# + = nose up
	return rad_to_deg(asin(clampf(-car.global_basis.z.y, -1.0, 1.0)))

func _one(m: String, x: float) -> void:
	var car := GtaVehicle.new()
	root.add_child(car)
	if not car.spawn(m):
		check(false, "%s loads" % m)
		return
	car.position = Vector3(x, 1.0, 1800.0)
	car.rider = true
	for i in 150:
		await physics_frame
	var pitch0 := _pitch(car)
	car.throttle = 1.0
	var n := 0
	while car.speed < 25.5 and n < 72 * 30:
		_hold(car)
		await physics_frame
		n += 1
	car.throttle = 0.0
	car.brake = 1.0
	var t := 0.0
	var t23 := -1.0
	var t12 := -1.0
	var p0 := car.global_position
	var v0 := car.speed
	var dive := 0.0
	var rev_early := false
	while car.speed > 0.3 and t < 10.0:
		_hold(car)
		await physics_frame
		t += 1.0 / 72.0
		if t23 < 0.0 and car.speed <= 23.0:
			t23 = t
		if t12 < 0.0 and car.speed <= 12.0:
			t12 = t
		dive = minf(dive, _pitch(car) - pitch0)
		if car.gear < 0 and car.speed > 0.6:
			rev_early = true
	var dist := p0.distance_to(car.global_position)
	var g := (23.0 - 12.0) / maxf(t12 - t23, 1e-3) / 9.81
	var want: float = GAME_G.get(m, 1.9)
	print("  %s: brake from %.1f m/s: %.2f g (23 -> 12 m/s), stopped in %.2f s over %.1f m, nose dive %.2f deg" % [m, v0, g, t, dist, dive])
	check(absf(g - want) <= BRAKE_TOL_G, "%s: braking %.2f g vs the game's ~%.1f g" % [m, g, want])
	check(dive < -0.5, "%s: the nose dives under braking (%.2f deg)" % [m, dive])
	check(not rev_early, "%s: no reverse while still rolling forward" % m)
	# the brake still held at a standstill: reverse
	var tr := 0.0
	var pr := car.global_position
	while tr < 4.0:
		_hold(car)
		await physics_frame
		tr += 1.0 / 72.0
	var back := (car.global_position - pr).dot(car.global_basis.z)
	print("  %s: reverse: gear %d, %.1f m back in 4 s, %.1f m/s" % [m, car.gear, back, car.speed])
	check(car.gear < 0 and back > 3.0, "%s: brake held at a standstill reverses (%.1f m)" % [m, back])
	# throttle while reversing: brakes as hard, then drives forward
	var vr := car.speed
	car.brake = 0.0
	car.throttle = 1.0
	var tf := 0.0
	var tstop := -1.0
	while tf < 3.0:
		_hold(car)
		await physics_frame
		tf += 1.0 / 72.0
		if tstop < 0.0 and car.speed > -0.3:
			tstop = tf
	var g_r := -vr / maxf(tstop, 1e-3) / 9.81
	print("  %s: throttle from %.1f m/s reversing: stopped in %.2f s (%.2f g), then %.1f m/s forward, gear %d" % [m, vr, tstop, g_r, car.speed, car.gear])
	check(tstop > 0.0 and g_r > 1.0 and car.speed > 2.0 and car.gear >= 0, "%s: throttle brakes the reverse (%.2f g) and drives on" % [m, g_r])
	car.queue_free()
	await physics_frame
