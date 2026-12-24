class_name WeaponGrip
extends RefCounted
## How the game's hands hold a weapon, read from its first-person aim clips (converter/ped_combat.py exports
## weapons@first_person@aim_rng@generic@{pistol, assault_rifle, projectile}@shared@core aim_med_loop):
##   * the weapon hangs on PH_R_Hand with its Gun_GripR on the bone and its model axes as the bone's (measured with
##     scripts/combat/tools/grip_probe.gd on the clips: the palm sits 2.4 cm (pistol) / 3.9 cm (rifle) from Gun_GripR
##     read that way, 15-18 cm from it with the model's origin on the bone; PH_R_Hand +X runs along the aim);
##   * PH_R_Hand's place in SKEL_R_Hand (the right hand's frame round the grip) and the right fingers' pose;
##   * the left hand in PH_R_Hand's frame and its fingers: the support grip (the rifle clip's left hand under the
##     assault rifle's handguard, moved with each weapon's Gun_GripL against the assault rifle's; the pistol clip's
##     left hand cupping the right).
## One record per skeleton and clip set (the clip's animated bones over the skeleton's rest).

const FP_PISTOL := "weapons@first_person@aim_rng@generic@pistol@shared@core"
const FP_RIFLE := "weapons@first_person@aim_rng@generic@assault_rifle@shared@core"
const FP_THROWN := "weapons@first_person@aim_rng@generic@projectile@shared@core"
## combat round 3: the other groups' sets (converter/ped_combat.py). The SMG set's left hand holds the magazine
## well, the shotgun set's the pump; the sniper rifle and machine gun sets have no aim clip of their own, only
## grip_med (the left hand and fingers), layered over the assault rifle's aim
const FP_SMG := "weapons@first_person@aim_rng@generic@submachine_gun@shared@core"
const FP_SHOTGUN := "weapons@first_person@aim_rng@generic@shotgun@shared@core"
const FP_SNIPER := "weapons@first_person@aim_rng@generic@sniper_rifle@shared@core"
const FP_LMG := "weapons@first_person@aim_rng@generic@light_machine_gun@shared@core"
const CLIP := "aim_med_loop"
const GRIP_CLIP := "grip_med"
## the weapon the rifle clip set is drawn for (its Gun_GripL is where that clip's left hand sits)
const RIFLE_REF := "WEAPON_ASSAULTRIFLE"
## each two-handed set's own weapon (the model its left hand is drawn on)
const REF := {FP_RIFLE: "WEAPON_ASSAULTRIFLE", FP_SMG: "WEAPON_SMG", FP_SHOTGUN: "WEAPON_PUMPSHOTGUN"}

static var _cache: Dictionary = {}   ## "skel id/dict/overlay" -> record

## The weapon model's axes in PH_R_Hand's frame. The model is in Godot axes (the barrel +X, the top +Y, its right
## +Z: the glTF export's (x, z, -y) of the game's model space) while the skeleton's bones keep the game's own local
## axes (the export turns the root only): the weapon's top runs along the bone's -Z, its right side along +Y.
## Rounds 2b-3 hung the model with its Godot axes as the bone's: every hold was rolled a quarter turn about the
## barrel, the gun upright over a palm-down hand with its fingers off the grip (the 10-18 headset video's "gun above
## an open hand"). Checked both ways on the first-person and side stills (bar/shots_combat_r3.csv, QC_SIDE=1): this
## turn closes the fingers round the grip with the index finger at the trigger guard; the opposite one puts the gun
## upside down under the palm. QC_PH_ROLL=0 / 1: none / the opposite turn (checks).
static func model_in_ph() -> Basis:
	match OS.get_environment("QC_PH_ROLL"):
		"0":
			return Basis()
		"1":
			return Basis(Vector3(1, 0, 0), Vector3(0, 0, 1), Vector3(0, -1, 0))
	return Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))

## Combat round 8 (the 10-21 playtest, build d54fb80: the grenade, sticky bomb, smoke grenade and BZ gas held "outside
## the hand", only the molotov right): the game hangs a weapon with its Gun_GripR's whole frame on PH_R_Hand, not just
## its position. model_in_ph is the model's turn for the shared weapon skeleton's grip frame (every gun's and melee
## weapon's Gun_GripR is within ~10 degrees of the pistol's; the molotov's is the pistol's exactly), so a model whose
## Gun_GripR is turned differently (w_ex_grenadefrag / w_ex_grenadesmoke ~110 degrees, w_ex_pe ~100) hung with its
## grip's position on the bone but its own axes as every gun's: the body sat on the far side of the grip, beyond the
## fingers. This is the extra turn of the model about its grip: the reference grip frame (the pistol's) times the
## inverse of this model's (WeaponData.bone_basis: model space, Godot axes), so this model's Gun_GripR lies where the
## pistol's does. Thrown weapons only (the guns' and melee holds were fitted on the bar's frames with model_in_ph as
## it is; their grips differ from the pistol's by a few degrees). QC_GRIP_TURN=0: off (comparisons).
const GRIP_REF := "WEAPON_PISTOL"

static func grip_turn(info: Dictionary) -> Basis:
	if OS.get_environment("QC_GRIP_TURN") == "0" or str(info.get("group", "")) != "GROUP_THROWN":
		return Basis()
	var g: Variant = WeaponData.bone_basis(info, "Gun_GripR")
	var r: Variant = WeaponData.bone_basis(WeaponData.get_info(GRIP_REF), "Gun_GripR")
	if not (g is Basis) or not (r is Basis):
		return Basis()
	return ((r as Basis) * (g as Basis).inverse()).orthonormalized()

## The model's axes in PH_R_Hand's frame for this weapon (model_in_ph with its grip's own turn: grip_turn).
static func model_in_ph_for(info: Dictionary) -> Basis:
	return model_in_ph() * grip_turn(info)

## The clip set for a weapon: "" for none (melee: the hand's own grip as before). The group's own set when it is
## exported (an older weapons pack has only the pistol, rifle and thrown sets: those then).
static func set_for(info: Dictionary) -> String:
	var g := str(info.get("group", ""))
	if g in ["GROUP_MELEE", "GROUP_UNARMED", ""]:
		return ""
	if g == "GROUP_THROWN":
		return FP_THROWN
	if "TwoHanded" in info.get("flags", []):
		var own := {"GROUP_SMG": FP_SMG, "GROUP_SHOTGUN": FP_SHOTGUN}.get(g, FP_RIFLE) as String
		return own if CombatClips.has_clip(own, CLIP) else FP_RIFLE
	return FP_PISTOL

## Every clip dictionary a weapon's hold may read (its first-person hold, the group's sets, the grip overlays, the
## melee clip set): PlayerWeapons warms them on a worker at startup (combat round 6).
static func dicts_for(info: Dictionary) -> Array:
	var name := str(info.get("name", ""))
	var out: Array = []
	for k in ["fp_guns", "fp_melee"]:
		var fp: Dictionary = fp_gun_entry(info) if k == "fp_guns" else (PedCombat.doc().get(k, {}) as Dictionary).get(name, {})
		if fp.has("dict"):
			out.append(str(fp["dict"]))
	var g := str(info.get("group", ""))
	if g == "GROUP_MELEE":
		var cs := str((CombatClips.doc().get("weapon_clip_sets", {}) as Dictionary).get(name, ""))
		if cs != "":
			out.append(cs)
		out.append(FP_PISTOL)
	elif g == "GROUP_THROWN":
		var ft: Dictionary = (PedCombat.doc().get("fp_thrown", {}) as Dictionary).get(name, {})
		if ft.has("dict"):
			out.append(str(ft["dict"]))
		out.append(FP_THROWN)
	elif g not in ["GROUP_UNARMED", ""]:
		out.append_array([FP_PISTOL, FP_RIFLE] if "TwoHanded" in info.get("flags", []) else [FP_PISTOL])
		var own: String = {"GROUP_SMG": FP_SMG, "GROUP_SHOTGUN": FP_SHOTGUN}.get(g, "")
		if own != "":
			out.append(own)
		var o: String = {"GROUP_SNIPER": FP_SNIPER, "GROUP_MG": FP_LMG}.get(g, "")
		if o != "":
			out.append(o)
	return out

## The grip layer over the set's aim (the sniper rifle's and machine guns' left hand), "" for none.
static func overlay_for(info: Dictionary) -> String:
	var o := {"GROUP_SNIPER": FP_SNIPER, "GROUP_MG": FP_LMG}.get(str(info.get("group", "")), "") as String
	return o if o != "" and set_for(info) == FP_RIFLE and CombatClips.has_clip(o, GRIP_CLIP) else ""

## {"r_loc": PH_R_Hand in SKEL_R_Hand, "l_rel": SKEL_L_Hand in PH_R_Hand, "r_fingers"/"l_fingers": bone -> local
## rotation, "l_shift": Vector3 (model frame, m: this weapon's Gun_GripL less the clip's reference one),
## "support": whether the clip's left hand holds the weapon}; {} when the clip is not exported.
static func for_weapon(info: Dictionary, skel: Skeleton3D) -> Dictionary:
	# combat round 6 (the perf log's `weapons.grip` 586 ms on the headset): the hold's clip dictionaries are warmed on
	# a worker at startup (PlayerWeapons: warm_dicts); while one is still loading there is no hold yet ({}: the hand
	# closes on the controller) rather than a wait in the frame
	for d in dicts_for(info):
		if CombatClips.loading(str(d)):
			return {}
	if skel != null and str(info.get("group", "")) == "GROUP_MELEE":
		return _melee(info, skel)
	if skel != null and str(info.get("group", "")) == "GROUP_THROWN":
		var ft := _fp_thrown(info, skel)
		if not ft.is_empty():
			return ft
	if skel != null:
		var fp := _fp_gun(info, skel)
		if not fp.is_empty():
			return fp
	var dict_name := set_for(info)
	if dict_name == "" or skel == null:
		return {}
	var over := overlay_for(info)
	var key := "%d/%s/%s" % [skel.get_instance_id(), dict_name, over]
	if not _cache.has(key):
		_cache[key] = _measure(skel, dict_name, over)
	var rec: Dictionary = _cache[key]
	if rec.is_empty():
		return rec
	var out := rec.duplicate()
	out["l_shift"] = Vector3.ZERO
	if REF.has(dict_name):
		var ref_info := WeaponData.get_info(str(REF[dict_name]))
		var gl: Dictionary = WeaponData.bone(info, "Gun_GripL")
		var ref: Dictionary = WeaponData.bone(ref_info, "Gun_GripL")
		var gr: Vector3 = WeaponData.bone(info, "Gun_GripR").get("pos", Vector3.ZERO)
		var rr: Vector3 = WeaponData.bone(ref_info, "Gun_GripR").get("pos", Vector3.ZERO)
		if not gl.is_empty() and not ref.is_empty():
			# both in the frame of each weapon's own Gun_GripR (where PH_R_Hand sits)
			out["l_shift"] = ((gl["pos"] as Vector3) - gr) - ((ref["pos"] as Vector3) - rr)
	out["support"] = dict_name != FP_THROWN
	var fix := hold_fix(dict_name)
	if fix != Vector3.ZERO:
		out["r_loc"] = (out["r_loc"] as Transform3D) * Transform3D(Basis(), fix)
		out["l_rel"] = Transform3D(Basis(), -fix) * (out["l_rel"] as Transform3D)
	return out

## Combat round 6 (the 10-18 playtest: the guns still "out of the hand" while the melee holds were right): a gun is
## held as the melee weapons are, by the game's own first-person idle hold, its FirstPerson WeaponClipSetHash
## (ped_combat.json fp_guns: the aim_idle sets, weapons@first_person@aim_idle@generic@pistol@shared@core ...)
## aim_med_loop measured on the body's skeleton: PH_R_Hand in SKEL_R_Hand (the weapon's Gun_GripR on PH_R_Hand),
## both hands' fingers closed on it, the left hand on the support grip. No fitted shift (HOLD_FIX is for the older
## aim_rng sets only). The left hand moves by this weapon's Gun_GripL against the one the set was drawn for
## (fp_gun_refs: the shared rifle set is the assault rifle's). {} when the pack has no first-person gun holds.
static func _fp_gun(info: Dictionary, skel: Skeleton3D) -> Dictionary:
	if OS.get_environment("QC_FP_GUNS") == "0":
		return {}   # (comparisons: the round-5 aim_rng holds)
	var name := str(info.get("name", ""))
	var fp: Dictionary = fp_gun_entry(info)
	if fp.is_empty() or str(info.get("group", "")) == "GROUP_THROWN":
		return {}
	var dict_name := str(fp["dict"])
	if not CombatClips.has_clip(dict_name, CLIP):
		return {}
	var key := "%d/%s/" % [skel.get_instance_id(), dict_name]
	if not _cache.has(key):
		_cache[key] = _measure(skel, dict_name)
	var rec: Dictionary = _cache[key]
	if rec.is_empty():
		return {}
	var out := rec.duplicate()
	out["l_shift"] = Vector3.ZERO
	var ref_name := str((PedCombat.doc().get("fp_gun_refs", {}) as Dictionary).get(dict_name, name))
	if ref_name != name:
		var ref_info := WeaponData.get_info(ref_name)
		var gl: Dictionary = WeaponData.bone(info, "Gun_GripL")
		var ref: Dictionary = WeaponData.bone(ref_info, "Gun_GripL")
		var gr: Vector3 = WeaponData.bone(info, "Gun_GripR").get("pos", Vector3.ZERO)
		var rr: Vector3 = WeaponData.bone(ref_info, "Gun_GripR").get("pos", Vector3.ZERO)
		if not gl.is_empty() and not ref.is_empty():
			out["l_shift"] = ((gl["pos"] as Vector3) - gr) - ((ref["pos"] as Vector3) - rr)
	out["support"] = true   # (the pistol's left hand cups the right, the long guns' holds the handguard)
	out["hold_clip"] = "%s/%s" % [dict_name, CLIP]
	out["fp_idle"] = true
	return out

## A gun's first-person hold entry (ped_combat.json fp_guns). The revolver round's 11-06 playtest ("the revolver
## floats above the hand: the hand grips too low and too far back"): a delta weapon (the Heavy Revolver) has no entry
## (its own FirstPerson idle set, anim@weapons@first_person@aim_idle@generic@pistol@revolver@w_idle, is not exported
## with the combat clips), so it fell back to round 5's aim_rng pistol set and its fitted HOLD_FIX. It now takes the
## hold of the exported weapon of its group whose Gun_GripR is the nearest to its own (within FP_GRIP_MATCH_M: the
## revolver's is the pistol .50's to the millimetre, both on weapons@first_person@aim_idle@generic@pistol@pistol_50@).
## INFERRED (the revolver's own idle hold not read). QC_OLD_FP_FALLBACK=1: the old aim_rng fallback.
const FP_GRIP_MATCH_M := 0.02
static func fp_gun_entry(info: Dictionary) -> Dictionary:
	var guns: Dictionary = PedCombat.doc().get("fp_guns", {})
	var name := str(info.get("name", ""))
	if guns.has(name) or OS.get_environment("QC_OLD_FP_FALLBACK") == "1":
		return guns.get(name, {})
	var alt := fp_fallback(info)
	return guns.get(alt, {}) if alt != "" else {}

## The fp_guns weapon whose hold a weapon without one borrows ("" for none): same group and hands, its Gun_GripR the
## nearest within FP_GRIP_MATCH_M.
static func fp_fallback(info: Dictionary) -> String:
	var gr: Dictionary = WeaponData.bone(info, "Gun_GripR")
	if gr.is_empty():
		return ""
	var two: bool = "TwoHanded" in info.get("flags", [])
	var best := ""
	var best_d := FP_GRIP_MATCH_M
	for w in (PedCombat.doc().get("fp_guns", {}) as Dictionary):
		var oi := WeaponData.get_info(str(w))
		if oi.is_empty() or str(oi.get("group", "")) != str(info.get("group", "")) or ("TwoHanded" in oi.get("flags", [])) != two:
			continue
		var og: Dictionary = WeaponData.bone(oi, "Gun_GripR")
		if og.is_empty():
			continue
		var d := (og["pos"] as Vector3).distance_to(gr["pos"] as Vector3)
		if d < best_d:
			best_d = d
			best = str(w)
	return best

## Combat round 7 (the 10-20 17:45 playtest, 17:10: "throwables need to get the same hand treatment, they are currently
## outside of the hand": the grenade hung 10 cm beside a fist closed on nothing): a thrown weapon is held as the guns and
## melee weapons are, by its own first-person idle hold (ped_combat.json fp_thrown: its FirstPerson WeaponClipSetHash
## aim_med_loop, weapons@first_person@aim_idle@generic@projectile@shared@core for the grenades, ...@misc@stickybomb@,
## ...@misc@shared@core for the molotov), measured on the body's skeleton: PH_R_Hand in SKEL_R_Hand with the weapon's
## Gun_GripR on it and the right fingers closed round it. One-handed (the left hand stays on its controller: the clip's
## AttachFPSLeftHandIKToRight brings the left hand to the right one in the game; here it is the player's own, VR-forced).
## {} when the pack has no such hold (an older weapons pack: the aim_rng projectile set as before).
static func _fp_thrown(info: Dictionary, skel: Skeleton3D) -> Dictionary:
	var fp: Dictionary = (PedCombat.doc().get("fp_thrown", {}) as Dictionary).get(str(info.get("name", "")), {})
	if fp.is_empty() or not CombatClips.has_clip(str(fp["dict"]), CLIP):
		return {}
	var key := "%d/%s/" % [skel.get_instance_id(), str(fp["dict"])]
	if not _cache.has(key):
		_cache[key] = _measure(skel, str(fp["dict"]))
	var rec: Dictionary = _cache[key]
	if rec.is_empty():
		return {}
	var out := rec.duplicate()
	out["l_shift"] = Vector3.ZERO
	out["support"] = false
	out["hold_clip"] = "%s/%s" % [fp["dict"], CLIP]
	out["fp_idle"] = true
	return out

## Combat round 5 (the 10-18 playtest: the hold "still just slightly off"): against the bar's first-person frames
## (combat2_flash_*, QC_VR=1 with the body) the drawn hand sat ~3 cm low on the grip, the slide / receiver clear of
## the hand where the game's hand rides up under it (its palm cradles the grip, the web of the thumb under the
## slide). The weapon moves by this in PH_R_Hand's frame (bone axes: +X the barrel, +Z the grip's down: the model's
## -Y, WeaponGrip.model_in_ph) per clip set. FITTED on the bar frames; QC_HOLD_FIX="x,y,z" overrides (fitting).
const HOLD_FIX := {FP_PISTOL: Vector3(0.0, 0.0, 0.03), FP_SMG: Vector3(0.0, 0.0, 0.03), FP_RIFLE: Vector3(0.0, 0.0, 0.03),
	FP_SHOTGUN: Vector3(0.0, 0.0, 0.03)}

static func hold_fix(dict_name: String) -> Vector3:
	var e := OS.get_environment("QC_HOLD_FIX")
	if e != "":
		var p := e.split(",")
		if p.size() == 3:
			return Vector3(float(p[0]), float(p[1]), float(p[2]))
	return HOLD_FIX.get(dict_name, Vector3.ZERO)

## Combat round 5 (the 10-18 playtest: melee weapons "don't look like they're in the hands": the knife and the
## nightstick floated over an open hand). The game hangs a melee weapon as it hangs a gun: its Gun_GripR (every
## melee model has the shared weapon skeleton's one) on PH_R_Hand. There is no first-person aim clip for melee, so
## PH_R_Hand's place in SKEL_R_Hand is the skeleton's own (its bind pose: PH_R_Hand is a child of SKEL_R_Hand) and
## the right fingers are the weapon's melee clip set's (weapons.json melee "weapon_clip_sets": melee@knife /
## small_wpn / large_wpn streamed_core) hold: the first frame of its attacker clip (MELEE_HOLD_CLIPS, the weapon in
## the closed hand) whose clip moves the right fingers; else the pistol aim clip's closed grip (the nearest the game
## has to a fist round a handle). Melee weapons are one-handed in this hold (the left hand stays on its controller).
const MELEE_HOLD_CLIPS := ["recoil_knife", "recoil_swipe", "hit_counter_attack_knife_r", "recoil_kick"]

static func _melee(info: Dictionary, skel: Skeleton3D) -> Dictionary:
	# the game's own first-person hold (ped_combat.json fp_melee: the weapon's FirstPerson clip set's aim_med_loop,
	# converter/ped_combat.py), measured like the guns' aim clips: PH_R_Hand in SKEL_R_Hand, both hands' fingers,
	# the left hand on the handle of the two-handed bat and golf club
	var fp: Dictionary = (PedCombat.doc().get("fp_melee", {}) as Dictionary).get(str(info.get("name", "")), {})
	if not fp.is_empty():
		var fkey := "%d/%s/" % [skel.get_instance_id(), str(fp["dict"])]
		if not _cache.has(fkey):
			_cache[fkey] = _measure(skel, str(fp["dict"]))
		var m: Dictionary = _cache[fkey]
		if not m.is_empty():
			var out := m.duplicate()
			out["l_shift"] = Vector3.ZERO
			out["support"] = "TwoHanded" in (info.get("flags", []) as Array)
			out["melee"] = true
			out["hold_clip"] = "%s/%s" % [fp["dict"], CLIP]
			return out
	var cs := str((CombatClips.doc().get("weapon_clip_sets", {}) as Dictionary).get(str(info.get("name", "")), ""))
	var key := "%d/melee/%s" % [skel.get_instance_id(), cs]
	if _cache.has(key):
		return _cache[key]
	var ph := skel.find_bone("PH_R_Hand")
	var rh := skel.find_bone("SKEL_R_Hand")
	if ph < 0 or rh < 0:
		_cache[key] = {}
		return {}
	var rec := {"r_loc": skel.get_bone_global_rest(rh).affine_inverse() * skel.get_bone_global_rest(ph), "r_fingers": {},
		"l_fingers": {}, "l_rel": Transform3D(), "l_shift": Vector3.ZERO, "support": false, "melee": true}
	var fingers := {}
	if cs != "":
		var lib := CombatClips.library(cs)
		for cn in MELEE_HOLD_CLIPS:
			if lib.has_animation(cn):
				fingers = _right_fingers(skel, lib.get_animation(cn))
				if not fingers.is_empty():
					rec["hold_clip"] = "%s/%s" % [cs, cn]
					break
	if fingers.is_empty():
		var lib := CombatClips.library(FP_PISTOL)
		if lib.has_animation(CLIP):
			fingers = _right_fingers(skel, lib.get_animation(CLIP))
			rec["hold_clip"] = "%s/%s" % [FP_PISTOL, CLIP]
	rec["r_fingers"] = fingers
	_cache[key] = rec
	return rec

## The right fingers' local rotations at the first frame of a clip ({} when the clip does not move them).
static func _right_fingers(skel: Skeleton3D, a: Animation) -> Dictionary:
	var out := {}
	for ti in a.get_track_count():
		if a.track_get_type(ti) != Animation.TYPE_ROTATION_3D:
			continue
		var bn := str(a.track_get_path(ti).get_concatenated_subnames())
		if not bn.begins_with("SKEL_R_Finger"):
			continue
		var bi := skel.find_bone(bn)
		if bi >= 0:
			out[bi] = a.rotation_track_interpolate(ti, 0.0)
	return out

static func _measure(skel: Skeleton3D, dict_name: String, overlay := "") -> Dictionary:
	var lib := CombatClips.library(dict_name)
	if not lib.has_animation(CLIP):
		return {}
	var n := skel.get_bone_count()
	var local: Array[Transform3D] = []
	local.resize(n)
	for i in n:
		local[i] = skel.get_bone_rest(i)
	var anims: Array[Animation] = [lib.get_animation(CLIP)]
	if overlay != "":
		# the grip layer: the left hand's own rotation and fingers over the aim (its arm stays the aim clip's)
		anims.append(CombatClips.library(overlay).get_animation(GRIP_CLIP))
	for a in anims:
		for ti in a.get_track_count():
			var bi := skel.find_bone(str(a.track_get_path(ti).get_concatenated_subnames()))
			if bi < 0:
				continue
			match a.track_get_type(ti):
				Animation.TYPE_POSITION_3D:
					local[bi].origin = a.position_track_interpolate(ti, 0.0)
				Animation.TYPE_ROTATION_3D:
					local[bi].basis = Basis(a.rotation_track_interpolate(ti, 0.0))
	var glob := func(name: String) -> Transform3D:
		var bi := skel.find_bone(name)
		var t := Transform3D()
		while bi >= 0:
			t = local[bi] * t
			bi = skel.get_bone_parent(bi)
		return t
	var ph: Transform3D = glob.call("PH_R_Hand")
	var rh: Transform3D = glob.call("SKEL_R_Hand")
	var lh: Transform3D = glob.call("SKEL_L_Hand")
	var rec := {"r_loc": rh.affine_inverse() * ph, "l_rel": ph.affine_inverse() * lh, "r_fingers": {}, "l_fingers": {}}
	for s in ["R", "L"]:
		for d in 5:
			for j in 3:
				var bi := skel.find_bone("SKEL_%s_Finger%d%d" % [s, d, j])
				if bi >= 0:
					(rec["%s_fingers" % s.to_lower()] as Dictionary)[bi] = local[bi].basis.get_rotation_quaternion()
	return rec
