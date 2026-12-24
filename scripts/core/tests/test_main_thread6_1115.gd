extends SceneTree
## Headless checks of main-thread round 6 (11-15; converter/FORMATS.md "Main-thread round 6 (11-15)"). Synthetic, no
## game files.
##  * the capture statistics kept by the book thread (FrameProbe._book_post / book_sync; QC_OLD_PROBE_BOOK): the same
##    section table and frames-over classes as kept in the frame, on 3,000 made-up frames.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_main_thread6_1115.gd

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
	_book()
	_mapobj()
	print("main-thread round 6 tests: %d failed" % fails)
	FrameProbe.book_stop()
	quit(1 if fails > 0 else 0)

# -- the book thread ---------------------------------------------------------------------------------------------------

func _frames(n: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = 1115
	var out: Array = []
	var names: Array = []
	for i in 140:
		names.append(("mark.Main/N%d" % i) if i % 7 == 0 else ("sec.%d" % i))
	for f in n:
		var s := {}
		for k in rng.randi_range(40, 130):
			var nm: String = names[rng.randi_range(0, names.size() - 1)]
			s[nm] = int(s.get(nm, 0)) + rng.randi_range(1, 4000)
		var p := rng.randi_range(8000, 26000)
		var ph := rng.randi_range(500, 4000)
		var st := rng.randi_range(0, 900)
		var sy := rng.randi_range(0, 3000)
		out.append([s, (p + ph) / 1000.0, p + ph + st + sy, p, ph, st, sy, rng.randi_range(1, 3)])
	return out

func _book() -> void:
	var fr := _frames(3000)
	FrameProbe.OVER_MS = 22.2
	# in the frame (as before)
	FrameProbe.stats_reset()
	for it in fr:
		FrameProbe._stats_note_of(it[0], float(it[1]))
		FrameProbe.over_note_frame(it[0], it[2], it[3], it[4], it[5], it[6], it[7])
	var a_rows: Array = FrameProbe.stats_rows(200)
	var a_over: Array = FrameProbe.over_rows(200)
	var a_line: String = FrameProbe.over_report(60)
	# by the thread (each frame's dictionary handed over whole, as the probe does)
	FrameProbe.stats_reset()
	var b0: int = FrameProbe.book_frames
	var t0 := Time.get_ticks_usec()
	for it in fr:
		FrameProbe._book_post((it as Array).duplicate())
	var post_us := Time.get_ticks_usec() - t0
	var b_rows: Array = FrameProbe.stats_rows(200)
	var b_over: Array = FrameProbe.over_rows(200)
	var b_line: String = FrameProbe.over_report(60)
	print("     book: 3,000 frames handed over in %.0f us (%.2f us a frame); the thread added %d" % [post_us, post_us / 3000.0, FrameProbe.book_frames - b0])
	check(FrameProbe.book_frames - b0 == 3000, "the thread added every frame handed to it before the readers read")
	check(a_rows == b_rows and a_rows.size() > 100, "the section table (mean / p95 / max / frames of every section, ~main first) is the same (%d rows)" % a_rows.size())
	check(a_over == b_over and a_line == b_line, "the frames-over classes and their report line are the same")
	FrameProbe.stats_reset()
	check(FrameProbe.stats_rows(10).is_empty() and FrameProbe.over_report() == "no frames", "reset after the thread's frames")

# -- the map objects' grid -----------------------------------------------------------------------------------------------

func _mapobj() -> void:
	var MO: GDScript = load("res://scripts/script_vm/map_objects.gd")
	var rng := RandomNumberGenerator.new()
	rng.seed = 6115
	var models := {}
	# synthetic placements: a model with 4,000 (clusters and a 2 m grid: exact ties), one with 500, one with 10 (scanned
	# whole), the map's extent
	for spec in [["aaaa0001", 4000], ["aaaa0002", 500], ["aaaa0003", 10]]:
		var at: Array = []
		for i in int(spec[1]):
			if i % 3 == 0:
				at.append([rng.randi_range(-200, 200) * 2.0, rng.randi_range(-200, 200) * 2.0, rng.randi_range(0, 3) * 1.0, 0.0])
			else:
				at.append([rng.randf_range(-4000, 4500), rng.randf_range(-4000, 8000), rng.randf_range(0, 300), rng.randf_range(0, 360)])
		models[spec[0]] = {"name": spec[0], "at": at}
	var saved_doc: Dictionary = MO._doc
	var saved_loaded: bool = MO._loaded
	MO._doc = models
	MO._loaded = true
	MO._grids = {}
	var bad := 0
	var asks := 0
	var t_new := 0
	var t_old := 0
	for k in 3000:
		var h: int = [0xaaaa0001, 0xaaaa0002, 0xaaaa0003][k % 3]
		var q := Vector3(rng.randi_range(-200, 200) * 2.0, rng.randi_range(-200, 200) * 2.0, 1.0) if k % 2 == 0 \
			else Vector3(rng.randf_range(-4100, 4600), rng.randf_range(-4100, 8100), rng.randf_range(0, 300))
		var r: float = [0.5, 2.0, 5.0, 25.0, 60.0, 150.0, 5000.0][k % 7]
		MO.OLD_SCAN = false
		var t0 := Time.get_ticks_usec()
		var a: Array = MO.all_near(h, q, r)
		var na: Array = MO.nearest(h, q, r)
		var t1 := Time.get_ticks_usec()
		MO.OLD_SCAN = true
		var b: Array = MO.all_near(h, q, r)
		var nb: Array = MO.nearest(h, q, r)
		var t2 := Time.get_ticks_usec()
		t_new += t1 - t0
		t_old += t2 - t1
		asks += 1
		if a.size() != b.size() or not ((na.is_empty() and nb.is_empty()) or is_same(na, nb)):
			bad += 1
			continue
		for i in a.size():
			if not is_same(a[i], b[i]):
				bad += 1
				break
	MO.OLD_SCAN = false
	print("     map objects: %d asks (all_near + nearest), %d differ; %.1f us against %.1f us an ask" % [asks, bad, t_new / float(asks), t_old / float(asks)])
	check(bad == 0, "the grid's placements (all within the radius, in the list's order; the nearest, the same one on a tie) are the scan's at every ask (%d)" % asks)
	check(t_new < t_old, "and in less time")
	# a list that grows (another pack's placements) is gridded again
	(models["aaaa0001"]["at"] as Array).append([1.0, 1.0, 1.0, 0.0])
	check(MO.all_near(0xaaaa0001, Vector3(1, 1, 1), 0.1).size() >= 1, "a grown list: its new placement found")
	MO._doc = saved_doc
	MO._loaded = saved_loaded
	MO._grids = {}
