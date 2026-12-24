extends SceneTree
## Headless checks of "Streamer slices off the main thread (11-16)" (converter/FORMATS.md). Synthetic, no game files.
## A made-up world (a four-level cell tree over 4 x 4 km: 4 roots, 1,024 level-1 cells, ~8,000 HD sub-chunks with
## cores, three variants, timed units, entity-set and room units, switched-off and warm gates, LOD-keep units, cell
## radii, NaN boxes) and a made-up loader. Along random drives (5-60 m/s, turns, teleports; the hour, the entity sets,
## the rooms near and the gates changing on the way) every update runs from the same state three times: the new pass
## (StreamerTree.tree_pass_fast, the look-ahead leaving the cells' state alone), the old one (QC_OLD_TREE_PASS:
## StreamerTree.tree_pass, the look-ahead's state copied and restored) and the GDScript pass (QC_NATIVE_STREAMER=0),
## and everything they leave is compared: the shown list, the want list's keys in order and their values, the open
## and waiting cells in order (and since when), the variants in order, the stalls, every _st entry's "used" stamp,
## the look-ahead's turn. Skips the native part when the AVM1 library has no tree_pass_fast (not rebuilt).
## Run: Godot --headless --path . --script res://scripts/core/tests/test_streamer_slices_1116.gd

var Streamer: GDScript   # (loaded at run time: streamer.gd needs the Game autoload)
const AB := preload("res://scripts/core/tests/streamer_slices_ab.gd")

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
	print("streamer slices test: start %s" % [OS.get_cmdline_user_args()])
	Streamer = AB.streamer_script()
	var s = Streamer.new()
	if s._tree == null or not s._tree.has_method(&"tree_pass_fast"):
		print("skip: no StreamerTree.tree_pass_fast (scripts/ui/as/bin not rebuilt; class %s, tree %s, methods %s)" % [
			ClassDB.class_exists("StreamerTree"), s._tree, ClassDB.class_get_method_list("StreamerTree", true).map(func(m): return m["name"])])
		s.free()
		quit(0)
		return
	Streamer.predict_every = 1
	var rng := RandomNumberGenerator.new()
	rng.seed = 1116
	print("streamer slices test: building the made-up world")
	var keys := _world(s, rng)
	_drives(s, rng, keys)
	_switch(s)
	s.free()
	print("streamer slices tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)

# -- the made-up world -------------------------------------------------------------------------------------------------

var _nu := 0
func _unit() -> int:
	_nu += 1
	return _nu - 1

static func _box(a: PackedFloat32Array, i: int, lo: Vector3, hi: Vector3) -> void:
	a[i * 6] = lo.x
	a[i * 6 + 1] = lo.y
	a[i * 6 + 2] = lo.z
	a[i * 6 + 3] = hi.x
	a[i * 6 + 4] = hi.y
	a[i * 6 + 5] = hi.z

## Fills the streamer's index fields; returns the entity-set keys.
func _world(s, rng: RandomNumberGenerator) -> PackedStringArray:
	var level := []
	var cbox := []   # [lo, hi]
	var children := []
	var subs := []
	var roots := PackedInt32Array()
	# cells breadth-first from 4 roots of 2 km
	var queue := []
	for x in 2:
		for z in 2:
			queue.append([4, Vector3(x * 2000.0 - 2000.0, 0.0, z * 2000.0 - 2000.0), 2000.0, -1])
	while not queue.is_empty():
		var q: Array = queue.pop_front()
		var ci := level.size()
		level.append(q[0])
		var lo: Vector3 = q[1]
		var size: float = q[2]
		cbox.append([lo, lo + Vector3(size, rng.randf_range(40.0, 300.0), size)])
		children.append([])
		subs.append([])
		if int(q[3]) >= 0:
			children[q[3]].append(ci)
		else:
			roots.append(ci)
		if q[0] > 1:
			var h := size / 2.0
			for x in 2:
				for z in 2:
					queue.append([q[0] - 1, lo + Vector3(x * h, 0.0, z * h), h, ci])
	var nc := level.size()
	s.c_level = PackedByteArray()
	s.c_level.resize(nc)
	s.c_open = PackedByteArray()
	s.c_open.resize(nc)
	s.c_self = PackedInt32Array()
	s.c_self.resize(nc)
	s.c_rad = PackedFloat32Array()
	s.c_rad.resize(nc)
	s.c_aabb = PackedFloat32Array()
	s.c_aabb.resize(nc * 6)
	s.c_ch_off = PackedInt32Array([0])
	s.c_ch = PackedInt32Array()
	s.c_sub_off = PackedInt32Array([0])
	s.c_sub = PackedInt32Array()
	s.c_tm_off = PackedInt32Array([0])
	s.c_tm_u = PackedInt32Array()
	s.c_tm_m = PackedInt32Array()
	var es_keys := PackedStringArray()
	for k in 60:
		es_keys.append("@int%d:room%d" % [k / 4, k % 4] if k < 40 else "set_%d" % k)
	var s_aabb := PackedFloat32Array()
	var s_lbox := PackedFloat32Array()
	var s_core := PackedInt32Array()
	var s_var := PackedInt32Array()
	var s_tm_off := PackedInt32Array([0])
	var s_tm_u := PackedInt32Array()
	var s_tm_m := PackedInt32Array()
	var s_es_off := PackedInt32Array([0])
	var s_es_u := PackedInt32Array()
	var s_es_k := PackedInt32Array()
	var lod_keep := {}
	for ci in nc:
		var lv: int = level[ci]
		s.c_level[ci] = lv
		s.c_open[ci] = 0 if rng.randf() < 0.04 else 1
		s.c_self[ci] = -1 if rng.randf() < 0.08 else _unit()
		if s.c_self[ci] >= 0 and rng.randf() < 0.02:
			lod_keep[s.c_self[ci]] = true
		if (lv == 2 or lv == 4) and rng.randf() < 0.5:
			s.c_rad[ci] = rng.randf_range(100.0, 900.0) if lv == 2 else rng.randf_range(600.0, 2500.0)
		var lo: Vector3 = cbox[ci][0]
		var hi: Vector3 = cbox[ci][1]
		_box(s.c_aabb, ci, lo, hi)
		for ch in children[ci]:
			s.c_ch.append(ch)
		s.c_ch_off.append(s.c_ch.size())
		if lv == 1:
			for k in rng.randi_range(0, 12):
				var si := s_core.size()
				s.c_sub.append(si)
				var a := lo + Vector3(rng.randf_range(0.0, 200.0), 0.0, rng.randf_range(0.0, 200.0))
				var b := a + Vector3(rng.randf_range(5.0, 60.0), rng.randf_range(5.0, 80.0), rng.randf_range(5.0, 60.0))
				s_aabb.resize((si + 1) * 6)
				s_lbox.resize((si + 1) * 6)
				_box(s_aabb, si, a, b)
				if rng.randf() < 0.03:
					s_aabb[si * 6] = NAN
				var g := Vector3(rng.randf_range(0.0, 30.0), 0.0, rng.randf_range(0.0, 30.0))
				_box(s_lbox, si, a - g, b + g)
				if rng.randf() < 0.02:
					s_lbox[si * 6] = NAN
				s_core.append(-1 if rng.randf() < 0.3 else _unit())
				for v in 3:
					s_var.append(-1 if rng.randf() < 0.2 else _unit())
				for t in (rng.randi_range(1, 3) if rng.randf() < 0.15 else 0):
					s_tm_u.append(_unit())
					s_tm_m.append(rng.randi_range(1, 0xFFFFFF))
				s_tm_off.append(s_tm_u.size())
				for e in (rng.randi_range(1, 4) if rng.randf() < 0.25 else 0):
					s_es_u.append(_unit())
					s_es_k.append(rng.randi_range(0, es_keys.size() - 1))
				s_es_off.append(s_es_u.size())
		s.c_sub_off.append(s.c_sub.size())
		for t in (rng.randi_range(1, 2) if rng.randf() < 0.1 and s.c_self[ci] >= 0 else 0):
			s.c_tm_u.append(_unit())
			s.c_tm_m.append(rng.randi_range(1, 0xFFFFFF))
		s.c_tm_off.append(s.c_tm_u.size())
	# hand-over boxes: level-1 cells grown a little, the rest as drawn
	s.c_lbox = s.c_aabb.duplicate()
	for ci in nc:
		if level[ci] == 1:
			for k in 3:
				s.c_lbox[ci * 6 + k] -= 20.0
				s.c_lbox[ci * 6 + 3 + k] += 20.0
	s.s_aabb = s_aabb
	s.s_lbox = s_lbox
	s.s_core = s_core
	s.s_var = s_var
	s.s_tm_off = s_tm_off
	s.s_tm_u = s_tm_u
	s.s_tm_m = s_tm_m
	s.s_es_off = s_es_off
	s.s_es_u = s_es_u
	s.s_es_k = s_es_k
	s.es_keys = es_keys
	s.roots = roots
	s.variants = [0.0, 60.0, 140.0]
	s._nv = 3
	s.open_radius = {1: 130.0, 2: 400.0, 3: 750.0, 4: 1500.0}
	s.far_distance = 3500.0
	s._lod_keep = lod_keep
	s.es_active = {}
	s._room_iid = {}
	for k in es_keys:
		s.es_active[k] = false
		if k.begins_with("@"):
			s._room_iid[k] = k.substr(1, k.rfind(":") - 1)
	s._room_near = {}
	s.u_gate = PackedByteArray()
	s.u_gate.resize(_nu)
	_gates(s, rng)
	print("made-up world: %d cells (%d roots), %d sub-chunks, %d units, %d entity-set keys" % [nc, roots.size(), s_core.size(), _nu, es_keys.size()])
	return es_keys

func _gates(s, rng: RandomNumberGenerator) -> void:
	var g: PackedByteArray = s.u_gate
	for u in g.size():
		var x := rng.randf()
		g[u] = Streamer.GATE_WARM if x < 0.03 else (1 if x < 0.06 else 0)
	s.u_gate = g

# -- the drives ----------------------------------------------------------------------------------------------------------

func _drives(s, rng: RandomNumberGenerator, keys: PackedStringArray) -> void:
	var born := {}
	var t := 50.0
	var pos := Vector3(0.0, 2.0, 0.0)
	var heading := 0.0
	var speed := 30.0
	var n := 0
	var bad := {"old": 0, "gd": 0}
	var first := {"old": "", "gd": ""}
	var stats := {"open": 0, "wait": 0, "stalls": 0, "shown": 0, "wants": 0, "lowered": 0, "pre": 0}
	var t_old := 0
	var t_fast := 0
	var updates := 2400
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--updates="):
			updates = int(a.substr(10))
	for step in updates:
		if step % 200 == 0:
			print("  update %d (%d ms)" % [step, Time.get_ticks_msec()])
		t += 0.1
		s._now = t
		# the drive: turns, speed changes, now and then a teleport (a fast travel) or a stop
		if rng.randf() < 0.01:
			pos = Vector3(rng.randf_range(-1900.0, 1900.0), rng.randf_range(1.0, 120.0), rng.randf_range(-1900.0, 1900.0))
		heading += rng.randf_range(-0.15, 0.15)
		if rng.randf() < 0.02:
			speed = rng.randf_range(5.0, 60.0)
		var vel := Vector3(cos(heading), 0.0, sin(heading)) * speed
		pos += vel * 0.1
		if absf(pos.x) > 2100.0 or absf(pos.z) > 2100.0:
			heading += PI
			pos = pos.clamp(Vector3(-2100.0, -10.0, -2100.0), Vector3(2100.0, 400.0, 2100.0))
		s._vel = vel
		# the world changing on the way
		if step % 97 == 0:
			s.hour = fmod(s.hour + rng.randf_range(0.5, 5.0), 24.0)
		if step % 53 == 0:
			for k in 5:
				s.es_active[keys[rng.randi_range(0, keys.size() - 1)]] = rng.randf() < 0.5
		if step % 31 == 0:
			s._room_near = {}
			for k in rng.randi_range(0, 4):
				s._room_near["int%d" % rng.randi_range(0, 9)] = true
		if step % 401 == 400:
			_gates(s, rng)
		if step % 211 == 0:
			s.open_radius[1] = rng.randf_range(90.0, 160.0)   # (the speed radii)
		var pre := []
		if rng.randf() < 0.2:
			for k in rng.randi_range(1, 20):
				pre.append([rng.randi_range(0, _nu - 1), rng.randf_range(0.0, 3000.0)])
			stats["pre"] += 1
		var snap := AB.snapshot(s)
		var r_old: Array = AB.update(s, "old", pos, pre)
		t_old += int(r_old[0]) + int(r_old[1])
		var res_old := AB.result(s, r_old[2])
		AB.restore(s, snap)
		var r_gd: Array = AB.update(s, "gd", pos, pre)
		var res_gd := AB.result(s, r_gd[2])
		AB.restore(s, snap)
		var r_new: Array = AB.update(s, "fast", pos, pre)
		t_fast += int(r_new[0]) + int(r_new[1])
		var res_new := AB.result(s, r_new[2])
		for m in [["old", res_old], ["gd", res_gd]]:
			var d := AB.diff(m[1], res_new)
			if d != "":
				bad[m[0]] += 1
				if first[m[0]] == "":
					first[m[0]] = "update %d: %s" % [step, d]
		n += 1
		stats["open"] += s._open.size()
		stats["wait"] += s._open_wait.size()
		stats["stalls"] = s.open_stalls.size()
		stats["shown"] += (res_new[0] as Array).size()
		stats["wants"] += s._want_list.size()
		AB.load_step(s, born, t, rng.randf_range(0.2, 0.8), 5.0)
		# a fast travel's release now and then (everything open / waiting / variants forgotten)
		if rng.randf() < 0.005:
			s._open.clear()
			s._sub_vi.clear()
			s._open_wait.clear()
	print("  %d updates: %.0f open, %.1f waiting, %.0f shown, %.0f wanted a update on average; %d stalls; %d with wants before the pass" % [
		n, stats["open"] / float(n), stats["wait"] / float(n), stats["shown"] / float(n), stats["wants"] / float(n), stats["stalls"], stats["pre"]])
	print("  the two passes of an update: old %.3f ms, new %.3f ms on average (this PC, the made-up world)" % [t_old / 1000.0 / n, t_fast / 1000.0 / n])
	check(stats["stalls"] > 0 and stats["wait"] > 0, "cells waited for their children and stalls were counted")
	check(bad["old"] == 0, "the new pass leaves what the old native pass leaves in every update (%d differ; first %s)" % [bad["old"], first["old"]])
	check(bad["gd"] == 0, "the new pass leaves what the GDScript pass leaves in every update (%d differ; first %s)" % [bad["gd"], first["gd"]])

## QC_OLD_TREE_PASS: the streamer takes the old pass when it is set (static switch, read again by load_manifest).
func _switch(s) -> void:
	Streamer.old_tree_pass = true
	check(not s._fast_tree(), "QC_OLD_TREE_PASS=1: the old pass")
	Streamer.old_tree_pass = false
	check(s._fast_tree(), "by default: tree_pass_fast")
