extends SceneTree
## Vehicles and wildlife round (10-31), the user's "some cars feel capped at a certain speed". The 10-30 perf log: driving
## at 20-26 fps the car's speedometer read 33-41 m/s while the map went by at 18-30 m/s (distance between the log's rows
## over their wall time: 55-73 %). The headset runs at most Engine.max_physics_steps_per_frame physics ticks a frame
## (main.gd: 2 on Android, against the 10-08 spiral) at 72 Hz, so below 36 fps the whole simulation runs slower than real
## time: at 23 fps 2 x 23 / 72 = 64 %. Headless: frames held to FRAME_MS (a busy wait, the headset's drive frame), the
## physics ticks counted over WALL_S of wall time for 2, 3 and 4 steps a frame; prints the simulated / wall time ratio
## and the cost of the extra ticks is the headset's physics_ms per tick (perf CSV).
## Run: Godot --headless --path . --script res://scripts/tests/test_physics_realtime.gd

const WALL_S := 4.0
var fails := 0
var _ticks := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	physics_frame.connect(func() -> void: _ticks += 1)
	_run.call_deferred()

func _ratio(steps: int, frame_ms: float) -> float:
	Engine.max_physics_steps_per_frame = steps
	for i in 10:
		await process_frame
	_ticks = 0
	var t0 := Time.get_ticks_usec()
	while Time.get_ticks_usec() - t0 < int(WALL_S * 1e6):
		var f0 := Time.get_ticks_usec()
		while Time.get_ticks_usec() - f0 < int(frame_ms * 1000.0):
			pass
		await process_frame
	var wall := (Time.get_ticks_usec() - t0) / 1e6
	return float(_ticks) / float(Engine.physics_ticks_per_second) / wall

func _run() -> void:
	Engine.physics_ticks_per_second = 72
	for fms in [43.0, 50.0, 25.0]:
		var line := []
		var r := {}
		for steps in [2, 3, 4]:
			r[steps] = await _ratio(steps, fms)
			line.append("%d steps %.0f %%" % [steps, float(r[steps]) * 100.0])
		print("     frames of %.0f ms (%.0f fps): simulated / real time: %s" % [fms, 1000.0 / fms, ", ".join(line)])
		if fms >= 40.0:
			check(float(r[2]) < 0.8, "%.0f fps, 2 steps a frame: the world runs slow (%.0f %% of real time)" % [1000.0 / fms, float(r[2]) * 100.0])
			check(float(r[3]) > float(r[2]) + 0.15, "%.0f fps, 3 steps: nearer real time (%.0f %%)" % [1000.0 / fms, float(r[3]) * 100.0])
		else:
			check(float(r[2]) > 0.9, "%.0f fps: 2 steps keep real time (%.0f %%)" % [1000.0 / fms, float(r[2]) * 100.0])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
