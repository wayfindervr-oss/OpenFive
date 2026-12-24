extends RefCounted
## A clip's pose of single bones without playing it: the bone's skeleton-space transform at time t, composed from
## the clip's own tracks (rest position / rotation for the parts it does not animate), as an AnimationPlayer would
## pose the same skeleton. For sampling a clip once (VrWheelGrip's steering tables) without an AnimationPlayer, a
## mixer pass or a skeleton update. (No class_name: preloaded where used.)

var anim: Animation
var skel: Skeleton3D
var _tracks := {}   ## bone -> [position track, rotation track] (-1: none)
var _memo := {}     ## bone -> Transform3D at _t
var _t := -1.0

func _init(a: Animation, s: Skeleton3D) -> void:
	anim = a
	skel = s

func _track(bone: int) -> Array:
	if not _tracks.has(bone):
		var path := NodePath("Skeleton3D:" + skel.get_bone_name(bone))
		_tracks[bone] = [anim.find_track(path, Animation.TYPE_POSITION_3D), anim.find_track(path, Animation.TYPE_ROTATION_3D)]
	return _tracks[bone]

## The bone's local transform at time t (the clip's tracks over its rest).
func local(bone: int, t: float) -> Transform3D:
	var rest := skel.get_bone_rest(bone)
	var tr := _track(bone)
	var pos := rest.origin
	var rot := rest.basis.get_rotation_quaternion()
	if int(tr[0]) >= 0:
		pos = anim.position_track_interpolate(int(tr[0]), t)
	if int(tr[1]) >= 0:
		rot = anim.rotation_track_interpolate(int(tr[1]), t)
	return Transform3D(Basis(rot.normalized()).scaled(rest.basis.get_scale()), pos)

## The bone's skeleton-space transform at time t.
func global(bone: int, t: float) -> Transform3D:
	if t != _t:
		_t = t
		_memo.clear()
	if _memo.has(bone):
		return _memo[bone]
	var l := local(bone, t)
	var p := skel.get_bone_parent(bone)
	var g := l if p < 0 else global(p, t) * l
	_memo[bone] = g
	return g

## The bone's local rotation at time t.
func rotation(bone: int, t: float) -> Quaternion:
	var tr := _track(bone)
	if int(tr[1]) >= 0:
		return anim.rotation_track_interpolate(int(tr[1]), t).normalized()
	return skel.get_bone_rest(bone).basis.get_rotation_quaternion()

func animates(bone: int) -> bool:
	var tr := _track(bone)
	return int(tr[0]) >= 0 or int(tr[1]) >= 0
