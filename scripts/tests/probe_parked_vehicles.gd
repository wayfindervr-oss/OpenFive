extends SceneTree
## Perf round 72 on High (5): the parked cars' per-frame cost (the headset's free roam runs `--vehicles`: five cars parked
## beside the spawn; the 10-28 log's Main/Vehicle_bodhi2 subtree read ~6 ms in 550 of ~700 in-world frames).
## Five cars on a flat floor settle, then blocks of frames alternate GtaVehicleModel.SKIP_SAME (write a node / bone
## value only when it differs) on and off; each car's _process is called by hand and timed. Same result: every frame,
## after the skipping _process, the car's _process runs again with SKIP_SAME off (every value written) and the model's
## transform, wheel nodes and bone poses must not change.
## Without gamedata/vehicles: skipped.
## Run: Godot --headless --path . --script res://scripts/tests/probe_parked_vehicles.gd

const MODELS := ["tailgater", "buffalo2", "bagger", "bodhi2", "infernus"]
const SETTLE_FRAMES := 240
const BLOCK := 60
const BLOCKS := 6
const PHYS_TICKS := 144

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _snap(car: GtaVehicle) -> Array:
	var m: GtaVehicleModel = car.model
	var out: Array = [m.transform]
	for n in m.wheel_nodes:
		out.append((n as Node3D).transform)
	for n in m.wheel_spin:
		out.append((n as Node3D).transform)
	if m.skeleton != null:
		for i in m.skeleton.get_bone_count():
			out.append(m.skeleton.get_bone_pose(i))
	return out

func _run() -> void:
	if not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(200, 1, 200)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.position = Vector3(-5.0, 1.7, 0.0)
	cam.current = true
	var cars: Array[GtaVehicle] = []
	var x := 0.0
	for m in MODELS:
		var v := GtaVehicle.new()
		v.name = "Vehicle_" + m
		root.add_child(v)
		if not v.spawn(m):
			print("skip  %s (not exported)" % m)
			v.queue_free()
			continue
		v.global_position = Vector3(x, 1.0, 0.0)
		v.handbrake = true
		cars.append(v)
		x += 4.5
	for i in SETTLE_FRAMES:
		await process_frame
	for c in cars:
		c.set_process(false)   # (called by hand below)
	var us := {true: {}, false: {}}
	var frames := {true: 0, false: 0}
	var frame_us := {true: 0, false: 0}
	var changed := 0
	var compared := 0
	var last := Time.get_ticks_usec()
	for b in BLOCKS:
		var on := b % 2 == 0
		for f in BLOCK:
			await process_frame
			var now := Time.get_ticks_usec()
			frame_us[on] += now - last
			last = now
			frames[on] += 1
			for c in cars:
				GtaVehicleModel.SKIP_SAME = on
				var t0 := Time.get_ticks_usec()
				c._process(1.0 / 72.0)
				us[on][c.model_name] = int(us[on].get(c.model_name, 0)) + Time.get_ticks_usec() - t0
				if on:
					var a := _snap(c)
					GtaVehicleModel.SKIP_SAME = false
					c._process(1.0 / 72.0)
					var b2 := _snap(c)
					compared += 1
					if a != b2:
						changed += 1
						if changed <= 3:
							printerr("  %s differs after writing every value" % c.model_name)
	GtaVehicleModel.SKIP_SAME = true
	var parts: PackedStringArray = []
	var tot := {true: 0.0, false: 0.0}
	for c in cars:
		var n := c.model_name
		var a: float = us[true].get(n, 0) / float(frames[true]) / 1000.0
		var b3: float = us[false].get(n, 0) / float(frames[false]) / 1000.0
		tot[true] += a
		tot[false] += b3
		parts.append("%s %.3f -> %.3f ms" % [n, b3, a])
	print("[parked] _process per frame, writes always -> only changes: %s; all %.3f -> %.3f ms" % [", ".join(parts), tot[false], tot[true]])
	print("[parked] frame (headless, incl. the deferred wheel syncs and the skeletons' updates) %.3f -> %.3f ms" % [
		frame_us[false] / 1000.0 / frames[false], frame_us[true] / 1000.0 / frames[true]])
	# the parked cars' physics tick (informational): each car's _physics_process timed by hand for PHYS_TICKS ticks
	var phys_us := {}
	for c in cars:
		c.set_physics_process(false)
	for t in PHYS_TICKS:
		await physics_frame
		for c in cars:
			var t0 := Time.get_ticks_usec()
			c._physics_process(1.0 / 72.0)
			phys_us[c.model_name] = int(phys_us.get(c.model_name, 0)) + Time.get_ticks_usec() - t0
	var pp: PackedStringArray = []
	var ptot := 0.0
	for c in cars:
		var v: float = phys_us.get(c.model_name, 0) / float(PHYS_TICKS) / 1000.0
		ptot += v
		pp.append("%s %.3f" % [c.model_name, v])
	print("[parked] _physics_process per tick (ms): %s; all %.3f" % [", ".join(pp), ptot])
	check(cars.size() >= 3, "parked cars spawned (%d)" % cars.size())
	check(changed == 0, "skipping identical writes leaves the same transforms and poses (%d of %d car-frames compared)" % [compared - changed, compared])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
