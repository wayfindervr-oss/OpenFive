class_name WaypointRoute
extends RefCounted
## A waypoint recording (waypointrec .ywr, converter/gta5/ywr.py ->
## gamedata/waypoints/<name>.json): the points of a route a ped (or a vehicle)
## was recorded moving along, each with a heading, a speed byte and flags.
## REQUEST_WAYPOINT_RECORDING loads it; TASK_FOLLOW_WAYPOINT_RECORDING moves a
## ped along it (WaypointPlayback); WAYPOINT_RECORDING_GET_* query it.
##
## Points are spaced by distance, not time: on foot the speed byte is the move
## blend ratio x 64 (1 walk, 2 run, 3 sprint), which sets the playback speed.
## Coordinates stay in GTA world space (X east, Y north, Z up).

const DIR := "res://gamedata/waypoints"
const FLAG_VEHICLE := 0x80
const MBR_SCALE := 64.0
const VEHICLE_SPEED_SCALE := 0.25  # m/s per speed byte on vehicle routes (hypothesis, converter/gta5/ywr.py)

static var _cache := {}  # name -> WaypointRoute (null when not exported)

var route_name := ""
var vehicle := false
var points := PackedVector3Array()   # GTA world
var headings := PackedFloat32Array()  # degrees, GTA convention
var speeds := PackedByteArray()       # raw speed byte
var flags := PackedByteArray()
var cumulative := PackedFloat32Array()  # distance along the route at each point (m)

static func exists(route: String) -> bool:
	return FileAccess.file_exists(DIR.path_join(route.to_lower() + ".json"))

static func get_route(route: String) -> WaypointRoute:
	var nm := route.to_lower()
	if _cache.has(nm):
		return _cache[nm]
	var r: WaypointRoute = null
	var t := FileAccess.get_file_as_string(DIR.path_join(nm + ".json"))
	if not t.is_empty():
		var doc = JSON.parse_string(t)
		if doc is Dictionary and not (doc.get("rows", []) as Array).is_empty():
			r = from_rows(nm, doc["rows"], bool(doc.get("vehicle", false)))
	_cache[nm] = r
	return r

## A route from exported rows ([x, y, z, heading, speed byte, flags, ...]).
static func from_rows(nm: String, rows: Array, is_vehicle := false) -> WaypointRoute:
	var r := WaypointRoute.new()
	r.route_name = nm
	r.vehicle = is_vehicle
	var d := 0.0
	for row in rows:
		var p := Vector3(row[0], row[1], row[2])
		if not r.points.is_empty():
			d += r.points[-1].distance_to(p)
		r.points.push_back(p)
		r.headings.push_back(float(row[3]))
		r.speeds.push_back(int(row[4]))
		r.flags.push_back(int(row[5]))
		r.cumulative.push_back(d)
	return r

## Registers a route without a file (tests).
static func put(nm: String, r: WaypointRoute) -> void:
	_cache[nm.to_lower()] = r

func size() -> int:
	return points.size()

func length() -> float:
	return cumulative[-1] if not cumulative.is_empty() else 0.0

## Move blend ratio at a point (on-foot routes).
func mbr(i: int) -> float:
	return speeds[clampi(i, 0, speeds.size() - 1)] / MBR_SCALE

## WAYPOINT_RECORDING_GET_SPEED_AT_POINT: on foot the move blend ratio, on a vehicle route m/s
## (byte x VEHICLE_SPEED_SCALE, a hypothesis: converter/gta5/ywr.py).
func speed_at(i: int) -> float:
	var b := speeds[clampi(i, 0, speeds.size() - 1)]
	return b * VEHICLE_SPEED_SCALE if vehicle else b / MBR_SCALE

## The point closest to a GTA position.
func closest(p: Vector3) -> int:
	var best := 0
	var bd := INF
	for i in points.size():
		var d := points[i].distance_squared_to(p)
		if d < bd:
			bd = d
			best = i
	return best

## Position and heading at a distance along the route (clamped): {pos, heading, index (the point
## at or before it), mbr}.
func at_distance(d: float) -> Dictionary:
	d = clampf(d, 0.0, length())
	var j := cumulative.bsearch(d, true)
	j = clampi(j, 0, points.size() - 1)
	var i := maxi(j - 1, 0)
	if cumulative[j] <= d:
		i = j
	var k := mini(i + 1, points.size() - 1)
	var seg := cumulative[k] - cumulative[i]
	var f := 0.0 if seg <= 1e-5 else (d - cumulative[i]) / seg
	var h := lerp_angle(deg_to_rad(headings[i]), deg_to_rad(headings[k]), f)
	return {"pos": points[i].lerp(points[k], f), "heading": fposmod(rad_to_deg(h), 360.0), "index": i,
		"mbr": lerpf(mbr(i), mbr(k), f)}
