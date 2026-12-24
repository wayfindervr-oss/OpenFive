class_name VehicleTelemetry
extends RefCounted
## Scripted-input runs of one vehicle on a flat floor (vehicles round 10-26), logging the quantities the game's capture
## rows log (tools/gta5_capture/QuestCityVehTelemetry.3.cs, bar/veh_telemetry.csv): speed, acceleration, braking
## distance, turn radius, lateral g, roll / pitch, roll / pitch / yaw rates. The same input scripts as the capture rows,
## so the two can be laid side by side (scripts/tests/test_vehicle_sweep.gd prints and checks ours; the lead's capture
## run gives the game's). Every run starts from rest at `at` (heading -Z) unless it says otherwise, 72 Hz physics.
##
##   accel     full throttle from rest for ACCEL_S: time to 100 km/h (or to 0.8 x top for the slow), top speed
##   brake     full brake from min(100 km/h, 0.9 x top): distance, mean deceleration (g), final tilt
##   circle    a steady turn at CIRCLE_SPEED with steer CIRCLE_STEER held (throttle on a speed hold): radius, lateral
##             g, body roll, yaw rate; rolled over?
##   step      full lock at STEP_SPEED for 2 s: peak roll, peak lateral g; rolled over?
##   slalom    +-SLALOM_STEER at SLALOM_HZ for 6 s at SLALOM_SPEED: peak roll, heading kept, rolled over?
##   wheelie   bikes: from 6 m/s, full throttle and full back lean for 3 s: peak pitch, time on the rear wheel
##   stoppie   bikes: from 15 m/s, full brake and full forward lean: lowest pitch, time on the front wheel
##   takeoff   planes: full throttle on the floor, a third of the stick back past the rotation speed: lift-off time /
##             speed, climb after 10 s
##   rates     planes (in the air at RATE_SPEED_PLANE, level), helicopters (hover): full roll / pitch / yaw input
##             for RATE_S each: peak and settled rates (deg/s)
##   hover     helicopters: climb at full collective, the vertical speed at neutral
##   boat      top speed after 15 s, yaw rate at full rudder
## Steering inputs are raw pad values (the capture rows' SET_CONTROL_VALUE_NEXT_FRAME), through the player's mapping
## (VehicleHandling.stick_to_steer: the dead zone). All return a Dictionary of numbers (NAN: not measured).

const HZ := 72.0
const ACCEL_S := 30.0
const CIRCLE_SPEED := 10.0
const CIRCLE_STEER := 0.5
const STEP_SPEED := 15.0
const SLALOM_SPEED := 15.0
const SLALOM_STEER := 0.6
const SLALOM_HZ := 0.5
const RATE_SPEED_PLANE := 70.0
const RATE_S := 2.0

static func frames(tree: SceneTree, n: int) -> void:
	for i in n:
		await tree.physics_frame

## (round 7b) the logger's `wheelz` column on our side: each wheel centre's height in the body's frame (m; GTA z = our
## y: the bone less fSuspensionRaise, plus the travel), ';'-joined in the order wheel_lf, wheel_rf, wheel_lr, wheel_rr
static func wheel_z(v: GtaVehicle) -> String:
	var out := PackedStringArray()
	for b in ["wheel_lf", "wheel_rf", "wheel_lr", "wheel_rr"]:
		var z := ""
		for w in v.wheels:
			if str(w["bone"]) == b:
				z = "%.5f" % (float((w["pos"] as Vector3).y) + float(w["travel"]))
		out.append(z)
	return ";".join(out)

static func roll_deg(v: GtaVehicle) -> float:
	return rad_to_deg(asin(clampf(-v.global_basis.x.y, -1.0, 1.0)))   # + = leaning / rolled right

static func pitch_deg(v: GtaVehicle) -> float:
	return rad_to_deg(asin(clampf(-v.global_basis.z.y, -1.0, 1.0)))   # + = nose up

static func tilt_deg(v: GtaVehicle) -> float:
	return rad_to_deg(acos(clampf(v.global_basis.y.dot(Vector3.UP), -1.0, 1.0)))

static func rolled_over(v: GtaVehicle) -> bool:
	return tilt_deg(v) > 70.0

## Puts `v` at rest at `at`, heading -Z (yaw 0), on its wheels; waits for it to settle.
static func place(tree: SceneTree, v: GtaVehicle, at: Vector3, settle_s := 1.5) -> void:
	v.throttle = 0.0
	v.brake = 0.0
	v.steer = 0.0
	v.handbrake = false
	v.pitch_in = 0.0
	v.roll_in = 0.0
	v.knocked_down = false
	var lowest := 0.0
	for w in v.wheels:
		lowest = minf(lowest, float((w["pos"] as Vector3).y) + float(w["rest"]) - float(w["radius"]))
	v.global_transform = Transform3D(Basis(), at + Vector3.UP * (-lowest + 0.05))
	v.linear_velocity = Vector3.ZERO
	v.angular_velocity = Vector3.ZERO
	v.wait_for_ground = false
	v.freeze = false
	await frames(tree, int(settle_s * HZ))

## Throttle / brake to hold `target` m/s (a P controller).
static func hold_speed(v: GtaVehicle, target: float) -> void:
	var e := target - v.speed
	v.throttle = clampf(e * 0.5, 0.0, 1.0)
	v.brake = clampf(-e * 0.3, 0.0, 1.0) if e < -1.0 else 0.0

## Brings `v` up to `target` m/s along -Z (a heading hold on the steering), at most `max_s` seconds.
static func run_up(tree: SceneTree, v: GtaVehicle, target: float, max_s := 25.0) -> bool:
	for i in int(max_s * HZ):
		v.throttle = 1.0   # (full throttle to the target: a speed hold creeps up to it against the drag)
		v.brake = 0.0
		v.steer = heading_hold(v, Vector3.FORWARD)
		await tree.physics_frame
		if v.speed >= target - 0.3:
			return true
	return false

static func heading_hold(v: GtaVehicle, fwd: Vector3) -> float:
	var f := -v.global_basis.z
	f.y = 0.0
	if f.length_squared() < 1e-6:
		return 0.0
	var err := fwd.signed_angle_to(f.normalized(), Vector3.UP)   # + = turned left
	return clampf(err / deg_to_rad(20.0) - v.angular_velocity.y * 0.15, -1.0, 1.0)

# -- steering and braking fit (11-11): the capture rows, frame by frame ------------------------------------------------
## One row of bar/veh_telemetry_rows.csv run on our side and written in the game logger's own format
## (tools/gta5_capture/QuestCityVehTelemetry.3.cs v2: the same phases, the same inputs, the same columns), so
## scripts/vehicles/tools/veh_telemetry_compare.py lays the two files side by side. Cars' tests: accel, brake:<v>[:<b>],
## hbrake:<v>, circle:<s>[:<v>] (raw stick), turn:<v>:<c>, step:<v>[:<c>] (held 2.5 s, let go 2.5 s), slalom:<v>.
## Raw pad values go through the player's mapping (VehicleHandling.stick_to_steer / trigger_to_pedal: the dead zones),
## the control's values <c> / <b> go to the vehicle as they stand, and the steering runs at the player's rate.
const ROW_HEADER := "t,phase,in_thr,in_brk,in_lr,in_ud,in_roll,in_pitch,in_yaw,x,y,z,heading,pitch,roll,speed,fwd_speed,vz,rvx,rvy,rvz,wrz,steer_deg,on_all_wheels,in_air,wheels,body_health,engine_health,gear_state,dt,in_hb,cn_lr,cn_acc,cn_brk,cn_hb,vx,vy,fx,fy,fz,ux,uy,uz,throttle,brake_power,wheel_speed,rpm,gear,hit,wheelz"
const ROW_TESTS := ["accel", "coast", "stopgo", "brake", "hbrake", "circle", "turn", "step", "slalom"]

## The raw pad value that gives the control's value c (the game's dead zone, a quarter of the travel).
static func raw_of(c: float) -> float:
	return 0.0 if absf(c) < 1e-4 else signf(c) * (VehicleHandling.STICK_DEADZONE + (1.0 - VehicleHandling.STICK_DEADZONE) * absf(c))

## The capture script's heading hold: the raw stick = the heading error / 20 deg (no rate term), + = right.
static func heading_raw(v: GtaVehicle, fwd: Vector3) -> float:
	var f := -v.global_basis.z
	f.y = 0.0
	if f.length_squared() < 1e-6:
		return 0.0
	return clampf(fwd.signed_angle_to(f.normalized(), Vector3.UP) / deg_to_rad(20.0), -1.0, 1.0)

class RowRun:
	var tree: SceneTree
	var v: GtaVehicle
	var out: FileAccess
	var t := 0.0
	var phase := ""
	var fwd := Vector3.FORWARD

	## One physics tick with raw pad values (thr, brk, lr through the dead zones), a handbrake, then the row.
	func frame(thr: float, brk: float, lr: float, hb := false) -> void:
		v.mark_player_driven()
		v.throttle = VehicleHandling.trigger_to_pedal(thr)
		v.brake = VehicleHandling.trigger_to_pedal(brk)
		v.steer = VehicleHandling.stick_to_steer(lr)
		v.handbrake = hb
		await tree.physics_frame
		t += 1.0 / VehicleTelemetry.HZ
		if out == null:
			return
		var b := v.global_basis
		var p := v.global_position
		var vel := v.linear_velocity
		var f := -b.z
		var la := b.inverse() * v.angular_velocity
		var touch := ""
		var ws := 0.0
		var nd := 0
		for w in v.wheels:
			touch += "1" if w["contact"] else "0"
			var share: float = v.hd.drive_front if w["front"] else 1.0 - v.hd.drive_front
			if share > 0.0:
				ws += float(w["omega"]) * float(w["radius"])
				nd += 1
		out.store_line(",".join(PackedStringArray([
			"%.4f" % t, phase, "%.4f" % thr, "%.4f" % brk, "%.4f" % lr, "0", "0", "0", "0", "%.4f" % p.x, "%.4f" % -p.z, "%.4f" % p.y,
			"%.4f" % rad_to_deg(atan2(-f.x, -f.z)), "%.4f" % VehicleTelemetry.pitch_deg(v), "%.4f" % VehicleTelemetry.roll_deg(v),
			"%.4f" % vel.length(), "%.4f" % vel.dot(f), "%.4f" % vel.y, "%.4f" % la.x, "%.4f" % -la.z, "%.4f" % la.y,
			"%.4f" % v.angular_velocity.y, "%.4f" % -rad_to_deg(v.steer_angle), "1" if touch.find("0") < 0 else "0",
			"1" if touch.find("1") < 0 else "0", touch, "%.1f" % v.body_health, "%.1f" % v.engine_health, "0",
			"%.6f" % (1.0 / VehicleTelemetry.HZ), "1" if hb else "0", "%.4f" % v.steer, "%.4f" % v.throttle, "%.4f" % v.brake,
			"1" if hb else "0", "%.4f" % vel.x, "%.4f" % -vel.z, "%.6f" % f.x, "%.6f" % -f.z, "%.6f" % f.y, "%.6f" % b.y.x,
			"%.6f" % -b.y.z, "%.6f" % b.y.y, "%.4f" % v.throttle, "%.4f" % v.brake, "%.4f" % (ws / maxf(nd, 1)),
			"%.4f" % maxf(v.rev_frac, 0.2), str(0 if v.gear < 0 else v.gear + 1), "0", VehicleTelemetry.wheel_z(v)])))

	func hold_thr(target: float) -> float:
		return clampf((target - v.speed) * 0.5, 0.0, 1.0)

	## (round 5) the game's own throttle at `x` s into phase `ph` (VehicleTelemetry.row_game, QC_ROW_GAME), as a raw pad
	## value; without it the speed hold on `target`.
	func thr_at(ph: String, x: float, target: float) -> float:
		var g: Array = VehicleTelemetry.row_game.get(ph, [])
		if g.is_empty():
			return hold_thr(target)
		var ts: Array = g[0]
		if ts.is_empty():
			return hold_thr(target)
		var i := clampi(ts.bsearch(x), 0, ts.size() - 1)
		return VehicleTelemetry.raw_of(float((g[1] as Array)[i]))

	func run_up(target: float, max_s: float) -> bool:
		phase = "runup"
		for i in int(max_s * VehicleTelemetry.HZ):
			await frame(1.0, 0.0, VehicleTelemetry.heading_raw(v, fwd))
			if v.speed >= target - 0.3:
				return true
		return false

	func hold(ph: String, seconds: float, inputs: Callable) -> void:
		phase = ph
		var t0 := t
		while t - t0 < seconds:
			var a: Array = inputs.call(t - t0)
			await frame(float(a[0]), float(a[1]), float(a[2]))

## Round 5: the game's throttle by phase from its own row file (phase -> [seconds into the phase, throttle]), so a turn or
## step row is driven with the pedal the game's row had instead of a speed hold of ours (the two sides did not end in the
## same state at full lock). Filled by load_row_game (scripts/tests/test_vehicle_sweep.gd with QC_ROW_GAME=<the game's
## folder>); empty: the speed hold.
static var row_game := {}

static func load_row_game(path: String) -> void:
	row_game = {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return
	var hdr := PackedStringArray()
	var t0 := {}
	while not f.eof_reached():
		var line := f.get_line()
		if line.is_empty() or line.begins_with("#"):
			continue
		var c := line.split(",")
		if hdr.is_empty():
			hdr = c
			continue
		if c.size() < hdr.size():
			continue
		var ph := c[hdr.find("phase")]
		if not (ph in ["turn", "step", "release"]):
			continue
		var t := float(c[0])
		if not row_game.has(ph):
			row_game[ph] = [[], []]   # (plain arrays: a packed array inside a container is a copy)
			t0[ph] = t
		(row_game[ph][0] as Array).append(t - float(t0[ph]))
		(row_game[ph][1] as Array).append(float(c[hdr.find("throttle")]))

static func row(tree: SceneTree, v: GtaVehicle, test: String, out: FileAccess) -> bool:
	var a := test.split(":")
	var r := RowRun.new()
	r.tree = tree
	r.v = v
	r.out = out
	r.fwd = -v.global_basis.z
	r.fwd.y = 0.0
	r.fwd = r.fwd.normalized()
	var a1 := float(a[1]) if a.size() > 1 else NAN
	var a2 := float(a[2]) if a.size() > 2 else NAN
	var rest := func(_x: float) -> Array: return [0.0, 0.0, 0.0]
	match a[0]:
		"accel":
			await r.hold("accel", ACCEL_S if is_nan(a1) else a1, func(_x: float) -> Array: return [1.0, 0.0, heading_raw(v, r.fwd)])
		"coast":
			# (round 2) lifted off in gear, no brake: the engine's braking, drag and rolling by speed
			if not await r.run_up(25.0 if is_nan(a1) else a1, 40.0):
				return false
			await r.hold("coast", 6.0, func(_x: float) -> Array: return [0.0, 0.0, heading_raw(v, r.fwd)])
		"stopgo":
			if not await r.run_up(10.0 if is_nan(a1) else a1, 40.0):
				return false
			r.phase = "brake"
			var t2 := r.t
			while v.speed > 0.3 and r.t - t2 < 20.0:
				await r.frame(0.0, 1.0, 0.0)
			await r.hold("held", 3.0, func(_x: float) -> Array: return [0.0, 1.0, 0.0])
			await r.hold("rest", 0.5, rest)
		"brake":
			if not await r.run_up(27.8 if is_nan(a1) else a1, 40.0):
				return false
			var b := raw_of(1.0 if is_nan(a2) else a2)
			r.phase = "brake"
			var t0 := r.t
			while v.speed > 0.3 and r.t - t0 < 20.0:
				await r.frame(0.0, b, heading_raw(v, r.fwd))
			await r.hold("rest", 0.5, rest)
		"hbrake":
			if not await r.run_up(20.0 if is_nan(a1) else a1, 40.0):
				return false
			r.phase = "hbrake"
			var t1 := r.t
			while v.speed > 0.3 and r.t - t1 < 20.0:
				await r.frame(0.0, 0.0, 0.0, true)
			await r.hold("rest", 0.5, rest)
		"circle":
			var s := 0.5 if is_nan(a1) else a1
			var sp := 10.0 if is_nan(a2) else a2
			if not await r.run_up(sp, 25.0):
				return false
			await r.hold("circle", 8.0, func(_x: float) -> Array: return [r.hold_thr(sp), 0.0, s])
		"turn":
			var sp2 := 12.0 if is_nan(a1) else a1
			var s2 := raw_of(0.5 if is_nan(a2) else a2)
			if not await r.run_up(sp2, 40.0):
				return false
			await r.hold("settle", 0.5, func(_x: float) -> Array: return [r.hold_thr(sp2), 0.0, heading_raw(v, r.fwd)])
			await r.hold("turn", 6.0, func(x: float) -> Array: return [r.thr_at("turn", x, sp2), 0.0, s2])
		"step":
			var sp3 := 15.0 if is_nan(a1) else a1
			var s3 := raw_of(1.0 if is_nan(a2) else a2)
			if not await r.run_up(sp3, 40.0):
				return false
			await r.hold("settle", 0.5, func(_x: float) -> Array: return [r.hold_thr(sp3), 0.0, heading_raw(v, r.fwd)])
			await r.hold("step", 2.5, func(x: float) -> Array: return [r.thr_at("step", x, sp3), 0.0, s3])
			await r.hold("release", 2.5, func(x: float) -> Array: return [r.thr_at("release", x, sp3), 0.0, 0.0])
		"slalom":
			var sp4 := 15.0 if is_nan(a1) else a1
			if not await r.run_up(sp4, 25.0):
				return false
			await r.hold("slalom", 6.0, func(x: float) -> Array: return [r.hold_thr(sp4), 0.0, 0.6 * sin(TAU * 0.5 * x)])
		_:
			return false
	v.throttle = 0.0
	v.brake = 0.0
	v.steer = 0.0
	v.handbrake = false
	return true

static func accel(tree: SceneTree, v: GtaVehicle) -> Dictionary:
	var t := 0.0
	var t100 := NAN
	var vmax := 0.0
	var a_peak := 0.0
	var prev := 0.0
	for i in int(ACCEL_S * HZ):
		v.throttle = 1.0
		v.steer = heading_hold(v, Vector3.FORWARD)
		await tree.physics_frame
		t += 1.0 / HZ
		vmax = maxf(vmax, v.speed)
		a_peak = maxf(a_peak, (v.speed - prev) * HZ)
		prev = v.speed
		if is_nan(t100) and v.speed >= 100.0 / 3.6:
			t100 = t
		if rolled_over(v):
			break
	v.throttle = 0.0
	return {"t100": t100, "vmax": vmax, "a_peak_g": a_peak / 9.81, "tilt": tilt_deg(v), "rolled": 1.0 if rolled_over(v) else 0.0}

static func brake(tree: SceneTree, v: GtaVehicle, from: float) -> Dictionary:
	if not await run_up(tree, v, from):
		return {"from": v.speed, "dist": NAN, "decel_g": NAN}
	var v0 := v.speed
	var p0 := v.global_position
	var t := 0.0
	var pitch_min := 0.0
	for i in int(15.0 * HZ):
		v.throttle = 0.0
		v.brake = 1.0
		v.steer = heading_hold(v, Vector3.FORWARD)
		await tree.physics_frame
		t += 1.0 / HZ
		pitch_min = minf(pitch_min, pitch_deg(v))
		if v.speed < 0.3:
			break
	v.brake = 0.0
	var d := Vector2(p0.x, p0.z).distance_to(Vector2(v.global_position.x, v.global_position.z))
	return {"from": v0, "dist": d, "decel_g": v0 / maxf(t, 0.01) / 9.81, "dive": pitch_min, "tilt": tilt_deg(v)}

static func circle(tree: SceneTree, v: GtaVehicle, speed := CIRCLE_SPEED, steer := CIRCLE_STEER) -> Dictionary:
	if not await run_up(tree, v, speed):
		return {"radius": NAN}
	var roll_max := 0.0
	var rolled := false
	var yr := 0.0
	var lat := 0.0
	var roll_s := 0.0
	var n := 0
	for i in int(8.0 * HZ):
		hold_speed(v, speed)
		v.steer = VehicleHandling.stick_to_steer(steer)   # (a raw pad value, as the capture rows apply)
		await tree.physics_frame
		roll_max = maxf(roll_max, absf(roll_deg(v)))
		rolled = rolled or rolled_over(v)
		if i > int(4.0 * HZ):
			yr += -v.angular_velocity.y
			lat += v.speed * -v.angular_velocity.y
			roll_s += roll_deg(v)
			n += 1
	v.steer = 0.0
	yr /= maxf(n, 1)
	lat /= maxf(n, 1)
	return {"speed": v.speed, "yaw_rate": rad_to_deg(yr), "radius": v.speed / maxf(absf(yr), 1e-3), "lat_g": lat / 9.81,
		"roll": roll_s / maxf(n, 1), "roll_max": roll_max, "rolled": 1.0 if rolled else 0.0}

static func step(tree: SceneTree, v: GtaVehicle, speed := STEP_SPEED, steer := 1.0) -> Dictionary:
	if not await run_up(tree, v, speed):
		return {"roll_peak": NAN}
	var roll_peak := 0.0
	var lat_peak := 0.0
	var rolled := false
	for i in int(2.0 * HZ):
		hold_speed(v, speed)
		v.steer = VehicleHandling.stick_to_steer(steer)
		await tree.physics_frame
		roll_peak = maxf(roll_peak, absf(roll_deg(v)))
		lat_peak = maxf(lat_peak, absf(v.speed * v.angular_velocity.y) / 9.81)
		rolled = rolled or rolled_over(v)
	v.steer = 0.0
	return {"roll_peak": roll_peak, "lat_peak_g": lat_peak, "rolled": 1.0 if rolled else 0.0}

static func slalom(tree: SceneTree, v: GtaVehicle, speed := SLALOM_SPEED, amp := SLALOM_STEER) -> Dictionary:
	if not await run_up(tree, v, speed):
		return {"roll_peak": NAN}
	var roll_peak := 0.0
	var rolled := false
	var t := 0.0
	for i in int(6.0 * HZ):
		hold_speed(v, speed)
		v.steer = VehicleHandling.stick_to_steer(amp * sin(TAU * SLALOM_HZ * t))
		await tree.physics_frame
		t += 1.0 / HZ
		roll_peak = maxf(roll_peak, absf(roll_deg(v)))
		rolled = rolled or rolled_over(v)
	v.steer = 0.0
	return {"roll_peak": roll_peak, "speed_end": v.speed, "rolled": 1.0 if rolled else 0.0}

static func wheelie(tree: SceneTree, v: GtaVehicle) -> Dictionary:
	if not await run_up(tree, v, 6.0):
		return {"pitch_peak": NAN}
	var pitch_peak := -90.0
	var up_t := 0.0
	var looped := false
	for i in int(3.0 * HZ):
		v.throttle = 1.0
		v.pitch_in = -1.0
		v.steer = heading_hold(v, Vector3.FORWARD)
		await tree.physics_frame
		pitch_peak = maxf(pitch_peak, pitch_deg(v))
		up_t = maxf(up_t, v.wheelie_t)
		looped = looped or pitch_deg(v) > 80.0 or tilt_deg(v) > 100.0
	v.pitch_in = 0.0
	v.throttle = 0.0
	return {"pitch_peak": pitch_peak, "wheelie_s": up_t, "looped": 1.0 if looped else 0.0}

## A held wheelie: full throttle, the lean back at `lean` (0..1) for 4 s from 6 m/s.
static func wheelie_hold(tree: SceneTree, v: GtaVehicle, lean: float) -> Dictionary:
	if not await run_up(tree, v, 6.0):
		return {"pitch_mean": NAN}
	var s := 0.0
	var n := 0
	var up_t := 0.0
	for i in int(4.0 * HZ):
		v.throttle = 1.0
		v.pitch_in = -lean
		v.steer = heading_hold(v, Vector3.FORWARD)
		await tree.physics_frame
		up_t = maxf(up_t, v.wheelie_t)
		if i > int(2.0 * HZ):
			s += pitch_deg(v)
			n += 1
	v.pitch_in = 0.0
	v.throttle = 0.0
	return {"pitch_mean": s / maxf(n, 1), "wheelie_s": up_t, "speed": v.speed}

static func stoppie(tree: SceneTree, v: GtaVehicle) -> Dictionary:
	if not await run_up(tree, v, 15.0):
		return {"pitch_min": NAN}
	var pitch_min := 90.0
	var up_t := 0.0
	for i in int(3.0 * HZ):
		v.throttle = 0.0
		v.brake = 1.0
		v.pitch_in = 1.0
		v.steer = heading_hold(v, Vector3.FORWARD)
		await tree.physics_frame
		pitch_min = minf(pitch_min, pitch_deg(v))
		up_t = maxf(up_t, v.stoppie_t)
		if v.speed < 0.3:
			break
	v.pitch_in = 0.0
	v.brake = 0.0
	return {"pitch_min": pitch_min, "stoppie_s": up_t, "tilt": tilt_deg(v)}

## Braking without a lean (no unwanted stoppie).
static func bike_brake_plain(tree: SceneTree, v: GtaVehicle) -> Dictionary:
	var r := await brake(tree, v, 20.0)
	r["stoppie_s"] = v.stoppie_t
	return r

static func takeoff(tree: SceneTree, v: GtaVehicle) -> Dictionary:
	v.rider = true
	v.gear_down = true
	await frames(tree, int(5.0 * HZ))   # the engine spools up (rotor_spin)
	var fd := VehicleDynamics.sub_of(v.hd, "CFlyingHandlingData")
	var form := VehicleDynamics.f(fd, "fFormLiftMult", 1e-4) * VehicleDynamics.PLANE_LIFT_K * VehicleDynamics.f(fd, "fGearDownLiftMult", 1.0)
	var v_rot := sqrt(9.81 / maxf(form, 1e-6)) * 0.9
	var y0 := v.global_position.y
	var t := 0.0
	var t_off := NAN
	var v_off := NAN
	for i in int(40.0 * HZ):
		v.throttle = 1.0
		v.steer = heading_hold(v, Vector3.FORWARD)
		v.pitch_in = -0.35 if v.speed >= v_rot else 0.0
		await tree.physics_frame
		t += 1.0 / HZ
		if is_nan(t_off) and not v.wheels.any(func(w): return w["contact"]) and v.global_position.y > y0 + 1.0:
			t_off = t
			v_off = v.speed
			break
	var climb := NAN
	var roll_dev := 0.0
	if not is_nan(t_off):
		var y1 := v.global_position.y
		for i in int(8.0 * HZ):
			v.throttle = 1.0
			v.steer = 0.0
			v.pitch_in = -0.2
			v.roll_in = 0.0
			await tree.physics_frame
			roll_dev = maxf(roll_dev, absf(roll_deg(v)))
		climb = v.global_position.y - y1
	v.pitch_in = 0.0
	return {"v_rot": v_rot, "t_off": t_off, "v_off": v_off, "climb_8s": climb, "roll_dev": roll_dev, "speed": v.speed}

## A plane in level flight at `speed` (placed at `alt` m, wheels up), full input on one axis for RATE_S.
static func plane_rates(tree: SceneTree, v: GtaVehicle, alt: float, speed := RATE_SPEED_PLANE) -> Dictionary:
	var out := {}
	for axis in ["roll", "pitch", "yaw"]:
		v.rider = true
		v.rotor_spin = 1.0
		v.gear_down = false
		v.wait_for_ground = false
		v.freeze = false
		v.global_transform = Transform3D(Basis(), Vector3(v.global_position.x, alt, v.global_position.z))
		v.linear_velocity = Vector3(0, 0, -speed)
		v.angular_velocity = Vector3.ZERO
		v.air = {"air_t": 100.0}   # (long airborne: the cruise form lift)
		v.pitch_in = 0.0
		v.roll_in = 0.0
		v.steer = 0.0
		v.throttle = 0.5
		await frames(tree, int(0.5 * HZ))
		var peak := 0.0
		var settled := 0.0
		var n := 0
		var t63 := NAN
		var samples: Array[float] = []
		for i in int(RATE_S * HZ):
			match axis:
				"roll": v.roll_in = 1.0
				"pitch": v.pitch_in = -1.0
				"yaw": v.steer = 1.0
			await tree.physics_frame
			var la := v.global_basis.inverse() * v.angular_velocity
			var r := rad_to_deg({"roll": -la.z, "pitch": la.x, "yaw": -la.y}[axis])
			samples.append(r)
			peak = maxf(peak, absf(r))
			if i > int(RATE_S * HZ * 0.6):
				settled += r
				n += 1
		settled /= maxf(n, 1)
		for i in samples.size():
			if absf(samples[i]) >= 0.63 * absf(settled) and absf(settled) > 0.5:
				t63 = float(i + 1) / HZ
				break
		out[axis + "_rate"] = settled
		out[axis + "_peak"] = peak
		out[axis + "_t63"] = t63
	v.pitch_in = 0.0
	v.roll_in = 0.0
	v.steer = 0.0
	# hands off at speed: the attitude it holds for 3 s
	v.global_transform = Transform3D(Basis(), Vector3(v.global_position.x, alt, v.global_position.z))
	v.linear_velocity = Vector3(0, 0, -speed)
	v.angular_velocity = Vector3.ZERO
	v.air = {"air_t": 100.0}
	var dev := 0.0
	for i in int(3.0 * HZ):
		v.throttle = 0.6
		await tree.physics_frame
		dev = maxf(dev, absf(roll_deg(v)))
	out["hands_off_roll"] = dev
	out["hands_off_pitch"] = pitch_deg(v)
	return out

static func heli(tree: SceneTree, v: GtaVehicle) -> Dictionary:
	v.rider = true
	await frames(tree, int(5.0 * HZ))
	var y0 := v.global_position.y
	for i in int(4.0 * HZ):
		v.throttle = 1.0
		await tree.physics_frame
	v.throttle = 0.0
	var climb := v.global_position.y - y0
	await frames(tree, int(4.0 * HZ))
	var vz := v.linear_velocity.y
	var out := {"climb_4s": climb, "hover_vz": vz}
	for axis in ["roll", "pitch", "yaw"]:
		v.angular_velocity = Vector3.ZERO
		var peak := 0.0
		for i in int(1.0 * HZ):
			match axis:
				"roll": v.roll_in = 1.0
				"pitch": v.pitch_in = -1.0
				"yaw": v.steer = 1.0
			await tree.physics_frame
			var la := v.global_basis.inverse() * v.angular_velocity
			peak = maxf(peak, absf(rad_to_deg({"roll": -la.z, "pitch": la.x, "yaw": -la.y}[axis])))
		v.roll_in = 0.0
		v.pitch_in = 0.0
		v.steer = 0.0
		out[axis + "_rate_1s"] = peak
		await frames(tree, int(2.0 * HZ))
	out["tilt_after"] = tilt_deg(v)
	return out

static func boat(tree: SceneTree, v: GtaVehicle) -> Dictionary:
	await frames(tree, int(4.0 * HZ))
	var y0 := v.global_position.y
	for i in int(15.0 * HZ):
		v.throttle = 1.0
		await tree.physics_frame
	var vmax := v.speed
	var yr := 0.0
	for i in int(3.0 * HZ):
		v.throttle = 1.0
		v.steer = 1.0
		await tree.physics_frame
		yr = -v.angular_velocity.y
	v.throttle = 0.0
	v.steer = 0.0
	return {"float_y": y0, "vmax": vmax, "yaw_rate": rad_to_deg(yr), "tilt": tilt_deg(v)}
