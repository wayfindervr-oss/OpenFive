extends SceneTree
## Headless checks of the headset round 11-02 fixes (FORMATS "Headset round 11-02"), synthetic (no game data):
##   * script peds stand on the ground (PedGround): a CREATE_PED / SET_ENTITY_COORDS at ground level is stood on the
##     floor, a root-level one stays; seated, frozen, scene and route peds are left alone; nothing under it: kept;
##   * the taxi fare's line-of-sight probe (0x120E577522852984) answers through GET_SHAPE_TEST_RESULT, and
##     IS_ENTRY_POINT_FOR_SEAT_CLEAR sees a wall at the door.
## Run: Godot --headless --path . --script res://scripts/script_vm/tests/test_headset_1102.gd

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const PedGround := preload("res://scripts/script_vm/ped_ground.gd")
const NativesPins := preload("res://scripts/script_vm/natives/natives_pins.gd")
const VehicleGround := preload("res://scripts/script_vm/vehicle_ground.gd")
const FIXTURES := "res://scripts/script_vm/tests/fixtures"

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _box(at: Vector3, size: Vector3) -> StaticBody3D:
	var b := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	cs.shape = box
	b.add_child(cs)
	b.position = at
	root.add_child(b)
	return b

func _run() -> void:
	await _ped_ground()
	await _taxi_natives()
	_ammu_store()
	await _vehicle_ground()
	print("[test_headset_1102] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(0 if fails == 0 else 1)

func _host() -> ScriptHost:
	var host := ScriptHost.new(false, FIXTURES)
	host.story_log = false
	host.read_input = false
	root.add_child(host)
	host.set_process(false)
	host.install_natives()
	return host

func _ped(host: ScriptHost, gta: Vector3) -> int:
	var p := ScriptPed.new()  # no model: no visuals, just the node the host places
	root.add_child(p)
	var h := host.register_entity(p, "ped", 0x1234)
	host.move_entity(h, NativesWorld.to_godot(gta.x, gta.y, gta.z))
	return h

func _ped_ground() -> void:
	# a pavement whose top is GTA z 30.0 around (100, 200); a kerb 0.15 m higher at x > 104
	_box(NativesWorld.to_godot(100.0, 200.0, 29.5), Vector3(8, 1, 8))
	_box(NativesWorld.to_godot(106.0, 200.0, 29.65), Vector3(4, 1, 8))
	var host := _host()
	await physics_frame
	await physics_frame
	var space := root.get_world_3d().direct_space_state
	var vm = host.vm
	var coords := func(h: int) -> Vector3:
		var g: Array = vm.natives["GET_ENTITY_COORDS"].call(vm, null, [h, 0])
		return Vector3(g[0], g[1], g[2])
	var fare := _ped(host, Vector3(100.0, 200.0, 30.0))      # Taxi_Procedural: the pickup point at pavement level
	var stood := _ped(host, Vector3(101.0, 200.0, 31.0))     # a root-level point (feet on the pavement)
	var kerb := _ped(host, Vector3(106.0, 201.0, 30.0))      # ground-level point 0.15 m under the kerb's top
	var air := _ped(host, Vector3(300.0, 200.0, 30.0))       # nothing under it (collision not streamed)
	var seated := _ped(host, Vector3(102.0, 199.0, 30.0))
	host.entity_state(seated)["vehicle"] = 999
	var frozen := _ped(host, Vector3(102.0, 201.0, 30.0))
	host.freeze_entity(frozen, true)
	var posed := _ped(host, Vector3(99.0, 199.0, 30.0))
	host.entity_state(posed)["anim"] = ["dict", "clip", 3]
	var before: Vector3 = coords.call(fare)
	check(absf(before.z - 30.0) < 0.01, "a ped created at the pavement's z has its root there (feet 1 m under) before the probe")
	PedGround.settle(host, 1.0 / 30.0, space)
	check(absf((coords.call(fare) as Vector3).z - 31.0) < 0.02, "the ground-level fare stands on the pavement: root %.2f (31.0)" % (coords.call(fare) as Vector3).z)
	check(absf((coords.call(stood) as Vector3).z - 31.0) < 0.02, "a root-level ped stays: %.2f" % (coords.call(stood) as Vector3).z)
	check(absf((coords.call(kerb) as Vector3).z - 31.15) < 0.02, "on the kerb: %.2f (31.15)" % (coords.call(kerb) as Vector3).z)
	check(absf((coords.call(air) as Vector3).z - 30.0) < 0.01, "no collision under it: keeps its height")
	check(absf((coords.call(seated) as Vector3).z - 30.0) < 0.01, "a seated ped is left to its seat")
	check(absf((coords.call(frozen) as Vector3).z - 30.0) < 0.01, "a frozen ped stays where it was put")
	check(absf((coords.call(posed) as Vector3).z - 30.0) < 0.01, "a ped in a synchronized scene is posed by the scene")
	# SET_ENTITY_COORDS to ground level later (the stranger peds' placement): stood again
	vm.natives["SET_ENTITY_COORDS"].call(vm, null, [stood, 103.0, 198.0, 30.0, 0, 0, 0, 0])
	PedGround.settle(host, 1.0 / 30.0, space)
	check(absf((coords.call(stood) as Vector3).z - 31.0) < 0.02, "SET_ENTITY_COORDS at ground level: stood on the floor (%.2f)" % (coords.call(stood) as Vector3).z)
	# collision streams in under the hovering ped: found on the next re-check
	_box(NativesWorld.to_godot(300.0, 200.0, 29.5), Vector3(8, 1, 8))
	await physics_frame
	await physics_frame
	PedGround.settle(host, 0.5, space)
	check(absf((coords.call(air) as Vector3).z - 30.0) < 0.01, "not re-probed before RECHECK_S")
	PedGround.settle(host, 0.6, space)
	check(absf((coords.call(air) as Vector3).z - 31.0) < 0.02, "the floor streamed in: stood on it at the re-check (%.2f)" % (coords.call(air) as Vector3).z)
	for h in [fare, stood, kerb, air, seated, frozen, posed]:
		host.delete_entity(h)
	host.free()

func _taxi_natives() -> void:
	var host := _host()
	var vm = host.vm
	_box(NativesWorld.to_godot(501.6, 500.0, 30.0), Vector3(1, 3, 4))  # a wall by the car's right side
	await physics_frame
	await physics_frame
	# the taxi's LOS probe hash is bound to a shape test (natives_pins INFERRED); the ray's answer is kept for the result
	check(NativesPins.INFERRED.get("0x120E577522852984", "") == "START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE", "the taxi's LOS probe hash is bound")
	var start: Callable = vm.natives["START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE"]
	var h1: int = start.call(vm, null, [490.0, 500.0, 31.0, 495.0, 500.0, 31.0, 511, 0, 7])
	check(h1 != 0 and host.shape_tests.has(h1) and not bool(host.shape_tests[h1]["hit"]), "the probe returns a handle; open ground: no hit")
	var h2: int = start.call(vm, null, [499.0, 500.0, 30.5, 505.0, 500.0, 30.5, 511, 0, 7])
	check(h2 != 0 and bool(host.shape_tests[h2]["hit"]), "through the wall: a hit")
	var car := Node3D.new()
	root.add_child(car)
	NativesWorld.set_gpos(car, NativesWorld.to_godot(500.0, 500.0, 29.5))
	var veh := host.register_entity(car, "vehicle", 0xC703DB5F)
	var ped := _ped(host, Vector3(497.0, 500.0, 31.0))
	var clear: Callable = vm.natives["IS_ENTRY_POINT_FOR_SEAT_CLEAR"]
	check(clear.call(vm, null, [ped, veh, 1, 0, 0]) == 1, "left rear door: clear")
	check(clear.call(vm, null, [ped, veh, 2, 0, 0]) == 0, "right rear door: a wall there")
	var other := _ped(host, Vector3(497.0, 501.0, 31.0))
	host.entity_state(other)["vehicle"] = veh
	host.entity_state(other)["seat"] = 1
	check(clear.call(vm, null, [ped, veh, 1, 0, 0]) == 0, "left rear: taken by another ped")
	host.delete_entity(other)
	host.delete_entity(ped)
	host.delete_entity(veh)
	host.free()

## Item 3 (needs the converted gamedata: skipped without it): the store test is the shop's rooms behind its portals,
## not the rotated room's axis-aligned box.
func _ammu_store() -> void:
	if not AmmuNation.exists() or ScriptHost.streamed_interiors().is_empty():
		print("skip Ammu-Nation store test (no gamedata)")
		return
	var at_door := NativesWorld.to_godot(-324.4, 6074.9, 30.4)       # the user's spot, 1.5 m out from Paleto's door
	var inside := NativesWorld.to_godot(-325.45, 6079.10, 31.0)      # v_gun2#6's room centre
	check(AmmuNation.store_at(at_door).is_empty(), "Paleto Ammu-Nation: no store in the street by the door")
	check(str(AmmuNation.store_at(inside).get("id", "")) == "v_gun2#6", "Paleto Ammu-Nation: inside the shop")
	check(not AmmuNation.store_at(Vector3(12.262, 30.7, 1100.376)).is_empty(), "Pillbox Ammu-Nation: its room centre is in the store")

## (traffic round 11-05 m) SET_VEHICLE_ON_GROUND_PROPERLY: the body on the ground under its four wheels (a 6 deg slope
## across it), a roof deck kept, FALSE with nothing under a wheel, the old no-op behind QC_OLD_VEH_GROUND.
func _vehicle_ground() -> void:
	var host := _host()
	var vm = host.vm
	var on_ground: Callable = vm.natives["SET_VEHICLE_ON_GROUND_PROPERLY"]
	var slope := _box(Vector3(0, -0.5, 0), Vector3(40, 1, 40))
	slope.rotation.z = deg_to_rad(6.0)   # (the ground rises to the left: the vehicle's right wheels lower)
	var deck := _box(Vector3(60, 9.5, 0), Vector3(8, 1, 12))   # a roof 10 m up
	await physics_frame
	await physics_frame
	var cars: Array[GtaVehicle] = []
	for at in [Vector3(0, 2.0, 0), Vector3(60, 10.6, 0), Vector3(200, 2.0, 0)]:
		var c := GtaVehicle.new()   # (not spawned: no model, no physics step; four wheels by hand)
		c.freeze = true
		for wx in [-0.8, 0.8]:
			for wz in [-1.3, 1.4]:
				c.wheels.append({"pos": Vector3(wx, -0.3, wz), "rest": 0.0, "radius": 0.35, "front": wz < 0.0})
		root.add_child(c)
		c.global_position = at
		cars.append(c)
	var hs: Array[int] = []
	for c in cars:
		hs.append(host.register_entity(c, "vehicle", 0x1))
	var car := cars[0]
	check(int(on_ground.call(vm, null, [hs[0], 5.0])) == 1, "vehicle ground: placed (TRUE)")
	var n := Vector3(-sin(deg_to_rad(6.0)), cos(deg_to_rad(6.0)), 0.0)
	check(car.global_basis.y.dot(n) > 0.9995, "vehicle ground: rolled onto the slope (up . normal %.5f)" % car.global_basis.y.dot(n))
	var worst := 0.0
	for w in car.wheels:
		var b: Vector3 = car.global_transform * (Vector3(w["pos"]) + Vector3(0, -0.35, 0))
		worst = maxf(worst, absf(b.y - tan(deg_to_rad(6.0)) * b.x))   # (the slope's top face through the origin)
	check(worst < 0.03, "vehicle ground: every wheel on the slope (worst %.3f m)" % worst)
	check(absf(car.global_rotation.y) < 0.01, "vehicle ground: heading kept")
	on_ground.call(vm, null, [hs[1], 5.0])
	check(absf(cars[1].global_position.y - (10.0 + 0.65 + VehicleGround.LIFT)) < 0.02, "vehicle ground: a roof deck kept (y %.2f)" % cars[1].global_position.y)
	check(int(on_ground.call(vm, null, [hs[2], 5.0])) == 0 and absf(cars[2].global_position.y - 2.0) < 0.001, "vehicle ground: nothing under a wheel -> FALSE, kept")
	VehicleGround.OLD_VEH_GROUND = true
	cars[2].global_position = Vector3(0, 3.0, 5.0)
	check(int(on_ground.call(vm, null, [hs[2], 5.0])) == 1 and absf(cars[2].global_position.y - 3.0) < 0.001, "vehicle ground: QC_OLD_VEH_GROUND keeps the old no-op")
	VehicleGround.OLD_VEH_GROUND = false
	for h in hs:
		host.delete_entity(h)
	slope.queue_free()
	deck.queue_free()
	host.free()
