extends SceneTree
## Vehicle mods (shops round 10-27; scripts/shops/vehicle_mods.gd, natives_vehicle_mods.gd).
## Synthetic part: a kit doc (the converter's layout) answers the counts, parts, labels and stat levels the natives
## give. Install part (skips without gamedata/vehicles/sentinel2/mods.json): sentinel2 spawned, a spoiler, the hood and
## the rear bumper fitted (their part nodes under the skeleton, the kit's turnOffBones hidden), engine 4 / brakes 3 /
## gearbox 3 / suspension 4 / armour 5 changing the handling, then everything removed (the stock car back).
## Run: Godot --headless --path . --script res://scripts/shops/tests/test_vehicle_mods.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		fails += 1

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	# -- synthetic: the doc's queries
	VehicleMods._docs["qc_car"] = {"kits": [{"name": "qc_kit", "id": 7, "mods": {
		"0": [{"model": "qc_wing_1", "label": "MNU_WING1", "bone": "boot", "turn_off": [], "linked": [], "glb": ""},
			{"model": "qc_wing_2", "label": "MNU_WING2", "bone": "boot", "turn_off": [], "linked": [], "glb": ""}],
		"7": [{"model": "qc_hood", "label": "MNU_BONC", "bone": "bonnet", "turn_off": ["bonnet"], "linked": [], "glb": ""}]},
		"stats": {"11": [{"vmt": "VMT_ENGINE", "modifier": 25}, {"vmt": "VMT_ENGINE", "modifier": 50}]}}]}
	check(VehicleMods.kit_count("qc_car") == 1, "synthetic: one kit")
	check(VehicleMods.count("qc_car", 0, 0) == 2 and VehicleMods.count("qc_car", 0, 7) == 1, "synthetic: parts per slot (spoilers 2, bonnet 1)")
	check(VehicleMods.count("qc_car", 0, 11) == 2, "synthetic: stat levels (engine 2)")
	check(VehicleMods.count("qc_car", 0, 3) == 0, "synthetic: an empty slot counts 0")
	check(VehicleMods.label("qc_car", 0, 0, 1) == "MNU_WING2", "synthetic: GET_MOD_TEXT_LABEL's label")
	check(VehicleMods.label("qc_car", 0, 11, 0) == "", "synthetic: stat mods have no part label")
	check(int(VehicleMods.stat("qc_car", 0, 11, 1).get("modifier", 0)) == 50, "synthetic: the level's modifier")
	# -- the install's sentinel2
	if not FileAccess.file_exists("res://gamedata/vehicles/sentinel2/mods.json") or not GtaVehicleModel.exists("sentinel2"):
		print("skip  install part (no sentinel2 mods export)")
		quit(1 if fails > 0 else 0)
		return
	var car := GtaVehicle.new()
	root.add_child(car)
	check(car.spawn("sentinel2"), "sentinel2 spawned")
	car.wait_for_ground = false
	car.freeze = true
	var d0 := car.hd.drive_accel
	var b0 := car.hd.brake_accel
	var r0 := car.hd.raise
	var dm0 := car.hd.f("fCollisionDamageMult", 1.0)
	var w0: Vector3 = car.wheels[0]["pos"]
	var parts_before := car.model.skeleton.get_child_count()
	VehicleMods.apply(car, 0, {0: 0, 7: 0, 2: 0, 11: 3, 12: 2, 13: 2, 15: 3, 16: 4})
	var st := VehicleMods.state_of(car)
	check((st["nodes"] as Array).size() >= 3, "parts fitted: %d nodes (spoiler, hood, rear bumper)" % (st["nodes"] as Array).size())
	var meshes := 0
	for n in st["nodes"]:
		meshes += (n as Node).find_children("*", "MeshInstance3D", true, false).size()
	check(meshes >= 3, "the parts have meshes (%d)" % meshes)
	var painted := true
	for n in st["nodes"]:
		for mi in (n as Node).find_children("*", "MeshInstance3D", true, false):
			for s in (mi as MeshInstance3D).mesh.get_surface_count():
				painted = painted and (mi as MeshInstance3D).get_surface_override_material(s) is ShaderMaterial
	check(painted, "every part surface has the vehicle's own material (VehicleMaterials)")
	print("     hidden stock bones: %s" % str(st["hidden"]))
	check(absf(car.hd.drive_accel - d0 * (1.0 + VehicleMods.ENGINE_K)) < 1e-4, "engine 4 (modifier 100): drive %.3f -> %.3f" % [d0, car.hd.drive_accel])
	check(car.hd.brake_accel > b0, "brakes 3: brake %.2f -> %.2f" % [b0, car.hd.brake_accel])
	check(absf(car.hd.raise - (r0 - 0.15)) < 1e-4 and absf(((car.wheels[0]["pos"] as Vector3) - w0).y - 0.15) < 1e-4, "suspension 4 (15 cm): raise %.3f -> %.3f, the wheels' mounts 15 cm up" % [r0, car.hd.raise])
	check(absf(car.hd.f("fCollisionDamageMult", 1.0) - dm0 * (1.0 - VehicleMods.ARMOUR_K)) < 1e-4, "armour 100%%: collision damage x%.2f" % (car.hd.f("fCollisionDamageMult", 1.0) / dm0))
	# the same level again does not compound
	VehicleMods.apply(car, 0, {11: 3})
	check(absf(car.hd.drive_accel - d0 * (1.0 + VehicleMods.ENGINE_K)) < 1e-4 and absf(car.hd.raise - r0) < 1e-4, "re-applied: from the stock values (no compounding), suspension back")
	VehicleMods.apply(car, 0, {})
	await process_frame
	check(absf(car.hd.drive_accel - d0) < 1e-4 and (st["nodes"] as Array).is_empty() and (st["hidden"] as Array).is_empty(), "all removed: the stock car back")
	# a second sentinel2 keeps the model's own values (the handling values are copied, not shared)
	var car2 := GtaVehicle.new()
	root.add_child(car2)
	car2.spawn("sentinel2")
	check(absf(car2.hd.f("fCollisionDamageMult", 1.0) - dm0) < 1e-6, "another sentinel2 is stock (no shared handling values)")
	VehicleMods.set_colours(car, 27, 0)
	check(int(car.model.colours.get("primary", {}).get("index", -1)) == 27, "SET_VEHICLE_COLOURS: primary palette 27 (%s)" % str(car.model.colours.get("primary", {}).get("name", "")))
	print("vehicle mods: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
