extends SceneTree
## Revolver round 2 (11-06 playtest: "the revolver floats above the hand"): the revolver's model against the pistol .50's
## (the same Gun_GripR in the data): each model's mesh box in the model frame, its skeleton's Gun_GripR rest and the
## data's, the skin's bind of the grip bone. Prints only.
## Run: QC_WEAPON_DELTAS=<build folder> Godot --headless --path . --script res://scripts/combat/tools/revolver_grip_probe.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	for w in ["WEAPON_PISTOL50", "WEAPON_PISTOL", "WEAPON_REVOLVER"]:
		var info := WeaponData.get_info(w)
		if info.is_empty():
			print(w, ": no data")
			continue
		var m := HeldWeapon.load_glb(str(info["glb"]))
		root.add_child(m)
		await process_frame
		var box := AABB()
		var first := true
		for mi in m.find_children("*", "MeshInstance3D", true, false):
			var a := (m.global_transform.affine_inverse() * (mi as MeshInstance3D).global_transform) * (mi as MeshInstance3D).get_aabb()
			box = a if first else box.merge(a)
			first = false
			print("   mesh %s xf %s skin %s" % [mi.name, str((mi as MeshInstance3D).transform.origin), (mi as MeshInstance3D).skin != null])
		var sk := m.find_children("*", "Skeleton3D", true, false)
		var gr := Vector3.INF
		if not sk.is_empty():
			var s := sk[0] as Skeleton3D
			var bi := s.find_bone("Gun_GripR")
			if bi >= 0:
				gr = (m.global_transform.affine_inverse() * s.global_transform) * s.get_bone_global_rest(bi).origin
			print("   skeleton xf %s" % str((m.global_transform.affine_inverse() * s.global_transform).origin))
		print("%s: mesh box %s .. %s | Gun_GripR skeleton %s data %s" % [w, str(box.position), str(box.end), str(gr), str(WeaponData.bone(info, "Gun_GripR").get("pos"))])
		m.queue_free()
	quit(0)
