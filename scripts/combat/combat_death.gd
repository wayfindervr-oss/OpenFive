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

const Motion := preload("res://scripts/combat/death_motion.gd")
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
## at: the bullet's hit point (CombatHits), INF for none (Jolt trial 12-08: a near ped shot dead falls as a ragdoll
## tracking the chosen dam_ko clip, RagdollPool.shot_death; one whose ragdoll already runs dies in it).
static func kill(ped: Node3D, shot_dir: Vector3, part := "", group := "", explosion := false, at := Vector3.INF, info := {}) -> void:
	if ped.get_meta("qc_dead", false):
		return
	ped.set_meta("qc_dead", true)
	# (round 3) one that waits for its ragdoll and dies of something without a point of impact: this death has it, whole
	if ShotTuning.on and at == Vector3.INF and RagdollPool.waits(ped):
		RagdollPool.forget(ped)
	# money round 10-27: the ped's cash beside the body (PICKUP_MONEY_VARIABLE; scripts/money/ped_money.gd)
	PedMoney.on_death(ped)
	if ped.has_meta("qc_on_kill"):  # a mission ped (ScriptCombat): the script owns its body and its death
		# (shot reactions for missions 12-24: the round itself, for the way its body falls: ScriptCombat._on_kill)
		if not explosion and at != Vector3.INF:
			ped.set_meta("qc_shot", [shot_dir, at, part, info, at - shot_dir.normalized() * 5.0])
		(ped.get_meta("qc_on_kill") as Callable).call(shot_dir)
		if ped.has_meta("qc_shot"):
			ped.remove_meta("qc_shot")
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
	# round 2: on level, open ground the game's own dying clip with its root motion (death_motion.gd), at any distance
	if ShotTuning.on and not explosion and ped is AmbientPed and _clip_death(ped as AmbientPed, dir, part, group, info):
		return
	# shot reactions 12-24: a near person dies on its feet and falls as its body does (ShotReact), whatever ran before
	if not explosion and at != Vector3.INF and RagdollPool.can_shot(ped) \
			and RagdollPool.of(ped).shot(ped as AmbientPed, shot_dir, at, part, info, true, at - shot_dir.normalized() * 5.0):
		return
	# Jolt trial 12-08 (QC_OLD_RAGDOLL_HITS=1: before): a ped whose ragdoll runs (a stagger, a knock) dies in it; a
	# blast adds its throw. Before, the death clip started under the running simulation (the bodies kept the pose; a
	# stagger then recovered, its clip played on the dead ped and it was left standing).
	if ped is AmbientPed and not PedRagdoll.old_hits():
		var live := ped.get_node_or_null("PedRagdoll") as PedRagdoll
		if live != null and live.is_live():
			ped.process_mode = Node.PROCESS_MODE_INHERIT
			live.die()
			if explosion:
				if live.brain != null:
					live.brain.collapse()
				live.push_at(ped.global_position + Vector3.UP, dir * EXPLOSION_THROW.x + Vector3.UP * EXPLOSION_THROW.y, 3.0)
			elif at != Vector3.INF:
				live.push_at(at, dir * RagdollPool.SHOT_PUSH, RagdollPool.SHOT_RADIAL)
			RagdollPool.of(ped)._linger(ped as AmbientPed)
			return
		if live != null:
			# (blending back to its clip, or handed back already: the death takes over from here)
			if live.mode == PedRagdoll.Mode.GETUP:
				live._hand_back()
			ped.remove_child(live)
			live.queue_free()
		if not ShotTuning.on and not explosion and at != Vector3.INF and RagdollPool.wants(ped):
			var pick := death_clip(ped as AmbientPed, dir, part, group, false)
			if RagdollPool.of(ped).shot_death(ped as AmbientPed, dir, at, str(pick[0]) if pick.size() > 1 else "",
					str(pick[1]) if pick.size() > 1 else ""):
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

## The death clip for the hit: among the part's candidates, the one whose fall runs most along `dir`; [dict, clip,
## score] or [].
static func death_clip(p: AmbientPed, dir: Vector3, part: String, group: String, explosion: bool) -> Array:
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
			best = [c[0], c[1], score]
	return best

## (round 2) A shot person's death as the clip moving along its own way: false when a ragdoll is the closer thing (the
## parts and paces in ShotTuning.CLIP_DEATH, one already running, a wall, a step or a slope in its way).
static func _clip_death(p: AmbientPed, dir: Vector3, part: String, group: String, info: Dictionary) -> bool:
	if p.has_node("PedRagdoll") or p.state in [AmbientPed.DRIVER, PedImpacts.KNOCKED, PedImpacts.DODGE] or p.has_meta("qc_prone") \
			or p.has_node("DeathDriver"):
		return false
	var up: Node = p.get_parent()
	while up != null:
		if up is GtaVehicle:
			return false
		up = up.get_parent()
	var v := RagdollPool.own_velocity(p)
	var near := RagdollPool.can_shot(p)
	if near and not ShotTuning.clip_death(part, v.length()):
		return false
	# (running: over it goes the way it ran, whatever hit it; the game's runners do)
	var way := v.normalized() if v.length() > ShotTuning.CLIP_RUN_V else dir
	var best := death_clip(p, way, part, group, false)
	if best.is_empty():
		return false
	var a := CombatClips.library(str(best[0])).get_animation(str(best[1]))
	var total: Vector3 = a.get_meta("mover_distance") if a.has_meta("mover_distance") else Vector3.ZERO
	var own := p.global_basis * (Vector3(total.x, 0, total.z) + p.skeleton.basis * fall_dir(p.skeleton, str(best[0]), str(best[1])))
	own.y = 0.0
	var big := "shotbig" in str(best[1])
	var extra := randf_range(0.7, 1.3) * (ShotTuning.CLIP_EXTRA_BIG_M if big else ShotTuning.CLIP_EXTRA_M)
	var runs := v.length() > ShotTuning.CLIP_RUN_V
	var far := (v.length() * ShotTuning.CLIP_RUN_M if runs else own.length()) + extra + 0.4
	var rise := Motion.free_way(p, way, far)
	if is_nan(rise):
		if near:
			return false
		rise = 0.0   # (out of the ragdolls' range: the clip all the same)
	p.process_mode = Node.PROCESS_MODE_DISABLED
	if not CombatClips.play(p, str(best[0]), str(best[1]), 0.05, true):
		return false
	p.detach_prop()
	var drv := DeathDriver.new()
	drv.name = "DeathDriver"
	drv.ped = p
	drv.left = p.clip_length()
	drv.process_mode = Node.PROCESS_MODE_ALWAYS
	drv.way = Motion.path(str(best[0]), str(best[1]), total)
	drv.from = p.global_transform
	if runs:
		drv.v0 = v * randf_range(0.85, 1.15)
		drv.rate = ShotTuning.CLIP_RUN_RATE
	drv.dir = way
	drv.rise = rise
	drv.extra = extra
	if own.length() > 0.2:
		drv.turn = clampf(own.signed_angle_to(way, Vector3.UP), -ShotTuning.CLIP_TURN_MAX, ShotTuning.CLIP_TURN_MAX)
	p.add_child(drv)
	RagdollPool.of(p).corpses.append(weakref(p))
	if OS.get_environment("QC_DBG") == "1":
		print("[death] %s %s/%s part %s way %s" % [p.name, best[0], best[1], part, way])
	return true

static func _play_death(p: AmbientPed, dir: Vector3, part: String, group: String, explosion: bool) -> bool:
	var best := death_clip(p, dir, part, group, explosion)
	var bd: float = best[2] if not best.is_empty() else -INF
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
	# (round 2) the clip's way over the ground: its mover, the ped's own speed running out, the shot's line
	var way := PackedVector2Array()
	var from := Transform3D()
	var v0 := Vector3.ZERO   ## a runner's: it slides on along it, not the mover's way
	var rate := 1.0
	var dir := Vector3.ZERO
	var extra := 0.0
	var rise := 0.0          ## the ground's slope along `dir`: it follows it, and lies on it
	var turn := 0.0

	func place(at: float) -> Transform3D:
		var u := clampf(at / ShotTuning.CLIP_TURN_S, 0.0, 1.0)
		var o := from.origin
		if v0 != Vector3.ZERO:
			var s := minf(at, 2.0 * ShotTuning.CLIP_RUN_M)
			o += v0 * (s - s * s / (4.0 * ShotTuning.CLIP_RUN_M))
		else:
			var m := Motion.at(way, at)
			o += Basis(Vector3.UP, turn) * from.basis * Vector3(m.x, 0, m.y) + dir * (extra * smoothstep(0.35, ShotTuning.CLIP_FALL_S, at))
		var b := Basis(Vector3.UP, turn * u) * from.basis
		if rise != 0.0:
			o.y += (o - from.origin).dot(dir) * rise
			b = Basis(dir.cross(Vector3.UP).normalized(), atan(rise) * smoothstep(0.25, 0.6, at)) * b
		return Transform3D(b, o)

	## The way it goes just now (m/s).
	func velocity() -> Vector3:
		return (place(t + 0.02).origin - place(t).origin) / 0.02 if left > 0.0 and dir != Vector3.ZERO else Vector3.ZERO

	func _process(delta: float) -> void:
		if not is_instance_valid(ped):
			queue_free()
			return
		t += delta
		if left > 0.0 and dir != Vector3.ZERO:
			ped.global_transform = place(t)
		if left > 0.0:
			var step := minf(delta * rate, left)
			left -= step
			ped.advance(step)
		elif t > LINGER:
			ped.queue_free()
