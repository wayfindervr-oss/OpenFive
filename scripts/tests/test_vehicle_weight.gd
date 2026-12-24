extends SceneTree
## Vehicle weight round (11-07) (FORMATS "Vehicle weight round (11-07)"): the pure pieces, no game data.
##  * the engine throttle's build-up (GtaVehicle.drive_throttle): 63 % after one time constant, no lag on the way down;
##  * the transferred loads' shares (GtaVehicle.xfer_share): front / rear and left / right sum to nothing, the axle's
##    share split over its wheels;
##  * the cars' damping constant (VehicleHandling.damp_k, QC_OLD_DAMP_R11 / QC_DAMP_K).
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_weight.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	# (loaded at run time: a parse-time reference compiles the game scripts before the autoloads exist)
	var gv: GDScript = load("res://scripts/vehicles/gta_vehicle.gd")
	var vh: GDScript = load("res://scripts/vehicles/vehicle_handling.gd")
	var dt := 1.0 / 72.0
	var x := 0.0
	var steps := 0
	while steps * dt < 0.2 - 1e-6:
		x = gv.drive_throttle(x, 1.0, dt, 0.2)
		steps += 1
	# (exact for the discrete steps: 1 - exp(-steps dt / tau); one time constant gives 63 %)
	check(absf(x - (1.0 - exp(-steps * dt / 0.2))) < 1e-4 and absf(x - 0.632) < 0.03,
		"throttle reaches ~63 %% after one time constant (%.3f at %.3f s)" % [x, steps * dt])
	check(gv.drive_throttle(0.8, 0.0, dt, 0.2) == 0.0, "lifting off drops the drive at once")
	check(gv.drive_throttle(0.3, 1.0, dt, 0.0) == 1.0, "no time constant: the pedal itself")
	var s := 0.0
	for fr in [true, false]:
		for r in [true, false]:
			s += gv.xfer_share(fr, r, 1200.0, 300.0, 2, 2)
	check(absf(s) < 1e-6, "transferred loads sum to nothing over the four tyres")
	check(is_equal_approx(gv.xfer_share(true, false, 1200.0, 300.0, 2, 2), 900.0), "front left: half the front's gain + the left's")
	check(is_equal_approx(gv.xfer_share(false, true, 1200.0, 300.0, 2, 4), -300.0 - 150.0), "a twin rear axle: the rear's loss over 4, the side's over 2")
	check(is_equal_approx(vh.damp_k(), 5.0 if OS.get_environment("QC_OLD_DAMP_R11") == "1" else 6.0) or OS.has_environment("QC_DAMP_K"),
		"cars' damping constant %.1f" % vh.damp_k())
	print("test_vehicle_weight: %d fail(s)" % fails)
	quit(1 if fails > 0 else 0)
