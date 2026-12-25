extends SceneTree
## The closing crash of 12-24 (SIGSEGV at 0x188 in ~WorkerThreadPool): no worker-pool task may hold a GDScript when the
## script language ends (LoaderWatch, "pool tasks at the quit"; Main._exit_tree).
##   Godot --headless --path . --script res://scripts/tests/test_quit_tasks.gd
## It leaves on purpose a lambda job, a queued one, a TaskReaper decode with a scripted argument and both textures' tasks:
## the process must also END, with exit code 0. QC_OLD_QUIT_TASKS=1: 139 as on the headset, or it never ends (jobs still
## queued: LoaderWatch.QUIT_WAIT_MS); checks 1-6 fail.

var _ok := 0
var _fail := 0
var _LW: GDScript
var _TR: GDScript

func _check(c: bool, what: String) -> void:
	if c:
		_ok += 1
		print("PASS ", what)
	else:
		_fail += 1
		print("FAIL ", what)

func _init() -> void:
	await process_frame   # (before it a script's static variables are not set)
	_LW = load("res://scripts/core/loader_watch.gd")
	_TR = load("res://scripts/core/task_reaper.gd")
	var other := _other()
	_check(has_meta(&"qc_quit_guard"), "the scene tree carries the quit guard (LoaderWatch.install, the Game autoload)")
	await _in_play(other)
	await _probes()
	await _at_quit(other)
	_connections()
	_sources()
	# left for the guard: what the headset's session left, and the kinds it could have
	other.call("job", _LW)
	other.call("decode", _TR)
	var n: int = 0
	for i in OS.get_processor_count() + 4:   # (more than the low-priority threads take: some are still queued at the quit)
		other.call("slow", _LW)
		n += 1
	print("%d ok, %d failed; quitting with %s and %d jobs of 300 ms (exit code 0 = no crash)" % [_ok, _fail, _LW.call("jobs_left"), n])
	quit(1 if _fail > 0 else 0)

## A script nothing else holds: its lambdas' last reference is the task's (as with VehicleWheelFx at the quit).
func _other() -> GDScript:
	var s := GDScript.new()
	s.source_code = """
class Shared extends RefCounted:
	var n := 0
static func job(lw: GDScript, keep: Variant = null) -> int:
	return lw.add_task(func() -> void: OS.delay_usec(1 if keep == null else 2), false, "test lambda")
static func slow(lw: GDScript) -> int:
	return lw.add_task(func() -> void: OS.delay_msec(300), false, "test slow")
static func _decode(sh: Shared) -> void:
	sh.n += 1
static func decode(tr: GDScript) -> void:
	var id := WorkerThreadPool.add_task(_decode.bind(Shared.new()), true, "test decode")
	var ids: Array[int] = [id]
	tr._ids.append_array(ids)
"""
	_check(s.reload() == OK, "the test's own script compiles")
	return s

## In play a job's action lives until its task is collected, as before.
func _in_play(other: GDScript) -> void:
	var held := RefCounted.new()
	var w: WeakRef = weakref(held)
	var id: int = other.call("job", _LW, held)
	held = null
	while not WorkerThreadPool.is_task_completed(id):
		await process_frame
	_check(w.get_ref() != null and int((_LW.call("jobs_left") as Dictionary).get("test lambda", 0)) == 1,
		"1 a job done and not collected still holds its action, and is listed")
	WorkerThreadPool.wait_for_task_completion(id)
	_check(w.get_ref() == null and not (_LW.call("jobs_left") as Dictionary).has("test lambda"), "2 it goes when its task is collected")

## The lag probes leave nothing in the pool (one task a frame until 12-24).
func _probes() -> void:
	var fp: GDScript = load("res://scripts/core/frame_probe.gd")
	var first := WorkerThreadPool.add_task(OS.delay_usec.bind(1))
	WorkerThreadPool.wait_for_task_completion(first)
	for i in 200:
		fp.call("_pool_probe")
		_LW.call("_probe")
		_TR.call("reap")
		OS.delay_usec(500)
	OS.delay_msec(50)
	_TR.call("reap")
	var last := WorkerThreadPool.add_task(OS.delay_usec.bind(1))
	WorkerThreadPool.wait_for_task_completion(last)
	var left := 0
	Engine.print_error_messages = false   # (an id already collected is an error to ask for)
	for id in range(first + 1, last):
		if WorkerThreadPool.is_task_completed(id):
			left += 1
	Engine.print_error_messages = true
	_check(last - first > 100 and left <= 2, "3 %d pool tasks later %d are left in the pool (the two newest probes)" % [last - first - 1, left])
	await process_frame

func _at_quit(other: GDScript) -> void:
	var held := RefCounted.new()
	var w: WeakRef = weakref(held)
	var id: int = other.call("job", _LW, held)
	held = null
	while not WorkerThreadPool.is_task_completed(id):
		await process_frame
	other.call("decode", _TR)
	var got: Array = _LW.call("quit_collect")
	_check(w.get_ref() == null and got[1] >= 1, "4 quit_collect: the uncollected job lets go of its action")
	_check(got[0] >= 1 and int(_TR.call("pending")) == 0, "5 quit_collect: TaskReaper's tasks are waited for")
	WorkerThreadPool.wait_for_task_completion(id)
	# a job that starts after it does nothing (its box is empty)
	_LW.call("_run_job", RefCounted.new(), 1 << 40)
	_check((_LW.get("_jobs_running") as Dictionary).is_empty(), "a job whose action was taken returns at once")
	var wheel: GDScript = load("res://scripts/vehicles/vehicle_wheel_fx.gd")
	var wake: GDScript = load("res://scripts/vehicles/boat_wake.gd")
	wheel.call("data")
	wake.call("warm")
	var a: int = wheel.get("_tex_task")
	var b: int = wake.get("_tex_task")
	var want := int(a >= 0) + int(b >= 0)
	_check(int(_LW.call("collect_one_off")) == want and int(wheel.get("_tex_task")) == -1 and int(wake.get("_tex_task")) == -1,
		"6 the skid marks' and the wake's texture tasks are collected (%d here; needs the game data)" % want)
	_check(int(_LW.call("collect_one_off")) == 0, "  and only once")

func _connections() -> void:
	var m: GDScript = load("res://scripts/main.gd")
	var x := 1
	_check(m.call("from_script", func() -> void: print(x)) and m.call("from_script", _connections) and m.call("from_script", _check.bind(true, "")),
		"Main drops lambdas, methods and bound ones")
	var native := 0
	var taken := 0
	for d in root.get_signal_list():
		for c in root.get_signal_connection_list(d["name"]):
			native += 1
			taken += int(m.call("from_script", c["callable"]))
	_check(native > 0 and taken == 0, "Main leaves the engine's own connections (%d looked at)" % native)

## A lambda handed straight to the pool is not listed anywhere: LoaderWatch.add_task is, for what nobody waits for.
func _sources() -> void:
	# (each of these is collected: gta_vehicle and quest_interiors as they leave the tree, the others by collect_one_off)
	var known := ["gta_vehicle.gd", "quest_interiors.gd", "vehicle_wheel_fx.gd", "boat_wake.gd"]
	var found := PackedStringArray()
	var dirs := ["res://scripts"]
	while not dirs.is_empty():
		var d: String = dirs.pop_back()
		for s in DirAccess.get_directories_at(d):
			if s not in ["tests", "capture", "tools"]:
				dirs.append(d.path_join(s))
		for f in DirAccess.get_files_at(d):
			if f.ends_with(".gd") and f not in known and FileAccess.get_file_as_string(d.path_join(f)).contains("WorkerThreadPool.add_task(func"):
				found.append(f)
	_check(found.is_empty(), "no other script hands the pool a lambda directly %s" % found)
