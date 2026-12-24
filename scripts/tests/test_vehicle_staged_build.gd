extends SceneTree
## Vehicle build round (10-26): the staged build. A vehicle built step by step over frames (GtaVehicle.spawn_begin /
## spawn_step: what the traffic pool does in play) is the same vehicle spawn() builds in one go (nodes, meshes and
## their materials, wheels, body, handling); and the traffic's staged car (TrafficPopulation._stage_begin /
## _stage_step) stays hidden, frozen and out of the pool until its last step, then joins the pool dormant. A model
## dropped mid-build frees its half-built car; a pool handed over mid-build finishes it first.
## Needs gamedata/vehicles (skipped when not exported).
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_staged_build.gd

var fails := 0
var _auto := RegEx.create_from_string("@(\\w+)@\\d+")

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	# (synthetic: the step contract without game files)
	var v := GtaVehicle.new()
	check(v.spawn_step() == GtaVehicle.STEP_FAILED, "spawn_step before spawn_begin: failed, not done")
	v.free()
	var models := ["tailgater", "akuma", "mule"].filter(func(m): return GtaVehicleModel.exists(m))
	if models.is_empty():
		print("skip  (gamedata/vehicles not exported)")
		quit(1 if fails else 0)
		return
	await process_frame
	for m in models:
		await _same_vehicle(m)
	await _traffic_stage(models[0])
	GtaVehicle.wait_log_tasks()
	check(GtaVehicle._log_tasks.is_empty(), "summary print tasks all waited for")
	print("%d failures" % fails)
	quit(1 if fails else 0)

## Every node's path, class and visibility, every mesh's surface materials (shader, and the parameters that are not
## drawn at random per car: the plate text / style and the dirt are), the body and suspension values.
func _signature(car: GtaVehicle) -> Dictionary:
	var nodes := PackedStringArray()
	var mats := PackedStringArray()
	for n in car.find_children("*", "", true, false):
		# (auto-named nodes carry a running number: "@Node3D@123")
		var line := "%s:%s" % [_auto.sub(str(car.get_path_to(n)), "@$1@", true), n.get_class()]
		if n is Node3D:
			line += ":%s" % (n as Node3D).visible
		nodes.append(line)
		if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
			var mi := n as MeshInstance3D
			for s in mi.mesh.get_surface_count():
				var mat := mi.get_surface_override_material(s)
				var sh: Shader = (mat as ShaderMaterial).shader if mat is ShaderMaterial else null
				mats.append("%s/%d:%s:%s" % [car.get_path_to(n), s, mat.resource_name if mat else "-",
					sh.get_instance_id() if sh else 0])
		if n is MultiMeshInstance3D:
			var mmi := n as MultiMeshInstance3D
			mats.append("%s:mm%d:%s" % [car.get_path_to(n), mmi.multimesh.instance_count,
				mmi.material_override.resource_name if mmi.material_override else "-"])
	var wh := PackedStringArray()
	for w in car.wheels:
		wh.append("%s %s %.4f %.2f %.4f %.4f" % [w["bone"], w["pos"], w["radius"], w["k"], w["rest"], w["zero"]])
	var hull := car.get_node_or_null("Hull") as CollisionShape3D
	return {"nodes": nodes, "mats": mats, "wheels": wh, "mass": car.mass, "inertia": car.inertia,
		"com": car.center_of_mass, "hull": hull.shape.get_instance_id() if hull else 0, "kind": car.kind,
		"bike": car.is_bike, "group": car.is_in_group(GtaVehicle.GROUP), "ready": car._ready_physics,
		"body_lods": car.model.body.keys(), "materials": car.model.materials.keys(), "lod": car.model.lod,
		"wheel_mm": car.model.wheel_mm.keys(), "extras": car.model.extras_on, "hull_min": car.hull_min,
		"hull_max": car.hull_max, "under": car.under_shadow != null}

func _same_vehicle(m: String) -> void:
	var a := GtaVehicle.new()
	root.add_child(a)
	check(a.spawn(m), "%s: spawn() in one go" % m)
	var b := GtaVehicle.new()
	root.add_child(b)
	b.spawn_begin(m)
	var steps := 0
	var r := GtaVehicle.STEP_MORE
	var ready_at := -1
	b.log_async = true
	while r == GtaVehicle.STEP_MORE:
		r = b.spawn_step()
		steps += 1
		if b._ready_physics and ready_at < 0:
			ready_at = steps
		await process_frame
	check(r == GtaVehicle.STEP_DONE, "%s: staged build done in %d steps (one a frame)" % [m, steps])
	check(steps >= 8, "%s: the build spread over >= 8 steps (%d)" % [m, steps])
	check(ready_at == steps - 1, "%s: physics ready only with the last build step before the summary line (%d of %d)" % [m, ready_at, steps])
	check(GtaVehicle._log_tasks.size() <= 3, "%s: the summary line printed by a worker task, finished tasks waited for (%d pending)" % [m,
		GtaVehicle._log_tasks.size()])
	check(b.spawn_step() == GtaVehicle.STEP_DONE and b.spawn_steps_left() == 0, "%s: done stays done" % m)
	await process_frame   # (the deferred exhaust attach of both)
	var sa := _signature(a)
	var sb := _signature(b)
	for k in sa:
		check(str(sa[k]) == str(sb[k]), "%s: staged == spawn(): %s%s" % [m, k,
			"" if str(sa[k]) == str(sb[k]) else " (%s vs %s)" % [str(sa[k]).left(300), str(sb[k]).left(300)]])
	check((sa["nodes"] as PackedStringArray).size() > 10, "%s: %d nodes compared, %d surfaces" % [m,
		(sa["nodes"] as PackedStringArray).size(), (sa["mats"] as PackedStringArray).size()])
	a.queue_free()
	b.queue_free()
	await process_frame

func _traffic_stage(m: String) -> void:
	var tr := TrafficPopulation.new()
	root.add_child(tr)
	tr._stage_begin(m, {}, Time.get_ticks_usec())
	var car: GtaVehicle = tr._stage
	check(car != null and car.get_parent() == tr, "traffic: the staged car is in the tree (built in place)")
	var frames := 1
	var hidden_all := true
	var out_of_pool := true
	while tr._stage != null:
		hidden_all = hidden_all and not car.visible and car.process_mode == Node.PROCESS_MODE_DISABLED and car.freeze \
			and car.global_position.y < -900.0
		out_of_pool = out_of_pool and not (tr._pool.get(m, []) as Array).has(car)
		await process_frame
		tr._stage_step(false)
		frames += 1
		if frames > 200:
			break
	check(tr._stage == null, "traffic: staged car done over %d frames" % frames)
	check(frames >= 2, "traffic: more than one frame")
	check(hidden_all, "traffic: hidden, no process, frozen, under the map while building")
	check(out_of_pool, "traffic: not in the pool while building")
	check((tr._pool.get(m, []) as Array).has(car), "traffic: in the pool once built")
	check(not car.visible and car.process_mode == Node.PROCESS_MODE_DISABLED and car.controller == tr,
		"traffic: pooled dormant, controller the traffic")
	check(car._ready_physics and car.model != null and car.hd != null and car.is_in_group(GtaVehicle.GROUP), "traffic: built whole")
	var row: Array = TrafficPopulation.build_hist.back() if not TrafficPopulation.build_hist.is_empty() else []
	check(row.size() >= 7 and int(row[6]) == frames, "traffic: build_hist row [.., worst frame ms, frames] (%s)" % [row.slice(5)])
	# a model dropped mid-build: the half-built car is freed (piecewise), nothing joins the pool
	tr._stage_begin(m, {}, Time.get_ticks_usec())
	var c2: GtaVehicle = tr._stage
	check(car.log_async and c2.log_async, "traffic: the summary line off the main thread")
	tr._drop_model(m)
	check(tr._stage == null and tr._free_cars.has(c2) and not tr._pool.has(m), "traffic: dropped model's car freed, not pooled")
	for i in 400:
		if tr._free_cars.is_empty():
			break
		tr._free_step()
	check(not is_instance_valid(c2), "traffic: the half-built car freed")
	# a pool handed over mid-build: the car finished first and handed over too
	tr._pool[m] = []
	tr._stage_begin(m, {}, Time.get_ticks_usec())
	var c3: GtaVehicle = tr._stage
	var out := tr.hand_over_pool()
	check(tr._stage == null and (out.get(m, []) as Array).has(c3) and c3._ready_physics, "traffic: handed over mid-build: finished and handed over")
	for mm in out:
		for c in out[mm]:
			(c as Node).queue_free()
	tr.queue_free()
	await process_frame
