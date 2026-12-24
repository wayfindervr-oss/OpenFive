class_name CutsceneBones
extends RefCounted
## The bone tracks of a cutscene's props and vehicles (section clips: "#<tag>:pos|rot|scale" keys in
## Godot axes, the bone's local transform, replacing its rest like ped bone tracks do).
##
## * Vehicles (GtaVehicle): bones by tag from the manifest ("bones": name, tag); wheels are the
##   model's wheel pivots (VehicleModel.wheel_nodes, the wheel meshes are not skinned), so a wheel
##   track places its pivot: position = the track's, rotation = track x rest^-1 (spin and steer as
##   the clip has them); every other bone (doors, bonnet, boot, suspension, steering wheel) is
##   posed on the model's skeleton.
## * Props: the cutscene prop export (gta5/cutexport.py export_cut_props) gives every bone of an
##   animated prop its own node "#<tag>" (rest transform, its models under it), so a track sets that
##   node's transform.
## The vehicle's own simulation is off while a cutscene drives it (CutsceneRuntime freezes it).

## Per node: tag -> [kind, target] (kind "wheel" idx / "bone" idx / "node" Node3D), built once.
static func _map_for(n: Node3D) -> Dictionary:
	if n.has_meta("cut_bone_map"):
		return n.get_meta("cut_bone_map")
	var m := {}
	if n is GtaVehicle and (n as GtaVehicle).model != null:
		var vm: GtaVehicleModel = (n as GtaVehicle).model
		var wheel_of := {}
		var ws: Array = vm.manifest.get("wheels", [])
		for i in ws.size():
			wheel_of[str(ws[i].get("bone", ""))] = i
		for b in vm.manifest.get("bones", []):
			var nm := str(b.get("name", ""))
			var tag := int(b.get("tag", -1))
			if tag <= 0:
				continue  # the chassis (root) follows the mover
			if wheel_of.has(nm) and int(wheel_of[nm]) < vm.wheel_nodes.size():
				m[tag] = ["wheel", int(wheel_of[nm]), vm.bone_index(nm)]
			elif vm.bone_index(nm) >= 0:
				m[tag] = ["bone", vm.bone_index(nm), -1]
	else:
		for c in n.find_children("#*", "Node3D", true, false):
			var tag := int(String(c.name).trim_prefix("#"))
			if tag > 0:
				m[tag] = ["node", c, -1]
	n.set_meta("cut_bone_map", m)
	return m

## Applies a clip's bone tracks ({"#tag:kind": keys}) at section-local time t. Returns the bones posed.
static func apply(n: Node3D, bones: Dictionary, t: float) -> int:
	if bones.is_empty():
		return 0
	var m := _map_for(n)
	if m.is_empty():
		return 0
	var mv: Variant = (n as GtaVehicle).model if n is GtaVehicle else null
	var vm: GtaVehicleModel = mv if mv != null and is_instance_valid(mv) else null
	var done := 0
	for key in bones:
		var tag := int(String(key).get_slice(":", 0).trim_prefix("#"))
		var kind := String(key).get_slice(":", 1)
		var tgt: Array = m.get(tag, [])
		if tgt.is_empty() or (vm == null and tgt[0] != "node"):
			continue
		var keys: PackedFloat32Array = bones[key]
		match tgt[0]:
			"wheel":
				var pv: Variant = vm.wheel_nodes[tgt[1]]
				if not is_instance_valid(pv):
					continue
				var pivot: Node3D = pv
				if kind == "pos":
					pivot.position = CutsceneData.sample_pos(keys, t)
				elif kind == "rot":
					var rest := Quaternion.IDENTITY
					if int(tgt[2]) >= 0:
						rest = vm.skeleton.get_bone_rest(int(tgt[2])).basis.get_rotation_quaternion()
					pivot.basis = Basis(CutsceneData.sample_rot(keys, t) * rest.inverse())
					vm.wheel_spin[tgt[1]].basis = Basis.IDENTITY
			"bone":
				if kind == "pos":
					vm.skeleton.set_bone_pose_position(int(tgt[1]), CutsceneData.sample_pos(keys, t))
				elif kind == "rot":
					vm.skeleton.set_bone_pose_rotation(int(tgt[1]), CutsceneData.sample_rot(keys, t))
				elif kind == "scale":
					vm.skeleton.set_bone_pose_scale(int(tgt[1]), CutsceneData.sample_pos(keys, t))
			"node":
				if not is_instance_valid(tgt[1]):
					continue
				var nd: Node3D = tgt[1]
				if kind == "pos":
					nd.position = CutsceneData.sample_pos(keys, t)
				elif kind == "rot":
					nd.quaternion = CutsceneData.sample_rot(keys, t)
				elif kind == "scale":
					nd.scale = CutsceneData.sample_pos(keys, t)
		done += 1
	return done

## A vehicle under cutscene control: no ground settling, no physics, no simulation of its own.
static func hold_vehicle(v: GtaVehicle, on: bool) -> void:
	if on:
		v.wait_for_ground = false
		v.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
		v.freeze = true
		v.linear_velocity = Vector3.ZERO
		v.angular_velocity = Vector3.ZERO
		v.set_physics_process(false)
	else:
		v.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
		v.set_physics_process(true)
		v.freeze = false
