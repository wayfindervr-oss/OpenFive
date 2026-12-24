extends SceneTree
## GPU and jet round (11-12) (converter/FORMATS.md "GPU and jet (11-12)"). Headless, synthetic: no game data, no GPU.
##  (1) The governor's trend: on a slow rise towards the target the mono step is in before a frame is over the target
##      (the 11-10 loop, QC_OLD_GPU_GOV_V2=1 / use_predict false, has ten or more over first); noise inside the band,
##      single slow frames and a flat load just under the target take nothing.
##  (2) Armed (a car on the open road, an aircraft): the step after 3 frames over instead of 10.
##  (3) Not allowed (the flight-only governor on the ground): nothing is taken however long the frame is over; what
##      is held goes back a step at a time, the shadows, then the resolution, then the mono split.
##  (4) The flight state: at least 55 m/s or at least 60 m clear, with hysteresis; the arguments (`--gpu-governor-flight`,
##      `--gpu-governor` wins, `--gpu-governor-levers=`); the defaults (both off).
##  (5) Streamer.clearance_at, the bench's sliced hole sampler and the UV marks read by the unit's own bounds
##      (test_gpu_jet_1112_parts.gd, loaded at run time: the streamer's and the bench's scripts need the Game
##      autoload's classes compiled first); the jet path in tools/perf_gpu1112/census.py is the bench's.
## The trains' build is test_train_build_1112.gd (needs the vehicle data).
## Run: Godot --headless --path . --script res://scripts/core/tests/test_gpu_jet_1112.gd

const Gov := preload("res://scripts/core/gpu_governor.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

## A modelled eye frame for the mono lever: `base` ms (moved by the test) less the mono levels' gain, seen DELAY frames
## late, the engine taking a new split `read` frames after it is set.
class Sim:
	const DELAY := 2
	var loop: Gov.Loop
	var base := 16.0
	var noise := 0.0
	var gain: Array[float] = [0.0, 3.0, 5.0, 6.0]
	var read := 0
	var queue: Array[float] = []
	var frame := 0
	var over_true := 0        ## frames whose true GPU time was over the target
	var first_step := -1      ## the frame of the first lever change
	var changes := 0
	var spike_every := 0
	var spike_ms := 6.0
	var _shown_level := 0
	var _pending: Array = []  ## [frame it shows, level]

	func gpu() -> float:
		var n := noise * sin(float(frame) * 1.7) if noise > 0.0 else 0.0
		var sp := spike_ms if spike_every > 0 and frame % spike_every == 0 else 0.0
		return base - gain[mini(_shown_level, gain.size() - 1)] - 0.6 * loop.shadow_level - 4.0 * (1.0 - loop.scale) \
				- 0.8 * loop.detail_level + n + sp

	func run(frames: int, rise := 0.0) -> void:
		for i in frames:
			frame += 1
			base += rise
			while not _pending.is_empty() and int(_pending[0][0]) <= frame:
				_shown_level = int(_pending.pop_front()[1])
			var ms := gpu()
			if ms > loop.target_ms:
				over_true += 1
			queue.append(ms)
			if queue.size() > DELAY:
				var before := loop.mono_level
				if loop.step(queue.pop_front()):
					changes += 1
					if first_step < 0:
						first_step = frame
				if loop.mono_level != before:
					_pending.append([frame + read, loop.mono_level])

func make(predict: bool) -> Sim:
	var s := Sim.new()
	s.loop = Gov.Loop.new()
	s.loop.target_ms = 20.0
	s.loop.use_resolution = false
	s.loop.use_shadows = false
	s.loop.use_mono = true
	s.loop.mono_steps = [0.0, 100.0, 50.0, 30.0]
	s.loop.use_predict = predict
	return s

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	# --- (1) the trend ---
	# a rise of 0.05 ms a frame from 16 ms (a jet coming down over the city: ~2 ms a second)
	var a := make(true)
	a.run(60)
	a.run(140, 0.05)
	var b := make(false)
	b.run(60)
	b.run(140, 0.05)
	check(a.loop.mono_level >= 1 and a.over_true == 0, "a slow rise: the mono step is in with no frame over the target (%d over, step at frame %d)" % [a.over_true, a.first_step])
	check(b.loop.mono_level >= 1 and b.over_true >= 10, "... the 11-10 loop: %d frames over first (step at frame %d)" % [b.over_true, b.first_step])
	check(a.loop.predicted >= 1 and b.loop.predicted == 0, "the step is counted as taken on the trend (%d)" % a.loop.predicted)
	check(a.first_step < b.first_step, "the trend acts %d frames sooner" % (b.first_step - a.first_step))
	# the engine taking the split 30 frames late (no patch 0029): still fewer frames over than the old loop
	var a30 := make(true)
	a30.read = 30
	a30.run(60)
	a30.run(140, 0.05)
	var b30 := make(false)
	b30.read = 30
	b30.run(60)
	b30.run(140, 0.05)
	check(a30.over_true < b30.over_true, "with the split read 30 frames late: %d frames over against %d" % [a30.over_true, b30.over_true])
	# noise in the band, a flat load under the target, single slow frames: nothing
	var n1 := make(true)
	n1.base = 18.6
	n1.noise = 0.8
	n1.run(2000)
	check(n1.changes == 0, "18.6 ms +- 0.8 against 20: no change in 2,000 frames (%d)" % n1.changes)
	var n2 := make(true)
	n2.base = 19.5
	n2.run(2000)
	check(n2.changes == 0, "a flat 19.5 ms: no change")
	var n3 := make(true)
	n3.base = 18.5
	n3.spike_every = 37
	n3.loop.armed = true
	n3.run(2000)
	check(n3.changes == 0, "armed, a 24.5 ms frame every 37: no change (%d)" % n3.changes)
	var n4 := make(true)
	n4.base = 16.0
	n4.run(60)
	n4.run(20, 0.05)   # rises to 17.0 and stays: outside the band, no step
	n4.run(300)
	check(n4.changes == 0, "a rise that ends 3 ms under the target: no change")
	# a step up in the load (the first frames over at once): as before, the lever after the frames over
	var s1 := make(true)
	s1.run(60)
	s1.base = 22.0
	s1.run(60)
	check(s1.loop.mono_level == 1 and s1.first_step - 60 >= Gov.Loop.MONO_DOWN_FRAMES, "a jump to 22 ms: one mono step after %d frames" % (s1.first_step - 60))
	# --- (2) armed ---
	var s2 := make(true)
	s2.loop.armed = true
	s2.run(60)
	s2.base = 22.0
	s2.run(60)
	check(s2.loop.mono_level == 1 and s2.first_step - 60 <= Gov.Loop.MONO_DOWN_FRAMES_ARMED + Sim.DELAY + 2 and s2.first_step < s1.first_step,
		"armed: the step after %d frames (not armed: %d)" % [s2.first_step - 60, s1.first_step - 60])
	# with patch 0029's hold the second step follows within a quarter of a second when the first is not enough
	var s3 := make(true)
	s3.loop.armed = true
	s3.loop.mono_hold_frames = 8
	s3.run(60)
	s3.base = 24.5   # (needs two levels: 24.5 - 5.0)
	s3.run(40)
	check(s3.loop.mono_level == 2, "armed, a short hold: two steps within 40 frames (level %d)" % s3.loop.mono_level)
	# --- (3) not allowed ---
	var g := make(true)
	g.loop.allowed = false
	g.base = 24.0
	g.run(600)
	check(g.changes == 0 and g.loop.mono_level == 0, "not allowed: 600 frames at 24 ms take nothing")
	var h := make(true)
	h.loop.use_resolution = true
	h.loop.use_shadows = true
	h.loop.floor_rel = 0.8
	h.loop.mono_level = 2
	h.loop.shadow_level = 2
	h.loop.scale = 0.94
	h.base = 30.0
	h.loop.allowed = false
	var order := PackedStringArray()
	for i in 400:
		var sh := h.loop.shadow_level
		var sc := h.loop.scale
		var mo := h.loop.mono_level
		h.run(1)
		if h.loop.shadow_level < sh:
			order.append("shadow")
		if h.loop.scale > sc:
			order.append("scale")
		if h.loop.mono_level < mo:
			order.append("mono")
		if h.loop.shadow_level > sh or h.loop.scale < sc or h.loop.mono_level > mo:
			order.append("TAKEN")
	check(order == PackedStringArray(["shadow", "shadow", "scale", "scale", "scale", "mono", "mono"]),
		"not allowed, levers held: given back in order, a step at a time (%s)" % ", ".join(order))
	check(h.loop.shadow_level == 0 and is_equal_approx(h.loop.scale, 1.0) and h.loop.mono_level == 0, "... to the player's own settings")
	h.loop.allowed = true
	h.run(120)
	check(h.loop.mono_level >= 1, "allowed again at 30 ms: the levers are taken")
	# --- (3b) lever 3, the detail radii: after the mono split, before the resolution; back before the mono split ---
	var d := make(true)
	d.loop.use_detail = true
	d.loop.use_resolution = true
	d.loop.floor_rel = 0.8
	d.base = 27.0   # mono at its nearest leaves 21.0; two detail steps (0.8 ms each) reach 19.4
	var seq := PackedStringArray()
	for i in 500:
		var mo := d.loop.mono_level
		var de := d.loop.detail_level
		var sc := d.loop.scale
		d.run(1)
		if d.loop.mono_level > mo:
			seq.append("mono")
		if d.loop.detail_level > de:
			seq.append("detail")
		if d.loop.scale < sc:
			seq.append("scale")
	check(seq == PackedStringArray(["mono", "mono", "mono", "detail", "detail"]), "27 ms against 20: the mono split to its nearest, then two detail steps, the resolution untouched (%s)" % ", ".join(seq))
	check(is_equal_approx(d.loop.detail_k(), 0.65), "... the detail radii at x%.2f" % d.loop.detail_k())
	d.base = 18.0
	seq = PackedStringArray()
	for i in 3000:
		var mo := d.loop.mono_level
		var de := d.loop.detail_level
		d.run(1)
		if d.loop.mono_level < mo:
			seq.append("mono")
		if d.loop.detail_level < de:
			seq.append("detail")
	check(seq.size() >= 3 and seq[0] == "detail" and seq[1] == "detail" and seq[2] == "mono", "relief: the detail radii go back first, then the mono split (%s)" % ", ".join(seq))
	var d0 := make(true)
	d0.base = 27.0
	d0.run(500)
	check(d0.loop.detail_level == 0 and is_equal_approx(d0.loop.detail_k(), 1.0), "not named in the levers: the detail radii are never touched")
	# --- (4) the flight state, the arguments, the defaults ---
	check(Gov.in_flight(56.0, 0.0) and not Gov.in_flight(54.0, 0.0), "flight from 55 m/s")
	check(Gov.in_flight(52.0, 0.0, true) and not Gov.in_flight(49.0, 10.0, true), "... kept down to 50 m/s")
	check(Gov.in_flight(0.0, 61.0) and not Gov.in_flight(0.0, 59.0), "flight from 60 m clear (a helicopter in the hover)")
	check(Gov.in_flight(0.0, 50.0, true) and not Gov.in_flight(0.0, 44.0, true), "... kept down to 45 m")
	check(not Gov.in_flight(47.0, 20.0), "the fastest car on the bench (47 m/s) is not flight")
	var none := PackedStringArray()
	check(not Gov.wanted(none, 45) and not Gov.DEFAULT_WITH_LOCK and not Gov.DEFAULT_FLIGHT_WITH_LOCK, "the defaults: Frame Pacing alone starts no governor")
	check(Gov.wanted(PackedStringArray(["--gpu-governor-flight"]), 45) and Gov.flight_only_for(PackedStringArray(["--gpu-governor-flight"])), "--gpu-governor-flight: on, the levers in flight only")
	check(not Gov.flight_only_for(PackedStringArray(["--gpu-governor-flight", "--gpu-governor"])), "--gpu-governor wins: every state")
	check(not Gov.wanted(PackedStringArray(["--gpu-governor-flight", "--no-gpu-governor"]), 45), "--no-gpu-governor wins over both")
	# the running node: the state handed in, the levers held to flight
	Gov.state_override = Vector2(0.0, 0.0)
	FrameLock.apply(PackedStringArray(["--frame-lock=45", "--gpu-governor-flight", "--gpu-governor-levers=mono,shadow"]))
	var node: Node = Gov.instance
	check(node != null, "Frame Pacing + --gpu-governor-flight: the governor runs")
	if node != null:
		for i in 12:
			await process_frame
		var lp: Gov.Loop = node.get("loop")
		check(not lp.allowed and not lp.armed, "on the ground at rest: not allowed, not armed")
		check(lp.use_shadows and not lp.use_resolution, "--gpu-governor-levers=mono,shadow: no resolution lever")
		Gov.state_override = Vector2(85.0, 150.0)
		for i in 12:
			await process_frame
		check(lp.allowed and lp.armed and str(node.call("perf_line")).ends_with("/air"), "at 85 m/s, 150 m clear: allowed, armed, the [perf] suffix says air")
		Gov.state_override = Vector2(30.0, 0.0)
		for i in 12:
			await process_frame
		check(not lp.allowed and lp.armed, "a car at 30 m/s: armed, not allowed in the flight-only mode")
		FrameLock.apply(PackedStringArray(["--frame-lock=45", "--gpu-governor"]))
		for i in 12:
			await process_frame
		check((Gov.instance.get("loop") as Gov.Loop).allowed, "--gpu-governor: allowed in every state")
	Gov.state_override = Vector2(-1.0, -1.0)
	FrameLock.apply(none)
	check(Gov.instance == null, "Frame Pacing off: the governor is gone")
	var src := FileAccess.get_file_as_string("res://scripts/core/gpu_governor.gd")
	check(src.contains("OS.get_environment(ENV_OLD_V2) != \"1\"") and src.contains("const ENV_OLD_V2 := \"QC_OLD_GPU_GOV_V2\""), "QC_OLD_GPU_GOV_V2=1: the 11-10 loop")
	check(FileAccess.get_file_as_string("res://scripts/capture/quest_bench.gd").contains("OS.get_environment(\"QC_OLD_BENCH_HOLES\") != \"1\""), "QC_OLD_BENCH_HOLES=1: the bench's hole sampler as before")
	# --- (5) the streamer's clearance, the bench's sliced sampler, the census tool's path ---
	var part: RefCounted = load("res://scripts/tests/test_gpu_jet_1112_parts.gd").new(self)
	part.clearance()
	part.holes()
	part.uv_marks()
	part.census_path()
	print("gpu jet tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)
