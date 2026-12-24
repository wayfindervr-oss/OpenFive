class_name DeathCamera
extends RefCounted
## WASTED / BUSTED in VR (the 11-07 playtest: "after getting wasted or busted they can still move and act"). The game
## takes the player's control at once (respawn_controller.ysc), drops into slow motion and pulls the camera up and out
## into a third-person view over the body as it falls, then fades and respawns. Here (DeathFlow owns it):
##   0 s        control off (FrontendState.death_lock: the moves, turns, weapons, the car); the comfort fade to black
##              starts (FADE_OUT_S, real time)
##   at black   the body is left where it stands (VrBody.hold_for_death: no longer under the head, IK off, its head
##              drawn) and plays the game's own fall (wasted: dam_ko@shot / dam_ko, CombatDeath's dictionaries, the
##              first of DEATH_CLIPS exported; busted: it keeps its pose: the game's arrest clips are not exported);
##              the rig (the view) is moved UP_M above and BACK_M behind the body's head along its heading, turned about
##              the view so the player's own gaze heading faces the body, and held there (Player.frozen: no gravity)
##   then       the fade clears (FADE_IN_S): the player looks down on their character as it falls, the horizon level and
##              the head's own turns and tilts the player's (VR-forced: no camera swoop, no forced rotation)
##   respawn    behind DeathFlow's own fade to black: the body given back, the rig unfrozen, then the respawn site; the
##              control back when the respawn's fade in starts
## The game's death-camera framing (its camera metadata) is not read: UP_M / BACK_M are INFERRED from the reference
## frames' overhead look. QC_OLD_DEATH=1: no camera and no control lock (as before 11-07).

const FADE_OUT_S := 0.3
const FADE_IN_S := 0.45
const UP_M := 2.6
const BACK_M := 2.2
const DEATH_CLIPS := [["dam_ko@shot", "ko_shot_torso_b"], ["dam_ko@shot", "ko_shot_torso_f"], ["dam_ko", "ko_back"],
	["dam_ko", "ko_front"]]

enum Stage { IDLE, FADE_OUT, FADE_IN, HOLD }

var player: Node3D
var stage := Stage.IDLE
var kind := ""
var alpha := 0.0          ## the camera's own fade (DeathFlow shows the larger of it and its own)
var _t0 := 0
var _anim: AnimationPlayer
var placed := false       ## the view is over the body

static func enabled() -> bool:
	return OS.get_environment("QC_OLD_DEATH") != "1"

func active() -> bool:
	return stage != Stage.IDLE

func start(kind_: String) -> void:
	if not enabled() or stage != Stage.IDLE:
		return
	kind = kind_
	stage = Stage.FADE_OUT
	_t0 = Time.get_ticks_msec()
	FrontendState.death_lock = true

## Each frame (DeathFlow._process; real time): the fades and the move at black. Returns the camera's fade.
func tick() -> float:
	var s := (Time.get_ticks_msec() - _t0) / 1000.0
	match stage:
		Stage.FADE_OUT:
			alpha = clampf(s / FADE_OUT_S, 0.0, 1.0)
			if alpha >= 1.0:
				_at_black()
				stage = Stage.FADE_IN
				_t0 = Time.get_ticks_msec()
		Stage.FADE_IN:
			alpha = 1.0 - clampf(s / FADE_IN_S, 0.0, 1.0)
			if alpha <= 0.0:
				stage = Stage.HOLD
		_:
			alpha = 0.0
	return alpha

func _body() -> Node:
	return player.get("body") if player != null else null

func _at_black() -> void:
	var body := _body()
	var head: Node3D = player.get("head") as Node3D if player != null else null
	if body != null and body.has_method("hold_for_death"):
		body.call("hold_for_death", true)
		if kind == "wasted":
			_play_fall(body)
	if head == null or player == null:
		return
	var b3 := body as Node3D
	var focus: Vector3 = b3.global_position + Vector3.UP * 1.0 if b3 != null else head.global_position
	var heading: float = b3.global_rotation.y if b3 != null else player.global_rotation.y
	var r := view_point(focus, heading)
	# turned about the view (UP only: the horizon stays level) so the player's gaze heading faces the body
	var want := atan2(-(focus.x - r.x), -(focus.z - r.z))
	var hb := head.global_basis.z
	var head_yaw := atan2(hb.x, hb.z)
	var d := wrapf(want - head_yaw, -PI, PI)
	var pivot := head.global_position
	var t := player.global_transform
	player.global_transform = Transform3D(Basis(Vector3.UP, d) * t.basis, pivot + Basis(Vector3.UP, d) * (t.origin - pivot))
	player.global_position += r - head.global_position
	if "frozen" in player:
		player.set("frozen", true)
	placed = true

## Where the view goes for a body whose head region is at `focus`, facing `heading` (rad, Godot yaw): above and
## behind it.
static func view_point(focus: Vector3, heading: float) -> Vector3:
	var fwd := Basis(Vector3.UP, heading) * Vector3.FORWARD
	return focus + Vector3.UP * UP_M - fwd * BACK_M

func _play_fall(body: Node) -> void:
	var av = body.get("avatar")
	if av == null or av.get("skeleton") == null or av.get("model") == null:
		return
	var skel: Skeleton3D = av.skeleton
	for c in DEATH_CLIPS:
		var dict := str(c[0])
		if not CombatClips.ready(dict):
			continue
		var lib := CombatClips.library(dict)
		if lib == null or not lib.has_animation(str(c[1])):
			continue
		if _anim == null:
			_anim = AnimationPlayer.new()
			_anim.name = "DeathClip"
			(av.model as Node).add_child(_anim)
			_anim.root_node = _anim.get_path_to(skel.get_parent())
		var key := dict.replace("@", "_")
		if not _anim.has_animation_library(key):
			_anim.add_animation_library(key, lib)
		_anim.play("%s/%s" % [key, c[1]])
		return

## The respawn (behind DeathFlow's black): the body is the player's again, the rig free; the control comes back with
## release_control() when the respawn's fade in starts.
func stop() -> void:
	if stage == Stage.IDLE:
		return
	stage = Stage.IDLE
	alpha = 0.0
	if _anim != null and is_instance_valid(_anim):
		_anim.stop()
		_anim.queue_free()
	_anim = null
	var body := _body()
	if body != null and body.has_method("hold_for_death"):
		body.call("hold_for_death", false)
	if player != null and "frozen" in player:
		player.set("frozen", false)
	placed = false

static func release_control() -> void:
	FrontendState.death_lock = false
