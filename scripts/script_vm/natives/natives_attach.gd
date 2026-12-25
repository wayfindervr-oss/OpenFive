extends RefCounted
## Entity attachments and bones (missions round 19): ATTACH_ENTITY_TO_ENTITY (497 call sites in 61 story missions, the
## most called native the engine did not bind), DETACH_ENTITY, IS_ENTITY_ATTACHED, GET_ENTITY_ATTACHED_TO,
## IS_ENTITY_ATTACHED_TO_ANY_*, ATTACH_ENTITY_TO_ENTITY_PHYSICALLY, the bone queries (GET_ENTITY_BONE_INDEX_BY_NAME,
## GET_PED_BONE_INDEX, GET_PED_BONE_COORDS, GET_WORLD_POSITION_OF_ENTITY_BONE) and the entity's full rotation
## (GET_ENTITY_ROTATION / SET_ENTITY_ROTATION: unbound until now, so every rotation read (0, 0, 0)).
##
## An attachment is kept on the child's state ("attach": parent, bone, offset, rotation, flags; "attached_to": the
## parent, which natives_money's IS_ENTITY_ATTACHED_TO_ENTITY reads too). Each frame, after the scenes, clips, routes and
## tow trucks have moved the parents, every attached entity is put at parent bone frame x offset x rotation (parents
## first, so a chain follows). The game's attachments are kinematic the same way (no physics until DETACH_ENTITY's
## dynamic flag). An attached physics body (a vehicle) is held kinematic; detached with dynamic it is let go again. A
## ped child stays upright (its yaw only), as the host's peds do in scenes. A parent that no longer exists drops its
## children where they are. VR: the player attached is carried the same way (his rig), unless he sits in a vehicle.
##
## Signatures follow nativedb (ATTACH_ENTITY_TO_ENTITY: entity1, entity2, boneIndex, xPos, yPos, zPos, xRot, yRot, zRot,
## p9, useSoftPinning, collision, isPed, vertexIndex, fixedRot, p15). Soft pinning and the vertex index are not
## modelled (rigid attachments); fixedRot TRUE keeps the child's rotation the offset's in the parent's frame (what this
## implements in every case: the rotation follows the parent, INFERRED for fixedRot FALSE, which in the game lets
## physics turn the child).

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const EntityBones := preload("res://scripts/script_vm/entity_bones.gd")

## DIAGNOSTICS (missions round 19 bisects): QC_R19_OFF=key,... answers those natives as before this round (0) from frame
## QC_R19_OFF_AFTER on: bone (GET_ENTITY_BONE_INDEX_BY_NAME), wpos (bone positions), rot (GET_ENTITY_ROTATION), setrot.
static var _off_keys := PackedStringArray(OS.get_environment("QC_R19_OFF").split(",", false))
static var _off_after := int(OS.get_environment("QC_R19_OFF_AFTER")) if OS.get_environment("QC_R19_OFF_AFTER") != "" else 0
static func _off(host, key: String) -> bool:
	return not _off_keys.is_empty() and key in _off_keys and int(host.vm.frame) >= _off_after

static func install(vm, host) -> void:
	# (entity1, entity2, bone, x, y, z, rx, ry, rz, p9, soft, collision, isPed, vertex, fixedRot, rotOrder)
	vm.register("ATTACH_ENTITY_TO_ENTITY", func(v, _t, a: Array) -> Variant:
		attach(host, v.as_int(a[0]), v.as_int(a[1]), v.as_int(a[2]),
			Vector3(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5])), Vector3(v.as_float(a[6]), v.as_float(a[7]), v.as_float(a[8])),
			{"collision": v.as_int(a[11]) != 0, "is_ped": v.as_int(a[12]) != 0, "fixed_rot": v.as_int(a[14]) != 0})
		return null)
	# (entity1, entity2, bone1, bone2, x1, y1, z1 (the point on entity2), x2, y2, z2 (the point on entity1), rx, ry, rz,
	# break force, fixedRot, p15, collision, teleport, p18): held rigidly with the two points together (INFERRED: no
	# joint physics, VR-forced on the Quest's budget as the tow truck's hook)
	vm.register("ATTACH_ENTITY_TO_ENTITY_PHYSICALLY", func(v, _t, a: Array) -> Variant:
		var on_parent := Vector3(v.as_float(a[4]), v.as_float(a[5]), v.as_float(a[6]))
		var on_child := Vector3(v.as_float(a[7]), v.as_float(a[8]), v.as_float(a[9]))
		var rot := Vector3(v.as_float(a[10]), v.as_float(a[11]), v.as_float(a[12]))
		# child root = parent point x rotation x (- child point): the offset of the child's root in the parent's frame
		var b := EntityBones.gta_basis(rot)
		var off := NativesWorld.to_godot(on_parent.x, on_parent.y, on_parent.z) - b * NativesWorld.to_godot(on_child.x, on_child.y, on_child.z)
		var g: Array = NativesWorld.to_gta(off)
		attach(host, v.as_int(a[0]), v.as_int(a[1]), v.as_int(a[2]), Vector3(g[0], g[1], g[2]), rot,
			{"collision": v.as_int(a[16]) != 0, "physically": true})
		return null)
	# (entity, dynamic, collision)
	vm.register("DETACH_ENTITY", func(v, _t, a: Array) -> Variant:
		detach(host, v.as_int(a[0]), v.as_int(a[1]) != 0)
		return null)
	vm.register("IS_ENTITY_ATTACHED", func(v, _t, a: Array) -> Variant:
		return 1 if parent_of(host, v.as_int(a[0])) != 0 else 0)
	vm.register("GET_ENTITY_ATTACHED_TO", func(v, _t, a: Array) -> Variant:
		return parent_of(host, v.as_int(a[0])))
	for pair in [["IS_ENTITY_ATTACHED_TO_ANY_PED", "ped"], ["IS_ENTITY_ATTACHED_TO_ANY_VEHICLE", "vehicle"],
			["IS_ENTITY_ATTACHED_TO_ANY_OBJECT", "object"]]:
		var kind: String = pair[1]
		vm.register(pair[0], func(v, _t, a: Array) -> Variant:
			var p := parent_of(host, v.as_int(a[0]))
			return 1 if p != 0 and host.entity_kind(p) == kind else 0)
	# -- bones --
	vm.register("GET_ENTITY_BONE_INDEX_BY_NAME", func(v, t, a: Array) -> Variant:
		if _off(host, "bone"):
			return 0
		return EntityBones.bone_index(host, v.as_int(a[0]), v.read_string(t, a[1])))
	vm.register("GET_ENTITY_BONE_COUNT", func(v, _t, a: Array) -> Variant:
		return EntityBones.bones(host, v.as_int(a[0])).size())
	# (ped, bone id) -> index: ped bone ids are the skeleton's tags; an id the ped has not is its root (0), as the game
	# answers (INFERRED: the scripts pass the index straight on to ATTACH / GET_WORLD_POSITION_OF_ENTITY_BONE)
	vm.register("GET_PED_BONE_INDEX", func(v, _t, a: Array) -> Variant:
		return maxi(EntityBones.bone_index_by_tag(host, v.as_int(a[0]), v.as_int(a[1])), 0))
	# (ped, bone id, x, y, z) -> the bone's world position plus the offset in the bone's frame
	vm.register("GET_PED_BONE_COORDS", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		var w := EntityBones.bone_world(host, h, EntityBones.bone_index_by_tag(host, h, v.as_int(a[1])))
		return _vec(v, w * NativesWorld.to_godot(v.as_float(a[2]), v.as_float(a[3]), v.as_float(a[4]))))
	# (entity, bone index) -> world position (0x75DF72FC74EED046: natives_pins.INFERRED)
	vm.register("GET_WORLD_POSITION_OF_ENTITY_BONE", func(v, _t, a: Array) -> Variant:
		if _off(host, "wpos"):
			return [0.0, 0.0, 0.0]
		return _vec(v, EntityBones.bone_world(host, v.as_int(a[0]), v.as_int(a[1])).origin))
	vm.register("GET_WORLD_ROTATION_OF_ENTITY_BONE", func(v, _t, a: Array) -> Variant:
		var r := EntityBones.gta_rotation(EntityBones.bone_world(host, v.as_int(a[0]), v.as_int(a[1])).basis)
		return [v.f32(r.x), v.f32(r.y), v.f32(r.z)])
	# -- rotation (entity, order) -> (pitch, roll, yaw) degrees; order 2 is the scripts' (the convention of
	# ScriptHost.scene_origin; other orders answer the same, INFERRED) --
	vm.register("GET_ENTITY_ROTATION", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null or _off(host, "rot"):
			return [0.0, 0.0, 0.0]
		var r := EntityBones.gta_rotation(NativesWorld.gxform(n).basis)
		return [v.f32(r.x), v.f32(r.y), v.f32(r.z)])
	# (entity, pitch, roll, yaw, order, p5): peds keep upright (yaw only)
	vm.register("SET_ENTITY_ROTATION", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null or _off(host, "setrot"):
			return null
		var rot := Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))
		if host.is_ped(v.as_int(a[0])):
			NativesWorld.set_gyaw(n, deg_to_rad(rot.z))
			return null
		var x := NativesWorld.gxform(n)
		x.basis = EntityBones.gta_basis(rot).scaled(x.basis.get_scale())
		_set_xform(n, x)
		return null)

static func _vec(v, p: Vector3) -> Array:
	var g: Array = NativesWorld.to_gta(p)
	return [v.f32(g[0]), v.f32(g[1]), v.f32(g[2])]

static func _set_xform(n: Node3D, x: Transform3D) -> void:
	if n.is_inside_tree():
		n.global_transform = x
	else:
		n.transform = x

## The entity the child is attached to (0: none, or the parent no longer exists).
static func parent_of(host, h: int) -> int:
	if host.entity(h) == null:
		return 0
	var at: Dictionary = host.entity_state(h).get("attach", {})
	var p := int(at.get("parent", 0))
	return p if p != 0 and host.entity(p) != null else 0

static func attach(host, child: int, parent: int, bone: int, pos: Vector3, rot: Vector3, flags: Dictionary) -> void:
	var cn: Node3D = host.entity(child)
	if cn == null or host.entity(parent) == null or child == parent:
		return
	# no cycles: a parent already hanging (directly or not) on the child is not attached to it
	var p := parent
	var guard := 0
	while p != 0 and guard < 32:
		if p == child:
			return
		p = parent_of(host, p)
		guard += 1
	var st: Dictionary = host.entity_state(child)
	st["attach"] = {"parent": parent, "bone": bone, "pos": pos, "rot": rot, "flags": flags}
	st["attached_to"] = parent
	if host.is_ped(child) and child != host.player_handle():
		st.erase("move")  # the ped is carried now, not walking
	_hold(cn, true)
	_place(host, child)

static func detach(host, child: int, dynamic: bool) -> void:
	var st: Dictionary = host.entity_state(child)
	if not st.has("attach"):
		return
	st.erase("attach")
	st.erase("attached_to")
	var cn: Node3D = host.entity(child)
	if cn != null and dynamic:
		_hold(cn, false)

## An attached physics body is carried, not simulated (natives_tow._hold's way, by duck typing).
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

## The child's world frame from its attachment (Godot space: the child's root, as GET_ENTITY_COORDS has it).
static func attached_frame(host, child: int) -> Transform3D:
	var at: Dictionary = host.entity_state(child).get("attach", {})
	var parent := int(at.get("parent", 0))
	var base := EntityBones.bone_world(host, parent, int(at.get("bone", -1)))
	var pos: Vector3 = at.get("pos", Vector3.ZERO)
	var rot: Vector3 = at.get("rot", Vector3.ZERO)
	return base * Transform3D(EntityBones.gta_basis(rot), NativesWorld.to_godot(pos.x, pos.y, pos.z))

static func _place(host, child: int) -> void:
	var cn: Node3D = host.entity(child)
	if cn == null:
		return
	var w := attached_frame(host, child)
	if host.is_ped(child):
		var yaw := w.basis.get_euler(EULER_ORDER_YXZ).y
		if child == host.player_handle():
			if host.ped_vehicle(child) != 0:
				return  # seated: the vehicle carries him
		w = Transform3D(Basis(Vector3.UP, yaw), w.origin - Vector3(0.0, NativesWorld.PED_ROOT_HEIGHT, 0.0))
	_set_xform(cn, w)
	var parent := int(host.entity_state(child)["attach"].get("parent", 0))
	host.entity_state(child)["speed"] = float(host.entity_state(parent).get("speed", 0.0))

## Each frame: the animated bones (EntityBones.tick), then every attached entity at its parent's bone, parents first.
static func tick(host, _delta: float) -> void:
	if host.OLD_HANDLES:
		EntityBones.tick(host)
	var done := {}
	if host.OLD_HANDLES:
		for h in host.entity_handles():
			_tick_one(host, h, done, 0)
		return
	# (12-24) one pass over the states for both: only what plays a clip or holds an attachment (its parents by _tick_one)
	var clips := []
	var held := []
	for h in host._state:
		var st: Dictionary = host._state[h]
		if st.has("anim"):
			clips.push_back(h)
		if st.has("attach"):
			held.push_back(h)
	if not clips.is_empty():
		EntityBones.tick(host, clips)
	for h in held:
		if host._entities.has(h):
			_tick_one(host, h, done, 0)

static func _tick_one(host, h: int, done: Dictionary, depth: int) -> void:
	if done.has(h) or depth > 32:
		return
	done[h] = true
	var st: Dictionary = host.entity_state(h)
	if not st.has("attach"):
		return
	var parent := int(st["attach"].get("parent", 0))
	if parent == 0 or host.entity(parent) == null:
		detach(host, h, true)  # the parent is gone: the child stays where it is
		return
	_tick_one(host, parent, done, depth + 1)
	_place(host, h)
