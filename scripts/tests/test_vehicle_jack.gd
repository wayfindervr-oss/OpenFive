extends SceneTree
## Taking a traffic car with its driver in it (the 10-18 headset playtest: the player sat
## on top of the AI driver, who kept driving; no steering, throttle or brake). The Legion
## Square traffic runs around a fixed camera; the population is then rebuilt once
## (Population._use_area, as the island tiles do past TILE_MAX: the next TrafficPopulation
## adopts the built cars, the case that left them with a freed controller); a stand-in rig
## gets in at a driven car's driver door and the test asserts:
##   * the traffic let go: the car is out of the agents, its controller cleared, no AI input
##     (the player's throttle / steer stay as set across traffic updates), never pooled;
##   * the driver ped is off the seat (not the car's child), jacked out with the game's clip
##     (jack_base_victim, when exported), clear of the seat, then walking away;
##   * the player's inputs drive the car: throttle accelerates it, steer turns the wheels,
##     brake slows it.
## Skips without gamedata/population.
## Run: Godot --headless --path . --fixed-fps 72 --script res://scripts/tests/test_vehicle_jack.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	if not FileAccess.file_exists("res://gamedata/population/population.json") or not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (gamedata/population not exported)")
		quit(0)
		return
	var cam := Camera3D.new()
	root.add_child(cam)
	await process_frame
	cam.global_position = PopData.gta(195.0, -934.0, 31.0)
	cam.current = true
	var pop := Population.new()
	pop.camera = cam
	pop.hour_override = 14.0
	pop._forced_area = "legion"
	pop.create_lamps = false
	root.add_child(pop)
	await process_frame
	check(pop.load_area("legion"), "legion area loads")
	var ag: Variant = await _driven_car(pop, cam, 72 * 90)
	check(ag != null, "a traffic car with its driver near the camera (first population)")
	# the population rebuilt: the next traffic adopts the built cars
	var old_traffic := pop.traffic
	var d2 := PopData.new()
	d2.load_area("legion")
	pop._use_area("legion", d2)
	await process_frame
	await process_frame
	check(not is_instance_valid(old_traffic), "the first TrafficPopulation is freed by the rebuild")
	# perf round 10: an island-tile reset (area "tiles" -> "tiles") keeps the managers and every built car
	var keep_traffic := pop.traffic
	var keep_peds := pop.peds
	var cars_before := MemStats.pooled_count(keep_traffic._pool) + keep_traffic.agents.size() + keep_traffic.parked_cars.size()
	var d3 := PopData.new()
	d3.load_area("legion")
	pop.area = "tiles"
	pop._use_area("tiles", d3)
	check(pop.traffic == keep_traffic and pop.peds == keep_peds, "a tile reset keeps the Traffic / Peds managers")
	check(keep_traffic.agents.is_empty() and keep_peds.peds.is_empty() and pop.data == d3 and keep_traffic.data == d3 and keep_peds.data == d3,
		"... every car and ped back in its pool, the new data in")
	check(MemStats.pooled_count(keep_traffic._pool) == cars_before, "... no car lost or rebuilt (%d)" % cars_before)
	pop.area = "legion"   # (the forced area: no reload of the named area mid-test)
	await process_frame
	ag = await _driven_car(pop, cam, 72 * 90)
	check(ag != null, "a traffic car with its driver after the rebuild")
	if ag == null:
		_end()
		return
	var traffic := pop.traffic
	var car: GtaVehicle = ag.car
	var ped: AmbientPed = ag.driver
	check(car.controller == traffic, "an adopted car's controller is the new traffic (was the freed one)")
	check(VehicleDriver.controller_of(car) == traffic, "VehicleDriver finds the traffic to hand the car over")
	# a floor under the car: there is no world here, and the taken car gets full physics
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(600, 1, 600)
	cs.shape = box
	floor_body.add_child(cs)
	root.add_child(floor_body)
	floor_body.global_position = Vector3(car.global_position.x, car.global_position.y - ag.ride_h - 0.5, car.global_position.z)
	var v_before: float = ag.v if not ag.physics else car.speed
	# the stand-in rig at the driver door
	var rig := CharacterBody3D.new()
	rig.set_script(load("res://scripts/tests/_rig_stub.gd"))
	var head := Camera3D.new()
	head.position.y = 1.65
	rig.add_child(head)
	rig.set_meta("head", head)
	root.add_child(rig)
	rig.global_position = car.driver_door_point()
	var d := VehicleDriver.new()
	d.player = rig
	root.add_child(d)
	await process_frame
	check(d.nearest_enterable() == car, "the driven car is found from its driver door")
	var seat_bone := "seat_dside_f" if car.model.bone_index("seat_dside_f") >= 0 else "seat_f"
	await d.enter_vehicle(car, true)
	print("  took %s at %.1f m/s, driver %s" % [car.model_name, v_before, ped.model])
	check(d.current == car and car.rider, "the player is seated")
	check(not traffic.agents.any(func(a): return a.car == car), "the car is out of the traffic agents")
	check(not traffic.parked_cars.any(func(a): return a.car == car), "... and out of the parked cars")
	check(car.controller == null and traffic.taken.has(car), "its controller cleared, listed as taken")
	check(not (traffic._pool.get(ag.model, []) as Array).has(car), "never back in the pool")
	check(car.get_parent() == pop, "moved up to the Population (a rebuilt traffic node does not free it)")
	check(ag.driver == null, "the agent has no driver")
	check(is_instance_valid(ped) and ped.get_parent() != car, "the driver ped is off the car (not its child)")
	var clip_ok := ResourceLoader.exists("res://gamedata/anims/veh@std@ds@enter_exit/jack_base_victim.tres")
	if clip_ok and not car.is_bike:
		check(ped.player.current_animation == "jack/victim", "the driver plays the game's jack_base_victim clip")
	check(absf(car.speed - v_before) < 2.5, "the car keeps its speed into the hand-over (%.1f -> %.1f m/s)" % [v_before, car.speed])
	# a second (just in case the hand-over did not hold) of frames with traffic updates
	for i in 72:
		await physics_frame
	var seat_w := car.global_transform * car.model.bone_position(seat_bone)
	var ped_off := Vector2(ped.global_position.x - seat_w.x, ped.global_position.z - seat_w.z).length()
	check(ped_off > 0.5, "the driver is out of the seat (%.2f m from it)" % ped_off)
	check(not traffic.agents.any(func(a): return a.car == car), "no reacquire: the car is still not traffic")
	# the player drives: throttle
	Input.action_press("move_forward")
	var t := 0
	while t < 72 * 3:
		await physics_frame
		t += 1
	check(is_equal_approx(car.throttle, 1.0), "the player's throttle holds (no AI input: %.2f)" % car.throttle)
	var v_thr := car.speed
	check(v_thr > 3.0, "throttle drives the car (%.1f m/s)" % v_thr)
	Input.action_release("move_forward")
	# steer
	Input.action_press("move_left")
	for i in 30:
		await physics_frame
	check(car.steer < -0.9 and car.steer_angle < -0.05, "steer turns the front wheels (steer %.2f, angle %.3f rad)" % [car.steer, car.steer_angle])
	Input.action_release("move_left")
	# brake
	Input.action_press("move_back")
	for i in 72:
		await physics_frame
	check(car.speed < v_thr - 2.0 or car.speed < 1.0, "brake slows it (%.1f -> %.1f m/s)" % [v_thr, car.speed])
	Input.action_release("move_back")
	# the jacked driver walks away from the car
	for i in 72 * 4:
		await process_frame
	check(is_instance_valid(ped) and ped.state in [AmbientPed.AWAY, AmbientPed.WANDER], "the jacked driver walks away (state %d)" % (ped.state if is_instance_valid(ped) else -1))
	await d.exit_vehicle(true)
	check(d.current == null and not car.rider, "out again")
	pop.queue_free()
	await process_frame
	await process_frame
	_end()

## An agent with its driver within 30 m of the camera (riding above a car), after up to `frames` frames.
func _driven_car(pop: Population, cam: Camera3D, frames: int):
	for f in frames:
		await process_frame
		if pop.traffic == null:
			continue
		# the camera rides above a car (drivers are seated within DRIVER_RANGE of it)
		var follow = null
		for a in pop.traffic.agents:
			if not a.car.is_bike and not a.parked:
				follow = a
				break
		if follow != null:
			cam.global_position = follow.car.global_position + Vector3(0, 4, 6)
		for a in pop.traffic.agents:
			if a.driver != null and a.car.global_position.distance_to(cam.global_position) < 30.0 and not a.car.is_bike:
				return a
	return null

func _end() -> void:
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
