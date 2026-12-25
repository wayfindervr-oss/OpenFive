extends SceneTree
## Probe of the closing crash (12-24): which leftover worker-pool task crashes the engine when it closes.
##   --headless --path . --script res://scripts/tests/probe_quit_tasks.gd -- --case=<name>
## Judge by the exit code of the process (139 / -1073741819 = the crash).

func _init() -> void:
	var c := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--case="):
			c = a.trim_prefix("--case=")
	await process_frame   # (before it a script's static variables are not set)
	print("case ", c)
	match c:
		"static_lambda":      # another script's lambda, never collected
			_other(false)
		"collected":
			_other(true)
		"loader_lambda":      # the same through LoaderWatch.add_task
			_other(false, "load(\"res://scripts/core/loader_watch.gd\")")
		"bound_object":       # a scripted RefCounted bound to a method, never collected
			_other(false, "WorkerThreadPool", "_say.bind(Job.new())")
		"slow_jobs":          # more low-priority jobs than the pool runs at once, some still queued at the quit
			for i in OS.get_processor_count() + 4:
				_other(false, "load(\"res://scripts/core/loader_watch.gd\")", "func() -> void: OS.delay_msec(300)")
			quit(0)
			return
		"cost":               # what a task nobody collects costs (FrameProbe's lag probe left one a frame)
			var ids := PackedInt64Array()
			var m0 := OS.get_static_memory_usage()
			for i in 100000:
				ids.append(WorkerThreadPool.add_task(OS.delay_usec.bind(0), true, "frame probe lag"))
			WorkerThreadPool.wait_for_task_completion(ids[-1])
			OS.delay_msec(200)
			print("100000 tasks: %.1f MB, %d bytes each" % [(OS.get_static_memory_usage() - m0) / 1048576.0, (OS.get_static_memory_usage() - m0 - ids.size() * 8) / ids.size()])
		"wheel":
			var w: GDScript = load("res://scripts/vehicles/vehicle_wheel_fx.gd")
			print("skid textures ", (w.call("data") as Dictionary).get("textures", {}).size(), ", task ", w.get("_tex_task"))
		"boat":
			var b: GDScript = load("res://scripts/vehicles/boat_wake.gd")
			print("warm ", b.call("warm"), ", task ", b.get("_tex_task"))
	for i in 30:
		await process_frame
	print("quitting")
	quit(0)

func _other(collect: bool, pool := "WorkerThreadPool", action := "func() -> void: print(\"ran \", x)") -> void:
	var s := GDScript.new()
	s.source_code = "class Job extends RefCounted:\n\tvar a := 1\nstatic func _say(j: Job) -> void:\n\tprint(\"ran \", j.a)\n" \
		+ "static func go() -> int:\n\tvar x := 3\n\treturn %s.add_task(%s, false, \"other\")\n" % [pool, action]
	s.reload()
	var id: int = s.go()
	if collect:
		WorkerThreadPool.wait_for_task_completion(id)
