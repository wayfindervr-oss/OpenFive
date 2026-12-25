extends SceneTree
## 12-24 (the 1.6-2.8 s frames at a respawn and a mission restart): the scripts dress the player one component a call.
##   * the hand / sleeve work over the vertices is done once per mesh, whatever the number of applies, same meshes out;
##   * an apply equal to the last one on the same body does nothing; another outfit, or another body, is applied;
##   * a VM tick's calls make one apply, after the tick, of their final state; outside a tick each applies at once, and
##     CHANGE_PLAYER_PED in its own call.
## Synthetic model (no game data); with gamedata/peds exported also player_zero's own outfit, timed.
## Run: Godot --headless --path . --script res://scripts/tests/test_outfit_once.gd   (QC_OLD_OUTFIT_EACH=1 or
## QC_OLD_HANDS_MEMO=1 fails)

const MODEL := "qc_test_ped"
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

class Rig extends Node3D:
	var body: VrBody
	var rebuilt: Array = []
	func rebuild_body(m: String) -> bool:
		rebuilt.push_back(m)
		return true

class HookVm extends YscVm:
	var hook := Callable()
	func tick() -> void:
		super()
		if hook.is_valid():
			hook.call()

const BONES := ["SKEL_ROOT", "SKEL_L_UpperArm", "SKEL_L_Forearm", "SKEL_L_Hand", "SKEL_R_UpperArm", "SKEL_R_Forearm", "SKEL_R_Hand"]

func _rest(i: int) -> Vector3:   ## in the model's space: the arms along +-x
	if i == 0:
		return Vector3.ZERO
	var x: float = [0.2, 0.5, 0.75][(i - 1) % 3]
	return Vector3(x if i < 4 else -x, 1.4, 0.0)

func _skeleton() -> Skeleton3D:
	var sk := Skeleton3D.new()
	for i in BONES.size():
		sk.add_bone(BONES[i])
		var p := -1 if i == 0 else (0 if i in [1, 4] else i - 1)
		if p >= 0:
			sk.set_bone_parent(i, p)
		sk.set_bone_rest(i, Transform3D(Basis(), _rest(i) - (_rest(p) if p >= 0 else Vector3.ZERO)))
	sk.reset_bone_poses()
	return sk

## Tubes along both arms from x0 to x1 of radius r, skinned to the bone they lie on.
func _part(nm: String, x0: float, x1: float, r: float) -> Node3D:
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var uv := PackedVector2Array()
	var b := PackedInt32Array()
	var w := PackedFloat32Array()
	var idx := PackedInt32Array()
	for side in 2:
		var base := v.size()
		for i in 21:
			var x := lerpf(x0, x1, i / 20.0)
			for k in 12:
				var a := TAU * k / 12.0
				var o := Vector3(0.0, cos(a), sin(a))
				v.append(Vector3(x if side == 0 else -x, 1.4, 0.0) + o * r)
				n.append(o)
				uv.append(Vector2(k / 12.0, i / 20.0))
				b.append_array(PackedInt32Array([side * 3 + (3 if x > 0.749 else (2 if x > 0.5 else 1)), 0, 0, 0]))
				w.append_array(PackedFloat32Array([1, 0, 0, 0]))
				if i < 20:
					var q := [base + i * 12 + k, base + i * 12 + (k + 1) % 12, base + (i + 1) * 12 + k, base + (i + 1) * 12 + (k + 1) % 12]
					idx.append_array(PackedInt32Array([q[0], q[1], q[2], q[2], q[1], q[3]]))
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = v
	a[Mesh.ARRAY_NORMAL] = n
	a[Mesh.ARRAY_TEX_UV] = uv
	a[Mesh.ARRAY_BONES] = b
	a[Mesh.ARRAY_WEIGHTS] = w
	a[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.resource_name = nm
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	var mi := MeshInstance3D.new()
	mi.mesh = m
	mi.skin = Skin.new()
	for i in BONES.size():
		mi.skin.add_named_bind(BONES[i], Transform3D(Basis(), -_rest(i)))
	var top := Node3D.new()
	top.add_child(mi)
	return top

func _model() -> void:
	var comps := {}
	var def := {}
	for e in [[3, "uppr"], [5, "hand"], [8, "accs"], [4, "lowr"]]:
		var ds := []
		for d in 3:
			var nm := "%s_00%d_u" % [e[1], d]
			ds.append({"name": nm, "glb": "parts/%s.glb" % nm, "textures": [], "materials": {}, "exported": true})
			ScriptPed._parts[ScriptPed.PEDS_DIR.path_join(MODEL).path_join("parts/%s.glb" % nm)] = \
				_part(nm, 0.70, 0.9, 0.03) if e[1] == "hand" else _part(nm, 0.1, 0.76, 0.05 + 0.01 * d + 0.002 * int(e[0]))
		comps[str(e[0])] = {"drawables": ds}
		def[str(e[0])] = 0
	ScriptPed._manifests[MODEL] = {"components": comps, "default_outfit": def}

func _body() -> VrBody:
	var b := VrBody.new()
	b.set_process(false)
	b.avatar = PedAvatar.new()
	b.avatar.skeleton = _skeleton()
	b.avatar.add_child(b.avatar.skeleton)
	b.add_child(b.avatar)
	b.hands_only = true
	return b

func _arrays(b: VrBody) -> Array:
	return b._script_meshes.map(func(m: MeshInstance3D) -> Array: return m.mesh.surface_get_arrays(0))

func _wear(b: VrBody, uppr: int) -> Dictionary:
	return {3: [uppr, 0, 0], 5: [0, 0, 0], 8: [0, 0, 0], 4: [0, 0, 0]}

func _run() -> void:
	var old_each := OS.get_environment("QC_OLD_OUTFIT_EACH") == "1"   # (a --script run reads no static env)
	var old_memo := OS.get_environment("QC_OLD_HANDS_MEMO") == "1"
	_model()
	# -- the vertex work: the old way's meshes and counts, then the new way's
	VrBody.OLD_OUTFIT_EACH = true
	var want := []
	for pass_ in 2:
		VrBodyHands.OLD_MEMO = pass_ == 0 or old_memo
		VrBodyHands._cache.clear()
		VrBodyHands.vertex_passes = 0
		var b := _body()
		root.add_child(b)
		var out := []
		for i in 8:
			b.apply_script_outfit(MODEL, _wear(b, i % 2))
			out.append(_arrays(b))
		var cut: bool = b._script_meshes[0].mesh != b._script_meshes[0].get_meta(&"qc_full_mesh")
		if pass_ == 0:
			want = out
			print("     8 applies, the old way: %d vertex passes" % VrBodyHands.vertex_passes)
			check(cut, "(the test's sleeves are cut)")
		else:
			# 5 meshes in all (two uppers): one profile, four sleeve answers, five cuts
			check(VrBodyHands.vertex_passes <= 10, "8 applies: %d vertex passes" % VrBodyHands.vertex_passes)
			check(out == want, "the same meshes as the old way")
		b.queue_free()
	VrBody.OLD_OUTFIT_EACH = old_each
	# -- an apply equal to the last one
	var b1 := _body()
	root.add_child(b1)
	VrBody.outfit_applies = 0
	b1.apply_script_outfit(MODEL, _wear(b1, 0))
	var m0: Array = b1._script_meshes.duplicate()
	check(b1.apply_script_outfit(MODEL, _wear(b1, 0)) and VrBody.outfit_applies == 1 and b1._script_meshes == m0, "the same outfit again: nothing rebuilt (%d applies)" % VrBody.outfit_applies)
	var o2 := _wear(b1, 0)
	b1.apply_script_outfit(MODEL, o2)
	o2[3][0] = 2   # (the caller's arrays are its own)
	b1.apply_script_outfit(MODEL, o2)
	check(String(b1._script_meshes[0].name) == "uppr_002_u_0", "another upper: %s" % b1._script_meshes[0].name)
	var n0 := VrBody.outfit_applies
	var b2 := _body()
	root.add_child(b2)
	b2.apply_script_outfit(MODEL, o2)
	check(VrBody.outfit_applies == n0 + 1 and b2._script_meshes.size() == 4, "a new body gets the outfit")
	(b2._script_meshes[1] as Node).free()
	b2.apply_script_outfit(MODEL, o2)
	check(VrBody.outfit_applies == n0 + 2 and b2._script_meshes.all(func(m: Variant) -> bool: return is_instance_valid(m)), "a lost part: rebuilt")
	# -- the script host: one apply a tick
	var host := ScriptHost.new(false, "res://scripts/script_vm/tests/fixtures")
	host.story_log = false
	host.read_input = false
	root.add_child(host)
	host.set_process(false)
	host.install_natives()
	var vm := HookVm.new()
	host.vm = vm
	host.native_vm = false
	var rig := Rig.new()
	root.add_child(rig)
	rig.body = _body()
	rig.add_child(rig.body)
	host.player = rig
	host.player_model = MODEL
	var h := host.player_handle()
	host._entities[h] = rig
	VrBody.outfit_applies = 0
	host.set_ped_component(h, 3, 1, 0, 0)
	check(VrBody.outfit_applies == 1 and String(rig.body._script_meshes[0].name) == "uppr_001_u_0", "outside a tick: applied at once")
	VrBody.outfit_applies = 0
	var seen := []
	vm.hook = func() -> void:
		for i in 12:
			host.set_ped_component(h, [3, 5, 8, 4][i % 4], 2 if i >= 8 else i % 2, 0, 0)
		seen.append(host.entity_state(h)["components"][3])
		seen.append(rig.rebuilt.size())
	rig.rebuilt.clear()
	host._process(0.03)
	var names := rig.body._script_meshes.map(func(m: Node) -> String: return String(m.name).get_slice("_u", 0))
	names.sort()
	check(VrBody.outfit_applies == 1, "12 calls in a tick: %d applies" % VrBody.outfit_applies)
	check(names == ["accs_002", "hand_002", "lowr_002", "uppr_002"], "the tick's last state is worn: %s" % [names])
	check(seen[0] == [2, 0, 0] and seen[1] > 0, "in the tick the script reads its own state back, and the body is asked for at once")
	VrBody.outfit_applies = 0
	host._process(0.03)
	check(VrBody.outfit_applies == 0, "the same calls the next tick: %d applies" % VrBody.outfit_applies)
	vm.hook = func() -> void: host.set_ped_default_components(h)
	host._process(0.03)
	check(VrBody.outfit_applies == 1 and String(rig.body._script_meshes[0].name).begins_with("uppr_000"), "SET_PED_DEFAULT_COMPONENT_VARIATION: worn after the tick")
	vm.hook = Callable()
	host._process(0.03)
	check(VrBody.outfit_applies == 1 and not host._outfit_dirty, "a tick without clothing calls: nothing")
	# CHANGE_PLAYER_PED within a tick: the body is dressed in the call
	var other := Node3D.new()
	root.add_child(other)
	var nh := host.register_entity(other, "ped", 1)
	host.entity_state(nh)["components"] = {3: [1, 0, 0]}
	var worn := []
	vm.hook = func() -> void:
		vm.hook = Callable()
		host.set_ped_component(h, 3, 2, 0, 0)
		worn.append(host.change_player_ped(nh))
		worn.append(String(rig.body._script_meshes[0].name))
	VrBody.outfit_applies = 0
	host._process(0.03)
	check(worn == [true, "uppr_001_u_0"] and VrBody.outfit_applies == 1 and not host._outfit_dirty, "CHANGE_PLAYER_PED: dressed in its call, once (%s, %d applies)" % [worn, VrBody.outfit_applies])
	# -- the player's real outfit
	if ScriptPed.exists("player_zero") and FileAccess.file_exists("res://gamedata/chars/player_zero/ped.json"):
		var head := Node3D.new()
		root.add_child(head)
		var o := {}
		for c in ScriptPed.model_manifest("player_zero").get("default_outfit", {}):
			o[int(c)] = [0, 0, 0]
		var res := []
		for pass_ in 2:
			VrBody.OLD_OUTFIT_EACH = true
			VrBodyHands.OLD_MEMO = pass_ == 0 or old_memo
			VrBodyHands._cache.clear()
			var b := VrBody.new()
			root.add_child(b)
			b.setup("player_zero", head, head, head)
			b.set_hands_only(true)
			b.apply_script_outfit("player_zero", o)
			VrBodyHands.vertex_passes = 0
			for i in 7:
				b.apply_script_outfit("player_zero", o)
			var t0 := Time.get_ticks_usec()
			b.set_hands_only(true)
			print("     player_zero, the hands' work of one more apply %s: %.1f ms (%d vertex passes in 8)" % ["the old way" if pass_ == 0 else "now", (Time.get_ticks_usec() - t0) / 1000.0, VrBodyHands.vertex_passes])
			res.append(_arrays(b))
			if pass_ == 1:
				check(VrBodyHands.vertex_passes == 0, "player_zero worn before: no vertex pass (%d)" % VrBodyHands.vertex_passes)
				check(res[0] == res[1], "player_zero: the same meshes as the old way")
			b.queue_free()
			await process_frame
	else:
		print("skip  (gamedata/peds not exported)")
	print("[test_outfit_once] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(0 if fails == 0 else 1)
