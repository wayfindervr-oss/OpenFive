extends RefCounted
## The player's aim (PLAYER namespace free-aim / targeting natives), from the rig.
##
## The player aims while the AIM control is held (ScriptControls: left trigger in VR, right mouse on
## the desktop). The aim ray is ScriptHost.aim_ray(): the player node's own aim_ray() when it has
## one (the VR rig: the weapon hand), else the active camera's forward axis. An entity counts as
## aimed at when the ray passes within AIM_RADIUS of its centre (a ped's chest, ped root + 0.3 m)
## and it is within AIM_RANGE. GTA's own lock-on rules (target priority, lock-on distance per
## weapon) are not modelled; free aim is what the VR player does anyway.
##
## Signatures follow nativedb. Several are unnamed in this build; they take effect once named.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const AIM := 25            ## INPUT_AIM
const AIM_RADIUS := 0.6    ## m: how close to an entity's centre the aim ray must pass
const AIM_RANGE := 120.0   ## m
const PED_CHEST := 0.3     ## m above the ped root

static func install(vm, host) -> void:
	vm.register("IS_PLAYER_FREE_AIMING", func(_v, _t, _a: Array) -> Variant:
		return 1 if aiming(host) else 0)
	vm.register("IS_PLAYER_FREE_AIMING_AT_ENTITY", func(v, _t, a: Array) -> Variant:
		return 1 if aiming(host) and aimed_at(host, v.as_int(a[1])) else 0)
	vm.register("IS_PLAYER_TARGETTING_ENTITY", func(v, _t, a: Array) -> Variant:
		return 1 if aiming(host) and aimed_at(host, v.as_int(a[1])) else 0)
	vm.register("IS_PLAYER_TARGETTING_ANYTHING", func(_v, _t, _a: Array) -> Variant:
		return 1 if aiming(host) and target(host) != 0 else 0)
	# (player, Entity* out) -> BOOL
	vm.register("GET_ENTITY_PLAYER_IS_FREE_AIMING_AT", func(v, t, a: Array) -> Variant:
		var h := target(host) if aiming(host) else 0
		v.store_ptr(t, a[1], h)
		return 1 if h != 0 else 0)
	vm.register("GET_PLAYER_TARGET_ENTITY", func(v, t, a: Array) -> Variant:
		var h := target(host) if aiming(host) else 0
		v.store_ptr(t, a[1], h)
		return 1 if h != 0 else 0)

## (missions round 30: an eye at a scope's eyepiece is aiming down it, as the game's aim through a scope; VR has no aim
## button for the scope: the eye at it is the aim. QC_OLD_SCOPE_SCREEN=1: the AIM control only)
static func aiming(host) -> bool:
	if host.control_state(AIM, 0):
		return true
	return host.has_method("screen_view") and host.screen_view().get("scope", false)

## Centre of an entity the aim tests against (Godot space).
static func centre(host, h: int) -> Vector3:
	var n: Node3D = host.entity(h)
	if n == null:
		return Vector3.INF
	var p := NativesWorld.gpos(n)
	if host.is_ped(h):
		p.y += NativesWorld.PED_ROOT_HEIGHT + PED_CHEST
	return p

## Whether the aim ray passes within AIM_RADIUS of the entity's centre, in front, within range.
static func aimed_at(host, h: int) -> bool:
	var r: Array = host.aim_ray()
	if r.is_empty():
		return false
	var c := centre(host, h)
	if c == Vector3.INF:
		return false
	var o: Vector3 = r[0]
	var d: Vector3 = (r[1] as Vector3).normalized()
	var along := (c - o).dot(d)
	if along <= 0.0 or along > AIM_RANGE:
		return false
	return (o + d * along).distance_to(c) <= AIM_RADIUS

## The nearest entity (ped, vehicle or object; not the player) the aim ray passes, 0 when none.
static func target(host) -> int:
	var r: Array = host.aim_ray()
	if r.is_empty():
		return 0
	var best := 0
	var bd := INF
	for h in host.entity_handles():
		if h == host.player_handle() or not aimed_at(host, h):
			continue
		var d := (centre(host, h) - (r[0] as Vector3)).length()
		if d < bd:
			bd = d
			best = h
	return best
