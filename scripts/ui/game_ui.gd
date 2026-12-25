class_name GameUi
extends Node
## The game's UI in VR, built from the player's Scaleform movies:
##  * the phone (cellphone_ifruit / _badger / _facade by character) on the
##    left hand, screen 60 x 80 mm, raised with the phone action (desktop: P);
##  * the radar (GfxRadar) on a HUD panel that follows the head at 1.2 m, low
##    left (frontend.xml places the minimap bottom-left);
##  * the HUD components (area / street / vehicle name) on the same panel;
##  * the pause menu (GfxPauseMenu: the MAP tab, the Settings pages and the other tabs) on a
##    large panel 1.6 m ahead while paused, opened with the left controller's menu button
##    (the Touch's Start) or Esc on the desktop; frontend inputs: thumbsticks = d-pad,
##    A = accept, B = back, grips = LB / RB (tabs), X = INPUT_FRONTEND_X (Apply Changes);
##    desktop: arrows, Enter, Esc / Backspace, Q / E, Space.
## Scripts drive the movies through movie(name).call_method(...) exactly as the
## game's BEGIN_SCALEFORM_MOVIE_METHOD calls do (see scripts/ui/README.md).
## VR placement is the only intended difference from the game (FORMATS.md "UI").

const PHONE_MOVIES := {"michael": "cellphone_ifruit", "franklin": "cellphone_badger", "trevor": "cellphone_facade"}

var player: Node3D            # the Player rig (scripts/player/player.gd)
var character := "michael"
var phone: GfxPlayer
var phone_panel: GfxPanel3D
var radar: GfxRadar
var hud_panel: GfxPanel3D
var area_name: GfxPlayer
var pause: GfxPauseMap          # the MAP tab (header, map, buttons): GfxPauseMenu.map
var pause_menu: GfxPauseMenu
var pause_panel: GfxPanel3D
var pause_open := false
var _stick_t := 0.0
var _stick_held := false
var _player_physics := true
var phone_up := false
var _movies: Dictionary = {}
## the optional World menu (scripts/world_menu/world_menu.gd; off by default, a pause-menu row turns it on)
## (loaded when GameUi is built, not named here: the menu's code pulls in the combat and vehicle scripts)
var world_menu: Node

## Stability round 14: whether the pause menu or the save menu has the pad (FrontendState: the gameplay readers ignore
## the sticks and buttons meanwhile, as the game gives the pad to its frontend).
var frontend_open := false:
	set(v):
		frontend_open = v
		FrontendState.open = v

func _ready() -> void:
	_build_phone()
	_build_hud()
	_hook_hands.call_deferred()
	_hook_prefs()
	GfxLibrary.preload_movies(GfxPauseMenu.OPENING_MOVIES)
	world_menu = load("res://scripts/world_menu/world_menu.gd").attach(self)

## The Display / Gamepad rows that apply at once (QuestPrefs hooks).
func _hook_prefs() -> void:
	var prefs := QuestPrefs.get_prefs()
	prefs.hooks["PREF_DISPLAY_HUD"] = func(v: int) -> void: _apply_hud()
	prefs.hooks["PREF_RADAR_MODE"] = func(v: int) -> void: _apply_hud()
	prefs.hooks["PREF_SAFEZONE_SIZE"] = func(v: int) -> void:
		# Safezone Size 0..10: the margin per side, 10 = none, each step 0.5 % of the screen
		GfxGameServices.safe_margin = 0.005 * float(QuestPrefs.SLIDER_STEPS - v)
	prefs.hooks["PREF_FPS_LOOK_SENSITIVITY"] = func(v: int) -> void:
		if player != null and "turn_speed_scale" in player:
			player.set("turn_speed_scale", QuestPrefs.turn_scale(v))
	for p in ["PREF_DISPLAY_HUD", "PREF_SAFEZONE_SIZE", "PREF_FPS_LOOK_SENSITIVITY"]:
		if prefs.values.has(p):
			(prefs.hooks[p] as Callable).call(prefs.get_value(p))
	_apply_hud()

## The hooks go with this node: QuestPrefs is a static instance, freed at the very end of the shutdown, after this
## script; a lambda released after its script locks the freed script's mutex (the Quest's FORTIFY abort
## "pthread_mutex_lock called on a destroyed mutex" when the app is closed).
func _exit_tree() -> void:
	GfxLibrary.end_movie_preload()
	frontend_open = false
	var prefs := QuestPrefs.get_prefs()
	for p in ["PREF_DISPLAY_HUD", "PREF_RADAR_MODE", "PREF_SAFEZONE_SIZE", "PREF_FPS_LOOK_SENSITIVITY"]:
		prefs.hooks.erase(p)

## HUD Off hides the HUD panel; Radar Off hides the radar, Blips shows the blips without the map.
func _apply_hud() -> void:
	var prefs := QuestPrefs.get_prefs()
	var hud_on := prefs.get_value("PREF_DISPLAY_HUD") == 1 and script_hud
	var radar_mode := prefs.get_value("PREF_RADAR_MODE")
	if hud_panel != null:
		hud_panel.visible = hud_on and script_radar   # the panel holds the radar
	if radar != null:
		radar.visible = radar_mode != 0 and script_radar
		if "show_map" in radar:
			radar.show_map = radar_mode == 1

## A loaded movie by name for script-driven calls (the step 9 interpreter).
func movie(name: String) -> GfxPlayer:
	return _movies.get(name.to_lower())

func _build_phone() -> void:
	phone = GfxPlayer.new()
	if not phone.load_movie(PHONE_MOVIES.get(character, "cellphone_ifruit")):
		return
	_movies[phone.movie_def.name] = phone
	phone.scale = Vector2(2, 2)
	phone_panel = GfxPanel3D.make(phone, Vector2i(512, 688), Vector2(0.06, 0.0806))
	phone_panel.name = "Phone"
	phone_panel.layer_ok = true   # (text round 2: a composition layer on the headset, GfxPanel3D)
	phone_panel.text_layer()      # (text layers round 12-01: from a copy of its antialiased viewport)
	phone_panel.visible = false
	var hand: Node3D = player.get("left_hand") if player != null else null
	if hand != null:
		hand.add_child(phone_panel)
		# lying in the palm, screen towards the face
		phone_panel.transform = Transform3D(Basis.from_euler(Vector3(deg_to_rad(-60), 0, 0)), Vector3(0, 0.04, -0.06))
	else:
		add_child(phone_panel)

func _build_hud() -> void:
	radar = GfxRadar.new()
	radar.scale = Vector2(4, 4)
	area_name = GfxPlayer.new()
	var hud_root := Node2D.new()
	hud_root.add_child(radar)
	hud_panel = GfxPanel3D.make(hud_root, Vector2i(764, 544), Vector2(0.28, 0.2))
	hud_panel.name = "HudRadar"
	hud_panel.layer_ok = true   # (text round 2: a composition layer on the headset, GfxPanel3D)
	if not OLD_SEAT_RADAR:
		# the game's radar is drawn over the 3D view, never behind anything: the panel draws over the world, the cabin
		# and the body (vehicle and minimap round 11-01: seated, the dashboard / wheel / pillars covered it), under the
		# script screen (90) and the pause menu (100+)
		var m := hud_panel.quad.material_override as StandardMaterial3D
		m.no_depth_test = true
		m.render_priority = HUD_PRIORITY
	add_child(hud_panel)

## The radar panel's place, eye space (m): low left, 1.2 m ahead (frontend.xml's bottom-left minimap)
const HUD_OFFSET := Vector3(-0.42, -0.38, -1.2)
## Seated in a vehicle: the panel at this share of HUD_OFFSET (0.5 m ahead instead of 1.2), scaled by it, so it keeps
## the same direction and angular size. VR-forced (FORMATS "Vehicle handling and minimap round (11-01)"): the game's
## radar is a screen overlay; a world panel 1.2 m out is inside the dashboard. 0.5 m is in front of the dash, the door
## and the A-pillar of every class measured (tailgater, landstalker, bike, plane); the wheel rim and the hands
## (0.35-0.45 m) are nearer, and the panel draws over them (no depth test)
const HUD_SEAT_K := 0.5 / 1.2
const HUD_PRIORITY := 80
## QC_OLD_SEAT_RADAR=1: before the round (depth-tested panel at 1.2 m in the vehicle too)
static var OLD_SEAT_RADAR := OS.get_environment("QC_OLD_SEAT_RADAR") not in ["", "0"]
var _hud_seat := 1.0

## The radar panel's distance scale for the player's state: HUD_SEAT_K seated, else 1.
static func hud_seat_scale(p: Node) -> float:
	if OLD_SEAT_RADAR or p == null or not ("seated" in p):
		return 1.0
	return HUD_SEAT_K if bool(p.get("seated")) else 1.0

func set_phone_up(up: bool) -> void:
	phone_up = up
	if phone_panel != null:
		phone_panel.visible = up

## The cellphone scripts' movie in the hand (they request cellphone_ifruit / _badger / _facade /
## _prologue by who is playing): loads it into the phone if another one is there. Returns the player.
func set_phone_movie(movie_name: String) -> GfxPlayer:
	var nm := movie_name.to_lower()
	if phone != null and phone.movie_def != null and phone.movie_def.name == nm:
		return phone
	if not GfxLibrary.has_movie(nm):
		return null
	var p := GfxPlayer.new()
	if not p.load_movie(nm):
		p.free()
		return null
	p.scale = Vector2(2, 2)
	if phone_panel != null:
		var old := phone
		# the screen keeps the movie's own stage shape (cellphone_prologue's is wider than the iFruit's)
		var st := p.stage_size()
		phone_panel.viewport.size = Vector2i(int(st.x * 2.0), int(st.y * 2.0))
		(phone_panel.quad.mesh as QuadMesh).size = Vector2(0.06, 0.06 * st.y / st.x)
		phone_panel.content = p
		phone_panel.viewport.add_child(p)
		if old != null:
			_movies.erase(old.movie_def.name if old.movie_def != null else "")
			old.queue_free()
		phone_panel.refresh()
	phone = p
	_movies[nm] = p
	return p

## The scripts' DISPLAY_HUD / DISPLAY_RADAR (the bridge): off hides the HUD panel / the radar on top
## of the Display settings.
var script_hud := true
var script_radar := true
func set_script_hud(hud: bool, radar_shown: bool) -> void:
	if hud == script_hud and radar_shown == script_radar:
		return
	script_hud = hud
	script_radar = radar_shown
	_apply_hud()

## A haptic pulse on a hand ("left_hand" / "right_hand"), e.g. the ringing phone.
func haptic(side: String, amplitude: float, seconds: float) -> void:
	var hand: Variant = player.get(side) if player != null else null
	if hand is XRController3D and (hand as XRController3D).get_is_active():
		(hand as XRController3D).trigger_haptic_pulse("haptic", 0.0, amplitude, seconds, 0.0)

## The phone hand (left) raised to the face: within `dist` of the eyes and not more than `below`
## under them (VR: raise to answer).
func phone_raised(dist: float, below: float) -> bool:
	var hand: Variant = player.get("left_hand") if player != null else null
	var cam := get_viewport().get_camera_3d() if get_viewport() != null else null
	if not (hand is XRController3D) or cam == null or not (hand as XRController3D).get_is_active():
		return false
	var hp := (hand as Node3D).global_position
	var ep := cam.global_position
	return hp.distance_to(ep) < dist and hp.y > ep.y - below

## Pause menu round (11-30; the user asked for the help text's treatment for the pause menu too). The pause menu and the
## scripts' save menu are composition layers on the headset drawn from a copy of their antialiased viewport
## (GfxPanel3D.layer_copy, as the script screen since 11-11): only the copy's one TextureRect draws into the layer's
## swapchain, so the menus' screen-reading content (the MAP tab's fog-of-war CanvasGroup, the movies' clip groups), which
## crashed the headset when it drew into a swapchain itself (text round 2, 11-08), stays in the panel's own viewport.
## An overlay: in VR the menus' quads are drawn over everything at MENU_PRIORITY, over the backdrop shell's 100
## (_show_pause_backdrop, as before), so they stay layers while the shell is up. QC_OLD_PAUSE_LAYER=1: before (the menus
## in the eye buffer).
const MENU_PRIORITY := 101
static var _old_pause_layer := -1

static func old_pause_layer() -> bool:
	if _old_pause_layer < 0:
		_old_pause_layer = 1 if OS.get_environment("QC_OLD_PAUSE_LAYER") == "1" else 0
	return _old_pause_layer == 1

static func configure_menu_panel(p: GfxPanel3D) -> void:
	if old_pause_layer():
		p.layer_ok = false   # (the pause map's CanvasGroup / screen texture: GfxPanel3D.layer_ok)
		return
	p.layer_ok = true
	p.layer_copy = true
	p.skip_viewports = true

## (benches and tests) the menus built as on the headset (the VR menu, its backdrop shell) without an XR viewport
static var force_vr := false

func _vr_view() -> bool:
	return force_vr or (get_viewport() != null and get_viewport().use_xr)

func show_pause(on: bool) -> void:
	if on and save_open:
		return   # the scripts' save menu has the screen
	if on and pause_panel == null:
		pause_menu = GfxPauseMenu.new()
		pause_menu.vr = _vr_view()
		pause_menu.closed.connect(func() -> void: show_pause(false))
		# GAME > Load Game / New Game (scripts/save/story_session.gd): the running story ends, the chosen one boots
		pause_menu.mission_check = func() -> bool: return StorySession.on_mission(get_tree())
		pause_menu.load_chosen.connect(func(slot: String) -> void: StorySession.load_slot(get_tree(), slot))
		pause_menu.new_game_chosen.connect(func() -> void: StorySession.new_game(get_tree()))
		pause_panel = GfxPanel3D.make(pause_menu, Vector2i(1280, 720), Vector2(1.6, 0.9))
		pause_panel.name = "PauseMenu"
		configure_menu_panel(pause_panel)
		add_child(pause_panel)
		pause = pause_menu.map
	if pause_panel != null:
		pause_panel.visible = on
		if pause != null:
			pause.shown = on
		if on and not pause_open and pause_menu != null and pause_menu.is_node_ready():
			pause_menu.reopen()
		pause_open = on
		frontend_open = pause_open or save_open
		if player != null:
			# the rig stands still while the menu has the sticks
			if on:
				_player_physics = player.is_physics_processing()
				player.set_physics_process(false)
			else:
				player.set_physics_process(_player_physics)
		if on and player != null:
			var cam := get_viewport().get_camera_3d()
			if cam != null:
				var fwd := -cam.global_transform.basis.z
				_pause_yaw = atan2(-fwd.x, -fwd.z)
				_place_pause(true)
		_show_pause_backdrop(on)

## VR: the menu is held in front of the eyes like the game's full-screen menu: it stays
## PAUSE_DIST ahead of the head wherever the head moves (no walking up to it or away from
## it), level, and turns with the head once the head has looked more than PAUSE_RECENTRE
## degrees away from it (the game's screen-space menu has no world position).
const PAUSE_DIST := 1.6
const PAUSE_RECENTRE := 25.0
var _pause_yaw := 0.0
var _pause_backdrop: MeshInstance3D

func _place_pause(snap: bool) -> void:
	var cam := get_viewport().get_camera_3d() if get_viewport() != null else null
	var panel := save_panel if save_open else pause_panel
	if cam == null or panel == null:
		return
	var f := -cam.global_transform.basis.z
	var yaw := atan2(-f.x, -f.z)
	var d := wrapf(yaw - _pause_yaw, -PI, PI)
	if absf(d) > deg_to_rad(PAUSE_RECENTRE):
		_pause_yaw += d - signf(d) * deg_to_rad(PAUSE_RECENTRE)
	var fwd := Vector3(-sin(_pause_yaw), 0.0, -cos(_pause_yaw))
	var target := cam.global_position + fwd * PAUSE_DIST
	panel.global_position = target if snap else panel.global_position.lerp(target, 0.5)
	panel.look_at(cam.global_position, Vector3.UP, true)
	if _pause_backdrop != null:
		_pause_backdrop.global_position = cam.global_position

## The world behind the menu (the game's PauseMenuIn effect: blurred, desaturated, darkened,
## GfxPauseBackdrop on a flat screen): in VR a dark shell around the head, drawn over the
## world and under the menu, so the menu reads as the screen-filling menu it is, not as an
## object in the world. VR-forced: the headset cannot blur the world per eye within the
## frame budget; the shell keeps the darkening (FITTED 0.6 alpha, to compare with the
## ui_pause_* references' mean darkening).
func _show_pause_backdrop(on: bool) -> void:
	if not _vr_view():
		return
	if on and _pause_backdrop == null:
		_pause_backdrop = MeshInstance3D.new()
		_pause_backdrop.name = "PauseBackdrop"
		var sph := SphereMesh.new()
		sph.radius = 3.0
		sph.height = 6.0
		sph.flip_faces = true
		_pause_backdrop.mesh = sph
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.albedo_color = Color(0.0, 0.0, 0.0, 0.6)
		m.no_depth_test = true
		m.render_priority = 100
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		_pause_backdrop.material_override = m
		_pause_backdrop.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(_pause_backdrop)
	# the menu over the shell (and over anything nearer than the menu)
	for p in [pause_panel, save_panel]:
		var pm := (p as GfxPanel3D).quad.material_override as StandardMaterial3D if p != null else null
		if pm != null:
			pm.no_depth_test = true
			pm.render_priority = 101
	if _pause_backdrop != null:
		_pause_backdrop.visible = on
	# (text round 2: panels under the backdrop's priority 100 go back into the eye buffer while it is up, dimmed by it
	# as before; the menus at 101 stay composition layers over it)
	GfxPanel3D.eye_cover_priority = 100 if on else -1000

## The scripts' save menu (savegame_bed / save_anywhere: SET_SAVE_MENU_ACTIVE; scripts/save/save_ui.gd): the game's
## FE_MENU_VERSION_SAVEGAME (GfxPauseMenu version SAVEGAME) on a panel placed as the pause menu's, with its backdrop;
## it has the frontend inputs until a slot is saved or Back cancels (SaveUi then calls close_save_menu).
var save_menu: GfxPauseMenu
var save_panel: GfxPanel3D
var save_open := false

func open_save_menu() -> GfxPauseMenu:
	if pause_open:
		show_pause(false)
	if save_panel == null:
		save_menu = GfxPauseMenu.new()
		save_menu.version = GfxPauseMenu.SAVEGAME
		save_menu.vr = _vr_view()
		save_panel = GfxPanel3D.make(save_menu, Vector2i(1280, 720), Vector2(1.6, 0.9))
		save_panel.name = "SaveMenu"
		configure_menu_panel(save_panel)
		add_child(save_panel)
	elif save_menu.is_node_ready():
		save_menu.reopen()
	save_panel.visible = true
	save_open = true
	frontend_open = true
	if player != null:
		_player_physics = player.is_physics_processing()
		player.set_physics_process(false)
		var cam := get_viewport().get_camera_3d()
		if cam != null:
			var fwd := -cam.global_transform.basis.z
			_pause_yaw = atan2(-fwd.x, -fwd.z)
			_place_pause(true)
	_show_pause_backdrop(true)
	return save_menu

func close_save_menu() -> void:
	if not save_open:
		return
	save_open = false
	frontend_open = pause_open
	if save_panel != null:
		save_panel.visible = false
	if player != null:
		player.set_physics_process(_player_physics)
	_show_pause_backdrop(false)

## Frontend input to the pause menu (or opening it).
func pause_input(action: String) -> void:
	if save_open:
		if action != "start" and save_menu != null:
			save_menu.input(action)
		return
	if not pause_open:
		if action == "start":
			show_pause(true)
		return
	if action == "start":
		show_pause(false)
		return
	pause_menu.input(action)

func _hook_hands() -> void:
	if player == null:
		return
	for side in ["left_hand", "right_hand"]:
		var hand: Variant = player.get(side)
		if hand is XRController3D and not (hand as XRController3D).button_pressed.is_connected(_on_hand_button):
			(hand as XRController3D).button_pressed.connect(_on_hand_button.bind(side))

func _on_hand_button(button: String, side: String) -> void:
	match button:
		"menu_button":
			# the optional World menu takes the menu button with the right grip held (and while it is open)
			if side == "left_hand" and world_menu != null and bool(world_menu.call("menu_button")):
				return
			if side == "left_hand":
				# the travel menu (quest_travel.gd) keeps the menu button with the left grip held
				var hand: XRController3D = player.get("left_hand")
				if hand != null and hand.get_float("grip") > 0.6:
					return
				pause_input("start")
		"ax_button":
			if pause_open or save_open:
				pause_input("accept" if side == "right_hand" else "apply")
		"by_button":
			if pause_open or save_open:
				pause_input("back" if side == "right_hand" else "back")
		"grip_click":
			if pause_open or save_open:
				pause_input("tab_left" if side == "left_hand" else "tab_right")

func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	var k: int = (event as InputEventKey).keycode
	if not pause_open and not save_open:
		if k == KEY_ESCAPE and str(_game_value("capture_name", "")).is_empty():
			pause_input("start")
		return
	var map := {KEY_UP: "up", KEY_DOWN: "down", KEY_LEFT: "left", KEY_RIGHT: "right", KEY_ENTER: "accept",
		KEY_KP_ENTER: "accept", KEY_ESCAPE: "back", KEY_BACKSPACE: "back", KEY_Q: "tab_left", KEY_E: "tab_right",
		KEY_SPACE: "apply"}
	if map.has(k):
		pause_input(map[k])
		get_viewport().set_input_as_handled()

func _scripts_running() -> bool:
	return get_parent() != null and get_parent().get_node_or_null("ScriptHost") != null

## A property of the Game autoload (absent in the headless UI tests).
func _game_value(prop: String, default: Variant) -> Variant:
	var g := get_node_or_null("/root/Game")
	return g.get(prop) if g != null else default

## Thumbsticks as the d-pad while the menu is open (either hand), with the frontend's
## hold-to-repeat.
func _pause_sticks(delta: float) -> void:
	if not (pause_open or save_open) or player == null or not bool(_game_value("is_xr", false)):
		return
	var v := Vector2.ZERO
	for side in ["left_hand", "right_hand"]:
		var hand: Variant = player.get(side)
		if hand is XRController3D:
			var s: Vector2 = (hand as XRController3D).get_vector2("primary")
			if s.length() > v.length():
				v = s
	if v.length() < 0.3:
		_stick_t = 0.0
		_stick_held = false
		return
	_stick_t -= delta
	if _stick_held and _stick_t > 0.0:
		return
	# first push at once, then repeat after 0.4 s every 0.15 s
	_stick_t = 0.15 if _stick_held else 0.4
	_stick_held = true
	if absf(v.y) > absf(v.x):
		pause_input("up" if v.y > 0.0 else "down")
	else:
		pause_input("right" if v.x > 0.0 else "left")

func _process(_d: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(_d)
	FrameProbe.add("ui", Time.get_ticks_usec() - t0)

func _process_body(_d: float) -> void:
	_pause_sticks(_d)
	if pause_open or save_open:
		_place_pause(true)
	# the raw phone toggle only without the game's scripts: with them (story mode, free roam's scripts) the phone
	# button is INPUT_PHONE to cellphone_controller, which brings the phone out (GfxScriptBridge)
	if Input.is_action_just_pressed("phone") and not FrontendState.text_entry and not _scripts_running():
		set_phone_up(not phone_up)
	var cam := get_viewport().get_camera_3d()
	if cam != null and hud_panel != null:
		# low left, 1.2 m ahead, turned to face the eyes; follows the head. The follow runs in
		# the player rig's frame (the panel is the rig's child), so the rig's own motion (a car
		# at speed: ~0.4 m a frame) carries it exactly and only head turns are smoothed; the
		# 10-18 playtest's world-space lerp left it ~1.7 m behind at 30 m/s, out of view while
		# driving. The rate is per second (0.2 a frame at 72 fps), not per frame.
		if player != null and hud_panel.get_parent() != player:
			hud_panel.get_parent().remove_child(hud_panel)
			player.add_child(hud_panel)
		var eye := cam.global_transform
		var t := player.global_transform.affine_inverse() * eye if player != null else eye
		# seated (vehicle and minimap round 11-01: the cabin hid the radar): the same direction and angular size, nearer
		# (HUD_SEAT_DIST, the panel scaled to match), in front of the dashboard, the door and the bike's tank
		var seat := hud_seat_scale(player)
		var target := t.origin + t.basis * (HUD_OFFSET * seat)
		var k := 1.0 - pow(0.8, _d * 72.0)
		if seat != _hud_seat:
			k = 1.0   # (getting in / out: straight to the new spot, no glide through the cabin)
			_hud_seat = seat
			hud_panel.scale = Vector3.ONE * seat
		if player != null:
			hud_panel.position = hud_panel.position.lerp(target, k)
		else:
			hud_panel.global_position = hud_panel.global_position.lerp(target, k)
		hud_panel.look_at(eye.origin, Vector3.UP, true)
		hud_panel.scale = Vector3.ONE * seat
	if radar != null and player != null:
		var p: Vector3 = player.global_position
		# Godot (x, y up, z) -> GTA (x, -z) metres on the ground plane
		radar.world_pos = Vector2(p.x, -p.z)
		if cam != null:
			var f := -cam.global_transform.basis.z
			radar.heading = rad_to_deg(atan2(-f.x, -f.z))
		radar.player_heading = radar.heading
