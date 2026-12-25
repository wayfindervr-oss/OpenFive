## (no class_name: preloaded, a checkout whose class cache is older still runs)
extends Node
## Long sessions, round 2 (12-24): the vehicles nobody owns any more, and the minute line that names who costs what.
## Child of VehicleDriver.
##
## A vehicle the player got into left the population for good (TrafficPopulation.player_took, PoliceDispatch's, the air
## traffic's, a spawned one) and nothing ever took it back: each one stayed for the session with its full physics step
## and, bailed out of on the move, its engine running, wherever the player went. The game's population owns such a car
## again and removes it once the player is away and not looking. Here:
##  * a car the player left whose engine still runs (left while rolling, GtaAudio.EXIT_RUNNING_MS) switches it off once
##    it has come to a stop (INFERRED);
##  * a car the player left goes, out of view, REMOVE_M from the player (EntityCull's range for script vehicles), the
##    last one driven LAST_M away; over LEFT_MAX left cars the oldest beyond CROWD_M goes first. Never the one the
##    player is in, one a running script owns (ScriptHost.vehicle_claimed) or one with somebody in it;
##  * its nodes are freed a few per frame (Population.free_piecewise), as the traffic's.
## The ranges are INFERRED (the game's own are its code's). At rest a vehicle sleeps: GtaVehicle._rest_tick.
## QC_OLD_VEHICLE_UPKEEP=1: left cars stay, as before (the minute line is still printed).

static var OLD_UPKEEP := OS.get_environment("QC_OLD_VEHICLE_UPKEEP") == "1"
const TICK_S := 0.5
const REMOVE_M := 250.0
const LAST_M := 400.0
const LEFT_MAX := 6
const CROWD_M := 80.0
const FREE_US := 1000
const MINUTE_S := 60.0
const STOPPED_MS := 0.5

static var removed := 0        ## left cars removed in the session

var driver: VehicleDriver
var left: Array = []           ## vehicles the player got out of, oldest first
var _t := TICK_S
var _minute := MINUTE_S
var _freeing: Array = []
var _steps0 := {}              ## vehicle instance id -> its steps at the last minute line

func _ready() -> void:
	driver.exited.connect(_on_exited)
	driver.entered.connect(func(v: GtaVehicle) -> void: left.erase(v))

## (the world's streamer may come up after the driver, or be made again)
func _find_ground() -> void:
	if GtaVehicle.ground_ready.is_valid():
		return
	var w: Variant = driver.world
	var sm: Variant = w.get("streamer") if w != null and is_instance_valid(w) and "streamer" in w else null
	if is_instance_valid(sm) and sm is Object and (sm as Object).has_method("collision_ready_at"):
		GtaVehicle.ground_ready = Callable(sm, "collision_ready_at")

func _exit_tree() -> void:
	GtaVehicle.ground_ready = Callable()
	for v in _freeing:
		if is_instance_valid(v) and not v.is_inside_tree():
			v.free()

func _on_exited(v: GtaVehicle) -> void:
	left.erase(v)
	left.append(v)

func _process(dt: float) -> void:
	if not _freeing.is_empty():
		var t0 := Time.get_ticks_usec()
		var n: Variant = _freeing.back()
		if not is_instance_valid(n) or Population.free_piecewise(n, FREE_US):
			_freeing.pop_back()
		FrameProbe.add("veh.upkeep.free", Time.get_ticks_usec() - t0)
	_minute -= dt
	if _minute <= 0.0:
		_minute = MINUTE_S
		for l in minute_lines():
			print(l)
	_t -= dt
	if _t <= 0.0:
		_t = TICK_S
		tick()

func tick() -> void:
	_find_ground()
	left = left.filter(func(v: Variant) -> bool: return is_instance_valid(v))
	if OLD_UPKEEP:
		return
	# (the driver's own list kept every script vehicle ever made: nearest_enterable copies and walks it)
	driver.vehicles = driver.vehicles.filter(func(v: Variant) -> bool: return is_instance_valid(v))
	if driver.player == null or not is_instance_valid(driver.player) or not driver.player.is_inside_tree():
		return
	var at: Vector3 = driver.player.global_position
	var cam: Camera3D = driver.player.get_viewport().get_camera_3d()
	var host := _host()
	var over := left.size() - LEFT_MAX
	for i in left.size():
		var v: GtaVehicle = left[i]
		if v == driver.current or v.rider or not v.is_inside_tree():
			continue
		if v.engine_on and not v.freeze and v.linear_velocity.length() < STOPPED_MS:
			v.engine_on = false
		var d := v.global_position.distance_to(at)
		var last := i == left.size() - 1
		if d < (LAST_M if last else (CROWD_M if i < over else REMOVE_M)):
			continue
		if v.controller != null and is_instance_valid(v.controller):
			continue   # (somebody has it again)
		if cam != null and XrView.in_frustum(cam, v.global_position) and d < 1000.0:
			continue
		if host != null and host.has_method("vehicle_claimed") and bool(host.call("vehicle_claimed", v)):
			continue
		_remove(v, d, host)
		return   # (one a tick)

func _remove(v: GtaVehicle, d: float, host: Node) -> void:
	print("[vehicle] %s, left by the player %.0f m away: back to the population (removed)" % [v.model_name, d])
	left.erase(v)
	driver.vehicles.erase(v)
	if host != null and host.has_method("forget_vehicle"):
		host.call("forget_vehicle", v)
	for n in ["EngineAudio", "VehicleSfx", "EngineDistant"]:
		var a := v.get_node_or_null(n)
		if a != null:
			a.queue_free()
	v.remove_from_group(GtaVehicle.GROUP)
	v.visible = false
	v.collision_layer = 0
	v.collision_mask = 0
	v.set_physics_process(false)
	v.freeze = true
	v.disable_mode = CollisionObject3D.DISABLE_MODE_REMOVE
	v.process_mode = Node.PROCESS_MODE_DISABLED
	_freeing.append(v)
	removed += 1

func _host() -> Node:
	return driver.get_parent().get_node_or_null("ScriptHost") if driver.get_parent() != null else null

## Who has a vehicle: the player, the ones the player left, the traffic (out / parked / pooled), the police, the air and
## sea traffic, trains, the scripts (owned / let go), anything else.
func owner_of(v: GtaVehicle, host: Node = null) -> String:
	if v == driver.current:
		return "player"
	if left.has(v):
		return "left"
	if v.kind == "train":
		return "train"
	var c: Variant = v.controller
	if c != null and is_instance_valid(c):
		if not v.visible:
			return "pooled"
		if c is TrafficPopulation:
			for ag in (c as TrafficPopulation).parked_cars:
				if ag.car == v:
					return "parked"
			return "traffic"
		var s: Script = (c as Object).get_script()
		var f := s.resource_path.get_file().get_basename() if s != null else ""
		return {"police_dispatch": "police", "ambient_air_sea": "air/sea"}.get(f, f if f != "" else "other")
	if host != null and host.has_method("vehicle_claimed"):
		var k: Variant = host.call("vehicle_claimed", v)
		if bool(k):
			return "script"
		if str(v.name).begins_with("ScriptVehicle_"):
			return "script let go"
	return "other"

## The minute's lines: the synthesising engines (GtaEngineAudio.minute_report) and the live vehicles by owner with
## their physics steps.
func minute_lines() -> PackedStringArray:
	var out := PackedStringArray()
	if not is_inside_tree():
		return out
	var host := _host()
	var cam := get_viewport().get_camera_3d()
	var lp := cam.global_position if cam != null else Vector3.ZERO
	out.append(GtaEngineAudio.minute_report(lp, func(v: GtaVehicle) -> String: return owner_of(v, host)))
	var by := {}      # owner -> [count, stepping now, steps in the minute]
	var top: Array = []
	var now := {}
	var n := 0
	for v in get_tree().get_nodes_in_group(GtaVehicle.GROUP):
		if not (v is GtaVehicle):
			continue
		n += 1
		var o := owner_of(v, host)
		var id: int = v.get_instance_id()
		var st: int = v.steps - int(_steps0.get(id, 0))
		now[id] = v.steps
		var r: Array = by.get_or_add(o, [0, 0, 0])
		r[0] += 1
		r[1] += 1 if v.is_physics_processing() and v.can_process() and not v.resting else 0
		r[2] += st
		if st > 0:
			top.append([st, "%s %s %.0f m%s" % [v.model_name, o, v.global_position.distance_to(lp),
				" asleep" if v.resting else (" at %.1f m/s" % v.linear_velocity.length() if not v.freeze else "")]])
	_steps0 = now
	var parts := PackedStringArray()
	for o in by:
		parts.append("%s %d (stepping %d, %d steps)" % [o, by[o][0], by[o][1], by[o][2]])
	top.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var tops := PackedStringArray()
	for t in top.slice(0, 5):
		tops.append("%d %s" % [t[0], t[1]])
	out.append("[vehicles] %d live: %s; left cars removed %d; most steps: %s" % [n, ", ".join(parts), removed, "; ".join(tops)])
	return out
