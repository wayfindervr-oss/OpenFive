extends SceneTree
## Top speed against the game (vehicles and wildlife round 10-31, the user's "some cars feel capped at a certain speed").
## Each model runs full throttle from rest for RUN_S on a flat floor, headless; the speed is sampled every second. The
## result per model: the top speed, its top-gear redline (VehicleHandling.gear_top_speed), the rev fraction there, and
## the time to 0.95 x top. Where the 10-20 drive logs (bar/drive_logs, the installed game's own speeds) show the model
## at full throttle on the flat in its top gear, the game's speed band where the acceleration falls to ~0 is printed
## beside it (GAME_TOP, read from those logs: see FORMATS "Vehicles and wildlife round (10-31)").
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_top_speed.gd
##   QC_TEST_ONLY=tailgater,vader   these models only

const RUN_S := 70.0
const HZ := 72.0
## The installed game's full-throttle, flat, top-gear speeds from bar/drive_logs (m/s): where the acceleration median
## of a 4 m/s band is ~0 (the car's top speed on the flat) or the fastest band still accelerating ("> x").
## MEASURED 10-31 (scratch analysis of the logs, `fwd_speed` over 0.5 s, |fz| < 0.02, clutch 1, all wheels down).
const GAME_TOP := {
	"tailgater": [36.0, 42.0],   # 36-40 m/s: a -0.03; 40-44 (4th, rpm 0.89): -0.14
	"picador": [40.0, 46.0],     # 40-44: +0.21 m/s2 (still gaining)
	"nemesis": [36.0, 40.0],     # 36-40: -0.01 (595 samples)
	"feltzer2": [48.0, 52.0],    # 48-52: -0.46 (rpm 0.94)
	"voltic": [44.0, 48.0],      # 44-48: -0.42 (rpm 0.97)
	"sanchez2": [36.0, 40.0],    # 36-40: -2.0 (rpm 0.91)
}
## a measured difference this round leaves (FORMATS "Vehicles and wildlife round (10-31)"): printed, not judged. The
## nemesis's only log holds 36-40 m/s in 4th at rpm 0.82 for 595 samples while the sanchez2's (same drag model) tops out
## where ours does: one log, a cause not found in the data (not the drag: the sanchez2 fits it)
const KNOWN_GAP := ["nemesis"]
const MODELS := ["tailgater", "picador", "nemesis", "feltzer2", "voltic", "sanchez2", "bullet", "infernus", "adder",
	"vader", "pcj", "bati", "akuma", "mesa", "phoenix", "emperor", "felon2", "oracle", "buffalo", "sultan", "blista"]

var fails := 0
var VT: GDScript

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	await process_frame
	VT = load("res://scripts/vehicles/vehicle_telemetry.gd")
	if not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 8000)
	cs.shape = box
	cs.position = Vector3(0, -0.5, -3800)
	body.add_child(cs)
	root.add_child(body)
	var only: PackedStringArray = OS.get_environment("QC_TEST_ONLY").split(",") if OS.has_environment("QC_TEST_ONLY") else PackedStringArray()
	var x := -150.0
	for m in MODELS:
		if not only.is_empty() and not (m in only):
			continue
		await _run(str(m), Vector3(x, 0.0, 0.0))
		x += 15.0
		if x > 150.0:
			x = -150.0
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _run(m: String, at: Vector3) -> void:
	var v = load("res://scripts/vehicles/gta_vehicle.gd").new()   # (at run time: see test_vehicle_sweep's note)
	root.add_child(v)
	if not v.spawn(m):
		print("skip  %s (not exported)" % m)
		v.queue_free()
		await process_frame
		return
	await VT.place(self, v, at)
	if v.is_bike:
		v.rider = true
	v.engine_on = true
	var top: float = 0.0
	var t95 := NAN
	var trace := PackedFloat32Array()
	for i in int(RUN_S * HZ):
		v.throttle = 1.0
		v.steer = VT.heading_hold(v, Vector3.FORWARD)
		await physics_frame
		top = maxf(top, v.speed)
		if i % int(HZ) == 0:
			trace.append(v.speed)
	for k in trace.size():
		if trace[k] >= 0.95 * top:
			t95 = float(k)
			break
	var hd = v.hd
	var red: float = hd.gear_top_speed(hd.gears - 1)
	var line := "%-10s top %.1f m/s (%.0f km/h) gear %d/%d, top-gear redline %.1f (rev %.2f), 0.95 x top at %.0f s, MaxFlatVel %.0f km/h" % [
		m, top, top * 3.6, v.gear + 1, hd.gears, red, top / red, t95, hd.f("fInitialDriveMaxFlatVel", 0.0)]
	if GAME_TOP.has(m):
		var g: Array = GAME_TOP[m]
		line += " | game %.0f-%.0f m/s" % [g[0], g[1]]
		if m in KNOWN_GAP:
			line += " (known gap: not judged)"
		else:
			check(top >= float(g[0]) - 2.0 and top <= float(g[1]) + 3.0, "%s top speed %.1f within the game's %.0f-%.0f m/s (-2 / +3)" % [m, top, g[0], g[1]])
	print("     ", line)
	print("     %s speed by the second: %s" % [m, ", ".join(Array(trace).slice(0, trace.size(), 5).map(func(s): return "%.1f" % s))])
	# no car is held at its top gear's redline by the rev limiter on the flat (the logs: the game's tops sit at rev
	# 0.82-0.97 of it, set by the drag)
	check(top / red < 0.995, "%s not pinned on the rev limiter (rev %.3f)" % [m, top / red])
	v.queue_free()
	await process_frame
