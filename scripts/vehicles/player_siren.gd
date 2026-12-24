class_name PlayerSiren
extends RefCounted
## Vehicle weapons and siren round (11-07, playtest: "how do I turn the police sirens on and off"; FORMATS "Vehicle
## weapons and the siren toggle (11-07)"). In a vehicle with siren settings (carcols, SirenLights.settings_for: the
## police cars, the ambulance, the fire truck ...) the horn button works as the game's: a tap switches the siren's
## lights and sound on or off, holding it sounds the horn (after HOLD_S, as long as it is held). Other vehicles: the
## horn as before. The horn button is the left thumbstick's click in VR (the pad's L3, as the game's) and J on the
## desktop (GtaAudio). QC_OLD_PLAYER_SIREN=1: the horn only, no siren toggle.

const HOLD_S := 0.3   ## a press longer than this is the horn, a shorter one the siren toggle (INFERRED)

static func enabled() -> bool:
	return OS.get_environment("QC_OLD_PLAYER_SIREN") != "1"

var _down := 0.0
var _vehicle: Node3D

## One frame of the horn button in `car` (null: not seated): returns whether the horn sounds now; a tap toggles
## the car's siren (`toggled` counts them, tests).
var toggled := 0
func update(car: Node3D, model: String, pressed: bool, dt: float) -> bool:
	if car != _vehicle:
		_vehicle = car
		_down = 0.0
	if car == null or not enabled() or SirenLights.settings_for(model).is_empty():
		_down = 0.0
		return pressed
	if pressed:
		_down += dt
		return _down >= HOLD_S
	if _down > 0.0 and _down < HOLD_S:
		toggle(car, model)
	_down = 0.0
	return false

## Whether the car's siren is on now.
static func is_on(car: Node3D) -> bool:
	var sl := car.get_node_or_null("Sirens") as SirenLights if car != null else null
	return sl != null and sl.visible and sl.wailing

## The siren's lights and sound on / off (the car's own SirenLights, fitted on first use).
func toggle(car: Node3D, model: String) -> void:
	toggled += 1
	set_on(car, model, not is_on(car))

static func set_on(car: Node3D, model: String, on: bool) -> void:
	if car == null or not is_instance_valid(car):
		return
	if car.has_method("wrecked") and bool(car.call("wrecked")):
		return
	var sl := car.get_node_or_null("Sirens") as SirenLights
	if sl == null and on:
		sl = SirenLights.fit(car, model)
	if sl == null:
		return
	sl.visible = on
	sl.process_mode = Node.PROCESS_MODE_INHERIT if on else Node.PROCESS_MODE_DISABLED
	sl.wailing = on
