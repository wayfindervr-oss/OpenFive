class_name FreeRoamSwitch
extends Node
## Character switching in free roam (an OPTIONAL MODE, user-approved 2026-10-27: "So i can switch characters in free
## roam?"; off by default, Settings > Display > "Character switching"; FORMATS "Optional modes (not 1:1)" and
## "Character switch round 10-27").
##
## Free roam runs the game's own boot as a new game (FreeRoamScripts), and the game's switch scripts run there already:
## the selector (the character wheel, PLAYER_SWITCH.gfx), player_controller (the switch's rules) and player_controller_b
## (the target character placed in one of their timetable scenes, the switch itself, START_PLAYER_SWITCH). What a new
## game lacks is the story state those scripts read: only the story's flow (refused in free roam) makes the characters
## switchable. With the mode on this node gives them exactly that state, nothing else:
##   * flow flags 115 / 116 / 117 (g114963.f_9094.f_99.f_58[n]): the selector shows Michael / Franklin / Trevor on the
##     wheel only when set (selector func 0x7D69E, through 0x8307);
##   * g114963.f_2370.f_539.f_2348[0..2]: the character is available (selector 0x7D622 / 0x7D650; unset the slot is
##     greyed out).
## Switching the mode Off puts back what the new game had (only what this node wrote).
##
## The engine's own per-character state, which the game keeps in code: each character keeps their own rig weapons
## (the carried weapons, ammo, clips, tints, components, the drawn weapon) and special ability meter; health and armour
## are ScriptHost.change_player_ped's already, the outfit and the body are the character's ped's, the phone is the
## character's own (the cellphone scripts read the player's model). Where each character is when you switch back is
## the game's: the ped left behind stays where it was (a short or long switch to it), and once player_controller_b
## has let it go, the game picks the character's next timetable scene.

const FLAG_BASE := 114963 + 9094 + 99 + 58 + 1     ## the flow flags' first element (global 124215)
const FLAGS := [115, 116, 117]                    ## Michael, Franklin, Trevor on the wheel
const AVAILABLE_BASE := 114963 + 2370 + 539 + 2348 + 1   ## f_2348's first element (global 120221)
const CHARACTERS := ["player_zero", "player_one", "player_two"]
const CHECK_EVERY := 30   ## frames between checks that the state is still set (a script may write it)

var host: ScriptHost
## global index -> the new game's value before this node wrote it
var _saved := {}
var _applied := false
var _frame := 0
## per character model: the rig's weapons when they were left ({} = never played), the special meter
var weapons_of := {}
var meter_of := {}
var _start_weapons := {}
var _model := ""
var switches := 0   ## switches seen (tests / captures)

static func attach(h: ScriptHost) -> FreeRoamSwitch:
	var s := FreeRoamSwitch.new()
	s.name = "FreeRoamSwitch"
	s.host = h
	h.add_child(s)
	return s

func _ready() -> void:
	if host == null:
		host = get_parent() as ScriptHost
	_model = host.player_model if host != null else ""
	if host != null:
		host.ui_called.connect(_on_ui)
	CharSwitchMode.is_enabled()

func _process(_delta: float) -> void:
	tick()

## One frame (ScriptHost's tests call it beside host._process).
func tick() -> void:
	if host == null or not host.free_roam or host.vm == null:
		return
	_frame += 1
	var on := CharSwitchMode.enabled
	if on and (not _applied or _frame % CHECK_EVERY == 0):
		apply_state()
	elif not on and _applied:
		release_state()
	if _start_weapons.is_empty():
		_start_weapons = _snapshot()

## The story state the game's switch scripts read, written into the scripts' globals.
func apply_state() -> void:
	for i in _indices():
		var v := _gread(i)
		if v != 1:
			if not _saved.has(i):
				_saved[i] = v
			_gwrite(i, 1)
	if not _applied:
		_applied = true
		ScriptHost.slog("[char_switch] free roam: Michael, Franklin and Trevor on the game's character wheel")

## The new game's values back (only those this node changed).
func release_state() -> void:
	for i in _saved:
		_gwrite(int(i), int(_saved[i]))
	_saved.clear()
	_applied = false
	ScriptHost.slog("[char_switch] off: the character wheel back to the new game's")

func state_applied() -> bool:
	for i in _indices():
		if _gread(i) != 1:
			return false
	return true

static func _indices() -> Array:
	var out := []
	for f in FLAGS:
		out.push_back(FLAG_BASE + int(f))
	for c in 3:
		out.push_back(AVAILABLE_BASE + c)
	return out

func _gread(i: int) -> int:
	return host.vm.as_int(host.vm.global_raw(i))

func _gwrite(i: int, v: int) -> void:
	for r in host.thread_rows():   # any live thread's pointer space reaches the globals
		host.vm.store_ptr(r[0], (YscVm.GLOBALS << YscVm.SHIFT) | (i * 8), v)
		return

# -- per character ---------------------------------------------------------------------------------------------------

func _on_ui(kind: String, data: Dictionary) -> void:
	if kind != "player_switch":
		return
	var to := str(data.get("model", host.player_model))
	var from := _model
	_model = to
	if from == to or from == "":
		return
	switches += 1
	# the special ability meter (each character's own: the game keeps one per character)
	meter_of[from] = host.special_meter
	host.special_meter = float(meter_of.get(to, 0.0))
	# the rig's weapons
	var pw := _weapons()
	if pw != null:
		weapons_of[from] = _snapshot()
		_restore(weapons_of.get(to, _start_weapons) as Dictionary)
	ScriptHost.slog("[char_switch] %s -> %s: their own weapons (%d) and special meter (%.2f)" % [from, to,
		((pw.get("weapons") as Array).size() if pw != null else 0), host.special_meter])

## The rig's PlayerWeapons ("Weapons" under the player). Untyped: this file must not pull the rig's combat scripts
## (they need the Game autoload) into FreeRoamScripts' headless tests.
func _weapons() -> Node:
	var p: Node = host.player if host != null else null
	if p == null or not is_instance_valid(p):
		return null
	var w := p.get_node_or_null("Weapons")
	return w if w != null and "weapons" in w and w.has_method("select") else null

## The rig's weapons as they are: the drawn weapon's clip counted back into its pool, as holstering it would.
func _snapshot() -> Dictionary:
	var pw := _weapons()
	if pw == null:
		return {}
	var clips: Dictionary = (pw.get("clips") as Dictionary).duplicate()
	var ammo: Dictionary = (pw.get("ammo") as Dictionary).duplicate()
	var drawn := ""
	var held: Variant = pw.get("held")
	if is_instance_valid(held) and held is Node:
		var hn: Node = held
		drawn = str(hn.get("weapon_name"))
		var clip := int(hn.get("ammo_in_clip"))
		clips[drawn] = clip
		var info: Dictionary = hn.get("info")
		if (info.get("thrown", {}) as Dictionary).is_empty():   # (not WeaponData.is_thrown: its clip is pooled)
			var key := str(hn.get("ammo_key"))
			ammo[key] = int(ammo.get(key, 0)) + clip
	return {"weapons": (pw.get("weapons") as Array).duplicate(), "ammo": ammo, "clips": clips,
		"tints": (pw.get("tints") as Dictionary).duplicate(), "owned": (pw.get("owned") as Dictionary).duplicate(true),
		"seg_pick": (pw.get("seg_pick") as Dictionary).duplicate(), "drawn": drawn}

## Another character's weapons onto the rig, their drawn weapon back in hand (select() takes its clip from the pool).
func _restore(s: Dictionary) -> void:
	var pw := _weapons()
	if pw == null or s.is_empty():
		return
	var held: Variant = pw.get("held")
	if is_instance_valid(held) and held is Node:
		var hn: Node = held
		hn.queue_free()   # (its state is in the snapshot already: not pocketed into the pool being replaced)
	pw.set("held", null)
	pw.set("index", -1)
	pw.set("weapons", (s["weapons"] as Array).duplicate())
	pw.set("ammo", (s["ammo"] as Dictionary).duplicate())
	pw.set("clips", (s["clips"] as Dictionary).duplicate())
	pw.set("tints", (s["tints"] as Dictionary).duplicate())
	pw.set("owned", (s["owned"] as Dictionary).duplicate(true))
	pw.set("seg_pick", (s["seg_pick"] as Dictionary).duplicate())
	var drawn := str(s.get("drawn", ""))
	pw.call("select", (s["weapons"] as Array).find(drawn) if drawn != "" else -1)
