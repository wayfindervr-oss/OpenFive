extends SceneTree
## Scripted driving checks of what the headset players feel (roadmap step 4,
## "Vehicles: headset feedback round" in converter/FORMATS.md). Flat floor,
## 72 Hz, fixed input scripts; logs numbers and checks the signs / limits.
##  * ride: centre of mass height, driver / rider eye height above the road,
##    eye vs steering wheel (vehicle frame);
##  * steer: constant speed (throttle PI) + steer step: yaw rate sign, lateral
##    g, body slip angle, front / rear tyre slip, roll; and a full-lock step at
##    speed (spin / rollover);
##  * bike: steer right -> turns right and leans right;
##  * collision: kerb (0.15 m) at 30 deg / 12 m/s, wall at 20 m/s, guardrail
##    at 25 m/s / 15 deg: passes through? stuck? rolled? max penetration;
##  * flip: on the roof, steering rocks it back onto its wheels.
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_feel.gd
## QC_TEST_ONLY=infernus,bagger limits the models.

var fails := 0
var floor_body: StaticBody3D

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
	box.size = Vector3(4000, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var models := ["infernus", "buffalo2", "tailgater", "bodhi2", "bagger"]
	if OS.has_environment("QC_TEST_ONLY"):
		models = Array(OS.get_environment("QC_TEST_ONLY").split(","))
	var x := -1500.0
	for m in models:
		if not GtaVehicleModel.exists(m):
			print("skip  %s (not exported)" % m)
			continue
		await _model(m, x)
		x += 300.0
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _spawn(m: String, at: Vector3, yaw := 0.0) -> GtaVehicle:
	var car := GtaVehicle.new()
	root.add_child(car)
	car.spawn(m)
	car.global_transform = Transform3D(Basis(Vector3.UP, yaw), at + Vector3.UP * 1.0)
	car.rider = true
	await _frames(150)
	return car

## Holds `v` m/s with the throttle (P on the error) while running `fn` each frame.
func _hold_speed(car: GtaVehicle, v: float) -> void:
	var e := v - car.speed
	car.throttle = clampf(e * 0.5, 0.0, 1.0)
	car.brake = clampf(-e * 0.3, 0.0, 1.0) if e < -1.0 else 0.0

func _up_angle(car: GtaVehicle) -> float:
	return rad_to_deg(car.global_basis.y.angle_to(Vector3.UP))

func _model(m: String, x0: float) -> void:
	var car := await _spawn(m, Vector3(x0, 0, 1500))
	var bike := car.is_bike
	# --- ride / eye ---
	var com_h := (car.global_transform * car.center_of_mass).y
	var eye := car.driver_eye().origin
	var eye_l := car.global_transform.affine_inverse() * eye
	var sw := car.model.bone_position("steeringwheel") if car.model.bone_index("steeringwheel") >= 0 else Vector3.ZERO
	var track := 0.0
	for w in car.wheels:
		track = maxf(track, absf(float(w["pos"].x)) * 2.0)
	print("  %s CoM (vehicle frame, Godot axes) %s, wheelbase %.2f m" % [m, car.center_of_mass, car.wheelbase])
	print("  %s ride: CoM %.3f m above the road, eye %.3f m above the road, eye (vehicle frame) %s, steering wheel %s, track %.2f m, static stability factor (track / 2h) %.2f" % [
		m, com_h, eye.y, eye_l, sw, track, track / 2.0 / maxf(com_h, 0.01)])
	if bike:
		check(eye.y > 1.3, "%s: rider eye above 1.3 m (a seated rider's head, not the seat)" % m)
	else:
		check(eye.y > 0.9 and eye.y < 1.6, "%s: driver eye 0.9-1.6 m above the road" % m)
	# --- steady turn at 15 m/s, half steer, then full lock at 25 m/s ---
	for case in [[15.0, 0.5, "half steer 15 m/s"], [25.0, 1.0, "full lock 25 m/s"], [10.0, 1.0, "full lock 10 m/s"]]:
		await _steer_case(car, m, float(case[0]), float(case[1]), str(case[2]))
		if _up_angle(car) > 60.0:
			car.queue_free()
			car = await _spawn(m, Vector3(x0, 0, 1500))
	# straight-line stability: full throttle from rest, steer 0 (does it wander / spin?)
	await _reset(car, Vector3(x0, 0, 1500))
	var max_yaw := 0.0
	var max_beta := 0.0
	car.steer = 0.0
	car.throttle = 1.0
	var h0 := car.global_basis.z
	var p0 := car.global_position
	var beta_low := 0.0
	for i in 72 * 6:
		await physics_frame
		max_yaw = maxf(max_yaw, absf(car.angular_velocity.y))
		if car.speed > 5.0:
			max_beta = maxf(max_beta, absf(_beta(car)))
		else:
			beta_low = maxf(beta_low, absf(_beta(car)))
	car.throttle = 0.0
	var drift := rad_to_deg(h0.signed_angle_to(car.global_basis.z, Vector3.UP))
	var off := (car.global_position - p0).cross(h0).length()
	print("  %s launch (6 s full throttle, no steer): v %.1f m/s, max yaw rate %.3f rad/s, max body slip %.1f deg above 5 m/s (%.1f below), heading change %.1f deg, %.2f m off the line" % [
		m, car.speed, max_yaw, max_beta, beta_low, drift, off])
	check(max_beta < 5.0, "%s: a straight launch stays straight (body slip < 5 deg)" % m)
	if not bike:
		await _trip(car, m, x0)
		await _collisions(car, m, x0)
		await _flip(car, m, x0)
	car.queue_free()

func _reset(car: GtaVehicle, at: Vector3, yaw := 0.0) -> void:
	car.throttle = 0.0
	car.brake = 0.0
	car.steer = 0.0
	car.handbrake = false
	car.linear_velocity = Vector3.ZERO
	car.angular_velocity = Vector3.ZERO
	car.global_transform = Transform3D(Basis(Vector3.UP, yaw), at + Vector3.UP * 0.3)
	car.gear = 0
	car.steer_angle = 0.0
	for w in car.wheels:
		w["alpha"] = 0.0
	await _frames(100)

## Body slip angle at the centre of mass (deg, + = sliding to the right).
func _beta(car: GtaVehicle) -> float:
	var lv := car.global_basis.inverse() * car.linear_velocity
	if absf(lv.z) < 1.0:
		return 0.0
	return rad_to_deg(atan2(lv.x, -lv.z))

func _steer_case(car: GtaVehicle, m: String, v: float, s: float, label: String) -> void:
	await _reset(car, car.global_position * Vector3(1, 0, 1))
	# accelerate straight to v
	for i in 72 * 20:
		await physics_frame
		_hold_speed(car, v)
		if car.speed > v - 0.3:
			break
	var v0 := car.speed
	car.steer = s
	var yaw_sum := 0.0
	var ay_max := 0.0
	var beta_max := 0.0
	var roll_max := 0.0
	var spun := false
	var n := 0
	var af := 0.0
	var ar := 0.0
	var tilt_max := 0.0
	for i in 72 * 4:
		await physics_frame
		_hold_speed(car, v)
		var yr := car.angular_velocity.y
		var ay := car.linear_velocity.length() * absf(yr) / 9.81
		var beta := _beta(car)
		tilt_max = maxf(tilt_max, _up_angle(car))
		if absf(beta) > 25.0:
			spun = true
		if i >= 72 * 2:
			yaw_sum += yr
			n += 1
			ay_max = maxf(ay_max, ay)
			beta_max = maxf(beta_max, absf(beta))
			roll_max = maxf(roll_max, rad_to_deg(absf(asin(clampf(car.global_basis.x.y, -1.0, 1.0)))))
			for w in car.wheels:
				if w["front"]:
					af = maxf(af, absf(rad_to_deg(float(w["alpha"]))))
				else:
					ar = maxf(ar, absf(rad_to_deg(float(w["alpha"]))))
	var yaw_mean := yaw_sum / maxf(n, 1)
	var right := yaw_mean < 0.0   # Godot: + y rotation = left
	print("  %s %s: v %.1f -> %.1f m/s, steer angle %.1f deg, yaw rate %+.3f rad/s (%s), lateral %.2f g, body slip %.1f deg, tyre slip front %.1f / rear %.1f deg, roll %.1f deg, max tilt %.1f deg%s" % [
		m, label, v0, car.speed, rad_to_deg(car.steer_angle), yaw_mean, "right" if right else "LEFT", ay_max, beta_max, af, ar, roll_max, tilt_max,
		" SPUN" if spun else ""])
	check(right, "%s %s: steer right turns right" % [m, label])
	check(tilt_max < 60.0, "%s %s: does not roll over" % [m, label])
	if car.is_bike:
		# lean into the turn: + basis.x.y = right side up = leaning left
		check(car.global_basis.x.y < 0.0, "%s %s: leans right in a right turn" % [m, label])
	elif v <= 15.0 or s < 1.0:
		check(not spun, "%s %s: no spin (body slip <= 25 deg)" % [m, label])
	car.steer = 0.0

## Tripping: sliding sideways into a 0.15 m kerb at 4 / 7 m/s, and a 25 deg
## side slope crossed at 12 m/s with a 0.25 m rock on it.
func _trip(car: GtaVehicle, m: String, x0: float) -> void:
	var origin := Vector3(x0, 0, 1300)
	for vs in [4.0, 7.0]:
		await _reset(car, origin)
		var kerb := StaticBody3D.new()
		var cs := CollisionShape3D.new()
		var b := BoxShape3D.new()
		b.size = Vector3(0.6, 0.15, 30)
		cs.shape = b
		kerb.add_child(cs)
		root.add_child(kerb)
		kerb.global_position = origin + Vector3(3.0, 0.075, 0)
		await physics_frame
		car.linear_velocity = Vector3(vs, 0, 0)   # sliding to its right
		var tilt := 0.0
		for i in 72 * 4:
			await physics_frame
			tilt = maxf(tilt, _up_angle(car))
		print("  %s slides sideways into a kerb at %.0f m/s: max tilt %.1f deg, final tilt %.1f deg" % [m, vs, tilt, _up_angle(car)])
		check(_up_angle(car) < 60.0, "%s: sliding sideways into a kerb at %.0f m/s does not roll it" % [m, vs])
		kerb.queue_free()
	# side slope with a rock
	await _reset(car, origin + Vector3(0, 0, 200))
	var slope := StaticBody3D.new()
	var cs2 := CollisionShape3D.new()
	var b2 := BoxShape3D.new()
	b2.size = Vector3(12, 0.5, 120)
	cs2.shape = b2
	slope.add_child(cs2)
	var rock := CollisionShape3D.new()
	var b3 := BoxShape3D.new()
	b3.size = Vector3(0.6, 0.6, 0.6)
	rock.shape = b3
	rock.position = Vector3(-0.8, 0.25 + 0.15, -10)
	rock.rotation = Vector3(0.6, 0.5, 0.4)
	slope.add_child(rock)
	root.add_child(slope)
	var sp := origin + Vector3(0, 0, 200) + Vector3(0, 2.0, -60)
	slope.global_transform = Transform3D(Basis(Vector3.FORWARD, deg_to_rad(25.0)), sp)
	await physics_frame
	car.global_transform = Transform3D(Basis(Vector3.FORWARD, deg_to_rad(25.0)), sp + Vector3(0, 1.2, 50))
	await _frames(60)
	var tilt2 := 0.0
	for i in 72 * 5:
		await physics_frame
		_hold_speed(car, 12.0)
		car.steer = clampf(-car.angular_velocity.y * 0.0, -1, 1)
		tilt2 = maxf(tilt2, rad_to_deg(car.global_basis.y.angle_to(slope.global_basis.y)))
	print("  %s across a 25 deg side slope at 12 m/s over a rock: max tilt off the slope %.1f deg, final up.y %.2f" % [m, tilt2, car.global_basis.y.y])
	check(car.global_basis.y.y > 0.5, "%s: stays on its wheels on a 25 deg side slope with a rock" % m)
	slope.queue_free()
	car.throttle = 0.0

## Kerb, wall, guardrail.
func _collisions(car: GtaVehicle, m: String, x0: float) -> void:
	var origin := Vector3(x0, 0, 1100)
	# [label, box size, centre height, angle between the path and the obstacle's line, speed]
	var cases := [
		["kerb 0.15 m, 30 deg, 12 m/s", Vector3(40, 0.15, 0.6), 0.15 * 0.5, deg_to_rad(30.0), 12.0],
		["wall 2 m, head-on, 20 m/s", Vector3(30, 2.0, 1.0), 1.0, deg_to_rad(90.0), 20.0],
		["guardrail 0.75 m, 15 deg, 25 m/s", Vector3(80, 0.75, 0.15), 0.4, deg_to_rad(15.0), 25.0],
		["guardrail 0.75 m, 45 deg, 20 m/s", Vector3(80, 0.75, 0.15), 0.4, deg_to_rad(45.0), 20.0],
	]
	for c in cases:
		await _reset(car, origin)
		var size: Vector3 = c[1]
		var obs := StaticBody3D.new()
		var cs := CollisionShape3D.new()
		var b := BoxShape3D.new()
		b.size = size
		cs.shape = b
		obs.add_child(cs)
		root.add_child(obs)
		# the obstacle's long axis (box x) crosses the car's path (-z) at the approach angle
		var ang: float = c[3]
		var dist := 60.0
		obs.global_transform = Transform3D(Basis(Vector3.UP, PI * 0.5 - ang), origin + Vector3(0, float(c[2]), -dist))
		await physics_frame
		var v: float = c[4]
		var t := 0.0
		var hit_t := -1.0
		var pen := 0.0
		var through := false
		var tilt := 0.0
		var v_after := 0.0
		var stuck_t := 0.0
		var obs_inv := obs.global_transform.affine_inverse()
		var side0 := signf((obs_inv * car.global_position).z)
		var hull: PackedVector3Array = (car.get_node("Hull").shape as ConvexPolygonShape3D).points
		var v_before := 0.0
		var imp0 := car.impacts
		for i in 72 * 8:
			await physics_frame
			t += 1.0 / 72.0
			if hit_t < 0.0:
				_hold_speed(car, v)
			else:
				car.throttle = 0.6
				car.brake = 0.0
			# penetration: deepest hull point inside the obstacle box
			var deepest := 0.0
			for p in hull:
				var q: Vector3 = obs_inv * (car.global_transform * p)
				var d := Vector3(size.x * 0.5 - absf(q.x), size.y * 0.5 - absf(q.y), size.z * 0.5 - absf(q.z))
				if d.x > 0.0 and d.y > 0.0 and d.z > 0.0:
					deepest = maxf(deepest, minf(d.x, minf(d.y, d.z)))
			pen = maxf(pen, deepest)
			if hit_t < 0.0 and (car.get_colliding_bodies().has(obs) or car.impacts > imp0):
				hit_t = t
			if hit_t < 0.0:
				v_before = car.linear_velocity.length()   # the speed before the step that touched
			if hit_t > 0.0:
				tilt = maxf(tilt, _up_angle(car))
				if t - hit_t < 1.0:
					v_after = car.linear_velocity.length()
				if car.linear_velocity.length() < 0.3:
					stuck_t += 1.0 / 72.0
			var rel := obs_inv * car.global_position
			if rel.z * side0 < -(size.z * 0.5 + 0.5) and absf(rel.x) < size.x * 0.5 and car.global_position.y < float(c[2]) + size.y * 0.5 \
					and not str(c[0]).begins_with("kerb"):
				through = true
		print("  %s %s: hit %s at %.1f m/s, max penetration %.3f m, speed 1 s after %.1f m/s, max tilt %.1f deg, stopped %.1f s with throttle, through %s, impacts %d" % [
			m, c[0], "at %.2f s" % hit_t if hit_t > 0 else "never", v_before, pen, v_after, tilt, stuck_t, through, car.impacts])
		if str(c[0]).begins_with("kerb"):
			check(tilt < 45.0, "%s %s: mounts the kerb without rolling" % [m, c[0]])
		else:
			check(not through and pen < 0.3, "%s %s: no tunnelling (penetration < 0.3 m)" % [m, c[0]])
			check(tilt < 60.0, "%s %s: stays on its wheels" % [m, c[0]])
			if str(c[0]).contains("15 deg"):
				check(v_after > 0.5 * v_before, "%s %s: scrapes along (keeps > 50 %% of its speed for 1 s)" % [m, c[0]])
		obs.queue_free()
		await physics_frame

## Upside down on the floor: steering left / right rocks it back over.
func _flip(car: GtaVehicle, m: String, x0: float) -> void:
	for start in [["roof", Basis(Vector3.FORWARD, PI)], ["side", Basis(Vector3.FORWARD, PI * 0.5)]]:
		await _reset(car, Vector3(x0, 1.5, 900))
		car.global_transform = Transform3D(start[1], Vector3(x0, 2.0, 900))
		await _frames(72 * 2)
		var t := 0.0
		var ok := false
		for i in 72 * 10:
			await physics_frame
			t += 1.0 / 72.0
			car.steer = 1.0 if t < 5.0 else -1.0   # a player holding the stick one way, then the other
			if car.global_basis.y.dot(Vector3.UP) > 0.8 and car.wheels.all(func(w): return w["contact"]):
				ok = true
				break
		car.steer = 0.0
		print("  %s flip from the %s: %s after %.1f s" % [m, start[0], "back on its wheels" if ok else "still over", t])
		check(ok, "%s rocks back onto its wheels from the %s" % [m, start[0]])
