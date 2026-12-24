extends RefCounted
## The cases of test_char_switch.gd (loaded once the autoloads are up).

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const DT := 1.0 / 30.0
const PHONE := 27
const CELLPHONE_CANCEL := 177
const WHEEL := 19
const UD := 12
const LR := 13
## the wheel's sides (the selector's slots: Franklin up, Trevor right, Michael left; the Online slot down)
const DIRS := {"player_zero": [LR, -1.0], "player_one": [UD, -1.0], "player_two": [LR, 1.0]}
const PHONES := {"player_zero": "cellphone_ifruit", "player_one": "cellphone_badger", "player_two": "cellphone_facade"}

var fails := 0
var tree: SceneTree
var host: ScriptHost
var sw: FreeRoamSwitch
var player: StubPlayer
var pw: StubWeapons
var _default_off := false
var _calls: Array = []   ## the UI calls since the last clear (ScriptHost.ui_called; its own log stops at ui_log_limit)

## The rig: the body rebuilds it is asked for (the VR body is the character's own).
class StubPlayer extends CharacterBody3D:
	var bodies: Array = []
	var turn_mode := 0
	var turn_speed_scale := 1.0
	func rebuild_body(model: String) -> void:
		bodies.push_back(model)

## The drawn weapon (HeldWeapon's fields FreeRoamSwitch reads).
class StubHeld extends Node:
	var weapon_name := ""
	var ammo_in_clip := 0
	var ammo_key := ""
	var info := {}

## PlayerWeapons' carried state and its select() (the clip taken from the pool, at most 12).
class StubWeapons extends Node:
	var weapons: Array = []
	var ammo := {}
	var clips := {}
	var tints := {}
	var owned := {}
	var seg_pick := {}
	var held: Node = null
	var index := -1
	func select(i: int) -> void:
		if held != null:
			clips[held.weapon_name] = held.ammo_in_clip
			ammo[held.ammo_key] = int(ammo.get(held.ammo_key, 0)) + held.ammo_in_clip
			held.queue_free()
			held = null
		index = i
		if i < 0 or i >= weapons.size():
			index = -1
			return
		var h := StubHeld.new()
		h.weapon_name = weapons[i]
		h.ammo_key = weapons[i] + "_AMMO"
		var total := int(ammo.get(h.ammo_key, 0))
		h.ammo_in_clip = mini(int(clips.get(weapons[i], 12)), total)
		ammo[h.ammo_key] = total - h.ammo_in_clip
		held = h
		add_child(h)

func check(ok: bool, what: String) -> void:
	print("[test_char_switch] %s: %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails += 1

func run(t: SceneTree) -> int:
	tree = t
	if not ClassDB.class_exists("YscVmNative") or not FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/player_controller_b.qsc"):
		print("[test_char_switch] SKIP: no native VM or no game scripts")
		return 0
	_controls()
	_setup()
	_off_checks()
	CharSwitchMode.set_enabled(true)
	_tick(30)
	check(sw.state_applied(), "On: the switch scripts' story state is set (flow flags 115-117, f_2348[0..2])")
	var slots := _wheel_slots()
	check(int(slots.get(0, -1)) == 1 and int(slots.get(1, -1)) == 1,
		"On: the game's wheel offers Franklin and Trevor (SET_SWITCH_SLOT states %s)" % str(slots))
	# Michael's own state before he is left
	var ph := host.player_handle()
	host.combat.set_health(ph, 150.0)
	host.special_meter = 0.6
	pw.weapons = ["WEAPON_PISTOL", "WEAPON_KNIFE"]
	pw.ammo = {"WEAPON_PISTOL_AMMO": 62}
	pw.select(0)
	var m_at := NativesWorld.to_gta(player.global_position)
	_phone_check("player_zero")
	# Michael -> Franklin
	_switch_to("player_one")
	check(_weapons() == ["WEAPON_PISTOL"] and int(pw.ammo.get("WEAPON_PISTOL_AMMO", 0)) == 24 and pw.held == null,
		"Franklin's first time: free roam's starting weapons (%s %s)" % [str(_weapons()), str(pw.ammo)])
	check(is_equal_approx(host.special_meter, 0.0), "Franklin's own special meter (%.2f)" % host.special_meter)
	var f_h := host.player_handle()
	host.combat.set_health(f_h, 120.0)
	host.special_meter = 0.3
	pw.weapons = ["WEAPON_SMG"]
	pw.ammo = {"WEAPON_SMG_AMMO": 100}
	pw.select(-1)
	_phone_check("player_one")
	var f_at := NativesWorld.to_gta(player.global_position)
	# Franklin -> Trevor
	_switch_to("player_two")
	_phone_check("player_two")
	# Trevor -> Michael: where he was, with his own state
	_switch_to("player_zero")
	var at := NativesWorld.to_gta(player.global_position)
	check(Vector3(at[0], at[1], at[2]).distance_to(Vector3(m_at[0], m_at[1], m_at[2])) < 2.0,
		"Michael where he was left (%s, left at %s)" % [str(at), str(m_at)])
	check(_weapons() == ["WEAPON_PISTOL", "WEAPON_KNIFE"] and pw.held != null and pw.held.weapon_name == "WEAPON_PISTOL"
		and pw.held.ammo_in_clip == 12 and int(pw.ammo.get("WEAPON_PISTOL_AMMO", 0)) == 50,
		"Michael's own weapons: the pistol drawn, its clip 12 + 50 (%s %s)" % [str(_weapons()), str(pw.ammo)])
	check(is_equal_approx(host.special_meter, 0.6), "Michael's own special meter (%.2f)" % host.special_meter)
	check(absf(host.combat.health(host.player_handle()) - 150.0) < 0.5, "Michael's own health (%.0f)" % host.combat.health(host.player_handle()))
	# Michael -> Franklin again
	_switch_to("player_one")
	at = NativesWorld.to_gta(player.global_position)
	check(Vector3(at[0], at[1], at[2]).distance_to(Vector3(f_at[0], f_at[1], f_at[2])) < 30.0,
		"Franklin where he was left (%s, left at %s)" % [str(at), str(f_at)])
	check(_weapons() == ["WEAPON_SMG"] and int(pw.ammo.get("WEAPON_SMG_AMMO", 0)) == 100, "Franklin's own weapons (%s)" % str(_weapons()))
	check(is_equal_approx(host.special_meter, 0.3), "Franklin's own special meter (%.2f)" % host.special_meter)
	# (player_controller_b's switch-in sets the character's health back, then raises a low one: SET_ENTITY_HEALTH 120,
	# then 125, the script's own floor)
	var fh := host.combat.health(host.player_handle())
	check(fh >= 120.0 and fh <= 125.5, "Franklin's own health, as the switch scripts give it back (left at 120: %.0f)" % fh)
	check(player.bodies.slice(-1) == ["player_one"] and player.bodies.has("player_two") and player.bodies.has("player_zero"),
		"the VR body rebuilt as each character (%s)" % str(player.bodies))
	check(sw.switches == 4, "four switches seen (%d)" % sw.switches)
	# Off again
	CharSwitchMode.set_enabled(false)
	_tick(5)
	check(not sw.state_applied() and sw._saved.is_empty(), "Off: the new game's state is back")
	var before := host.player_model
	_hold_wheel("player_zero")
	_tick(300)
	check(host.player_model == before, "Off: holding the wheel to Michael switches nobody (%s)" % host.player_model)
	return fails

func _controls() -> void:
	# the pause row: Settings > Display "Character switching", the game's Off / On list, `--char-switch`
	check(QuestPrefs.ENGINE.get(QuestPrefs.PREF_CHAR_SWITCH, "") == "char_switch" and CharSwitchMode.PREF == QuestPrefs.PREF_CHAR_SWITCH,
		"the pref is an engine row (QC_PREF_CHAR_SWITCH -> char_switch)")
	var rows: Array = GfxPauseMenu.EXTRA_ROWS.filter(func(r: Array) -> bool: return r[2] == QuestPrefs.PREF_CHAR_SWITCH)
	check(rows.size() == 1 and rows[0][0] == "MENU_UNIQUE_ID_SETTINGS_DISPLAY" and rows[0][4] == "MENU_OPTION_DISPLAY_ON_OFF",
		"the Display page carries the row, with the game's Off / On list")
	check(QuestPrefs.KNOB_ARGS.get("char_switch", []) == ["--char-switch"], "the row writes --char-switch")
	var si := CharSwitchInput.new()
	var r: Array = si.step(true, 1000, false)
	check(r == [false, false], "the left Y down: neither yet")
	r = si.step(false, 1100, false)
	check(r == [true, false], "a tap: the phone (on release)")
	r = si.step(false, 1133, false)
	check(r == [true, false] and si.step(false, 1166, false) == [false, false], "the tap's phone press lasts %d frames" % CharSwitchInput.TAP_FRAMES)
	si.step(true, 2000, false)
	r = si.step(true, 2000 + int(CharSwitchInput.HOLD_S * 1000.0), false)
	check(r == [false, true], "a hold of %.2f s: the character wheel" % CharSwitchInput.HOLD_S)
	r = si.step(false, 2600, false)
	check(r == [false, false], "the hold released: no phone, the wheel let go (the switch)")
	si.step(true, 3000, true)
	r = si.step(true, 4000, true)
	check(r == [true, false], "the phone out: the left Y stays the phone's (at once, no wheel)")
	var down := {}
	var axes := {}
	var pl := StubPlayer.new()
	si = CharSwitchInput.new()
	si.xr(down, axes, true, Vector2.ZERO, false, pl)
	down.clear()
	si._down_ms -= 1000
	si.xr(down, axes, true, Vector2(0.0, 1.0), false, pl)
	check(down.has(CharSwitchInput.CHARACTER_WHEEL) and is_equal_approx(float(axes.get(UD, 0.0)), -1.0) and pl.turn_speed_scale == 0.0,
		"XR: the wheel held, the right stick up is the wheel's up (UD -1), the rig does not turn")
	down.clear()
	si.xr(down, axes, false, Vector2.ZERO, false, pl)
	check(not down.has(CharSwitchInput.CHARACTER_WHEEL) and pl.turn_speed_scale == 1.0, "XR: released, the turn back")
	pl.free()
	down.clear()
	axes.clear()
	si.desktop(down, axes, true, Vector2(-80.0, 0.0), Vector2.ZERO)
	check(down.has(CharSwitchInput.CHARACTER_WHEEL) and float(axes.get(LR, 0.0)) < -0.9, "desktop: Left Alt + the mouse left")

func _setup() -> void:
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 400)
	cs.shape = box
	cs.position.y = -0.5
	ground.add_child(cs)
	tree.root.add_child(ground)
	player = StubPlayer.new()
	player.name = "Player"
	tree.root.add_child(player)
	pw = StubWeapons.new()
	pw.name = "Weapons"
	pw.weapons = ["WEAPON_PISTOL"]
	pw.ammo = {"WEAPON_PISTOL_AMMO": 24}
	player.add_child(pw)
	host = ScriptHost.new(true)
	host.player = player
	host.read_input = false
	host.story_log = false
	host.assume_assets = true
	host.free_roam = true
	host.refused_scripts = PackedStringArray(FreeRoamScripts.REFUSED)
	tree.root.add_child(host)
	host.ui_called.connect(func(_k: String, d: Dictionary) -> void: _calls.push_back(d))
	host.set_process(false)
	_default_off = not CharSwitchMode.is_enabled()
	CharSwitchMode.set_enabled(false)
	sw = FreeRoamSwitch.attach(host)
	sw.set_process(false)
	host.boot()
	_tick(900)

func _off_checks() -> void:
	check(_default_off, "Off by default (the pause row's default, no --char-switch)")
	check(not sw.state_applied(), "Off: the new game's state (the switch scripts offer no one else)")
	var slots := _wheel_slots()
	check(int(slots.get(0, 3)) == 3, "Off: the game's wheel hides Franklin (SET_SWITCH_SLOT states %s)" % str(slots))
	_hold_wheel("player_one")
	_tick(300)
	check(host.player_model == "player_zero", "Off: holding the wheel to Franklin switches nobody (%s)" % host.player_model)

func _tick(n: int) -> void:
	for i in n:
		host._process(DT)
		sw.tick()

func _running(nm: String) -> bool:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == nm and int(r[2]) != 3:
			return true
	return false

## The selector's SET_SWITCH_SLOT states (movie slot -> state: 1 offered, 2 greyed, 3 hidden) while the wheel is held.
func _wheel_slots() -> Dictionary:
	_calls.clear()
	for k in 40:
		host.controls = {WHEEL: [true, k == 0, false]}
		_tick(1)
	host.controls = {WHEEL: [false, false, true]}
	_tick(1)
	host.controls = {}
	_tick(60)
	var out := {}
	for c in _calls:
		if str(c.get("method", "")) == "SET_SWITCH_SLOT":
			var a: Array = c.get("args", [])
			out[int(a[0])] = int(a[1])
	return out

## The wheel held 150 frames, the stick moved to the character's side once it is up (the selector ignores a stick
## already deflected when the wheel opens), then released: the selector switches on release.
func _hold_wheel(model: String) -> void:
	var d: Array = DIRS[model]
	for k in 150:
		if k == 20:
			host.control_axes[int(d[0])] = float(d[1])
		host.controls = {WHEEL: [true, k == 0, false]}
		_tick(1)
	host.controls = {WHEEL: [false, false, true]}
	_tick(1)
	host.controls = {}
	host.control_axes.clear()

func _switch_to(model: String) -> void:
	_settle()
	var from := host.player_model
	var h0 := host.player_handle()
	var at0 := player.global_position
	_hold_wheel(model)
	var t := 0
	while (host.player_model != model or not host.player_switch.is_empty()) and t < 900:
		_tick(1)
		t += 1
	check(host.player_model == model and host.player_handle() != h0,
		"%s -> %s through the game's wheel and switch (%s, handle %d -> %d, %d frames)" % [from, model, host.player_model, h0, host.player_handle(), t])
	print("[test_char_switch]   %s at %s (moved %.0f m)" % [model, str(NativesWorld.to_gta(player.global_position)), player.global_position.distance_to(at0)])

## Lets the switch-in scene the scripts play finish (player_timetable_scene; the selector refuses the wheel meanwhile).
func _settle() -> void:
	var t := 0
	while (_running("player_timetable_scene") or not host.player_switch.is_empty()) and t < 3000:
		_tick(1)
		t += 1
	_tick(30)

## The phone button brings out the character's own phone (the cellphone scripts read the player's model), then away.
func _phone_check(model: String) -> void:
	_settle()
	_phone_away()
	_calls.clear()
	host.controls = {PHONE: [true, true, false]}
	_tick(1)
	host.controls = {PHONE: [true, false, false]}
	_tick(2)
	host.controls = {PHONE: [false, false, true]}
	_tick(15)
	host.controls = {}
	var movie := ""
	for c in _calls:
		if str(c.get("kind", "")) == "movie_request" and str(c.get("movie", "")).to_lower().begins_with("cellphone_"):
			movie = str(c.get("movie", "")).to_lower()
	if movie != PHONES[model]:
		var rows := []
		for r in host.thread_rows():
			rows.push_back(r[1])
		print("[test_char_switch]   phone: no movie; threads %s; disabled %s" % [str(rows), str(host.disabled_controls.keys())])
	check(movie == PHONES[model], "%s's own phone: %s (%s)" % [model, PHONES[model], movie])
	_phone_away()

## CELLPHONE_CANCEL until the phone is put away (cellphone_flashhand ends).
func _phone_away() -> void:
	for i in 12:
		if not _running("cellphone_flashhand"):
			return
		host.controls = {CELLPHONE_CANCEL: [true, true, false]}
		_tick(1)
		host.controls = {}
		_tick(20)
	print("[test_char_switch]   the phone is still out")

func _weapons() -> Array:
	return pw.weapons
