extends SceneTree
## First person: no geometry of the player's own head (head, hair, beard, teeth, a hat: any drawn vertex mostly skinned
## to SKEL_Head or a bone under it) is ever drawn in the player's view. The 10-29 headset ("Michael's own head fills
## the windshield" in a jacked landstalker, veh@van) after free roam's story scripts had put his outfit on.
## For each protagonist's first-person body, default outfit and the story scripts' outfit (apply_script_outfit with the
## model's default drawables, as ScriptHost._player_outfit sends it), on foot, seated, through an entry clip and after a
## re-apply in the seat, standing up again:
##   * a mesh with head vertices is never drawn by a camera (visible, on a render layer, not shadows only),
##   * on foot it still casts its shadow (shadows only); in a vehicle it is out of the shadow pass (render layer 0).
## Skips when gamedata/chars or gamedata/peds is not exported.
## Run: Godot --headless --path . --script res://scripts/tests/test_fp_head.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _run() -> void:
	if not FileAccess.file_exists("res://gamedata/chars/player_zero/ped.json"):
		print("skip  (gamedata/chars not exported)")
		quit(0)
		return
	var tmp := OS.get_user_data_dir().path_join("test_fp_head")
	DirAccess.make_dir_recursive_absolute(tmp)
	QuestPrefs.CFG_OVERRIDE = tmp.path_join("prefs.cfg")
	QuestPrefs.ARGS_OVERRIDE = tmp.path_join("args.txt")
	for ped in ["player_zero", "player_one", "player_two"]:
		if not FileAccess.file_exists("res://gamedata/chars/%s/ped.json" % ped):
			continue
		var head := Node3D.new()
		root.add_child(head)
		head.position = Vector3(0, 1.65, 0)
		var body := VrBody.new()
		root.add_child(body)
		if not body.setup(ped, head, head, head):
			check(false, "%s loads" % ped)
			continue
		await _frames(2)
		_check_view(body, "%s default outfit, on foot" % ped, false)
		var seat := Node3D.new()
		root.add_child(seat)
		seat.position = Vector3(3, 0, 0)
		var dict_name := "veh@van@ds@base"
		body.sit_in(seat, Vector3(0, 0.5, 0), dict_name)
		await _frames(2)
		_check_view(body, "%s default outfit, seated" % ped, true)
		body.stand_up()
		await _frames(2)
		_check_view(body, "%s default outfit, on foot again" % ped, false)
		if ScriptPed.exists(ped):
			var outfit := {}
			for c in ScriptPed.model_manifest(ped).get("default_outfit", {}):
				outfit[int(c)] = [0, 0, 0]
			check(body.apply_script_outfit(ped, outfit), "%s script outfit applied" % ped)
			await _frames(2)
			_check_fp_clip(body, ped)
			_check_view(body, "%s script outfit, on foot" % ped, false)
			body.sit_in(seat, Vector3(0, 0.5, 0), dict_name)
			await _frames(2)
			_check_view(body, "%s script outfit, seated" % ped, true)
			# an entry clip (VehicleDriver._play_clips): the body is posed by the clip in the car's frame
			var a: Animation = ClipDicts.animation(dict_name, "sit")
			if a != null:
				body.pose_vehicle_clip(seat, a, 0.0, Transform3D.IDENTITY)
				await _frames(2)
				_check_view(body, "%s script outfit, entry clip" % ped, true)
				body.clear_vehicle_clip()
			# the scripts set a component again while the player sits
			check(body.apply_script_outfit(ped, outfit), "%s script outfit re-applied in the seat" % ped)
			await _frames(2)
			_check_view(body, "%s script outfit re-applied, seated" % ped, true)
			body.stand_up()
			await _frames(2)
			_check_view(body, "%s script outfit, on foot again" % ped, false)
		seat.queue_free()
		body.queue_free()
		head.queue_free()
		await process_frame
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)

## Memory round 10-31 add-on: the script outfit's materials carry the first-person neck / collar clip, as the default
## outfit's (ScriptPed.slot_meshes passed no fp_clip to PedMaterials.build: the collar drawn near the eyes).
func _check_fp_clip(body: VrBody, ped: String) -> void:
	var n := 0
	var clipped := 0
	for mi in body._script_meshes:
		if not is_instance_valid(mi):
			continue
		var mm := mi as MeshInstance3D
		for s in mm.get_surface_override_material_count():
			var mat: Material = mm.get_surface_override_material(s)
			if not mat is ShaderMaterial:
				continue   # (a hidden surface: PedMaterials.hidden)
			n += 1
			var sh := (mat as ShaderMaterial).shader
			if mat.has_meta(&"qc_fp_clip") and (sh == null or sh.code.contains(PedMaterials.FP_EYE_GLOBAL)):
				clipped += 1
	check(n > 0 and clipped == n, "%s script outfit: every material has the first-person clip (%d of %d)" % [ped, clipped, n])

## Every mesh of the body with head vertices: never drawn by a camera; its shadow on foot, none in a vehicle.
func _check_view(body: VrBody, what: String, in_vehicle: bool) -> void:
	var skel := body.avatar.skeleton
	var head_bones := _head_bones(skel)
	var drawn: Array[String] = []
	var shadow_wrong: Array[String] = []
	var heads := 0
	for n in body.avatar.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		if mi.mesh == null or not mi.is_visible_in_tree():
			continue
		var hv := _head_vertices(mi, skel, head_bones)
		if hv == 0:
			continue
		heads += 1
		var in_view := mi.layers != 0 and mi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		if in_view:
			drawn.append("%s (%d head vertices, layers %d, cast_shadow %d)" % [mi.name, hv, mi.layers, mi.cast_shadow])
		var casts := mi.layers != 0 and mi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if casts == in_vehicle:
			shadow_wrong.append(String(mi.name))
	check(heads > 0, "%s: head meshes found (%d)" % [what, heads])
	check(drawn.is_empty(), "%s: no head geometry drawn in the view %s" % [what, drawn])
	check(shadow_wrong.is_empty(), "%s: head shadow %s %s" % [what, "off in the vehicle" if in_vehicle else "kept on foot", shadow_wrong])

## SKEL_Head and every bone under it.
func _head_bones(skel: Skeleton3D) -> Dictionary:
	var out := {}
	var h := skel.find_bone("SKEL_Head")
	for b in skel.get_bone_count():
		var p := b
		while p >= 0 and p != h:
			p = skel.get_bone_parent(p)
		if p == h and h >= 0:
			out[skel.get_bone_name(b)] = true
	return out

## Drawn vertices with at least half their weight on the head's bones.
func _head_vertices(mi: MeshInstance3D, skel: Skeleton3D, head_bones: Dictionary) -> int:
	var skin := mi.skin
	if skin == null:
		return 0
	var bind_name := []
	for i in skin.get_bind_count():
		var bn := String(skin.get_bind_name(i))
		bind_name.append(bn if bn != "" else skel.get_bone_name(skin.get_bind_bone(i)))
	var count := 0
	for si in mi.mesh.get_surface_count():
		var mat := mi.get_active_material(si)
		if mat != null and mat == PedMaterials.hidden():
			continue
		var arr := mi.mesh.surface_get_arrays(si)
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var bones = arr[Mesh.ARRAY_BONES]
		var w = arr[Mesh.ARRAY_WEIGHTS]
		var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
		if v.is_empty() or bones == null or w == null:
			continue
		var stride: int = (bones as Variant).size() / v.size()
		var used := {}
		if idx.is_empty():
			for i in v.size():
				used[i] = true
		else:
			for i in idx:
				used[i] = true
		for i in used:
			var hw := 0.0
			for k in stride:
				var bi: int = bones[i * stride + k]
				if bi < bind_name.size() and head_bones.has(bind_name[bi]):
					hw += float(w[i * stride + k])
			if hw >= 0.5:
				count += 1
	return count
