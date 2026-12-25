extends RefCounted
## Entity bones for the mission scripts (missions round 19): GET_ENTITY_BONE_INDEX_BY_NAME, GET_PED_BONE_INDEX, the world
## frame of a bone (GET_WORLD_POSITION_OF_ENTITY_BONE, GET_PED_BONE_COORDS, ATTACH_ENTITY_TO_ENTITY and
## ATTACH_SYNCHRONIZED_SCENE_TO_ENTITY on a bone) and the bones an entity's own clip animates (PLAY_ENTITY_ANIM /
## PLAY_SYNCHRONIZED_ENTITY_ANIM on a vehicle or an object: family1's onyacht_hitbyboom_boom swings the boat trailer
## tr3's boom bone misc_e by -89 deg).
##
## A bone index is the model skeleton's own index, as the game's: vehicles the order of gamedata/vehicles/<model>/
## vehicle.json "bones" (the converter writes the skeleton in its order), peds gamedata/peds/<model>/ped.json "bones".
## Objects (props) have no exported skeleton: every name answers -1 (the game's "no such bone"), and -1 / 0 is the
## entity's root wherever a bone is taken. Frames are Godot space (the converter's y-up axes): an offset in GTA bone
## space (x, y, z) is NativesWorld.to_godot(x, y, z) in the bone's frame.
##
## The bone's world frame is the entity's transform times the bone's model-space transform: the rest pose (the vehicle
## model's Skeleton3D rest when it is built, else the vehicle.json positions with identity rotations, as the converter
## writes no rotation there), with the bones the entity's current clip animates replaced by the clip's local
## transforms at the clip's time. A ped's bones come from its posed skeleton (ScriptPed, the player's VrBody avatar);
## a ped with no built skeleton answers its root (GET_ENTITY_COORDS) for every bone. A clip that has ended leaves its
## bones where it left them until another clip moves them (INFERRED, as a ped keeps a scene's last pose).

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const VEH_DIR := "res://gamedata/vehicles"
const PED_DIR := "res://gamedata/peds"

static var _model_bones := {}  # "kind|model name" -> Array of {name, tag, parent, pos (Vector3, model space)}
static var _track_cache := {}  # Animation instance id -> {bone name or "tag_<n>": [position track, rotation track]}

## The skeleton list of the entity's model ([] when unknown).
static func bones(host, h: int) -> Array:
	var kind: String = host.entity_kind(h)
	var nm: String = _model_name(host, h)
	if nm == "" or kind == "object":
		return []
	var key := "%s|%s" % [kind, nm]
	if _model_bones.has(key):
		return _model_bones[key]
	var out: Array = []
	var path := (VEH_DIR.path_join(nm).path_join("vehicle.json")) if kind == "vehicle" else PED_DIR.path_join(nm).path_join("ped.json")
	var doc = null
	var n: Node3D = host.entity(h)
	var veh_model = n.get("model") if n != null and kind == "vehicle" else null
	if veh_model != null and is_instance_valid(veh_model) and veh_model.get("manifest") is Dictionary and not (veh_model.manifest as Dictionary).is_empty():
		doc = veh_model.manifest
	elif FileAccess.file_exists(path):
		doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	if doc is Dictionary:
		for b in doc.get("bones", []):
			var p: Array = b.get("pos", [0.0, 0.0, 0.0])
			out.push_back({"name": str(b.get("name", "")), "tag": int(b.get("tag", 0)), "parent": int(b.get("parent", -1)),
				"pos": Vector3(float(p[0]), float(p[1]), float(p[2]))})
	_model_bones[key] = out
	return out

static func _model_name(host, h: int) -> String:
	if h == host.player_handle():
		return str(host.player_model)
	var n: Node3D = host.entity(h)
	if n is ScriptPed:
		return (n as ScriptPed).model_name
	if n != null and n.get("model_name") != null and str(n.get("model_name")) != "":
		return str(n.get("model_name"))
	return host.model_name(host.entity_model(h))

## GET_ENTITY_BONE_INDEX_BY_NAME: the bone's index in the model skeleton, -1 when the model has no such bone.
static func bone_index(host, h: int, bone_name: String) -> int:
	var bs := bones(host, h)
	var want := bone_name.to_lower()
	for i in bs.size():
		if String(bs[i].name).to_lower() == want:
			return i
	return -1

## GET_PED_BONE_INDEX: the index of the bone with that tag (ped bone ids are tags), -1 when none.
static func bone_index_by_tag(host, h: int, tag: int) -> int:
	var bs := bones(host, h)
	for i in bs.size():
		if int(bs[i].tag) == tag:
			return i
	return -1

## The entity's root frame (Godot world): a ped's root is PED_ROOT_HEIGHT above its node, as GET_ENTITY_COORDS has it.
static func root_frame(host, h: int) -> Transform3D:
	var n: Node3D = host.entity(h)
	if n == null:
		return Transform3D.IDENTITY
	var x := NativesWorld.gxform(n)
	if host.is_ped(h):
		x.origin.y += NativesWorld.PED_ROOT_HEIGHT
	return x

## The bone's world frame (Godot space); the root frame for a bone index < 0, out of range, or on a model without bones.
static func bone_world(host, h: int, idx: int) -> Transform3D:
	var n: Node3D = host.entity(h)
	if n == null:
		return Transform3D.IDENTITY
	var bs := bones(host, h)
	if idx < 0 or idx >= bs.size():
		return root_frame(host, h)
	if host.is_ped(h):
		var sk := _ped_skeleton(host, h)
		if sk == null:
			return root_frame(host, h)
		var si := sk.find_bone(String(bs[idx].name))
		if si < 0:
			return root_frame(host, h)
		var body: Variant = host.entity_state(h).get("body")
		if body != null and h != host.player_handle():
			return body.bone_frame(si)   # (the physics has it: where the bone is drawn)
		var base: Transform3D = sk.global_transform if sk.is_inside_tree() else NativesWorld.gxform(n)
		return base * sk.get_bone_global_pose(si)
	match frame_mode:
		"root":
			return root_frame(host, h)
		"skin":  # the bone's motion from its bind pose (Global x inverse Bind): the entity's frame at rest
			return NativesWorld.gxform(n) * model_bone(host, h, idx) * rest_bone(host, h, idx).affine_inverse()
	return NativesWorld.gxform(n) * model_bone(host, h, idx)

## DIAGNOSTICS (missions round 19, the bone frame question): "full" (the bone's frame, the default), "skin" (the bone's
## motion from its bind pose) or "root" (the entity's root); QC_BONE_FRAME overrides it for a run.
static var frame_mode: String = OS.get_environment("QC_BONE_FRAME") if OS.get_environment("QC_BONE_FRAME") != "" else "full"

## A bone's rest (bind) transform in the model's frame.
static func rest_bone(host, h: int, idx: int) -> Transform3D:
	var bs := bones(host, h)
	var sk := _vehicle_skeleton(host, h)
	var x := Transform3D.IDENTITY
	var i := idx
	var guard := 0
	while i >= 0 and i < bs.size() and guard < 64:
		x = _local(bs, i, {}, sk) * x
		i = int(bs[i].parent)
		guard += 1
	return x

## A bone's transform in the model's frame: the rest pose with the entity's animated bones replaced (vehicles).
static func model_bone(host, h: int, idx: int) -> Transform3D:
	var bs := bones(host, h)
	var pose: Dictionary = host.entity_state(h).get("bone_pose", {})
	var sk := _vehicle_skeleton(host, h)
	var x := Transform3D.IDENTITY
	var i := idx
	var guard := 0
	while i >= 0 and i < bs.size() and guard < 64:
		x = _local(bs, i, pose, sk) * x
		i = int(bs[i].parent)
		guard += 1
	return x

static func _local(bs: Array, i: int, pose: Dictionary, sk: Skeleton3D) -> Transform3D:
	var nm: String = bs[i].name
	if pose.has(nm):
		return pose[nm]
	if sk != null:
		var si := sk.find_bone(nm)
		if si >= 0:
			return sk.get_bone_rest(si)
	var par: int = bs[i].parent
	var pp: Vector3 = bs[par].pos if par >= 0 and par < bs.size() else Vector3.ZERO
	return Transform3D(Basis.IDENTITY, (bs[i].pos as Vector3) - pp)

static func _vehicle_skeleton(host, h: int) -> Skeleton3D:
	if host.entity_kind(h) != "vehicle":
		return null
	var n: Node3D = host.entity(h)
	var m = n.get("model") if n != null else null
	if m == null or not is_instance_valid(m):
		return null
	var sk = m.get("skeleton")
	return sk if is_instance_valid(sk) and sk is Skeleton3D else null

static func _ped_skeleton(host, h: int) -> Skeleton3D:
	var n: Node3D = host.entity(h)
	if n is ScriptPed and (n as ScriptPed).built and (n as ScriptPed).skeleton != null:
		return (n as ScriptPed).skeleton
	if h == host.player_handle():
		var body = host.player_body()
		if body != null and body.get("avatar") != null and body.avatar.get("skeleton") is Skeleton3D:
			return body.avatar.skeleton
	return null

## Each frame: the bones a vehicle's or an object's current clip animates (its "anim" state: a TASK_PLAY_ANIM-style
## clip at anim_t, or a scene clip at the scene's time), kept in its "bone_pose" (bone name -> local transform, model
## axes) for bone_world, and posed on a built vehicle's skeleton so the model moves with them.
static func tick(host, handles: Array = host.entity_handles()) -> void:
	for h in handles:
		var kind: String = host.entity_kind(h)
		if kind != "vehicle" and kind != "object":
			continue
		var st: Dictionary = host._state.get(h, {})
		var a: Array = st.get("anim", [])
		if a.size() < 3:
			continue
		var anim: Animation = ClipDicts.animation_streamed(a[0], a[1])   # (null until it has streamed in)
		if anim == null:
			continue
		var t := 0.0
		if int(a[2]) >= 0:
			var sc: Dictionary = host.scenes.get(int(a[2]), {})
			if sc.is_empty():
				continue
			var length := anim.length
			t = minf(float(sc.phase) * float(sc.duration), length) if float(sc.duration) > 0.0 else float(sc.phase) * length
			if bool(sc.get("looped", false)) and float(sc.duration) > 0.0 and length > 0.0:
				t = fmod(float(sc.phase) * float(sc.duration), length)
		else:
			t = float(st.get("anim_t", 0.0))
		var bs := bones(host, h)
		if bs.is_empty():
			continue
		var tracks := _tracks(anim)
		var pose: Dictionary = st.get_or_add("bone_pose", {})
		var sk := _vehicle_skeleton(host, h)
		for i in bs.size():
			var nm: String = bs[i].name
			var tr: Array = tracks.get(nm, tracks.get("tag_%d" % int(bs[i].tag), []))
			if tr.is_empty() or i == 0:
				continue  # the root's track is the mover's business (scenes place the entity)
			var rest := _local(bs, i, {}, sk)
			var p: Vector3 = anim.position_track_interpolate(tr[0], t) if tr[0] >= 0 else rest.origin
			var q: Quaternion = anim.rotation_track_interpolate(tr[1], t) if tr[1] >= 0 else rest.basis.get_rotation_quaternion()
			var local := Transform3D(Basis(q), p)
			pose[nm] = local
			if sk != null:
				var si := sk.find_bone(nm)
				if si >= 0:
					sk.set_bone_pose_position(si, p)
					sk.set_bone_pose_rotation(si, q)

## Track indices of an animation by bone ("Skeleton3D:<name>" paths): name -> [position track, rotation track].
static func _tracks(anim: Animation) -> Dictionary:
	var k := anim.get_instance_id()
	if _track_cache.has(k):
		return _track_cache[k]
	var out := {}
	for i in anim.get_track_count():
		var path := str(anim.track_get_path(i))
		if not path.begins_with("Skeleton3D:"):
			continue
		var nm := path.substr(11)
		var e: Array = out.get_or_add(nm, [-1, -1])
		match anim.track_get_type(i):
			Animation.TYPE_POSITION_3D:
				e[0] = i
			Animation.TYPE_ROTATION_3D:
				e[1] = i
	_track_cache[k] = out
	return out

## GTA rotation (degrees: x pitch, y roll, z yaw; the order ScriptHost.scene_origin uses) as a Godot basis.
static func gta_basis(rot: Vector3) -> Basis:
	return Basis(Vector3.UP, deg_to_rad(rot.z)) * Basis(Vector3.RIGHT, deg_to_rad(rot.x)) * Basis(Vector3.BACK, -deg_to_rad(rot.y))

## The inverse of gta_basis: (pitch, roll, yaw) in degrees, yaw in -180..180.
static func gta_rotation(b: Basis) -> Vector3:
	var e := b.orthonormalized().get_euler(EULER_ORDER_YXZ)
	return Vector3(rad_to_deg(e.x), -rad_to_deg(e.z), rad_to_deg(e.y))
