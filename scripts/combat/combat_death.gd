class_name CombatDeath
extends RefCounted
## A ped's death. The game's animated deaths (CTaskDyingDead's clips when no NaturalMotion behaviour runs; the
## game's Euphoria ragdoll is proprietary and not reproduced): dam_ko@shot by the struck part and the weapon's size
## (ko_shot_head, ko_shot_leg, ko_shot_torso_f/b/l/r; the *shotbig* set for shotguns, snipers and heavy weapons),
## the ko_back / front / left / right falls for explosions; among a part's clips, the one whose fall (its head's
## travel over the clip, measured on the ped's own skeleton) runs most along the hit's direction, so a body crumples
## away from the shot. The clip plays to its end and the body keeps its last frame; it is removed after LINGER s.
## Before (round 1): the whole ped pivoted stiffly about its feet (the "cardboard cutout" of the 10-14 headset run);
## that stays the fallback for peds without the clips.
## The ped stops (AI and population care off) and its animation is driven here (DeathDriver).

const PedMoney := preload("res://scripts/money/ped_money.gd")
const FALL_TIME := 0.75
## INFERRED (the game's blast impulses are its code's): a ragdolled blast victim's speed away from the blast, up
## (m/s), and its tumble (rad/s)
const EXPLOSION_THROW := Vector3(7.0, 4.0, 4.0)
const LINGER := 30.0
const KO := "dam_ko@shot"
const KO_FALL := "dam_ko"
## the effect groups of weapons whose hits use the game's "shotbig" set (INFERRED: the set's name)
const BIG_GROUPS := ["WEAPON_EFFECT_GROUP_SHOTGUN", "WEAPON_EFFECT_GROUP_RIFLE_SNIPER", "WEAPON_EFFECT_GROUP_HEAVY_MG",
	"WEAPON_EFFECT_GROUP_ROCKET"]

## part: PedCombat.body_part ("HEAD", "THIGH_LEFT" ...; "" unknown); group: the weapon's EffectGroup; explosion: a
## blast (the fall set).
static func kill(ped: Node3D, shot_dir: Vector3, part := "", group := "", explosion := false) -> void:
	if ped.get_meta("qc_dead", false):
		return
	ped.set_meta("qc_dead", true)
	# money round 10-27: the ped's cash beside the body (PICKUP_MONEY_VARIABLE; scripts/money/ped_money.gd)
	PedMoney.on_death(ped)
	if ped.has_meta("qc_on_kill"):  # a mission ped (ScriptCombat): the script owns its body and its death
		(ped.get_meta("qc_on_kill") as Callable).call(shot_dir)
		return
	var pop := ped.get_parent()
	if pop is PedPopulation:
		(pop as PedPopulation).peds.erase(ped)
	if ped.has_method("set_collider"):
		ped.call("set_collider", false)
	var dir := Vector3(shot_dir.x, 0.0, shot_dir.z)
	if dir.length_squared() < 1e-6:
		dir = ped.global_basis.z
	dir = dir.normalized()
	# animals round 10-27: an animal dies with its own move set's dying clip (AmbientAnimals: the human dam_ko clips and
	# ragdolls are the people's skeleton's)
	if AmbientAnimals.of_ped(ped) and AmbientAnimals.instance != null:
		AmbientAnimals.instance.die(ped as AmbientPed, dir)
		return
	# world physics round: a blast throws a near ped as a passive ragdoll (scripts/physics/ragdoll_pool.gd);
	# beyond its range, or with no ragdoll data, the fall clips below
	if explosion and ped is AmbientPed and RagdollPool.wants(ped):
		var p := ped as AmbientPed
		var v := dir * EXPLOSION_THROW.x + Vector3.UP * EXPLOSION_THROW.y
		if RagdollPool.of(ped).start_dead(p, Vector3.ZERO, v, p.global_position + Vector3.UP, p.global_position.y + 3.0,
				Vector3.UP.cross(dir) * EXPLOSION_THROW.z):
			return
	ped.process_mode = Node.PROCESS_MODE_DISABLED
	if ped is AmbientPed and _play_death(ped as AmbientPed, dir, part, group, explosion):
		return
	_pivot_fall(ped, dir)

static func candidates(part: String, group: String, explosion: bool) -> Array:
	if explosion:
		var out: Array = []
		for s in ["back", "front", "left", "right"]:
			for i in range(1, 5):
				out.append([KO, "ko_%s_%02d" % [s, i]])
		return out
	if part == "HEAD" or part == "NECK":
		return [[KO, "ko_shot_head"]]
	if "THIGH" in part or "CALF" in part or "FOOT" in part or "SHIN" in part or "KNEE" in part:
		return [[KO, "ko_shot_leg"]]
	var set_ := "ko_shotbig_torso_" if group in BIG_GROUPS else "ko_shot_torso_"
	var out2: Array = []
	for s in ["f", "b", "l", "r"]:
		out2.append([KO, set_ + s])
	return out2

static func _play_death(p: AmbientPed, dir: Vector3, part: String, group: String, explosion: bool) -> bool:
	var best: Array = []
	var bd := -INF
	for c in candidates(part, group, explosion):
		if not CombatClips.has_clip(str(c[0]), str(c[1])):
			continue
		var fall := fall_dir(p.skeleton, str(c[0]), str(c[1]))
		var w := p.skeleton.global_basis * fall
		w.y = 0.0
		var score := w.normalized().dot(dir) if w.length_squared() > 1e-6 else -1.0
		if score > bd:
			bd = score
			best = c
	if best.is_empty() or not CombatClips.play(p, str(best[0]), str(best[1]), 0.1, true):
		return false
	var drv := DeathDriver.new()
	drv.name = "DeathDriver"
	drv.ped = p
	drv.left = p.clip_length()
	drv.process_mode = Node.PROCESS_MODE_ALWAYS
	p.add_child(drv)
	if OS.get_environment("QC_DBG") == "1":
		print("[death] %s %s/%s part %s fall score %.2f" % [p.name, best[0], best[1], part, bd])
	return true

## A clip's fall: its head's travel from the first frame to the last (skeleton space, horizontal).
static var _falls: Dictionary = {}
static func fall_dir(skel: Skeleton3D, dict_name: String, clip: String) -> Vector3:
	var key := "%s/%s" % [dict_name, clip]
	if _falls.has(key):
		return _falls[key]
	var a: Animation = CombatClips.library(dict_name).get_animation(clip)
	var h0 := CombatClips.bone_at(skel, a, "SKEL_Head", 0.0).origin
	var h1 := CombatClips.bone_at(skel, a, "SKEL_Head", a.length).origin
	var d := h1 - h0
	d.y = 0.0
	_falls[key] = d
	return d

static func _pivot_fall(ped: Node3D, away: Vector3) -> void:
	# fall away from the shooter: rotate about the horizontal axis perpendicular to the shot
	var axis := Vector3.UP.cross(away).normalized()
	var start := ped.global_transform
	var tw := ped.create_tween()
	tw.set_process_mode(Tween.TWEEN_PROCESS_IDLE)
	tw.bind_node(ped.get_tree().current_scene if ped.get_tree().current_scene else ped)
	# (a WeakRef, not the ped: the tween outlives a ped freed by its population, and a lambda whose captured node
	# was freed logs "Lambda capture at index 0 was freed" on every call: every frame of the fall; 10-20 headset log)
	var wped: WeakRef = weakref(ped)
	tw.tween_method(func(k: float) -> void:
		var q = wped.get_ref()
		if q != null:
			var a := (PI * 0.5) * k * k
			(q as Node3D).global_transform = Transform3D(Basis(axis, a) * start.basis, start.origin + Vector3(0, 0.12 * sin(k * PI), 0)),
		0.0, 1.0, FALL_TIME)
	tw.tween_interval(LINGER)
	tw.tween_callback(func() -> void:
		var q = wped.get_ref()
		if q != null:
			(q as Node).queue_free())

## Advances a dead ped's death clip to its end (the ped's own processing is off), then removes it after LINGER.
class DeathDriver extends Node:
	var ped: AmbientPed
	var left := 1.0
	var t := 0.0
	func _process(delta: float) -> void:
		if not is_instance_valid(ped):
			queue_free()
			return
		t += delta
		if left > 0.0:
			var step := minf(delta, left)
			left -= step
			ped.advance(step)
		elif t > LINGER:
			ped.queue_free()
