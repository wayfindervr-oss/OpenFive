class_name GfxScreen
extends Node2D
## The game's flat screen for the script-driven UI (subtitles and objectives, help text, script
## movies: credits, shards, instructional buttons ...), 1280 x 720 screen units as frontend.xml lays
## them out.
##  * Desktop: on a CanvasLayer, scaled to the window.
##  * VR: one GfxPanel3D (one SubViewport, redrawn only when a movie changed) held in front of the
##    eyes like the game's screen: a child of the player rig, so the rig's own motion (walking,
##    a car at speed) carries it exactly and nothing lags behind while moving; it is placed at the
##    eyes every frame (head translation exact), and only its direction follows the head, lazily:
##    head turns inside DEADZONE leave it still (steady to read), larger turns bring it round with a
##    critically damped spring (no overshoot, no jitter). Drawn over the world (no depth test), as
##    the game's screen-space HUD is.
## VR-forced difference (FORMATS.md "UI", Story UI): the game's screen has no world position.

const SIZE := Vector2(1280, 720)
## the virtual screen 1.6 m ahead, 1.6 x 0.9 m (53 x 31 degrees: the 1280 px screen at the Quest 3's
## ~24 px per degree, so the game's text keeps its pixel size)
const DIST := 1.6
const SIZE_M := Vector2(1.6, 0.9)
const DEADZONE_YAW := deg_to_rad(18.0)
const DEADZONE_PITCH := deg_to_rad(14.0)
const OMEGA := 7.0           # spring rate (1/s): ~0.6 s to settle after a large turn
const DROP := 0.04           # the screen centre slightly below the eyes (m)

var vr := false
var rig: Node3D               # the player rig (scripts/player/player.gd); null: world-space follow
var panel: GfxPanel3D
var layer: CanvasLayer
var _yaw := 0.0
var _pitch := 0.0
var _vyaw := 0.0
var _vpitch := 0.0
var _placed := false

## Builds the screen under `parent` (VR panel on the rig, or a canvas layer).
static func make(parent: Node, p_vr: bool, p_rig: Node3D) -> GfxScreen:
	var s := GfxScreen.new()
	s.name = "Screen"
	s.vr = p_vr
	s.rig = p_rig
	if p_vr:
		s.panel = GfxPanel3D.make(s, Vector2i(int(SIZE.x), int(SIZE.y)), SIZE_M)
		s.panel.name = "ScriptScreen"
		s.process_priority = 100   # placed after the rig and the XR camera moved this frame
		var m := s.panel.quad.material_override as StandardMaterial3D
		m.no_depth_test = true
		m.render_priority = 90
		# Help text legibility (11-11): on the headset the screen is a composition layer (an overlay, as the radar HUD;
		# GfxPanel3D), a copy of its antialiased viewport, so the compositor samples its text at the display's
		# resolution instead of the 0.7x eye buffer minifying it 1.84x. QC_OLD_HELP_TEXT=1: in the eye buffer, as before
		if not GfxPanel3D.old_help_text():
			s.panel.layer_ok = true
			s.panel.layer_copy = true
			if not GfxPanel3D.old_text_layers():
				s.panel.skip_viewports = true   # (text layers round 12-01)
		(p_rig if p_rig != null else parent).add_child(s.panel)
	else:
		s.layer = CanvasLayer.new()
		s.layer.name = "ScriptScreen"
		s.layer.layer = 5
		parent.add_child(s.layer)
		s.layer.add_child(s)
	return s

func _process(delta: float) -> void:
	if not vr:
		var vs := get_viewport().get_visible_rect().size if get_viewport() != null else SIZE
		scale = vs / SIZE
		return
	_place(delta)

## The panel's pose in the rig's frame (see the class notes).
func _place(delta: float) -> void:
	if panel == null or not panel.is_inside_tree():
		return
	var cam := panel.get_viewport().get_camera_3d()
	if cam == null:
		return
	var eye := cam.global_transform
	var parent := panel.get_parent() as Node3D
	var t := parent.global_transform.affine_inverse() * eye if parent != null else eye
	var f := -t.basis.z
	var yaw := atan2(-f.x, -f.z)
	var pitch := clampf(asin(clampf(f.y, -1.0, 1.0)), deg_to_rad(-50.0), deg_to_rad(35.0))
	if not _placed:
		_placed = true
		_yaw = yaw
		_pitch = pitch
	# targets: the nearest pose that keeps the head inside the deadzone
	var dy := wrapf(yaw - _yaw, -PI, PI)
	var ty := _yaw + (dy - signf(dy) * DEADZONE_YAW if absf(dy) > DEADZONE_YAW else 0.0)
	var dp := pitch - _pitch
	var tp := _pitch + (dp - signf(dp) * DEADZONE_PITCH if absf(dp) > DEADZONE_PITCH else 0.0)
	var h := minf(delta, 0.05)
	# critically damped spring toward the targets
	_vyaw += (OMEGA * OMEGA * wrapf(ty - _yaw, -PI, PI) - 2.0 * OMEGA * _vyaw) * h
	_yaw = wrapf(_yaw + _vyaw * h, -PI, PI)
	_vpitch += (OMEGA * OMEGA * (tp - _pitch) - 2.0 * OMEGA * _vpitch) * h
	_pitch += _vpitch * h
	var b := Basis.from_euler(Vector3(_pitch, _yaw, 0.0))
	panel.transform = Transform3D(b, t.origin + b * Vector3(0.0, -DROP, -DIST))

## Redraw (something was shown or hidden) and show the panel only while it has content: an empty
## panel would still blend a 53 x 31 degree quad every frame on the headset.
func refresh(has_content: bool) -> void:
	if panel != null:
		if has_content and not panel.visible:
			recenter()
		panel.visible = has_content
		panel.refresh()
	elif layer != null:
		layer.visible = has_content

## Re-centres on the current view at once (a screen coming up after a cut, the pause menu closing).
func recenter() -> void:
	_placed = false
	_vyaw = 0.0
	_vpitch = 0.0
