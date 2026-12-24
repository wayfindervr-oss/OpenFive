extends SceneTree
## Headless checks of the GPU governor (scripts/core/gpu_governor.gd): its arguments, the eye-buffer region a scale
## draws into, and the loop against a modelled GPU (a fixed part + a part per pixel, measured two frames late, as the
## renderer's timestamps arrive): fast down, slow up, no hunting, the floor, the far-shadow lever only at the floor and
## given back first. Synthetic: no game data, no GPU.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_gpu_governor.gd

const Gov := preload("res://scripts/core/gpu_governor.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

## A modelled eye frame: `fixed` ms whatever the resolution (binning, vertex work, the compositor) + `pix` ms at the
## player's full render scale, scaling with the area; each far-shadow level takes `shadow_ms` off; the loop sees each
## frame's time DELAY frames later. Deterministic noise of +-`noise` ms.
class Sim:
	const DELAY := 2
	var loop: Gov.Loop
	var fixed := 9.0
	var pix := 9.0
	var shadow_ms := 0.6
	var noise := 0.0
	var queue: Array[float] = []
	var frame := 0
	var true_ms := 0.0
	var worst_after := 0.0   ## the worst true GPU time since mark()
	var changes := 0
	var scale_lo := 1.0
	var shadow_seen_above_floor := false
	var scale_rose_with_shadow := false
	## the mono far field's gain at each level of loop.mono_steps (ms)
	var mono_gain: Array[float] = [0.0, 1.5, 3.0, 4.5]
	var res_moved_before_mono_max := false
	var mono_back_before_scale := false

	func gpu() -> float:
		var n := noise * sin(float(frame) * 1.7) if noise > 0.0 else 0.0
		var m := mono_gain[mini(loop.mono_level, mono_gain.size() - 1)] if loop.use_mono else 0.0
		return fixed + pix * loop.scale * loop.scale - shadow_ms * loop.shadow_level - m + n

	func run(frames: int) -> void:
		for i in frames:
			frame += 1
			true_ms = gpu()
			worst_after = maxf(worst_after, true_ms)
			queue.append(true_ms)
			var before_scale := loop.scale
			var before_sh := loop.shadow_level
			var before_mono := loop.mono_level
			if queue.size() > DELAY:
				if loop.step(queue.pop_front()):
					changes += 1
			scale_lo = minf(scale_lo, loop.scale)
			if loop.shadow_level > 0 and loop.scale > loop.floor_rel + 0.001:
				shadow_seen_above_floor = true
			if loop.scale > before_scale and before_sh > 0:
				scale_rose_with_shadow = true
			if loop.use_mono and loop.scale < before_scale and before_mono < loop.mono_steps.size() - 1:
				res_moved_before_mono_max = true
			if loop.use_mono and loop.mono_level < before_mono and loop.scale < 1.0:
				mono_back_before_scale = true

	func mark() -> void:
		worst_after = 0.0
		changes = 0

func make(target := 18.0, floor_rel := 0.78) -> Sim:
	var s := Sim.new()
	s.loop = Gov.Loop.new()
	s.loop.target_ms = target
	s.loop.floor_rel = floor_rel
	return s

## (run on the first frame: quitting from _init crashes the headless exit)
func _process(_delta: float) -> bool:
	# --- the arguments ---
	var none := PackedStringArray(["--world=quest"])
	var off := PackedStringArray(["--frame-lock=45", "--no-gpu-governor"])
	check(not Gov.wanted(none, 0), "off without Frame Pacing")
	check(Gov.wanted(PackedStringArray(["--frame-lock=45"]), 45) == Gov.DEFAULT_WITH_LOCK, "Frame Pacing alone: the default (%s)" % Gov.DEFAULT_WITH_LOCK)
	check(Gov.wanted(PackedStringArray(["--frame-lock=45", "--gpu-governor"]), 45), "on with --gpu-governor under Frame Pacing")
	check(not Gov.wanted(off, 45) and not Gov.wanted(PackedStringArray(["--gpu-governor", "--no-gpu-governor"]), 45), "--no-gpu-governor turns it off")
	check(Gov.wanted(PackedStringArray(["--gpu-governor"]), 0), "--gpu-governor turns it on without the lock")
	check(is_equal_approx(Gov.target_for(none, 1000.0 / 45.0), 18.0), "target 18.0 ms at 45 fps (GPU and jet round 11-12: 0.81 of the frame)")
	check(is_equal_approx(Gov.target_for(none, 1000.0 / 36.0), 22.5), "target 22.5 ms at 36 fps")
	check(is_equal_approx(Gov.target_for(PackedStringArray(["--gpu-governor-target=16.5"]), 22.2), 16.5), "--gpu-governor-target=")
	check(is_equal_approx(Gov.floor_rel_for(none, 0.834), 0.65 / 0.834), "floor 0.65 absolute at the player's 0.834")
	check(is_equal_approx(Gov.floor_rel_for(none, 0.6), 1.0), "a render scale under the floor is never raised or lowered")
	check(is_equal_approx(Gov.floor_rel_for(PackedStringArray(["--gpu-governor-floor=0.5"]), 1.0), 0.5), "--gpu-governor-floor=")

	# --- the region ---
	var full := Vector2i(1722, 1842)
	check(Gov.region_for(full, 1.0) == Rect2i(), "scale 1: the whole buffer (no region)")
	var r := Gov.region_for(full, 0.78)
	check(r.position == Vector2i.ZERO and r.size.x % 8 == 0 and r.size.y % 8 == 0, "region at the origin, sides in 8 px steps")
	check(absf(float(r.size.x) / full.x - 0.78) < 0.005 and absf(float(r.size.y) / full.y - 0.78) < 0.005, "region within half a step of the scale")
	check(Rect2i(Vector2i.ZERO, full).encloses(Gov.region_for(full, 0.999)), "a region never leaves the buffer")
	check(Gov.region_for(Vector2i(8, 8), 0.5) == Rect2i(), "no region on a tiny buffer")
	var aspect_ok := true
	for i in 40:
		var s := 0.6 + 0.01 * i
		var q := Gov.region_for(full, s)
		if q != Rect2i() and absf(float(q.size.x) / q.size.y - float(full.x) / full.y) > 0.01:
			aspect_ok = false
	check(aspect_ok, "the region keeps the buffer's aspect within 1 %")

	# --- the loop: a light scene is left alone ---
	var a := make()
	a.fixed = 7.0
	a.pix = 7.0   # 14 ms at full scale
	a.run(900)
	check(a.changes == 0 and a.loop.scale == 1.0 and a.loop.shadow_level == 0, "14 ms scene: nothing changes")

	# --- a heavy scene: down within a few frames, then steady ---
	var b := make()
	b.fixed = 11.0
	b.pix = 11.0   # 22 ms at full scale; 18 ms needs area 0.636 = scale 0.80
	b.run(40)
	check(b.true_ms <= 18.0, "22 ms scene: under the target within 40 frames (%.1f ms at x%.2f)" % [b.true_ms, b.loop.scale])
	b.mark()
	b.run(900)
	check(b.worst_after <= 18.0, "... and stays under it (worst %.2f ms)" % b.worst_after)
	check(b.changes <= 2, "... without hunting (%d changes in 20 s)" % b.changes)
	check(b.loop.scale >= b.loop.floor_rel and b.loop.shadow_level == 0, "... by resolution alone (x%.2f)" % b.loop.scale)
	check(b.loop.scale > 0.78 and b.loop.scale < 0.82, "... near the scale the model needs (0.80; x%.3f)" % b.loop.scale)

	# --- the load goes away: slow up, back to the player's scale ---
	b.fixed = 7.0
	b.pix = 7.0
	b.run(44)
	check(b.loop.scale < 0.83, "relief: no step up within a second (x%.3f)" % b.loop.scale)
	b.mark()
	b.run(45 * 30)
	check(is_equal_approx(b.loop.scale, 1.0), "... back at the player's scale after 30 s")
	check(b.worst_after < 18.0, "... never over the target on the way up (%.2f ms)" % b.worst_after)

	# --- a sudden heavy view (a turn into a dense street) ---
	var c := make()
	c.fixed = 7.0
	c.pix = 7.0
	c.run(100)
	c.fixed = 12.0
	c.pix = 12.0   # 24 ms at full; 18 needs area 0.5: under the floor's 0.608 -> 19.3 at the floor
	c.run(14)
	check(c.loop.scale <= 0.86, "24 ms step: most of the way down in 14 frames (x%.2f)" % c.loop.scale)
	c.run(20)
	check(is_equal_approx(c.loop.scale, c.loop.floor_rel), "... at the floor (x%.2f)" % c.loop.scale)
	check(c.loop.shadow_level == 0, "... the shadow lever waits (%d)" % c.loop.shadow_level)
	c.run(400)
	check(c.loop.shadow_level > 0, "still over at the floor: the far shadows come in (level %d)" % c.loop.shadow_level)
	check(not c.shadow_seen_above_floor, "the shadow lever only at the resolution floor")
	check(c.scale_lo >= c.loop.floor_rel - 0.0001, "never under the floor (x%.3f)" % c.scale_lo)
	# relief: the shadows go back first, then the resolution
	c.fixed = 6.0
	c.pix = 6.0
	c.run(45 * 60)
	check(c.loop.shadow_level == 0 and is_equal_approx(c.loop.scale, 1.0), "relief: shadows and scale back (level %d, x%.2f)" % [c.loop.shadow_level, c.loop.scale])
	check(not c.scale_rose_with_shadow, "the far shadows are given back before the resolution rises")

	# --- noise and single slow frames ---
	var d := make()
	d.fixed = 8.5
	d.pix = 8.5   # 17 ms +- 0.8: under the target, inside the up margin
	d.noise = 0.8
	d.run(900)
	check(d.changes == 0, "17 ms +- 0.8 scene: nothing changes (%d)" % d.changes)
	var e := Gov.Loop.new()
	for i in 60:
		e.step(40.0 if i == 30 else 15.0)
	check(e.scale == 1.0 and e.steps_down == 0, "one slow frame alone moves nothing")
	var f := Gov.Loop.new()
	check(not f.step(0.0) and not f.step(-1.0) and not f.step(900.0) and f.n == 0, "no measurement, a stall: ignored")

	# --- a noisy heavy scene settles (no limit cycle) ---
	var g := make()
	g.fixed = 10.5
	g.pix = 10.5
	g.noise = 0.6
	g.run(300)
	g.mark()
	g.run(45 * 60)
	check(g.changes <= 6, "21 ms +- 0.6 scene: at most a few corrections a minute (%d)" % g.changes)
	check(g.worst_after <= 18.0 + 0.6, "... within the noise of the target (worst %.2f)" % g.worst_after)

	# --- the resolution lever off (SpaceWarp, an engine without the patch): only the shadows move ---
	var h := make()
	h.loop.use_resolution = false
	h.fixed = 10.0
	h.pix = 10.0
	h.run(600)
	check(h.loop.scale == 1.0 and h.loop.shadow_level > 0, "no resolution lever: the scale stays, the far shadows step")

	# --- lever 0, the mono far field (GPU round 2): first to be taken, last to go back ---
	check(Gov.mono_rest_for(none, 45) == Gov.MONO_WITH_LOCK_M and Gov.mono_rest_for(none, 0) == 0.0, "mono rest split: the default under Frame Pacing (%.0f m), off without" % Gov.MONO_WITH_LOCK_M)
	check(Gov.mono_rest_for(PackedStringArray(["--mono-far=80"]), 0) == 80.0 and Gov.mono_rest_for(PackedStringArray(["--frame-lock=45", "--mono-far=0"]), 45) == 0.0, "--mono-far= sets the rest split, 0 = off")
	check(Gov.mono_steps_for(0.0) == ([0.0, 100.0, 50.0, 30.0] as Array[float]), "mono levels from off: 0 / 100 / 50 / 30 m")
	check(Gov.mono_steps_for(100.0) == ([100.0, 50.0, 30.0] as Array[float]) and Gov.mono_steps_for(50.0) == ([50.0, 30.0] as Array[float]) and Gov.mono_steps_for(20.0) == ([20.0] as Array[float]), "... and from a rest split: only the nearer ones")
	check(not Gov.mono_available() or ProjectSettings.has_setting(Gov.MONO_MARK), "the mono lever needs the engine's marker (patch 0015)")
	var m1 := make()
	m1.loop.use_mono = true
	m1.loop.mono_steps = Gov.mono_steps_for(0.0)
	m1.fixed = 11.0
	m1.pix = 11.0   # 22 ms; 100 / 50 / 30 m take 1.5 / 3 / 4.5 ms: 17.5 ms at 30 m
	m1.run(200)
	check(m1.loop.mono_level == 3 and m1.true_ms <= 18.0, "22 ms scene: the mono split comes in to 30 m within 200 frames (%.1f ms)" % m1.true_ms)
	check(is_equal_approx(m1.loop.scale, 1.0) and m1.loop.shadow_level == 0, "... and the resolution and the shadows are not touched (x%.2f)" % m1.loop.scale)
	m1.mark()
	m1.run(45 * 60)
	check(m1.changes == 0, "... steady (%d changes in a minute)" % m1.changes)
	var m2 := make()
	m2.loop.use_mono = true
	m2.loop.mono_steps = Gov.mono_steps_for(0.0)
	m2.fixed = 9.5
	m2.pix = 9.5   # 19 ms: one level (17.5 ms) is enough
	m2.run(45 * 60)
	check(m2.loop.mono_level == 1 and m2.changes == 1, "19 ms scene: one mono level, once (level %d, %d changes)" % [m2.loop.mono_level, m2.changes])
	var m3 := make()
	m3.loop.use_mono = true
	m3.loop.mono_steps = Gov.mono_steps_for(0.0)
	m3.fixed = 13.0
	m3.pix = 13.0   # 26 ms: 21.5 at 30 m, then the resolution (floor: 16.4), no shadows needed
	m3.run(45 * 20)
	check(m3.loop.mono_level == 3 and m3.loop.scale < 1.0 and not m3.res_moved_before_mono_max, "26 ms scene: the mono split first, then the resolution (x%.2f)" % m3.loop.scale)
	check(m3.true_ms <= 18.0 and m3.loop.shadow_level == 0, "... under the target without the shadow lever (%.1f ms)" % m3.true_ms)
	m3.fixed = 5.0
	m3.pix = 5.0
	m3.run(45 * 90)
	check(is_equal_approx(m3.loop.scale, 1.0) and m3.loop.mono_level == 0, "relief: the scale and the mono split back (x%.2f, level %d)" % [m3.loop.scale, m3.loop.mono_level])
	check(not m3.mono_back_before_scale, "... the resolution first, the mono split last")
	# a step whose gain is larger than the give-back margin: no hunting (the wait doubles)
	var m4 := make()
	m4.loop.use_mono = true
	m4.loop.mono_steps = Gov.mono_steps_for(0.0)
	m4.mono_gain = [0.0, 4.0, 5.0, 6.0]
	m4.fixed = 9.25
	m4.pix = 9.25   # 18.5 ms off, 14.5 ms at 100 m: under target - 3
	m4.run(45 * 300)
	check(m4.changes <= 18, "a 4 ms step around the target: the wait doubles, no hunting (%d changes in 5 min; 140+ without)" % m4.changes)
	# a rest split (Frame Pacing's default or --mono-far=): level 0 is that split, never further out
	var m5 := make()
	m5.loop.use_mono = true
	m5.loop.mono_steps = Gov.mono_steps_for(100.0)
	check(m5.loop.mono_split() == 100.0, "a 100 m rest split is level 0")
	m5.mono_gain = [0.0, 1.5, 3.0]
	m5.fixed = 9.5
	m5.pix = 9.5
	m5.run(300)
	check(m5.loop.mono_split() == 50.0, "... under load 50 m (%.0f)" % m5.loop.mono_split())

	# --- the statistics ---
	var st := b.loop.take_stats()
	check(st.size() == 8 and int(st[0]) > 0 and float(st[4]) <= float(st[3]), "take_stats: frames, mean / min scale")
	check(int(b.loop.take_stats()[0]) == 0, "take_stats clears")
	check(Gov.row() == "-1,-1,-1,-1,-1,-1,-1" and Gov.perf_suffix() == "", "off: the perf log's columns read -1")
	check(Gov.COLUMNS.split(",").size() == Gov.row().split(",").size(), "as many values as columns")
	check(FileAccess.get_file_as_string("res://scripts/core/perf_log.gd").contains("const GOV_COLUMNS := \"%s\"" % Gov.COLUMNS), "the perf log's header names the same columns")
	# --- FrameLock starts and stops it ---
	FrameLock.apply(PackedStringArray(["--frame-lock=45"]))
	check((Gov.instance != null) == Gov.DEFAULT_WITH_LOCK, "Frame Pacing alone: the default")
	FrameLock.apply(PackedStringArray(["--frame-lock=45", "--gpu-governor"]))
	check(Engine.has_meta(Gov.META) and Engine.get_meta(Gov.META) == Gov.instance, "Frame Pacing + --gpu-governor: it runs")
	check(Gov.instance != null and is_equal_approx((Gov.instance.get("loop") as Gov.Loop).target_ms, 18.0), "... aiming at 18.0 ms")
	FrameLock.apply(PackedStringArray(["--frame-lock=45", "--gpu-governor", "--no-gpu-governor"]))
	check(Gov.instance == null and not Engine.has_meta(Gov.META), "--no-gpu-governor under the lock: off")
	FrameLock.apply(PackedStringArray(["--frame-lock=36", "--gpu-governor"]))
	check(Gov.instance != null and is_equal_approx((Gov.instance.get("loop") as Gov.Loop).target_ms, 22.5), "36 fps: 22.5 ms")
	FrameLock.apply(none)
	check(Gov.instance == null, "Frame Pacing off: the governor is gone")
	print("gpu governor tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)
	return true
