extends SceneTree
## Combat round 10-27, the 10-26 playtest: "anytime someone is pulling out a gun to shoot me they do a twirl".
## Headless repro and checks on a real ped (a_m_m_hillbilly_01, the Sandy Shores fighters' model):
##   * the cross-fades walk -> idle and walk -> the pistol aim turn the body the short way (the pelvis's facing never
##     moves more than TURN_STEP_DEG between two 72 Hz frames, and its total travel stays under 80 deg); before the
##     fix the walk -> aim blend swung it 178 -> 163 -> 3 -> 94 -> 125 deg (SKEL_ROOT's bind turn as the blend base:
##     AmbientPed.face_root_rest);
##   * the bind pose's facing is still found (AmbientPed.bind_global_rest = the skeleton's original root rest);
##   * an armed fighter draws first (weapons@holster_1h unholster on the right arm), the gun model hidden until the
##     hand reaches the holster, then aims;
##   * the fighter's and an officer's aim (the pistol aim on the upper body over the stand, CombatClips.play_upper)
##     point the barrel (PH_R_Hand +X) within AIM_TOL_DEG of the target (the layered aim was 57 deg off before).
## Skips when the ped data is not exported. Run: Godot --headless --path . --script res://scripts/tests/test_gun_draw.gd

const TURN_STEP_DEG := 15.0
const AIM_TOL_DEG := 10.0
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

static func _yaw(v: Vector3) -> float:
	return rad_to_deg(atan2(-v.x, -v.z))

func _spawn(model: String) -> AmbientPed:
	var p := AmbientPed.new()
	root.add_child(p)
	if not p.setup(model, "peds/%s/0" % model, false, ""):
		p.queue_free()
		return null
	p.set_lod(0)
	p.play("loco", "", "walk", 0.0)
	return p

func _pelvis_yaw(p: AmbientPed) -> float:
	var sk := p.skeleton
	var g := sk.global_transform * sk.get_bone_global_pose(sk.find_bone("SKEL_Pelvis"))
	return _yaw(g.basis.z)

func _barrel_off(p: AmbientPed, target: Vector3) -> float:
	var sk := p.skeleton
	var g := sk.global_transform * sk.get_bone_global_pose(sk.find_bone("PH_R_Hand"))
	return absf(wrapf(_yaw(g.basis.x) - _yaw(target - p.global_position), -180.0, 180.0))

## Runs `step` each 72 Hz frame for `secs`, returning [largest frame-to-frame pelvis turn, total travel] in degrees.
func _blend(p: AmbientPed, step: Callable, secs: float) -> Array:
	var dt := 1.0 / 72.0
	var prev := _pelvis_yaw(p)
	var worst := 0.0
	var travel := 0.0
	for i in int(secs * 72.0):
		step.call(dt)
		p.advance(dt)
		var y := _pelvis_yaw(p)
		var d := absf(wrapf(y - prev, -180.0, 180.0))
		worst = maxf(worst, d)
		travel += d
		prev = y
	return [worst, travel]

func _run() -> void:
	if not PedCombat.exists() or not DirAccess.dir_exists_absolute("res://gamedata/peds/a_m_m_hillbilly_01"):
		print("skip  (ped data not exported)")
		quit(0)
		return
	var p := _spawn("a_m_m_hillbilly_01")
	if p == null:
		check(false, "ped loads")
		quit(1)
		return
	var sk := p.skeleton
	var rb := sk.find_bone("SKEL_ROOT")
	check(sk.get_bone_rest(rb).basis.get_rotation_quaternion().is_equal_approx(Quaternion()), "SKEL_ROOT rests at no turn")
	var bind: Transform3D = sk.get_meta("qc_root_bind", Transform3D())
	check(AmbientPed.bind_global_rest(sk, rb).is_equal_approx(bind) and absf(bind.basis.get_rotation_quaternion().y) > 0.99,
		"the bind pose's root turn is kept for bind_global_rest (%s)" % bind.basis.get_rotation_quaternion())
	# walk -> idle at several phases of the stride (the blend's side flipped with the stride's sway)
	var worst := 0.0
	for k in 6:
		p.play("loco", "", "walk", 0.0)
		p.player.seek(k * 0.13, true)
		p.advance(0.0)
		var r := _blend(p, func(_dt: float) -> void: p.play("loco", "", "idle", 0.25), 0.4)
		worst = maxf(worst, r[0])
	check(worst < TURN_STEP_DEG, "walk -> idle turns the short way (largest step %.1f deg a frame)" % worst)
	# walk -> the pistol aim (full body: the old fighters' clip) at several phases
	worst = 0.0
	var travel := 0.0
	for k in 6:
		p.play("loco", "", "walk", 0.0)
		p.player.seek(k * 0.13, true)
		p.advance(0.0)
		var r2 := _blend(p, func(_dt: float) -> void: CombatClips.play(p, "weapons@pistol@", "aim_med_loop", 0.2), 0.4)
		worst = maxf(worst, r2[0])
		travel = maxf(travel, r2[1])
	check(worst < TURN_STEP_DEG and travel < 80.0, "walk -> aim turns the short way (largest step %.1f deg, travel %.1f deg)" % [worst, travel])
	# an armed fighter: draw, then aim on the upper body over the stand
	p.queue_free()
	var f_ped := _spawn("a_m_m_hillbilly_01")
	var target := Node3D.new()
	root.add_child(target)
	target.global_position = Vector3(0, 0, -10)
	var pc := PedCombat.new()
	root.add_child(pc)
	pc.set_process(false)
	await process_frame
	pc.engage(f_ped)
	var f: Dictionary = pc.fighters[f_ped]
	check(int(f["mode"]) == PedCombat.Mode.GUN and f.has("draw"), "the hillbilly takes up the fight with its loadout's gun, drawing it (%s)" % f["weapon"])
	var gun: Node3D = f.get("gun")
	check(gun != null and not gun.visible, "the gun is not in the hand before the draw reaches the holster")
	var seen := {"drew": false, "shown_at": -1.0}   # (lambdas capture locals by value: state in a dictionary)
	var step := func(d: float) -> void:
		pc._rank_melee(target)
		pc._fight(f_ped, f, target, null, d)
		if f_ped.clip.contains("unholster"):
			seen["drew"] = true
		if gun != null and gun.visible and float(seen["shown_at"]) < 0.0:
			seen["shown_at"] = float(f.get("draw", 9.0))
	var r3 := _blend(f_ped, step, 2.0)
	var shown_at := float(seen["shown_at"])
	check(bool(seen["drew"]), "the draw plays weapons@holster_1h unholster")
	check(shown_at > 0.05 and shown_at < 0.8, "the gun shows as the hand reaches the holster (%.2f s into the draw)" % shown_at)
	check(r3[0] < TURN_STEP_DEG, "no twirl through the draw and into the aim (largest step %.1f deg)" % r3[0])
	var off := _barrel_off(f_ped, target.global_position)
	check(off < AIM_TOL_DEG, "the fighter's barrel points at the target (%.1f deg off)" % off)
	check(f_ped.clip.begins_with("qc_upper/weapons_pistol_"), "the fighter aims on the upper body (%s)" % f_ped.clip)
	# an officer's aim (PoliceDispatch's layered aim over the stand)
	var o := _spawn("a_m_m_hillbilly_01")
	o.global_position = Vector3(5, 0, 0)
	var pd := PoliceDispatch.new()
	root.add_child(pd)
	o.set_meta("weapon", "WEAPON_PISTOL")
	var to := target.global_position - o.global_position
	o.rotation.y = atan2(-to.x, -to.z)
	_blend(o, func(_d: float) -> void: pd._play_upper(o, "aim", 0.0, "idle", 0.25), 1.0)
	var off2 := _barrel_off(o, target.global_position)
	check(off2 < AIM_TOL_DEG, "the officer's barrel points at the target (%.1f deg off)" % off2)
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
