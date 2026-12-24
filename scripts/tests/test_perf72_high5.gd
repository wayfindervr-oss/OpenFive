extends SceneTree
## Perf round 72 on High (5) (converter/FORMATS.md "Perf round 72 on High (5)"): the render thread's statistics path
## (RenderThread: the perf log's per-frame RenderingServer getters run on the render thread when there is one, at once
## when there is not), the perf log's new columns (render_thread, rt_loop_ms, the main thread's parts, subtrees) and
## main_ms (process + physics: the physics part was lost before), the parked cars' unchanged writes skipped
## (GtaVehicleModel.SKIP_SAME: same poses), RenderFree's one flush per loop with a render thread.
## Run: Godot --headless --path . --script res://scripts/tests/test_perf72_high5.gd
## (Godot --headless --render-thread separate ... runs the same checks with a render thread.)

const RenderFree := preload("res://scripts/core/render_free.gd")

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
	RenderThread.init()
	print("render thread: ", "separate" if RenderThread.separate else "safe")
	check(RenderThread.separate == not RenderingServer.is_on_render_thread(), "RenderThread.separate says whether the main thread renders")
	# 1. the statistics path: samples on the render thread (or at once), summed until take()
	RenderThread.take()
	var vrid := root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vrid, true)
	for i in 6:
		RenderThread.sample(vrid)
		await process_frame
	await process_frame
	await process_frame
	var t: Array = RenderThread.take()
	check(t.size() == 9, "take(): cpu, gpu, shadow draws, shadow prims, samples, loop, pass shadow, pass main, pass samples")
	check(int(t[4]) == 6, "take(): every sample ran (%d of 6)" % int(t[4]))
	check(float(t[0]) >= 0.0 and float(t[1]) >= 0.0, "take(): render times summed")
	var t2: Array = RenderThread.take()
	check(int(t2[4]) == 0 and float(t2[0]) == 0.0, "take() clears the sums")
	# 2. the perf log's header: the new columns last, one field each
	var src := FileAccess.get_file_as_string("res://scripts/core/perf_log.gd")
	check(src.contains("lod_groups,sections,\" \\\n\t+ \"render_thread,rt_loop_ms,process_ms,physics_ms,render_ms,sync_ms,step_ms,xr_wait_ms,ticks,subtrees\"\n"),
		"perf log: render_thread .. subtrees at the end of the header")
	check(not src.contains("RenderingServer.viewport_get_measured_render_time") and not src.contains("RenderingServer.viewport_get_render_info"),
		"perf log: no RenderingServer getter on the main thread (they go through RenderThread)")
	FrameProbe.window_reset()
	FrameProbe._win_frames = 2
	FrameProbe._win_parts = PackedInt64Array([20000, 6000, 0, 1000, 4000, 500, 2, 40000])
	FrameProbe._win_marks = {"mark.Main/ScriptHost": 8000, "mark.Player/HudRadar": 2000}
	var parts := FrameProbe.window_parts()
	check(parts == "10.00,3.00,0.00,0.50,2.00,0.25,1.00", "perf log: process, physics, render, sync, step, xr wait, ticks '%s'" % parts)
	check(parts.split(",").size() == 7, "perf log: seven part columns")
	var wm := FrameProbe.window_marks(4)
	check(wm == "Main/ScriptHost:4.00|Player/HudRadar:1.00" and not wm.contains(","), "perf log: subtrees column '%s'" % wm)
	FrameProbe.window_reset()
	check(FrameProbe.window_parts() == "-1,-1,-1,-1,-1,-1,-1" and FrameProbe.window_marks() == "-", "perf log: empty window")
	# main_ms: the process time plus the physics of the frame (the first probe node zeroes _ph_us before PerfLog reads)
	FrameProbe._p_us = 5000
	FrameProbe._ph_us = 3000
	FrameProbe._ph_last = FrameProbe._ph_us
	FrameProbe._ph_us = 0
	check(is_equal_approx(FrameProbe.main_ms_last(), 8.0), "main_ms_last: process + that frame's physics (%.2f)" % FrameProbe.main_ms_last())
	FrameProbe._p_us = 0
	FrameProbe._ph_last = 0
	# 3. RenderFree: with one thread every free flushes; with a render thread only the first of a loop
	var src2 := FileAccess.get_file_as_string("res://scripts/core/render_free.gd")
	check(src2.contains("if flush or not RenderThread.separate:"), "RenderFree: the flush is skipped only with a render thread")
	var n1 := Node3D.new()
	root.add_child(n1)
	RenderFree.free_node(n1, false)
	check(not is_instance_valid(n1), "RenderFree.free_node(n, false) frees the node")
	var n2 := MeshInstance3D.new()
	n2.mesh = BoxMesh.new()
	root.add_child(n2)
	await process_frame
	RenderFree.free_node(n2)
	await process_frame
	await process_frame
	check(not is_instance_valid(n2), "RenderFree.free_node(n) frees the node (the flush %s)" % ("queued on the render thread" if RenderThread.separate else "at once"))
	# 4. the parked cars: covered by probe_parked_vehicles.gd (needs gamedata/vehicles); here the switch exists and is on
	check(GtaVehicleModel.SKIP_SAME == (OS.get_environment("QC_VEH_SKIP_SAME") != "0"), "GtaVehicleModel.SKIP_SAME on by default")
	# 5. a vehicle material's own copy (the first dent) without duplicate(): the renderer holds the same value for every
	# parameter (real renderer only: the headless one keeps no material parameters)
	if DisplayServer.get_name() != "headless" and FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		await _copy_check()
	else:
		print("skip  material copy check (headless or no gamedata/vehicles)")
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _copy_check() -> void:
	var v := GtaVehicle.new()
	root.add_child(v)
	if not v.spawn("tailgater"):
		print("skip  material copy check (no tailgater)")
		return
	v.freeze = true
	for i in 10:
		await process_frame
	var mats: Array = v.model.materials.values()
	var params := 0
	var differ := 0
	var slow := 0
	var fast := 0
	for m in mats:
		var mat := m as ShaderMaterial
		var t0 := Time.get_ticks_usec()
		var a := mat.duplicate() as ShaderMaterial
		var t1 := Time.get_ticks_usec()
		var b := GtaVehicleModel.copy_material(mat)
		fast += Time.get_ticks_usec() - t1
		slow += t1 - t0
		var ok := a.shader == b.shader and a.render_priority == b.render_priority and a.next_pass == b.next_pass
		for u in mat.shader.get_shader_uniform_list(false):
			var n := StringName(u["name"])
			var dflt: Variant = RenderingServer.shader_get_parameter_default(mat.shader.get_rid(), n)
			var va: Variant = RenderingServer.material_get_param(a.get_rid(), n)
			var vb: Variant = RenderingServer.material_get_param(b.get_rid(), n)
			va = dflt if va == null else va
			vb = dflt if vb == null else vb
			params += 1
			if typeof(va) != typeof(vb) or va != vb:
				differ += 1
				ok = false
				if differ <= 3:
					printerr("  %s: %s vs %s" % [n, va, vb])
		if not ok and differ == 0:
			differ += 1
	check(differ == 0, "copy_material: the renderer's value of every parameter as duplicate()'s (%d parameters of %d materials)" % [params, mats.size()])
	print("[copy] %d materials: duplicate() %.2f ms, copy_material %.2f ms (one thread here; with a render thread each of duplicate()'s getters waits for it)" % [mats.size(), slow / 1000.0, fast / 1000.0])
	v.queue_free()
