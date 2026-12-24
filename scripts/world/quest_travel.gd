extends Node3D
## Fast-travel menu for testing: a world-space panel listing the landmarks
## (spawn + the fidelity poses), 1.5 m in front of the head.
##   headset: left menu button with the left grip held opens/closes it (the menu
##            button alone opens the game's pause menu, scripts/ui/game_ui.gd),
##            left stick up/down picks, either trigger travels;
##   desktop: M opens/closes, Up/Down pick, Enter travels.
## The settings rows that were here (graphics preset, peds and traffic) moved to the
## game's own pause menu: SETTINGS > Graphics (scripts/ui/gfx_pause_menu.gd, quest_prefs.gd).
## While it is open the rig does not move (the left stick drives the menu).

const CANVAS := Vector2i(640, 900)
const DISTANCE := 1.5
const WIDTH := 0.8

var world: Node   # quest_world.gd
var _vp: SubViewport
var _panel: MeshInstance3D
var _labels: Array = []
var _names: Array = []
var _sel := 0
var _open := false
var _stick_ready := true
var _was_physics := true

func _ready() -> void:
	_vp = SubViewport.new()
	_vp.size = CANVAS
	_vp.transparent_bg = false
	_vp.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE
	add_child(_vp)
	var bg := ColorRect.new()
	bg.color = Color(0, 0, 0, 0.85)
	bg.size = Vector2(CANVAS)
	_vp.add_child(bg)
	var title := Label.new()
	title.text = "Fast travel"
	title.position = Vector2(32, 20)
	title.add_theme_font_size_override("font_size", 40)
	_vp.add_child(title)
	var qm := QuadMesh.new()
	qm.size = Vector2(WIDTH, WIDTH * CANVAS.y / CANVAS.x)
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_texture = _vp.get_texture()
	mat.no_depth_test = true
	mat.disable_fog = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.render_priority = 120
	_panel = MeshInstance3D.new()
	_panel.mesh = qm
	_panel.material_override = mat
	_panel.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_panel.visible = false
	add_child(_panel)
	call_deferred("_hook_controller")

func _hook_controller() -> void:
	var p = world.player
	if p and "left_hand" in p and p.left_hand:
		p.left_hand.button_pressed.connect(_on_left_button)
	if p and "right_hand" in p and p.right_hand:
		p.right_hand.button_pressed.connect(_on_right_button)

func _build_list() -> void:
	for l in _labels:
		l.queue_free()
	_labels.clear()
	_names.clear()
	var y := 90.0
	for lm in world.landmarks():
		var l := Label.new()
		l.text = String(lm["name"]).replace("_", " ")
		l.position = Vector2(48, y)
		l.add_theme_font_size_override("font_size", 34)
		_vp.add_child(l)
		_labels.append(l)
		_names.append(lm["name"])
		y += 62.0
	_highlight()

func _label_of(n: String) -> String:
	return n.replace("_", " ")

func _highlight() -> void:
	for i in _labels.size():
		_labels[i].add_theme_color_override("font_color", Color(1.0, 0.75, 0.2) if i == _sel else Color.WHITE)
		_labels[i].text = ("> " if i == _sel else "  ") + _label_of(String(_names[i]))

func toggle() -> void:
	_open = not _open
	_panel.visible = _open
	var p = world.player
	if _open:
		_build_list()
		var head: Node3D = p.head
		var yaw := head.global_basis.get_euler().y
		var fwd := Vector3(-sin(yaw), 0, -cos(yaw))
		_panel.global_transform = Transform3D(Basis(Vector3.UP, yaw), head.global_position + fwd * DISTANCE)
		_was_physics = p.is_physics_processing()
		p.set_physics_process(false)
	else:
		p.set_physics_process(_was_physics and not world.holding())

func _go() -> void:
	if not _open or _names.is_empty():
		return
	var n: String = _names[_sel]
	toggle()
	world.teleport(n)

func _on_left_button(button: String) -> void:
	if FrontendState.gameplay_input_blocked():
		return   # (the pause menu has the pad)
	if button == "menu_button" and (_open or world.player.left_hand.get_float("grip") > 0.6):
		toggle()
	elif button == "trigger_click":
		_go()

func _on_right_button(button: String) -> void:
	if FrontendState.gameplay_input_blocked():
		return
	if button == "trigger_click":
		_go()

func _unhandled_input(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed or event.echo or FrontendState.gameplay_input_blocked():
		return
	match event.keycode:
		KEY_M:
			toggle()
		KEY_UP:
			if _open:
				_sel = posmod(_sel - 1, maxi(_names.size(), 1))
				_highlight()
		KEY_DOWN:
			if _open:
				_sel = posmod(_sel + 1, maxi(_names.size(), 1))
				_highlight()
		KEY_ENTER, KEY_KP_ENTER:
			_go()

func _process(_delta: float) -> void:
	if not _open:
		return
	var p = world.player
	if not ("left_hand" in p) or p.left_hand == null or not Game.is_xr:
		return
	var y: float = p.left_hand.get_vector2("primary").y
	if absf(y) > 0.7 and _stick_ready:
		_stick_ready = false
		_sel = posmod(_sel + (-1 if y > 0 else 1), maxi(_names.size(), 1))
		_highlight()
	elif absf(y) < 0.3:
		_stick_ready = true
