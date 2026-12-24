extends SceneTree
## Vehicle handling and minimap round (11-01): the tuning holds at the headset's frame rates. The headset runs 72
## physics ticks a second, at most 3 a frame (main.gd since 10-31), and drives at ~25-45 fps. The handling is computed
## per physics tick (GtaVehicle._physics_process, VehicleDynamics), the inputs are set per frame (VehicleDriver runs in
## _process), so a slow frame repeats its inputs over its 2-3 ticks. Headless, without --fixed-fps: frames held (a busy
## wait) to FRAME_MS, the inputs set every process frame as VehicleDriver does; per frame rate: a tailgater's speed after
## SIM_S of full throttle (simulated time: physics ticks / 72), a bati's, a shamal's roll and yaw rates 1 s into full
## stick / rudder at 70 m/s, a maverick's yaw rate 1 s into full pedal; and simulated / wall time. Each against the
## unheld run (frames as fast as they come: one tick or none a frame).
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_fps_hold.gd   (no --fixed-fps)

const SIM_S := 8.0
const FRAMES := [0.0, 22.2, 33.3, 40.0]   ## ms held a frame (0: unheld)
const TOL := 0.02                          ## relative difference allowed against the unheld run

var fails := 0
var VT: GDScript
var _ticks := 0
var _hold_ms := 0.0
## sampled on every physics tick while set (the value at an exact simulated time, whatever the frame length)
var _probe := Callable()
var _samples: Array[float] = []

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	physics_frame.connect(func() -> void:
		_ticks += 1
		if _probe.is_valid():
			_samples.append(float(_probe.call())))
	_run.call_deferred()

func _frame() -> void:
	if _hold_ms > 0.0:
		var f0 := Time.get_ticks_usec()
		while Time.get_ticks_usec() - f0 < int(_hold_ms * 1000.0):
			pass
	await process_frame

## Runs `sim_s` of simulated time (physics ticks), calling `inputs` every process frame; returns `probe`'s value at
## exactly the last of those ticks (a frame may run past it by up to 2 ticks).
func _sim(sim_s: float, inputs: Callable, probe: Callable) -> float:
	var n := int(round(sim_s * 72.0))
	_samples.clear()
	_probe = probe
	while _samples.size() < n:
		inputs.call()
		await _frame()
	_probe = Callable()
	return _samples[n - 1]

func _run() -> void:
	VT = load("res://scripts/vehicles/vehicle_telemetry.gd")
	if not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	Engine.physics_ticks_per_second = 72
	Engine.max_physics_steps_per_frame = 3
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 4000)
	cs.shape = box
	cs.position = Vector3(0, -0.5, -1800)
	body.add_child(cs)
	root.add_child(body)
	var res := {}
	for ms in FRAMES:
		_hold_ms = float(ms)
		var r := {}
		var w0 := Time.get_ticks_usec()
		var t0 := _ticks
		r["tailgater"] = await _car("tailgater", Vector3(-60, 0, 0))
		r["bati"] = await _car("bati", Vector3(-20, 0, 0))
		var pl: Dictionary = await _plane("shamal")
		r["shamal_roll"] = pl["roll"]
		r["shamal_yaw"] = pl["yaw"]
		r["maverick_yaw"] = await _heli("maverick")
		var wall := (Time.get_ticks_usec() - w0) / 1e6
		var simt := float(_ticks - t0) / 72.0
		r["realtime"] = simt / wall
		res[ms] = r
		print("     frames %s: tailgater %.2f m/s, bati %.2f m/s after %.0f s; shamal roll %.1f deg/s, yaw %.2f deg/s; maverick yaw %.1f deg/s; simulated / wall %.0f %%" % [
			"unheld" if ms == 0.0 else "%.0f ms (%.0f fps)" % [ms, 1000.0 / ms], r["tailgater"], r["bati"], SIM_S,
			r["shamal_roll"], r["shamal_yaw"], r["maverick_yaw"], float(r["realtime"]) * 100.0])
	var base: Dictionary = res[0.0]
	for ms in FRAMES:
		if ms == 0.0:
			continue
		var r: Dictionary = res[ms]
		for k in ["tailgater", "bati", "shamal_roll", "shamal_yaw", "maverick_yaw"]:
			var d := absf(float(r[k]) - float(base[k])) / maxf(absf(float(base[k])), 1e-3)
			check(d <= TOL, "%.0f fps: %s %.3f against %.3f unheld (%.1f %%)" % [1000.0 / ms, k, r[k], base[k], d * 100.0])
		# 3 ticks a frame keep real time down to 24 fps
		check(float(r["realtime"]) > 0.95, "%.0f fps: the world runs at %.0f %% of real time (3 steps a frame)" % [1000.0 / ms, float(r["realtime"]) * 100.0])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _car(m: String, at: Vector3) -> float:
	var v = load("res://scripts/vehicles/gta_vehicle.gd").new()
	root.add_child(v)
	if not v.spawn(m):
		v.queue_free()
		return NAN
	await VT.place(self, v, at)
	if v.kind == "bike":
		v.rider = true
	v.engine_on = true
	var inputs := func() -> void:
		v.throttle = 1.0
		v.steer = VT.heading_hold(v, Vector3.FORWARD)
	var probe := func() -> float: return v.speed
	var s: float = await _sim(SIM_S, inputs, probe)
	v.queue_free()
	await process_frame
	return s

func _plane(m: String) -> Dictionary:
	var v = load("res://scripts/vehicles/gta_vehicle.gd").new()
	root.add_child(v)
	if not v.spawn(m):
		v.queue_free()
		return {"roll": NAN, "yaw": NAN}
	var out := {}
	for axis in ["roll", "yaw"]:
		v.rider = true
		v.rotor_spin = 1.0
		v.gear_down = false
		v.wait_for_ground = false
		v.freeze = false
		v.global_transform = Transform3D(Basis(), Vector3(150, 600, 0))
		v.linear_velocity = Vector3(0, 0, -70)
		v.angular_velocity = Vector3.ZERO
		v.air = {"air_t": 100.0}
		var inputs := func() -> void:
			v.throttle = 0.5
			v.roll_in = 1.0 if axis == "roll" else 0.0
			v.steer = 1.0 if axis == "yaw" else 0.0
		var probe := func() -> float:
			var la: Vector3 = v.global_basis.inverse() * v.angular_velocity
			return rad_to_deg(-la.z if axis == "roll" else -la.y)
		out[axis] = await _sim(1.0, inputs, probe)
	v.queue_free()
	await process_frame
	return out

func _heli(m: String) -> float:
	var v = load("res://scripts/vehicles/gta_vehicle.gd").new()
	root.add_child(v)
	if not v.spawn(m):
		v.queue_free()
		return NAN
	v.rider = true
	v.rotor_spin = 1.0
	v.wait_for_ground = false
	v.freeze = false
	v.global_transform = Transform3D(Basis(), Vector3(-150, 300, 0))
	v.linear_velocity = Vector3.ZERO
	v.angular_velocity = Vector3.ZERO
	var inputs := func() -> void:
		v.throttle = 0.0
		v.steer = 1.0
	var probe := func() -> float: return rad_to_deg(-(v.global_basis.inverse() * v.angular_velocity).y)
	var r: float = await _sim(1.0, inputs, probe)
	v.queue_free()
	await process_frame
	return r
