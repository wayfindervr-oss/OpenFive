class_name VehicleRecording
extends RefCounted
## A vehicle recording (carrec .yvr, converter/gta5/yvr.py ->
## gamedata/recordings/<set><nnn>.json): timed samples of the recorded
## vehicle's position, velocity and orientation (right / forward vectors), plus
## steering, throttle, brake and handbrake. START_PLAYBACK_RECORDED_VEHICLE
## plays it back; GET_POSITION / ROTATION_OF_VEHICLE_RECORDING_AT_TIME query it.
##
## Sampling between two samples: position by cubic Hermite with the stored
## velocities (the samples are ~130 ms apart, so straight lines would cut
## corners), orientation by slerp. Coordinates stay in GTA world space
## (X east, Y north, Z up); to_godot() converts a sample.

const DIR := "res://gamedata/recordings"

static var _cache := {}  # name -> VehicleRecording (null when not exported)

var rec_name := ""
var duration := 0.0          # seconds
var times := PackedFloat32Array()
var rows: Array = []         # per sample: [t, px, py, pz, vx, vy, vz, rx, ry, rz, fx, fy, fz, steer, throttle, brake, handbrake]

## "<set><nnn>" as the game names the file (alprologue003).
static func file_name(set_name: String, n: int) -> String:
	return "%s%03d" % [set_name.to_lower(), n]

static func exists(set_name: String, n: int) -> bool:
	return FileAccess.file_exists(DIR.path_join(file_name(set_name, n) + ".json"))

static func get_recording(set_name: String, n: int) -> VehicleRecording:
	var nm := file_name(set_name, n)
	if _cache.has(nm):
		return _cache[nm]
	var r: VehicleRecording = null
	var t := FileAccess.get_file_as_string(DIR.path_join(nm + ".json"))
	if not t.is_empty():
		var doc = JSON.parse_string(t)
		if doc is Dictionary and not (doc.get("rows", []) as Array).is_empty():
			r = VehicleRecording.new()
			r.rec_name = nm
			r.rows = doc["rows"]
			r.duration = float(doc.get("duration", r.rows[-1][0]))
			for row in r.rows:
				r.times.push_back(float(row[0]))
	_cache[nm] = r
	return r

func _v(row: Array, i: int) -> Vector3:
	return Vector3(row[i], row[i + 1], row[i + 2])

## {pos, vel, right, forward, up (GTA vectors), steer, throttle, brake, handbrake} at t seconds (clamped).
func sample(t: float) -> Dictionary:
	t = clampf(t, 0.0, duration)
	var j := times.bsearch(t, true)
	var i := maxi(j - 1, 0)
	j = mini(j, rows.size() - 1)
	if times[j] < t:
		i = j
	var a: Array = rows[i]
	var b: Array = rows[j]
	var dt := float(b[0]) - float(a[0])
	var f := 0.0 if dt <= 1e-6 else (t - float(a[0])) / dt
	var p0 := _v(a, 1)
	var p1 := _v(b, 1)
	var v0 := _v(a, 4)
	var v1 := _v(b, 4)
	var pos := p0 if dt <= 1e-6 else _hermite(p0, v0 * dt, p1, v1 * dt, f)
	var q0 := _quat(_v(a, 7), _v(a, 10))
	var q1 := _quat(_v(b, 7), _v(b, 10))
	var q := q0.slerp(q1, f)
	var bs := Basis(q)
	return {"pos": pos, "vel": v0.lerp(v1, f), "right": bs.x, "forward": bs.y, "up": bs.z,
		"steer": lerpf(a[13], b[13], f), "throttle": lerpf(a[14], b[14], f), "brake": lerpf(a[15], b[15], f),
		"handbrake": int(a[16])}

static func _hermite(p0: Vector3, m0: Vector3, p1: Vector3, m1: Vector3, f: float) -> Vector3:
	var f2 := f * f
	var f3 := f2 * f
	return p0 * (2.0 * f3 - 3.0 * f2 + 1.0) + m0 * (f3 - 2.0 * f2 + f) + p1 * (-2.0 * f3 + 3.0 * f2) + m1 * (f3 - f2)

## GTA rotation from the stored right / forward vectors (up = right x forward).
static func _quat(right: Vector3, fwd: Vector3) -> Quaternion:
	var r := right.normalized()
	var u := r.cross(fwd).normalized()
	var fw := u.cross(r).normalized()
	return Basis(r, fw, u).get_rotation_quaternion()

## GTA rotation (x pitch, y roll, z yaw, degrees, rotation order 2) of a sample:
## what GET_ROTATION_OF_VEHICLE_RECORDING_AT_TIME returns.
static func gta_rotation(s: Dictionary) -> Vector3:
	var f: Vector3 = s["forward"]
	var r: Vector3 = s["right"]
	var u: Vector3 = s["up"]
	return Vector3(rad_to_deg(asin(clampf(f.z, -1.0, 1.0))), rad_to_deg(atan2(-r.z, u.z)), rad_to_deg(atan2(-f.x, f.y)))

## Godot transform of a sample (GTA (x, y, z) -> Godot (x, z, -y); the vehicle faces -Z).
static func to_godot(s: Dictionary) -> Transform3D:
	var c := func(v: Vector3) -> Vector3: return Vector3(v.x, v.z, -v.y)
	var right: Vector3 = c.call(s["right"])
	var up: Vector3 = c.call(s["up"])
	var fwd: Vector3 = c.call(s["forward"])
	return Transform3D(Basis(right, up, -fwd), c.call(s["pos"]))
