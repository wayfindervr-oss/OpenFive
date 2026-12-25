extends RefCounted
## Script peds stand on the ground (headset round 11-02: the taxi fare, Taxi_Procedural, and stranger peds stood sunk
## to their waists in the pavement).
##
## The host places a script ped's root (GTA entity coords) PED_ROOT_HEIGHT above its feet, exactly where the script
## says. But scripts hand CREATE_PED / SET_ENTITY_COORDS ground-level points as often as root-level ones: a vehicle
## node's or a pickup spot's z is the road surface, GET_GROUND_Z_FOR_3D_COORD's answer is the ground itself. In the
## game that never shows, because a ped is a physical capsule: its ground probe stands it on the collision under it
## the frame after it is placed, and it falls when there is none (INFERRED from the game's behaviour; ambient peds
## are stood the same way here, AmbientPed.snap_to_ground). The host's script peds had no physics, so a ground-level
## point left the feet PED_ROOT_HEIGHT under the surface.
##
## settle() stands every free script ped on the static collision under it: a ray from PROBE_UP above its root (so a
## root given at ground level finds that ground) to PROBE_DOWN below its feet. Peds the game does not let physics
## move are left alone: seated in a vehicle, in a synchronized scene, attached, climbing, frozen
## (FREEZE_ENTITY_POSITION), on a recorded route (its points carry their own heights), and the player (his rig). A ped
## is probed when it moved since its last stand and otherwise every RECHECK_S (the collision under it may have
## streamed in since; GET_GROUND_Z answers FALSE until it does, and the ped keeps its height while there is none).

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const PROBE_UP := 0.6     ## m above the root: a root up to this far under the floor still finds it
const PROBE_DOWN := 2.0   ## m below the feet: further down the ped keeps its height (no free fall here)
const RECHECK_S := 1.0    ## s between probes of a ped that has not moved

## Whether physics may stand the ped: not seated, posed, carried, climbing or frozen.
static func free_to_settle(host, h: int, st: Dictionary) -> bool:
	if h == host.player_handle() or int(st.get("vehicle", 0)) != 0:
		return false
	if st.has("attach") or st.has("climb") or st.has("waypoint") or bool(st.get("frozen", false)) or st.has("body"):
		return false
	var a: Array = st.get("anim", [])
	return not (a.size() >= 3 and int(a[2]) >= 0)  # a synchronized scene places it (a[2] = scene id)

## Per frame (ScriptHost._process, after the tasks have moved their peds).
static func settle(host, delta: float, space: PhysicsDirectSpaceState3D) -> void:
	if space == null:
		return
	for h in host._entities.keys():
		if not host.is_ped(h):
			continue
		var n: Node3D = host.entity(h)
		if not (n is ScriptPed):
			continue
		var st: Dictionary = host.entity_state(h)
		if not (n is ScriptPed) or not n.is_inside_tree() or not free_to_settle(host, h, st):
			continue
		var p := NativesWorld.gpos(n)
		var last: Vector3 = st.get("ground_at", Vector3.INF)
		var wait: float = float(st.get("ground_wait", 0.0)) - delta
		if last.is_equal_approx(p) and wait > 0.0:
			st["ground_wait"] = wait
			continue
		st["ground_wait"] = RECHECK_S
		var y = floor_y(space, p)
		if y != null:
			p.y = float(y)
			NativesWorld.set_gpos(n, p)
		st["ground_at"] = p

## The height of the static floor under a ped whose feet stand at `feet` (Godot space), or null when no collision is
## there. Other bodies (vehicles, props pushed around, the player) are passed through, as AmbientPed.snap_to_ground.
static func floor_y(space: PhysicsDirectSpaceState3D, feet: Vector3) -> Variant:
	var top := feet + Vector3(0.0, NativesWorld.PED_ROOT_HEIGHT + PROBE_UP, 0.0)
	var q := PhysicsRayQueryParameters3D.create(top, feet - Vector3(0.0, PROBE_DOWN, 0.0))
	var ex: Array[RID] = []
	for i in 4:
		q.exclude = ex
		var hit := space.intersect_ray(q)
		if hit.is_empty():
			return null
		var c: Object = hit.get("collider")
		if c == null or c is StaticBody3D:
			return (hit["position"] as Vector3).y
		ex.append(hit["rid"])
	return null
