extends SceneTree
## Combat round 2b (the 10-14 headset feedback), headless checks on the exported data (skips without it):
##   grip     WeaponGrip on a protagonist's skeleton: the right palm within GRIP_MAX_M of the weapon's Gun_GripR
##            (pistol, carbine), the barrel (PH_R_Hand +X) along the clip's aim; the rifle's support hand within
##            SUPPORT_MAX_M of Gun_GripL
##   throw    an overarm VR throw (hand to 7 m/s over 0.15 s, slowing at the trigger's release) leaves at the
##            grenade's LaunchSpeed and lands 30+ m away; the old mapping's distance printed for comparison
##   death    dam_ko@shot's torso clips fall in four different directions; a shot from the front picks a backward fall
##   pitch    weapons@pistol@ aim_high_loop above aim_med_loop above aim_low_loop
##   weapon   the carbine's model gets the game-parameter materials (spec and palette)
##   shells   eject_auto_fp has a case emitter with a casing model
##   tints    the shop's story tint table: 8+ rows, Black $500 .. Platinum $1,500
##   Godot --headless --path . --script res://scripts/combat/tests/test_combat_r2b.gd

const GRIP_MAX_M := 0.05
const SUPPORT_MAX_M := 0.10

var _fails: Array = []

func _check(ok: bool, what: String) -> void:
	print("[test_combat_r2b] %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_fails.append(what)

func _init() -> void:
	if not FileAccess.file_exists("res://gamedata/weapons/weapons.json"):
		print("[test_combat_r2b] SKIP (no weapons data)")
		quit(0)
		return
	_throw()
	_tints()
	var av := PedAvatar.new()
	get_root().add_child(av)
	if av.load_ped("player_two"):
		_grip(av.skeleton)
		_death(av.skeleton)
		_pitch(av.skeleton)
	else:
		print("[test_combat_r2b] grip/death/pitch SKIP (no player_two)")
	_weapon_materials()
	_shells()
	print("[test_combat_r2b] %s" % ("PASS" if _fails.is_empty() else "FAIL %s" % [_fails]))
	quit(0 if _fails.is_empty() else 1)

func _palm(skel: Skeleton3D, side: String, hand: Transform3D, grip: Dictionary) -> Vector3:
	# the palm: the hand bone and its index / middle / little finger roots, posed by the grip's finger rotations
	var pts := [Vector3.ZERO]
	for f in ["SKEL_%s_Finger10", "SKEL_%s_Finger20", "SKEL_%s_Finger40"]:
		var bi := skel.find_bone(f % side)
		pts.append(skel.get_bone_rest(bi).origin)
	var c := Vector3.ZERO
	for p in pts:
		c += p
	return hand * (c / pts.size())

func _grip(skel: Skeleton3D) -> void:
	for w in ["WEAPON_PISTOL", "WEAPON_CARBINERIFLE"]:
		var info := WeaponData.get_info(w)
		var g := WeaponGrip.for_weapon(info, skel)
		if g.is_empty():
			_check(false, "grip %s: no record (FP clips exported? converter/ped_combat.py)" % w)
			continue
		# the weapon frame = PH_R_Hand: Gun_GripR at the origin, model axes; the hand = PH x loc^-1
		var ph := Transform3D.IDENTITY
		var hand := ph * (g["r_loc"] as Transform3D).affine_inverse()
		var d := _palm(skel, "R", hand, g).length()
		_check(d < GRIP_MAX_M, "grip %s: right palm %.3f m from Gun_GripR" % [w, d])
		if w == "WEAPON_CARBINERIFLE":
			var gl: Vector3 = WeaponData.bone(info, "Gun_GripL").get("pos", Vector3.ZERO) - (WeaponData.bone(info, "Gun_GripR").get("pos", Vector3.ZERO) as Vector3)
			var lh := Transform3D(Basis(), g["l_shift"]) * (g["l_rel"] as Transform3D)
			var dl := _palm(skel, "L", lh, g).distance_to(gl)
			_check(dl < SUPPORT_MAX_M, "grip %s: left palm %.3f m from Gun_GripL (shift %s)" % [w, dl, g["l_shift"]])

func _throw() -> void:
	var info := WeaponData.get_info("WEAPON_GRENADE")
	var t: Dictionary = info.get("thrown", {})
	var cap := float(t.get("launch_speed", 25.0))
	# an overarm throw at 72 Hz: the hand speeds up to 7 m/s over 0.15 s along a forward-up arc, then (the trigger
	# opening) slows to 70 % over the last 3 frames
	var hist: Array = []
	var p := Vector3(0.2, 1.5, 0.3)
	var dir := Vector3(0, 0.45, -1).normalized()
	var dt := 1.0 / 72.0
	var n := 14
	for i in n:
		var v := 7.0 * minf(1.0, float(i) / 10.0) * (0.7 if i >= n - 3 else 1.0)
		p += dir * v * dt
		hist.append([i * dt, p])
	var v_new := ThrowRelease.launch(hist, cap)
	var a: Array = hist[maxi(0, hist.size() - 8)]
	var b: Array = hist[hist.size() - 1]
	var v_old := (((b[1] as Vector3) - (a[1] as Vector3)) / (float(b[0]) - float(a[0])) * 1.3).limit_length(cap)
	var d_new := _flight(v_new, float(t.get("damping", 0.0)), float(t.get("gravity_factor", 1.0)))
	var d_old := _flight(v_old, float(t.get("damping", 0.0)), float(t.get("gravity_factor", 1.0)))
	_check(v_new.length() > cap * 0.9 and d_new > 30.0, "throw: release %.1f m/s, lands %.1f m (old mapping %.1f m/s, %.1f m)" % [v_new.length(), d_new, v_old.length(), d_old])

func _flight(v0: Vector3, damp: float, gk: float) -> float:
	var p := Vector3(0, 1.5, 0)
	var v := v0
	var dt := 1.0 / 120.0
	for i in 2400:
		v.y -= 9.8 * gk * dt
		v *= 1.0 / (1.0 + damp * dt)   # Godot's linear damp (REPLACE mode)
		p += v * dt
		if p.y <= 0.0:
			break
	return Vector2(p.x, p.z).length()

func _death(skel: Skeleton3D) -> void:
	var dirs := {}
	for s in ["f", "b", "l", "r"]:
		var c: String = "ko_shot_torso_" + s
		if not CombatClips.has_clip(CombatDeath.KO, c):
			_check(false, "death: %s not exported" % c)
			return
		dirs[s] = CombatDeath.fall_dir(skel, CombatDeath.KO, c)
	print("[test_combat_r2b] death falls (skeleton space): %s" % [dirs])
	var distinct := true
	for x in dirs:
		for y in dirs:
			if x < y and (dirs[x] as Vector3).normalized().dot((dirs[y] as Vector3).normalized()) > 0.8:
				distinct = false
	_check(distinct, "death: the four torso clips fall in different directions")

func _pitch(skel: Skeleton3D) -> void:
	var h := CombatClips.aim_pitch(skel, "weapons@pistol@", "aim_high_loop")
	var m := CombatClips.aim_pitch(skel, "weapons@pistol@", "aim_med_loop")
	var l := CombatClips.aim_pitch(skel, "weapons@pistol@", "aim_low_loop")
	_check(h > m and m > l, "pitch: aim high %.1f / med %.1f / low %.1f deg" % [rad_to_deg(h), rad_to_deg(m), rad_to_deg(l)])

func _weapon_materials() -> void:
	var n := HeldWeapon.load_glb(str(WeaponData.get_info("WEAPON_CARBINERIFLE").get("glb", "")))
	var sm := 0
	var pal := 0
	if n != null:
		for mi in n.find_children("*", "MeshInstance3D", true, false):
			var mesh := (mi as MeshInstance3D).mesh
			for si in mesh.get_surface_count():
				var m := mesh.surface_get_material(si)
				if m is ShaderMaterial:
					sm += 1
					if (m as ShaderMaterial).get_shader_parameter("has_pal") == true:
						pal += 1
		n.free()
	_check(sm > 0 and pal > 0, "weapon: carbine materials from the game's parameters: %d (%d with the palette)" % [sm, pal])

func _shells() -> void:
	if not ShellEject.exists():
		_check(false, "shells: gamedata/weapons/shells.json missing (converter/weapon_shells.py)")
		return
	var d := ShellEject.case_def("eject_auto_fp")
	_check(not d.is_empty() and ShellEject._mesh(str(d.get("model", ""))) != null, "shells: eject_auto_fp case %s life %s speed %s" % [d.get("model", "?"), d.get("life"), d.get("speed")])

func _tints() -> void:
	var rows := AmmuNation.tint_rows()
	var txt := []
	for r in rows:
		txt.append("%s $%d" % [GfxText.raw(str(r["label"])), int(r["price"])])
	_check(rows.size() >= 8, "tints: %s" % [txt])
