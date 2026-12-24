class_name RealismPumps
extends Node
## Refuelling for the Realism: Fuel mode (optional, off by default: realism_fuel.gd). The map's own petrol pumps
## (prop_gas_pump_1a..1d, _old2, _old3, prop_vintage_pump: every placement in the story map's ymaps, exported by
## converter/fuel_pumps.py to gamedata/population/fuel_pumps.json). Stop the car beside a pump (its centre
## within REACH m of the pump, under STOP_SPEED) and the game's help text (hud.gfx HUD_HELP_TEXT; our wording)
## asks to hold the button; holding it fills the tank at FILL_LPS, PRICE_PER_L dollars a litre taken from
## RealismWallet as it goes (whole dollars), and the game's money HUD (RealismCashHud) shows the total and the
## change when the fill stops. Button: right A in VR (controls round 12-01: the right B gets out of the car now, the
## right A is the seated handbrake, held anyway at a stop; QC_OLD_VEH_BUTTONS=1: right B), F on the desktop.
## No filling sound: the game has none for this (silent; FORMATS "Optional modes").
## Does nothing at all while the mode is off (no file read, no UI built).

const PUMPS_FILE := "res://gamedata/population/fuel_pumps.json"
const REACH := 4.0          ## INFERRED: the car's centre within 4 m (horizontal) of a pump
const REACH_UP := 3.0
const STOP_SPEED := 0.5     ## m/s
const FILL_LPS := 2.0       ## INFERRED: litres per second (a 65 l tank in ~33 s)
const PRICE_PER_L := 1.6    ## INFERRED: dollars per litre
const CHECK_S := 0.2
const VehButtons := preload("res://scripts/player/veh_buttons.gd")
static var PROMPT: String = "Hold ~INPUT_FRONTEND_RRIGHT~ to refuel." if VehButtons.old else "Hold ~INPUT_FRONTEND_ACCEPT~ to refuel."
const FILLING := "Refuelling..."   ## (one text while filling: a changing one re-lays-out the box; the needle moves)
const BROKE := "You cannot afford fuel."
const FULL := "The tank is full."

var driver: Node            ## VehicleDriver (current = the player's vehicle, player = the rig)
var pumps: Array = []       ## Vector3 (Godot space)
var loaded := false
## tests: hold the button without input
var hold_override := false
var filling := false
var _check_t := 0.0
var _at_pump := -1
var _owed := 0.0            ## dollars not yet taken (a fraction of a dollar)
var _spent := 0             ## this fill, for the money HUD
var _screen: GfxScreen
var _help: GfxHelpText
var _hud: RealismCashHud
var _shown := ""

static func gta_to_godot(x: float, y: float, z: float) -> Vector3:
	return Vector3(x, z, -y)

func load_pumps(path := PUMPS_FILE) -> int:
	loaded = true
	pumps.clear()
	if not FileAccess.file_exists(path):
		print("[realism] no pump placements (%s): run converter/fuel_pumps.py" % path)
		return 0
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if d is Dictionary:
		for p in (d as Dictionary).get("pumps", []):
			pumps.append(gta_to_godot(float(p[0]), float(p[1]), float(p[2])))
	print("[realism] %d fuel pumps" % pumps.size())
	return pumps.size()

## The pump `pos` is at (index), or -1.
func pump_at(pos: Vector3) -> int:
	var best := -1
	var bd := REACH
	for i in pumps.size():
		var p: Vector3 = pumps[i]
		if absf(p.y - pos.y) > REACH_UP:
			continue
		var d := Vector2(p.x - pos.x, p.z - pos.z).length()
		if d < bd:
			bd = d
			best = i
	return best

func _held() -> bool:
	if hold_override:
		return true
	var rig: Variant = driver.get("player") if driver != null else null
	if rig != null and "right_hand" in rig and get_viewport() != null and get_viewport().use_xr:
		var rh: XRController3D = rig.get("right_hand")
		return rh != null and rh.is_button_pressed("by_button" if VehButtons.old else "ax_button")
	return Input.is_key_pressed(KEY_F)

func _process(dt: float) -> void:
	if not RealismFuel.enabled:
		if _shown != "" or filling:
			_stop()
			_show("")
		return
	var v: GtaVehicle = driver.get("current") if driver != null else null
	if v == null or not is_instance_valid(v) or not RealismFuel.tracked(v):
		if filling:
			_stop()
		_show("")
		return
	if not loaded:
		load_pumps()
	_check_t -= dt
	if _check_t <= 0.0 or filling:
		_check_t = CHECK_S
		_at_pump = pump_at(v.global_position) if absf(v.speed) < STOP_SPEED else -1
	if _at_pump < 0:
		if filling:
			_stop()
		_show("")
		return
	step(v, dt, _held())

## One frame beside a pump: fills while `held`.
func step(v: GtaVehicle, dt: float, held: bool) -> void:
	if not held:
		if filling:
			_stop()
		_show(PROMPT if v.fuel_litres < v.fuel_tank - 0.05 else FULL)
		return
	if v.fuel_litres >= v.fuel_tank - 0.001:
		if filling:
			_stop()
		_show(FULL)
		return
	filling = true
	var want := minf(FILL_LPS * dt, v.fuel_tank - v.fuel_litres)
	var tree := get_tree()
	_owed += want * PRICE_PER_L
	var dollars := int(floor(_owed))
	if dollars > 0:
		if not RealismWallet.spend(tree, dollars):
			_stop()
			_show(BROKE)
			return
		_owed -= dollars
		_spent += dollars
	RealismFuel.add_fuel(v, want)
	_show(FILLING)

func _stop() -> void:
	filling = false
	if _spent > 0:
		_cash_hud().show_change(RealismWallet.cash(get_tree()), -_spent)
		print("[realism] refuel: $%d (%s)" % [_spent, RealismWallet.source_name(get_tree())])
	_spent = 0

func _ensure_screen() -> void:
	if _screen != null:
		return
	var vr := get_viewport() != null and get_viewport().use_xr
	var rig: Variant = driver.get("player") if driver != null else null
	_screen = GfxScreen.make(self, vr, rig as Node3D if rig is Node3D else null)
	_help = GfxHelpText.new()
	_help.name = "Help"
	_screen.add_child(_help)

func _cash_hud() -> RealismCashHud:
	_ensure_screen()
	if _hud == null:
		_hud = RealismCashHud.new()
		_hud.name = "Cash"
		_screen.add_child(_hud)
	_screen.refresh(true)
	_hud_t = HUD_S
	return _hud

const HUD_S := 6.0   ## the screen stays up while the money HUD shows (its own fade is inside)
var _hud_t := 0.0

func _show(t: String) -> void:
	if t == _shown:
		if t == "" and _hud_t > 0.0:
			_hud_t -= get_process_delta_time()
			if _hud_t <= 0.0 and _screen != null:
				_screen.refresh(false)
		return
	_shown = t
	if t == "" and _screen == null:
		return
	_ensure_screen()
	if t == "":
		_help.clear()
		_screen.refresh(_hud_t > 0.0)
	else:
		_help.show_text(t)
		_screen.refresh(true)

## For tests / the perf log.
func shown_text() -> String:
	return _shown
