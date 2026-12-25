extends SceneTree
## Getting in on every vehicle class (roadmap step 4, "Vehicles: feel round"):
## one model per vehicles.meta type / class, parked on a flat floor; a stand-in
## rig (scripts/tests/_rig_stub.gd) stands 0.5 m out from the hull beside the
## driver's seat, then beside the passenger side: VehicleDriver must find the
## vehicle without add_vehicle (GtaVehicle.GROUP), seat the head on the driver's
## eye and let the player out at the door. A "traffic" vehicle (frozen kinematic,
## a controller) must be handed over (player_took) and come out of its freeze.
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_enter.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

class Controller:
	extends RefCounted
	var took: Array = []
	func player_took(v) -> bool:
		took.append(v)
		return true

func _init() -> void:
	var idx := FileAccess.open("res://gamedata/vehicles/index.json", FileAccess.READ)
	if idx == null:
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	var models: Dictionary = JSON.parse_string(idx.get_as_text())
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 400)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var picks := {}
	for m in models:
		var t := "%s/%s" % [models[m].get("type", ""), models[m].get("class", "")]
		if t.contains("TRAIN") or t.contains("TRAILER"):
			continue
		if OS.has_environment("QC_TEST_ONLY"):
			if m in OS.get_environment("QC_TEST_ONLY").split(","):
				picks[t + "/" + m] = m
		elif not picks.has(t):
			picks[t] = m
	var x := -1800.0
	var ok_n := 0
	for t in picks:
		var m: String = picks[t]
		if await _one(m, t, x):
			ok_n += 1
		x += 40.0
	print("  entered %d of %d classes" % [ok_n, picks.size()])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _one(m: String, t: String, x: float) -> bool:
	var car := GtaVehicle.new()
	root.add_child(car)
	if not car.spawn(m):
		check(false, "%s loads" % m)
		car.queue_free()
		return false
	car.global_position = Vector3(x, 1.0, 0.0)
	car.handbrake = true
	var traffic := x > -1700.0 and car.kind == "car" and not car.is_bike   # a "traffic" car from the second class on
	var ctl := Controller.new()
	for i in 150:
		await physics_frame
	if traffic:
		car.controller = ctl
		car.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
		car.freeze = true
		car.set_physics_process(false)
	var rig := CharacterBody3D.new()
	rig.set_script(load("res://scripts/tests/_rig_stub.gd"))
	# the player's capsule (scripts/player/player.gd: 0.3 m x 1.8 m, feet at the origin)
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
	# a floor guard whose last good spot is far away (where the player got in: the 10-19 headset run)
	var wst := GDScript.new()
	wst.source_code = "extends Node\nvar guard_paused := false\nvar _last_good := Vector3(9999, 0, 9999)\n"
	wst.reload()
	var world := Node.new()
	world.set_script(wst)
	root.add_child(world)
	d.world = world
	root.add_child(d)
	# 0.5 m out from the hull, level with the driver's seat, both sides
	var seat := "seat_dside_f" if car.model.bone_index("seat_dside_f") >= 0 else "seat_f"
	var sp := car.model.bone_position(seat)
	var found := []
	for side in [-1.0, 1.0]:
		var hx: float = car.hull_min.x if side < 0.0 else car.hull_max.x
		# beside the hull, or 1.4 m from the seat where wings / rotors stick out
		var px: float = hx + side * 0.5
		px = maxf(px, sp.x - 1.4) if side < 0.0 else minf(px, sp.x + 1.4)
		var at := car.global_transform * Vector3(px, 0.0, sp.z)
		at.y = car.global_position.y + car.hull_min.y
		rig.global_position = Vector3(at.x, 0.0, at.z)
		found.append(d.nearest_enterable() == car)
	check(found[0], "%s (%s): found from the driver's side" % [m, t])
	check(found[1], "%s (%s): found from the passenger side" % [m, t])
	# the seat's sitting clip arrives from the loader threads, without parsing the whole clip index (entry cost);
	# (the rig steps away meanwhile: its capsule 1.4 m from the seat touches a wide hull)
	rig.global_position += Vector3(0, 0, 12)
	for i in 240:
		if d._seat_wait.is_empty():
			break
		await process_frame
	check(ClipDicts._anims.get("veh@std@ds@base/sit") != null and not ClipDicts._loaded,
		"%s: the sitting clips warmed off the main thread (index parsed: %s)" % [m, ClipDicts._loaded])
	var te := Time.get_ticks_usec()
	await d.enter_vehicle(car, true)
	print("  %s: enter_vehicle %.1f ms" % [m, (Time.get_ticks_usec() - te) / 1000.0])
	await process_frame
	await physics_frame
	await process_frame
	var eye := car.driver_eye().origin
	var dev := cam.global_position.distance_to(eye)
	check(d.current == car and dev < 0.05, "%s: seated, head on the driver's eye (%.3f m)" % [m, dev])
	if traffic:
		check(ctl.took.has(car), "%s: the traffic controller let go (player_took)" % m)
		check(not car.freeze, "%s: a frozen traffic car gets physics" % m)
	await d.exit_vehicle(true)
	var lo := car.global_transform.affine_inverse() * rig.global_position
	var out := Vector2(lo.x, lo.z).distance_to(Vector2(sp.x, sp.z))
	var free := _rig_free(rig, car)
	# (vehicles round 10-26: the side the layout's own get_out clip ends on: the buses' driver gets out through the
	# front door on the right)
	var side_x := -1.0
	if not VehicleDriver.ee_plan(car).is_empty():
		var go_end := (VehicleDriver.ee_anchor(car) * VehicleDriver._mv(VehicleDriver.ee_clip_v(car, "get_out"), 1e6)).origin
		side_x = signf(go_end.x - sp.x) if absf(go_end.x - sp.x) > 0.3 else -1.0
	var on_side := (lo.x - sp.x) * side_x > 0.3
	check(d.current == null and on_side and out < 3.0 and free,   # (3 m: the bus's front door is 2.6 m from its seat)
		"%s: out on the driver's side, clear of the hull (%.2f m from the seat, x %.2f, free %s)" % [m, out, lo.x, free])
	check((world.get("_last_good") as Vector3).distance_to(rig.global_position) < 0.01, "%s: the floor guard's last good spot is the exit spot" % m)
	print("  %s %s: found %s, eye %.3f m, exit %.2f m%s" % [m, t, found, dev, out, ", traffic hand-over %s" % ctl.took.has(car) if traffic else ""])
	var good: bool = found[0] and found[1] and dev < 0.05
	if car.kind == "car" and not car.is_bike:
		# overturned on its side (the 10-19 kerb flip): out clear of the body, beside it, on the floor
		# (Jolt round 2) held STATIC: under Jolt a frozen KINEMATIC body's new transform is only the target of the next
		# step's move, and a traffic car (KINEMATIC, TrafficPopulation._set_kinematic) stood upright again after one step
		car.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
		car.freeze = true
		car.global_transform = Transform3D(Basis(Vector3.BACK, PI * 0.5), car.global_position + Vector3.UP * 0.3)
		await physics_frame
		await d.enter_vehicle(car, true)
		await physics_frame
		await d.exit_vehicle(true)
		var free2 := _rig_free(rig, car)
		var gap := Vector2(rig.global_position.x, rig.global_position.z).distance_to(Vector2(car.global_position.x, car.global_position.z))
		check(free2 and gap < maxf(4.0, (car.hull_max - car.hull_min).length() * 0.5 + 1.0), "%s: out of the overturned car, rig clear (%s, %.2f m from it, y %.2f)" % [m, free2, gap, rig.global_position.y])
		car.freeze = false
	d.queue_free()
	world.queue_free()
	rig.queue_free()
	car.queue_free()
	await physics_frame
	return good

## The rig's capsule touches nothing where it stands.
func _rig_free(rig: CharacterBody3D, car: GtaVehicle) -> bool:
	var cs: CollisionShape3D = null
	for ch in rig.get_children():
		if ch is CollisionShape3D:
			cs = ch
	var sq := PhysicsShapeQueryParameters3D.new()
	sq.shape = cs.shape
	sq.transform = rig.global_transform * cs.transform
	sq.transform.origin.y += 0.04
	# (aircraft: their convex hull spans the rotor disc / wings over the door: VehicleDriver._capsule_free)
	sq.exclude = [rig.get_rid(), car.get_rid()] if car.kind in ["heli", "plane"] else [rig.get_rid()]
	return rig.get_world_3d().direct_space_state.intersect_shape(sq, 1).is_empty()
