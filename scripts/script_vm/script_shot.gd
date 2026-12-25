extends RefCounted
## Which mission characters react to a bullet with their body, and which stay on their clips (shot reactions for missions,
## 12-24). The reaction itself is the ambient people's (scripts/physics/shot_react.gd) through script_ped_body.gd.
## Loaded on use, as the combat classes are (ScriptCombat._cls): nothing here runs before the first shot.
##
## Who does, from what the scripts say (nativedb's public names) where this build's natives reach us:
##   never    in a vehicle, attached, climbing, frozen (FREEZE_ENTITY_POSITION), hidden, during a cutscene, an animal, with
##            no floor under it, SET_ENTITY_INVINCIBLE, SET_PED_CAN_RAGDOLL(FALSE), the config flag
##            DontActivateRagdollFromBulletImpact (107), a ragdoll blocking flag for bullets (RBF bit 0)
##   alive    not while the script has it in a synchronized scene or a clip task (their phase goes on), and only from the
##            player's own rounds: SET_PED_CAN_RAGDOLL's hash is not known in this build, so a companion the script
##            protects from its enemies' rounds could not be told from one it does not
##   killed   from a clip task too, and from a scene unless TASK_SYNCHRONIZED_SCENE blocks it (its ragdoll blocking flags'
##            bullet bit; DONT_INTERRUPT without ABORT_ON_DEATH)
## A death is the ambient people's (round 2): the dying clip with its root motion for torso and arms, at any distance, the
## ragdoll for head, neck, legs, runners and a wall or step in the way; living ones within RagdollPool's range.
## Everyone else, and whoever the pool has no room for: 0.1's clip (killed) or nothing (alive).
## QC_OLD_SHOT_REACT_SCRIPT=1: mission characters as in 0.1. QC_OLD_SHOT_REACT=1: that too.

const Body := preload("res://scripts/physics/script_ped_body.gd")
const PedGround := preload("res://scripts/script_vm/ped_ground.gd")
const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const CFG_NO_BULLET_RAGDOLL := 107    ## CPED_CONFIG_FLAG_DontActivateRagdollFromBulletImpact
const RBF_BULLET := 1                 ## 1 << RBF_BULLET_IMPACT
const SCENE_DONT_INTERRUPT := 4
const SCENE_ABORT_ON_DEATH := 2048
const NPC_PARTS := ["SPINE1", "SPINE2", "SPINE3"]   ## where a script ped's round lands (it has no trace: CHOSEN)
const NPC_BONES := {"SPINE1": "SKEL_Spine1", "SPINE2": "SKEL_Spine2", "SPINE3": "SKEL_Spine3"}

static var old := OS.get_environment("QC_OLD_SHOT_REACT_SCRIPT") == "1"
static var any_floor := false   ## (tests: a world with no collision, floors made for the bodies only)

static func on() -> bool:
	return not old and ShotTuning.on

static func allowed(host, h: int, st: Dictionary, kills: bool) -> bool:
	return on() and refusal(host, h, st, kills) == ""

## Why it stays on its clips ("": it does not).
static func refusal(host, h: int, st: Dictionary, kills: bool) -> String:
	if h == host.player_handle():
		return "the player"
	var p := host.entity(h) as ScriptPed
	if p == null or not p.built or not p.is_inside_tree() or not p.is_visible_in_tree():
		return "not drawn"
	if p.model_name.begins_with("a_c_"):
		return "an animal"
	for k in ["attach", "climb"]:
		if st.has(k):
			return k
	if int(st.get("vehicle", 0)) != 0:
		return "in a vehicle"
	if bool(st.get("frozen", false)):
		return "frozen"
	if bool(st.get("invincible", false)):
		return "invincible"
	if int(st.get("combat_settings", {}).get("SET_PED_CAN_RAGDOLL", 1)) == 0 or int(st.get("ragdoll_block", 0)) & RBF_BULLET != 0 \
			or bool(st.get("config_flags", {}).get(CFG_NO_BULLET_RAGDOLL, false)):
		return "its flags"
	if host.cutscene_runtime != null and host.cutscene_runtime.playing():
		return "a cutscene"
	var a: Array = st.get("anim", [])
	if not a.is_empty():
		if not kills:
			return "a clip or scene, alive"
		if a.size() >= 3 and int(a[2]) >= 0:
			var fl: Array = st.get("scene_flags", [0, 0])
			if int(fl[1]) & RBF_BULLET != 0 or int(fl[0]) & SCENE_DONT_INTERRUPT != 0 and int(fl[0]) & SCENE_ABORT_ON_DEATH == 0:
				return "its scene's flags"
	var cam := p.get_viewport().get_camera_3d()
	if not kills and cam != null and cam.global_position.distance_to(p.global_position) >= RagdollPool.NEAR_M:
		return "far"
	if not any_floor and PedGround.floor_y(p.get_world_3d().direct_space_state, p.global_position) == null:
		return "no floor"
	return ""

## The body takes the round `shot` [direction, point (world), PedCombat.body_part, weapon info, where it was fired from].
## The caller has asked allowed().
static func react(host, h: int, shot: Array, kills: bool) -> bool:
	var p := host.entity(h) as ScriptPed
	var b = Body.of(p)
	if b == null:
		if p.skeleton.find_bone("SKEL_ROOT") < 0:
			return false
		b = Body.make(p, host, h)
	var st: Dictionary = host.entity_state(h)
	return b.start(shot[0], shot[1], shot[2], shot[3], kills, shot[4], st.has("gun_node") or st.has("combat"))

## CombatHits: the player's bullet into a mission ped that lives.
static func wounded(p: ScriptPed, dir: Vector3, at: Vector3, part: String, info: Dictionary, source: Vector3) -> bool:
	if not on() or not p.has_meta("qc_on_kill"):
		return false
	var c := (p.get_meta("qc_on_kill") as Callable).get_object() as ScriptCombat
	if c == null:
		return false
	var h := int(p.get_meta("qc_script_ped", 0))
	return allowed(c.host, h, c.host.entity_state(h), false) and react(c.host, h, [dir, at, part, info, source], false)

## The round of ScriptCombat.damage (a script ped's shot is a chance, not a trace): from the shooter into the chest.
## [] when the weapon fires no bullets.
static func round_of(host, h: int, source: int, weapon: int) -> Array:
	var from: Node3D = host.entity(source)
	var p := host.entity(h) as ScriptPed
	var nm := ScriptCombat.weapon_name(weapon)
	if from == null or p == null or not p.built or nm == "":
		return []
	var info := WeaponData.get_info(nm)
	if str(info.get("damage_type", "")) != "BULLET":
		return []
	var part: String = NPC_PARTS[randi() % NPC_PARTS.size()]
	var i := p.skeleton.find_bone(NPC_BONES[part])
	var at := p.skeleton.global_transform * p.skeleton.get_bone_global_pose(i).origin if i >= 0 else p.global_position + Vector3.UP * 1.3
	var o: Vector3 = NativesWorld.gpos(from) + Vector3.UP * 1.4
	var dir := at - o
	if dir.length() < 0.05:
		return []
	dir = dir.normalized()
	return [dir, at - dir * 0.15, part, info, o]
