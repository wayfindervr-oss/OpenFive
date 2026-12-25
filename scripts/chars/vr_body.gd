class_name VrBody
extends Node3D
## Full-body avatar for the XR rig: a PedAvatar whose
##   * head bone follows the HMD orientation (the head, hair and teeth are
##     hidden in the player's own view but still cast shadows),
##   * hands follow the controllers through two-bone arm IK (elbows to a pole
##     below and behind the shoulders),
##   * legs play the locomotion blend from the body's own horizontal speed
##     (stick and room-scale walking alike); when the head goes below the
##     animated head height (crouching, sitting) the hips drop and two-bone leg
##     IK keeps the feet where the animation put them,
##   * body yaw follows the head with a dead zone while standing, and turns
##     towards the direction of travel while moving.
## Comfort: this node only reads the head and controller nodes; it never moves
## the XR origin or the camera, and no animation drives the view.
##
## Place it as a child of the player body (not of the XR origin):
##   body = VrBody.new(); player.add_child(body); body.setup("player_zero", head, left_hand, right_hand)

const DEAD_ZONE := deg_to_rad(45.0)       ## head yaw the body tolerates before turning
const IDLE_TURN_SPEED := deg_to_rad(240.0)  ## when catching up with the head
const MOVE_TURN_SPEED := deg_to_rad(400.0)  ## towards the direction of travel
const MOVE_SPEED_MIN := 0.25               ## m/s below which the body counts as standing
const NECK_BACK := 0.10                    ## eyes are this far in front of the neck pivot
const NECK_BACK_FIRST_PERSON := 0.22       ## first person: body further back so the eyes clear the collar
const CROUCH_DEAD_BAND := 0.06             ## head dips smaller than this keep the legs straight
const EYE_ABOVE_HEAD_BONE := 0.07          ## eye height above SKEL_Head
const MAX_CROUCH := 0.75                   ## largest hip drop (m)
const WRIST_BEHIND_GRIP := 0.075           ## controller aim origin -> wrist, along the controller's +Z (no grip pose)
## OpenXR grip pose (origin in the fist, -Z through it from the little finger to
## the thumb, +X the palm normal: into the right palm, out of the left; +Y back
## along the hand towards the wrist): the wrist (SKEL_x_Hand) sits this far back
## along +Y and towards the back of the hand
const GRIP_WRIST_BACK := 0.085
const GRIP_WRIST_SIDE := 0.025
const FP_CLIP_RADIUS := 0.30               ## first person: no body drawn within this of the eyes (below them)
## first-person head anchoring (VrBodyIK): the animated SKEL_Head is moved under
## the eyes horizontally (the eyes are this far in front of / above the bone), so
## a leaning walk or run never puts the chest or shoulders in front of the view
const EYE_FORWARD_OF_HEAD := 0.09
const HEAD_ANCHOR_MAX := 0.40              ## m, on foot
const HEAD_ANCHOR_MAX_SEATED := 0.30       ## m, seated: leaning in the seat (the seat clip's head is not on the driver's eye)

var avatar: PedAvatar
var head: Node3D
var left_hand: Node3D
var right_hand: Node3D
var first_person := true
var arms_enabled := true
var speed := 0.0                           ## smoothed horizontal speed (m/s)
var standing_eye_height := 1.65            ## the rig's calibrated eye height (Player.EYE_HEIGHT)
var crouch := 0.0                          ## current hip drop (m), from the head height
## false while the rig calibrates its eye height (Player._fit_eye_height: the
## first frames of tracking and after a recentre the head height is not yet
## meaningful): no crouch is derived from it meanwhile
var calibrated := true

## Hands placed by a held object (PlayerWeapons: the weapon's grip, WeaponGrip): "R" / "L" -> {"ph": world
## Transform3D of the hand's PH bone (the held object's frame), "loc": PH in the hand bone's frame (skeleton units),
## "fingers": bone -> local rotation}. The arm IK reaches for it instead of the controller's grip pose.
## {"curl": Vector2(grip, trigger)} alone: the hand stays on its controller with its fingers closed that much.
var hand_override: Dictionary = {}
## Hands on the vehicle's steering wheel / handlebar grips while seated as its driver (VrWheelGrip, set each frame):
## "L" / "R" -> {"ph", "loc", "fingers"} as hand_override. A held weapon's hand_override wins for its hand.
var wheel_hold: Dictionary = {}
const WheelGrip := preload("res://scripts/chars/vr_wheel_grip.gd")
var wheel_grip: WheelGrip
## after the arm IK each frame (the hands' final pose: a held object follows the hand where the arm falls short)
signal arms_posed(skel: Skeleton3D)

## "Body: Hands only / Full arms" (pause menu Camera page, QuestPrefs.PREF_FP_BODY; user decision 2026-10-20): in
## first person the arms between the shoulder and the wrist are not drawn (VrBodyHands), the hands and the rest of
## the body are. Default Hands only; `--full-arms` or the row's Full arms draws them whole.
const GROUP := &"qc_vr_body"
var hands_only := false

static func hands_only_pref() -> bool:
	return QuestPrefs.get_prefs().get_value(QuestPrefs.PREF_FP_BODY) == 0

## Every first-person body in the tree (the pause menu row's live hook).
static func apply_hands_only_all(on: bool) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	for n in tree.get_nodes_in_group(GROUP):
		(n as VrBody).set_hands_only(on)

## Hands only (true) or the whole arms (false), for the first-person view; a third-person body keeps its arms.
func set_hands_only(on: bool) -> void:
	hands_only = on and first_person
	if avatar == null or avatar.skeleton == null:
		return
	var meshes: Array = avatar.component_meshes.values() + _script_meshes
	for m in meshes:
		if not is_instance_valid(m):
			continue
		var mi := m as MeshInstance3D
		if mi == null or (String(mi.name).get_slice("_", 0) in PedAvatar.FIRST_PERSON_HIDDEN):
			continue
		if not mi.has_meta(&"qc_full_mesh"):
			mi.set_meta(&"qc_full_mesh", mi.mesh)
		var full: Mesh = mi.get_meta(&"qc_full_mesh")
		var want: Mesh = VrBodyHands.hands_only_mesh_of(mi, full, avatar.skeleton) if hands_only else full
		if mi.mesh != want:
			var mats: Array = []
			for s in mi.get_surface_override_material_count():
				mats.append(mi.get_surface_override_material(s))
			mi.mesh = want
			for s in mini(mats.size(), mi.get_surface_override_material_count()):
				mi.set_surface_override_material(s, mats[s])

var _ik: VrBodyIK
var _last_pos := Vector3.ZERO
var _have_last := false
var _yaw := 0.0

func setup(ped: String, head_node: Node3D, left: Node3D, right: Node3D, first_person_view := true) -> bool:
	head = head_node
	left_hand = left
	right_hand = right
	first_person = first_person_view
	# (once the world's packs are mounted: QuestWorld mounts them over the first seconds)
	var st := Engine.get_main_loop() as SceneTree
	if st != null:
		st.create_timer(10.0, true).timeout.connect(func() -> void: WheelGrip.startup_report())
	# after the player and the vehicle driver have placed the rig this frame (the
	# body read the head a frame late in a moving car: the whole body slid back and
	# forth in the seat and the arms could not reach the controllers)
	process_priority = 100
	avatar = PedAvatar.new()
	avatar.name = "Avatar"
	avatar.fp_clip = first_person
	PedMaterials.ensure_global(PedMaterials.FP_EYE_GLOBAL, RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4.ZERO)
	for g in PedMaterials.FP_ARM_GLOBALS:
		PedMaterials.ensure_global(g, RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4.ZERO)
	add_child(avatar)
	if not avatar.load_ped(ped):
		return false
	avatar.setup_locomotion("own")
	avatar.set_first_person(first_person)
	add_to_group(GROUP)
	set_hands_only(hands_only_pref())
	# Scale the avatar so its eyes are at the rig's standing eye height: the
	# view then sits where the body's eyes are (no chest in the face, hands at
	# the right distance). GTA's protagonists' eyes are 1.70-1.75 m up.
	var hi := avatar.skeleton.find_bone("SKEL_Head")
	if hi >= 0:
		var eye := avatar.root_height + avatar.skeleton.get_bone_global_rest(hi).origin.y + EYE_ABOVE_HEAD_BONE
		avatar.scale = Vector3.ONE * (standing_eye_height / eye)
		print("[vr_body] %s eye height %.3f m -> scale %.3f" % [ped, eye, avatar.scale.x])
	_ik = VrBodyIK.new()
	_ik.name = "VrBodyIK"
	_ik.body = self
	avatar.skeleton.add_child(_ik)
	if avatar.helper_bones:  # the roll bones follow the IK pose, so they run last
		avatar.skeleton.move_child(avatar.helper_bones, -1)
	top_level = true  # yaw and position are ours, not the player's
	_yaw = _head_yaw()
	return true

func _head_yaw() -> float:
	if head == null:
		return 0.0
	var f := -head.global_basis.z
	f.y = 0.0
	if f.length_squared() < 1e-6:
		f = head.global_basis.y  # looking straight down: use the top of the head
		f.y = 0.0
	return atan2(-f.x, -f.z)

func _process(delta: float) -> void:
	if avatar == null or head == null:
		return
	_update_fade(delta)
	_update_head_in_car()
	# first person: the neck, collar and shoulders around the eyes are not drawn
	# (PedMaterials FP_EYE_GLOBAL); the game's first-person view never shows them
	RenderingServer.global_shader_parameter_set(PedMaterials.FP_EYE_GLOBAL,
		Vector4(head.global_position.x, head.global_position.y, head.global_position.z, FP_CLIP_RADIUS if first_person else 0.0))
	if death_hold:
		return   # (the death camera: the body lies where it fell, posed by DeathCamera)
	if scripted:
		_check_drift()
		return
	if _move_clip:
		return   # the rig's own jump / climb places and poses the body (pose_move_clip)
	if seat_node != null:
		_process_seated()
		return
	var hp := head.global_position
	var floor_y: float = (get_parent() as Node3D).global_position.y if get_parent() is Node3D else 0.0
	# speed from the body's own travel (stick + room-scale), smoothed
	var flat := Vector3(hp.x, 0.0, hp.z)
	var v := Vector3.ZERO
	if _have_last and delta > 0.0:
		v = (flat - _last_pos) / delta
	_last_pos = flat
	_have_last = true
	speed = lerpf(speed, v.length(), clampf(delta * 8.0, 0.0, 1.0))
	# yaw: travel direction while moving, head with a dead zone while standing
	var target := _yaw
	var turn := IDLE_TURN_SPEED
	if hand_override.has("R") or hand_override.has("L"):
		# a weapon in hand (combat round 6: "aiming while moving is impossible", 10-19 20:52 playtest 2:57): the body
		# strafes facing the view, as the game's aiming ped faces its aim, instead of turning to the direction of
		# travel, which swung the shoulders away from the gun and left the arms short of it
		target = _head_yaw()
		turn = MOVE_TURN_SPEED
	elif speed > MOVE_SPEED_MIN and v.length() > MOVE_SPEED_MIN:
		target = atan2(-v.x, -v.z)
		turn = MOVE_TURN_SPEED
	else:
		var hy := _head_yaw()
		var diff := wrapf(hy - _yaw, -PI, PI)
		if absf(diff) > DEAD_ZONE:
			target = hy - signf(diff) * DEAD_ZONE * 0.5
	var d := wrapf(target - _yaw, -PI, PI)
	_yaw += clampf(d, -turn * delta, turn * delta)
	var basis_ := Basis(Vector3.UP, _yaw)
	# the neck pivot sits behind the eyes
	var back := NECK_BACK_FIRST_PERSON if first_person else NECK_BACK
	var pivot := hp + basis_ * Vector3(0, 0, back)
	global_transform = Transform3D(basis_, Vector3(pivot.x, floor_y, pivot.z))
	avatar.set_move_speed(speed)
	# crouch from the eye height above the floor (independent of the avatar's own height)
	crouch = clampf(standing_eye_height - (hp.y - floor_y) - CROUCH_DEAD_BAND, 0.0, MAX_CROUCH) if calibrated else 0.0

# -- driven by the story scripts (ScriptHost) -------------------------------------------
## true while a script plays a clip on the player (a synchronized scene, TASK_PLAY_ANIM):
## the body takes the clip's pose and stands where the clip's mover puts it; IK, the
## locomotion blend and head-follow are suspended.
##
## Comfort (a documented VR-forced difference from the game, which moves its camera with the
## clip): the view never moves with the clip. When a scene takes the player the view fades to
## black (FADE_TIME), the rig is placed so the view stands at the body's head for the clip's
## start pose (facing the body's heading), and it fades in; the body then plays while the view
## stays put. If the body's head drifts more than DRIFT_MAX from the view (horizontally), a
## quick fade re-places the view at the head. At the clip's end: fade, place the rig at the
## clip's end pose, fade in, and the body is the player's again. These are the only times
## VrBody moves the rig (its parent), always behind black.
var scripted := false
const FADE_TIME := 0.25                ## seconds to black (and back)
const DRIFT_MAX := 0.75                ## m between the body's head and the view before a re-place
var fade_alpha := 0.0                  ## 0 clear .. 1 black
var _fade_dir := 0                     ## +1 to black, -1 to clear, 0 idle
var _at_black := Callable()            ## run once when black, then the fade clears
var _fade_quad: MeshInstance3D
var _ending := false
var _end_feet = null                   ## Transform3D: where the player stands when the clip ends
var script_model := ""                 ## ped model of the script outfit ("" = the default outfit)
var _script_player: AnimationPlayer
var _script_face: AnimationPlayer
var _script_meshes := []
var _script_outfit := {}               ## the outfit _script_meshes are (apply_script_outfit)
## 12-24: QC_OLD_OUTFIT_EACH=1: every apply rebuilds, and ScriptHost applies at each SET_PED_COMPONENT_VARIATION
static var OLD_OUTFIT_EACH := OS.get_environment("QC_OLD_OUTFIT_EACH") == "1"
static var outfit_applies := 0         ## (tests) outfits built so far
var _script_clip := ""
var _script_face_clip := ""

## The script's outfit for the player (SET_PED_COMPONENT_VARIATION on the player ped): the
## component parts of gamedata/peds/<model> on this avatar's skeleton (same bone order),
## replacing its default-outfit meshes. outfit: component -> [drawable, texture, palette].
## False when the model's parts are not exported (the default outfit stays).
func apply_script_outfit(model: String, outfit: Dictionary) -> bool:
	if avatar == null or not ScriptPed.exists(model):
		return false
	# 12-24: the outfit it already wears (the scripts set the same clothes again at a respawn and a mission restart)
	if not OLD_OUTFIT_EACH and model == script_model and outfit == _script_outfit \
			and _script_meshes.all(func(m: Variant) -> bool: return is_instance_valid(m)):
		return true
	outfit_applies += 1
	var t0 := Time.get_ticks_usec()
	# The outgoing parts give up their names first. They stay in the tree until the end of the frame (queue_free), and
	# the scripts set an outfit one component at a time (free roam: a dozen SET_PED_COMPONENT_VARIATIONs in one frame,
	# each a re-apply): a new part added under a name still taken was renamed "@MeshInstance3D@n", and every check
	# here goes by the name's slot. The head, hair and teeth then counted as body: drawn in the view, shadow on, and
	# left in the car (the 10-29 headset: Michael's own head and hair filling a landstalker's windshield).
	var old_names := {}
	for mi in _script_meshes:
		if is_instance_valid(mi):
			old_names[mi] = mi.name
			mi.name = "qc_old_%d" % mi.get_instance_id()
	var meshes := []
	for c in outfit:
		var o: Array = outfit[c]
		# the first-person neck / collar clip near the eyes, as the default outfit (PedAvatar.fp_clip)
		meshes.append_array(ScriptPed.slot_meshes(model, int(c), o[0], o[1], avatar.skeleton, "high", avatar.fp_clip))
	if meshes.is_empty():
		for mi in old_names:
			mi.name = old_names[mi]
		return false
	for mi in old_names:
		_head_layers.erase(mi)
		mi.queue_free()
	for mi in avatar.component_meshes.values():
		(mi as MeshInstance3D).visible = false
		_skin_bound(mi as MeshInstance3D, false)   # (hidden for good: the scripts' outfit replaces the default parts)
	_script_meshes = meshes
	script_model = model
	_script_outfit = outfit.duplicate(true)
	for mi in meshes:
		var slot := String(mi.name).get_slice("_", 0)
		if first_person and slot in PedAvatar.FIRST_PERSON_HIDDEN:
			(mi as MeshInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	set_hands_only(hands_only)
	if head_in_car_hidden:
		set_head_in_car(true)   # (the outfit's own head meshes too)
	FrameProbe.add("player.outfit", Time.get_ticks_usec() - t0)
	return true

## Poses the body at t seconds of an exported clip (face at face_t of its baked facial
## clip) and stands it at `world` (the GTA ped root in Godot space: scene origin x mover).
func pose_scripted(dict_name: String, clip: String, t: float, face_t: float, world: Transform3D) -> bool:
	if avatar == null:
		return false
	if _ending:
		return true  # fading out at the clip's end: hold the last pose
	# a dictionary still streaming in: the body stays the player's until it is (never read on this thread; memory
	# round 10-31)
	if (_script_player == null or not _script_player.has_animation_library(ClipDicts.lib_name(dict_name))) \
			and not ClipDicts.ready(dict_name):
		return false
	if not scripted:
		_move_clip = false
		scripted = true
		_fade_then(_place_view_at_head.bind(true))
		if _ik:
			_ik.active = false
		if avatar.anim_tree:
			avatar.anim_tree.active = false
		if _script_player == null:
			_script_player = AnimationPlayer.new()
			_script_player.name = "ScriptClip"
			avatar.model.add_child(_script_player)
			_script_player.root_node = _script_player.get_path_to(avatar.skeleton.get_parent())
			_script_player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	var lib_key := ClipDicts.lib_name(dict_name)
	if not _script_player.has_animation_library(lib_key):
		_script_player.add_animation_library(lib_key, ClipDicts.library(dict_name))
	var key := "%s/%s" % [lib_key, ClipDicts.lib_name(clip)]
	if not _script_player.has_animation(key):
		return false
	if _script_clip != key:
		_script_clip = key
		_script_player.play(key)
	_script_player.seek(t, true)
	_pose_face(dict_name, clip, face_t)
	# the avatar's root sits root_height (scaled) above this node: put the clip's root on `world`
	var lift := avatar.root_height * avatar.scale.y
	global_transform = Transform3D(Basis(Vector3.UP, world.basis.get_euler().y), world.origin - Vector3(0.0, lift, 0.0))
	return true

## The player's own jump, vault or climb (Player.jump): the body plays the clip at `t`, its ped root on `world`, while
## the rig moves (no fade, no view placement: the view travels with the rig the player moved); the head and the arms
## keep following the headset and the controllers (the IK stays on), the locomotion blend is off until end_move_clip().
var _move_clip := false

func pose_move_clip(dict_name: String, clip: String, t: float, world: Transform3D) -> bool:
	if avatar == null or scripted or seat_node != null:
		return false
	if _script_player == null:
		_script_player = AnimationPlayer.new()
		_script_player.name = "ScriptClip"
		avatar.model.add_child(_script_player)
		_script_player.root_node = _script_player.get_path_to(avatar.skeleton.get_parent())
		_script_player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	# a library of only the clips the rig plays ("qc_move"): ClipDicts.library would load the whole dictionary
	# (move_climb: 100 clips) in the frame of the first jump
	var lib_key := "qc_move"
	if not _script_player.has_animation_library(lib_key):
		_script_player.add_animation_library(lib_key, AnimationLibrary.new())
	var lib := _script_player.get_animation_library(lib_key)
	var an := ClipDicts.lib_name("%s__%s" % [dict_name, clip])
	if not lib.has_animation(an):
		var a := ClipDicts.animation(dict_name, clip)
		if a == null:
			return false
		lib.add_animation(an, a)
	var key := "%s/%s" % [lib_key, an]
	if not _move_clip:
		_move_clip = true
		if avatar.anim_tree:
			avatar.anim_tree.active = false
	if _script_clip != key:
		_script_clip = key
		_script_player.play(key)
	_script_player.seek(t, true)
	var lift := avatar.root_height * avatar.scale.y
	global_transform = Transform3D(Basis(Vector3.UP, world.basis.get_euler().y), world.origin - Vector3(0.0, lift, 0.0))
	_yaw = world.basis.get_euler().y
	crouch = 0.0
	return true

func end_move_clip() -> void:
	if not _move_clip:
		return
	_move_clip = false
	_script_clip = ""
	if _script_player:
		_script_player.stop()
	if avatar and avatar.anim_tree and seat_node == null and not scripted:
		avatar.anim_tree.active = true
	_have_last = false

func _pose_face(dict_name: String, clip: String, face_t: float) -> void:
	var model := script_model if script_model != "" else avatar.ped_name
	var a := ClipDicts.facial_streamed(dict_name, clip, model, [false])   # (null until it has streamed in)
	if a == null:
		return
	if _script_face == null:
		_script_face = AnimationPlayer.new()
		_script_face.name = "ScriptFace"
		avatar.model.add_child(_script_face)
		_script_face.root_node = _script_face.get_path_to(avatar.skeleton.get_parent())
		_script_face.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
		_script_face.add_animation_library("", AnimationLibrary.new())
	var key := ClipDicts.lib_name("%s__%s" % [dict_name, clip])
	var lib := _script_face.get_animation_library("")
	if not lib.has_animation(key):
		lib.add_animation(key, a)
	if _script_face_clip != key:
		_script_face_clip = key
		_script_face.play(key)
	_script_face.seek(minf(face_t, a.length), true)

## The clip has ended. With `feet` (the player's feet at the clip's end pose): fade, place the
## rig there, fade in, then give the body back. Without: give it back at once (a task cleared).
func end_scripted(feet = null) -> void:
	if not scripted or _ending:
		return
	if feet is Transform3D:
		_ending = true
		_end_feet = feet
		_fade_then(_finish_end)
		return
	_release()

func _finish_end() -> void:
	var f: Transform3D = _end_feet
	_place_view(f.origin, f.origin.y, f.basis.get_euler().y)
	_ending = false
	_end_feet = null
	_release()

## Back to the player's own body (IK, locomotion, head-follow).
func _release() -> void:
	scripted = false
	_script_clip = ""
	_script_face_clip = ""
	if _script_player:
		_script_player.stop()
	if _script_face:
		_script_face.stop()
	if _ik:
		_ik.active = true
	if avatar and avatar.anim_tree:
		avatar.anim_tree.active = true
	_yaw = _head_yaw()

## WASTED / BUSTED (DeathCamera, the 11-07 playtest): the body stays where it is in the world while the view rises
## over it (top level: the rig moves without it), the IK and the locomotion off (the caller plays the death clip on
## the avatar), its head and hair drawn (seen from outside). Off: the body is the player's again (under the head).
var death_hold := false
func hold_for_death(on: bool) -> void:
	if on == death_hold or avatar == null:
		return
	death_hold = on
	var gt := global_transform
	top_level = on
	if on:
		global_transform = gt
	if _ik:
		_ik.active = not on
	if avatar.anim_tree:
		avatar.anim_tree.active = not on
	avatar.set_first_person(first_person and not on)
	if not on:
		_have_last = false
		_yaw = _head_yaw()

## An artificial turn of the rig (smooth / snap turn, mouse): the body turns
## with it at once instead of waiting for the head to leave the dead zone.
func turn_by(angle: float) -> void:
	_yaw = wrapf(_yaw + angle, -PI, PI)

## Skeleton-space target for the head bone: desired position of SKEL_Head and its basis.
func head_target(skel: Skeleton3D) -> Transform3D:
	var inv := skel.global_transform.affine_inverse()
	var eye := head.global_transform
	var head_pos := eye.origin + eye.basis * Vector3(0, -EYE_ABOVE_HEAD_BONE, EYE_FORWARD_OF_HEAD)
	return Transform3D(inv.basis * eye.basis, inv * head_pos)

## World grip pose of a controller (see GRIP_WRIST_*): the XR tracker's "grip"
## pose (the action map's grip_pose) when it is tracked; nodes with the meta
## "grip_pose" (desktop proxies) are grip poses themselves. Null: only the
## node's own (aim) pose is known.
func grip_pose(ctrl: Node3D) -> Variant:
	if ctrl == null:
		return null
	if ctrl.has_meta("grip_pose"):
		return ctrl.global_transform
	if ctrl is XRController3D:
		var tr := XRServer.get_tracker((ctrl as XRController3D).tracker) as XRPositionalTracker
		if tr != null:
			var p := tr.get_pose(&"grip")
			if p != null and p.has_tracking_data:
				var origin := ctrl.get_parent() as Node3D
				return (origin.global_transform if origin else Transform3D.IDENTITY) * p.get_adjusted_transform()
	return null

## Skeleton-space wrist target of a controller: position, and the hand's frame as
## (x: little finger -> index side, z: wrist -> knuckles) in the basis columns x / z.
func hand_target(skel: Skeleton3D, ctrl: Node3D, left: bool) -> Transform3D:
	var inv := skel.global_transform.affine_inverse()
	var gp: Variant = grip_pose(ctrl)
	if gp is Transform3D:
		var g: Transform3D = gp
		# the back of the hand: -X for the left hand (+X leaves its palm), +X for the right
		var back := g.basis.x.normalized() * (-1.0 if left else 1.0)
		var wrist := g.origin + g.basis.y.normalized() * GRIP_WRIST_BACK + back * GRIP_WRIST_SIDE
		# little finger -> index: up the fist (-Z); wrist -> knuckles: forward (-Y)
		var side := -g.basis.z
		var fwd := -g.basis.y
		return Transform3D(Basis(inv.basis * side, inv.basis * g.basis.x, inv.basis * fwd), inv * wrist)
	var a := ctrl.global_transform
	var w := a.origin + a.basis * Vector3(0, 0, WRIST_BEHIND_GRIP)
	# aim pose: +Y towards the index finger, -Z along the knuckles
	return Transform3D(Basis(inv.basis * a.basis.y, inv.basis * a.basis.x, inv.basis * -a.basis.z), inv * w)

## World transform of the hand bone (SKEL_L/R_Hand) where the arm IK puts it for a controller with nothing held
## (hand_target and the hand's measured frame): the real hand's place on the controller. A held object's grip is
## fitted to it (PlayerWeapons: the weapon in this hand as the game's first-person clip holds it). null until the
## IK has measured the skeleton.
func hand_world(ctrl: Node3D, left: bool) -> Variant:
	if avatar == null or avatar.skeleton == null or _ik == null or not _ik._ready_bones or ctrl == null:
		return null
	var skel := avatar.skeleton
	var t := hand_target(skel, ctrl, left)
	var hb := TwoBoneIK.frame(t.basis.x, t.basis.z) * (_ik._hand_local["L" if left else "R"] as Basis).inverse()
	return skel.global_transform * Transform3D(hb, t.origin)

## Grip and trigger of a controller, 0..1 (desktop proxies: metas "grip" / "trigger").
func hand_input(ctrl: Node3D) -> Vector2:
	if ctrl == null:
		return Vector2.ZERO
	if ctrl is XRController3D:
		var c := ctrl as XRController3D
		return Vector2(c.get_float(&"grip"), c.get_float(&"trigger"))
	return Vector2(float(ctrl.get_meta("grip", 0.0)), float(ctrl.get_meta("trigger", 0.0)))

# -- the head in a vehicle -----------------------------------------------------------------
## First person, the head, hair, teeth and beard are never drawn in the player's view (PedAvatar.set_first_person:
## shadows only, so the body's shadow on the ground keeps its head). In a vehicle (seated, and through the entry and
## exit clips) they leave the shadow pass too: free roam 10-28 (2), the headset's tailgater at 19:00 had dark
## scribbles over the windshield, the A-pillar and the passenger side: the hair cards' shadow, cast from inside the
## head (the VR eyes are in it) onto the cabin and glass within a metre, the low sun through the side window. The
## game's first-person camera is not inside a shadow-casting head (FORCED by VR: the view is the head). Render layer
## 0 (nothing draws it, no shadow pass culls it in) rather than `visible`, which a script outfit uses for the default
## meshes. Mirrors: no camera of ours draws the player in a car (none to keep).
var head_in_car_hidden := false
var _head_layers := {}   ## MeshInstance3D -> its layers while hidden

func _head_meshes() -> Array:
	var out: Array = []
	if avatar == null:
		return out
	for slot in PedAvatar.FIRST_PERSON_HIDDEN:
		if avatar.component_meshes.has(slot):
			out.append(avatar.component_meshes[slot])
	for mi in _script_meshes:
		if is_instance_valid(mi) and String(mi.name).get_slice("_", 0) in PedAvatar.FIRST_PERSON_HIDDEN:
			out.append(mi)
	return out

func _update_head_in_car() -> void:
	var want := first_person and seat_node != null and is_instance_valid(seat_node)
	if want == head_in_car_hidden:
		return
	set_head_in_car(want)

## Main-thread round 4 (11-10): a mesh of the body that is not drawn in any pass leaves the skeleton. The body's
## skeleton is posed every frame (the arms' IK), and every bind of every skin bound to it is sent to the renderer at
## each pose (one command a bone), drawn or not: the default outfit's parts hidden under the scripts' outfit, and in
## a vehicle the head, hair and teeth (their render layers are 0 there; the head's skin is the skeleton's largest).
## Bound again when it is drawn again (the skeleton sends the pose in the same frame). QC_OLD_BODY_SKIN_BIND=1: all
## bound, as before.
static var OLD_SKIN_BIND := OS.get_environment("QC_OLD_BODY_SKIN_BIND") == "1"

func _skin_bound(m: MeshInstance3D, on: bool) -> void:
	if OLD_SKIN_BIND or m == null:
		return
	if not m.has_meta(&"qc_skel"):
		if on:
			return
		m.set_meta(&"qc_skel", m.skeleton)
	var want: NodePath = m.get_meta(&"qc_skel") if on else NodePath()
	if m.skeleton != want:
		m.skeleton = want

func set_head_in_car(on: bool) -> void:
	head_in_car_hidden = on
	if on:
		for mi in _head_meshes():
			var m := mi as MeshInstance3D
			if not _head_layers.has(m):
				_head_layers[m] = m.layers
			m.layers = 0
			if m.visible:
				_skin_bound(m, false)
	else:
		for m in _head_layers:
			if is_instance_valid(m):
				(m as MeshInstance3D).layers = int(_head_layers[m])
				if (m as MeshInstance3D).visible:
					_skin_bound(m as MeshInstance3D, true)
		_head_layers.clear()
	print("[vr_body] head %s (in a vehicle: %s)" % ["out of the shadow pass" if on else "shadows only", on])

# -- seated in a vehicle -------------------------------------------------------------------
## The vehicle the body sits in (null: on foot). Seated, the body is fixed to the seat
## and faces the vehicle's forward (it does not follow the head's yaw or the vehicle's
## travel), plays the seat's sitting clip (the layout's clip set, e.g. veh@std@ds@base
## sit; no locomotion), and only the head turns and the arms reach for the controllers.
var seat_node: Node3D
var seat_local := Vector3.ZERO      ## seat bone, in seat_node's frame (Godot axes)
var _seat_player: AnimationPlayer

## Sits the body on `seat` (seat bone position in the node's frame), playing dict/clip.
## `driver`: the body is the vehicle's driver (its hands go on the wheel / handlebars: VrWheelGrip).
func sit_in(node: Node3D, seat: Vector3, dict_name: String, clip := "sit", driver := true) -> void:
	if avatar == null:
		return
	seat_node = node
	seat_local = seat
	wheel_hold.clear()
	wheel_grip = null
	if driver and node is GtaVehicleModel:
		var wg := WheelGrip.new()
		if wg.setup(self, node as GtaVehicleModel, dict_name):
			wheel_grip = wg
			print("[vr_wheel] %s: hands on the %s, clip %s" % [(node as GtaVehicleModel).model_name, wg.kind, wg.clip_name])
		else:
			print("[vr_wheel] %s: off (%s), seat %s" % [(node as GtaVehicleModel).model_name, wg.why, dict_name])
	speed = 0.0
	crouch = 0.0
	end_move_clip()
	if avatar.anim_tree:
		avatar.anim_tree.active = false
	var a: Animation = ClipDicts.animation(dict_name, clip) if dict_name != "" else null
	if a == null:
		a = ClipDicts.animation("veh@std@ds@base", "sit")
	if a == null:
		push_warning("VrBody: no sitting clip %s/%s (gamedata/anims/<seat dict> missing from the packs)" % [dict_name, clip])
		return
	if _seat_player == null:
		_seat_player = AnimationPlayer.new()
		_seat_player.name = "SeatClip"
		avatar.model.add_child(_seat_player)
		_seat_player.root_node = _seat_player.get_path_to(avatar.skeleton.get_parent())
		_seat_player.add_animation_library("", AnimationLibrary.new())
	var lib := _seat_player.get_animation_library("")
	if lib.has_animation(&"sit"):
		lib.remove_animation(&"sit")
	var looped := a.duplicate() as Animation
	looped.loop_mode = Animation.LOOP_LINEAR
	lib.add_animation(&"sit", looped)
	clear_vehicle_clip()
	_seat_player.active = true
	if not OLD_SEAT_SEEK:
		_seat_manual(false)   # (round 6: the player's own process for a new seat; _process_seated decides each frame)
	_seat_player.play(&"sit")
	# the driver at a steering wheel: the body takes the game's first-person steering clip instead of the sitting
	# one (pov_steer, held at the steering's phase each frame: VrWheelGrip), leaning to the wheel as the game's
	# first-person driver does (the sitting clip's shoulders left the rim beyond the arms' reach)
	if wheel_grip != null and wheel_grip.kind == "wheel":
		if lib.has_animation(&"steer"):
			lib.remove_animation(&"steer")
		lib.add_animation(&"steer", wheel_grip.anim)
		_seat_player.play(&"steer", -1, 0.0)
		_seat_player.seek(wheel_grip.anim.length * 0.5, true)

## Vehicle entry / exit in first person (VehicleDriver, "Animated Vehicle Entry"): the body plays `anim` at `t`
## (one shot, posed by hand), its ped root stood at `node` x `root_local` (the clip's mover placed in the vehicle's
## frame, its turn included), the arms on the clip (no hand IK) until clear_vehicle_clip().
var _veh_root_local = null           ## Transform3D while a vehicle clip plays
var _veh_player: AnimationPlayer

func pose_vehicle_clip(node: Node3D, anim: Animation, t: float, root_local: Transform3D) -> void:
	if avatar == null or anim == null:
		return
	seat_node = node
	_veh_root_local = root_local
	speed = 0.0
	crouch = 0.0
	if _ik:
		_ik.active = false
	if avatar.anim_tree:
		avatar.anim_tree.active = false
	if _seat_player:
		_seat_player.active = false
	if _veh_player == null:
		_veh_player = AnimationPlayer.new()
		_veh_player.name = "VehicleClip"
		avatar.model.add_child(_veh_player)
		_veh_player.root_node = _veh_player.get_path_to(avatar.skeleton.get_parent())
		_veh_player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
		_veh_player.add_animation_library("", AnimationLibrary.new())
	var key := StringName("c%d" % anim.get_instance_id())
	var lib := _veh_player.get_animation_library("")
	if not lib.has_animation(key):
		lib.add_animation(key, anim)
	_veh_player.active = true
	if _veh_player.current_animation != String(key):
		_veh_player.play(key)
	_veh_player.seek(clampf(t, 0.0, anim.length), true)
	_process_seated()

func clear_vehicle_clip() -> void:
	_veh_root_local = null
	if _veh_player:
		_veh_player.stop()
		_veh_player.active = false
	if _ik and arms_enabled:
		_ik.active = true

## Back on foot (the rig has been placed beside the door).
func stand_up() -> void:
	clear_vehicle_clip()
	wheel_grip = null
	wheel_hold.clear()
	if seat_node == null:
		return
	seat_node = null
	if _seat_player:
		_seat_player.stop()
		_seat_player.active = false
	if avatar.anim_tree:
		avatar.anim_tree.active = true
	_yaw = _head_yaw()
	_have_last = false

func _process_seated() -> void:
	if not is_instance_valid(seat_node):
		stand_up()
		return
	# the ped node stands root_height below the seat bone (as the traffic drivers),
	# turned with the vehicle (pitch and roll too)
	var v := seat_node.global_transform.orthonormalized()
	var lift := avatar.root_height * avatar.scale.y
	if _veh_root_local is Transform3D:
		var r := v * (_veh_root_local as Transform3D)
		global_transform = Transform3D(r.basis, r.origin - r.basis.y * lift)
	else:
		global_transform = Transform3D(v.basis, v * seat_local - v.basis.y * lift)
	speed = 0.0
	crouch = 0.0
	_yaw = _head_yaw()
	# the hands on the wheel / handlebars (not while an entry / exit clip has the arms)
	if wheel_grip != null and not (_veh_root_local is Transform3D):
		wheel_grip.update(wheel_hold)
		var steering := wheel_grip.kind == "wheel" and _seat_player != null and _seat_player.current_animation == "steer"
		if _seat_player != null and not OLD_SEAT_SEEK:
			_seat_manual(steering)
		if steering:
			_seat_player.seek(wheel_grip.phase * wheel_grip.anim.length, true)
		FrameProbe.add("vr.wheel", wheel_grip.cost_us)
	else:
		wheel_hold.clear()
		if _seat_player != null and not OLD_SEAT_SEEK:
			_seat_manual(false)

## Main-thread round 6 (11-15): the steering clip is held at the wheel's phase by the seek above (speed 0, applied at
## once), and the seat player's own process applied it again every frame at the time it already stood at, i.e. the
## pose the last seek set: the clip evaluated and the skeleton written twice a frame for the same pose. While the
## steering clip holds the body the player is manual (as the vehicle clips' player always was) and only the seek
## applies it: the same pose, set at the same point of the frame. Any other seat clip (the sitting clip, a bike's or
## boat's) plays on the player's own process as before. QC_OLD_SEAT_SEEK=1: both, as before.
static var OLD_SEAT_SEEK := OS.get_environment("QC_OLD_SEAT_SEEK") == "1"

func _seat_manual(on: bool) -> void:
	var mode := AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL if on else AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_IDLE
	if _seat_player.callback_mode_process != mode:
		_seat_player.callback_mode_process = mode


# -- comfort: fades and view placement (only ever behind black) ---------------------------
func _fade_then(at_black: Callable) -> void:
	_at_black = at_black
	_fade_dir = 1
	_ensure_fade_quad()

func _update_fade(delta: float) -> void:
	if _fade_dir == 0:
		return
	fade_alpha = clampf(fade_alpha + _fade_dir * delta / FADE_TIME, 0.0, 1.0)
	if _fade_dir > 0 and fade_alpha >= 1.0:
		var cb := _at_black
		_at_black = Callable()
		if cb.is_valid():
			cb.call()
		_fade_dir = -1
	elif _fade_dir < 0 and fade_alpha <= 0.0:
		_fade_dir = 0
	GfxPanel3D.set_fade(&"comfort", fade_alpha)   # (text layers round 12-01: layered panels under the fade)
	if _fade_quad:
		(_fade_quad.material_override as StandardMaterial3D).albedo_color.a = fade_alpha
		_fade_quad.visible = fade_alpha > 0.0

func _ensure_fade_quad() -> void:
	if _fade_quad != null or head == null:
		return
	_fade_quad = MeshInstance3D.new()
	_fade_quad.name = "ComfortFade"
	var q := QuadMesh.new()
	q.size = Vector2(4.0, 4.0)
	_fade_quad.mesh = q
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.no_depth_test = true
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.render_priority = Material.RENDER_PRIORITY_MAX
	m.albedo_color = Color(0, 0, 0, 0)
	_fade_quad.material_override = m
	_fade_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_fade_quad.position = Vector3(0, 0, -0.1)
	_fade_quad.visible = false
	head.add_child(_fade_quad)

## The body's head (SKEL_Head) in world space.
func _head_bone_pos() -> Vector3:
	var hi := avatar.skeleton.find_bone("SKEL_Head")
	if hi < 0:
		return global_position
	return (avatar.skeleton.global_transform * avatar.skeleton.get_bone_global_pose(hi)).origin

func _place_view_at_head(face_body: bool) -> void:
	_place_view(_head_bone_pos(), global_position.y, global_rotation.y if face_body else null)

## Moves the rig (this node's parent) so the view stands above `target` (horizontally), with the
## rig's floor at floor_y; with `yaw` the rig also turns about the view to face that heading.
func _place_view(target: Vector3, floor_y: float, yaw = null) -> void:
	var rig := get_parent() as Node3D
	if rig == null or head == null:
		return
	if yaw != null:
		var d := wrapf(float(yaw) - _head_yaw(), -PI, PI)
		var pivot := head.global_position
		var t := rig.global_transform
		rig.global_transform = Transform3D(Basis(Vector3.UP, d) * t.basis, pivot + Basis(Vector3.UP, d) * (t.origin - pivot))
	var c := head.global_position
	var p := rig.global_position
	rig.global_position = Vector3(p.x + target.x - c.x, floor_y, p.z + target.z - c.z)
	if rig is CharacterBody3D:
		(rig as CharacterBody3D).velocity = Vector3.ZERO
	_yaw = _head_yaw()
	_have_last = false

func _check_drift() -> void:
	if _fade_dir != 0 or _ending:
		return
	var h := _head_bone_pos()
	var c := head.global_position
	if Vector2(h.x - c.x, h.z - c.z).length() > DRIFT_MAX:
		_fade_then(_place_view_at_head.bind(false))
