extends SceneTree
## Headless checks of the main-thread round 4 (11-10; converter/FORMATS.md "Main-thread round 4 (11-10)"), synthetic
## data only:
## * Skeletons. PedHelperBones.on_pose_change_only: a skeleton with the roll-bone modifier updates every frame in
##   the engine's own mode and only on a pose write in MANUAL mode, with the same modified pose at each update (the
##   roll bone follows the thigh); a modifier that is not a function of the pose switches it back.
##   AmbientPed.clip_is_static. GtaVehicleModel: body LODs not drawn leave the skeleton and come back with their
##   path; a bone write under half a pixel at the camera's distance is skipped, exact within POSE_EXACT_M, the held
##   value never further than the bound from the asked one. VrBody._skin_bound.
## * LoaderWatch.poll: one engine ask per path per frame, request / got / take forget the path, the untaken check one
##   ask a frame, a taken load leaves it at once; QC_OLD_LOADER_POLL: every ask to the engine, 16 a frame.
## * ScriptHost.interior_at: the answer kept inside a tick, dropped by a new handle and by MapState.revision, the same
##   answers as the lookup itself; the parsed handle keys give the old loop's answers.
## * The switches are in the files (source check).
## The engine sound's native loop has its own test (scripts/audio/tests/test_engine_synth_native.gd).
## Run: Godot --headless --path . --script res://scripts/core/tests/test_main_thread4_1110.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _skeleton(parent: Node) -> Skeleton3D:
	var sk := Skeleton3D.new()
	var names := ["SKEL_ROOT", "SKEL_Pelvis", "SKEL_L_Thigh", "RB_L_ThighRoll", "SKEL_R_Thigh", "RB_R_ThighRoll",
		"SKEL_L_Hand", "RB_L_ForeArmRoll", "SKEL_R_Hand", "RB_R_ForeArmRoll"]
	var parents := [-1, 0, 1, 1, 1, 1, 1, 1, 1, 1]
	for i in names.size():
		sk.add_bone(names[i])
		if parents[i] >= 0:
			sk.set_bone_parent(i, parents[i])
		sk.set_bone_rest(i, Transform3D(Basis(), Vector3(0.1 * i, 0.0, 0.0)))
	sk.reset_bone_poses()
	parent.add_child(sk)
	return sk

var _updates := {}
var _roll := {}

func _on_updated(sk: Skeleton3D) -> void:
	_updates[sk] = int(_updates.get(sk, 0)) + 1
	_roll[sk] = sk.get_bone_pose_rotation(sk.find_bone("RB_L_ThighRoll"))   # (the modified pose: read inside the update)

func _skeletons() -> void:
	var PH: GDScript = load("res://scripts/chars/ped_helper_bones.gd")
	var holder := Node3D.new()
	root.add_child(holder)
	var a := _skeleton(holder)   # the engine's every-frame mode
	var b := _skeleton(holder)   # on a pose change only
	for sk in [a, b]:
		var hb: Node = PH.new()
		sk.add_child(hb)
		sk.skeleton_updated.connect(_on_updated.bind(sk))
	PH.call("on_pose_change_only", b)
	check(a.modifier_callback_mode_process == Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_IDLE
		and b.modifier_callback_mode_process == Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL, "skeleton: on_pose_change_only sets the MANUAL modifier mode")
	for i in 4:
		await process_frame
	_updates.clear()
	for i in 10:
		await process_frame
	check(int(_updates.get(a, 0)) >= 9 and int(_updates.get(b, 0)) == 0,
		"skeleton: with no pose written the engine's mode updates every frame (%d in 10), the MANUAL one never (%d)" % [int(_updates.get(a, 0)), int(_updates.get(b, 0))])
	var thigh := a.find_bone("SKEL_L_Thigh")
	var same := true
	_updates.clear()
	for i in 6:
		var q := Quaternion(Vector3.RIGHT, 0.1 * (i + 1))
		a.set_bone_pose_rotation(thigh, q)
		b.set_bone_pose_rotation(thigh, q)
		await process_frame
		await process_frame
		same = same and _roll.has(a) and _roll.has(b) and (_roll[a] as Quaternion).is_equal_approx(q) and _roll[a] == _roll[b]
	check(same, "skeleton: at every pose write both send the same modified pose (the roll bone at the thigh's rotation)")
	check(int(_updates.get(b, 0)) == 6 and int(_updates.get(a, 0)) >= 11,
		"skeleton: 6 pose writes over 12 frames: 6 updates in the MANUAL mode, %d in the engine's" % int(_updates.get(a, 0)))
	# a modifier that is not a function of the pose puts the engine's mode back
	var other := SkeletonModifier3D.new()
	b.add_child(other)
	check(b.modifier_callback_mode_process == Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_IDLE, "skeleton: another modifier added later switches it back to every frame")
	var c := _skeleton(holder)
	c.add_child(SkeletonModifier3D.new())
	c.add_child(PH.new())
	PH.call("on_pose_change_only", c)
	check(c.modifier_callback_mode_process == Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_IDLE, "skeleton: left alone when another modifier is already on it")
	holder.queue_free()
	await process_frame

func _clips() -> void:
	var AP: GDScript = load("res://scripts/population/ambient_ped.gd")
	var st := Animation.new()
	st.length = 5.0
	for i in 3:
		var t := st.add_track(Animation.TYPE_ROTATION_3D)
		st.track_set_path(t, NodePath("Skeleton3D:b%d" % i))
		for k in 4:
			st.rotation_track_insert_key(t, k * 1.0, Quaternion(Vector3.UP, 0.3 * i))
	var tp := st.add_track(Animation.TYPE_POSITION_3D)
	st.position_track_insert_key(tp, 0.0, Vector3(1, 2, 3))
	check(bool(AP.call("clip_is_static", st)), "static clip: every track one value")
	var mv: Animation = st.duplicate(true)
	mv.rotation_track_insert_key(1, 4.5, Quaternion(Vector3.UP, 0.31))
	check(not bool(AP.call("clip_is_static", mv)), "static clip: one key that differs makes it a moving clip")
	var me: Animation = st.duplicate(true)
	var tm := me.add_track(Animation.TYPE_METHOD)
	me.track_insert_key(tm, 1.0, {"method": &"x", "args": []})
	check(not bool(AP.call("clip_is_static", me)), "static clip: a method track with a key is not static")
	check(not bool(AP.call("clip_is_static", null)), "static clip: no clip is not static")

func _vehicles() -> void:
	var VM: GDScript = load("res://scripts/vehicles/vehicle_model.gd")
	var m: Node3D = VM.new()
	var sk := Skeleton3D.new()
	sk.add_bone("chassis")
	sk.add_bone("hub_lf")
	sk.set_bone_parent(1, 0)
	m.add_child(sk)
	m.set("skeleton", sk)
	m.set("manifest", {"bbox": [[-1.0, -0.7, -2.4], [1.0, 0.8, 2.4]]})
	var body := {}
	for k in ["hd", "med", "low", "vlow"]:
		var mi := MeshInstance3D.new()
		mi.name = "body_" + k
		mi.skeleton = NodePath("../Skel")
		m.add_child(mi)
		body[k] = mi
	m.set("body", body)
	var from_med := bool(VM.get("SHADOW_FROM_MED"))
	m.call("set_lod", "hd")
	check((body["hd"] as MeshInstance3D).skeleton == NodePath("../Skel") and (body["low"] as MeshInstance3D).skeleton.is_empty()
		and (body["vlow"] as MeshInstance3D).skeleton.is_empty() and ((body["med"] as MeshInstance3D).skeleton.is_empty() != from_med),
		"vehicle: at hd the bodies not drawn (low, vlow%s) have left the skeleton" % ("" if from_med else ", med"))
	m.call("set_lod", "low")
	check((body["low"] as MeshInstance3D).skeleton == NodePath("../Skel") and (body["hd"] as MeshInstance3D).skeleton.is_empty()
		and (body["med"] as MeshInstance3D).skeleton.is_empty(), "vehicle: at low the low body is bound again with its own path, hd and med are not")
	var shown := 0
	for k in body:
		if (body[k] as MeshInstance3D).visible != (not (body[k] as MeshInstance3D).skeleton.is_empty()):
			shown += 1
	check(shown == 0, "vehicle: bound exactly when drawn")
	# the half-pixel bound on bone writes
	var eps_rad := float(VM.get("POSE_EPS_RAD"))
	var exact_m := float(VM.get("POSE_EXACT_M"))
	check(eps_rad > 0.0 and eps_rad <= 0.00045 and exact_m >= 3.0, "vehicle: the bound is under half a pixel at 20 pixels a degree (%.5f rad), exact within %.0f m" % [eps_rad, exact_m])
	m.set("_cam_dist", 0.0)
	m.call("_pose_pos", 1, Vector3(0, 0.0001, 0))
	check(sk.get_bone_pose_position(1) == Vector3(0, 0.0001, 0), "vehicle: before a camera distance is known every change is written")
	m.set("_cam_dist", exact_m - 0.5)
	m.call("_pose_pos", 1, Vector3(0, 0.0002, 0))
	m.call("_pose_rot", 1, Quaternion(Vector3.UP, 0.00001))
	check(sk.get_bone_pose_position(1) == Vector3(0, 0.0002, 0) and sk.get_bone_pose_rotation(1) == Quaternion(Vector3.UP, 0.00001), "vehicle: within the exact range every change is written")
	m.set("_cam_dist", 40.0)
	var eps := 40.0 * eps_rad
	var held := sk.get_bone_pose_position(1)
	m.call("_pose_pos", 1, held + Vector3(0, eps * 0.5, 0))
	check(sk.get_bone_pose_position(1) == held, "vehicle: 40 m away a move of half the bound (%.1f mm) is not written" % (eps * 500.0))
	m.call("_pose_pos", 1, held + Vector3(0, eps * 1.5, 0))
	check(sk.get_bone_pose_position(1) == held + Vector3(0, eps * 1.5, 0), "vehicle: a move over the bound is written")
	var worst := 0.0
	var writes0 := int(VM.get("pose_writes"))
	var target := sk.get_bone_pose_position(1)
	for i in 400:
		target += Vector3(0, eps * 0.11, 0)
		m.call("_pose_pos", 1, target)
		worst = maxf(worst, sk.get_bone_pose_position(1).distance_to(target))
	check(worst < eps and int(VM.get("pose_writes")) - writes0 < 60, "vehicle: a slow drift is followed within the bound (worst %.2f of it) with %d writes for 400 asks" % [worst / eps, int(VM.get("pose_writes")) - writes0])
	var reach := Vector3(2.0, 1.5, 4.8).length()
	var q0 := sk.get_bone_pose_rotation(1)
	m.call("_pose_rot", 1, Quaternion(Vector3.UP, 0.00001 + eps / reach * 0.5))
	check(sk.get_bone_pose_rotation(1) == q0, "vehicle: a turn that moves no point of the vehicle by the bound is not written")
	m.call("_pose_rot", 1, Quaternion(Vector3.UP, 0.00001 + eps / reach * 1.5))
	check(sk.get_bone_pose_rotation(1) != q0, "vehicle: a turn over the bound is written")
	var worst_a := 0.0
	var ang := 0.0
	for i in 300:
		ang += eps / reach * 0.13
		var qt := Quaternion(Vector3.UP, ang)
		m.call("_pose_rot", 1, qt)
		worst_a = maxf(worst_a, sk.get_bone_pose_rotation(1).angle_to(qt) * reach)
	check(worst_a < eps * 1.02, "vehicle: a slow turn is followed within the bound (worst %.2f of it)" % (worst_a / eps))
	VM.set("OLD_POSE_EPS", true)
	var h2 := sk.get_bone_pose_position(1)
	m.call("_pose_pos", 1, h2 + Vector3(0, eps * 0.2, 0))
	check(sk.get_bone_pose_position(1) != h2, "vehicle: QC_OLD_VEH_POSE_EPS writes every change")
	VM.set("OLD_POSE_EPS", false)
	m.free()
	# the player's body
	var VB: GDScript = load("res://scripts/chars/vr_body.gd")
	var vb: Node3D = VB.new()
	var bm := MeshInstance3D.new()
	bm.skeleton = NodePath("../../Skeleton3D")
	vb.call("_skin_bound", bm, true)
	check(bm.skeleton == NodePath("../../Skeleton3D") and not bm.has_meta(&"qc_skel"), "body: a mesh never unbound is left alone")
	vb.call("_skin_bound", bm, false)
	check(bm.skeleton.is_empty(), "body: a mesh not drawn leaves the skeleton")
	vb.call("_skin_bound", bm, true)
	check(bm.skeleton == NodePath("../../Skeleton3D"), "body: drawn again it is bound with its own path")
	bm.free()
	vb.free()

func _loader() -> void:
	var LW: GDScript = load("res://scripts/core/loader_watch.gd")
	var dir := "user://qc_t4"
	DirAccess.make_dir_recursive_absolute(dir)
	var paths: Array = []
	for i in 3:
		var g := Gradient.new()
		g.set_color(0, Color(0.1 * i, 0.2, 0.3))
		var p := "%s/res_%d_%d.tres" % [dir, i, Time.get_ticks_usec()]
		ResourceSaver.save(g, p)
		paths.append(p)
	check(not bool(LW.get("OLD_POLL")) or OS.get_environment("QC_OLD_LOADER_POLL") == "1", "loader: the per-frame answers are the default")
	LW.set("OLD_POLL", false)
	var p0: String = paths[0]
	check(int(LW.call("poll", p0)) == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE, "loader: a path never asked for is INVALID")
	check(int(LW.call("request", p0)) == OK, "loader: request")
	(LW.get("_loads") as Dictionary).erase(p0)   # (out of the watch's own scan, which asks once a frame too: the counts below are this test's asks)
	var e0 := int(LW.get("polls_engine"))
	var st := int(LW.call("poll", p0))
	check(st != ResourceLoader.THREAD_LOAD_INVALID_RESOURCE and int(LW.get("polls_engine")) == e0 + 1, "loader: a request forgets the frame's answer (the next ask goes to the engine)")
	for i in 200:
		if int(LW.call("poll", p0)) == ResourceLoader.THREAD_LOAD_LOADED:
			break
		await process_frame
	check(int(LW.call("poll", p0)) == ResourceLoader.THREAD_LOAD_LOADED, "loader: the load finishes")
	await process_frame
	e0 = int(LW.get("polls_engine"))
	var a0 := int(LW.get("polls_asked"))
	var all_loaded := true
	for i in 7:
		all_loaded = all_loaded and int(LW.call("poll", p0)) == ResourceLoader.THREAD_LOAD_LOADED
	check(all_loaded and int(LW.get("polls_engine")) == e0 + 1 and int(LW.get("polls_asked")) == a0 + 7, "loader: 7 asks in one frame, one to the engine, the same answer")
	await process_frame
	LW.call("poll", p0)
	check(int(LW.get("polls_engine")) == e0 + 2, "loader: the next frame's first ask goes to the engine again")
	# a finished load in the untaken watch leaves it when taken
	(LW.get("_done") as Dictionary)[p0] = Time.get_ticks_usec()
	var r: Resource = LW.call("got", p0)
	check(r is Gradient and not (LW.get("_done") as Dictionary).has(p0), "loader: got() returns the resource and takes it out of the untaken watch")
	check(int(LW.call("poll", p0)) == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE, "loader: after got() the same frame's ask is the engine's (INVALID: taken), not the kept LOADED")
	# a wait inside one frame (asks and short sleeps, no frame between) still sees the load finish
	var p2: String = paths[2]
	LW.call("request", p2)
	(LW.get("_loads") as Dictionary).erase(p2)
	var t_w := Time.get_ticks_msec()
	var asks := 0
	while int(LW.call("poll", p2)) == ResourceLoader.THREAD_LOAD_IN_PROGRESS and Time.get_ticks_msec() - t_w < 5000:
		OS.delay_msec(1)
		asks += 1
	check(int(LW.call("poll", p2)) == ResourceLoader.THREAD_LOAD_LOADED, "loader: a wait loop inside one frame sees the load finish (%d asks, %d ms)" % [asks, Time.get_ticks_msec() - t_w])
	LW.call("got", p2)
	# take() the same
	var p1: String = paths[1]
	LW.call("request", p1)
	for i in 200:
		if int(LW.call("poll", p1)) == ResourceLoader.THREAD_LOAD_LOADED:
			break
		await process_frame
	(LW.get("_done") as Dictionary)[p1] = Time.get_ticks_usec()
	var r1: Resource = LW.call("take", p1)
	check(r1 is Gradient and not (LW.get("_done") as Dictionary).has(p1) and int(LW.call("poll", p1)) == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE, "loader: take() the same")
	# the untaken check: one ask a frame (16 with the old switch)
	var done: Dictionary = LW.get("_done")
	done.clear()
	(LW.get("_done_scan") as Array).clear()
	for i in 20:
		done["%s/none_%d.tres" % [dir, i]] = Time.get_ticks_usec()
	var d0 := int(LW.get("polls_done"))
	LW.call("_check_done")
	check(int(LW.get("polls_done")) == d0 + 1, "loader: the untaken check asks about one path a frame")
	LW.set("OLD_POLL", true)
	for i in 20:
		done["%s/none_%d.tres" % [dir, i]] = Time.get_ticks_usec()
	(LW.get("_done_scan") as Array).clear()
	d0 = int(LW.get("polls_done"))
	LW.call("_check_done")
	check(int(LW.get("polls_done")) == d0 + 16, "loader: QC_OLD_LOADER_POLL: 16 a frame, as before")
	e0 = int(LW.get("polls_engine"))
	for i in 5:
		LW.call("poll", paths[2])
	check(int(LW.get("polls_engine")) == e0 + 5, "loader: QC_OLD_LOADER_POLL: every ask to the engine")
	LW.set("OLD_POLL", false)
	done.clear()
	(LW.get("_done_scan") as Array).clear()
	for p in paths:
		DirAccess.remove_absolute(p)

func _interiors() -> void:
	var SH: GDScript = load("res://scripts/script_vm/script_host.gd")
	var host: Node = SH.new(false, "res://scripts/script_vm/tests/fixtures")
	check(not bool(SH.get("OLD_INTERIOR_MEMO")) or OS.get_environment("QC_OLD_INTERIOR_MEMO") == "1", "interiors: the tick's memo is the default")
	SH.set("OLD_INTERIOR_MEMO", false)
	# named interiors (as GET_INTERIOR_AT_COORDS_WITH_TYPE makes them), then points near and far
	var h1 := int(host.call("interior_handle", "v_shop_a", Vector3(100, 200, 30)))
	var h2 := int(host.call("interior_handle", "v_shop_b", Vector3(-400, 50, 10)))
	check(h1 != 0 and h2 != 0 and h1 != h2, "interiors: two named interiors have their handles")
	var rng := RandomNumberGenerator.new()
	rng.seed = 4
	var pts: Array = [Vector3(105, 195, 30), Vector3(-395, 60, 11), Vector3(100, 200, 30)]
	for i in 12:
		pts.append(Vector3(rng.randf_range(-450, 150), rng.randf_range(0, 250), rng.randf_range(0, 40)))
	var same := true
	for p in pts:
		var keep := int(host.call("interior_at", p))
		var again := int(host.call("interior_at", p))
		var direct := int(host.call("_interior_at", p))
		same = same and keep == again and keep == direct
	check(same, "interiors: the kept answer is the lookup's own for 15 points")
	check(int(host.call("interior_at", pts[0])) == h1 and int(host.call("interior_at", pts[1])) == h2, "interiors: a point 7 m from a named interior is in it")
	# the old loop over the keys gives the same answers as the parsed keys
	SH.set("OLD_INTERIOR_MEMO", true)
	var old_ans: Array = []
	for p in pts:
		old_ans.append(int(host.call("interior_at", p)))
	SH.set("OLD_INTERIOR_MEMO", false)
	var new_ans: Array = []
	for p in pts:
		new_ans.append(int(host.call("_interior_at", p)))
	check(old_ans == new_ans, "interiors: the parsed handle keys answer as the loop over the key strings did")
	# hits inside a tick; dropped by a new handle and by MapState.revision
	(host.get("_ia_memo") as Dictionary).clear()
	var hits0 := int(host.get("interior_memo_hits"))
	host.call("interior_at", pts[0])
	host.call("interior_at", pts[0])
	host.call("interior_at", pts[0])
	check(int(host.get("interior_memo_hits")) == hits0 + 2, "interiors: three asks of one point: one lookup, two kept answers")
	host.call("interior_handle", "v_shop_c", Vector3(900, 900, 5))
	hits0 = int(host.get("interior_memo_hits"))
	host.call("interior_at", pts[0])
	check(int(host.get("interior_memo_hits")) == hits0, "interiors: a new interior handle drops the kept answers")
	var MS: GDScript = load("res://scripts/world/map_state.gd")
	MS.set("revision", int(MS.get("revision")) + 1)
	hits0 = int(host.get("interior_memo_hits"))
	host.call("interior_at", pts[0])
	check(int(host.get("interior_memo_hits")) == hits0, "interiors: an IPL / story-state change (MapState.revision) drops them")
	host.call("interior_at", pts[0])
	check(int(host.get("interior_memo_hits")) == hits0 + 1, "interiors: and the next ask is kept again")
	var a_type := int(host.call("interior_at", pts[3], 12345))
	var a_none := int(host.call("interior_at", pts[3]))
	check(a_type == int(host.call("_interior_at", pts[3], 12345)) and a_none == int(host.call("_interior_at", pts[3])), "interiors: a type hash is part of the key")
	# the cost of an ask
	var us := [0, 0]
	for v in 2:
		SH.set("OLD_INTERIOR_MEMO", v == 0)
		for i in 30:
			host.call("interior_handle", "v_extra_%d" % i, Vector3(2000 + 40 * i, 3000, 0))
		var t0 := Time.get_ticks_usec()
		for i in 400:
			if v == 1 and i % 3 == 0:
				(host.get("_ia_memo") as Dictionary).clear()   # (a tick: 2.5 asks of the player's point)
			host.call("interior_at", pts[0])
		us[v] = Time.get_ticks_usec() - t0
	SH.set("OLD_INTERIOR_MEMO", false)
	print("     an ask of the player's interior with no world index, ~35 handles: %.1f us before, %.1f us with the parsed keys and the tick's memo" % [us[0] / 400.0, us[1] / 400.0])
	check(us[1] < us[0], "interiors: cheaper than before")
	host.free()

func _sources() -> void:
	var want := {
		"res://scripts/chars/ped_helper_bones.gd": ["QC_OLD_SKEL_EVERY_FRAME"],
		"res://scripts/population/ambient_ped.gd": ["QC_OLD_PED_STATIC_ADVANCE", "PedHelperBones.on_pose_change_only(skeleton)"],
		"res://scripts/population/ped_population.gd": ["QC_OLD_PED_UNSEEN_RATE", "ANIM_HZ_UNSEEN_FAR"],
		"res://scripts/vehicles/vehicle_model.gd": ["QC_OLD_VEH_SKIN_BIND", "QC_OLD_VEH_POSE_EPS"],
		"res://scripts/chars/vr_body.gd": ["QC_OLD_BODY_SKIN_BIND"],
		"res://scripts/core/loader_watch.gd": ["QC_OLD_LOADER_POLL"],
		"res://scripts/script_vm/script_host.gd": ["QC_OLD_INTERIOR_MEMO", "_ia_memo.clear()   # (main-thread round 4"],
		"res://scripts/audio/engine_granular.gd": ["QC_OLD_ENGINE_SYNTH"],
	}
	var ok := true
	for f in want:
		var src := FileAccess.get_file_as_string(f)
		for w in want[f]:
			if not src.contains(w):
				ok = false
				printerr("     missing in %s: %s" % [f, w])
	check(ok, "sources: every piece has its QC_OLD_* switch")
	var pp := FileAccess.get_file_as_string("res://scripts/population/ped_population.gd")
	check(pp.contains("ANIM_HZ[l] if seen or OLD_UNSEEN_RATE else ANIM_HZ_UNSEEN_FAR"), "peds: only a med / low LOD ped outside the view cone takes the unseen rate")
	# no status ask past the watch in the files routed through it
	var direct := 0
	for f in ["res://scripts/chars/clip_dicts.gd", "res://scripts/combat/police_dispatch.gd", "res://scripts/core/clip_feed.gd", "res://scripts/doors/door_system.gd",
			"res://scripts/physics/breakable_props.gd", "res://scripts/player/player.gd", "res://scripts/population/ped_population.gd",
			"res://scripts/vehicles/gta_vehicle.gd", "res://scripts/vehicles/vehicle_model.gd", "res://scripts/vehicles/vehicle_wheel_fx.gd"]:
		if FileAccess.get_file_as_string(f).contains("ResourceLoader.load_threaded_get_status("):
			direct += 1
	check(direct == 0, "loader: the ten call-site files ask through LoaderWatch.poll")

func _run() -> void:
	await _skeletons()
	_clips()
	_vehicles()
	await _loader()
	_interiors()
	_sources()
	print("test_main_thread4_1110: %d failures" % fails)
	quit(1 if fails > 0 else 0)
