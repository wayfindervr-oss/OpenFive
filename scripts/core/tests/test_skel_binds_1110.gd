extends SceneTree
## Perf integration (11-10): engine patch 0020 (Skeleton3D sends a bind only when its transform changed) against the
## renderer's own data. Needs a real renderer (the headless one keeps no skeleton data):
##   <qc18 editor> --path . --resolution 640x360 --position -30000,-30000 --script res://scripts/core/tests/test_skel_binds_1110.gd
##   [--render-thread separate]   (with patch 0019's batching between the skeleton and the renderer)
##   QC_TEST_BINDS_OFF=1: rendering/limits/skeleton/qc_skip_unchanged_binds false before the first skeleton (stock).
## Checks, after every step, every bind's transform in the renderer (RenderingServer.skeleton_bone_get_transform)
## against global pose x bind pose: the first update, one bone moved (the others unchanged), a parent moved (its
## children's binds change with it), a bind pose changed, the mesh taken off the skeleton and bound again (the
## vehicles' undrawn LODs, main-thread round 4), a second skin on the same skeleton, 200 random poses.
## Whether the skip runs is shown too: a transform written into the renderer behind the skeleton's back stays while
## that bind's own transform does not change (patch on), and is overwritten at the next update (stock / off).
## On an engine without the patch (no marker of qc18) the same checks run as stock.

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _expected(sk: Skeleton3D, skin: Skin, i: int) -> Transform3D:
	return sk.get_bone_global_pose(skin.get_bind_bone(i)) * skin.get_bind_pose(i)

func _all_match(sk: Skeleton3D, mi: MeshInstance3D) -> int:
	var skin := mi.skin
	var rid := mi.get_skin_reference().get_skeleton()
	var bad := 0
	for i in skin.get_bind_count():
		if not RenderingServer.skeleton_bone_get_transform(rid, i).is_equal_approx(_expected(sk, skin, i)):
			bad += 1
	return bad

func _mesh() -> ArrayMesh:
	var m := ArrayMesh.new()
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0)])
	a[Mesh.ARRAY_BONES] = PackedInt32Array([0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0])
	a[Mesh.ARRAY_WEIGHTS] = PackedFloat32Array([1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0])
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	return m

func _skin(n: int, off: float) -> Skin:
	var s := Skin.new()
	for i in n:
		s.add_bind(i, Transform3D(Basis(Vector3.UP, 0.1 * i + off), Vector3(0.1 * i, off, 0)))
	return s

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _run() -> void:
	var off := OS.get_environment("QC_TEST_BINDS_OFF") == "1"
	if off:
		ProjectSettings.set_setting("rendering/limits/skeleton/qc_skip_unchanged_binds", false)
	var patched := ProjectSettings.has_setting("xr/openxr/qc_wrapper_region_patch")   # (qc18's marker: the engine with 0020)
	var skipping := patched and not off and bool(ProjectSettings.get_setting("rendering/limits/skeleton/qc_skip_unchanged_binds", true))
	print("[test_skel_binds] engine %s, skip %s" % ["qc18+" if patched else "without patch 0020", skipping])
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.position = Vector3(0, 0, 3)
	var sk := Skeleton3D.new()
	root.add_child(sk)
	const N := 6
	for i in N:
		sk.add_bone("b%d" % i)
		if i > 0:
			sk.set_bone_parent(i, (i - 1) if i < 4 else 0)   # a chain of four, two more on the root
		sk.set_bone_rest(i, Transform3D(Basis(), Vector3(0, 0.2, 0)))
	sk.reset_bone_poses()
	var mi := MeshInstance3D.new()
	mi.mesh = _mesh()
	mi.skin = _skin(N, 0.0)
	sk.add_child(mi)
	mi.skeleton = mi.get_path_to(sk)
	await _frames(3)
	var rid := mi.get_skin_reference().get_skeleton()
	if RenderingServer.skeleton_get_bone_count(rid) != N:
		print("SKIP: this renderer keeps no skeleton data (run with a window, not --headless)")
		quit(0)
		return
	check(await_match(sk, mi) == 0, "first update: every bind in the renderer")
	# one leaf bone moved: the others' binds unchanged
	sk.set_bone_pose_rotation(5, Quaternion(Vector3.RIGHT, 0.4))
	await _frames(2)
	check(_all_match(sk, mi) == 0, "one leaf moved: every bind right (the unchanged ones too)")
	# is the skip running? a transform put into the renderer behind the skeleton's back, then another bone moved
	var marker := Transform3D(Basis(Vector3.FORWARD, 1.0), Vector3(9, 9, 9))
	RenderingServer.skeleton_bone_set_transform(rid, 4, marker)
	sk.set_bone_pose_rotation(5, Quaternion(Vector3.RIGHT, 0.6))
	await _frames(2)
	var kept := RenderingServer.skeleton_bone_get_transform(rid, 4).is_equal_approx(marker)
	check(kept == skipping, "an unchanged bind is %s (the marker written behind the skeleton %s)" % ["not sent again" if skipping else "sent at every update", "stays" if kept else "is overwritten"])
	# its own transform changes: sent whatever the renderer holds
	sk.set_bone_pose_rotation(4, Quaternion(Vector3.UP, 0.3))
	await _frames(2)
	check(_all_match(sk, mi) == 0, "a bind whose transform changed is sent (every bind right again)")
	# a parent moved: its children's global poses change with it
	sk.set_bone_pose_position(1, Vector3(0.3, 0.2, 0.1))
	await _frames(2)
	check(_all_match(sk, mi) == 0, "a parent moved: its chain's binds follow")
	# a bind pose changed (the skin's own change, no bone moved)
	mi.skin.set_bind_pose(2, Transform3D(Basis(Vector3.RIGHT, 0.7), Vector3(1, 2, 3)))
	await _frames(2)
	check(_all_match(sk, mi) == 0, "a bind pose changed: sent")
	# the mesh off the skeleton and bound again (a new renderer skeleton: everything again)
	var path := mi.skeleton
	mi.skeleton = NodePath()
	await _frames(2)
	sk.set_bone_pose_rotation(3, Quaternion(Vector3.UP, 0.9))
	await _frames(2)
	mi.skeleton = path
	await _frames(2)
	rid = mi.get_skin_reference().get_skeleton()
	check(RenderingServer.skeleton_get_bone_count(rid) == N and _all_match(sk, mi) == 0, "unbound, a bone moved, bound again: every bind right")
	# a second skin on the same skeleton (its own kept set)
	var mi2 := MeshInstance3D.new()
	mi2.mesh = _mesh()
	mi2.skin = _skin(4, 0.5)
	sk.add_child(mi2)
	mi2.skeleton = mi2.get_path_to(sk)
	await _frames(2)
	check(_all_match(sk, mi2) == 0 and _all_match(sk, mi) == 0, "a second skin on the skeleton: both right")
	# fewer binds, then more (the renderer's data allocated again)
	mi2.skin = _skin(2, 0.25)
	await _frames(2)
	var ok_small := _all_match(sk, mi2) == 0
	mi2.skin = _skin(6, 0.75)
	await _frames(2)
	check(ok_small and _all_match(sk, mi2) == 0, "the skin replaced by a smaller, then a larger one: right")
	# random poses, some bones each time
	var rng := RandomNumberGenerator.new()
	rng.seed = 1110
	var bad := 0
	for step in 200:
		for k in rng.randi_range(0, 3):
			var b := rng.randi_range(0, N - 1)
			sk.set_bone_pose_rotation(b, Quaternion(Vector3(rng.randf() - 0.5, rng.randf() - 0.5, rng.randf() - 0.5).normalized(), rng.randf() * 3.0))
			if rng.randf() < 0.3:
				sk.set_bone_pose_position(b, Vector3(rng.randf(), rng.randf(), rng.randf()))
		await process_frame
		bad += _all_match(sk, mi) + _all_match(sk, mi2)
	check(bad == 0, "200 steps of random poses: every bind of both skins right after every frame (%d wrong)" % bad)
	print("[test_skel_binds] %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func await_match(sk: Skeleton3D, mi: MeshInstance3D) -> int:
	return _all_match(sk, mi)
