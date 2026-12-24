class_name WorldMenu
extends Node
## The World menu: an OPTIONAL MODE, not in GTA V (user-approved 2026-10-26: "a hidden menu to change the weather and
## activate other world commands ... like a cheat code menu", after the game's own cheats). FORMATS "Optional modes
## (not 1:1)" > "World menu".
##
##  * Off by default: the pause menu's Settings > Display row "World menu" (QuestPrefs.PREF_WORLD_MENU, the game's
##    Off / On list, `--world-menu`). Off, nothing of it can be reached: no combo, no key, no node draws.
##  * Hidden: opened with the RIGHT GRIP held + the LEFT MENU button in VR (the menu button alone is the game's pause
##    menu, with the left grip held the test travel menu), F8 on the desktop. The menu button or F8 closes it.
##    Neither is a control the game has (the pad's Start with RB held does nothing in GTA V) and the menu button is no
##    part of any cheat sequence (CheatInput.CODES).
##  * The game's style: the script-menu look of the game's own menus (WorldMenuView); the row names are the game's
##    text where the game has one (Director Mode's dir_mnu table: Weather, Time of Day, Freeze Time, Pedestrian
##    Density, Vehicle Density, Invincibility, Animals ...; the cheats' own CHEAT_* labels; the vehicle classes'
##    VEH_CLASS_n; the zones' popzone labels), ours where it has none ("World menu", "Never wanted", ...).
##  * Excluded from fidelity critic runs: it never opens in a capture (Game.capture_name) unless the capture asks
##    (`--world-menu-check`, or check_capture: scripts/capture/world_menu_check.gd, a check, not a critic capture).
##
## What it does (each through the code the game's natives already drive, nothing duplicated):
##  Weather (any weather.xml type, held, or back to the cycle; blended as SET_WEATHER_TYPE_OVERTIME_PERSIST over
##  WEATHER_TRANSITION_S), the snow pass; Time of Day (the hour, Freeze Time, the clock's speed); every cheat of
##  cheat_controller, entered as the PC console enters it (CheatInput.enter_text: the game's scripts do the rest, their
##  feed message included); the player (Invincibility, Infinite Ammo, all weapons, health and armour, the wanted level,
##  never wanted, cash); vehicles (spawn any exported model by class, repair, clean); travel (the waypoint when one is
##  set, the game's named zones: gamedata/ui/world_zones.json, converter/world_zones.py); the world (pedestrian and
##  vehicle density 0-100 %, animals, police).
##
## Hook: GameUi builds it (WorldMenu.attach) and hands it the left menu button (menu_button()). No main.gd change.

const PATH_ZONES := "res://gamedata/ui/world_zones.json"
const VEH_INDEX := "res://gamedata/vehicles/index.json"
const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
## SET_WEATHER_TYPE_OVERTIME_PERSIST's time (real seconds) the menu's weather change uses (INFERRED: ours)
const WEATHER_TRANSITION_S := 15.0
## the game clock's own speed: 1 game minute per 2 s (quest_weather minutes_per_second)
const BASE_MINUTES_PER_SECOND := 0.5
const TIME_SPEEDS := [0.5, 1.0, 2.0, 5.0, 10.0, 30.0]
const CASH_STEPS := [1000, 10000, 100000, 1000000]
const MAX_ARMOUR := 100.0
## spawned vehicles: this far ahead of the player (m)
const SPAWN_AHEAD := 6.0
## the VR combo: the right grip past this while the left menu button goes down (the left grip under it: travel menu)
const GRIP_ON := 0.6
const STICK_ON := 0.5
const DESKTOP_KEY := KEY_F8

## The cheats of cheat_controller, in its list's order: [the PC console's string (CheatInput), the row's text: a
## global-table label or "<table>:<hash>" (Director Mode's own name for it)]. The three returning-player vehicles
## (EXTINCT, DEATHCAR, BUBBLES) are left out: the scripts deny them without the bonus.
const CHEATS := [
	["PAINKILLER", "CHEAT_INVINCIBILITY"], ["TURTLE", "CHEAT_HEALTH_ARMOR"], ["TOOLUP", "CHEAT_GIVE_WEAPONS"],
	["POWERUP", "CHEAT_SPECIAL_ABILITY"], ["LAWYERUP", "CHEAT_WANTED_DOWN"], ["FUGITIVE", "CHEAT_WANTED_UP"],
	["MAKEITRAIN", "dir_mnu:5b3b4864"], ["SNOWDAY", "CHEAT_SLIDEY_CARS"], ["HOPTOIT", "CHEAT_SUPER_JUMP"],
	["CATCHME", "CHEAT_FAST_RUN"], ["GOTGILLS", "CHEAT_FAST_SWIM"], ["FLOATER", "CHEAT_GRAVITY_MOON"],
	["SLOWMO", "dir_mnu:18f45820"], ["DEADEYE", "dir_mnu:fb881d44"], ["HIGHEX", "dir_mnu:6799565a"],
	["INCENDIARY", "CHEAT_FLAMING_BULLETS"], ["HOTHANDS", "CHEAT_EXPLOSIVE_MELEE"], ["SKYDIVE", "CHEAT_GIVE_PARACHUTE"],
	["SKYFALL", "CHEAT_SKYFALL"], ["LIQUOR", "CHEAT_DRUNK"],
	["BUZZOFF", "CHEAT_SPAWN_VEH1"], ["BANDIT", "CHEAT_SPAWN_VEH2"], ["HOLEIN1", "CHEAT_SPAWN_VEH3"],
	["COMET", "CHEAT_SPAWN_VEH4"], ["FLYSPRAY", "CHEAT_SPAWN_VEH5"], ["ROCKET", "CHEAT_SPAWN_VEH6"],
	["RAPIDGT", "CHEAT_SPAWN_VEH7"], ["OFFROAD", "CHEAT_SPAWN_VEH8"], ["VINEWOOD", "CHEAT_SPAWN_VEH9"],
	["BARNSTORM", "CHEAT_SPAWN_VEH10"], ["TRASHED", "CHEAT_SPAWN_VEH11"],
]
## weather.xml type -> its name in the game's text: the weather cheat's labels for its nine, the creators' (fmmc) for
## the rest; a type with none shows its weather.xml name
const WEATHER_TEXT := {"EXTRASUNNY": "CHEAT_ADVANCE_WEATHER_EXTRA_SUNNY", "CLEAR": "CHEAT_ADVANCE_WEATHER_CLEAR",
	"CLOUDS": "CHEAT_ADVANCE_WEATHER_CLOUDY", "SMOG": "CHEAT_ADVANCE_WEATHER_SMOGGY", "OVERCAST": "CHEAT_ADVANCE_WEATHER_OVERCAST",
	"RAIN": "CHEAT_ADVANCE_WEATHER_RAIN", "THUNDER": "CHEAT_ADVANCE_WEATHER_THUNDER", "CLEARING": "CHEAT_ADVANCE_WEATHER_CLEARING",
	"XMAS": "CHEAT_ADVANCE_WEATHER_SNOW", "FOGGY": "fmmc:52ba20e5", "NEUTRAL": "fmmc:cd47a473", "SNOW": "fmmc:35b93e18",
	"HALLOWEEN": "fmmc:398f3384"}
## vehicle classes (vehicles.meta vehicleClass, VEH_CLASS_n's order)
const CLASSES := ["VC_COMPACT", "VC_SEDAN", "VC_SUV", "VC_COUPE", "VC_MUSCLE", "VC_SPORT_CLASSIC", "VC_SPORT", "VC_SUPER",
	"VC_MOTORCYCLE", "VC_OFF_ROAD", "VC_INDUSTRIAL", "VC_UTILITY", "VC_VAN", "VC_CYCLE", "VC_BOAT", "VC_HELICOPTER",
	"VC_PLANE", "VC_SERVICE", "VC_EMERGENCY", "VC_MILITARY", "VC_COMMERCIAL", "VC_RAIL"]
## text: the game's (dir_mnu / global / fmmc / pubc by hash) and ours where the game has none
const T := {
	"weather": "dir_mnu:5b3b4864", "weather_desc": "dir_mnu:cfbd849f", "time": "dir_mnu:bad89db5",
	"time_desc": "dir_mnu:fc0f32ff", "freeze": "dir_mnu:f8637a8d", "cheats": "global:d9aadede",
	"cheats_desc": "dir_mnu:fb139d55", "player": "global:1c54041f", "vehicles": "pubc:511a0178",
	"spawn": "dir_mnu:e8bb783f", "spawn_desc": "dir_mnu:3f529c59", "repair": "global:34354bd0",
	"clean": "global:0a8284c6", "travel": "global:1f452dc4", "travel_desc": "dir_mnu:226c7fea",
	"waypoint": "global:0d084d54", "world": "fmmc:895e0b5c", "ped_density": "dir_mnu:d3e42417",
	"ped_density_desc": "dir_mnu:280c6fb6", "veh_density": "dir_mnu:b224ee65", "veh_density_desc": "dir_mnu:63f33053",
	"animals": "dir_mnu:160ecf96", "police": "global:c9e166e4", "invincible": "dir_mnu:81fe87d6",
	"invincible_desc": "dir_mnu:a02bd4a9", "ammo": "fmmc:5a25214e", "weapons": "fmmc:1378797e",
	"health": "CHEAT_HEALTH_ARMOR", "wanted": "pubc:2bdd548f", "wanted_desc": "dir_mnu:f9ca54c8", "cash": "global:0669c9e8",
	"disabled": "dir_mnu:8fae1030", "in_vehicle": "dir_mnu:5a1d5362", "no_spawn": "dir_mnu:2104ad3f",
	"no_travel": "dir_mnu:04402d07", "settings": "dir_mnu:2540b355",
}
## ours (no game text says these)
const OURS := {"menu": "World menu", "cycle": "Weather cycle", "snowpass": "Snow on the ground", "hour": "Hour",
	"speed": "Time speed", "never_wanted": "Never wanted", "zones": "Zones", "no_waypoint": "No waypoint is set.",
	"no_scripts": "The game's scripts are not running.", "no_wallet": "No wallet in this session.",
	"weather_cheat": "Change weather"}

## A waypoint (GTA x, y) for Travel > Waypoint, set by whoever sets one (the pause map has none yet: FORMATS open)
static var waypoint := Vector2(NAN, NAN)
## the menu's own check capture (scripts/capture/world_menu_check.gd) lets it open; no critic capture sets it
static var check_capture := false

var game_ui: Node
var player: Node3D
var open := false
var stack: Array = []
var message := ""
var screen: GfxScreen
var view: WorldMenuView
## refs the tests set (else found from the scene: GameUi's parent is main.gd's node)
var refs := {}
## sticky toggles (this session; all released when the mode is switched Off)
var invincible := false
var infinite_ammo := false
var never_wanted := false
var police_off := false
var _max_wanted_before := 5
var _ped_base := -1.0
var _car_base := -1.0
var spawned: GtaVehicle = null
var _building: GtaVehicle = null
var _building_model := ""
var _pad_prev := {}
var _stick_t := 0.0
var _stick_held := false
var _zones: Array = []
var _vehicles_by_class: Dictionary = {}
var actions_log: Array = []   ## [action, detail] of what the menu did (tests, the check capture)

## The mode (the pause row): WorldMenuMode, a class with no dependencies, so QuestPrefs does not load this script.
static func is_enabled() -> bool:
	return WorldMenuMode.is_enabled()

static func set_enabled(on: bool) -> void:
	WorldMenuMode.set_enabled(on)

## Builds the menu under GameUi (always: it does nothing while the mode is off).
static func attach(ui: Node) -> WorldMenu:
	var m := WorldMenu.new()
	m.name = "WorldMenu"
	m.game_ui = ui
	m.player = ui.get("player") if ui != null else null
	ui.add_child(m)
	return m

func _enter_tree() -> void:
	WorldMenuMode.instance = self

func _exit_tree() -> void:
	if open:
		_frontend(false)
	if WorldMenuMode.instance == self:
		WorldMenuMode.instance = null

# -- the scene ------------------------------------------------------------------------------------------------------

func _main() -> Node:
	return game_ui.get_parent() if game_ui != null else null

func _ref(k: String, path: String) -> Variant:
	if refs.has(k):
		return refs[k]
	var m := _main()
	return m.get_node_or_null(path) if m != null else null

func host() -> Node:
	return _ref("host", "ScriptHost")

func driver() -> Node:
	return _ref("driver", "VehicleDriver")

func population() -> Node:
	return _ref("population", "Population")

func quest_world() -> Node:
	return _ref("world", "QuestWorld")

func weather() -> Object:
	if refs.has("weather"):
		return refs["weather"]
	var qw := quest_world()
	return qw.get("weather") if qw != null else null

func weapons() -> Node:
	if refs.has("weapons"):
		return refs["weapons"]
	return player.get_node_or_null("Weapons") if player != null else null

func health() -> Node:
	var w := weapons()
	return refs.get("health", w.get("health") if w != null else null)

func wanted() -> Node:
	var w := weapons()
	return refs.get("wanted", w.get("wanted") if w != null else null)

func current_vehicle() -> Node3D:
	var d := driver()
	return d.get("current") if d != null else null

# -- text -----------------------------------------------------------------------------------------------------------

## A game text: "<table>:<hash>", or a label of the global table. "" when the tables do not have it.
static func txt(ref: String) -> String:
	if ref.contains(":"):
		var p := ref.split(":")
		return GfxText.raw_hash(p[1].hex_to_int(), PackedStringArray([p[0]]))
	return GfxText.raw(ref)

## The row text: the game's (T) or ours (OURS); a cheat label's closing full stop dropped (they are feed lines).
static func t(key: String) -> String:
	var s := txt(str(T[key])) if T.has(key) else ""
	if s == "":
		s = str(OURS.get(key, key))
	return s

static func row_text(ref: String, fallback: String) -> String:
	var s := txt(ref).strip_edges()
	if s.ends_with("."):
		s = s.left(s.length() - 1)
	return s if s != "" else fallback

func title() -> String:
	return t("menu")

static func thousands(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.substr(s.length() - 3) + out
		s = s.substr(0, s.length() - 3)
	return ("-" if n < 0 else "") + s + out

static func weather_text(w: String) -> String:
	return row_text(str(WEATHER_TEXT.get(w, "")), w.capitalize()) if WEATHER_TEXT.has(w) else w.capitalize()

# -- open / close ---------------------------------------------------------------------------------------------------

## Captures never see it (fidelity critic runs) unless the check capture asks.
static func capture_blocked() -> bool:
	if check_capture:
		return false
	var g: Node = (Engine.get_main_loop() as SceneTree).root.get_node_or_null("Game") if Engine.get_main_loop() is SceneTree else null
	return blocked_for(str(g.get("capture_name")) if g != null else "", OS.get_cmdline_user_args())

static func blocked_for(capture_name: String, args: PackedStringArray) -> bool:
	return capture_name != "" and not "--world-menu-check" in args

func can_open() -> bool:
	if not is_enabled() or capture_blocked() or FrontendState.text_entry:
		return false
	if game_ui != null and (bool(game_ui.get("pause_open")) or bool(game_ui.get("save_open"))):
		return false
	return true

func open_menu() -> bool:
	if open:
		return true
	if not can_open():
		return false
	if view == null:
		view = WorldMenuView.new()
		view.name = "WorldMenuView"
		view.menu = self
		var vr := get_viewport() != null and get_viewport().use_xr
		screen = GfxScreen.make(self, vr, player if vr else null)
		screen.name = "WorldMenuScreen"
		screen.add_child(view)
	open = true
	message = ""
	stack = [_page("root")]
	_frontend(true)
	_sound("SELECT")
	_redraw()
	return true

func close_menu() -> void:
	if not open:
		return
	open = false
	stack.clear()
	_frontend(false)
	_sound("BACK")
	_redraw()

func toggle() -> void:
	if open:
		close_menu()
	else:
		open_menu()

## The pad goes to the menu while it is open (as the game's frontend has it: FrontendState).
func _frontend(on: bool) -> void:
	FrontendState.open = on or (game_ui != null and bool(game_ui.get("frontend_open")))

func _redraw() -> void:
	if view != null:
		view.queue_redraw()
	if screen != null:
		screen.refresh(open)

func _sound(n: String) -> void:
	if is_inside_tree() and get_viewport() != null and get_viewport().get_camera_3d() != null:
		WeaponAudio.play_frontend(self, n, "HUD_FRONTEND_DEFAULT_SOUNDSET")

## GameUi's left menu button: true when the menu took it (open: closes; right grip held: opens).
func menu_button() -> bool:
	if not is_enabled():
		return false
	if open:
		close_menu()
		return true
	var rh: Variant = player.get("right_hand") if player != null else null
	var lh: Variant = player.get("left_hand") if player != null else null
	var rg := (rh as XRController3D).get_float("grip") if rh is XRController3D else 0.0
	var lg := (lh as XRController3D).get_float("grip") if lh is XRController3D else 0.0
	return combo(rg, lg) and open_menu()

## The VR combo: the right grip held, the left one not (left grip + menu is the test travel menu).
static func combo(right_grip: float, left_grip: float) -> bool:
	return right_grip > GRIP_ON and left_grip <= GRIP_ON

# -- input ----------------------------------------------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	if not is_enabled() or not (event is InputEventKey) or not event.pressed:
		return
	var k := event as InputEventKey
	if k.keycode == DESKTOP_KEY and not k.echo:
		if open:
			close_menu()
		elif not open_menu():
			return
		get_viewport().set_input_as_handled()
		return
	if not open:
		return
	var map := {KEY_UP: "up", KEY_DOWN: "down", KEY_LEFT: "left", KEY_RIGHT: "right", KEY_ENTER: "accept",
		KEY_KP_ENTER: "accept", KEY_BACKSPACE: "back", KEY_ESCAPE: "back"}
	if map.has(k.keycode):
		input(map[k.keycode])
		get_viewport().set_input_as_handled()

## up / down / left / right / accept / back
func input(action: String) -> void:
	if not open or stack.is_empty():
		return
	var pg: Dictionary = stack[-1]
	var rows: Array = pg["rows"]
	var n := rows.size()
	var r: Dictionary = rows[int(pg["sel"])] if n > 0 else {}
	match action:
		"up", "down":
			if n > 0:
				pg["sel"] = posmod(int(pg["sel"]) + (-1 if action == "up" else 1), n)
				message = ""
				_sound("NAV_UP_DOWN")
		"left", "right":
			if not r.is_empty() and bool(r.get("enabled", true)):
				var d := -1 if action == "left" else 1
				match str(r.get("kind", "")):
					"list":
						var vals: Array = r["values"]
						r["index"] = posmod(int(r["index"]) + d, vals.size())
						_sound("NAV_LEFT_RIGHT")
						if not bool(r.get("on_accept", false)):
							_changed(r)
					"toggle":
						r["on"] = not bool(r["on"])
						_sound("NAV_LEFT_RIGHT")
						_changed(r)
		"back":
			stack.pop_back()
			message = ""
			if stack.is_empty():
				close_menu()
				return
			_sound("BACK")
			_refresh()
		"accept":
			if r.is_empty():
				return
			if not bool(r.get("enabled", true)):
				message = str(r.get("why", t("disabled")))
				_sound("ERROR")
			else:
				match str(r.get("kind", "")):
					"page":
						_sound("SELECT")
						message = ""
						stack.append(_page(str(r["id"]), r.get("arg")))
					"toggle":
						r["on"] = not bool(r["on"])
						_sound("SELECT")
						_changed(r)
					_:
						_sound("SELECT")
						_changed(r)
	if not stack.is_empty():
		var p2: Dictionary = stack[-1]
		var s := int(p2["sel"])
		p2["top"] = clampi(int(p2["top"]), s - WorldMenuView.MAX_ROWS + 1, s)
	_redraw()

## The controllers while it is open: either stick as the d-pad (the frontend's hold-to-repeat), right A accept,
## right B back (the pause menu's layout, GameUi).
func _poll_xr(delta: float) -> void:
	if player == null:
		return
	var lh: Variant = player.get("left_hand")
	var rh: Variant = player.get("right_hand")
	if not (rh is XRController3D) or not (lh is XRController3D) or not (rh as XRController3D).get_is_active():
		return
	var pad := {"a": (rh as XRController3D).is_button_pressed("ax_button"), "b": (rh as XRController3D).is_button_pressed("by_button")}
	if pad["a"] and not _pad_prev.get("a", true):
		input("accept")
	if pad["b"] and not _pad_prev.get("b", true):
		input("back")
	_pad_prev = pad
	var v := Vector2.ZERO
	for h in [lh, rh]:
		var s: Vector2 = (h as XRController3D).get_vector2("primary")
		if s.length() > v.length():
			v = s
	if v.length() < STICK_ON:
		_stick_t = 0.0
		_stick_held = false
		return
	_stick_t -= delta
	if _stick_held and _stick_t > 0.0:
		return
	_stick_t = 0.15 if _stick_held else 0.4
	_stick_held = true
	if absf(v.y) > absf(v.x):
		input("up" if v.y > 0.0 else "down")
	else:
		input("right" if v.x > 0.0 else "left")

func _process(delta: float) -> void:
	if not is_enabled():
		return
	_enforce(delta)
	_build_step()
	if open:
		_poll_xr(delta)

# -- pages ----------------------------------------------------------------------------------------------------------

static func _row(label: String, kind: String, id: String, extra := {}) -> Dictionary:
	var r := {"label": label, "kind": kind, "id": id, "enabled": true}
	r.merge(extra, true)
	return r

func _page(id: String, arg: Variant = null) -> Dictionary:
	var rows: Array = []
	var ttl := t(id) if T.has(id) or OURS.has(id) else id
	match id:
		"root":
			ttl = t("settings")
			rows = [_row(t("weather"), "page", "weather", {"desc": t("weather_desc")}),
				_row(t("time"), "page", "time", {"desc": t("time_desc")}),
				_row(t("cheats"), "page", "cheats", {"desc": t("cheats_desc")}),
				_row(t("player"), "page", "player"),
				_row(t("vehicles"), "page", "vehicles"),
				_row(t("travel"), "page", "travel", {"desc": t("travel_desc")}),
				_row(t("world"), "page", "world")]
		"weather":
			var w := weather()
			var vals: Array = [t("cycle")]
			var keys: Array = [""]
			for k in weather_types():
				vals.append(weather_text(k))
				keys.append(k)
			var cur := str(w.get("forced")) if w != null else ""
			rows = [_row(t("weather"), "list", "weather", {"values": vals, "keys": keys, "index": maxi(0, keys.find(cur)),
					"desc": t("weather_desc"), "enabled": w != null}),
				_row(t("snowpass"), "toggle", "snowpass", {"on": w != null and bool(w.get("snowpass")), "enabled": w != null})]
		"time":
			var w := weather()
			var hours: Array = []
			for h in 24:
				hours.append("%02d:00" % h)
			var mps := float(w.get("minutes_per_second")) if w != null else BASE_MINUTES_PER_SECOND
			var si := 0
			for i in TIME_SPEEDS.size():
				if absf(float(TIME_SPEEDS[i]) * BASE_MINUTES_PER_SECOND - mps) < absf(float(TIME_SPEEDS[si]) * BASE_MINUTES_PER_SECOND - mps):
					si = i
			var speeds: Array = TIME_SPEEDS.map(func(x: float) -> String: return "x" + String.num(x))
			rows = [_row(t("hour"), "list", "hour", {"values": hours, "index": int(w.call("hour")) if w != null else 12,
					"desc": t("time_desc"), "enabled": w != null}),
				_row(t("freeze"), "toggle", "freeze", {"on": w != null and bool(w.get("frozen")), "enabled": w != null}),
				_row(t("speed"), "list", "speed", {"values": speeds, "index": si, "enabled": w != null})]
		"cheats":
			var ok := cheats_available()
			for c in CHEATS:
				var fb := OURS["weather_cheat"] if str(c[0]) == "MAKEITRAIN" else str(c[0])
				var lab := row_text(str(c[1]), fb) if str(c[0]) != "MAKEITRAIN" else fb
				rows.append(_row(lab, "button", "cheat", {"arg": c[0], "enabled": ok, "why": t("no_scripts"),
					"desc": t("cheats_desc")}))
		"player":
			var wn := wanted()
			var h := health()
			var wl: Array = []
			for i in 6:
				wl.append(str(i))
			var cash_vals: Array = CASH_STEPS.map(func(x: int) -> String: return "$" + thousands(x))
			rows = [_row(t("invincible"), "toggle", "invincible", {"on": invincible, "desc": t("invincible_desc"), "enabled": h != null}),
				_row(t("ammo"), "toggle", "infinite_ammo", {"on": infinite_ammo, "enabled": weapons() != null}),
				_row(t("weapons"), "button", "all_weapons", {"enabled": weapons() != null}),
				_row(row_text(str(T["health"]), "Health"), "button", "heal", {"enabled": h != null}),
				_row(t("wanted"), "list", "wanted", {"values": wl, "index": int(wn.get("level")) if wn != null else 0,
					"desc": t("wanted_desc"), "enabled": wn != null}),
				_row(t("never_wanted"), "toggle", "never_wanted", {"on": never_wanted, "enabled": wn != null}),
				_row(t("cash"), "list", "cash", {"values": cash_vals, "index": 1, "on_accept": true,
					"enabled": wallet_source() != "", "why": t("no_wallet")})]
		"vehicles":
			var cv := current_vehicle()
			rows = [_row(t("spawn"), "page", "classes", {"desc": t("spawn_desc"), "enabled": not vehicle_classes().is_empty()}),
				_row(t("repair"), "button", "repair", {"enabled": cv != null, "why": t("disabled")}),
				_row(t("clean"), "button", "clean", {"enabled": cv != null, "why": t("disabled")})]
		"classes":
			ttl = t("spawn")
			for c in vehicle_classes():
				var lab := row_text("VEH_CLASS_%d" % CLASSES.find(c), c)
				rows.append(_row(lab, "page", "models", {"arg": c, "desc": t("spawn_desc")}))
		"models":
			ttl = row_text("VEH_CLASS_%d" % CLASSES.find(str(arg)), str(arg))
			vehicle_classes()   # (the index read once)
			for m in _vehicles_by_class.get(str(arg), []):
				rows.append(_row(vehicle_text(str(m[0]), str(m[1])), "button", "spawn", {"arg": m[0], "desc": t("spawn_desc")}))
		"travel":
			var has_wp := not is_nan(waypoint.x) and not is_nan(waypoint.y)
			rows = [_row(t("waypoint"), "button", "waypoint", {"enabled": has_wp, "why": t("no_waypoint"), "desc": t("travel_desc")})]
			for z in zones():
				rows.append(_row(str(z["name"]), "button", "zone", {"arg": z, "desc": t("travel_desc")}))
		"world":
			var pop := population()
			var pcts: Array = []
			for i in 11:
				pcts.append("%d%%" % (i * 10))
			var pd := float(pop.get("density")) if pop != null else 1.0
			var tr: Node = pop.get("traffic") if pop != null else null
			var cd := float(tr.get("density")) if tr != null else 1.0
			rows = [_row(t("ped_density"), "list", "ped_density", {"values": pcts, "index": clampi(roundi(pd * 10.0), 0, 10),
					"desc": t("ped_density_desc"), "enabled": pop != null}),
				_row(t("veh_density"), "list", "veh_density", {"values": pcts, "index": clampi(roundi(cd * 10.0), 0, 10),
					"desc": t("veh_density_desc"), "enabled": pop != null}),
				_row(t("animals"), "toggle", "animals", {"on": AmbientAnimals.enabled}),
				_row(t("police"), "toggle", "police", {"on": not police_off, "enabled": wanted() != null})]
	return {"id": id, "arg": arg, "title": ttl, "rows": rows, "sel": 0, "top": 0}

## Rebuilds the top page (states, enabled rows) keeping the selection.
func _refresh() -> void:
	if stack.is_empty():
		return
	var pg: Dictionary = stack[-1]
	var fresh := _page(str(pg["id"]), pg.get("arg"))
	fresh["sel"] = mini(int(pg["sel"]), maxi(0, (fresh["rows"] as Array).size() - 1))
	fresh["top"] = pg["top"]
	stack[-1] = fresh

func selected() -> Dictionary:
	if stack.is_empty():
		return {}
	var pg: Dictionary = stack[-1]
	return pg["rows"][int(pg["sel"])] if not (pg["rows"] as Array).is_empty() else {}

## Selects the row `id` (and `arg`) on the top page (tests, the check capture): true when found.
func select(id: String, arg: Variant = null) -> bool:
	if stack.is_empty():
		return false
	var pg: Dictionary = stack[-1]
	for i in (pg["rows"] as Array).size():
		var r: Dictionary = pg["rows"][i]
		if str(r["id"]) == id and (arg == null or r.get("arg") == arg):
			pg["sel"] = i
			pg["top"] = clampi(int(pg["top"]), i - WorldMenuView.MAX_ROWS + 1, i)
			_redraw()
			return true
	return false

# -- data -----------------------------------------------------------------------------------------------------------

func weather_types() -> Array:
	var w := weather()
	var tc: Variant = w.get("tc") if w != null else null
	if tc is Object and (tc as Object).has_method("weathers"):
		return (tc as Object).call("weathers")
	return WEATHER_TEXT.keys()

func cheats_available() -> bool:
	var h := host()
	return h != null and h.get("cheat_input") != null

## The exported vehicles by class (gamedata/vehicles/index.json, models with a vehicle.json), sorted by name.
func vehicle_classes() -> Array:
	if _vehicles_by_class.is_empty() and FileAccess.file_exists(VEH_INDEX):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(VEH_INDEX))
		if d is Dictionary:
			for m in d:
				var e: Dictionary = d[m]
				var ty := str(e.get("type", ""))
				if ty in ["VEHICLE_TYPE_TRAILER", "VEHICLE_TYPE_TRAIN"] or not GtaVehicleModel.exists(str(m)):
					continue
				(_vehicles_by_class.get_or_add(str(e.get("class", "")), []) as Array).append([str(m), str(e.get("game_name", ""))])
		for c in _vehicles_by_class:
			(_vehicles_by_class[c] as Array).sort_custom(func(a: Array, b: Array) -> bool:
				return vehicle_text(a[0], a[1]).naturalnocasecmp_to(vehicle_text(b[0], b[1])) < 0)
	var out: Array = []
	for c in CLASSES:
		if _vehicles_by_class.has(c):
			out.append(c)
	return out

## A vehicle's name: its game name label's text (TAILGATE -> the game's), else the model name.
static func vehicle_text(model: String, game_name: String) -> String:
	var s := GfxText.raw(game_name) if game_name != "" else ""
	return s if s != "" else model.capitalize()

## The game's named zones with text (gamedata/ui/world_zones.json), by name.
func zones() -> Array:
	if _zones.is_empty() and FileAccess.file_exists(PATH_ZONES):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH_ZONES))
		for z in (d as Dictionary).get("zones", []) if d is Dictionary else []:
			var nm := GfxText.raw(str(z["label"]))
			if nm != "":
				_zones.append({"label": str(z["label"]), "name": nm, "boxes": z["boxes"]})
		_zones.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["name"]).naturalnocasecmp_to(str(b["name"])) < 0)
	return _zones

## Where the money is: "story" (the character's SP<n>_TOTAL_CASH stat), "weapons" (PlayerWeapons.cash, tracked), "free"
## (the Realism: Fuel wallet, when that mode is on), or "" (none in this session).
func wallet_source() -> String:
	var s := str(RealismWallet._source(get_tree())[0]) if is_inside_tree() else "free"
	if s == "free" and not RealismFuel.enabled:
		return ""
	return s

# -- actions --------------------------------------------------------------------------------------------------------

func _changed(r: Dictionary) -> void:
	var id := str(r["id"])
	var idx := int(r.get("index", 0))
	var on := bool(r.get("on", false))
	match id:
		"weather":
			set_weather(str((r["keys"] as Array)[idx]))
		"snowpass":
			var w := weather()
			if w != null:
				w.call("set_snowpass", on)
		"hour":
			set_hour(idx)
		"freeze":
			freeze_time(on)
		"speed":
			var w := weather()
			if w != null:
				w.set("minutes_per_second", float(TIME_SPEEDS[idx]) * BASE_MINUTES_PER_SECOND)
		"cheat":
			enter_cheat(str(r["arg"]))
		"invincible":
			set_invincible(on)
		"infinite_ammo":
			infinite_ammo = on
		"all_weapons":
			give_all_weapons()
		"heal":
			heal()
		"wanted":
			set_wanted(idx)
		"never_wanted":
			set_never_wanted(on)
		"cash":
			add_cash(int(CASH_STEPS[idx]))
		"repair":
			if not repair(current_vehicle()):
				message = t("disabled")
		"clean":
			clean(current_vehicle())
		"spawn":
			if not spawn_vehicle(str(r["arg"])):
				message = t("no_spawn")
		"waypoint":
			if not travel_xy(waypoint.x, waypoint.y):
				message = t("no_travel")
		"zone":
			if not travel_zone(r["arg"]):
				message = t("no_travel")
		"ped_density":
			set_ped_density(idx / 10.0)
		"veh_density":
			set_vehicle_density(idx / 10.0)
		"animals":
			set_animals(on)
		"police":
			set_police(on)
	actions_log.append([id, r.get("arg", idx if str(r.get("kind")) == "list" else on)])
	if open:
		_refresh()

## Weather: a weather.xml type held (SET_WEATHER_TYPE_OVERTIME_PERSIST over WEATHER_TRANSITION_S), or "" for the cycle.
func set_weather(w: String) -> void:
	var q := weather()
	if q == null:
		return
	var h := host()
	if h != null and "weather_release_at" in h:
		h.set("weather_release_at", -1.0)   # (a weather cheat's release must not end the menu's hold)
	if w == "":
		q.call("use_cycle")
	else:
		q.call("set_weather", w, WEATHER_TRANSITION_S * maxf(float(q.get("minutes_per_second")), BASE_MINUTES_PER_SECOND))

func set_hour(h: int) -> void:
	var sh := host()
	if sh != null and sh.has_method("set_clock"):
		sh.call("set_clock", h, 0, 0)
	elif weather() != null:
		weather().call("set_time", h, 0)

func freeze_time(on: bool) -> void:
	var sh := host()
	if sh != null and sh.has_method("pause_clock"):
		sh.call("pause_clock", on)
	if weather() != null:
		weather().set("frozen", on)

## A cheat as the PC console enters it: cheat_controller sees the string's hash on the next frame and runs it (its
## refusals and its feed message are the scripts').
func enter_cheat(pc: String) -> bool:
	var h := host()
	var ci: Variant = h.get("cheat_input") if h != null else null
	if not (ci is CheatInput):
		message = t("no_scripts")
		return false
	(ci as CheatInput).enter_text(pc)
	return true

func set_invincible(on: bool) -> void:
	invincible = on
	var h := health()
	if h != null:
		h.set("invincible", on)

func give_all_weapons() -> int:
	var w := weapons()
	if w == null:
		return 0
	var n := 0
	for nm in w.get("all_weapons"):
		if not w.call("owns", nm):
			w.call("give_weapon", nm)
			n += 1
		var info := WeaponData.get_info(str(nm))
		w.call("add_ammo", nm, maxi(int(info.get("ammo_max", 0)), 1))
	PlayerAbilities.has_parachute = true
	return n

func heal() -> void:
	var h := health()
	if h != null:
		h.set("health", PlayerHealth.MAX)
		h.set("armour", MAX_ARMOUR)

func set_wanted(level: int) -> void:
	var sh := host()
	if sh != null and sh.has_method("set_wanted_level"):
		sh.call("set_wanted_level", level)
	elif wanted() != null:
		wanted().call("set_level", level)

func set_never_wanted(on: bool) -> void:
	var w := wanted()
	if on and not never_wanted and w != null:
		_max_wanted_before = int(w.get("max_level"))
	never_wanted = on
	if w != null:
		w.set("max_level", 0 if on else _max_wanted_before)
		if on:
			set_wanted(0)

func set_police(on: bool) -> void:
	police_off = not on
	var w := wanted()
	if w != null:
		w.set("police_ignore", police_off)
	var d: Node = weapons().get("dispatch") if weapons() != null else null
	if d != null:
		d.process_mode = Node.PROCESS_MODE_DISABLED if police_off else Node.PROCESS_MODE_INHERIT
		if police_off:
			for u in (d.get("units") as Array).duplicate():
				d.call("_remove", u)

func add_cash(amount: int) -> bool:
	var s: Array = RealismWallet._source(get_tree())
	match str(s[0]):
		"story":
			(s[1] as Dictionary)[s[2]] = int((s[1] as Dictionary)[s[2]]) + amount
		"weapons":
			(s[1] as Object).set("cash", int((s[1] as Object).get("cash")) + amount)
		_:
			if not RealismFuel.enabled:
				message = t("no_wallet")
				return false
			RealismWallet._free = RealismWallet._free_cash() + amount
			var c := ConfigFile.new()
			c.load(RealismWallet._cfg_path())
			c.set_value("wallet", "cash", RealismWallet._free)
			c.save(RealismWallet._cfg_path())
	return true

func set_ped_density(k: float) -> void:
	var pop := population()
	if pop == null:
		return
	if _ped_base < 0.0:
		_ped_base = float(pop.get("density"))
	pop.set("density", k)
	var peds: Node = pop.get("peds")
	if peds != null:
		peds.set("density", k)

func set_vehicle_density(k: float) -> void:
	var pop := population()
	var tr: Node = pop.get("traffic") if pop != null else null
	if tr == null:
		return
	if _car_base < 0.0:
		_car_base = float(tr.get("density"))
	tr.set("density", k)

func set_animals(on: bool) -> void:
	AmbientAnimals.enabled = on

# -- vehicles -------------------------------------------------------------------------------------------------------

func _seated() -> bool:
	return current_vehicle() != null

## A vehicle of `model` 6 m ahead of the player, built over frames (GtaVehicle.spawn_begin / spawn_step, hidden until
## built); the menu's previous one goes when the player is not in it. False: not exported, or the player is seated.
func spawn_vehicle(model: String) -> bool:
	if _seated() or not GtaVehicleModel.exists(model) or player == null or _main() == null and not refs.has("spawn_parent"):
		return false
	if _building != null and is_instance_valid(_building):
		_building.queue_free()
	_remove_spawned()
	var v := GtaVehicle.new()
	v.name = "WorldMenuVehicle_" + model
	var parent: Node = refs.get("spawn_parent", _main())
	parent.add_child(v)
	var head: Node3D = player.get("head") if "head" in player else null
	var f := -(head if head != null else player).global_basis.z
	f.y = 0.0
	f = f.normalized() if f.length() > 0.01 else Vector3.FORWARD
	v.global_position = player.global_position + f * SPAWN_AHEAD + Vector3.UP * 0.5
	v.rotation.y = atan2(-f.x, -f.z) + PI * 0.5   # side on to the player
	v.visible = false
	v.process_mode = Node.PROCESS_MODE_DISABLED
	v.spawn_begin(model)
	_building = v
	_building_model = model
	return true

func _build_step() -> void:
	if _building == null:
		return
	if not is_instance_valid(_building):
		_building = null
		return
	var r := _building.spawn_step()
	if r == GtaVehicle.STEP_MORE:
		return
	var v := _building
	_building = null
	if r != GtaVehicle.STEP_DONE:
		v.queue_free()
		message = t("no_spawn")
		_redraw()
		return
	v.visible = true
	v.process_mode = Node.PROCESS_MODE_INHERIT
	spawned = v
	var m := _main()
	var audio: Variant = m.get("audio") if m != null else null
	if audio is Object and (audio as Object).has_method("attach_engine"):
		(audio as Object).call("attach_engine", v, _building_model)
	var d := driver()
	if d != null and d.has_method("add_vehicle"):
		d.call("add_vehicle", v)
	print("[world_menu] spawned %s at %s" % [_building_model, v.global_position])

func _remove_spawned() -> void:
	if spawned == null or not is_instance_valid(spawned):
		spawned = null
		return
	if current_vehicle() == spawned:
		return   # the player is in it: it stays
	var d := driver()
	if d != null and "vehicles" in d:
		(d.get("vehicles") as Array).erase(spawned)
	spawned.queue_free()
	spawned = null

## SET_VEHICLE_FIXED for the player's vehicle: body, engine and tank back to new, the dents, broken glass, hanging and
## sprung parts and burst tyres undone, its fires and smoke out. A wreck (exploded) cannot be repaired.
func repair(v: Node3D) -> bool:
	if not (v is GtaVehicle):
		return false
	var gv := v as GtaVehicle
	var dmg := gv.get_node_or_null("VehicleDamage") as VehicleDamage
	if dmg != null and dmg.exploded:
		return false
	if gv.model != null:
		gv.model.clear_damage()
		for k in (gv.get("_ajar") as Dictionary).keys():
			gv.model.set_door(str(k), 0.0)
		gv.body_health = float(gv.model.manifest.get("vehicle", {}).get("defaultBodyHealth", 1000.0))
	gv.set("_ajar", {})
	gv.set("_hang", {})
	gv.set("_part_hp", {})
	gv.engine_health = 1000.0
	gv.stalled = false
	if dmg != null:
		dmg.petrol_tank_health = 1000.0
		dmg.burning = false
		var mgr := PtfxManager.of(gv)
		for k in ["_smoke", "_leak", "_tank_fire"]:
			var h := int(dmg.get(k))
			if h != 0:
				mgr.remove(h)
			dmg.set(k, 0)
		for i in (dmg.get("_burst") as Dictionary).keys():
			var w: Dictionary = gv.wheels[int(i)]
			w["radius"] = float(w["radius"]) / VehicleDamage.RIM_K
			w["grip"] = float(w["grip"]) / VehicleDamage.BURST_GRIP
			if gv.model != null:
				gv.model.set_wheel_flat(int(i), 1.0)
		dmg.set("_burst", {})
	return true

func clean(v: Node3D) -> bool:
	if not (v is GtaVehicle) or (v as GtaVehicle).model == null:
		return false
	(v as GtaVehicle).model.set_dirt(0.0)
	return true

# -- travel ---------------------------------------------------------------------------------------------------------

## The ground (GTA z) under a GTA x, y: the audio surfaces' grid (the topmost upward collision per metre), NAN when it
## has none there (the sea, a place outside the exported map).
static func ground_z(x: float, y: float) -> float:
	var was := GtaSurfaces.sync
	GtaSurfaces.sync = true
	var z := GtaSurfaces.height_at(x, y)
	GtaSurfaces.sync = was
	return z

## A point of a zone with ground under it: its boxes' centres, then a 5 x 5 grid over each (largest box first).
static func zone_point(z: Dictionary) -> Vector3:
	for b in z.get("boxes", []):
		var c := Vector2((float(b[0]) + float(b[2])) * 0.5, (float(b[1]) + float(b[3])) * 0.5)
		var gz := ground_z(c.x, c.y)
		if not is_nan(gz):
			return Vector3(c.x, c.y, gz)
	for b in z.get("boxes", []):
		for i in 5:
			for j in 5:
				var x := lerpf(float(b[0]), float(b[2]), (i + 0.5) / 5.0)
				var y := lerpf(float(b[1]), float(b[3]), (j + 0.5) / 5.0)
				var gz := ground_z(x, y)
				if not is_nan(gz):
					return Vector3(x, y, gz)
	return Vector3(NAN, NAN, NAN)

func travel_zone(z: Dictionary) -> bool:
	var p := zone_point(z)
	return not is_nan(p.z) and travel_gta(p)

func travel_xy(x: float, y: float) -> bool:
	if is_nan(x) or is_nan(y):
		return false
	var gz := ground_z(x, y)
	return not is_nan(gz) and travel_gta(Vector3(x, y, gz))

## On foot only (in a vehicle: Director Mode's "Unable to perform actions while in a vehicle."). The world's fast travel
## (loading screen, standing on the floor that streams in) when there is one, else the rig is moved.
func travel_gta(p: Vector3) -> bool:
	if _seated():
		message = t("in_vehicle")
		return false
	var at := NativesWorld.to_godot(p.x, p.y, p.z + 0.5)
	var qw := quest_world()
	if qw != null and qw.has_method("teleport_to"):
		qw.call("teleport_to", at, rad_to_deg(player.rotation.y) if player != null else 0.0)
	elif player != null:
		player.global_position = at
	close_menu()
	return true

# -- every frame ----------------------------------------------------------------------------------------------------

## The sticky toggles hold against whatever else sets the same state (a cheat running out, a script's wanted level).
var _ammo_t := 0.0
func _enforce(delta: float) -> void:
	if invincible:
		var h := health()
		if h != null and not bool(h.get("invincible")):
			h.set("invincible", true)
	if never_wanted or police_off:
		var w := wanted()
		if w != null:
			if never_wanted:
				w.set("max_level", 0)
				if int(w.get("level")) > 0:
					set_wanted(0)
			if police_off:
				w.set("police_ignore", true)
	if infinite_ammo:
		var pw := weapons()
		var held: Variant = pw.get("held") if pw != null else null
		if held is HeldWeapon and is_instance_valid(held):
			var hw := held as HeldWeapon
			if hw.clip_size() > 0 and hw.ammo_in_clip < hw.clip_size():
				hw.ammo_in_clip = hw.clip_size()
				hw.ammo_changed.emit()
		_ammo_t -= delta
		if _ammo_t <= 0.0 and pw != null:
			_ammo_t = 0.5
			var ammo: Dictionary = pw.get("ammo")
			for nm in pw.get("weapons"):
				var info := WeaponData.get_info(str(nm))
				var key := str(info.get("ammo", nm))
				var mx := int(info.get("ammo_max", 0))
				if mx > 0 and int(ammo.get(key, 0)) < mx:
					ammo[key] = mx

## The mode switched Off: the menu closes and everything it holds goes back to the game's own (the sticky toggles,
## the densities, the animals, the police). Weather, time and what was spawned or given stay as they are.
func release_all() -> void:
	close_menu()
	if invincible:
		set_invincible(false)
	infinite_ammo = false
	if never_wanted:
		set_never_wanted(false)
	if police_off:
		set_police(true)
	if _ped_base >= 0.0:
		set_ped_density(_ped_base)
		_ped_base = -1.0
	if _car_base >= 0.0:
		set_vehicle_density(_car_base)
		_car_base = -1.0
	AmbientAnimals.enabled = true
