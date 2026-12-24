extends SceneTree
## Perf round 72 on High (6) (converter/FORMATS.md "Perf round 72 on High (6)"): main-thread cuts that change nothing
## anyone sees, hears or meets. Each against its own "before" switch:
##  1. QuestTimecycle.frame in one pass (ONE_PASS): every value of every frame equal to the bit, same keys in the same
##     order (every weather pair, hours, blends, urban weights; the install's environment.json, else a synthetic one).
##  2. Traffic: _extend's path length from the pieces' cached lengths (EXTEND_CACHED): cars driven on rails over the
##     synthetic roads of test_traffic_weave_paths (merges, one-lane links, bends, junction turns) end every tick on the
##     same transform, the same pieces and the same s, to the bit; the per-car sections summed once a tick
##     (BATCH_SECTIONS): the same section totals.
##  3. Wheels moved in physics ticks are synced once a frame (GtaVehicleModel.WHEEL_SYNC_FRAME): at every _process the
##     wheel instance buffer is the one built from the wheel nodes as they stand (needs gamedata/vehicles).
##  4. The subtree marks do not physics-process; a paused GFX player and an idle dashboard leave the process list and
##     come back when resumed.
## Run: Godot --headless --path . --script res://scripts/tests/test_perf72_high6.gd

const DT := 1.0 / 72.0
var fails := 0
var _us_old := 0
var _us_new := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	_timecycle()
	_traffic()
	await _wheels()
	await _processing()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

# -- 1. the timecycle -------------------------------------------------------------------------------------------------

func _synthetic_env() -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var vars: Array = []
	for i in 40:
		vars.append(("sky_v%d" % i) if i % 5 == 0 else ("v%d" % i))
	var tc := {}
	for w in ["CLEAR", "RAIN", "SNOW", "SHORT"]:
		var rows: Array = []
		var urows: Array = []
		for i in vars.size():
			var r: Array = []
			var u: Array = []
			for k in (1 if w == "SHORT" and i % 7 == 0 else 13):
				r.append(rng.randf_range(-3.0, 40.0))
				u.append(rng.randf_range(-3.0, 40.0))
			rows.append(r)
			urows.append(u)
		tc[w] = {"keys": rows}
		if w != "RAIN":
			tc[w]["keys_urban"] = urows
	return {"vars": vars, "timecycle": tc}

func _timecycle() -> void:
	var T := preload("res://scripts/world/quest_timecycle.gd")
	var tcy = T.new()
	var real := FileAccess.file_exists(T.ENV_JSON)
	if not (real and tcy.load_file()):
		tcy.load_doc(_synthetic_env())
	var ws: Array = tcy.weathers()
	var frames := 0
	var differ := 0
	var order_bad := 0
	for a in ws:
		for b in ws:
			for hi in 12:
				var hour := hi * 2.0371 + (0.5 if a == b else 0.0)
				for f in [0.0, 0.37, 1.0]:
					for u in [0.0, 0.61]:
						tcy.urban = u
						T.ONE_PASS = false
						var old: Dictionary = tcy.frame(a, b, f, hour)
						T.ONE_PASS = true
						var new: Dictionary = tcy.frame(a, b, f, hour)
						frames += 1
						if old.keys() != new.keys():
							order_bad += 1
						for k in old:
							# (bit equality: == on floats, and the same for NaN-free data)
							if not new.has(k) or typeof(new[k]) != typeof(old[k]) or new[k] != old[k]:
								differ += 1
	T.ONE_PASS = OS.get_environment("QC_TC_ONE_PASS") != "0"
	check(differ == 0 and order_bad == 0, "timecycle: one-pass frames equal to the two-sample frames, bit for bit (%d frames of %d weathers, %s data; %d values differ, %d key orders)" % [
		frames, ws.size(), "the install's" if real else "synthetic", differ, order_bad])
	# cost (the environment's re-sample reads one frame per call)
	tcy.urban = 0.37
	var a0: String = ws[0]
	var b0: String = ws[ws.size() - 1]
	var t0 := Time.get_ticks_usec()
	T.ONE_PASS = false
	for i in 200:
		tcy.frame(a0, b0, 0.4, 13.7)
	var t1 := Time.get_ticks_usec()
	T.ONE_PASS = true
	for i in 200:
		tcy.frame(a0, b0, 0.4, 13.7)
	var t2 := Time.get_ticks_usec()
	print("[timecycle] frame(): two samples %.3f ms, one pass %.3f ms (%d variables)" % [(t1 - t0) / 200000.0, (t2 - t1) / 200000.0, tcy.var_names.size()])

# -- 2. the traffic ---------------------------------------------------------------------------------------------------

## nodes: [x, y] GTA (z 0, speed class 3); links: [a, b, fwd, back, off, flags] (as test_traffic_weave_paths)
func _data(nodes: Array, links: Array, junction: Array = []) -> PopData:
	var d := PopData.new()
	var ns: Array = []
	for i in nodes.size():
		ns.append([nodes[i][0], nodes[i][1], 0.0, 3, 0, 32 | (1 if i in junction else 0), 8, 0])
	var ls: Array = []
	for l in links:
		ls.append([l[0], l[1], l[2], l[3], l[4], l[5], 10])
	d._load_roads({"nodes": ns, "links": ls})
	return d

## Drives one car on rails from `lane` and returns every tick's [transform, pieces, s].
func _trace(tr: TrafficPopulation, car: GtaVehicle, lane: int, metres: float, seed_v: int) -> Array:
	var d := tr.data
	tr.rng.seed = seed_v
	var ag := TrafficPopulation.Agent.new()
	ag.car = car
	ag.dist = 1000.0
	var d0 := d.lane_b[lane] - d.lane_a[lane]
	ag.yaw = atan2(-d0.x, -d0.z)
	ag.segs = [tr._lane_seg(lane)]
	ag.s = 2.0
	ag.v = d.lane_speed(lane)
	ag.vt = ag.v
	tr.agents = [ag]
	tr._place(ag, 0.0)
	var out: Array = []
	var went := 0.0
	var t := 0.0
	while went < metres and t < 40.0:
		tr._extend(ag)
		if ag.dead_end and ag.segs.size() == 1:
			break
		ag.s += ag.v * DT
		went += ag.v * DT
		while ag.segs.size() > 1 and ag.s > tr._seg_len(ag.segs[0]):
			ag.s -= tr._seg_len(ag.segs[0])
			ag.segs.pop_front()
		ag.s = minf(ag.s, tr._seg_len(ag.segs[0]))
		tr._place(ag, DT)
		t += DT
		var pieces: Array = []
		for sg in ag.segs:
			pieces.append([sg["a"], sg["b"], sg["lane"], sg["end_node"], sg["connector"], sg["turn"], sg.get("stop_past", 0.0)])
		out.append([car.transform, pieces, ag.s])
	return out

func _traffic() -> void:
	TrafficPopulation.ROAD_JOINS = true
	TrafficPopulation.OLD_MOTION = false
	TrafficPopulation.OLD_STOPS = false
	TrafficPopulation.OLD_WEAVE = false
	TrafficPopulation.LAG_YAW = false
	var tr := TrafficPopulation.new()
	root.add_child(tr)
	var car := GtaVehicle.new()
	tr.add_child(car)
	car.freeze = true
	var cases: Array = []
	# a lane that ends (two lanes, then one each way), with and without a junction where it ends
	var nodes: Array = []
	for i in 25:
		nodes.append([0.0, i * 12.0])
	nodes[9] = [0.0, 9 * 12.0 - 6.0]
	var links: Array = []
	for i in 24:
		links.append([i, i + 1, 2 if i < 8 else 1, 1, 0.0, 0])
	cases.append([_data(nodes, links), [2, 3, 1], 200.0])
	cases.append([_data(nodes, links, [8]), [2, 3, 1], 200.0])
	# one-lane links on a wider road's centre line
	var links2: Array = []
	for i in 24:
		links2.append([i, i + 1, 2 if i < 8 else 1, 1 if i < 8 else 0, 0.0, 0])
	cases.append([_data(nodes, links2), [2, 3, 0], 200.0])
	# the quarter-metre node grid (bends at every node)
	var nodes3: Array = []
	for i in 40:
		nodes3.append([snappedf(i * 12.0 * 0.0104, 0.25), i * 12.0])
	var links3: Array = []
	for i in 39:
		links3.append([i, i + 1, 1, 1, 0.0, 0])
	cases.append([_data(nodes3, links3), [1, 2, 0], 400.0])
	# a grid of junctions: turns at random (the rng's choices), U-turn-free dead ends at the edge
	var nodes4: Array = []
	var links4: Array = []
	var jn: Array = []
	for gy in 6:
		for gx in 6:
			nodes4.append([gx * 40.0 + (3.0 if gy % 2 == 1 else 0.0), gy * 40.0])
			jn.append(gy * 6 + gx)
	for gy in 6:
		for gx in 6:
			var i := gy * 6 + gx
			if gx < 5:
				links4.append([i, i + 1, 1, 1, 0.0, 0])
			if gy < 5:
				links4.append([i, i + 6, 2, 1, 0.0, 0])
	cases.append([_data(nodes4, links4, jn), [0, 1, 0], 900.0])
	cases.append([_data(nodes4, links4, jn), [0, 6, 1], 900.0])
	var ticks := 0
	var differ := 0
	for c in cases:
		tr.data = c[0]
		var spec: Array = c[1]
		var lane := -1
		for i in tr.data.lane_from.size():
			if tr.data.lane_from[i] == spec[0] and tr.data.lane_to[i] == spec[1] and tr.data.lane_index[i] == spec[2]:
				lane = i
				break
		if lane < 0:
			check(false, "traffic case: lane %s exists" % str(spec))
			continue
		for seed_v in [3, 11]:
			TrafficPopulation.EXTEND_CACHED = false
			var t0 := Time.get_ticks_usec()
			var old := _trace(tr, car, lane, c[2], seed_v)
			var t1 := Time.get_ticks_usec()
			TrafficPopulation.EXTEND_CACHED = true
			var new := _trace(tr, car, lane, c[2], seed_v)
			_us_old += t1 - t0
			_us_new += Time.get_ticks_usec() - t1
			ticks += old.size()
			if old.size() != new.size():
				differ += 1
				continue
			for k in old.size():
				if old[k][0] != new[k][0] or old[k][1] != new[k][1] or old[k][2] != new[k][2]:
					differ += 1
	TrafficPopulation.EXTEND_CACHED = OS.get_environment("QC_TRAFFIC_EXTEND_LEN") != "0"
	print("[traffic] rails drive (extend + place + trace) per tick: re-measured %.1f us, cached %.1f us" % [float(_us_old) / maxi(ticks, 1), float(_us_new) / maxi(ticks, 1)])
	check(ticks > 3000 and differ == 0, "traffic: rails drive with cached path lengths = re-measured ones, every tick's transform, pieces and s (%d ticks, %d differ)" % [ticks, differ])
	# the per-car sections: summed once a tick (update hands each used one to FrameProbe.add), the same totals
	TrafficPopulation.BATCH_SECTIONS = true
	tr._sec_us.fill(0)
	tr._sec_used.fill(0)
	for us in [120, 30, 7]:
		tr._sec(TrafficPopulation.S_EXTEND, us)
		tr._sec(TrafficPopulation.S_PLACE, us * 2)
	check(tr._sec_us[TrafficPopulation.S_EXTEND] == 157 and tr._sec_us[TrafficPopulation.S_PLACE] == 314 \
		and tr._sec_used[TrafficPopulation.S_EXTEND] == 1 and tr._sec_used[TrafficPopulation.S_PLAN] == 0,
		"traffic: the per-car section times summed for the tick (157 / 314 us), unused sections not added")
	var src := FileAccess.get_file_as_string("res://scripts/population/traffic_population.gd")
	check(src.contains("\t\t\tif _sec_used[k]:\n\t\t\t\tFrameProbe.add(SECTIONS[k], _sec_us[k])"), "traffic: update adds each used section once")
	TrafficPopulation.BATCH_SECTIONS = OS.get_environment("QC_TRAFFIC_BATCH_SECTIONS") != "0"
	tr.queue_free()

# -- 3. the wheels ----------------------------------------------------------------------------------------------------

class WheelSpinner extends Node:
	var model: GtaVehicleModel
	var ticks := 0
	func _physics_process(_d: float) -> void:
		ticks += 1
		for i in model.wheel_nodes.size():
			model.wheel_nodes[i].basis = Basis(Vector3.UP, 0.01 * ticks * (1.0 if i < 2 else 0.0))
			model.wheel_spin[i].basis = Basis(Vector3.RIGHT, -0.07 * ticks - i)

class WheelReader extends Node:
	var model: GtaVehicleModel
	var frames := 0
	var bad := 0
	var checked := 0
	var slow_us := 0
	## what the render sees: the buffer after the frame's process pass (the car's own _process is off, as on rails, so
	## only the ticks moved its wheels; checked last in the pass)
	func _check() -> void:
		frames += 1
		for e in model.wheel_mm.get(model.lod, []):
			var mmi: MultiMeshInstance3D = e[0]
			var members: Array = e[1]
			var buf: PackedFloat32Array = mmi.multimesh.buffer
			for i in members.size():
				var wi: int = members[i][0]
				var copy: MeshInstance3D = members[i][1]
				var t: Transform3D = model.wheel_nodes[wi].transform * model.wheel_spin[wi].transform * copy.transform
				var o := i * 12
				var want := [t.basis.x.x, t.basis.y.x, t.basis.z.x, t.origin.x, t.basis.x.y, t.basis.y.y, t.basis.z.y, t.origin.y,
					t.basis.x.z, t.basis.y.z, t.basis.z.z, t.origin.z]
				checked += 1
				for j in 12:
					if absf(buf[o + j] - float(want[j])) > 1e-6:
						bad += 1
						break
	func _process(_d: float) -> void:
		_check()
		# a slow frame: the next one runs several physics ticks (as the headset's frames do)
		var t0 := Time.get_ticks_usec()
		while Time.get_ticks_usec() - t0 < slow_us:
			pass

func _wheels() -> void:
	if not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  wheel sync check (no gamedata/vehicles)")
		return
	var v := GtaVehicle.new()
	root.add_child(v)
	if not v.spawn("tailgater") or v.model == null or v.model.wheel_mm.is_empty():
		print("skip  wheel sync check (no tailgater wheels)")
		v.queue_free()
		return
	v.freeze = true
	v.set_process(false)   # (as a car on rails: TrafficPopulation._car_cost; only the ticks move its wheels)
	for i in 3:
		await process_frame
	for mode in [false, true]:
		GtaVehicleModel.WHEEL_SYNC_FRAME = mode
		var sp := WheelSpinner.new()
		sp.model = v.model
		var rd := WheelReader.new()
		rd.model = v.model
		rd.process_priority = 1000
		rd.slow_us = 30000   # (~2-3 ticks a frame at 72 Hz)
		root.add_child(sp)
		root.add_child(rd)
		var s0 := GtaVehicleModel.wheel_syncs
		for i in 40:
			await process_frame
		var syncs := GtaVehicleModel.wheel_syncs - s0
		check(rd.bad == 0 and rd.checked > 0, "wheels (%s): the instance buffer at every _process is the wheel nodes' (%d wheel-frames, %d bad)" % [
			"once a frame" if mode else "after every tick", rd.checked, rd.bad])
		print("     [%s] %d physics ticks over %d frames: %d wheel syncs" % ["once a frame" if mode else "every tick", sp.ticks, rd.frames, syncs])
		if mode:
			check(syncs <= rd.frames + 2 and sp.ticks > rd.frames + 10,"wheels: at most one sync a frame with several ticks a frame (%d syncs, %d frames, %d ticks)" % [syncs, rd.frames, sp.ticks])
		sp.queue_free()
		rd.queue_free()
		await process_frame
	GtaVehicleModel.WHEEL_SYNC_FRAME = OS.get_environment("QC_WHEEL_SYNC_TICK") != "1"
	v.queue_free()

# -- 4. what processes ------------------------------------------------------------------------------------------------

func _processing() -> void:
	var m := FrameProbe.new()
	m.mark_of = "Test/mark"
	root.add_child(m)
	await process_frame
	check(not m.is_physics_processing() and m.is_processing(), "a subtree mark: _process only, no physics callback")
	m.queue_free()
	var p := GfxPlayer.new()
	p.paused = true
	root.add_child(p)
	await process_frame
	check(not p.is_processing(), "a GFX player paused before it entered the tree is off the process list")
	p.paused = false
	check(p.is_processing(), "resumed: back on the process list")
	p.paused = true
	check(not p.is_processing(), "paused again: off it")
	p.queue_free()
	var d := VehicleDials.new()
	root.add_child(d)
	await process_frame
	check(not d.is_processing(), "an idle dashboard is off the process list")
	d.viewport = SubViewport.new()
	d.add_child(d.viewport)
	d._redraw([1, 2, 3])
	check(d.is_processing() and d._frames_left == 4, "a value change puts it back for its frames")
	for i in 6:
		await process_frame
	check(not d.is_processing() and d._frames_left == 0, "its frames done: off the list again")
	d.queue_free()
