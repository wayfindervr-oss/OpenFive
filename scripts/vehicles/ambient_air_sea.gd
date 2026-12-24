class_name AmbientAirSea
extends Node3D
## Ambient boats, planes and helicopters on the game's own scenario routes (air and sea round 2).
##
## GTA V's ambient aircraft and boats are scenario vehicles: a vehicle scenario point names a vehicle model set
## (vehiclemodelsets.meta: AIRPORT_PLANES = jet, JETSKI = seashark, POLICE_HELI = buzzard2 / polmav...), and the
## region's chaining graph links the points into routes with a speed per edge (converter: gta5/vehchains.py ->
## gamedata/vehicles/ambient_chains.json; the sky routes of ng_planes*.ymt at 700-1,900 m, the airport approaches,
## the coast's jet-ski / boat / coastguard loops, the Alamo Sea's and the reservoir's boats, the police and lifeguard
## helicopters).
##
## Here (INFERRED: the game's scenario-vehicle spawning is code; the numbers are ours, for the Quest budget): a few
## at a time (MAX_AIR aircraft, MAX_SEA boats), started at a route point whose hours include the clock, out of view
## and away from the camera; each moves along the route on rails (kinematic, no physics) at its edges' speed, turning
## smoothly and banking (planes) / pitching (helicopters); at a route's end an aircraft flies on straight, a boat
## slows to a stop; gone once far away (or at the end and out of view). The bodies use the vehicles' own LODs at the
## traffic's distances (vlow far out: one draw call), rotors and propellers turn at every distance. The player can
## take one that comes within reach (player_took: physics from there, as a traffic car). No pilots yet.
##
##   var a := AmbientAirSea.new(); a.camera = cam; add_child(a); a.update(dt) each physics frame (Population)

const PATH := "res://gamedata/vehicles/ambient_chains.json"
const MAX_AIR := 2
const MAX_SEA := 3
const AIR_START_MIN := 300.0     ## an aircraft starts 300-1,600 m from the camera (horizontal)
const AIR_START_MAX := 1600.0
const SEA_START_MIN := 110.0     ## a boat 110-380 m
const SEA_START_MAX := 380.0
const AIR_GONE := 2600.0
const SEA_GONE := 650.0
const TRY_S := 3.0               ## a start is tried every TRY_S s (one at a time)
const TURN_RATE := 0.35          ## rad/s at most (aircraft; boats 0.8)
const STATIC_TYPES := ["WORLD_VEHICLE_EMPTY", "WORLD_VEHICLE_PARK_PERPENDICULAR_NOSE_IN", "WORLD_VEHICLE_BOAT_IDLE",
	"WORLD_VEHICLE_BOAT_IDLE_ALAMO", "WORLD_VEHICLE_BOAT_IDLE_MARQUIS", "WORLD_VEHICLE_PARK_PARALLEL"]

## boats round 11-04: a boat may start in view this far out (a jet ski at 250 m is under a degree across: the game's
## jet skis and boats are seen coming in from the sea; with every start in view refused, a player on the beach facing
## the water saw none). INFERRED. QC_OLD_AIRSEA_VIEW=1: never in view, as before.
const SEA_VIEW_MIN := 250.0
const BoatDrivers := preload("res://scripts/vehicles/boat_drivers.gd")

## Boats round 2 (11-05): moored and idle boats at the scenario regions' static boat points (converter vehchains
## "idle": WORLD_VEHICLE_BOAT_IDLE / _ALAMO / _MARQUIS, and WORLD_VEHICLE_EMPTY / PARK_* with a boat set: the Country
## Club's jetty jet skis, the lifeguard jet skis on Del Perro beach, the Alamo Sea's boats, the Marquis at anchor off
## the coast). The point's set and hours as the moving ones'; one boat per point, standing at it (on the water at its
## heading, rocking with the surface; on land, on the point), out of view or past IDLE_VIEW_MIN when started, gone past
## IDLE_GONE out of view. IDLE_RANGE is the BOAT_IDLE types' SpawnHistoryRange (scenarios.meta, 150 m); MAX_IDLE is ours
## (INFERRED, the Quest budget: the game's scenario-vehicle caps are code). No peds aboard yet (the BOAT_IDLE types'
## OnlyUseIdleVehicleSeats peds from their BEACH / SALTON sets). QC_BOAT_IDLE=0: none.
const IDLE_RANGE := 150.0
const IDLE_GONE := 220.0
const IDLE_VIEW_MIN := 90.0
const MAX_IDLE := 4
var _idle_on := OS.get_environment("QC_BOAT_IDLE") != "0"

## Aircraft generators round (11-15; the playtest: "at the airport planes arent spawning"). The static scenario points
## whose model set is aircraft (WORLD_VEHICLE_PARK_PERPENDICULAR_NOSE_IN / WORLD_VEHICLE_EMPTY with AIRPORT_PLANES_SMALL,
## AIRPORT_PLANES, PLANE_COUNTRYSIDE, PLANE_CROPS, MILITARY_PLANES_SMALL, POLICE_HELI, PRIVATE_HELI, AMBULANCE_HELI: the
## LSIA hangars and apron, the Sandy Shores and McKenzie airfields, Zancudo, the police / hospital / heliport pads) were
## read and dropped (only sets with an exported boat were kept): none of them ever spawned. Now they stand at their points
## as the moored boats do (the same range, hours, probability and view rule), parked on the ground under the point with
## the gear down, engine off, rotors still, under their own cap MAX_IDLE_AIR (ours, the Quest budget).
## QC_OLD_AIRSEA_IDLE_AIR=1: boats only, as before.
static var OLD_IDLE_AIR := OS.get_environment("QC_OLD_AIRSEA_IDLE_AIR") == "1"
const MAX_IDLE_AIR := 4

## Taken slots (11-15; the playtest: "when taking a boat out on the water, another spawned right on top in its spot as
## soon as I took the wheel"). The player's take removed the mover, and with it the only record that the point was in
## use: the next _try_idle (every TRY_S s) saw a free point under the camera (within IDLE_RANGE, and out of the
## frustum: the point is under / behind the helm's eye) and stood a new boat there. Now the point keeps the vehicle the
## player took in its spawn history (scenarios.meta SpawnHistoryRange, 150 m for the BOAT_IDLE types: IDLE_RANGE): it
## is not used again while that vehicle exists within IDLE_RANGE of it. QC_OLD_TAKEN_SLOTS=1: as before.
static var OLD_TAKEN := OS.get_environment("QC_OLD_TAKEN_SLOTS") == "1"
var _taken := {}                 ## idle point index -> WeakRef of the vehicle the player took from it
var _idle_pts: Array = []        ## [{"pos": Vector3 (Godot, the point), "yaw", "set", "boats", "start", "end", "prob", "type"}]

var camera: Camera3D
var player_node: Node3D
var peds: Node                   ## the PedPopulation (Population): the boats' drivers (BoatDrivers)
var _old_view := OS.get_environment("QC_OLD_AIRSEA_VIEW") == "1"
var hour := 12.0
var enabled := true

class Mover:
	extends RefCounted
	var car: GtaVehicle
	var model := ""
	var air := false
	var g := 0                 ## graph
	var at := 0                ## node it left
	var to := -1               ## node it heads for (-1: off the route's end)
	var speed := 0.0           ## the edge's
	var v := 0.0               ## current speed
	var pos := Vector3.ZERO
	var yaw := 0.0
	var bank := 0.0
	var pitch := 0.0
	var ended := false
	var rotor := 0.0
	var float_h := 0.0
	var idle := -1             ## boats round 2: the static point it stands at (-1: on a route)

var movers: Array[Mover] = []
var _graphs: Array = []          ## [{nodes: PackedVector3Array, point: PackedInt32Array, out: Array[[to, speed]]}]
var _points: Array = []
var _sets := {}                  ## set -> [exported models of a boat / plane / heli]
var _starts: Array = []          ## [g, node, air] route starts (a point with an outgoing edge, a moving type)
var _task := -1
var _doc = null
var _try_t := 1.0
var _wait := {}                  ## model -> start [g, node, air] waiting for its parts
var _spare := {}                 ## model -> [GtaVehicle] hidden, for the next one
var spawned := 0
var slow_ms := {}                ## the slowest frame of each step (ms): index, build
var build_ms := {}               ## model -> main-thread build of its last new car (ms)
var _parts := {}                 ## model -> parts taken from the worker, built at the next free frame

func _ready() -> void:
	if not FileAccess.file_exists(PATH) or OS.get_environment("QC_AIRSEA") == "0":
		enabled = false
		return
	_task = LoaderWatch.add_task(_load_doc, false, "airsea chains")

func _load_doc() -> void:
	_doc = JSON.parse_string(FileAccess.get_file_as_string(PATH))

func _index() -> void:
	var idx = JSON.parse_string(FileAccess.get_file_as_string(GtaVehicleModel.VEH_DIR.path_join("index.json")))
	var kinds := {}
	if idx is Dictionary:
		for m in idx:
			kinds[m] = VehicleDynamics.kind_of({"type": str((idx[m] as Dictionary).get("type", ""))})
	for s in (_doc.get("sets", {}) as Dictionary):
		var ms: Array = []
		for m in _doc["sets"][s]:
			if str(kinds.get(m, "")) in ["boat", "plane", "heli"] and GtaVehicleModel.exists(m):
				ms.append(m)
		if not ms.is_empty():
			_sets[s] = ms
	_points = _doc.get("points", [])
	for gd in _doc.get("graphs", []):
		var nodes := PackedVector3Array()
		var pt := PackedInt32Array()
		for n in gd["nodes"]:
			nodes.append(PopData.gta(float(n[0]), float(n[1]), float(n[2])))
			pt.append(int(n[3]))
		var out: Array = []
		out.resize(nodes.size())
		for i in nodes.size():
			out[i] = []
		for e in gd["edges"]:
			(out[int(e[0])] as Array).append([int(e[1]), float(e[2])])
		var gi := _graphs.size()
		_graphs.append({"nodes": nodes, "point": pt, "out": out})
		for i in nodes.size():
			var p := pt[i]
			if p < 0 or (out[i] as Array).is_empty():
				continue
			var pd: Dictionary = _points[p]
			if str(pd["type"]) in STATIC_TYPES or not _sets.has(str(pd["set"])) or int(pd.get("mp_sp", 0)) == 2:
				continue
			var air := str(_model_kind(_sets[str(pd["set"])][0], kinds)) != "boat"
			_starts.append([gi, i, air])
	# boats round 2: the static boat points (only sets with an exported boat)
	for ip in _doc.get("idle", []):
		var st := str(ip.get("set", ""))
		if int(ip.get("mp_sp", 0)) == 2 or not _sets.has(st):
			continue
		var boats: Array = (_sets[st] as Array).filter(func(m): return str(kinds.get(m, "")) == "boat")
		var air := false
		if boats.is_empty() and not OLD_IDLE_AIR:
			# (aircraft generators round 11-15) a static point whose set is aircraft: the parked planes / helicopters
			boats = (_sets[st] as Array).filter(func(m): return str(kinds.get(m, "")) in ["plane", "heli"])
			air = true
		if boats.is_empty():
			continue
		var pp: Array = ip["pos"]
		_idle_pts.append({"pos": PopData.gta(float(pp[0]), float(pp[1]), float(pp[2])), "yaw": float(ip.get("heading", 0.0)),
			"set": st, "boats": boats, "start": int(ip.get("start", 0)), "end": int(ip.get("end", 0)), "prob": int(ip.get("prob", 0)),
			"type": str(ip.get("type", "")), "air": air})
	_doc = null
	_start_grid = {}
	for k in _starts.size():
		var s0: Array = _starts[k]
		var p0: Vector3 = (_graphs[s0[0]]["nodes"] as PackedVector3Array)[s0[1]]
		var key := Vector2i(floori(p0.x / START_CELL), floori(p0.z / START_CELL))
		var cell: PackedInt32Array = _start_grid.get(key, PackedInt32Array())
		cell.append(k)
		_start_grid[key] = cell
	print("[airsea] %d route starts (%d air), %d sets with exported models, %d moored / idle boat points, %d parked aircraft points" % [
		_starts.size(), _starts.filter(func(s): return s[2]).size(), _sets.size(),
		_idle_pts.filter(func(p): return not p["air"]).size(), _idle_pts.filter(func(p): return p["air"]).size()])

static func _model_kind(m: String, kinds: Dictionary) -> String:
	return str(kinds.get(m, "car"))

func _cam() -> Vector3:
	var c := camera if camera else get_viewport().get_camera_3d()
	return c.global_position if c else Vector3.ZERO

func _in_view(p: Vector3) -> bool:
	var c := camera if camera else get_viewport().get_camera_3d()
	return c != null and XrView.in_frustum(c, p)

func counts() -> Dictionary:
	var a := 0
	var idl := 0
	var idl_air := 0
	for mv in movers:
		if mv.idle >= 0 and mv.air:
			idl_air += 1   # (a parked aircraft: its own count, not the flying ones')
		elif mv.air:
			a += 1
		elif mv.idle >= 0:
			idl += 1
	return {"air": a, "sea": movers.size() - a - idl - idl_air, "idle": idl, "idle_air": idl_air, "spawned": spawned}

func update(dt: float) -> void:
	if not enabled:
		return
	if _task >= 0:
		if not WorkerThreadPool.is_task_completed(_task):
			return
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		if not (_doc is Dictionary):
			enabled = false
			return
		var ti := Time.get_ticks_usec()
		_index()
		slow_ms["index"] = (Time.get_ticks_usec() - ti) / 1000.0
	var cam := _cam()
	for i in range(movers.size() - 1, -1, -1):
		var mv := movers[i]
		if not is_instance_valid(mv.car) or mv.car.rider or mv.car.controller != self:
			if is_instance_valid(mv.car):
				_mark_taken(mv)
			movers.remove_at(i)   # taken by the player (player_took) or freed
			continue
		_move(mv, dt, cam)
		var d := Vector2(mv.pos.x - cam.x, mv.pos.z - cam.z).length()
		if mv.idle >= 0:
			# (a moored boat: no driver; gone only far off and out of view)
			if d > IDLE_GONE and not _in_view(mv.pos):
				_release(mv)
				movers.remove_at(i)
			continue
		if not mv.air:
			BoatDrivers.update(mv.car, mv.pos.distance_to(cam), peds)
		if d > (AIR_GONE if mv.air else SEA_GONE) or (mv.ended and mv.v < 0.5 and d > 120.0 and not _in_view(mv.pos)):
			_release(mv)
			movers.remove_at(i)
	var tb := Time.get_ticks_usec()
	_build_waiting()
	var bms := (Time.get_ticks_usec() - tb) / 1000.0
	if bms > float(slow_ms.get("build", 0.0)):
		slow_ms["build"] = bms
	_try_t -= dt
	if _try_t <= 0.0:
		_try_t = TRY_S
		_try_start(cam)
		# (its own wait: an aircraft whose template is still loading does not hold the moored boats back)
		_try_idle(cam)

## Boats round 2: a moored / idle boat at the nearest free static point in IDLE_RANGE (out of view, or past
## IDLE_VIEW_MIN in view), its hours and probability as the route points'.
func _try_idle(cam: Vector3) -> void:
	if not _idle_on or _idle_pts.is_empty():
		return
	var c := counts()
	var boats_full := int(c["idle"]) >= MAX_IDLE
	var air_full := int(c["idle_air"]) >= MAX_IDLE_AIR
	if boats_full and air_full:
		return
	var used := {}
	for mv in movers:
		if mv.idle >= 0:
			used[mv.idle] = true
	for w in _wait.values():
		if str(w[0]) == "idle":
			return   # (one moored boat at a time)
	_expire_taken()
	var best := -1
	var bd := IDLE_RANGE
	for i in _idle_pts.size():
		if used.has(i) or _taken.has(i):
			continue
		var ip: Dictionary = _idle_pts[i]
		if (air_full if bool(ip["air"]) else boats_full):
			continue
		var p: Vector3 = ip["pos"]
		var d := Vector2(p.x - cam.x, p.z - cam.z).length()
		if d >= bd or (d < IDLE_VIEW_MIN and _in_view(p)) or not _hour_ok(int(ip["start"]), int(ip["end"])):
			continue
		if not _point_clear(p):
			continue
		best = i
		bd = d
	if best < 0:
		return
	var ip2: Dictionary = _idle_pts[best]
	var prob := int(ip2["prob"])
	if prob > 0 and randi() % 100 >= prob:
		return
	var ms: Array = ip2["boats"]
	var m: String = ms[randi() % ms.size()]
	if _wait.has(m):
		return
	_wait[m] = ["idle", best, bool(ip2["air"])]
	GtaVehicleModel.request_template(m)

## Taken slots (11-15): the point `mv` stood at keeps the vehicle the player took (its spawn history).
func _mark_taken(mv: Mover) -> void:
	if OLD_TAKEN or mv.idle < 0 or not is_instance_valid(mv.car):
		return
	_taken[mv.idle] = weakref(mv.car)

## The spawn history's entries end when their vehicle is gone or further than IDLE_RANGE (SpawnHistoryRange) from
## the point (horizontal).
func _expire_taken() -> void:
	for k in _taken.keys():
		var car: Variant = (_taken[k] as WeakRef).get_ref()
		var p: Vector3 = _idle_pts[int(k)]["pos"]
		if car == null or not is_instance_valid(car) or not (car as Node3D).is_inside_tree() \
				or Vector2((car as Node3D).global_position.x - p.x, (car as Node3D).global_position.z - p.z).length() > IDLE_RANGE:
			_taken.erase(k)

## the TrafficPopulation (Population): its parked vehicles and the ones the player took block a static point
var traffic: Node = null
const SPOT_CLEAR_M := 10.0

## No mover of ours within r m of `pos` (TrafficPopulation._spot_clear asks this for its generators).
func spot_clear(pos: Vector3, r: float) -> bool:
	for mv in movers:
		if is_instance_valid(mv.car) and mv.pos.distance_to(pos) < r:
			return false
	return true

## A static point's spot is clear of the traffic's parked vehicles, the vehicles the player took and the player.
func _point_clear(p: Vector3) -> bool:
	if OLD_TAKEN:
		return true
	if player_node != null and player_node.global_position.distance_to(p) < 4.0:
		return false
	if traffic != null and is_instance_valid(traffic) and traffic.has_method("_spot_clear") and not traffic.call("_spot_clear", p, SPOT_CLEAR_M, false):
		return false
	return true

## (test hook) whether idle point i is held by a vehicle the player took
func taken_held(i: int) -> bool:
	_expire_taken()
	return _taken.has(i)

## Drive perf round (11-08): the starts by START_CELL grid cell (their node's Godot x, z: indices into _starts,
## ascending). The scan every TRY_S s went over all ~1,900 starts (and asked the view of each in range).
static var OLD_GRID := OS.get_environment("QC_OLD_AIRSEA_GRID") == "1"
const START_CELL := 400.0
var _start_grid := {}

## Picks one start near the camera (a random one of those in range, out of view) and asks for its model.
func _try_start(cam: Vector3) -> void:
	var c := counts()
	var want_air: bool = int(c["air"]) < MAX_AIR
	var want_sea: bool = int(c["sea"]) < MAX_SEA
	if not (want_air or want_sea) or not _wait.is_empty():
		return
	var cands := _candidates(cam, want_air, want_sea)
	if cands.is_empty():
		return
	var s: Array = cands[randi() % cands.size()]
	var pd2: Dictionary = _points[(_graphs[s[0]]["point"] as PackedInt32Array)[s[1]]]
	var prob := int(pd2.get("prob", 0))
	if prob > 0 and randi() % 100 >= prob:
		return
	var ms: Array = _sets[str(pd2["set"])]
	var m: String = ms[randi() % ms.size()]
	_wait[m] = s
	GtaVehicleModel.request_template(m)

## The starts a new aircraft / boat may take now: in its kind's range of the camera, out of view, in its hours.
func _candidates(cam: Vector3, want_air: bool, want_sea: bool) -> Array:
	var cands: Array = []
	# (drive perf round 11-08) only the starts in the grid cells within the wanted kinds' START_MAX of the camera, in their
	# order in _starts (every other one is further than that: the loop below skips it): the same candidates in the same
	# order, the same random pick. QC_OLD_AIRSEA_GRID=1: every start, as before
	var pool: Array = _starts
	if not OLD_GRID and not _start_grid.is_empty():
		var r := AIR_START_MAX if want_air else SEA_START_MAX
		var c0 := Vector2i(floori((cam.x - r) / START_CELL), floori((cam.z - r) / START_CELL))
		var c1 := Vector2i(floori((cam.x + r) / START_CELL), floori((cam.z + r) / START_CELL))
		var ids := PackedInt32Array()
		for cx in range(c0.x, c1.x + 1):
			for cz in range(c0.y, c1.y + 1):
				var cell: Variant = _start_grid.get(Vector2i(cx, cz))
				if cell != null:
					ids.append_array(cell as PackedInt32Array)
		ids.sort()
		pool = []
		for k in ids:
			pool.append(_starts[k])
	for s in pool:
		var air: bool = s[2]
		if (air and not want_air) or (not air and not want_sea):
			continue
		var p: Vector3 = (_graphs[s[0]]["nodes"] as PackedVector3Array)[s[1]]
		var d := Vector2(p.x - cam.x, p.z - cam.z).length()
		if d < (AIR_START_MIN if air else SEA_START_MIN) or d > (AIR_START_MAX if air else SEA_START_MAX):
			continue
		if _in_view(p) and d < (900.0 if air else (SEA_START_MAX if _old_view else SEA_VIEW_MIN)):
			continue
		var pd: Dictionary = _points[(_graphs[s[0]]["point"] as PackedInt32Array)[s[1]]]
		if not _hour_ok(int(pd.get("start", 0)), int(pd.get("end", 0))):
			continue
		cands.append(s)
	return cands

## A point's hours (iTimeStartOverride / iTimeEndOverride; equal: any hour; past midnight wraps).
func _hour_ok(st: int, en: int) -> bool:
	if st == en:
		return true
	var h := int(hour) % 24
	return (h >= st and h < en) if st < en else (h >= st or h < en)

## The waiting model's car: templates and parts off the main thread, one heavy build per frame (as the traffic pool).
func _build_waiting() -> void:
	if _stage != null:
		_stage_run(false)
		return
	for m in _wait.keys():
		var s: Array = _wait[m]
		var car: GtaVehicle = null
		var spares: Array = _spare.get(m, [])
		if not spares.is_empty():
			car = spares.pop_back()
		else:
			if not GtaVehicleModel.template_ready(m):
				return
			GtaVehicleModel.request_parts(m)
			var parts: Dictionary = _parts.get(m, {})
			if parts.is_empty():
				parts = GtaVehicleModel.take_parts(m)
				if parts.is_empty():
					return   # the parts job is running
			if not FrameProbe.claim_heavy():
				_parts[m] = parts
				return
			# the model's shared dashboard dials in a frame of their own (as the traffic pool)
			var tpl: Dictionary = GtaVehicleModel._templates.get(m, {})
			if not tpl.is_empty() and not VehicleDials.ensure_shared(m, tpl["manifest"]):
				_parts[m] = parts
				return
			_parts.erase(m)
			var t0 := Time.get_ticks_usec()
			car = GtaVehicle.new()
			car.name = "AirSea_%s_%d" % [m, spawned]
			if STAGED:
				# (main-thread round 11-10) built in steps over frames, hidden and out of play until done
				car.visible = false
				car.process_mode = Node.PROCESS_MODE_DISABLED
				car.position = Vector3(0, -1000, 0)
				add_child(car)
				car.spawn_begin(m, {} if parts.has("failed") else parts)
				_stage = car
				_stage_m = m
				_stage_s = s
				_stage_us = Time.get_ticks_usec() - t0
				_stage_run(true)
				return
			add_child(car)
			if not car.spawn(m, {} if parts.has("failed") else parts):
				car.queue_free()
				_wait.erase(m)
				return
			build_ms[m] = (Time.get_ticks_usec() - t0) / 1000.0
		_wait.erase(m)
		_start(car, m, s)
		return

## Main-thread round (11-10): an aircraft's or boat's build ran in one frame (GtaVehicle.spawn: the model's copy into
## the tree, its materials, body, wheels, reflection layers; the play log's population.airsea frames of 23-30 ms on
## the headset, 26 ms on the desktop). Now in the vehicle's own build steps (GtaVehicle.spawn_begin / spawn_step, as
## the traffic pool's cars since the vehicle build round), STAGE_BUDGET_US of them a frame, one heavy build a frame
## across the systems (FrameProbe.claim_heavy); the vehicle is hidden and out of play until its last step, then
## started as before. The same vehicle: spawn() is these steps in a loop. QC_OLD_AIRSEA_BUILD=1: in one frame.
static var STAGED := OS.get_environment("QC_OLD_AIRSEA_BUILD") != "1"
const STAGE_BUDGET_US := 1000
var _stage: GtaVehicle = null
var _stage_m := ""
var _stage_s: Array = []
var _stage_us := 0
var stage_frames := 0        ## (measurement) frames the staged builds took
var stage_worst_us := 0      ## (measurement) the worst frame of a staged build

func _stage_run(claimed: bool) -> void:
	if not is_instance_valid(_stage):
		_stage = null
		return
	if not claimed and not FrameProbe.claim_heavy():
		return
	var t0 := Time.get_ticks_usec()
	var r := GtaVehicle.STEP_MORE
	while r == GtaVehicle.STEP_MORE:
		r = _stage.spawn_step()
		if Time.get_ticks_usec() - t0 >= STAGE_BUDGET_US:
			break
	var us := Time.get_ticks_usec() - t0
	_stage_us += us
	stage_frames += 1
	stage_worst_us = maxi(stage_worst_us, us)
	if r == GtaVehicle.STEP_MORE:
		return
	var car := _stage
	var m := _stage_m
	var s := _stage_s
	_stage = null
	_stage_m = ""
	_stage_s = []
	if r == GtaVehicle.STEP_FAILED:
		car.queue_free()
		_wait.erase(m)
		return
	build_ms[m] = _stage_us / 1000.0
	if not _wait.has(m):
		# (the wait was dropped meanwhile: kept as a spare of its model)
		var sp: Array = _spare.get(m, [])
		sp.append(car)
		_spare[m] = sp
		return
	_wait.erase(m)
	_start(car, m, s)

func _start(car: GtaVehicle, m: String, s: Array) -> void:
	if str(s[0]) == "idle" and not OLD_TAKEN and (_taken.has(int(s[1])) or not _point_clear((_idle_pts[int(s[1])] as Dictionary)["pos"])):
		# (taken slots 11-15: the point was taken or filled while the model was built: the car waits as a spare)
		var sp: Array = _spare.get(m, [])
		sp.append(car)
		_spare[m] = sp
		car.visible = false
		car.process_mode = Node.PROCESS_MODE_DISABLED
		car.global_position = Vector3(0, -1000, 0)
		return
	var mv := Mover.new()
	mv.car = car
	mv.model = m
	mv.air = s[2]
	if str(s[0]) == "idle":
		# boats round 2: standing at its static point, at the point's heading
		mv.idle = int(s[1])
		var ip: Dictionary = _idle_pts[mv.idle]
		mv.pos = ip["pos"]
		mv.yaw = float(ip["yaw"])
		mv.to = -1
		mv.ended = true
		mv.speed = 0.0
		if mv.air:
			mv.pos = _parked_air_pos(car, mv.pos)
	else:
		mv.g = s[0]
		mv.at = s[1]
		var gr: Dictionary = _graphs[mv.g]
		mv.pos = (gr["nodes"] as PackedVector3Array)[mv.at]
		_next_edge(mv)
		if mv.to >= 0:
			var d := (gr["nodes"] as PackedVector3Array)[mv.to] - mv.pos
			mv.yaw = atan2(-d.x, -d.z)
	mv.v = mv.speed
	mv.float_h = VehicleDynamics.float_origin_above_water(car) if car.kind == "boat" else 0.0
	car.controller = self
	car.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	car.freeze = true
	car.set_physics_process(false)
	car.set_process(false)
	car.collision_layer = 0
	car.collision_mask = 0
	car.visible = true
	car.process_mode = Node.PROCESS_MODE_INHERIT
	car.engine_on = mv.idle < 0   # (a moored boat's engine is off)
	car.rotor_spin = 1.0 if mv.idle < 0 else 0.0
	car.gear_down = mv.idle >= 0 and mv.air   # (a parked aircraft stands on its gear)
	movers.append(mv)
	spawned += 1
	_move(mv, 0.0, _cam())

## (aircraft generators round 11-15) A parked aircraft's origin at static point `p`: on the world collision under the
## point (a scenario point's z is near the ground, not on it), standing on its wheels at their suspension's rest (the
## traffic's parked-car height, TrafficPopulation._ride_height), or on its skids / hull bottom when it has no wheels.
func _parked_air_pos(car: GtaVehicle, p: Vector3) -> Vector3:
	var g := p
	var space := get_world_3d().direct_space_state if is_inside_tree() else null
	if space:
		var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(p + Vector3.UP * 3.0, p + Vector3.DOWN * 6.0, 1))
		if not hit.is_empty():
			g = hit["position"]
	var lowest := INF
	for w in car.wheels:
		lowest = minf(lowest, float(w["pos"].y) + car.hd.lower + 1.0 / (car.hd.susp_force * maxf(car.wheels.size(), 1)) - float(w["radius"]))
	return g + Vector3.UP * (-lowest if is_finite(lowest) else -car.hull_min.y)

## The next edge from mv.at (a random one of its outgoing edges); none: off the route's end.
func _next_edge(mv: Mover) -> void:
	var outs: Array = (_graphs[mv.g]["out"] as Array)[mv.at]
	if outs.is_empty():
		mv.to = -1
		mv.ended = true
		return
	var e: Array = outs[randi() % outs.size()]
	mv.to = int(e[0])
	mv.speed = float(e[1])

func _move(mv: Mover, dt: float, cam: Vector3) -> void:
	var nodes: PackedVector3Array = _graphs[mv.g]["nodes"] if mv.idle < 0 else PackedVector3Array()
	var dir := Vector3(-sin(mv.yaw), 0.0, -cos(mv.yaw))
	var want_yaw := mv.yaw
	var climb := 0.0
	if mv.to >= 0:
		var tgt := nodes[mv.to]
		var d := tgt - mv.pos
		var flat := Vector2(d.x, d.z).length()
		if flat < maxf(mv.v * 1.5, 6.0):
			# reached (within ~1.5 s): on along the next edge
			mv.at = mv.to
			_next_edge(mv)
		else:
			want_yaw = atan2(-d.x, -d.z)
			climb = clampf(d.y / maxf(flat / maxf(mv.v, 1.0), 0.5), -8.0, 8.0)
	elif not mv.air:
		mv.speed = 0.0   # a boat at its route's end slows to a stop
	mv.v = move_toward(mv.v, mv.speed, dt * (3.0 if mv.air else 2.0))
	var rate := TURN_RATE if mv.air else 0.8
	var dy := wrapf(want_yaw - mv.yaw, -PI, PI)
	var turn := clampf(dy, -rate * dt, rate * dt)
	mv.yaw = wrapf(mv.yaw + turn, -PI, PI)
	var yaw_rate := turn / maxf(dt, 1e-4)
	dir = Vector3(-sin(mv.yaw), 0.0, -cos(mv.yaw))
	mv.pos += dir * mv.v * dt + Vector3.UP * climb * dt
	var car := mv.car
	var kind := car.kind
	if mv.idle >= 0 and mv.air:
		kind = "parked"   # (a parked aircraft: level on the ground at its point, no bank or pitch)
		mv.pitch = 0.0
		mv.bank = 0.0
	match kind:
		"parked":
			pass
		"plane":
			# a coordinated turn's bank: tan(bank) = v * yaw rate / g
			mv.bank = lerpf(mv.bank, clampf(-atan(mv.v * yaw_rate / 9.81), -0.6, 0.6), clampf(dt * 1.5, 0.0, 1.0))
			mv.pitch = lerpf(mv.pitch, clampf(climb / maxf(mv.v, 1.0), -0.25, 0.25) + 0.03, clampf(dt, 0.0, 1.0))
		"heli":
			# nose down with speed (INFERRED ~0.35 deg per m/s, at most 12 deg), banked into turns
			mv.pitch = lerpf(mv.pitch, -clampf(mv.v * 0.006, 0.0, 0.21), clampf(dt, 0.0, 1.0))
			mv.bank = lerpf(mv.bank, clampf(-atan(mv.v * yaw_rate / 9.81), -0.4, 0.4), clampf(dt * 1.5, 0.0, 1.0))
		_:
			# a boat: on the water, bow up a little under way (INFERRED 0.15 deg per m/s, at most 4 deg)
			var wq := VehicleDynamics.water_quad_height(car, mv.pos)
			if mv.idle >= 0 and (is_nan(wq) or wq < float((_idle_pts[mv.idle]["pos"] as Vector3).y) - 1.0):
				# (boats round 2: a static point on land, a jet ski drawn up on the beach: on the point)
				mv.pos.y = float((_idle_pts[mv.idle]["pos"] as Vector3).y) - car.hull_min.y
			else:
				mv.pos.y = (VehicleDynamics.SEA_LEVEL if is_nan(wq) else wq) + mv.float_h
			mv.pitch = lerpf(mv.pitch, clampf(mv.v * 0.0026, 0.0, 0.07), clampf(dt, 0.0, 1.0))
			mv.bank = lerpf(mv.bank, clampf(-yaw_rate * mv.v * 0.01, -0.15, 0.15), clampf(dt * 2.0, 0.0, 1.0))
	# (bank + = right wing down: a right turn, yaw falling, banks right)
	var b := Basis(Vector3.UP, mv.yaw) * Basis(Vector3.RIGHT, mv.pitch) * Basis(Vector3.FORWARD, mv.bank)
	car.global_transform = Transform3D(b, mv.pos)
	# body LOD at the traffic's distances (vehicles.meta lodDistances x1)
	var dist := mv.pos.distance_to(cam)
	var m := car.model
	var dists: Array = m.manifest.get("lod_distances", [15, 30, 60, 120])
	var want := "vlow"
	for i in 3:
		if dist < float(dists[i]):
			want = GtaVehicleModel.LODS[i]
			break
	m.lod_override = want
	if m.lod != want:
		m.set_lod(want)
	# (vehicles and wildlife round 10-31) rotors and propellers turn at every distance, as the game's do: they were
	# set only within ROTOR_NEAR m, and an aircraft starts 300-1,600 m out, so a far helicopter showed its still _slow
	# blades (set_rotors never ran) until it came within 250 m. Every LOD is skinned to the rotor bones (frogger,
	# maverick, buzzard2, polmav, cuban800 checked: vlow too), so the far turn is a few bone poses on the small body.
	if car.kind in ["heli", "plane", "boat"] and mv.idle < 0:
		mv.rotor = fposmod(mv.rotor + dt * TAU * 5.0, TAU)
		m.set_rotors(mv.rotor, 1.0)
	# within reach of the player: a body the rig and VehicleDriver can meet (the hand-over gives it physics)
	# (aircraft generators round 11-15: a parked aircraft's reach grows with its half span, a jet's wing is 30 m out)
	var reach := 30.0
	if mv.idle >= 0 and mv.air and not OLD_IDLE_AIR:
		reach += maxf(car.hull_max.x - car.hull_min.x, car.hull_max.z - car.hull_min.z) * 0.5
	var near := player_node != null and mv.pos.distance_to(player_node.global_position) < reach
	var layer := 1 if near else 0
	if car.collision_layer != layer:
		car.collision_layer = layer
		car.collision_mask = layer

## VehicleDriver: the player gets in. The vehicle leaves the route with its rail velocity and full physics.
func player_took(car: GtaVehicle) -> bool:
	for i in movers.size():
		var mv := movers[i]
		if mv.car != car:
			continue
		_mark_taken(mv)
		movers.remove_at(i)
		BoatDrivers.release(car, peds)
		var v0 := Vector3(-sin(mv.yaw), 0.0, -cos(mv.yaw)) * mv.v
		if get_parent() != null:
			car.reparent(get_parent())
		car.collision_layer = 1
		car.collision_mask = 1
		car.contact_monitor = true
		car.freeze = false
		car.set_physics_process(true)
		car.set_process(true)
		car.linear_velocity = v0
		car.model.lod_override = ""
		car.controller = null
		return true
	return false

func _release(mv: Mover) -> void:
	var car := mv.car
	if not is_instance_valid(car):
		return
	BoatDrivers.release(car, peds)
	car.visible = false
	car.process_mode = Node.PROCESS_MODE_DISABLED
	car.global_position = Vector3(0, -1000, 0)
	var sp: Array = _spare.get(mv.model, [])
	if sp.size() < 1:
		sp.append(car)
		_spare[mv.model] = sp
	else:
		car.queue_free()
