extends Node
## Hands on the wheel (VrWheelGrip, user request 2026-10-21): the first-person body seated as a driver, its
## controllers held still on its lap, while the vehicle's controls sweep through their full range:
##   * cars / boats: the steering wheel left to full lock, through the centre, to full right lock: both palms
##     (PH_x_Hand, after the arm IK) within RIM_TOL of the rim's centreline circle every frame, turning with it;
##   * bikes / quads / aircraft: the handlebars (or stick) swept: both palms within GRIP_TOL of their hbgrip bone;
##   * the pause menu open: the hands let go (back to the controllers) and take the wheel again when it closes;
##   * Full arms and Hands only (both body modes) alike;
##   * the grip update's cost.
## Skips when gamedata (chars, vehicles, anims) is not exported. QC_TEST_ONLY=tailgater,bagger limits the models.
## Run: Godot --headless --path . --script res://scripts/tests/test_vr_wheel_hands.gd (this file: its cases, loaded once the
## autoloads are in: the vehicle scripts reach the Game autoload, which a --script entry's own parse does not see)

const RIM_TOL := 0.01
const GRIP_TOL := 0.015   ## grips: a quad's far grip at full lock is at the body's reach (lean, turn and slide)
const SWEEP_FRAMES := 180

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func run() -> int:
	if not FileAccess.file_exists("res://gamedata/chars/player_zero/ped.json") or not GtaVehicleModel.exists("tailgater") \
			or not ClipDicts.has_clip("veh@std@ds@base", "pov_steer"):
		print("skip  (gamedata chars / vehicles / anims not exported)")
		return 0
	var tmp := OS.get_user_data_dir().path_join("test_vr_wheel_hands")
	DirAccess.make_dir_recursive_absolute(tmp)
	QuestPrefs.CFG_OVERRIDE = tmp.path_join("prefs.cfg")
	QuestPrefs.ARGS_OVERRIDE = tmp.path_join("args.txt")
	# the headset's free-roam packs carry the seat clips without gamedata/anims/index.json (the story pack's, mounted
	# only with the mission scripts: playtest 2026-10-22, no sitting clip, no hands on the wheel): found by their path
	ClipDicts.reset()
	ClipDicts._loaded = true
	check(ClipDicts.has_clip("veh@std@ds@base", "pov_steer") and ClipDicts.animation("veh@std@ds@base", "pov_steer") != null
		and ClipDicts.animation("veh@std@ds@base", "sit") != null and ClipDicts.clip_length("veh@std@ds@base", "pov_steer") > 0.5,
		"without the anims index: the driver seat's pov_steer and sit clips by their own files")
	check(not ClipDicts.has_clip("veh@std@ds@base", "no_such_clip"), "without the anims index: a missing clip is missing")
	ClipDicts.reset()
	var models := ["tailgater", "bus", "dinghy", "bagger", "blazer", "seashark", "maverick", "cuban800"]
	if OS.has_environment("QC_TEST_ONLY"):
		models = Array(OS.get_environment("QC_TEST_ONLY").split(","))
	var first := true
	for mn in models:
		if not GtaVehicleModel.exists(mn):
			print("skip  %s (not exported)" % mn)
			continue
		await _model(mn, first)
		first = false
	print("%d failure(s)" % fails)
	return fails

var _posed := false
var _pose := {}   ## "L" / "R": the palms (PH), "HL" / "HR": the hand bones, world, after the IK

func _model(mn: String, release_check: bool) -> void:
	var m := GtaVehicleModel.new()
	get_tree().root.add_child(m)
	m.load_vehicle(mn)
	m.global_transform = Transform3D(Basis(Vector3.UP, 0.4), Vector3(3, 0, -2))
	var seat_b := "seat_dside_f" if m.bone_index("seat_dside_f") >= 0 else "seat_f"
	var seat := m.bone_position(seat_b)
	var eye_local := seat + VehicleHandling.gta_vec(m.manifest.get("pov_camera_offset", [0, 0, 0.6]))
	if m.bone_index("seat_dside_f") < 0:
		eye_local += GtaVehicle.bike_pov_offset()
	var head := Node3D.new()
	get_tree().root.add_child(head)
	head.global_transform = m.global_transform * Transform3D(Basis(Vector3.RIGHT, -0.2), eye_local)
	# the controllers resting on the lap, still (grip poses)
	var lh := Node3D.new()
	var rh := Node3D.new()
	for c in [lh, rh]:
		c.set_meta("grip_pose", true)
		get_tree().root.add_child(c)
	lh.global_transform = m.global_transform * Transform3D(Basis(), seat + Vector3(-0.15, 0.15, -0.25))
	rh.global_transform = m.global_transform * Transform3D(Basis(), seat + Vector3(0.15, 0.15, -0.25))
	var dict := _seat_dict(mn, m)
	for full_arms in [false, true]:
		var body := VrBody.new()
		get_tree().root.add_child(body)
		body.setup("player_zero", head, lh, rh)
		body.set_hands_only(not full_arms)
		body.sit_in(m, seat, dict)
		var wg = body.wheel_grip
		var mode := "full arms" if full_arms else "hands only"
		if wg == null:
			check(false, "%s (%s): a wheel grip (dict %s)" % [mn, mode, dict])
			body.queue_free()
			continue
		if not full_arms:
			print("     %s: %s, clip %s, rim r %.3f m (clip %.3f, fit %.3f), clip turn %.0f..%.0f deg, max wheel %.0f deg" % [
				mn, wg.kind, wg.clip_name, wg.rim_radius, wg.clip_radius, wg.fit_error, rad_to_deg(wg.turn_range.x),
				rad_to_deg(wg.turn_range.y), float(m.manifest.get("max_steering_wheel_angle", 0.0))])
		var skel: Skeleton3D = body.avatar.skeleton
		var res := {"max": 0.0, "n": 0, "cost": 0, "turn_l": [], "turn_r": []}
		# the modified pose exists only right after the modifiers (VrBodyIK emits arms_posed then)
		var cb := func(sk: Skeleton3D) -> void:
			_posed = true
			for s in ["L", "R"]:
				var hb := sk.find_bone("SKEL_%s_Hand" % s)
				_pose["H" + s] = sk.global_transform * sk.get_bone_global_pose(hb)
				# the palm: the hand's rest PH_x_Hand (the clips move the PH bones to props)
				_pose[s] = (_pose["H" + s] as Transform3D) * (sk.get_bone_global_rest(hb).affine_inverse() * sk.get_bone_global_rest(sk.find_bone("PH_%s_Hand" % s)))
		body.arms_posed.connect(cb)
		var max_wheel := deg_to_rad(float(m.manifest.get("max_steering_wheel_angle", 0.0)))
		if max_wheel <= 0.0:
			max_wheel = deg_to_rad(90.0)
		# bars / stick sweep: the handling's fSteeringLock (bikes, quads, the jet ski: 35 deg)
		var lock := deg_to_rad(float((m.manifest.get("handling", {}).get("values", {}) as Dictionary).get("fSteeringLock", 35.0)))
		var phi0 := {}
		# settle on the wheel at the sweep's start (the ease from the clip; the clavicles' follow eases too)
		_steer(m, wg, -1.0, max_wheel, lock)
		await _frames(30)
		for f in SWEEP_FRAMES + 1:
			var k := -1.0 + 2.0 * float(f) / float(SWEEP_FRAMES)   # full left .. full right
			_steer(m, wg, k, max_wheel, lock)
			_posed = false
			await get_tree().process_frame
			if not _posed:
				await get_tree().process_frame
			res["cost"] = int(res["cost"]) + int(wg.cost_us)
			for s in ["L", "R"]:
				var ph: Transform3D = _pose[s]
				var e := 0.0
				if wg.kind == "wheel":
					e = wg.rim_distance(ph.origin)
					# the palm's angle about the column, against the wheel's own
					var wxf := m.skeleton.global_transform * m.skeleton.get_bone_global_rest(m.bone_index("steeringwheel"))
					var l := wxf.affine_inverse() * ph.origin
					var phi := atan2(l.x, l.y)
					if f == SWEEP_FRAMES / 2:
						phi0[s] = phi
				else:
					var g := m.skeleton.global_transform * m.skeleton.get_bone_global_pose(m.bone_index("hbgrip_%s" % s.to_lower()))
					e = ph.origin.distance_to(g.origin)
				res["max"] = maxf(float(res["max"]), e)
			res["n"] = int(res["n"]) + 1
		var tol := RIM_TOL if wg.kind == "wheel" else GRIP_TOL
		print("     %s (%s): palms' largest distance from the %s %.4f m over %d frames; grip update %.1f us a frame" % [
			mn, mode, "rim" if wg.kind == "wheel" else "grips", float(res["max"]), int(res["n"]), float(res["cost"]) / float(res["n"])])
		check(float(res["max"]) <= tol, "%s (%s): both palms on the %s through the sweep (%.4f m <= %.3f)" % [
			mn, mode, "rim" if wg.kind == "wheel" else "grips", float(res["max"]), tol])
		check(float(res["cost"]) / float(res["n"]) < 200.0, "%s (%s): grip update under 0.2 ms" % [mn, mode])
		if wg.kind == "wheel":
			# the hands turned with the wheel: at full right lock the palms sit max_wheel clockwise of the centre's
			m.set_steering_wheel(max_wheel)
			await _frames(3)
			for s in ["L", "R"]:
				var ph: Transform3D = _pose[s]
				var wxf := m.skeleton.global_transform * m.skeleton.get_bone_global_rest(m.bone_index("steeringwheel"))
				var l := wxf.affine_inverse() * ph.origin
				var d := rad_to_deg(wrapf(atan2(l.x, l.y) - float(phi0.get(s, 0.0)), -PI, PI))
				print("     %s %s palm turned %.1f deg at full right lock (wheel %.1f)" % [mn, s, d, rad_to_deg(max_wheel)])
				check(absf(d - rad_to_deg(wrapf(max_wheel, -PI, PI))) < 5.0, "%s %s: the palm turns with the wheel" % [mn, s])
			m.set_steering_wheel(0.0)
		if release_check and not full_arms:
			await _release_checks(body, skel, lh, rh)
		body.arms_posed.disconnect(cb)
		body.stand_up()
		body.queue_free()
		await _frames(2)
	for n in [head, lh, rh, m]:
		n.queue_free()
	await _frames(2)

## The pause menu lets go of the wheel (both hands to their controllers within the ease) and gives it back.
func _release_checks(body: VrBody, skel: Skeleton3D, lh: Node3D, rh: Node3D) -> void:
	FrontendState.open = true
	await _frames(40)
	var off := 0.0
	for s in [["L", lh], ["R", rh]]:
		var want: Transform3D = body.hand_target(skel, s[1], s[0] == "L")
		var got: Vector3 = (_pose["H" + s[0]] as Transform3D).origin
		off = maxf(off, (skel.global_transform * want.origin).distance_to(got))
	check(body.wheel_hold.is_empty(), "pause menu: the wheel let go")
	check(off < 0.05, "pause menu: the hands back on the controllers (%.3f m)" % off)
	# the ease back: no frame jumps more than a few cm
	FrontendState.open = false
	var last: Vector3 = (_pose["HR"] as Transform3D).origin
	var jump := 0.0
	for f in 30:
		await get_tree().process_frame
		var p: Vector3 = (_pose["HR"] as Transform3D).origin
		jump = maxf(jump, p.distance_to(last))
		last = p
	check(not body.wheel_hold.is_empty(), "pause menu closed: the hands on the wheel again")
	check(jump < 0.06, "the hand eases onto the wheel (largest step %.3f m a frame)" % jump)

## The controls at k (-1 full left .. 1 full right).
func _steer(m: GtaVehicleModel, wg, k: float, max_wheel: float, lock: float) -> void:
	if wg.kind == "wheel":
		m.set_steering_wheel(k * max_wheel)
	elif m.bone_index("handlebars") >= 0:
		m.set_handlebars(k * lock)
	else:
		# an aircraft's stick: tilted with the roll input (GtaVehicle.AIRCRAFT_STICK_TILT)
		m.set_steering_wheel(k * GtaVehicle.AIRCRAFT_STICK_TILT)

func _seat_dict(mn: String, m: GtaVehicleModel) -> String:
	var sc = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/ai/seat_clips.json"))
	var dict := "veh@bike@sport@front@base" if m.bone_index("seat_dside_f") < 0 else "veh@std@ds@base"
	if sc is Dictionary:
		var lay := str(sc.get("models", {}).get(mn, ""))
		for s in sc.get("layouts", {}).get(lay, []):
			if int(s.get("seat", -9)) == 0:
				dict = str(s.get("dict", dict))
	return dict

func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame
