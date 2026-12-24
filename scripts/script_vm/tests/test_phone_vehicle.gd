extends SceneTree
## Headless check of the phone while seated in a car (the 11-01 evening headset report: the phone came out while driving
## and could not be put away until the player got out). The game's own cellphone scripts run as in free roam
## (test_phone_dial's setup); the player sits in a car (a vehicle driver holding it, as VehicleDriver does): the phone
## button brings the phone out, the cancel button puts it away, the same as on foot. Also logs which pad actions the
## scripts read and disable while the phone is out seated.
## Run: Godot --headless --path . --script res://scripts/script_vm/tests/test_phone_vehicle.gd
## Skips without the native VM, the game's scripts or the phone movies.

const DT := 1.0 / 30.0
const PHONE := 27
const CANCEL := 177

class FakeDriver extends Node:
	var current: Node3D = null

class FakeRig extends Node3D:
	var seated := true

class FakeWeapons extends Node:
	var driveby := false

## The pad actions the scripts read (each control_state call: action -> count).
class TraceHost extends ScriptHost:
	var queried := {}
	func control_state(action: int, which: int) -> bool:
		var k := "%d/%d" % [action, which]
		queried[k] = int(queried.get(k, 0)) + 1
		return super(action, which)

var fails := 0
var host: TraceHost
var ui: GameUi
var br: GfxScriptBridge

func _check(ok: bool, what: String) -> void:
	print("[test_phone_vehicle] %s: %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails += 1

func _initialize() -> void:
	if not ClassDB.class_exists("YscVmNative") or not FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/appcontacts.qsc") \
			or not GfxLibrary.has_movie("cellphone_ifruit"):
		print("[test_phone_vehicle] SKIP: no native VM, game scripts or phone movie")
		quit(0)
		return
	_run.call_deferred()

func _tick(n := 1) -> void:
	for i in n:
		host._process(DT)
		await process_frame

## A button press as ScriptControls makes it, with `also` held the whole time (the stick's own actions while driving).
func _press(action: Variant, hold := 2, also := {}) -> void:
	var acts: Array = action if action is Array else [action]
	var c := {}
	for a in also:
		c[a] = [true, false, false]
	for a in acts:
		c[a] = [true, true, false]
	host.controls = c
	await _tick(1)
	for i in hold - 1:
		c = {}
		for a in also:
			c[a] = [true, false, false]
		for a in acts:
			c[a] = [true, false, false]
		host.controls = c
		await _tick(1)
	c = {}
	for a in also:
		c[a] = [true, false, false]
	for a in acts:
		c[a] = [false, false, true]
	host.controls = c
	await _tick(1)
	host.controls = {}
	await _tick(8)

func _phone_out() -> bool:
	return br.phone_movie != "" and ui.phone_up

func _run() -> void:
	var player := CharacterBody3D.new()
	player.name = "Player"
	root.add_child(player)
	ui = GameUi.new()
	ui.name = "GameUi"
	ui.player = player
	root.add_child(ui)
	host = TraceHost.new(true)
	host.name = "ScriptHost"
	host.player = player
	host.read_input = false
	host.story_log = false
	host.assume_assets = true
	host.free_roam = true
	host.refused_scripts = PackedStringArray(FreeRoamScripts.REFUSED)
	root.add_child(host)
	host.set_process(false)
	br = GfxScriptBridge.new()
	br.name = "ScriptUi"
	br.game_ui = ui
	root.add_child(br)
	br.attach(host)
	host.boot()
	if "--trace" in OS.get_cmdline_user_args():
		host.ui_called.connect(func(kind: String, data: Dictionary) -> void:
			if kind == "phone" or (kind == "movie_method" and str(data.get("method", "")) in ["SHUTDOWN_MOVIE", "DISPLAY_VIEW"]):
				print("[test_phone_vehicle] trace f%d %s %s %s" % [host.vm.frame, kind, data.get("call", data.get("method", "")),
					str(data.get("pos", data.get("args", "")))]))
	await _tick(600)
	# on foot first: out and away
	await _press(PHONE)
	await _tick(20)
	_check(_phone_out(), "on foot: the phone button brings the phone out (%s)" % br.phone_movie)
	await _press(CANCEL)
	await _tick(30)
	_check(not _phone_out(), "on foot: cancel puts it away (%s)" % br.phone_movie)
	# seated in a car
	var car := Node3D.new()
	car.name = "tailgater"
	car.set_meta("model_name", "tailgater")
	root.add_child(car)
	var drv := FakeDriver.new()
	root.add_child(drv)
	drv.current = car
	host.vehicle_driver = drv
	await _tick(30)
	_check(host.ped_vehicle(host.player_handle()) != 0, "seated: the scripts see the player in a vehicle")
	await _press(PHONE)
	await _tick(20)
	_check(_phone_out(), "seated: the phone button brings the phone out (%s)" % br.phone_movie)
	# the actions the scripts disable while it is out seated
	host.queried.clear()
	await _tick(1)
	print("[test_phone_vehicle] read while out seated (action/which): %s" % str(host.queried))
	print("[test_phone_vehicle] disabled while out seated: %s" % str(host.disabled_controls.keys()))
	await _press(CANCEL)
	await _tick(30)
	_check(not _phone_out(), "seated: cancel puts it away (%s, up %s)" % [br.phone_movie, ui.phone_up])
	# put away while steering / accelerating (the stick and the trigger held)
	if not _phone_out():
		await _press(PHONE)
		await _tick(20)
	await _press(CANCEL, 2, {71: true, 59: true})
	await _tick(30)
	_check(not _phone_out(), "seated, accelerating: cancel puts it away (%s)" % br.phone_movie)
	# the right trigger (ATTACK + VEH_ACCELERATE + MELEE_ATTACK_LIGHT) and the left (AIM + VEH_BRAKE) held seated
	for seq in [["right trigger held", {24: true, 71: true, 140: true}], ["left trigger held", {25: true, 72: true}]]:
		await _press(PHONE)
		await _tick(20)
		var was := _phone_out()
		await _press(CANCEL, 2, seq[1])
		await _tick(30)
		_check(was and not _phone_out(), "seated, %s: cancel puts it away" % seq[0])
	# the drive-by's fire (INPUT_VEH_ATTACK) puts it away; its aim (INPUT_VEH_AIM) does not (the scripts' own rules)
	for seq in [[69, false, "VEH_ATTACK"], [68, true, "VEH_AIM"]]:
		await _press(PHONE)
		await _tick(20)
		await _press(seq[0])
		await _tick(30)
		_check(_phone_out() == seq[1], "seated: %s %s" % [seq[2], "leaves it out" if seq[1] else "puts it away"])
		if _phone_out():
			await _press(CANCEL)
			await _tick(30)
	# moving at 25 m/s, armed with a pistol (the drive-by's gun)
	var vh := host.ped_vehicle(host.player_handle())
	host.entity_state(vh)["speed"] = 25.0
	host.entity_state(host.player_handle())["weapon"] = YscVm.wrap32(YscVm.joaat("weapon_pistol"))
	await _press(PHONE)
	await _tick(20)
	var out_moving := _phone_out()
	await _press(CANCEL, 2, {68: true})
	await _tick(30)
	_check(out_moving and not _phone_out(), "moving, armed, aiming: out, and cancel puts it away")
	# ScriptControls seated: the drive-by gun out is INPUT_VEH_AIM held, its trigger INPUT_VEH_ATTACK
	var rig := FakeRig.new()
	var wn := FakeWeapons.new()
	wn.name = "Weapons"
	rig.add_child(wn)
	root.add_child(rig)
	var sc := ScriptControls.new(host)
	var keep_player = host.player
	host.player = rig
	var dn := {}
	var ax := {}
	sc._seated_aim(dn, ax, 0.9)
	_check(dn.is_empty(), "controls: seated, gun away: no vehicle aim / fire")
	wn.driveby = true
	sc._seated_aim(dn, ax, 0.9)
	_check(dn.get(68, false) and dn.get(69, false) and is_equal_approx(float(ax.get(69, 0.0)), 0.9), "controls: drive-by, trigger pulled: VEH_AIM and VEH_ATTACK")
	dn = {}
	rig.seated = false
	sc._seated_aim(dn, ax, 0.9)
	_check(dn.is_empty(), "controls: on foot: none")
	host.player = keep_player
	print("[test_phone_vehicle] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(0 if fails == 0 else 1)
