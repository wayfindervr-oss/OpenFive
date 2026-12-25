extends RefCounted
## A death clip's own way over the ground (shot reactions round 2, 12-24). The game's dying clips (dam_ko@shot) carry
## root motion, a mover track, that CombatDeath did not play: the body fell on the spot. MEASURED against the real game
## (shot_react_real.gd's source, chest / rifle): over the first 0.6 s the falling body goes the clip's way to within 6 cm.
## So a death on open, level ground is this clip with its mover: the closest there is, and it costs no physics. A wall, a
## step or a slope in its way: the ragdoll (RagdollPool). QC_OLD_SHOT_REACT=1: the clips on the spot, as before.
##
## The curve: the mission export of the same dictionary (gamedata/anims, metadata mover_t / mover_pos / mover_rot) read
## through ClipDicts; without it the clip's total (mover_distance) eased over FALL_S.
const T := preload("res://scripts/physics/shot_tuning.gd")

static var _paths: Dictionary = {}

## The mover's way in the ped's frame (x, z) at 30 steps a second from the clip's start.
static func path(dict_name: String, clip: String, total: Vector3) -> PackedVector2Array:
	var key := "%s/%s" % [dict_name, clip]
	if _paths.has(key):
		return _paths[key]
	var out := PackedVector2Array()
	var a := ClipDicts.animation_streamed(dict_name, clip) if FrameProbe.installed else ClipDicts.animation(dict_name, clip)
	if a != null and a.has_meta("mover_t"):
		var x0 := ClipDicts.mover(dict_name, clip, 0.0)
		var inv := x0.basis.inverse()
		for i in int(a.length * 30.0) + 2:
			var d := inv * (ClipDicts.mover(dict_name, clip, i / 30.0).origin - x0.origin)
			out.append(Vector2(d.x, d.z))
	elif total != Vector3.ZERO:
		for i in int(T.CLIP_FALL_S * 30.0) + 2:
			var u := clampf(i / 30.0 / T.CLIP_FALL_S, 0.0, 1.0)
			out.append(Vector2(total.x, total.z) * (u * (2.0 - u)))
	if a != null or not ClipDicts.has_clip(dict_name, clip):
		_paths[key] = out   # (else the file is still coming in: the eased way this once)
	return out

static func at(p: PackedVector2Array, t: float) -> Vector2:
	if p.is_empty():
		return Vector2.ZERO
	var f := clampf(t * 30.0, 0.0, p.size() - 1.0)
	var i := int(f)
	return p[i].lerp(p[mini(i + 1, p.size() - 1)], f - i)

## Requests the curves on the loader threads (with the clips: CombatClips.WARM).
const CLIPS := ["ko_shot_torso_f", "ko_shot_torso_b", "ko_shot_torso_l", "ko_shot_torso_r",
	"ko_shotbig_torso_f", "ko_shotbig_torso_b", "ko_shotbig_torso_l", "ko_shotbig_torso_r"]
static func warm(clips: Array = CLIPS) -> void:
	if FrameProbe.installed:
		for c: String in clips:
			ClipDicts.animation_streamed("dam_ko@shot", c)

## The ground's rise (m a metre along `way`, world, flat) when it is free and even for `far` m: nothing at shin or hip height,
## no step (CLIP_EVEN_M off the line), no steeper than CLIP_SLOPE. NAN: something for the ragdoll.
static func free_way(ped: Node3D, way: Vector3, far: float) -> float:
	var space := ped.get_world_3d().direct_space_state
	var o := ped.global_position
	var q := PhysicsRayQueryParameters3D.create(o, o, 1)
	var b: Variant = ped.get("body")
	if b is CollisionObject3D:
		q.exclude = [(b as CollisionObject3D).get_rid()]
	var ys := PackedFloat32Array()
	const AT := [0.0, 0.35, 0.7, 1.0]
	for k: float in AT:
		var p := o + way * (far * k)
		q.from = p + Vector3.UP * 0.9
		q.to = p - Vector3.UP * 0.9
		var hit := space.intersect_ray(q)
		if hit.is_empty():
			return NAN
		ys.append((hit["position"] as Vector3).y)
	var rise := (ys[3] - ys[0]) / far
	if absf(rise) > T.CLIP_SLOPE or absf(ys[0] - o.y) > 0.25:
		return NAN
	for i in 4:
		if absf(ys[i] - (ys[0] + rise * far * float(AT[i]))) > T.CLIP_EVEN_M:
			return NAN
	for h: float in [0.35, 1.0]:
		q.from = o + Vector3.UP * h
		q.to = q.from + (way + Vector3.UP * rise) * far
		if not space.intersect_ray(q).is_empty():
			return NAN
	return rise
