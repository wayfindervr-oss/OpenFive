extends RefCounted
## Tow trucks (missions round 17: Tonya1 "Pulling Favors" and the towing odd job share one towing core, tonya1 0x277EC /
## towing). The game hooks a vehicle when the tow truck's lowered hook touches one end of it (its physics); the scripts
## only ask whether a vehicle hangs on the truck (IS_VEHICLE_ATTACHED_TO_TOW_TRUCK, GET_ENTITY_ATTACHED_TO_TOW_TRUCK) and
## attach or drop one themselves (ATTACH_VEHICLE_TO_TOW_TRUCK, DETACH_*). Here the hook is a point behind the truck:
## a vehicle whose front or rear end comes within HOOK_REACH of it while the player drives the truck is hooked and then
## follows the truck rigidly (its pose relative to the truck kept). The release is the game's own: "Hold
## ~INPUT_VEH_HEADLIGHT~ to drop off the vehicle" (TOWT_HELP_UH; tonya1 reads no control for it, so the drop is the
## vehicle's, not the script's): INPUT_VEH_HEADLIGHT held RELEASE_S with the truck standing lets the vehicle go. INFERRED:
## the hook's reach, the rigid tow and the hold time stand in for the crane's physics (VR-forced on the Quest's budget:
## no rope / joint simulation); the crane's raise and lower (INPUT_VEH_MOVE_UD, TOW_TUT_03) is not modelled.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

## the tow truck models (towtruck: the big crane truck Tonya1 and the impound use; towtruck2 the small one)
static var TOW_MODELS := [YscVm.wrap32(YscVm.joaat("towtruck")), YscVm.wrap32(YscVm.joaat("towtruck2"))]
const HOOK_BACK := 4.3   ## m behind the truck's centre: the towtruck's rear extent (its exported bbox, 3.50..4.28 m)
const HOOK_REACH := 2.0  ## m between the hook and the hooked end, INFERRED
const HALF_LENGTH := 2.4 ## m, a car's half length (centre to its front or rear end), INFERRED for any model
const RELEASE_CONTROL := 74  ## INPUT_VEH_HEADLIGHT
const RELEASE_S := 1.0   ## s the release is held before the hook lets go, INFERRED
const STANDING := 0.5    ## m/s, the truck counts as standing below this

static func install(vm, host) -> void:
	# (tow truck, vehicle) -> BOOL
	vm.register("IS_VEHICLE_ATTACHED_TO_TOW_TRUCK", func(v, _t, a: Array) -> Variant:
		var towed := towed_by(host, v.as_int(a[0]))
		return 1 if towed != 0 and towed == v.as_int(a[1]) else 0)
	# (tow truck) -> entity (0: none)
	vm.register("GET_ENTITY_ATTACHED_TO_TOW_TRUCK", func(v, _t, a: Array) -> Variant:
		return towed_by(host, v.as_int(a[0])))
	# (tow truck, vehicle, rear, hook offset x, y, z): the scripts' own hook-up (the hook's offset is not modelled)
	vm.register("ATTACH_VEHICLE_TO_TOW_TRUCK", func(v, _t, a: Array) -> Variant:
		attach(host, v.as_int(a[0]), v.as_int(a[1]))
		return null)
	# (tow truck, vehicle)
	vm.register("DETACH_VEHICLE_FROM_TOW_TRUCK", func(v, _t, a: Array) -> Variant:
		if towed_by(host, v.as_int(a[0])) == v.as_int(a[1]):
			detach(host, v.as_int(a[0]))
		return null)
	# (vehicle) -> BOOL: dropped from whichever truck had it
	vm.register("DETACH_VEHICLE_FROM_ANY_TOW_TRUCK", func(v, _t, a: Array) -> Variant:
		var truck := truck_of(host, v.as_int(a[0]))
		if truck != 0:
			detach(host, truck)
		return 1 if truck != 0 else 0)
	vm.register("IS_VEHICLE_ATTACHED_TO_ANY_TOW_TRUCK", func(v, _t, a: Array) -> Variant:
		return 1 if truck_of(host, v.as_int(a[0])) != 0 else 0)

static func is_tow_truck(host, h: int) -> bool:
	return h != 0 and host.entity(h) != null and YscVm.wrap32(host.entity_model(h)) in TOW_MODELS

## The vehicle a truck tows (0: none, or it no longer exists).
static func towed_by(host, truck: int) -> int:
	var tow: Dictionary = host.entity_state(truck).get("tow", {})
	var h := int(tow.get("vehicle", 0))
	return h if h != 0 and host.entity(h) != null else 0

static func truck_of(host, veh: int) -> int:
	return int(host.entity_state(veh).get("towed_by", 0)) if host.entity(veh) != null else 0

static func attach(host, truck: int, veh: int) -> void:
	var tn: Node3D = host.entity(truck)
	var vn: Node3D = host.entity(veh)
	if tn == null or vn == null or truck == veh:
		return
	var tp := NativesWorld.gpos(tn)
	var ty := NativesWorld.gyaw(tn)
	# the vehicle's pose in the truck's frame (Godot space, yaw about +y), kept while it hangs on the hook
	var off := (NativesWorld.gpos(vn) - tp).rotated(Vector3.UP, -ty)
	host.entity_state(truck)["tow"] = {"vehicle": veh, "offset": off, "yaw": NativesWorld.gyaw(vn) - ty}
	host.entity_state(veh)["towed_by"] = truck
	_hold(vn, true)

static func detach(host, truck: int) -> void:
	var veh := int(host.entity_state(truck).get("tow", {}).get("vehicle", 0))
	host.entity_state(truck).erase("tow")
	host.entity_state(truck)["tow_released"] = veh
	if veh != 0 and host.entity(veh) != null:
		host.entity_state(veh).erase("towed_by")
		var vn: Node3D = host.entity(veh)
		_hold(vn, false)

## A towed vehicle's body is carried by the truck, not simulated (as CutsceneBones.hold_vehicle holds a cutscene's car;
## by duck typing, so this file does not load the vehicle scripts).
static func _hold(n: Node3D, on: bool) -> void:
	if not n is RigidBody3D:
		return
	var rb := n as RigidBody3D
	if on:
		if "wait_for_ground" in rb:
			rb.set("wait_for_ground", false)
		rb.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
		rb.linear_velocity = Vector3.ZERO
		rb.angular_velocity = Vector3.ZERO
	rb.freeze = on
	rb.set_physics_process(not on)

## Each frame: the player's tow truck hooks the vehicle at its hook; every towed vehicle follows its truck.
static func tick(host, delta: float) -> void:
	var pv: int = host.ped_vehicle(host.player_handle())
	if is_tow_truck(host, pv) and towed_by(host, pv) == 0:
		# a vehicle just let go is not hooked again until it is clear of the hook (the truck drives off)
		var released := int(host.entity_state(pv).get("tow_released", 0))
		var hit := _at_hook(host, pv, released)
		if hit != 0:
			attach(host, pv, hit)
		elif released != 0 and _at_hook(host, pv, 0, HOOK_REACH + 1.0) != released:
			host.entity_state(pv).erase("tow_released")
	elif is_tow_truck(host, pv):
		var tow: Dictionary = host.entity_state(pv)["tow"]
		var holding: bool = host.control_state(RELEASE_CONTROL, 0) \
			and float(host.entity_state(pv).get("speed", 0.0)) < STANDING
		tow["release_s"] = float(tow.get("release_s", 0.0)) + delta if holding else 0.0
		if float(tow["release_s"]) >= RELEASE_S:
			detach(host, pv)
	for h in host.entity_handles():
		if not (host._state.get(h, {}) as Dictionary).has("tow"):
			continue
		var veh := towed_by(host, h)
		if veh == 0:
			host.entity_state(h).erase("tow")
			continue
		var tow: Dictionary = host.entity_state(h)["tow"]
		var tn: Node3D = host.entity(h)
		var ty := NativesWorld.gyaw(tn)
		NativesWorld.set_gpos(host.entity(veh), NativesWorld.gpos(tn) + (tow.offset as Vector3).rotated(Vector3.UP, ty))
		NativesWorld.set_gyaw(host.entity(veh), ty + float(tow.yaw))
		host.entity_state(veh)["speed"] = float(host.entity_state(h).get("speed", 0.0))

## The vehicle with an end (front or rear) within HOOK_REACH of the truck's hook, 0 if none.
static func _at_hook(host, truck: int, skip := 0, reach := HOOK_REACH) -> int:
	var tn: Node3D = host.entity(truck)
	var tg: Array = NativesWorld.to_gta(NativesWorld.gpos(tn))
	var ty := NativesWorld.gyaw(tn)
	var hook := Vector2(tg[0], tg[1]) - Vector2(-sin(ty), cos(ty)) * HOOK_BACK
	var best := 0
	var bd := reach
	for h in host.entity_handles():
		if h == truck or h == skip or host.entity_kind(h) != "vehicle" or truck_of(host, h) != 0:
			continue
		var n: Node3D = host.entity(h)
		var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
		if absf(float(g[2]) - float(tg[2])) > 3.0:
			continue
		var y := NativesWorld.gyaw(n)
		var f := Vector2(-sin(y), cos(y))
		for end in [Vector2(g[0], g[1]) + f * HALF_LENGTH, Vector2(g[0], g[1]) - f * HALF_LENGTH]:
			var d := hook.distance_to(end)
			if d < bd:
				bd = d
				best = h
	return best
