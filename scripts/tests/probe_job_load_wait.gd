extends SceneTree
## Loader jam 10-30: does a ResourceLoader.load() inside a WorkerThreadPool job wait on the pool's queue? A low-priority
## job load()s N files (each its own fresh path) while the other low-priority slots run, and a long queue of
## low-priority sleepers waits behind them (the headset's start: the warm-up jobs on the 6 low-priority slots, the
## world's loads queued). Prints the job's time per file and the sleepers' state.
## Run: Godot --headless --path . --script res://scripts/tests/probe_job_load_wait.gd  (tools/load_jam.ps1's pool:
## override.cfg max_threads 12, low_priority_thread_ratio 0.5)

func _init() -> void:
	_run.call_deferred()

func _clip(path: String) -> void:
	var a := Animation.new()
	a.length = 2.0
	var t := a.add_track(Animation.TYPE_POSITION_3D)
	a.track_set_path(t, NodePath("Skeleton3D:b"))
	for k in 600:
		a.position_track_insert_key(t, k * 0.0033, Vector3(k, k * 0.5, 0))
	ResourceSaver.save(a, path)

func _run() -> void:
	var dir := "user://probe_job_load_wait"
	DirAccess.make_dir_recursive_absolute(dir)
	var stamp := Time.get_ticks_usec()
	var files: Array = []
	for i in 6:
		var p := "%s/f%d_%d.tres" % [dir, stamp, i]
		_clip(p)
		files.append(p)
	print("[probe_job] pool max_threads %s ratio %s" % [ProjectSettings.get_setting("threading/worker_pool/max_threads"),
		ProjectSettings.get_setting("threading/worker_pool/low_priority_thread_ratio")])
	var times := []
	var go := [false]
	var job := WorkerThreadPool.add_task(func() -> void:
		while not go[0]:
			OS.delay_msec(1)
		for p in files:
			var t0 := Time.get_ticks_usec()
			var r := load(p)
			times.append([(Time.get_ticks_usec() - t0) / 1000.0, r != null]), false, "probe job")
	OS.delay_msec(50)
	var sleepers: Array = []
	for i in 30:
		sleepers.append(WorkerThreadPool.add_task(func() -> void: OS.delay_msec(1000), false, "sleeper"))
	OS.delay_msec(50)
	go[0] = true
	var t0 := Time.get_ticks_msec()
	while not WorkerThreadPool.is_task_completed(job) and Time.get_ticks_msec() - t0 < 120000:
		await process_frame
	var done := 0
	for s in sleepers:
		done += 1 if WorkerThreadPool.is_task_completed(s) else 0
	print("[probe_job] job done in %d ms; per file %s; sleepers done meanwhile %d of 30" % [Time.get_ticks_msec() - t0, times, done])
	WorkerThreadPool.wait_for_task_completion(job)
	for s in sleepers:
		WorkerThreadPool.wait_for_task_completion(s)
	quit(0)
