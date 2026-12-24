extends SceneTree
## Headless checks of the freeway main-thread round (11-12; converter/FORMATS.md "Freeway main thread (11-12)"):
##  * the frames-over report (FrameProbe.over_note_frame / over_rows): made-up frames in their two classes, a section's
##    excess and its share;
##  * the ocean shoreline's nearest point (GtaAmbience.nearest_shore, QC_OLD_SHORE_SCAN): the boxed scan against every
##    segment on synthetic polylines and, when gamedata/audio/ambient.json is there, on the install's own;
##  * the traffic lamps' states from the junctions' phases asked once (TrafficLamps._refresh, QC_OLD_LAMP_PAIRS)
##    against every lamp asking, on synthetic junctions with and without a template, over two light cycles.
## The parts that need game data skip without it.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_freeway_main_1112.gd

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
	_over()
	_slack()
	_shore()
	_lamps()
	_peds()
	print("freeway main thread tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)

# -- the frames over the slot --------------------------------------------------------------------------------------

func _over() -> void:
	var FP: GDScript = load("res://scripts/core/frame_probe.gd")
	FP.over_reset()
	FP.OVER_MS = 22.2
	# 100 frames: every 5th holds a 4 ms job and goes over; every frame holds 2 ms of "base"; "rare" 1.5 ms in half of
	# the frames over and in none of the others
	for f in 100:
		var over := f % 5 == 0
		var sec := {"base": 2000}
		if over:
			sec["job"] = 4000
			if f % 10 == 0:
				sec["rare"] = 1500
		FP.over_note_frame(sec, 24000 if over else 18000, 20000 if over else 15000, 2000, 300, 1700, 2 if over else 1)
	var rows: Array = FP.over_rows(10)
	var by := {}
	for r in rows:
		by[r[0]] = r
	check(int(FP._ov_n[1]) == 20 and int(FP._ov_n[0]) == 80, "the frames over the slot counted apart (20 of 100)")
	check(rows.size() == 3 and rows[0][0] == "job", "the section that makes them comes first")
	check(is_equal_approx(by["job"][1], 4.0) and is_equal_approx(by["job"][2], 1.0), "its excess is its cost, in every frame over")
	check(is_equal_approx(by["rare"][1], 0.75) and is_equal_approx(by["rare"][2], 0.5), "a section in half of them: half its cost, a 50 % share")
	check(is_equal_approx(by["base"][1], 0.0) and is_equal_approx(by["base"][2], 1.0), "a section in every frame has no excess")
	var line: String = FP.over_report(10)
	check(line.begins_with("20 of 100 frames over 22.2 ms") and line.contains("job +4.00 (100 %)") and line.contains("ticks 2.00 / 1.00"),
		"the report's line")
	FP.over_reset()
	check(FP.over_report() == "no frames", "reset")

# -- jobs at the frame's end -------------------------------------------------------------------------------------------

func _pct(v: PackedInt32Array, q: float) -> float:
	var s := v.duplicate()
	s.sort()
	return float(s[mini(int(s.size() * q), s.size() - 1)])

## A synthetic freeway: `n` frames of 22.2 ms; each frame's own work 13.6-18.4 ms (one or two physics ticks in the
## 2-2-1-2-1 pattern, a 1.7 ms streamer part in three frames of five, a 0.9 ms movie frame in two of three, +-1 ms of
## noise), the ask a third of the way in; five periodic jobs on their own clocks (the lamps 1.4 ms and the weather
## 1.45 ms every 0.2 s, two light passes 0.7 ms every 0.25 s, the ambience 1.3 ms every 0.25 s). `at_end`: the jobs
## handed to the frame's end; else asked at their turn. Returns the frames' main-thread times, the frames over the
## slot's 20.4 ms, each job's runs and longest wait, the runs at a frame's end and of them forced.
var _clock := 0
var _frame := 0

func _drive(n: int, at_end: bool, base_us: int = 11800) -> Dictionary:
	FrameBudget.reset()
	FrameBudget.enabled = true
	FrameBudget.budget_us = 14500
	FrameBudget.place_us = 19000
	FrameBudget._slack_node = true
	FrameBudget.OLD_SLACK = not at_end
	var rng := RandomNumberGenerator.new()
	rng.seed = 4545
	var jobs := [[&"lamps", 1400, 0.2, 3], [&"weather", 1450, 0.2, 4], [&"lights.a", 700, 0.25, 3], [&"lights.b", 700, 0.25, 3], [&"ambient", 1300, 0.25, 4]]
	var due := []
	var wait := {}
	var worst_wait := {}
	var runs := {}
	for j in jobs:
		due.append(rng.randf() * float(j[2]))
		wait[j[0]] = 0
		worst_wait[j[0]] = 0
		runs[j[0]] = 0
	var busy := PackedInt32Array()
	var over := 0
	var ran_in := {}   ## job -> the frame its Callable ran in
	for f in n:
		var t := f / 45.0
		var start := f * 22222
		_clock = start
		_frame = f
		FrameBudget.frame_start_at(_clock, f)
		var ticks := 2 if (f * 8) % 5 < 3 else 1
		var own := base_us + ticks * 1280 + (1700 if f % 5 < 3 else 0) + (900 if f % 3 != 2 else 0) + rng.randi_range(-1000, 1000)
		_clock += own / 3
		for k in jobs.size():
			var j: Array = jobs[k]
			var nm: StringName = j[0]
			if t < float(due[k]):
				continue
			var cost: int = j[1]
			var fn := func() -> void:
				_clock += cost
				ran_in[nm] = _frame   # (the frame it runs in, not the one it was handed over in)
			if FrameBudget.slack(nm, FrameBudget.LOW, int(j[3]), fn):
				continue   # (waiting: asked again next frame, as a node would)
			if FrameBudget.allow_at(nm, FrameBudget.LOW, int(j[3]), _clock, f):
				_clock += cost
				FrameBudget.done_at(nm, _clock)
				ran_in[nm] = f
		_clock += own - own / 3
		FrameBudget.slack_run_at(_clock, func() -> int: return _clock)
		FrameBudget.frame_end_at(_clock)
		for k in jobs.size():
			var nm2: StringName = jobs[k][0]
			if t < float(due[k]):
				continue
			if int(ran_in.get(nm2, -1)) == f:
				due[k] = t + float(jobs[k][2])
				runs[nm2] += 1
				worst_wait[nm2] = maxi(int(worst_wait[nm2]), int(wait[nm2]))
				wait[nm2] = 0
			else:
				wait[nm2] += 1
		busy.append(_clock - start)
		if _clock - start > 20400:
			over += 1
	return {"busy": busy, "over": over, "runs": runs, "worst_wait": worst_wait, "end_runs": FrameBudget.slack_runs, "end_forced": FrameBudget.slack_forced}

func _slack() -> void:
	var was := FrameBudget.OLD_SLACK
	var a := _drive(2700, false)
	var b := _drive(2700, true)
	print("     jobs at the frame's end: frames over 20.4 ms %d -> %d of 2,700; main p95 %.2f -> %.2f ms, p99 %.2f -> %.2f; runs %s -> %s; longest waits %s -> %s; %d runs at a frame's end, %d of them forced" % [
		a["over"], b["over"], _pct(a["busy"], 0.95) / 1000.0, _pct(b["busy"], 0.95) / 1000.0, _pct(a["busy"], 0.99) / 1000.0, _pct(b["busy"], 0.99) / 1000.0,
		a["runs"], b["runs"], a["worst_wait"], b["worst_wait"], b["end_runs"], b["end_forced"]])
	check(int(a["end_runs"]) == 0, "QC_OLD_BUDGET_SLACK: no job runs at a frame's end (asked at its turn, as before)")
	check(int(b["end_runs"]) > 800 and int(b["end_forced"]) * 4 < int(b["end_runs"]), "under lasting pressure the jobs run at frames' ends, most of them in a frame with room (%d, %d forced)" % [b["end_runs"], b["end_forced"]])
	# (on this light model (frames 13.6-18.4 ms of their own: the desktop's) no frame reaches the slot either way, and the
	# jobs fill frames up to the placement's 19.0 ms, so the p95 under it can rise; what has to hold is the tail: the
	# p99 and the worst frame no higher. The headset's freeway (own work at the median ~17.5 ms) is the model below.)
	check(_pct(b["busy"], 0.99) <= _pct(a["busy"], 0.99) + 300 and _pct(b["busy"], 1.0) <= _pct(a["busy"], 1.0), "light frames: the p99 (within 0.3 ms) and the worst frame no higher")
	var ha := _drive(2700, false, 13800)
	var hb := _drive(2700, true, 13800)
	print("     the headset's freeway (own work +2 ms): frames over 20.4 ms %d -> %d of 2,700; main p95 %.2f -> %.2f ms, p99 %.2f -> %.2f; %d runs at a frame's end, %d forced; runs %s -> %s" % [
		ha["over"], hb["over"], _pct(ha["busy"], 0.95) / 1000.0, _pct(hb["busy"], 0.95) / 1000.0, _pct(ha["busy"], 0.99) / 1000.0, _pct(hb["busy"], 0.99) / 1000.0,
		hb["end_runs"], hb["end_forced"], ha["runs"], hb["runs"]])
	check(int(hb["over"]) * 2 <= int(ha["over"]), "headset-like frames: the frames over the slot at most half of before (%d -> %d)" % [ha["over"], hb["over"]])
	check(_pct(hb["busy"], 0.99) < _pct(ha["busy"], 0.99), "headset-like frames: the p99 lower")
	var ok_wait := true
	var ok_runs := true
	for k in [[&"lamps", 3], [&"weather", 4], [&"lights.a", 3], [&"lights.b", 3], [&"ambient", 4]]:
		ok_wait = ok_wait and int(b["worst_wait"][k[0]]) <= int(k[1])
		ok_runs = ok_runs and int(b["runs"][k[0]]) >= int(a["runs"][k[0]])
	check(ok_wait, "no job waits longer than its bound")
	check(ok_runs, "every job runs at least as often as before")
	# with room in the frames nothing is handed over
	FrameBudget.reset()
	FrameBudget.enabled = true
	FrameBudget.budget_us = 14500
	FrameBudget.place_us = 19000
	FrameBudget._slack_node = true
	FrameBudget.OLD_SLACK = false
	var handed := 0
	for f in 200:
		var now := f * 22222
		FrameBudget.frame_start_at(now, f)
		now += 5000
		if FrameBudget.slack(&"x", FrameBudget.LOW, 3, func() -> void: pass):
			handed += 1
		elif FrameBudget.allow_at(&"x", FrameBudget.LOW, 3, now, f):
			now += 1000
			FrameBudget.done_at(&"x", now)
		now += 5000
		FrameBudget.slack_run_at(now)
		FrameBudget.frame_end_at(now)
	check(handed == 0, "with room in the frames no job is handed to the frame's end")
	# a job whose node went is dropped, and no budget hands nothing over
	FrameBudget._last_busy = 30000
	var gone := Node.new()
	check(FrameBudget.slack(&"gone", FrameBudget.LOW, 2, gone.queue_free), "pressed: handed over")
	gone.free()
	FrameBudget.frame_start_at(0, 1000)
	FrameBudget.slack_run_at(1000)
	check(not FrameBudget.slack_waiting(&"gone"), "a job whose node went is dropped at the frame's end")
	FrameBudget.budget_us = 0
	check(not FrameBudget.slack(&"y", FrameBudget.LOW, 2, func() -> void: pass), "no budget: nothing is handed over")
	check(is_equal_approx(FrameBudget.place_ms_for(PackedStringArray(["--frame-lock=45"]), true), 19.0)
		and is_equal_approx(FrameBudget.place_ms_for(PackedStringArray(["--frame-budget-ms=9"]), false), 13.5)
		and is_equal_approx(FrameBudget.place_ms_for(PackedStringArray(["--frame-lock=45", "--frame-place-ms=18"]), true), 18.0)
		and FrameBudget.place_ms_for(PackedStringArray([]), false) == 0.0, "the placement's limit from the arguments")
	FrameBudget.reset()
	FrameBudget._slack_node = false
	FrameBudget.OLD_SLACK = was

# -- the shoreline ---------------------------------------------------------------------------------------------------

func _same(a: Array, b: Array) -> bool:
	return a[0] == b[0] and a[1] == b[1] and a[2] == b[2]

func _shore_compare(amb: Object, n: int, lo: Vector2, hi: Vector2, rng: RandomNumberGenerator) -> Array:
	var G: GDScript = load("res://scripts/audio/ambient_zones.gd")
	var ocean: Array = amb.data["shore"]["ocean"]
	var bad := 0
	var scanned := 0
	var t_new := 0
	var t_old := 0
	for i in n:
		var p := Vector3(rng.randf_range(lo.x, hi.x), rng.randf_range(lo.y, hi.y), rng.randf_range(0.0, 50.0))
		var t0 := Time.get_ticks_usec()
		var a: Array = amb.nearest_shore(p)
		var t1 := Time.get_ticks_usec()
		var b: Array = amb._nearest_shore_all(p, ocean)
		var t2 := Time.get_ticks_usec()
		t_new += t1 - t0
		t_old += t2 - t1
		scanned += int(amb.shore_scanned)
		if not _same(a, b):
			bad += 1
	G.OLD_SHORE_SCAN = true
	var sw: Array = amb.nearest_shore(Vector3(lo.x, lo.y, 0.0))
	G.OLD_SHORE_SCAN = false
	if not _same(sw, amb._nearest_shore_all(Vector3(lo.x, lo.y, 0.0), ocean)):
		bad += 1
	return [bad, float(scanned) / n, t_new / float(n), t_old / float(n)]

func _shore() -> void:
	var G: GDScript = load("res://scripts/audio/ambient_zones.gd")
	var amb: Object = G.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 1112
	# synthetic: 60 polylines of 3-20 points scattered over 8 x 8 km, some overlapping, two identical (a tie)
	var ocean: Array = []
	for k in 60:
		var pts: Array = []
		var at := Vector2(rng.randf_range(-4000, 4000), rng.randf_range(-4000, 4000))
		for j in rng.randi_range(3, 20):
			pts.append([snappedf(at.x, 0.01), snappedf(at.y, 0.01)])
			at += Vector2(rng.randf_range(-40, 40), rng.randf_range(-40, 40))
		ocean.append({"points": pts})
	ocean.append({"points": (ocean[7]["points"] as Array).duplicate(true)})
	ocean.append({"points": [[10.0, 10.0], [10.0, 10.0]]})   # (a segment of no length)
	amb.data = {"shore": {"ocean": ocean}}
	var r := _shore_compare(amb, 4000, Vector2(-4500, -4500), Vector2(4500, 4500), rng)
	print("     shore, synthetic: %d differ of 4,001; %.1f of %d polylines scanned an ask; %.1f us against %.1f us" % [r[0], r[1], ocean.size(), r[2], r[3]])
	check(int(r[0]) == 0, "synthetic shorelines: the boxed scan's nearest point, distance and tangent equal every segment's, to the bit (4,000 points; the switch too)")
	check(float(r[1]) < ocean.size() * 0.5, "most polylines are left out by their boxes")
	amb.data = {}
	check(amb.nearest_shore(Vector3.ZERO)[0] == INF, "no shore data: no shore")
	amb.free()
	if not FileAccess.file_exists("res://gamedata/audio/ambient.json"):
		print("skip  the install's shorelines (no gamedata/audio/ambient.json)")
		return
	var doc: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/audio/ambient.json"))
	if not (doc is Dictionary) or not (doc as Dictionary).get("shore", {}).has("ocean"):
		print("skip  the install's shorelines (no shore in ambient.json)")
		return
	var amb2: Object = G.new()
	amb2.data = doc
	var oc: Array = doc["shore"]["ocean"]
	var segs := 0
	for o in oc:
		segs += (o["points"] as Array).size() - 1
	var r2 := _shore_compare(amb2, 6000, Vector2(-3800, -4200), Vector2(4500, 8000), rng)
	print("     shore, the install's %d polylines (%d segments): %d differ of 6,001; %.1f polylines scanned an ask; %.1f us against %.1f us an ask" % [
		oc.size(), segs, r2[0], r2[1], r2[2], r2[3]])
	check(int(r2[0]) == 0, "the install's shorelines: the same answer at 6,000 points over the map")
	check(float(r2[2]) < float(r2[3]) * 0.5, "and in under half the time")
	amb2.free()

# -- the lamps -------------------------------------------------------------------------------------------------------

func _lamp_set(lights: Object, lamps_def: Array) -> Object:
	var l = (load("res://scripts/population/traffic_lamps.gd") as GDScript).new()
	l.lights = lights
	l._lamps = lamps_def.duplicate(true)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.instance_count = lamps_def.size()
	l.multimesh = mm
	l._state.resize(lamps_def.size())
	l._state.fill(-1)
	return l

func _lamps() -> void:
	var TL: GDScript = load("res://scripts/population/traffic_lights.gd")
	var LM: GDScript = load("res://scripts/population/traffic_lamps.gd")
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	var lights: Object = TL.new()
	# 12 junctions: every third with a template of 2-4 phases (durations 8-14 s, in turn), the others on the two-phase
	# default, some with the short phase first
	for li in 12:
		var ang := rng.randf() * TAU
		lights._axis0.append(Vector3(cos(ang), 0.0, sin(ang)))
		lights._offset.append(rng.randf() * 30.0)
		lights._short.append(1 if li % 4 == 1 else 0)
		if li % 3 == 0:
			var n := 2 + (li / 3) % 3
			var durs := PackedFloat32Array()
			var starts := PackedFloat32Array()
			var t := 0.0
			for k in n:
				var d := rng.randf_range(8.0, 14.0)
				durs.append(d)
				starts.append(t)
				t += d + 1.0
			var dirs: Array = []
			for k in n + 1:   # (an approach more than phases: two share one)
				var a2 := ang + TAU * k / (n + 1)
				dirs.append([Vector3(cos(a2), 0.0, sin(a2)), k % n])
			lights._tpl.append({"durs": durs, "starts": starts, "offset": rng.randf() * 5.0, "cycle": t, "dirs": dirs, "phase_of": {}})
		else:
			lights._tpl.append(null)
	# lamps: per junction 6 heads (phases 0..3, one out of the template's range, one -1) and 4 walk signs; two walk
	# signs of a light index out of range
	var defs: Array = []
	for li in 12:
		for h in 6:
			var f := Vector3(cos(h * 1.1 + li), 0.0, sin(h * 1.1 + li))
			defs.append([li, Vector3(li * 10.0, 5.0, h), f, 0, [0, 1, 2, 3, 7, -1][h] if li % 3 == 0 else h % 2])
		for w in 4:
			var fw := Vector3(cos(w * 1.7 + li * 0.3), 0.3, sin(w * 1.7 + li * 0.3))
			defs.append([li, Vector3(li * 10.0, 2.0, w), fw, 1, 0])
	defs.append([40, Vector3.ZERO, Vector3.FORWARD, 1, 0])
	defs.append([-1, Vector3.ZERO, Vector3.RIGHT, 1, 0])
	var a: Object = _lamp_set(lights, defs)   # asks per lamp
	var b: Object = _lamp_set(lights, defs)   # the pairs
	b._pairs_build()
	var diff := 0
	var steps := 0
	var changes := 0
	var prev := PackedInt32Array()
	lights.time = 3.0
	while lights.time < 3.0 + 2.0 * 70.0:
		LM.OLD_LAMP_PAIRS = true
		a._refresh()
		LM.OLD_LAMP_PAIRS = false
		b._refresh()
		for i in defs.size():
			if a._state[i] != b._state[i]:
				diff += 1
		if steps == 400:
			a.night = true   # (the night's sizes: every lamp written again in both)
			b.night = true
		if prev != a._state:
			changes += 1
			prev = a._state.duplicate()
		steps += 1
		lights.time += 0.2
	print("     lamps: %d lamps on %d pairs, %d refreshes, %d with a change; the pairs' set walked its lamps in %d, asked %d phase states against %d" % [
		defs.size(), b._pair_li.size(), steps, changes, b.lamp_walks, b.pair_asks, steps * defs.size()])
	check(diff == 0, "every lamp's state from its junction's phases equals the lamp's own ask, at every refresh of two cycles (%d lamps, %d refreshes)" % [defs.size(), steps])
	check(changes > 20 and b.lamp_walks <= changes + 1, "the lamps are walked only in a refresh in which a phase changed (or the night did)")
	check(b._pair_li.size() < defs.size() / 2, "fewer pairs than lamps")
	check(a.lamp_walks == steps, "with the switch every refresh walks and asks, as before")
	# the transforms and colours written are the same (the server's copy; skipped where the headless server keeps none)
	var same_tf := true
	for i in defs.size():
		if a.multimesh.get_instance_transform(i) != b.multimesh.get_instance_transform(i) or a.multimesh.get_instance_color(i) != b.multimesh.get_instance_color(i):
			same_tf = false
	check(same_tf, "the lamps' transforms and colours as written by both")
	a.free()
	b.free()

# -- the ped spawn pass's lists ----------------------------------------------------------------------------------------

var _pp: Object
var _sc_bad := 0
var _sc_asks := 0
var _sc_new_us := 0
var _sc_old_us := 0

func _sc_compare(cam: Vector3) -> void:
	var PP: GDScript = load("res://scripts/population/ped_population.gd")
	PP.OLD_SC_SCAN = true
	_pp._sc_at = Vector3.INF
	var t0 := Time.get_ticks_usec()
	_pp._refresh_sc_cand(cam)
	var t1 := Time.get_ticks_usec()
	var old: PackedInt32Array = _pp._sc_cand.duplicate()
	PP.OLD_SC_SCAN = false
	_pp._sc_at = Vector3.INF
	_pp._refresh_sc_cand(cam)
	_sc_old_us += t1 - t0
	_sc_new_us += Time.get_ticks_usec() - t1
	_sc_asks += 1
	if old != _pp._sc_cand:
		_sc_bad += 1

func _sc_points(n: int, rng: RandomNumberGenerator) -> Array:
	var out: Array = []
	for k in n:
		# (a 2 m grid: many points at exactly the same distance from a camera on the grid, as a cluster's are)
		out.append({"type": "WORLD_HUMAN_STAND", "pos": Vector3(rng.randi_range(-300, 300) * 2.0, rng.randi_range(0, 3) * 1.5, rng.randi_range(-300, 300) * 2.0)})
	return out

func _peds() -> void:
	var PP: GDScript = load("res://scripts/population/ped_population.gd")
	var PD: GDScript = load("res://scripts/population/pop_data.gd")
	var rng := RandomNumberGenerator.new()
	rng.seed = 909
	_pp = PP.new()
	var d1: Object = PD.new()
	d1.scenarios = _sc_points(6000, rng)
	_pp.data = d1
	for i in 60:
		_sc_compare(Vector3(rng.randi_range(-250, 250) * 2.0, 1.0, rng.randi_range(-250, 250) * 2.0))
	# the list grows in place
	d1.scenarios.append_array(_sc_points(500, rng))
	for i in 10:
		_sc_compare(Vector3(rng.randf_range(-500, 500), 1.0, rng.randf_range(-500, 500)))
	var n_packed: int = _pp._sc_pos.size()
	# another data object (a tile swap): the same indices and more; then a fresh, shorter one
	var d2: Object = PD.new()
	d2.scenarios = d1.scenarios.duplicate()
	d2.scenarios.append_array(_sc_points(300, rng))
	_pp.data = d2
	_pp.refresh_candidates(true)   # (Population's grown data: the packed copy kept and extended)
	var packed_before: int = _pp.sc_packed_new
	for i in 10:
		_sc_compare(Vector3(rng.randf_range(-500, 500), 1.0, rng.randf_range(-500, 500)))
	check(_pp.sc_packed_new - packed_before == 300, "the grown data: only its 300 new points packed (%d)" % [_pp.sc_packed_new - packed_before])
	_pp.refresh_candidates()       # (another area: made again)
	packed_before = _pp.sc_packed_new
	_sc_compare(Vector3(rng.randf_range(-500, 500), 1.0, rng.randf_range(-500, 500)))
	check(_pp.sc_packed_new - packed_before == d2.scenarios.size(), "another area: packed again whole")
	var d3: Object = PD.new()
	d3.scenarios = _sc_points(900, rng)
	_pp.data = d3   # (no refresh_candidates: the object itself tells)
	for i in 10:
		_sc_compare(Vector3(rng.randf_range(-500, 500), 1.0, rng.randf_range(-500, 500)))
	print("     scenario points in range: %d asks, %d differ; %.0f us against %.0f us an ask on 900-6,800 points" % [_sc_asks, _sc_bad,
		_sc_new_us / float(_sc_asks), _sc_old_us / float(_sc_asks)])
	check(_sc_bad == 0, "the points in range, nearest first, from the packed positions equal the Dictionary scan's at every ask (%d; the list grown in place, another data object, a shorter one)" % _sc_asks)
	check(n_packed == 6500 and _pp._sc_pos.size() == 900, "the packed copy follows the data's list")
	# the slot's people kept
	var pop := {"peds": {}, "ped_groups": {"G1": [], "G2": [], "G3": []}, "schedules": {"S": []}}
	for k in 60:
		var m := ("a_c_dog%d" % k) if k % 7 == 0 else ("a_m_y_%d" % k)
		if k % 5 != 0:
			pop["peds"][m] = {}
		(pop["ped_groups"]["G%d" % (1 + k % 3)] as Array).append(m)
	for sl_i in 12:
		(pop["schedules"]["S"] as Array).append({"max_peds": 10 + sl_i, "peds": [["G1", 30.0 + sl_i], ["G2", 50.0], ["G3", 0.0 if sl_i % 2 == 0 else 20.0]]})
	d3.pop = pop
	d3.schedule_name = "S"
	var cbad := 0
	var kept := 0
	var last: Variant = null
	for i in 400:
		var sl: Dictionary = d3.slot(float(i % 48) * 0.5 if i < 300 else 7.0)
		PP.OLD_PED_CHOICES = false
		var a: Array = _pp._pass_choices(sl)
		if is_same(a, last):
			kept += 1
		last = a
		var fresh: Array = d3.ped_choices(sl).filter(func(c): return not str(c[0]).begins_with("a_c_"))
		if a != fresh:
			cbad += 1
	PP.OLD_PED_CHOICES = true
	var o1: Array = _pp._pass_choices(d3.slot(7.0))
	var o2: Array = _pp._pass_choices(d3.slot(7.0))
	PP.OLD_PED_CHOICES = false
	check(cbad == 0 and kept > 300, "the slot's people kept across passes equal a fresh list at every pass (400 passes over the day's 12 slots, %d kept)" % kept)
	check(not is_same(o1, o2) and o1 == o2 and not o1.is_empty(), "QC_OLD_PED_CHOICES: made again at every pass")
	check(_pp._pass_choices({}).is_empty(), "no slot: no people")
	_pp.free()
