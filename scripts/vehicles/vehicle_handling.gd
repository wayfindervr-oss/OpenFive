class_name VehicleHandling
extends RefCounted
## CHandlingData (handling.meta) -> the physical parameters GtaVehicle uses.
## Every mapping and fitted constant is listed in converter/FORMATS.md
## ("Vehicles: handling -> physics"). Field meanings from the GTAMods wiki
## Handling.meta page; constants marked FITTED are ours (not in the data).

const G := 9.81
## FITTED: drag acceleration = fInitialDragCoeff x DRAG_K x v^2 (m/s^2), fitted to
## the game's full-throttle logs (bar/audio_ref/aud_veh_*_drive_log.csv; locked-gear
## samples, least squares: tailgater 1.42e-4 with the drive scale at 1.02; the
## replay in scripts/tests/test_gearbox_vs_game.gd is best at 1.2-1.45e-4: speed
## RMS tailgater 0.66, infernus 1.10-1.27 m/s). Until vehicles round 23 it was 5e-5,
## chosen to reach the wiki's top-speed formula (fInitialDriveMaxFlatVel x 1.2 / 0.9
## km/h): the cars gained speed too fast in 3rd and above (tailgater +2.1 m/s,
## infernus +3.7 m/s after 9.5 s) and topped out at the redline of the top gear.
const DRAG_K := 1.3e-4
## FITTED: drive acceleration at the wheels = fInitialDriveForce x DRIVE_K x gear ratio
## (the wiki: fInitialDriveForce ~ wheel torque / weight)
const DRIVE_K := G
## gear ratios: first FIRST_RATIO, top TOP_RATIO, geometric in between (FITTED;
## the wiki's top speed formula fInitialDriveMaxFlatVel x 1.2 / 0.9 implies a 0.9 top gear)
const FIRST_RATIO := 3.33
const TOP_RATIO := 0.9
## Gear ratios per nInitialDriveGears, MEASURED from the game's logged rpm
## (bar/audio_ref/aud_veh_*_drive_log.csv: rpm = speed / redline in a locked
## gear, redline = MaxFlatVel x 1.2 / 3.6 / ratio): bagger (4 gears) 3.32 /
## 1.836 / 1.231; tailgater (5) 3.34 / 1.935 / 1.369; infernus (6) - / 1.939 /
## 1.397 / 1.099 (its first gear never locks before the shift; 3.33 as the
## others). The first / top ratios are the wiki's 3.33 / 0.9. INFERRED (not
## in a log): the 5-gear 4th and the 6-gear 5th (midway in 1 / ratio between
## their neighbours) and the 2- / 3-gear boxes. Other counts: geometric.
## Not geometric (round 22 and before: 2nd at 2.40 on a 5-gear box, which put
## the tailgater in 3rd by 20 m/s; the game holds 2nd to 24 m/s).
const GEAR_RATIOS := {
	1: [0.9],
	2: [3.33, 0.9],
	3: [3.33, 1.417, 0.9],
	4: [3.33, 1.836, 1.231, 0.9],
	5: [3.33, 1.935, 1.369, 1.06, 0.9],
	6: [3.33, 1.939, 1.397, 1.099, 0.96, 0.9],
}
## Round 11-01: the INFERRED ratios above MEASURED from the 10-20 drive logs' rpm (bar/drive_logs: v_ref / (speed /
## rpm), full throttle, gear held): the 5-gear 4th 1.06 (sabregt, bfinjection, bjxl, buffalo, bullet, nemesis, picador,
## tailgater: 1.06 each; was 1.085), the 6-gear 5th 0.96 (feltzer2, massacro: was 0.989); the others as measured before
## (5-gear 1.93-1.95 / 1.36-1.37 / 0.90-0.91; 6-gear 1.95-1.97 / 1.40-1.43 / 1.10). QC_OLD_GEARS_R11=1: before.
const GEAR_RATIOS_R10 := {5: [3.33, 1.935, 1.369, 1.085, 0.9], 6: [3.33, 1.939, 1.397, 1.099, 0.989, 0.9]}
## redline speed of the gear with ratio 1: fInitialDriveMaxFlatVel (km/h) x 1.2 / 3.6 m/s
const FLATVEL_K := 1.2 / 3.6
## FITTED: peak tyre friction coefficient = fTractionCurveMax x MU_K (2.55 -> 1.91 g).
## The wiki reads fTractionCurveMax as "cornering grip as a multiplier of the
## tyre surface friction" (materials.dat TARMAC TYRE_GRIP 1.0), i.e. ~2-2.7 g:
## GTA's cars take city junctions at 50-60 km/h. 0.45 (1.15 g, until the headset
## feedback round) felt like ice; 1.0 rolled the bodhi2 at full lock and 25 m/s
## (scripts/tests/test_vehicle_feel.gd sweep); 0.75 is the highest of the sweep
## that keeps every tested car on its wheels. High-speed steering fit: 1.0, the
## value as it stands (the game's full lock holds 2.0-2.1 g at 13.6-21 m/s in the
## buffalo2, fTractionCurveMax 2.45; 1.94 g in the infernus; 0.75 gave 1.46-1.62 g),
## with the roll arm (ROLL_ARM_K) keeping the cars on their wheels. Bikes
## (CBikeHandlingData) keep MU_K_R27: the bagger's step fit (full input at 7.5 m/s
## 64.5 deg/s as the game's) was made with it, 1.0 gives 85. QC_MU_K overrides both.
const MU_K := 1.0
const MU_K_R27 := 0.75
## FITTED (handling fit on the 10-20 drive logs: sanchez2, ruffian, nemesis, re-anchored every 3 s): bikes' grip x 1.15 of
## fTractionCurveMax (MU_K_R27 0.75 until then: the game's bikes corner at 1.5-3.9 g, ours stopped at 0.8-1.1 g)
const MU_K_BIKE := 1.15
## The lateral tyre curve peaks at fTractionCurveLateral x TRACTION_LATERAL_K
## degrees of slip (the wiki: "shape of lateral traction curve (peak traction
## position in degrees)"). 0.5 until the steering fit, read as "/ 2": against the
## game's step logs at 7.5 m/s (four cars) 0.5 made the 0.3 step too quick (yaw t63
## 0.15-0.17 s, game 0.20-0.24) and the full step too slow; the whole value gives
## 0.19-0.21 with the yaw inertia below. QC_TRACTION_LAT_K overrides it.
const TRACTION_LATERAL_K := 1.0
## FITTED (steering fit): cars' yaw inertia = the hull box's x vecInertiaMultiplier
## x YAW_INERTIA_K (the box of uniform density over-counts the empty corners): full
## lock at 7.5 m/s reaches 63 % of its yaw rate in 0.22-0.26 s (game 0.20-0.25;
## 1.0: 0.29-0.39). QC_YAW_INERTIA_K overrides it.
const YAW_INERTIA_K := 0.7
## FITTED: tyre load sensitivity: friction coefficient x (load / static load)^-LOAD_SENS
const LOAD_SENS := 0.25
## FITTED: suspension damping c = fSuspensionComp/ReboundDamp x DAMP_K x (mass per wheel) (N s / m)
## Vehicle weight round (11-07): 6.0 (5.0 before; QC_OLD_DAMP_R11=1). The game's dives after a full brake onset
## (bar/drive_logs, converter/vehicle_body_logs.py) peak at a median 1.17 x their settled pitch (an overshoot of
## 17 %: damping ratio ~0.49); at 5.0 our cars' pitch mode ran at a median ratio of 0.41 (tailgater 0.34: 32 %
## overshoot), the body bobbing on after the dive (converter/vehicle_modes.py). 6.0 puts the median at 0.51.
const DAMP_K := 6.0
const DAMP_K_R11 := 5.0
static var _damp_k: Variant = null
static func damp_k() -> float:
	if _damp_k == null:
		_damp_k = _env_k("QC_DAMP_K", DAMP_K_R11 if OS.get_environment("QC_OLD_DAMP_R11") not in ["", "0"] else DAMP_K)
	return _damp_k
## Handling round 7 (11-25): the suspension, fitted on the body's motion in the real game's telemetry rows (bar/veh_telemetry,
## 42 cars; scripts/vehicles/tools/suspension_fit.py; FORMATS "Handling round 7"). Cars only (not bikes); every car, the
## traffic's too. QC_OLD_SUSPENSION=1 (or QC_OLD_HANDLING_R7=1): the suspension before (QC_S7_* override the constants).
##  * the rest pose: every wheel at its bone under its own share of the weight (the game's cars stand level whatever their
##    centre of mass: rest pitch within 0.1 deg on 37 of 42 cars, the origin's height the bones' to 1.2 cm);
##  * the springs: SUSP7_K x fSuspensionForce x m g per metre per wheel (the bias as before), from the game's pitch mode;
##  * the tyres' forces act on the body at SUSP7_RC x fRollCentreHeight* above the road, their arm over it scaled by
##    SUSP7_LAT (side forces), SUSP7_BRK (brakes, the handbrake) and SUSP7_DRV (the drive), from the game's roll, dive and
##    squat per g;
##  * the dampers: SUSP7_DAMP x the damping before (x sqrt(SUSP7_K): the same damping ratio for the stiffer springs).
const SUSP7_K := 1.0
const SUSP7_RC := 0.5
const SUSP7_LAT := 0.0    ## (0 or less: the side force's arm as before, ROLL_ARM_K)
const SUSP7_BRK := 0.46
const SUSP7_DRV := 0.44
const SUSP7_DAMP := 1.15
const SUSP7_PITCH_I := 0.8
static var _susp7: Variant = null
static var _s7: Dictionary = {}
static func susp7() -> bool:
	if _susp7 == null:
		_susp7 = OS.get_environment("QC_OLD_SUSPENSION") in ["", "0"] and OS.get_environment("QC_OLD_HANDLING_R7") in ["", "0"]
		_s7 = {"k": _env_k("QC_S7_K", SUSP7_K), "rc": _env_k("QC_S7_RC", SUSP7_RC), "lat": _env_k("QC_S7_LAT", SUSP7_LAT),
			"brk": _env_k("QC_S7_BRK", SUSP7_BRK), "drv": _env_k("QC_S7_DRV", SUSP7_DRV), "damp": _env_k("QC_S7_DAMP", SUSP7_DAMP),
			"pitch_i": _env_k("QC_S7_PITCH_I", SUSP7_PITCH_I), "lat7b": _env_k("QC_S7B_LAT", SUSP7B_LAT),
			"lat7c": _env_k("QC_S7C_LAT", SUSP7C_LAT)}
	return _susp7
static func s7(key: String) -> float:
	susp7()
	return float(_s7[key])
## Round 7b (11-26; FORMATS "Handling round 7b"): QC_OLD_HANDLING_R7B=1 (or QC_OLD_HANDLING_R7=1, QC_OLD_SUSPENSION=1): round 7
## as it stood.
static var _susp7b: Variant = null
static func susp7b() -> bool:
	if _susp7b == null:
		_susp7b = susp7() and OS.get_environment("QC_OLD_HANDLING_R7B") in ["", "0"]
	return _susp7b
## Round 7c (11-26; FORMATS "Handling round 7c"): QC_OLD_HANDLING_R7C=1 (or any older switch): round 7b as it stood.
static var _susp7c: Variant = null
static func susp7c() -> bool:
	if _susp7c == null:
		_susp7c = susp7b() and OS.get_environment("QC_OLD_HANDLING_R7C") in ["", "0"]
	return _susp7c
## The share of the spring a wheel's end takes: 2 x fSuspensionBiasFront in front, 2 x (1 - it) behind (1 when the
## vehicle has no axle at one end).
func susp_share(front: bool, n_front: int, n_rear: int) -> float:
	if n_front > 0 and n_rear > 0:
		return (susp_front if front else 1.0 - susp_front) * 2.0
	return 1.0

## (round 7b) The centre of mass's place along a car (Godot z, the vehicle frame): the fragment's centre of gravity, unless
## it lies within COM_AXLE_GUARD of the wheelbase from an axle (police3: 0.09 of the way back from the front axle, every
## other car of the 236 at 0.29-0.81, the rhino tank 1.02), then the hull box's centre. MEASURED reason: the game's police3
## stands level, dives 0.74 deg per g and pitches at 1.0 Hz like a saloon; with its weight on the front axle ours dived 13.
const COM_AXLE_GUARD := 0.15
## (round 7b) the side force's roll lever: SUSP7B_LAT x (centre of mass height - SUSP7_RC x the axle's roll-centre height),
## under the rolling arm's cap (GtaVehicle.ROLL_SAFETY), the tyres' side load transfer kept as round 7's through the links. FITTED on 11 cars' roll per g (their clean
## steady turns, the 184 rows): (h - 0.5 rc) with our springs and bars at their scale, rms of the log error 0.16 against
## round 7's 0.32 on the uncapped cars (picador and police3 -41 %, adder -33 % before). QC_S7B_LAT overrides; 0: round 7.
const SUSP7B_LAT := 0.447
## (round 7c) the same lever measured from the hull box centre's height (the export's bbox, + vecCentreOfMassOffset) in
## place of the fragment cg's: SUSP7C_LAT x (h_box - SUSP7_RC x rc), the cap and the links as 7b. FITTED on the 11 cars'
## roll (bar/veh_telemetry vt11-vt18).
const SUSP7C_LAT := 0.345
static func com_z_guard(cg_z: float, box_z: float, wheels_m: Array) -> float:
	var zf := 0.0
	var zr := 0.0
	var nf := 0
	var nr := 0
	for w in wheels_m:
		var z := float(w["pos"][2])
		if bool(w.get("front", false)):
			zf += z
			nf += 1
		else:
			zr += z
			nr += 1
	if nf == 0 or nr == 0:
		return cg_z
	zf /= nf
	zr /= nr
	if absf(zr - zf) < 0.5:
		return cg_z
	var frac := (cg_z - zf) / (zr - zf)
	if frac < COM_AXLE_GUARD or frac > 1.0 - COM_AXLE_GUARD:
		return box_z
	return cg_z

## (round 7) The moment arm (m) of a tyre force over the body's centre of mass: `scale` x (the centre of mass's height over
## the road - SUSP7_RC x the axle's roll-centre height), at least nothing; the force acts at h_cg - arm over the road.
static func susp7_arm(h_cg: float, rc: float, scale: float) -> float:
	return maxf(scale * (h_cg - s7("rc") * rc), 0.0)

## FITTED: brake deceleration (before the tyre limit) = fBrakeForce x BRAKE_K. Braking round (10-19 headset: "no
## real effect of braking"): the game's cars brake at the tyres' limit, whatever fBrakeForce: on level road the
## buffalo2 (0.9) stops at 1.94-2.12 g, the tailgater (0.9) 1.76-1.81 g with some steering, the infernus (0.5)
## 1.66 g at full lock (bar/audio_ref/aud_veh_*_steer_hs_log.csv brake rows); 1 g (until this round) stopped the
## infernus from 25 m/s in 4.75 s over 60 m (the game: ~1.3 s, ~16 m). 4 g puts every car's footbrake past its
## grip (the limit is GtaVehicle.BRAKE_GRIP of the tyre's peak). Bikes keep 1 g (BRAKE_K_BIKE: no bike brake log).
## QC_BRAKE_K overrides both.
## Round 11-01: 5.1 g (4 g before; QC_OLD_BRAKE_R11=1). The 10-20 drive logs' cars with a weak footbrake stop below
## their grip, so their rate is fBrakeForce's: fBrakeForce 0.25 voodoo2 1.34 g, tornado3 1.35 g, utillitruck2 1.24 g
## (median of full-brake 0.25 s windows above 6 m/s, grade-corrected; drag and rolling ~0.03 g) = 4.8-5.3 g per unit;
## at 4 g they stopped at 1.03 g. The cars at 0.6 and over still brake at their grip limit (BRAKE_GRIP).
const BRAKE_K := 5.1 * G
const BRAKE_K_R10 := 4.0 * G
const BRAKE_K_BIKE := G
## FITTED: handbrake force on the rear axle = fHandBrakeForce x HANDBRAKE_K x m
const HANDBRAKE_K := G
## FITTED: downforce = DOWNFORCE_K x (1 + fDownforceModifier) x m x v^2
const DOWNFORCE_K := 8.0e-4
## FITTED: rolling resistance (m/s^2)
const ROLLING := 0.15
## FITTED (vehicles round 23): off-throttle deceleration from the engine =
## ENGINE_BRAKE_K x fInitialDriveForce x g, the same in every gear. The game's
## tailgater coasts down at a steady 3.9-4.1 m/s2 from 30 to 18 m/s through a
## 3 -> 2 downshift (bar/audio_ref/aud_veh_tailgater_drive_log.csv): 3.1-3.3 after
## drag and rolling = 1.6-1.7 x its drive (0.2 g); the infernus log gives ~1.9 x
## (less clean). Until round 23: 0.35 m/s2 x gear ratio (0.3-1.2 m/s2), which
## let the cars roll on far longer than the game's when the throttle was released.
const ENGINE_BRAKE_K := 1.65
## Bikes (CBikeHandlingData): the bagger log coasts at only 1.1-1.4 m/s2 from
## 23 m/s (0.37 x its drive after drag); low confidence (that log has a glitch
## at 11.5 s and a half-throttle stretch that slows down).
const ENGINE_BRAKE_K_BIKE := 0.37
## Player steering, MEASURED from the game's step logs (bar/audio_ref/aud_veh_
## {tailgater,infernus,buffalo2,bodhi2,bagger}_steer_log.csv, Vehicle.SteeringAngle
## at 20 Hz; FORMATS "Vehicles: steering fit"): the stick has a deadzone of 0.25 and
## is linear beyond it (0.3 -> 0.0667 of fSteeringLock in every car; 0.157 -> 0;
## 1 -> the full lock), the same at 7.5 and 14-50 m/s (no speed-dependent lock in
## the angle the stick asks for); the wheel angle approaches it exponentially, time
## constant STEER_TAU (cars: the gap shrinks to 0.63 every 49 ms in all four cars)
## or BIKE_STEER_TAU (bagger: 0.50 per 50 ms).
const STEER_TAU := 0.105
const BIKE_STEER_TAU := 0.072
## Steering and braking fit (11-11), MEASURED on the 10-20 drive logs (bar/drive_logs, a pad, 60 Hz, 21 cars;
## scripts/vehicles/tools/steer_brake_fit.py wheel): each game frame the wheel closes a share k of its gap to the angle
## the stick asks for, with the frame's own stick value (no frame of delay), and k falls with the car's speed: 0.165 at
## 0.5-2 m/s, 0.151 at 5-8, 0.134 at 11-14, 0.118 at 17-20, 0.097 at 24-28, 0.084 from 33 m/s up (residual 0.001-0.004
## of the lock per frame in every band; the same turning in and coming back). k = STEER_K0 -> STEER_K1 over 0 ..
## STEER_KV m/s: a time constant of 0.09 s at rest, 0.11 at 10 m/s, 0.15 at 22, 0.19 from 30 m/s (STEER_TAU's 0.105 was
## the 7.5 m/s steps' alone: at motorway speed our wheel moved 1.8 x as fast as the game's). The player's cars only
## (GtaVehicle.player_driven); QC_OLD_HANDLING_1111=1: STEER_TAU at every speed.
const STEER_K0 := 0.170
const STEER_K1 := 0.0835
const STEER_KV := 30.0

## The share of the wheel's gap to its target closed over dt (s) at speed v (m/s): the game's per-frame share at 60 Hz.
static func steer_rate_share(v: float, dt: float) -> float:
	var k := lerpf(STEER_K0, STEER_K1, clampf(v / STEER_KV, 0.0, 1.0))
	return 1.0 - pow(1.0 - k, dt * 60.0)
## Bikes bend the stick further: fraction = mapped ^ (1 + min(BIKE_STEER_EXP_K x v, BIKE_STEER_EXP_MAX)).
## Vehicles round 10-26 (user: the PCJ-600's steering "way off"), refitted on the 10-20 drive logs' SteeringAngle
## (bar/drive_logs ruffian, nemesis, sanchez2: the median angle per raw stick bin and speed band): half stick (raw
## 0.4-0.6) holds 0.12-0.15 of the lock at 8-14 m/s, 0.07 at 14-22, 0.04-0.056 at 22-32, 0.025-0.027 at 32-50;
## ours (0.037 / 0.512, fitted on the bagger's 7.5 m/s step alone) asked 0.22 / 0.19 / 0.19 / 0.19 there, and
## on raw half stick the PCJ turned at 63 deg/s at 11 m/s and 84 at 18 (the game's bikes 22-47 and 13-24). 0.08 / 2.3:
## 0.13 / 0.07 / 0.03 / 0.027 of the lock (yaw: see FORMATS). Cost: the bagger's 0.3 step at 7.5 m/s asks 0.013 of the
## lock (its log 0.0315: 0.65 deg). Full input is
## unchanged (the whole lock, then the grip limit at speed: GtaVehicle._update_steer). QC_BIKE_STEER_R25=1: the
## previous 0.037 / 0.512.
const BIKE_STEER_EXP_K := 0.08
const BIKE_STEER_EXP_MAX := 2.3
const BIKE_STEER_EXP_K_R25 := 0.037
const BIKE_STEER_EXP_MAX_R25 := 0.512
static var _bike_r25: Variant = null
## Before the steering fit (QC_LINEAR_STEER=1): rate STEER_RATE lock/s, linear;
## QC_OLD_STEER=1 (before the headset feedback round): lock x 1 / (1 + (v /
## STEER_SPEED)^2). Boats / aircraft still use the latter.
const STEER_SPEED := 30.0
const STEER_RATE := 3.0
## The player's stick (-1..1) -> the steering input: a deadzone of STICK_DEADZONE,
## linear beyond it (MEASURED, above; 0.12 until the steering fit).
const STICK_DEADZONE := 0.25

static func stick_to_steer(x: float) -> float:
	return signf(x) * clampf((absf(x) - STICK_DEADZONE) / (1.0 - STICK_DEADZONE), 0.0, 1.0)

## The player's trigger (0..1) -> the pedal. Steering and braking fit (11-11), MEASURED on the 10-20 drive logs: the
## values the game's controls take (GET_CONTROL_NORMAL of INPUT_VEH_ACCELERATE / _BRAKE with a pad) are (r / 255 -
## 0.25) / 0.75 for the pad's 8-bit r: the smallest are 0.0013 and 0.0065 (r 64, 65), then steps of 1 / 191.25: a dead
## zone of a quarter of the trigger's travel, linear beyond it (the stick's values are (r / 127 - 0.25) / 0.75 the same
## way, which is STICK_DEADZONE again). The brakes' BrakePower and the engine's Throttle equal the control's value
## (medians within 0.01 in every band of the pedal): no curve or ramp after it. Ours took the raw trigger: a light
## pull that does nothing on the game's pad braked or drove at up to a quarter. QC_TRIGGER_DEADZONE overrides the
## share (0: the raw trigger); QC_OLD_HANDLING_1111=1: the raw trigger.
const TRIGGER_DEADZONE := 0.25
static var _trigger_dz: Variant = null

static func trigger_to_pedal(x: float) -> float:
	if _trigger_dz == null:
		_trigger_dz = 0.0 if OS.get_environment("QC_OLD_HANDLING_1111") not in ["", "0"] else clampf(_env_k("QC_TRIGGER_DEADZONE", TRIGGER_DEADZONE), 0.0, 0.9)
	var dz: float = _trigger_dz
	return clampf((x - dz) / (1.0 - dz), 0.0, 1.0)

## A bike's steering input -> fraction of the lock at speed v (m/s).
static func bike_steer_frac(s: float, v: float, exp_scale := 1.0) -> float:
	if _bike_r25 == null:
		_bike_r25 = OS.get_environment("QC_BIKE_STEER_R25") not in ["", "0"]
	var k := BIKE_STEER_EXP_K_R25 if _bike_r25 else BIKE_STEER_EXP_K
	var mx := BIKE_STEER_EXP_MAX_R25 if _bike_r25 else BIKE_STEER_EXP_MAX
	return signf(s) * pow(absf(s), 1.0 + minf(k * v, mx) * exp_scale)

## Cars: the share of the wheel angle the front tyres act on at speed v (m/s),
## FITTED to the game's steer logs at speed (FORMATS "Vehicles: high-speed steering
## fit"): the game's Vehicle.SteeringAngle keeps the whole angle the stick asks for
## at every speed (0.3 -> 0.0667 lock at 7.5, 14.4 and 24.2 m/s, full input 40 deg at
## 21 m/s), but the 0.3 step's yaw rate barely grows with speed (tailgater 7.4 deg/s
## at 7.5 m/s, 7.1 at 14.4; infernus 5.3 at 7.5, 4.4 at 24.2): the path's curvature
## falls as ~1 / v^1.45 above ~9 m/s. No tyre curve alone gives that (near-kinematic
## at 7.5 m/s, half of it at 14.4 at a lower lateral g). (min(1, STEER_TYRE_V0 / v))
## ^ STEER_TYRE_P; QC_STEER_V0 / QC_STEER_P override; QC_STEER_R27=1 restores the
## previous round (whole angle to the tyres, grip clamp on the wheel).
const STEER_TYRE_V0 := 9.1
const STEER_TYRE_P := 1.45

## Cars: the tyre slip angle is atan(lateral velocity / min(forward speed,
## SLIP_REF_SPEED)) (FITTED): above that speed the tyre acts on lateral slip
## velocity, so the yaw follows the wheel as quickly at 25 m/s as at 14 (the game's
## 0.3 step: yaw t63 ~0.19 s at 14.4 m/s, ~0.15 at 24.2; with the plain slip angle
## ours slowed to 0.28 / 0.36). Below it (the 7.5 m/s fit) nothing changes.
## QC_SLIP_VREF overrides it.
const SLIP_REF_SPEED := 8.0
## Cars: the tyres' side force acts this share of the way from the centre of mass
## down to the roll centre (fRollCentreHeight*; 1 = at the roll centre, until the
## high-speed fit). FITTED to the game's body roll in the steer logs: ~1.0-1.3 deg
## per g (tailgater, infernus, buffalo2 at 1 and 2 g), ours was 1.8-2.0 (bodhi2 3.6,
## rolling over at the game's 2 g). QC_ROLL_ARM_K overrides it.
const ROLL_ARM_K := 0.65

## (per vehicle since the handling-fit round: set in setup(), so side-by-side replays can differ)
var steer_v0 := STEER_TYRE_V0
var steer_p := STEER_TYRE_P

func steer_tyre_k(v: float) -> float:
	if v <= steer_v0:
		return 1.0
	return pow(steer_v0 / v, steer_p)

## shift time: the wiki's "fClutchChangeRateScale 1 = 0.9 seconds to shift"
const SHIFT_TIME := 0.9

var name := ""
var v: Dictionary = {}
var sub: Array = []
var mass := 1500.0
var com_offset := Vector3.ZERO        ## Godot axes
var inertia_mult := Vector3.ONE       ## Godot axes (x pitch, y yaw, z roll)
var drive_front := 0.0                ## fraction of drive force on the front axle
var gears := 5
var ratios: Array[float] = []
var drive_accel := 2.0                ## m/s^2 per unit ratio
var v_ref := 40.0                     ## redline speed (m/s) of a ratio-1 gear
var shift_up_time := 0.4
var shift_down_time := 0.4
var drive_inertia := 1.0
var drag := 8.0e-4                    ## m/s^2 per (m/s)^2
var brake_accel := 9.0
var brake_front := 0.5
var handbrake := 6.0
var steer_lock := deg_to_rad(40.0)
var mu_max := 1.1
var mu_min := 1.0
var slip_peak := deg_to_rad(11.0)     ## lateral peak slip angle
var relax_len := 0.15                 ## tyre relaxation length (m)
var low_speed_loss := 1.0
var camber_stiffness := 0.0
var traction_front := 0.5             ## fraction of grip on the front axle
var susp_force := 2.5                 ## x m g per metre per wheel
var comp_damp := 1.0
var rebound_damp := 1.5
var upper := 0.1
var lower := -0.1
var raise := 0.0
var susp_front := 0.5
var arb_force := 0.0
var arb_front := 0.5
var roll_centre_front := 0.0
var roll_centre_rear := 0.0
var downforce_mod := 0.0
var bike: Dictionary = {}             ## CBikeHandlingData (bikes)
var model_flags := 0
var handling_flags := 0

static func gta_vec(a) -> Vector3:
	## GTA (x right, y forward, z up) -> Godot (x, z, -y)
	if a is Array and a.size() >= 3:
		return Vector3(float(a[0]), float(a[2]), -float(a[1]))
	return Vector3.ZERO

func f(key: String, default := 0.0) -> float:
	var x = v.get(key)
	return float(x) if (x is float or x is int) else default

func setup(h: Dictionary) -> VehicleHandling:
	name = str(h.get("name", ""))
	v = h.get("values", {})
	sub = h.get("sub", [])
	mass = f("fMass", 1500.0)
	com_offset = gta_vec(v.get("vecCentreOfMassOffset", [0, 0, 0]))
	var im: Array = v.get("vecInertiaMultiplier", [1, 1, 1])
	# GTA x (pitch) -> Godot x, GTA y (roll) -> Godot z, GTA z (yaw) -> Godot y
	inertia_mult = Vector3(float(im[0]), float(im[2]), float(im[1]))
	drive_front = clampf(f("fDriveBiasFront"), 0.0, 1.0)
	gears = maxi(1, int(f("nInitialDriveGears", 5)))
	ratios.clear()
	if GEAR_RATIOS.has(gears) and not OS.has_environment("QC_GEOMETRIC_GEARS"):
		var table: Dictionary = GEAR_RATIOS_R10 if OS.get_environment("QC_OLD_GEARS_R11") not in ["", "0"] and GEAR_RATIOS_R10.has(gears) else GEAR_RATIOS
		for r in table[gears]:
			ratios.append(float(r))
	else:
		for i in gears:
			var t := 0.0 if gears == 1 else float(i) / float(gears - 1)
			ratios.append(TOP_RATIO if gears == 1 else FIRST_RATIO * pow(TOP_RATIO / FIRST_RATIO, t))
	drive_accel = f("fInitialDriveForce", 0.2) * _env_k("QC_DRIVE_K", DRIVE_K)
	v_ref = f("fInitialDriveMaxFlatVel", 140.0) * FLATVEL_K
	shift_up_time = SHIFT_TIME / maxf(f("fClutchChangeRateScaleUpShift", 1.0), 0.1)
	shift_down_time = SHIFT_TIME / maxf(f("fClutchChangeRateScaleDownShift", 1.0), 0.1)
	handling_flags = ("0x" + str(v.get("strHandlingFlags", "0"))).hex_to_int()
	if has_hf(HF_CVT):
		# a continuously variable drive (bicycles, the hybrid Dilettante): no clutch gap between ratios
		shift_up_time = 0.0
		shift_down_time = 0.0
	drive_inertia = f("fDriveInertia", 1.0)
	drag = f("fInitialDragCoeff", 8.0) * (float(OS.get_environment("QC_DRAG_K")) if OS.has_environment("QC_DRAG_K") else DRAG_K)
	brake_accel = f("fBrakeForce", 0.8) * _env_k("QC_BRAKE_K", BRAKE_K_BIKE if sub.any(func(s): return str(s.get("type", "")) == "CBikeHandlingData") else (BRAKE_K_R10 if OS.get_environment("QC_OLD_BRAKE_R11") not in ["", "0"] else BRAKE_K))
	brake_front = clampf(f("fBrakeBiasFront", 0.5), 0.0, 1.0)
	handbrake = f("fHandBrakeForce", 0.7) * HANDBRAKE_K
	steer_lock = deg_to_rad(f("fSteeringLock", 40.0))
	var is_bike_data := sub.any(func(s): return str(s.get("type", "")) == "CBikeHandlingData")
	var mu_k := MU_K_BIKE if is_bike_data else (MU_K_R27 if OS.get_environment("QC_STEER_R27") not in ["", "0"] else MU_K)
	mu_k = _env_k("QC_MU_K", mu_k)
	mu_max = f("fTractionCurveMax", 2.0) * mu_k
	mu_min = f("fTractionCurveMin", 1.8) * mu_k
	# lateral peak slip angle = fTractionCurveLateral x TRACTION_LATERAL_K degrees
	slip_peak = deg_to_rad(maxf(f("fTractionCurveLateral", 22.5) * _env_k("QC_TRACTION_LAT_K", TRACTION_LATERAL_K), 1.0))
	relax_len = maxf(f("fTractionSpringDeltaMax", 0.15), 0.01)
	low_speed_loss = f("fLowSpeedTractionLossMult", 1.0)
	camber_stiffness = f("fCamberStiffnesss", 0.0)
	traction_front = clampf(f("fTractionBiasFront", 0.5), 0.01, 0.99)
	susp_force = f("fSuspensionForce", 2.5)
	comp_damp = f("fSuspensionCompDamp", 1.0)
	rebound_damp = f("fSuspensionReboundDamp", 1.5)
	upper = f("fSuspensionUpperLimit", 0.1)
	lower = f("fSuspensionLowerLimit", -0.1)
	raise = f("fSuspensionRaise", 0.0)
	susp_front = clampf(f("fSuspensionBiasFront", 0.5), 0.0, 1.0)
	arb_force = f("fAntiRollBarForce", 0.0)
	arb_front = clampf(f("fAntiRollBarBiasFront", 0.5), 0.0, 1.0)
	roll_centre_front = f("fRollCentreHeightFront", 0.0)
	roll_centre_rear = f("fRollCentreHeightRear", 0.0)
	downforce_mod = f("fDownforceModifier", 0.0)
	for s in sub:
		if str(s.get("type", "")) == "CBikeHandlingData":
			bike = s
		if s.has("fDownforceModifier"):
			downforce_mod = float(s["fDownforceModifier"])
	steer_v0 = _env_k("QC_STEER_V0", STEER_TYRE_V0)
	steer_p = _env_k("QC_STEER_P", STEER_TYRE_P)
	engine_brake_k = _env_k("QC_EB_K", ENGINE_BRAKE_K_BIKE if not bike.is_empty() else ENGINE_BRAKE_K)
	model_flags = ("0x" + str(v.get("strModelFlags", "0"))).hex_to_int()
	handling_flags = ("0x" + str(v.get("strHandlingFlags", "0"))).hex_to_int()
	return self

## strHandlingFlags bits applied (vehicles round 10-26; names from the GTAMods wiki Handling.meta flags list, checked
## against the exported vehicles: STEER_REARWHEELS on the forklift, Duster and Stuntplane, STEER_ALL_WHEELS on the
## tanks, STEER_NO_WHEELS on the trains, FREEWHEEL_NO_GAS on the bicycles and planes, CVT on the bicycles, helicopters,
## the Airtug and the hybrid Dilettante, IMPROVED_RIGHTING_FORCE on the Formula cars, Panto, Rhapsody, Caddy).
const HF_NO_HANDBRAKE := 0x10
const HF_STEER_REARWHEELS := 0x20
const HF_STEER_ALL_WHEELS := 0x80
const HF_FREEWHEEL_NO_GAS := 0x100
const HF_NO_REVERSE := 0x200
const HF_REDUCED_RIGHTING_FORCE := 0x400
const HF_STEER_NO_WHEELS := 0x800
const HF_CVT := 0x1000
const HF_IMPROVED_RIGHTING_FORCE := 0x20000000
## strModelFlags bits applied (NO_WHEEL_BURST on the helicopters, APC, Insurgent ...)
const MF_NO_WHEEL_BURST := 0x2000000

func has_hf(flag: int) -> bool:
	return handling_flags & flag != 0

func has_mf(flag: int) -> bool:
	return model_flags & flag != 0

## The share of the steering angle each axle's wheels take (front, rear): the front by default, the rear (opposite, so
## the vehicle turns the same way) with STEER_REARWHEELS, both with STEER_ALL_WHEELS, none with STEER_NO_WHEELS.
func steer_axles() -> Vector2:
	if has_hf(HF_STEER_NO_WHEELS):
		return Vector2.ZERO
	if has_hf(HF_STEER_REARWHEELS):
		return Vector2(0.0, -1.0)
	if has_hf(HF_STEER_ALL_WHEELS):
		return Vector2(1.0, -1.0)
	return Vector2(1.0, 0.0)

static func _env_k(key: String, dflt: float) -> float:
	return float(OS.get_environment(key)) if OS.has_environment(key) else dflt

## Off-throttle engine braking (m/s2) in gear (see ENGINE_BRAKE_K; QC_EB_K overrides it).
var engine_brake_k := ENGINE_BRAKE_K

func engine_brake() -> float:
	return engine_brake_k * drive_accel

## Redline speed (m/s) of gear g (0-based).
func gear_top_speed(g: int) -> float:
	return v_ref / ratios[clampi(g, 0, gears - 1)]

## Engine torque factor at a fraction of the redline (FITTED shape: flat to 85 %,
## falling to 85 % at the redline, cut beyond it: the rev limiter).
static func torque_curve(frac: float) -> float:
	if frac >= 1.0:
		return 0.0
	if frac <= 0.85:
		return 1.0
	return 1.0 - (frac - 0.85)

## Lateral friction coefficient at slip angle `a` (rad, >= 0): rises to
## mu_max at slip_peak, falls to mu_min by twice that (sliding).
func lateral_mu(a: float) -> float:
	var x := a / slip_peak
	if x <= 1.0:
		return mu_max * x * (2.0 - x)
	if x >= 2.0:
		return mu_min
	return lerpf(mu_max, mu_min, x - 1.0)

## Steering and braking fit (11-11): the game's lateral tyre law, MEASURED on the 10-20 drive logs (21 cars, 60 Hz).
## From each frame's lateral acceleration and yaw acceleration (the logged velocity, orientation and
## WorldRotationVelocity; mass and wheel positions from the data, our yaw inertia) the side force of each axle follows,
## and from the body's motion and the wheel angle its slip angle (build notes in FORMATS "Steering and braking fit"):
## * the FRONT axle's force per unit load rises in proportion to its slip angle, measured with the WHOLE wheel angle
##   (Vehicle.SteeringAngle), by 0.053-0.099 g per degree, the same at 6 and at 50 m/s, in proportion to
##   fTractionCurveMax / fTractionCurveLateral across the cars (the Regina, 29.5 deg: 0.053; the others 0.066-0.099),
##   and still rising at 25-35 deg. Fitted on the wheel angle and on the body's slip separately the two slopes agree
##   (0.057-0.088 and 0.03-0.096), so it is the slip angle that counts, not a share of the wheel angle. As a share of
##   fTractionCurveMax / fTractionCurveLateral: 0.54 at 6-9 m/s, 0.60 at 12-20, 0.67 at 20-25, 0.77 at 30-36, 0.83
##   from 36 m/s. A slope read off noisy slip angles comes out low (the regression's attenuation; least where the
##   signal is best, at speed), and with the slopes as read the event replays under-turn by 6-23 %: LAT_FRONT (0.9
##   at every speed, FITTED on the event replays: the turning windows' yaw within -10 .. +5 % in four of the five speed
##   bands) lies between the 0.83 read at speed and the 1.0 of a straight rise to fTractionCurveMax at
##   fTractionCurveLateral, the wiki's "peak traction position in degrees".
## * the REAR axle's is 3 to 7 times as steep and grows with the speed: 1.2 x fTractionCurveMax / fTractionCurveLateral
##   per degree at 6-9 m/s, 2.0 at 9-12, 2.9 at 16-20, 3.4 at 20-25, 4.2 at 30-36, 5.1 at 36-44 (every car within 2.4-3.5
##   at 14-22 m/s): LAT_REAR_K x v ^ LAT_REAR_P.
## The soft front against the stiff rear is the game's understeer: the yaw rate near the wheel's kinematic rate at
## 7.5 m/s, half of it at 14, a seventh at 33 (the "share of the wheel angle" of the high-speed steering fit,
## steer_tyre_k, reproduced the small steps only: ours bit 1.4-3.8 x as hard on the wheel angle, and 3-12 x as hard on
## the body's slip). Each curve rises in a straight line to fTractionCurveMax and falls to fTractionCurveMin by twice
## that slip, as before. The player's cars (GtaVehicle.player_driven; QC_HANDLING_1111_ALL=1: every car);
## QC_LAT_FIT=0 or QC_OLD_HANDLING_1111=1: the curve of the rounds before. QC_LAT_FRONT overrides LAT_FRONT.
const LAT_FRONT := 0.9
## With this law the cars' yaw inertia is YAW_INERTIA_K_FIT of the hull box's (FITTED on the event replays: with
## YAW_INERTIA_K's 0.7, fitted to the 7.5 m/s steps with the curve before, the yaw rate built and died 9-25 % slower
## than the game's from 8 to 20 m/s; QC_YAW_FIT_K overrides it).
const YAW_INERTIA_K_FIT := 0.55
## Round 2: the curve's rise bends upwards by LAT_PROG x (slip / peak slip) (QC_LAT_PROG overrides; 0: straight).
const LAT_PROG := 0.0
static var _lat_prog: Variant = null
const LAT_REAR_K := 0.41
const LAT_REAR_P := 0.68
static var _lat_front: Variant = null

## The slope of an axle's lateral curve at speed v (m/s), as a share of fTractionCurveMax / fTractionCurveLateral.
static func lat_gain(v: float, steered: bool) -> float:
	if steered:
		if _lat_front == null:
			_lat_front = _env_k("QC_LAT_FRONT", LAT_FRONT)
		return float(_lat_front)
	return LAT_REAR_K * pow(clampf(v, 5.0, 55.0), LAT_REAR_P)

## Steering and braking fit (11-11): the game's launch, MEASURED on the 10-20 drive logs (12 rear-wheel-drive cars
## with fLowSpeedTractionLossMult 0.8-1.0; scripts/vehicles/tools/steer_brake_fit.py launch). At full throttle in first
## gear the drive wheels spin at 2-3 x the car's speed up to 8-13 m/s, and while they spin the rear axle's forward force
## per unit of its load is fTractionCurveMax x (0.26 + 0.035 x speed) (rms 0.064 over 80 points): 0.3 of the grip at
## 1 m/s, 0.47 at 6, 0.61 at 10. With fLowSpeedTractionLossMult 0 (the utility truck) nothing spins. So the share of
## the grip lost is fLowSpeedTractionLossMult x (LAUNCH_LOSS0 - LAUNCH_LOSS_V x speed) x throttle. Ours loses 0.4 x
## the multiplier at rest and nothing from 8 m/s, and past 1.15 x the limit the tyre goes to fTractionCurveMin whole,
## so no car spins its wheels at a launch. On since round 2 for the player's car, with first gear's push
## (first_gear_push, below); QC_LS_FIT=0: off.
const LAUNCH_LOSS0 := 0.74
const LAUNCH_LOSS_V := 0.035

## The share of the grip a driven wheel keeps under throttle at wheel speed v (m/s). Round 2: the multiplier counts
## up to 1 (the bodhi2, 1.4, launches on the same curve as the 1.0 cars: 0.35 of its grip at 3 m/s).
static func launch_grip(v: float, loss_mult: float, thr: float, mult_max: float = 1.0) -> float:
	return 1.0 - clampf(minf(loss_mult, mult_max) * clampf(LAUNCH_LOSS0 - LAUNCH_LOSS_V * v, 0.0, 1.0) * thr, 0.0, 0.95)

## Steering and braking fit, round 2 (the real game's telemetry rows of 11-11, bar/veh_telemetry; FORMATS).
## * The handbrake, MEASURED (four cars, from 15-20 m/s to the stop): a steady 1.07 / 0.94 / 0.92 / 0.56 g on the
##   infernus / tailgater / bodhi2 / mule, with fHandBrakeForce 0.7 / 0.6 / 0.45 / 0.2: not in proportion to it, but
##   0.44 / 0.42 / 0.43 / 0.43 x fTractionCurveMin, the same share on the rear-heavy truck and the front-heavy
##   saloon (with the rear axle's own load instead, the tailgater came out right and the mule 50 % over); the rpm
##   falls to idle at once (the clutch opens: no engine braking). Ours was fHandBrakeForce x g / 2 plus the
##   engine's braking: 13-53 % too little. HB_SHARE 0.41: the tyres' part (0.40-0.42 after ~0.03 g of drag and
##   rolling), x fTractionCurveMin x the car's weight, shared by the rear wheels.
## * First gear, FITTED on the rows and the 10-20 logs (7 cars): where the wheels do not spin, first gear pushes
##   0.9-1.15 x fInitialDriveForce x g x 3.33 at 1-3 m/s, 1.35-1.6 at 5-7, 1.7-1.87 at 9-11 m/s (tailgater 12.2 m/s2
##   at 8-10 m/s, infernus 19.0, bodhi2 11.5 at 6-8), and second gear its plain ratio; the two trucks with
##   fLowSpeedTractionLossMult 0 (mule, utillitruck2) push the plain 1.0 all the way. GEAR1_PUSH0 + GEAR1_PUSH_REV
##   x (speed / first gear's redline speed), at most GEAR1_PUSH_MAX, faded in with the multiplier up to
##   GEAR1_PUSH_LSL (INFERRED: nothing between 0 and 0.8 was driven). With the launch's traction curve
##   (launch_grip) the wheels spin up to 8-10 m/s as the game's do.
## * Reverse, MEASURED (four cars, the brake held past the stop): 3.5-7.2 m/s2 backwards and 7.6-15 m/s two
##   seconds on (ours stopped at half of first gear's redline, 5-7.5 m/s): REVERSE_TOP 1.0 of first gear's
##   redline; the wheels spin in reverse as at a launch (the tailgater: 3.2 m/s after a second, then 7.2 m/s2).
const HB_SHARE := 0.41
## Round 3 (the second set of rows, bar/veh_telemetry vt12_*, 11-12; FORMATS), MEASURED:
## * Lifted off in gear the four cars slow by 3.2-3.5 m/s2 at 4-8 m/s, the same on fInitialDriveForce 0.11 (mule
##   3.17), 0.2 (tailgater 3.24), 0.215 (bodhi2 3.52) and 0.34 (infernus 3.22), and by their drag on top at speed:
##   COAST_DECEL 3.05 m/s2 with our 0.15 of rolling (ENGINE_BRAKE_K x fInitialDriveForce, round 23's, was the
##   tailgater's value: right there, 5.5 on the infernus, 1.8 on the mule).
## * The pedal: the deceleration is that lift-off rate plus fBrakeForce x BRAKE_K_FIT x the pedal, in a straight line
##   until the tyres give out: mule 0.59 / 0.82 / 1.07 / 1.30 g at a quarter / half / three quarters / full pedal
##   (0.34 + 0.96 x pedal: 3.85 g per unit of fBrakeForce 0.25), infernus 0.85 / 1.33 / 1.84 / 2.30 (0.36 + 1.95 x
##   pedal: 3.9 g per unit of 0.5), tailgater 1.25 at a quarter (4.0 g per unit of 0.9). So the engine goes on
##   braking under the footbrake, and BRAKE_K's 5.1 g (round 11-01) had its share in it: at fBrakeForce 0.25 the
##   two give the same full stop, at half pedal the old law was 20 % short on the mule.
## * The handbrake on nine cars: 0.35-0.40 x fTractionCurveMax x g (0.37-0.50 x fTractionCurveMin): HB_SHARE_MAX
##   0.365 of fTractionCurveMax for the tyres' part.
const COAST_DECEL := 3.05
const BRAKE_K_FIT := 3.9 * G
const HB_SHARE_MAX := 0.365
## Round 4 (FORMATS, section 9), FITTED on the 34 pedal rows and the 23 straight full-pedal stops of the 10-20 logs: where
## the pedal asks more than the tyres give (fBrakeForce x 3.9 g over about fTractionCurveMax) the game's cars stop at
## 0.86-0.98 x fTractionCurveMax, i.e. 1.0-1.1 x fTractionCurveMin, drag included, not at the tyres' limit plus the
## lift-off rate: the lift-off rate fills up to fTractionCurveMin x BRAKE_CAP_MIN x g and no further.
const BRAKE_CAP_MIN := 1.05
## Round 4, MEASURED on the lift-off, step and circle rows (four cars): lifted off, the box changes down 3 -> 2 at 0.525
## and 2 -> 1 at 0.248 of fInitialDriveMaxFlatVel (0.84 and 0.69 of the lower gear's redline speed, the same on the four);
## with the throttle on, 2 -> 1 at 0.213-0.221 (0.59-0.61: bodhi2, mule, tailgater; the tailgater holds second at
## 9.2 m/s at full throttle): x DOWNSHIFT_THROTTLE at full throttle. Under the brake it changes down just under the
## up-shift's speed (GtaVehicle.DOWNSHIFT, unchanged). 4 -> 3 and up, and 3 -> 2 with the throttle on: INFERRED.
const DOWNSHIFT_FIRST_FIT := 0.69
const DOWNSHIFT_FIT := 0.84
const DOWNSHIFT_THROTTLE := 0.87
## Round 4, FITTED on one car (the sadler, fLowSpeedTractionLossMult 1.8: 3.4 / 4.2 / 5.1 / 6.0 m/s2 at 1 / 3 / 5 / 7 m/s
## with its wheels spinning 2-3 x): the launch's multiplier counts 1 up to 1.4 (bodhi2, picador: no more spin than the
## 1.0 cars) and LAUNCH_OVER of the rest above it. INFERRED between 1.4 and 1.8 and beyond.
const LAUNCH_OVER := 0.75
static func launch_mult(loss_mult: float) -> float:
	return minf(loss_mult, 1.0) + LAUNCH_OVER * maxf(loss_mult - 1.4, 0.0)
## Rounds 3-4 (FORMATS, section 9, part 4): the steered wheels' slope over cos ^ LAT_COS_P of their angle, and their
## side force across the body instead of across the wheel (LAT_BODY). Both run on the rows and the event replays in
## round 4 and both left OFF: neither holds the rows and the events together.
const LAT_COS := false
const LAT_COS_P := 2.0
const LAT_BODY := false
## Round 5 (FORMATS, section 10; the third set of rows, bar/veh_telemetry vt13_*, 11-12).
## * The full pedal's limit, MEASURED on comet2 (fTractionCurveMax 2.6 / Min 2.15), dominator (2.25 / 1.8), banshee (2.42 /
##   2.32) and the tailgater: 0.95-1.02 x fTractionCurveMax (drag taken off) when the stop began in third gear or above,
##   0.88-0.96 when it began in first or second, and 0.91-0.98 x fTractionCurveMin under 5 m/s. Round 4's limit from
##   fTractionCurveMin was 10-15 % short on the first two.
##   FITTED on the five cars' plateaus: 0.51 x fTractionCurveMax + 0.525 x fTractionCurveMin (within 4 % on each; a share
##   of fTractionCurveMax alone leaves the banshee 4 % and the bodhi2 7 % short, their two values lying close together),
##   x 0.93 when the stop began in first or second gear (the five: 0.87-1.0).
const BRAKE_CAP_MAX := 0.51
const BRAKE_CAP_MIN5 := 0.525
const BRAKE_CAP_LOW := 0.93
const BRAKE_CAP_SLOW := 0.96
const BRAKE_SLOW_V := 5.5
## * The heavy trucks, MEASURED on seven: utillitruck (7500 kg), utillitruck2 (6500) and bus (9000) run first gear to
##   0.42-0.44 x fInitialDriveMaxFlatVel / 3 (1.40-1.47 x its redline speed, the rpm held at 1) and second to its redline;
##   utillitruck3 (3500, the same handling line but for the mass), camper (4000), boxville and mule (5500) change at 0.245
##   like every car. INFERRED: the mass decides, somewhere between 5500 and 6500 kg.
const HEAVY_BOX_MASS := 6000.0
const UPSHIFT_HEAVY_FIRST := 1.42
const UPSHIFT_HEAVY := 1.0
func heavy_box() -> bool:
	return mass > HEAVY_BOX_MASS and gears > 1 and bike.is_empty()
## * The clutch, MEASURED on five cars: in an up-shift the drive is away for half of 0.9 s / fClutchChangeRateScaleUpShift
##   and back whole a tenth of that time later (ours brought it back over the whole second half).
const CLUTCH_BACK := 0.1
## * The engine towards the redline, MEASURED in second and third gear on 24 cars: 1.00-1.07 x fInitialDriveForce x g x
##   the ratio up to 0.8 of the gear's redline speed, 0.92-0.98 at 0.8-0.9, 0.74-0.87 at 0.9-0.96 (ours: 1 to 0.85, 0.92 at 0.93).
static func torque_curve_fit(frac: float) -> float:
	if frac >= 1.0:
		return 0.0
	if frac <= 0.8:
		return 1.0
	if frac <= 0.9:
		return 1.0 - (frac - 0.8)
	return 0.9 - (frac - 0.9) * 3.5
## * A turn's cost in speed, MEASURED on 37 steady turns of eight cars: the thrust the game needs to hold its speed, over
##   its lateral acceleration, is 0.02-0.06 at 16-22 m/s and 10-20 deg of wheel, 0.03-0.08 at 11 m/s, 0.12-0.23 at full
##   lock, where ours needed 0.10-0.20, 0.07-0.14 and 0.18-0.39: ours pushed the front's side force across a wheel turned
##   the whole logged angle. Now, while a steered tyre grips, its force acts across a direction between the wheel's and its
##   path's: the wheel's direction turned back by (1 - the steered slope / the fixed axle's slope) of its slip angle x
##   LAT_DIR_K (the path of a tyre as stiff as the rear's making the same force); from LAT_DIR_SAT of its peak slip on it
##   goes back to across the wheel (the tailgater sliding at full lock and full throttle costs what a wheel across its path does).
const REV_PUSH_SHARE := 0.5
const REV_TAU_K := 0.5
## * The launch's multiplier, FITTED on nine cars above 1 (rows of rounds 3-5): the share of the grip kept at 1 / 3 / 5 /
##   7 m/s reads as a multiplier of 1.12-1.15 on the adder (1.5), 1.13-1.28 on the rancherxl (1.7), 1.19-1.38 on bison and
##   sadler (1.8), 1.04 on the peyote2 (1.48) against the coquette (1.2): 1 up to LAUNCH_OVER5_FROM, LAUNCH_OVER5 of the
##   rest (round 4, from the sadler alone: 1 up to 1.4, 0.75 of the rest).
const LAUNCH_OVER5 := 0.5
const LAUNCH_OVER5_FROM := 1.3
static func launch_mult5(loss_mult: float) -> float:
	return minf(loss_mult, 1.0) + LAUNCH_OVER5 * maxf(loss_mult - LAUNCH_OVER5_FROM, 0.0)
## * First gear's push by fLowSpeedTractionLossMult, FITTED on eleven cars where the wheels grip near the top of first
##   (the multiple of the plain ratio at 0.55-0.7 of first's redline speed): 1.0 at 0 (six trucks) and at 0.6
##   (carbonizzare), 1.15 at 0.7 (issi2), 1.38 at 0.8 (tornado3), 1.30 at 0.85 (sandking), 1.67-1.84 at 1.0 (infernus,
##   tailgater), 1.52-1.64 at 1.4 (picador, bodhi2), 1.45 at 1.7 (rancherxl). The share of the extra push: 0 up to 0.55,
##   1 at 1.0, falling by 0.7 per unit above (round 2: in full from 0.8 up).
static func first_gear_push5(rev: float, loss_mult: float) -> float:
	var p0 := GEAR1_PUSH0
	var full := clampf(p0 + GEAR1_PUSH_REV * rev, p0, maxf(GEAR1_PUSH_MAX, p0))
	var share := clampf((loss_mult - 0.55) / 0.45, 0.0, 1.0) if loss_mult <= 1.0 else clampf(1.0 - 0.7 * (loss_mult - 1.0), 0.3, 1.0)
	return lerpf(1.0, full, share)
## * The up-shift with a light throttle, MEASURED as bounds on the rows' run-ups (full throttle to the row's speed, then the
##   speed hold's light throttle): the game is in third at 20.4-21.2 m/s where full throttle changes up at 24.2 (tailgater;
##   bodhi2 the same), in second at 11.0-11.4 where full throttle changes at 13.0 (infernus), in fourth at 28.6 where full
##   throttle changes at 33.5 (tailgater): lifted off it changes up by 0.85 of the gear's redline speed (0.95 at full
##   throttle), in first by about 0.72 (0.80), just above the speeds it changes down at (0.84, 0.69). The 10-20 drive
##   logs: four up-shifts at 0.6-0.8 throttle, at 0.835-0.853; 111 at full throttle, at 0.953-0.973. FITTED: the light
##   value up to SHIFT_THR0 of the throttle, a straight line from there to the full one.
## * Down with the throttle on, MEASURED in the 10-20 drive logs: into second and above at a median 0.895 of the lower
##   gear's redline speed (27 changes at 0.7-1 throttle, quartiles 0.85-0.96; lifted off 0.84, 37 changes), into first at
##   0.61 and under (round 4's rows: 0.59-0.61). Round 4 took the first gear's 0.87 x for every gear: a car floored in
##   third at 20 m/s stayed there where the game's drops to second.
const KICKDOWN_ON := true
const DOWNSHIFT_KICK := 0.90
const SHIFT_THR0 := 0.8
const UPSHIFT_LIFT_ON := true
const UPSHIFT_LIFT_FIRST := 0.72
const UPSHIFT_LIFT := 0.85
const LAT_CLAMP := false
const LAT_DIR_K := 1.0
const LAT_DIR_SAT := 1.0
const LAT_PEAK_K := 1.0
const LAT_FRONT_DIP := 0.0
static func front_dip(v: float) -> float:
	return clampf(minf((v - 12.0) / 5.0, (27.0 - v) / 7.0), 0.0, 1.0)
## Round 6 (FORMATS, section 11; the fourth set of rows, bar/veh_telemetry vt14_*, 11-12).
## * Which trucks hold first gear past its redline, MEASURED on sixteen: nine do (utillitruck 7500 kg, utillitruck2 6500,
##   bus 9000, benson 7000, firetruk 7500, mixer 6000, pounder 5500, rubble 6500, tiptruck 5500: 1 -> 2 at 1.40-1.58 x
##   first gear's redline speed, median 1.46, 2 -> 3 at 1.02-1.05 x second's) and seven do not (utillitruck3 3500, camper
##   4000, towtruck 5000, boxville 5500, mule 5500, mule4 6000, stockade 6500: 0.82 like every car). The mass does not
##   decide (round 5's INFERRED rule: wrong on pounder, tiptruck and stockade), and no handling.meta or vehicles.meta
##   field we export separates the two groups: the measured trucks are listed by their handling line, the others keep
##   round 5's rule (INFERRED).
## * Their first gear's push, MEASURED on the nine: the plain ratio's up to the redline speed (1.00-1.03, no fall from
##   0.8), then 0.92 / 0.85 / 0.78 at 1.1 / 1.2 / 1.3 x: 1 - HEAVY_PUSH_FALL x (speed / redline speed - 1).
const HEAVY_BOX_HOLD := ["UTILTRUC", "UTILTRUC2", "BUS", "BENSON", "FIRETRUK", "MIXER", "POUNDER", "RUBBLE", "TIPTRUCK"]
const HEAVY_BOX_PLAIN := ["UTILTRUC3", "CAMPER", "BOXVILLE", "MULE", "MULE4", "STOCKADE", "TOWTRUCK"]
const UPSHIFT_HEAVY_FIRST6 := 1.46
const UPSHIFT_HEAVY6 := 1.03
const HEAVY_PUSH_FALL := 0.75
func heavy_box6() -> bool:
	var n := name.to_upper()
	if n in HEAVY_BOX_HOLD:
		return true
	if n in HEAVY_BOX_PLAIN:
		return false
	return heavy_box()
## * The up-shift with a light throttle, MEASURED as a bound: lifted at 0.81 of second's and of third's redline speed the
##   tailgater stays in gear (20.2 and 28.7 m/s), lifted at 0.847 the issi2 changes up at once: between the two
##   (round 5: 0.85, from the drive logs' four changes at 0.835-0.853).
const UPSHIFT_LIFT6 := 0.83
## * The up-shift at full throttle, MEASURED (rounds 2-6, twenty cars with a plain box): 1 -> 2 at 0.2935 and 2 -> 3 at
##   0.603 x fInitialDriveMaxFlatVel (km/h) on five gears: 0.815 of first gear's redline speed and 0.968 of second's (the
##   rows of round 6: 0.82 and 0.97 on eight more cars). Ours changed at 0.80 and 0.95, 0.2-0.5 m/s early: in the
##   10-20 logs' 1.5 s windows that end between the two speeds ours had a change of gear and the game none (the "drive
##   short at small wheel angles" of round 5: second gear -0.54 m/s2 at the median, first and third within 0.1).
const UPSHIFT_FIRST6 := 0.815
const UPSHIFT6 := 0.968
## * Past the tyre's circle, FITTED on the 10-20 logs' braking-in-a-turn windows (yaw +26 -> +8 %; QC_COMB_MIN=0 off): a
##   tyre asked for more than its peak by the footbrake and its side force together slides: the two are cut to a total
##   that goes from the peak at the circle to fTractionCurveMin COMB_MIN_BAND past it (ours kept the peak whatever was
##   asked). Under the brake only (QC_COMB_MIN_DRIVE=1: under drive too, which cost the slow full-throttle turns).
const COMB_MIN := true
const COMB_MIN_BAND := 0.15
## * Power in a turn, MEASURED on five cars at full lock from 20 m/s (vt14_*_turn20_100; FORMATS, section 11, parts 1 and
##   4). Two devices built on them and both left OFF (none holds the rows with the game's pedal and the events together):
##   PWR_SLIDE_K (a driven wheel's side grip under drive x sqrt(1 - (K x drive force / the tyre's limit) ^ 2), at least
##   PWR_SLIDE_FLOOR, from second gear, faded in from PWR_SLIDE_V0 to PWR_SLIDE_V1 m/s of wheel speed; PWR_SLIDE_K_AWD
##   for the cars driving both axles), and QC_LAT_CLAMP (round 5's).
## * Round 5's direction law fades in with the speed, FITTED (QC_LAT_DIR_V0 / QC_LAT_DIR_V1; equal: no fade, round 5):
##   none of it at LAT_DIR_V0 m/s (the force across the wheel), all of it from LAT_DIR_V1. With the game's own pedal at
##   full lock ours ran too fast under 10 m/s (tailgater 9.4 m/s for the game's 7.1, infernus 8.5 for 7.4, picador 8.8 for
##   7.2): now 7.2 / 7.6 / 8.1; the 10-20 logs' turn-in windows 8.0 -> 6.9 %. Cost: the bodhi2 at 8 m/s 7.3 -> 6.4 m/s (the
##   game 7.3), the slow circles (tailgater 3.1 -> 2.5 for 4.4, mule 4.9 -> 4.6 for 5.3).
const LAT_DIR_V0 := 4.0
const LAT_DIR_V1 := 12.0
const PWR_SLIDE_K := 0.0
const PWR_SLIDE_K_AWD := 0.0
## Round 7 (11-25; FORMATS "Handling round 7"), the power slide: a driven wheel (second gear up, no brake) asked for more
## drive than PWR_SPIN_K x what its circle leaves beside its side force spins: it slides at fTractionCurveMin with the
## force along the slip, the wheel over-running the road by PWR_SPIN_SLIP of the speed (the game's spinning wheels on
## the full-lock rows: 1.5-1.9 x the car's speed). Built, OFF (GtaVehicle QC_PWR_SPIN=1): tried on the full-lock rows, not kept.
const PWR_SPIN_K := 1.0
const PWR_SPIN_SLIP := 0.5
const PWR_SLIDE_FLOOR := 0.4
const PWR_SLIDE_V0 := 6.0
const PWR_SLIDE_V1 := 10.0
const GEAR1_PUSH0 := 0.8
const GEAR1_PUSH_REV := 1.6
const GEAR1_PUSH_MAX := 1.85
const GEAR1_PUSH_LSL := 0.8
const REVERSE_TOP := 1.0

## First gear's push as a multiple of its plain ratio, at `rev` (0..1 of its redline speed).
static func first_gear_push(rev: float, loss_mult: float) -> float:
	var full := clampf(GEAR1_PUSH0 + GEAR1_PUSH_REV * rev, GEAR1_PUSH0, GEAR1_PUSH_MAX)
	return lerpf(1.0, full, clampf(loss_mult / GEAR1_PUSH_LSL, 0.0, 1.0))

## Lateral friction coefficient at slip angle `a` (rad, >= 0) with the 11-11 law: a straight rise of `gain` x mu_max
## per slip_peak to mu_max, then down to mu_min by twice that slip.
func lateral_mu_fit(a: float, gain: float) -> float:
	var x := a * gain / slip_peak
	if _lat_prog == null:
		_lat_prog = _env_k("QC_LAT_PROG", LAT_PROG)
	x *= 1.0 + float(_lat_prog) * minf(x, 1.0)
	if x <= 1.0:
		return mu_max * x
	if x >= 2.0:
		return mu_min
	return lerpf(mu_max, mu_min, x - 1.0)

## Per-wheel spring rate (N/m): the wiki's "1 / (Force x NumWheels) = lower
## limit for zero force at full extension" makes the static compression
## 1 / (fSuspensionForce x n) for an even load, i.e. k = fSuspensionForce x m g
## per wheel; fSuspensionBiasFront splits it front / rear.
func spring_rate(front: bool, n_front: int, n_rear: int) -> float:
	return susp_force * mass * G * susp_share(front, n_front, n_rear)

## Damping (N s / m) for compression / rebound.
func damping(front: bool, compress: bool, n: int) -> float:
	var share := (susp_front if front else 1.0 - susp_front) * 2.0
	# (vehicle weight round 11-07: cars only; bikes keep 5.0, their bump-stop and rider-view fit was made with it)
	var dk := DAMP_K_R11 if not bike.is_empty() else damp_k()
	return (comp_damp if compress else rebound_damp) * dk * mass / float(maxi(n, 1)) * share

func axle_grip(front: bool) -> float:
	return (traction_front if front else 1.0 - traction_front) * 2.0

func summary() -> String:
	return "%s: m %.0f kg, gears %d (redline %s m/s), drive %.2f m/s2, drag %.6f, brake %.1f, mu %.2f/%.2f peak %.1f deg, k %.2f mg/m, lock %.0f deg" % [
		name, mass, gears, ", ".join(ratios.map(func(r): return "%.0f" % (v_ref / r))), drive_accel, drag,
		brake_accel, mu_max, mu_min, rad_to_deg(slip_peak), susp_force, rad_to_deg(steer_lock)]
