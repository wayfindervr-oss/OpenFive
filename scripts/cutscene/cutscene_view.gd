class_name CutsceneView
extends RefCounted
## What the viewer sees of a cutscene's camera.
##
## FOLLOW (desktop, captures): a Camera3D follows the cutscene camera exactly (position, rotation,
## field of view), as the game shows it; used for the fidelity frames.
##
## STILL (VR; a documented VR-forced difference): the player cannot be locked to a moving camera,
## so at the start and at every camera cut the view goes black at once (the game cuts there
## anyway), the rig is placed so the eyes stand at that shot's camera position facing its
## heading, and the view fades in over FADE_IN. During the shot the view stays still: the
## camera's dolly, pan and zoom are ignored. A long moving shot gets a re-place (fade out, place,
## fade in) when the camera has moved more than REPLACE_DISTANCE from where the view was placed.
## Pitch and roll are the player's own head. The rig only ever moves behind black.
##
## The single switch is `CutsceneView.still_shots` (default: on in XR, off on the desktop;
## `--cut-view=still|follow` overrides it).

enum Mode { FOLLOW, STILL }

static var still_shots := -1  ## -1 automatic (XR), 0 follow, 1 still
const FADE_IN := 0.2           ## s from black after a cut / placement
const FADE_OUT := 0.15         ## s to black before a re-place inside a shot
const REPLACE_DISTANCE := 1.5  ## m the shot's camera may move before the view is re-placed

var mode := Mode.FOLLOW
var player: Node3D        ## the rig (scripts/player/player.gd) or null (headless)
var head: Node3D          ## the player's eye (XRCamera3D / Camera3D)
var camera: Camera3D      ## FOLLOW: our camera
var placed_at := Vector3.INF
var fade_alpha := 0.0
var placements := 0       ## times the view was placed (cuts + re-places)
var _fade_dir := 0
var _pending_place := false
var _target := Transform3D.IDENTITY
var _quad: MeshInstance3D
var _prev_camera: Camera3D
var _was_seated := false

static func auto_mode() -> Mode:
	for a in OS.get_cmdline_user_args():
		if a == "--cut-view=still":
			return Mode.STILL
		if a == "--cut-view=follow":
			return Mode.FOLLOW
	if still_shots >= 0:
		return Mode.STILL if still_shots == 1 else Mode.FOLLOW
	var tree := Engine.get_main_loop() as SceneTree
	var g: Node = tree.root.get_node_or_null("Game") if tree != null else null
	return Mode.STILL if g != null and bool(g.get("is_xr")) else Mode.FOLLOW

func begin(p: Node3D, parent: Node) -> void:
	player = p
	mode = auto_mode()
	head = p.get("head") as Node3D if p != null else null
	if p != null and "seated" in p:
		_was_seated = bool(p.get("seated"))
		p.set("seated", true)  # no walking / gravity while the cutscene holds the rig
	if mode == Mode.FOLLOW and parent != null and parent.is_inside_tree():
		_prev_camera = parent.get_viewport().get_camera_3d()
		camera = Camera3D.new()
		camera.name = "CutsceneCamera"
		camera.near = 0.05
		camera.far = 4000.0
		parent.add_child(camera)
		camera.make_current()

func end() -> void:
	if camera != null:
		camera.queue_free()
		camera = null
		if _prev_camera != null and is_instance_valid(_prev_camera):
			_prev_camera.make_current()
	if _quad != null:
		_quad.queue_free()
		_quad = null
	if player != null and "seated" in player:
		player.set("seated", _was_seated)

## Called every frame with the shot camera in world space, its field of view and whether a camera
## cut landed this frame.
func update(cam: Transform3D, fov: float, cut: bool, delta: float) -> void:
	if mode == Mode.FOLLOW:
		if camera != null:
			camera.global_transform = cam
			camera.fov = clampf(fov, 1.0, 170.0)
		_target = cam
		return
	if cut or placed_at == Vector3.INF:
		fade_alpha = 1.0  # black at once, like the cut itself
		_place(cam)
		_fade_dir = -1
	elif _fade_dir == 0 and cam.origin.distance_to(placed_at) > REPLACE_DISTANCE:
		_fade_dir = 1
		_pending_place = true
	if _pending_place:
		_target = cam
	if _fade_dir > 0:
		fade_alpha = minf(1.0, fade_alpha + delta / FADE_OUT)
		if fade_alpha >= 1.0:
			if _pending_place:
				_place(_target)
				_pending_place = false
			_fade_dir = -1
	elif _fade_dir < 0:
		fade_alpha = maxf(0.0, fade_alpha - delta / FADE_IN)
		if fade_alpha <= 0.0:
			_fade_dir = 0
	_update_quad()

## Places the rig so the eye is at the camera's position, facing the camera's heading.
func _place(cam: Transform3D) -> void:
	placed_at = cam.origin
	placements += 1
	if player == null:
		return
	var f := -cam.basis.z
	var yaw := atan2(-f.x, -f.z)
	if head == null or not player.is_inside_tree():
		player.position = cam.origin
		player.rotation = Vector3(0.0, yaw, 0.0)
		return
	var hf := -head.global_basis.z
	var d := wrapf(yaw - atan2(-hf.x, -hf.z), -PI, PI)
	var pivot := head.global_position
	var t := player.global_transform
	player.global_transform = Transform3D(Basis(Vector3.UP, d) * t.basis, pivot + Basis(Vector3.UP, d) * (t.origin - pivot))
	player.global_position += cam.origin - head.global_position
	if player is CharacterBody3D:
		(player as CharacterBody3D).velocity = Vector3.ZERO

func _update_quad() -> void:
	if head == null or not head.is_inside_tree():
		return
	GfxPanel3D.set_fade(&"cutscene", fade_alpha)   # (text layers round 12-01: layered panels under the fade)
	if _quad == null:
		_quad = MeshInstance3D.new()
		_quad.name = "CutsceneFade"
		var q := QuadMesh.new()
		q.size = Vector2(4.0, 4.0)
		_quad.mesh = q
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.no_depth_test = true
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		m.render_priority = Material.RENDER_PRIORITY_MAX
		m.albedo_color = Color(0, 0, 0, 0)
		_quad.material_override = m
		_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_quad.position = Vector3(0, 0, -0.1)
		head.add_child(_quad)
	(_quad.material_override as StandardMaterial3D).albedo_color.a = fade_alpha
	_quad.visible = fade_alpha > 0.0

func _exit_tree() -> void:
	GfxPanel3D.set_fade(&"cutscene", 0.0)
