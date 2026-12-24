class_name PedHelperBones
extends SkeletonModifier3D
## The ped skeleton's roll bones, which no clip animates (in the game an
## expression drives them; the expression VM is not implemented):
##   * RB_L/R_ThighRoll hang off SKEL_Pelvis, not the thigh: left alone they
##     keep the bind orientation and the upper thigh's skin stays behind when
##     the leg swings. They take the thigh's rotation (as CodeWalker's
##     Renderable does: RB_*_ThighRoll -> SKEL_*_Thigh).
##   * RB_L/R_ForeArmRoll (child of the forearm, half-way to the wrist) take
##     half of the hand's twist about the forearm axis (local +X: GTA bones
##     point along +X), so a turned wrist does not pinch the forearm's skin
##     ("candy wrapper"); MH_*_Wrist below it follows.
## Skin weight on them (default outfits): forearm rolls 100-460, thigh rolls
## 80-90 vertex-weights per side; the other MH_ helpers carry < 35.
## Runs after the animation; VrBody moves it after its IK so it sees the IK pose.

## Main-thread round 4 (11-10): a skeleton with a modifier is updated by the engine EVERY frame (Skeleton3D's own
## process step asks for a deferred update, the modifier writes its bones, and every bind of every skin bound to the
## skeleton is sent to the renderer again, one command a bone), whether or not the animation moved. The population
## animates a ped 10 m away at 30 Hz, an unseen one at 8 Hz, a far one at 12 / 8 Hz: the roll bones re-sent the same
## pose in all the frames between (the device profile: Skeleton3D 73 ms a second of the main thread).
## This modifier is a function of the pose alone (the roll bones follow the thigh and the hand; no time, no target),
## so the skeleton is switched to the engine's MANUAL modifier mode: no update of its own each frame; an update still
## runs, modifiers included, whenever a bone's pose is written (the animation's advance, a ragdoll, a script), and
## sends exactly what the every-frame update sent. A modifier that does depend on time or on something outside the
## pose (a look-at, an IK) put on the same skeleton later switches it back.
## QC_OLD_SKEL_EVERY_FRAME=1: the engine's every-frame update.
static var OLD_EVERY_FRAME := OS.get_environment("QC_OLD_SKEL_EVERY_FRAME") == "1"

static func pose_only(m: Node) -> bool:
	return m is PedHelperBones or not (m is SkeletonModifier3D)

static func on_pose_change_only(skel: Skeleton3D) -> void:
	if OLD_EVERY_FRAME or skel == null:
		return
	for c in skel.get_children():
		if not pose_only(c):
			return
	skel.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL
	if not skel.has_meta("qc_pose_only"):
		skel.set_meta("qc_pose_only", true)
		skel.child_entered_tree.connect(func(c: Node) -> void:
			# (the engine's own inactive simulator child is internal: not in get_children())
			if not pose_only(c) and skel.get_children().has(c):
				skel.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_IDLE)

const TWIST_SHARE := 0.5
const TWIST_MAX := deg_to_rad(220.0)   ## an unwrapped twist is held within this (a wrist cannot turn further)

var _b := {}
var _twist := {}   ## "L"/"R" -> the last frame's hand twist (radians, unwrapped)

func _ready_bones(skel: Skeleton3D) -> void:
	for n in ["SKEL_L_Thigh", "SKEL_R_Thigh", "RB_L_ThighRoll", "RB_R_ThighRoll",
			"SKEL_L_Hand", "SKEL_R_Hand", "RB_L_ForeArmRoll", "RB_R_ForeArmRoll"]:
		_b[n] = skel.find_bone(n)

func _process_modification_with_delta(_delta: float) -> void:
	var skel := get_skeleton()
	if skel == null:
		return
	if _b.is_empty():
		_ready_bones(skel)
	for s in ["L", "R"]:
		var thigh: int = _b["SKEL_%s_Thigh" % s]
		var troll: int = _b["RB_%s_ThighRoll" % s]
		if thigh >= 0 and troll >= 0 and skel.get_bone_parent(thigh) == skel.get_bone_parent(troll):
			skel.set_bone_pose_rotation(troll, skel.get_bone_pose_rotation(thigh))
		var hand: int = _b["SKEL_%s_Hand" % s]
		var froll: int = _b["RB_%s_ForeArmRoll" % s]
		if hand >= 0 and froll >= 0:
			# the hand's rotation relative to its rest, in the rest frame; its twist about +X
			var rest := skel.get_bone_rest(hand).basis.get_rotation_quaternion()
			var d := rest.inverse() * skel.get_bone_pose_rotation(hand)
			if Vector2(d.x, d.w).length_squared() > 1e-8:
				# the twist angle, kept continuous from the last frame (combat round 6: at +-180 deg the shortest
				# half-twist changed side and the forearm's skin flipped over in one frame)
				var ang := wrapf(2.0 * atan2(d.x, d.w), -PI, PI)
				var prev: float = _twist.get(s, ang)
				ang = clampf(prev + wrapf(ang - prev, -PI, PI), -TWIST_MAX, TWIST_MAX)
				_twist[s] = ang
				var rr := skel.get_bone_rest(froll).basis.get_rotation_quaternion()
				skel.set_bone_pose_rotation(froll, rr * Quaternion(Vector3.RIGHT, ang * TWIST_SHARE))
