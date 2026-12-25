extends RefCounted
## Waypoint recordings (TASK namespace): loading routes (WaypointRoute,
## gamedata/waypoints), querying them, and peds / vehicles following them.
##
## A follow task moves the entity along the route's points at the route's own
## pace: on foot the move blend ratio of each point (1 walk, 2 run, 3 sprint)
## at the generic male locomotion clips' mover speeds; a vehicle at the task's
## cruise speed, else the route's own recorded speed. Heading follows the recorded headings. The player is never
## moved (VR: the player walks themself); a follow task given to the player
## completes at once.
##
## Several of these natives are unnamed in this build's native table; they are
## registered by their nativedb names and take effect once the resolver names
## them (pins proposed with the evidence, scripts/script_vm/proposals/).
## Signatures follow nativedb.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const PedEvents := preload("res://scripts/script_vm/ped_events.gd")
const Climb := preload("res://scripts/script_vm/climb.gd")
const Seats := preload("res://scripts/script_vm/seats.gd")
const INPUT_JUMP := 22
## Fallback on-foot speeds (m/s) for move blend ratios 1 / 2 / 3 when the generic locomotion
## clips are not exported (desktop proxy; the clips' mover speeds replace them).
const FOOT_FALLBACK := [1.6, 3.9, 6.6]
const START_LOOKAHEAD := 1.0  # m: the point-ahead pace a stopped route ped moves off at
const VEHICLE_DEFAULT_SPEED := 10.0  # m/s, when a vehicle task gives no cruise speed

static var _requested := {}  # route -> frame requested
static var ever_requested := {}  # every route a run asked for (the story pack's list; REMOVE_ does not drop it)
static var _foot := []       # [walk, run, sprint] m/s, resolved once

static func install(vm, host) -> void:
	_requested.clear()
	vm.register("REQUEST_WAYPOINT_RECORDING", func(v, t, a: Array) -> Variant:
		_requested.get_or_add(_s(v, t, a[0]).to_lower(), v.frame)
		ever_requested[_s(v, t, a[0]).to_lower()] = true
		return null)
	# loaded from the frame after the request, when exported (else a gap, or loaded under assume_assets)
	vm.register("GET_IS_WAYPOINT_RECORDING_LOADED", func(v, t, a: Array) -> Variant:
		return 1 if _loaded(v, host, _s(v, t, a[0])) else 0)
	vm.register("REMOVE_WAYPOINT_RECORDING", func(v, t, a: Array) -> Variant:
		_requested.erase(_s(v, t, a[0]).to_lower())
		return null)
	vm.register("WAYPOINT_RECORDING_GET_NUM_POINTS", func(v, t, a: Array) -> Variant:
		var r := _route(host, _s(v, t, a[0]))
		v.store_ptr(t, a[1], r.size() if r != null else 0)
		return 1 if r != null else 0)
	vm.register("WAYPOINT_RECORDING_GET_COORD", func(v, t, a: Array) -> Variant:
		var r := _route(host, _s(v, t, a[0]))
		var i: int = v.as_int(a[1])
		if r == null or i < 0 or i >= r.size():
			return 0
		var p: Vector3 = r.points[i]
		_store_vec(v, t, a[2], p)
		return 1)
	vm.register("WAYPOINT_RECORDING_GET_SPEED_AT_POINT", func(v, t, a: Array) -> Variant:
		var r := _route(host, _s(v, t, a[0]))
		return v.f32(r.speed_at(v.as_int(a[1])) if r != null else 0.0))
	vm.register("WAYPOINT_RECORDING_GET_CLOSEST_WAYPOINT", func(v, t, a: Array) -> Variant:
		var r := _route(host, _s(v, t, a[0]))
		if r == null:
			return 0
		v.store_ptr(t, a[4], r.closest(Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))))
		return 1)
	vm.register("GET_WAYPOINT_DISTANCE_ALONG_ROUTE", func(v, t, a: Array) -> Variant:
		var r := _route(host, _s(v, t, a[0]))
		if r == null:
			return v.f32(0.0)
		return v.f32(r.cumulative[clampi(v.as_int(a[1]), 0, r.size() - 1)]))
	# assisted movement routes nudge the player's stick input along the route; in VR the player moves
	# themself, so the route is only kept as state
	vm.register("USE_WAYPOINT_RECORDING_AS_ASSISTED_MOVEMENT_ROUTE", func(v, t, a: Array) -> Variant:
		var nm := _s(v, t, a[0]).to_lower()
		if v.as_int(a[1]) != 0:
			host.assisted_routes[nm] = [v.as_float(a[2]), v.as_float(a[3])]
		else:
			host.assisted_routes.erase(nm)
		return null)

	# (ped, route, start point, flags, end point (-1 / past the end = the last point))
	vm.register("TASK_FOLLOW_WAYPOINT_RECORDING", func(v, t, a: Array) -> Variant:
		var task := ["waypoint", _s(v, t, a[1]).to_lower(), v.as_int(a[2]), v.as_int(a[3]), v.as_int(a[4])]
		_give(host, v.as_int(a[0]), task)
		return null)
	vm.register("IS_WAYPOINT_PLAYBACK_GOING_ON_FOR_PED", func(v, _t, a: Array) -> Variant:
		return 1 if host.entity_state(v.as_int(a[0])).has("waypoint") else 0)
	vm.register("GET_PED_WAYPOINT_PROGRESS", func(v, _t, a: Array) -> Variant:
		return _progress(host, v.as_int(a[0])))
	vm.register("GET_PED_WAYPOINT_DISTANCE", func(v, _t, a: Array) -> Variant:
		var wp: Dictionary = host.entity_state(v.as_int(a[0])).get("waypoint", {})
		return v.f32(maxf(wp.end - wp.dist, 0.0) if not wp.is_empty() else 0.0))
	vm.register("SET_PED_WAYPOINT_ROUTE_OFFSET", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0]))["waypoint_offset"] = Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))
		return 1)
	vm.register("WAYPOINT_PLAYBACK_PAUSE", func(v, _t, a: Array) -> Variant:
		_set_wp(host, v.as_int(a[0]), "paused", true)
		return null)
	vm.register("WAYPOINT_PLAYBACK_RESUME", func(v, _t, a: Array) -> Variant:
		_set_wp(host, v.as_int(a[0]), "paused", false)
		return null)
	vm.register("WAYPOINT_PLAYBACK_GET_IS_PAUSED", func(v, _t, a: Array) -> Variant:
		return 1 if host.entity_state(v.as_int(a[0])).get("waypoint", {}).get("paused", false) else 0)
	# (ped, move blend ratio, p2)
	vm.register("WAYPOINT_PLAYBACK_OVERRIDE_SPEED", func(v, _t, a: Array) -> Variant:
		_set_wp(host, v.as_int(a[0]), "override", v.as_float(a[1]))
		return null)
	vm.register("WAYPOINT_PLAYBACK_USE_DEFAULT_SPEED", func(v, _t, a: Array) -> Variant:
		_set_wp(host, v.as_int(a[0]), "override", -1.0)
		return null)
	for nm in ["WAYPOINT_PLAYBACK_START_AIMING_AT_PED", "WAYPOINT_PLAYBACK_START_AIMING_AT_COORD",
			"WAYPOINT_PLAYBACK_START_SHOOTING_AT_PED", "WAYPOINT_PLAYBACK_START_SHOOTING_AT_COORD"]:
		var what: String = nm.trim_prefix("WAYPOINT_PLAYBACK_START_").to_lower()
		vm.register(nm, func(v, _t, a: Array) -> Variant:
			_set_wp(host, v.as_int(a[0]), "aim", what)
			return null)
	vm.register("WAYPOINT_PLAYBACK_STOP_AIMING_OR_SHOOTING", func(v, _t, a: Array) -> Variant:
		_set_wp(host, v.as_int(a[0]), "aim", "")
		return null)

	# (ped, vehicle, route, driving mode, start point, flags, end point, cruise speed m/s, p8, p9)
	vm.register("TASK_VEHICLE_FOLLOW_WAYPOINT_RECORDING", func(v, t, a: Array) -> Variant:
		var veh: int = v.as_int(a[1])
		var task := ["waypoint", _s(v, t, a[2]).to_lower(), v.as_int(a[4]), v.as_int(a[5]), v.as_int(a[6]),
			v.as_float(a[7]), veh]
		_give(host, veh, task)
		var ped: int = v.as_int(a[0])
		if ped != 0 and ped != veh:
			host.entity_state(ped)["waypoint_vehicle"] = veh
		return null)
	# (ped, vehicle, x, y, z, speed m/s, p6, vehicle model, driving style, stop range, p10), missions round 21: family2's
	# Jimmy on his rental bike to the cycle path's start (0x27D38, and in the stand's sequence 0x29B96). The host has no
	# road AI: the vehicle runs a straight two-point vehicle route from where it is to the point, stopping the stop range
	# short, at the speed (INFERRED / VR-forced like the waypoint routes: no path finding, no avoidance)
	vm.register("TASK_VEHICLE_DRIVE_TO_COORD", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["drive", v.as_int(a[1]), Vector3(v.as_float(a[2]), v.as_float(a[3]), v.as_float(a[4])),
			v.as_float(a[5]), maxf(v.as_float(a[9]), 0.0)])
		return null)
	vm.register("IS_WAYPOINT_PLAYBACK_GOING_ON_FOR_VEHICLE", func(v, _t, a: Array) -> Variant:
		return 1 if host.entity_state(v.as_int(a[0])).has("waypoint") else 0)
	vm.register("GET_VEHICLE_WAYPOINT_PROGRESS", func(v, _t, a: Array) -> Variant:
		return _progress(host, v.as_int(a[0])))
	vm.register("GET_VEHICLE_WAYPOINT_TARGET_POINT", func(v, _t, a: Array) -> Variant:
		var wp: Dictionary = host.entity_state(v.as_int(a[0])).get("waypoint", {})
		return mini(_progress(host, v.as_int(a[0])) + 1, wp.last) if not wp.is_empty() else -1)
	vm.register("VEHICLE_WAYPOINT_PLAYBACK_PAUSE", func(v, _t, a: Array) -> Variant:
		_set_wp(host, v.as_int(a[0]), "paused", true)
		return null)
	vm.register("VEHICLE_WAYPOINT_PLAYBACK_RESUME", func(v, _t, a: Array) -> Variant:
		_set_wp(host, v.as_int(a[0]), "paused", false)
		return null)
	vm.register("VEHICLE_WAYPOINT_PLAYBACK_GET_IS_PAUSED", func(v, _t, a: Array) -> Variant:
		return 1 if host.entity_state(v.as_int(a[0])).get("waypoint", {}).get("paused", false) else 0)
	vm.register("VEHICLE_WAYPOINT_PLAYBACK_USE_DEFAULT_SPEED", func(v, _t, a: Array) -> Variant:
		_set_wp(host, v.as_int(a[0]), "override", -1.0)
		return null)
	# (vehicle, speed m/s)
	vm.register("VEHICLE_WAYPOINT_PLAYBACK_OVERRIDE_SPEED", func(v, _t, a: Array) -> Variant:
		_set_wp(host, v.as_int(a[0]), "override", v.as_float(a[1]))
		return null)

	# -- going to a point, into and out of a vehicle (see _start_move) ---------------------------------
	# (ped, x, y, z, move blend ratio, time before warp ms (-1 never), target radius, flags, final heading (40000: none))
	vm.register("TASK_FOLLOW_NAV_MESH_TO_COORD", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["goto", Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])), v.as_float(a[4]),
			v.as_int(a[5]), v.as_float(a[6]), v.as_float(a[8]), TASK_NAV])
		return null)
	# (ped, x, y, z, move blend ratio, timeout ms, final heading, slide distance)
	vm.register("TASK_GO_STRAIGHT_TO_COORD", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["goto", Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])), v.as_float(a[4]),
			-1, ARRIVE_RADIUS, v.as_float(a[6]), TASK_STRAIGHT])
		return null)
	# (ped, vehicle, time before warp ms, seat (-1 driver), move blend ratio, flags, unused)
	vm.register("TASK_ENTER_VEHICLE", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["enter", v.as_int(a[1]), v.as_int(a[3]), v.as_float(a[4]), v.as_int(a[2]), v.as_int(a[5])])
		return null)
	# (ped, vehicle, flags)
	# (ped, unused): vault / climb the obstacle ahead (armenian2: Lamar over the alley fence)
	vm.register("TASK_CLIMB", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["climb"])
		return null)
	vm.register("TASK_LEAVE_VEHICLE", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["leave", v.as_int(a[1]), v.as_int(a[2])])
		return null)
	# (ped, delay ms, flags), missions round 20: out of whatever vehicle the ped is in (family3's arrival home, 0x13C09:
	# Michael and Franklin out of the truck 0 / 250 / 1250 ms apart, then on foot to the front door). The delay is not
	# modelled (out at once, as TASK_LEAVE_VEHICLE)
	vm.register("TASK_LEAVE_ANY_VEHICLE", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["leave", 0, v.as_int(a[2])])
		return null)
	if not old_re_tasks():
		_install_ped_tasks(vm, host)

	# -- the player's group (buddies): members follow the player on foot and into and out of their vehicle --
	vm.register("GET_PLAYER_GROUP", func(_v, _t, _a: Array) -> Variant: return PLAYER_GROUP)
	vm.register("GET_PED_GROUP_INDEX", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		return PLAYER_GROUP if h == host.player_handle() else int(host.entity_state(h).get("group", NO_GROUP)))
	vm.register("SET_PED_AS_GROUP_MEMBER", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		if h != host.player_handle():
			host.entity_state(h)["group"] = v.as_int(a[1])
		return null)
	vm.register("REMOVE_PED_FROM_GROUP", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0])).erase("group")
		return null)
	vm.register("IS_PED_GROUP_MEMBER", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		var g: int = PLAYER_GROUP if h == host.player_handle() else int(host.entity_state(h).get("group", NO_GROUP))
		return 1 if g == v.as_int(a[1]) and host.entity(h) != null else 0)
	vm.register("IS_PED_IN_GROUP", func(v, _t, a: Array) -> Variant:
		return 1 if host.entity_state(v.as_int(a[0])).has("group") else 0)
	vm.register("SET_GROUP_SEPARATION_RANGE", func(_v, _t, _a: Array) -> Variant: return null)
	# the seats of the vehicle's model but the driver's (its seat_* bones, gamedata/vehicles/<model>/vehicle.json)
	vm.register("GET_VEHICLE_MAX_NUMBER_OF_PASSENGERS", func(v, _t, a: Array) -> Variant:
		var seats := vehicle_seats(host, v.as_int(a[0]))
		return maxi(seats.size() - 1, 0) if not seats.is_empty() else FALLBACK_PASSENGERS)
	vm.register("IS_PED_SITTING_IN_ANY_VEHICLE", func(v, _t, a: Array) -> Variant:
		return 1 if host.ped_vehicle(v.as_int(a[0])) != 0 else 0)
	vm.register("IS_PED_SITTING_IN_VEHICLE", func(v, _t, a: Array) -> Variant:
		return 1 if v.as_int(a[1]) != 0 and host.ped_vehicle(v.as_int(a[0])) == v.as_int(a[1]) else 0)

	# task status for the tasks the host runs (sequences, waypoint routes, anim clips): see task_status()
	vm.register("GET_SCRIPT_TASK_STATUS", func(v, _t, a: Array) -> Variant:
		return task_status(host, v.as_int(a[0]), v.as_int(a[1]) & 0xFFFFFFFF))
	# the step a ped's running sequence is on (0-based), -1 when it runs none
	vm.register("GET_SEQUENCE_PROGRESS", func(v, _t, a: Array) -> Variant:
		var st: Dictionary = host.entity_state(v.as_int(a[0]))
		return int(st.get("sequence_step", -1)) if _sequence_running(host, st) else -1)

## GET_SCRIPT_TASK_STATUS answers (nativedb's task status: 0 waiting to start, 1 performing, 7 finished /
## no such task). Task kinds are the joaat of their SCRIPT_TASK_* names, as scripts pass them.
const ST_PERFORMING := 1
const ST_DORMANT := 2  ## the task is suspended while the ped responds to an event (ped_events.gd)
const ST_FINISHED := 7
static var TASK_SEQUENCE := YscVm.joaat("SCRIPT_TASK_PERFORM_SEQUENCE")
static var TASK_WAYPOINT := YscVm.joaat("SCRIPT_TASK_FOLLOW_WAYPOINT_RECORDING")
static var TASK_VEH_WAYPOINT := YscVm.joaat("SCRIPT_TASK_VEHICLE_FOLLOW_WAYPOINT_RECORDING")
static var TASK_PLAY_ANIM := YscVm.joaat("SCRIPT_TASK_PLAY_ANIM")
static var TASK_SYNC_SCENE := YscVm.joaat("SCRIPT_TASK_SYNCHRONIZED_SCENE")
static var TASK_NAV := YscVm.joaat("SCRIPT_TASK_FOLLOW_NAV_MESH_TO_COORD")
static var TASK_STRAIGHT := YscVm.joaat("SCRIPT_TASK_GO_STRAIGHT_TO_COORD")
static var TASK_ENTER := YscVm.joaat("SCRIPT_TASK_ENTER_VEHICLE")
static var TASK_LEAVE := YscVm.joaat("SCRIPT_TASK_LEAVE_VEHICLE")
static var TASK_CLIMB := YscVm.joaat("SCRIPT_TASK_CLIMB")
static var TASK_DRIVE := YscVm.joaat("SCRIPT_TASK_VEHICLE_DRIVE_TO_COORD")
static var TASK_COMBAT_KINDS := [YscVm.joaat("SCRIPT_TASK_COMBAT"), YscVm.joaat("SCRIPT_TASK_COMBAT_HATED_TARGETS_AROUND_PED"),
	YscVm.joaat("SCRIPT_TASK_COMBAT_HATED_TARGETS_AROUND_PED_TIMED"), YscVm.joaat("SCRIPT_TASK_COMBAT_HATED_TARGETS_IN_AREA"),
	YscVm.joaat("SCRIPT_TASK_SHOOT_AT_COORD"), YscVm.joaat("SCRIPT_TASK_SHOOT_AT_ENTITY"), YscVm.joaat("SCRIPT_TASK_COMBAT_TIMED")]

## The status of a task kind on a ped, for the tasks the host runs: a sequence is performing until its
## last step is done; a waypoint route while the ped follows it; a clip while it plays. Task kinds the
## host does not run answer finished (7), the game's answer for a ped without that task.
static func task_status(host, h: int, kind: int) -> int:
	var st: Dictionary = host.entity_state(h)
	var s := _task_status(host, st, kind)
	return ST_DORMANT if s == ST_PERFORMING and PedEvents.reacting(st) else s

static func _task_status(host, st: Dictionary, kind: int) -> int:
	if kind == TASK_SEQUENCE:
		return ST_PERFORMING if _sequence_running(host, st) else ST_FINISHED
	if kind == TASK_WAYPOINT or kind == TASK_VEH_WAYPOINT:
		return ST_PERFORMING if st.has("waypoint") else ST_FINISHED
	if kind == TASK_PLAY_ANIM:
		var a: Array = st.get("anim", [])
		return ST_PERFORMING if a.size() >= 3 and a[2] < 0 else ST_FINISHED
	if kind == TASK_SYNC_SCENE:
		var a: Array = st.get("anim", [])
		return ST_PERFORMING if a.size() >= 3 and a[2] >= 0 and host.scene_playing(a[2]) else ST_FINISHED
	if kind == TASK_CLIMB:
		return ST_PERFORMING if st.has("climb") else ST_FINISHED
	if kind == TASK_DRIVE:
		var dv: int = int(st.get("drive_vehicle", 0))
		return ST_PERFORMING if dv != 0 and host.entity_state(dv).get("waypoint", {}).get("drive", false) else ST_FINISHED
	if kind in TASK_COMBAT_KINDS:  # script_combat.gd runs combat orders
		return ST_PERFORMING if st.has("combat") else ST_FINISHED
	if kind == TASK_NAV or kind == TASK_STRAIGHT or kind == TASK_ENTER or PED_TASK_KINDS.has(kind):
		return ST_PERFORMING if int(st.get("move", {}).get("kind", 0)) == kind else ST_FINISHED
	return ST_FINISHED

## Starts a ["drive", vehicle, target (GTA), speed, stop range] task for ped `h`: the vehicle (its own, else the one the
## ped is in) runs a two-point vehicle route from where it stands to the target, stop range short (missions round 21).
static func start_drive(host, h: int, task: Array) -> void:
	var veh: int = int(task[1])
	if veh == 0:
		veh = host.ped_vehicle(h)
	host.entity_state(h)["drive_vehicle"] = veh
	var n: Node3D = host.entity(veh) if veh != 0 else null
	if n == null:
		return
	var at: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
	var a := Vector3(float(at[0]), float(at[1]), float(at[2]))
	var b: Vector3 = task[2]
	var d := Vector2(b.x - a.x, b.y - a.y)
	var stop: float = task[4]
	if d.length() <= stop + 0.1:
		return
	b = a + Vector3(b.x - a.x, b.y - a.y, b.z - a.z) * ((d.length() - stop) / d.length())
	var hd := rad_to_deg(atan2(-d.x, d.y))
	var nm := "_drive_%d" % veh
	WaypointRoute.put(nm, WaypointRoute.from_rows(nm, [[a.x, a.y, a.z, hd, 0, 0], [b.x, b.y, b.z, hd, 0, 0]], true))
	var speed: float = task[3] if float(task[3]) > 0.0 else VEHICLE_DEFAULT_SPEED
	start(host, veh, ["waypoint", nm, 0, 0, -1, speed, veh])
	if host.entity_state(veh).has("waypoint"):
		host.entity_state(veh).waypoint["drive"] = true

## Ped `h`'s TASK_VEHICLE_DRIVE_TO_COORD is still under way (its vehicle on the drive's route).
static func driving(host, h: int) -> bool:
	var dv: int = int(host.entity_state(h).get("drive_vehicle", 0))
	return dv != 0 and host.entity_state(dv).get("waypoint", {}).get("drive", false)

## A ped's copy of its sequence (taken at TASK_PERFORM_SEQUENCE: the script may clear the sequence at once).
static func _seq_tasks(host, st: Dictionary, id: int) -> Array:
	for task in st.get("tasks", []):
		if task is Array and task[0] == "sequence" and task[1] == id and task.size() > 2:
			return task[2]
	return host.sequences.get(id, {}).get("tasks", [])

## The sequence was set to repeat (SET_SEQUENCE_TO_REPEAT before it was given).
static func _seq_repeats(st: Dictionary, id: int) -> bool:
	for task in st.get("tasks", []):
		if task is Array and task[0] == "sequence" and task[1] == id and task.size() > 3:
			return bool(task[3])
	return false

static func _sequence_running(host, st: Dictionary) -> bool:
	var id: int = st.get("seq_id", 0)
	if id == 0:
		for task in st.get("tasks", []):
			if task is Array and task[0] == "sequence":
				id = task[1]
	if id == 0:
		return false
	var seq: Array = _seq_tasks(host, st, id)
	# a sequence the host has not started yet (given this frame) counts as performing, as in the game
	return st.get("seq_id", 0) != id or int(st.get("sequence_step", 0)) < seq.size() or (_seq_repeats(st, id) and seq.size() > 0)

static func _s(v, t, p) -> String:
	return v.read_string(t, p)

static func _store_vec(v, t, ptr, p: Vector3) -> void:
	# a script Vector3 is three 8-byte slots
	v.store_ptr(t, ptr, v.f32(p.x))
	v.store_ptr(t, v.as_int(ptr) + 8, v.f32(p.y))
	v.store_ptr(t, v.as_int(ptr) + 16, v.f32(p.z))

static func _loaded(v, host, route: String) -> bool:
	var nm := route.to_lower()
	if not _requested.has(nm) or _requested[nm] >= v.frame:
		return false
	if WaypointRoute.exists(nm):
		return true
	host.gap("waypoint recording", nm)
	return host.assume_assets

static func _route(host, route: String) -> WaypointRoute:
	var r := WaypointRoute.get_route(route)
	if r == null:
		host.gap("waypoint recording data", route.to_lower())
	return r

## A task for a ped, or (ped 0) for the task sequence being built.
static func _give(host, h: int, task: Array) -> void:
	if h == 0:
		for id in host.sequences:
			if host.sequences[id].get("open", false):
				host.sequences[id].get_or_add("tasks", []).push_back(task)
				return
		return
	if h != host.player_handle() and host.entity_state(h).has("death"):
		return   # (nor is he given one)
	host.cancel_sequence(h)
	host.give_task(h, task)
	if task[0] == "waypoint":
		start(host, h, task)
	elif task[0] == "drive":
		start_drive(host, h, task)
	else:
		_start_move(host, h, task)

static func _set_wp(host, h: int, key: String, value) -> void:
	var wp: Dictionary = host.entity_state(h).get("waypoint", {})
	if not wp.is_empty():
		wp[key] = value

static func _progress(host, h: int) -> int:
	var wp: Dictionary = host.entity_state(h).get("waypoint", {})
	if wp.is_empty():
		return -1
	var r: WaypointRoute = wp.route
	return r.at_distance(wp.dist)["index"]

## Starts a ["waypoint", route, start, flags, end, (cruise speed, vehicle)] task on an entity.
static func start(host, h: int, task: Array) -> void:
	var r := _route(host, task[1])
	var st: Dictionary = host.entity_state(h)
	if r == null or r.size() == 0:
		st.erase("waypoint")
		return
	if h == host.player_handle():
		return  # VR: the player is not moved by a task
	host.scene_remove_entity(h)  # the route replaces a synchronized scene / clip task
	# an on-foot route given to a ped still sitting in a vehicle: it gets off first, as in the game (missions round 17:
	# franklin0's D on his bike at the end of its recording, sent along hood1 on foot; left seated, the seat pinned him
	# back on the bike as soon as the route ended)
	if not r.vehicle and host.is_ped(h) and int(st.get("vehicle", 0)) != 0:
		st.erase("vehicle")
		st.erase("seat")
	var first := clampi(int(task[2]), 0, r.size() - 1)
	var last: int = task[4]
	if last < 0 or last >= r.size():
		last = r.size() - 1
	last = maxi(last, first)
	st["waypoint"] = {"route": r, "dist": r.cumulative[first], "end": r.cumulative[last], "last": last,
		"flags": task[3], "paused": false, "override": -1.0, "aim": "",
		"cruise": float(task[5]) if task.size() > 5 else 0.0}
	# a ped away from its start point goes there first, as in the game, instead of being put on it (missions round 18:
	# franklin0's D, sent along hood3 from point 35 after the hop-the-train scene at (531, -502), was put 35 m on, past
	# chase event 5 (555.5, -504.1, hood3's point 30) that the chase module waits for him to cross; walking there he
	# crosses it). Further than APPROACH_MAX_M (no navmesh: a straight line) the ped is put on the route as before.
	var n: Node3D = host.entity(h)
	if not r.vehicle and host.is_ped(h) and n != null:
		var at: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
		var p0: Vector3 = r.points[first] + (st.get("waypoint_offset", Vector3.ZERO) as Vector3)
		var d := Vector2(p0.x - float(at[0]), p0.y - float(at[1])).length()
		if d > APPROACH_MIN_M and d < APPROACH_MAX_M:
			st.waypoint["approach"] = true
			return
	_place(host, h, st["waypoint"])

const APPROACH_MIN_M := 2.0   ## m: nearer than this the ped is put on its route's start point (franklin0's Chop is re-tasked
## every frame from the waypoint closest ahead of him, 1-1.5 m away: walked to, he crept 5 cm a frame and never got on)
const APPROACH_MAX_M := 60.0  ## m: further than this too (the host has no navmesh to route a long way round)
const APPROACH_STUCK_S := 1.0  ## s without getting nearer: put on the start point

## A ped walking to its route's start point (start: "approach"), straight at the route's first pace; true while it is.
static func _approach(host, h: int, wp: Dictionary, delta: float) -> bool:
	var r: WaypointRoute = wp.route
	var n: Node3D = host.entity(h)
	if n == null:
		wp.erase("approach")
		return false
	var s := r.at_distance(wp.dist)
	var target: Vector3 = (s.pos as Vector3) + (host.entity_state(h).get("waypoint_offset", Vector3.ZERO) as Vector3)
	var at: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
	var here := Vector3(float(at[0]), float(at[1]), float(at[2]))  # the node stands at the feet, as the route's points
	var to := Vector2(target.x - here.x, target.y - here.y)
	var m: float = wp.override if wp.override >= 0.0 else maxf(float(s["mbr"]),
		float(r.at_distance(minf(wp.dist + START_LOOKAHEAD, wp.end))["mbr"]))
	var speed := foot_speed(maxf(m, 1.0))
	var step := speed * delta
	# no navmesh or avoidance: a ped held where it stands (armenian2's Lamar, walking to arm2's start 31 m off, ran into the
	# player standing on his line and stopped there) is put on its start point after APPROACH_STUCK_S, as before round 18
	var left := to.length()
	if left < float(wp.get("approach_left", INF)) - step * 0.5:
		wp["approach_left"] = left
		wp["approach_stuck"] = 0.0
	else:
		wp["approach_stuck"] = float(wp.get("approach_stuck", 0.0)) + delta
	if left <= step or float(wp.get("approach_stuck", 0.0)) >= APPROACH_STUCK_S:
		wp.erase("approach")
		_place(host, h, wp)
		return false
	var dir := to.normalized()
	var nxt := here + Vector3(dir.x, dir.y, 0.0) * step
	nxt.z = lerpf(here.z, target.z, step / to.length())
	host.move_entity(h, NativesWorld.to_godot(nxt.x, nxt.y, nxt.z + NativesWorld.PED_ROOT_HEIGHT))
	NativesWorld.set_gyaw(n, atan2(-dir.x, dir.y))
	var sp: ScriptPed = n as ScriptPed
	if sp != null:
		sp.locomote(speed, delta)
	return true

## Per frame (ScriptHost._process): advance every entity following a route, and start the waypoint
## tasks of sequences given with TASK_PERFORM_SEQUENCE.
static var OLD_WP_PLAYER_WHEEL := OS.get_environment("QC_OLD_WP_PLAYER_WHEEL") == "1"
static var OLD_REACT_RIDE := OS.get_environment("QC_OLD_REACT_RIDE") == "1"
static var OLD_GOTO_LEAVE := OS.get_environment("QC_OLD_GOTO_LEAVE") == "1"   ## missions round 32 (_start_move)
static var OLD_GROUP_ANIM := OS.get_environment("QC_OLD_GROUP_ANIM") == "1"   ## missions round 32 (advance)

## The player drives the vehicle h (the host's vehicle driver holds its node)
static func _player_drives(host, h: int) -> bool:
	if host.ped_vehicle(host.player_handle()) != h:
		return false
	var ps: Dictionary = host.entity_state(host.player_handle())
	return int(ps.get("seat", -1)) == -1 or int(ps.get("vehicle", 0)) != h   # (driving: the host's driver, no seat kept)

## The player at the wheel of veh: a script ped still in its driver's seat is put out by the door (the game's jack,
## without its clip: VR-forced timing), so the scripts no longer find it driving and stop re-tasking it
static func _jack_driver(host, veh: int) -> void:
	for ph in host._state.keys():
		var ps: Dictionary = host._state[ph]
		if ph != host.player_handle() and int(ps.get("vehicle", 0)) == veh and int(ps.get("seat", -1)) == -1:
			ps.erase("vehicle")
			ps.erase("waypoint")
			ps.erase("move")
			ps.erase("seq_id")
			if host.entity(ph) != null and host.entity(veh) != null:
				host.move_entity(ph, _seat_point(host, veh, -1, DOOR_X + 1.0))

static func advance(host, delta: float) -> void:
	PedEvents.advance(host, delta)
	_track_speeds(host, delta)
	_player_climb_input(host)
	for ch in host.active_handles():
		if host._state.has(ch) and host._state[ch].has("climb") and (not host._state[ch].has("death") or ch == host.player_handle()):
			_advance_climb(host, ch, host._state[ch], delta)
	for h in host.active_handles():
		if not host._state.has(h):
			continue
		var st: Dictionary = host._state[h]
		if st.has("death") and h != host.player_handle():
			# (12-24) the dead have no task, no route and no leader: only their seat takes them along. 0.1 knew a dead ped by the
			# death clip it held; a body at rest holds none, and a dead companion got up and followed (test stay)
			if int(st.get("vehicle", 0)) != 0:
				_ride(host, h, st)
			continue
		if PedEvents.reacting(st):
			# missions round 28: a seated ped still rides along (trevor1's Wade, reacting to the trailer park's gunfire in
			# Trevor's truck, was left at the start: "Wade was abandoned"); QC_OLD_REACT_RIDE=1: as before
			if h != host.player_handle() and not st.has("move") and int(st.get("vehicle", 0)) != 0 and not OLD_REACT_RIDE:
				_ride(host, h, st)
			continue  # the script task is dormant while the ped reacts to an event
		if h != 0:
			_start_sequence_task(host, h, st)
			if st.has("move"):
				_advance_move(host, h, st, delta)
			elif h == host.player_handle():
				if int(st.get("vehicle", 0)) != 0:
					_ride(host, h, st)  # a passenger seat the script gave the player (ScriptHost.seat_player)
			else:
				# missions round 32: nor while a TASK_PLAY_ANIM clip is its task (trevor3's Wade in his door loop at the top
				# of Floyd's stairs walked back down to Trevor); QC_OLD_GROUP_ANIM=1: as before
				var anim_task: bool = not OLD_GROUP_ANIM and _task_status(host, st, TASK_PLAY_ANIM) == ST_PERFORMING
				if st.has("group") and not st.has("waypoint") and not _sequence_running(host, st) and not anim_task:
					_follow_leader(host, h, st)
				if not st.has("move") and int(st.get("vehicle", 0)) != 0:
					_ride(host, h, st)
		var wp: Dictionary = st.get("waypoint", {})
		if wp.is_empty() or wp.paused:
			continue
		# missions round 28: a vehicle the player has taken the wheel of drives no more on its route (jewelry_prep2a's gas
		# van kept to its recording with Michael at the wheel and carried him across town); QC_OLD_WP_PLAYER_WHEEL=1: as before
		if h != host.player_handle() and not OLD_WP_PLAYER_WHEEL and host.entity_kind(h) == "vehicle" and _player_drives(host, h):
			st.erase("waypoint")
			_jack_driver(host, h)
			continue
		if wp.has("approach") and _approach(host, h, wp, delta):
			continue
		var r: WaypointRoute = wp.route
		var speed := 0.0
		if r.vehicle or wp.cruise > 0.0:
			var own: float = r.speed_at(r.at_distance(wp.dist)["index"]) if r.vehicle else 0.0
			speed = wp.override if wp.override > 0.0 else (wp.cruise if wp.cruise > 0.0 else (own if own > 0.5 else VEHICLE_DEFAULT_SPEED))
		else:
			# a route recorded from standing starts with a speed-0 point: the ped moves off at the pace of the
			# point ahead rather than standing on point 0 forever (armenian2's arm2: Lamar to the garages)
			var m: float = wp.override if wp.override >= 0.0 else maxf(float(r.at_distance(wp.dist)["mbr"]),
				float(r.at_distance(minf(wp.dist + START_LOOKAHEAD, wp.end))["mbr"]))
			speed = foot_speed(m)
		wp.dist = minf(wp.dist + speed * delta, wp.end)
		_place(host, h, wp)
		var sp: ScriptPed = host.entity(h) as ScriptPed
		var done: bool = wp.dist >= wp.end - 1e-4
		if sp != null and not r.vehicle:
			sp.locomote(0.0 if done else speed, delta)  # strides at the pace it moves; idle at the end
		if done:
			st.erase("waypoint")

## Task sequences (TASK_PERFORM_SEQUENCE): the ped's latest sequence runs its tasks in order. The host
## runs waypoint tasks (this file) and anim tasks (TASK_PLAY_ANIM / _ADVANCED, ScriptHost.play_anim with
## ped 0); other task kinds are skipped. A task is done when its playback ends (the route's last point;
## the clip's end, or its duration; a held clip at its last frame).
static func _start_sequence_task(host, h: int, st: Dictionary) -> void:
	var id := 0
	for task in st.get("tasks", []):
		if task is Array and task[0] == "sequence":
			id = task[1]  # the latest one
	if id == 0:
		return
	if st.get("seq_id", 0) != id:
		st["seq_id"] = id
		st["sequence_step"] = 0
		st["seq_running"] = false
	var seq: Array = _seq_tasks(host, st, id)
	var step: int = st.get("sequence_step", 0)
	if step >= seq.size() and seq.size() > 0 and _seq_repeats(st, id) and not st.get("seq_running", false):
		step = 0  # a repeating sequence starts over
		st["sequence_step"] = 0
	if st.get("seq_running", false):
		if _seq_task_done(host, h, st, seq[step] if step < seq.size() else []):
			st["seq_running"] = false
			st["sequence_step"] = step + 1
		return
	while step < seq.size() and not (seq[step][0] in ["waypoint", "anim", "goto", "enter", "leave", "climb", "combat", "drive"] or seq[step][0] in PED_TASK_MODES):
		step += 1
	st["sequence_step"] = step
	if step >= seq.size():
		return
	var task: Array = seq[step]
	if task[0] == "waypoint":
		start(host, h, task)
		if st.has("waypoint"):
			st.waypoint["sequence"] = true
	elif task[0] in ["goto", "enter", "leave", "climb"] or task[0] in PED_TASK_MODES:
		_start_move(host, h, task)
	elif task[0] == "drive":
		start_drive(host, h, task)
	elif task[0] == "combat":
		host.combat.order(h, task[1], true)  # TASK_COMBAT_* / TASK_SHOOT_AT_COORD inside the sequence (script_combat.gd)
	else:
		host.play_anim(h, task[1], task[2], task[3], task[4], task[5], task[6], task[7])
	st["seq_running"] = true

static func _seq_task_done(host, h: int, st: Dictionary, task: Array) -> bool:
	if task.is_empty():
		return true
	if task[0] == "waypoint":
		return not st.has("waypoint")
	if task[0] == "drive":
		return not driving(host, h)
	if task[0] == "climb":
		return not st.has("climb")
	if task[0] == "combat":
		return not st.has("combat")
	if task[0] in ["goto", "enter", "leave"] or task[0] in PED_TASK_MODES:
		return not st.has("move")
	var a: Array = st.get("anim", [])
	if a.size() < 3 or a[0] != String(task[1]).to_lower() or a[1] != String(task[2]).to_lower():
		return true  # ended (or replaced)
	if a[2] >= 0:
		var sc: Dictionary = host.scenes.get(a[2], {})
		return sc.is_empty() or (float(sc.get("phase", 0.0)) >= 1.0 and not sc.get("looped", false))
	var length: float = st.get("anim_len", 0.0)
	return int(st.get("anim_flags", 0)) & 1 == 0 and length > 0.0 and float(st.get("anim_t", 0.0)) >= length

static func _place(host, h: int, wp: Dictionary) -> void:
	var r: WaypointRoute = wp.route
	var s := r.at_distance(wp.dist)
	var p: Vector3 = s.pos
	var off: Vector3 = host.entity_state(h).get("waypoint_offset", Vector3.ZERO)
	p += off
	# on-foot routes are recorded at the feet: prologue1's prolog2 / prolog5 run at z 82.52, the depot floor, where
	# its peds stand with their root at 83.52; placed as a root position, Trevor walked 1 m under the floor and stayed
	# out of the vault area stage 6 waits for him in (its floor is the area's bottom)
	if not r.vehicle and host.is_ped(h):
		p.z += NativesWorld.PED_ROOT_HEIGHT
	host.move_entity(h, NativesWorld.to_godot(p.x, p.y, p.z))
	var n: Node3D = host.entity(h)
	if n != null:
		NativesWorld.set_gyaw(n, deg_to_rad(float(s.heading)))

## On-foot speed (m/s) for a move blend ratio: linear between the generic male locomotion clips'
## mover speeds (walk / run / sprint: ScriptPed.locomotion_speeds), or FOOT_FALLBACK when they are not
## exported.
static func foot_speed(mbr: float) -> float:
	if _foot.is_empty():
		_foot = FOOT_FALLBACK.duplicate()
		var sp := ScriptPed.locomotion_speeds("move_m@generic")
		for i in 3:
			var v := float(sp.get(["walk", "run", "sprint"][i], 0.0))
			if v > 0.3:
				_foot[i] = v
	if mbr <= 1.0:
		return _foot[0] * maxf(mbr, 0.0)
	if mbr <= 2.0:
		return lerpf(_foot[0], _foot[1], mbr - 1.0)
	return lerpf(_foot[1], _foot[2], minf(mbr - 2.0, 1.0))

# -- going to a point, into and out of a vehicle ----------------------------------------------------
## The host has no navmesh: a ped given TASK_FOLLOW_NAV_MESH_TO_COORD / TASK_GO_STRAIGHT_TO_COORD walks
## a straight line to the point at its move blend ratio's on-foot speed (foot_speed), facing where it
## goes, and takes the final heading on arrival (40000: keeps its own). A navmesh task with a time before
## warp puts the ped at the point when that time runs out, as the game does. TASK_ENTER_VEHICLE walks the
## ped to the seat's door, then seats it (into the first free seat when the asked one is taken; at once
## with the warp flag, or when the time before warp runs out); a seated ped rides at its seat.
## TASK_LEAVE_VEHICLE puts it out at its door at once. The player is never moved (VR): these tasks
## complete at once on the player.
const ARRIVE_RADIUS := 0.35   ## m, the stopping radius of a TASK_GO_STRAIGHT_TO_COORD
## A target radius under this is a precise stop: the ped walks onto the point itself (navmesh tasks give
## 0.1-0.25 m, and armenian2's next trigger area lies within a few centimetres of Lamar's alley point);
## a larger one ends the walk as soon as the ped is within it.
const PRECISE_RADIUS := 1.0
const NO_HEADING := 40000.0   ## the game's "no final heading" (DEFAULT_NAVMESH_FINAL_HEADING)
const ECF_WARP_PED := 16      ## TASK_ENTER_VEHICLE flag: seat at once
## Door and seat offsets in vehicle space (GTA axes: x right, y forward) for seats -1 driver, 0 front
## passenger, 1 / 2 rear left / right. Generic: the host does not read the vehicles' seat bones.
const SEAT_X := 0.45
const DOOR_X := 1.3
const DOOR_UP := 0.4  ## m, a standing ped's coords above its vehicle's (a car's origin sits about half a metre up)
const SEAT_Y := [0.0, 0.0, -0.9, -0.9]

const PLAYER_GUIDE_M := 10.0  ## m, the longest scripted walk the host takes the player on (prologue1 stage 10: 8.3 m to the button)

static func _start_move(host, h: int, task: Array) -> void:
	var st: Dictionary = host.entity_state(h)
	st.erase("move")
	if host.entity(h) == null:
		return
	if task[0] in PED_TASK_MODES:
		if h != host.player_handle():   # VR: the player is not moved by these (they end at once on him)
			_start_ped_task(host, h, st, task)
		return
	if h == host.player_handle():
		# VR: the player moves themself, except a short goto (PLAYER_GUIDE_M): the game walks the player into a
		# scripted spot (prologue1 stage 10: to the shutter button, which the script then checks within 0.2 m); the
		# body glides there at the task's pace without turning the view (a VR-forced difference: no rig rotation)
		if task[0] == "enter":
			# the game walks the player in and seats them (prologue1's getaway car after INPUT_ENTER): seated at once
			if host.entity(task[1]) != null:
				host.seat_player(int(task[1]), int(task[2]))
			return
		if task[0] == "leave":
			# the game walks the player out of the car (player_timetable_scene's car arrivals wait for it, 0x3D726):
			# out at once, as "enter" seats at once (VR: the rig is not animated through the door)
			var pv: int = host.ped_vehicle(h)
			if pv != 0 and (int(task[1]) == 0 or int(task[1]) == pv):
				host.player_leave_vehicle()
			return
		if task[0] != "goto":
			return
		var here: Vector3 = NativesWorld.gpos(host.entity(h)) + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0)
		var to: Vector3 = NativesWorld.to_godot(task[1].x, task[1].y, task[1].z)
		if Vector2(to.x - here.x, to.z - here.z).length() > PLAYER_GUIDE_M:
			return
	else:
		# a new movement task replaces a synchronized scene the ped plays, as a route does (start()): missions round 17,
		# franklin0's Chop was given TASK_GO_STRAIGHT_TO_COORD after his hump scene and stayed posed in the scene for good
		host.scene_remove_entity(h)
	match task[0]:
		"goto":
			# missions round 32: a ped still seated given a walk gets out first, as an on-foot route does (start()):
			# trevor3's Wade at Floyd's building, sent up the stairs (0x13D18) from the truck, was pinned to his seat and
			# never walked. QC_OLD_GOTO_LEAVE=1: as before
			if h != host.player_handle() and int(st.get("vehicle", 0)) != 0 and not OLD_GOTO_LEAVE:
				var gv: int = st.vehicle
				if host.entity(gv) != null:
					host.move_entity(h, _seat_point(host, gv, int(st.get("seat", -1)), DOOR_X) + Vector3(0, DOOR_UP, 0))
				st.erase("vehicle")
				st.erase("seat")
			st["move"] = {"kind": task[6], "target": task[1], "speed": foot_speed(float(task[2])), "radius": float(task[4]),
				"heading": float(task[5]) if h != host.player_handle() else NO_HEADING, "warp_ms": int(task[3]), "t": 0.0,
				"keep_heading": h == host.player_handle()}
		"enter":
			var veh: int = task[1]
			if host.entity(veh) == null:
				return
			var seat := _free_seat(host, h, veh, int(task[2]))
			st["move"] = {"kind": TASK_ENTER, "vehicle": veh, "seat": seat, "speed": foot_speed(float(task[3])),
				"radius": ARRIVE_RADIUS, "heading": NO_HEADING, "warp_ms": int(task[4]), "t": 0.0}
			if int(task[5]) & ECF_WARP_PED:
				_seat(host, h, st, veh, seat)
		"climb":
			start_climb(host, h, -1.0)
		"leave":
			var veh: int = st.get("vehicle", 0)
			if veh != 0 and host.entity(veh) != null:
				host.move_entity(h, _seat_point(host, veh, int(st.get("seat", -1)), DOOR_X) + Vector3(0, DOOR_UP, 0))
			st.erase("vehicle")
			st.erase("seat")

static func _advance_move(host, h: int, st: Dictionary, delta: float) -> void:
	var mv: Dictionary = st["move"]
	var n: Node3D = host.entity(h)
	if n == null:
		st.erase("move")
		return
	mv.t += delta
	if mv.has("mode"):
		_advance_ped_task(host, h, st, mv, n, delta)
		return
	var target: Vector3
	if mv.has("vehicle"):
		if host.entity(mv.vehicle) == null:
			st.erase("move")
			return
		target = _seat_point(host, mv.vehicle, mv.seat, DOOR_X) + Vector3(0, DOOR_UP, 0)
	else:
		target = NativesWorld.to_godot(mv.target.x, mv.target.y, mv.target.z)
	var here: Vector3 = NativesWorld.gpos(n) + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0)
	var flat := Vector3(target.x - here.x, 0.0, target.z - here.z)
	var dist := flat.length()
	var step: float = mv.speed * delta
	var warp: bool = mv.warp_ms >= 0 and mv.t * 1000.0 >= mv.warp_ms
	var sp := n as ScriptPed
	var stop: float = mv.radius if mv.radius >= PRECISE_RADIUS else 0.0
	if dist <= maxf(stop, step) or warp or mv.speed <= 0.0:
		if mv.has("vehicle") or dist <= step or warp or mv.speed <= 0.0:
			host.move_entity(h, target)
		if sp != null:
			sp.locomote(0.0, delta)
		if mv.has("vehicle"):
			_seat(host, h, st, mv.vehicle, mv.seat)
			return
		if absf(mv.heading - NO_HEADING) > 1.0:
			NativesWorld.set_gyaw(n, deg_to_rad(mv.heading))
		st.erase("move")
		return
	var p := here + flat / dist * step
	p.y = lerpf(here.y, target.y, step / dist)
	host.move_entity(h, p)
	# face the way it walks: GTA heading h looks along Godot (-sin h, 0, -cos h)
	if not mv.get("keep_heading", false):
		NativesWorld.set_gyaw(n, atan2(-flat.x, -flat.z))
	if sp != null:
		sp.locomote(mv.speed, delta)

# -- Random events (11-15): the ped tasks the encounters give ------------------------------------------
## The random events (re_*) and the strangers' scripts drive their peds with tasks the host did not run: unbound, a
## task native did nothing, and inside OPEN_SEQUENCE_TASK the step was dropped, so the peds stood where they were
## made (the 11-13 headset play: re_prisonvanbreak's rangers and suspects stood still through its whole 87 s while its
## conversation played). Native behaviour from the public native documentation; how the scripts call them in
## FORMATS "Random events (11-15)". No navmesh here: every walk is a straight line, the ground stands the ped
## (PedGround). QC_OLD_RE_TASKS=1: unbound, as before.
static func old_re_tasks() -> bool:
	return OS.get_environment("QC_OLD_RE_TASKS") == "1"
const PED_TASK_MODES := ["flee", "wander", "follow", "turn", "pause", "scenario", "aim"]
# GET_SCRIPT_TASK_STATUS kinds: constants, not static var initialisers (a script compiled in the Game cascade's first
# pass keeps those unrun: see FORMATS "Money round, 10-27", Tests). The public native documentation's SCRIPT_TASK_* enum
# values, joaat of the names; SMART_FLEE_POINT is not in its enum (the name is INFERRED)
const K_FLEE_PED := 0x6BA30179       ## SCRIPT_TASK_SMART_FLEE_PED
const K_FLEE_COORD := 0xF10822AA     ## SCRIPT_TASK_SMART_FLEE_POINT
const K_WANDER := 0xBBA3B7CA         ## SCRIPT_TASK_WANDER_STANDARD
const K_GO_TO_ENTITY := 0x4924437D   ## SCRIPT_TASK_GO_TO_ENTITY
const K_FOLLOW_OFFSET := 0x3EF867F4  ## SCRIPT_TASK_FOLLOW_TO_OFFSET_OF_ENTITY
const K_TURN_ENTITY := 0xCBCE4595    ## SCRIPT_TASK_TURN_PED_TO_FACE_ENTITY
const K_TURN_COORD := 0x574BB8F5     ## SCRIPT_TASK_TURN_PED_TO_FACE_COORD
const K_PAUSE := 0x03C990EC          ## SCRIPT_TASK_PAUSE
const K_STAND_STILL := 0xC572E06A    ## SCRIPT_TASK_STAND_STILL
const K_SCENARIO := 0x3B3A458F       ## SCRIPT_TASK_START_SCENARIO_IN_PLACE
const K_AIM_ENTITY := 0x6134071B     ## SCRIPT_TASK_AIM_GUN_AT_ENTITY
const PED_TASK_KINDS := [K_FLEE_PED, K_FLEE_COORD, K_WANDER, K_GO_TO_ENTITY, K_FOLLOW_OFFSET, K_TURN_ENTITY,
	K_TURN_COORD, K_PAUSE, K_STAND_STILL, K_SCENARIO, K_AIM_ENTITY]
const FLEE_MBR := 2.0        ## a fleeing ped runs
const FLEE_LEG_M := 25.0     ## m: the straight legs a flee is run in (re-aimed away from the threat after each)
const FLEE_JITTER_DEG := 25.0
const FLEE_DEFAULT_M := 100.0  ## m: a safe distance the script gives as 0 or less
const WANDER_MBR := 1.0
const WANDER_LEG := Vector2(5.0, 12.0)  ## m, the legs of a wander
const WANDER_TURN_DEG := 70.0
const TURN_RATE_DEG := 360.0  ## deg/s a ped turns on the spot
const TURN_DONE_DEG := 5.0
## A random number for the ped's next leg, the same for the same ped and leg (no static initialiser: see above).
static func _leg_rand(h: int, leg: int, lo: float, hi: float) -> float:
	var rng := RandomNumberGenerator.new()
	rng.seed = h * 7919 + leg * 104729
	return rng.randf_range(lo, hi)

## Where these tasks run: the random events' own scripts (re_*), the ones they were written and checked for. Story
## missions call the same hashes (TASK_SMART_FLEE_PED 505 times in franklin0, TASK_COMBAT_PED 5,672 in trevor1) and
## were built and regression-run with them unbound; run there, franklin0's D outran Chop and trevor1-3 stalled (11-15
## regressions cj_). Elsewhere they stay unbound (nothing, a sequence step dropped) until each mission is checked with
## them. QC_RE_TASKS_ALL=1: every script.
## (the native VM passes the calling thread as its id: its script's name comes from the VM, as natives_world does)
static func re_task_scope(t, v = null) -> bool:
	if OS.get_environment("QC_RE_TASKS_ALL") == "1":
		return true
	if t == null:
		return false
	var nm := ""
	if t is int:
		if v == null or not v.has_method("thread_name"):
			return false
		nm = String(v.thread_name(t))
	else:
		nm = String(t.name)
	return nm.to_lower().begins_with("re_")

static func _reg(vm, nm: String, f: Callable) -> void:
	vm.register(nm, func(v, t, a: Array) -> Variant:
		if not re_task_scope(t, v):
			return null
		return f.call(v, t, a))

static func _install_ped_tasks(vm, host) -> void:
	# (ped, flee target, safe distance, flee time ms (-1 none), prefer pavements, update to nearest hated ped)
	_reg(vm, "TASK_SMART_FLEE_PED", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["flee", v.as_int(a[1]), Vector3.ZERO, v.as_float(a[2]), v.as_int(a[3]), K_FLEE_PED])
		return null)
	# (ped, x, y, z, safe distance, flee time ms, prefer pavements, quit if out of range)
	_reg(vm, "TASK_SMART_FLEE_COORD", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["flee", 0, Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])), v.as_float(a[4]),
			v.as_int(a[5]), K_FLEE_COORD])
		return null)
	# (ped, heading (40000: none), flags): walks about with no end
	_reg(vm, "TASK_WANDER_STANDARD", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["wander", K_WANDER])
		return null)
	# (ped, target, duration ms (-1 none), stop distance, move blend ratio, slow-down distance, flags)
	_reg(vm, "TASK_GO_TO_ENTITY", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["follow", v.as_int(a[1]), Vector3.ZERO, v.as_float(a[4]), v.as_int(a[2]), v.as_float(a[3]),
			false, K_GO_TO_ENTITY])
		return null)
	# (ped, entity, offset x / y / z (entity space: right, forward, up), move blend ratio, timeout ms, stopping range,
	# keep following)
	_reg(vm, "TASK_FOLLOW_TO_OFFSET_OF_ENTITY", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["follow", v.as_int(a[1]), Vector3(v.as_float(a[2]), v.as_float(a[3]), v.as_float(a[4])),
			v.as_float(a[5]), v.as_int(a[6]), v.as_float(a[7]), v.as_int(a[8]) != 0, K_FOLLOW_OFFSET])
		return null)
	# (ped, entity, duration ms) / (ped, x, y, z, duration ms)
	_reg(vm, "TASK_TURN_PED_TO_FACE_ENTITY", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["turn", v.as_int(a[1]), Vector3.ZERO, v.as_int(a[2]), K_TURN_ENTITY])
		return null)
	_reg(vm, "TASK_TURN_PED_TO_FACE_COORD", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["turn", 0, Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])), v.as_int(a[4]),
			K_TURN_COORD])
		return null)
	# (ped, ms): stands where it is for that long (a sequence's timed wait)
	_reg(vm, "TASK_PAUSE", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["pause", v.as_int(a[1]), K_PAUSE])
		return null)
	_reg(vm, "TASK_STAND_STILL", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["pause", v.as_int(a[1]), K_STAND_STILL])
		return null)
	# (ped, scenario name, delay ms, play the enter clip): the ped takes up the scenario where it stands; the host has
	# no scenario clips for script peds, so it holds its place (the task runs until replaced, as the game's)
	_reg(vm, "TASK_START_SCENARIO_IN_PLACE", func(v, t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["scenario", _s(v, t, a[1]), K_SCENARIO])
		return null)
	# (ped, entity, duration ms (-1 none), instant blend): faces the target, gun up, for the duration
	_reg(vm, "TASK_AIM_GUN_AT_ENTITY", func(v, _t, a: Array) -> Variant:
		_give(host, v.as_int(a[0]), ["aim", v.as_int(a[1]), v.as_int(a[2]), K_AIM_ENTITY])
		return null)
	# look-ats are secondary tasks in the game (the head turns while the primary task runs): kept as state, never a
	# step of a sequence. (ped, entity, duration ms, flags, priority) / (ped, x, y, z, duration ms, flags, priority)
	_reg(vm, "TASK_LOOK_AT_ENTITY", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		if h != 0:
			host.entity_state(h)["look_at"] = [v.as_int(a[1]), Vector3.ZERO, v.as_int(a[2])]
		return null)
	_reg(vm, "TASK_LOOK_AT_COORD", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		if h != 0:
			host.entity_state(h)["look_at"] = [0, Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])), v.as_int(a[4])]
		return null)

static func _start_ped_task(host, h: int, st: Dictionary, task: Array) -> void:
	var mv := {"mode": task[0], "kind": task[task.size() - 1], "t": 0.0}
	match task[0]:
		"flee":
			mv["from"] = task[1]
			mv["from_at"] = task[2]
			mv["safe"] = float(task[3]) if float(task[3]) > 0.0 else FLEE_DEFAULT_M
			mv["ms"] = int(task[4])
		"follow":
			mv["entity"] = task[1]
			mv["offset"] = task[2]
			mv["speed"] = foot_speed(float(task[3]) if float(task[3]) > 0.0 else 1.0)
			mv["ms"] = int(task[4])
			mv["stop"] = maxf(float(task[5]), ARRIVE_RADIUS)
			mv["persist"] = task[6]
		"turn":
			mv["entity"] = task[1]
			mv["at"] = task[2]
			mv["ms"] = int(task[3])
		"pause":
			mv["ms"] = int(task[1])
		"scenario":
			mv["name"] = task[1]
		"aim":
			mv["entity"] = task[1]
			mv["ms"] = int(task[2])
	# a ped still seated gets out first, as for a walk (see "goto")
	if task[0] in ["flee", "wander", "follow"] and int(st.get("vehicle", 0)) != 0:
		var gv: int = st.vehicle
		if host.entity(gv) != null:
			host.move_entity(h, _seat_point(host, gv, int(st.get("seat", -1)), DOOR_X) + Vector3(0, DOOR_UP, 0))
		st.erase("vehicle")
		st.erase("seat")
	st["move"] = mv

## Where an entity is, in Godot space at a ped's root height (an entity gone: null).
static func _entity_root(host, e: int) -> Variant:
	var n: Node3D = host.entity(e)
	if n == null:
		return null
	return NativesWorld.gpos(n) + (Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0) if host.is_ped(e) else Vector3.ZERO)

## A step of at most `speed * delta` straight toward `target` (Godot, root height; its height is not followed: the
## ground stands the ped), facing the way it goes. Returns the flat distance left before the step.
static func _walk(host, h: int, n: Node3D, target: Vector3, speed: float, delta: float) -> float:
	var here: Vector3 = NativesWorld.gpos(n) + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0)
	var flat := Vector3(target.x - here.x, 0.0, target.z - here.z)
	var dist := flat.length()
	var sp := n as ScriptPed
	if dist < 1e-3:
		if sp != null:
			sp.locomote(0.0, delta)
		return dist
	var step := minf(speed * delta, dist)
	host.move_entity(h, here + flat / dist * step)
	NativesWorld.set_gyaw(n, atan2(-flat.x, -flat.z))
	if sp != null:
		sp.locomote(speed, delta)
	return dist

## Turns the ped toward a Godot point at TURN_RATE_DEG; true once it faces it.
static func _face(n: Node3D, target: Vector3, delta: float) -> bool:
	var here: Vector3 = NativesWorld.gpos(n)
	var flat := Vector2(target.x - here.x, target.z - here.z)
	if flat.length() < 1e-3:
		return true
	var want := atan2(-flat.x, -flat.y)
	var diff := wrapf(want - NativesWorld.gyaw(n), -PI, PI)
	var step := deg_to_rad(TURN_RATE_DEG) * delta
	NativesWorld.set_gyaw(n, NativesWorld.gyaw(n) + clampf(diff, -step, step))
	return absf(diff) <= maxf(step, deg_to_rad(TURN_DONE_DEG))

static func _advance_ped_task(host, h: int, st: Dictionary, mv: Dictionary, n: Node3D, delta: float) -> void:
	var sp := n as ScriptPed
	var timed_out: bool = int(mv.get("ms", -1)) >= 0 and mv.t * 1000.0 >= int(mv.get("ms", -1))
	var here: Vector3 = NativesWorld.gpos(n) + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0)
	match String(mv.mode):
		"flee":
			var threat: Variant = _entity_root(host, int(mv.from)) if int(mv.from) != 0 else NativesWorld.to_godot(mv.from_at.x, mv.from_at.y, mv.from_at.z)
			if threat == null or timed_out or Vector2(here.x - threat.x, here.z - threat.z).length() >= float(mv.safe):
				if sp != null:
					sp.locomote(0.0, delta)
				st.erase("move")
				return
			if not mv.has("goal") or Vector2(here.x - mv.goal.x, here.z - mv.goal.z).length() < 1.0:
				var away := Vector2(here.x - threat.x, here.z - threat.z)
				if away.length() < 0.1:
					away = Vector2(-sin(NativesWorld.gyaw(n)), -cos(NativesWorld.gyaw(n)))
				away = away.normalized().rotated(deg_to_rad(_leg_rand(h, int(mv.get("legs", 0)), -FLEE_JITTER_DEG, FLEE_JITTER_DEG)))
				mv["goal"] = here + Vector3(away.x, 0.0, away.y) * FLEE_LEG_M
				mv["legs"] = int(mv.get("legs", 0)) + 1
			_walk(host, h, n, mv.goal, foot_speed(FLEE_MBR), delta)
		"wander":
			if not mv.has("goal") or Vector2(here.x - mv.goal.x, here.z - mv.goal.z).length() < 0.5:
				var lg := int(mv.get("legs", 0))
				var yaw: float = NativesWorld.gyaw(n) + deg_to_rad(_leg_rand(h, lg, -WANDER_TURN_DEG, WANDER_TURN_DEG))
				var leg := _leg_rand(h, lg + 1000, WANDER_LEG.x, WANDER_LEG.y)
				mv["goal"] = here + Vector3(-sin(yaw), 0.0, -cos(yaw)) * leg
				mv["legs"] = int(mv.get("legs", 0)) + 1
			_walk(host, h, n, mv.goal, foot_speed(WANDER_MBR), delta)
		"follow":
			var en: Node3D = host.entity(int(mv.entity))
			if en == null or timed_out:
				if sp != null:
					sp.locomote(0.0, delta)
				st.erase("move")
				return
			var at: Vector3 = _entity_root(host, int(mv.entity))
			var off: Vector3 = mv.offset
			if off != Vector3.ZERO:
				var y: float = NativesWorld.gyaw(en)
				at += Vector3(cos(y), 0.0, -sin(y)) * off.x + Vector3(-sin(y), 0.0, -cos(y)) * off.y + Vector3(0, off.z, 0)
			var left := Vector2(at.x - here.x, at.z - here.z).length()
			if left <= float(mv.stop):
				if sp != null:
					sp.locomote(0.0, delta)
				if not bool(mv.persist):
					st.erase("move")
				return
			var step: float = minf(float(mv.speed) * delta, left - float(mv.stop) + 0.01)
			_walk(host, h, n, at, step / maxf(delta, 1e-4), delta)
		"turn":
			var e: int = int(mv.entity)
			var target: Variant = _entity_root(host, e) if e != 0 else NativesWorld.to_godot(mv.at.x, mv.at.y, mv.at.z)
			if sp != null:
				sp.locomote(0.0, delta)
			if target == null:
				st.erase("move")
				return
			var faced := _face(n, target, delta)
			if faced and int(mv.ms) >= 0 and (timed_out or int(mv.ms) == 0):
				st.erase("move")
		"aim":
			var target: Variant = _entity_root(host, int(mv.entity))
			if sp != null:
				sp.locomote(0.0, delta)
			if target == null or timed_out:
				st.erase("move")
				return
			_face(n, target, delta)
		_:  # pause, scenario: stands where it is
			if sp != null:
				sp.locomote(0.0, delta)
			if mv.mode == "pause" and (timed_out or int(mv.ms) == 0):
				st.erase("move")

static func _seat(host, h: int, st: Dictionary, veh: int, seat: int) -> void:
	st["vehicle"] = veh
	st["last_vehicle"] = veh
	st["seat"] = seat
	st.erase("move")
	_ride(host, h, st)

## A seated ped stays at its seat as its vehicle moves.
static func _ride(host, h: int, st: Dictionary) -> void:
	var veh: int = st.vehicle
	var vn: Node3D = host.entity(veh)
	var n: Node3D = host.entity(h)
	if vn == null or n == null:
		return
	var seat := int(st.get("seat", -1))
	var sd := Seats.seat(host.model_name(host.entity_model(veh)), seat)
	if sd.is_empty() or str(sd.dict) == "" or not ClipDicts.has_clip(sd.dict, sd.clip):
		# no seat bone or sitting clip for this model: the generic seat point, standing
		if not st.has("seat_gap"):
			st["seat_gap"] = true
			host.gap("seat pose", "%s seat %d" % [host.model_name(host.entity_model(veh)), seat])
		host.move_entity(h, _seat_point(host, veh, seat, SEAT_X))
		NativesWorld.set_gyaw(n, NativesWorld.gyaw(vn))
		return
	# the game attaches the ped to the seat bone and plays the layout's sit clip: the ped's origin at the
	# bone, offset by the clip's own root (its mover at the clip's start), turned with the vehicle
	var vx := NativesWorld.gxform(vn)
	var m := ClipDicts.mover(sd.dict, sd.clip, 0.0)
	var w := vx * Transform3D(Basis(), sd.bone) * Transform3D(m.basis, m.origin - Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0))
	w.basis = Basis(Vector3.UP, w.basis.get_euler().y)
	NativesWorld.set_gpos(n, w.origin)
	NativesWorld.set_gyaw(n, w.basis.get_euler().y)
	if n is ScriptPed:
		(n as ScriptPed).pose_clip(sd.dict, sd.clip, 0.0)

## A seat's point (Godot space) at a side distance from the vehicle's centre line.
static func _seat_point(host, veh: int, seat: int, side: float) -> Vector3:
	var vn: Node3D = host.entity(veh)
	var i := clampi(seat + 1, 0, 3)
	var x := -side if i == 0 or i == 2 else side  # driver and rear left on the left
	var local := Vector3(x, 0.0, -float(SEAT_Y[i]))  # GTA (x, y) -> Godot (x, -y)
	return NativesWorld.gpos(vn) + Basis(Vector3.UP, NativesWorld.gyaw(vn)) * local

## IS_ENTRY_POINT_FOR_SEAT_CLEAR's door test: no static collision between the seat and its door point (a ray at
## waist height; the vehicle's own body and other movable bodies are passed through). True headless (no world).
static func entry_clear(host, veh: int, seat: int) -> bool:
	var vn: Node3D = host.entity(veh)
	if vn == null or not vn.is_inside_tree():
		return true
	var space := vn.get_world_3d().direct_space_state
	if space == null:
		return true
	var up := Vector3(0.0, DOOR_UP + 0.5, 0.0)
	var q := PhysicsRayQueryParameters3D.create(_seat_point(host, veh, seat, SEAT_X) + up, _seat_point(host, veh, seat, DOOR_X) + up)
	var ex: Array[RID] = []
	for i in 4:
		q.exclude = ex
		var hit := space.intersect_ray(q)
		if hit.is_empty():
			return true
		var c: Object = hit.get("collider")
		if c == null or c is StaticBody3D:
			return false
		ex.append(hit["rid"])
	return true

## The player's group: its index (the player's group in story mode), and "no group".
const PLAYER_GROUP := 0
const NO_GROUP := -1
const FOLLOW_FAR := 3.5     ## m, a member further than this from the player walks back to them
const FOLLOW_NEAR := 2.0    ## m, and stops this far from them
const FOLLOW_RUN := 10.0    ## m, beyond this it runs

## A group member with nothing else to do keeps with the player: gets into the player's vehicle (a free
## passenger seat), out of a vehicle the player left, and on foot back to within a couple of metres.
static func _follow_leader(host, h: int, st: Dictionary) -> void:
	var lead: int = host.player_handle()
	if int(st.get("group", NO_GROUP)) != PLAYER_GROUP or host.entity(lead) == null:
		return
	var pv: int = host.ped_vehicle(lead)
	var mine: int = st.get("vehicle", 0)
	if pv != 0:
		# missions round 21: only into a passenger seat that is there and free (a bicycle has none: family2's Jimmy, a
		# group member on his own rental bike, was put on the player's)
		if mine != pv and _has_free_passenger_seat(host, h, pv):
			_start_move(host, h, ["enter", pv, 0, 2.0, -1, 0])
		return
	if mine != 0:
		_start_move(host, h, ["leave", mine, 0])
		return
	var n: Node3D = host.entity(h)
	var a := NativesWorld.gpos(n)
	var b := NativesWorld.gpos(host.entity(lead))
	var d := Vector2(b.x - a.x, b.z - a.z).length()
	if d > FOLLOW_FAR:
		var g := NativesWorld.to_gta(b + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0))
		_start_move(host, h, ["goto", Vector3(g[0], g[1], g[2]), 1.0 if d < FOLLOW_RUN else 2.0, -1, FOLLOW_NEAR, NO_HEADING, 0])

## Whether `veh` has a passenger seat no one but `h` sits in (its seat bones less the driver's; a model that is not
## exported counts as FALLBACK_PASSENGERS seats).
static func _has_free_passenger_seat(host, h: int, veh: int) -> bool:
	var seats := vehicle_seats(host, veh)
	var n: int = maxi(seats.size() - 1, 0) if not seats.is_empty() else FALLBACK_PASSENGERS
	var taken := 0
	for k in host._state:
		var s: Dictionary = host._state[k]
		if k != h and k != host.player_handle() and int(s.get("vehicle", 0)) == veh and int(s.get("seat", -1)) >= 0:
			taken += 1
	return taken < n

## A vehicle's seat bones in seat order (driver, front passenger, rear left, rear right, further rows),
## from its exported skeleton; [] for a model that is not exported (logical vehicles).
const SEAT_BONES := ["seat_dside_f", "seat_f", "seat_pside_f", "seat_dside_r", "seat_r", "seat_pside_r",
	"seat_dside_r1", "seat_pside_r1", "seat_dside_r2", "seat_pside_r2", "seat_dside_r3", "seat_pside_r3"]
const FALLBACK_PASSENGERS := 3  ## a four-seat car, for a vehicle whose model is not exported
static var _seat_cache := {}

static func vehicle_seats(host, veh: int) -> Array:
	var nm: String = host.model_name(host.entity_model(veh))
	if _seat_cache.has(nm):
		return _seat_cache[nm]
	var out := []
	if nm != "" and GtaVehicleModel.exists(nm):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(GtaVehicleModel.VEH_DIR.path_join(nm).path_join("vehicle.json")))
		var names := JSON.stringify(d.get("bones", [])) if d is Dictionary else ""
		for b in SEAT_BONES:
			if names.contains("\"%s\"" % b):
				out.push_back(b)
	else:
		host.gap("vehicle seats", nm if nm != "" else "%08x" % (host.entity_model(veh) & 0xFFFFFFFF))
	_seat_cache[nm] = out
	return out

## The asked seat, or the first free one when another ped (or the player, driving) has it.
static func _free_seat(host, h: int, veh: int, seat: int) -> int:
	var taken := {}
	if host.ped_vehicle(host.player_handle()) == veh:
		taken[-1] = true
	for k in host._state:
		var s: Dictionary = host._state[k]
		if k != h and int(s.get("vehicle", 0)) == veh:
			taken[int(s.get("seat", -1))] = true
	if not taken.has(seat):
		return seat
	for s in [0, 1, 2, -1]:
		if not taken.has(s):
			return s
	return seat

# -- climbing (climb.gd: the game's move_climb clips) ------------------------------------------------
## Starts a climb over the obstacle ahead of a ped or the player: its height from a physics probe, else
## `height` (>= 0), else Climb.DEFAULT_HEIGHT (a recorded gap). False when there is nothing to climb.
static func start_climb(host, h: int, height: float) -> bool:
	var n: Node3D = host.entity(h)
	var st: Dictionary = host.entity_state(h)
	if n == null or st.has("climb"):
		return false
	if not Climb.available():
		host.gap("clip dictionary", Climb.DICT)
		return false
	var yaw := NativesWorld.gyaw(n)
	var root := NativesWorld.gpos(n) + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0)
	var hh := Climb.probe_height(n, root, Basis(Vector3.UP, yaw) * Vector3.FORWARD)
	if hh == 0.0:
		return false  # nothing ahead: a plain jump (the player rig's)
	if hh < 0.0:
		hh = height if height >= 0.0 else Climb.DEFAULT_HEIGHT
		if height < 0.0:
			host.gap("climb obstacle height (no collision probe)", "%.1f m default" % hh)
	st.erase("move")
	st["climb"] = {"steps": Climb.plan(hh), "t": 0.0, "root": root, "yaw": yaw, "height": hh}
	return true

static func _advance_climb(host, h: int, st: Dictionary, delta: float) -> void:
	var c: Dictionary = st["climb"]
	var n: Node3D = host.entity(h)
	if n == null:
		st.erase("climb")
		return
	c.t += delta
	var smp := Climb.sample(c.steps, c.t)
	var p: Vector3 = c.root + Basis(Vector3.UP, c.yaw) * smp.offset
	if h == host.player_handle():
		NativesWorld.set_gpos(n, p - Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0))
		var body = host.player_body()
		if body != null:
			body.pose_scripted(Climb.DICT, smp.clip, smp.t, smp.t, Transform3D(Basis(Vector3.UP, c.yaw), p))
	else:
		host.move_entity(h, p)
		NativesWorld.set_gyaw(n, c.yaw)
		if n is ScriptPed:
			(n as ScriptPed).pose_clip(Climb.DICT, smp.clip, smp.t)
	if smp.get("done", false):
		st.erase("climb")
		if h == host.player_handle() and host.player_body() != null:
			host.player_body().end_scripted()

## The player's jump at an obstacle starts the climb (in VR the view travels with the clip's mover).
static func _player_climb_input(host) -> void:
	var lead: int = host.player_handle()
	if lead == 0 or host.entity(lead) == null or host.ped_vehicle(lead) != 0:
		return
	# the player rig's own jump (scripts/player/player.gd: the left stick click, its climbs and vaults with the same
	# move_climb clips) answers the jump; the host climbs only a player without one (headless runs)
	if host.entity(lead).has_method("jump"):
		return
	if host.control_state(INPUT_JUMP, 1) and not host.entity_state(lead).has("climb"):
		start_climb(host, lead, -1.0)

## Each script entity's speed over the last frame (GET_ENTITY_SPEED for entities the host moves: vehicle
## recordings, routes, move tasks, climbs).
static func _track_speeds(host, delta: float) -> void:
	if delta <= 0.0:
		return
	for h in host.active_handles():
		var n: Node3D = host.entity(h)
		if n == null or not host._state.has(h):
			continue
		var st: Dictionary = host._state[h]
		var p := NativesWorld.gpos(n)
		if st.has("last_pos"):
			st["speed"] = (p - (st.last_pos as Vector3)).length() / delta
		st["last_pos"] = p
