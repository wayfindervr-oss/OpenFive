extends SceneTree
## "Body: Hands only" (VrBodyHands, user decision 2026-10-20): for each protagonist's first-person body,
##   * by default (no prefs stored) the arms are cut: no drawn vertex of the component meshes lies on the middle of
##     a forearm or upper arm (bind pose, mostly skinned to that arm),
##   * every hand vertex (mostly skinned to SKEL_x_Hand and its fingers) is still drawn,
##   * the cut is closed: the drawn surface has no more open edges than the full mesh (the caps close every rim),
##   * Full arms (the pause menu row, QuestPrefs.PREF_FP_BODY = 1) puts the full meshes back, live; Hands only cuts again.
## Prefs are pointed at scratch files (never the player's own). Skips when gamedata/chars is not exported.
## Run: Godot --headless --path . --script res://scripts/tests/test_vr_hands.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	if not FileAccess.file_exists("res://gamedata/chars/player_zero/ped.json"):
		print("skip  (gamedata/chars not exported)")
		quit(0)
		return
	var tmp := OS.get_user_data_dir().path_join("test_vr_hands")
	DirAccess.make_dir_recursive_absolute(tmp)
	QuestPrefs.CFG_OVERRIDE = tmp.path_join("prefs.cfg")
	QuestPrefs.ARGS_OVERRIDE = tmp.path_join("args.txt")
	DirAccess.remove_absolute(QuestPrefs.CFG_OVERRIDE)
	DirAccess.remove_absolute(QuestPrefs.ARGS_OVERRIDE)
	check(VrBody.hands_only_pref(), "default: Hands only")
	for ped in ["player_zero", "player_one", "player_two"]:
		if not FileAccess.file_exists("res://gamedata/chars/%s/ped.json" % ped):
			continue
		var head := Node3D.new()
		root.add_child(head)
		head.position = Vector3(0, 1.65, 0)
		var body := VrBody.new()
		root.add_child(body)
		var t0 := Time.get_ticks_msec()
		if not body.setup(ped, head, head, head):
			check(false, "%s loads" % ped)
			continue
		print("     %s body built in %d ms (hands only)" % [ped, Time.get_ticks_msec() - t0])
		check(body.hands_only, "%s: hands only" % ped)
		body.set_hands_only(false)
		VrBodyHands._cache.clear()
		t0 = Time.get_ticks_usec()
		body.set_hands_only(true)
		print("     %s arms cut in %.1f ms (uncached)" % [ped, (Time.get_ticks_usec() - t0) / 1000.0])
		var skel := body.avatar.skeleton
		var arm_mid := 0
		var hand_full := 0
		var hand_drawn := 0
		var open_full := 0
		var open_drawn := 0
		var cut_meshes := 0
		for mi in body.avatar.component_meshes.values():
			var m := mi as MeshInstance3D
			if String(m.name).get_slice("_", 0) in PedAvatar.FIRST_PERSON_HIDDEN:
				continue
			var full: Mesh = m.get_meta(&"qc_full_mesh", m.mesh)
			if m.mesh != full:
				cut_meshes += 1
			var a := _stats(full, m.skin, skel)
			var b := _stats(m.mesh, m.skin, skel, full)
			arm_mid += b["arm_mid"]
			hand_full += a["hand"]
			hand_drawn += b["hand"]
			open_full += a["open"]
			open_drawn += b["open"]
		check(cut_meshes > 0, "%s: arm skin cut (%d meshes)" % [ped, cut_meshes])
		check(arm_mid == 0, "%s: no drawn vertex mid-arm (%d)" % [ped, arm_mid])
		check(hand_drawn == hand_full and hand_full > 0, "%s: every hand vertex drawn (%d / %d)" % [ped, hand_drawn, hand_full])
		check(open_drawn <= open_full, "%s: cut closed (open edges %d, full mesh %d)" % [ped, open_drawn, open_full])
		# the pause menu row, live
		QuestPrefs.get_prefs().set_value(QuestPrefs.PREF_FP_BODY, 1)
		var restored := true
		for mi in body.avatar.component_meshes.values():
			var m := mi as MeshInstance3D
			restored = restored and m.mesh == m.get_meta(&"qc_full_mesh", m.mesh)
		check(restored and not body.hands_only, "%s: Full arms puts the full meshes back" % ped)
		check(QuestPrefs.get_prefs().has_arg("--full-arms"), "%s: Full arms written as --full-arms" % ped)
		QuestPrefs.get_prefs().set_value(QuestPrefs.PREF_FP_BODY, 0)
		check(body.hands_only and not QuestPrefs.get_prefs().has_arg("--full-arms"), "%s: Hands only again" % ped)
		# a third-person body keeps its arms
		var tp := VrBody.new()
		root.add_child(tp)
		tp.setup(ped, head, head, head, false)
		check(not tp.hands_only, "%s: third person keeps the arms" % ped)
		tp.queue_free()
		body.queue_free()
		head.queue_free()
		await process_frame
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)

## Counts over the drawn triangles: vertices on the middle of an arm bone (bind pose, >= 0.5 of the weight on the
## arm chain outside the hand), hand vertices, open (welded) edges.
## full: the uncut mesh (a cut one's cap vertices, appended after the source's, are not counted as hand vertices).
func _stats(mesh: Mesh, skin: Skin, skel: Skeleton3D, full: Mesh = null) -> Dictionary:
	var joints := {}
	for i in skin.get_bind_count():
		var bn := String(skin.get_bind_name(i))
		if bn == "":
			bn = skel.get_bone_name(skin.get_bind_bone(i))
		joints[bn] = skin.get_bind_pose(i).affine_inverse().origin
	var hand_bones := {}
	var arm_bones := {}
	for s in ["L", "R"]:
		var h := skel.find_bone("SKEL_%s_Hand" % s)
		var ua := skel.find_bone("SKEL_%s_UpperArm" % s)
		for b in skel.get_bone_count():
			var p := b
			var in_hand := false
			while p >= 0:
				if p == h:
					in_hand = true
				if p == ua:
					break
				p = skel.get_bone_parent(p)
			if p == ua:
				if in_hand:
					hand_bones[skel.get_bone_name(b)] = s
				else:
					arm_bones[skel.get_bone_name(b)] = s
	var bind_name := []
	for i in skin.get_bind_count():
		var bn := String(skin.get_bind_name(i))
		bind_name.append(bn if bn != "" else skel.get_bone_name(skin.get_bind_bone(i)))
	var out := {"arm_mid": 0, "hand": 0, "open": 0}
	for si in mesh.get_surface_count():
		var arr := mesh.surface_get_arrays(si)
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var bones = arr[Mesh.ARRAY_BONES]
		var w = arr[Mesh.ARRAY_WEIGHTS]
		var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
		if v.is_empty() or idx.is_empty() or bones == null:
			continue
		var stride: int = (bones as Variant).size() / v.size()
		var drawn := {}
		for i in idx:
			drawn[i] = true
		var src_n: int = full.surface_get_array_len(si) if full != null and si < full.get_surface_count() else v.size()
		for i in drawn:
			if i >= src_n:
				continue
			var arm := {"L": 0.0, "R": 0.0}
			var hand := 0.0
			for k in stride:
				var ww: float = w[i * stride + k]
				var bn: String = bind_name[bones[i * stride + k]] if bones[i * stride + k] < bind_name.size() else ""
				if hand_bones.has(bn):
					hand += ww
				elif arm_bones.has(bn):
					arm[arm_bones[bn]] += ww
			if hand >= 0.5:
				out["hand"] += 1
			for s in ["L", "R"]:
				if arm[s] < 0.5 or not joints.has("SKEL_%s_Hand" % s):
					continue
				var sh: Vector3 = joints["SKEL_%s_UpperArm" % s]
				var el: Vector3 = joints["SKEL_%s_Forearm" % s]
				var wr: Vector3 = joints["SKEL_%s_Hand" % s]
				for seg in [[sh, el], [el, wr]]:
					var ab: Vector3 = seg[1] - seg[0]
					var t: float = (v[i] - seg[0]).dot(ab) / ab.length_squared()
					if t > 0.3 and t < 0.7 and (v[i] - (seg[0] + ab * t)).length() < 0.15:
						out["arm_mid"] += 1
		var ids := {}
		var edges := {}
		for t in idx.size() / 3:
			for e in 3:
				var a := Vector3i((v[idx[t * 3 + e]] * 20000.0).round())
				var b := Vector3i((v[idx[t * 3 + (e + 1) % 3]] * 20000.0).round())
				for q in [a, b]:
					if not ids.has(q):
						ids[q] = ids.size()
				var ia: int = ids[a]
				var ib: int = ids[b]
				var key := Vector2i(mini(ia, ib), maxi(ia, ib))
				edges[key] = int(edges.get(key, 0)) + 1
		for k in edges:
			if edges[k] == 1:
				out["open"] += 1
	return out
