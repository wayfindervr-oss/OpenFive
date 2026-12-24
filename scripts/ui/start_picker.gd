class_name StartPicker
extends Node3D
## The start picker (a testing / VR addition: GTA V has no such screen, FORMATS.md "VR differences
## (allowed)"): shown at launch before the world loads, it chooses between
##   FREE ROAM                     the city without the story scripts (the default before the picker),
##   STORY MODE: NEW GAME          the game's own story flow from the prologue (what `--scripts` runs), and
##   STORY MODE: REPOSSESSION      TEST entry: `--scripts --story-start=armenian2` (scripts/script_vm/
##                                 story_start.gd); goes once the chain passes from a clean boot.
##   STORY MODE: CONTINUE          the newest loadable save (scripts/save/save_game.gd; `--continue`), shown and
##                                 highlighted when there is one (unless free roam was the last choice);
##   STORY MODE: LOAD GAME         the save slots, newest first ("<slot> - <last mission>", the time of saving; a
##                                 save of another format or other scripts dimmed with its reason); `--load=<slot>`.
## The last choice is remembered (user://questcity_start.cfg) and highlighted; after AUTO_S seconds
## without input the highlighted choice starts, so a plain launch still runs hands-free.
## Launch arguments win: `--scripts` / `--story-start=` start the story at once, `--no-picker` and any
## `--capture=` skip the picker (free roam), `--picker-timeout=<s>` sets the countdown (0: wait).
## Checks: `--picker` shows it even then, `--start-cfg=<path>` stores the choice elsewhere
## (scripts/capture/start_picker_check.gd).
##
## Look: the game's frontend, where we have it: the pause menu's list rows (black rows, the selected
## one white with black text, the single-player tab colour over them), its $Font2 text, the header's $Font5 title and
## the instructional-button prompts, on a 1280 x 720 stage. The texts are the game's (global.gxt2:
## LOADING_SPLAYER "Story Mode", the "New Game" label, M_ARM2 "Repossession", IB_SELECT "Select") except
## the free-roam row, "(test)" and the descriptions, which the game has no text for.
##
## VR: its own rig (the player is not built yet) in a black void; the panel is held 1.6 m in front of
## the eyes like the pause menu (GameUi._place_pause: level, turns with the head past 25 deg). Either
## controller's laser (aim pose) highlights a row; trigger or A / X starts it; a stick up / down moves
## the highlight. Desktop: Up / Down (W / S), Enter / Space / E, or the mouse.
##
## STORY MODE checks the story data first (story_missing): the scripts (gamedata/scripts in the
## build, or questcity_story.pck beside the other packs) and the native script library (libysc).
## Without them the row is dimmed and choosing it shows why instead of starting.

## story: run the story scripts; story_start: StoryStart's mission ("" = the flow from a new game)
signal chosen(story: bool, story_start: String)

const CFG := "user://questcity_start.cfg"
const AUTO_S := 5.0
const STAGE := Vector2i(1280, 720)
const PANEL_M := Vector2(1.6, 0.9)
const DIST := 1.6
const RECENTRE := 25.0
const EYE_HEIGHT := 1.65
## layout (stage px), modelled on the pause menu's list column and its instructional buttons
const LIST_X := 400.0
const LIST_W := 480.0
const ROW_H := 46.0
const LIST_Y := 262.0
const ROW_PX := 24.0
const DESC_PX := 19.0
const TITLE_PX := 92.0
const BG := Color(0, 0, 0, 0.63)
## row ids (the rows on show: `order`)
const FREE := 0
const STORY := 1         # new game
const REPO := 2          # test: the story start at Repossession
const CONTINUE := 3      # the newest loadable save (SaveGame.latest), shown only when there is one
const LOAD := 4          # the save slot list (SaveGame.list), shown only when there are saves
const ROWS := 5
## the stored mode and the StoryStart mission per row id ("load:<slot>" = SaveGame's slot, main.gd `--load=`)
const MODES := ["free", "story", "story:armenian2", "story:continue", "story:load"]
const STARTS := ["", "", "armenian2", "load:", "load:"]
const LIST_ROWS := 9     # save rows on show in the Load Game list

## tests point these elsewhere
static var CFG_OVERRIDE := ""
static var timeout_override := -1.0

var sel := FREE                 # the highlighted row id (in the Load Game list: the index in `saves`)
var order: Array = [FREE, STORY, REPO]   # the row ids on show, top to bottom
var saves: Array = []           # SaveGame.list(): the slots' meta, newest first
var continue_slot := ""         # SaveGame.latest() ("" = no loadable save: no Continue row)
var listing := false            # the Load Game list is up (Back returns to the rows)
var _main_sel := FREE
var story_reason := ""          # why story mode cannot start ("" = it can)
var message := ""               # shown in the description box after a refused choice
var auto_left := AUTO_S         # countdown seconds left; < 0 = stopped
var done := false

var _origin: Node3D
var _head: Node3D
var _hands: Array = []          # XRController3D
var _lasers: Array = []         # MeshInstance3D per hand
var _hover := [-2, -2]          # row each laser hovered last frame (-2 = not sampled yet)
var _stick_ready := [true, true]
var _mouse_hover := -2
var _panel: GfxPanel3D
var _canvas: Node2D
var _yaw := 0.0
var _placed := false
var _shown_s := -1
var _font: GfxFont
var _title_font: GfxFont
var _texts := {}

# -- launch decision ------------------------------------------------------------------------------------------------

## The streamed game world: asked for with `--world=quest`, and what the shipped app always loads unless a `--world=`
## argument says otherwise (release acceptance 12-22: a new player has no arguments file, and the app came up on the
## empty placeholder ground; every development headset had `--world=quest` in its file).
static func quest_world_wanted(args: PackedStringArray, shipped := OS.has_feature("template")) -> bool:
	for a in args:
		if a.begins_with("--world="):
			return a == "--world=quest"
	return shipped

## "story" / "free" when the arguments decide, "" when the picker is shown.
static func forced_mode(args: PackedStringArray, capture_name := "") -> String:
	for a in args:
		if a.begins_with("--start-cfg="):
			CFG_OVERRIDE = a.trim_prefix("--start-cfg=")
	if "--picker" in args:
		return ""   # shown whatever else is asked (the picker's own capture check)
	if "--scripts" in args:
		return "story"
	for a in args:
		if a.begins_with("--story-start=") or a.begins_with("--load=") or a == "--continue":
			return "story"
	if "--no-picker" in args or not capture_name.is_empty():
		return "free"
	for a in args:
		if a.begins_with("--capture=") or a.begins_with("--quit-after"):
			return "free"
	return ""

## Why story mode cannot start, or "" when its data and the script library are there.
static func story_missing() -> String:
	var why := PackedStringArray()
	var have_scripts := FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/startup.qsc") \
		and FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/main.qsc")
	if not have_scripts:
		for p in ScriptHost.STORY_PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				have_scripts = true   # ScriptHost mounts it when the story starts
				break
	if not have_scripts:
		why.append("no story scripts (gamedata/scripts or questcity_story.pck)")
	if not ClassDB.class_exists("YscVmNative"):
		why.append("the script library (libysc) is not loaded")
	return "; ".join(why)

static func _cfg_path() -> String:
	return CFG_OVERRIDE if not CFG_OVERRIDE.is_empty() else CFG

## The last choice's row (FREE also when nothing was stored or storage fails).
static func last_row() -> int:
	var c := ConfigFile.new()
	if c.load(_cfg_path()) != OK:
		return FREE
	return maxi(MODES.find(str(c.get_value("start", "mode", "free"))), FREE)

static func _stored() -> bool:
	var c := ConfigFile.new()
	return c.load(_cfg_path()) == OK and c.has_section_key("start", "mode")

## The saves and the rows they add: Continue (the newest loadable save) and Load Game (any save) above New Game.
func refresh_saves() -> void:
	saves = SaveGame.list()
	continue_slot = SaveGame.latest()
	order = [FREE]
	if continue_slot != "":
		order.append(CONTINUE)
	if not saves.is_empty():
		order.append(LOAD)
	order.append_array([STORY, REPO])

static func remember(row: int) -> void:
	var c := ConfigFile.new()
	c.load(_cfg_path())   # keep other keys; a missing / unreadable file starts empty
	c.set_value("start", "mode", MODES[clampi(row, 0, ROWS - 1)])
	var err := c.save(_cfg_path())
	if err != OK:
		push_warning("[start_picker] cannot store the choice (%d)" % err)

# -- set-up ---------------------------------------------------------------------------------------------------------

func _ready() -> void:
	story_reason = story_missing()
	refresh_saves()
	sel = last_row()
	# with a save, Continue is the default (unless free roam was the last choice)
	if continue_slot != "" and (sel != FREE or not _stored()):
		sel = CONTINUE
	if not sel in order:
		sel = STORY if sel == LOAD else FREE
	var args := OS.get_cmdline_user_args() + LaunchGuard.file_args()
	auto_left = timeout_override if timeout_override >= 0.0 else LaunchGuard.num(args, "--picker-timeout=", AUTO_S, 0.0, 120.0)
	if auto_left <= 0.0:
		auto_left = -1.0
	countdown_full = auto_left
	_font = GfxLibrary.font("$Font2")
	_title_font = GfxLibrary.font("$Font5")
	if _title_font == null:
		_title_font = _font
	_texts = {
		"story": _t("LOADING_SPLAYER", "Story Mode"),
		"new": _th(0x4daf1d23, "New Game"),   # global.gxt2's "New Game" (label known by its hash)
		"repo": _t("M_ARM2", "Repossession"),
		"select": _t("IB_SELECT", "Select"),
		"back": _t("IB_BACK", "Back"),
		"load": _t("PM_PANE_LOA", "Load Game"),
		"continue": "Continue",
		"autosave": "Autosave",
	}
	var ng := _t("PM_PANE_NEW", "")
	if ng != "":
		_texts["new"] = ng
	_build_void()
	_build_rig()
	_canvas = Node2D.new()
	_canvas.draw.connect(_draw_canvas)
	_panel = GfxPanel3D.make(_canvas, STAGE, PANEL_M)
	_panel.name = "StartPanel"
	add_child(_panel)
	if story_reason != "":
		push_warning("[start_picker] story mode unavailable: " + story_reason)
	print("[start_picker] shown (last: %s, auto %s)" % [MODES[sel],
		"off" if auto_left < 0.0 else "%.0f s" % auto_left])

## XR mode (the Game autoload turns the root viewport's XR on; not named here so the class compiles in tests)
func _xr() -> bool:
	return get_viewport() != null and get_viewport().use_xr

func _t(label: String, fallback: String) -> String:
	var s := GfxText.raw(label)
	return s if s != "" else fallback

func _th(h: int, fallback: String) -> String:
	var s := GfxText.raw_hash(h)
	return s if s != "" else fallback

func _build_void() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color.BLACK
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color.BLACK
	var we := WorldEnvironment.new()
	we.name = "Void"
	we.environment = env
	add_child(we)

func _build_rig() -> void:
	if _xr():
		var o := XROrigin3D.new()
		o.name = "PickerRig"
		o.current = true
		add_child(o)
		var cam := XRCamera3D.new()
		o.add_child(cam)
		_head = cam
		for tracker in [&"left_hand", &"right_hand"]:
			var h := XRController3D.new()
			h.tracker = tracker
			h.pose = &"aim"
			o.add_child(h)
			h.button_pressed.connect(_on_xr_button)
			_hands.append(h)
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
			h.add_child(laser)
			_lasers.append(laser)
		_origin = o
	else:
		var cam := Camera3D.new()
		cam.name = "PickerCamera"
		cam.position.y = EYE_HEIGHT
		add_child(cam)
		cam.make_current()
		_head = cam
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

# -- per frame ------------------------------------------------------------------------------------------------------

func _process(delta: float) -> void:
	if done:
		return
	_place(not _placed)
	_placed = true
	for i in _hands.size():
		_update_hand(i)
	if auto_left >= 0.0 and _xr() and not old_countdown():
		if hold_step(delta, _xr_ready()):
			_redraw_if_changed()
			return
	if auto_left >= 0.0:
		auto_left -= delta
		if auto_left <= 0.0:
			auto_left = -1.0
			choose(sel if story_reason == "" else FREE, true)
			return
	_redraw_if_changed()

func _redraw_if_changed() -> void:
	var s := ceili(auto_left) if auto_left >= 0.0 else -1
	if s != _shown_s:
		_shown_s = s
		_redraw()

## Headset bugs 11-10 (2): the countdown ran from the launch, before the player could see the picker. Every headset
## session since frame pacing (11-07: --frame-lock=45) auto-started free roam at 5.1 s ("chose free (auto)"; the
## 11-01..11-06 sessions show the player's own pick at 1.4-3 s): the session is focused only at ~1.4 s and the display
## then changes mode twice (90 -> 72 Hz at launch, 72 -> 90 Hz when RefreshRate asks for the lock's rate at ~1.35 s;
## logcat dsi_display_set_mode / DisplaySyncGate), so of the 5 s little or nothing was on show. In VR the countdown now
## waits (shown full) until the session is focused, the wearer is present (XR_EXT_user_presence, when the runtime has
## it) and the start-up refresh rate is set, for SETTLE_S in a row; it starts again from AUTO_S when that is lost
## (headset off, the system menu). A launch that is never ready (no one wearing it) still counts down after HOLD_MAX_S.
## QC_OLD_PICKER_COUNTDOWN=1: from the launch, as before. The desktop never waits.
const SETTLE_S := 1.0
const HOLD_MAX_S := 60.0
static func old_countdown() -> bool:
	return OS.get_environment("QC_OLD_PICKER_COUNTDOWN") == "1"
var countdown_full := AUTO_S
var counting := false      # the countdown runs (the picker has been on show)
var _ready_for := 0.0
var _held_s := 0.0
var _by_ready := false     # the countdown started because the session was ready (not HOLD_MAX_S)

## The VR session can show the picker: focused, worn, its start-up refresh rate set.
func _xr_ready() -> bool:
	var xr := XRServer.find_interface("OpenXR")
	if xr == null or not xr.is_initialized():
		return false
	if xr.has_method("get_session_state") and int(xr.call("get_session_state")) != 5:   # SESSION_STATE_FOCUSED
		return false
	if xr.has_method("is_user_presence_supported") and bool(xr.call("is_user_presence_supported")) \
			and not bool(xr.call("is_user_present")):
		return false
	return RefreshRate.settled

## One frame of the countdown's hold; true: the countdown waits this frame (auto_left kept full).
func hold_step(delta: float, ready: bool) -> bool:
	_ready_for = _ready_for + delta if ready else 0.0
	if not counting:
		_held_s += delta
		var settled := _ready_for >= SETTLE_S
		if settled or _held_s >= HOLD_MAX_S:
			counting = true
			_by_ready = settled
			auto_left = countdown_full
			print("[start_picker] countdown starts (%s, held %.1f s)" % ["the session is focused and settled" if settled else "never ready", _held_s])
			return false
		return true
	if not ready and _by_ready:
		counting = false
		auto_left = countdown_full
		print("[start_picker] countdown held (the session lost focus or the wearer)")
		return true
	return false

## The panel PAUSE-menu style: DIST ahead of the eyes at eye level, turning with the head past RECENTRE.
func _place(snap: bool) -> void:
	if _head == null or _panel == null:
		return
	var f := -_head.global_transform.basis.z
	var yaw := atan2(-f.x, -f.z)
	if snap:
		_yaw = yaw
	var d := wrapf(yaw - _yaw, -PI, PI)
	if absf(d) > deg_to_rad(RECENTRE):
		_yaw += d - signf(d) * deg_to_rad(RECENTRE)
	var fwd := Vector3(-sin(_yaw), 0.0, -cos(_yaw))
	var eye := _head.global_position
	if _xr() and eye.y < 0.5:
		eye.y = EYE_HEIGHT   # an eye-level tracking space (Player's fallback): the panel still at a standing eye
	var target := eye + fwd * DIST
	_panel.global_position = target if snap else _panel.global_position.lerp(target, 0.3)
	_panel.look_at(eye, Vector3.UP, true)

## The stage point a ray hits on the panel, or (-1, -1).
func _stage_hit(from: Vector3, dir: Vector3) -> Vector2:
	var n := _panel.global_transform.basis.z.normalized()
	var denom := n.dot(dir)
	if absf(denom) < 1e-5:
		return Vector2(-1, -1)
	var t := n.dot(_panel.global_position - from) / denom
	if t <= 0.0:
		return Vector2(-1, -1)
	var lp := _panel.global_transform.affine_inverse() * (from + dir * t)
	var uv := Vector2(lp.x / PANEL_M.x + 0.5, 0.5 - lp.y / PANEL_M.y)
	if uv.x < 0.0 or uv.x > 1.0 or uv.y < 0.0 or uv.y > 1.0:
		return Vector2(-1, -1)
	return uv * Vector2(STAGE)

func _row_at(p: Vector2) -> int:
	if p.x < LIST_X or p.x > LIST_X + LIST_W:
		return -1
	var r := floori((p.y - LIST_Y) / ROW_H)
	return r if r >= 0 and r < _count() else -1

## rows on show (the Load Game list: its saves), the highlighted row's place among them, the row id at a place
func _count() -> int:
	return mini(saves.size(), LIST_ROWS) if listing else order.size()

func _pos() -> int:
	return sel if listing else maxi(order.find(sel), 0)

func _at(pos: int) -> int:
	pos = clampi(pos, 0, _count() - 1)
	return pos if listing else int(order[pos])

func _update_hand(i: int) -> void:
	var h: XRController3D = _hands[i]
	var laser: MeshInstance3D = _lasers[i]
	laser.visible = h.get_has_tracking_data()
	if not laser.visible:
		return
	var from := h.global_position
	var dir := -h.global_basis.z
	var p := _stage_hit(from, dir)
	var length := 3.0
	if p.x >= 0.0:
		var n := _panel.global_transform.basis.z.normalized()
		length = n.dot(_panel.global_position - from) / n.dot(dir)
	laser.scale = Vector3(1, 1, length)
	laser.position = Vector3(0, 0, -length * 0.5)
	# only a change of the hovered row counts (a controller lying still must not stop the countdown)
	var row := _row_at(p) if p.x >= 0.0 else -1
	if _hover[i] != -2 and row != _hover[i] and row >= 0:
		_select(_at(row))
	_hover[i] = row
	var st := h.get_vector2("primary")
	if absf(st.y) < 0.3:
		_stick_ready[i] = true
	elif _stick_ready[i] and absf(st.y) > 0.6:
		_stick_ready[i] = false
		_select(_at(_pos() + (-1 if st.y > 0.0 else 1)))

func _on_xr_button(button: String) -> void:
	if button in ["trigger_click", "ax_button"]:
		choose(sel)
	elif button == "by_button":
		back()

## Back (B / Escape / Backspace): from the Load Game list to the rows.
func back() -> void:
	if listing and not done:
		listing = false
		sel = _main_sel
		message = ""
		_redraw()

func _unhandled_input(event: InputEvent) -> void:
	if done:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_UP, KEY_W:
				_select(_at(_pos() - 1))
			KEY_DOWN, KEY_S:
				_select(_at(_pos() + 1))
			KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9:
				if event.keycode - KEY_1 < _count():
					_select(_at(event.keycode - KEY_1))
			KEY_ENTER, KEY_KP_ENTER, KEY_SPACE, KEY_E:
				choose(sel)
			KEY_ESCAPE, KEY_BACKSPACE:
				back()
	elif event is InputEventMouse and _head is Camera3D and not _xr():
		var cam := _head as Camera3D
		var row := _row_at(_stage_hit(cam.project_ray_origin(event.position), cam.project_ray_normal(event.position)))
		if event is InputEventMouseMotion:
			if _mouse_hover != -2 and row != _mouse_hover and row >= 0:
				_select(_at(row))
			_mouse_hover = row
		elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT and row >= 0:
			_select(_at(row))
			choose(_at(row))
		elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
			back()

## Moves the highlight; any input stops the countdown.
func _select(row: int) -> void:
	auto_left = -1.0
	if row != sel:
		sel = row
		message = ""
	_redraw()

## Starts a row: free roam, or a story row only with its data (otherwise the reason is shown).
func choose(row: int, auto := false) -> void:
	if done:
		return
	if listing:
		_choose_save(row)
		return
	row = clampi(row, 0, ROWS - 1)
	if row != FREE and story_reason != "":
		sel = row
		auto_left = -1.0
		message = "Story Mode cannot start: %s." % story_reason
		print("[start_picker] story refused: " + story_reason)
		_redraw()
		return
	if row == LOAD:
		# the slot list (the game's Load Game page: its saves, newest first)
		_main_sel = row
		listing = true
		sel = 0
		auto_left = -1.0
		message = ""
		_redraw()
		return
	var start: String = STARTS[row]
	if row == CONTINUE:
		if continue_slot == "":
			return
		start = "load:" + continue_slot
	done = true
	remember(row)
	print("[start_picker] chose %s%s%s" % [MODES[row], " " + start if start != "" else "", " (auto)" if auto else ""])
	chosen.emit(row != FREE, start)

## A save in the Load Game list: loaded, or (another format / other scripts) the reason shown.
func _choose_save(i: int) -> void:
	if i < 0 or i >= saves.size():
		return
	var m: Dictionary = saves[i]
	if m.has("error"):
		message = "This save cannot be loaded: %s." % str(m["error"])
		_redraw()
		return
	done = true
	remember(LOAD)
	print("[start_picker] chose story:load slot %s" % str(m["slot"]))
	chosen.emit(true, "load:" + str(m["slot"]))

## A save row's texts as the game's save list shows them: "<slot> - <last mission>" and the time of saving.
func save_row_texts(m: Dictionary) -> Array:
	var slot := str(m.get("slot", ""))
	var name := str(_texts.get("autosave", "Autosave")) if slot == SaveGame.AUTOSAVE else slot
	var title := str(m.get("title", ""))
	var left := name if title == "" else "%s - %s" % [name, title]
	var d := Time.get_datetime_dict_from_unix_time(int(m.get("saved_at", 0)) + _utc_offset_s())
	var right := "%02d/%02d/%02d %02d:%02d:%02d" % [d.day, d.month, d.year % 100, d.hour, d.minute, d.second]
	return [left, right]

func _utc_offset_s() -> int:
	return int(Time.get_time_zone_from_system().get("bias", 0)) * 60

# -- drawing --------------------------------------------------------------------------------------------------------

func _redraw() -> void:
	if _canvas != null:
		_canvas.queue_redraw()
	if _panel != null:
		_panel.refresh()

func _draw_canvas() -> void:
	var c := _canvas
	var white := GfxGameServices.hud_colour("HUD_COLOUR_WHITE")
	var black := GfxGameServices.hud_colour("HUD_COLOUR_BLACK")
	var dim := GfxGameServices.hud_colour("HUD_COLOUR_MENU_DIMMED")
	# title (the pause menu header's title face)
	_text(c, _title_font, TITLE_PX, Vector2(STAGE.x * 0.5, LIST_Y - 52.0), "OpenFive", white, 1)
	# header strip over the list (the pause menu's tab bar colour)
	c.draw_rect(Rect2(LIST_X, LIST_Y - 8.0, LIST_W, 4.0), GfxGameServices.hud_colour("HUD_COLOUR_PAUSE_SINGLEPLAYER"))
	var labels := {FREE: "Free Roam", STORY: "%s: %s" % [_texts["story"], _texts["new"]],
		REPO: "%s: %s (test)" % [_texts["story"], _texts["repo"]], CONTINUE: "%s: %s" % [_texts["story"], _texts["continue"]],
		LOAD: "%s: %s" % [_texts["story"], _texts["load"]]}
	if listing:
		_text(c, _font, ROW_PX * 0.8, Vector2(LIST_X + 2.0, LIST_Y - 16.0), _texts["load"].to_upper(), white, 0)
	for r in _count():
		var y := LIST_Y + r * ROW_H
		var id := _at(r)
		var on := id == sel
		c.draw_rect(Rect2(LIST_X, y, LIST_W, ROW_H - 2.0), white if on else BG)
		var col := black if on else white
		if listing:
			var m: Dictionary = saves[r]
			if m.has("error"):
				col = Color(col, 0.45) if on else dim
			var t := save_row_texts(m)
			_text(c, _font, ROW_PX * 0.85, Vector2(LIST_X + 14.0, y + 30.0), t[0], col, 0)
			_text(c, _font, ROW_PX * 0.75, Vector2(LIST_X + LIST_W - 14.0, y + 30.0), t[1], col, 2)
			continue
		if id != FREE and story_reason != "":
			col = Color(col, 0.45) if on else dim
		_text(c, _font, ROW_PX, Vector2(LIST_X + 14.0, y + 31.0), labels[id], col, 0)
	# description box (or why story mode cannot start)
	var dy := LIST_Y + _count() * ROW_H + 4.0
	var desc := message
	if desc == "":
		if listing:
			var m: Dictionary = saves[clampi(sel, 0, saves.size() - 1)] if not saves.is_empty() else {}
			desc = "Not loadable: %s." % m["error"] if m.has("error") else \
				"%s, %s." % [{"player_zero": "Michael", "player_one": "Franklin", "player_two": "Trevor"}.get(str(m.get("character", "")), "-"),
					"in-game %s" % str(m.get("clock", "")) if str(m.get("clock", "")) != "" else ""]
		elif sel == FREE:
			desc = "The city on its own: no story scripts."
		elif story_reason != "":
			desc = "Not available: %s." % story_reason
		elif sel == CONTINUE:
			var m: Dictionary = saves.filter(func(x): return str(x.get("slot", "")) == continue_slot).front() if continue_slot != "" else {}
			desc = "The latest save: %s (%s)." % [save_row_texts(m)[0], save_row_texts(m)[1]] if not m.is_empty() else ""
		elif sel == LOAD:
			desc = "Choose a save to load (%d)." % saves.size()
		elif sel == STORY:
			desc = "The game's story flow from the prologue, as a new game."
		else:
			desc = "Test entry: the story with the prologue and Franklin and Lamar passed, Franklin near Simeon's for Repossession."
	var lines := _wrap(desc, LIST_W - 28.0)
	var box_h := 18.0 + lines.size() * 26.0
	c.draw_rect(Rect2(LIST_X, dy, LIST_W, box_h), BG)
	var red := GfxGameServices.hud_colour("HUD_COLOUR_RED")
	for i in lines.size():
		_text(c, _font, DESC_PX, Vector2(LIST_X + 14.0, dy + 30.0 + i * 26.0), lines[i], red if message != "" else white, 0)
	# instructional buttons, bottom right of the list: (A) Select, and the countdown
	var by := dy + box_h + 14.0
	var right := LIST_X + LIST_W
	var label: String = _texts["select"]
	if auto_left >= 0.0:
		label = "%s  (%d)" % [label, ceili(auto_left)]
	var w := _width(_font, ROW_PX * 0.8, label)
	var pill := Rect2(right - w - 52.0, by, w + 52.0, 34.0)
	c.draw_rect(pill, BG)
	c.draw_circle(Vector2(pill.position.x + 20.0, by + 17.0), 11.0, white)
	_text(c, _font, 15.0, Vector2(pill.position.x + 20.0, by + 22.5), "A", black, 1)
	_text(c, _font, ROW_PX * 0.8, Vector2(right - 12.0, by + 24.0), label, white, 2)
	if listing:  # (B) Back, left of (A) Select, as the game's instructional buttons line up
		var bl: String = _texts["back"]
		var bw := _width(_font, ROW_PX * 0.8, bl)
		var bp := Rect2(pill.position.x - 8.0 - bw - 52.0, by, bw + 52.0, 34.0)
		c.draw_rect(bp, BG)
		c.draw_circle(Vector2(bp.position.x + 20.0, by + 17.0), 11.0, white)
		_text(c, _font, 15.0, Vector2(bp.position.x + 20.0, by + 22.5), "B", black, 1)
		_text(c, _font, ROW_PX * 0.8, Vector2(bp.position.x + bp.size.x - 12.0, by + 24.0), bl, white, 2)

func _width(f: GfxFont, px: float, s: String) -> float:
	var w := 0.0
	if f != null:
		var prev := -1
		for ch in s:
			var code := ch.unicode_at(0)
			if prev >= 0:
				w += f.kern(prev, code) * px / f.em
			w += f.advance(code) * px / f.em
			prev = code
	return w

func _wrap(s: String, max_w: float) -> PackedStringArray:
	var out := PackedStringArray()
	var cur := ""
	for word in s.split(" ", false):
		var cand := word if cur == "" else cur + " " + word
		if cur != "" and _width(_font, DESC_PX, cand) > max_w:
			out.append(cur)
			cur = word
		else:
			cur = cand
	if cur != "":
		out.append(cur)
	return out

## Text in a game font (glyph meshes) at `px`; align 0 left, 1 centred, 2 right of pos.x; pos.y the baseline.
func _text(c: CanvasItem, f: GfxFont, px: float, pos: Vector2, s: String, col: Color, align: int) -> void:
	if s.is_empty():
		return
	if f == null:
		c.draw_string(ThemeDB.fallback_font, pos - Vector2(_fallback_w(s, px) * align * 0.5, 0), s, HORIZONTAL_ALIGNMENT_LEFT, -1, int(px), col)
		return
	var k := px / f.em
	var w := _width(f, px, s)
	var x := pos.x - w * align * 0.5
	var pts := PackedVector2Array()
	var prev := -1
	for ch in s:
		var code := ch.unicode_at(0)
		if prev >= 0:
			x += f.kern(prev, code) * k
		if f.glyphs.has(code):
			for v in (f.glyphs[code][1] as PackedVector2Array):
				pts.append(Vector2(x + v.x * k, pos.y + v.y * k))
		x += f.advance(code) * k
		prev = code
	if pts.size() >= 3:
		var cols := PackedColorArray()
		cols.resize(pts.size())
		cols.fill(col)
		var idx := PackedInt32Array()
		idx.resize(pts.size())
		for i in pts.size():
			idx[i] = i
		RenderingServer.canvas_item_add_triangle_array(c.get_canvas_item(), idx, pts, cols)

func _fallback_w(s: String, px: float) -> float:
	return ThemeDB.fallback_font.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, int(px)).x
