class_name ScriptDrawLayer
extends Node
## Draws the scripts' immediate-mode frame (ScriptDraw: DRAW_RECT, DRAW_SPRITE, the display-text command) on a
## 1280 x 720 stage: on the desktop over the screen (a CanvasLayer, the stage scaled to the window), in VR on a panel
## in front of the player that follows the head's heading lazily (as the pause menu's panel; VR-forced: the game
## draws these flat on the screen). Shown only while a script draws.
##
## Lead hook (scripts/main.gd): one ScriptDrawLayer beside the ScriptHost (`layer.host = host`); it also finds a node
## named "ScriptHost" by itself.

const STAGE := Vector2(1280, 720)
const PANEL_M := Vector2(1.28, 0.72)   ## VR panel size (m), at PANEL_DIST in front
const PANEL_DIST := 1.35
const FOLLOW_DEG := 35.0

var host: Node
var stage: ScriptDrawStage
var _canvas: CanvasLayer
var _panel: GfxPanel3D
var _last_key := 0
var _yaw := 0.0

func _ready() -> void:
	stage = ScriptDrawStage.new()
	stage.name = "ScriptDrawStage"
	if Game.is_xr:
		_panel = GfxPanel3D.make(stage, Vector2i(STAGE), PANEL_M)
		_panel.name = "ScriptDrawPanel"
		_panel.visible = false
		add_child(_panel)
	else:
		_canvas = CanvasLayer.new()
		_canvas.layer = 60
		add_child(_canvas)
		_canvas.add_child(stage)

var _miss_ms := -1

func _process(_dt: float) -> void:
	if host == null or not is_instance_valid(host):
		# perf round 72 on High (2): with no ScriptHost (free roam without the scripts) this whole-tree search ran
		# every frame (~0.6 ms of main thread on the desktop drive); a miss is searched again once a second
		var now := Time.get_ticks_msec()
		if _miss_ms >= 0 and now - _miss_ms < 1000:
			return
		host = get_tree().root.find_child("ScriptHost", true, false)
		if host == null:
			_miss_ms = now
			return
		_miss_ms = -1
	var sd := ScriptDraw.of(host)
	var vm = host.get("vm")
	var cmds: Array = sd.current(int(vm.frame)) if sd != null and vm != null else []
	stage.host = host
	stage.cmds = cmds
	var key := hash(cmds) if not cmds.is_empty() else 0
	if _canvas != null:
		var vs := get_viewport().get_visible_rect().size
		stage.scale = Vector2(vs.x / STAGE.x, vs.y / STAGE.y)
		stage.visible = not cmds.is_empty()
		if key != _last_key:
			stage.queue_redraw()
	elif _panel != null:
		var on := not cmds.is_empty()
		if on and not _panel.visible:
			_place(true)
		elif on:
			_place(false)
		_panel.visible = on
		if key != _last_key:
			stage.queue_redraw()
			_panel.refresh()
		_point(cmds if on else [])
	_last_key = key

# -- VR: the hands' lasers on the menu (ScriptDrawPointer; missions round 23) ------------------------------------------
const Pointer := preload("res://scripts/shops/script_draw_pointer.gd")
var _lasers: Array = []        ## MeshInstance3D per hand (left, right)
var _trig_was := [false, false]
var _accept_until := -1        ## the frame FRONTEND_ACCEPT is held to
var _held_step := 0            ## the control held for the pointed row this frame (0: none)
var _frame := 0

## Each frame in VR: the hands' rays onto the panel; the pointed row pulls the menu's highlight one row at a time
## (FRONTEND_DOWN / UP held every other 4 frames: the menus read just-pressed), the trigger on the highlighted row
## accepts. The inputs go through the host's ui_held (the controls the scripts read), released when not pointing.
func _point(cmds: Array) -> void:
	_frame += 1
	var player = host.get("player")
	var hands: Array = []
	if player != null:
		for nm in ["left_hand", "right_hand"]:
			var h = player.get(nm)
			if h is XRController3D:
				hands.append(h)
	var held: Variant = host.get("ui_held")
	if not held is Dictionary:
		return
	if _held_step != 0:
		held.erase(_held_step)
		_held_step = 0
	if _frame > _accept_until:
		held.erase(Pointer.FRONTEND_ACCEPT)
	var menu := Pointer.menu_of(cmds) if not cmds.is_empty() else {}
	while _lasers.size() < hands.size():
		var laser := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = Vector3(0.003, 0.003, 1.0)
		laser.mesh = box
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.albedo_color = Color(1, 1, 1, 0.8)
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		laser.material_override = m
		laser.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		laser.visible = false
		hands[_lasers.size()].add_child(laser)
		_lasers.append(laser)
	for i in hands.size():
		var h: XRController3D = hands[i]
		var laser: MeshInstance3D = _lasers[i]
		laser.visible = not menu.is_empty() and h.get_has_tracking_data()
		if not laser.visible:
			_trig_was[i] = false
			continue
		var hit := _panel_hit(h.global_position, -h.global_basis.z)
		var length := 3.0 if hit.x < 0.0 else hit.z
		laser.scale = Vector3(1, 1, length)
		laser.position = Vector3(0, 0, -length * 0.5)
		var row := Pointer.row_at(menu, Vector2(hit.x, hit.y)) if hit.x >= 0.0 else -1.0
		var step := Pointer.step_toward(menu, row)
		if step != 0 and _frame % 8 < 4:
			held[step] = true
			_held_step = step
		var trig := h.get_float("trigger") > 0.5
		if trig and not _trig_was[i] and row >= 0.0 and step == 0:
			held[Pointer.FRONTEND_ACCEPT] = true
			_accept_until = _frame + 3
		_trig_was[i] = trig

## Where a ray meets the panel: (u, v) in the stage's normalised coordinates and the distance, or x -1.
func _panel_hit(from: Vector3, dir: Vector3) -> Vector3:
	var n := _panel.global_basis.z.normalized()
	var denom := n.dot(dir)
	if absf(denom) < 1e-5:
		return Vector3(-1, -1, 0)
	var t := n.dot(_panel.global_position - from) / denom
	if t <= 0.0:
		return Vector3(-1, -1, 0)
	var lp := _panel.global_transform.affine_inverse() * (from + dir * t)
	var uv := Vector2(lp.x / PANEL_M.x + 0.5, 0.5 - lp.y / PANEL_M.y)
	if uv.x < 0.0 or uv.x > 1.0 or uv.y < 0.0 or uv.y > 1.0:
		return Vector3(-1, -1, 0)
	return Vector3(uv.x, uv.y, t)

## The panel in front of the head (snap: now; else when the head has turned FOLLOW_DEG away).
func _place(snap: bool) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var f := -cam.global_basis.z
	var yaw := atan2(-f.x, -f.z)
	if not snap and absf(wrapf(yaw - _yaw, -PI, PI)) < deg_to_rad(FOLLOW_DEG):
		return
	_yaw = yaw
	var fwd := Vector3(-sin(yaw), 0.0, -cos(yaw))
	_panel.global_position = cam.global_position + fwd * PANEL_DIST + Vector3(0.0, -0.1, 0.0)
	_panel.global_basis = Basis(Vector3.UP, yaw)
