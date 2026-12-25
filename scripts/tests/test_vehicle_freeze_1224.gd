extends SceneTree
## The 12-24 play session's vehicle freezes (FORMATS "Long sessions"), counted, not timed:
##  * a car that leaves the tree or is reparented while its parts are being cut on a worker does not wait for the cut
##    (synthetic body mesh); the cut is still collected, by the next one to ask, trim_idle or the quit;
##  * VehicleDriver starts the cut once the traffic has let go of the car;
##  * HAS_MODEL_LOADED of a vehicle waits for its template and parts (with a time limit), CREATE_VEHICLE never does and
##    never fails for it: without a poll, after the template was trimmed, twice in a tick.
## The last two need gamedata/vehicles (skipped without).
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_freeze_1224.gd
## (QC_OLD_PART_COLLECT=1 and QC_OLD_VEHICLE_MODEL=1 each fail; QC_TEST_ONLY=cut: the synthetic part)

const MODELS := ["bison", "peyote", "journey"]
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
	# (a --script run may skip the classes' static initialisers)
	if GtaVehicleModel._tpl_mutex == null:
		GtaVehicleModel._tpl_mutex = Mutex.new()
	if GtaVehicleModel._parts_mutex == null:
		GtaVehicleModel._parts_mutex = Mutex.new()
	if VehicleMaterials._cache_lock == null:
		VehicleMaterials._cache_lock = Mutex.new()
	if GtaVehicleModel.VehicleMerge._lock == null:
		GtaVehicleModel.VehicleMerge._lock = Mutex.new()
	if LoaderWatch._mtx == null:
		LoaderWatch._mtx = Mutex.new()
	GtaVehicleModel.OLD_PART_COLLECT = OS.get_environment("QC_OLD_PART_COLLECT") == "1"
	ScriptHost.OLD_VEHICLE_MODEL = OS.get_environment("QC_OLD_VEHICLE_MODEL") == "1"
	await process_frame
	_cut_collect()
	_unclaimed_parts()
	var models := MODELS.filter(func(m): return GtaVehicleModel.exists(m))
	if OS.get_environment("QC_TEST_ONLY") == "cut":
		pass
	elif models.size() < MODELS.size():
		print("skip  the driver and the script vehicles (gamedata/vehicles not exported)")
	else:
		_textures(models)
		await _driver(models[0])
		await _script_vehicles(models[1], models[2])
	# the quit with a cut still running: _finish_part_tasks waits for it as the root goes (no crash, exit code below)
	var last := _car("qc_test_quit")
	last.prewarm_parts()
	check(root.tree_exiting.is_connected(GtaVehicleModel._finish_part_tasks), "a cut still running at the quit is waited for there")
	print("[test_vehicle_freeze_1224] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(0 if fails == 0 else 1)

## Worker-made parts nobody takes (a script that created its vehicle without waiting) are freed after PARTS_KEEP_MS, or
## the model never leaves the cache; a later job of the same model counts from its own end.
func _unclaimed_parts() -> void:
	var node := Node3D.new()
	var put := func(n: Node3D) -> void:
		var id := WorkerThreadPool.add_task(func() -> void: pass)
		while not WorkerThreadPool.is_task_completed(id):
			OS.delay_msec(1)
		GtaVehicleModel._parts_tasks["qc_test_parts"] = id
		GtaVehicleModel._parts_out["qc_test_parts"] = {"root": n, "materials": {}}
	put.call(node)
	GtaVehicleModel._free_unclaimed_parts(1000)
	check(GtaVehicleModel._parts_tasks.has("qc_test_parts"), "finished parts wait to be taken")
	GtaVehicleModel.take_parts("qc_test_parts")
	var second := Node3D.new()
	put.call(second)
	GtaVehicleModel._free_unclaimed_parts(1000 + GtaVehicleModel.PARTS_KEEP_MS)
	check(GtaVehicleModel._parts_tasks.has("qc_test_parts"), "a later job counts from its own end")
	GtaVehicleModel._free_unclaimed_parts(1000 + 2 * GtaVehicleModel.PARTS_KEEP_MS)
	check(not GtaVehicleModel._parts_tasks.has("qc_test_parts") and not GtaVehicleModel._parts_out.has("qc_test_parts"), "parts nobody took are let go")
	node.free()

## Every texture of the models in the cache as a small stand-in (a checkout without imported textures: the parts' worker
## needs each one there).
func _textures(models: Array) -> void:
	var tex := ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGBA8))
	for m: String in models:
		var dir := GtaVehicleModel.VEH_DIR.path_join(m)
		for f in RegEx.create_from_string("\"([^\"/]+\\.png)\"").search_all(FileAccess.get_file_as_string(dir.path_join("vehicle.json"))):
			VehicleMaterials.cache_texture(dir.path_join("tex").path_join(f.get_string(1)), tex)

## A model node with a skinned body of 120k vertices, all on the bonnet: its cut takes a worker well over a frame.
func _car(nm: String) -> GtaVehicleModel:
	var m := GtaVehicleModel.new()
	m.model_name = nm
	var sk := Skeleton3D.new()
	sk.add_bone("chassis")
	sk.add_bone("bonnet")
	sk.set_bone_parent(1, 0)
	m.add_child(sk)
	m.skeleton = sk
	var n := 120000
	var v := PackedVector3Array()
	var b := PackedInt32Array()
	var w := PackedFloat32Array()
	for i in n:
		v.append(Vector3(i % 7, i % 3, i % 5))
		b.append_array([1, 0, 0, 0])
		w.append_array([1.0, 0.0, 0.0, 0.0])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_BONES] = b
	arr[Mesh.ARRAY_WEIGHTS] = w
	arr[Mesh.ARRAY_INDEX] = PackedInt32Array(range(n))
	var im := ImporterMesh.new()
	im.add_surface(Mesh.PRIMITIVE_TRIANGLES, arr)
	var mi := MeshInstance3D.new()
	mi.set_meta("unmerged", im)
	sk.add_child(mi)
	m.body = {"hd": mi}
	root.add_child(m)
	return m

func _done(nm: String) -> bool:
	for i in 1000:
		if WorkerThreadPool.is_task_completed(int(GtaVehicleModel._part_tasks[nm][0])):
			return true
		OS.delay_msec(5)
	return false

func _cut_collect() -> void:
	var other := Node3D.new()
	root.add_child(other)
	var a := _car("qc_test_a")
	a.prewarm_parts()
	var w0 := GtaVehicleModel.part_collect_waits
	a.reparent(other)
	check(GtaVehicleModel.part_collect_waits == w0, "a car reparented while its parts are cut: %d waits for the cut" % (GtaVehicleModel.part_collect_waits - w0))
	if GtaVehicleModel._part_tasks.has("qc_test_a"):
		check(not a.parts_ready_now(), "the parts are not in yet")
		check(_done("qc_test_a"), "the cut finishes")
	check(a.parts_ready_now() and not GtaVehicleModel._part_tasks.has("qc_test_a") and a.part_box("bonnet").size.x > 5.0, "and the next to ask has the parts (bonnet box %s)" % a.part_box("bonnet"))
	# the car freed while its cut runs, nobody asks again: trim_idle collects it
	var b := _car("qc_test_b")
	b.prewarm_parts()
	b.free()
	if GtaVehicleModel._part_tasks.has("qc_test_b"):
		_done("qc_test_b")
	GtaVehicleModel.trim_idle(self, 10000000, {})
	check(GtaVehicleModel._part_tasks.is_empty(), "a freed car's cut is collected by the memory check")
	check(GtaVehicleModel.part_collect_waits == w0, "no wait as the car was freed")
	a.free()
	other.free()

class Traffic:
	extends Node3D
	var open_cuts := -1
	func player_took(v: GtaVehicle) -> bool:
		open_cuts = GtaVehicleModel._part_tasks.size()
		v.reparent(get_parent())
		v.controller = null
		return true

func _driver(m: String) -> void:
	var rig := CharacterBody3D.new()
	rig.set_script(load("res://scripts/tests/_rig_stub.gd"))
	var cam := Camera3D.new()
	rig.add_child(cam)
	rig.set_meta("head", cam)
	root.add_child(rig)
	var drv := VehicleDriver.new()
	drv.player = rig
	root.add_child(drv)
	for hit in [false, true]:
		GtaVehicleModel._part_data.erase(m)
		var tr := Traffic.new()
		root.add_child(tr)
		var car := GtaVehicle.new()
		tr.add_child(car)
		if not car.spawn(m):
			check(false, "%s loads" % m)
			return
		car.controller = tr
		if hit:
			car.model.prewarm_parts()   # (a hit just before)
		var w0 := GtaVehicleModel.part_collect_waits
		drv.enter_vehicle(car, true)
		check(tr.open_cuts == (1 if hit else 0), "%s%s: %d cuts open as the traffic lets go" % [m, ", hit before" if hit else "", tr.open_cuts])
		check(GtaVehicleModel.part_collect_waits == w0, "%s%s: %d waits in the entry" % [m, ", hit before" if hit else "", GtaVehicleModel.part_collect_waits - w0])
		check(GtaVehicleModel._part_tasks.has(m) or GtaVehicleModel._part_data.has(m), "its parts are being cut")
		check(drv.current == car, "the player is in")
		for i in 3:
			await process_frame
		drv.exit_vehicle(true)
		await process_frame
		if GtaVehicleModel._part_tasks.has(m):
			_done(m)
			check(car.model.parts_ready_now(), "and are in after")
		car.free()
		tr.free()
	drv.free()
	rig.free()

## One frame of the scripts' clock with the host's poll.
func _tick(host: ScriptHost) -> void:
	await process_frame
	host.vm.frame += 1
	host._poll_vehicle_models()

func _script_vehicles(m: String, m2: String) -> void:
	GtaVehicleModel._flags_ready = true   # (as in the world: parts are made on workers)
	var stage := Node3D.new()
	root.add_child(stage)
	var host := ScriptHost.new(false, "res://scripts/script_vm/tests/fixtures")
	host.story_log = false
	host.read_input = false
	stage.add_child(host)
	host.set_process(false)
	var h := YscVm.wrap32(YscVm.joaat(m))
	var h2 := YscVm.wrap32(YscVm.joaat(m2))
	check(not host.stream_vehicles, "headless: vehicles do not stream by default")
	host.request_model(h)
	check(not host.model_loaded(h), "not loaded in the frame of its request")
	host.vm.frame += 1
	check(host.model_loaded(h) and not GtaVehicleModel._tpl_tasks.has(m), "headless: loaded the frame after, nothing asked of the workers")
	host.stream_vehicles = true
	host._requested.clear()
	check(host.create_vehicle(h, Vector3.ZERO, 0.0) == 0, "a vehicle never requested is not made")
	# waited for
	host.request_model(h)
	check(host.create_vehicle(h, Vector3.ZERO, 0.0) == 0, "nor in the frame of its request")
	await _tick(host)
	var frames := 1
	while not host.model_loaded(h) and frames < 20000:
		if host._veh_wait.has(m):
			host._veh_wait[m] = Time.get_ticks_msec()   # (a busy machine: the time limit has its own check below)
		await _tick(host)
		frames += 1
	check(GtaVehicleModel.has_template(m) and host._veh_parts.has(m), "HAS_MODEL_LOADED says yes once the template and parts are in (%d frames)" % frames)
	if GtaVehicleModel._templates.has(m):
		var tpl: Dictionary = GtaVehicleModel._templates[m]
		var made: Variant = host._veh_parts[m][0]["root"] if host._veh_parts.has(m) else null
		var c1 := host.entity(host.create_vehicle(h, Vector3.ZERO, 0.0)) as GtaVehicle
		var c2 := host.entity(host.create_vehicle(h, Vector3(9, 0, 0), 0.0)) as GtaVehicle
		check(c1 != null and c1.model.scene_root == made and is_same(GtaVehicleModel._templates[m], tpl), "CREATE_VEHICLE uses them (no parse, no scene copy)")
		check(c2 != null and c2 != c1 and c2.model.wheel_nodes.size() == c1.model.wheel_nodes.size(), "a second one in the same tick is made too")
		check(host._veh_parts.is_empty(), "the parts are used once")
		c1.free()
		c2.free()
		# trimmed after the yes
		check(GtaVehicleModel.evict(m), "the template can be trimmed")
		check(host.model_loaded(h), "a model said to be loaded stays so")
		var c3 := host.entity(host.create_vehicle(h, Vector3.ZERO, 0.0))
		check(c3 is GtaVehicle, "CREATE_VEHICLE after the trim still makes the vehicle")
		if c3 != null:
			c3.free()
	# created without asking, while the worker parses it
	host.request_model(h2)
	host.vm.frame += 1
	check(host.model_loaded(h2) == ScriptHost.OLD_VEHICLE_MODEL, "HAS_MODEL_LOADED waits for the workers")
	var c4 := host.entity(host.create_vehicle(h2, Vector3.ZERO, 0.0)) as GtaVehicle
	check(c4 != null, "CREATE_VEHICLE with no poll makes the vehicle")
	check(host.model_loaded(h2), "and the model is in")
	var mine: Dictionary = GtaVehicleModel._templates.get(m2, {})
	if not GtaVehicleModel._tpl_tasks.has(m2) and not GtaVehicleModel._tpl_tex.has(m2):
		# (the worker was done by then: one that comes in late, made here)
		GtaVehicleModel._tpl_tasks[m2] = LoaderWatch.add_task(GtaVehicleModel._parse_template.bind(m2), false, "late parse")
	check(GtaVehicleModel.template_ready(m2) or GtaVehicleModel._tpl_tex.has(m2), "the template in use counts as ready meanwhile")
	for i in 2000:
		if not GtaVehicleModel._tpl_tasks.has(m2) and not GtaVehicleModel._tpl_tex.has(m2):
			break
		GtaVehicleModel.template_ready(m2)
		await process_frame
	check(not GtaVehicleModel._tpl_tasks.has(m2) and not GtaVehicleModel._tpl_tex.has(m2) and is_same(GtaVehicleModel._templates[m2], mine) \
			and is_instance_valid(mine["scene"]), "the worker's late parse is collected and dropped, the template in use stays")
	if c4 != null:
		c4.free()
	check(GtaVehicleModel.evict(m2), "and can be trimmed")
	# the time limit, and parts nobody takes
	_textures([m2])
	GtaVehicleModel._flags_ready = true
	host.request_model(h2)
	host.vm.frame += 1
	if host._veh_wait.has(m2):
		check(not host.model_loaded(h2), "requested again after the trim: waited for again")
		host._veh_wait[m2] = Time.get_ticks_msec() - ScriptHost.VEHICLE_WAIT_MS
		check(host.model_loaded(h2), "yes after the time limit, template or not")
		host._veh_wait[m2] = Time.get_ticks_msec()
	for i in 2000:
		if not host._veh_wait.has(m2):
			break
		await _tick(host)
	check(host._veh_parts.has(m2), "its parts come in after")
	if host._veh_parts.has(m2):
		var r: Node = host._veh_parts[m2][0]["root"]
		host._poll_vehicle_models()
		check(is_instance_valid(r), "parts wait for their CREATE_VEHICLE")
		host._veh_parts[m2][1] = Time.get_ticks_msec() - ScriptHost.VEHICLE_PARTS_KEEP_MS
		host._poll_vehicle_models()
		check(not is_instance_valid(r) and host._veh_parts.is_empty(), "unused ones are freed")
	# the host gone with parts in hand
	var held := Node3D.new()
	host._veh_parts["x"] = [{"root": held}, Time.get_ticks_msec()]
	stage.free()
	check(not is_instance_valid(held), "and with the host")
