extends SceneTree
## Main-thread round 4 (11-10): the engine sound's grain loop as a native (QcEngineSynth, scripts/script_vm/native/
## src/qc_engine_synth.cpp) against the script's own loop (GtaEngineAudio._render_voice / _next_grain), on synthetic
## banks (no game data): the same buffers sample for sample (compared as bytes) and the same playback state after
## every block, over
##   * a rev sweep up and down through the banks (grain to grain, the jumps' cross-fades, the far jumps),
##   * held revs inside a granular loop (the loop followed) and between loops,
##   * the idle banks' random cycle order (the script's randi(): the same global generator, seeded alike),
##   * the rev limiter's play / skip grains, a voice at zero gain skipped, block sizes from 1 to 4096 frames,
##   * engine and exhaust banks into their own buffers.
## And what it buys: the time of a second of audio both ways.
## Run: Godot --headless --path . --script res://scripts/audio/tests/test_engine_synth_native.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## A synthetic bank: a rev sweep lo..hi Hz of `cycles` engine cycles (each one grain), harmonics and a little noise.
func _bank(rng: RandomNumberGenerator, lo: float, hi: float, cycles: int, loops: Array) -> Dictionary:
	var pcm := PackedFloat32Array()
	var g := PackedFloat32Array()
	var pos := 0
	for c in cycles:
		var hz := lo + (hi - lo) * float(c) / float(cycles - 1) + rng.randf_range(-0.4, 0.4)
		var n := int(round(48000.0 / hz))
		g.append(float(pos))
		g.append(hz)
		for i in n:
			var ph := TAU * float(i) / float(n)
			pcm.append(0.5 * sin(ph) + 0.25 * sin(ph * 2.0 + 0.3) + 0.1 * sin(ph * 5.0) + rng.randf_range(-0.02, 0.02))
		pos += n
	pcm.append(0.0)
	pcm.append(0.0)
	var count := g.size() / 2
	var loop_next := PackedInt32Array()
	var loop_lo := PackedFloat32Array()
	var loop_hi := PackedFloat32Array()
	loop_next.resize(count)
	loop_lo.resize(count)
	loop_hi.resize(count)
	loop_next.fill(-1)
	for lp in loops:
		var l := INF
		var h := -INF
		for j in lp:
			l = minf(l, g[int(j) * 2 + 1])
			h = maxf(h, g[int(j) * 2 + 1])
		for q in lp.size():
			loop_next[int(lp[q])] = int(lp[(q + 1) % lp.size()])
			loop_lo[int(lp[q])] = l
			loop_hi[int(lp[q])] = h
	return {"pcm": pcm, "grains": g, "n": count, "loop_next": loop_next, "loop_lo": loop_lo, "loop_hi": loop_hi}

func _voice(b: Dictionary, role: String) -> Dictionary:
	return {"role": role, "pcm": b["pcm"], "grains": b["grains"], "n": b["n"],
		"kind": "idle" if role.ends_with("idle") else ("decel" if role.ends_with("decel") else "accel"),
		"exhaust": role.begins_with("exhaust"), "base_db": 0.0,
		"gi": 0, "pos": 0.0, "xf_p": 0.0, "xf_step": 1.0, "xf_left": 0, "xf_len": 1, "lim": 0, "gain": 0.0,
		"loop_next": b["loop_next"], "loop_lo": b["loop_lo"], "loop_hi": b["loop_hi"]}

func _engine(E: GDScript, banks: Dictionary, native: bool, play: int, skip: int) -> Node:
	var e: Node = E.new()
	var voices: Array = []
	for role in ["engine_accel", "exhaust_accel", "engine_decel", "exhaust_decel", "engine_idle", "exhaust_idle"]:
		voices.append(_voice(banks[role], role))
	e.set("_voices", voices)
	e.set("_limit_play", play)
	e.set("_limit_skip", skip)
	var z := PackedFloat32Array()
	z.resize(voices.size())
	e.set("_gain_next", z.duplicate())
	e.set("_gain_pub", z.duplicate())
	e.set("_gain_work", z.duplicate())
	if native:
		e.call("_make_native")
	return e

func _set_state(e: Node, gains: PackedFloat32Array, hz: float, hz_idle: float, limiter: bool) -> void:
	e.set("_gain_pub", gains.duplicate())
	e.set("_pub_hz", hz)
	e.set("_pub_hz_idle", hz_idle)
	e.set("_pub_limiter", limiter)

func _state_of(e: Node, vi: int) -> Array:
	var nat: RefCounted = e.get("_native")
	if nat != null:
		return nat.call("get_state", vi)
	var v: Dictionary = (e.get("_voices") as Array)[vi]
	return [int(v["gi"]), float(v["pos"]), float(v["xf_p"]), float(v["xf_step"]), int(v["xf_left"]), int(v["xf_len"]), int(v["lim"])]

func _run() -> void:
	var E: GDScript = load("res://scripts/audio/engine_granular.gd")
	if not ClassDB.class_exists(&"QcEngineSynth"):
		print("SKIP: this build of the script VM's library has no QcEngineSynth (scripts/script_vm/native/build.ps1)")
		print("test_engine_synth_native: 0 failures")
		quit(0)
		return
	check(not bool(E.get("OLD_SYNTH")) or OS.get_environment("QC_OLD_ENGINE_SYNTH") == "1", "the native loop is the default (QC_OLD_ENGINE_SYNTH=1: the script's)")
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261110
	var banks := {}
	for role in ["engine_accel", "exhaust_accel", "engine_decel", "exhaust_decel"]:
		banks[role] = _bank(rng, 14.0, 110.0, 180, [[20, 21, 22, 23], [60, 61, 62], [120, 121, 122, 123, 124, 125], [170, 171]])
	banks["engine_idle"] = _bank(rng, 13.0, 14.0, 9, [])
	banks["exhaust_idle"] = _bank(rng, 13.0, 14.0, 2, [])   # (two cycles: the n < 3 branch)
	var total := 0
	var same := 0
	var same_state := 0
	var blocks := 0
	var jumps := 0
	var nonzero := 0
	for pass_i in 3:
		var play := [0, 6, 3][pass_i] as int
		var skip := [0, 2, 0][pass_i] as int
		var a := _engine(E, banks, false, play, skip)
		var b := _engine(E, banks, true, play, skip)
		check(a.get("_native") == null and b.get("_native") != null, "pass %d: one engine on the script's loop, one on the native" % pass_i)
		var ra := RandomNumberGenerator.new()
		ra.seed = 77 + pass_i
		# the schedule: [blocks, hz from, hz to, limiter, gains]
		var full := PackedFloat32Array([0.8, 0.7, 0.3, 0.2, 0.5, 0.4])
		var no_decel := PackedFloat32Array([0.9, 0.6, 0.0, 0.000005, 0.25, 0.0])
		var sched := [
			[40, 14.0, 14.0, false, full], [120, 14.0, 108.0, false, full], [30, 108.0, 108.0, true, full],
			[90, 108.0, 20.0, false, no_decel], [25, 61.0, 61.0, false, full], [25, 15.0, 100.0, false, full],
			[25, 100.0, 15.5, true, no_decel], [40, 16.2, 16.2, false, full], [30, 96.0, 97.0, true, full]]
		var ok := true
		var ok_state := true
		for seg in sched:
			for k in int(seg[0]):
				var hz := lerpf(float(seg[1]), float(seg[2]), float(k) / float(maxi(int(seg[0]) - 1, 1)))
				var n := [1, 7, 256, 300, 1024, 4096, 33, 512][ra.randi() % 8] as int
				_set_state(a, seg[4], hz, 13.5, bool(seg[3]))
				_set_state(b, seg[4], hz, 13.5, bool(seg[3]))
				var gi0 := int(_state_of(a, 0)[0])
				seed(1000 + blocks)
				var pa: Array = a.call("synth_split", n)
				seed(1000 + blocks)
				var pb: Array = b.call("synth_split", n)
				blocks += 1
				total += n * 2
				for c in 2:
					var xa: PackedByteArray = (pa[c] as PackedVector2Array).to_byte_array()
					var xb: PackedByteArray = (pb[c] as PackedVector2Array).to_byte_array()
					if xa == xb and xa.size() == n * 8:
						same += n
					else:
						ok = false
				for v in (pa[0] as PackedVector2Array):
					if v.x != 0.0:
						nonzero += 1
				for vi in 6:
					if _state_of(a, vi) == _state_of(b, vi):
						same_state += 1
					else:
						ok_state = false
				if absi(int(_state_of(a, 0)[0]) - gi0) > 1:
					jumps += 1
		check(ok, "pass %d (limiter %d / %d): every block's engine and exhaust buffers the same bytes" % [pass_i, play, skip])
		check(ok_state, "pass %d: every voice's playback state the same after every block" % pass_i)
		a.free()
		b.free()
	check(same == total, "%d of %d frames identical over %d blocks" % [same, total, blocks])
	check(jumps > 20 and nonzero > total / 8, "the schedule exercised it: %d grain jumps, %d non-zero frames" % [jumps, nonzero])
	# a bank the native refuses leaves the engine on the script's loop
	var bad := banks.duplicate()
	bad["exhaust_idle"] = {"pcm": PackedFloat32Array([0.0, 0.0, 0.0]), "grains": PackedFloat32Array([0.0, 13.0]), "n": 1,
		"loop_next": PackedInt32Array([-1]), "loop_lo": PackedFloat32Array([0.0]), "loop_hi": PackedFloat32Array([0.0])}
	var eb := _engine(E, bad, true, 0, 0)
	check(eb.get("_native") == null, "a one-grain bank: the native refuses it, the engine stays on the script's loop")
	eb.free()
	# the cost of a second of audio (six voices)
	var ta := _engine(E, banks, false, 6, 2)
	var tb := _engine(E, banks, true, 6, 2)
	var g6 := PackedFloat32Array([0.8, 0.7, 0.3, 0.2, 0.5, 0.4])
	var us := [0, 0]
	for i in 2:
		var e: Node = [ta, tb][i]
		var t0 := Time.get_ticks_usec()
		for k in 94:
			_set_state(e, g6, 20.0 + float(k), 13.5, false)
			e.call("synth_split", 512)
		us[i] = Time.get_ticks_usec() - t0
	print("     one second of audio (94 blocks of 512, six voices): script %.1f ms, native %.2f ms (%.0f x)" % [us[0] / 1000.0, us[1] / 1000.0, float(us[0]) / maxf(float(us[1]), 1.0)])
	check(us[1] * 5 < us[0], "the native is at least 5 x cheaper than the script's loop")
	ta.free()
	tb.free()
	print("test_engine_synth_native: %d failures" % fails)
	quit(1 if fails > 0 else 0)
