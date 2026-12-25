class_name PedCombat
extends Node
## Peds fighting back, blood and hit reactions (combat round 2 checkpoint 4), from converter/ped_combat.py
## (gamedata/weapons/ped_combat.json: pedpersonality.ymt, peds.ymt, loadouts.meta, combatbehaviour.meta,
## bloodfx.dat, and the strike / writhe / injured clips).
##
## Fight or flee: a threat response (events.meta RESPONSE_TASK_THREAT / _COMBAT, picked by the ped's own decision
## maker, peds.ymt DecisionMakerName) rolls the ped's bravery type (its personality's Bravery):
## ThreatResponseUnarmed / Melee / Armed -> Action -> Weights Fight : Flee, the column picked by what the player
## holds (unarmed / a melee weapon / a gun: INFERRED keying, by the threat's weapon).
## A fighter's weapon is its personality's DefaultWeaponLoadout (loadouts.meta; a CLoadOutRandom picks one item
## by its Chance, read as cumulative: INFERRED); a gun in the loadout is drawn (gang peds: WEAPON_PISTOL).
##   melee     runs at the player and strikes within MELEE_REACH_M with the game's strike result (results.meta
##             AR_forward_short / _knife; AR_running when it arrives running), damage = the result's
##             DamageAndReaction (damages.meta) x the personality's AttackStrengthMin..Max (INFERRED product);
##             one strike every MELEE_GAP_S (INFERRED)
##   gun       closes to its combat info's AttackRanges (RANGE_M: INFERRED metres), aims (weapons@pistol@) and
##             fires at TimeBetweenShots / WeaponShootRateModifier x FIRE_K (the officers' INFERRED factor),
##             hitting with the combat info's WeaponAccuracy (combatbehaviour.meta)
## A fighter gives up beyond LOSE_M (INFERRED) and walks off.
##
## Blood (bloodfx.dat): the struck body part (the ped skeleton's bone segment nearest the hit) and the weapon's
## EffectGroup pick the table id (BLOODFX_TABLE_ALIVE / _DEAD), whose entry info gives the effect (FX_SYSTEM,
## "size" evolution SIZE_EVO), started with its chance; the exit info's effect, when it has one, starts where the
## shot leaves (PED_RADIUS x 2 on, INFERRED). Limb hits take the weapon's HitLimbsDamageModifier.
##
## Survivors (hit reactions, INFERRED rules -- the game's are code and Euphoria):
##   writhe    a leg hit, or health below WRITHE_BELOW: combat@damage@injured_pistol@to_writhe (a random
##             variation), then writhe_loop; killed while writhing: combat@death@from_writhe death_a..c, where the
##             clip ends it stays; a writher bleeds out after WRITHE_BLEED_S the same way
##   injured   health below INJURED_BELOW: the flight or the fight moves with move_injured_generic

const PATH := "res://gamedata/weapons/ped_combat.json"
const MELEE_REACH_M := 1.1
const MELEE_GAP_S := Vector2(1.0, 1.8)
const RANGE_M := {"CR_Near": 7.0, "CR_Medium": 15.0, "CR_Far": 30.0}
const FIRE_K := 3.0
const LOSE_M := 80.0
const WRITHE_BELOW := 140.0
const INJURED_BELOW := 165.0
const WRITHE_BLEED_S := 25.0
const LINGER_S := 30.0
## bloodfx.dat body parts -> [bone, the bone the segment runs to] in the ped skeleton
const PARTS := {
	"BUTTOCKS": ["SKEL_Pelvis", "SKEL_Spine0"], "SPINE0": ["SKEL_Spine0", "SKEL_Spine1"],
	"SPINE1": ["SKEL_Spine1", "SKEL_Spine2"], "SPINE2": ["SKEL_Spine2", "SKEL_Spine3"],
	"SPINE3": ["SKEL_Spine3", "SKEL_Neck_1"], "NECK": ["SKEL_Neck_1", "SKEL_Head"], "HEAD": ["SKEL_Head", ""],
	"THIGH_LEFT": ["SKEL_L_Thigh", "SKEL_L_Calf"], "SHIN_LEFT": ["SKEL_L_Calf", "SKEL_L_Foot"],
	"FOOT_LEFT": ["SKEL_L_Foot", "SKEL_L_Toe0"], "THIGH_RIGHT": ["SKEL_R_Thigh", "SKEL_R_Calf"],
	"SHIN_RIGHT": ["SKEL_R_Calf", "SKEL_R_Foot"], "FOOT_RIGHT": ["SKEL_R_Foot", "SKEL_R_Toe0"],
	"CLAVICLE_LEFT": ["SKEL_L_Clavicle", "SKEL_L_UpperArm"], "UPPER_ARM_LEFT": ["SKEL_L_UpperArm", "SKEL_L_Forearm"],
	"LOWER_ARM_LEFT": ["SKEL_L_Forearm", "SKEL_L_Hand"], "HAND_LEFT": ["SKEL_L_Hand", ""],
	"CLAVICLE_RIGHT": ["SKEL_R_Clavicle", "SKEL_R_UpperArm"], "UPPER_ARM_RIGHT": ["SKEL_R_UpperArm", "SKEL_R_Forearm"],
	"LOWER_ARM_RIGHT": ["SKEL_R_Forearm", "SKEL_R_Hand"], "HAND_RIGHT": ["SKEL_R_Hand", ""]}
const LEGS := ["THIGH_LEFT", "SHIN_LEFT", "FOOT_LEFT", "THIGH_RIGHT", "SHIN_RIGHT", "FOOT_RIGHT"]
const ARMS := ["UPPER_ARM_LEFT", "LOWER_ARM_LEFT", "HAND_LEFT", "UPPER_ARM_RIGHT", "LOWER_ARM_RIGHT", "HAND_RIGHT"]

enum Mode { MELEE, GUN, WRITHE, DYING }

static var _instance: PedCombat
static var _doc: Dictionary = {}

var fighters: Dictionary = {}   ## AmbientPed -> {mode, weapon, t, gap, strike_t, gun: Node3D}
var rng := RandomNumberGenerator.new()
var stats := {"fights": 0, "flees": 0, "strikes": 0, "shots": 0, "hits_on_player": 0, "writhes": 0, "blood": 0}

static func of(n: Node) -> PedCombat:
	if _instance != null and is_instance_valid(_instance):
		return _instance
	var tree: SceneTree = n.get_tree() if n != null and n.is_inside_tree() else Engine.get_main_loop() as SceneTree
	var c := PedCombat.new()
	c.name = "PedCombat"
	c.rng.randomize()
	if tree != null:
		tree.root.add_child.call_deferred(c)
	_instance = c
	return c

static func exists() -> bool:
	return FileAccess.file_exists(PATH)

static func doc() -> Dictionary:
	if _doc.is_empty() and exists():
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
		if d is Dictionary:
			_doc = d
	return _doc

static func model_info(model: String) -> Dictionary:
	return (doc().get("models", {}) as Dictionary).get(model.to_lower(), {})

## The decision maker events.meta gives this model (peds.ymt DecisionMakerName), DEFAULT when unknown.
static func decision_maker(model: String) -> String:
	var dm := str(model_info(model).get("decision_maker", ""))
	return dm if dm != "" else "DEFAULT"

## The threat column for what the player holds: "unarmed", "melee" or "armed".
static func threat_kind(weapon: String) -> String:
	if weapon == "" or weapon == WeaponData.UNARMED:
		return "unarmed"
	return "melee" if str(WeaponData.get_info(weapon).get("group", "")) == "GROUP_MELEE" else "armed"

## Fight (true) or flee for the model against a player holding `weapon` (its bravery's threat weights).
func decide_fight(model: String, weapon: String) -> bool:
	var mi := model_info(model)
	var b: Dictionary = (doc().get("bravery", {}) as Dictionary).get(str(mi.get("bravery", "")), {})
	if b.is_empty():
		return false
	var w: Dictionary = (b.get("threat", {}) as Dictionary).get(threat_kind(weapon), {})
	var f := float(w.get("fight", 0.0))
	var fl := float(w.get("flee", 0.0))
	if f + fl <= 0.0:
		return false
	return rng.randf() * (f + fl) < f

## The weapons a loadout gives (a random item resolved).
func loadout_weapons(name: String) -> Array:
	var out: Array = []
	_items_rng((doc().get("loadouts", {}) as Dictionary).get(name, []), out, rng)
	return out

static func _items_rng(items: Array, out: Array, r: RandomNumberGenerator, equip: Array = []) -> void:
	for it in items:
		var d: Dictionary = it
		if d.has("random"):
			var x := r.randf()
			for c in d["random"]:
				if x <= float(c.get("chance", 1.0)):
					_items_rng(c.get("items", []), out, r, equip)
					break
		elif str(d.get("weapon", "")) != "":
			out.append(str(d["weapon"]))
			if "EquipThisWeapon" in d.get("flags", []):
				equip.append(str(d["weapon"]))

## The gun a ped model draws (combat round 10-27): its loadout's EquipThisWeapon item, else the loadout's first gun
## with an exported model; `fallback` when it has none (loadouts.meta through pedpersonality's DefaultWeaponLoadout).
static func equip_gun(model: String, r: RandomNumberGenerator, fallback := "") -> String:
	var ws: Array = []
	var eq: Array = []
	_items_rng((doc().get("loadouts", {}) as Dictionary).get(str(model_info(model).get("loadout", "")), []), ws, r, eq)
	for w in eq + ws:
		var info := WeaponData.get_info(str(w))
		if "Gun" in info.get("flags", []) and info.has("glb"):
			return str(w)
	return fallback

## The model's combat info (combatbehaviour.meta through peds.ymt CombatInfo; DEFAULT when unknown).
static func combat_info(model: String) -> Dictionary:
	var cis: Dictionary = doc().get("combat_infos", {})
	return cis.get(str(model_info(model).get("combat_info", "DEFAULT")), cis.get("DEFAULT", {}))

func _player_weapons() -> PlayerWeapons:
	return get_tree().get_first_node_in_group("qc_player_weapons") as PlayerWeapons if is_inside_tree() else null

## tests: the player's weapon without a PlayerWeapons ("" = the real one)
var player_weapon_override := ""

func _player_weapon() -> String:
	if player_weapon_override != "":
		return player_weapon_override
	var pw := _player_weapons()
	return pw.held.weapon_name if pw != null and pw.held != null else WeaponData.UNARMED

func is_fighting(p: Node) -> bool:
	return fighters.has(p) and int(fighters[p]["mode"]) <= Mode.GUN

func is_writhing(p: Node) -> bool:
	return fighters.has(p) and int(fighters[p]["mode"]) >= Mode.WRITHE

## PedReactions' threat response: true when the ped takes up the fight (it is then driven here).
## Combat round 10-27: a ped already fleeing (PedReactions' flight) runs on rather than rolling the fight again at the
## next threat (INFERRED: the game's flee keeps running; before, a fleeing hillbilly turned to fight at the next shot).
func threat(p: AmbientPed) -> bool:
	if is_fighting(p) or is_writhing(p):
		return true
	if PedReactions.exists():
		var a: Dictionary = PedReactions.of(self).active.get(p, {})
		if not a.is_empty() and int(a["task"]) == PedReactions.Task.FLEE:
			return false
	if bool(p.get_meta("qc_fights", false)) or decide_fight(p.model, _player_weapon()):
		engage(p)
		return true
	stats["flees"] += 1
	return false

## pedpersonality FleeDuringCombat (combat round 10-27): a fighter whose buddy (a ped of a group it likes or
## respects, relationships.dat) is killed while the player holds a gun (the "scary weapon": INFERRED) gives up the
## fight and flees with its bravery's ChancesWhenBuddyKilledWithScaryWeapon (the hillbillies' and gangs' 0.5).
func buddy_killed(p: AmbientPed, source: Vector3) -> void:
	var b: Dictionary = (doc().get("bravery", {}) as Dictionary).get(str(model_info(p.model).get("bravery", "")), {})
	var fd: Dictionary = b.get("flee_during_combat", {})
	if not bool(fd.get("enabled", false)) or threat_kind(_player_weapon()) != "armed" or not is_fighting(p):
		return
	# (one the ragdoll has loses heart too, and flees once it is up: PedReactions._start leaves it with RagdollPool.then)
	if rng.randf() >= float(fd.get("buddy_killed_scary", 0.0)):
		return
	var f: Dictionary = fighters.get(p, {})
	if is_instance_valid(f.get("gun")) and f["gun"] is Node3D:
		(f["gun"] as Node3D).get_parent().queue_free()
	fighters.erase(p)
	p.set_meta("qc_fights", false)
	stats["flees"] += 1
	if PedReactions.exists():
		PedReactions.of(self)._start(p, PedReactions.Task.FLEE, source)

## The 11-06 playtest (a civilian who started a fist fight kept punching after the player opened fire): a fighter
## without a gun facing the player's gun (a shot heard, a bullet past it, the gun aimed at it, a gunshot wound) takes
## the armed threat as the game does. Its combat info (combatbehaviour.meta) lacks BF_CanFightArmedPedsWhenNotArmed
## (the COP, SWAT and ARMY infos and the attack animals have it: the flag public scripts set with
## SET_PED_COMBAT_ATTRIBUTES CA_CAN_FIGHT_ARMED_PEDS_WHEN_NOT_ARMED), so its bravery's ThreatResponseArmed weights
## (pedpersonality.ymt: the civilians' Fight 0 : Flee 1) are rolled once for this fight: a flee breaks it off and it runs
## from the shooter. True when it fled. QC_OLD_MELEE_STAYS=1: the fighter ignores the gun, as before.
const ARMED_FLAG := "BF_CanFightArmedPedsWhenNotArmed"
func armed_threat(p: AmbientPed, source: Vector3) -> bool:
	if OS.get_environment("QC_OLD_MELEE_STAYS") == "1":
		return false
	var f: Dictionary = fighters.get(p, {})
	if f.is_empty() or int(f["mode"]) != Mode.MELEE or bool(f.get("armed_rolled", false)):
		return false
	if threat_kind(_player_weapon()) != "armed":
		return false
	if ARMED_FLAG in str(combat_info(p.model).get("BehaviourFlags", "")).split(" "):
		return false
	f["armed_rolled"] = true
	if decide_fight(p.model, _player_weapon()):
		return false
	fighters.erase(p)
	p.set_meta("qc_fights", false)
	stats["flees"] += 1
	if PedReactions.exists():
		PedReactions.of(self)._start(p, PedReactions.Task.FLEE, source)
	return true

func engage(p: AmbientPed) -> void:
	var mi := model_info(p.model)
	var ws := loadout_weapons(str(mi.get("loadout", "")))
	var gun := ""
	var blade := ""
	for w in ws:
		var info := WeaponData.get_info(str(w))
		if "Gun" in info.get("flags", []) and info.has("glb") and gun == "":
			gun = str(w)
		elif str(info.get("group", "")) == "GROUP_MELEE" and blade == "":
			blade = str(w)
	var pop := p.get_parent() as PedPopulation
	if p.scenario_index >= 0 and pop != null:
		pop._scenario_used.erase(p.scenario_index)
		p.scenario_index = -1
	p.detach_prop()
	p.state = PedReactions.REACT
	p.set_meta("qc_fights", true)
	var f := {"mode": Mode.GUN if gun != "" else Mode.MELEE, "weapon": gun if gun != "" else (blade if blade != "" else WeaponData.UNARMED),
		"t": 0.0, "gap": rng.randf_range(0.3, 0.8), "gun": null}
	if gun != "":
		if HeldWeapon.gun_wait(str(WeaponData.get_info(gun)["glb"])):
			f["gun_due"] = Time.get_ticks_msec() + HeldWeapon.GUN_LATE_MS   # (12-24: in its hand once read, _arm_late)
		else:
			f["gun"] = arm(p, gun)
		# combat round 10-27: the gun is drawn first (the game's weapon swap: weaponanimations.meta WeaponSwapData
		# SWAP_DEFAULT, weapons@holster_1h unholster on the right arm only, SwapWeaponFilterHash RightArm_NoSpine_filter);
		# the model shows from the moment the hand is at the holster (draw_show_at)
		if CombatClips.has_clip(DRAW_DICT, DRAW_CLIP) and not two_handed_draw(gun):
			f["draw"] = 0.0
			if f["gun"] is Node3D:
				(f["gun"] as Node3D).visible = false
	fighters[p] = f
	stats["fights"] += 1

const DRAW_DICT := "weapons@holster_1h"
const DRAW_CLIP := "unholster"

## Two-handed guns are drawn with weapons@holster_2h (not exported: those guns come out at once).
static func two_handed_draw(weapon: String) -> bool:
	return str(WeaponData.get_info(weapon).get("group", "")) in ["GROUP_RIFLE", "GROUP_MG", "GROUP_SHOTGUN", "GROUP_SNIPER", "GROUP_HEAVY"]

## When the drawing hand reaches the holster (s into the unholster clip): the frame where PH_R_Hand is nearest the
## right thigh (the clip's grab; measured on the ped's skeleton, cached per skeleton bone count).
static var _show_at := {}
static func draw_show_at(skel: Skeleton3D) -> float:
	var key := skel.get_bone_count()
	if _show_at.has(key):
		return _show_at[key]
	var lib := CombatClips.library(DRAW_DICT)
	if not lib.has_animation(DRAW_CLIP) or skel.find_bone("SKEL_R_Thigh") < 0:
		return 0.0
	var a := lib.get_animation(DRAW_CLIP)
	var best := 0.0
	var bd := INF
	var t := 0.0
	while t <= a.length * 0.8:
		var h := CombatClips.bone_at(skel, a, "PH_R_Hand", t).origin
		var th := CombatClips.bone_at(skel, a, "SKEL_R_Thigh", t).origin
		if h.distance_to(th) < bd:
			bd = h.distance_to(th)
			best = t
		t += 1.0 / 30.0
	_show_at[key] = best
	return best

## The draw on the right arm over the ped's `lower` movement clip while it lasts; false once the gun is out.
func _draw_step(p: AmbientPed, f: Dictionary, lower: String, delta: float) -> bool:
	if not f.has("draw"):
		return false
	f["draw"] = float(f["draw"]) + delta
	var lib := CombatClips.library(DRAW_DICT)
	var length := lib.get_animation(DRAW_CLIP).length if lib.has_animation(DRAW_CLIP) else 0.0
	if f.get("gun") is Node3D and float(f["draw"]) >= draw_show_at(p.skeleton):
		(f["gun"] as Node3D).visible = true
	if float(f["draw"]) >= length:
		f.erase("draw")
		if f.get("gun") is Node3D:
			(f["gun"] as Node3D).visible = true
		return false
	CombatClips.play_layered(p, DRAW_DICT, DRAW_CLIP, lower, "SKEL_R_Clavicle", 0.15)
	return true

## (12-24) The gun of a fighter whose model was not in the cache (HeldWeapon.gun_wait): in the hand once it is read, no
## shot before. During the draw it stays hidden until the hand is at the holster (_draw_step).
func _arm_late(p: AmbientPed, f: Dictionary) -> void:
	if HeldWeapon.gun_wait(str(WeaponData.get_info(str(f["weapon"]))["glb"])) and Time.get_ticks_msec() < int(f["gun_due"]):
		f["gap"] = maxf(float(f["gap"]), 0.2)
		return
	f.erase("gun_due")
	f["gun"] = arm(p, str(f["weapon"]))
	if f["gun"] is Node3D and f.has("draw"):
		(f["gun"] as Node3D).visible = false

## The weapon's model in the ped's right hand (PH_R_Hand, the model's Gun_GripR on the bone: the officers' way).
static func arm(o: AmbientPed, weapon: String) -> Node3D:
	var info := WeaponData.get_info(weapon)
	if not info.has("glb") or o.skeleton == null or o.skeleton.find_bone("PH_R_Hand") < 0:
		return null
	var m := HeldWeapon.load_glb(info["glb"])
	if m == null:
		return null
	var ba := BoneAttachment3D.new()
	ba.bone_name = "PH_R_Hand"
	o.skeleton.add_child(ba)
	# the model's axes in the bone's frame (WeaponGrip.model_in_ph: combat round 4, a quarter turn about the barrel)
	m.basis = WeaponGrip.model_in_ph_for(info)
	m.position = -(m.basis * (WeaponData.bone(info, "Gun_GripR").get("pos", Vector3.ZERO) as Vector3))
	ba.add_child(m)
	return m

# -- blood and the struck part ------------------------------------------------------------------------------------

## The bloodfx body part nearest `at` on the ped's skeleton ("" when it has none); with `dir`, the part nearest
## the bullet's path through the body (THROUGH_M on from `at`): the capsule's entry point alone picked the thighs
## of a ped lying feet first.
const THROUGH_M := 0.6
static func body_part(ped: Node3D, at: Vector3, dir := Vector3.ZERO) -> String:
	var sk: Skeleton3D = ped.get("skeleton") if "skeleton" in ped else null
	if sk == null:
		return ""
	var best := ""
	var bd := INF
	# (round 3) while its ragdoll runs a person is where its bodies are: the skeleton read here has the animation's pose, standing
	# where it was hit first, and a head on the ground was a shin
	var rag: PedRagdoll = null
	if ShotTuning.on:
		rag = ped.get_node_or_null("PedRagdoll") as PedRagdoll
		if rag == null:
			rag = ped.get_node_or_null("ShotBody/PedRagdoll") as PedRagdoll   # (a mission character's: script_ped_body.gd)
		if rag != null and rag.sim == null:
			rag = null
	for part in PARTS:
		var a := sk.find_bone(str(PARTS[part][0]))
		if a < 0:
			continue
		var pa := _bone_at(sk, a, rag)
		var pb := pa
		var b := sk.find_bone(str(PARTS[part][1])) if str(PARTS[part][1]) != "" else -1
		if b >= 0:
			pb = _bone_at(sk, b, rag)
		elif part == "HEAD":
			pb = pa + (Vector3.UP if rag == null else rag.bone_up("SKEL_Head")) * 0.15
		var d: float
		if dir != Vector3.ZERO:
			var cp := Geometry3D.get_closest_points_between_segments(at, at + dir * THROUGH_M, pa, pb)
			d = (cp[0] as Vector3).distance_to(cp[1])
		else:
			d = Geometry3D.get_closest_point_to_segment(at, pa, pb).distance_to(at)
		if d < bd:
			bd = d
			best = part
	return best

static func _bone_at(sk: Skeleton3D, i: int, rag: PedRagdoll) -> Vector3:
	if rag != null:
		var x := rag.bone_point(i)
		if x != Vector3.INF:
			return x
	return sk.global_transform * sk.get_bone_global_pose(i).origin

static func is_limb(part: String) -> bool:
	return part in LEGS or part in ARMS

## Starts the blood effect for a hit on `part` by a weapon of `effect_group` (WEAPON_EFFECT_GROUP_*), at `at`
## along `dir`; the exit effect `exit_m` further on when the info has one. Returns the table id (0 none).
func blood(part: String, effect_group: String, at: Vector3, dir: Vector3, dead: bool) -> int:
	var b: Dictionary = doc().get("blood", {})
	if b.is_empty() or part == "":
		return 0
	var col := (b.get("groups", []) as Array).find(effect_group.trim_prefix("WEAPON_EFFECT_GROUP_"))
	var row: Array = (b.get("tables", {}) as Dictionary).get("DEAD" if dead else "ALIVE", {}).get(part, [])
	if col < 0 or col >= row.size():
		return 0
	var id := int(row[col])
	if id == 0:
		return 0
	var mgr := PtfxManager.of(self)
	var e: Dictionary = (b.get("entry", {}) as Dictionary).get(str(id), {})
	if e.get("fx") != null and rng.randf() < float(e.get("fx_prob", 1.0)):
		var h := mgr.start("core", str(e["fx"]), Transform3D(CombatHits._basis_y(-dir), at))
		mgr.set_evolution(h, "size", float(e.get("size_evo", 0.0)))
		stats["blood"] += 1
	var x: Dictionary = (b.get("exit", {}) as Dictionary).get(str(id), {})
	if x.get("fx") != null and rng.randf() < float(x.get("fx_prob", 1.0)):
		var h2 := mgr.start("core", str(x["fx"]), Transform3D(CombatHits._basis_y(dir), at + dir * CombatHits.PED_RADIUS * 2.0))
		mgr.set_evolution(h2, "size", float(x.get("size_evo", 0.0)))
	return id

# -- hit reactions --------------------------------------------------------------------------------------------------

## A ped hit and still alive (health `h` after the hit) on `part`: writhe, or carry on (PedReactions reacts).
## Returns true when the ped now writhes (the caller skips the usual reaction).
func survived(ped: Node3D, part: String, h: float) -> bool:
	if not ped is AmbientPed or not CombatClips.has_clip("combat@damage@writhe", "writhe_loop"):
		return false
	var p := ped as AmbientPed
	if is_writhing(p):
		return true
	if not (part in LEGS or h < WRITHE_BELOW):
		return false
	var pop := p.get_parent() as PedPopulation
	if p.scenario_index >= 0 and pop != null:
		pop._scenario_used.erase(p.scenario_index)
		p.scenario_index = -1
	p.detach_prop()
	# (round 3: one the ragdoll has stays its until the hand-back (RagdollPool.hand_back -> writhe_on). Before, REACT here gave
	# a falling body back to its flight, its beat, the population: it was moved, shot from the floor, had its capsule back)
	var held := ShotTuning.on and RagdollPool.holds(p)
	if not held:
		p.state = PedReactions.REACT
	if ShotTuning.on and PedReactions.exists():
		PedReactions.of(self).active.erase(p)   # (no flight any more: it got up and ran on, writhing)
	var f: Dictionary = fighters.get(p, {})
	if is_instance_valid(f.get("gun")) and f["gun"] is Node3D:
		(f["gun"] as Node3D).get_parent().queue_free()
	var v: String = ["variation_a", "variation_b", "variation_c", "variation_d"][rng.randi() % 4]
	# (Jolt round 2) a stagger's ragdoll still running: it loses its balance and, once down, blends into the writhe's
	# loop (PedRagdoll.fall_into); before, the standing to_writhe clip took the crouched body back up first
	var rag := p.get_node_or_null("PedRagdoll") as PedRagdoll
	if rag != null and rag.fall_into("combat@damage@writhe", "writhe_loop"):
		fighters[p] = {"mode": Mode.WRITHE, "t": 0.0, "phase": "loop"}
		p.set_meta("qc_prone", true)
		stats["writhes"] += 1
		return true
	stats["writhes"] += 1
	if held:
		fighters[p] = {"mode": Mode.WRITHE, "t": 0.0, "phase": "held", "to": v}   # (getting up just now: writhe_on)
		return true
	CombatClips.play(p, "combat@damage@injured_pistol@to_writhe", v, 0.1, true)
	fighters[p] = {"mode": Mode.WRITHE, "t": 0.0, "phase": "to"}
	return true

## (round 3) The ragdoll gives a writhing one back: it lies in the writhe's loop already (PedRagdoll.fall_into), or it goes down
## into it from its feet now.
func writhe_on(p: AmbientPed) -> void:
	var f: Dictionary = fighters.get(p, {})
	if str(f.get("phase", "")) == "held":
		CombatClips.play(p, "combat@damage@injured_pistol@to_writhe", str(f.get("to", "variation_a")), 0.1, true)
		f["phase"] = "to"
	elif not "writhe_loop" in p.clip:
		CombatClips.play(p, "combat@damage@writhe", "writhe_loop", 0.3)

## A writhing ped killed: the death-from-writhe clip, held at its end (instead of the plain fall).
func die_writhing(ped: Node3D) -> bool:
	if not is_writhing(ped):
		return false
	var p := ped as AmbientPed
	p.set_meta("qc_dead", true)
	var pop := p.get_parent() as PedPopulation
	if pop != null:
		pop.peds.erase(p)
	p.set_collider(false)
	# (Jolt round 2) still a ragdoll (falling into the writhe): it dies as one and lies where it falls
	var rag := p.get_node_or_null("PedRagdoll") as PedRagdoll
	if rag != null and rag.is_live() and not rag.dead and not PedRagdoll.old_hits():
		rag.die()
		fighters.erase(p)
		RagdollPool.of(p)._linger(p)
		return true
	CombatClips.play(p, "combat@death@from_writhe", ["death_a", "death_b", "death_c"][rng.randi() % 3], 0.15, true)
	fighters[p] = {"mode": Mode.DYING, "t": 0.0}
	return true

## Moves an injured ped (health below INJURED_BELOW, or shot in the leg and still up) with the injured clips; false when it
## is not injured.
static func injured_move(p: AmbientPed, run: bool) -> bool:
	if float(p.get_meta("qc_health", CombatHits.PED_HEALTH)) >= INJURED_BELOW and not p.has_meta("qc_leg_shot"):
		return false
	return CombatClips.play(p, "move_injured_generic", "run" if run else "walk", 0.2)

static func injured_speed(run: bool) -> float:
	var c: Dictionary = (doc().get("clips", {}) as Dictionary).get("move_injured_generic", {})
	return float((c.get("run" if run else "walk", {}) as Dictionary).get("mover_speed", 0.0))

# -- driving the fighters -------------------------------------------------------------------------------------------

func _process(delta: float) -> void:
	if fighters.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("ped_combat", Time.get_ticks_usec() - t0)

## FrameProbe section from `since` to now (stability round 14: the 12 s PedCombat frame had no named section).
static func _probe(section: String, since: int) -> void:
	FrameProbe.add(section, Time.get_ticks_usec() - since)

func _process_body(delta: float) -> void:
	var pw := _player_weapons()
	var target: Node3D = pw.player if pw != null else null
	_rank_melee(target)
	for p in fighters.keys():
		if not is_instance_valid(p):
			fighters.erase(p)
			continue
		var f: Dictionary = fighters[p]
		f["t"] = float(f["t"]) + delta
		match int(f["mode"]):
			Mode.WRITHE:
				_writhe(p, f, delta)
			Mode.DYING:
				_dying(p, f, delta)
			_:
				if p.get_meta("qc_dead", false) or p.gone:
					fighters.erase(p)
				elif target == null or p.global_position.distance_to(target.global_position) > LOSE_M \
						or (pw.health != null and pw.health.dead):
					if not ShotTuning.on or not RagdollPool.holds(p):
						_give_up(p)
				else:
					if f.has("gun_due"):
						_arm_late(p, f)
					_fight(p, f, target, pw, delta)

func _give_up(p: AmbientPed) -> void:
	fighters.erase(p)
	p.set_meta("qc_fights", false)
	p.state = AmbientPed.AWAY
	p.state_t = 5.1
	p.away_dir = -p.global_basis.z
	p.play("loco", "", "walk", 0.4)

## A fighter struck in melee: the hit reaction clip plays out before it carries on (writhing peds take none).
func stagger(p: AmbientPed, clip_set: String, clip: String) -> void:
	var f: Dictionary = fighters.get(p, {})
	if f.is_empty() or int(f["mode"]) > Mode.GUN or ShotTuning.on and RagdollPool.holds(p):
		return
	if CombatClips.play(p, clip_set, clip, 0.08, true):
		f["stun"] = p.clip_length()

## Melee attackers around the target (INFERRED, the game's melee queue: one ped strikes at a time, the others wait
## spaced out around the fight): the MELEE_ACTIVE nearest close to MELEE_REACH_M and strike, the rest hold at
## MELEE_WAIT_M; every fighter keeps FIGHTER_SEP_M from the others (the 10-20 21:05 video, 10:26-10:30: attackers
## standing inside each other).
const MELEE_ACTIVE := 1
const MELEE_WAIT_M := 2.6
const FIGHTER_SEP_M := 1.0
## standing fighters re-find the floor this often (s); moving ones every frame
const GROUND_EVERY_S := 0.25
var _melee_rank: Dictionary = {}   ## AmbientPed -> 0.. by distance to the target (melee fighters only)
var _fpos: Dictionary = {}         ## AmbientPed -> position this frame (all fighting peds)

func _rank_melee(target: Node3D) -> void:
	_melee_rank.clear()
	_fpos.clear()
	if target == null:
		return
	var tp := target.global_position
	var melee: Array = []
	for p in fighters:
		if not is_instance_valid(p) or int(fighters[p]["mode"]) > Mode.GUN:
			continue
		var at: Vector3 = (p as Node3D).global_position
		_fpos[p] = at
		if int(fighters[p]["mode"]) == Mode.MELEE:
			melee.append([Vector2(at.x - tp.x, at.z - tp.z).length(), p])
	melee.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	for i in melee.size():
		_melee_rank[melee[i][1]] = i

## The push away from the other fighters within FIGHTER_SEP_M (horizontal).
func _separation(p: AmbientPed) -> Vector3:
	var push := Vector3.ZERO
	var here: Vector3 = _fpos.get(p, p.global_position)
	for q in _fpos:
		if q == p:
			continue
		var r: Vector3 = here - (_fpos[q] as Vector3)
		r.y = 0.0
		var l := r.length()
		if l < FIGHTER_SEP_M:
			# exactly on top of each other: apart along the ids' order
			var dir := r / l if l > 0.001 else Vector3(1.0 if p.get_instance_id() > q.get_instance_id() else -1.0, 0.0, 0.0)
			push += dir * (FIGHTER_SEP_M - l)
	return push

## On the floor: the collision under the fighter, found from the target's floor height as well (a fighter sunk under
## the road comes back up); without one, the walk network's height as before.
func _ground(p: AmbientPed, target: Node3D, f: Dictionary, moved: bool, delta: float) -> void:
	f["ground_t"] = float(f.get("ground_t", 0.0)) - delta
	if not moved and float(f["ground_t"]) > 0.0:
		return
	f["ground_t"] = GROUND_EVERY_S
	var tg := Time.get_ticks_usec()
	if p.snap_to_ground(target.global_position.y):
		_probe("ped_combat.ground", tg)
		return
	var pop := p.get_parent() as PedPopulation
	if pop != null and moved:
		pop._snap_height(p)
	_probe("ped_combat.ground", tg)

func _fight(p: AmbientPed, f: Dictionary, target: Node3D, pw: PlayerWeapons, delta: float) -> void:
	if ShotTuning.on and RagdollPool.holds(p):
		return   # (shot reactions 12-24: its body is a ragdoll's until it is steady, RagdollPool.shot)
	if float(f.get("stun", 0.0)) > 0.0:
		f["stun"] = float(f["stun"]) - delta
		_ground(p, target, f, false, delta)
		return
	var to := target.global_position - p.global_position
	to.y = 0.0
	var d := to.length()
	var gun := int(f["mode"]) == Mode.GUN
	var want := MELEE_REACH_M
	var waiting := false
	if gun:
		var ci: Dictionary = (doc().get("combat_infos", {}) as Dictionary).get(str(model_info(p.model).get("combat_info", "DEFAULT")), {})
		want = float(RANGE_M.get(str(ci.get("AttackRanges", "CR_Medium")), 15.0))
	elif int(_melee_rank.get(p, 0)) >= MELEE_ACTIVE:
		want = MELEE_WAIT_M
		waiting = true
	if d > 0.05:
		p.rotation.y = lerp_angle(p.rotation.y, atan2(-to.x, -to.z), clampf(delta * 8.0, 0.0, 1.0))
	var sep := _separation(p)
	if d > want:
		var hurt := injured_move(p, true)
		var speed := injured_speed(true) if hurt else p.speed_of("loco:%s/run" % p.movement_dict)
		if not hurt and not (gun and _draw_step(p, f, "run", delta)):
			p.play("loco", "", "run", 0.2)
		# towards the target, steered off the other fighters (the body keeps facing the target)
		var dir := (to / maxf(d, 0.001)) + sep * 2.0
		dir.y = 0.0
		p.global_position += dir.normalized() * (speed if speed > 1.0 else 3.5) * minf(delta, 0.1)
		_ground(p, target, f, true, delta)
		f["arrived_running"] = true
		return
	# in place: step apart from the others (and a waiting ped back out to its ring) at a walk
	var step := sep
	if waiting and d < want - 0.5:
		step += -(to / maxf(d, 0.001)) * (want - d)
	step.y = 0.0
	var moved := step.length() > 0.05
	if moved:
		p.global_position += step.normalized() * minf(step.length() * 4.0, maxf(p.walk_speed, 1.2)) * minf(delta, 0.1)
		if not (p.clip.contains("melee") and p.player.is_playing()):
			p.play("loco", "", "walk", 0.25)
	_ground(p, target, f, moved, delta)
	f["gap"] = float(f["gap"]) - delta
	if gun and _draw_step(p, f, "walk" if moved else "idle", delta):
		f["gap"] = maxf(float(f["gap"]), 0.2)   # (the first shot once the gun is up)
	elif gun:
		var ta := Time.get_ticks_usec()
		_aim_and_fire(p, f, target, pw)
		_probe("ped_combat.gun", ta)
	elif waiting:
		if not moved:
			p.play("loco", "", "idle", 0.25)
		f["gap"] = maxf(float(f["gap"]), 0.3)   # its strike when its turn comes, not at once
	else:
		var tm := Time.get_ticks_usec()
		_melee(p, f, target, pw)
		_probe("ped_combat.melee", tm)

func _melee(p: AmbientPed, f: Dictionary, target: Node3D, pw: PlayerWeapons) -> void:
	var striking := p.clip.contains("melee") and p.player.is_playing() and p.player.current_animation_position < p.clip_length() - 0.05
	if not striking:
		p.play("loco", "", "idle", 0.25)
	if float(f["gap"]) > 0.0 or striking:
		return
	f["gap"] = rng.randf_range(MELEE_GAP_S.x, MELEE_GAP_S.y)
	var knife := str(f["weapon"]) == "WEAPON_KNIFE"
	var name := ("AR_running" if bool(f.get("arrived_running", false)) else "AR_forward_short") + ("_knife" if knife else "")
	f["arrived_running"] = false
	var r: Dictionary = (doc().get("strikes", {}) as Dictionary).get(name, {})
	if r.is_empty() or not CombatClips.play(p, str(r.get("ClipSet", "")), str(r.get("Anim", "")), float(r.get("AnimBlendInRate", 0.25)), true):
		return
	stats["strikes"] += 1
	var dmg: Dictionary = (CombatClips.doc().get("damages", {}) as Dictionary).get(str(r.get("DamageAndReaction", "")), {})
	var st: Array = model_info(p.model).get("attack_strength", [1.0, 1.0])
	var amount := rng.randf_range(float(dmg.get("min", 0.0)), float(dmg.get("max", 0.0))) * rng.randf_range(float(st[0]), float(st[1]))
	# the strike lands when it connects: the player still within reach (INFERRED: at the strike's start)
	if p.global_position.distance_to(target.global_position) <= MELEE_REACH_M + 0.4 and pw != null and pw.health != null:
		pw.health.damage(amount, p.global_position)
		stats["hits_on_player"] += 1
		WeaponAudio.play_melee(self, str(r.get("Sound", "")), Melee.MELEE_IMPACT_SLOT, target.global_position + Vector3.UP * 1.4)

func _aim_and_fire(p: AmbientPed, f: Dictionary, target: Node3D, pw: PlayerWeapons) -> void:
	var firing := "fire_" in p.clip and p.player.is_playing() and p.player.current_animation_position < p.clip_length() - 0.05
	var pitch := PoliceDispatch.aim_pitch_to(p, target.global_position)
	# combat round 10-27: the aim on the upper body over the stand (CombatClips.play_upper, as the officers): the aim
	# clips key no pelvis or legs, and played alone they left the legs in the bind pose
	var set_name := PoliceDispatch.officer_clips(str(f["weapon"]))
	if not firing and not CombatClips.play_upper(p, "aim", pitch, "idle", 0.25, false, set_name) 			and not CombatClips.play_pitched(p, set_name, "aim_med_loop", "aim_high_loop", "aim_low_loop", pitch):
		p.play("loco", "", "idle", 0.3)
	if float(f["gap"]) > 0.0:
		return
	var info := WeaponData.get_info(str(f["weapon"]))
	var ci: Dictionary = (doc().get("combat_infos", {}) as Dictionary).get(str(model_info(p.model).get("combat_info", "DEFAULT")), {})
	var rate := maxf(float(ci.get("WeaponShootRateModifier", 1.0)), 0.1)
	f["gap"] = float(info.get("time_between_shots", 0.4)) / rate * FIRE_K * rng.randf_range(0.8, 1.6)
	var gun: Node3D = f.get("gun")
	var mz: Vector3 = WeaponData.bone(info, "Gun_Muzzle").get("pos", Vector3.ZERO)
	var muzzle := gun.global_transform * mz if gun != null and is_instance_valid(gun) else p.global_position + Vector3.UP * 1.3
	var aim := target.global_position + Vector3.UP * PoliceDispatch.AIM_AT_M
	stats["shots"] += 1
	if not CombatClips.play_upper(p, "fire", pitch, "idle", 0.05, true, set_name):
		CombatClips.play_pitched(p, set_name, "fire_med", "fire_high", "fire_low", pitch, 0.05, true)
	var fx: Dictionary = info.get("fx", {})
	if str(fx.get("FlashFx", "")) != "":
		var at := WeaponData.fx_xform(gun.global_transform, info, "Gun_Muzzle") if gun != null and is_instance_valid(gun) 			else Transform3D(CombatHits._basis_y((aim - muzzle).normalized()), muzzle)
		HeldWeapon.start_fx(self, str(fx["FlashFx"]), at)
	WeaponAudio.play_fire(self, info, muzzle)
	if PedReactions.exists():
		PedReactions.of(self).shot(muzzle, (aim - muzzle).normalized(), aim, false, p, p)
	if rng.randf() < float(ci.get("WeaponAccuracy", 0.18)) and pw != null and pw.health != null:
		var q := PhysicsRayQueryParameters3D.create(muzzle, aim)
		q.exclude = [p.body.get_rid()] if p.body != null else []
		# glass round 11-03: on through shoot-through glass, panes shot out on the way (WorldGlass)
		var blk := WorldGlass.ray(p.get_world_3d().direct_space_state, q)
		var passed: Array = WorldGlass.last_passed
		if not passed.is_empty():
			WorldGlass.impact_fx(self, info, passed)
			WorldGlass.damage_passed(passed, CombatHits.damage_at(info, muzzle.distance_to(aim)), (aim - muzzle).normalized())
		if blk.is_empty() or blk["collider"] == target:
			stats["hits_on_player"] += 1
			pw.health.damage(CombatHits.damage_at(info, muzzle.distance_to(aim)), muzzle)
		else:
			WeaponAudio.play_impact(self, info, blk["position"])
	else:
		WeaponAudio.npc_miss(self, info, muzzle, aim)

func _writhe(p: AmbientPed, f: Dictionary, _delta: float) -> void:
	if p.get_meta("qc_dead", false):
		return
	if str(f.get("phase", "")) == "to" and (not p.player.is_playing() or p.player.current_animation_position >= p.clip_length() - 0.1):
		CombatClips.play(p, "combat@damage@writhe", "writhe_loop", 0.2)
		f["phase"] = "loop"
		p.set_meta("qc_prone", true)   # down on the ground: CombatHits traces its body lying
	if float(f["t"]) > WRITHE_BLEED_S:
		die_writhing(p)

func _dying(p: AmbientPed, f: Dictionary, delta: float) -> void:
	# out of the population: its animation is advanced here until the clip ends, then the ped stays as it lies
	if p.player.is_playing() and p.player.current_animation_position < p.clip_length() - 0.02:
		p.advance(delta)
		return
	fighters.erase(p)
	p.process_mode = Node.PROCESS_MODE_DISABLED
	var tw := get_tree().create_timer(LINGER_S)
	var wp: WeakRef = weakref(p)   # (a WeakRef, not the node: a lambda whose captured node was freed logs "Lambda capture at index 0 was freed" when it runs; 10-20 headset log)
	tw.timeout.connect(func() -> void:
		var q = wp.get_ref()
		if q != null:
			q.queue_free())
