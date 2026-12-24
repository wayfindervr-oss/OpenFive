extends SceneTree
## Headless checks of main-thread round 7 (11-16; converter/FORMATS.md "Main-thread round 7 (11-16)"). Synthetic, no
## game files.
##  * the streamed interiors' 0.5 s pass on kept keys, centres and radii (QuestInteriors._streamed_lights_kept;
##    QC_OLD_INTERIOR_LIGHT_SCAN): the same light roots made and freed in the same order, the same names, the same volume
##    lists, as the pass over the streamer's lists, along random drives past 500 synthetic interiors, with the story
##    layers' list replaced, grown and emptied on the way.
##  * the world-point brains' scan by script groups (ScriptBrains._inside_points; QC_OLD_BRAIN_POINTS): the same threads
##    started in the same order with the same arguments, the same points armed, along random walks past 600 synthetic
##    points of 40 scripts, with threads ending, brain sets switched and the point list replaced and grown.
##  * the story log from thread ids and states (ScriptHost._story_log_ids; QC_OLD_STORY_LOG): the same log lines in the
##    same order on the same frames as from every thread's row, over 3,000 frames of a made-up VM whose threads start,
##    end and error.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_main_thread7_1116.gd

const QuestInteriorsScript := preload("res://scripts/world/quest_interiors.gd")
const ScriptBrainsScript := preload("res://scripts/script_vm/script_brains.gd")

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
	_interior_scan()
	_brain_points()
	_story_log()
	print("main-thread round 7 tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)

# -- the streamed interiors' pass ---------------------------------------------------------------------------------------

## A stand-in for the streamer's interior lists (interiors(), extra_interiors, all_interiors()).
class FakeStreamer extends Node3D:
	var base: Array = []
	var extra_interiors: Array = []
	func interiors() -> Array:
		return base
	func all_interiors() -> Array:
		return interiors() if extra_interiors.is_empty() else interiors() + extra_interiors

static func _entry(rng: RandomNumberGenerator, id: String, near: Vector3) -> Dictionary:
	var c := near + Vector3(rng.randf_range(-900.0, 900.0), rng.randf_range(-20.0, 60.0), rng.randf_range(-900.0, 900.0))
	var lights: Array = []
	for k in rng.randi_range(0, 30):
		lights.append({"pos": [c.x + rng.randf_range(-15, 15), c.y + rng.randf_range(-3, 3), c.z + rng.randf_range(-15, 15)],
			"dir": [0.0, -1.0, 0.0], "colour": [1.0, 0.9, 0.8], "intensity": rng.randf_range(0.0, 4.0),
			"falloff": rng.randf_range(0.02, 12.0), "type": 2 if rng.randf() < 0.3 else 1, "cone_outer": 45.0,
			"hours": rng.randi_range(0, 0xFFFFFF)})
	var e := {"id": id, "name": "mlo_" + id, "centre": [c.x, c.y, c.z], "lights": lights}
	if rng.randf() < 0.8:
		e["radius"] = rng.randf_range(20.0, 140.0)   # (else the 60 m default)
	return e

## The pass's observable result: [key, root name, real lights, volume count] of every light root, in creation order.
static func _state(qi: Node) -> Array:
	var out: Array = []
	var loaded: Dictionary = qi.get("_loaded")
	var extra: Dictionary = qi.get("_extra")
	for key in loaded:
		var rn: Node = loaded[key]
		var n := 0
		for c in rn.get_children():
			if c is Light3D:
				n += 1
		# (a root whose name was taken by one queued for deletion gets an engine-made "@Node3D@<n>" name from a counter
		# both worlds share: compared by the rule's own names only)
		var nm := String(rn.name)
		out.append([key, nm if nm.begins_with("StreamedLights_") else "(auto)", n, (extra.get(key, []) as Array).size()])
	return out

func _interior_scan() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 1116
	var base: Array = []
	for i in 500:
		base.append(_entry(rng, str(i), Vector3.ZERO))
	var story_a: Array = []
	for i in 12:
		story_a.append(_entry(rng, "story%d" % i, Vector3.ZERO))
	var story_b: Array = story_a.slice(0, 6)
	# two worlds stepped side by side: the old pass and the kept one
	var worlds: Array = []
	for old in [true, false]:
		var parent := Node3D.new()
		root.add_child(parent)
		var st := FakeStreamer.new()
		st.base = base
		parent.add_child(st)
		var qi: Node3D = QuestInteriorsScript.new()
		qi.set("_light_hour", 21)
		parent.add_child(qi)
		worlds.append([qi, st, old])
	var steps := 0
	var same := 0
	var made := 0
	var p := Vector3.ZERO
	var heading := Vector3(1, 0, 0.3).normalized()
	var max_loaded := 0
	for step in 3000:
		# a drive: 17 m a pass (35 m/s), turning now and then, a jump (a fast travel) at times
		if rng.randf() < 0.05:
			heading = heading.rotated(Vector3.UP, rng.randf_range(-1.2, 1.2))
		p += heading * 17.0
		if rng.randf() < 0.004 or p.length() > 1000.0:
			p = Vector3(rng.randf_range(-800, 800), 0, rng.randf_range(-800, 800))
		# the story layers' list: replaced, grown in place, emptied
		var ev := step % 400
		for w in worlds:
			var st: FakeStreamer = w[1]
			if ev == 100:
				st.extra_interiors = story_a
			elif ev == 200:
				st.extra_interiors = story_b
			elif ev == 300:
				st.extra_interiors = []
		if ev == 250:
			story_b.append(_entry(rng, "late%d" % step, p))   # (the same array grows: both see it)
		var states: Array = []
		for w in worlds:
			QuestInteriorsScript.OLD_SCAN = w[2]
			(w[0] as Node).call("_streamed_lights", w[1], p)
			states.append(_state(w[0]))
		QuestInteriorsScript.OLD_SCAN = false
		steps += 1
		if states[0] == states[1]:
			same += 1
		elif same == steps - 1:
			printerr("first difference at pass %d:\n  old  %s\n  kept %s" % [step, str(states[0]), str(states[1])])
		max_loaded = maxi(max_loaded, (states[1] as Array).size())
		made = maxi(made, int(worlds[1][0].get("_loaded").size()))
	var kept: Node = worlds[1][0]
	check(same == steps, "interior pass: kept keys give the same light roots, names and volumes in %d of %d passes" % [same, steps])
	check(max_loaded > 0, "interior pass: the drive came within range of interiors (at most %d at once)" % max_loaded)
	check(int(kept.get("scan_rebuilds")) >= 4 and int(kept.get("scan_rebuilds")) < 40,
		"interior pass: the kept lists made again only when a list was replaced or grew (%d times)" % int(kept.get("scan_rebuilds")))
	# the cost of one pass, old against kept (no light made: far from everything)
	var far := Vector3(50000, 0, 50000)
	for w in worlds:
		QuestInteriorsScript.OLD_SCAN = w[2]
		(w[0] as Node).call("_streamed_lights", w[1], far)
	var us := [0, 0]
	for k in 2:
		var w: Array = worlds[k]
		QuestInteriorsScript.OLD_SCAN = w[2]
		var t0 := Time.get_ticks_usec()
		for i in 50:
			(w[0] as Node).call("_streamed_lights", w[1], far)
		us[k] = (Time.get_ticks_usec() - t0) / 50
	QuestInteriorsScript.OLD_SCAN = false
	print("     a pass over %d interiors: %d us as before, %d us kept" % [base.size() + (worlds[1][1] as FakeStreamer).extra_interiors.size(), us[0], us[1]])
	check(us[1] < us[0], "interior pass: the kept pass is cheaper (%d against %d us)" % [us[1], us[0]])
	for w in worlds:
		(w[0] as Node).get_parent().queue_free()

# -- the world-point brains ---------------------------------------------------------------------------------------------

class FakeVM extends RefCounted:
	var frame := 0
	var next_tid := 1
	var started: Array = []   ## [frame, script, args]
	var alive := {}
	func start_thread(nm: String, args: Array) -> int:
		started.append([frame, nm, args.duplicate()])
		next_tid += 1
		alive[next_tid - 1] = true
		return next_tid - 1

class FakeHost extends RefCounted:
	var vm := FakeVM.new()
	var story_log := false
	func thread_exists(tid: int) -> bool:
		return vm.alive.has(tid)
	func slog(_s: String, _lvl: int = 0) -> void:
		pass

## ScriptBrains with the player's place handed in (no scene, no natives).
class TestBrains extends ScriptBrainsScript:
	var me_pos := Vector3.ZERO
	var old := false
	func _player_gta() -> Vector3:
		return me_pos

static func _brain_state(b: RefCounted, n: int) -> Array:
	var armed := PackedByteArray()
	armed.resize(n)
	var pa: Dictionary = b.get("_point_armed")
	for i in n:
		armed[i] = 1 if pa.get(i, true) else 0
	var thr: Dictionary = b.get("_point_threads")
	var ks: Array = thr.keys()
	ks.sort()
	var tl: Array = []
	for k in ks:
		tl.append([k, thr[k]])
	return [armed, tl, ((b.get("host") as FakeHost).vm as FakeVM).started.duplicate(true)]

func _brain_points() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 11160
	var scripts: Array = []
	for s in 40:
		scripts.append("brain_%02d" % s)
	var points: Array = []
	for i in 600:
		var sc: String = scripts[rng.randi_range(0, 39)] if rng.randf() < 0.85 else "unregistered_%d" % rng.randi_range(0, 9)
		points.append({"script": sc, "pos": Vector3(rng.randf_range(-1500, 1500), rng.randf_range(-1500, 1500), rng.randf_range(0, 80)),
			"flags": rng.randi_range(0, 3)})
	var brains: Array = []
	for old in [true, false]:
		var h := FakeHost.new()
		var b: TestBrains = TestBrains.new(h)
		b.old = old
		for s in 36:   # (four of the forty scripts never registered)
			b.world_brains[scripts[s]] = {"name": String(scripts[s]).to_upper(), "range": [5.0, 20.0, 50.0, 120.0, 300.0][s % 5],
				"set": 1 if s % 7 != 0 else 8}
		b._points = points
		b._points_loaded = true
		brains.append(b)
	var steps := 0
	var same := 0
	var p := Vector3.ZERO
	var heading := Vector3(1, 0.4, 0).normalized()
	var fired := 0
	for step in 6000:
		if rng.randf() < 0.05:
			heading = heading.rotated(Vector3(0, 0, 1), rng.randf_range(-1.5, 1.5))
		p += heading * rng.randf_range(0.0, 9.0)
		if rng.randf() < 0.002 or Vector2(p.x, p.y).length() > 1600.0:
			p = Vector3(rng.randf_range(-1200, 1200), rng.randf_range(-1200, 1200), 20.0)
		var kill_draw := rng.randf()
		var set_draw := rng.randf()
		for b in brains:
			var tb: TestBrains = b
			var h: FakeHost = tb.host
			tb.me_pos = p
			h.vm.frame = step
			# threads end now and then (the same ones in both: the oldest alive)
			if kill_draw < 0.08 and not h.vm.alive.is_empty():
				var ks: Array = h.vm.alive.keys()
				ks.sort()
				h.vm.alive.erase(ks[0])
			if set_draw < 0.002:
				tb.enabled_sets = 1 if tb.enabled_sets == 0 else 0
			if step == 3000:
				tb._points = points.duplicate()   # (another list: grouped again)
			if step == 4500:
				(tb._points as Array).append({"script": scripts[3], "pos": p + Vector3(2, 0, 0), "flags": 1})   # (grown in place)
			ScriptBrainsScript.OLD_POINTS = tb.old
			tb.tick()
		ScriptBrainsScript.OLD_POINTS = false
		if step % SCAN_CHECK == 0:
			steps += 1
			var a := _brain_state(brains[0], (brains[0] as TestBrains)._points.size())
			var c := _brain_state(brains[1], (brains[1] as TestBrains)._points.size())
			if a == c:
				same += 1
			elif same == steps - 1:
				printerr("brains: first difference at frame %d" % step)
	fired = ((brains[1] as TestBrains).host as FakeHost).vm.started.size()
	check(same == steps, "brain points: the same threads, arguments, order and armed points in %d of %d checks" % [same, steps])
	check(fired > 20, "brain points: the walk started %d brain threads" % fired)
	check(int((brains[1] as TestBrains).grp_rebuilds) == 3, "brain points: grouped again only for another or a grown list (%d)" % int((brains[1] as TestBrains).grp_rebuilds))
	# the cost of one scan, as before and grouped (600 points, nothing in range)
	var us := [0, 0]
	for k in 2:
		var tb: TestBrains = brains[k]
		tb.me_pos = Vector3(90000, 90000, 0)
		ScriptBrainsScript.OLD_POINTS = tb.old
		var t0 := Time.get_ticks_usec()
		for i in 100:
			(tb.host as FakeHost).vm.frame = i * 10
			tb.tick()
		us[k] = (Time.get_ticks_usec() - t0) / 100
	ScriptBrainsScript.OLD_POINTS = false
	print("     a scan of %d points: %d us as before, %d us grouped" % [points.size(), us[0], us[1]])
	check(us[1] < us[0], "brain points: the grouped scan is cheaper (%d against %d us)" % [us[1], us[0]])

const SCAN_CHECK := 10

# -- the story log ------------------------------------------------------------------------------------------------------

## The native VM's thread accessors over made-up threads.
class FakeThreadsVM extends RefCounted:
	var frame := 0
	var names := {}    ## tid -> name
	var states := {}   ## tid -> state (3: errored)
	var calls := 0     ## (cost) accessor calls
	func thread_ids() -> PackedInt64Array:
		calls += 1
		var out := PackedInt64Array()
		for t in names:
			out.append(t)
		return out
	func thread_name(t: int) -> String:
		calls += 1
		return names[t]
	func thread_state(t: int) -> int:
		calls += 1
		return states[t]
	func thread_error(t: int) -> String:
		calls += 1
		return "error in %s at 0x%X" % [names[t], t * 37]
	func thread_insns(t: int) -> int:
		calls += 1
		return t * 1000 + frame
	func thread_pc(t: int) -> int:
		calls += 1
		return t * 16

## The GameLog node ScriptHost.slog writes to: the lines of the host being stepped.
class LogSink extends Node:
	var lines: Array = []
	func write(msg: String) -> void:
		lines.append(msg)

func _story_log() -> void:
	var sink := LogSink.new()
	sink.name = "GameLog"
	root.add_child(sink)
	var rng := RandomNumberGenerator.new()
	rng.seed = 111616
	var hosts: Array = []
	for old in [true, false]:
		var h: ScriptHost = ScriptHost.new(false, "user://qc_no_scripts")
		h.vm = FakeThreadsVM.new()
		h.native_vm = true
		hosts.append([h, old, []])
	var next := 1
	var mission_names := ["prologue1", "armenian1", "family1"]
	for f in 3000:
		# the threads change: one starts, one ends, one errors (an errored one may linger, then end)
		var ev := rng.randf()
		var start_name := ""
		var end_pick := -1
		var err_pick := -1
		if ev < 0.06:
			start_name = mission_names[rng.randi_range(0, 2)] if rng.randf() < 0.2 else "script_%d" % rng.randi_range(0, 60)
		elif ev < 0.11:
			end_pick = rng.randi_range(0, 1000)
		elif ev < 0.13:
			err_pick = rng.randi_range(0, 1000)
		for hh in hosts:
			var vm: FakeThreadsVM = (hh[0] as ScriptHost).vm
			vm.frame = f
			if start_name != "":
				vm.names[next] = start_name
				vm.states[next] = 1
			var ks: Array = vm.names.keys()
			if end_pick >= 0 and not ks.is_empty():
				var t: int = ks[end_pick % ks.size()]
				vm.names.erase(t)
				vm.states.erase(t)
			if err_pick >= 0 and not ks.is_empty():
				vm.states[ks[err_pick % ks.size()]] = 3
		if start_name != "":
			next += 1
		for hh in hosts:
			ScriptHost.OLD_STORY_LOG = hh[1]
			sink.lines = hh[2]
			(hh[0] as ScriptHost)._story_log(1.0 / 45.0)
		ScriptHost.OLD_STORY_LOG = false
	var a: Array = hosts[0][2]
	var b: Array = hosts[1][2]
	var first := -1
	for i in mini(a.size(), b.size()):
		if a[i] != b[i]:
			first = i
			break
	if first >= 0:
		printerr("story log: first difference at line %d:\n  old  %s\n  ids  %s" % [first, a[first], b[first]])
	check(a == b, "story log: the same %d lines in the same order (%d from ids)" % [a.size(), b.size()])
	var starts := a.filter(func(s): return String(s).ends_with(" started")).size()
	var ends := a.filter(func(s): return String(s).ends_with(" ended")).size()
	var errs := a.filter(func(s): return String(s).contains(" errored: ")).size()
	var stat := a.filter(func(s): return String(s).contains(" threads, missions ")).size()
	check(starts > 50 and ends > 50 and errs > 10 and stat > 5, "story log: %d started, %d ended, %d errored, %d status lines" % [starts, ends, errs, stat])
	var c0: int = ((hosts[0][0] as ScriptHost).vm as FakeThreadsVM).calls
	var c1: int = ((hosts[1][0] as ScriptHost).vm as FakeThreadsVM).calls
	print("     calls into the VM over 3,000 frames: %d from rows, %d from ids" % [c0, c1])
	check(c1 * 2 < c0, "story log: under half the calls into the VM (%d against %d)" % [c1, c0])
	for hh in hosts:
		(hh[0] as ScriptHost).free()
	sink.queue_free()
