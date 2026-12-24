extends SceneTree
## Flying and boating fit (11-12): the fitted laws on their own (headless, no game data, no vehicle models): the
## helicopters' lift and cyclic laws against the numbers they were fitted to (the Maverick's, Buzzard's and Cargobob's
## handling values written out here), the flying controls' dead zone, and who the fit applies to (the player's craft
## only). Run: Godot --headless --path . --script res://scripts/tests/test_air_water_fit.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func near(a: float, b: float, tol: float) -> bool:
	return absf(a - b) <= tol

func _init() -> void:
	await process_frame
	var VD: GDScript = load("res://scripts/vehicles/vehicle_dynamics.gd")
	var DR: GDScript = load("res://scripts/vehicles/vehicle_driver.gd")
	var GV: GDScript = load("res://scripts/vehicles/gta_vehicle.gd")
	var g: float = VD.G
	# -- the collective (Maverick: fThrust 0.52, fThrustFallOff 0.035)
	check(near(VD.heli_lift_fit(1.0, 0.0, 0.52, 0.035), 0.52 * g - 0.38 * 0.5, 0.01), "full collective from rest: fThrust x g less the neutral sink's share")
	check(near(VD.heli_lift_fit(1.0, 12.92, 0.52, 0.035), 0.0, 0.02), "the climb it closes on: fThrust g / 0.38 - 0.5 = 12.9 m/s along the axis")
	check(near(VD.heli_lift_fit(0.0, -0.5, 0.52, 0.035), 0.0, 1e-4), "neutral collective: sinks at 0.5 m/s")
	check(near(VD.heli_lift_fit(0.0, -12.0, 0.52, 0.035), 0.52 * g, 1e-4), "let go in a fast descent: the lift at its cap, fThrust x g")
	check(near(VD.heli_lift_fit(0.0, -4.5, 0.52, 0.035), 0.65 * 4.0, 1e-3), "let go in a slow descent: 0.65 /s of the speed left")
	check(near(VD.heli_lift_fit(0.0, 10.0, 0.52, 0.035), -0.95 * g, 1e-4), "let go in a climb: at most 0.95 g taken off")
	check(near(VD.heli_lift_fit(-1.0, -14.7, 0.52, 0.035), 0.0, 0.01), "full down: 14.7 m/s of sink (14.2 + 0.5)")
	# the Cargobob (0.51, 0.045) climbs and sinks slower than the Buzzard (0.55, 0.035)
	var climb_cargo := 0.51 * g / (0.38 * 0.045 / 0.035) - 0.5
	check(near(VD.heli_lift_fit(1.0, climb_cargo, 0.51, 0.045), 0.0, 0.02) and climb_cargo < 0.55 * g / 0.38 - 0.5 - 3.0,
		"fThrustFallOff scales the rates: the Cargobob closes on %.1f m/s, the Buzzard on %.1f" % [climb_cargo, 0.55 * g / 0.38 - 0.5])
	# along the axis: at 62 m/s 14 degrees nose down (13 m/s along the rotor axis, sinking 1.8) full collective only just carries the weight
	var w := 62.0 * sin(deg_to_rad(14.0)) - 1.8 * cos(deg_to_rad(14.0))
	check(absf(VD.heli_lift_fit(1.0, w, 0.52, 0.035)) < 0.6, "level at 62 m/s nose down takes the whole collective (%.2f m/s2 left)" % VD.heli_lift_fit(1.0, w, 0.52, 0.035))
	# -- the cyclic (Maverick: fPitchMult 1.6, fRollMult 1.7)
	var hold := 1.36 * 1.6 / 3.2
	var a: Vector2 = VD.heli_cyclic_fit(1.0, 0.0, -hold, 0.0, 0.0, 0.0, 0.0, 1.6, 1.7)
	check(near(a.x, 0.0, 1e-4) and near(rad_to_deg(hold), 39.0, 1.0), "full forward stick from a hover holds %.1f degrees nose down" % rad_to_deg(hold))
	a = VD.heli_cyclic_fit(1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.6, 1.7)
	check(a.x < 0.0 and near(a.x, -1.36 * 1.6, 1e-4), "stick forward: the nose goes down")
	var hold62 := hold / (1.0 + 4.65e-4 * 62.0 * 62.0)
	a = VD.heli_cyclic_fit(1.0, 0.0, -hold62, 0.0, 0.0, 0.0, 62.0, 1.6, 1.7)
	check(near(a.x, 0.0, 1e-4) and near(rad_to_deg(hold62), 14.0, 0.7), "at 62 m/s the same stick holds %.1f degrees" % rad_to_deg(hold62))
	var half := pow(0.5, 1.2)
	a = VD.heli_cyclic_fit(0.5, 0.0, -hold * half, 0.0, 0.0, 0.0, 0.0, 1.6, 1.7)
	check(near(a.x, 0.0, 1e-4) and near(half, 0.435, 0.002), "half stick holds 0.435 of it (the game's 21 degrees against 49 after 2 s)")
	a = VD.heli_cyclic_fit(0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 30.0, 1.6, 1.7)
	check(a.y > 0.0 and near(a.y, 1.36 * 1.7, 1e-4), "stick right: rolls right, the same at speed")
	a = VD.heli_cyclic_fit(0.0, 0.0, deg_to_rad(-20.0), deg_to_rad(30.0), 0.0, 0.0, 0.0, 1.6, 1.7)
	check(a.x > 0.0 and a.y < 0.0, "stick centred: it levels itself in pitch and roll")
	a = VD.heli_cyclic_fit(0.0, 0.0, 0.0, 0.0, 0.5, 0.5, 0.0, 1.6, 1.7)
	check(a.x < 0.0 and a.y < 0.0, "the rates are damped")
	check(near(VD.stick_pow(-0.5, 0.8), -pow(0.5, 0.8), 1e-6) and near(pow(0.5, 0.8), 0.574, 0.002), "the pedals' curve: half pedal 0.574 of the rate (33 of 57 deg/s)")
	# -- the flying controls: the game's dead zone
	var m: Array = DR.air_map(0.625, 0.2, Vector2(0.625, -1.0), -0.625)
	check(near(m[0], 0.5, 1e-4) and near(m[1], 0.0, 1e-6) and near((m[2] as Vector2).x, 0.5, 1e-4) and near((m[2] as Vector2).y, -1.0, 1e-6)
		and near(m[3], -0.5, 1e-4), "raw 0.625 is half of every flying control, under 0.25 nothing")
	# -- who it applies to: the player's craft only
	var v: RigidBody3D = GV.new()
	v.kind = "heli"
	check(not VD.fit_on(v, "HELI") and near(VD.spin_up_s(v), 4.0, 1e-6), "a craft nobody's controls drive: the models as before, the 4 s run-up")
	v.mark_player_driven()
	check(VD.fit_on(v, "HELI") and near(VD.spin_up_s(v), 5.0, 1e-6), "the player's helicopter: the fit, the 5 s run-up")
	v.free()
	_planes(VD, GV)
	_round4(VD, DR, GV)
	_water(VD, DR, GV)
	print("%d failure(s)" % fails)

## Round 4 (round e's rows): the rotor's lift tilted, the pitch spring's collective and fPitchStabilise terms, the push;
## the submersible's pitch law, its cross drag and the stick.
func _round4(VD: GDScript, DR: GDScript, GV: GDScript) -> void:
	var g: float = VD.G
	# -- the rotor tilted (Maverick 0.52 / 0.035)
	check(near(VD.heli_lift_fit(0.0, 10.0, 0.52, 0.035, 0.0), VD.heli_lift_fit(0.0, 10.0, 0.52, 0.035), 1e-9) and near(VD.heli_lift_fit(0.0, 10.0, 0.52, 0.035, 0.0), -0.95 * g, 1e-4),
		"round 4: a level rotor brakes a climb let go as before")
	var t25 := deg_to_rad(25.0)
	var l25: float = VD.heli_lift_fit(0.0, 14.0, 0.52, 0.035, t25)
	check(near(l25, -0.38 * 14.5, 1e-3) and 1.0 + l25 / g > 0.4 and 1.0 + l25 / g < 0.7,
		"round 4: tilted 25 degrees at 14 m/s along the axis, the collective let go: the rotor still carries %.2f of the weight (the game 0.52-0.66; round 1 0.05)" % (1.0 + l25 / g))
	check(near(VD.heli_lift_fit(0.0, 9.5, 0.52, 0.035, 0.14), -lerpf(0.38, 1.3, 0.5) * 10.0, 1e-3), "round 4: half the brake at 8 degrees of tilt")
	check(near(VD.heli_lift_fit(1.0, 14.3, 0.52, 0.035, t25), -0.38 * (14.3 - (0.52 * g / 0.38 - 0.5)), 1e-3)
		and near(VD.heli_lift_fit(1.0, 11.0, 0.52, 0.035, t25), 0.38 * ((0.52 * g / 0.38 - 0.5) - 11.0), 1e-3),
		"round 4: at a held collective the lift falls at 0.38 /s through the asked speed, no kink")
	check(near(VD.heli_lift_fit(0.0, -6.0, 0.52, 0.035, t25), VD.heli_lift_fit(0.0, -6.0, 0.52, 0.035), 1e-9), "round 4: sinking along the axis: as before, tilted or not")
	check(near(VD.heli_lift_fit(0.0, 9.0, 0.51, 0.045, t25), -0.38 * (0.045 / 0.035) * 9.5, 1e-3), "round 4: the Cargobob's fThrustFallOff scales the tilted rate too")
	check(near(VD.heli_tilt_lift_fit(0.0), 0.0, 1e-9) and near(VD.heli_tilt_lift_fit(deg_to_rad(30.0)) / g, 0.141, 0.005) and near(VD.heli_tilt_lift_fit(deg_to_rad(18.0)) / g, 0.085, 0.005),
		"round 4: a tilted rotor adds lift along the world's up: 0.085 g at 18 degrees, 0.14 g at 30")
	check(near(VD.heli_tilt_lift_fit(1.0), 2.65 * 0.8, 1e-5) and VD.heli_tilt_lift_fit(1.3) < 2.65 * 0.8 * 0.6 and near(VD.heli_tilt_lift_fit(PI * 0.5), 0.0, 1e-6)
		and near(VD.heli_tilt_lift_fit(2.5), 0.0, 1e-6), "round 4: no more beyond 46 degrees, none on its side or inverted")
	# -- the pitch spring: collective and fPitchStabilise
	check(near(VD.heli_speed_k_fit(0.001), 3.4e-4, 1e-9) and near(VD.heli_speed_k_fit(0.002) / 3.4e-4, pow(2.0, 0.75), 1e-6), "round 4: the speed term by fPitchStabilise (the Cargobob's 0.002: 1.68 x)")
	var hold62 := 1.36 * 1.6 / (3.2 * (1.0 + 3.4e-4 * 62.3 * 62.3) * 1.14)
	var a: Vector2 = VD.heli_cyclic_fit(1.0, 0.0, -hold62, 0.0, 0.0, 0.0, 62.3, 1.6, 1.7, VD.heli_speed_k_fit(0.001), 1.0)
	check(near(a.x, 0.0, 1e-4) and near(rad_to_deg(hold62), 14.5, 0.7), "round 4: the Maverick's cruise, full stick and collective at 62.3 m/s: %.1f degrees (the game 14.2-14.9)" % rad_to_deg(hold62))
	var cargo: float = 1.36 * 1.3 / (3.2 * (1.0 + VD.heli_speed_k_fit(0.002) * 43.3 * 43.3) * (1.0 + 0.14 * 0.88))
	var cargo1 := 1.36 * 1.3 / (3.2 * (1.0 + 4.65e-4 * 43.3 * 43.3))
	a = VD.heli_cyclic_fit(1.0, 0.0, -cargo, 0.0, 0.0, 0.0, 43.3, 1.3, 1.3, VD.heli_speed_k_fit(0.002), 0.88)
	check(near(a.x, 0.0, 1e-4) and rad_to_deg(cargo) < 14.0 and rad_to_deg(cargo1) > 16.5,
		"round 4: the Cargobob's cruise at 43.3 m/s: %.1f degrees (the game 11.9; round 1's law %.1f)" % [rad_to_deg(cargo), rad_to_deg(cargo1)])
	var h0: float = 1.36 * 1.6 / (3.2 * (1.0 + 3.4e-4 * 32.0 * 32.0))
	a = VD.heli_cyclic_fit(1.0, 0.0, -h0 / 1.14, 0.0, 0.0, 0.0, 32.0, 1.6, 1.7, 3.4e-4, 1.0)
	var a0: Vector2 = VD.heli_cyclic_fit(1.0, 0.0, -h0, 0.0, 0.0, 0.0, 32.0, 1.6, 1.7, 3.4e-4, 0.0)
	var am: Vector2 = VD.heli_cyclic_fit(1.0, 0.0, -h0, 0.0, 0.0, 0.0, 32.0, 1.6, 1.7, 3.4e-4, -1.0)
	check(near(a.x, 0.0, 1e-4) and near(a0.x, 0.0, 1e-4) and near(am.x, 0.0, 1e-4) and near(rad_to_deg(h0), 28.9, 0.5),
		"round 4: at 32 m/s full stick holds %.1f degrees with no collective, %.1f with all of it (the game 30.7 / 22.2); collective down as none" % [rad_to_deg(h0), rad_to_deg(h0 / 1.14)])
	a = VD.heli_cyclic_fit(0.3, 0.6, -0.2, 0.1, 0.05, -0.02, 62.0, 1.6, 1.7)
	check(near(a.x, -1.36 * 1.6 * pow(0.3, 1.2) + 3.2 * (1.0 + 4.65e-4 * 3844.0) * 0.2 - 1.4 * 0.05, 1e-5), "round 4: the law's defaults are round 1's")
	check(near(VD.stick_pow(0.5, VD.HELI4_PUSH_POW), 0.595, 0.002), "round 4: half stick pushes 0.595 of the full stick's (round 1: 0.435)")
	# -- the submersible's pitch (fPitchAngle 35, fPitchMult 2.0)
	check(near(VD.sub_pitch_fit(1.0, 0.0, 35.0, 2.0), 2.0, 1e-6) and near(VD.sub_pitch_fit(0.5, 0.0, 35.0, 2.0), 2.0, 1e-6) and near(VD.sub_pitch_fit(-1.0, 0.0, 35.0, 2.0), -2.0, 1e-6),
		"round 4, the submersible: the stick's torque at its limit, fPitchMult rad/s2, for half and full stick alike")
	var sh := deg_to_rad(35.0) * 8.1 / (8.1 + 1.35)
	check(near(VD.sub_pitch_fit(1.0, sh, 35.0, 2.0), 0.0, 1e-5) and near(rad_to_deg(sh), 30.0, 0.1) and near(VD.sub_pitch_fit(0.5, sh * 0.5, 35.0, 2.0), 0.0, 1e-5),
		"round 4: full stick holds %.1f degrees of the 35 asked, half stick %.1f (the game 29.5-30.0 / 14.7-15.0)" % [rad_to_deg(sh), rad_to_deg(sh) * 0.5])
	check(near(VD.sub_pitch_fit(0.0, sh, 35.0, 2.0), -2.0 - 1.35 * sh, 1e-5), "round 4: let go at 30 degrees it levels harder than the stick pushed (%.0f against 115 deg/s2)" % rad_to_deg(2.0 + 1.35 * sh))
	check(near(VD.sub_pitch_fit(1.0, 0.1, 35.0, 2.0, true), VD.sub_pitch_fit(0.5, 0.1, 35.0, 2.0, true), 1e-9) and near(VD.sub_pitch_fit(1.0, 0.1, 35.0, 2.0, true), 8.1 * 0.19 - 1.35 * 0.1, 1e-5)
		and near(VD.sub_pitch_fit(-1.0, -0.1, 35.0, 2.0, true), -(8.1 * 0.19 - 1.35 * 0.1), 1e-5) and near(VD.sub_pitch_fit(0.2, 0.0, 35.0, 2.0, true), 8.1 * 0.2 * deg_to_rad(35.0), 1e-5),
		"round 4: afloat, half and full stick ask for the same 16.6 degrees (the game comes up 7.1 / 6.6 on either)")
	check(near(VD.sub_cross_fit(2.0, 0.0, 8.3, true), -2.0 / 3.9, 1e-6) and near(VD.sub_cross_fit(2.0, 0.0, 8.3, false), 0.0, 1e-9)
		and near(VD.sub_cross_fit(2.0, deg_to_rad(-30.0), 8.3, true), -2.0 * (1.0 / 3.9 + 0.36 * 8.3 * 0.5), 1e-5) and near(VD.sub_cross_fit(-2.0, deg_to_rad(30.0), -8.3, false), 2.0 * 0.36 * 8.3 * 0.5, 1e-5)
		and near(VD.sub_cross_fit(2.0, deg_to_rad(30.0), 0.0, true), -2.0 / 3.9, 1e-6),
		"round 4: across the hull: the level fade as before; 1.5 /s more at 30 degrees and 8.3 m/s either way; none of it hovering; a dive button leaves the cross drag alone")
	# the stick: the left stick's y through the driving dead zone, forward = nose down
	check(VD.sub_pitch_on(), "round 4: the stick's pitch is on unless one of the submersible's old switches is set")
	check(near(DR.sub_pitch_input(0.625), 0.5, 1e-4) and near(DR.sub_pitch_input(0.2), 0.0, 1e-9) and near(DR.sub_pitch_input(-1.0), -1.0, 1e-9), "round 4: the pitch stick's dead zone (raw 0.625 is half, as the game read it)")
	var d: Node = DR.new()
	var v: RigidBody3D = GV.new()
	v.kind = "sub"
	d.current = v
	d.pad = {"stick": Vector2(0.3, -1.0)}
	d._sub_controls(v)
	check(near(v.pitch_in, -1.0, 1e-6) and near(v.dive_in, 0.0, 1e-9), "round 4: the stick back in the submersible: nose up, no dive button")
	d.pad = {"stick": Vector2(0.0, 0.625), "a": true}
	d._sub_controls(v)
	check(near(v.pitch_in, 0.5, 1e-4) and near(v.dive_in, 1.0, 1e-9), "round 4: the stick half forward with A: nose down and descend")
	v.kind = "boat"
	v.pitch_in = 0.0
	d.pad = {"stick": Vector2(0.0, 1.0)}
	d._sub_controls(v)
	check(near(v.pitch_in, 0.0, 1e-9), "round 4: a boat: the stick's y pitches nothing")
	d.current = null
	d.free()
	v.free()

## Planes (the Stuntplane's, Lazer's and Titan's handling values written out).
func _planes(VD: GDScript, GV: GDScript) -> void:
	var g: float = VD.G
	# lift: the Stuntplane (form 0.00025, attack 0.011) at 39 m/s and 7.6 degrees: 2.6 g, the game's pull at 40 m/s
	check(near(VD.plane_lift_fit(39.0, deg_to_rad(7.6), 0.00025, 0.011) / g, 2.6, 0.05), "lift: g v^2 (form + attack x angle), 2.6 g at 39 m/s and 7.6 degrees")
	check(near(VD.plane_lift_fit(40.5, 0.0216, 0.00025, 0.011) / g, 0.80, 0.02), "hands off at 40 m/s the Stuntplane carries 0.8 of its weight (it sinks)")
	check(near(VD.plane_lift_fit(80.0, 0.3, 0.00015, 0.018), 70.2, 1e-3) and near(VD.plane_lift_fit(80.0, -0.3, 0.00015, 0.018), -70.2, 1e-3), "the lift's cap: 7.15 g")
	check(VD.plane_lift_fit(46.0, 0.0, 0.00015, 0.018) * 0.6 < 0.3 * g, "the Lazer at 46 m/s on its wheels, gear down, no stick: under a third of its weight (it does not leave by itself)")
	check(VD.plane_lift_fit(45.0, 0.0, 0.00048, 0.01) < g, "nor the Mammatus at 45 m/s")
	# throttle and thrust
	check(near(VD.plane_throttle_fit(0.0, 0.0, false), 0.5, 1e-6) and near(VD.plane_throttle_fit(1.0, 0.0, false), 1.0, 1e-6)
		and near(VD.plane_throttle_fit(0.0, 1.0, false), 0.0, 1e-6) and near(VD.plane_throttle_fit(0.0, 0.0, true), 0.0, 1e-6),
		"nothing held: half the thrust in the air, none on the ground; the throttle down: none")
	# top speed: thrust = drag (fInitialDragCoeff x 1.3e-4 x v^2): the Stuntplane 61.8 m/s (game 60.6), the Lazer 86.8 (85.9), the Titan 61.5 (62.4)
	for p in [[1.0, 0.00016, 8.0, 60.6], [2.0, 0.00012, 2.0, 85.9], [0.62, 0.0001, 8.0, 62.4]]:
		var top: float = sqrt(1.05 * p[0] * g / (1.05 * p[0] * g * p[1] + p[2] * 1.3e-4))
		check(near(VD.plane_thrust_fit(1.0, top, p[0], p[1]), p[2] * 1.3e-4 * top * top, 1e-3) and absf(top / p[3] - 1.0) < 0.03,
			"full throttle meets the drag at %.1f m/s (the game's %.1f)" % [top, p[3]])
	# the cruise nothing held settles at: the Stuntplane ~51 m/s
	var cr := sqrt(0.5 * 1.05 * g / (0.5 * 1.05 * g * 0.00016 + 8.0 * 1.3e-4))
	check(absf(cr / 51.5 - 1.0) < 0.05, "nothing held the Stuntplane settles at %.1f m/s (the game's ~51)" % cr)
	# roll: the rate closed on is 330 x fRollMult / vecTurnRes' roll whatever the speed; let go it stops three times as fast
	var p_inf := 12.2 * 0.008 / (0.037 * 0.7)
	check(near(VD.plane_roll_fit(1.0, p_inf, 42.0, 0.008, 0.7), 0.0, 1e-4) and near(VD.plane_roll_fit(1.0, p_inf, 80.0, 0.008, 0.7), 0.0, 1e-4)
		and absf(rad_to_deg(p_inf) / 216.0 - 1.0) < 0.02, "full stick: the Stuntplane's roll closes on %.0f deg/s at any speed" % rad_to_deg(p_inf))
	check(near(VD.plane_roll_fit(1.0, 0.0, 42.0, 0.008, 0.7), 12.2 * 0.008 * 42.0, 1e-4), "from level: 4.1 rad/s2 at 42 m/s (the game's 200 deg/s2)")
	check(near(1.0 / (0.037 * 0.7 * 42.0), 0.92, 0.02) and near(-VD.plane_roll_fit(0.0, 1.0, 46.0, 0.008, 0.7), 0.11 * 0.7 * 46.0, 1e-4)
		and near(1.0 / (0.11 * 0.7 * 46.0), 0.28, 0.01), "held: 0.9 s to build; let go: 0.28 s to 37 % (the game's 0.27)")
	check(VD.plane_roll_fit(-1.0, 0.0, 42.0, 0.008, 0.7) < 0.0, "stick left rolls left")
	# pitch: the angle of attack asked for and how the rate arrives
	var w: float = VD.PLANE_FIT_W_K * pow(0.0014, VD.PLANE_FIT_W_POW) * 41.6
	check(near(VD.plane_angle_fit(1.0, 0.252 * 0.002 / 0.0014, 0.0, 41.6, 0.002, 0.0014), 0.0, 1e-4) and near(rad_to_deg(0.252 * 0.002 / 0.0014), 20.6, 0.1),
		"full stick asks the Stuntplane for 20.6 degrees of angle of attack (it holds 7.6 as its path turns)")
	var q0: float = 0.252 * 0.002 / 0.0014 * w / (2.0 * VD.PLANE_FIT_ZETA)
	check(near(VD.plane_angle_fit(1.0, 0.0, q0, 41.6, 0.002, 0.0014), 0.0, 1e-4) and absf(rad_to_deg(q0) / 36.9 - 1.0) < 0.15,
		"the rate it jumps to: %.0f deg/s at 41.6 m/s (the game's 36.9)" % rad_to_deg(q0))
	check(VD.plane_angle_fit(0.0, 0.05, 0.0, 41.6, 0.002, 0.0014) < 0.0 and VD.plane_angle_fit(0.0, 0.0, 0.3, 41.6, 0.002, 0.0014) < 0.0,
		"hands off: the nose goes back to the flight path, the rate is damped")
	# who: the player's plane only; its wheel brakes are the fit's
	var v: RigidBody3D = GV.new()
	v.kind = "plane"
	v.brake = 1.0
	check(not VD.fit_on(v, "PLANE") and near(v._brake_input(), 1.0, 1e-6), "a plane nobody's controls fly: the model as before, its wheel brakes too")
	v.mark_player_driven()
	check(VD.fit_on(v, "PLANE") and near(v._brake_input(), 0.0, 1e-6), "the player's plane: the fit (the brake and the reverse are its own)")
	v.free()

## The submersible and the boats.
func _water(VD: GDScript, DR: GDScript, GV: GDScript) -> void:
	# the submersible: fInitialDriveForce 8, fInitialDriveMaxFlatVel 75, fMoveResXY 42, fDiveSpeed 0.1
	var top: float = 75.0 / 3.6 * VD.SUB_FIT_TOP
	var a0: float = VD.SUB_FIT_DRIVE * 8.0
	var coast: float = VD.SUB_FIT_COAST * 42.0
	check(near(top, 9.4, 0.1) and near(VD.hull_drive_fit(1.0, top, a0, top, coast, 0.75, 0.61), 0.0, 1e-4), "the submersible's top speed on the surface: %.1f m/s (the game's 9.4)" % top)
	check(near(VD.hull_drive_fit(1.0, 0.0, a0, top, coast, 0.75, 0.61), a0, 1e-6), "from rest: the whole drive")
	check(near(-VD.hull_drive_fit(0.0, 6.2, a0, top, coast, 0.75, 0.61), 4.6, 0.3), "let go at 6.2 m/s: %.1f m/s2 (the game's 4.6)" % -VD.hull_drive_fit(0.0, 6.2, a0, top, coast, 0.75, 0.61))
	check(near(VD.hull_drive_fit(-1.0, -top * 0.61, a0, top, coast, 0.75, 0.61), 0.0, 1e-4) and near(top * 0.61, 5.7, 0.1), "astern it closes on %.1f m/s (the game's 5.7)" % (top * 0.61))
	check(VD.hull_drive_fit(-1.0, 5.0, a0, top, coast, 0.75, 0.61) < -a0 * 0.75 - 1.0, "the pedal astern while going ahead brakes harder than letting go")
	check(near(VD.sub_dive_fit(1.0, -2.0, 0.1), 0.0, 1e-4) and near(VD.sub_dive_fit(-1.0, 2.1, 0.1), 0.0, 1e-4), "descends at 2.0 m/s, rises at 2.1")
	check(near(VD.sub_dive_fit(1.0, 0.0, 0.1), -2.0 / 1.8, 1e-4) and near(VD.sub_dive_fit(0.0, -1.9, 0.1), 1.9 / 3.9, 1e-4), "1.8 s to build the descent; let go it fades over 3.9 s")
	# boats: top speeds from fInitialDriveForce and fDragCoefficient (Jetmax 17 / 7, Seashark 12.5 / 5.5, Dinghy 16 / 7, Marquis 2.5 / 7)
	for p in [["Jetmax", 17.0, 7.0, 32.0], ["Seashark", 12.5, 5.5, 27.3], ["Dinghy", 16.0, 7.0, 26.5], ["Marquis", 2.5, 7.0, 10.0]]:
		var bt: float = VD.boat_top_fit(p[1], p[2])
		check(absf(bt / p[3] - 1.0) < 0.14 and near(VD.hull_drive_fit(1.0, bt, 0.65 * p[1], bt, 1.8 * 0.002 * p[2], 0.2, 0.2), 0.0, 1e-4),
			"the %s's top speed: %.1f m/s (the game's %.1f in the swell)" % [p[0], bt, p[3]])
	var jt: float = VD.boat_top_fit(17.0, 7.0)
	check(-VD.hull_drive_fit(0.0, jt, 0.65 * 17.0, jt, 1.8 * 0.002 * 7.0, 0.2, 0.2) > 1.7 * 0.65 * 17.0,
		"lifting off at top speed: %.0f m/s2 at once, 1.8 times what the engine was holding" % -VD.hull_drive_fit(0.0, jt, 0.65 * 17.0, jt, 1.8 * 0.002 * 7.0, 0.2, 0.2))
	# the rudder: the keel's side resistance sets the rate (Seashark 300, Dinghy 400, Jetmax 500, Marquis 1000)
	check(near(rad_to_deg(VD.boat_yaw_fit(1.0, 20.0, 300.0)), 38.3, 0.5) and near(rad_to_deg(VD.boat_yaw_fit(1.0, 20.0, 500.0)), 23.0, 0.5)
		and near(rad_to_deg(VD.boat_yaw_fit(1.0, 20.0, 1000.0)), 11.5, 0.3), "full rudder at speed: 38 / 23 / 11.5 deg/s (the game's 37-51 / 17-22 / 10-13)")
	check(near(VD.boat_yaw_fit(1.0, 2.5, 1000.0), 0.5 * VD.boat_yaw_fit(1.0, 5.0, 1000.0), 1e-6) and VD.boat_yaw_fit(1.0, -3.0, 500.0) < 0.0
		and VD.boat_yaw_fit(-1.0, 10.0, 500.0) < 0.0, "below 5 m/s the rate falls with the speed; astern and rudder left turn the other way")
	check(near(VD.boat_yaw_fit(0.5, 20.0, 500.0) / VD.boat_yaw_fit(1.0, 20.0, 500.0), 0.379, 0.005), "half rudder: 0.38 of it (the Jetmax's 6.3 of 17 deg/s)")
	# -- round 2: the submersible on flat water, the planes' highest angle of attack
	check(near(75.0 / 3.6 * VD.SUB2_TOP, 8.5, 0.1) and near(75.0 / 3.6 * VD.SUB2_TOP * VD.SUB2_TOP_UNDER, 8.3, 0.05) and near(75.0 / 3.6 * VD.SUB2_TOP * VD.SUB2_REVERSE_TOP, 5.9, 0.05),
		"round 2, the submersible: 8.5 m/s on flat water, 8.3 under it, 5.9 astern")
	check(near(VD.sub_dive_fit(1.0, -2.13, 0.1, true), 0.0, 1e-4) and near(VD.sub_dive_fit(1.0, 0.0, 0.1, true), -2.13 / 1.2, 1e-4) and near(VD.sub_dive_fit(-1.0, 2.1, 0.1, true), 0.0, 1e-4),
		"round 2, the submersible descends at 2.13 m/s, reached in 1.2 s; the ascent as before")
	var hold_t: float = (0.252 * 2.8 + VD.PLANE_FIT_AOA_STIFF * VD.PLANE_FIT_AOA_MAX) / (1.0 + VD.PLANE_FIT_AOA_STIFF)
	check(near(VD.plane_angle_fit(1.0, hold_t, 0.0, 20.5, 0.00014, 0.00005, VD.PLANE_FIT_AOA_MAX), 0.0, 1e-6) and near(rad_to_deg(hold_t), 23.8, 0.3)
		and VD.plane_angle_fit(1.0, hold_t, 0.0, 20.5, 0.00014, 0.00005) > 0.01,
		"round 2: the Titan's full stick at the stall holds %.1f degrees of angle of attack (the game's 21.5-22.6), not 40" % rad_to_deg(hold_t))
	check(near(VD.plane_angle_fit(1.0, 0.2, 0.1, 50.0, 0.002, 0.001, VD.PLANE_FIT_AOA_MAX), VD.plane_angle_fit(1.0, 0.2, 0.1, 50.0, 0.002, 0.001), 1e-9)
		and near(VD.plane_angle_fit(1.0, 0.36, 0.0, 30.0, 0.002, 0.0014, VD.PLANE_FIT_AOA_MAX), 0.0, 1e-6), "round 2: under 0.38 rad nothing changes (a pull-up at speed, the Stuntplane's full stick)")
	# -- boats, round 2 (the calm rows): [name, fInitialDriveForce, fDragCoefficient, fInitialDriveMaxFlatVel, the game's top on flat water]
	for p in [["Seashark", 12.5, 5.5, 130.0, 24.75], ["Jetmax", 17.0, 7.0, 135.0, 26.4], ["Dinghy", 16.0, 7.0, 125.0, 25.75], ["Marquis", 2.5, 7.0, 30.0, 9.23]]:
		var bt2: float = VD.boat_top_fit2(p[1], p[2])
		check(absf(bt2 / p[4] - 1.0) < (0.065 if p[0] == "Marquis" else 0.03) and near(VD.boat_drive_fit(1.0, bt2, p[1], p[2], p[3]), 0.0, 1e-3),
			"round 2, the %s's top speed on flat water: %.1f m/s (the game's %.1f)" % [p[0], bt2, p[4]])
		var vt: float = 0.227 * p[3] / 3.6
		check(near(VD.boat_drive_fit(-1.0, -vt, p[1], p[2], p[3]), 0.0, 1e-3) and VD.boat_drive_fit(-1.0, 0.0, p[1], p[2], p[3]) < -0.39 * 1.16 * p[1] + 0.05,
			"round 2, the %s astern: 0.39 of the thrust from rest, closing on %.1f m/s" % [p[0], vt])
	check(near(-VD.boat_drive_fit(0.0, 24.4, 12.5, 5.5, 130.0), 13.9, 0.3), "round 2: let go at 24.4 m/s the Seashark loses %.1f m/s2, the drag it had under power (the game: 24.4 -> 16.5 m/s in 1 s)" % -VD.boat_drive_fit(0.0, 24.4, 12.5, 5.5, 130.0))
	check(VD.boat_drive_fit(-1.0, 10.0, 17.0, 7.0, 135.0) < VD.boat_drive_fit(0.0, 10.0, 17.0, 7.0, 135.0) - 7.0, "round 2: the pedal astern while going ahead brakes with the whole astern thrust")
	check(near(rad_to_deg(VD.boat_yaw_fit2(1.0, 7.0, 400.0, 0.0)), 30.7, 0.3) and near(rad_to_deg(VD.boat_yaw_fit2(1.0, 5.2, 1000.0, 0.0)), 9.1, 0.2),
		"round 2, the tightest circle is 0.0327 x the side resistance: the Dinghy 30.7 deg/s at 7 m/s (the game's 28-31), the Marquis 9.1 at 5.2 (9.3)")
	check(near(rad_to_deg(VD.boat_yaw_fit2(1.0, 25.0, 500.0, 0.0)), 20.5, 0.1) and near(rad_to_deg(VD.boat_yaw_fit2(1.0, 25.0, 400.0, 0.0)), 43.3, 0.3)
		and near(rad_to_deg(VD.boat_yaw_fit2(1.0, 25.0, 300.0, 0.0)), 66.0, 0.3), "round 2, the highest rates: 20.5 / 43 / 66 deg/s (Jetmax / Dinghy / Seashark: the game's 20-21 / 39-42 / 66)")
	check(near(VD.boat_yaw_fit2(1.0, 25.0, 500.0, 1.0) / VD.boat_yaw_fit2(1.0, 25.0, 500.0, 0.0), 1.6, 1e-4) and near(VD.boat_yaw_fit2(1.0, 3.0, 500.0, 1.0), VD.boat_yaw_fit2(1.0, 3.0, 500.0, 0.0), 1e-6),
		"round 2: the start of a turn at speed asks for 0.6 beyond the highest rate; nothing more on the tightest circle")
	check(near(VD.boat_yaw_fit2(0.5, 25.0, 500.0, 0.0) / VD.boat_yaw_fit2(1.0, 25.0, 500.0, 0.0), 0.33, 0.005) and VD.boat_yaw_fit2(1.0, -3.0, 500.0, 0.0) < 0.0,
		"round 2: half rudder 0.33 of it (the Jetmax's 6.2 of 21 deg/s on flat water); astern the other way")
	var top_s: float = VD.boat_top_fit2(12.5, 5.5)
	check(near(rad_to_deg(VD.boat_trim_fit(1.0, top_s, top_s, 35.0, 1.0)), 6.2, 0.3) and near(rad_to_deg(VD.boat_trim_fit(1.0, 0.5 * top_s, top_s, 35.0, 1.0)), 11.9, 0.4),
		"round 2, the Seashark's bow under power: +11.9 degrees at half speed, +6.2 at the top (the game's +11.8 and +6.3 over its rest attitude)")
	check(near(rad_to_deg(VD.boat_trim_fit(0.0, 15.0, top_s, 35.0, 1.0)), 0.0, 1e-4) and near(rad_to_deg(VD.boat_trim_fit(0.0, 15.0, 26.0, 3.6, 0.1)), 2.7, 0.1),
		"round 2, coasting: the jet-driven Seashark at its rest attitude, the Jetmax 2.7 degrees bow up")
	check(VD.boat_trim_fit(-1.0, -8.0, top_s, 35.0, 1.0) < deg_to_rad(-4.0) and near(rad_to_deg(VD.boat_trim_fit(1.0, 9.0, 9.0, 0.02, 0.0)), 3.3, 0.2),
		"round 2: astern the bow goes down (the Seashark's -4.4 degrees); the Marquis under power +3.3 (the game's +2.7)")
	# -- boats, round 3 (round d: every row on flat water)
	check(near(VD.boat_thrust_fit3(0.9, 0.0), 0.0, 1e-9) and near(VD.boat_thrust_fit3(0.9, 0.125), 0.45, 1e-6) and near(VD.boat_thrust_fit3(0.9, 0.25), 0.9, 1e-6)
		and near(VD.boat_thrust_fit3(0.9, 1.0), 0.9, 1e-6) and near(VD.boat_thrust_fit3(0.9, -0.5), 0.0, 1e-9),
		"round 3: no pedal, no thrust; from a quarter of the pedal on, all the engine's state has; the pedal astern on an engine still running ahead: none")
	var st: float = 1.0
	for i in 6:
		st = VD.boat_state_fit3(st, 0.0, 1.0 / 72.0)
	check(st > 0.93 and near(VD.boat_thrust_fit3(st, 0.13), st * 0.52, 1e-6),
		"round 3: six frames without the pedal leave the engine's state at %.2f, and 0.13 of the pedal has half of it back at once (the game's boats hold their speed there after a run-up)" % st)
	st = 0.0
	for i in 91:
		st = VD.boat_state_fit3(st, 1.0, 1.0 / 72.0)
	check(near(st, 1.0 - exp(-1.0), 0.01), "round 3: the state follows the pedal in 1.26 s, as round 2's (63 %% after 91 frames: %.2f)" % st)
	check(VD.boat_state_fit3(0.5, -1.0, 0.02) < 0.5 - 0.14 and VD.boat_state_fit3(-0.5, -1.0, 0.02) > -0.5 - 0.01,
		"round 3: the pedal changing sides takes the state through zero in 0.2 s; astern it builds in 1.26 s")
	check(near(VD.boat_radius_fit3(300.0), 8.2, 0.01) and near(VD.boat_radius_fit3(400.0), 14.55, 0.01) and near(VD.boat_radius_fit3(500.0), 20.9, 0.01)
		and near(VD.boat_radius_fit3(1000.0), 23.5, 0.01), "round 3, the tightest circles: 8.2 / 14.6 / 20.9 / 23.5 m (the game's 8.2 / 13.6-15.8 / 20.9 / 23.2)")
	check(near(rad_to_deg(VD.boat_yaw_fit3(1.0, 7.0, 300.0, 0.0)), 48.9, 0.2) and near(rad_to_deg(VD.boat_yaw_fit3(1.0, 2.1, 1000.0, 0.0)), 5.1, 0.1)
		and near(rad_to_deg(VD.boat_yaw_fit3(1.0, 7.06, 500.0, 0.0)), 19.35, 0.1),
		"round 3, at low speed: the Seashark 48.9 deg/s at 7 m/s (the game's 48; round 2 gave 38), the Marquis 5.1 at 2.1 (5.1; 3.6), the Jetmax 19.4 at 7 (19.3)")
	check(near(rad_to_deg(VD.boat_yaw_fit3(1.0, 15.0, 300.0, 0.0)), 67.0, 0.1) and near(rad_to_deg(VD.boat_yaw_fit3(1.0, 15.0, 400.0, 0.0)), 45.0, 0.1)
		and near(rad_to_deg(VD.boat_yaw_fit3(1.0, 15.0, 500.0, 0.0)), 23.0, 0.1) and near(rad_to_deg(VD.boat_yaw_fit3(1.0, 8.0, 1000.0, 0.0)), 10.0, 0.1),
		"round 3, the highest rates: 67 / 45 / 23 / 10 deg/s (the game's 66-67 / 44-45 / 23.1-23.4 / 9.2)")
	check(near(rad_to_deg(VD.boat_yaw_fit3(1.0, 23.84, 500.0, 0.0)), 19.7, 0.15) and near(rad_to_deg(VD.boat_yaw_fit3(1.0, 22.69, 400.0, 0.0)), 40.0, 0.15),
		"round 3, less at the top of the speed range: the Jetmax 19.7 deg/s at 23.8 m/s (the game's 20.0), the Dinghy 40.0 at 22.7 (38.5)")
	check(near(VD.boat_yaw_fit3(0.5, 15.0, 500.0, 0.0) / VD.boat_yaw_fit3(1.0, 15.0, 500.0, 0.0), 0.218, 0.002) and VD.boat_yaw_fit3(1.0, -3.0, 500.0, 0.0) < 0.0
		and near(VD.boat_yaw_fit3(1.0, 15.0, 500.0, 1.0) / VD.boat_yaw_fit3(1.0, 15.0, 500.0, 0.0), 1.3, 1e-4),
		"round 3: half rudder 0.22 of full (the game's 0.18 / 0.18 / 0.25-0.29 on three hulls); astern the other way; the first 0.4 s ask 0.3 more")
	# the trim (degrees over the rest attitude): Seashark fAquaplaneForce 35, fImpellerForceMult 1; Jetmax 3.6, 0.1; Dinghy 3.6, 0.2, tubes
	var tr3 := func(th: float, acc: float, sp: float, aq: float, imp: float, tubes: bool) -> float: return rad_to_deg(VD.boat_trim_fit3(th, acc, sp, aq, imp, tubes))
	check(near(tr3.call(1.0, 0.0, 24.7, 35.0, 1.0, false), 5.2, 0.1) and near(tr3.call(0.245, 0.0, 9.1, 35.0, 1.0, false), 2.96, 0.1)
		and near(tr3.call(0.61, 0.0, 18.6, 35.0, 1.0, false), 4.26, 0.1),
		"round 3, the Seashark's bow at held speeds: +3.0 / +4.3 / +5.2 degrees at 9 / 19 / 25 m/s (the game's +2.9 / +3.4 / +5.3)")
	check(near(tr3.call(0.9, 9.0, 13.5, 35.0, 1.0, false), 5.2 * pow(0.9, 0.4) + (0.19 * log(36.0) + 0.05) * 9.0, 0.05)
		and absf(tr3.call(0.9, 9.0, 13.5, 35.0, 1.0, false) - 12.6) < 1.5 and near(tr3.call(0.0, -6.0, 16.0, 35.0, 1.0, false), -2.1, 0.05),
		"round 3, the Seashark gaining 9 m/s2: +%.1f degrees (the game's +12.6); coasting at 16 m/s: -2.1 (-1.9)" % tr3.call(0.9, 9.0, 13.5, 35.0, 1.0, false))
	check(near(tr3.call(0.0, -4.0, 10.0, 3.6, 0.1, false), 2.74, 0.05) and near(tr3.call(0.0, 0.0, 2.0, 3.6, 0.1, false), 0.0, 1e-6)
		and near(tr3.call(1.0, 0.0, 26.0, 3.6, 0.1, false), 2.88 + 1.45 * log(4.6), 0.05) and near(tr3.call(1.0, 0.0, 25.3, 3.6, 0.2, true), 2.56 + 0.6 * 1.45 * log(4.6), 0.05),
		"round 3, a propeller hull under way: the Jetmax coasting +2.7 degrees (the game's +3.3 to +4.8), none below 2.2 m/s; at its top +5.1 (+6.2), the Dinghy +3.9 (+3.8 to +4.2)")
	check(near(rad_to_deg(VD.boat_trim_fit3(0.4, 0.0, 4.9, 0.02, 0.0, false, 8.7)), 3.2 * 2.7 / 6.5 + 1.45 * log(1.02) * pow(0.4, 0.4), 0.02)
		and absf(rad_to_deg(VD.boat_trim_fit3(0.4, 0.0, 4.9, 0.02, 0.0, false, 8.7)) - 1.5) < 0.2 and near(rad_to_deg(VD.boat_trim_fit3(1.0, 0.0, 8.7, 0.02, 0.0, false, 8.7)), 3.2 + 1.45 * log(1.02), 0.02),
		"round 3, a hull that does not plane: the Marquis +1.3 degrees at 4.9 m/s, +3.2 at its top (the game's +1.5 and +2.9)")
	check(near(tr3.call(-1.0, 0.0, -8.0, 35.0, 1.0, false), -(3.3 * log(36.0) + 0.5) * 0.392, 0.01), "round 3, astern: as round 2 (the Seashark's bow -4.8 degrees; the game's -5.4)")
	# the float line's hand-over: a second for a boat's few centimetres, 1 m/s at the most for the submersible's 2.8 m; eased
	var fk: float = 0.0
	var first: float = 0.0
	var worst: float = 0.0
	var last: float = 0.0
	var n3: int = 0
	while fk < 1.0 and n3 < 1000:
		fk = VD.float_step(fk, 2.8, 1.0 / 72.0)
		var low: float = 2.8 * smoothstep(0.0, 1.0, fk)
		worst = maxf(worst, low - last)
		if n3 == 0:
			first = low
		last = low
		n3 += 1
	check(n3 == 202 and first < 0.001 and worst * 72.0 < 1.51 and near(last, 2.8, 1e-6),
		"round 3, the submersible's float line: 2.8 m lower over %.1f s, starting at %.4f m a frame, never faster than %.2f m/s" % [n3 / 72.0, first, worst * 72.0])
	check(near(VD.float_step(0.0, 0.06, 0.25), 0.25, 1e-6) and near(VD.float_step(0.9, -0.09, 0.25), 1.0, 1e-6), "round 3, a boat's float line: one second, either way")
	var fs: RigidBody3D = GV.new()
	fs.kind = "sub"
	check(near(VD.float_rest_height(fs), -1.61, 1e-6) and near(VD.float_lower(fs, 0.1, false), 0.0, 1e-9) and not fs.air.has("float_k"),
		"round 3: the submersible rests 1.61 m under the surface; a craft the player has never sailed floats where it did")
	check(near(VD.float_blend(fs), 0.0, 1e-9), "round 3: no rest attitude either until the hand-over starts")
	fs.air["float_k"] = 0.5
	check(near(VD.float_blend(fs), 0.5, 1e-6), "round 3: half-way through the hand-over, half the rest attitude")
	fs.free()
	# its controls: A descends, B ascends, both neither
	check(near(DR.sub_dive_input(true, false), 1.0, 1e-6) and near(DR.sub_dive_input(false, true), -1.0, 1e-6) and near(DR.sub_dive_input(true, true), 0.0, 1e-6)
		and near(DR.sub_dive_input(false, false), 0.0, 1e-6), "the dive input from the two buttons")
	var d: Node = DR.new()
	var v: RigidBody3D = GV.new()
	v.kind = "sub"
	d.current = v
	d.pad = {"a": true}
	d._sub_controls(v)
	check(near(v.dive_in, 1.0, 1e-6) and d.armed_seat(), "the pad's A in the submersible: descend; B draws no drive-by gun there")
	# (controls round 12-01: the ascend on the left X, the right B gets out; QC_OLD_VEH_BUTTONS=1: B)
	d.pad = {"b": true} if OS.get_environment("QC_OLD_VEH_BUTTONS") not in ["", "0"] else {"x": true}
	d._sub_controls(v)
	check(near(v.dive_in, -1.0, 1e-6), "the pad's X (old: B): ascend")
	v.kind = "boat"
	v.dive_in = 0.0
	d.pad = {"a": true}
	d._sub_controls(v)
	check(near(v.dive_in, 0.0, 1e-6) and not d.armed_seat(), "a boat: no dive control, B as before")
	d.current = null
	d.free()
	check(not VD.fit_on(v, "BOAT") and not VD.fit_on(v, "SUB"), "a boat or a submersible nobody's controls sail: the models as before")
	v.mark_player_driven()
	check(VD.fit_on(v, "BOAT") and VD.fit_on(v, "SUB"), "the player's: the fit")
	v.free()
	quit(1 if fails > 0 else 0)
