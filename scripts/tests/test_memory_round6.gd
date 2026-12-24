extends SceneTree
## Memory round (11-02), synthetic (no game files; resources saved to user://):
##  * the engine leak: a resource first loaded on a WorkerThreadPool task stays loaded after every holder let it go
##    (informational: if a later engine fixes it the test says so and passes);
##  * LoaderWatch's critical lane (request_critical + take) and load_off_pool (on a pool task) leave nothing loaded;
##  * LoaderWatch's untaken-load watch counts a finished threaded request nobody took, and forgets it once taken;
##  * PtfxCurve: equal curves are one shared object with the same values; different ones are not shared.
## Run: Godot --headless --path . --script res://scripts/tests/test_memory_round6.gd

const DIR := "user://qc_test_round6"
const N := 24
var fails := 0
var _paths: Array = []
var _step := 0
var _frames := 0
var _held: Array = []
var _base := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_memory_round6] %s %s" % ["ok  " if ok else "FAIL", what])

func _initialize() -> void:
	# (a --script run may compile these classes before the Game autoload: their static initialisers can be skipped)
	if LoaderWatch._mtx == null:
		LoaderWatch._mtx = Mutex.new()
	if PtfxCurve._share_lock == null:
		PtfxCurve._share_lock = Mutex.new()
	DirAccess.make_dir_recursive_absolute(DIR)
	for i in N * 5:
		var s := ConcavePolygonShape3D.new()
		var f := PackedVector3Array()
		for k in 300:
			f.append_array([Vector3(k, 0, i), Vector3(k + 1, 0, i), Vector3(k, 1, i + 1)])
		s.set_faces(f)
		var p := "%s/shape_%d_%d.res" % [DIR, Time.get_ticks_usec(), i]
		ResourceSaver.save(s, p)
		_paths.append(p)
	_curves()

func _curves() -> void:
	var rows := [[0.0, 0, 0, 0, 1, 2, 3, 4], [0.5, 2, 0, 0, 5, 6, 7, 8], [1.0, 2, 0, 0, 0, 0, 0, 1]]
	var a := PtfxCurve.from_keys(rows, 0)
	var b := PtfxCurve.from_keys(rows.duplicate(true), 0)
	var c := PtfxCurve.from_keys(rows, 1)
	var e1 := PtfxCurve.from_keys([], 0)
	var e2 := PtfxCurve.from_keys([], 0)
	var k1 := PtfxCurve.constant(Vector4(100, 100, 0, 0))
	var k2 := PtfxCurve.from_keys([[0.0, 0, 0, 0, 100, 100, 0, 0]], 0)
	check(not PtfxCurve._share or (a == b and e1 == e2 and k1 == k2), "equal curves share one object (sharing %s)" % PtfxCurve._share)
	check(a != c, "a curve with another random index is its own")
	var same := true
	for i in 41:
		var t := i / 40.0
		same = same and a.at(t) == b.at(t) and is_equal_approx(a.x_at(t), PtfxCurve._eval_rows(rows, t).x) == is_equal_approx(b.x_at(t), PtfxCurve._eval_rows(rows, t).x)
	check(same and e1.is_empty() and k1.at(0.3) == Vector4(100, 100, 0, 0), "shared curves read the same values")

func _load_in_pool(p: String, out: Array) -> void:
	out.append(ResourceLoader.load(p))

func _held_count(from: int) -> int:
	var n := 0
	for j in N:
		if ResourceLoader.has_cached(_paths[from + j]):
			n += 1
	return n

func _process(_d: float) -> bool:
	_frames += 1
	match _step:
		0:
			# the engine's leak (what the fix works around)
			for j in N:
				var out: Array = []
				var id := WorkerThreadPool.add_task(_load_in_pool.bind(_paths[j], out), true)
				WorkerThreadPool.wait_for_task_completion(id)
				_held.append(out[0])
			_held.clear()
			_step = 1
			_frames = 0
		1:
			if _frames > 3:
				var kept := _held_count(0)
				print("[test_memory_round6] info: a pool task's load() kept %d of %d after release (the engine leak%s)" % [kept, N,
					"" if kept > 0 else ": not present in this engine"])
				_base = N
				for j in N:
					LoaderWatch.request_critical(_paths[_base + j])
					_held.append(LoaderWatch.take(_paths[_base + j]))
				check(_held.filter(func(r): return r is ConcavePolygonShape3D).size() == N, "the critical lane loads every part")
				_held.clear()
				_step = 2
				_frames = 0
		2:
			if _frames > 3:
				check(_held_count(_base) == 0, "the critical lane keeps nothing after release (%d of %d)" % [_held_count(_base), N])
				_base = N * 2
				for j in N:
					var out: Array = []
					var p: String = _paths[_base + j]
					var id := WorkerThreadPool.add_task(func() -> void: out.append(LoaderWatch.load_off_pool(p)), true)
					WorkerThreadPool.wait_for_task_completion(id)
					_held.append(out[0])
				check(_held.filter(func(r): return r is ConcavePolygonShape3D).size() == N, "load_off_pool loads on a pool task")
				_held.clear()
				# (each of our threads keeps its last load until its next one: two more loads per thread push them out)
				for j in LoaderWatch.OWN_THREADS * 2:
					var p: String = _paths[N * 4 + j]
					var id := WorkerThreadPool.add_task(func() -> void: LoaderWatch.load_off_pool(p), true)
					WorkerThreadPool.wait_for_task_completion(id)
				_step = 3
				_frames = 0
		3:
			if _frames > 3:
				check(_held_count(_base) == 0, "load_off_pool keeps nothing after release (%d of %d)" % [_held_count(_base), N])
				# the untaken watch
				LoaderWatch.untaken_s = 0.05
				LoaderWatch.request(_paths[N * 3])
				_step = 4
				_frames = 0
		4:
			LoaderWatch._scan_some()
			LoaderWatch._check_done()
			if LoaderWatch.untaken_now() > 0 or _frames > 600:
				check(LoaderWatch.untaken_now() == 1 and LoaderWatch.untaken >= 1, "a finished request nobody took is counted (%d)" % LoaderWatch.untaken_now())
				LoaderWatch.take(_paths[N * 3])
				_step = 5
				_frames = 0
		5:
			LoaderWatch._check_done()
			if LoaderWatch.untaken_now() == 0 or _frames > 120:
				check(LoaderWatch.untaken_now() == 0, "and forgotten once taken")
				# a vehicle template whose caller stopped polling template_ready (its texture request finished, untaken)
				if VehicleMaterials._cache_lock == null:
					VehicleMaterials._cache_lock = Mutex.new()
				if GtaVehicleModel._tpl_polled == null:
					GtaVehicleModel._tpl_polled = {}
				GtaVehicleModel._abandon_on = OS.get_environment("QC_VEH_ABANDON") != "0"
				var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
				var tp := "%s/veh_tex_%d.res" % [DIR, Time.get_ticks_usec()]
				ResourceSaver.save(ImageTexture.create_from_image(img), tp)
				_paths.append(tp)
				GtaVehicleModel._templates["qc_test_model"] = {}
				GtaVehicleModel._tpl_tex["qc_test_model"] = [tp]
				LoaderWatch.request(tp)
				_step = 6
				_frames = 0
		6:
			var tp: String = _paths[_paths.size() - 1]
			if ResourceLoader.load_threaded_get_status(tp) != ResourceLoader.THREAD_LOAD_IN_PROGRESS or _frames > 600:
				GtaVehicleModel.trim_idle(self, 10000000, {})
				check(not GtaVehicleModel._tpl_tex.has("qc_test_model") and ResourceLoader.load_threaded_get_status(tp) != ResourceLoader.THREAD_LOAD_LOADED,
					"an abandoned vehicle template's textures are taken (into the cache) and the model is evictable")
				check(GtaVehicleModel.evict("qc_test_model"), "and trim_idle / evict can then drop it")
				LoaderWatch._own_shutdown()
				for p in _paths:
					DirAccess.remove_absolute(p)
				print("[test_memory_round6] %s (%d failures)" % ["PASS" if fails == 0 else "FAIL", fails])
				quit(1 if fails > 0 else 0)
	return false
