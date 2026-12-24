extends Node3D
## GTA V's story-mode loading screen, from the player's own files
## (gamedata/quest/loading, written by converter/build_quest_pack.py
## loading_assets): the loadingscreen<N> artwork (background panel +
## foreground cut-outs) cycling with cross-fades and a slow drift, the GTA V
## logo, and the bottom-right spinner with the game's "Loading Story Mode"
## text (global.gxt2 LOADING_SPLAYER_L).
##
## VR presentation (documented difference): the 16:9 screen is a flat panel
## 3 m in front of the player at eye height, ~70 deg wide, world-locked
## (recentred once at start, not head-locked), in a black void. The void is a
## black sphere around the head drawn over the world, so the world keeps
## rendering behind it (pipelines warm up) until it is faded out.
##
## The owner calls `finish()` when everything is resident; the loading screen
## then fades to the world over FADE_S and frees itself.

signal faded_out

const INFO := "res://gamedata/quest/loading/loading.json"
const CANVAS := Vector2i(1920, 1080)
const DISTANCE := 3.0
const H_FOV := 70.0
const SCREEN_S := 10.0      # time per artwork (estimate: the game's cycle is not in the data we read)
const XFADE_S := 1.0
const FADE_S := 1.0

var head: Node3D
var _vp: SubViewport
var _panel: MeshInstance3D
var _panel_mat: StandardMaterial3D
var _void: MeshInstance3D
var _void_mat: StandardMaterial3D
var _screens: Array = []
var _layers: Array = []     # [Control, Control] (current, next)
var _cur := 0
var _t := 0.0
var _spinner: TextureRect
var _fade := -1.0
var _placed := false
var _age := 0.0

func _ready() -> void:
	var info = JSON.parse_string(FileAccess.get_file_as_string(INFO))
	if not info is Dictionary:
		info = {}
		push_warning("quest_loading: no %s (run converter/build_quest_pack.py --stage loading)" % INFO)
	_screens = info.get("screens", [])
	_build_canvas(info)
	_build_3d()

func _tex(path) -> Texture2D:
	if path == null or not ResourceLoader.exists(path):
		return null
	return load(path)

func _build_canvas(info: Dictionary) -> void:
	_vp = SubViewport.new()
	_vp.size = CANVAS
	_vp.transparent_bg = false
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(_vp)
	var bg := ColorRect.new()
	bg.color = Color.BLACK
	bg.size = Vector2(CANVAS)
	_vp.add_child(bg)
	for i in 2:
		var c := Control.new()
		c.size = Vector2(CANVAS)
		c.modulate.a = 1.0 if i == 0 else 0.0
		_vp.add_child(c)
		_layers.append(c)
	if not _screens.is_empty():
		_fill(_layers[0], 0)
	var logo := _tex(info.get("logo"))
	if logo:
		var r := TextureRect.new()
		r.texture = logo
		r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		r.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT
		r.size = Vector2(300, 300)
		r.position = Vector2(80, CANVAS.y - 300 - 60)
		_vp.add_child(r)
	var label_text: String = info.get("text", {}).get("LOADING_SPLAYER_L", "")
	var sp := _tex(info.get("spinner"))
	if sp:
		_spinner = TextureRect.new()
		_spinner.texture = sp
		_spinner.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_spinner.size = Vector2(44, 44)
		_spinner.pivot_offset = Vector2(22, 22)
		_spinner.position = Vector2(CANVAS.x - 44 - 70, CANVAS.y - 44 - 56)
		_vp.add_child(_spinner)
	if label_text != "":
		var l := Label.new()
		l.text = label_text
		l.add_theme_font_size_override("font_size", 30)
		l.add_theme_color_override("font_color", Color.WHITE)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		l.size = Vector2(800, 44)
		l.position = Vector2(CANVAS.x - 44 - 70 - 16 - 800, CANVAS.y - 44 - 56 + 2)
		_vp.add_child(l)

## One artwork: the background panel filling the height, the cut-outs over it.
func _fill(c: Control, i: int) -> void:
	for ch in c.get_children():
		ch.queue_free()
	var scr: Dictionary = _screens[i % _screens.size()]
	var bgt := _tex(scr.get("background"))
	if bgt:
		var r := TextureRect.new()
		r.texture = bgt
		r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		var h := float(CANVAS.y)
		var w := h * bgt.get_width() / bgt.get_height()
		r.size = Vector2(w, h)
		r.position = Vector2((CANVAS.x - w) * 0.5, 0)
		r.name = "bg"
		c.add_child(r)
	for f in scr.get("foreground", []):
		var t := _tex(f)
		if t == null:
			continue
		var r := TextureRect.new()
		r.texture = t
		r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		var h := float(CANVAS.y)
		var w := h * t.get_width() / t.get_height()
		r.size = Vector2(w, h)
		r.position = Vector2((CANVAS.x - w) * 0.5 + 120, 0)
		r.name = "fg"
		c.add_child(r)

func _build_3d() -> void:
	var sm := SphereMesh.new()
	sm.radius = 6.0
	sm.height = 12.0
	sm.flip_faces = true
	_void_mat = StandardMaterial3D.new()
	_void_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_void_mat.albedo_color = Color.BLACK
	_void_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_void_mat.no_depth_test = true
	_void_mat.disable_fog = true
	_void_mat.render_priority = 100
	_void = MeshInstance3D.new()
	_void.mesh = sm
	_void.material_override = _void_mat
	_void.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_void)
	var w := 2.0 * DISTANCE * tan(deg_to_rad(H_FOV * 0.5))
	var qm := QuadMesh.new()
	qm.size = Vector2(w, w * CANVAS.y / CANVAS.x)
	_panel_mat = StandardMaterial3D.new()
	_panel_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_panel_mat.albedo_texture = _vp.get_texture()
	_panel_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_panel_mat.no_depth_test = true
	_panel_mat.disable_fog = true
	_panel_mat.render_priority = 110
	_panel = MeshInstance3D.new()
	_panel.mesh = qm
	_panel.material_override = _panel_mat
	_panel.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_panel)

## Places the panel in front of the head (yaw only), once.
func recentre() -> void:
	if head == null:
		return
	var yaw := head.global_basis.get_euler().y
	var fwd := Vector3(-sin(yaw), 0, -cos(yaw))
	var hp := head.global_position
	_panel.global_transform = Transform3D(Basis(Vector3.UP, yaw), hp + fwd * DISTANCE)
	_placed = true

func finish() -> void:
	if _fade < 0.0:
		_fade = 0.0

func _exit_tree() -> void:
	Engine.set_meta(&"qc_loading_opaque", false)
	GfxPanel3D.set_fade(&"loading", 0.0)

func _process(delta: float) -> void:
	_age += delta
	# stability round 19 (user 10-24: black specks in the left lens on the loading screen with SpaceWarp on): the panel
	# and the void are transparent, so the frame's motion vectors and depth are those of whatever opaque draws sit
	# behind them (the pipeline warm-up's shader boxes, pooled cars and peds shown for a frame and hidden again: vectors
	# from nothing). No frame is synthesized while the loading screen is up (the runtime reprojects the last one)
	SpaceWarp.skip_frame()
	# perf round 72 (3): while the void is fully opaque nothing behind it is seen (the HUD's radar skips its updates)
	Engine.set_meta(&"qc_loading_opaque", _fade < 0.0)
	# (text layers round 12-01: the layered panels in the eye buffer under the loading void, GfxPanel3D.set_fade)
	GfxPanel3D.set_fade(&"loading", _void_mat.albedo_color.a if _void_mat != null else 0.0)
	if head:
		_void.global_position = head.global_position
		# the head pose settles over the first frames on the headset
		if not _placed and _age > 1.0:
			recentre()
	if _spinner:
		_spinner.rotation += TAU * delta
	# artwork cycle: slow drift, cross-fade to the next
	_t += delta
	if _screens.size() > 1:
		if _t > SCREEN_S:
			var nxt: Control = _layers[1]
			nxt.modulate.a = clampf((_t - SCREEN_S) / XFADE_S, 0.0, 1.0)
			if nxt.get_child_count() == 0:
				_fill(nxt, _cur + 1)
			if _t >= SCREEN_S + XFADE_S:
				_cur += 1
				var old: Control = _layers[0]
				old.modulate.a = 0.0
				for ch in old.get_children():
					ch.queue_free()
				_layers.reverse()
				_t = 0.0
	for c in _layers:
		var k := clampf(_t / SCREEN_S, 0.0, 1.0) if c == _layers[0] else 0.0
		for ch in c.get_children():
			if ch.name.begins_with("fg"):
				ch.position.x = (CANVAS.x - ch.size.x) * 0.5 + 120 - 40 * k
	if _fade >= 0.0:
		_fade += delta
		var a := clampf(1.0 - _fade / FADE_S, 0.0, 1.0)
		_void_mat.albedo_color.a = a
		_panel_mat.albedo_color.a = a
		if _fade >= FADE_S:
			faded_out.emit()
			queue_free()
