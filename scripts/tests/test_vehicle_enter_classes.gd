extends SceneTree
## Vehicles round 10-26 (headless): every class gets in and out with its own layout's clips (VehicleDriver.ee_plan,
## seat_clips.json "entry"), not the fade. One model per layout family (QC_TEST_ONLY overrides): the plan's dictionary
## and clips, then an animated entry from the plan's standing spot and an animated exit, both "done".
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_enter_classes.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	await process_frame
	if not FileAccess.file_exists("res://gamedata/ai/seat_clips.json") or not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (seat clips / vehicles not exported)")
		quit(0)
		return
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 400)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var models := ["asea", "adder", "bodhi2", "mule", "sanchez", "pcj", "bagger", "bmx", "blazer", "maverick", "cuban800", "lazer", "shamal"]
	if OS.has_environment("QC_TEST_ONLY"):
		models = Array(OS.get_environment("QC_TEST_ONLY").split(","))
	var x := -1500.0
	var done := 0
	var tried := 0
	for m in models:
		if not GtaVehicleModel.exists(m):
			print("skip  %s (not exported)" % m)
			continue
		tried += 1
		if await _one(m, x):
			done += 1
		x += 60.0
	print("  animated in and out: %d of %d models" % [done, tried])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _one(m: String, x: float) -> bool:
	var v := GtaVehicle.new()
	root.add_child(v)
	if not v.spawn(m):
		check(false, "%s loads" % m)
		return false
	v.global_position = Vector3(x, 1.0, 0.0)
	for i in 120:
		await physics_frame
	var plan := VehicleDriver.ee_plan(v)
	check(not plan.is_empty(), "%s: an entry plan (%s)" % [m, plan])
	if plan.is_empty():
		v.queue_free()
		return false
	print("  %s: %s in %s out %s jack %s door '%s' seat %s" % [m, plan["dict"], plan["in"], plan["out"], plan["jack"], plan["door"], plan["seat"]])
	var rig := CharacterBody3D.new()
	rig.set_script(load("res://scripts/tests/_rig_stub.gd"))
	var rcs := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.3
	cap.height = 1.8
	rcs.shape = cap
	rcs.position.y = 0.9
	rig.add_child(rcs)
	var cam := Camera3D.new()
	cam.position.y = 1.65
	rig.add_child(cam)
	rig.set_meta("head", cam)
	root.add_child(rig)
	var d := VehicleDriver.new()
	d.player = rig
	root.add_child(d)
	var stand := v.global_transform * VehicleDriver.ee_stand_point(v, false)
	rig.global_position = Vector3(stand.x, 0.0, stand.z) + (stand - v.global_position).normalized() * 0.3 * Vector3(1, 0, 1)
	await process_frame
	var why := d.anim_enter_reason(v)
	check(why == "", "%s: the animated entry can play (%s)" % [m, why])
	await d.enter_vehicle(v)
	var ok_in := str(d.last_anim.get("result", "")) == "done" and d.current == v
	check(ok_in, "%s: in, animated (%s)" % [m, d.last_anim])
	for i in 10:
		await physics_frame
	var why_out := d.anim_exit_reason(v)
	await d.exit_vehicle()
	var ok_out := str(d.last_anim.get("what", "")) == "exit" and str(d.last_anim.get("result", "")) == "done" and d.current == null
	check(ok_out, "%s: out, animated (%s%s)" % [m, d.last_anim, "" if why_out == "" else ": " + why_out])
	d.queue_free()
	rig.queue_free()
	v.queue_free()
	await process_frame
	return ok_in and ok_out
