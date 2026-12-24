extends SceneTree
## Headless checks of main-thread round 10 (11-25; converter/FORMATS.md "Main-thread round 10 (11-25): AI and the
## script VM on worker threads"). Synthetic, no game files.
##  * the traffic spawn pass's view on the thread (TrafficPopulation._spawn_request / _sp_in_view): a flat camera at
##    random places, headings and fields of view; 20,000 random points each: the kept planes give _in_view's answer
##    for every point (the same test Camera3D.is_position_in_frustum makes); no camera: nothing in view.
##  * the peds' scenario gather on a worker (PedPopulation._scj_*): 6,000 made-up points; at 300 random cameras the
##    worker's list is the old pass's list (same points, same order); the kick at 8 m and the adoption at the next pass;
##    a list within SCJ_STALE_M kept as it is, one beyond gathered at the pass; a gather in flight when the data is
##    swapped (refresh_candidates) dropped; QC_OLD_PED_CAND_THREAD's path makes the old list.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_main_thread10_1125.gd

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
	await _traffic_view()
	await _ped_gather()
	print("main-thread round 10 tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)

# -- the traffic spawn pass's view ------------------------------------------------------------------------------------

func _traffic_view() -> void:
	var tr := TrafficPopulation.new()
	root.add_child(tr)
	var cam := Camera3D.new()
	root.add_child(cam)
	tr.camera = cam
	await process_frame
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var differ := 0
	var seen := 0
	var n := 0
	for pose in 25:
		cam.fov = rng.randf_range(40.0, 110.0)
		cam.far = rng.randf_range(300.0, 4000.0)
		cam.global_position = Vector3(rng.randf_range(-3000, 3000), rng.randf_range(0, 300), rng.randf_range(-3000, 3000))
		cam.global_rotation = Vector3(rng.randf_range(-0.6, 0.6), rng.randf_range(-PI, PI), rng.randf_range(-0.1, 0.1))
		tr._spawn_request(cam.global_position, {}, false)
		for i in 20000:
			var p := cam.global_position + Vector3(rng.randf_range(-400, 400), rng.randf_range(-60, 60), rng.randf_range(-400, 400))
			var a := tr._sp_in_view(p)
			var b := tr._in_view(p)
			n += 1
			if a:
				seen += 1
			if a != b:
				differ += 1
	tr._sp_req = false
	check(differ == 0 and seen > 1000 and seen < n - 1000, "the spawn pass's kept view = _in_view at %d points (%d in view): %d differ" % [n, seen, differ])
	tr.camera = null
	cam.queue_free()
	await process_frame
	await process_frame
	# (no camera in the viewport: the old test answers false, so does the kept view)
	tr._spawn_request(Vector3.ZERO, {}, false)
	var any := false
	for i in 200:
		var p := Vector3(rng.randf_range(-50, 50), 0.0, rng.randf_range(-50, 50))
		any = any or tr._sp_in_view(p) or tr._in_view(p)
	tr._sp_req = false
	check(tr._sp_view == 0 and not any, "no camera: nothing in view (mode %d)" % tr._sp_view)
	tr.queue_free()
	await process_frame

# -- the peds' scenario gather ----------------------------------------------------------------------------------------

## (the task done, its id left for _scj_take to wait on, as the game's passes find it)
static func _until_done(pp: PedPopulation) -> void:
	while pp._scj_task >= 0 and not WorkerThreadPool.is_task_completed(pp._scj_task):
		OS.delay_usec(200)

func _ped_gather() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var data := PopData.new()
	var sc: Array = []
	for i in 6000:
		# (clusters and exact ties: a 1 m grid in places)
		var p := Vector3(rng.randf_range(-800, 800), rng.randf_range(0, 40), rng.randf_range(-800, 800))
		if i % 5 == 0:
			p = Vector3(round(p.x / 40.0) * 40.0 + float(i % 3), 10.0, round(p.z / 40.0) * 40.0)
		sc.append({"pos": p, "type": "WORLD_HUMAN_STAND_IMPATIENT"})
	data.scenarios = sc
	var pp := PedPopulation.new()
	pp.data = data
	# the worker's list against the old pass's at the same camera
	var differ := 0
	var nonempty := 0
	for k in 300:
		var cam := Vector3(rng.randf_range(-850, 850), rng.randf_range(0, 40), rng.randf_range(-850, 850))
		pp._sc_at = Vector3.INF
		PedPopulation.OLD_PED_CAND_THREAD = true
		pp._refresh_sc_cand(cam)
		PedPopulation.OLD_PED_CAND_THREAD = false
		var want := pp._sc_cand.duplicate()
		pp._scj_run(pp._sc_pos, cam)
		if pp._scj_out != want:
			differ += 1
		if not want.is_empty():
			nonempty += 1
	check(differ == 0 and nonempty > 100, "the worker's gather = the old pass's at 300 cameras (%d with points): %d differ" % [nonempty, differ])
	# the kick at 8 m, the adoption at the next pass
	var c0 := Vector3(0, 5, 0)
	pp._sc_at = Vector3.INF
	pp._refresh_sc_cand(c0)
	check(pp.scj_inline == 1 and pp._sc_at == c0, "the first pass gathers at the pass")
	pp._scj_kick(c0 + Vector3(7.0, 0, 0))
	check(pp._scj_task < 0, "no kick within 8 m")
	var c1 := c0 + Vector3(9.0, 0, 0)
	pp._scj_kick(c1)
	check(pp._scj_task >= 0 and pp.scj_kicks == 1, "a kick past 8 m")
	pp._scj_kick(c1 + Vector3(1.0, 0, 0))
	check(pp.scj_kicks == 1, "one gather in flight at a time")
	_until_done(pp)
	var c2 := c1 + Vector3(3.0, 0, 0)
	pp._refresh_sc_cand(c2)
	pp._sc_at = Vector3.INF
	PedPopulation.OLD_PED_CAND_THREAD = true
	pp._refresh_sc_cand(c1)
	PedPopulation.OLD_PED_CAND_THREAD = false
	var at_c1 := pp._sc_cand.duplicate()
	check(pp.scj_adopted == 1, "the finished gather adopted at the next pass")
	# (adopt again to compare the lists: a fresh kick at c1 from a far list)
	pp._sc_at = c0
	pp._scj_kick(c1)
	_until_done(pp)
	pp._refresh_sc_cand(c1 + Vector3(0, 0, 9.0))
	check(pp._sc_at == c1 and pp._sc_cand == at_c1, "the adopted list is the old pass's list at the kick's camera (%d points)" % at_c1.size())
	# within SCJ_STALE_M kept; beyond gathered at the pass
	var inl := pp.scj_inline
	pp._refresh_sc_cand(c1 + Vector3(PedPopulation.SCJ_STALE_M - 1.0, 0, 0))
	check(pp.scj_inline == inl and pp._sc_at == c1, "a list %.0f m off kept for the pass" % (PedPopulation.SCJ_STALE_M - 1.0))
	var c3 := c1 + Vector3(PedPopulation.SCJ_STALE_M + 1.0, 0, 0)
	pp._refresh_sc_cand(c3)
	check(pp.scj_inline == inl + 1 and pp._sc_at == c3, "a list %.0f m off gathered at the pass" % (PedPopulation.SCJ_STALE_M + 1.0))
	# a gather in flight for swapped data is dropped
	var ad := pp.scj_adopted
	pp._scj_kick(c3 + Vector3(30.0, 0, 0))
	check(pp._scj_task >= 0, "a kick before the swap")
	pp.refresh_candidates()
	_until_done(pp)
	pp._scj_take()
	check(pp.scj_adopted == ad and pp._sc_at == Vector3.INF, "the gather for the old data dropped")
	# an inline gather while one is in flight: the older one is not adopted after it
	var g0 := pp._scj_gen
	pp._refresh_sc_cand(c0 + Vector3(300.0, 0, 0))
	check(pp._scj_gen == g0 + 1, "an inline gather marks a gather in flight as older")
	pp._sc_at = c0
	pp._scj_kick(c0 + Vector3(9.0, 0, 0))
	var c4 := c0 + Vector3(200.0, 0, 0)
	pp._scj_gen += 1   # (as the inline gather at c4 does)
	pp._sc_at = c4
	_until_done(pp)
	pp._scj_take()
	check(pp._sc_at == c4, "an older gather is not adopted over a newer list")
	pp._scj_drop()
	pp.free()
	await process_frame
