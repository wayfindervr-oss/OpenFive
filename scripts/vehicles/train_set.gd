class_name TrainSet
extends Node3D
## A train on a GTA track (converter/gta5/trains.py -> gamedata/vehicles/trains.json):
## the carriages of one trains.xml train_config, kinematic, carried along the
## track polyline (trainsN.dat, GTA x y z -> Godot x z -y). Each carriage is
## placed by its two bogies: both bogie points lie on the track, the body is
## oriented front bogie <- rear bogie and raised by carriage_vert_offset; the
## bogie bones turn to the track's local direction, the wheels spin.
##
##   var t := TrainSet.new(); add_child(t)
##   t.setup(trains_json, track_index, "freight_config0", start_distance)
##   t.target_speed = 8.0            # m/s along the track (default: the track's speed)
##
## Speed: accelerates / brakes at ACCEL / DECEL toward target_speed; on tracks
## with stopsAtStations it stops at station points (flag bit 0) for DWELL s.
## Track flags (INFERRED from the data: bit 0 station, bit 2 tunnel; the metro,
## mostly underground, has 1441 of 2250 points with bit 2). Looping tracks
## (first and last points within LOOP_JOIN m) wrap; others stop at the end.

const ACCEL := 0.5          # m/s^2 (FITTED: no reference yet)
const DECEL := 1.0          # m/s^2
const DWELL := 10.0         # s at a station
const LOOP_JOIN := 30.0     # m

var points: PackedVector3Array = []
var flags: PackedInt32Array = []
var cum: PackedFloat64Array = []
var length := 0.0
var looping := false
var stops := false
var braking_dist := 10.0
var target_speed := 8.0
var speed := 0.0
var distance := 0.0          ## the head (front of the first carriage) along the track
var carriages: Array = []    ## [{vehicle, offset (head -> front bogie), bogie_f, bogie_r, flip, vert}]
var gap := 0.1
var _dwell := 0.0
## carriages already spawned, in the config's order (repeats expanded): setup() takes them instead of building
var prebuilt: Array = []
var _last_station := -1

## Track geometry and the carriages of `config_name` (each a GtaVehicle).
func setup(data: Dictionary, track_index: int, config_name: String, start := 0.0) -> bool:
	var t: Dictionary = data["tracks"][track_index]
	points = PackedVector3Array()
	flags = PackedInt32Array()
	for p in t["points"]:
		points.append(Vector3(float(p[0]), float(p[2]), -float(p[1])))
		flags.append(int(p[3]))
	cum = PackedFloat64Array([0.0])
	for i in range(1, points.size()):
		cum.append(cum[i - 1] + points[i].distance_to(points[i - 1]))
	length = cum[cum.size() - 1]
	looping = points.size() > 2 and points[0].distance_to(points[points.size() - 1]) < LOOP_JOIN
	if looping:
		length += points[0].distance_to(points[points.size() - 1])
	stops = bool(t.get("stops_at_stations", false))
	braking_dist = float(t.get("braking_dist", 10.0))
	target_speed = float(t.get("speed", 8.0))
	var cfg: Dictionary = data["configs"].get(config_name, {})
	if cfg.is_empty():
		push_error("TrainSet: no train config %s" % config_name)
		return false
	gap = float(cfg.get("carriage_gap", 0.1))
	var along := 0.0
	for c in cfg["carriages"]:
		for r in int(c.get("repeat", 1)):
			var v: GtaVehicle = null
			if not prebuilt.is_empty():
				# built over earlier frames (TrainTraffic, perf round 2)
				v = prebuilt.pop_front()
				if v.get_parent() != null:
					v.get_parent().remove_child(v)
				add_child(v)
				v.visible = true
			else:
				v = GtaVehicle.new()
				add_child(v)
				if not v.spawn(str(c["model"])):
					v.queue_free()
					continue
			v.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
			v.freeze = true
			v.wait_for_ground = false
			quiet_contacts(v)
			var flip := bool(c.get("flip", false))
			var bf := v.model.bone_position("bogie_f")
			var br := v.model.bone_position("bogie_r")
			var bb: Array = v.model.manifest.get("bbox", [[0, 0, -5], [0, 0, 5]])
			var front_z := minf(float(bb[0][2]), float(bb[1][2]))   # Godot -Z = forward
			var back_z := maxf(float(bb[0][2]), float(bb[1][2]))
			if flip:
				var tmp := bf
				bf = Vector3(-br.x, br.y, -br.z)
				br = Vector3(-tmp.x, tmp.y, -tmp.z)
				var fz := front_z
				front_z = -back_z
				back_z = -fz
			carriages.append({"vehicle": v, "front": along + (bf.z - front_z), "bf": bf, "br": br,
				"flip": flip, "vert": float(c.get("vert_offset", 0.0))})
			along += (back_z - front_z) + gap
	distance = start
	_place()
	return not carriages.is_empty()

## Simulation LOD (11-15): a carriage reports no contacts. GtaVehicle._setup_body gives every vehicle
## contact_monitor with 8 contacts; Godot's physics then runs the narrow phase of every pair a kinematic carriage
## is in (GodotBodyPair3D: two bodies that do not collide still meet "report only" while either reports contacts):
## the coupled carriages against each other, each against the track's and the ground's streamed trimesh, every tick
## while it is within TrainSet.COLLIDE_M. Nothing reads them: GtaVehicle._integrate returns at once for a train
## (no impacts, no scrape, no wake), and no script connects a carriage's body_entered. A vehicle that hits the train
## still meets it with its own contacts (a rigid body against a kinematic one collides whatever the carriage reports).
## QC_OLD_TRAIN_CONTACTS=1: as before.
static var OLD_CONTACTS := OS.get_environment("QC_OLD_TRAIN_CONTACTS") == "1"

static func quiet_contacts(v: RigidBody3D) -> void:
	if OLD_CONTACTS:
		return
	v.contact_monitor = false
	v.max_contacts_reported = 0   # (the server reports up to this whatever the node's monitor: both off)

## The track point (and local direction of travel) at distance s.
func at(s: float) -> Array:
	if looping:
		s = fposmod(s, length)
	else:
		s = clampf(s, 0.0, cum[cum.size() - 1])
	var n := points.size()
	if looping and s > cum[n - 1]:
		var f := (s - cum[n - 1]) / maxf(length - cum[n - 1], 1e-6)
		return [points[n - 1].lerp(points[0], f), (points[0] - points[n - 1]).normalized()]
	var lo := 0
	var hi := n - 1
	while hi - lo > 1:
		var mid := (lo + hi) >> 1
		if cum[mid] <= s:
			lo = mid
		else:
			hi = mid
	var seg := points[hi] - points[lo]
	var f2 := (s - cum[lo]) / maxf(cum[hi] - cum[lo], 1e-6)
	return [points[lo] + seg * f2, seg.normalized()]

## Carriages farther than this leave the physics world (nothing collides
## with them there; a disabled CollisionObject3D is removed from the space)
## and are only placed and drawn.
const COLLIDE_M := 150.0

func _place() -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	for c in carriages:
		var v: GtaVehicle = c["vehicle"]
		if cam:
			var far := cam.global_position.distance_to(v.global_position) > COLLIDE_M
			var pm := Node.PROCESS_MODE_DISABLED if far else Node.PROCESS_MODE_INHERIT
			if v.process_mode != pm:
				v.process_mode = pm
			if far:
				v.model.update_lod(cam.global_position)   # its own _process is off
		var bf: Vector3 = c["bf"]
		var br: Vector3 = c["br"]
		# bogie distances behind the head (the train runs toward increasing s)
		var s_f: float = distance - float(c["front"])
		var s_r: float = s_f - (br.z - bf.z)
		var a: Array = at(s_f)
		var b: Array = at(s_r)
		var pf: Vector3 = a[0]
		var pr: Vector3 = b[0]
		var fwd := (pf - pr).normalized()
		if fwd.length() < 0.5:
			fwd = a[1]
		var up := Vector3.UP - fwd * fwd.dot(Vector3.UP)
		up = up.normalized()
		var right := fwd.cross(up).normalized()
		var basis := Basis(right, up, -fwd)   # model forward is -Z
		if c["flip"]:
			basis = basis.rotated(up, PI)
		var mid := (pf + pr) * 0.5 + up * float(c["vert"])
		var bmid := (bf + br) * 0.5
		var org := mid - basis * Vector3(bmid.x, 0.0, bmid.z)
		v.global_transform = Transform3D(basis, org)
		# bogies follow the track's local direction
		var yaw_f := _yaw_between(fwd, a[1], up)
		var yaw_r := _yaw_between(fwd, b[1], up)
		v.speed = speed
		# bogies and wheels: not at the vlow LOD (sub-pixel at that distance)
		if v.model.lod == "vlow":
			continue
		v.model.set_bone_turn("bogie_f", Vector3.UP, yaw_f if not c["flip"] else yaw_r)
		v.model.set_bone_turn("bogie_r", Vector3.UP, yaw_r if not c["flip"] else yaw_f)
		for i in v.wheels.size():
			var w: Dictionary = v.wheels[i]
			w["spin"] = fposmod(float(w["spin"]) + speed * _frame_dt / maxf(float(w["radius"]), 0.1), TAU)

static func _yaw_between(a: Vector3, b: Vector3, up: Vector3) -> float:
	return atan2(a.cross(b).dot(up), a.dot(b))

var _frame_dt := 0.0

## Once per rendered frame (not per 72 Hz physics tick with catch-up steps):
## the carriages are kinematic and carried along the track, so the motion is
## the same; the headset's CPU-bound frame no longer repeats it up to 8 times.
func _process(dt: float) -> void:
	_frame_dt = dt
	if carriages.is_empty():
		return
	var want := target_speed
	if _dwell > 0.0:
		_dwell -= dt
		want = 0.0
	elif stops:
		var nxt := _next_station(distance)
		if nxt >= 0 and nxt != _last_station:
			var d: float = cum[nxt] - distance
			if d >= 0.0 and d < maxf(braking_dist, speed * speed / (2.0 * DECEL)):
				want = 0.0 if d < 1.0 else minf(want, sqrt(2.0 * DECEL * d))
				if d < 1.0 and speed < 0.2:
					_dwell = DWELL
					_last_station = nxt
	if not looping and distance >= cum[cum.size() - 1]:
		want = 0.0
	speed = move_toward(speed, want, (ACCEL if want > speed else DECEL) * dt)
	distance += speed * dt
	_place()

func _next_station(s: float) -> int:
	for i in range(maxi(0, cum.bsearch(s)), cum.size()):
		if (flags[i] & 1) != 0:
			return i
	return -1

## The track and distance nearest a GTA world point (x, y, z): [track index, s].
static func nearest(data: Dictionary, gta: Vector3, group := "") -> Array:
	var best := [-1, 0.0]
	var bd := INF
	for t in data["tracks"]:
		if group != "" and str(t["config_group"]) != group:
			continue
		var s := 0.0
		var prev: Array = []
		for p in t["points"]:
			if not prev.is_empty():
				s += Vector3(float(p[0]) - float(prev[0]), float(p[1]) - float(prev[1]), float(p[2]) - float(prev[2])).length()
			var d := Vector3(float(p[0]) - gta.x, float(p[1]) - gta.y, float(p[2]) - gta.z).length()
			if d < bd:
				bd = d
				best = [int(t["index"]), s]
			prev = p
	return best

## Distance of a world point from the track polyline (tests).
func distance_to_track(p: Vector3) -> float:
	var best := INF
	for i in range(1, points.size()):
		var a := points[i - 1]
		var b := points[i]
		var ab := b - a
		var f := clampf((p - a).dot(ab) / maxf(ab.length_squared(), 1e-9), 0.0, 1.0)
		best = minf(best, p.distance_to(a + ab * f))
	return best
