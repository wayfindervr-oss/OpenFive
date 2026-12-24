class_name PedLookAt
extends SkeletonModifier3D
## Head / neck / eye look-at for a PedAvatar, after its animation (and facial
## idle). Data:
##   * ped.json "ik_limits" (common.rpf data/pediksettings.meta,
##     STANDARD_PED_IK, widest level): neck +-20 deg, head +-45 deg on the turn
##     and nod axes (x / z of the bones' local frames; +-15 on the roll axis),
##   * ped.json "gaze": how the face answers the facial rig's eye-look control
##     (gta5/facial.gaze_rig: the head and teeth expressions run at +-0.5 on
##     yaw and pitch): eyeball, eyelid and eye-bag deltas, applied linearly, so
##     the lids follow the eyes exactly as the expressions make them; the
##     eyeballs turn 30 deg (pitch) / 33-40 deg (yaw) per unit of control.
## The look turn is split: eyes (1 - head_share) of it, up to their range;
## the rest neck 35 % (within its limits) and head (within its limits); the
## eyes then take what is left (control clamped to +-1).
## The ped faces -Z in skeleton space (its clips' frame).

var target_dir := Vector3.ZERO     ## world direction to look along (ZERO = off)
var target_point: Variant = null   ## or a world point (takes precedence)
var neck_share := 0.35  ## of the head + neck turn
var head_share := 1.0   ## of the look turn taken by head + neck (the eyes take the rest, up to their range)
var gaze: Dictionary = {}
var limits: Dictionary = {}

var _neck := -1
var _head := -1
var _eye_ref := -1
var _rig: Array = []  # [bone index, {deltas}]
var _face_local := Vector3.BACK  # face-forward axis in SKEL_Head's local frame

func setup(manifest: Dictionary) -> void:
	gaze = manifest.get("gaze", {})
	limits = manifest.get("ik_limits", {})

func _limit(part: String, axis: int) -> float:
	var lv: Array = limits.get(part, [])
	if lv.is_empty():
		return 45.0 if part == "head" else 20.0
	var l: Dictionary = lv[lv.size() - 1]
	return minf(absf(float(l["min"][axis])), absf(float(l["max"][axis])))

func _prepare(skel: Skeleton3D) -> void:
	_neck = skel.find_bone("SKEL_Neck_1")
	_head = skel.find_bone("SKEL_Head")
	_eye_ref = skel.find_bone("FACIAL_L_eyeball")
	# the bind pose faces +Z in skeleton space (SKEL_ROOT's bind turn)
	_face_local = skel.get_bone_global_rest(_head).basis.inverse() * Vector3.BACK
	_rig.clear()
	var bones: Dictionary = gaze.get("bones", {})
	for bn in bones:
		var i := skel.find_bone(bn)
		if i >= 0:
			_rig.append([i, bones[bn]])

static func _q(a: Array) -> Quaternion:
	return Quaternion(a[0], a[1], a[2], a[3]).normalized()

func _process_modification_with_delta(_delta: float) -> void:
	var skel := get_skeleton()
	if skel == null or (target_dir == Vector3.ZERO and target_point == null):
		return
	if _head < 0:
		_prepare(skel)
	if _head < 0:
		return
	var head_g := skel.get_bone_global_pose(_head)
	var inv := skel.global_transform.affine_inverse()
	var d: Vector3
	if target_point != null:
		d = (inv * (target_point as Vector3)) - head_g.origin
	else:
		d = inv.basis * target_dir
	if d.length_squared() < 1e-8:
		return
	d = d.normalized()
	# turn needed from the animated face direction f to d: yaw about up
	# (positive = the ped's left), pitch above the horizon (positive = up)
	var f := (head_g.basis * _face_local).normalized()
	var yaw := rad_to_deg(wrapf(atan2(-d.x, -d.z) - atan2(-f.x, -f.z), -PI, PI))
	var pitch := rad_to_deg(asin(clampf(d.y, -1.0, 1.0)) - asin(clampf(f.y, -1.0, 1.0)))
	var dpu: Dictionary = gaze.get("deg_per_unit", {})
	var ey_max := float(dpu.get("yaw", 35.0))
	var ep_max := float(dpu.get("pitch", 30.0))
	# head + neck take head_share of the turn, plus what the eyes cannot reach
	var ty := yaw - clampf(yaw * (1.0 - head_share), -ey_max, ey_max)
	var tp := pitch - clampf(pitch * (1.0 - head_share), -ep_max, ep_max)
	var ny := clampf(ty * neck_share, -_limit("neck", 0), _limit("neck", 0))
	var np_ := clampf(tp * neck_share, -_limit("neck", 2), _limit("neck", 2))
	var hy := clampf(ty - ny, -_limit("head", 0), _limit("head", 0))
	var hp := clampf(tp - np_, -_limit("head", 2), _limit("head", 2))
	_turn(skel, _neck, ny, np_)
	_turn(skel, _head, hy, hp)
	# eyes: what the head and neck could not take, through the facial rig
	var cx := clampf((yaw - ny - hy) / ey_max, -1.0, 1.0)
	var cy := clampf((pitch - np_ - hp) / ep_max, -1.0, 1.0)
	var probe := float(gaze.get("probe", 0.5))
	for r in _rig:
		var bi: int = r[0]
		var dd: Dictionary = r[1]
		var rot := skel.get_bone_pose_rotation(bi)
		var pos := skel.get_bone_pose_position(bi)
		for ax in [["yaw", cx], ["pitch", cy]]:
			var c: float = ax[1]
			if absf(c) < 1e-4:
				continue
			var key := "%s_%s" % [ax[0], "pos" if c > 0.0 else "neg"]
			var w := absf(c) / probe
			if dd.has("rot_" + key):
				rot = rot * Quaternion.IDENTITY.slerp(_q(dd["rot_" + key]), w)
			if dd.has("pos_" + key):
				var p: Array = dd["pos_" + key]
				pos += Vector3(p[0], p[1], p[2]) * w
		skel.set_bone_pose_rotation(bi, rot)
		skel.set_bone_pose_position(bi, pos)

## Turns a bone's skeleton-space pose by yaw about up (+Y) and pitch about the
## ped's right (+X), keeping its position.
func _turn(skel: Skeleton3D, bone: int, yaw_deg: float, pitch_deg: float) -> void:
	if bone < 0 or (absf(yaw_deg) < 1e-3 and absf(pitch_deg) < 1e-3):
		return
	var g := skel.get_bone_global_pose(bone)
	var q := Quaternion(Vector3.UP, deg_to_rad(yaw_deg)) * Quaternion(Vector3.RIGHT, deg_to_rad(pitch_deg))
	var ng := Transform3D(Basis(q) * g.basis, g.origin)
	TwoBoneIK._set_global(skel, bone, ng)
