extends RefCounted
## Missions round 31: the FIRE natives the story's petrol and fires need (chinese2, Crystal Maze), on PetrolTrail
## (scripts/script_vm/petrol_trail.gd):
##   START_SCRIPT_FIRE (x, y, z, max children, gas fire) -> fire handle; REMOVE_SCRIPT_FIRE (fire)
##   GET_CLOSEST_FIRE_POS (Vector3* out, x, y, z) -> BOOL: the nearest burning fire (script fires, burning petrol, the
##       combat fires), FALSE when nothing burns
##   GET_NUMBER_OF_FIRES_IN_RANGE (x, y, z, radius) -> int, pinned on 0xE8D2BD34CCB74431 (INFERRED, from its uses:
##       chinese2 0x178EB / 0x17919 test each poured trail point with radius 0.6 and "> 0"); STOP_FIRE_IN_RANGE
##   GET_CURRENT_PED_WEAPON_ENTITY_INDEX (ped, p1) -> the weapon object in the hand (pinned on 0x484426882F80CACE)
##   IS_PED_SHOOTING (ped) -> BOOL, pinned on 0x65F146FF416F109F (named in FORMATS since the money round; unbound
##       until now): the player while INPUT_ATTACK (24) is held with a weapon in hand and control on. Other peds:
##       FALSE (as before). chinese2's pour (0x10292) needs it with the jerry can.
## The pour itself is the engine's (tick below): the player shooting with WEAPON_PETROLCAN in hand pours petrol on the
## ground under the can's nozzle (HAND_AHEAD_M ahead, POUR_RIGHT_M right). Unbound before this round: every query answered 0.
## QC_OLD_SCRIPT_FIRES=1 leaves all of this unbound (the old zeros); QC_OLD_PED_SHOOTING=1 only IS_PED_SHOOTING.

const PetrolTrail := preload("res://scripts/script_vm/petrol_trail.gd")
const ScriptExplosions := preload("res://scripts/script_vm/script_explosions.gd")
const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const NativesWaypoints := preload("res://scripts/script_vm/natives/natives_waypoints.gd")
const PETROLCAN := 883325847
const ATTACK := 24

static var OLD := OS.get_environment("QC_OLD_SCRIPT_FIRES") == "1"
static var OLD_SHOOTING := OS.get_environment("QC_OLD_PED_SHOOTING") == "1"

static func install(vm, host) -> void:
	PetrolTrail.reset()
	if OLD:
		return
	vm.register("START_SCRIPT_FIRE", func(v, _t, a: Array) -> Variant:
		return PetrolTrail.start_fire(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))))
	vm.register("REMOVE_SCRIPT_FIRE", func(v, _t, a: Array) -> Variant:
		PetrolTrail.remove_fire(v.as_int(a[0]))
		return null)
	vm.register("GET_CLOSEST_FIRE_POS", func(v, t, a: Array) -> Variant:
		var q := PetrolTrail.closest_fire(Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])), _combat_fires(host))
		if q == Vector3.INF:
			return 0
		NativesWaypoints._store_vec(v, t, a[0], q)
		return 1)
	vm.register("GET_NUMBER_OF_FIRES_IN_RANGE", func(v, _t, a: Array) -> Variant:
		var p := Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var r: float = v.as_float(a[3])
		var n := 0
		for h in PetrolTrail.script_fires:
			if (PetrolTrail.script_fires[h]["pos"] as Vector3).distance_to(p) <= r:
				n += 1
		for d in PetrolTrail.decals:
			if int(d[1]) == PetrolTrail.BURNING and (d[0] as Vector3).distance_to(p) <= r:
				n += 1
		for q in _combat_fires(host):
			if (q as Vector3).distance_to(p) <= r:
				n += 1
		return n)
	vm.register("STOP_FIRE_IN_RANGE", func(v, _t, a: Array) -> Variant:
		var p := Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var r: float = v.as_float(a[3])
		for h in PetrolTrail.script_fires.keys():
			if (PetrolTrail.script_fires[h]["pos"] as Vector3).distance_to(p) <= r:
				PetrolTrail.remove_fire(h)
		return null)
	if not OLD_SHOOTING:
		vm.register("IS_PED_SHOOTING", func(v, _t, a: Array) -> Variant:
			return 1 if shooting(host, v.as_int(a[0])) else 0)
	if not OLD_WEAPON_ENTITY:
		vm.register("GET_CURRENT_PED_WEAPON_ENTITY_INDEX", func(v, _t, a: Array) -> Variant:
			return weapon_entity(host, v.as_int(a[0])))

## (ped, p1) -> Entity: the weapon object in a ped's hand, 0 unarmed (pinned on 0x484426882F80CACE, INFERRED: chinese2
## 0x105A5 asks the jerry can's Gun_Nuzzle bone on it for its pour point; jewelry_heist 0x9AA8A starts a particle
## effect on it). One script object per ped, of the weapon's model, kept at the ped's hand side (HAND_AHEAD_M ahead of
## the ped's root, facing as the ped; INFERRED, the game's is the model in the ped's hand; a bone it does not have
## answers its root, EntityBones). QC_OLD_WEAPON_ENTITY=1: unbound (0, as before).
const HAND_AHEAD_M := 0.2
static var OLD_WEAPON_ENTITY := OS.get_environment("QC_OLD_WEAPON_ENTITY") == "1"

static func weapon_entity(host, ped: int) -> int:
	var pn: Node3D = host.entity(ped)
	if pn == null:
		return 0
	var st: Dictionary = host.entity_state(ped)
	var w := int(st.get("weapon", YscVm.wrap32(YscVm.joaat("weapon_unarmed"))))
	if w == YscVm.wrap32(YscVm.joaat("weapon_unarmed")):
		return 0
	var h := int(st.get("weapon_object", 0))
	var n: Node3D = host.entity(h) if h != 0 else null
	if n == null or int(st.get("weapon_object_model", 0)) != w:
		n = Node3D.new()
		n.name = "PedWeaponObject"
		h = host.register_entity(n, "object", w)
		st["weapon_object"] = h
		st["weapon_object_model"] = w
	var xf := NativesWorld.gxform(pn)
	var fwd := -xf.basis.z
	fwd.y = 0.0
	n.transform = Transform3D(Basis(Vector3.UP, NativesWorld.gyaw(pn)), xf.origin + fwd.normalized() * HAND_AHEAD_M)
	return h

## The player fires his weapon: the attack control held, a weapon in hand, control on.
static func shooting(host, ped: int) -> bool:
	if ped != host.player_handle() or not host.player_control:
		return false
	var w := int(host.entity_state(ped).get("weapon", YscVm.wrap32(YscVm.joaat("weapon_unarmed"))))
	if w == YscVm.wrap32(YscVm.joaat("weapon_unarmed")):
		return false
	return host.control_state(ATTACK, 0)

## The combat fires (CombatFire, the explosions' fires) in GTA coordinates; [] headless.
static func _combat_fires(host) -> Array:
	var out := []
	if not (host is Node) or not (host as Node).is_inside_tree():
		return out
	var cf := (host as Node).get_tree().root.get_node_or_null("CombatFire")
	if cf == null:
		return out
	for f in cf.get("fires"):
		var p: Vector3 = f["pos"]
		out.append(Vector3(p.x, -p.z, p.y))
	return out

## ScriptHost._process: the pour (the player shooting the jerry can), then the petrol's ignition and burning.
static func tick(host, delta: float) -> void:
	if OLD:
		return
	if host is Node and (host as Node).is_inside_tree():
		PetrolTrail.parent_ref = weakref((host as Node).get_parent())
	var ph: int = host.player_handle()
	if ph != 0 and int(host.entity_state(ph).get("weapon", 0)) == YscVm.wrap32(PETROLCAN) and shooting(host, ph):
		var n: Node3D = host.entity(ph)
		if n != null:
			var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
			var yaw: float = NativesWorld.gyaw(n)
			# (GTA heading: forward is (-sin, cos) of the Godot yaw, right (cos, sin), as GET_OFFSET_FROM_COORD_AND_HEADING;
			# the spout: the can in the hand HAND_AHEAD_M ahead of the ped, its nozzle POUR_RIGHT_M to the right, the
			# point chinese2 0x105A5 itself takes for the pour, so the petrol lies where the script counts it)
			var fx := -sin(yaw) * HAND_AHEAD_M + cos(yaw) * PetrolTrail.POUR_RIGHT_M
			var fy := cos(yaw) * HAND_AHEAD_M + sin(yaw) * PetrolTrail.POUR_RIGHT_M
			var at := Vector3(float(g[0]) + fx, float(g[1]) + fy, float(g[2]))
			var z = host.ground_z(at + Vector3(0, 0, 1.0)) if host.has_method("ground_z") else null
			# (no collision to ask, headless: the ped's root stands about 1 m over its feet)
			at.z = float(z) if z != null else at.z - 1.0
			PetrolTrail.pour(at)
	if not PetrolTrail.active():
		return
	var ex: Array = []
	for e in ScriptExplosions._live():
		ex.append(e[1])
	PetrolTrail.tick(delta, ex, _combat_fires(host) if not PetrolTrail.decals.is_empty() else [])
