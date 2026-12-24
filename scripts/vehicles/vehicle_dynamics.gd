class_name VehicleDynamics
extends RefCounted
## Boats, submarines, helicopters and planes (roadmap step 4, non-road classes):
## forces from handling.meta's SubHandlingData, applied to the GtaVehicle
## rigid body each physics step. Cars and bikes keep the ray-cast wheel model;
## helicopters and planes keep it too for their landing gear (no wheel drive).
##
## Inputs reuse the vehicle's: throttle / brake (0..1), steer (-1..1, + right),
## plus pitch_in / roll_in (-1..1) for aircraft and dive_in (-1..1) for subs.
## Mappings (FITTED constants are marked; the data fields are in FORMATS.md,
## "Vehicles: boats, aircraft"):
##   boat   CBoatHandlingData: buoyancy over a sample grid of the hull box
##          (floats at fPercentSubmerged of its depth), vecMoveResistance /
##          vecTurnResistance water drag, propeller thrust fInitialDriveForce
##          x m g (only with the propeller submerged), rudder fRudderForce,
##          bow lift fProwRaiseMult.
##   sub    CSubmarineHandlingData: neutral buoyancy, dive speed fDiveSpeed,
##          fPitchMult / fYawMult turning, fMoveResXY / fMoveResZ, vTurnRes.
##   heli   CFlyingHandlingData: rotor lift along the body's up (hover at
##          neutral collective, climb / descend with throttle / brake by
##          fThrust), fPitchMult / fRollMult / fYawMult control torques,
##          fThrustVectoring, vecSpeedRes / vecTurnRes damping.
##   plane  CFlyingHandlingData: thrust fThrust x m g, lift fFormLiftMult +
##          fAttackLiftMult x angle of attack (x v^2), control torques x v^2,
##          fMoveRes / vecSpeedRes / vecTurnRes, fGearDownDragV.

const G := 9.81
## Water surface: the world's water_height_at(pos) if it has one, else sea level
## (GTA's ocean is at z 0; inland water.xml quads are the world's to answer).
const SEA_LEVEL := 0.0

## FITTED (no reference yet): drag scales of the handling data's resistances
const BOAT_MOVE_K := 0.004      # vecMoveResistance -> N / (kg m/s)
const BOAT_TURN_K := 0.8        # vecTurnResistance -> angular damping (1/s)
const BOAT_RUDDER_K := 0.06     # fRudderForce x speed (capped 15 m/s) -> yaw torque per kg m^2
const BOAT_PROW_K := 0.02       # fProwRaiseMult x speed -> pitch-up torque per kg m^2
## round 11-01 (QC_OLD_BOAT_R11=1: before): the keel's yaw damping (water_drag) and the rudder BOAT_RUDDER_K_R11
## (INFERRED targets at full rudder and speed: the Jetmax / Speeder ~60 deg/s, the Seashark ~55, the Marquis ~12)
const BOAT_SWEEP_K := 1.0
const BOAT_RUDDER_K_R11 := 0.08
const HELI_LIFT_K := 1.0        # fThrust x collective -> extra lift in g
const HELI_CTRL_K := 0.3        # control multipliers -> rad/s^2
const HELI_VDAMP := 1.2         # rotor damping of vertical speed (1/s): GTA helicopters hold altitude at neutral collective
const PLANE_LIFT_K := 80.0      # fFormLiftMult x v^2 -> lift / m (take-off ~35 m/s on the Cuban 800)
const PLANE_AOA_K := 20.0       # fAttackLiftMult x aoa x v^2 -> lift / m
const PLANE_CTRL_K := 1.0       # control multipliers x v^2 -> rad/s^2
const AIR_SPEED_RES_K := 0.02   # vecSpeedRes -> 1/s per axis
const AIR_TURN_RES_K := 1.5     # vecTurnRes -> 1/s
const HELI_FIRE_SPIN := 1.5     # rad/s2: a burning helicopter's spin (INFERRED, vehicles round 10-26)

static func kind_of(manifest: Dictionary) -> String:
	match str(manifest.get("type", "")):
		"VEHICLE_TYPE_BOAT", "VEHICLE_TYPE_AMPHIBIOUS_AUTOMOBILE":
			return "boat"
		"VEHICLE_TYPE_SUBMARINE", "VEHICLE_TYPE_SUBMARINECAR":
			return "sub"
		"VEHICLE_TYPE_HELI", "VEHICLE_TYPE_BLIMP":
			return "heli"
		"VEHICLE_TYPE_PLANE":
			return "plane"
		"VEHICLE_TYPE_TRAIN":
			return "train"
		"VEHICLE_TYPE_BIKE", "VEHICLE_TYPE_BICYCLE", "VEHICLE_TYPE_QUADBIKE":
			return "bike"
	return "car"

static func sub_of(hd: VehicleHandling, t: String) -> Dictionary:
	for s in hd.sub:
		if str(s.get("type", "")) == t:
			return s
	return {}

static func f(d: Dictionary, k: String, dflt: float) -> float:
	var x = d.get(k, dflt)
	return float(x) if typeof(x) in [TYPE_FLOAT, TYPE_INT] else dflt

static func v3(d: Dictionary, k: String, dflt: Vector3) -> Vector3:
	var a = d.get(k, null)
	if a is Array and a.size() >= 3:
		return Vector3(float(a[0]), float(a[1]), float(a[2]))
	return dflt

static func water_height(v: Node, at: Vector3) -> float:
	var h := water_quad_height(v, at)
	return SEA_LEVEL if is_nan(h) else h

## The water.xml quads' surface over `at` (QuestWorld.water_height_at), NAN where none covers it. The world node is
## cached (water round 10-27: water_height looked it up in the whole tree at every call, 12 points per boat per step).
static var _qw_cache: Node = null

static func water_quad_height(v: Node, at: Vector3) -> float:
	if _qw_cache == null or not is_instance_valid(_qw_cache):
		_qw_cache = v.get_tree().root.find_child("QuestWorld", true, false) if v.is_inside_tree() else null
		if _qw_cache == null or not _qw_cache.has_method("water_height_at"):
			_qw_cache = null
			return NAN
	return float(_qw_cache.water_height_at(at))

## Water round 10-27: a car or a bike in the water (not a boat, a sub or an amphibian). It floats at first
## (buoyancy() at fPercentSubmerged) while it fills, its buoyancy gone over CAR_FLOAT_S, so it sinks; the water's drag
## slows it (CAR_WATER_DRAG); its engine drowns once the engine bay (the front of the hull at mid height) is under
## the surface: no drive, no restart (the game's vehicle is undriveable after it). INFERRED rates
## (tools/gta5_capture/SwimCapture.cs records GET_ENTITY_SUBMERGED_LEVEL and the engine for a car driven off a pier).
const CAR_FLOAT_S := 6.0
const CAR_WATER_DRAG := 1.2   ## 1/s, linear and angular, at full submersion

static func swamped(v: GtaVehicle, dt: float) -> void:
	var c := v.global_position
	var wh := water_quad_height(v, c)
	if is_nan(wh) or c.y + v.hull_min.y > wh + 0.5:
		v.water_t = maxf(v.water_t - dt, 0.0)
		return
	var bottom := (v.global_transform * Vector3(0.0, v.hull_min.y, 0.0)).y
	if bottom >= wh:
		v.water_t = maxf(v.water_t - dt, 0.0)
		return
	v.water_t += dt
	var wet := buoyancy(v, dt, clampf(1.0 - v.water_t / CAR_FLOAT_S, 0.0, 1.0))
	var k := clampf(maxf(wet, (wh - bottom) / maxf(v.hull_max.y - v.hull_min.y, 0.5)), 0.0, 1.0)
	v.apply_central_force(-v.linear_velocity * v.mass * CAR_WATER_DRAG * k)
	v.apply_torque(-v.angular_velocity * v.inertia * CAR_WATER_DRAG * k)
	if not v.drowned:
		var eng := v.global_transform * Vector3(0.0, (v.hull_min.y + v.hull_max.y) * 0.5, v.hull_min.z * 0.6)
		if eng.y < wh:
			v.drowned = true
			print("[vehicle] %s: the engine drowned at %s" % [v.model_name, c])

## Buoyancy at sample points over the hull box: each point carries 1/n of the
## force that floats the vehicle at fPercentSubmerged of its depth, linear in
## its own submersion, and damped vertically. Returns the submerged fraction.
const BUOY_DEPTH_K := 0.25

static func _env_flag(key: String) -> bool:
	return OS.has_environment(key) and OS.get_environment(key) not in ["", "0"]

static func _buoy_k() -> float:
	return float(OS.get_environment("QC_BUOY_K")) if OS.has_environment("QC_BUOY_K") else BUOY_DEPTH_K

## The origin's height above the water at which buoyancy() holds the hull level at rest (the sample points
## submerged by fPercentSubmerged of the buoyant depth): a parked boat is placed there (TrafficPopulation).
static func float_origin_above_water(v: GtaVehicle) -> float:
	var mn: Vector3 = v.hull_min
	var mx: Vector3 = v.hull_max
	var top := v.hull_buoy_top if (not is_nan(v.hull_buoy_top) and v.hull_buoy_top > mn.y) else mx.y
	var bot := v.hull_buoy_bottom if (not is_nan(v.hull_buoy_bottom) and v.hull_buoy_bottom < top) else mn.y
	if _env_flag("QC_BUOY_BOX_BOTTOM"):
		bot = mn.y
	var depth := maxf((top - bot) * _buoy_k(), 0.1)
	var pct := clampf(v.hd_values_f("fPercentSubmerged", 50.0) / 100.0, 0.05, 1.0)
	return -bot - pct * depth

static func buoyancy(v: GtaVehicle, dt: float, scale := 1.0, lower := 0.0) -> float:
	var mn: Vector3 = v.hull_min
	var mx: Vector3 = v.hull_max
	var top := v.hull_buoy_top if (not is_nan(v.hull_buoy_top) and v.hull_buoy_top > mn.y) else mx.y
	# the buoyant hull's bottom: hull_buoy_bottom (2nd percentile), not the box's lowest
	# point. Until the vehicles round after the steering fit it was the box bottom,
	# which on the dinghy is the outboards' skegs (-0.73 m; 2nd percentile -0.29):
	# the hull floated wholly clear of the water, skegs and propellers in the air
	# (critic r20; the reference side frame shows the hull bottom at the waterline,
	# the skegs under it)
	var bot := v.hull_buoy_bottom if (not is_nan(v.hull_buoy_bottom) and v.hull_buoy_bottom < top) else mn.y
	if _env_flag("QC_BUOY_BOX_BOTTOM"):
		bot = mn.y
	# FITTED: the buoyant depth is BUOY_DEPTH_K of the hull's lower half (bottom to
	# the median height): the dinghy's origin sits 0.18 m above the water (was 0.57;
	# the keel bottom, 5th percentile: -0.14, sank it to the tubes' stripe)
	var depth := maxf((top - bot) * _buoy_k(), 0.1)
	var pct := clampf(v.hd_values_f("fPercentSubmerged", 50.0) / 100.0, 0.05, 1.0)
	# the sample grid: the hull box's size, centred on the centre of mass in plan
	# (the hull's buoyant volume is not modelled; GTA's boats float level at rest,
	# which a uniform box centred elsewhere would not)
	var cx := v.center_of_mass.x
	var cz := v.center_of_mass.z
	var hx := (mx.x - mn.x) * 0.5
	var hz := (mx.z - mn.z) * 0.5
	var pts: Array[Vector3] = []
	for ix in 3:
		for iz in 4:
			pts.append(Vector3(cx + lerpf(-hx, hx, (ix + 0.5) / 3.0), bot, cz + lerpf(-hz, hz, (iz + 0.5) / 4.0)))
	var full := v.mass * G / pct / float(pts.size()) * scale   # per point, fully submerged
	var xf := v.global_transform
	var sub_total := 0.0
	# headset round 11-02 (QC_OLD_BOAT_R1102=1: as before): a hull's buoyancy acts at the centre of mass's height in
	# its frame, not at the sample's own (the hull bottom). The samples measure how deep each column of the hull is;
	# their forces at the bottom gave a high centre of mass a lever that grows with the heel: the Marquis (fragment CG
	# 7.8 m up for its 19.7 m mast, vecCentreOfMassOffset -0.5) went over past ~12 deg of heel in a turn, while the
	# game's stays upright. Applied at the centre's height, the heel's restoring moment is the columns' difference
	# alone, whatever the mast (INFERRED: the game's boats keep upright with these centres of mass). Cars in the water
	# (swamped) keep the bottom: they tip and sink as before.
	var at_com := (v.kind in ["boat", "sub"] or v.amphibious()) and not _env_flag("QC_OLD_BOAT_R1102")
	for p in pts:
		var wp := xf * p
		if at_com:
			# the column's lowest end in the water: its bottom, or its top once the hull lies past its beam's end
			# (on its side, capsized: the hull still floats, and the righting below can bring it back)
			var wt := xf * Vector3(p.x, top, p.z)
			if wt.y < wp.y:
				wp = wt
		# (`lower`: the hull floats that much deeper, the water taken as lower by it; 0 for every craft but the one the
		# player sails or has sailed: `float_lower`)
		var wh := water_height(v, wp) - lower
		var s := clampf((wh - wp.y) / depth, 0.0, 1.0)
		if s <= 0.0:
			continue
		sub_total += s / float(pts.size())
		var pv := v.linear_velocity + v.angular_velocity.cross(wp - (xf * v.center_of_mass))
		var fz := full * s - v.mass / float(pts.size()) * pv.y * 2.0 * s   # FITTED damping 2 /s
		var fp := (xf * Vector3(p.x, v.center_of_mass.y, p.z)) if at_com else wp
		v.apply_force(Vector3.UP * fz, fp - v.global_position)
	return sub_total

## Water drag in the vehicle's axes (x side, y forward, z vertical in GTA terms).
static func water_drag(v: GtaVehicle, move_res: Vector3, turn_res: Vector3, wet: float, yaw := true) -> void:
	if wet <= 0.0:
		return
	var b := v.global_basis
	var lv := b.inverse() * v.linear_velocity           # Godot local: x right, y up, -z forward
	# vecMoveResistance read as (forward, side, vertical) (INFERRED: the dinghy's
	# 8.5 / 400 / 100 only gives a keel and a plausible top speed this way)
	var res := Vector3(move_res.y, move_res.z, move_res.x) * BOAT_MOVE_K * wet
	var fl := Vector3(-lv.x * res.x, -lv.y * res.y, -lv.z * res.z) * v.mass
	v.apply_central_force(b * fl)
	var la := b.inverse() * v.angular_velocity
	var tr := Vector3(turn_res.x, turn_res.z, turn_res.y) * BOAT_TURN_K * wet   # pitch, yaw, roll
	if not _env_flag("QC_OLD_BOAT_R11"):
		# (round 11-01) the hull's side resistance against its own yaw: turning, every part of the hull moves sideways
		# through the water (rate x its distance from the centre), so the keel's drag (vecMoveResistance's side term,
		# res.x) damps the yaw too, about as much as it damps the side slip for a hull-length box (INFERRED geometry
		# factor BOAT_SWEEP_K). Before, only vecTurnResistance's yaw term damped it (0.02-0.08: the speedboats spun
		# at 125-154 deg/s on full rudder, the Marquis at 101 deg/s at 7 m/s)
		tr.y += res.x * BOAT_SWEEP_K
	if not yaw:
		tr.y = 0.0   # (the fitted boats: the yaw is VehicleDynamics._boat_fit's)
	v.apply_torque(b * (-la * tr * v.inertia))

## Headset round 11-02: a boat on its side or upside down in the water rights itself, as the game's do (seen in play:
## a capsized boat rolls back upright). Below BOAT_RIGHT_FROM (the up axis' cosine: past 60 deg of heel) a torque
## about the axis that brings its up axis to the world's, BOAT_RIGHT_K rad/s^2 at fully capsized (scaled by the
## heel past 60 deg), with BOAT_RIGHT_DAMP on that axis' rate so it settles instead of rolling over. INFERRED rates.
const BOAT_RIGHT_FROM := 0.5
const BOAT_RIGHT_K := 3.0
const BOAT_RIGHT_DAMP := 1.5

static func right_up(v: GtaVehicle, wet: float) -> void:
	if wet <= 0.0 or _env_flag("QC_OLD_BOAT_R1102"):
		return
	var up := v.global_basis.y
	var c := up.dot(Vector3.UP)
	if c > BOAT_RIGHT_FROM:
		return
	var ax := up.cross(Vector3.UP)
	if ax.length() < 1e-3:
		ax = -v.global_basis.z   # exactly upside down: about the hull's length
	ax = ax.normalized()
	var k := clampf((BOAT_RIGHT_FROM - c) / (BOAT_RIGHT_FROM + 1.0), 0.0, 1.0)
	var i_roll := (v.inertia.x + v.inertia.z) * 0.5
	var rate := v.angular_velocity.dot(ax)
	v.apply_torque(ax * (BOAT_RIGHT_K * k - rate * BOAT_RIGHT_DAMP) * i_roll * minf(wet * 3.0, 1.0))

## Boats round 2 (11-05): the astern drive's fade with speed, as the cars' reverse gear (GtaVehicle._drive_force: the
## first gear's ratio, its top speed half that gear's redline, through VehicleHandling.torque_curve). A boat's
## handling has one gear (nInitialDriveGears 1), whose 0.9 ratio would put astern at 0.55 x its top speed; the game's
## reverse ratio is the cars' first-gear one (FIRST_RATIO 3.33), so astern tops out at fInitialDriveMaxFlatVel x 1.2 /
## 3.6 / 3.33 / 2: Jetmax 6.8 m/s, Seashark 6.5, Dinghy 6.3, Squalo 5.5, Marquis 1.5. Before, the brake's thrust had no
## fade and the hull's drag alone held it: 24-31 m/s astern at full brake. Going ahead, the brake keeps its full
## thrust (it brakes). QC_OLD_BOAT_REVERSE=1: no fade (as before).
const BOAT_REVERSE_HALF := 0.5

static func reverse_top(v: GtaVehicle) -> float:
	return v.hd_values_f("fInitialDriveMaxFlatVel", 100.0) / 3.6 * 1.2 / VehicleHandling.FIRST_RATIO * BOAT_REVERSE_HALF

static func reverse_fade(v: GtaVehicle, sp_fwd: float) -> float:
	if _env_flag("QC_OLD_BOAT_REVERSE") or sp_fwd >= 0.0:
		return 1.0
	return VehicleHandling.torque_curve(clampf(-sp_fwd / maxf(reverse_top(v), 0.1), 0.0, 1.2))

static func boat(v: GtaVehicle, dt: float) -> void:
	if fit_on(v, "BOAT") and not v.amphibious():
		_boat_fit(v, dt)
		return
	var bd := sub_of(v.hd, "CBoatHandlingData")
	# (float_lower / _left_rest: nothing for a boat the player has never sailed; one he has left keeps the game's
	# float line and rest attitude, FORMATS "Flying and boating fit, round 3")
	var wet := buoyancy(v, dt, 1.0, float_lower(v, dt, false))
	water_drag(v, v3(bd, "vecMoveResistance", Vector3(8, 400, 100)), v3(bd, "vecTurnResistance", Vector3(2, 1, 0.1)), minf(wet * 3.0, 1.0))
	right_up(v, wet)
	_left_rest(v, bd, dt, wet)
	if wet <= 0.0:
		return
	var b := v.global_basis
	var fwd := -b.z
	# propeller at the stern (the hull's rear, at its bottom): thrust when submerged
	# the propeller / impeller under the stern: wet test there; the thrust acts along
	# the hull through the centre of mass (a thrust line at the keel pitched the
	# bow up, then over)
	var prop := v.global_transform * Vector3(0.0, v.hull_min.y, v.hull_max.z)
	var prop_wet := water_height(v, prop) > prop.y
	var thrust_at := v.global_transform * Vector3(v.center_of_mass.x, v.center_of_mass.y, v.hull_max.z)
	# thrust fades to nothing at the top speed (fInitialDriveMaxFlatVel, km/h, x 1.2 as
	# the cars' redline: VehicleHandling), so the hull's light forward drag cannot run away
	var vtop := v.hd_values_f("fInitialDriveMaxFlatVel", 100.0) / 3.6 * 1.2
	var sp0 := v.linear_velocity.dot(fwd)
	var drive := (v.throttle * clampf(1.0 - sp0 / vtop, 0.0, 1.0) - v.brake * 0.5 * reverse_fade(v, sp0)) * v.hd_values_f("fInitialDriveForce", 10.0) * v.mass * G * 0.1 * power(v)
	if prop_wet:
		v.apply_force(fwd * drive, thrust_at - v.global_position)
	var sp := v.linear_velocity.dot(fwd)
	var rudder := f(bd, "fRudderForce", 0.5)
	v.apply_torque(b.y * (-v.steer) * rudder * (BOAT_RUDDER_K if _env_flag("QC_OLD_BOAT_R11") else BOAT_RUDDER_K_R11) * clampf(absf(sp) + absf(drive) / v.mass, 0.0, 15.0) * v.inertia.y * signf(sp + 0.01))
	v.apply_torque(b.x * f(bd, "fProwRaiseMult", 0.5) * BOAT_PROW_K * clampf(sp, 0.0, 40.0) * v.inertia.x)

static func sub(v: GtaVehicle, dt: float) -> void:
	if fit_on(v, "SUB"):
		_sub_fit(v, dt)
		return
	var sd := sub_of(v.hd, "CSubmarineHandlingData")
	# floats at the surface (fPercentSubmerged); fully under water it is
	# neutrally buoyant, diving / surfacing by input (fDiveSpeed)
	var wet := buoyancy(v, dt, 1.0, float_lower(v, dt, false))
	var b := v.global_basis
	if wet <= 0.0:
		return
	var pct := clampf(v.hd_values_f("fPercentSubmerged", 75.0) / 100.0, 0.05, 1.0)
	# ballast: diving (or staying under) cancels the surface buoyancy's excess, so the
	# hull is neutral and the dive input moves it; surfacing input lets it rise
	if v.dive_in > 0.0 or (wet > 0.95 and v.dive_in >= 0.0):
		v.apply_central_force(Vector3.DOWN * v.mass * G * (1.0 / pct - 1.0) * wet)
	v.apply_central_force(Vector3.DOWN * v.dive_in * f(sd, "fDiveSpeed", 0.1) * v.mass * G * 3.0)
	var res := Vector3(f(sd, "fMoveResXY", 40.0), f(sd, "fMoveResZ", 80.0), f(sd, "fMoveResXY", 40.0)) * 0.01
	var lv := b.inverse() * v.linear_velocity
	v.apply_central_force(b * (-lv * res * v.mass))
	var fwd := -b.z
	var vtop := v.hd_values_f("fInitialDriveMaxFlatVel", 60.0) / 3.6 * 1.2
	var sp0 := v.linear_velocity.dot(fwd)
	v.apply_central_force(fwd * (v.throttle * clampf(1.0 - sp0 / vtop, 0.0, 1.0) - v.brake * 0.5 * reverse_fade(v, sp0)) * v.hd_values_f("fInitialDriveForce", 8.0) * v.mass * 0.1 * power(v))
	v.apply_torque(b.y * (-v.steer) * f(sd, "fYawMult", 1.0) * v.inertia.y * 0.6)
	var tr := v3(sd, "vTurnRes", Vector3(3, 0.4, 0.3))
	var la := b.inverse() * v.angular_velocity
	v.apply_torque(b * (-la * Vector3(tr.x, tr.z, tr.y) * v.inertia))

# -- Boats fitted (11-12) ---------------------------------------------------------------------------------------------------
## The player's boat against the real game's rows (baccel, bstep, bturn; the Seashark, Jetmax, Dinghy and Marquis; FORMATS
## "Flying and boating fit (11-12)", section 11). QC_OLD_BOAT_1112=1: the model above (which every boat a ped or a script
## sails keeps, and the amphibious cars). The game's rows ran in 1.2-4.6 m of swell (round b's `calm` did not flatten
## it), so only what the rows' MEANS carry is fitted: speeds and yaw rates. The bow's rise, the roll into a turn and the
## trim against speed wait for rows on sheltered water (bar/air_water_telemetry_rows_c.csv). FITTED over the four:
##   ahead    the pedal reaches the propeller in BOAT_FIT_LAG s (5 m/s takes 0.8-1.2 s; ours took 0.3); under power the
##            hull gains BOAT_FIT_DRIVE x fInitialDriveForce m/s2 from rest, less BOAT_FIT_DRAG x fDragCoefficient x v^2:
##            top speeds 28 / 27 / 27 / 11 m/s (Jetmax / Seashark / Dinghy / Marquis; the game's 30-34 / 26-29 / 26.5 / 10)
##   let go   BOAT_FIT_COAST times that drag (the game's boats lose 5.5-9 m/s2 over the first 2 s from full speed, half
##            their speed in 1.3-2.5 s; ours 0.2-1.3 m/s2)
##   astern   BOAT_FIT_REVERSE of the drive, to reverse_top() (boats round 2; the game's 6.4-9.6 m/s, the Marquis 0.9)
##   rudder   a yaw rate, BOAT_FIT_YAW / vecMoveResistance's side term rad/s at full rudder (42 / 29 / 19 / 12 deg/s for
##            300 / 400 / 500 / 1000: the keel's grip sets the turn, fRudderForce does not: the Jetmax has the most rudder
##            and turns the least), x speed / BOAT_FIT_YAW_V below it (the Marquis: 4.4 deg/s at 2.5 m/s), x rudder^1.4
##            (the Jetmax's half rudder: 0.37 of its full; one row); reached in BOAT_FIT_YAW_T s, let go in _T_OFF
##   lean     into the turn, about 0.45 degrees for each deg/s of yaw (the two rounds agree in the mean: Seashark
##            19-28 degrees at 44-58 deg/s, Jetmax 7-15 at 19-22, Dinghy 5-9 at 27-37): a spring of BOAT_FIT_LEAN_W
##            rad/s on the roll toward BOAT_FIT_LEAN x the yaw rate, against the hull's own righting (which takes
##            about a quarter of it back)
const BOAT_FIT_LAG := 0.5
const BOAT_FIT_DRIVE := 0.65
const BOAT_FIT_DRAG := 0.002
const BOAT_FIT_COAST := 1.8
const BOAT_FIT_REVERSE := 0.2
const BOAT_FIT_YAW := 200.7
const BOAT_FIT_YAW_V := 5.0
const BOAT_FIT_YAW_POW := 1.4
const BOAT_FIT_YAW_T := 0.35
const BOAT_FIT_YAW_T_OFF := 0.25
const BOAT_FIT_LEAN := 0.6
const BOAT_FIT_LEAN_W := 12.0

## A boat's top speed under power, m/s, from fInitialDriveForce and fDragCoefficient.
static func boat_top_fit(drive_force: float, drag_coeff: float) -> float:
	return sqrt(BOAT_FIT_DRIVE * maxf(drive_force, 0.01) / (BOAT_FIT_DRAG * maxf(drag_coeff, 0.1)))

## The yaw rate (rad/s, + = to the right) full or part rudder asks for at the speed `sp` along the hull.
static func boat_yaw_fit(steer: float, sp: float, side_res: float) -> float:
	return stick_pow(steer, BOAT_FIT_YAW_POW) * BOAT_FIT_YAW / maxf(side_res, 50.0) * clampf(sp / BOAT_FIT_YAW_V, -1.0, 1.0)

# -- Boats fitted, round 2 (11-12, the calm rows) -------------------------------------------------------------------------
## The player's boat against the game's rows on FLAT water (FORMATS "Flying and boating fit, round 2": round b's `calm`
## option did flatten the sea, 12-16 s into each row; its `baccel` rows from there on and its full-throttle circles are
## calm and repeat within 0.1 m/s). QC_OLD_BOAT_1112B=1: the first round's fit below (`_boat_fit_r1`).
##   ahead    thrust BOAT2_DRIVE x fInitialDriveForce m/s2, reaching the propeller in BOAT2_LAG s and gone at once when
##            the pedal is let go; ONE drag under power and coasting, BOAT2_DRAG x fDragCoefficient x v^2 + BOAT2_DRAG_LIN
##            x v (the first round's "1.8 times the drag when let go" was the lag it gave the release)
##   astern   BOAT2_REVERSE of the thrust, fading linearly to nothing at BOAT2_REVERSE_TOP x fInitialDriveMaxFlatVel
##   sideways BOAT2_SIDE x speed x side speed (the same for the four hulls: slip 20 / 9 / 12 / 7 degrees)
##   rudder   the tightest circle is BOAT2_RADIUS x vecMoveResistance's side term metres (yaw rate = speed / radius),
##            up to a highest rate (`boat_yaw_cap_fit`) which the first BOAT2_KICK_T s of a turn go BOAT2_KICK beyond;
##            a turn costs BOAT2_TURN_DRAG x the yaw rate m/s2
##   trim     the hull's pitch closes on fLowLodAngOffset (the rest attitude) + `boat_trim_fit`; its lean into a turn on
##            BOAT2_LEAN x the yaw rate (x BOAT2_LEAN_TUBES on an inflatable). No lift at speed is added: the bow's rise
##            about the centre of mass already lifts the origin 0.2-0.4 m (the game's 0.11-0.25)
const BOAT2_DRIVE := 1.163
const BOAT2_DRAG := 0.0032
const BOAT2_DRAG_LIN := 0.14
const BOAT2_LAG := 1.26
const BOAT2_LAG_OFF := 0.05
const BOAT2_REVERSE := 0.392
const BOAT2_REVERSE_TOP := 0.227
const BOAT2_SIDE := 0.27
const BOAT2_SIDE_MIN := 0.3
const BOAT2_RADIUS := 0.0327
const BOAT2_YAW_POW := 1.6
const BOAT2_YAW_T := 0.25
const BOAT2_YAW_T_OFF := 0.12
const BOAT2_KICK := 0.6
const BOAT2_KICK_T := 0.4
const BOAT2_TURN_DRAG := 7.0
const BOAT2_TRIM_W := 6.0
const BOAT2_TRIM_I := 2.0
const BOAT2_LEAN := 0.40
const BOAT2_LEAN_TUBES := 0.6

## The acceleration along the hull, m/s2: `drive` the pedal as the propeller has it (-1 astern .. 1 ahead), `v` the
## speed along the hull, the three handling values.
static func boat_drive_fit(drive: float, v: float, drive_force: float, drag_coeff: float, max_flat_vel: float) -> float:
	var d := clampf(drive, -1.0, 1.0)
	var astern := BOAT2_DRIVE * BOAT2_REVERSE * drive_force
	# (going astern the drag is the linear one that leaves the astern thrust nothing at its top speed)
	var acc := -BOAT2_DRAG * maxf(drag_coeff, 0.1) * v * v - BOAT2_DRAG_LIN * v if v >= 0.0 \
		else -astern / maxf(BOAT2_REVERSE_TOP * max_flat_vel / 3.6, 0.1) * v
	if d > 0.0:
		acc += d * BOAT2_DRIVE * drive_force
	elif d < 0.0:
		acc += d * astern
	return acc

## A boat's top speed, m/s: where the thrust meets the drag.
static func boat_top_fit2(drive_force: float, drag_coeff: float) -> float:
	var c := BOAT2_DRAG * maxf(drag_coeff, 0.1)
	return (-BOAT2_DRAG_LIN + sqrt(BOAT2_DRAG_LIN * BOAT2_DRAG_LIN + 4.0 * c * BOAT2_DRIVE * maxf(drive_force, 0.01))) / (2.0 * c)

## The highest yaw rate of a hull, rad/s, from vecMoveResistance's side term (FITTED on three: Seashark 300: 66 deg/s
## and not yet at it, Dinghy 400: 40, Jetmax 500: 20.5; beyond 500 the rate x the term is kept: the Marquis's 1000 gives
## 10, which its 9.3 deg/s at 5 m/s does not reach).
static func boat_yaw_cap_fit(side_res: float) -> float:
	var s := maxf(side_res, 100.0)
	return deg_to_rad(20.5 + 0.2275 * (500.0 - s) if s <= 500.0 else 20.5 * 500.0 / s)

## The yaw rate (rad/s, + = to the right) the rudder asks for at the speed `sp` along the hull; `kick` 1 at the start
## of a turn, fading to 0.
static func boat_yaw_fit2(steer: float, sp: float, side_res: float, kick: float) -> float:
	var cap := boat_yaw_cap_fit(side_res) * (1.0 + BOAT2_KICK * clampf(kick, 0.0, 1.0))
	return stick_pow(steer, BOAT2_YAW_POW) * clampf(sp / (BOAT2_RADIUS * maxf(side_res, 50.0)), -cap, cap)

## The bow's rise over the rest attitude, radians: the thrust lifts it (most on the hulls that plane hardest:
## fAquaplaneForce 35 on the Seashark, 3.6 on the Jetmax and the Dinghy, 0.02 on the Marquis; half of it is left at the
## top speed), and a propeller-driven hull under way rides ~3 degrees bow up (not the jet-driven Seashark:
## fImpellerForceMult 1). FITTED on the four; which field carries what is INFERRED.
static func boat_trim_fit(drive: float, sp: float, top: float, aquaplane: float, impeller: float) -> float:
	var d := clampf(drive, -1.0, 1.0)
	var tp := 3.3 * log(1.0 + maxf(aquaplane, 0.0)) + 0.5
	var r := clampf(sp / maxf(top, 0.1), 0.0, 1.0)
	var deg := tp * (d * (1.0 - 0.5 * r * r * r * r) if d > 0.0 else d * BOAT2_REVERSE)
	deg += 3.0 * (1.0 - clampf(impeller, 0.0, 1.0)) * clampf(sp / 8.0, 0.0, 1.0)
	return deg_to_rad(deg)

static func _boat_fit(v: GtaVehicle, dt: float) -> void:
	if _fit_flag("QC_OLD_BOAT_1112B"):
		_boat_fit_r1(v, dt)
		return
	if _fit_flag("QC_OLD_BOAT_1112C"):
		_boat_fit_r2(v, dt)
		return
	_boat_fit_r3(v, dt)

static func _boat_fit_r2(v: GtaVehicle, dt: float) -> void:
	var bd := sub_of(v.hd, "CBoatHandlingData")
	var wet := buoyancy(v, dt)
	var mr := v3(bd, "vecMoveResistance", Vector3(8, 400, 100))
	# (all of the water's forces from a sixth of the hull's depth in it: a planing hull rides high and keeps them)
	var k := minf(wet * 6.0, 1.0)
	# (the forward, side and yaw resistances are the fit's below; the vertical, pitch and roll ones stay)
	water_drag(v, Vector3(0.0, 0.0, mr.z), v3(bd, "vecTurnResistance", Vector3(2, 1, 0.1)), k, false)
	right_up(v, wet)
	if wet <= 0.0:
		return
	var b := v.global_basis
	var fwd := -b.z
	var lv := b.inverse() * v.linear_velocity           # x right, y up, -z forward
	var la := b.inverse() * v.angular_velocity          # x pitch (+ bow up), y yaw (+ left), z roll
	var sp := -lv.z
	var df := v.hd_values_f("fInitialDriveForce", 10.0)
	var dc := f(bd, "fDragCoefficient", 7.0)
	# the pedal at the propeller: slow to follow, gone at once when it is let go altogether (the game's boats hold 19 m/s for a second on a fifth of the pedal after a full-throttle run, and lose 13 m/s2 at once with none)
	var want := clampf(v.throttle - v.brake, -1.0, 1.0) * power(v)
	var d := float(v.air.get("drive", 0.0))
	d += (want - d) * minf(dt / (BOAT2_LAG_OFF if absf(want) < 0.02 else BOAT2_LAG), 1.0)
	v.air["drive"] = d
	var acc := boat_drive_fit(d, sp, df, dc, v.hd_values_f("fInitialDriveMaxFlatVel", 100.0))
	acc -= BOAT2_TURN_DRAG * absf(la.y) * clampf(sp * 0.5, -1.0, 1.0)
	var side := -(BOAT2_SIDE * absf(sp) + BOAT2_SIDE_MIN) * lv.x
	var fh := Vector3(fwd.x, 0.0, fwd.z).normalized()
	v.apply_central_force((fh * acc + b.x * side) * k * v.mass)
	# (along the heading, level: along the hull's own raised bow the thrust lifted the hull 0.2-0.3 m out of the water)
	# the rudder
	var steer := clampf(v.steer, -1.0, 1.0)
	var on := absf(steer) > 0.05
	var kick := float(v.air.get("kick", 1.0))
	kick += ((0.0 if on else 1.0) - kick) * minf(dt / (BOAT2_KICK_T if on else 1.0), 1.0)
	v.air["kick"] = kick
	v.apply_torque(b.y * (-boat_yaw_fit2(steer, sp, mr.y, kick) - la.y) / (BOAT2_YAW_T if on else BOAT2_YAW_T_OFF) * k * v.inertia.y)
	# trim and lean: springs on the attitude, each with a slow integral that takes up the hull's own righting
	var pitch := asin(clampf(fwd.y, -1.0, 1.0))
	var want_pitch := f(bd, "fLowLodAngOffset", 0.0) + boat_trim_fit(d, sp, boat_top_fit2(df, dc), f(bd, "fAquaplaneForce", 3.6), f(bd, "fImpellerForceMult", 0.2))
	var ti := clampf(float(v.air.get("trim_i", 0.0)) + (want_pitch - pitch) * BOAT2_TRIM_I * dt, -0.5, 0.5)
	v.air["trim_i"] = ti
	# (both about HORIZONTAL axes: the hull's righting comes from vertical forces and can only answer a horizontal
	# torque; about the hull's own tilted axes the part along the world's up went into the yaw: 25-70 % more yaw rate)
	var rh := fh.cross(Vector3.UP)
	v.apply_torque(rh * (BOAT2_TRIM_W * BOAT2_TRIM_W * (want_pitch + ti - pitch) - 2.0 * BOAT2_TRIM_W * v.angular_velocity.dot(rh)) * k * v.inertia.x)
	var bank := atan2(-b.x.y, b.y.y)                     # + = the right side down
	var lean := clampf(BOAT2_LEAN * (BOAT2_LEAN_TUBES if f(bd, "fDinghySphereBuoyConst", 0.0) > 0.0 else 1.0) * -la.y, -0.7, 0.7)
	var li := clampf(float(v.air.get("lean_i", 0.0)) + (lean - bank) * BOAT2_TRIM_I * dt, -0.5, 0.5)
	v.air["lean_i"] = li
	v.apply_torque(fh * (BOAT_FIT_LEAN_W * BOAT_FIT_LEAN_W * (lean + li - bank) - 2.0 * BOAT_FIT_LEAN_W * v.angular_velocity.dot(fh)) * k * v.inertia.z)

static func _boat_fit_r1(v: GtaVehicle, dt: float) -> void:
	var bd := sub_of(v.hd, "CBoatHandlingData")
	var wet := buoyancy(v, dt)
	var mr := v3(bd, "vecMoveResistance", Vector3(8, 400, 100))
	var k := minf(wet * 3.0, 1.0)
	# (the hull's own forward and yaw resistances are the fit's below; the side, vertical, pitch and roll ones stay)
	water_drag(v, Vector3(0.0, mr.y, mr.z), v3(bd, "vecTurnResistance", Vector3(2, 1, 0.1)), k, false)
	right_up(v, wet)
	if wet <= 0.0:
		return
	var b := v.global_basis
	var fwd := -b.z
	var sp := v.linear_velocity.dot(fwd)
	var df := v.hd_values_f("fInitialDriveForce", 10.0)
	var dc := f(bd, "fDragCoefficient", 7.0)
	var top := boat_top_fit(df, dc)
	var acc := hull_drive_fit(_drive_lag(v, dt, BOAT_FIT_LAG), sp, BOAT_FIT_DRIVE * df, top, BOAT_FIT_COAST * BOAT_FIT_DRAG * dc,
		BOAT_FIT_REVERSE, reverse_top(v) / top)
	v.apply_central_force(fwd * acc * k * v.mass)
	var la := b.inverse() * v.angular_velocity           # y: yaw, + = to the left
	var steer := clampf(v.steer, -1.0, 1.0)
	var t := BOAT_FIT_YAW_T if absf(steer) > 0.01 else BOAT_FIT_YAW_T_OFF
	v.apply_torque(b.y * (-boat_yaw_fit(steer, sp, mr.y) - la.y) / t * k * v.inertia.y)
	v.apply_torque(b.x * f(bd, "fProwRaiseMult", 0.5) * BOAT_PROW_K * clampf(sp, 0.0, 40.0) * v.inertia.x)
	var bank := atan2(-b.x.y, b.y.y)                     # + = the right side down
	var lean := clampf(BOAT_FIT_LEAN * -la.y, -0.7, 0.7)
	v.apply_torque(fwd * (BOAT_FIT_LEAN_W * BOAT_FIT_LEAN_W * (lean - bank) - 2.0 * BOAT_FIT_LEAN_W * -la.z) * k * v.inertia.z)

# -- Boats fitted, round 3 (11-12, round d: every row on flat water) --------------------------------------------------------
## The player's boat against round d (FORMATS "Flying and boating fit, round 3": 41 boat rows with the sea flat from the
## first frame: straight runs at held speeds, half-rudder steps, circles at 7, 15 m/s and full throttle).
## QC_OLD_BOAT_1112C=1: round 2's fit (`_boat_fit_r2`). What round d changed:
##   thrust   round 2's thrust and drag (`boat_drive_fit`: the coast-downs of round d give the same drag within the
##            hulls' spread) x the engine's state x how far the pedal is pressed up to BOAT3_GATE of its travel. The
##            state follows the pedal in BOAT2_LAG s BOTH ways and is not lost when the pedal is let go: thrust is gone
##            at once with the pedal and back at once with it (after a full-throttle run-up the game's boats hold their
##            speed on 0.13 of the pedal a tenth of a second after two frames of none; round 2 emptied the state)
##   turning  costs BOAT2_TURN_DRAG x min(BOAT3_TURN_DRAG_RUDDER x fRudderForce, 1) m/s2 for each rad/s
##   rudder   the tightest circle and the highest rate interpolated through the four hulls by vecMoveResistance's side
##            term (`boat_radius_fit3`, `boat_yaw_cap_fit3`); the rate falls BOAT3_CAP_FADE a m/s beyond BOAT3_CAP_V;
##            rudder^BOAT3_YAW_POW (half rudder gives 0.18-0.29 of full); the rate builds in BOAT3_YAW_T / fRudderForce
##            s and stops in BOAT3_YAW_T_OFF / fRudderForce (the Dinghy, 0.5: 0.44-0.65 s; the Jetmax, 1.8: 0.17-0.2)
##   trim     `boat_trim_fit3`: a propeller hull's bow-up attitude under way, the thrust's lift, the acceleration's
##   float    the hull rests at fLowLodDraughtOffset and fLowLodAngOffset (`float_lower`), eased in when the player
##            takes the helm and kept when he leaves
const BOAT3_LAG_TURN := 0.2
const BOAT3_GATE := 0.25
const BOAT3_YAW_POW := 2.2
const BOAT3_YAW_T := 0.28
const BOAT3_YAW_T_OFF := 0.13
const BOAT3_KICK := 0.3
const BOAT3_CAP_V := 19.0
const BOAT3_CAP_FADE := 0.03
## what a turn costs: round 2's BOAT2_TURN_DRAG x min(BOAT3_TURN_DRAG_RUDDER x fRudderForce, 1): the rudder that turns
## the hull faster also brakes it more (the Dinghy's 0.5 costs it a third of what the Jetmax's 1.8 and the Marquis's 1.5
## do, the Seashark's 1.0 three quarters). FITTED on the full-throttle circles' speeds (Seashark 10.9 m/s, Dinghy 22.7,
## Jetmax 23.8, Marquis 5.1); that this field carries it is INFERRED from the four
const BOAT3_TURN_DRAG_RUDDER := 0.74
## the slow integral that brings the heading's rate to the asked one (the hull's own pitch damping takes a share of a
## banked turn's rate: 15 % on the Seashark), /s; emptied in BOAT3_YAW_I_OFF s when the rudder is let go
const BOAT3_YAW_I := 3.0
const BOAT3_YAW_I_OFF := 0.1
const BOAT3_TRIM_WAY := 3.2
const BOAT3_TRIM_PEDAL := 1.45
const BOAT3_TRIM_ACC := 0.19
const BOAT3_TRIM_DEC := 0.35
## the bow's rise reaches a heavy hull late: BOAT3_TRIM_LAG x ((mass / 400 kg)^0.6 - 1) s
const BOAT3_TRIM_LAG := 0.45
## the hand-over of the float line: at least BOAT3_FLOAT_S seconds, at most BOAT3_FLOAT_RATE m/s
const BOAT3_FLOAT_S := 1.0
const BOAT3_FLOAT_RATE := 1.0
## the submersible's origin under the still water at rest, m (MEASURED: -1.61 on flat water, round d; no handling field
## carries it: CSubmarineHandlingData has no draught)
const SUB3_REST_DEPTH := 1.61

## The origin's height over the water at which the GAME's craft rests (NAN: not known for this craft).
static func float_rest_height(v: GtaVehicle) -> float:
	if v.kind == "sub":
		return -SUB3_REST_DEPTH
	return f(sub_of(v.hd, "CBoatHandlingData"), "fLowLodDraughtOffset", NAN)

## How much deeper than buoyancy()'s own line the hull floats, m: 0 for a craft the player has never sailed. `start`:
## the player sails it now (the fit is on): the hand-over begins. It runs to its end and stays whoever sails the craft
## afterwards, so a boat the player leaves keeps the game's float line (no second move when he steps off).
static func float_lower(v: GtaVehicle, dt: float, start: bool) -> float:
	if not start and not v.air.has("float_k"):
		return 0.0
	var target := float_origin_above_water(v) - float_rest_height(v)
	if is_nan(target):
		return 0.0
	# (buoyancy() floats the hull level about its centre of mass; at the rest attitude the origin, ahead of that
	# centre, stands higher by its lever x the angle: 3-4 cm on the Seashark, the Dinghy and the Marquis)
	if v.kind == "boat":
		target += v.center_of_mass.z * sin(f(sub_of(v.hd, "CBoatHandlingData"), "fLowLodAngOffset", 0.0))
	var k := float_step(float(v.air.get("float_k", 0.0)), target, dt)
	v.air["float_k"] = k
	return target * smoothstep(0.0, 1.0, k)

## The hand-over's progress (0..1) a step later for a float line `target` m away: BOAT3_FLOAT_S seconds, longer when the
## line is further than BOAT3_FLOAT_RATE x that (the submersible's 2.8 m take 2.8 s); eased at both ends by the caller.
static func float_step(k: float, target: float, dt: float) -> float:
	return minf(k + dt / maxf(BOAT3_FLOAT_S, absf(target) / BOAT3_FLOAT_RATE), 1.0)

## Whether round 3's float line applies to this craft once the player sails it (the old switches: no).
static func float_fit(v: GtaVehicle) -> bool:
	if v.kind not in ["boat", "sub"] or v.amphibious():
		return false
	var cls := "SUB" if v.kind == "sub" else "BOAT"
	return not (_fit_flag("QC_OLD_AIR_WATER_1112") or _fit_flag("QC_OLD_%s_1112" % cls) or _fit_flag("QC_OLD_%s_1112B" % cls)
		or _fit_flag("QC_OLD_%s_1112C" % cls))

## The hand-over's share so far (0..1, eased) for the rest attitude.
static func float_blend(v: GtaVehicle) -> float:
	return smoothstep(0.0, 1.0, float(v.air.get("float_k", 0.0)))

## The craft is at the game's float line already (the telemetry rows' start; a craft spawned for the player): returns
## the origin's height over the water to place it at.
static func float_settled(v: GtaVehicle) -> float:
	var h := float_rest_height(v)
	if is_nan(h):
		return float_origin_above_water(v)
	v.air["float_k"] = 1.0
	return h

## The pitch spring of the fitted boats: toward `want_pitch` about a HORIZONTAL axis, with the slow integral that takes
## up the hull's own righting.
static func _trim_spring(v: GtaVehicle, want_pitch: float, dt: float, k: float) -> void:
	var fwd := -v.global_basis.z
	var fh := Vector3(fwd.x, 0.0, fwd.z).normalized()
	var pitch := asin(clampf(fwd.y, -1.0, 1.0))
	var ti := clampf(float(v.air.get("trim_i", 0.0)) + (want_pitch - pitch) * BOAT2_TRIM_I * dt, -0.5, 0.5)
	v.air["trim_i"] = ti
	var rh := fh.cross(Vector3.UP)
	v.apply_torque(rh * (BOAT2_TRIM_W * BOAT2_TRIM_W * (want_pitch + ti - pitch) - 2.0 * BOAT2_TRIM_W * v.angular_velocity.dot(rh)) * k * v.inertia.x)

## A boat the player has sailed and left (the model before the fits sails it again): it keeps the rest attitude.
static func _left_rest(v: GtaVehicle, bd: Dictionary, dt: float, wet: float) -> void:
	if v.air.has("float_k"):
		_trim_spring(v, f(bd, "fLowLodAngOffset", 0.0) * float_blend(v), dt, minf(wet * 6.0, 1.0))

## The engine's state (-1 astern .. 1 ahead) a step later: it follows the pedal `want` in BOAT2_LAG s, through zero
## in BOAT3_LAG_TURN when the pedal changes sides.
static func boat_state_fit3(state: float, want: float, dt: float) -> float:
	return state + (clampf(want, -1.0, 1.0) - state) * minf(dt / (BOAT3_LAG_TURN if state * want < 0.0 else BOAT2_LAG), 1.0)

## The thrust (-1..1) of the engine's state on the pedal as it is now: none without the pedal, all of the state from
## BOAT3_GATE of the pedal's travel on.
static func boat_thrust_fit3(state: float, pedal: float) -> float:
	if state * pedal <= 0.0:
		return 0.0
	return state * clampf(absf(pedal) / BOAT3_GATE, 0.0, 1.0)

## The tightest circle's radius, m, from vecMoveResistance's side term: MEASURED on four hulls (Seashark 300: 8.2 m at
## 7 m/s; Dinghy 400: 13.6-15.8; Jetmax 500: 20.9; Marquis 1000: 23.5 at 2 m/s), a line through the first three and a
## second one on to the Marquis. That the side term carries it is INFERRED.
static func boat_radius_fit3(side_res: float) -> float:
	var s := maxf(side_res, 250.0)
	return 0.0635 * s - 10.85 if s <= 500.0 else 20.9 + 0.0052 * (s - 500.0)

## The highest yaw rate, rad/s, at the speed `sp`: 67 / 45 / 23 deg/s (the game's 66-67 / 44-45 / 23-23.4) and the
## Marquis's 10 (9.2), less beyond BOAT3_CAP_V (the Dinghy's 38.5 at 22.7 m/s, the Jetmax's 20.0 at 23.8).
static func boat_yaw_cap_fit3(side_res: float, sp: float) -> float:
	var s := maxf(side_res, 250.0)
	var cap := 23.0 + 0.22 * (500.0 - s) if s <= 500.0 else 23.0 * pow(500.0 / s, 1.2)
	return deg_to_rad(cap) * maxf(1.0 - BOAT3_CAP_FADE * maxf(absf(sp) - BOAT3_CAP_V, 0.0), 0.5)

static func boat_yaw_fit3(steer: float, sp: float, side_res: float, kick: float) -> float:
	var cap := boat_yaw_cap_fit3(side_res, sp) * (1.0 + BOAT3_KICK * clampf(kick, 0.0, 1.0))
	return stick_pow(steer, BOAT3_YAW_POW) * clampf(sp / boat_radius_fit3(side_res), -cap, cap)

## The bow's rise over the rest attitude, radians, round d (MEASURED on the four at held speeds, accelerating and
## coasting; which field carries what is INFERRED):
##   under way  a propeller-driven hull rides BOAT3_TRIM_WAY x (1 - fImpellerForceMult) degrees bow up from 2.2-3.5 m/s
##              on, pedal or none (coasting from 19 to 3.5 m/s: Jetmax +3.3 to +4.8, Dinghy +2.7 to +4.1, Marquis +2.1
##              to +2.9; all three back at rest below 2.4 m/s; the jet-driven Seashark has none). A hull that does not
##              plane (fAquaplaneForce under 1: the Marquis) gets there only at its top speed `top` (+0.1 at 2.3 m/s,
##              +1.5 at 4.9, +2.9 at 9.2)
##   thrust     + BOAT3_TRIM_PEDAL x ln(1 + fAquaplaneForce) x thrust^0.4 (held speeds: Seashark +2.0 / 2.9 / 3.1 /
##              3.4 at 4.4 / 9.1 / 13.8 / 18.6 m/s, +5.3 at its top; Jetmax +5.5 to +6.4)
##   gaining    + (BOAT3_TRIM_ACC x ln(1 + fAquaplaneForce) + 0.05) degrees for each m/s2 (Seashark +12.6 at 9 m/s2,
##              Jetmax +9.2 at 7.5); losing speed, BOAT3_TRIM_DEC x fImpellerForceMult for each m/s2 the other way
##              (the Seashark's bow -2 degrees coasting at 16 m/s; the propeller hulls' bows stay up)
##   astern     as round 2
## an inflatable (`tubes`) has 0.6 of the thrust's and the acceleration's terms.
static func boat_trim_fit3(thrust: float, acc: float, sp: float, aquaplane: float, impeller: float, tubes: bool, top := 0.0) -> float:
	var la := log(1.0 + maxf(aquaplane, 0.0))
	if thrust < 0.0:
		return deg_to_rad((3.3 * la + 0.5) * BOAT2_REVERSE * thrust)
	la *= BOAT2_LEAN_TUBES if tubes else 1.0
	var imp := clampf(impeller, 0.0, 1.0)
	var way := clampf(sp * 0.5, 0.0, 1.0)
	var under_way := smoothstep(2.2, 3.5, sp) if aquaplane >= 1.0 or top <= 3.5 else clampf((sp - 2.2) / (top - 2.2), 0.0, 1.0)
	return deg_to_rad(BOAT3_TRIM_WAY * (1.0 - imp) * under_way + BOAT3_TRIM_PEDAL * la * pow(clampf(thrust, 0.0, 1.0), 0.4)
		+ ((BOAT3_TRIM_ACC * la + 0.05) * maxf(acc, 0.0) + BOAT3_TRIM_DEC * imp * minf(acc, 0.0)) * way)

static func _boat_fit_r3(v: GtaVehicle, dt: float) -> void:
	var bd := sub_of(v.hd, "CBoatHandlingData")
	var wet := buoyancy(v, dt, 1.0, float_lower(v, dt, true))
	var mr := v3(bd, "vecMoveResistance", Vector3(8, 400, 100))
	var k := minf(wet * 6.0, 1.0)
	water_drag(v, Vector3(0.0, 0.0, mr.z), v3(bd, "vecTurnResistance", Vector3(2, 1, 0.1)), k, false)
	right_up(v, wet)
	if wet <= 0.0:
		return
	var b := v.global_basis
	var fwd := -b.z
	var lv := b.inverse() * v.linear_velocity           # x right, y up, -z forward
	var la := b.inverse() * v.angular_velocity          # x pitch (+ bow up), y yaw (+ left), z roll
	var sp := -lv.z
	var df := v.hd_values_f("fInitialDriveForce", 10.0)
	var dc := f(bd, "fDragCoefficient", 7.0)
	var tubes := f(bd, "fDinghySphereBuoyConst", 0.0) > 0.0
	var want := clampf(v.throttle - v.brake, -1.0, 1.0) * power(v)
	var d := boat_state_fit3(float(v.air.get("drive", 0.0)), want, dt)
	v.air["drive"] = d
	var thrust := boat_thrust_fit3(d, want)
	var acc := boat_drive_fit(thrust, sp, df, dc, v.hd_values_f("fInitialDriveMaxFlatVel", 100.0))
	var imp := clampf(f(bd, "fImpellerForceMult", 0.2), 0.0, 1.0)
	var rf := maxf(f(bd, "fRudderForce", 1.0), 0.3)
	acc -= BOAT2_TURN_DRAG * minf(BOAT3_TURN_DRAG_RUDDER * rf, 1.0) * absf(la.y) * clampf(sp * 0.5, -1.0, 1.0)
	var side := -(BOAT2_SIDE * absf(sp) + BOAT2_SIDE_MIN) * lv.x
	var fh := Vector3(fwd.x, 0.0, fwd.z).normalized()
	v.apply_central_force((fh * acc + b.x * side) * k * v.mass)
	# the rudder
	var steer := clampf(v.steer, -1.0, 1.0)
	var on := absf(steer) > 0.05
	var kick := float(v.air.get("kick", 1.0))
	kick += ((0.0 if on else 1.0) - kick) * minf(dt / (BOAT2_KICK_T if on else 1.0), 1.0)
	v.air["kick"] = kick
	var yt := clampf((BOAT3_YAW_T if on else BOAT3_YAW_T_OFF) / rf, 0.06, 0.7)
	# (the HEADING's rate, about the world's up, is what the law asks for: leaning 20 degrees into the turn the hull's own
	# yaw axis gave 6 % less of it, and the lean coming back fed the heading after the rudder was let go)
	var yaw_want := -boat_yaw_fit3(steer, sp, mr.y, 0.0)
	var yi := float(v.air.get("yaw_i", 0.0))
	# (not while the turn is still building, `kick` near 1: the integral would wind up on the build's own error and
	# throw the rate half as far again past the asked one)
	yi = clampf(yi + (yaw_want - v.angular_velocity.y) * BOAT3_YAW_I * (1.0 - kick) * (1.0 - kick) * dt, -0.4, 0.4) if on else yi * maxf(1.0 - dt / BOAT3_YAW_I_OFF, 0.0)
	v.air["yaw_i"] = yi
	v.apply_torque(b.y * (-boat_yaw_fit3(steer, sp, mr.y, kick) + yi - v.angular_velocity.y) / yt * k * v.inertia.y)
	# trim: the asked rise reaches a heavy hull late (the Seashark's 400 kg follow the spring alone; the Jetmax's and the
	# Dinghy's 2 t take 0.7 s more, the Marquis's 12 t three seconds: INFERRED from four hulls' run-ups)
	var rise := boat_trim_fit3(thrust, acc, sp, f(bd, "fAquaplaneForce", 3.6), imp, tubes, boat_top_fit2(df, dc))
	var tl := BOAT3_TRIM_LAG * (pow(maxf(v.mass, 100.0) / 400.0, 0.6) - 1.0)
	var tr := float(v.air.get("trim_t", 0.0))
	tr += (rise - tr) * (minf(dt / tl, 1.0) if tl > dt else 1.0)
	v.air["trim_t"] = tr
	_trim_spring(v, f(bd, "fLowLodAngOffset", 0.0) * float_blend(v) + tr, dt, k)
	var bank := atan2(-b.x.y, b.y.y)                     # + = the right side down
	var lean := clampf(BOAT2_LEAN * (BOAT2_LEAN_TUBES if tubes else 1.0) * -la.y, -0.7, 0.7)
	var li := clampf(float(v.air.get("lean_i", 0.0)) + (lean - bank) * BOAT2_TRIM_I * dt, -0.5, 0.5)
	v.air["lean_i"] = li
	v.apply_torque(fh * (BOAT_FIT_LEAN_W * BOAT_FIT_LEAN_W * (lean + li - bank) - 2.0 * BOAT_FIT_LEAN_W * v.angular_velocity.dot(fh)) * k * v.inertia.z)

# -- The submersible fitted (11-12) -----------------------------------------------------------------------------------------
## The player's submersible against the real game's rows (baccel, bstep, sdive; FORMATS "Flying and boating fit
## (11-12)", section 12). QC_OLD_SUB_1112=1: the model above. One craft was measured, so which handling field carries
## what is INFERRED; the numbers are MEASURED:
##   ahead    the pedal reaches the propeller in SUB_FIT_LAG s; under power the hull gains SUB_FIT_DRIVE x
##            fInitialDriveForce m/s2 from rest, fading with the speed squared to nothing at SUB_FIT_TOP x
##            fInitialDriveMaxFlatVel on the surface (9.4 m/s) and SUB_FIT_TOP_UNDER of that under water (8.3)
##   let go   the water's drag alone, SUB_FIT_COAST x fMoveResXY x v^2 (4.6 m/s2 at 6.2 m/s, 0.6 at 2.2), more than
##            under power: the game's boats and its submersible stop short when the throttle is lifted
##   astern   SUB_FIT_REVERSE of the drive, to SUB_FIT_REVERSE_TOP of the top speed (5.7 m/s)
##   sideways SUB_FIT_SIDE x v^2 (the hull slides: 40 degrees of slip in a full-rudder turn at 3 m/s; FITTED)
##   rudder   a yaw rate, SUB_FIT_YAW x fYawMult rad/s (34 deg/s at 3.3 m/s), 63 % of it in 0.35 s (SUB_FIT_YAW_T)
##   dive     under water the hull is neutral; descend asks for SUB_FIT_DIVE x fDiveSpeed m/s down (2.0), ascend for
##            SUB_FIT_RISE x fDiveSpeed up (2.1), reached in SUB_FIT_DIVE_T / SUB_FIT_RISE_T s; with neither the sink or
##            rise fades over SUB_FIT_FREE_T s (1.9 m/s -> 0.8 in 3.6 s)
const SUB_FIT_LAG := 0.7
const SUB_FIT_DRIVE := 0.5
const SUB_FIT_TOP := 0.45
const SUB_FIT_TOP_UNDER := 0.89
const SUB_FIT_COAST := 0.00286
const SUB_FIT_REVERSE := 0.75
const SUB_FIT_REVERSE_TOP := 0.61
const SUB_FIT_SIDE := 0.35
const SUB_FIT_YAW := 0.61
const SUB_FIT_YAW_T := 0.4
const SUB_FIT_DIVE := 20.0
const SUB_FIT_RISE := 21.0
const SUB_FIT_DIVE_T := 1.8
const SUB_FIT_RISE_T := 1.25
const SUB_FIT_FREE_T := 3.9
const SUB2_TOP := 0.41
const SUB2_TOP_UNDER := 0.972
const SUB2_REVERSE_TOP := 0.69
const SUB2_LAG_OFF := 0.07
const SUB2_DIVE := 21.3
const SUB2_DIVE_T := 1.2
const SUB2_YAW_T_OFF := 0.6
## round 3 (round d, flat water): the roll into a turn (4.3 degrees at 34.8 deg/s), a little less side drag (38.5
## degrees of slip against 36.3)
const SUB3_LEAN := 0.124
const SUB3_LEAN_W := 4.0
const SUB3_SIDE := 0.32
## Round 4 (round e's two `spitch` rows, the stick's pitch: INPUT_VEH_SUB_PITCH_UD; QC_OLD_SUB_1112D=1: a level hull, no
## pitch control). One model on both rows' eight steps and releases within 0.24 degrees rms:
##   pitch   accel = clamp(SUB4_PITCH_K x (fPitchAngle x stick - pitch), +-fPitchMult rad/s2) - SUB4_LEVEL_K x pitch
##                   - vTurnRes.x x rate
##           MEASURED: full stick 29.5-30 degrees after a swing to 32.1-32.6 (half: 14.7-15.0 after 17.1), 28.7-29.5
##           deg/s at the most (half 24), the same first 0.3 s for both sticks (the torque's limit), let go 39.6 deg/s
##           at the most and 3.7 degrees past level. The fit's own numbers came out as the handling's: the asked angle
##           34.8 degrees (fPitchAngle 35), the limit 2.005 rad/s2 (fPitchMult 2.0), the damping 3.19 /s (vTurnRes.x
##           3.1). SUB4_PITCH_K and SUB4_LEVEL_K are FITTED (one craft). The levelling is why 35 asked holds 30.
##   surface MEASURED: afloat the hull comes up 6.6 degrees at full stick and 7.1 at half, the same for both, at 7-9
##           deg/s (nose up; nose down was not run). Ours: against buoyancy()'s columns the law above gave 7.5 degrees
##           at half stick and 18 and rising at full, so afloat the asked angle is held to SUB4_SURF_ASK (FITTED to
##           our own float; INFERRED the same nose down).
##   moving  MEASURED: at 8.1-8.7 m/s the hull goes where the nose points (30 degrees down: 4.12 m/s of descent, 8.5 m
##           in 3 s); let go, the descent fades as the level hull's does. Hovering pitched 30 degrees a sink fades no
##           faster than level and the pitch moves nothing. FITTED: the hull's drag across its own vertical axis, the
##           level fade (1 / SUB_FIT_FREE_T) + SUB4_CROSS x speed along the hull x |sin pitch| /s (the speed's part
##           INFERRED from the two speeds run, 0 and 8 m/s). NOT fitted: at half stick the game descends steeper
##           than its nose (2.78 m/s at 14.6 degrees and 8.6 m/s; ours follows the nose).
##   damping buoyancy()'s columns damp the hull's vertical speed at each of the twelve points (2 /s), which is also a
##           pitch damping the game's hull does not show (our first rows: 21 deg/s at the most, no swing past the
##           hold): taken back out of the pitch axis (SUB4_COLUMNS: the columns' mean square distance along the hull
##           over its half length squared), as sub() already takes the vertical part out. Under water only: afloat
##           the game's hull is the slower one.
const SUB4_PITCH_K := 8.1
const SUB4_LEVEL_K := 1.35
const SUB4_SURF_ASK := 0.29
const SUB4_CROSS := 0.36
const SUB4_COLUMNS := 0.3125

## Whether the submersible's stick pitch is on at all (none of the submersible's old switches set).
static func sub_pitch_on() -> bool:
	return not (_fit_flag("QC_OLD_AIR_WATER_1112") or _fit_flag("QC_OLD_SUB_1112") or _fit_flag("QC_OLD_SUB_1112B") or _fit_flag("QC_OLD_SUB_1112C")
		or _fit_flag("QC_OLD_SUB_1112D"))

## The submersible's pitch acceleration, rad/s2 (+ nose up), without the turn resistance's damping: `stick` + = nose
## up (-1..1), `pitch` rad, `angle` fPitchAngle in degrees, `mult` fPitchMult, `afloat` at the surface.
static func sub_pitch_fit(stick: float, pitch: float, angle: float, mult: float, afloat := false) -> float:
	var want := clampf(stick, -1.0, 1.0) * deg_to_rad(angle)
	if afloat:
		want = clampf(want, -SUB4_SURF_ASK, SUB4_SURF_ASK)
	return clampf(SUB4_PITCH_K * (want - pitch), -absf(mult), absf(mult)) - SUB4_LEVEL_K * pitch

## The acceleration along the hull's own up axis from its speed `w` along it, m/s2 (round 4): the level fade (with
## neither dive button) and the pitched, moving hull's cross drag (`vf` the speed along the hull).
static func sub_cross_fit(w: float, pitch: float, vf: float, neutral: bool) -> float:
	return -w * ((1.0 / SUB_FIT_FREE_T if neutral else 0.0) + SUB4_CROSS * absf(vf) * absf(sin(pitch)))

## The acceleration along the hull, m/s2, of a boat or the submersible: `drive` the pedal as the propeller has it
## (-1 astern .. 1 ahead), `v` the speed along the hull, `a0` the gain from rest, `top` the top speed, `coast` the
## let-go drag's coefficient (x v^2), `rev` / `rev_top` astern's shares of a0 and top.
static func hull_drive_fit(drive: float, v: float, a0: float, top: float, coast: float, rev: float, rev_top: float) -> float:
	var d := clampf(drive, -1.0, 1.0)
	var acc := -coast * v * absf(v) * (1.0 - absf(d))
	if d > 0.0:
		acc += d * a0 * (1.0 - signf(v) * v * v / maxf(top * top, 0.01))
	elif d < 0.0:
		var rt := maxf(top * rev_top, 0.1)
		# (going ahead with the pedal astern: the let-go drag as well, the hull is braked)
		acc += d * a0 * rev * (1.0 - (v * v / (rt * rt) if v < 0.0 else 0.0)) - (coast * v * v * absf(d) if v > 0.0 else 0.0)
	return acc

## The vertical acceleration under water, m/s2 (+ up), from the dive input (+ down) and the vertical speed.
static func sub_dive_fit(dive: float, vy: float, dive_speed: float, r2 := false) -> float:
	var d := clampf(dive, -1.0, 1.0)
	if d > 0.01:
		# (round 2: 2.13 m/s down, reached in 1.2 s: the three rounds' 1.97 / 2.13 / 2.12 m/s over the last 1.5 s of 6)
		return (-(SUB2_DIVE if r2 else SUB_FIT_DIVE) * dive_speed * d - vy) / (SUB2_DIVE_T if r2 else SUB_FIT_DIVE_T)
	if d < -0.01:
		return (SUB_FIT_RISE * dive_speed * -d - vy) / SUB_FIT_RISE_T
	return -vy / SUB_FIT_FREE_T

## The pedal as the propeller has it: (throttle - brake) through a first-order lag, kept on the vehicle.
static func _drive_lag(v: GtaVehicle, dt: float, lag: float, lag_off := -1.0) -> float:
	var want := clampf(v.throttle - v.brake, -1.0, 1.0) * power(v)
	var d := float(v.air.get("drive", 0.0))
	# (round 2: `lag_off` when the pedal is let go; the game's hulls lose the thrust at once)
	var l := lag_off if lag_off > 0.0 and absf(want) < absf(d) and want * d >= 0.0 else lag
	d += (want - d) * minf(dt / maxf(l, 1e-3), 1.0)
	v.air["drive"] = d
	return d

static func _sub_fit(v: GtaVehicle, dt: float) -> void:
	var sd := sub_of(v.hd, "CSubmarineHandlingData")
	var r2 := not _fit_flag("QC_OLD_SUB_1112B")
	# (round 3, QC_OLD_SUB_1112C=1: without. The game's submersible rests with its origin SUB3_REST_DEPTH under the
	# surface, ours rode 1.2 m over it: `float_lower`; it rolls SUB3_LEAN degrees into a turn for each deg/s of yaw)
	var r3 := r2 and not _fit_flag("QC_OLD_SUB_1112C")
	# (round 4, QC_OLD_SUB_1112D=1: without. The stick's pitch: sub_pitch_fit, sub_cross_fit)
	var r4 := r3 and not _fit_flag("QC_OLD_SUB_1112D")
	var wet := buoyancy(v, dt, 1.0, float_lower(v, dt, true) if r3 else 0.0)
	var b := v.global_basis
	if wet <= 0.0:
		return
	var pct := clampf(v.hd_values_f("fPercentSubmerged", 75.0) / 100.0, 0.05, 1.0)
	var under := wet > 0.95
	if v.dive_in > 0.0 or under:
		# ballast: the buoyancy beyond the weight cancelled (none at the surface's float line, all of the excess under
		# water: neutral), and buoyancy()'s own vertical damping (2 /s) taken back out: the dive law below is the whole of
		# the vertical motion
		v.apply_central_force(Vector3.DOWN * v.mass * G * maxf(wet / pct - 1.0, 0.0))
		if r4:
			# (round 4: with neither button the fade acts along the hull's own up axis, as its cross drag: level it is
			# the same thing; pitched and moving the hull goes where the nose points)
			var neutral := absf(v.dive_in) <= 0.01
			v.apply_central_force(Vector3.UP * v.mass * ((0.0 if neutral else sub_dive_fit(v.dive_in, v.linear_velocity.y, f(sd, "fDiveSpeed", 0.1), r2)) + 2.0 * wet * v.linear_velocity.y))
			v.apply_central_force(b.y * v.mass * sub_cross_fit(v.linear_velocity.dot(b.y), asin(clampf(-b.z.y, -1.0, 1.0)), v.linear_velocity.dot(-b.z), neutral))
		else:
			v.apply_central_force(Vector3.UP * v.mass * (sub_dive_fit(v.dive_in, v.linear_velocity.y, f(sd, "fDiveSpeed", 0.1), r2) + 2.0 * wet * v.linear_velocity.y))
	var fwd := -b.z
	var lv := b.inverse() * v.linear_velocity           # x right, y up, -z forward
	# (round 2, the calm rows; QC_OLD_SUB_1112B=1: the first round's numbers. The top speed on flat water is 8.5 m/s, not
	# the 9.4 the swell's highest frames gave; under water 8.3 as before; astern 5.9; let go, the thrust is gone at once:
	# 8.4 -> 5.8 m/s in half a second where the first round's lag kept 8.1)
	var top := v.hd_values_f("fInitialDriveMaxFlatVel", 75.0) / 3.6 * (SUB2_TOP if r2 else SUB_FIT_TOP) * ((SUB2_TOP_UNDER if r2 else SUB_FIT_TOP_UNDER) if under else 1.0)
	var acc := hull_drive_fit(_drive_lag(v, dt, SUB_FIT_LAG, SUB2_LAG_OFF if r2 else -1.0), -lv.z, SUB_FIT_DRIVE * v.hd_values_f("fInitialDriveForce", 8.0), top,
		SUB_FIT_COAST * f(sd, "fMoveResXY", 42.0), SUB_FIT_REVERSE, SUB2_REVERSE_TOP if r2 else SUB_FIT_REVERSE_TOP)
	v.apply_central_force((fwd * acc - b.x * (SUB3_SIDE if r3 else SUB_FIT_SIDE) * lv.x * absf(lv.x)) * v.mass * minf(wet * 3.0, 1.0))
	# (GtaVehicle's own v^2 drag of every vehicle, fInitialDragCoeff, is taken back out: the measured drag stands alone)
	v.apply_central_force(v.linear_velocity * v.linear_velocity.length() * v.hd.drag * v.mass)
	var la := b.inverse() * v.angular_velocity           # x pitch, y yaw (+ left), z roll
	var yaw_cmd := -SUB_FIT_YAW * f(sd, "fYawMult", 1.0) * clampf(v.steer, -1.0, 1.0)
	var tr := v3(sd, "vTurnRes", Vector3(3, 0.4, 0.3))
	v.apply_torque(b * (Vector3(-la.x * tr.x, (yaw_cmd - la.y) / (SUB2_YAW_T_OFF if r2 and absf(v.steer) < 0.01 else SUB_FIT_YAW_T), -la.z * tr.y) * v.inertia))
	if r4:
		# (pitch_in + = the stick forward = nose down, as the aircraft's)
		v.apply_torque(b.x * sub_pitch_fit(-v.pitch_in, asin(clampf(fwd.y, -1.0, 1.0)), f(sd, "fPitchAngle", 35.0), f(sd, "fPitchMult", 2.0), not under) * v.inertia.x)
		if under:
			var hz := (v.hull_max.z - v.hull_min.z) * 0.5
			v.apply_torque(b.x * (2.0 * wet * v.mass * SUB4_COLUMNS * hz * hz * (1.0 - fwd.y * fwd.y) * la.x))
	if r3:
		var fh := Vector3(fwd.x, 0.0, fwd.z).normalized()
		var bank := atan2(-b.x.y, b.y.y)                 # + = the right side down
		var lean := clampf(SUB3_LEAN * -la.y, -0.3, 0.3)
		var li := clampf(float(v.air.get("lean_i", 0.0)) + (lean - bank) * BOAT2_TRIM_I * dt, -0.3, 0.3)
		v.air["lean_i"] = li
		v.apply_torque(fh * (SUB3_LEAN_W * SUB3_LEAN_W * (lean + li - bank) - 2.0 * SUB3_LEAN_W * v.angular_velocity.dot(fh)) * v.inertia.z)

## Shared aircraft damping: vecSpeedRes per body axis, vecTurnRes per rotation axis.
## Planes (INFERRED, vehicles round "planes and boats in free roam"): vecSpeedRes x and y swapped, x the forward
## resistance and y the side (keel) one. The jets and heavy planes carry 5-12x more in y (Titan 0.05 / 0.5 / 0.05,
## Lazer 0.02 / 0.25 / 0.015; the light planes equal values): read as forward drag it capped the Titan at 23 m/s,
## below its take-off speed, on any runway. QC_PLANE_SPEEDRES_GTA=1: the old (x side, y forward) reading.
static func air_damping(v: GtaVehicle, fd: Dictionary, plane_axes := false, turn := true) -> void:
	var b := v.global_basis
	var sr := v3(fd, "vecSpeedRes", Vector3(0.1, 0.1, 0.1))
	var lv := b.inverse() * v.linear_velocity
	var res := Vector3(sr.x, sr.z, sr.y) * AIR_SPEED_RES_K
	if plane_axes and not _env_flag("QC_PLANE_SPEEDRES_GTA"):
		res = Vector3(sr.y, sr.z, sr.x) * AIR_SPEED_RES_K
	v.apply_central_force(b * Vector3(-lv.x * absf(lv.x) * res.x, -lv.y * absf(lv.y) * res.y, -lv.z * absf(lv.z) * res.z) * v.mass)
	if not turn:
		return   # (planes since the vehicles round 10-26: their turn resistance is in VehicleDynamics.plane)
	var tr := v3(fd, "vecTurnRes", Vector3(0.5, 0.5, 0.5))
	var la := b.inverse() * v.angular_velocity
	v.apply_torque(b * (-la * Vector3(tr.x, tr.z, tr.y) * AIR_TURN_RES_K * v.inertia))

static func heli(v: GtaVehicle, dt: float) -> void:
	var fd := sub_of(v.hd, "CFlyingHandlingData")
	var b := v.global_basis
	var up := b.y
	# rotor lift: hover (1 g along the rotor axis) at neutral collective, more /
	# less with throttle / brake; none with the engine off
	var collective := v.throttle - v.brake
	var spin := clampf(v.rotor_spin, 0.0, 1.0)
	# (vehicles round 10-26) a damaged engine's lift: x its power (the rotor itself runs down when the engine dies)
	var pw := maxf(power(v), 0.0) if spin > 0.0 else 0.0
	var lift := v.mass * (G * (1.0 + collective * f(fd, "fThrust", 0.5) * HELI_LIFT_K) - v.linear_velocity.y * HELI_VDAMP) * spin \
		* lerpf(1.0, pw, 0.5)
	if fit_on(v, "HELI"):
		var cf := float(v.air.get("col", collective))
		cf += (collective - cf) * minf(dt / HELI_FIT_COLLECTIVE_LAG, 1.0)
		v.air["col"] = cf
		# (round 4, the tilt rows; QC_OLD_HELI_1112D=1: round 1's law. The brake on a speed along the axis beyond the asked
		# one fades with the rotor's tilt, and a tilted rotor carries more of the weight: heli_lift_fit's `tilt`,
		# heli_tilt_lift_fit)
		var r4 := not _fit_flag("QC_OLD_HELI_1112D")
		var tilt := acos(clampf(up.y, -1.0, 1.0))
		lift = v.mass * (G + heli_lift_fit(cf, v.linear_velocity.dot(up), f(fd, "fThrust", 0.5), f(fd, "fThrustFallOff", 0.035), tilt if r4 else -1.0)) \
			* spin * lerpf(1.0, pw, 0.5)
		if r4:
			v.apply_central_force(Vector3.UP * v.mass * heli_tilt_lift_fit(tilt) * spin * lerpf(1.0, pw, 0.5))
	v.apply_central_force(up * lift)
	var k := HELI_CTRL_K * spin * control_left(v, fd)
	if v.engine_health < 0.0:
		# burning (engine health below 0, VehicleDamage): the tail rotor's anti-torque goes, the helicopter spins
		# (INFERRED rate, HELI_FIRE_SPIN rad/s2 at the most; GTA's burning helicopters spin down out of control)
		v.apply_torque(b.y * HELI_FIRE_SPIN * clampf(-v.engine_health / 1000.0, 0.2, 1.0) * spin * v.inertia.y)
	if fit_on(v, "HELI"):
		_heli_fit(v, fd, spin, pw)
		return
	if not _env_flag("QC_OLD_HELI_R11"):
		_heli_rates(v, fd, spin * control_left(v, fd))
		air_damping(v, fd, false, false)
		return
	v.apply_torque(b.x * (-v.pitch_in) * f(fd, "fPitchMult", 1.5) * k * v.inertia.x)
	v.apply_torque(b.z * (-v.roll_in) * f(fd, "fRollMult", 1.5) * k * v.inertia.z)
	v.apply_torque(b.y * v.steer * f(fd, "fYawMult", -1.4) * k * v.inertia.y)
	# self-levelling (fPitchStabilise / fRollStabilise)
	v.apply_torque(b.x * (b.z.y) * f(fd, "fPitchStabilise", 0.001) * 400.0 * v.inertia.x * spin)
	v.apply_torque(b.z * (-b.x.y) * f(fd, "fRollStabilise", 0.01) * 400.0 * v.inertia.z * spin)
	# (vehicles round 10-26) fYawStabilise: the yaw rate damped, on the same 400 scale as the levelling (INFERRED)
	v.apply_torque(b.y * (-(b.inverse() * v.angular_velocity).y) * f(fd, "fYawStabilise", 0.0015) * 400.0 * v.inertia.y * spin)
	air_damping(v, fd)

## Helicopters, round 11-01 (QC_OLD_HELI_R11=1: before). The user: helicopters respond slowly. Before, the cyclic's
## torque (HELI_CTRL_K x fRollMult) met the self-levelling (fRollStabilise x 400) and vecTurnRes at once, so full stick
## held the Maverick at a 7 deg bank and yawed it at 11 deg/s after 1 s (the sweep's hover rates: 7-12 / 11-17 /
## 10-13 deg/s for every helicopter). Now each axis is a rate the stick asks for (fRollMult / fPitchMult / fYawMult x
## HELI_*_K rad/s per unit), reached at HELI_RATE_W /s; with the stick centred the roll and pitch level themselves at
## fRollStabilise / fPitchStabilise x HELI_LEVEL_K /s (the 10-26 model's 400 scale) and the yaw stops. GTA V's
## helicopters roll and loop under held input (INFERRED from play: no capture rows yet); INFERRED targets at full
## input, Maverick: roll ~80 deg/s, pitch ~45, yaw ~60; the others by their data.
const HELI_ROLL_K := 0.8
const HELI_PITCH_K := 0.5
const HELI_YAW_K := 0.75
const HELI_RATE_W := 6.0
const HELI_LEVEL_K := 400.0

static func _heli_rates(v: GtaVehicle, fd: Dictionary, k: float) -> void:
	var b := v.global_basis
	var la := b.inverse() * v.angular_velocity     # x pitch (+ nose up), y yaw (+ left), z roll (+ right wing up)
	var ri := clampf(v.roll_in, -1.0, 1.0)
	var pi_ := clampf(v.pitch_in, -1.0, 1.0)
	var cmd := Vector3(
		-HELI_PITCH_K * f(fd, "fPitchMult", 1.5) * pi_ * k + (1.0 - absf(pi_)) * HELI_LEVEL_K * f(fd, "fPitchStabilise", 0.001) * b.z.y * k,
		HELI_YAW_K * f(fd, "fYawMult", -1.4) * clampf(v.steer, -1.0, 1.0) * k,
		-HELI_ROLL_K * f(fd, "fRollMult", 1.5) * ri * k + (1.0 - absf(ri)) * HELI_LEVEL_K * f(fd, "fRollStabilise", 0.01) * (-b.x.y) * k)
	# (the levelling as a rate: at most the stick's own full rate)
	cmd.x = clampf(cmd.x, -HELI_PITCH_K * absf(f(fd, "fPitchMult", 1.5)), HELI_PITCH_K * absf(f(fd, "fPitchMult", 1.5)))
	cmd.z = clampf(cmd.z, -HELI_ROLL_K * absf(f(fd, "fRollMult", 1.5)), HELI_ROLL_K * absf(f(fd, "fRollMult", 1.5)))
	if k <= 0.0:
		return   # (rotor still: no cyclic, no pedals)
	var w := HELI_RATE_W * k
	var tq := (cmd - la) * w * v.inertia
	if v.engine_health < 0.0:
		tq.y = 0.0   # (burning: no tail rotor to hold the yaw; heli() spins it)
	v.apply_torque(b * tq)

# -- Flying and boating fit (11-12): the player's craft against the real game's telemetry rows ---------------------------
## The laws below were fitted to the capture of 11-12 (bar/air_water_telemetry_rows.csv run in GTA V; FORMATS "Flying
## and boating fit (11-12)"). They apply to the craft the PLAYER is flying or sailing (GtaVehicle.player_driven: the
## VehicleDriver's own inputs within the last frames); script- and AI-flown craft (the autopilot, the bench's jet, the
## missions' helicopters, the ambient ones) keep the models above. QC_OLD_AIR_WATER_1112=1: off for every class;
## QC_OLD_HELI_1112 / QC_OLD_PLANE_1112 / QC_OLD_BOAT_1112 / QC_OLD_SUB_1112=1: off for that class;
## QC_AIR_WATER_FIT_ALL=1: every craft, whoever flies it (tests).
static var _fit_env := {}

static func _fit_flag(key: String) -> bool:
	if not _fit_env.has(key):
		_fit_env[key] = _env_flag(key)
	return _fit_env[key]

static func fit_on(v: GtaVehicle, cls: String) -> bool:
	if _fit_flag("QC_OLD_AIR_WATER_1112") or _fit_flag("QC_OLD_%s_1112" % cls):
		return false
	return v.player_driven() or _fit_flag("QC_AIR_WATER_FIT_ALL")

## The stick's curve: sign(c) |c|^e.
static func stick_pow(c: float, e: float) -> float:
	return signf(c) * pow(absf(clampf(c, -1.0, 1.0)), e)

## Helicopters, MEASURED (hcollective, hspinup, hcruise rows; Maverick, Buzzard, Cargobob). The rotor's lift beyond
## the weight, m/s2 along the rotor axis, from the collective (-1..1) and the speed along that axis `w`: the collective
## asks for a speed along the axis and the lift closes on it at a rate that depends on the direction, within what the
## rotor can give:
##   asked speed   -0.5 (neutral: the game's helicopters sink half a metre a second), + collective x fThrust g / K_UP
##                 climbing (13.4 m/s on the Maverick), - collective x HELI_FIT_VT_DOWN x fThrust descending (14.2)
##   more lift     K = 0.38 /s at full collective .. 0.65 at neutral, at most fThrust x g (the climb starts at 5.0 m/s2
##                 and fades as 0.38 x speed; let go in a descent the lift is at its cap until 8 m/s is left)
##   less lift     K = 0.67 /s at full down .. 1.3 at neutral, at most HELI_FIT_DROP_G of the weight taken off
## every K x fThrustFallOff / 0.035 (the Cargobob's 0.045: it climbs at 8.5 m/s where the others reach 10-10.6 after
## 5 s, and sinks at 10.6 against 12.7). Along the AXIS, not the world's up: nose down at speed the craft moves along
## its rotor axis (62 m/s at 14 degrees: 13 m/s), which takes the full collective's extra lift: level flight at full
## stick needs the collective held, as the rows show (collective 1.0 at 62 m/s, 0.65 at 42 m/s at half stick).
const HELI_FIT_K_UP := 0.38
const HELI_FIT_K_UP_NEUTRAL := 0.65
const HELI_FIT_K_DOWN := 0.67
const HELI_FIT_K_DOWN_NEUTRAL := 1.3
const HELI_FIT_VT_DOWN := 27.3
const HELI_FIT_SINK := 0.5
const HELI_FIT_DROP_G := 0.95
const HELI_FIT_FALLOFF_REF := 0.035

## Round 4 (round e's `htilt` rows: a tilt step at a fixed collective, then a collective step at that tilt, five
## helicopters; QC_OLD_HELI_1112D=1: without), `tilt` the rotor axis's angle from the world's up, rad (< 0: round 1's
## law):
##   less lift     MEASURED: the strong brake on a speed along the axis beyond the asked one (K 0.67-1.3: the climb
##                 let go, 1.05 s to 37 %) is a level rotor's. Tilted 16-31 degrees and moving 10-15 m/s along its axis
##                 with the collective let go the rotor still carries 0.52-0.80 of the weight (round 1's law: 0.05), and
##                 at a held collective the lift goes on falling at the climb's own 0.38 /s x speed through the asked
##                 speed with no kink. FITTED: the brake's K goes from the level value to HELI_FIT_K_UP over
##                 HELI4_BRAKE_TILT rad of tilt.
##   tilted        MEASURED: at the same collective and speed along the axis a tilted rotor carries more: +0.05 g at 18
##                 degrees, +0.11-0.14 g at 21-31 (regression over 4100 tilted frames: 2.2 m/s2 per rad along the axis;
##                 fitted on the rows' heights and speeds it is a lift along the WORLD's up, HELI4_TILT_UP m/s2 per rad
##                 of tilt: along the axis it also sped the craft up 2-6 m/s more than the game's). FITTED; INFERRED
##                 beyond the 44 degrees the rows reach: no more from 0.8 rad on, none on its side (heli_tilt_lift_fit).
const HELI4_BRAKE_TILT := 0.28
const HELI4_TILT_UP := 2.65
const HELI4_TILT_MAX := 0.8

static func heli_lift_fit(collective: float, w: float, thrust: float, falloff: float, tilt := -1.0) -> float:
	var r := falloff / HELI_FIT_FALLOFF_REF if falloff > 1e-4 else 1.0
	var c := clampf(collective, -1.0, 1.0)
	var vt := -HELI_FIT_SINK + (c * thrust * G / (HELI_FIT_K_UP * r) if c > 0.0 else c * HELI_FIT_VT_DOWN * thrust / r)
	var e := vt - w
	if e > 0.0:
		return minf(lerpf(HELI_FIT_K_UP_NEUTRAL, HELI_FIT_K_UP, maxf(c, 0.0)) * r * e, thrust * G)
	var kd := lerpf(HELI_FIT_K_DOWN_NEUTRAL, HELI_FIT_K_DOWN, maxf(-c, 0.0))
	if tilt >= 0.0:
		kd = lerpf(HELI_FIT_K_UP, kd, clampf(1.0 - tilt / HELI4_BRAKE_TILT, 0.0, 1.0))
	return maxf(kd * r * e, -HELI_FIT_DROP_G * G)

## The lift along the world's up a tilted rotor adds, m/s2 (round 4; `tilt` rad from the world's up).
static func heli_tilt_lift_fit(tilt: float) -> float:
	return HELI4_TILT_UP * minf(maxf(tilt, 0.0), HELI4_TILT_MAX) * clampf((PI * 0.5 - tilt) / 0.5, 0.0, 1.0)

## Helicopters, MEASURED (hcyclic, hcruise rows). The cyclic is a torque against the craft's own levelling, not a rate:
##   pitch  accel = HELI_FIT_M x fPitchMult x stick^1.2 - HELI_FIT_S_PITCH x (1 + HELI_FIT_SPEED_K x v^2) x pitch
##                  - HELI_FIT_C_PITCH x rate
##          full stick from a hover: 39 deg/s at the most, 49 degrees nose down after 2 s (the overshoot of a 36 degree
##          hold), level again in 0.9 s to 37 % with a 15 degree swing past level; half stick 21 degrees. With speed
##          the same stick holds less: 14 degrees at 62 m/s (full), 10 at 42 m/s (half): the v^2 term.
##   roll   the same with fRollMult, HELI_FIT_S_ROLL / C_ROLL, no speed term (46-63 degrees after 2 s in the cruise as
##          from the hover)
##   yaw    a rate: HELI_FIT_YAW x |fYawMult| x pedal^0.8 (57 / 64 / 52 deg/s; half pedal 33), reached at
##          HELI_FIT_YAW_W /s, let go at HELI_FIT_YAW_W_OFF /s
##   push   the stick also pushes the craft: HELI_FIT_VECTOR x fThrustVectoring x stick^1.2 m/s2 along the body's
##          forward / right (INFERRED from the cruise: at 62 m/s the weight along the nose gives 2.4 m/s2 and the drag
##          measured letting go is ~6; the Cargobob, fThrustVectoring 0.2 against 0.4, settles at 43 m/s)
##   drag   HELI_FIT_DRAG x vecSpeedRes x sqrt(speed) x velocity along the body's forward and side axes (the let-go
##          rows: 5.4 m/s2 at 57 m/s, 64 -> 32 m/s in 7 s; the two cruise speeds)
## Not modelled: the 0.2-0.3 s the game takes before a step shows (every row).
const HELI_FIT_M := 1.36
const HELI_FIT_STICK_POW := 1.2
const HELI_FIT_S_PITCH := 3.2
const HELI_FIT_C_PITCH := 1.4
const HELI_FIT_SPEED_K := 4.65e-4
const HELI_FIT_S_ROLL := 3.3
const HELI_FIT_C_ROLL := 1.6
const HELI_FIT_YAW := 0.715
const HELI_FIT_YAW_POW := 0.8
const HELI_FIT_YAW_W := 1.6
const HELI_FIT_YAW_W_OFF := 1.1
const HELI_FIT_VECTOR := 9.3
const HELI_FIT_DRAG := 0.0251
## the collective's lag, s (MEASURED: every climb and descent starts ~0.3 s after the trigger)
const HELI_FIT_COLLECTIVE_LAG := 0.3
## the rotor's run-up from the engine's start, s (MEASURED: 0.2 a second on all three; lift-off at full collective
## 4.7 s after the start, ours 4.0 with the 4 s run-up)
const HELI_FIT_SPIN_UP_S := 5.0

## Round 4 (round e: five helicopters, the tilt rows; QC_OLD_HELI_1112D=1: without):
##   collective  MEASURED: the same full stick holds less nose-down the more collective is held: 30.7 / 26.3 / 22.2
##               degrees at collective 0 / 0.5 / 1 around 32 m/s (Maverick; the other four the same way), and cutting
##               the collective at a held tilt lets the nose drop further (22 -> 25-30 degrees) while the speed rises.
##               FITTED: the pitch spring x (1 + HELI4_COL_K x collective up), the speed term refitted with it
##               (HELI4_SPEED_K: round 1's had the cruise's full collective in it). Collective down: INFERRED none.
##   per craft   MEASURED: the Cargobob cruises 11.9 degrees nose down at 43 m/s where the law above gives 16.9 (the
##               four others within 12 %); it is the one with fPitchStabilise 0.002 (0.001-0.0011). INFERRED: the
##               speed term x (fPitchStabilise / 0.001)^HELI4_STAB_POW (one helicopter carries it; the Swift's 0.0011
##               goes the same way, 12.7 against 14.2).
##   push        MEASURED: half stick cruises at 41.4-42.8 m/s on four helicopters (round 1's push: 38.2-39.2): the
##               stick's push is nearer linear than the torque's curve. FITTED: stick^HELI4_PUSH_POW.
const HELI4_SPEED_K := 3.4e-4
const HELI4_COL_K := 0.14
const HELI4_STAB_POW := 0.75
const HELI4_STAB_REF := 0.001
const HELI4_PUSH_POW := 0.75

## The pitch spring's speed coefficient of round 4 for a helicopter's fPitchStabilise.
static func heli_speed_k_fit(pitch_stab: float) -> float:
	return HELI4_SPEED_K * pow(maxf(pitch_stab, 1e-5) / HELI4_STAB_REF, HELI4_STAB_POW)

## The angular accelerations (pitch + nose up, roll + right wing down, both rad/s2) of the cyclic's law. Round 4:
## `speed_k` (heli_speed_k_fit) and `col` the collective as the rotor has it; the defaults are round 1's law.
static func heli_cyclic_fit(pitch_in: float, roll_in: float, pitch: float, bank: float, pitch_rate: float, roll_rate: float,
		speed: float, pitch_mult: float, roll_mult: float, speed_k := HELI_FIT_SPEED_K, col := 0.0) -> Vector2:
	return Vector2(
		-HELI_FIT_M * absf(pitch_mult) * stick_pow(pitch_in, HELI_FIT_STICK_POW)
			- HELI_FIT_S_PITCH * (1.0 + speed_k * speed * speed) * (1.0 + HELI4_COL_K * clampf(col, 0.0, 1.0)) * pitch - HELI_FIT_C_PITCH * pitch_rate,
		HELI_FIT_M * absf(roll_mult) * stick_pow(roll_in, HELI_FIT_STICK_POW) - HELI_FIT_S_ROLL * bank - HELI_FIT_C_ROLL * roll_rate)

static func _heli_fit(v: GtaVehicle, fd: Dictionary, spin: float, pw: float) -> void:
	var b := v.global_basis
	var k := spin * control_left(v, fd)
	if k > 0.0:
		var la := b.inverse() * v.angular_velocity      # x pitch (+ nose up), y yaw (+ left), z roll (+ right wing up)
		var fwd := -b.z
		var pitch := asin(clampf(fwd.y, -1.0, 1.0))
		var bank := atan2(-b.x.y, b.y.y)
		var hv := Vector2(v.linear_velocity.x, v.linear_velocity.z).length()
		var r4 := not _fit_flag("QC_OLD_HELI_1112D")
		var acc := heli_cyclic_fit(v.pitch_in, v.roll_in, pitch, bank, la.x, -la.z, hv, f(fd, "fPitchMult", 1.5), f(fd, "fRollMult", 1.5))
		if r4:
			acc = heli_cyclic_fit(v.pitch_in, v.roll_in, pitch, bank, la.x, -la.z, hv, f(fd, "fPitchMult", 1.5), f(fd, "fRollMult", 1.5),
				heli_speed_k_fit(f(fd, "fPitchStabilise", 0.001)), float(v.air.get("col", 0.0)))
		var pp := HELI4_PUSH_POW if r4 else HELI_FIT_STICK_POW
		var pedal := clampf(v.steer, -1.0, 1.0)
		var yaw_cmd := HELI_FIT_YAW * absf(f(fd, "fYawMult", -1.4)) * stick_pow(pedal, HELI_FIT_YAW_POW)   # + = nose right
		var w := HELI_FIT_YAW_W if absf(pedal) > 0.01 else HELI_FIT_YAW_W_OFF
		var tq := Vector3(acc.x, (-yaw_cmd - la.y) * w, -acc.y) * k * v.inertia
		if v.engine_health < 0.0:
			tq.y = 0.0   # (burning: no tail rotor to hold the yaw; heli() spins it)
		v.apply_torque(b * tq)
		var vec := f(fd, "fThrustVectoring", 0.4) * HELI_FIT_VECTOR * k * maxf(pw, 0.0)
		v.apply_central_force((-b.z * stick_pow(v.pitch_in, pp) + b.x * stick_pow(v.roll_in, pp)) * vec * v.mass)
	var sr := v3(fd, "vecSpeedRes", Vector3(0.5, 0.5, 0.7))
	var lv := b.inverse() * v.linear_velocity           # x right, y up, -z forward
	v.apply_central_force(b * Vector3(-lv.x * sr.x, 0.0, -lv.z * sr.y) * HELI_FIT_DRAG * sqrt(Vector2(lv.x, lv.z).length()) * v.mass)
	# (the measured drag stands alone: GtaVehicle's own v^2 drag of every vehicle, fInitialDragCoeff, is taken back out;
	# with it the Maverick settled at 48 m/s against the game's 62)
	v.apply_central_force(v.linear_velocity * v.linear_velocity.length() * v.hd.drag * v.mass)

## The rotor's / propeller's run-up time (GtaVehicle._special).
static func spin_up_s(v: GtaVehicle) -> float:
	return HELI_FIT_SPIN_UP_S if v.kind == "heli" and fit_on(v, "HELI") else 4.0

## Engine power for the class forces (vehicles round 10-26): none with the engine dead (engine health <= 0: burning,
## wrecked), stalled or out of fuel; else GtaVehicle.engine_power_factor (a damaged engine loses power below 300).
static func power(v: GtaVehicle) -> float:
	if not v.engine_alive() or v.stalled or v.fuel_empty:
		return 0.0
	return v.engine_power_factor()

## Control authority left after body damage: CFlyingHandlingData fBodyDamageControlEffectMult (INFERRED reading: the
## share of the controls lost at no body health; Lazer / airliners 0.1, helicopters 0.5): 1 - mult x (1 - body / max).
static func control_left(v: GtaVehicle, fd: Dictionary) -> float:
	var full := maxf(float(v.model.manifest.get("vehicle", {}).get("defaultBodyHealth", 1000.0)), 1.0) if v.model else 1000.0
	var lost := clampf(1.0 - v.body_health / full, 0.0, 1.0)
	return clampf(1.0 - f(fd, "fBodyDamageControlEffectMult", 0.1) * lost, 0.0, 1.0)

## Planes (vehicles round 10-26 flight model; the user: the Lazer "flies so bad"). The handling's own ratios set the
## behaviour of every plane: roll is a rate (fRollMult over vecTurnRes' roll: Lazer 0.018, Cuban 800 0.0064, Titan
## 0.0032), pitch and yaw hold an angle against their stabilisers (fPitchMult / fPitchStabilise 1-2.8 in every plane:
## the stick asks for an angle of attack, the lift turns the flight path, the nose follows it), as an aircraft does.
## Until this round the stick's torque grew with v^2 against a speed-free damping (Lazer: 44 rad/s2 of roll at 70 m/s,
## settling at ~70 rad/s: any touch of the stick snapped it over, the 10-26 video's take-off), and the yaw weathervane
## had the wrong sign (it turned the nose away from the airflow).
##   roll   accel = PLANE_ROLL_K x fRollMult x q x input - PLANE_DAMP_K x vecTurnRes.y x (v + PLANE_DAMP_V0) x rate
##   yaw    accel = PLANE_ROLL_K x fYawMult x q x rudder - (the same damping, vecTurnRes.z) - weathervane
##          (PLANE_VANE_K x fSideSlipMult x q x sideslip, into the airflow)
##   pitch  accel = PLANE_PITCH_K x fPitchMult x q x input - PLANE_STAB_K x fPitchStabilise x q x (aoa - trim) -
##          2 zeta sqrt(PLANE_STAB_K x fPitchStabilise x q) x aoa rate (no vecTurnRes.x term: the nose turns with
##          the flight path, and a rate damping held the airliners' pull to 0.1-1.5 deg/s);
##          trim (airborne): the angle of attack whose lift carries the weight along the lift axis, so hands off the
##          flight path goes straight on (INFERRED: the game's planes hold their line hands off; a nose-to-path
##          stabiliser alone let the form lift, 6 g at 70 m/s on the Lazer, loop the plane)
##   side   the fuselage's side lift: -fSideSlipMult x PLANE_SIDE_K x q x sideslip (the rudder turns the path)
##   lift   min(fFormLiftMult x PLANE_LIFT_K x v^2, PLANE_FORM_MAX_G g cos(bank, pitch)) + fAttackLiftMult (fAttackDiveMult below 0) x
##          PLANE_AOA_K x aoa x v^2,
##          aoa clamped to +-PLANE_STALL; x fGearDownLiftMult with the gear down; x fEngineOffGlideMulti with the
##          engine dead (INFERRED reading; Lazer 0.1: a dead jet does not glide)
##   thrust fThrust x m g x throttle x (1 - fThrustFallOff v^2) x engine power (dead, stalled: none)
##   drag   fMoveRes (+ fGearDownDragV with the gear down; + the brake trigger's airbrake: PLANE_AIRBRAKE x fMoveRes)
## The control terms x control_left (fBodyDamageControlEffectMult). Constants FITTED to the targets in FORMATS
## ("Vehicles round 10-26: planes"): Lazer full roll 200 deg/s at 80 m/s (0.15 s to reach it), full pull ~80 deg/s
## (an 11 g turn; aoa 2.8 deg); Cuban 800 40 deg/s roll / 25 deg/s pull at 45 m/s. INFERRED until the capture rows
## (tools/gta5_capture, plane_* rows) are in. QC_OLD_PLANE=1: the model before this round.
const PLANE_ROLL_K := 0.405
const PLANE_DAMP_K := 0.167
const PLANE_DAMP_V0 := 5.0
const PLANE_PITCH_K := 0.95
const PLANE_STAB_K := 39.0
const PLANE_ZETA := 0.8
const PLANE_VANE_K := 0.1
const PLANE_SIDE_K := 0.6
const PLANE_STALL := 0.3
## the form lift (zero angle of attack) carries at most the weight along the lift axis (INFERRED: unbounded x v^2 it was 4 g on the Cuban
## 800 at 70 m/s, whose fAttackDiveMult 0.001 cannot take it back: the plane could only climb)
## 1.15: a little over the weight, so a plane past its lift-off speed leaves the runway on its own (x fGearDownLiftMult 0.9:
## 1.035 g), as before the cap; the airliner (Jet), too weak in pitch to rotate, did not leave it at 1.0
const PLANE_FORM_MAX_G := 1.15
const PLANE_AIRBRAKE := 3.0
## Round 11-01 (QC_OLD_PLANE_R11=1: the 10-26 model). INFERRED targets (no plane capture rows yet; FORMATS "Vehicle
## handling and minimap round (11-01)"): full rudder at 70 m/s turns the Lazer's path at ~14 deg/s with ~7 deg of
## slip, the data's ratios setting the others; the slip reached in ~0.5 s. vecTurnRes' roll of the Lazer (0.5) is the
## reference the roll control is scaled from.
const PLANE_TR_REF := 0.5
const PLANE_BETA_K := 0.233
const PLANE_YAW_W := 4.0
const PLANE_YAW_ZETA := 0.8
const PLANE_Q_REF := 3600.0
## the pitch control (PLANE_PITCH_K 0.95 until the round): the Lazer's full pull at 70 m/s 61 -> ~80 deg/s, the
## 10-26 round's own target (INFERRED from play), the others by their data
const PLANE_PITCH_K_R11 := 1.25
const PLANE_PITCH_W := 5.0

static func plane(v: GtaVehicle, dt: float) -> void:
	if _env_flag("QC_OLD_PLANE"):
		_plane_old(v, dt)
		return
	if fit_on(v, "PLANE"):
		_plane_fit(v, dt)
		return
	var fd := sub_of(v.hd, "CFlyingHandlingData")
	var b := v.global_basis
	var fwd := -b.z
	var lv := b.inverse() * v.linear_velocity
	var vf := maxf(-lv.z, 0.0)                     # forward airspeed
	var q := vf * vf
	var spin := clampf(v.rotor_spin, 0.0, 1.0)
	var pw := power(v)
	var fall := 1.0 if _env_flag("QC_PLANE_NO_FALLOFF") else clampf(1.0 - f(fd, "fThrustFallOff", 0.0) * q, 0.0, 1.0)
	v.apply_central_force(fwd * v.throttle * f(fd, "fThrust", 0.5) * v.mass * G * spin * fall * pw)
	# lift
	var aoa := atan2(-lv.y, maxf(vf, 0.1))          # + = the nose above the flight path
	var aoa_c := clampf(aoa, -PLANE_STALL, PLANE_STALL)
	var slope := f(fd, "fAttackLiftMult", 0.02) if aoa_c >= 0.0 else f(fd, "fAttackDiveMult", f(fd, "fAttackLiftMult", 0.02))
	# the form lift carries at most the weight along the lift axis (none inverted)
	var grounded := v.wheels.any(func(w): return w["contact"])
	var air_t := 0.0 if grounded else float(v.air.get("air_t", 0.0)) + dt
	v.air["air_t"] = air_t
	# (on the runway up to PLANE_FORM_MAX_G, so it lifts off by itself; in the air at most the weight, the trim's
	# angle of attack (on the lift slope) carrying the rest: a slower settle let the trim go negative on fAttackDiveMult
	# 0.001 and the Cuban 800 sank back onto the runway after lift-off)
	var form_cap := G * (PLANE_FORM_MAX_G if grounded else 1.0) * maxf(b.y.dot(Vector3.UP), 0.0)
	var lift := minf(f(fd, "fFormLiftMult", 1e-4) * PLANE_LIFT_K * q, form_cap) + slope * PLANE_AOA_K * aoa_c * q
	if v.gear_down:
		lift *= f(fd, "fGearDownLiftMult", 1.0)
	if pw <= 0.0:
		lift *= lerpf(f(fd, "fEngineOffGlideMulti", 1.0), 1.0, spin)
	v.apply_central_force(b.y * lift * v.mass)
	# controls (body axes, as angular accelerations x the inertia)
	var ctl := control_left(v, fd)
	var la := b.inverse() * v.angular_velocity     # x pitch (+ nose up), y yaw (+ left), z roll (+ left wing down... right up)
	var tr := v3(fd, "vecTurnRes", Vector3(0.2, 0.7, 0.5))   # GTA (pitch x, roll y, yaw z)
	var damp := PLANE_DAMP_K * (vf + PLANE_DAMP_V0)
	var r11 := not _env_flag("QC_OLD_PLANE_R11")
	# (round 11-01) the roll rate follows fRollMult alone: the control x vecTurnRes' roll / PLANE_TR_REF, so the turn
	# resistance sets how quickly the rate is reached, not the rate (it divided it: a Shamal rolled at 36 deg/s)
	var roll_k := tr.y / PLANE_TR_REF if r11 else 1.0
	var roll_acc := PLANE_ROLL_K * f(fd, "fRollMult", 0.0045) * roll_k * q * (-v.roll_in) * ctl - damp * tr.y * la.z
	var beta := atan2(lv.x, maxf(vf, 0.1))          # + = sliding to the right
	var side := f(fd, "fSideSlipMult", 0.05)
	var yaw_acc := 0.0
	if r11:
		# (round 11-01: the user's Shamal, "the rudder was barely functional": 0.5 deg/s at full rudder) the rudder asks
		# for a sideslip, fYawMult over fYawStabilise (the stabiliser holding the nose to the airflow) x PLANE_BETA_K,
		# reached on a spring of PLANE_YAW_W rad/s at cruise (softer below PLANE_Q_REF), damped (PLANE_YAW_ZETA); the
		# fuselage's side lift (fSideSlipMult, below) turns the flight path after the nose. Before, the rudder's torque
		# (fYawMult) fought a weathervane from fSideSlipMult: the jets' fYawMult 0.0001 against 0.02 held 1 deg of slip
		var beta_cmd := clampf(PLANE_BETA_K * f(fd, "fYawMult", -0.001) / maxf(f(fd, "fYawStabilise", 0.002), 1e-5)
			* v.steer * ctl, -PLANE_STALL, PLANE_STALL)
		var w2 := PLANE_YAW_W * PLANE_YAW_W * minf(q / PLANE_Q_REF, 1.0)
		# (beta + = sliding right = the nose left of the path; a + yaw rate (nose left) raises it. fYawMult < 0, so
		# + steer asks for beta < 0: the nose right of the path)
		# (damped on the slip's rate, not the yaw rate: a steady turn yaws at the path's rate with the slip held)
		var beta_rate := (beta - float(v.air.get("beta", beta))) / maxf(dt, 1e-4)
		v.air["beta"] = beta
		yaw_acc = w2 * (beta_cmd - beta) - 2.0 * PLANE_YAW_ZETA * sqrt(w2) * beta_rate
	else:
		yaw_acc = PLANE_ROLL_K * f(fd, "fYawMult", -0.001) * q * v.steer * ctl - damp * tr.z * la.y \
			- PLANE_VANE_K * side * q * beta
	# the fuselage's side lift against the sideslip (the rudder's yaw turns the flight path: a flat turn)
	v.apply_central_force(-b.x * clampf(beta, -PLANE_STALL, PLANE_STALL) * side * PLANE_SIDE_K * q * v.mass)
	# trim: hands off, the nose holds the angle of attack whose lift carries the weight along the lift axis (the path
	# goes straight on), the stick adds to it; the stabiliser pulls the nose to that angle against the flight path
	var trim := 0.0
	if slope > 0.0 and q > 1.0 and not grounded:
		var form_acc := minf(f(fd, "fFormLiftMult", 1e-4) * PLANE_LIFT_K * q, form_cap)
		var lift_slope := f(fd, "fAttackLiftMult", 0.02) * PLANE_AOA_K * q
		var dive_slope := f(fd, "fAttackDiveMult", f(fd, "fAttackLiftMult", 0.02)) * PLANE_AOA_K * q
		var need := G * maxf(b.y.dot(Vector3.UP), 0.0) - form_acc
		trim = clampf(need / (lift_slope if need >= 0.0 else maxf(dive_slope, 1e-6)), -PLANE_STALL, PLANE_STALL)
	# (on its wheels the elevator rotates the plane against the gear alone: the angle-of-attack stiffness held the
	# Cuban 800's nose at +0.5 deg on a 1.5 s rotation at 35 m/s and it never left the runway)
	var stab := 0.0 if grounded else PLANE_STAB_K * f(fd, "fPitchStabilise", 0.0014) * q
	var aoa_rate := (aoa - float(v.air.get("aoa", aoa))) / maxf(dt, 1e-4)
	v.air["aoa"] = aoa
	var pitch_k := PLANE_PITCH_K_R11 if r11 else PLANE_PITCH_K
	var pitch_acc := pitch_k * f(fd, "fPitchMult", 0.0014) * q * (-v.pitch_in) * ctl - stab * (aoa_c - trim) \
		- 2.0 * PLANE_ZETA * sqrt(stab) * aoa_rate
	if r11 and not grounded and stab > 0.0:
		# (round 11-01) the same angle of attack asked for (fPitchMult / fPitchStabilise), reached on a spring at least
		# PLANE_PITCH_W rad/s stiff at cruise: the jets' fPitchStabilise (Shamal 1e-4, Titan 5e-5, Jet 1e-5) put it at
		# 4.4 / 3.1 / 1.4 rad/s, so the nose took 0.5-0.9 s to answer the stick
		var s := maxf(stab, PLANE_PITCH_W * PLANE_PITCH_W * minf(q / PLANE_Q_REF, 1.0))
		var aoa_cmd := pitch_k * f(fd, "fPitchMult", 0.0014) * q * (-v.pitch_in) * ctl / stab
		pitch_acc = s * (aoa_cmd - (aoa_c - trim)) - 2.0 * PLANE_ZETA * sqrt(s) * aoa_rate
	v.apply_torque(b * (Vector3(pitch_acc, yaw_acc, roll_acc) * v.inertia))
	var drag := f(fd, "fMoveRes", 0.015) * (1.0 + PLANE_AIRBRAKE * clampf(v.brake, 0.0, 1.0)) \
		+ (f(fd, "fGearDownDragV", 0.05) if v.gear_down else 0.0)
	v.apply_central_force(-v.linear_velocity * v.linear_velocity.length() * drag * 0.01 * v.mass)
	air_damping(v, fd, true, false)

# -- Planes fitted (11-12) ----------------------------------------------------------------------------------------------
## The player's plane against the real game's rows (psteps, pthrottle, pturn, pstall, pgear, ptakeoff, pground; the
## Stuntplane, Mammatus, Lazer and Titan; FORMATS "Flying and boating fit (11-12)", section 10). QC_OLD_PLANE_1112=1:
## the 11-01 model (which every script- and AI-flown plane keeps). The laws, each MEASURED on those four unless marked:
##   lift    g x v^2 x (fFormLiftMult + fAttackLiftMult x angle of attack) along the body's up, both ways of the angle;
##           fAttackDiveMult in fAttackLiftMult's place when the plane is inverted; x fGearDownLiftMult with the gear down;
##           x PLANE_FIT_DOWN_LIFT x fEngineOffGlideMulti with the throttle held down (0.68 on the props, 0.07 on the
##           Lazer); at most PLANE_FIT_LIFT_CAP (7.15 g, the Lazer's pull at 85 m/s). No stall angle in the rows (linear
##           to 0.6 rad) and no drag from the angle of attack.
##   thrust  PLANE_FIT_THRUST x fThrust x g x (1 - fThrustFallOff v^2) x the throttle: 1 with the trigger, 0.5 with
##           nothing held in the air (the planes hold their cruise: 51 / 43 / 81 / 50 m/s), 0 with the throttle down or
##           with nothing held on the ground. FITTED over the four (0.16 m/s2 rms). On the ground the thrust builds
##           with the propeller: nothing for 2 s, all of it after 7.4 (props); the Lazer 0.44 of it at once.
##   drag    fInitialDragCoeff x 1.3e-4 x v^2, the cars' own (GtaVehicle applies it); the gear down takes
##           PLANE_FIT_GEAR_DRAG x fGearDownDragV m/s2 whatever the speed above ~30 m/s (3.0 on the Lazer at 46-72 m/s,
##           2.0-2.4 on the Cuban 800 and the Velum at 30), less below (FITTED ramp from PLANE_FIT_GEAR_V0 to _V1)
##   roll    accel = PLANE_FIT_ROLL_K x fRollMult x v x stick - damping x vecTurnRes' roll x v x rate, the damping
##           PLANE_FIT_ROLL_DAMP_ON with the stick held over (the rate builds over 0.5-1.2 s to 330 x fRollMult /
##           vecTurnRes' roll rad/s whatever the speed) and PLANE_FIT_ROLL_DAMP_OFF let go (stops in 0.2-0.4 s)
##   pitch   the stick asks for an angle of attack, PLANE_FIT_AOA_K x fPitchMult / fPitchStabilise, on a spring whose
##           rate is PLANE_FIT_W_K x fPitchStabilise^0.45 x v, damped on the BODY's pitch rate (zeta PLANE_FIT_ZETA):
##           the rate arrives at once and falls back as the angle of attack builds; hands off the nose follows the
##           flight path with a lag and the plane sinks or climbs by its form lift (no trim to 1 g). FITTED form,
##           checked on the eight pitch steps.
##   yaw     the same law on the sideslip with fYawMult / fYawStabilise (INFERRED from the pitch; the rows' 3.6-5.8
##           degrees of slip and 11-27 deg/s kick)
##   side    -PLANE_FIT_SIDE_K x fSideSlipMult x v^2 x slip x |slip| (FITTED: 0.42 / 0.2 for 0.05 / 0.02)
##   ground  the brake PLANE_FIT_BRAKE_G g while rolling forward; at rest and backward it is reverse thrust,
##           PLANE_FIT_REVERSE of the full thrust (the game's planes back up on the brake); rolling PLANE_FIT_ROLL_RES x v,
##           at most PLANE_FIT_ROLL_MAX (Stuntplane 0.9-1.3 m/s2 at 10-15 m/s, Titan 1.2 at 19-25)
const PLANE_FIT_THRUST := 1.05
const PLANE_FIT_NEUTRAL := 0.5
const PLANE_FIT_LIFT_CAP := 70.2
const PLANE_FIT_DOWN_LIFT := 0.68
const PLANE_FIT_GEAR_DRAG := 30.0
const PLANE_FIT_GEAR_V0 := 8.0
const PLANE_FIT_GEAR_V1 := 30.0
const PLANE_FIT_ROLL_K := 12.2
const PLANE_FIT_ROLL_DAMP_ON := 0.037
const PLANE_FIT_ROLL_DAMP_OFF := 0.11
const PLANE_FIT_AOA_K := 0.252
const PLANE_FIT_W_K := 2.73
const PLANE_FIT_W_POW := 0.45
const PLANE_FIT_ZETA := 1.7
const PLANE_FIT_SIDE_K := 9.0
const PLANE_FIT_BRAKE_G := 0.5
const PLANE_FIT_REVERSE := 0.43
const PLANE_FIT_ROLL_RES := 0.09
const PLANE_FIT_ROLL_MAX := 1.25
## the propeller's run-up on the ground: revs gained a second under throttle, the revs below which it gives no thrust
const PLANE_FIT_REV_RATE := 0.135
const PLANE_FIT_REV_IDLE := 0.28
## a jet (no propeller bone): the share of its thrust at once, its revs a second
const PLANE_FIT_JET_AT_ONCE := 0.44
const PLANE_FIT_JET_REV_RATE := 0.22

## The lift along the body's up, m/s2.
static func plane_lift_fit(vf: float, aoa: float, form: float, attack: float) -> float:
	return clampf(G * vf * vf * (form + attack * aoa), -PLANE_FIT_LIFT_CAP, PLANE_FIT_LIFT_CAP)

## The throttle the triggers ask for (0..1 of the thrust).
static func plane_throttle_fit(throttle: float, brake: float, grounded: bool) -> float:
	if grounded:
		return clampf(throttle, 0.0, 1.0)
	return clampf(PLANE_FIT_NEUTRAL + (1.0 - PLANE_FIT_NEUTRAL) * throttle - PLANE_FIT_NEUTRAL * brake, 0.0, 1.0)

## The thrust, m/s2, at the throttle `e` and the airspeed `vf`.
static func plane_thrust_fit(e: float, vf: float, thrust: float, falloff: float) -> float:
	return PLANE_FIT_THRUST * thrust * G * e * clampf(1.0 - falloff * vf * vf, 0.0, 1.0)

## The roll's angular acceleration (+ = to the right), rad/s2, from the stick (+ right) and the roll rate (+ right).
static func plane_roll_fit(stick: float, rate: float, vf: float, roll_mult: float, turn_res_roll: float) -> float:
	var u := clampf(stick, -1.0, 1.0)
	return PLANE_FIT_ROLL_K * roll_mult * vf * u - lerpf(PLANE_FIT_ROLL_DAMP_OFF, PLANE_FIT_ROLL_DAMP_ON, absf(u)) * turn_res_roll * vf * rate

## The pitch's (and, on the sideslip, the yaw's) angular acceleration: the angle asked for against the angle there is,
## damped on the body's rate.
## Round 2: past PLANE_FIT_AOA_MAX of angle of attack (`limit`) the nose is pushed back toward it, PLANE_FIT_AOA_STIFF
## times as hard as the stick's own spring (MEASURED on the Titan's `pstall`: at full stick and 20.5 m/s it mushes down at
## 21.5-22.6 degrees of angle of attack carrying 0.98 of its weight, where 0.252 x fPitchMult / fPitchStabilise asks for
## 40 and ours went to 45-75; the stiffness FITTED on that row). Below the limit nothing changes: a pull-up at speed
## flies at 5-12 degrees, and the Stuntplane's and the Mammatus's full stick asks for 20.6. A cap on what the stick asks
## for was tried first and dropped: it took a quarter off the Lazer's pitch rate. QC_OLD_PLANE_1112B=1: no limit.
const PLANE_FIT_AOA_MAX := 0.38
const PLANE_FIT_AOA_STIFF := 8.0

static func plane_angle_fit(stick: float, angle: float, rate: float, vf: float, mult: float, stab: float, limit := INF) -> float:
	var s := maxf(absf(stab), 1e-6)
	var w := PLANE_FIT_W_K * pow(s, PLANE_FIT_W_POW) * vf
	var cmd := PLANE_FIT_AOA_K * absf(mult) / s * clampf(stick, -1.0, 1.0)
	var over := maxf(absf(angle) - limit, 0.0) * signf(angle)
	return w * w * (cmd - angle - PLANE_FIT_AOA_STIFF * over) - 2.0 * PLANE_FIT_ZETA * w * rate

static func _plane_fit(v: GtaVehicle, dt: float) -> void:
	var fd := sub_of(v.hd, "CFlyingHandlingData")
	var b := v.global_basis
	var fwd := -b.z
	var lv := b.inverse() * v.linear_velocity
	var vf := maxf(-lv.z, 0.0)                     # forward airspeed
	var q := vf * vf
	var spin := clampf(v.rotor_spin, 0.0, 1.0)
	var pw := power(v)
	var grounded := v.wheels.any(func(w): return w["contact"])
	v.air["air_t"] = 0.0 if grounded else float(v.air.get("air_t", 0.0)) + dt
	# the engine: the revs follow the throttle on the ground; in the air they are up
	var jet := v.model == null or v.model.bone_index("prop_1") < 0
	var revs := float(v.air.get("revs", 0.0))
	if not grounded:
		revs = 1.0
	else:
		revs = move_toward(revs, 1.0 if v.throttle > 0.01 else 0.0, dt * (PLANE_FIT_JET_REV_RATE if jet else PLANE_FIT_REV_RATE))
	v.air["revs"] = revs
	var rf := lerpf(PLANE_FIT_JET_AT_ONCE, 1.0, revs) if jet else clampf((revs - PLANE_FIT_REV_IDLE) / (1.0 - PLANE_FIT_REV_IDLE), 0.0, 1.0)
	var thrust_k := f(fd, "fThrust", 0.5)
	var fall := f(fd, "fThrustFallOff", 0.0)
	var e := plane_throttle_fit(v.throttle, v.brake, grounded)
	v.apply_central_force(fwd * plane_thrust_fit(e, vf, thrust_k, fall) * rf * spin * pw * v.mass)
	if grounded:
		var vs := -lv.z
		var along := -clampf(PLANE_FIT_ROLL_RES * vs, -PLANE_FIT_ROLL_MAX, PLANE_FIT_ROLL_MAX)
		var brk := clampf(v.brake, 0.0, 1.0)
		if brk > 0.0 and not v.hold_still:
			if vs > 0.5:
				along -= PLANE_FIT_BRAKE_G * G * brk
			else:
				along -= PLANE_FIT_REVERSE * plane_thrust_fit(1.0, 0.0, thrust_k, fall) * brk * spin * pw
		var flat := Vector3(fwd.x, 0.0, fwd.z).normalized()
		v.apply_central_force(flat * along * v.mass)
		# (GtaVehicle presses every vehicle on its wheels down with its speed, the cars' downforce: not a plane's)
		v.apply_force(b.y * VehicleHandling.DOWNFORCE_K * (1.0 + v.hd.downforce_mod) * v.mass * v.linear_velocity.length_squared(),
			v.global_transform * v.center_of_mass - v.global_position)
	# lift
	var aoa := atan2(-lv.y, maxf(vf, 0.1))          # + = the nose above the flight path
	var form := f(fd, "fFormLiftMult", 1e-4)
	var attack := f(fd, "fAttackLiftMult", 0.02)
	if b.y.y < 0.0:
		attack = f(fd, "fAttackDiveMult", attack)   # (inverted)
	var lift_k := f(fd, "fGearDownLiftMult", 1.0) if v.gear_down else 1.0
	var down := maxf(clampf(v.brake, 0.0, 1.0), 0.0 if pw > 0.0 else 1.0 - spin)
	lift_k *= lerpf(1.0, PLANE_FIT_DOWN_LIFT * f(fd, "fEngineOffGlideMulti", 1.0), down)
	v.apply_central_force(b.y * plane_lift_fit(vf, aoa, form, attack) * lift_k * v.mass)
	# sideslip
	var beta := atan2(lv.x, maxf(vf, 0.1))          # + = sliding to the right
	v.apply_central_force(-b.x * PLANE_FIT_SIDE_K * f(fd, "fSideSlipMult", 0.05) * q * beta * absf(beta) * v.mass)
	if v.gear_down:
		v.apply_central_force(-v.linear_velocity.normalized() * PLANE_FIT_GEAR_DRAG * f(fd, "fGearDownDragV", 0.0)
			* clampf((vf - PLANE_FIT_GEAR_V0) / (PLANE_FIT_GEAR_V1 - PLANE_FIT_GEAR_V0), 0.0, 1.0) * v.mass)
	# controls
	var ctl := control_left(v, fd)
	var la := b.inverse() * v.angular_velocity     # x pitch (+ nose up), y yaw (+ nose left), z roll (+ to the left)
	var tr := v3(fd, "vecTurnRes", Vector3(0.2, 0.7, 0.5))   # GTA (pitch x, roll y, yaw z)
	var roll_acc := plane_roll_fit(v.roll_in * ctl, -la.z, vf, f(fd, "fRollMult", 0.0045), tr.y)
	var pitch_acc := plane_angle_fit(-v.pitch_in * ctl, aoa, la.x, vf, f(fd, "fPitchMult", 0.0014), f(fd, "fPitchStabilise", 0.0014),
		INF if _fit_flag("QC_OLD_PLANE_1112B") else PLANE_FIT_AOA_MAX)
	# (+ rudder: the nose to the right of the flight path, a sideslip below zero)
	var yaw_acc := plane_angle_fit(-v.steer * ctl, beta, la.y, vf, f(fd, "fYawMult", -0.001), f(fd, "fYawStabilise", 0.002))
	v.apply_torque(b * (Vector3(pitch_acc, yaw_acc, -roll_acc) * v.inertia))

## The plane model before the vehicles round 10-26 (QC_OLD_PLANE=1).
static func _plane_old(v: GtaVehicle, dt: float) -> void:
	var fd := sub_of(v.hd, "CFlyingHandlingData")
	var b := v.global_basis
	var fwd := -b.z
	var lv := b.inverse() * v.linear_velocity
	var vf := maxf(-lv.z, 0.0)                     # forward airspeed
	var spin := clampf(v.rotor_spin, 0.0, 1.0)
	# fThrustFallOff (INFERRED): the thrust falls off with the airspeed squared, to none at 1 / sqrt(falloff) (Lazer
	# 91 m/s, Cuban 800 / Titan 100 m/s, Shamal 105 m/s): the planes' top speeds
	var fall := 1.0 if _env_flag("QC_PLANE_NO_FALLOFF") else clampf(1.0 - f(fd, "fThrustFallOff", 0.0) * vf * vf, 0.0, 1.0)
	v.apply_central_force(fwd * v.throttle * f(fd, "fThrust", 0.5) * v.mass * G * spin * fall)
	# lift: form lift x v^2, plus angle of attack (body pitch vs flight path)
	var aoa := atan2(-lv.y, maxf(vf, 0.1))
	var lift := (f(fd, "fFormLiftMult", 1e-4) * PLANE_LIFT_K + f(fd, "fAttackLiftMult", 0.02) * PLANE_AOA_K * clampf(aoa, -0.3, 0.3)) * vf * vf
	if v.gear_down:
		lift *= f(fd, "fGearDownLiftMult", 1.0)
	v.apply_central_force(b.y * lift * v.mass)
	var q := vf * vf
	v.apply_torque(b.x * (-v.pitch_in) * f(fd, "fPitchMult", 0.0014) * PLANE_CTRL_K * q * v.inertia.x)
	v.apply_torque(b.z * (-v.roll_in) * f(fd, "fRollMult", 0.0045) * PLANE_CTRL_K * q * v.inertia.z)
	v.apply_torque(b.y * v.steer * f(fd, "fYawMult", -0.001) * PLANE_CTRL_K * q * v.inertia.y)
	# weathervane: the nose follows the flight path (fSideSlipMult)
	v.apply_torque(b.y * (lv.x) * f(fd, "fSideSlipMult", 0.05) * vf * v.inertia.y * 0.05)
	var drag := f(fd, "fMoveRes", 0.015) + (f(fd, "fGearDownDragV", 0.05) if v.gear_down else 0.0)
	v.apply_central_force(-v.linear_velocity * v.linear_velocity.length() * drag * 0.01 * v.mass)
	air_damping(v, fd, true)
