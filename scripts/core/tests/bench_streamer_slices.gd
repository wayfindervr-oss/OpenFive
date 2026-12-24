extends SceneTree
## Desktop bench and check of the streamer's tree / look-ahead passes on the real world index (gamedata/quest; skips
## without it): a drive along gamedata/vehicles/routes/freeway_west.json at --speed (m/s, default 45) with a made-up
## loader (a wanted unit loads 0.4 s after its first want, an unwanted one goes after 5 s), 10 updates a second, each
## the view's pass and _update_b's look-ahead pass (at every update: predict_every 1). Every update runs from the same
## state in the old mode (QC_OLD_TREE_PASS) and the new (tree_pass_fast), in turn first, and compares everything they
## leave (streamer_slices_ab.gd); every --gd-every'th update the GDScript pass too. Prints both modes' times.
## Run: Godot --headless --path . --script res://scripts/core/tests/bench_streamer_slices.gd -- [--speed=45] [--steps=600] [--gd-every=25]

var Streamer: GDScript   # (loaded at run time: streamer.gd needs the Game autoload)
const AB := preload("res://scripts/core/tests/streamer_slices_ab.gd")
const ROUTE := "res://gamedata/vehicles/routes/freeway_west.json"

func _init() -> void:
	_run.call_deferred()

static func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.substr(name.length() + 3)
	return def

func _route() -> PackedVector3Array:
	var out := PackedVector3Array()
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(ROUTE))
	if d is Dictionary:
		for p in d["points_gta"]:
			out.append(Vector3(float(p[0]), float(p[2]) + 1.5, -float(p[1])))
	return out

static func _at(path: PackedVector3Array, dist: float) -> Vector3:
	var acc := 0.0
	for i in path.size() - 1:
		var l := path[i].distance_to(path[i + 1])
		if acc + l >= dist:
			return path[i].lerp(path[i + 1], (dist - acc) / maxf(l, 0.001))
		acc += l
	return path[path.size() - 1]

func _run() -> void:
	print("[bench_streamer] args %s" % [OS.get_cmdline_user_args()])
	Streamer = AB.streamer_script()
	if not FileAccess.file_exists(Streamer.ROOT + "/index.bin") or not FileAccess.file_exists(ROUTE):
		print("[bench_streamer] skip: no gamedata")
		quit(0)
		return
	var s = Streamer.new()
	if not s.load_manifest() or s._tree == null or not s._tree.has_method(&"tree_pass_fast"):
		print("[bench_streamer] no manifest or no StreamerTree.tree_pass_fast (AVM1 library not rebuilt)")
		quit(1)
		return
	Streamer.predict_every = 1
	var speed := float(_arg("speed", "45"))
	var steps := int(_arg("steps", "600"))
	var gd_every := int(_arg("gd-every", "25"))
	var path := _route()
	var tm := {"old": [PackedFloat64Array(), PackedFloat64Array()], "fast": [PackedFloat64Array(), PackedFloat64Array()]}
	var born := {}
	var t := 100.0
	var mismatches := 0
	var gd_checked := 0
	var gd_bad := 0
	for i in steps:
		t += 0.1
		s._now = t
		var cam := _at(path, speed * 0.1 * i)
		var nxt := _at(path, speed * 0.1 * (i + 1))
		s._vel = (nxt - cam) / 0.1
		var snap := AB.snapshot(s)
		var order := ["old", "fast"] if i % 2 == 0 else ["fast", "old"]
		var res := {}
		for k in order.size():
			if k > 0:
				AB.restore(s, snap)
			var r: Array = AB.update(s, order[k], cam)
			tm[order[k]][0].append(r[0] / 1000.0)
			tm[order[k]][1].append(r[1] / 1000.0)
			res[order[k]] = AB.result(s, r[2])
		var bad := AB.diff(res["old"], res["fast"])
		if bad != "":
			mismatches += 1
			if mismatches <= 10:
				print("[bench_streamer] MISMATCH step %d: %s" % [i, bad])
		if gd_every > 0 and i % gd_every == 0:
			var keep := AB.snapshot(s)
			AB.restore(s, snap)
			var rg: Array = AB.update(s, "gd", cam)
			var bg := AB.diff(AB.result(s, rg[2]), res["fast"])
			gd_checked += 1
			if bg != "":
				gd_bad += 1
				print("[bench_streamer] GDScript differs at step %d: %s" % [i, bg])
			AB.restore(s, keep)
		AB.load_step(s, born, t, 0.4, 5.0)
		if i % 100 == 0:
			print("[bench_streamer] step %d: st %d, wants %d, open %d, sub_vi %d, shown %d" % [i, s._st.size(), s._want_list.size(), s._open.size(), s._sub_vi.size(), (res["fast"][0] as Array).size()])
	var c: PackedInt64Array = s._tree.tree_pass_fast(s, _at(path, 0.0), [], false)
	for m in ["old", "fast"]:
		var a: PackedFloat64Array = tm[m][0]
		var b: PackedFloat64Array = tm[m][1]
		print("[bench_streamer] %s: view pass mean %.3f p95 %.3f max %.3f ms | look-ahead mean %.3f p95 %.3f max %.3f ms" % [
			m, _mean(a), _pct(a, 95), _pct(a, 100), _mean(b), _pct(b, 95), _pct(b, 100)])
	print("[bench_streamer] %d updates at %.0f m/s: %d mismatches old / new; GDScript checked %d, %d differ; last pass counters %s" % [steps, speed, mismatches, gd_checked, gd_bad, c])
	s.free()
	quit(1 if mismatches > 0 or gd_bad > 0 else 0)

static func _mean(a: PackedFloat64Array) -> float:
	var x := 0.0
	for v in a:
		x += v
	return x / maxf(a.size(), 1)

static func _pct(a: PackedFloat64Array, p: float) -> float:
	var b := a.duplicate()
	b.sort()
	return b[clampi(int(ceil(p / 100.0 * b.size())) - 1, 0, b.size() - 1)] if b.size() > 0 else 0.0
