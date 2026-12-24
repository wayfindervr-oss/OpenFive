class_name CharSwitchInput
extends RefCounted
## The game's character wheel on the Quest controllers and the desktop (the Character switching mode; FORMATS
## "Character switch round 10-27" > "Controls"). ScriptControls asks it every frame while CharSwitchMode is on; off,
## nothing here runs and the controls are exactly as before.
##
## The pad holds the d-pad down for INPUT_CHARACTER_WHEEL and picks with the right stick (INPUT_WEAPON_WHEEL_LR / _UD);
## its d-pad up is the phone. The Touch controllers have no d-pad, and the left Y already stands in for the d-pad up
## (the phone), so the left Y does both, VR-FORCED: a tap (released before HOLD_S) is the phone, a hold is the wheel,
## and the right stick picks while it is held (the rig does not turn meanwhile, as with the weapon wheel). Releasing
## Y switches, as releasing the d-pad does. While the phone is out the left Y keeps its phone duties at once (the
## dial pad's delete). The PC game's own keys on the desktop: hold Left Alt, pick with the mouse (or the arrows).

const CHARACTER_WHEEL := 19     ## INPUT_CHARACTER_WHEEL
const WHEEL_UD := 12            ## INPUT_WEAPON_WHEEL_UD (the selector's stick, up = -1)
const WHEEL_LR := 13            ## INPUT_WEAPON_WHEEL_LR
const HOLD_S := 0.35            ## a held left Y opens the wheel after this long (ours: a tap stays the phone)
const TAP_FRAMES := 2           ## frames the phone press lasts after a tap's release
const MOUSE_SCALE := 0.02       ## desktop: mouse pixels -> wheel pointer (as the weapon wheel's pointer)

var _down_ms := -1
var _wheel := false
var _tap_left := 0
var _ptr := Vector2.ZERO
var _turn_saved: Array = []     ## [turn_mode, turn_speed_scale] while the wheel holds the right stick

## The left Y this frame -> [phone pressed, wheel held]. `phone_out`: the phone is on screen (its buttons stay as
## they were: Y is the phone's own at once, no wheel).
func step(y: bool, now_ms: int, phone_out: bool) -> Array:
	if phone_out and not _wheel:
		_down_ms = -1
		_tap_left = 0
		return [y, false]
	if y:
		if _down_ms < 0:
			_down_ms = now_ms
		if not _wheel and now_ms - _down_ms >= int(HOLD_S * 1000.0):
			_wheel = true
	else:
		if _down_ms >= 0 and not _wheel:
			_tap_left = TAP_FRAMES
		_down_ms = -1
		_wheel = false
	var phone := false
	if _tap_left > 0:
		_tap_left -= 1
		phone = true
	return [phone, _wheel]

func wheel_held() -> bool:
	return _wheel

## The XR frame: the left Y's phone / wheel, the right stick on the wheel's axes while it is held.
func xr(down: Dictionary, axes: Dictionary, y: bool, right_stick: Vector2, phone_out: bool, player: Object) -> void:
	var r := step(y, Time.get_ticks_msec(), phone_out)
	if bool(r[0]):
		down[ScriptControls.PHONE] = true
	if y:
		down[ScriptControls.CELLPHONE_OPTION] = true
	if bool(r[1]):
		down[CHARACTER_WHEEL] = true
		axes[WHEEL_LR] = right_stick.x
		axes[WHEEL_UD] = -right_stick.y
		axes[ScriptControls.LOOK_LR] = 0.0
		axes[ScriptControls.LOOK_UD] = 0.0
	_hold_turn(player, bool(r[1]))

## The desktop frame: Left Alt held is the wheel, the mouse (this frame's motion) or the arrows point.
func desktop(down: Dictionary, axes: Dictionary, alt: bool, mouse: Vector2, arrows: Vector2) -> void:
	if not alt:
		_ptr = Vector2.ZERO
		_wheel = false
		return
	_wheel = true
	_ptr = (_ptr + mouse * MOUSE_SCALE).limit_length(1.0)
	var p := _ptr if arrows == Vector2.ZERO else arrows.normalized()
	down[CHARACTER_WHEEL] = true
	axes[WHEEL_LR] = p.x
	axes[WHEEL_UD] = p.y
	axes[ScriptControls.LOOK_LR] = 0.0
	axes[ScriptControls.LOOK_UD] = 0.0

## No turning on the right stick while it picks on the wheel (PlayerWeapons does the same for the weapon wheel).
func _hold_turn(player: Object, on: bool) -> void:
	if player == null or not is_instance_valid(player) or not "turn_speed_scale" in player:
		return
	if on and _turn_saved.is_empty():
		_turn_saved = [player.get("turn_mode"), player.get("turn_speed_scale")]
		player.set("turn_mode", 0)
		player.set("turn_speed_scale", 0.0)
	elif not on and _turn_saved.size() == 2:
		player.set("turn_mode", _turn_saved[0])
		player.set("turn_speed_scale", _turn_saved[1])
		_turn_saved = []

## The phone on screen: the cellphone scripts hold their movie (GfxScriptBridge.phone_movie, beside the host).
static func phone_out(host: Node) -> bool:
	if host == null or not is_instance_valid(host) or host.get_parent() == null:
		return false
	var bridge := host.get_parent().get_node_or_null("ScriptUi")
	return bridge != null and str(bridge.get("phone_movie")) != ""
