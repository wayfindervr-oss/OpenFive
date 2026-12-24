extends RefCounted
## The money round's natives (10-27): the scripts' pickups (the shop clerk's bag in shoprobberies / re_shoprobbery,
## the ATM robber's cash in re_atmrobbery, the security van's in re_securityvan: CREATE_PICKUP of a pickups.meta
## money type with its value) over GamePickups, and the peds' money (SET_PED_MONEY / GET_PED_MONEY over PedMoney).
## Installed by ScriptHost after the shared tables and before the pins (natives_pins aliases the unnamed hashes of
## DOES_PICKUP_EXIST, REMOVE_PICKUP and HAS_PICKUP_BEEN_COLLECTED onto these names: converter/gta5/ysc_pins.py holds
## the evidence). Also attaches FreeRoamUnlocks (free roam's random-event and shop-robbery state).

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const Pickups := preload("res://scripts/money/pickups.gd")
const PedMoney := preload("res://scripts/money/ped_money.gd")
const Data := preload("res://scripts/money/money_data.gd")
## blip handles for pickups: their own range above natives_ui's (BLIP_HANDLE_BASE 1 << 20 counts up from there)
const PICKUP_BLIP_BASE := (1 << 20) + (1 << 19)
## the random-event library's "an event is running" global (re_atmrobbery 0x9359 sets it, 0xE8A2 clears it)
const RE_RUNNING_GLOBAL := 114953

static func _pickups(host) -> Node:
	if host is Node and (host as Node).is_inside_tree():
		return Pickups.of((host as Node).get_tree())
	if host is Object and (host as Object).has_meta("qc_pickups"):
		return (host as Object).get_meta("qc_pickups")
	return null

const MELEE_WEAPONS := ["weapon_knife", "weapon_nightstick", "weapon_hammer", "weapon_bat", "weapon_crowbar",
	"weapon_golfclub", "weapon_bottle", "weapon_dagger", "weapon_hatchet", "weapon_knuckle", "weapon_machete",
	"weapon_switchblade", "weapon_wrench", "weapon_battleaxe", "weapon_poolcue", "weapon_flashlight"]
const THROWN_WEAPONS := ["weapon_grenade", "weapon_stickybomb", "weapon_smokegrenade", "weapon_bzgas", "weapon_molotov",
	"weapon_proxmine", "weapon_pipebomb", "weapon_ball", "weapon_flare", "weapon_snowball"]
static var _kinds: Dictionary = {}

## A weapon hash's IS_PED_ARMED kind: 0 unarmed, 1 melee, 2 thrown / explosive, 4 other (guns).
static func armed_kind(w: int) -> int:
	if _kinds.is_empty():
		for n in MELEE_WEAPONS:
			_kinds[YscVm.wrap32(YscVm.joaat(n))] = 1
		for n in THROWN_WEAPONS:
			_kinds[YscVm.wrap32(YscVm.joaat(n))] = 2
		_kinds[YscVm.wrap32(YscVm.joaat("weapon_unarmed"))] = 0
		_kinds[0] = 0
	return int(_kinds.get(YscVm.wrap32(w), 4))

## Whether node `p`'s heading points at `o` within `angle_deg` (GTA forward: (-sin yaw, cos yaw), the ground plane).
static func facing(p: Node3D, o: Node3D, angle_deg: float) -> bool:
	var a := NativesWorld.to_gta(NativesWorld.gpos(p))
	var b := NativesWorld.to_gta(NativesWorld.gpos(o))
	var d := Vector2(float(b[0]) - float(a[0]), float(b[1]) - float(a[1]))
	if d.length() < 0.01:
		return true
	var y := NativesWorld.gyaw(p)
	var fwd := Vector2(-sin(y), cos(y))
	return rad_to_deg(fwd.angle_to(d.normalized())) <= angle_deg and rad_to_deg(fwd.angle_to(d.normalized())) >= -angle_deg

static func install(vm, host) -> void:
	var next_blip := [PICKUP_BLIP_BASE]
	# (pickup hash, x, y, z, placement flags, value, p6, model hash) -> Pickup: a pickups.meta type at a GTA point, worth
	# `value` (the money reward). The model is the type's unless a model is given. Placed on the ground under the point
	# (INFERRED for every placement flag: the game's flags snap / orient / fix the pickup).
	vm.register("CREATE_PICKUP", func(v, _t, a: Array) -> Variant:
		var pk := _pickups(host)
		if pk == null:
			return 0
		var nm := Data.pickup_name(int(v.as_int(a[0])))
		var at := NativesWorld.to_godot(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))
		var model := ""
		var names: Variant = host.get("_prop_models")
		if a.size() > 7 and int(v.as_int(a[7])) != 0 and names is Dictionary:
			model = str((names as Dictionary).get(int(v.as_int(a[7])) & 0xFFFFFFFF, ""))
		return pk.create(nm, at, int(v.as_int(a[5])) if a.size() > 5 else 0, true, true, model))
	# (pickup hash, x, y, z, place on ground, model hash) -> Object: a portable pickup is an object (the shop clerk's
	# cash bag, PICKUP_PORTABLE_CRATE_UNFIXED with the bag's model, that the clerk's synchronized scene fills; the
	# money pickup is made at its place afterwards). Made as the host's script object of the model (the pickup type's
	# when none is given); a stand-in object when the model is not exported (the scene still needs the entity).
	vm.register("CREATE_PORTABLE_PICKUP", func(v, _t, a: Array) -> Variant:
		var at := NativesWorld.to_godot(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))
		var model := int(v.as_int(a[5])) if a.size() > 5 else 0
		if model == 0:
			model = YscVm.wrap32(YscVm.joaat(str(Data.pickup(Data.pickup_name(int(v.as_int(a[0])))).get("model", ""))))
		var h: int = host.create_object(model, at, false) if host.has_method("create_object") else 0
		if h == 0:
			var n := Node3D.new()
			n.name = "PortablePickup_%08X" % (model & 0xFFFFFFFF)
			n.position = at
			if host is Node and (host as Node).is_inside_tree():
				(host as Node).get_parent().add_child(n)
			h = host.register_entity(n, "object", model)
		var pk := _pickups(host)
		if pk != null:
			pk.add_portable(h, host.entity(h), Data.pickup_name(int(v.as_int(a[0]))))
		return h)
	# (object, prevent, p2): whether the player may collect (carry) a portable pickup. shoprobberies calls
	# 0x26909BE8B0CCD35B with (bag, FALSE, FALSE) as the clerk's scene puts the bag down (states 3 / 4 of static 74), then
	# waits for the bag to be on the player (state 5): PREVENT_COLLECTION_OF_PORTABLE_PICKUP's (Object, BOOL, BOOL) shape
	# (INFERRED). The call beside it, 0x4285E11B28063EE0, is SET_ENTITY_VISIBLE since missions round 20 (natives_pins)
	vm.register("PREVENT_COLLECTION_OF_PORTABLE_PICKUP", func(v, _t, a: Array) -> Variant:
		var pk := _pickups(host)
		if pk != null:
			pk.set_portable_prevented(int(v.as_int(a[0])), int(v.as_int(a[1])) != 0)
		return null)
	# (entity, entity) -> BOOL: a carried portable pickup is attached to its carrier (the bag on the player: the
	# robbery's take is paid then, shoprobberies 0xE972 -> 0xD5F4, the scripts' cash library)
	vm.register("IS_ENTITY_ATTACHED_TO_ENTITY", func(v, _t, a: Array) -> Variant:
		var pk := _pickups(host)
		var e := int(v.as_int(a[0]))
		var o := int(v.as_int(a[1]))
		if pk != null and pk.carried_by(e) != 0 and pk.carried_by(e) == o:
			return 1
		return 1 if int(host.entity_state(e).get("attached_to", 0)) == o and o != 0 else 0)
	vm.register("DOES_PICKUP_EXIST", func(v, _t, a: Array) -> Variant:
		var pk := _pickups(host)
		return 1 if pk != null and pk.exists(int(v.as_int(a[0]))) else 0)
	vm.register("HAS_PICKUP_BEEN_COLLECTED", func(v, _t, a: Array) -> Variant:
		var pk := _pickups(host)
		return 1 if pk != null and pk.was_collected(int(v.as_int(a[0]))) else 0)
	vm.register("REMOVE_PICKUP", func(v, _t, a: Array) -> Variant:
		var pk := _pickups(host)
		if pk != null:
			pk.remove(int(v.as_int(a[0])))
		return null)
	vm.register("GET_PICKUP_COORDS", func(v, _t, a: Array) -> Variant:
		var pk := _pickups(host)
		var p: Vector3 = pk.position_of(int(v.as_int(a[0]))) if pk != null else Vector3.INF
		if p == Vector3.INF:
			return [0.0, 0.0, 0.0]
		var g := NativesWorld.to_gta(p)
		return [v.f32(g[0]), v.f32(g[1]), v.f32(g[2])])
	# (pickup) -> Object: the pickup's object as an entity handle (registered when first asked)
	vm.register("GET_PICKUP_OBJECT", func(v, _t, a: Array) -> Variant:
		var pk := _pickups(host)
		var n: Node3D = pk.node_of(int(v.as_int(a[0]))) if pk != null else null
		if n == null:
			return 0
		if n.has_meta("qc_handle"):
			return int(n.get_meta("qc_handle"))
		var h: int = host.register_entity(n, "object", 0)
		n.set_meta("qc_handle", h)
		return h)
	# the radar blip on a pickup (natives_ui's blip record, with the pickup's position)
	vm.register("ADD_BLIP_FOR_PICKUP", func(v, _t, a: Array) -> Variant:
		var h: int = next_blip[0]
		next_blip[0] += 1
		var data := {"call": "ADD_BLIP_FOR_PICKUP", "handle": h, "args": a.map(func(x): return x)}
		var pk := _pickups(host)
		var p: Vector3 = pk.position_of(int(v.as_int(a[0]))) if pk != null else Vector3.INF
		if p != Vector3.INF:
			data["pos"] = NativesWorld.to_gta(p)
		host.ui_call("blip_add", data)
		host.blips[h] = true
		return h)
	# (ped, p1, p2) -> the place beside a dead ped where its pickups lie (the body's ground point, INFERRED)
	vm.register("GET_DEAD_PED_PICKUP_COORDS", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(int(v.as_int(a[0])))
		if n == null:
			return [0.0, 0.0, 0.0]
		var g := NativesWorld.to_gta(NativesWorld.gpos(n))
		return [v.f32(g[0]), v.f32(g[1]), v.f32(g[2])])
	# (ped, other ped, angle deg) -> BOOL: the ped's heading points within `angle` of the other ped (on the ground
	# plane). The robberies' hold-up and the clerk's reaction ask it (shoprobberies 0x591: the player facing the clerk
	# within 45; 0xC5EB: the clerk facing the player within 90). Unbound before (always false).
	vm.register("IS_PED_FACING_PED", func(v, _t, a: Array) -> Variant:
		var p: Node3D = host.entity(int(v.as_int(a[0])))
		var o: Node3D = host.entity(int(v.as_int(a[1])))
		if p == null or o == null:
			return 0
		return 1 if facing(p, o, v.as_float(a[2])) else 0)
	# (ped, type flags) -> BOOL: the ped holds a weapon of the kinds asked (nativedb's flags: 1 melee, 2 explosive /
	# thrown, 4 any other: guns). The robberies gate every hold-up on it (shoprobberies 0xC5BC (player, 7); the van's
	# guards (ped, 4 / 6)). The kind of a weapon from its name (MELEE_WEAPONS / THROWN_WEAPONS below, INFERRED lists).
	vm.register("IS_PED_ARMED", func(v, _t, a: Array) -> Variant:
		var w: int = host.entity_state(int(v.as_int(a[0]))).get("weapon", YscVm.wrap32(YscVm.joaat("weapon_unarmed")))
		return 1 if armed_kind(w) & int(v.as_int(a[1])) != 0 else 0)
	# (x, y, z, radius) -> BOOL: a sphere in the camera's view (re_atmrobbery 0x291: the ATM point, 2.5 m, before the
	# mugging starts within 120 m; the random events start what the player can see). The frustum of the view's
	# camera (VR: the head's), the centre or a point of the sphere's rim towards the view's centre.
	vm.register("IS_SPHERE_VISIBLE", func(v, _t, a: Array) -> Variant:
		# missions round 27: while the scripts render their own camera, its view (jewelry_setup1's glasses: each target's
		# three 0.1 m spheres must be in the photo's frame)
		if host.has_method("sphere_in_script_view"):
			var sv: int = host.sphere_in_script_view([v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])], v.as_float(a[3]))
			if sv >= 0:
				return sv
		var cam: Camera3D = null
		if host is Node and (host as Node).is_inside_tree():
			cam = (host as Node).get_viewport().get_camera_3d()
		if cam == null:
			return 0
		var c := NativesWorld.to_godot(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var r: float = v.as_float(a[3])
		if XrView.in_frustum(cam, c):
			return 1
		var toward := (cam.global_position + (-cam.global_basis.z) * cam.global_position.distance_to(c) - c)
		if toward.length() > 0.001 and XrView.in_frustum(cam, c + toward.normalized() * minf(r, toward.length())):
			return 1
		return 0)
	# () -> BOOL, 47 scripts (every re_*, main, the family scenes, the bail bonds): false is required to launch a
	# random event (re_atmrobbery 0xD28F, next to GET_MISSION_FLAG) and true while one runs (0xCC26: the event is the
	# current one, g114952 == its id, and g114953): GET_RANDOM_EVENT_FLAG. Its setter is not called by the event
	# scripts in this build (no candidate found); the flag is answered from the random-event library's own "an event
	# is running" global g114953, which the event sets at its start (0x9359) and clears at its end (0xE8A2). INFERRED.
	vm.register("GET_RANDOM_EVENT_FLAG", func(v, _t, _a: Array) -> Variant:
		return 1 if int(v.as_int(v.global_raw(RE_RUNNING_GLOBAL))) != 0 else 0)
	vm.register("SET_PED_MONEY", func(v, _t, a: Array) -> Variant:
		PedMoney.set_money(host.entity(int(v.as_int(a[0]))), int(v.as_int(a[1])))
		return null)
	vm.register("GET_PED_MONEY", func(v, _t, a: Array) -> Variant:
		return PedMoney.money_of(host.entity(int(v.as_int(a[0])))))
	# free roam: the random events and the shop robberies a save past armenian1 / trevor1 has (story mode: nothing)
	if host is ScriptHost and not host.has_meta("free_roam_unlocks"):
		var fru: Node = (load("res://scripts/money/free_roam_unlocks.gd") as GDScript).call("attach", host)
		host.set_meta("free_roam_unlocks", fru)
	# the odd jobs' natives and free roam's odd-job unlocks (money round 2)
	preload("res://scripts/money/natives_odd_jobs.gd").install(vm, host)
