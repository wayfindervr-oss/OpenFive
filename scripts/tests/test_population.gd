extends SceneTree
## Headless checks of the peds and traffic runtime.
##  * synthetic (no game files): traffic-light phase cycle (one phase green
##    at a time, amber between, all-red gap), ped crossing permission by axis,
##    scenario hour windows, lane geometry (right-hand offsets, one-way links);
##  * with gamedata/population (skipped when not exported): the Legion Square
##    area runs SIM_S simulated seconds around a fixed camera without a world
##    (kinematic traffic, wandering and scenario peds): cars spawn and move
##    along their lanes, stop at red lights, peds spawn, walk and use
##    scenarios, nothing leaves the network; CPU per frame is logged.
## Run: Godot --headless --path . --script res://scripts/tests/test_population.gd

const SIM_S := 60.0

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func synthetic_data() -> PopData:
	var d := PopData.new()
	# a + junction at the origin: four arms 40 m long, two-way single lanes
	var pts := [Vector3.ZERO, Vector3(0, 0, -40), Vector3(40, 0, 0), Vector3(0, 0, 40), Vector3(-40, 0, 0)]
	var nodes := []
	for p in pts:
		# GTA (x, y, z) = (p.x, -p.z, p.y); speed 1, flags: vehicle (32), junction for node 0
		nodes.append([p.x, -p.z, p.y, 1, 0, 32 | (1 if nodes.is_empty() else 0), 15, 0])
	var links := []
	for k in range(1, 5):
		links.append([0, k, 1, 1, 0.0, 0, 40])
		links.append([k, 0, 1, 1, 0.0, 0, 40])
	d._load_roads({"nodes": nodes, "links": links})
	d.node_special[1] = 15
	d.node_special[3] = 15
	d.node_special[2] = 15
	d.node_special[4] = 15
	d._load_lights([{"junction": 0, "stops": [1, 3, 2, 4], "phase": [0, 0, 1, 1], "props": []}])
	return d

func _init() -> void:
	var d := synthetic_data()
	check(d.lane_from.size() == 8, "8 lanes (4 arms x 2 directions)")
	# lane 0: 0 -> 1 (north, Godot -Z); right of travel is +X, half a lane
	var l0 := d.lanes_out[0][0] as int
	check(absf(d.lane_a[l0].x - PopData.LANE_WIDTH * 0.5) < 0.01, "two-way lane sits half a lane right of the centre line")
	var tl := TrafficLights.new().setup(d)
	var seen := {}
	var both_green := false
	for i in int(TrafficLights.CYCLE * 10):
		tl.time = i * 0.1 - 1000.0
		var a := tl.stop_state(1)
		var b := tl.stop_state(2)
		seen["%d%d" % [a, b]] = true
		if a == TrafficLights.GO and b == TrafficLights.GO:
			both_green = true
	check(not both_green, "the two phases are never green together")
	check(seen.has("02") and seen.has("20") and seen.has("12") and seen.has("21") and seen.has("22"), "green / amber / all-red states all occur (%s)" % str(seen.keys()))
	tl.time = 0.0
	var st0 := tl.phase_state(0, 0)
	var ns_cross := tl.peds_may_cross(0, Vector3(0, 0, 1))
	check(ns_cross == (st0 == TrafficLights.GO), "peds crossing parallel to phase 0 walk with phase 0")
	# lamps: a head on the north arm facing north (GTA +y; Godot -Z) serves the
	# north-south approaches (phase 0); a walk sign facing east crosses east-west
	d.lights[0]["lamps"] = [[0.0, 20.0, 5.0, 0.0, 1.0, 0.0, 0], [20.0, 0.0, 3.0, 1.0, 0.0, 0.0, 1]]
	var lamps := TrafficLamps.new()
	lamps.setup(d, tl)
	var lamp_ok := true
	var lamp_seen := {}
	for i in int(TrafficLights.CYCLE * 4):
		tl.time = i * 0.25
		lamps._refresh()
		var want: int = {TrafficLights.GO: 2, TrafficLights.AMBER_LIGHT: 1, TrafficLights.STOP: 0}[tl.phase_state(0, 0)]
		lamp_seen[lamps.lamp_state(0)] = true
		if lamps.lamp_state(0) != want or lamps.lamp_state(1) != (3 if tl.peds_may_cross(0, Vector3.RIGHT) else 4):
			lamp_ok = false
	check(lamp_ok and lamp_seen.size() == 3, "signal lamps follow their phase (red / amber / green), walk signs the crossing")
	lamps.free()
	tl.time = 0.0
	check(PopData.joaat("adder") == 0xB779A091, "joaat")
	check(PopData.hours_active(11, 15, 14.5) and not PopData.hours_active(11, 15, 15.0) and PopData.hours_active(20, 6, 3.0), "scenario hour windows")
	check(PopData.hours_active(0, 0, 9.0), "start == end: always")
	await _real_area()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _real_area() -> void:
	if not PopData.exists():
		print("skip real area: no gamedata/population")
		return
	await process_frame
	var cam := Camera3D.new()
	root.add_child(cam)
	await process_frame
	cam.global_position = PopData.gta(195.0, -934.0, 31.0)
	cam.current = true
	var pop := Population.new()
	pop.camera = cam
	pop.hour_override = 14.0
	root.add_child(pop)
	await process_frame
	check(pop.load_area("legion"), "legion area loads")
	var d := pop.data
	check(d.lane_from.size() > 1000 and d.walk_pos.size() > 1000 and d.lights.size() > 10, "lanes %d, walk nodes %d, lights %d" % [d.lane_from.size(), d.walk_pos.size(), d.lights.size()])
	check(not d.slot(14.0).is_empty() and int(d.slot(14.0)["max_peds"]) > 0, "PILLBOX 14:00 slot: %s peds" % str(d.slot(14.0).get("max_peds")))
	check(not d.ped_choices(d.slot(14.0)).is_empty(), "exported ped models in the slot's groups")
	var t := 0.0
	var dt := 1.0 / 72.0
	var max_cars := 0
	var max_peds := 0
	var moved := 0.0
	var red_stops := 0
	var red_runs := 0
	var nan := false
	var prev := {}
	var walked := 0.0
	var reasons := {}
	var wall0 := Time.get_ticks_usec()
	while t < SIM_S:
		pop.peds.update(dt)
		pop.lights.advance(dt)
		if pop.traffic:
			pop.traffic.update(dt)
		t += dt
		if pop.traffic:
			max_cars = maxi(max_cars, pop.traffic.agents.size())
			for ag in pop.traffic.agents:
				var p := ag.car.global_position
				if not p.is_finite():
					nan = true
				if prev.has(ag):
					moved += (p - prev[ag]).length()
				prev[ag] = p
				# at a red stop node: stopped (or past it)
				var sg: Dictionary = ag.segs[0]
				var en := int(sg["end_node"])
				if en >= 0 and pop.lights.stop_state(en) == TrafficLights.STOP:
					var left := (sg["b"] as Vector3).distance_to(p)
					if left < 3.0:
						if ag.v < 0.5:
							red_stops += 1
						elif left < 0.5 and ag.v > 3.0:
							red_runs += 1
							print("  red run: %s v=%.1f reason=%s vt=%.1f connector=%s physics=%s t=%.2f until_green=%.1f" % [ag.model, ag.v, ag.reason, ag.vt, sg["connector"], ag.physics, t, pop.lights.until_green(en)])
		max_peds = maxi(max_peds, pop.peds.peds.size())
		if pop.traffic:
			for ag in pop.traffic.agents:
				reasons[ag.reason] = int(reasons.get(ag.reason, 0)) + 1
		for p in pop.peds.peds:
			if p.state == AmbientPed.WANDER:
				walked += p.walk_speed * dt
	var wall := (Time.get_ticks_usec() - wall0) / 1e6
	var frames := int(SIM_S / dt)
	print("sim %.0f s in %.1f s wall: cars max %d, moved %.0f m, red stops %d (frames), runs %d; peds max %d %s; ped ai %.3f ms, anim %.3f ms, traffic %.3f ms per frame" % [
		SIM_S, wall, max_cars, moved, red_stops, red_runs, max_peds, str(pop.peds.counts()),
		pop.peds.ai_us / 1000.0 / frames, pop.peds.anim_us / 1000.0 / frames,
		(pop.traffic.ai_us / 1000.0 / frames) if pop.traffic else 0.0])
	print("car speed limits (car-frames): ", reasons)
	if pop.traffic and OS.get_environment("QC_POP_DEBUG") == "1":
		for ag in pop.traffic.agents:
			var sg: Dictionary = ag.segs[0]
			print("  car %s v=%.1f reason=%s segs=%d s=%.1f/%.1f end=%d outs=%d" % [ag.model, ag.v, ag.reason, ag.segs.size(), ag.s,
				pop.traffic._seg_len(sg), int(sg["end_node"]), (d.lanes_out[int(sg["end_node"])] as Array).size() if int(sg["end_node"]) >= 0 else -1])
	if pop.traffic:
		check(max_cars >= 8, "traffic spawned (%d cars)" % max_cars)
		check(moved > 1000.0, "cars drive (%.0f m in total)" % moved)
		check(red_stops > 0, "cars wait at red lights")
		check(red_runs == 0, "no car runs a red light at speed")
		var tc: Dictionary = pop.traffic.counts()
		var cgs := {}
		for k in pop.traffic._cg_state:
			cgs[str(pop.traffic._cg_state[k])] = int(cgs.get(str(pop.traffic._cg_state[k]), 0)) + 1
		var pools := {}
		for m in pop.traffic._pool:
			pools[m] = (pop.traffic._pool[m] as Array).size()
		print("generators: ", cgs, " pools left: ", pools)
		print("traffic counts: ", tc, ", models alive: ", pop.traffic.agents.map(func(a): return a.model))
		check(int(tc["parked"]) > 0, "parked cars on the car generators (%d of %d generators)" % [int(tc["parked"]), d.parked.size()])
		# lane changes need a slow car ahead on a multi-lane link: 0-3 per minute here (informational)
		print("lane changes in %d s: %d" % [int(SIM_S), int(tc["lane_changes"])])
		check(pop.lamps != null and pop.lamps.lamp_count() > 100, "traffic-light lamps (%d)" % (pop.lamps.lamp_count() if pop.lamps else 0))
		# the world's lamps without a population (main.gd --no-population): own area
		# data, and on the engine clock they agree with any other clocked TrafficLights
		var wl := WorldTrafficLamps.new()
		root.add_child(wl)
		wl._load("legion")
		var other := TrafficLights.new().setup(d)
		other.use_clock = true
		wl.lights.advance(0.0)
		other.advance(0.0)
		var agree := true
		for li in d.lights.size():
			if wl.lights.phase_state(li, 0) != other.phase_state(li, 0):
				agree = false
		check(wl.lamps != null and wl.lamps.lamp_count() == pop.lamps.lamp_count() and agree,
			"world lamps without the population (%d), in step with the clocked lights" % (wl.lamps.lamp_count() if wl.lamps else 0))
		wl.queue_free()
	check(not nan, "no non-finite car positions")
	check(max_peds >= 8, "peds spawned (%d)" % max_peds)
	check(walked > 50.0, "peds walk (%.0f m)" % walked)
	check(pop.peds.counts()["scenario"] > 0, "scenario peds at scenario points")
	var sc_types := {}
	var with_prop := 0
	for p in pop.peds.peds:
		if p.state == AmbientPed.SCENARIO and p.scenario_index >= 0:
			var ty: String = d.scenarios[p.scenario_index]["type"]
			sc_types[ty] = int(sc_types.get(ty, 0)) + 1
			if p.prop != null:
				with_prop += 1
	print("scenario peds: %s, %d with a hand prop" % [str(sc_types), with_prop])
	await _interactions(pop, dt)
	pop.queue_free()
	cam.queue_free()
	await process_frame

## The player standing in a car's lane stops it; walking into a ped shoves it.
func _interactions(pop: Population, dt: float) -> void:
	var fake := Node3D.new()
	root.add_child(fake)
	pop.peds.player_node = fake
	if pop.traffic:
		pop.traffic.player_node = fake
		var ag = null
		for a in pop.traffic.agents:
			if not a.physics and a.v > 4.0:
				ag = a
				break
		if ag != null:
			# the player 25 m ahead on the car's path; PHYS_NEAR is avoided by
			# keeping the test kinematic (no world collision here)
			var keep_near: float = pop.traffic.phys_near
			pop.traffic.phys_near = 0.0
			fake.global_position = pop.traffic._pos_at(ag, 25.0)
			var min_gap := INF
			for i in int(6.0 / dt):
				pop.traffic.update(dt)
				if ag.physics:
					break
				if i % 30 == 0 and OS.get_environment("QC_POP_DEBUG") == "1":
					var r2: Vector3 = fake.global_position - ag.car.global_position
					var fw: Vector3 = -ag.car.global_basis.z
					print("   t=%.1f f=%.1f lat=%.2f dy=%.2f v=%.1f reason=%s in_agents=%s" % [i * dt, r2.dot(fw), r2.dot(fw.cross(Vector3.UP)), r2.y, ag.v, ag.reason, ag in pop.traffic.agents])
				min_gap = minf(min_gap, ag.car.global_position.distance_to(fake.global_position))
			pop.traffic.phys_near = keep_near
			check(not ag.physics and ag.v < 0.5 and min_gap > 2.5, "a car stops for the player in its lane (gap %.1f m, v %.1f, reason %s, physics %s, near %.0f m)" % [
				min_gap, ag.v, ag.reason, ag.physics, keep_near])
	var ped: AmbientPed = null
	for p in pop.peds.peds:
		if p.state == AmbientPed.WANDER:
			ped = p
			break
	if ped:
		# the player jogs (3 m/s) head-on into the ped
		fake.global_position = ped.global_position - ped.global_basis.z * 3.0
		var shoved := false
		var away := false
		for i in int(6.0 / dt):
			if not shoved:
				fake.global_position += (ped.global_position - fake.global_position).normalized() * 3.0 * dt
			pop.peds.update(dt)
			shoved = shoved or ped.state == AmbientPed.SHOVED
			away = away or ped.state == AmbientPed.AWAY
		check(shoved, "walking into a ped shoves it (%s)" % ped.clip)
		check(away, "then it walks away from the player")
	fake.queue_free()
