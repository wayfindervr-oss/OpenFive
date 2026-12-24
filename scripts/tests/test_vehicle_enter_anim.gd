extends SceneTree
## The animated first-person entry / exit (VehicleDriver "Animated Vehicle Entry", the user's 10-19 request: the game's
## enter / exit clips instead of a fade to black), headless on a flat floor with the stand-in rig:
##  * a car (asea): in with d_open_out -> get_in -> d_close_in, the view level (rig up = world up), moving smoothly
##    (no frame step over STEP_MAX), never above the seated eye height where it crosses the door's plane (under the
##    roof line, inside the opening), ending on the driver's eye; the driver door opens and shuts again; no fade;
##  * out with get_out -> d_close_out: ends standing at the exit spot (the clip's), level, smooth, no fade;
##  * interrupts: the car pushed mid-entry: aborted, the rest behind the fade, seated all the same;
##  * the Fade option (entry_animated false) and a bike (no clips exported): the fade.
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_enter_anim.gd

const STEP_MAX := 0.12   ## m of view travel in one frame (60 fps here; the clips' fastest stretch ~3 m/s)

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
	if not FileAccess.file_exists("res://gamedata/vehicles/asea/vehicle.json") or VehicleDriver.ee_clip("get_in") == null:
		print("skip  (gamedata vehicles / enter_exit clips not exported)")
		quit(0)
		return
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 400)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var car := await _spawn("asea", Vector3(0, 1, 0))
	var rig := _rig()
	var d := VehicleDriver.new()
	d.player = rig
	root.add_child(d)
	for i in 30:
		await process_frame
	var cam: Camera3D = rig.get_meta("head")
	# standing 1.2 m out from the driver's door, facing the car
	var door := car.global_transform * car.model.bone_position("door_dside_f")
	rig.global_transform = Transform3D(Basis(Vector3.UP, -PI * 0.5), Vector3(door.x - 1.2, 0.0, door.z + 0.3))
	check(d.anim_enter_ok(car), "asea: animated entry possible (stationary, door spot free)")
	var trace := _trace(d, cam)
	var door_max := [0.0]
	var watch := func() -> void:
		door_max[0] = maxf(door_max[0], absf(car.model.skeleton.get_bone_pose_rotation(car.model.bone_index("door_dside_f")).get_angle()))
	var tick := _ticker(watch)
	await d.enter_vehicle(car)
	tick.call()
	var pts: Array = trace.call()
	var res := _path_stats(pts)
	var eye := car.driver_eye().origin
	var plane_x := (car.global_transform * car.model.bone_position("door_dside_f")).x + 0.1
	var max_y_at_door := -INF
	for i in range(1, pts.size()):
		var a: Vector3 = pts[i - 1]["eye"]
		var b: Vector3 = pts[i]["eye"]
		if (a.x - plane_x) * (b.x - plane_x) <= 0.0:
			max_y_at_door = maxf(max_y_at_door, maxf(a.y, b.y))
	print("  asea in: %d frames, max step %.3f m, max tilt %.2f deg, crossed the door plane at y <= %.2f (seated eye %.2f), door max %.0f deg, fade max %.2f, end %.3f m off the eye" % [
		pts.size(), res["step"], res["tilt"], max_y_at_door, eye.y, rad_to_deg(door_max[0]), res["fade"], cam.global_position.distance_to(eye)])
	check(d.current == car and d.last_anim.get("result") == "done", "asea: in, animated (%s)" % [d.last_anim])
	check(pts.size() > 60, "asea: the entry plays over time (%d frames)" % pts.size())
	check(res["step"] < STEP_MAX, "asea: the view moves smoothly (max %.3f m a frame)" % res["step"])
	check(res["tilt"] < 1.0, "asea: the view stays level (%.2f deg)" % res["tilt"])
	check(res["fade"] < 0.01, "asea: no fade (%.2f)" % res["fade"])
	check(max_y_at_door <= eye.y + 0.05, "asea: crosses the door plane at or below the seated eye (%.2f <= %.2f)" % [max_y_at_door, eye.y])
	check(rad_to_deg(door_max[0]) > 30.0, "asea: the driver door opened (%.0f deg)" % rad_to_deg(door_max[0]))
	await process_frame
	check(cam.global_position.distance_to(eye) < 0.05, "asea: on the driver's eye at the end (%.3f m)" % cam.global_position.distance_to(eye))
	# out
	for i in 20:
		await process_frame
	var spot: Vector3 = d.exit_spot(car)["pos"]
	check(d.anim_exit_ok(car), "asea: animated exit possible")
	trace = _trace(d, cam)
	await d.exit_vehicle()
	pts = trace.call()
	res = _path_stats(pts)
	var stand := Vector2(rig.global_position.x, rig.global_position.z).distance_to(Vector2(spot.x, spot.z))
	var head_xz := Vector2(cam.global_position.x, cam.global_position.z).distance_to(Vector2(spot.x, spot.z))
	print("  asea out: %d frames, max step %.3f m, max tilt %.2f deg, fade max %.2f, standing %.2f m from the exit spot (head %.2f)" % [
		pts.size(), res["step"], res["tilt"], res["fade"], stand, head_xz])
	check(d.current == null and d.last_anim.get("result") == "done", "asea: out, animated (%s)" % [d.last_anim])
	check(res["step"] < STEP_MAX and res["tilt"] < 1.0 and res["fade"] < 0.01, "asea: out smoothly, level, no fade")
	check(head_xz < 0.1, "asea: the view ends over the exit spot (%.2f m)" % head_xz)
	# interrupt: pushed mid-entry
	rig.global_transform = Transform3D(Basis(Vector3.UP, -PI * 0.5), Vector3(door.x - 1.2, 0.0, door.z + 0.3))
	for i in 10:
		await process_frame
	var push := func() -> void:
		for i in 25:
			await process_frame
		car.linear_velocity = Vector3(0, 0, -4.0)
	push.call()
	await d.enter_vehicle(car)
	check(d.current == car and str(d.last_anim.get("result", "")).begins_with("aborted"), "asea: pushed mid-entry: aborted, seated behind the fade (%s)" % [d.last_anim])
	await d.exit_vehicle(true)
	for i in 120:
		await physics_frame
	# the Fade option
	VehicleDriver.entry_animated = false
	check(not d.anim_enter_ok(car), "asea: Fade option: no animation")
	VehicleDriver.entry_animated = true
	# a bike: since the vehicles round 10-26 its own layout's clips (veh@bike@police@front@ds get_in / get_out)
	var bike := await _spawn("bagger", Vector3(20, 1, 0))
	check(d.anim_enter_ok(bike), "bagger: animated with its own bike clips (%s)" % d.anim_enter_reason(bike))
	# the 10-20 headset run: every entry faded. Ordinary traffic cars, parked and still: the animated entry and exit
	# both possible (until the fix the car's own convex hull, which spans the mirrors along the flank, covered the
	# clip's standing spot of most of them: printed as "hull" below)
	var x := 40.0
	for m in ["tornado", "emperor", "premier", "washington", "police3", "baller", "tailgater", "buffalo", "picador", "sadler"]:
		if not FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % m):
			continue
		var c2 := await _spawn(m, Vector3(x, 1, 0))
		x += 12.0
		if c2.model.bone_index("door_dside_f") < 0:
			continue
		var st2 := c2.global_transform * (VehicleDriver.ee_anchor(c2) * VehicleDriver._mv(VehicleDriver.ee_clip("d_open_out"), 1e6)).origin
		var hull_blocks := not d._capsule_free(Vector3(st2.x, 0.02, st2.z), c2)
		var why_in := d.anim_enter_reason(c2)
		var why_out := d.anim_exit_reason(c2)
		check(why_in == "" and why_out == "", "%s: animated entry and exit possible (in: %s, out: %s; the old hull test %s)" % [
			m, why_in if why_in != "" else "ok", why_out if why_out != "" else "ok", "blocked it" if hull_blocks else "passed"])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _spawn(m: String, at: Vector3) -> GtaVehicle:
	var car := GtaVehicle.new()
	root.add_child(car)
	car.spawn(m)
	car.global_position = at
	car.handbrake = true
	for i in 150:
		await physics_frame
	return car

func _rig() -> CharacterBody3D:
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
	return rig

## Records the view (camera) every frame until the returned callable is called; returns the samples.
func _trace(d: VehicleDriver, cam: Camera3D) -> Callable:
	var pts: Array = []
	var on := [true]
	var rec := func() -> void:
		while on[0]:
			pts.append({"eye": cam.global_position, "up": cam.global_basis.y, "fade": d._fade})
			await process_frame
	rec.call()
	return func() -> Array:
		on[0] = false
		return pts

func _ticker(f: Callable) -> Callable:
	var on := [true]
	var loop := func() -> void:
		while on[0]:
			f.call()
			await process_frame
	loop.call()
	return func() -> void:
		on[0] = false

func _path_stats(pts: Array) -> Dictionary:
	var step := 0.0
	var tilt := 0.0
	var fade := 0.0
	for i in pts.size():
		tilt = maxf(tilt, rad_to_deg((pts[i]["up"] as Vector3).angle_to(Vector3.UP)))
		fade = maxf(fade, float(pts[i]["fade"]))
		if i > 0:
			step = maxf(step, (pts[i]["eye"] as Vector3).distance_to(pts[i - 1]["eye"]))
	return {"step": step, "tilt": tilt, "fade": fade}
