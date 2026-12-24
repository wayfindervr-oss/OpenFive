extends SceneTree
## Steering and braking fit (11-11; FORMATS "Steering and braking fit (11-11)"): numeric checks of what the round
## changed.
##  * synthetic (no game data): the game's wheel rate by speed (VehicleHandling.steer_rate_share), the triggers' dead
##    zone (trigger_to_pedal), the rows' raw pad values (VehicleTelemetry.raw_of), the lateral law's slopes;
##  * with gamedata/vehicles (tailgater): the wheel's time to 63 % of the lock at 25 m/s for the player's car (the
##    game's rate: 0.16 s) and for a car nobody marks as the player's (0.105 s as before); the player mark expires;
##    VehicleDriver reads the pad at the physics tick (the wheel moves in the tick the stick does) and applies the
##    triggers' dead zone; a full brake from 28 m/s stops at the game's rate for the tailgater.
## QC_OLD_HANDLING_1111=1: the same file checks the old behaviour (0.105 s for both, raw triggers, the stick read in
## _process).
## Run: Godot --headless --path . --fixed-fps 72 --script res://scripts/tests/test_vehicle_steer_brake_1111.gd

var fails := 0
var oks := 0
var old := OS.get_environment("QC_OLD_HANDLING_1111") not in ["", "0"]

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
	# (loaded at run time: a parse-time reference compiles the game scripts before the autoloads exist)
	var vh: GDScript = load("res://scripts/vehicles/vehicle_handling.gd")
	var vt: GDScript = load("res://scripts/vehicles/vehicle_telemetry.gd")
	# -- the wheel's rate: the share of its gap closed per 60 Hz frame, by speed
	check(near(vh.steer_rate_share(0.0, 1.0 / 60.0), 0.170, 1e-6), "wheel rate at rest: 0.170 of the gap per 60 Hz frame")
	check(near(vh.steer_rate_share(15.0, 1.0 / 60.0), 0.12675, 1e-6), "wheel rate at 15 m/s: 0.127")
	check(near(vh.steer_rate_share(30.0, 1.0 / 60.0), 0.0835, 1e-6) and near(vh.steer_rate_share(55.0, 1.0 / 60.0), 0.0835, 1e-6),
		"wheel rate from 30 m/s up: 0.0835")
	# the same curve whatever the tick: five 60 Hz frames = six 72 Hz ticks
	var g60 := 1.0
	var g72 := 1.0
	for i in 5:
		g60 *= 1.0 - vh.steer_rate_share(20.0, 1.0 / 60.0)
	for i in 6:
		g72 *= 1.0 - vh.steer_rate_share(20.0, 1.0 / 72.0)
	check(near(g60, g72, 1e-6), "the wheel's gap after 1/12 s is the same at 60 and at 72 Hz (%.5f, %.5f)" % [g60, g72])
	var tau0 := -(1.0 / 60.0) / log(1.0 - vh.steer_rate_share(0.0, 1.0 / 60.0))
	var tau40 := -(1.0 / 60.0) / log(1.0 - vh.steer_rate_share(40.0, 1.0 / 60.0))
	check(near(tau0, 0.0895, 0.002) and near(tau40, 0.191, 0.002), "time constants %.4f s at rest, %.4f s at 40 m/s (0.0895, 0.191)" % [tau0, tau40])
	# -- the triggers
	if old:
		check(near(vh.trigger_to_pedal(0.1), 0.1, 1e-6) and near(vh.trigger_to_pedal(0.625), 0.625, 1e-6), "QC_OLD_HANDLING_1111: the raw trigger")
	else:
		check(vh.trigger_to_pedal(0.1) == 0.0 and vh.trigger_to_pedal(0.25) == 0.0, "trigger: nothing in the first quarter")
		check(near(vh.trigger_to_pedal(0.625), 0.5, 1e-6) and near(vh.trigger_to_pedal(1.0), 1.0, 1e-6), "trigger: 0.625 -> 0.5, 1 -> 1")
		# the game's own values: (r / 255 - 0.25) / 0.75 for the pad's 8-bit r
		check(near(vh.trigger_to_pedal(64.0 / 255.0), 0.0013, 2e-4) and near(vh.trigger_to_pedal(65.0 / 255.0), 0.0065, 2e-4),
			"trigger: the pad's r 64 and 65 give the logs' smallest values 0.0013 and 0.0065")
	check(near(vh.stick_to_steer(32.0 / 127.0), 0.0026, 2e-4) and near(vh.stick_to_steer(33.0 / 127.0), 0.0131, 2e-4),
		"stick: the pad's r 32 and 33 give the logs' smallest values 0.0026 and 0.0131")
	for c in [0.25, 0.5, 1.0, -0.5]:
		check(near(vh.stick_to_steer(vt.raw_of(c)), c, 1e-6), "raw_of(%.2f) = %.4f goes back to %.2f through the dead zone" % [c, vt.raw_of(c), c])
	check(vt.raw_of(0.0) == 0.0, "raw_of(0) = 0")
	# -- the lateral law's slopes
	check(near(vh.lat_gain(10.0, true), 0.9, 1e-6) and near(vh.lat_gain(60.0, true), 0.9, 1e-6), "lateral law: the steered axle's slope 0.9 of fTractionCurveMax / fTractionCurveLateral at every speed")
	check(near(vh.lat_gain(18.0, false), 0.41 * pow(18.0, 0.68), 1e-6) and vh.lat_gain(18.0, false) > 2.4 and vh.lat_gain(18.0, false) < 3.5,
		"lateral law: the fixed axle's slope %.2f at 18 m/s (the logs: 2.4-3.5 per car)" % vh.lat_gain(18.0, false))
	var hd = vh.new()
	hd.setup({"name": "T", "values": {"fTractionCurveMax": 2.5, "fTractionCurveMin": 2.2, "fTractionCurveLateral": 20.0}, "sub": []})
	check(near(hd.lateral_mu_fit(deg_to_rad(10.0), 1.0), 1.25, 1e-4) and near(hd.lateral_mu_fit(deg_to_rad(10.0), 2.0), 2.5, 1e-4)
		and near(hd.lateral_mu_fit(deg_to_rad(40.0), 2.0), 2.2, 1e-4), "lateral law: a straight rise to fTractionCurveMax, then down to fTractionCurveMin")
	if not FileAccess.file_exists("res://gamedata/vehicles/tailgater/vehicle.json"):
		print("skip  (gamedata/vehicles/tailgater not exported): the vehicle checks")
		_done()
		return
	await _vehicle(vh, vt)
	_done()

func _done() -> void:
	print("%d ok, %d failure(s)" % [oks, fails])
	quit(1 if fails > 0 else 0)

func _car(vt: GDScript, at: Vector3) -> GtaVehicle:
	var car := GtaVehicle.new()
	root.add_child(car)
	car.spawn("tailgater")
	await vt.place(self, car, at)
	return car

## The wheel's time (s) to 63 % of the lock after full input at `speed`, the car held at that speed.
func _wheel_t63(car: GtaVehicle, speed: float, as_player: bool) -> float:
	car.steer = 0.0
	car.steer_angle = 0.0
	car.angular_velocity = Vector3.ZERO
	car.linear_velocity = -car.global_basis.z * speed
	await physics_frame
	car.steer = 1.0
	for i in 72:
		if as_player:
			car.mark_player_driven()
		car.linear_velocity = -car.global_basis.z * speed   # (held at speed; the turn itself is not the subject)
		car.angular_velocity = Vector3.ZERO
		await physics_frame
		if car.steer_angle >= 0.63 * car.hd.steer_lock:
			car.steer = 0.0
			return float(i + 1) / 72.0
	car.steer = 0.0
	return NAN

func _vehicle(vh: GDScript, vt: GDScript) -> void:
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var car := await _car(vt, Vector3(0, 0, 1500))
	# -- the wheel's rate at speed: the player's car against a car nobody marks
	var t_player := await _wheel_t63(car, 25.0, true)
	await vt.place(self, car, Vector3(0, 0, 1500))
	var t_ai := await _wheel_t63(car, 25.0, false)
	var k25: float = vh.steer_rate_share(25.0, 1.0 / 60.0)
	var want := -(1.0 / 60.0) / log(1.0 - k25) * -log(1.0 - 0.63)   # (time to 63 % of an exponential: tau x 0.994)
	if old:
		check(near(t_player, 0.105, 0.02) and near(t_ai, 0.105, 0.02), "QC_OLD_HANDLING_1111: the wheel reaches 63 %% in %.3f s (player) / %.3f s, 0.105 at every speed" % [t_player, t_ai])
	else:
		check(near(t_player, want, 0.02), "the player's wheel at 25 m/s reaches 63 %% of the lock in %.3f s (the game's rate: %.3f)" % [t_player, want])
		check(near(t_ai, 0.105, 0.02), "a car nobody marks as the player's keeps the 0.105 s wheel (%.3f s): the traffic's and the scripts' drivers" % t_ai)
	await vt.place(self, car, Vector3(0, 0, 1500))
	var t_slow := await _wheel_t63(car, 3.0, true)
	if not old:
		check(near(t_slow, 0.094, 0.02), "the player's wheel at 3 m/s: %.3f s (0.094)" % t_slow)
	# -- the player mark expires by itself
	car.mark_player_driven()
	check(car.player_driven(), "marked: the player's car")
	await _frames(car.PLAYER_FRAMES + 3)
	check(not car.player_driven(), "not marked for %d physics frames: no longer the player's" % (car.PLAYER_FRAMES + 3))
	# -- braking: the tailgater's full brake from 28 m/s (the 10-20 drive logs: 2.19-2.42 g at full pedal, 3 events;
	# the handling table's 2.24 g)
	await vt.place(self, car, Vector3(0, 0, 1500))
	car.linear_velocity = -car.global_basis.z * 28.0
	car.gear = 2
	var t := 0.0
	var p0 := car.global_position
	for i in 72 * 4:
		car.mark_player_driven()
		car.throttle = 0.0
		car.brake = 1.0
		await physics_frame
		t += 1.0 / 72.0
		if car.speed < 1.0:
			break
	car.brake = 0.0
	var g_mean := (28.0 - car.speed) / t / 9.81
	var dist := p0.distance_to(car.global_position)
	print("  tailgater full brake from 28 m/s: %.2f g, %.1f m, %.2f s" % [g_mean, dist, t])
	check(g_mean > 2.24 * 0.88 and g_mean < 2.42 * 1.08, "tailgater full brake from 28 m/s: %.2f g (the game 2.19-2.42 g)" % g_mean)
	# -- the lateral law: a steady right turn at 22 m/s with the wheel at a quarter of its lock (10 deg). The game's law
	# (a front slope of 0.9, a rear one of 0.41 x 22 ^ 0.68 = 3.4, x fTractionCurveMax / fTractionCurveLateral) gives a
	# yaw rate of about a third of the wheel's kinematic 78 deg/s and the tail 0.5-1 deg out; the curve before gave
	# 20 deg/s with 0.26 deg
	await vt.place(self, car, Vector3(0, 0, 1500))
	car.linear_velocity = -car.global_basis.z * 22.0
	car.gear = 2
	var yaw_s := 0.0
	var slip_s := 0.0
	var n_s := 0
	var tilt_max := 0.0
	for i in 72 * 6:
		car.mark_player_driven()
		car.throttle = clampf((22.0 - car.speed) * 0.5, 0.0, 1.0)
		car.brake = 0.0
		car.steer = 0.25
		await physics_frame
		tilt_max = maxf(tilt_max, vt.tilt_deg(car))
		if i >= 72 * 4:
			var b := car.global_basis
			yaw_s += -rad_to_deg(car.angular_velocity.dot(b.y))                               # + = right
			slip_s += rad_to_deg(atan2(-car.linear_velocity.dot(b.x), car.linear_velocity.dot(-b.z)))   # + = tail out in a right turn
			n_s += 1
	car.steer = 0.0
	car.throttle = 0.0
	yaw_s /= n_s
	slip_s /= n_s
	print("  tailgater steady turn at 22 m/s, wheel 10 deg: yaw %.1f deg/s (%.2f g), body slip %+.2f deg, tilt at most %.1f deg" % [
		yaw_s, deg_to_rad(yaw_s) * car.speed / 9.81, slip_s, tilt_max])
	check(tilt_max < 10.0, "steady turn: the car stays on its wheels (tilt %.1f deg)" % tilt_max)
	if old:
		check(yaw_s > 15.0 and yaw_s < 26.0, "QC_OLD_HANDLING_1111: yaw %.1f deg/s (about 20)" % yaw_s)
	else:
		check(yaw_s > 19.0 and yaw_s < 31.0, "steady turn: yaw %.1f deg/s, a quarter to 0.4 of the wheel's kinematic 78" % yaw_s)
		check(slip_s > 0.15 and slip_s < 2.0, "steady turn: the tail %.2f deg out (the game's cars 0.5-0.6 deg at 20 m/s and over; the old curve 0.1-0.3)" % slip_s)
	# -- round 3 (the second set of rows): lifted off in gear at 12 m/s the tailgater slows by 3.3 m/s2 (the game 3.31
	# at 8-12 m/s), and a quarter of the pedal from 28 m/s gives 1.25 g (the game 1.25)
	var r3 := not old and OS.get_environment("QC_OLD_HANDLING_R2") in ["", "0"] and OS.get_environment("QC_OLD_HANDLING_R3") in ["", "0"]
	await vt.place(self, car, Vector3(0, 0, 1500))
	car.linear_velocity = -car.global_basis.z * 12.0
	car.gear = 1
	await _frames(36)
	var c0 := car.speed
	for i in 72:
		car.mark_player_driven()
		car.throttle = 0.0
		car.brake = 0.0
		await physics_frame
	var coast := c0 - car.speed
	print("  tailgater lifted off from %.1f m/s: %.2f m/s2" % [c0, coast])
	if r3:
		check(coast > 3.31 * 0.9 and coast < 3.31 * 1.1, "lift-off: %.2f m/s2 (the game 3.31 at 8-12 m/s)" % coast)
	await vt.place(self, car, Vector3(0, 0, 1500))
	car.linear_velocity = -car.global_basis.z * 28.0
	car.gear = 2
	for i in 72:
		car.mark_player_driven()
		car.throttle = 0.0
		car.brake = 0.25
		await physics_frame
		if i == 17:
			c0 = car.speed
	var q_g := (c0 - car.speed) / 0.75 / 9.81
	car.brake = 0.0
	print("  tailgater quarter pedal from 28 m/s: %.2f g" % q_g)
	if r3:
		check(q_g > 1.25 * 0.9 and q_g < 1.25 * 1.1, "quarter pedal: %.2f g (the game 1.25)" % q_g)
	# -- round 4 (FORMATS, section 9): the lift-off rate through a down-shift (the game 3.8 m/s2 from 24 to 17 m/s, no dip
	# at the change of gear; round 3 lost the clutch's share: 3.3), the full pedal's limit (fTractionCurveMin x 1.05 g and
	# the drag: the game's tailgater 2.41-2.50 g from 28 m/s), second gear held at 10.5 m/s off the brake (the game's
	# tailgater holds it at 9.2 m/s; before: first gear under 13 m/s), the up-shift's dip (the game 0.63 m/s), the
	# launch's multiplier over 1.4
	var r4 := r3 and OS.get_environment("QC_OLD_HANDLING_R4") in ["", "0"]
	await vt.place(self, car, Vector3(0, 0, 1500))
	car.linear_velocity = -car.global_basis.z * 24.5
	car.gear = 2
	await _frames(18)
	c0 = car.speed
	for i in 144:
		car.mark_player_driven()
		car.throttle = 0.0
		car.brake = 0.0
		await physics_frame
	var coast2 := (c0 - car.speed) / 2.0
	print("  tailgater lifted off from %.1f m/s for 2 s: %.2f m/s2, gear %d" % [c0, coast2, car.gear + 1])
	if r4:
		check(coast2 > 3.8 * 0.93 and coast2 < 3.8 * 1.07, "lift-off through a down-shift: %.2f m/s2 (the game 3.8)" % coast2)
	var full_g := {}
	for mode: String in ["cap", "nocap", "noengine"]:
		await vt.place(self, car, Vector3(0, 0, 1500))
		car.linear_velocity = -car.global_basis.z * 28.0
		car.gear = 2
		var cap_was: bool = car._r4_brake_cap
		car._r4_brake_cap = cap_was and mode != "nocap"
		car._r4_brake_engine = mode != "noengine"
		for i in 54:
			car.mark_player_driven()
			car.throttle = 0.0
			car.brake = 1.0
			await physics_frame
			if i == 17:
				c0 = car.speed
		full_g[mode] = (c0 - car.speed) / 0.5 / 9.81
		car._r4_brake_cap = cap_was
		car._r4_brake_engine = true
		car.brake = 0.0
	print("  tailgater full pedal from 28 m/s: %.2f g (no limit %.2f, no lift-off rate under the pedal %.2f)" % [full_g["cap"], full_g["nocap"], full_g["noengine"]])
	if r4:
		check(full_g["cap"] > 2.46 * 0.95 and full_g["cap"] < 2.46 * 1.05, "full pedal: %.2f g (the game 2.41-2.50)" % full_g["cap"])
		check(full_g["cap"] <= full_g["nocap"] + 0.005 and full_g["noengine"] < full_g["cap"] - 0.08, "the limit holds the lift-off rate back under the full pedal (%.2f <= %.2f) and QC_BRAKE_ENGINE=0 takes it away (%.2f)" % [full_g["cap"], full_g["nocap"], full_g["noengine"]])
		check(near(vh.launch_mult(0.85), 0.85, 1e-6) and near(vh.launch_mult(1.4), 1.0, 1e-6) and near(vh.launch_mult(1.8), 1.3, 1e-6), "the launch's multiplier: 0.85 -> 0.85, 1.4 -> 1.0, 1.8 -> 1.3")
		check(vh.launch_grip(3.0, vh.launch_mult(1.8), 1.0, 2.0) < vh.launch_grip(3.0, 1.8, 1.0) - 0.1, "a 1.8 car keeps less of its grip at a launch than a 1.0 car")
	await vt.place(self, car, Vector3(0, 0, 1500))
	car.linear_velocity = -car.global_basis.z * 10.5
	car.gear = 1
	var low_gear := 9
	for i in 100:
		car.mark_player_driven()
		car.throttle = 1.0
		car.brake = 0.0
		await physics_frame
		low_gear = mini(low_gear, car.gear)
	car.throttle = 0.0
	print("  tailgater at 10.5 m/s in second, full throttle: lowest gear %d" % (low_gear + 1))
	if r4:
		check(low_gear == 1, "second gear held at 10.5 m/s off the brake")
	elif r3:
		check(low_gear == 0, "before round 4: first gear under 13 m/s")
	await vt.place(self, car, Vector3(0, 0, 1500))
	var v_top := 0.0
	var dip := 0.0
	for i in 72 * 4:
		car.mark_player_driven()
		car.throttle = 1.0
		await physics_frame
		if car.gear == 0:
			v_top = car.speed
		elif car.gear == 1:
			dip = maxf(dip, v_top - car.speed)
		else:
			break
	car.throttle = 0.0
	print("  tailgater first up-shift at %.1f m/s: the speed falls %.2f m/s" % [v_top, dip])
	if r4:
		check(dip > 0.63 * 0.6 and dip < 0.63 * 1.4, "the up-shift's dip: %.2f m/s (the game 0.63)" % dip)
	# -- round 5 (FORMATS, section 10): the engine towards the redline, the clutch back at half the shift's time, the heavy
	# trucks' box, the full pedal when the stop begins in second gear (the game's tailgater 2.20-2.32 g from 15 m/s; round 4:
	# 2.40), a turn's cost in speed (the front's side force no longer across the whole wheel angle), reverse's lag
	var r5 := r4 and OS.get_environment("QC_OLD_HANDLING_R5") in ["", "0"]
	check(car._r5 == r5, "round 5 is %s" % ("on" if r5 else "off (QC_OLD_HANDLING_R5 or an older switch)"))
	check(near(vh.torque_curve_fit(0.5), 1.0, 1e-6) and near(vh.torque_curve_fit(0.85), 0.95, 1e-6) and near(vh.torque_curve_fit(0.94), 0.76, 1e-6) and vh.torque_curve_fit(1.0) == 0.0,
		"the engine towards the redline: 1 / 0.95 / 0.76 / 0 at 0.5 / 0.85 / 0.94 / 1 of it")
	var hb = vh.new()
	hb.gears = 4
	hb.mass = 6500.0
	var heavy_a: bool = hb.heavy_box()
	hb.mass = 5500.0
	check(heavy_a and not hb.heavy_box(), "the heavy box: 6500 kg holds first gear past its redline, 5500 kg does not")
	car.mark_player_driven()
	await physics_frame
	car.shift_len = 0.4
	car.shift_t = 0.4 * 0.38
	var cf: float = car.clutch_factor()
	car.shift_t = 0.0
	check(near(cf, 1.0 if r5 else 0.24, 0.01), "62 %% through a change of gear the drive is %s (%.2f)" % ["back whole" if r5 else "a quarter back", cf])
	await vt.place(self, car, Vector3(0, 0, 1500))
	car.linear_velocity = -car.global_basis.z * 19.0
	car.gear = 1
	for i in 40:
		car.mark_player_driven()
		car.throttle = 0.0
		car.brake = 1.0
		await physics_frame
		if i == 17:
			c0 = car.speed
	var low_g := (c0 - car.speed) / (22.0 / 72.0) / 9.81
	car.brake = 0.0
	print("  tailgater full pedal from 19 m/s in second gear: %.2f g" % low_g)
	if r5:
		check(low_g > 2.26 * 0.94 and low_g < 2.26 * 1.06, "full pedal from second gear: %.2f g (the game 2.20-2.32)" % low_g)
	var lost := {}
	for mode: String in ["dir", "across"]:
		await vt.place(self, car, Vector3(0, 0, 1500))
		car.linear_velocity = -car.global_basis.z * 20.0
		car.gear = 2
		var dir_was: bool = car._r5_lat_dir
		car._r5_lat_dir = dir_was and mode == "dir"
		for i in 72:
			car.mark_player_driven()
			car.throttle = 0.0
			car.brake = 0.0
			car.steer = 0.5
			await physics_frame
		lost[mode] = 20.0 - car.linear_velocity.length()
		car._r5_lat_dir = dir_was
		car.steer = 0.0
	print("  tailgater lifted off at 20 m/s, half lock, 1 s: %.2f m/s lost (the side force across the wheel: %.2f)" % [lost["dir"], lost["across"]])
	if r5 and car._r5_lat_dir:
		check(lost["dir"] < lost["across"] - 0.3, "a turn costs less speed than with the front's force across the whole wheel angle (%.2f < %.2f m/s)" % [lost["dir"], lost["across"]])
	else:
		check(near(lost["dir"], lost["across"], 1e-3), "round 5 off: the front's force across the wheel")
	# -- round 6 (FORMATS, section 11): which trucks hold first gear (the sixteen measured ones by their handling line, not
	# by their mass), the full-throttle up-shift speeds (0.815 / 0.968 of the gear's redline speed), the light-throttle one
	var r6 := r5 and OS.get_environment("QC_OLD_HANDLING_R6") in ["", "0"]
	check(car._r6 == r6, "round 6 is %s" % ("on" if r6 else "off (QC_OLD_HANDLING_R6 or an older switch)"))
	var h6 = vh.new()
	h6.gears = 4
	h6.mass = 5500.0
	h6.name = "POUNDER"
	var hold_a: bool = h6.heavy_box6() and not h6.heavy_box()
	h6.mass = 6500.0
	h6.name = "STOCKADE"
	var hold_b: bool = not h6.heavy_box6() and h6.heavy_box()
	h6.name = "SOMETRUCK"
	check(hold_a and hold_b and h6.heavy_box6(), "the trucks that hold first gear: the pounder (5500 kg) does, the stockade (6500 kg) does not, an unmeasured 6500 kg one does")
	check(vh.UPSHIFT_FIRST6 > 0.80 and vh.UPSHIFT_FIRST6 < 0.83 and vh.UPSHIFT6 > 0.95 and vh.UPSHIFT6 < 0.98 and vh.UPSHIFT_LIFT6 > 0.81 and vh.UPSHIFT_LIFT6 < 0.847,
		"the up-shift speeds: 0.815 / 0.968 of the gear's redline speed at full throttle, between 0.81 and 0.847 lifted")
	check(car._r6_comb == (r6 and OS.get_environment("QC_COMB_MIN") != "0") and car._r6_pwr_k == 0.0 and not car._r5_lat_clamp,
		"past its circle under the brake a tyre slides (%s); the power-slide factor and the clamp are off" % ("on" if car._r6_comb else "off"))
	if r6 and car._r6_upshift:
		# second gear at 0.96 of its redline speed, full throttle: round 5 changed up there, the game (and round 6) at 0.968
		await vt.place(self, car, Vector3(0, 0, 900))
		car.mark_player_driven()
		car.gear = 1
		car.shift_t = 0.0
		car._since_shift = 10.0
		car.throttle = 1.0
		car.brake = 0.0
		car.speed = car.hd.gear_top_speed(1) * 0.96
		car._p2 = true
		car._update_gearbox(1.0 / 72.0)
		var held: bool = car.gear == 1
		car.speed = car.hd.gear_top_speed(1) * 0.975
		car._update_gearbox(1.0 / 72.0)
		check(held and car.gear == 2, "full throttle in second gear: held at 0.96 of its redline speed, third at 0.975")
		car.gear = 0
		car.shift_t = 0.0
		car.throttle = 0.0
	# -- round 2 (the real game's telemetry rows, tailgater): the handbrake stop from 20 m/s (the game 0.93 g; before
	# 0.64), the launch (the game 10.8 m/s2 from 6 to 10 m/s with the wheels spinning to 7.9 m/s; before 6.3 and no
	# spin), reverse two seconds after the stop with the brake held (the game 10.4 m/s backwards; before 7.3)
	var r2 := not old and OS.get_environment("QC_OLD_HANDLING_R2") in ["", "0"]
	await vt.place(self, car, Vector3(0, 0, 1500))
	car.linear_velocity = -car.global_basis.z * 20.0
	car.gear = 1
	t = 0.0
	for i in 72 * 6:
		car.mark_player_driven()
		car.throttle = 0.0
		car.brake = 0.0
		car.handbrake = true
		await physics_frame
		t += 1.0 / 72.0
		if car.speed < 1.0:
			break
	car.handbrake = false
	var hb_g := (20.0 - car.speed) / t / 9.81
	print("  tailgater handbrake from 20 m/s: %.2f g in %.2f s" % [hb_g, t])
	if r2:
		check(hb_g > 0.93 * 0.88 and hb_g < 0.93 * 1.12, "handbrake stop: %.2f g (the game 0.93 g = 0.42 x fTractionCurveMin)" % hb_g)
	else:
		check(hb_g > 0.55 and hb_g < 0.75, "handbrake stop before round 2: %.2f g (0.64)" % hb_g)
	await vt.place(self, car, Vector3(0, 0, 1500))
	var t6 := NAN
	var t10 := NAN
	var spin_v := 0.0
	t = 0.0
	for i in 72 * 5:
		car.mark_player_driven()
		car.throttle = 1.0
		await physics_frame
		t += 1.0 / 72.0
		for w in car.wheels:
			if not w["front"] and float(w["slip"]) > 0.05:
				spin_v = maxf(spin_v, car.speed)
		if is_nan(t6) and car.speed >= 6.0:
			t6 = t
		if car.speed >= 10.0:
			t10 = t
			break
	car.throttle = 0.0
	var a610 := 4.0 / (t10 - t6)
	print("  tailgater launch: 6 -> 10 m/s at %.1f m/s2, 0 -> 10 m/s in %.2f s, rear wheels spinning up to %.1f m/s" % [a610, t10, spin_v])
	if r2:
		check(a610 > 10.8 * 0.8 and a610 < 10.8 * 1.2, "launch: %.1f m/s2 from 6 to 10 m/s (the game 10.8)" % a610)
		check(spin_v > 4.0 and spin_v < 11.0, "launch: the rear wheels spin up to %.1f m/s (the game 7.9)" % spin_v)
	else:
		check(a610 > 5.5 and a610 < 7.0 and spin_v < 1.0, "launch before round 2: %.1f m/s2, no wheelspin" % a610)
	await vt.place(self, car, Vector3(0, 0, 1500))
	car.gear = -1
	for i in 72 * 2:
		car.mark_player_driven()
		car.throttle = 0.0
		car.brake = 1.0
		await physics_frame
	var v_rev := car.speed
	car.brake = 0.0
	print("  tailgater reverse, 2 s of the brake held from rest: %.1f m/s" % v_rev)
	if r2:
		# (the game's tailgater spins its wheels the first second and then gains 7.2 m/s2; ours 4: FORMATS)
		check(v_rev < -6.0 and v_rev > -13.0, "reverse: %.1f m/s after 2 s (the game 10.4 backwards)" % v_rev)
	car.gear = 0
	# -- VehicleDriver: the pad read at the physics tick, the triggers' dead zone
	var rig := CharacterBody3D.new()
	rig.set_script(load("res://scripts/tests/_rig_stub.gd"))
	var cam := Camera3D.new()
	cam.position.y = 1.65
	rig.add_child(cam)
	rig.set_meta("head", cam)
	root.add_child(rig)
	await vt.place(self, car, Vector3(0, 0, 1500))
	rig.global_position = car.driver_door_point()
	var d := VehicleDriver.new()
	d.player = rig
	root.add_child(d)
	await d.enter_vehicle(car, true)
	await _frames(20)
	check(d.current == car, "seated")
	check((d.get_node_or_null("InputTick") != null) != old, "InputTick %s" % ("absent (the old path)" if old else "reads the inputs at the physics tick"))
	d.pad = {"rt": 0.0, "lt": 0.0, "stick": Vector2.ZERO}
	await _frames(30)
	car.steer_angle = 0.0
	await physics_frame          # (now at the start of a physics tick: the pad changes here)
	d.pad = {"rt": 0.625, "lt": 0.0, "stick": Vector2(1.0, 0.0)}
	await physics_frame          # (one tick later)
	var moved := car.steer_angle
	if old:
		check(moved == 0.0, "QC_OLD_HANDLING_1111: one tick after the stick moved the wheel has not (read in _process: a frame late)")
	else:
		check(moved > 0.05 * car.hd.steer_lock, "one tick after the stick moved the wheel has moved (%.1f deg): no frame of delay" % rad_to_deg(moved))
		check(car.player_driven(), "the driver's car is marked as the player's")
	await _frames(3)
	check(near(car.steer, 1.0, 1e-6), "full stick: steer 1")
	check(near(car.throttle, 0.625 if old else 0.5, 1e-4), "right trigger 0.625 -> throttle %.3f" % car.throttle)
	d.pad = {"rt": 0.2, "lt": 0.2, "stick": Vector2(0.2, 0.0)}
	await _frames(3)
	if not old:
		check(car.throttle == 0.0 and car.brake == 0.0 and car.steer == 0.0, "triggers and stick at 0.2: inside the dead zones, nothing")
	d.pad = {}
	d.queue_free()
	rig.queue_free()
	car.queue_free()
	await physics_frame
