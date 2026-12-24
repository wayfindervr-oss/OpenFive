extends SceneTree
## Vehicles round 10-26 (headless): fragment parts break off (GtaVehicle PART_BONES, GtaVehicleModel.detach_part).
##  * a frontal hit springs the bonnet; driven at speed it swings open and tears off: a free body with the
##    fragment child's mass and the bonnet's own geometry (materials on every surface), gone from the car;
##  * repeated side hits take a door's health to nothing: the door comes off;
##  * the part meshes of every car in QC_TEST_ONLY (default tailgater, mesa, buffalo2) build, with their cost.
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_parts.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _frames(n: int) -> void:
	for i in n:
		await physics_frame

func _init() -> void:
	await process_frame
	if not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var models := ["tailgater", "mesa", "buffalo2"]
	if OS.has_environment("QC_TEST_ONLY"):
		models = Array(OS.get_environment("QC_TEST_ONLY").split(","))
	var x := 0.0
	for m in models:
		await _one(m, x)
		x += 60.0
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _one(m: String, x: float) -> void:
	var car := GtaVehicle.new()
	root.add_child(car)
	if not car.spawn(m):
		check(false, "%s loads" % m)
		return
	car.global_position = Vector3(x, 1.0, 0.0)
	await _frames(90)
	for b in GtaVehicle.PART_BONES:
		if car.model.bone_index(b) < 0:
			continue
		var t0 := Time.get_ticks_usec()
		var pm := car.model.part_mesh(b)
		var ms := (Time.get_ticks_usec() - t0) / 1000.0
		var surf := (pm["mesh"] as ArrayMesh).get_surface_count() if not pm.is_empty() else 0
		print("  %s %s: %d surface(s), box %s, %.1f ms to build, mass %.1f kg" % [m, b, surf,
			(pm["aabb"] as AABB).size if not pm.is_empty() else Vector3.ZERO, ms, car.model.part_mass(b)])
		check(surf > 0, "%s: the %s has its own geometry" % [m, b])
	if car.model.bone_index("bonnet") >= 0:
		# a frontal hit (14 m/s of velocity change at the front bumper) springs the bonnet
		var front := Vector3(0.0, (car.hull_min.y + car.hull_max.y) * 0.5, car.hull_min.z)
		car._impact(front, Vector3(0, 0, 1), 14.0)
		check(car._ajar.has("bonnet"), "%s: a 14 m/s frontal hit springs the bonnet" % m)
		# then driven at 26 m/s: the sprung bonnet tears off
		car.linear_velocity = -car.global_basis.z * 26.0
		for i in 72 * 2:
			car.throttle = 1.0
			await physics_frame
			if car.parts_off.has("bonnet"):
				break
		check(car.parts_off.has("bonnet"), "%s: the sprung bonnet tears off at speed" % m)
		var rb: RigidBody3D = car.loose_parts[0] if not car.loose_parts.is_empty() else null
		check(rb != null, "%s: the bonnet is a free body in the world" % m)
		if rb != null:
			var mi := rb.find_children("*", "MeshInstance3D", false, false)
			var ok := not mi.is_empty()
			for s in (mi[0] as MeshInstance3D).mesh.get_surface_count() if ok else 0:
				ok = ok and (mi[0] as MeshInstance3D).get_surface_override_material(s) != null
			check(ok, "%s: every surface of the loose bonnet has the car's material" % m)
			check(absf(rb.mass - car.model.part_mass("bonnet")) < 0.01, "%s: the loose bonnet weighs its fragment mass (%.1f kg)" % [m, rb.mass])
		car.throttle = 0.0
	if car.model.bone_index("door_dside_f") >= 0:
		car.linear_velocity = Vector3.ZERO
		var side := car.model.bone_position("door_dside_f") + Vector3(-0.2, 0.0, 0.5)
		var n := 0
		while not car.parts_off.has("door_dside_f") and n < 12:
			car._hits.clear()
			car._impact(side, Vector3(1, 0, 0), 22.0)
			n += 1
			await _frames(2)
		check(car.parts_off.has("door_dside_f"), "%s: the driver's door comes off after %d hard side hits" % [m, n])
	car.queue_free()
	await process_frame
