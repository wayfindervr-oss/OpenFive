class_name PoliceArrival
extends RefCounted
## Police arrival round (11-04): how a responding unit arrives, gets out and closes in (converter/FORMATS.md "Police
## arrival round (11-04)"). The 11-04 headset video: the cars stopped dead on the lane ("no actual motion for the vehicle
## slowing down"), the officers appeared standing outside at once, and two came out through the wall of a shed on the
## Del Perro Pier deck before the bust (4:12). Static helpers here, used by PoliceDispatch:
##   approach   within APPROACH_M of the player (or of the stop) the car leaves the rails for the vehicle physics
##              (GtaVehicle: its handling's brakes, suspension pitch, tyres), driven along its route by pure pursuit
##              as the traffic's near cars are; its target speed is the lane's pursuit speed capped by the speed it can
##              still stop from at the stop point (approach_speed): it brakes late and hard, as the game's units do,
##              the nose dipping under the brake (GtaVehicle BRAKE_PITCH_K) and stops on the handbrake
##   seated     the officers sit in their seats (the layout's seat clips, veh@std@ds@base / ps@base sit) from SEAT_M,
##              so the get-out clips start from where they sit
##   exit       each officer gets out through its own door with its seat's exit clip set (seat_clips.json "entry" /
##              "entry_ps": vehiclelayouts.meta's entry point of the seat -> ExitClipSetMap -> veh@std@ds@enter_exit,
##              veh@std@ps@enter_exit ...): get_out_to_run when it will run on to the player, get_out when it stops
##              near the car; the door swings open with the clip and stays open (the game's officers leave theirs open)
##   steering   on foot every step is swept with a capsule against the world (map collision, vehicles): the officer
##              slides along a wall and, when the way ahead is shut, turns to the first open heading either side
##              (detour); officers keep apart (SEP_M). Before, the officers moved by setting their position: nothing
##              stopped them, and where the walk network has no nodes (the pier deck: navmesh footpaths only) they
##              went straight through buildings.
## QC_OLD_POLICE_ARRIVE=1 / QC_OLD_POLICE_EXIT=1 / QC_OLD_POLICE_PATH=1: the old dead stop / instant placement /
## position-only movement, for A/B.

static var OLD_ARRIVE := OS.get_environment("QC_OLD_POLICE_ARRIVE") == "1"
static var OLD_EXIT := OS.get_environment("QC_OLD_POLICE_EXIT") == "1"
static var OLD_PATH := OS.get_environment("QC_OLD_POLICE_PATH") == "1"
static var DBG := OS.get_environment("QC_DBG") == "1"   ## (diagnostic prints)
## Police round 2 (11-05): the seated officers' heavy_brake under a hard brake (QC_OLD_POLICE_HEAVY_BRAKE=1: the sit
## clip throughout); a driver whose door is blocked shuffles across and gets out of the passenger's door
## (QC_OLD_POLICE_SHUFFLE=1: it gets out of its own door into what blocks it).
static var OLD_HEAVY_BRAKE := OS.get_environment("QC_OLD_POLICE_HEAVY_BRAKE") == "1"
static var OLD_SHUFFLE := OS.get_environment("QC_OLD_POLICE_SHUFFLE") == "1"
const HEAVY_BRAKE_DECEL := 4.5   ## INFERRED: m/s^2 of deceleration (~0.45 g) that sets the riders bracing
const HEAVY_BRAKE_V := 4.0       ## INFERRED: m/s, not in the last creep to the stop
const BRACE_BLEND := 0.2         ## INFERRED: the blend into and out of heavy_brake
const SHUFFLE_AFTER_S := 0.5     ## INFERRED: the shuffling driver starts this long after the passenger began its exit

const APPROACH_M := 70.0      ## INFERRED: the car leaves the rails for the physics this close to the player or its stop
const SEAT_M := 90.0          ## INFERRED: the officers are seated (seen) in the car this close to the player
const ARRIVE_DECEL := 7.0     ## INFERRED: m/s^2 the stop is planned on (a firm, late stop: ~0.7 g; the car's own brake
                              ## at full pedal is harder, so the planned stop is always reached)
const STOPPED_V := 0.5        ## m/s: stopped
const STUCK_S := 3.0          ## a car held this long short of its stop arrives where it is
const EXIT_STAGGER_S := 0.35  ## INFERRED: the passenger starts getting out up to this after the driver
const RUN_ON_M := 6.0         ## INFERRED: an officer whose target is this much past its engage range gets out to run
const REST_FREEZE_S := 2.0    ## an arrived car at rest this long (its officers out) is frozen again where it stands

## The speed the car may still have at `d_stop` m before its stop point to stop there at `decel` (v^2 = 2 a d), at
## most `cruise`.
static func approach_speed(cruise: float, d_stop: float, decel: float) -> float:
	if d_stop <= 0.0:
		return 0.0
	return minf(cruise, sqrt(2.0 * maxf(decel, 0.5) * d_stop))

## Throttle / brake for a target speed (the traffic's physics drive: TrafficPopulation._drive_physics), the brake
## firmer on the arrival (gain 0.6): [throttle, brake].
static func pedals(vt: float, v: float) -> Vector2:
	var e := vt - v
	var th := clampf(e * 0.4 + 0.1, 0.0, 1.0) if e > -0.3 and vt > 0.05 else 0.0
	var br := clampf(-e * 0.6, 0.0, 1.0) if e < -0.6 else 0.0
	if vt <= 0.05 and v > STOPPED_V:
		br = 1.0
	return Vector2(th, br)

# -- seats and exit clips ----------------------------------------------------------------------------------------

const ANIMS := "res://gamedata/anims"
const STD_EXIT := ["veh@std@ds@enter_exit", "veh@std@ps@enter_exit"]
const STD_SIT := ["veh@std@ds@base", "veh@std@ps@base"]
const SEAT_BONES := ["seat_dside_f", "seat_pside_f"]
const DOOR_BONES := ["door_dside_f", "door_pside_f"]
static var _plans := {}       ## "model/seat" -> plan
static var _clips := {}       ## path -> Animation (null: missing)

## The seat's exit plan: {"exit": dict, "sit": dict, "door": bone ("" none), "seat": bone}; {} when the car has no
## such seat. The layout's own exit dictionary of the seat's entry point (seat_clips.json "entry" for the driver,
## "entry_ps" for the front passenger), the standard car's where that one has no get_out (the SWAT Granger's
## veh@van@granger@*@enter_exit hold only the jack clips: ASSUMED close, as VehicleDriver.EE_FALLBACK).
static func plan(car: GtaVehicle, seat: int) -> Dictionary:
	if car == null or car.model == null or seat < 0 or seat > 1:
		return {}
	var key := "%s/%d" % [car.model_name, seat]
	if _plans.has(key):
		return _plans[key]
	VehicleDriver._load_seat_clips()
	var sc: Dictionary = VehicleDriver._seat_clips
	var lay := str((sc.get("models", {}) as Dictionary).get(car.model_name, ""))
	var e: Dictionary = (sc.get("entry" if seat == 0 else "entry_ps", {}) as Dictionary).get(lay, {})
	var exit_d := str(e.get("exit", e.get("entry", "")))
	if exit_d == "" or not ResourceLoader.exists(ANIMS.path_join(exit_d).path_join("get_out.tres")):
		exit_d = STD_EXIT[seat]
	var sit_d: String = STD_SIT[seat]
	for s in (sc.get("layouts", {}) as Dictionary).get(lay, []):
		if int(s.get("seat", -1)) == seat and ResourceLoader.exists(ANIMS.path_join(str(s.get("dict", ""))).path_join("sit.tres")):
			sit_d = str(s["dict"])
	var door := str(e.get("door", DOOR_BONES[seat]))
	if car.model.bone_index(door) < 0:
		door = ""
	var bone: String = SEAT_BONES[seat]
	var p := {}
	if car.model.bone_index(bone) >= 0 and ResourceLoader.exists(ANIMS.path_join(exit_d).path_join("get_out.tres")):
		p = {"exit": exit_d, "sit": sit_d, "door": door, "seat": bone}
	_plans[key] = p
	return p

static func clip_path(dict_name: String, clip: String) -> String:
	return ANIMS.path_join(dict_name).path_join(clip + ".tres")

## The plan's clips as threaded requests (the unit's spawn: they are in long before it arrives).
static func want(p: Dictionary) -> void:
	if p.is_empty():
		return
	var paths: Array = []
	for c in [[p["sit"], "sit"], [p["exit"], "get_out"], [p["exit"], "get_out_to_run"], [p["sit"], "heavy_brake"], [p["exit"], "shuffle_seat"]]:
		var path := clip_path(str(c[0]), str(c[1]))
		if not _clips.has(path) and ResourceLoader.exists(path):
			paths.append(path)
	ClipFeed.want(paths, "Animation", false, true)

## A clip now (ClipFeed: a finished request taken, else loaded here; never waits on the loader queue).
static func clip(dict_name: String, name: String) -> Animation:
	var path := clip_path(dict_name, name)
	if not _clips.has(path):
		_clips[path] = ClipFeed.now(path) as Animation if ResourceLoader.exists(path) else null
	return _clips[path]

## Where a seated ped stands its origin (the car's frame): the seat bone, less the ped's root height (the traffic's
## seated drivers: TrafficPopulation, AmbientPed.root_height).
static func seated_local(car: GtaVehicle, p: Dictionary, root_h: float) -> Transform3D:
	return Transform3D(Basis(), car.model.bone_position(str(p["seat"])) - Vector3(0, root_h, 0))

const VehicleJackScript := preload("res://scripts/vehicles/vehicle_jack.gd")

## The clip's mover at t (VehicleJack.mover: the clip metadata's root motion, Godot axes).
static func mover(a: Animation, t: float) -> Transform3D:
	return VehicleJackScript.mover(a, t)

## The clip's frame: its first mover (the seated root) on the seated ped (as VehicleJack's anchor).
static func anchor(seated_global: Transform3D, a: Animation) -> Transform3D:
	return Transform3D(Basis(seated_global.basis.get_rotation_quaternion()), seated_global.origin) * mover(a, 0.0).affine_inverse()

## Where clip `a` played from `start` (the ped's global transform at its first frame) leaves the ped.
static func clip_end(start: Transform3D, a: Animation) -> Transform3D:
	return anchor(start, a) * mover(a, a.length)

## Police round 2: whether a driver seated at `seated` should shuffle across: 0 its own way out is open (the capsule
## where its exit clip `exit_a` leaves it and at the door's reach, half as far out again, clear of the world), 1 shut
## and the passenger door's open (shuffle_a's end, then `ps_exit_a` from there), -1 both shut (it gets out of its own
## door as before).
static func shuffle_wanted(space: PhysicsDirectSpaceState3D, seated: Transform3D, exit_a: Animation, shuffle_a: Animation,
		ps_exit_a: Animation, ex: Array[RID]) -> int:
	if not way_shut(space, seated.origin, clip_end(seated, exit_a).origin, ex):
		return 0
	if shuffle_a == null or ps_exit_a == null:
		return -1
	var across := clip_end(seated, shuffle_a)
	return -1 if way_shut(space, across.origin, clip_end(across, ps_exit_a).origin, ex) else 1

static func way_shut(space: PhysicsDirectSpaceState3D, seat: Vector3, end: Vector3, ex: Array[RID]) -> bool:
	var reach := end + (end - seat) * 0.5
	reach.y = end.y
	return blocked_at(space, end, ex, 0.2) or blocked_at(space, reach, ex, 0.2)

## The door's opening while get_out plays (VehicleDriver's get_out curve: INFERRED timings, the door's own clips are
## not exported); it stays open once the clip is past it.
static func door_amount(f: float) -> float:
	return smoothstep(0.05, 0.45, f)

# -- steering on foot -----------------------------------------------------------------------------------------------

const CAP_R := 0.3            ## the officer's capsule (AmbientPed.set_collider's radius is 0.28)
const CAP_BOTTOM := 0.45      ## its bottom over the feet: kerbs and steps under it are stepped over (INFERRED)
const CAP_TOP := 1.7
const LOOK_M := 1.2           ## the way ahead swept before each step
const DETOUR_HOLD_S := 0.6    ## a detour heading is kept this long
const DETOUR_ANGLES := [35.0, 70.0, 105.0, 140.0]
const SEP_M := 0.8            ## officers keep this far apart (INFERRED: two capsules and a little)
const SKIN_M := 0.03          ## a blocked step stops this short of the contact
static var _shape: CapsuleShape3D

static func capsule() -> CapsuleShape3D:
	if _shape == null:
		_shape = CapsuleShape3D.new()
		_shape.radius = CAP_R
		_shape.height = CAP_TOP - CAP_BOTTOM
	return _shape

static func _params(feet: Vector3, motion: Vector3, exclude: Array[RID]) -> PhysicsShapeQueryParameters3D:
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = capsule()
	q.transform = Transform3D(Basis(), feet + Vector3.UP * (CAP_BOTTOM + (CAP_TOP - CAP_BOTTOM) * 0.5))
	q.motion = motion
	q.collision_mask = 1
	q.exclude = exclude
	return q

## The share (0..1) of `motion` the capsule standing at `feet` can move before it touches something; 1 when it was
## already touching at the start (it may walk out of what it stands in: a ped put down against a wall).
static func sweep(space: PhysicsDirectSpaceState3D, feet: Vector3, motion: Vector3, exclude: Array[RID]) -> float:
	if motion.length_squared() < 1e-8:
		return 1.0
	var r := space.cast_motion(_params(feet, motion, exclude))
	if r.size() < 2:
		return 1.0
	# (a capsule starting in contact sweeps "free" into what it touches: the end checked)
	if float(r[0]) >= 1.0 and not blocked_at(space, feet + motion, exclude, CAP_R * 0.9):
		return 1.0
	if float(r[1]) <= 0.0 or float(r[0]) >= 1.0:
		# touching at the start: free to step away from what it touches, not into it
		var info := space.get_rest_info(_params(feet, Vector3.ZERO, exclude))
		if info.is_empty():
			return 1.0
		# (away: from the contact point to the capsule's axis; the normal's sign is the solver's)
		var n: Vector3 = feet - (info.get("point", feet) as Vector3)
		n.y = 0.0
		return 1.0 if motion.dot(n) >= 0.0 else 0.0
	return float(r[0])

## The capsule standing at `feet` overlaps something (a spot inside a wall). `radius` < CAP_R: a thinner core
## (inside, not just touching).
static func blocked_at(space: PhysicsDirectSpaceState3D, feet: Vector3, exclude: Array[RID], radius := CAP_R) -> bool:
	var q := _params(feet, Vector3.ZERO, exclude)
	if radius < CAP_R:
		var c := CapsuleShape3D.new()
		c.radius = radius
		c.height = maxf(CAP_TOP - CAP_BOTTOM, radius * 2.0)
		q.shape = c
	return not space.intersect_shape(q, 1).is_empty()

## The heading to walk on towards flat direction `want` from `feet`: `want` when its LOOK_M is open, else the first
## open one at DETOUR_ANGLES either side (`side`: +1 / -1 tried first; 0: both by turn); Vector3.ZERO when all are
## shut. Returns [heading, side used].
static func heading(space: PhysicsDirectSpaceState3D, feet: Vector3, want: Vector3, exclude: Array[RID], side := 0) -> Array:
	if sweep(space, feet, want * LOOK_M, exclude) >= 0.999:
		return [want, 0]
	# a side kept: all its headings first (round the obstacle one way, not swinging between its two sides)
	var order: Array = []
	if side != 0:
		for ang in DETOUR_ANGLES:
			order.append([ang, side])
		for ang in DETOUR_ANGLES:
			order.append([ang, -side])
	else:
		for ang in DETOUR_ANGLES:
			order.append([ang, 1])
			order.append([ang, -1])
	for o in order:
		var d := want.rotated(Vector3.UP, deg_to_rad(float(o[0])) * float(o[1]))
		if sweep(space, feet, d * LOOK_M, exclude) >= 0.999:
			return [d, int(o[1])]
	return [Vector3.ZERO, 0]

## The step `motion` (flat) from `feet` against the world: as far as it goes, then the rest slid along what it met
## (its normal flattened). The new feet position (height unchanged: the ground snap follows).
static func slide(space: PhysicsDirectSpaceState3D, feet: Vector3, motion: Vector3, exclude: Array[RID]) -> Vector3:
	var f := sweep(space, feet, motion, exclude)
	if f >= 0.999:
		return feet + motion
	var ml := motion.length()
	var at := feet + motion * maxf(f - SKIN_M / maxf(ml, 1e-4), 0.0)   # (stops SKIN_M short: never resting in contact)
	# (the contact's normal: the capsule a little further on, where it touches)
	var info := space.get_rest_info(_params(at + motion * 0.05, Vector3.ZERO, exclude))
	var n: Vector3 = info.get("normal", Vector3.ZERO) if not info.is_empty() else Vector3.ZERO
	n.y = 0.0
	if n.length_squared() < 1e-4:
		return at
	n = n.normalized()
	var rest := motion * (1.0 - f)
	rest -= n * rest.dot(n)
	if rest.length_squared() < 1e-6:
		return at
	var f2 := sweep(space, at, rest, exclude)
	if f2 >= 0.999:
		return at + rest
	return at + rest * maxf(f2 - SKIN_M / maxf(rest.length(), 1e-4), 0.0)

## The push away from the other officers within SEP_M of `p` (flat; their sum, each by how far inside SEP_M).
static func separation(p: Vector3, others: Array) -> Vector3:
	var push := Vector3.ZERO
	for q in others:
		var d := Vector3(p.x - (q as Vector3).x, 0.0, p.z - (q as Vector3).z)
		var l := d.length()
		if l < SEP_M and l > 1e-3:
			push += d / l * (SEP_M - l) / SEP_M
	return push
