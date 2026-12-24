extends SceneTree
## Steering response and seat-motion measurements (roadmap step 4, "Vehicles:
## feel round" in converter/FORMATS.md). Flat floor, 72 Hz, scripted inputs.
##  * step: speed held, the stick stepped to `s` at t 0: yaw rate over 3 s
##    (t10 / t63 / t90, overshoot, steady value), the kinematic yaw rate of the
##    steady wheel angle (v tan(delta) / wheelbase), lateral g, peak body roll
##    and roll rate at the eye;
##  * bike: lean angle over the step, lean rate, oscillation (roll-rate sign
##    changes after the peak), back upright after release;
##  * seat: straight at 20 m/s over 3 cm seams every 6 m: the eye's roll / pitch
##    rate RMS and vertical acceleration RMS (camera shake);
##  * fallen bike: on its side at rest with a rider: back up within 3 s?
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_response.gd
## QC_TEST_ONLY=bagger,tailgater limits the models. QC_STEER_CASES="8:0.3,8:1"
## limits the steps (speed:stick); QC_STEER_ONLY=1 skips the seat and fallen-bike
## tests. The step's stick goes through the player's stick mapping
## (VehicleHandling.stick_to_steer: the game's deadzone), as the game's steer rows
## (tools/gta5_capture, audio:veh:<model>:steer) feed INPUT_VEH_MOVE_LR.

var floor_body: StaticBody3D
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _frames(n: int) -> void:
	for i in n:
		await physics_frame

func _init() -> void:
	if not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	floor_body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(6000, 1, 6000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var models := ["tailgater", "infernus", "buffalo2", "bodhi2", "bagger"]
	if OS.has_environment("QC_TEST_ONLY"):
		models = Array(OS.get_environment("QC_TEST_ONLY").split(","))
	var x := -2500.0
	for m in models:
		if not GtaVehicleModel.exists(m):
			print("skip  %s (not exported)" % m)
			continue
		await _model(m, x)
		x += 400.0
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _spawn(m: String, at: Vector3) -> GtaVehicle:
	var car := GtaVehicle.new()
	root.add_child(car)
	car.spawn(m)
	car.global_transform = Transform3D(Basis(), at + Vector3.UP * 1.0)
	car.rider = true
	await _frames(150)
	return car

func _hold_speed(car: GtaVehicle, v: float) -> void:
	var e := v - car.speed
	car.throttle = clampf(e * 0.5, 0.0, 1.0)
	car.brake = clampf(-e * 0.3, 0.0, 1.0) if e < -1.0 else 0.0

func _reset(car: GtaVehicle, at: Vector3) -> void:
	car.throttle = 0.0
	car.brake = 0.0
	car.steer = 0.0
	car.handbrake = false
	car.linear_velocity = Vector3.ZERO
	car.angular_velocity = Vector3.ZERO
	car.global_transform = Transform3D(Basis(), at + Vector3.UP * 0.3)
	car.gear = 0
	car.steer_angle = 0.0
	for w in car.wheels:
		w["alpha"] = 0.0
	await _frames(100)

## Body roll (deg, + = leaning right).
func _roll(car: GtaVehicle) -> float:
	return -rad_to_deg(asin(clampf(car.global_basis.x.y, -1.0, 1.0)))

func _model(m: String, x0: float) -> void:
	var car := await _spawn(m, Vector3(x0, 0, 2500))
	var cases := [[8.0, 0.3], [8.0, 1.0], [15.0, 0.3], [15.0, 1.0], [25.0, 0.3], [25.0, 1.0]]
	if OS.has_environment("QC_STEER_CASES"):
		cases = []
		for c in OS.get_environment("QC_STEER_CASES").split(","):
			var p := c.split(":")
			cases.append([float(p[0]), float(p[1])])
	for case in cases:
		await _step(car, m, float(case[0]), float(case[1]), x0)
		if car.global_basis.y.y < 0.5:
			car.queue_free()
			car = await _spawn(m, Vector3(x0, 0, 2500))
	if not OS.has_environment("QC_STEER_ONLY"):
		await _seat(car, m, x0)
		if car.is_bike:
			await _fallen(car, m, x0)
	car.queue_free()

func _step(car: GtaVehicle, m: String, v: float, s: float, x0: float) -> void:
	await _reset(car, Vector3(x0, 0, 2500))
	for i in 72 * 20:
		await physics_frame
		_hold_speed(car, v)
		if car.speed > v - 0.2:
			break
	# bikes: 3 s (off the side stand's lean the bike was still 1 deg over at 1 s,
	# leaning out of the step's first 0.4 s; the game's rows ride straight for long)
	for i in 72 * (3 if car.is_bike else 1):
		await physics_frame
		_hold_speed(car, v)
	var yaw: Array[float] = []
	var roll: Array[float] = []
	var ay_max := 0.0
	var wheel: Array[float] = []
	var v_mean := 0.0
	car.steer = VehicleHandling.stick_to_steer(s)
	for i in 72 * 3:
		await physics_frame
		_hold_speed(car, v)
		yaw.append(-car.angular_velocity.dot(car.global_basis.y))   # + = right
		wheel.append(car.steer_angle)
		if OS.has_environment("QC_STEER_TRACE") and i % 4 == 0 and i < 72 * int(OS.get_environment("QC_STEER_TRACE")):
			var af := 0.0
			var ar := 0.0
			for w in car.wheels:
				if w["front"]:
					af = maxf(af, absf(rad_to_deg(float(w["alpha"]))))
				else:
					ar = maxf(ar, absf(rad_to_deg(float(w["alpha"]))))
			print("    trace %s %.1f t %.3f v %.2f yaw %.1f deg/s wheel %.2f deg (tyres x %.2f) roll %.2f slip f %.1f r %.1f deg" % [m, s, i / 72.0,
				car.speed, rad_to_deg(yaw[-1]), rad_to_deg(car.steer_angle), car.steer_tyre_k, _roll(car), af, ar])
		v_mean += car.speed / (72.0 * 3.0)
		roll.append(_roll(car))
		ay_max = maxf(ay_max, car.linear_velocity.length() * absf(yaw[-1]) / 9.81)
	var steady := 0.0
	for i in range(yaw.size() - 36, yaw.size()):
		steady += yaw[i] / 36.0
	var peak := 0.0
	for y in yaw:
		peak = maxf(peak, y * signf(steady))
	var t10 := -1.0
	var t63 := -1.0
	var t90 := -1.0
	for i in yaw.size():
		var fr := yaw[i] / steady if absf(steady) > 1e-4 else 0.0
		if t10 < 0.0 and fr >= 0.1:
			t10 = i / 72.0
		if t63 < 0.0 and fr >= 0.63:
			t63 = i / 72.0
		if t90 < 0.0 and fr >= 0.9:
			t90 = i / 72.0
	var kin := car.speed * tan(car.steer_angle) / maxf(car.wheelbase, 0.5)
	var w_t63 := -1.0
	for i in wheel.size():
		if w_t63 < 0.0 and absf(wheel[-1]) > 1e-4 and wheel[i] / wheel[-1] >= 0.63:
			w_t63 = i / 72.0
	print("  STEER %s v %.1f stick %.2f: yaw_ss %.2f deg/s t10 %.2f t63 %.2f t90 %.2f over %.0f %% wheel %.2f deg wheel_t63 %.2f lat %.2f g roll %.1f deg v_end %.2f" % [
		m, v_mean, s, rad_to_deg(steady), t10, t63, t90, (peak / steady - 1.0) * 100.0 if absf(steady) > 1e-4 else 0.0,
		rad_to_deg(wheel[-1]), w_t63, absf(v_mean * steady) / 9.81, roll[-1], car.speed])
	var roll_peak := 0.0
	var rr_peak := 0.0
	for i in roll.size():
		roll_peak = maxf(roll_peak, absf(roll[i]))
		if i > 0:
			rr_peak = maxf(rr_peak, absf(roll[i] - roll[i - 1]) * 72.0)
	var osc := 0
	if car.is_bike:
		# lean-rate sign changes once the lean has first peaked: a wobble
		var pk := 0
		for i in roll.size():
			if absf(roll[i]) >= absf(roll[pk]):
				pk = i
		var prev := 0.0
		for i in range(1, roll.size()):
			var d := roll[i] - roll[i - 1]
			if absf(d) * 72.0 > 2.0 and prev != 0.0 and signf(d) != signf(prev):
				osc += 1
			if absf(d) * 72.0 > 2.0:
				prev = d
	print("  %s step %.1f m/s steer %.1f: wheel %.1f deg, yaw steady %+.3f rad/s (kinematic %+.3f), overshoot %.0f %%, t10 %.2f t63 %.2f t90 %.2f s, lat %.2f g, roll %.1f deg (rate peak %.0f deg/s, final %.1f)%s" % [
		m, v, s, rad_to_deg(car.steer_angle), steady, kin, (peak / steady - 1.0) * 100.0 if absf(steady) > 1e-4 else 0.0,
		t10, t63, t90, ay_max, roll_peak, rr_peak, roll[-1], (", lean reversals %d" % osc) if car.is_bike else ""])
	check(steady > 0.0, "%s %.0f m/s steer %.1f: turns right" % [m, v, s])
	if car.is_bike:
		check(roll[-1] > 0.0, "%s %.0f m/s steer %.1f: leans right" % [m, v, s])
	# release: back straight / upright
	car.steer = 0.0
	var t_up := -1.0
	for i in 72 * 3:
		await physics_frame
		_hold_speed(car, v)
		if t_up < 0.0 and absf(_roll(car)) < 3.0 and absf(car.angular_velocity.y) < 0.05:
			t_up = i / 72.0
	print("  %s release after %.1f m/s steer %.1f: straight and level after %.2f s" % [m, v, s, t_up])

func _seat(car: GtaVehicle, m: String, x0: float) -> void:
	# seams: 3 cm strips 0.3 m long across the lane every 6 m
	var strips: Array[Node] = []
	for i in 40:
		var sb := StaticBody3D.new()
		var cs := CollisionShape3D.new()
		var b := BoxShape3D.new()
		b.size = Vector3(8.0, 0.03, 0.3)
		cs.shape = b
		sb.add_child(cs)
		root.add_child(sb)
		sb.global_position = Vector3(x0, 0.015, 2500 - 60.0 - 6.0 * i)
		strips.append(sb)
	await _reset(car, Vector3(x0, 0, 2500))
	for i in 72 * 20:
		await physics_frame
		_hold_speed(car, 20.0)
		if car.global_position.z < 2500 - 55.0:
			break
	var prev_b := car.global_basis
	var prev_v := car.linear_velocity
	var rr := 0.0
	var pr := 0.0
	var az := 0.0
	var n := 0
	for i in 72 * 4:
		await physics_frame
		_hold_speed(car, 20.0)
		var b := car.global_basis
		var dq := (prev_b.inverse() * b)
		var e := dq.get_euler()
		pr += pow(rad_to_deg(e.x) * 72.0, 2.0)
		rr += pow(rad_to_deg(e.z) * 72.0, 2.0)
		# the eye's acceleration along the body's up (gravity removed)
		var eye_v := car.linear_velocity
		az += pow((eye_v - prev_v).dot(b.y) * 72.0, 2.0)
		n += 1
		prev_b = b
		prev_v = eye_v
	print("  %s seat at 20 m/s over 3 cm seams: pitch rate RMS %.1f deg/s, roll rate RMS %.1f deg/s, vertical accel RMS %.2f m/s2" % [
		m, sqrt(pr / n), sqrt(rr / n), sqrt(az / n)])
	for sb in strips:
		sb.queue_free()

func _fallen(car: GtaVehicle, m: String, x0: float) -> void:
	await _reset(car, Vector3(x0, 0, 2500))
	car.global_transform = Transform3D(Basis(Vector3.FORWARD, deg_to_rad(80.0)), Vector3(x0, 0.6, 2500))
	car.rider = true
	var up_t := -1.0
	for i in 72 * 5:
		await physics_frame
		if i == 72:
			car.throttle = 0.5
		if up_t < 0.0 and absf(_roll(car)) < 15.0:
			up_t = i / 72.0
	car.throttle = 0.0
	print("  %s on its side with a rider: upright (< 15 deg) after %.2f s, roll now %.1f deg" % [m, up_t, _roll(car)])
	check(up_t >= 0.0, "%s: a fallen bike with a rider gets back up" % m)
