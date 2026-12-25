extends SceneTree
## 12-24 (START_CUTSCENE read and built the first section in its frame): a requested cutscene's first section is read on
## a worker; HAS_CUTSCENE_LOADED answers as before; a start before the worker got to it reads it itself instead of
## waiting for the pool's queue, and gives the same section. Synthetic cutscene data (no game files).
## Run: Godot --headless --path . --script res://scripts/cutscene/tests/test_cutscene_prefetch.gd (QC_OLD_CUT_PREFETCH=1 fails)

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1

func _init() -> void:
	_run.call_deferred()

func _section(dir: String, n: int, start: float) -> void:
	var blob := PackedFloat32Array([0.0, 1.0, 1.0 + n, 2.0, 3.0, 1.0, 1.0, 1.0 + n, 2.0, 4.0])
	var head := JSON.stringify({"length": 1.0, "start": start, "clips": {"1": {"length": 1.0, "clip": "a",
		"tracks": [["mover_pos", "", 0, 10], ["pos", "SKEL_ROOT", 0, 10]]}}}).to_utf8_buffer()
	while head.size() % 4 != 0:
		head.append(32)
	var body := PackedByteArray()
	body.resize(4)
	body.encode_u32(0, head.size())
	body.append_array(head)
	body.append_array(blob.to_byte_array())
	var f := FileAccess.open(dir.path_join("sections/%d.qcs" % n), FileAccess.WRITE)
	f.store_buffer("QCS1".to_ascii_buffer())
	f.store_32(body.size())
	f.store_buffer(body.compress(FileAccess.COMPRESSION_DEFLATE))

func _data() -> CutsceneData:
	var d := CutsceneData.new()
	d.name = "qc_test"
	d.dir = "user://test_cut_prefetch"
	d.duration = 2.0
	d._starts = PackedFloat32Array([0.0, 1.0])
	d.objects = {1: {"id": 1, "kind": "prop", "handle": "x"}}
	return d

func _wait(d: CutsceneData, n: int) -> void:
	for i in 400:
		if not d._pending.has(n) or WorkerThreadPool.is_task_completed(d._pending[n][0]):
			return
		await create_timer(0.01).timeout

func _run() -> void:
	CutsceneRuntime.OLD_PREFETCH = OS.get_environment("QC_OLD_CUT_PREFETCH") == "1"   # (a --script run reads no static env)
	DirAccess.make_dir_recursive_absolute("user://test_cut_prefetch/sections")
	for n in 2:
		_section("user://test_cut_prefetch", n, float(n))
	# the data: a prefetched section is not read by the one who asks for it
	var plain := _data().section(0)
	check(plain.get("clips", {}).has(1) and (plain["clips"][1]["anim"] as Animation).get_track_count() == 1, "the test's section reads")
	CutsceneData.caller_loads = 0
	var d := _data()
	d.prefetch(0)
	await _wait(d, 0)
	var s := d.section(0)
	check(CutsceneData.caller_loads == 0 and s["clips"][1]["mover_pos"] == plain["clips"][1]["mover_pos"], "read on the worker, the same keys")
	check(is_same(d.section(0), s) and d._pending.is_empty() and d._results.is_empty(), "kept")
	# the pool's low-priority threads all busy: the prefetch stays queued
	var gate := {"open": false}
	var busy: Array[int] = []
	for i in 64:
		busy.append(WorkerThreadPool.add_task(func() -> void:
			while not gate["open"]:
				OS.delay_msec(2)))
	d = _data()
	d.prefetch(0)
	d.prefetch(1)
	var t0 := Time.get_ticks_msec()
	s = d.section(0)
	check(CutsceneData.caller_loads == 1 and s["clips"][1]["mover_pos"] == plain["clips"][1]["mover_pos"], "still queued: read by the one who asks (%d ms)" % (Time.get_ticks_msec() - t0))
	t0 = Time.get_ticks_msec()
	d.wait_all()
	check(Time.get_ticks_msec() - t0 < 1000 and CutsceneData._left.size() == 2, "dropped while queued: no wait, %d tasks left to collect" % CutsceneData._left.size())
	gate["open"] = true
	for b in busy:
		WorkerThreadPool.wait_for_task_completion(b)
	for i in 200:
		if CutsceneData._left.all(func(t: int) -> bool: return WorkerThreadPool.is_task_completed(t)):
			break
		await create_timer(0.01).timeout
	d.wait_all()
	check(CutsceneData._left.is_empty() and d._results.is_empty(), "the late tasks read nothing and are collected")
	# the runtime on the story's first cutscene
	if not CutsceneData.exists("pro_mcs_1"):
		print("skip: pro_mcs_1 not exported")
	else:
		var host := ScriptHost.new(true)
		host.player = Node3D.new()
		host.read_input = false
		host.install_natives()
		var rt: CutsceneRuntime = host.cutscene_runtime
		CutsceneData.caller_loads = 0
		rt.request("pro_mcs_1")
		check(not rt.loaded(), "not loaded the frame it is requested")
		host.vm.frame += 1
		check(rt.loaded(), "loaded the next frame, whatever the worker does")
		await _wait(rt.data, 0)
		rt.start(0)
		check(rt.playing() and rt.actors.size() == 7 and rt.data._cache[0]["clips"].size() == 8, "playing with its 7 actors, 8 clips")
		check(CutsceneData.caller_loads == 0, "START read %d sections itself" % CutsceneData.caller_loads)
		rt.remove()
		rt.request("pro_mcs_1")
		var held := rt.data
		rt = null
		host.player.free()
		host.free()
		await process_frame
		check(held._pending.is_empty(), "the host gone after a request: no worker left on its data")
	for p in ["sections/0.qcs", "sections/1.qcs", "sections", ""]:   # (its own files)
		DirAccess.remove_absolute("user://test_cut_prefetch/" + p if p != "" else "user://test_cut_prefetch")
	print("[test_cutscene_prefetch] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails else 0)
