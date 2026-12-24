extends SceneTree
## Free roam load / clock / car entry 10-28 (2), synthetic (no game files):
##  * LoaderWatch: watched threaded loads and pool jobs leave the watch when done; the report line's shape;
##  * ClipDicts.load_now: a clip whose threaded request is in flight is read at once (never waits on the loader
##    queue), a finished request is taken;
##  * quest_weather.load_hold: no clock, no transition behind the loading screen.
## Run: Godot --headless --path . --script res://scripts/tests/test_load_clock.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_load_clock] %s %s" % ["ok  " if ok else "FAIL", what])

func _init() -> void:
	_run.call_deferred()

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _clip(path: String) -> void:
	var a := Animation.new()
	a.length = 1.5
	a.add_track(Animation.TYPE_VALUE)
	a.track_set_path(0, NodePath(".:position"))
	for k in 200:
		a.track_insert_key(0, k * 0.0075, Vector3(k, 0, 0))
	ResourceSaver.save(a, path)

func _run() -> void:
	DirAccess.make_dir_recursive_absolute("user://test_load_clock")
	var p1 := "user://test_load_clock/a.tres"
	var p2 := "user://test_load_clock/b.tres"
	_clip(p1)
	_clip(p2)

	# -- ClipDicts.load_now with the loader threads held busy: the request stays queued
	var hold := [true]
	var busy: Array = []
	var n := maxi(int(ProjectSettings.get_setting("threading/worker_pool/max_threads", -1)), OS.get_processor_count()) * 2
	for i in n:
		busy.append(WorkerThreadPool.add_task(func() -> void:
			while hold[0]:
				OS.delay_msec(2), false, "test busy"))
	await _frames(2)
	check(LoaderWatch.request(p1, "Animation") == OK, "watched request accepted")
	var queued := ResourceLoader.load_threaded_get_status(p1) == ResourceLoader.THREAD_LOAD_IN_PROGRESS
	var t0 := Time.get_ticks_msec()
	var a := ClipDicts.load_now(p1)
	var ms := Time.get_ticks_msec() - t0
	check(a != null and is_equal_approx(a.length, 1.5), "load_now reads a clip whose request is %s" % ("queued" if queued else "done"))
	check(ms < 2000, "load_now did not wait for the queue (%d ms)" % ms)
	var r := LoaderWatch.report()
	check(r.contains("[loader]") and r.contains("low lag"), "report line: %s" % r.trim_prefix("!"))
	hold[0] = false
	for id in busy:
		WorkerThreadPool.wait_for_task_completion(id)
	# the queued request still finishes and is taken
	t0 = Time.get_ticks_msec()
	while ResourceLoader.load_threaded_get_status(p1) == ResourceLoader.THREAD_LOAD_IN_PROGRESS and Time.get_ticks_msec() - t0 < 5000:
		await process_frame
	check(ResourceLoader.load_threaded_get_status(p1) == ResourceLoader.THREAD_LOAD_LOADED, "the queued request finished")
	var b := ClipDicts.load_now(p1)
	check(b != null, "load_now takes a finished request")
	check(ResourceLoader.load_threaded_get_status(p1) == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE, "the finished request was taken (not held)")
	# not requested at all: an ordinary load
	check(ClipDicts.load_now(p2) != null, "load_now loads an unrequested clip")

	# -- LoaderWatch.add_task: same task id semantics, the job leaves the watch
	var box := [0]
	var id := LoaderWatch.add_task(func() -> void: box[0] = 7, false, "test job")
	WorkerThreadPool.wait_for_task_completion(id)
	check(box[0] == 7, "watched job ran")
	check(not LoaderWatch.report().contains("test job"), "a finished job is not listed as running")

	# -- weather: held behind the loading screen
	var W: GDScript = load("res://scripts/world/quest_weather.gd")
	var w: Node = W.new()
	w.tc = RefCounted.new()   # (never reached while held)
	w.game_minutes = 14.0 * 60.0
	w.load_hold = true
	w._process_body(600.0)
	check(is_equal_approx(w.game_minutes, 14.0 * 60.0), "clock held behind the loading screen (%.1f min)" % w.game_minutes)
	w.free()

	print("[test_load_clock] %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	quit(0 if fails == 0 else 1)
