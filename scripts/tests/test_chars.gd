extends SceneTree
## Headless checks of the character runtime on synthetic data (no game files):
## two-bone IK (reach, pole side, unreachable targets, end orientation),
## orthonormal frames, generated ped shaders (self-contained, every variant
## compiles), Animation .tres of the exporter's form loads and drives a bone.
## Run: Godot --headless --path . --script res://scripts/tests/test_chars.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func arm() -> Skeleton3D:
	# shoulder at the origin, arm along +X: upper 0.3 m, fore 0.25 m
	var s := Skeleton3D.new()
	s.add_bone("upper")
	s.add_bone("fore")
	s.add_bone("hand")
	s.set_bone_parent(1, 0)
	s.set_bone_parent(2, 1)
	s.set_bone_rest(1, Transform3D(Basis(), Vector3(0.3, 0, 0)))
	s.set_bone_rest(2, Transform3D(Basis(), Vector3(0.25, 0, 0)))
	s.reset_bone_poses()
	root.add_child(s)  # bone global poses update once the skeleton has been processed in the tree
	return s

## Neck, head and an eyeball; the root posed 180 deg about up like the clips
## (bind faces +Z, the animated ped -Z).
func head_rig() -> Skeleton3D:
	var s := Skeleton3D.new()
	for n in ["SKEL_ROOT", "SKEL_Neck_1", "SKEL_Head", "FACIAL_L_eyeball"]:
		s.add_bone(n)
	for i in range(1, 4):
		s.set_bone_parent(i, i - 1)
	s.set_bone_rest(1, Transform3D(Basis(), Vector3(0, 1.5, 0)))
	s.set_bone_rest(2, Transform3D(Basis(), Vector3(0, 0.1, 0)))
	s.set_bone_rest(3, Transform3D(Basis(), Vector3(0.03, 0.08, 0.08)))
	s.reset_bone_poses()
	s.set_bone_pose_rotation(0, Quaternion(Vector3.UP, PI))
	root.add_child(s)
	return s

func _look(s: Skeleton3D, dir: Vector3, head_share: float) -> PedLookAt:
	var la := PedLookAt.new()
	var half := Quaternion(Vector3.RIGHT, deg_to_rad(15.0))  # the rig's eyeball answer at control 0.5
	la.setup({"gaze": {"probe": 0.5, "deg_per_unit": {"yaw": 35.0, "pitch": 30.0},
		"bones": {"FACIAL_L_eyeball": {
			"rot_pitch_pos": [half.x, half.y, half.z, half.w],
			"rot_pitch_neg": [-half.x, half.y, half.z, half.w]}}}})
	la.head_share = head_share
	la.target_dir = dir
	s.add_child(la)
	return la

func _face(s: Skeleton3D) -> Vector3:
	return s.get_bone_global_pose(2).basis * (s.get_bone_global_rest(2).basis.inverse() * Vector3.BACK)

func _test_look_at() -> void:
	# 20 deg down, head + neck 30 %: the face pitches 6 deg, the eyes 14
	var s := head_rig()
	var down := Vector3(0, 0, -1).rotated(Vector3.RIGHT, deg_to_rad(-20.0))
	_look(s, down, 0.3)
	await s.skeleton_updated
	var f := _face(s)
	check(absf(rad_to_deg(asin(f.y)) + 6.0) < 0.2, "look-at: head + neck take their share of the pitch (%.2f)" % rad_to_deg(asin(f.y)))
	var eye := s.get_bone_pose_rotation(3)
	check(absf(rad_to_deg(eye.get_angle()) - 14.0) < 0.2 and eye.get_axis().x < 0.0, "look-at: the eyes take the rest through the rig (%.2f)" % rad_to_deg(eye.get_angle()))
	# 60 deg to the left, head + neck only: neck capped at its 20 deg, head 40
	s = head_rig()
	_look(s, Vector3(0, 0, -1).rotated(Vector3.UP, deg_to_rad(60.0)), 1.0)
	await s.skeleton_updated
	f = _face(s)
	check(absf(rad_to_deg(atan2(-f.x, -f.z)) - 60.0) < 0.2, "look-at: the face turns to the target (%.2f)" % rad_to_deg(atan2(-f.x, -f.z)))
	var neck := s.get_bone_global_pose(1).basis * Vector3.BACK
	check(absf(rad_to_deg(atan2(-neck.x, -neck.z)) - 20.0) < 0.2, "look-at: the neck stops at its limit (%.2f)" % rad_to_deg(atan2(-neck.x, -neck.z)))

func _init() -> void:
	var s := arm()
	await process_frame
	var target := Vector3(0.2, -0.3, -0.1)
	check(TwoBoneIK.solve(s, 0, 1, 2, target, Vector3(0, 0, 1)), "solve returns true")
	check(s.get_bone_global_pose(2).origin.distance_to(target) < 1e-3, "hand reaches the target")
	check(absf(s.get_bone_global_pose(1).origin.length() - 0.3) < 1e-4, "upper arm keeps its length")
	check(s.get_bone_global_pose(1).origin.distance_to(s.get_bone_global_pose(2).origin) - 0.25 < 1e-4, "forearm keeps its length")
	check(s.get_bone_global_pose(1).origin.z > 0.0, "elbow bends towards the pole")

	s = arm()
	await process_frame
	check(TwoBoneIK.solve(s, 0, 1, 2, Vector3(0, 0, -2.0), Vector3(0, -1, 0)), "unreachable target")
	var h := s.get_bone_global_pose(2).origin
	check(h.length() <= 0.55 and h.normalized().dot(Vector3(0, 0, -1)) > 0.999, "arm straightens towards an unreachable target")

	s = arm()
	await process_frame
	var want := Basis(Vector3.UP, 0.7) * Basis(Vector3.RIGHT, -0.4)
	TwoBoneIK.solve(s, 0, 1, 2, Vector3(0.3, 0.2, 0.1), Vector3(0, -1, 0), want)
	check(s.get_bone_global_pose(2).basis.is_equal_approx(want.orthonormalized()), "hand takes the given orientation")

	var f := TwoBoneIK.frame(Vector3(1, 0.2, 0), Vector3(0, 0, 1))
	check(f.is_equal_approx(f.orthonormalized()) and absf(f.determinant() - 1.0) < 1e-5, "frame is a proper rotation")
	check(f.z.is_equal_approx(Vector3(0, 0, 1)), "frame keeps forward")

	for g in PedMaterials.GLOBALS:
		RenderingServer.global_shader_parameter_add(g, RenderingServer.GLOBAL_VAR_TYPE_VEC3, Vector3.ZERO)
	for mode in ["opaque", "cutout", "blend", "hair"]:
		for skin in [false, true]:
			for amb in [false, true]:
				var code := PedMaterials.shader_code(mode, skin, mode != "opaque", amb)
				check(not code.contains("#include") and not code.contains("%GLOBALS%") and not code.contains("%AMBIENT%"), "shader %s/%s/%s self-contained" % [mode, skin, amb])
				check(code.contains("ambient_light_disabled") == amb and code.contains("ped_amb_down") == amb,
					"shader %s/%s/%s ambient source" % [mode, skin, amb])
				var sh := Shader.new()
				sh.code = code
				check(sh.get_mode() == Shader.MODE_SPATIAL, "shader %s/%s/%s parses as spatial" % [mode, skin, amb])
				check(not code.contains("discard") and not code.contains("%FP"), "shader %s/%s/%s: no first-person clip" % [mode, skin, amb])
				var fp := PedMaterials.shader_code(mode, skin, mode != "opaque", amb, true)
				check(fp.contains("discard") and fp.contains(PedMaterials.FP_EYE_GLOBAL) and not fp.contains("%FP"),
					"shader %s/%s/%s first-person variant clips near the eye" % [mode, skin, amb])

	# an Animation resource in the exporter's text form
	var tres := """[gd_resource type="Animation" format=3]

[resource]
resource_name = "walk"
length = 1.0
loop_mode = 1
step = 0.0333333
tracks/0/type = "rotation_3d"
tracks/0/imported = false
tracks/0/enabled = true
tracks/0/path = NodePath("Skeleton3D:fore")
tracks/0/interp = 1
tracks/0/loop_wrap = true
tracks/0/keys = PackedFloat32Array(0, 1, 0, 0, 0, 1, 1, 1, 0, 0, 0.7071068, 0.7071068)
metadata/mover_speed = 1.5
"""
	var path := "user://test_chars_walk.tres"
	var fa := FileAccess.open(path, FileAccess.WRITE)
	fa.store_string(tres)
	fa.close()
	var anim := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as Animation
	check(anim != null and anim.get_track_count() == 1, "exported .tres loads as an Animation")
	if anim:
		check(is_equal_approx(float(anim.get_meta("mover_speed")), 1.5), "mover speed metadata")
		var q: Quaternion = anim.rotation_track_interpolate(0, 0.5)
		check(q.is_equal_approx(Quaternion(Vector3(0, 0, 1), PI / 4.0)), "rotation keys interpolate (slerp)")
	await _test_look_at()
	print("%d failure(s)" % fails)
	quit(1 if fails else 0)
