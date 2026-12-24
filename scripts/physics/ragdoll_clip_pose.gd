class_name RagdollClipPose
extends RefCounted
## A clip's pose sampled without the AnimationPlayer (the active ragdoll's targets, the get-up's first frame):
## the local transforms of a set of bones and their skeleton-space globals at time t, the animation's tracks over
## the skeleton's rest. The track indices are found once per (animation, skeleton) and cached.

var skel: Skeleton3D
var anim: Animation
var bones: PackedInt32Array          ## the bones asked for
var _chain: PackedInt32Array         ## those bones and every ancestor, parents first
var _rot_track: Dictionary = {}      ## bone -> rotation track
var _pos_track: Dictionary = {}      ## bone -> position track
var _local: Dictionary = {}          ## bone -> Transform3D (last sample)
var _global: Dictionary = {}         ## bone -> Transform3D (skeleton space, last sample)

static func make(p_skel: Skeleton3D, p_anim: Animation, p_bones: PackedInt32Array) -> RagdollClipPose:
	var c := RagdollClipPose.new()
	c.skel = p_skel
	c.anim = p_anim
	c.bones = p_bones
	var need := {}
	for b in p_bones:
		var q := b
		while q >= 0 and not need.has(q):
			need[q] = true
			q = p_skel.get_bone_parent(q)
	var order: Array = need.keys()
	order.sort()   # (a skeleton's parents come before their children)
	c._chain = PackedInt32Array(order)
	if p_anim != null:
		for ti in p_anim.get_track_count():
			var bi := p_skel.find_bone(str(p_anim.track_get_path(ti).get_concatenated_subnames()))
			if bi < 0 or not need.has(bi):
				continue
			match p_anim.track_get_type(ti):
				Animation.TYPE_ROTATION_3D:
					c._rot_track[bi] = ti
				Animation.TYPE_POSITION_3D:
					c._pos_track[bi] = ti
	return c

## Samples the clip at t (clamped to its length).
func sample(t: float) -> void:
	var tt := clampf(t, 0.0, anim.length if anim != null else 0.0)
	for b in _chain:
		var x := skel.get_bone_rest(b)
		if anim != null:
			if _rot_track.has(b):
				x.basis = Basis(anim.rotation_track_interpolate(int(_rot_track[b]), tt))
			if _pos_track.has(b):
				x.origin = anim.position_track_interpolate(int(_pos_track[b]), tt)
		_local[b] = x
		var p := skel.get_bone_parent(b)
		_global[b] = (_global[p] as Transform3D) * x if p >= 0 and _global.has(p) else x

func local_of(b: int) -> Transform3D:
	return _local.get(b, skel.get_bone_rest(b))

func global_of(b: int) -> Transform3D:
	return _global.get(b, skel.get_bone_global_rest(b))
