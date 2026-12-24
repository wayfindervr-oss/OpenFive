class_name ScriptControls
extends RefCounted
## The game's control actions (PAD natives) from the XR controllers or the
## desktop keyboard and mouse. ScriptHost calls update() once per frame, before
## the VM tick; the PAD natives read `host.controls[action] = [pressed,
## just_pressed, just_released]` and `host.control_axes[action] = -1..1`.
##
## Action ids are the game's control enum (the public control list, the same
## numbering nativedb documents: INPUT_SPRINT = 21, INPUT_JUMP = 22, ...).
## The XR layout follows the rig's own conventions (scripts/player/player.gd,
## scripts/vehicles/vehicle_driver.gd): left stick moves, left grip sprints,
## right stick turns, right trigger fires / accelerates, left trigger aims /
## brakes, A accepts (seated: the handbrake), B ducks / cancels / gets in and out
## (12-01: VehButtons), X is context, Y the phone, menu pauses,
## the left stick click jumps (the horn seated), the right one reloads, looks
## behind and skips cutscenes (VR: no gamepad Start).

const VehButtons := preload("res://scripts/player/veh_buttons.gd")

# on foot
const LOOK_LR := 1
const LOOK_UD := 2
const SKIP_CUTSCENE := 18
const SPRINT := 21
const JUMP := 22
const ENTER := 23
const ATTACK := 24
const AIM := 25
const LOOK_BEHIND := 26
const PHONE := 27
const MOVE_LR := 30
const MOVE_UD := 31
const MOVE_UP_ONLY := 32
const MOVE_DOWN_ONLY := 33
const MOVE_LEFT_ONLY := 34
const MOVE_RIGHT_ONLY := 35
const DUCK := 36
const SELECT_WEAPON := 37
const COVER := 44
const RELOAD := 45
const CONTEXT := 51
const MELEE_ATTACK_LIGHT := 140
const MELEE_ATTACK_HEAVY := 141
const MELEE_ATTACK_ALTERNATE := 142
const MELEE_BLOCK := 143
# vehicle
const VEH_MOVE_LR := 59
const VEH_MOVE_UD := 60
const VEH_ACCELERATE := 71
const VEH_BRAKE := 72
const VEH_EXIT := 75
const VEH_HEADLIGHT := 74  ## the pad's d-pad right, the keyboard's H (the tow truck's release: natives_tow)
const VEH_HANDBRAKE := 76
const VEH_HORN := 86
const VEH_AIM := 68      ## the pad's LB seated (the drive-by's aim)
const VEH_ATTACK := 69   ## the pad's RB seated (the drive-by's fire)
# phone and frontend
const CELLPHONE_UP := 172
const CELLPHONE_DOWN := 173
const CELLPHONE_LEFT := 174
const CELLPHONE_RIGHT := 175
const CELLPHONE_SELECT := 176
const CELLPHONE_CANCEL := 177
const CELLPHONE_OPTION := 178        ## the dial pad's delete (pad Y, keyboard Delete)
const CELLPHONE_EXTRA_OPTION := 179  ## the contacts list's keypad, the dial pad's call (pad X, keyboard Space)
const FRONTEND_DOWN := 187
const FRONTEND_UP := 188
const FRONTEND_LEFT := 189
const FRONTEND_RIGHT := 190
const FRONTEND_RDOWN := 191
const FRONTEND_RRIGHT := 194
const FRONTEND_PAUSE := 199
const FRONTEND_PAUSE_ALTERNATE := 200
const FRONTEND_ACCEPT := 201
const FRONTEND_AXIS_X := 195
const FRONTEND_AXIS_Y := 196
const FRONTEND_RIGHT_AXIS_X := 197
const FRONTEND_RIGHT_AXIS_Y := 198
const SCRIPT_LEFT_AXIS_X := 218
const SCRIPT_LEFT_AXIS_Y := 219
const SCRIPT_RIGHT_AXIS_X := 220
const SCRIPT_RIGHT_AXIS_Y := 221
const FRONTEND_CANCEL := 202

const STICK_DEAD := 0.25
const GRIP_ON := 0.6
const TRIGGER_ON := 0.5

const DETONATE := 47     ## INPUT_DETONATE: the rig's detonate press (see detonate_pulse)

## The process frame of the rig's last detonate press (ThrownProjectile.detonate_all), -1 none; update() turns a
## fresh one (2 frames) into one frame of DETONATE
static var detonate_pulse := -1

var host
var _prev := {}  # action -> pressed last frame
var _mouse := Vector2.ZERO
## the optional Character switching mode's character wheel (scripts/switch/char_switch_input.gd; only while
## CharSwitchMode is on in free roam: otherwise the controls are exactly as before)
var switch_input: CharSwitchInput = CharSwitchInput.new()

func _init(p_host) -> void:
	host = p_host

## Mouse motion for LOOK_LR / LOOK_UD on the desktop (ScriptHost forwards _input events).
func on_mouse_motion(rel: Vector2) -> void:
	_mouse += rel

func update() -> void:
	var down := {}  # action -> true when held this frame
	var axes := {}
	var player = host.player
	var lh = player.get("left_hand") if player != null else null
	var rh = player.get("right_hand") if player != null else null
	if lh != null and rh != null and lh is XRController3D and rh is XRController3D and (lh.get_is_active() or rh.get_is_active()):
		_xr(lh, rh, down, axes)
		host.pad = pad_from_xr(lh, rh)
	elif not FrontendState.text_entry:   # (the cheat console has the keyboard)
		_desktop(down, axes)
		host.pad = pad_from_joypad()
	# gestures the UI turns into game inputs (GfxScriptBridge: raising the ringing phone = CELLPHONE_SELECT)
	var ui_held: Variant = host.get("ui_held")
	if ui_held is Dictionary:
		for a in ui_held:
			if ui_held[a]:
				down[a] = true
	# the d-pad style "only" actions and the frontend / phone arrows follow the move stick
	var mv := Vector2(axes.get(MOVE_LR, 0.0), axes.get(MOVE_UD, 0.0))
	if mv.y < -STICK_DEAD:
		for a in [MOVE_UP_ONLY, CELLPHONE_UP, FRONTEND_UP]:
			down[a] = true
	if mv.y > STICK_DEAD:
		for a in [MOVE_DOWN_ONLY, CELLPHONE_DOWN, FRONTEND_DOWN]:
			down[a] = true
	if mv.x < -STICK_DEAD:
		for a in [MOVE_LEFT_ONLY, CELLPHONE_LEFT, FRONTEND_LEFT]:
			down[a] = true
	if mv.x > STICK_DEAD:
		for a in [MOVE_RIGHT_ONLY, CELLPHONE_RIGHT, FRONTEND_RIGHT]:
			down[a] = true
	# missions round 32: the rig's detonate (ThrownProjectile.detonate_all: the right stick click with nothing to
	# reload, the desktop's G) is the game's INPUT_DETONATE for one frame (trevor3 waits on its just-press,
	# 0x499C7). QC_OLD_DETONATE_INPUT=1: never pressed, as before
	if detonate_pulse >= 0:
		if Engine.get_process_frames() - detonate_pulse <= 2 and not OS.has_environment("QC_OLD_DETONATE_INPUT"):
			down[DETONATE] = true
		detonate_pulse = -1
	var out := {}
	for a in down.keys() + _prev.keys():
		if out.has(a):
			continue
		var now: bool = down.get(a, false)
		var was: bool = _prev.get(a, false)
		out[a] = [now, now and not was, was and not now]
	_prev = down
	host.controls = out
	# the frontend's and the scripts' own stick axes follow the sticks (missions round 23: lester1's sofa reads
	# SCRIPT_LEFT_AXIS_X, 218, to put the TV remote down and take the phone out; unmapped it stayed at rest)
	axes[FRONTEND_AXIS_X] = axes.get(MOVE_LR, 0.0)
	axes[FRONTEND_AXIS_Y] = axes.get(MOVE_UD, 0.0)
	axes[FRONTEND_RIGHT_AXIS_X] = axes.get(LOOK_LR, 0.0)
	axes[FRONTEND_RIGHT_AXIS_Y] = axes.get(LOOK_UD, 0.0)
	axes[SCRIPT_LEFT_AXIS_X] = axes.get(MOVE_LR, 0.0)
	axes[SCRIPT_LEFT_AXIS_Y] = axes.get(MOVE_UD, 0.0)
	axes[SCRIPT_RIGHT_AXIS_X] = axes.get(LOOK_LR, 0.0)
	axes[SCRIPT_RIGHT_AXIS_Y] = axes.get(LOOK_UD, 0.0)
	host.control_axes = axes

func _press(down: Dictionary, actions: Array, on: bool) -> void:
	if on:
		for a in actions:
			down[a] = true

func _xr(lh: XRController3D, rh: XRController3D, down: Dictionary, axes: Dictionary) -> void:
	var ls: Vector2 = lh.get_vector2("primary")
	var rs: Vector2 = rh.get_vector2("primary")
	# game axes: MOVE_UD is negative forward (stick up = -1), LOOK the same
	axes[MOVE_LR] = ls.x
	axes[MOVE_UD] = -ls.y
	axes[VEH_MOVE_LR] = ls.x
	axes[VEH_MOVE_UD] = -ls.y
	axes[LOOK_LR] = rs.x
	axes[LOOK_UD] = -rs.y
	var rt := rh.get_float("trigger")
	var lt := lh.get_float("trigger")
	axes[VEH_ACCELERATE] = rt
	axes[VEH_BRAKE] = lt
	axes[ATTACK] = rt
	axes[AIM] = lt
	_press(down, [ATTACK, VEH_ACCELERATE, MELEE_ATTACK_LIGHT], rt > TRIGGER_ON)
	_press(down, [AIM, VEH_BRAKE], lt > TRIGGER_ON)
	# (not while the left hand holds a magazine, a shell or a gun's action: physical reloading sets Player.left_hand_busy)
	var lbusy: bool = host != null and host.player != null and host.player.get("left_hand_busy") == true
	_press(down, [SPRINT], lh.get_float("grip") > GRIP_ON and not lbusy)
	# controls round 12-01 (the user's vehicle buttons, VehButtons): get in / out on the right B, the handbrake on the
	# right A seated (QC_OLD_VEH_BUTTONS=1: the right grip the handbrake, the left X in / out)
	var old_vb: bool = VehButtons.old
	var seated: bool = host != null and host.player != null and host.player.get("seated") == true
	_press(down, [MELEE_BLOCK], rh.get_float("grip") > GRIP_ON)
	_press(down, [VEH_HANDBRAKE], rh.get_float("grip") > GRIP_ON if old_vb else (seated and rh.is_button_pressed("ax_button")))
	_press(down, [FRONTEND_ACCEPT, FRONTEND_RDOWN, CELLPHONE_SELECT], rh.is_button_pressed("ax_button"))
	_press(down, [DUCK, FRONTEND_CANCEL, FRONTEND_RRIGHT, CELLPHONE_CANCEL], rh.is_button_pressed("by_button"))
	_press(down, [CONTEXT], lh.is_button_pressed("ax_button"))
	_press(down, [ENTER, VEH_EXIT], lh.is_button_pressed("ax_button") if old_vb else rh.is_button_pressed("by_button"))
	# the pad's Y and X under the phone: the dial pad's delete, the keypad / call (VR-FORCED: Y also raises the phone,
	# the game's d-pad up; X also enters vehicles: the phone scripts disable INPUT_ENTER while the phone is out)
	if CharSwitchMode.enabled and bool(host.get("free_roam")):
		# the Character switching mode: a held left Y is the character wheel, a tap the phone (char_switch_input.gd)
		switch_input.xr(down, axes, lh.is_button_pressed("by_button"), rs, CharSwitchInput.phone_out(host), host.player)
	else:
		_press(down, [PHONE, CELLPHONE_OPTION], lh.is_button_pressed("by_button"))
	_press(down, [CELLPHONE_EXTRA_OPTION], lh.is_button_pressed("ax_button"))
	_press(down, [FRONTEND_PAUSE, FRONTEND_PAUSE_ALTERNATE], lh.is_button_pressed("menu_button"))
	# the stick clicks (the 10-20 playtest: jump on the left click, reload on the right; Player / PlayerWeapons own
	# them on foot, the horn and the look behind seated)
	# INPUT_VEH_HEADLIGHT is the pad's d-pad right (held: "Hold ~INPUT_VEH_HEADLIGHT~ to drop off the vehicle", the tow
	# truck). VR-FORCED (missions round 18): Touch has no d-pad and the left stick steers seated, so it is the right stick
	# click, beside the horn on the left one (the pad's L3); seated, LOOK_BEHIND there is the head's anyway
	_press(down, [SKIP_CUTSCENE, LOOK_BEHIND, RELOAD, VEH_HEADLIGHT], rh.is_button_pressed("primary_click"))
	_press(down, [JUMP, VEH_HORN], lh.is_button_pressed("primary_click"))
	_seated_aim(down, axes, rt)

## 11-01 evening (the phone stuck out while driving): seated, the game's scripts read the vehicle's own aim and fire
## actions (cellphone_controller reads INPUT_VEH_AIM 68 held and INPUT_VEH_ATTACK 69 just pressed; a press of 69 puts
## the phone away, test_phone_vehicle), which nothing set: the pad's LB / RB, here the drive-by (PlayerWeapons.driveby:
## the gun out is the aim held, its trigger, the right one, the fire).
func _seated_aim(down: Dictionary, axes: Dictionary, rt: float) -> void:
	var p: Node = host.player if host != null else null
	if p == null or not bool(p.get("seated")):
		return
	var w: Node = p.get_node_or_null("Weapons")
	if w == null or not bool(w.get("driveby")):
		return
	down[VEH_AIM] = true
	axes[VEH_AIM] = 1.0
	axes[VEH_ATTACK] = rt
	_press(down, [VEH_ATTACK], rt > TRIGGER_ON)

func _desktop(down: Dictionary, axes: Dictionary) -> void:
	var mv := Vector2(
		Input.get_action_strength("move_right") - Input.get_action_strength("move_left"),
		Input.get_action_strength("move_back") - Input.get_action_strength("move_forward"))
	axes[MOVE_LR] = mv.x
	axes[MOVE_UD] = mv.y
	axes[VEH_MOVE_LR] = mv.x
	axes[VEH_MOVE_UD] = mv.y
	axes[LOOK_LR] = clampf(_mouse.x / 20.0, -1.0, 1.0)
	axes[LOOK_UD] = clampf(_mouse.y / 20.0, -1.0, 1.0)
	if CharSwitchMode.enabled and bool(host.get("free_roam")):
		# the Character switching mode: the PC game's character wheel, Left Alt held, the mouse or the arrows pick
		var arrows := Vector2(float(Input.is_key_pressed(KEY_RIGHT)) - float(Input.is_key_pressed(KEY_LEFT)),
			float(Input.is_key_pressed(KEY_DOWN)) - float(Input.is_key_pressed(KEY_UP)))
		switch_input.desktop(down, axes, Input.is_physical_key_pressed(KEY_ALT), _mouse, arrows)
	_mouse = Vector2.ZERO
	var fire := Input.is_action_pressed("fire") or Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
	var aim := Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	axes[ATTACK] = 1.0 if fire else 0.0
	axes[AIM] = 1.0 if aim else 0.0
	axes[VEH_ACCELERATE] = 1.0 if Input.is_key_pressed(KEY_W) else 0.0
	axes[VEH_BRAKE] = 1.0 if Input.is_key_pressed(KEY_S) else 0.0
	_press(down, [ATTACK, MELEE_ATTACK_LIGHT], fire)
	_press(down, [AIM], aim)
	_press(down, [VEH_ACCELERATE], Input.is_key_pressed(KEY_W))
	_press(down, [VEH_BRAKE], Input.is_key_pressed(KEY_S))
	_press(down, [SPRINT], Input.is_action_pressed("sprint"))
	_press(down, [JUMP, VEH_HANDBRAKE], Input.is_key_pressed(KEY_SPACE))
	_press(down, [ENTER, VEH_EXIT], Input.is_key_pressed(KEY_F))
	_press(down, [CONTEXT], Input.is_action_pressed("interact") or Input.is_key_pressed(KEY_E))
	_press(down, [PHONE], Input.is_action_pressed("phone"))
	_press(down, [DUCK], Input.is_key_pressed(KEY_CTRL))
	_press(down, [COVER], Input.is_key_pressed(KEY_Q))
	_press(down, [RELOAD], Input.is_key_pressed(KEY_R))
	_press(down, [VEH_HORN, VEH_HEADLIGHT], Input.is_key_pressed(KEY_H))  # (the PC game's H is the headlights)
	_press(down, [LOOK_BEHIND], Input.is_key_pressed(KEY_C))
	_press(down, [SELECT_WEAPON], Input.is_key_pressed(KEY_TAB))
	_press(down, [CELLPHONE_UP, FRONTEND_UP], Input.is_key_pressed(KEY_UP))
	_press(down, [CELLPHONE_DOWN, FRONTEND_DOWN], Input.is_key_pressed(KEY_DOWN))
	_press(down, [CELLPHONE_LEFT, FRONTEND_LEFT], Input.is_key_pressed(KEY_LEFT))
	_press(down, [CELLPHONE_RIGHT, FRONTEND_RIGHT], Input.is_key_pressed(KEY_RIGHT))
	_press(down, [FRONTEND_ACCEPT, FRONTEND_RDOWN, CELLPHONE_SELECT, SKIP_CUTSCENE], Input.is_key_pressed(KEY_ENTER))
	_press(down, [FRONTEND_CANCEL, FRONTEND_RRIGHT, CELLPHONE_CANCEL], Input.is_key_pressed(KEY_BACKSPACE))
	_press(down, [CELLPHONE_OPTION], Input.is_key_pressed(KEY_DELETE))
	_press(down, [CELLPHONE_EXTRA_OPTION], Input.is_key_pressed(KEY_SPACE))
	_press(down, [FRONTEND_PAUSE, FRONTEND_PAUSE_ALTERNATE], Input.is_key_pressed(KEY_ESCAPE) or Input.is_key_pressed(KEY_P))

# -- the pad's buttons (the cheat sequences: CheatInput) -------------------------------------------------------------
## VR-FORCED: the Quest controllers as the pad the game's button cheats are entered on: the face buttons as their
## letters (right A / B, left X / Y), the grips as the bumpers (LB left, RB right), the triggers as the triggers, and
## the left stick pushed past PAD_STICK_ON as the d-pad (back under PAD_STICK_OFF before the next push counts).
const PAD_STICK_ON := 0.75
const PAD_STICK_OFF := 0.35
var _pad_dir := ""

func pad_from_xr(lh: XRController3D, rh: XRController3D) -> Dictionary:
	var p := {}
	p["A"] = rh.is_button_pressed("ax_button")
	p["B"] = rh.is_button_pressed("by_button")
	p["X"] = lh.is_button_pressed("ax_button")
	p["Y"] = lh.is_button_pressed("by_button")
	p["LB"] = lh.get_float("grip") > GRIP_ON
	p["RB"] = rh.get_float("grip") > GRIP_ON
	p["LT"] = lh.get_float("trigger") > TRIGGER_ON
	p["RT"] = rh.get_float("trigger") > TRIGGER_ON
	var d := stick_dir(lh.get_vector2("primary"))
	if d != "":
		p[d] = true
	return p

## The left stick as a d-pad: "UP" / "DOWN" / "LEFT" / "RIGHT" while pushed (its dominant axis), "" centred.
func stick_dir(s: Vector2) -> String:
	if s.length() < PAD_STICK_OFF:
		_pad_dir = ""
	elif s.length() > PAD_STICK_ON and _pad_dir == "":
		if absf(s.x) > absf(s.y):
			_pad_dir = "RIGHT" if s.x > 0.0 else "LEFT"
		else:
			_pad_dir = "UP" if s.y > 0.0 else "DOWN"
	return _pad_dir

## A gamepad on the desktop: the same buttons (Godot's SDL layout).
func pad_from_joypad() -> Dictionary:
	var p := {}
	var pads := Input.get_connected_joypads()
	if pads.is_empty():
		return p
	var j: int = pads[0]
	p["A"] = Input.is_joy_button_pressed(j, JOY_BUTTON_A)
	p["B"] = Input.is_joy_button_pressed(j, JOY_BUTTON_B)
	p["X"] = Input.is_joy_button_pressed(j, JOY_BUTTON_X)
	p["Y"] = Input.is_joy_button_pressed(j, JOY_BUTTON_Y)
	p["LB"] = Input.is_joy_button_pressed(j, JOY_BUTTON_LEFT_SHOULDER)
	p["RB"] = Input.is_joy_button_pressed(j, JOY_BUTTON_RIGHT_SHOULDER)
	p["LT"] = Input.get_joy_axis(j, JOY_AXIS_TRIGGER_LEFT) > TRIGGER_ON
	p["RT"] = Input.get_joy_axis(j, JOY_AXIS_TRIGGER_RIGHT) > TRIGGER_ON
	p["UP"] = Input.is_joy_button_pressed(j, JOY_BUTTON_DPAD_UP)
	p["DOWN"] = Input.is_joy_button_pressed(j, JOY_BUTTON_DPAD_DOWN)
	p["LEFT"] = Input.is_joy_button_pressed(j, JOY_BUTTON_DPAD_LEFT)
	p["RIGHT"] = Input.is_joy_button_pressed(j, JOY_BUTTON_DPAD_RIGHT)
	return p
