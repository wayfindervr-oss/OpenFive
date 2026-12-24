class_name VrBodyIK
extends SkeletonModifier3D
## Runs after the locomotion animation on the avatar skeleton (see VrBody):
## hip drop + leg IK for crouching, head orientation from the HMD, arm IK to
## the controllers. Bone frames for the head and hands are measured once from
## the bind pose, so no hand-tuned bone axes are needed.

var body: VrBody
var _ready_bones := false
var _b := {}
var _head_local := Basis()      ## face frame (right, forward) in SKEL_Head local space
var _hand_local := {}           ## "L"/"R" -> hand frame (index side, fingers) in hand local space

const BONES := ["SKEL_ROOT", "SKEL_Pelvis", "SKEL_Head", "SKEL_Neck_1",
	"SKEL_L_UpperArm", "SKEL_L_Forearm", "SKEL_L_Hand", "SKEL_R_UpperArm", "SKEL_R_Forearm", "SKEL_R_Hand",
	"SKEL_L_Thigh", "SKEL_L_Calf", "SKEL_L_Foot", "SKEL_R_Thigh", "SKEL_R_Calf", "SKEL_R_Foot",
	"SKEL_L_Finger10", "SKEL_L_Finger20", "SKEL_L_Finger40", "SKEL_R_Finger10", "SKEL_R_Finger20", "SKEL_R_Finger40",
	"SKEL_L_Clavicle", "SKEL_R_Clavicle"]

# -- arm IK (combat round 6: the 10-19 headset playtest's "arms disjointed, moving errantly") ---------------------
## QC_IK_LEGACY=1: round 5's arm solve (the shortest-arc two-bone IK to a fixed pole pulled towards the hand's
## direction), for the before / after measures of scripts/capture/arm_ik_check.gd.
static var LEGACY := OS.get_environment("QC_IK_LEGACY") == "1"
## Elbow direction (where the elbow points), in the body's frame from the shoulder: below, a little out and back
## when the hand is low; further out as the hand rises above the shoulder or crosses the body (hands overhead,
## behind the head, across the chest). A continuous function of the hand's place, so it never jumps.
const ELBOW_DOWN := 1.0
const ELBOW_OUT := 0.35
const ELBOW_OUT_HIGH := 0.9      ## more outward per arm length the hand is above the shoulder
const ELBOW_OUT_ACROSS := 0.6    ## more outward per arm length the hand is across the body's midline
const ELBOW_BACK := 0.3
## The forearm in line with the hand (holding a controller or a gun): the elbow pulled towards where the hand's
## direction puts it, by up to this share, only while the hand points along the reach (a wrist bent back would
## swing the elbow through the arm: one source of the flips).
const ELBOW_FROM_HAND := 0.45
## How fast the elbow direction follows (1/s): elbows never snap, hands stay exact (no latency on the hands).
const POLE_RATE := 16.0
## Reach: the arm straightens softly from SOFT_REACH of its length (the elbow angle changes fastest near full
## extension: a hand passing the arm's length popped the elbow straight); the hand then stops short of the
## controller and the held weapon follows the hand (PlayerWeapons._on_arms_posed).
const SOFT_REACH := 0.93
const MAX_REACH := 0.9995
## Shoulder follow: the clavicle turns the shoulder towards the hand by up to CLAV_MAX_DEG when the hand rises above
## the shoulder or reaches past CLAV_REACH of the arm's length (the shoulder girdle's share of a reach).
const CLAV_MAX_DEG := 22.0
const CLAV_REACH := 0.8
const CLAV_RATE := 10.0
## The support hand's optional hold (see above): let go beyond OPT_DROP, take again inside OPT_TAKE (x reach).
const OPT_DROP := 1.04
const OPT_TAKE := 0.97
## A change of the hand's target source eases over this long (s).
const SWITCH_TIME := 0.15
## The bind pose's elbow bend must be at least this (sin, ~1.7 deg) to define the hinge; else the solve keeps the
## clip's roll (shortest arcs, as round 5).
const HINGE_MIN_SIN := 0.03

var _src := {}              ## "L"/"R" -> what the hand follows ("ctrl", "ph:false", "ph:true", "" untracked)
var _switch_from := {}
var _switch_t := {}
var _last_hand := {}        ## the hand bone's last pose (skeleton space)
var _opt_dropped := {}
var _pd := {}               ## smoothed elbow direction (skeleton space)
var _clav_k := {}
var _len := {}              ## "L"/"R" -> [upper, fore] (rest lengths)
var _hinge := {}            ## "L"/"R" -> [hinge in the upper arm's frame, hinge in the forearm's frame] or []
## Measures for the checks (arm_ik_check.gd): the last frame's elbow (skeleton space) and bend normal per side.
var probe := {}
var anchor_shift := Vector3.ZERO   ## the head anchoring's move of the pose this frame (skeleton space; diagnostics)

func _measure(skel: Skeleton3D) -> void:
	for n in BONES:
		_b[n] = skel.find_bone(n)
	for s in ["L", "R"]:
		var u: int = _b["SKEL_%s_UpperArm" % s]
		var f: int = _b["SKEL_%s_Forearm" % s]
		var h: int = _b["SKEL_%s_Hand" % s]
		var ru := skel.get_bone_global_rest(u).origin
		var rf := skel.get_bone_global_rest(f).origin
		var rh := skel.get_bone_global_rest(h).origin
		_len[s] = [ru.distance_to(rf), rf.distance_to(rh)]
		# the elbow's hinge (the axis the forearm bends about) in each arm bone's own frame, from the bind pose's
		# slight elbow bend (4.5 deg on the protagonists: the rig's own bend direction); the arm solve turns both
		# bones so this axis lies along the bend's normal: the elbow's skin folds the way the joint bends (round 5
		# kept the clip's roll, so a solved elbow could bend sideways inside the sleeve)
		var gu := skel.get_bone_global_rest(u)
		var gf := skel.get_bone_global_rest(f)
		var gh := skel.get_bone_global_rest(h)
		var ud := gf.origin - gu.origin
		var fd := gh.origin - gf.origin
		var n := ud.cross(fd)
		if n.length() > HINGE_MIN_SIN * ud.length() * fd.length():
			n = n.normalized()
			_hinge[s] = [(gu.basis.inverse() * n).normalized(), (gf.basis.inverse() * n).normalized()]
		else:
			_hinge[s] = []
		print("[vr_body_ik] %s arm %.3f + %.3f m, elbow bent %.1f deg (rest %.1f), hinge %s" % [s, _len[s][0], _len[s][1],
			rad_to_deg(ud.angle_to(fd)), rad_to_deg((rf - ru).angle_to(rh - rf)), _hinge[s]])
	# Bind pose (rest): the ped faces +Z in skeleton space (SKEL_ROOT's bind turn).
	var rest := func(n: String) -> Transform3D: return skel.get_bone_global_rest(_b[n])
	var hb: Basis = rest.call("SKEL_Head").basis
	# face frame in rest skeleton space: forward +Z, the ped's right = forward x up = -X
	_head_local = hb.inverse() * TwoBoneIK.frame(Vector3.LEFT, Vector3.BACK)
	for s in ["L", "R"]:
		var hand: Transform3D = rest.call("SKEL_%s_Hand" % s)
		var mid: Vector3 = rest.call("SKEL_%s_Finger20" % s).origin
		var idx: Vector3 = rest.call("SKEL_%s_Finger10" % s).origin
		var pinky: Vector3 = rest.call("SKEL_%s_Finger40" % s).origin
		var fr := TwoBoneIK.frame(idx - pinky, mid - hand.origin)  # x: pinky -> index, z: wrist -> knuckles
		_hand_local[s] = hand.basis.inverse() * fr
		# palm normal (out of the palm, where the fingers curl to): x cross z for a
		# right hand, the opposite for a left one
		var n := fr.x.cross(fr.z) * (1.0 if s == "R" else -1.0)
		if OS.get_environment("QC_FINGER_FLIP") == "1":
			n = -n
		var chains := []
		for d in 5:
			var bones := []
			for j in 3:
				var bi := skel.find_bone("SKEL_%s_Finger%d%d" % [s, d, j])
				if bi < 0:
					break
				bones.append(bi)
			var segs := []
			for j in bones.size():
				var bi: int = bones[j]
				var g := skel.get_bone_global_rest(bi)
				var dir: Vector3
				if j + 1 < bones.size():
					dir = skel.get_bone_global_rest(bones[j + 1]).origin - g.origin
				elif j > 0:
					dir = g.origin - skel.get_bone_global_rest(bones[j - 1]).origin
				else:
					dir = g.origin - hand.origin
				var ax := dir.cross(n)
				if ax.length_squared() < 1e-10:
					continue
				segs.append([bi, (g.basis.inverse() * ax.normalized()).normalized(), skel.get_bone_rest(bi).basis.get_rotation_quaternion()])
			chains.append(segs)
		_fingers[s] = chains
	_ready_bones = true

## Onto or off the steering wheel / handlebars (VrBody.wheel_hold): the hand's ease (s).
const WHEEL_SWITCH_TIME := 0.25
var _switch_dur := {}
var _switch_fingers := {}   ## "L"/"R" -> finger bone -> local rotation when the switch began
var _last_fingers := {}     ## "L"/"R" -> finger bone -> local rotation last frame
var _last_frame := -10

## The hand's finger bones' local rotations now (bone -> Quaternion).
func _finger_pose(skel: Skeleton3D, s: String) -> Dictionary:
	var out := {}
	for segs in _fingers.get(s, []):
		for seg in segs:
			out[int(seg[0])] = skel.get_bone_pose_rotation(int(seg[0]))
	return out

var _fingers := {}  ## "L"/"R" -> per digit (thumb .. little) [[bone, bend axis (bone local), rest rotation], ...]
## Finger curl (degrees per joint, proximal .. distal) for an open relaxed hand
## and a full grip; the grip value (middle .. little) and the trigger (index)
## blend between them, the thumb follows the grip at 60 %.
const CURL_RELAXED := [[8.0, 10.0, 8.0], [14.0, 18.0, 10.0], [18.0, 24.0, 12.0], [22.0, 28.0, 14.0], [26.0, 32.0, 16.0]]
const CURL_GRIP := [[25.0, 35.0, 30.0], [65.0, 85.0, 45.0], [75.0, 95.0, 55.0], [78.0, 95.0, 55.0], [80.0, 95.0, 55.0]]

## Relaxed / gripping fingers from the controller (the clips' finger poses are
## for the clips' own hand positions).
func _pose_fingers(skel: Skeleton3D, s: String, inp: Vector2) -> void:
	var chains: Array = _fingers.get(s, [])
	for d in chains.size():
		var k := inp.y if d == 1 else (inp.x * 0.6 if d == 0 else inp.x)
		var segs: Array = chains[d]
		for j in segs.size():
			var seg: Array = segs[j]
			var ang := deg_to_rad(lerpf(CURL_RELAXED[d][mini(j, 2)], CURL_GRIP[d][mini(j, 2)], clampf(k, 0.0, 1.0)))
			skel.set_bone_pose_rotation(seg[0], (seg[2] as Quaternion) * Quaternion(seg[1] as Vector3, ang))

func _process_modification_with_delta(delta: float) -> void:
	var skel := get_skeleton()
	if skel == null or body == null or body.head == null:
		return
	if not _ready_bones:
		_measure(skel)
	# --- crouch: drop the hips, keep the feet where the animation put them
	var feet := {}
	for s in ["L", "R"]:
		feet[s] = skel.get_bone_global_pose(_b["SKEL_%s_Foot" % s])
	_steady_upper_body(skel, delta)
	var ht := body.head_target(skel)
	# --- head anchoring: the whole pose moves horizontally so the animated head
	# bone sits under the eyes (a leaning walk / run / sit put the chest and the
	# shoulders in front of the view); seated only a little (leaning in the seat)
	var root_b := _b["SKEL_ROOT"] as int
	var hcur := skel.get_bone_global_pose(_b["SKEL_Head"]).origin
	var up := skel.global_basis.inverse() * Vector3.UP
	var shift := ht.origin - hcur
	shift -= up.normalized() * shift.dot(up.normalized())
	var lim := VrBody.HEAD_ANCHOR_MAX_SEATED if body.seat_node != null else VrBody.HEAD_ANCHOR_MAX
	if shift.length() > lim:
		shift = shift.normalized() * lim
	anchor_shift = shift
	if shift.length_squared() > 1e-8:
		skel.set_bone_pose_position(root_b, skel.get_bone_pose_position(root_b) + _to_local_dir(skel, root_b, shift))
	var drop := body.crouch
	if drop > 0.005:
		var root := _b["SKEL_ROOT"] as int
		skel.set_bone_pose_position(root, skel.get_bone_pose_position(root) + _to_local_dir(skel, root, Vector3(0, -drop, 0)))
		for s in ["L", "R"]:
			var f: Transform3D = feet[s]
			var thigh := skel.get_bone_global_pose(_b["SKEL_%s_Thigh" % s])
			# knees forward (the ped faces -Z in the clips)
			var pole := thigh.origin + Vector3(0, -0.3, -1.0)
			TwoBoneIK.solve(skel, _b["SKEL_%s_Thigh" % s], _b["SKEL_%s_Calf" % s], _b["SKEL_%s_Foot" % s],
				f.origin, pole, f.basis)
	# --- the driver leans to the wheel (VrBody.wheel_hold)
	_reach_lean(skel, delta)
	# --- head orientation from the HMD (camera: -Z forward, +X right)
	var cam_frame := TwoBoneIK.frame(ht.basis.x, -ht.basis.z)
	var head_basis := cam_frame * _head_local.inverse()
	var hb := _b["SKEL_Head"] as int
	TwoBoneIK._set_global(skel, hb, Transform3D(head_basis, skel.get_bone_global_pose(hb).origin))
	# --- arms
	# the first frame after the modifier was off (a vehicle or script clip had the arms): the hands ease from the
	# clip's pose, not from the last pose this solve gave them (seconds ago, somewhere else)
	var frame := Engine.get_process_frames()
	if frame - _last_frame > 1:
		for s in ["L", "R"]:
			var h0 := skel.get_bone_global_pose(_b["SKEL_%s_Hand" % s])
			_last_hand[s] = Transform3D(h0.basis.orthonormalized(), h0.origin)
			_last_fingers[s] = _finger_pose(skel, s)
			if _src.get(s, "") != "":
				_src[s] = "anim"
			_switch_t[s] = SWITCH_TIME
	_last_frame = frame
	if body.arms_enabled:
		for s in ["L", "R"]:
			var ctrl := body.left_hand if s == "L" else body.right_hand
			# (a capture's XRController3D proxy, meta "grip_pose", counts as tracked)
			var tracked := ctrl != null and ctrl.visible and not (ctrl is XRController3D
				and not (ctrl as XRController3D).get_has_tracking_data() and not ctrl.has_meta("grip_pose"))
			# the hand on the vehicle's steering wheel or handlebar grip (VrBody.wheel_hold, VrWheelGrip): wins over
			# the controller (tracked or not) and over an optional support hold; a held weapon's own hand keeps it
			var hov: Dictionary = body.hand_override.get(s, {})
			var wov: Dictionary = body.wheel_hold.get(s, {})
			var on_wheel := not wov.is_empty() and (hov.is_empty() or bool(hov.get("optional", false)))
			if not tracked and not on_wheel:
				_untracked(skel, s, delta)
				continue
			_lost_t[s] = 0.0
			_held_lost.erase(s)
			var ov: Dictionary = wov if on_wheel else hov
			if not on_wheel and ov.has("ph") and bool(ov.get("optional", false)):
				# an optional hold (the support hand) the arm cannot reach: the hand stays on its controller.
				# Hysteresis (round 6): it lets go beyond OPT_DROP x the arm's reach and takes the hold again only
				# inside OPT_TAKE x: at the edge the hand flicked between the grip and the controller every frame
				var phx := skel.global_transform.affine_inverse() * (ov["ph"] as Transform3D)
				phx.basis = phx.basis.orthonormalized()
				var hx0 := phx * (ov["loc"] as Transform3D).affine_inverse()
				var sh := skel.get_bone_global_pose(_b["SKEL_%s_UpperArm" % s]).origin
				var r := sh.distance_to(hx0.origin) / _arm_len(s)
				var dropped: bool = _opt_dropped.get(s, false)
				dropped = r > 1.02 if LEGACY else (r > OPT_TAKE if dropped else r > OPT_DROP)
				_opt_dropped[s] = dropped
				if dropped:
					ov = {}
			var t: Transform3D
			var hand_basis: Basis
			if ov.has("ph"):
				# a held object's grip (VrBody.hand_override): the hand bone where its PH bone lands on the object
				var ph := skel.global_transform.affine_inverse() * (ov["ph"] as Transform3D)
				ph.basis = ph.basis.orthonormalized()
				var hx := ph * (ov["loc"] as Transform3D).affine_inverse()
				hand_basis = hx.basis
				var hf := hand_basis * (_hand_local[s] as Basis)
				t = Transform3D(Basis(hf.x, hf.y, hf.z), hx.origin)
			else:
				t = body.hand_target(skel, ctrl, s == "L")
				# hand frame: x little finger -> index side, z wrist -> knuckles
				var target_frame := TwoBoneIK.frame(t.basis.x, t.basis.z)
				hand_basis = target_frame * (_hand_local[s] as Basis).inverse()
			# a change of what the hand holds (the weapon's grip on / off, the support hand letting go): the hand
			# eases from where it was to the new place over SWITCH_TIME instead of popping (round 6)
			var key := "wheel" if on_wheel else (("ph:" + str(ov.get("optional", false))) if ov.has("ph") else \
				("grip" if body.grip_pose(ctrl) != null else "aim"))   # the aim pose's offsets differ from the grip's
			var tgt := Transform3D(hand_basis.orthonormalized(), t.origin)
			if _src.get(s, "") != "" and _src[s] != key and _last_hand.has(s) and not LEGACY:
				_switch_from[s] = _last_hand[s]
				_switch_fingers[s] = _last_fingers.get(s, {})
				_switch_t[s] = 0.0
				# onto or off the wheel: a longer ease (the hand travels between the controller and the rim)
				_switch_dur[s] = WHEEL_SWITCH_TIME if (key == "wheel" or _src[s] == "wheel") else SWITCH_TIME
			_src[s] = key
			var sk := 1.0
			var dur := float(_switch_dur.get(s, SWITCH_TIME))
			if float(_switch_t.get(s, dur)) < dur:
				_switch_t[s] = float(_switch_t[s]) + delta
				var k := smoothstep(0.0, 1.0, clampf(float(_switch_t[s]) / dur, 0.0, 1.0))
				sk = k
				var fr: Transform3D = _switch_from[s]
				tgt = Transform3D(Basis(fr.basis.get_rotation_quaternion().slerp(tgt.basis.get_rotation_quaternion(), k)),
					fr.origin.lerp(tgt.origin, k))
			if LEGACY:
				_legacy_arm(skel, s, tgt.origin, tgt.basis)
			else:
				_solve_arm(skel, s, tgt.origin, tgt.basis, delta)
			_last_hand[s] = Transform3D(skel.get_bone_global_pose(_b["SKEL_%s_Hand" % s]).basis.orthonormalized(),
				skel.get_bone_global_pose(_b["SKEL_%s_Hand" % s]).origin)
			if ov.has("fingers"):
				var fg: Dictionary = ov["fingers"]
				for bi in fg:
					skel.set_bone_pose_rotation(int(bi), fg[bi])
			elif ov.has("curl"):
				# a held object without the game's grip pose: the fingers closed on it (grip, trigger)
				_pose_fingers(skel, s, ov["curl"])
			else:
				_pose_fingers(skel, s, body.hand_input(ctrl))
			if sk < 1.0:
				# the fingers ease with the hand
				var ff: Dictionary = _switch_fingers.get(s, {})
				for fb in ff:
					skel.set_bone_pose_rotation(int(fb), (ff[fb] as Quaternion).slerp(skel.get_bone_pose_rotation(int(fb)), sk))
			_last_fingers[s] = _finger_pose(skel, s)
	_publish_arms(skel)
	body.arms_posed.emit(skel)

## The arms for the first-person clip's exemption (PedMaterials.FP_ARM_GLOBALS), world space: [[shoulder, elbow,
## wrist, radius] x L, R]; the radius 0 when not in first person.
var fp_arms: Array = []

func _publish_arms(skel: Skeleton3D) -> void:
	var on := body.first_person
	var xf := skel.global_transform
	fp_arms = []
	var gi := 0
	for s in ["L", "R"]:
		var pts: Array = []
		for n in ["SKEL_%s_UpperArm" % s, "SKEL_%s_Forearm" % s, "SKEL_%s_Hand" % s]:
			var bi: int = _b.get(n, -1)
			pts.append(xf * skel.get_bone_global_pose(bi).origin if bi >= 0 else Vector3.ZERO)
		var r := PedMaterials.FP_ARM_RADIUS if on else 0.0
		fp_arms.append([pts[0], pts[1], pts[2], r])
		for k in 3:
			var p: Vector3 = pts[k]
			RenderingServer.global_shader_parameter_set(PedMaterials.FP_ARM_GLOBALS[gi], Vector4(p.x, p.y, p.z, r if k == 0 else 0.0))
			gi += 1

## Combat round 7 (the 10-20 17:45 playtest, 4:27: "the hands are still moving oddly when the player is moving and
## aiming"): walking with a weapon in hand, the locomotion clip's upper body (the walk's spine twist, lean and bob, the
## clavicles' swing) moved the shoulders under hands held still on the controllers: the arms swung and the upper arm
## came up into the view (cut open by the first-person clip, ped_materials FP_CLIP). The game's aiming ped keeps its
## upper body in the aim pose over the strafing legs; here, with a weapon held and moving, the spine, neck and
## clavicles take the pose they had standing (the idle clip's, captured while still), eased in / out over
## ~1 / STEADY_RATE s; the legs and hips keep walking. INFERRED (the game's upper-body aim layer is code + clips).
const STEADY_BONES := ["SKEL_Spine_Root", "SKEL_Spine0", "SKEL_Spine1", "SKEL_Spine2", "SKEL_Spine3", "SKEL_Neck_1",
	"SKEL_L_Clavicle", "SKEL_R_Clavicle"]
const STEADY_RATE := 8.0
## QC_IK_STEADY=0: off (the check's before / after)
static var STEADY := OS.get_environment("QC_IK_STEADY") != "0"
var steady_k := 0.0             ## the blend now (0 the clip's upper body .. 1 the standing one)
var _idle_up := {}              ## bone -> local rotation while standing; "root" -> SKEL_Spine_Root's skeleton-space pose

func _steady_upper_body(skel: Skeleton3D, delta: float) -> void:
	if not STEADY:
		return
	var moving := body.speed > VrBody.MOVE_SPEED_MIN
	var armed := body.hand_override.has("R")
	var free := body.seat_node == null and not body.scripted and not body._move_clip
	var sr := skel.find_bone("SKEL_Spine_Root")
	if sr < 0:
		return
	if free and not moving:
		# the standing pose (the idle clip's, or the aim's), kept for the walk
		for n in STEADY_BONES:
			var bi := skel.find_bone(n)
			if bi >= 0:
				_idle_up[n] = skel.get_bone_pose_rotation(bi)
		_idle_up["root"] = skel.get_bone_global_pose(sr)
	# on with a weapon in hand whether moving or not (standing, the pose kept is the one playing: no change), so the
	# walk's first frames (its start lean moved the shoulder 10 cm in 5 frames) never reach the upper body
	var want := 1.0 if (armed and free and _idle_up.has("root")) else 0.0
	steady_k = move_toward(steady_k, want, STEADY_RATE * maxf(delta, 0.0))
	if steady_k <= 1e-3 or not _idle_up.has("root"):
		return
	# the spine root: its standing turn in the skeleton's frame (the walk's hip twist and lean undone above it), its
	# height the standing one over the root's own (the bob), its place otherwise where the walk has it
	var cur := skel.get_bone_global_pose(sr)
	var idle: Transform3D = _idle_up["root"]
	var up := (skel.global_basis.inverse() * Vector3.UP).normalized()
	# (skeleton space stands on the body's floor: the standing height is the idle's own)
	var want_o := cur.origin + up * (idle.origin - cur.origin).dot(up)
	var q := cur.basis.orthonormalized().get_rotation_quaternion().slerp(idle.basis.orthonormalized().get_rotation_quaternion(), steady_k)
	TwoBoneIK._set_global(skel, sr, Transform3D(Basis(q), cur.origin.lerp(want_o, steady_k)))
	for n in STEADY_BONES:
		if n == "SKEL_Spine_Root" or not _idle_up.has(n):
			continue
		var bi := skel.find_bone(n)
		if bi >= 0:
			skel.set_bone_pose_rotation(bi, skel.get_bone_pose_rotation(bi).slerp(_idle_up[n], steady_k))

## The driver's lean to the wheel: a body sized to the player (VrBody's eye-height scale, ~0.96 for the
## protagonists) and seated with its head under the player's eyes (the head anchoring) has shorter arms than the
## game's ped for the same wheel: the far side of the rim (the top hand at full lock) was up to 7 cm out of reach,
## the hand short of the rim. When a hand on the wheel is beyond LEAN_REACH of its arm, the upper spine
## (SKEL_Spine2, about its joint) turns the shoulders towards the hands by the shortfall, up to LEAN_MAX_DEG,
## eased at LEAN_RATE; nothing turns when the hands are within reach. INFERRED (the game's driver needs none: its
## clip reaches its wheel).
const LEAN_REACH := 0.98
const LEAN_MAX_DEG := 25.0
const LEAN_RATE := 12.0
const LEAN_GAIN := 0.7
var lean_deg := 0.0            ## the lean now (diagnostics)
## Grips (VrWheelGrip "grips"): the upper spine also turns about the body's up with the grips' line, up to
## TWIST_MAX_DEG. INFERRED (the game's rider clips turn the body with the bars: lean_l / lean_r, not exported here).
const TWIST_GAIN := 1.6
const TWIST_MAX_DEG := 50.0
var twist_deg := 0.0
var _twist := 0.0
## ... and the body slides on the seat towards a hand still out of reach, up to SLIDE_MAX (m). INFERRED.
const SLIDE_MAX := 0.22
const SLIDE_GAIN := 1.6
var slide_m := 0.0
var _slide := Vector3.ZERO
var _lean := 0.0
var _lean_axis := Vector3.RIGHT

func _reach_lean(skel: Skeleton3D, delta: float) -> void:
	var sp: int = skel.find_bone("SKEL_Spine2") if not _b.has("SKEL_Spine2") else int(_b["SKEL_Spine2"])
	_b["SKEL_Spine2"] = sp
	if sp < 0:
		return
	var want := 0.0
	var want_twist := 0.0
	var want_slide := Vector3.ZERO
	var axis := _lean_axis
	var holds: Dictionary = body.wheel_hold
	var up := (skel.global_basis.inverse() * Vector3.UP).normalized()
	if not holds.is_empty() and body.arms_enabled:
		var inv := skel.global_transform.affine_inverse()
		var pivot := skel.get_bone_global_pose(sp).origin
		var sh := {}
		var tg := {}
		for s in holds:
			if body.hand_override.has(s) and not bool((body.hand_override[s] as Dictionary).get("optional", false)):
				continue
			var ov: Dictionary = holds[s]
			var ph := inv * (ov["ph"] as Transform3D)
			ph.basis = ph.basis.orthonormalized()
			tg[s] = (ph * (ov["loc"] as Transform3D).affine_inverse()).origin
			sh[s] = skel.get_bone_global_pose(_b["SKEL_%s_UpperArm" % s]).origin
		# handlebars / a stick turned: the shoulders' line follows the grips' line about the body's up (the
		# grips 0.7 m apart on a bike's bars: 35 deg of lock put the far grip 20 cm forward, beyond the arm)
		var grips: bool = body.wheel_grip != null and body.wheel_grip.kind == "grips"
		if grips and sh.size() == 2:
			var vs: Vector3 = (sh["R"] as Vector3) - (sh["L"] as Vector3)
			var vt: Vector3 = (tg["R"] as Vector3) - (tg["L"] as Vector3)
			vs -= up * vs.dot(up)
			vt -= up * vt.dot(up)
			if vs.length() > 0.1 and vt.length() > 0.1:
				want_twist = clampf(vs.signed_angle_to(vt, up) * TWIST_GAIN, -deg_to_rad(TWIST_MAX_DEG), deg_to_rad(TWIST_MAX_DEG))
		var tw := Basis(up, want_twist)
		var need := 0.0
		var sh_mid := Vector3.ZERO
		var tg_mid := Vector3.ZERO
		for s in sh:
			var shs: Vector3 = pivot + tw * ((sh[s] as Vector3) - pivot)
			need = maxf(need, shs.distance_to(tg[s]) - LEAN_REACH * _arm_len(s))
			sh_mid += shs
			tg_mid += tg[s]
		if not sh.is_empty() and need > 0.0:
			sh_mid /= float(sh.size())
			tg_mid /= float(sh.size())
			var a := sh_mid - pivot
			var b := tg_mid - pivot
			var ax := a.cross(b)
			if ax.length_squared() > 1e-10 and a.length() > 0.05:
				axis = ax.normalized()
				# the shoulders move ~ angle x their distance from the joint, towards the hands
				want = minf(need / a.length() * LEAN_GAIN, deg_to_rad(LEAN_MAX_DEG))
			# still short with the lean and the turn at their limits (a bike's far grip at full lock): the body
			# slides towards it on the seat, up to SLIDE_MAX
			var rot := Basis(axis, want) * tw
			var worst := 0.0
			for s in sh:
				var shs: Vector3 = pivot + rot * ((sh[s] as Vector3) - pivot)
				var short := shs.distance_to(tg[s]) - LEAN_REACH * _arm_len(s)
				if short > worst:
					worst = short
					var d: Vector3 = (tg[s] as Vector3) - shs
					d -= up * d.dot(up)
					want_slide = d.normalized() * minf(short * SLIDE_GAIN, SLIDE_MAX) if d.length() > 1e-4 else Vector3.ZERO
	var k := 1.0 - exp(-maxf(delta, 0.0) * LEAN_RATE)
	_lean = lerpf(_lean, want, k) if want < _lean else want
	_twist = lerpf(_twist, want_twist, k) if absf(want_twist) < absf(_twist) else want_twist
	_lean_axis = axis
	lean_deg = rad_to_deg(_lean)
	twist_deg = rad_to_deg(_twist)
	_slide = _slide.lerp(want_slide, k) if want_slide.length() < _slide.length() else want_slide
	slide_m = _slide.length()
	if slide_m > 1e-4:
		var rb: int = _b["SKEL_ROOT"]
		skel.set_bone_pose_position(rb, skel.get_bone_pose_position(rb) + _to_local_dir(skel, rb, _slide))
	if _lean > 1e-4 or absf(_twist) > 1e-4:
		var g := skel.get_bone_global_pose(sp)
		TwoBoneIK._set_global(skel, sp, Transform3D(Basis(_lean_axis, _lean) * Basis(up, _twist) * g.basis, g.origin))

## A controller without tracking (behind the head, out of the cameras' view, put down): round 5 dropped the arm to
## the clip's pose at once and snapped it back on the next tracked frame. The hand now holds its last place on the
## body for LOST_HOLD s, then eases to the clip's pose over LOST_EASE s; tracking back, the switch ease takes it to
## the controller.
const LOST_HOLD := 0.5
const LOST_EASE := 0.35
var _lost_t := {}

var _held_lost := {}

func _untracked(skel: Skeleton3D, s: String, delta: float) -> void:
	var first := float(_lost_t.get(s, 0.0)) <= 0.0
	var lt: float = float(_lost_t.get(s, 0.0)) + delta
	_lost_t[s] = lt
	var hi: int = _b["SKEL_%s_Hand" % s]
	var anim := Transform3D(skel.get_bone_global_pose(hi).basis.orthonormalized(), skel.get_bone_global_pose(hi).origin)
	if first and _last_hand.has(s):
		_held_lost[s] = _last_hand[s]
	if LEGACY or not _held_lost.has(s) or lt > LOST_HOLD + LOST_EASE:
		# the clip's own arm
		_src[s] = "" if LEGACY else "anim"
		_last_hand[s] = anim
		probe[s] = {"elbow": skel.get_bone_global_pose(_b["SKEL_%s_Forearm" % s]).origin,
			"shoulder": skel.get_bone_global_pose(_b["SKEL_%s_UpperArm" % s]).origin, "hand": anim.origin}
		return
	var held: Transform3D = _held_lost[s]
	var k := smoothstep(0.0, 1.0, clampf((lt - LOST_HOLD) / LOST_EASE, 0.0, 1.0))
	var tgt := Transform3D(Basis(held.basis.get_rotation_quaternion().slerp(anim.basis.get_rotation_quaternion(), k)),
		held.origin.lerp(anim.origin, k))
	_src[s] = "lost"
	_switch_t[s] = SWITCH_TIME
	_solve_arm(skel, s, tgt.origin, tgt.basis, delta)
	_last_hand[s] = tgt

func _arm_len(s: String) -> float:
	var l: Array = _len.get(s, [0.3, 0.27])
	return float(l[0]) + float(l[1])

## Round 5's arm solve (QC_IK_LEGACY=1, for comparison only).
func _legacy_arm(skel: Skeleton3D, s: String, target: Vector3, hand_basis: Basis) -> void:
	var shoulder := skel.get_bone_global_pose(_b["SKEL_%s_UpperArm" % s]).origin
	var ib := skel.global_basis.inverse()
	var down_s := (ib * Vector3.DOWN).normalized()
	var back_s := (ib * body.global_basis.z).normalized()
	var out_s := _outward(skel, s)
	var pole := shoulder + down_s + back_s * 0.35 + out_s * 0.45
	var fore_len := float(_len[s][1])
	var fz := hand_basis * (_hand_local[s] as Basis) * Vector3.BACK
	fz -= down_s * fz.dot(down_s)
	if fz.length_squared() > 1e-6:
		var hint := target - fz.normalized() * fore_len + down_s * 0.15 + out_s * 0.05
		pole = pole.lerp(hint, 0.35)
	TwoBoneIK.solve(skel, _b["SKEL_%s_UpperArm" % s], _b["SKEL_%s_Forearm" % s], _b["SKEL_%s_Hand" % s],
		target, pole, hand_basis)
	var e := skel.get_bone_global_pose(_b["SKEL_%s_Forearm" % s]).origin
	probe[s] = {"elbow": e, "shoulder": shoulder, "hand": skel.get_bone_global_pose(_b["SKEL_%s_Hand" % s]).origin,
		"hinge_err": _hinge_err(skel, s)}

## The arm to `target` (the hand bone's place) with the hand's basis, skeleton space (round 6).
func _solve_arm(skel: Skeleton3D, s: String, target: Vector3, hand_basis: Basis, delta: float) -> void:
	var ui: int = _b["SKEL_%s_UpperArm" % s]
	var fi: int = _b["SKEL_%s_Forearm" % s]
	var hi: int = _b["SKEL_%s_Hand" % s]
	var ci: int = _b.get("SKEL_%s_Clavicle" % s, -1)
	var L := _arm_len(s)
	var ib := skel.global_basis.inverse()
	var up_s := (ib * Vector3.UP).normalized()
	var k_rate := 1.0 - exp(-maxf(delta, 0.0) * CLAV_RATE)
	# --- the shoulder follows a high or far reach (the clavicle turned about its own joint)
	if ci >= 0:
		var gc := skel.get_bone_global_pose(ci)
		var sh0 := skel.get_bone_global_pose(ui).origin
		var rel := target - sh0
		var demand := maxf(clampf((rel.length() / L - CLAV_REACH) / (1.0 - CLAV_REACH), 0.0, 1.0),
			clampf(rel.dot(up_s) / (0.5 * L), 0.0, 1.0))
		var ck: float = lerpf(float(_clav_k.get(s, demand)), demand, k_rate)
		_clav_k[s] = ck
		var v := sh0 - gc.origin
		var w := target - gc.origin
		var ax := v.cross(w)
		if ck > 1e-3 and ax.length_squared() > 1e-10:
			var ang := minf(v.angle_to(w), deg_to_rad(CLAV_MAX_DEG)) * ck
			TwoBoneIK._set_global(skel, ci, Transform3D(Basis(ax.normalized(), ang) * gc.basis, gc.origin))
	var gu := skel.get_bone_global_pose(ui)
	var a := gu.origin
	var l1 := float(_len[s][0])
	var l2 := float(_len[s][1])
	var raw := a.distance_to(target)
	var dir := (target - a) / raw if raw > 1e-5 else (skel.get_bone_global_pose(hi).origin - a).normalized()
	# --- soft reach: d follows raw up to SOFT_REACH x L, then eases towards MAX_REACH x L
	var d0 := SOFT_REACH * L
	var dmax := MAX_REACH * L
	var d := raw
	if raw > d0:
		d = d0 + (dmax - d0) * (1.0 - exp(-(raw - d0) / (dmax - d0)))
	d = maxf(d, absf(l1 - l2) + 1e-3)
	# --- elbow direction, smoothed, kept off the reach line
	var hand_fwd := (hand_basis * (_hand_local[s] as Basis)).z.normalized()   # wrist -> knuckles
	var want := _elbow_dir(skel, s, a, target, dir, hand_fwd, L, l2)
	var prev: Vector3 = _pd.get(s, want)
	prev = (prev - dir * prev.dot(dir))
	if prev.length_squared() < 1e-6:
		prev = want
	prev = prev.normalized()
	var pd := prev.slerp(want, 1.0 - exp(-maxf(delta, 0.0) * POLE_RATE)) if prev.dot(want) > -0.999 else want
	pd = (pd - dir * pd.dot(dir)).normalized()
	_pd[s] = pd
	# --- the triangle
	var cos_a := clampf((l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d), -1.0, 1.0)
	var b := a + dir * (cos_a * l1) + pd * (sqrt(maxf(0.0, 1.0 - cos_a * cos_a)) * l1)
	var c := a + dir * d
	var n := pd.cross(dir).normalized()   # the bend's normal (= upper x fore for a bent elbow)
	var ud := (b - a).normalized()
	var fd := (c - b).normalized()
	var gf := skel.get_bone_global_pose(fi)
	var hinge: Array = _hinge.get(s, [])
	var bu: Basis
	var bf: Basis
	if hinge.size() == 2:
		# both bones turned so their measured hinge lies along the bend's normal (no roll left from the clip)
		var du := skel.get_bone_pose_position(fi).normalized()       # the forearm along the upper arm (local)
		var df := skel.get_bone_pose_position(hi).normalized()       # the hand along the forearm (local)
		bu = _frame2(ud, n) * _frame2(du, hinge[0]).inverse()
		bf = _frame2(fd, n) * _frame2(df, hinge[1]).inverse()
	else:
		bu = Basis(TwoBoneIK._arc((gf.origin - a).normalized(), ud)) * gu.basis
		var cur := (Basis(TwoBoneIK._arc((gf.origin - a).normalized(), ud)) * (skel.get_bone_global_pose(hi).origin - gf.origin)).normalized()
		bf = Basis(TwoBoneIK._arc(cur, fd)) * Basis(TwoBoneIK._arc((gf.origin - a).normalized(), ud)) * gf.basis
	# how far each child joint sits from where its parent bone's own frame puts it (a basis that does not point the
	# bone at its child would draw the upper arm's skin one way and the forearm another: "disjointed")
	var jerr := maxf((bu.inverse() * (b - a) - skel.get_bone_pose_position(fi)).length(),
		(bf.inverse() * (c - b) - skel.get_bone_pose_position(hi)).length())
	TwoBoneIK._set_global(skel, ui, Transform3D(bu, a))
	TwoBoneIK._set_global(skel, fi, Transform3D(bf, b))
	TwoBoneIK._set_global(skel, hi, Transform3D(hand_basis, c))
	probe[s] = {"elbow": skel.get_bone_global_pose(fi).origin, "shoulder": a, "hand": skel.get_bone_global_pose(hi).origin,
		"normal": n, "target": target, "joint_err": jerr, "hinge_err": _hinge_err(skel, s)}

## The angle (deg) between the upper arm's hinge (its measured bend axis, VrBodyIK._hinge) and the arm's actual bend
## normal: how far the elbow's skin folds off the way the joint bends; -1 for a nearly straight arm.
func _hinge_err(skel: Skeleton3D, s: String) -> float:
	var hinge: Array = _hinge.get(s, [])
	if hinge.size() != 2:
		return -1.0
	var gu := skel.get_bone_global_pose(_b["SKEL_%s_UpperArm" % s])
	var e := skel.get_bone_global_pose(_b["SKEL_%s_Forearm" % s]).origin
	var h := skel.get_bone_global_pose(_b["SKEL_%s_Hand" % s]).origin
	var n := (e - gu.origin).cross(h - e)
	if n.length() < sin(deg_to_rad(15.0)) * (e - gu.origin).length() * (h - e).length():
		return -1.0
	return rad_to_deg((gu.basis * (hinge[0] as Vector3)).normalized().angle_to(n.normalized()))

## Orthonormal basis with x along `x` and y along `y` made orthogonal to it.
static func _frame2(x: Vector3, y: Vector3) -> Basis:
	var xx := x.normalized()
	var yy := (y - xx * y.dot(xx)).normalized()
	return Basis(xx, yy, xx.cross(yy))

## Where the elbow points (unit, skeleton space, perpendicular to the reach `dir`): see ELBOW_*.
func _elbow_dir(skel: Skeleton3D, s: String, a: Vector3, target: Vector3, dir: Vector3, hand_fwd: Vector3,
		L: float, l2: float) -> Vector3:
	var ib := skel.global_basis.inverse()
	var up := (ib * Vector3.UP).normalized()
	var back := (ib * body.global_basis.z)
	back = (back - up * back.dot(up)).normalized()
	var out := _outward(skel, s)
	var rel := (target - a) / L
	var high := clampf(rel.dot(up) + 0.2, 0.0, 1.2)
	var across := clampf(-rel.dot(out), 0.0, 1.0)
	var low := 1.0 - clampf(rel.dot(up) + 0.3, 0.0, 1.0)
	var base := -up * ELBOW_DOWN + out * (ELBOW_OUT + ELBOW_OUT_HIGH * high + ELBOW_OUT_ACROSS * across) + back * (ELBOW_BACK * low)
	var p := base - dir * base.dot(dir)
	if p.length_squared() < 1e-6:
		p = out - dir * out.dot(dir)
	p = p.normalized()
	# the forearm in line with the hand while the hand points along the reach
	var e := (target - hand_fwd * l2) - a
	var pe := e - dir * e.dot(dir)
	if pe.length() > 0.02 * L:
		var hn := pe.normalized()
		var w := ELBOW_FROM_HAND * clampf(hand_fwd.dot(dir) * 1.5, 0.0, 1.0) * clampf((hn.dot(p) + 0.2) / 0.6, 0.0, 1.0)
		p = (p * (1.0 - w) + hn * w)
		p = (p - dir * p.dot(dir)).normalized()
	return p

## Direction from the spine to this side's shoulder (skeleton space), current pose.
func _outward(skel: Skeleton3D, s: String) -> Vector3:
	var sh := skel.get_bone_global_pose(_b["SKEL_%s_UpperArm" % s]).origin
	var pel := skel.get_bone_global_pose(_b["SKEL_Pelvis"]).origin
	var o := sh - pel
	o.y = 0.0
	return o.normalized()

func _to_local_dir(skel: Skeleton3D, bone: int, v: Vector3) -> Vector3:
	var p := skel.get_bone_parent(bone)
	return v if p < 0 else skel.get_bone_global_pose(p).basis.inverse() * v
