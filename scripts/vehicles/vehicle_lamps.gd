extends RefCounted
## The lamps of a vehicle (playtest 2026-10-22, "headlights and tail lights don't look right"): each lamp of the
## vehicle_lightsemissive surfaces lights on its own, as the game's. Its vertices carry the lamp in the vertex
## colour's alpha byte (measured on the user's tailgater, premier and buffalo2: every id sits on the bone of that
## name; INFERRED that the game reads it so):
##   1 / 2 headlight_l / _r, 3 / 4 taillight_l / _r, 5 / 6 indicator_lf / _rf, 7 / 8 indicator_lr / _rr,
##   9 / 10 brakelight_l / _r, 11 brakelight_m, 12 / 13 reversinglight_l / _r; other values: the old all-lamps
##   switch (lights_on).
## Their strengths: visualsettings.dat car.<lamp>.<day|night>.emissive.<on|off> (the user's file: headlight night on
## 15, taillight 25, brakelight 30, reversinglight 3, indicator 10; by day 25 / 25 / 45 / 20 / 10), as multiples of
## the night headlight (the emissive calibration the vehicles rounds fitted with the lamps all at 1). Day or night:
## the vehicle's lights switch (on from vehicle.lights.sunset to .sunrise: 20 h / 6.5 h), as the lamps' off values
## (0.05 .. 0.001) are nil next to the on ones. A model without brake lamps (premier) brightens its tail lamps to
## the brake strength (INFERRED). The shader: VehicleMaterials (lamp_level), uniforms lamp_main (head, tail, brake,
## reverse) and lamp_ind (indicators left, right).

## visualsettings.dat (the user's file) car.*.emissive.on, [day, night]
const HEAD := [25.0, 15.0]
const TAIL := [25.0, 25.0]
const BRAKE := [45.0, 30.0]
const REVERSE := [20.0, 3.0]
const INDICATOR := [10.0, 10.0]
## the unit: the night headlight (the lamps' fitted calibration)
const UNIT := 15.0
## visualsettings.dat vehicle.lights.sunset / .sunrise (h)
const SUNSET := 20.0
const SUNRISE := 6.5

static func night_hour(h: float) -> bool:
	return h >= SUNSET or h < SUNRISE

## [lamp_main, lamp_ind] for the state.
static func levels(lights: bool, braking: bool, reversing: bool, has_brake_lamps: bool, ind_l := false, ind_r := false) -> Array:
	var n := 1 if lights else 0
	var head: float = HEAD[n] / UNIT if lights else 0.0
	var tail: float = TAIL[n] / UNIT if lights else 0.0
	var brake: float = BRAKE[n] / UNIT if braking else 0.0
	if braking and not has_brake_lamps:
		tail = maxf(tail, brake)
	var rev: float = REVERSE[n] / UNIT if reversing else 0.0
	var ind: float = INDICATOR[n] / UNIT
	return [Vector4(head, tail, brake, rev), Vector2(ind if ind_l else 0.0, ind if ind_r else 0.0)]
