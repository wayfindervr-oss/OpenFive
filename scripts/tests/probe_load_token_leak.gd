extends SceneTree
## Memory round (11-02) probe (game files): does a resource stay in memory after every holder let it go, by the way it
## was loaded? The 12 min island soak's census (tools/obj_census) grew bare RefCounted objects with no reference
## (ResourceLoader's LoadToken: a C++ RefCounted with no class of its own) one for one with the streamer's collision
## shapes (ConcavePolygonShape3D of gamedata/quest/m). A load whose token is never deleted keeps its task, and the task
## keeps the resource (and its cache entry) for the session. Per mode, N distinct collision parts are loaded, taken,
## dropped; after a few frames `ResourceLoader.has_cached` says whether each is still held.
## Run: Godot --headless --path . --script res://scripts/tests/probe_load_token_leak.gd [-- --n=60 --start=0]

var _paths: Array = []
var _n := 60
var _start := 0
var _mode := 0
var _i := 0
var _frame := 0
var _phase := 0
var _held: Array = []
var _obj0 := 0
var _res := {}
const MODES := ["threaded (polled a frame later)", "threaded (taken as soon as loaded)", "pool task ResourceLoader.load (critical lane)", "main-thread load",
	"own Thread ResourceLoader.load", "pool task load_threaded_request + load_threaded_get",
	"pool task LoaderWatch.load_off_pool (the fix)", "LoaderWatch.request_critical + take (the fix)"]

func _req_get(p: String, out: Array) -> void:
	ResourceLoader.load_threaded_request(p)
	out.append(ResourceLoader.load_threaded_get(p))

func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--n="):
			_n = int(a.substr(4))
		elif a.begins_with("--start="):
			_start = int(a.substr(8))
	var k := _start
	while _paths.size() < _n * MODES.size() and k < _start + 200000:
		var p := "res://gamedata/quest/m/s%d_col.res" % k
		if ResourceLoader.exists(p):
			_paths.append(p)
		k += 1
	print("[probe_load_token] %d collision parts" % _paths.size())
	# (a --script run compiles LoaderWatch before the Game autoload: its static initialisers may be skipped)
	if LoaderWatch._mtx == null:
		LoaderWatch._mtx = Mutex.new()
	_obj0 = int(Performance.get_monitor(Performance.OBJECT_COUNT))

func _crit(p: String, out: Array) -> void:
	out.append(ResourceLoader.load(p, "", ResourceLoader.CACHE_MODE_REUSE))

func _process(_d: float) -> bool:
	_frame += 1
	if _mode >= MODES.size():
		return true
	var base := _mode * _n
	if _phase == 0:
		# load the mode's N parts
		for j in _n:
			var p: String = _paths[base + j]
			match _mode:
				0:
					ResourceLoader.load_threaded_request(p)
				1:
					ResourceLoader.load_threaded_request(p)
					while ResourceLoader.load_threaded_get_status(p) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
						pass
					_held.append(ResourceLoader.load_threaded_get(p))
				2:
					var out: Array = []
					var id := WorkerThreadPool.add_task(_crit.bind(p, out), true)
					WorkerThreadPool.wait_for_task_completion(id)
					_held.append(out[0])
				3:
					_held.append(ResourceLoader.load(p))
				6:
					var out: Array = []
					var id := WorkerThreadPool.add_task(func() -> void: out.append(LoaderWatch.load_off_pool(p)), true)
					WorkerThreadPool.wait_for_task_completion(id)
					_held.append(out[0])
				7:
					LoaderWatch.request_critical(p)
					_held.append(LoaderWatch.take(p))
				5:
					var out: Array = []
					var id := WorkerThreadPool.add_task(_req_get.bind(p, out), true)
					WorkerThreadPool.wait_for_task_completion(id)
					_held.append(out[0])
				4:
					var out: Array = []
					var th := Thread.new()
					th.start(_crit.bind(p, out), Thread.PRIORITY_HIGH)
					th.wait_to_finish()
					_held.append(out[0])
		_phase = 1
		return false
	if _phase == 1:
		if _mode == 0:
			for j in _n:
				var p: String = _paths[base + j]
				if ResourceLoader.load_threaded_get_status(p) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
					return false
			for j in _n:
				_held.append(ResourceLoader.load_threaded_get(_paths[base + j]))
		_held.clear()
		_phase = 2
		_frame = 0
		return false
	if _phase == 2 and _frame > 5:
		var kept := 0
		for j in _n:
			if ResourceLoader.has_cached(_paths[base + j]):
				kept += 1
				if _mode >= 6:
					print("[probe_load_token]   held: #%d %s" % [j, _paths[base + j]])
		var objs := int(Performance.get_monitor(Performance.OBJECT_COUNT))
		print("[probe_load_token] %s: %d of %d parts still held after release; objects %+d" % [MODES[_mode], kept, _n, objs - _obj0])
		_res[_mode] = kept
		_obj0 = objs
		_mode += 1
		_phase = 0
	return false
