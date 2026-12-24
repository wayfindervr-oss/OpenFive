extends RefCounted
## Flying and boating fit (11-12), our side of the real game's capture rows (bar/air_water_telemetry_rows.csv, run in
## GTA V by tools/gta5_capture/QuestCityVehTelemetry.3.cs): one row run in our engine through the same phases and the
## same raw pad values, written frame by frame in the logger's own format (v3: the cars' columns, then wrx, wry, agl,
## rotor, in_water, submerged, water_z, water_z0, cn_fthr, cn_fbrk, cn_roll, cn_pitch, cn_yawl, cn_yawr, in_dive, fly),
## so scripts/vehicles/tools/air_water_compare.py lays the two files side by side. scripts/tests/test_air_water_rows.gd
## runs a rows file through it. The tests (psteps, pthrottle, pturn, pstall, pgear, ptakeoff, pground; hspinup,
## hcollective, hcyclic, hcruise; baccel, bstep, bturn, sdive) are described at the top of the logger; the closed
## loops (level flight, a held bank, a hover, a speed) are the same formulas as the logger's Ap* functions.
##
## Inputs. The logger sets raw pad values (a control's value c is raw 0.25 + 0.75 c: the game's pad dead zone). Here
## the same raw values go through the PLAYER'S mapping: aircraft as VehicleDriver._air_controls (the triggers and the
## grips as they stand, the stick with its 0.08 dead zone; pitch_in + = nose down, so the row's "nose up" value is
## negated), boats as the cars (VehicleHandling.trigger_to_pedal / stick_to_steer). The submersible's dive (dive_in)
## goes through the player's two buttons (VehicleDriver.sub_dive_input: descend / ascend) since the fit.
## Axes written as the game's: x east, y north (our -z), z up. Loaded by path (no class_name: the worktrees' class
## caches).

const HZ := 72.0
const HEADER := "t,phase,in_thr,in_brk,in_lr,in_ud,in_roll,in_pitch,in_yaw,x,y,z,heading,pitch,roll,speed,fwd_speed,vz,rvx,rvy,rvz,wrz,steer_deg,on_all_wheels,in_air,wheels,body_health,engine_health,gear_state,dt,in_hb,cn_lr,cn_acc,cn_brk,cn_hb,vx,vy,fx,fy,fz,ux,uy,uz,throttle,brake_power,wheel_speed,rpm,gear,hit,wrx,wry,agl,rotor,in_water,submerged,water_z,water_z0,cn_fthr,cn_fbrk,cn_roll,cn_pitch,cn_yawl,cn_yawr,in_dive,fly"
const AIR_TESTS := ["psteps", "pthrottle", "pturn", "pstall", "pgear", "hcollective", "hcyclic", "hcruise", "htilt"]
const GROUND_TESTS := ["ptakeoff", "pground", "hspinup"]
const WATER_TESTS := ["baccel", "bstep", "bturn", "sdive", "spitch"]
## an air row ends below this height (the logger's FloorZ)
const FLOOR_Y := 80.0
## the strip's length for the take-off rows (the logger's RunwayM)
const RUNWAY_M := 760.0
## VehicleDriver._air_controls' stick dead zone
const AIR_STICK_DEADZONE := 0.08

var tree: SceneTree
var v: GtaVehicle
var out: FileAccess
var t := 0.0
var phase := ""
var aborted := false
var note := ""
var floor_y := 0.0
var dive := 0.0
var sub_ud := 0.0       ## the submersible's stick pitch as set, raw (round e's spitch; the in_ud column)
var fly := false
var pose_age := 0.0     ## s since the last air pose (the helicopters' lift after a pose, frame_fly)
var pose_drop := false
var pose_speed := 0.0
## the row's start pose (air rows go back to it) and its heading on the flat
var origin := Transform3D()
var fwd := Vector3.FORWARD

static func tests() -> Array:
	return AIR_TESTS + GROUND_TESTS + WATER_TESTS

static func raw_of(c: float) -> float:
	return VehicleTelemetry.raw_of(c)

static func air_stick(x: float) -> float:
	return clampf(x, -1.0, 1.0) if absf(x) > AIR_STICK_DEADZONE else 0.0

# -- attitude and rates (the logger's PitchDeg / BankDeg / RollRate / PitchRate) -----------------------------------
func pitch_deg() -> float:
	return rad_to_deg(asin(clampf(-v.global_basis.z.y, -1.0, 1.0)))            # + = nose up

func bank_deg() -> float:
	return rad_to_deg(atan2(-v.global_basis.x.y, v.global_basis.y.y))          # + = right wing down

func roll_rate() -> float:
	return rad_to_deg(v.angular_velocity.dot(-v.global_basis.z))               # + = rolling right

func pitch_rate() -> float:
	return rad_to_deg(v.angular_velocity.dot(v.global_basis.x))                # + = the nose coming up

# -- the closed loops, as controls' values (+ = nose up, + = roll right, + = collective up) --------------------------
func ap_pitch_alt(y0: float, lim: float) -> float:
	return clampf((y0 - v.global_position.y) * 0.03 - v.linear_velocity.y * 0.08, -lim, lim)

func ap_pitch_att(pitch: float) -> float:
	return clampf((pitch - pitch_deg()) / 20.0 - pitch_rate() / 60.0, -1.0, 1.0)

func ap_roll(bank: float) -> float:
	return clampf((bank - bank_deg()) / 25.0 - roll_rate() / 120.0, -1.0, 1.0)

func ap_collective(y0: float) -> float:
	return clampf((y0 - v.global_position.y) * 0.1 - v.linear_velocity.y * 0.3, -1.0, 1.0)

func hold_thr(target: float) -> float:
	return clampf((target - v.speed) * 0.5, 0.0, 1.0)

func heading_raw() -> float:
	return VehicleTelemetry.heading_raw(v, fwd)

func live() -> bool:
	if aborted or not is_instance_valid(v):
		return false
	if floor_y > 0.0 and v.global_position.y < floor_y:
		aborted = true
		note = "below %.0f m in %s" % [floor_y, phase]
		return false
	return true

# -- one physics tick ------------------------------------------------------------------------------------------------
## The flying controls, raw pad values (roll + right, pitch + nose up, yaw + right), through the player's mapping.
func frame_fly(thr: float, brk: float, roll: float, pitch: float, yaw: float) -> void:
	fly = true
	v.mark_player_driven()
	if OS.get_environment("QC_OLD_AIR_WATER_1112") not in ["", "0"]:
		v.throttle = clampf(thr, 0.0, 1.0)
		v.brake = clampf(brk, 0.0, 1.0)
		v.steer = clampf(yaw, -1.0, 1.0)
		v.roll_in = air_stick(roll)
		v.pitch_in = -air_stick(pitch)
	else:
		# (phase 2) the player's mapping since the fit: VehicleDriver.air_map, the game's dead zone on every control
		var m: Array = VehicleDriver.air_map(thr, brk, Vector2(roll, -pitch), yaw)
		v.throttle = m[0]
		v.brake = m[1]
		v.roll_in = (m[2] as Vector2).x
		v.pitch_in = (m[2] as Vector2).y
		v.steer = m[3]
	v.handbrake = false
	if pose_drop and v.kind == "heli":
		# (round 2) the game's helicopter has no lift at the instant of the logger's pose and gets it back over ~0.8 s
		# (MEASURED in every helicopter row's first second: the load along the rotor axis 0.08 / 0.39 / 0.66 / 0.82 /
		# 0.93 / 1.0 at 0 / 0.15 / 0.3 / 0.45 / 0.6 / 0.75 s; it enters the next phase sinking 2 m/s with the height
		# hold's collective already up). The rig's own artifact, given to our rows too so both start a phase alike;
		# not a law of the model. QC_OLD_AW_RIG_1112B=1 or the helicopters' old switches: none (the rows as before).
		v.apply_central_force(Vector3.DOWN * v.mass * VehicleDynamics.G * 0.92 * exp(-pose_age / 0.27))
	var first := pose_drop and v.kind == "heli" and pose_age <= 0.0
	if pose_drop and v.kind == "heli":
		pose_age += 1.0 / HZ
	await tree.physics_frame
	if first:
		# (round 2) our own rig's artifact, found on the helicopter rows: the forces applied while the craft was held
		# (frozen) for the 2 s before the pose came out in the first step after it, 4.9 m/s upward at the start of
		# every helicopter row. The pose's velocity is set again after that step.
		v.linear_velocity = -origin.basis.z * pose_speed
		v.angular_velocity = Vector3.ZERO
	t += 1.0 / HZ
	_write(thr, brk, 0.0, roll, pitch, yaw)

## The driving controls (boats, the submersible), raw pad values through the cars' dead zones.
func frame_drive(thr: float, brk: float, lr: float) -> void:
	fly = false
	v.mark_player_driven()
	v.throttle = VehicleHandling.trigger_to_pedal(thr)
	v.brake = VehicleHandling.trigger_to_pedal(brk)
	v.steer = VehicleHandling.stick_to_steer(lr)
	v.handbrake = false
	if v.kind == "sub":
		# (the player's two buttons: VehicleDriver.sub_dive_input)
		v.dive_in = VehicleDriver.sub_dive_input(dive > 0.5, dive < -0.5)
		# (round 4: the stick's pitch through the player's mapping; the row's value is the game's, + = nose up)
		if VehicleDynamics.sub_pitch_on():
			v.pitch_in = VehicleDriver.sub_pitch_input(-sub_ud)
	await tree.physics_frame
	t += 1.0 / HZ
	_write(thr, brk, lr, 0.0, 0.0, 0.0)

func _write(thr: float, brk: float, lr: float, roll: float, pitch: float, yaw: float) -> void:
	if out == null:
		return
	var b := v.global_basis
	var p := v.global_position
	var vel := v.linear_velocity
	var f := -b.z
	var w := v.angular_velocity
	var la := b.inverse() * w
	var touch := ""
	var ws := 0.0
	var nd := 0
	for wh in v.wheels:
		touch += "1" if wh.get("contact", false) else "0"
		ws += float(wh.get("omega", 0.0)) * float(wh.get("radius", 0.0))
		nd += 1
	var floating := v.kind in ["boat", "sub"]
	var wz := VehicleDynamics.water_height(v, p) if floating else NAN
	var wet := 0.0
	if floating:
		wet = clampf((wz - (p.y + v.hull_min.y)) / maxf(v.hull_max.y - v.hull_min.y, 0.1), 0.0, 1.0)
	var in_air := touch.find("1") < 0 and not (floating and wet > 0.0)
	out.store_line(",".join(PackedStringArray([
		"%.4f" % t, phase, "%.4f" % thr, "%.4f" % brk, "%.4f" % lr, "0" if sub_ud == 0.0 else "%.4f" % sub_ud, "%.4f" % roll, "%.4f" % pitch, "%.4f" % yaw,
		"%.4f" % p.x, "%.4f" % -p.z, "%.4f" % p.y, "%.4f" % rad_to_deg(atan2(-f.x, -f.z)), "%.4f" % pitch_deg(), "%.4f" % bank_deg(),
		"%.4f" % vel.length(), "%.4f" % vel.dot(f), "%.4f" % vel.y, "%.4f" % la.x, "%.4f" % -la.z, "%.4f" % la.y,
		"%.4f" % w.y, "%.4f" % -rad_to_deg(v.steer_angle), "1" if (touch != "" and touch.find("0") < 0) else "0",
		"1" if in_air else "0", touch, "%.1f" % v.body_health, "%.1f" % v.engine_health, "0" if v.gear_down else "4",
		"%.6f" % (1.0 / HZ), "0", "%.4f" % v.steer, "%.4f" % v.throttle, "%.4f" % v.brake, "0",
		"%.4f" % vel.x, "%.4f" % -vel.z, "%.6f" % f.x, "%.6f" % -f.z, "%.6f" % f.y, "%.6f" % b.y.x, "%.6f" % -b.y.z, "%.6f" % b.y.y,
		"%.4f" % v.throttle, "%.4f" % v.brake, "%.4f" % (ws / maxf(nd, 1)), "%.4f" % maxf(v.rev_frac, 0.2),
		str(0 if v.gear < 0 else v.gear + 1), "0",
		"%.4f" % w.x, "%.4f" % -w.z, "%.4f" % p.y, "%.4f" % v.rotor_spin, "1" if wet > 0.0 else "0", "%.4f" % wet,
		"" if is_nan(wz) else "%.4f" % wz, "" if is_nan(wz) else "%.4f" % wz,
		"%.4f" % (v.throttle if fly else 0.0), "%.4f" % (v.brake if fly else 0.0), "%.4f" % v.roll_in, "%.4f" % -v.pitch_in,
		"%.4f" % maxf(-v.steer, 0.0) if fly else "0", "%.4f" % maxf(v.steer, 0.0) if fly else "0", "%.4f" % dive, "1" if fly else "0"])))

## Flying controls' values [throttle up, throttle down, roll, pitch (+ nose up), yaw] from `inputs` (a Callable of the
## phase's time) for `seconds`, through the pad's dead zone (the logger's Fly).
func fly_for(ph: String, seconds: float, inputs: Callable) -> void:
	phase = ph
	var t0 := t
	while t - t0 < seconds and live():
		var a: Array = inputs.call(t - t0)
		await frame_fly(raw_of(float(a[0])), raw_of(float(a[1])), raw_of(float(a[2])), raw_of(float(a[3])), raw_of(float(a[4])))

## Raw driving values [throttle, brake, steer] for `seconds` (the logger's Hold).
func drive_for(ph: String, seconds: float, inputs: Callable) -> void:
	phase = ph
	var t0 := t
	while t - t0 < seconds and live():
		var a: Array = inputs.call(t - t0)
		await frame_drive(float(a[0]), float(a[1]), float(a[2]))

## The craft level at the row's pose, at rest in rotation, forward at `speed`; gear: 1 raised, 0 lowered, -1 as it is
## (the logger's AirPose).
func air_pose(speed: float, gear: int) -> void:
	v.rider = true
	v.rotor_spin = 1.0
	if gear >= 0 and v.kind == "plane" and v.retractable_gear():
		v.gear_down = gear == 0
	v.wait_for_ground = false
	v.freeze = false
	v.global_transform = origin
	v.linear_velocity = -origin.basis.z * speed
	v.angular_velocity = Vector3.ZERO
	v.air = {"air_t": 100.0}   # (long airborne: the cruise form lift, as VehicleTelemetry.plane_rates)
	pose_age = 0.0
	pose_speed = speed
	pose_drop = true
	for key in ["QC_OLD_AW_RIG_1112B", "QC_OLD_AIR_WATER_1112", "QC_OLD_HELI_1112"]:
		if OS.get_environment(key) not in ["", "0"]:
			pose_drop = false
	v.pitch_in = 0.0
	v.roll_in = 0.0
	v.steer = 0.0

func _zero5(_x: float) -> Array:
	return [0.0, 0.0, 0.0, 0.0, 0.0]

func _zero3(_x: float) -> Array:
	return [0.0, 0.0, 0.0]

func _run_up_drive(target: float, max_s: float) -> bool:
	phase = "runup"
	var t0 := t
	while t - t0 < max_s and live():
		await frame_drive(1.0, 0.0, heading_raw())
		if v.speed >= target - 0.3:
			return true
	return false

## Runs `test` ("psteps:40", ...). The vehicle is already placed (air rows: anywhere; `origin` is the air pose).
## Returns false for an unknown test.
func run(test: String) -> bool:
	var a := test.split(":")
	var a1 := float(a[1]) if a.size() > 1 else NAN
	var a2 := float(a[2]) if a.size() > 2 else NAN
	var y0 := origin.origin.y
	floor_y = FLOOR_Y if a[0] in AIR_TESTS else 0.0
	fwd = -origin.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var level := func(_x: float) -> Array: return [0.0, 0.0, ap_roll(0.0), ap_pitch_alt(y0, 0.7), 0.0]
	var hover := func(_x: float) -> Array: return [0.0, 0.0, ap_roll(0.0), ap_pitch_att(0.0), 0.0]
	match a[0]:
		"psteps":
			var sp := 60.0 if is_nan(a1) else a1
			var c := 1.0 if is_nan(a2) else a2
			for ax in ["roll", "pitch", "yaw"]:
				if not live():
					break
				air_pose(sp, 1)
				await fly_for("settle", 1.0, func(_x: float) -> Array: return [hold_thr(sp), 0.0, ap_roll(0.0), ap_pitch_alt(y0, 0.7), 0.0])
				await fly_for(ax, 2.0, func(_x: float) -> Array: return [hold_thr(sp), 0.0, c if ax == "roll" else 0.0,
					c if ax == "pitch" else 0.0, c if ax == "yaw" else 0.0])
				await fly_for(ax + "_rel", 2.5, func(_x: float) -> Array: return [hold_thr(sp), 0.0, 0.0, 0.0, 0.0])
			if live():
				air_pose(sp, 1)
				await fly_for("hands_off", 3.0, _zero5)
		"pthrottle":
			var sp := 50.0 if is_nan(a1) else a1
			air_pose(sp, 1)
			await fly_for("settle", 1.0, func(_x: float) -> Array: return [hold_thr(sp), 0.0, ap_roll(0.0), ap_pitch_alt(y0, 0.7), 0.0])
			await fly_for("neutral", 6.0, level)
			await fly_for("full", 22.0, func(_x: float) -> Array: return [1.0, 0.0, ap_roll(0.0), ap_pitch_alt(y0, 0.7), 0.0])
			await fly_for("neutral2", 8.0, level)
			await fly_for("down", 8.0, func(_x: float) -> Array: return [0.0, 1.0, ap_roll(0.0), ap_pitch_alt(y0, 0.7), 0.0])
		"pturn":
			var sp := 50.0 if is_nan(a1) else a1
			var bank := 45.0 if is_nan(a2) else a2
			air_pose(sp, 1)
			await fly_for("settle", 1.0, func(_x: float) -> Array: return [hold_thr(sp), 0.0, ap_roll(0.0), ap_pitch_alt(y0, 0.7), 0.0])
			await fly_for("turn", 12.0, func(_x: float) -> Array: return [hold_thr(sp), 0.0, ap_roll(bank), ap_pitch_alt(y0, 1.0), 0.0])
		"pstall":
			var sp := 50.0 if is_nan(a1) else a1
			air_pose(sp, 1)
			await fly_for("settle", 1.0, func(_x: float) -> Array: return [hold_thr(sp), 0.0, ap_roll(0.0), ap_pitch_alt(y0, 0.7), 0.0])
			await fly_for("idle", 18.0, func(_x: float) -> Array: return [0.0, 1.0, ap_roll(0.0), ap_pitch_alt(y0, 1.0), 0.0])
			await fly_for("recover", 4.0, _zero5)
		"pgear":
			var sp := 50.0 if is_nan(a1) else a1
			var fixed := func(_x: float) -> Array: return [0.6, 0.0, ap_roll(0.0), ap_pitch_alt(y0, 0.7), 0.0]
			air_pose(sp, 1)
			await fly_for("settle", 1.0, fixed)
			await fly_for("gear_up", 5.0, fixed)
			if live() and v.retractable_gear():
				v.gear_down = true
			await fly_for("gear_down", 8.0, fixed)
			if live() and v.retractable_gear():
				v.gear_down = false
			await fly_for("gear_up2", 6.0, fixed)
		"ptakeoff":
			var v_rot := 0.0 if is_nan(a1) else a1
			var pull := 0.5 if is_nan(a2) else a2
			var att := float(a[3]) if a.size() > 3 else NAN
			await fly_for("spool", 1.0, _zero5)
			phase = "roll"
			var t0 := t
			var off := false
			var p0 := v.global_position
			while t - t0 < 45.0 and live() and not off:
				await frame_fly(1.0, 0.0, 0.0, raw_of(pull) if (v_rot > 0.0 and v.speed >= v_rot) else 0.0, raw_of(heading_raw()))
				off = not v.wheels.any(func(wh): return wh["contact"]) and v.global_position.y > p0.y + 3.0
				if not off and Vector2(v.global_position.x - p0.x, v.global_position.z - p0.z).length() > RUNWAY_M:
					aborted = true
					note = "still on the runway %.0f m along at %.1f m/s" % [RUNWAY_M, v.speed]
			if off:
				var climb := func(_x: float) -> Array: return [1.0, 0.0, ap_roll(0.0), 0.3 if is_nan(att) else ap_pitch_att(att), 0.0]
				await fly_for("climb", 6.0, climb)
				if live() and v.retractable_gear():
					v.gear_down = false
				await fly_for("climb_gear_up", 4.0, climb)
		"pground":
			var sp := 25.0 if is_nan(a1) else a1
			await fly_for("spool", 1.0, _zero5)
			phase = "runup"
			var t0 := t
			var ok := false
			var p0 := v.global_position
			while t - t0 < 30.0 and live() and Vector2(v.global_position.x - p0.x, v.global_position.z - p0.z).length() < 450.0:
				await frame_fly(1.0, 0.0, 0.0, 0.0, raw_of(heading_raw()))
				if v.speed >= sp - 0.3:
					ok = true
					break
			if not ok:
				note = "the run-up did not reach %.1f m/s (%.1f)" % [sp, v.speed]
				return true
			await fly_for("coast", 4.0, func(_x: float) -> Array: return [0.0, 0.0, 0.0, 0.0, heading_raw()])
			phase = "brake"
			t0 = t
			while v.speed > 0.5 and t - t0 < 20.0 and live():
				await frame_fly(0.0, 1.0, 0.0, 0.0, raw_of(heading_raw()))
			await fly_for("held", 2.0, func(_x: float) -> Array: return [0.0, 1.0, 0.0, 0.0, 0.0])
			await fly_for("rest", 0.5, _zero5)
		"hspinup":
			await fly_for("off", 1.0, _zero5)
			v.rider = true   # (the engine started: the rotor runs up with a pilot aboard)
			phase = "start"
			var t0 := t
			var up := false
			var yg := v.global_position.y
			while t - t0 < 30.0 and live() and not up:
				await frame_fly(1.0, 0.0, 0.0, 0.0, 0.0)
				up = v.global_position.y > yg + 1.5
			if up:
				await fly_for("climb", 5.0, func(_x: float) -> Array: return [1.0, 0.0, ap_roll(0.0), ap_pitch_att(0.0), 0.0])
				await fly_for("hover", 5.0, hover)
			else:
				note = "not off the ground in 30 s"
		"hcollective":
			air_pose(0.0, -1)
			await fly_for("settle", 1.5, hover)
			await fly_for("hover", 4.0, hover)
			await fly_for("up", 5.0, func(_x: float) -> Array: return [1.0, 0.0, ap_roll(0.0), ap_pitch_att(0.0), 0.0])
			await fly_for("up_rel", 5.0, hover)
			await fly_for("down", 4.0, func(_x: float) -> Array: return [0.0, 1.0, ap_roll(0.0), ap_pitch_att(0.0), 0.0])
			await fly_for("down_rel", 5.0, hover)
		"hcyclic":
			var c := 1.0 if is_nan(a1) else a1
			for ax in ["fwd", "right", "yaw"]:
				if not live():
					break
				air_pose(0.0, -1)
				await fly_for("settle", 1.5, hover)
				await fly_for(ax, 2.0, func(_x: float) -> Array: return [0.0, 0.0, c if ax == "right" else 0.0,
					-c if ax == "fwd" else 0.0, c if ax == "yaw" else 0.0])
				await fly_for(ax + "_rel", 4.0, _zero5)
		"hcruise":
			var c := 1.0 if is_nan(a1) else a1
			air_pose(0.0, -1)
			await fly_for("settle", 1.5, hover)
			var cruise := func(roll: float, pitch: float) -> Array:
				var k := ap_collective(y0)
				return [maxf(k, 0.0), maxf(-k, 0.0), roll, pitch, 0.0]
			await fly_for("fwd", 20.0, func(_x: float) -> Array: return cruise.call(ap_roll(0.0), -c))
			await fly_for("roll", 2.0, func(_x: float) -> Array: return cruise.call(1.0, -c))
			await fly_for("roll_rel", 3.0, func(_x: float) -> Array: return cruise.call(0.0, -c))
			await fly_for("rel", 8.0, func(_x: float) -> Array: return cruise.call(0.0, 0.0))
		"baccel":
			await drive_for("settle", 3.0, _zero3)
			await drive_for("accel", 20.0 if is_nan(a1) else a1, func(_x: float) -> Array: return [1.0, 0.0, heading_raw()])
			await drive_for("coast", 10.0, func(_x: float) -> Array: return [0.0, 0.0, heading_raw()])
			await drive_for("reverse", 8.0, func(_x: float) -> Array: return [0.0, 1.0, 0.0])
			await drive_for("rest", 4.0, _zero3)
		"bstep":
			var sp := 15.0 if is_nan(a1) else a1
			var s := raw_of(1.0 if is_nan(a2) else a2)
			await drive_for("settle", 2.0, _zero3)
			if not await _run_up_drive(sp, 25.0):
				note = "the run-up did not reach %.1f m/s (%.1f)" % [sp, v.speed]
				return true
			await drive_for("hold", 1.0, func(_x: float) -> Array: return [hold_thr(sp), 0.0, heading_raw()])
			await drive_for("step", 3.0, func(_x: float) -> Array: return [hold_thr(sp), 0.0, s])
			await drive_for("release", 3.0, func(_x: float) -> Array: return [hold_thr(sp), 0.0, 0.0])
		"bturn":
			var sp := 99.0 if is_nan(a1) else a1
			var s := raw_of(1.0 if is_nan(a2) else a2)
			await drive_for("settle", 2.0, _zero3)
			phase = "runup"
			var t0 := t
			while t - t0 < 12.0 and live() and v.speed < sp - 0.3:
				await frame_drive(1.0, 0.0, heading_raw())
			await drive_for("turn", 10.0, func(_x: float) -> Array: return [1.0 if sp >= 90.0 else hold_thr(sp), 0.0, s])
		"htilt":
			# (round e) the rotor's lift against tilt, collective and speed: a tilt step at a fixed collective, then a
			# collective step at that tilt (the logger's htilt)
			var deg := 30.0 if is_nan(a1) else a1
			var c1 := 0.5 if is_nan(a2) else a2
			var c2 := float(a[3]) if a.size() > 3 else c1
			air_pose(0.0, -1)
			await fly_for("settle", 1.5, hover)
			await fly_for("pre", 2.0, func(_x: float) -> Array: return [maxf(c1, 0.0), maxf(-c1, 0.0), ap_roll(0.0), ap_pitch_att(0.0), 0.0])
			await fly_for("tilt", 5.0, func(_x: float) -> Array: return [maxf(c1, 0.0), maxf(-c1, 0.0), ap_roll(0.0), ap_pitch_att(-deg), 0.0])
			await fly_for("cstep", 3.0, func(_x: float) -> Array: return [maxf(c2, 0.0), maxf(-c2, 0.0), ap_roll(0.0), ap_pitch_att(-deg), 0.0])
			await fly_for("rel", 3.0, _zero5)
		"spitch":
			# (round e) the submersible's stick pitch (the logger's spitch); since round 4 the stick's value goes to the
			# hull through the player's mapping (frame_drive)
			var c := raw_of(1.0 if is_nan(a1) else a1)
			var full := func(_x: float) -> Array: return [1.0, 0.0, 0.0]
			await drive_for("settle", 3.0, _zero3)
			sub_ud = c
			await drive_for("surf_p", 2.5, _zero3)
			sub_ud = 0.0
			await drive_for("surf_rel", 2.5, _zero3)
			dive = 1.0
			await drive_for("descend", 4.0, _zero3)
			dive = 0.0
			await drive_for("level", 3.0, _zero3)
			sub_ud = c
			await drive_for("hover_p", 4.0, _zero3)
			sub_ud = 0.0
			await drive_for("hover_p_rel", 4.0, _zero3)
			sub_ud = -c
			await drive_for("hover_m", 4.0, _zero3)
			sub_ud = 0.0
			await drive_for("hover_m_rel", 4.0, _zero3)
			await drive_for("fwd", 4.0, full)
			sub_ud = -c
			await drive_for("fwd_m", 3.0, full)
			sub_ud = 0.0
			await drive_for("fwd_rel", 3.0, full)
			sub_ud = c
			await drive_for("fwd_p", 3.0, full)
			sub_ud = 0.0
			await drive_for("fwd_rel2", 3.0, full)
			await drive_for("rest", 2.0, _zero3)
		"sdive":
			await drive_for("settle", 3.0, _zero3)
			dive = 1.0
			await drive_for("descend", 6.0, _zero3)
			dive = 0.0
			await drive_for("level", 4.0, _zero3)
			await drive_for("fwd", 8.0, func(_x: float) -> Array: return [1.0, 0.0, 0.0])
			dive = -1.0
			await drive_for("ascend", 8.0, _zero3)
			dive = 0.0
			await drive_for("rest", 2.0, _zero3)
		_:
			return false
	v.throttle = 0.0
	v.brake = 0.0
	v.steer = 0.0
	v.pitch_in = 0.0
	v.roll_in = 0.0
	v.dive_in = 0.0
	return true
