extends SceneTree
## Headless checks of the main-thread frame budget (scripts/core/frame_budget.gd) on a synthetic clock: nothing is
## put off with room in the frame or with no budget, the least important job goes first under pressure, a job is never
## put off more than its max_skip frames in a row, the time of the frames put off is handed over, and the frame's
## predicted end stays inside the budget once the estimates have settled.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_frame_budget.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

## One synthetic frame: `fixed_us` of other work split before / between / after the jobs, each job
## [name, prio, max_skip, cost_us] asked in order. Returns [busy_us, [ran per job]].
func frame(n: int, t0: int, fixed_us: int, jobs: Array) -> Array:
	var now := t0
	FrameBudget.frame_start_at(now, n)
	var slice := fixed_us / (jobs.size() + 1)
	var ran: Array = []
	for j in jobs:
		now += slice
		if FrameBudget.allow_at(j[0], j[1], j[2], now, n):
			now += int(j[3])
			FrameBudget.done_at(j[0], now)
			ran.append(true)
		else:
			ran.append(false)
	now += slice
	FrameBudget.frame_end_at(now)
	return [now - t0, ran]

func _process(_delta: float) -> bool:
	var none := PackedStringArray(["--world=quest"])
	check(FrameBudget.budget_ms_for(none, false) == 0.0, "desktop: no budget")
	check(FrameBudget.budget_ms_for(none, true) == 10.0, "headset, no lock: 10 ms")
	check(FrameBudget.budget_ms_for(PackedStringArray(["--frame-lock=45"]), true) == 14.5, "45 fps lock: 14.5 ms")
	check(FrameBudget.budget_ms_for(PackedStringArray(["--frame-lock=36"]), true) == 20.0, "36 fps lock: 20 ms")
	check(FrameBudget.budget_ms_for(PackedStringArray(["--frame-lock=45", "--frame-budget-ms=12"]), false) == 12.0, "--frame-budget-ms wins")
	check(FrameBudget.budget_ms_for(PackedStringArray(["--frame-budget-ms=0"]), true) == 0.0, "--frame-budget-ms=0: off")

	var jobs := [[&"hi", FrameBudget.HIGH, 1, 1500], [&"mid", FrameBudget.NORMAL, 2, 1500], [&"low", FrameBudget.LOW, 5, 1500]]
	# no budget: everything every frame
	FrameBudget.reset()
	FrameBudget.enabled = true
	FrameBudget.budget_us = 0
	var all := true
	for n in 50:
		var r := frame(n, n * 30000, 20000, jobs)
		all = all and r[1] == [true, true, true]
	check(all, "no budget: every job every frame")
	check(FrameBudget.left_us() > 1000000 and not FrameBudget.active(), "no budget: left_us is unbounded")

	# room in the frame: everything every frame (8 ms fixed + 4.5 ms of jobs under 14.5 ms)
	FrameBudget.reset()
	FrameBudget.budget_us = 14500
	all = true
	var worst := 0
	for n in 200:
		var r := frame(n, n * 30000, 8000, jobs)
		all = all and r[1] == [true, true, true]
		worst = maxi(worst, r[0])
	check(all and worst <= 14500, "room in the frame: nothing put off (worst %d us)" % worst)
	check(FrameBudget.defers_total == 0, "room in the frame: no deferral counted")

	# pressure: 12 ms fixed + 4.5 ms of jobs = 16.5 ms against 14.5 ms: one 1.5 ms job has to wait most frames
	FrameBudget.reset()
	FrameBudget.budget_us = 14500
	var runs := [0, 0, 0]
	var over := 0
	var streak := [0, 0, 0]
	var worst_streak := [0, 0, 0]
	var forced_over := 0
	for n in 600:
		var r := frame(n, n * 30000, 12000, jobs)
		var was_forced := false
		for k in 3:
			if r[1][k]:
				runs[k] += 1
				was_forced = was_forced or streak[k] == int(jobs[k][2])
				streak[k] = 0
			else:
				streak[k] += 1
				worst_streak[k] = maxi(worst_streak[k], streak[k])
		if n >= 50 and r[0] > 14500:
			over += 1
			if not was_forced:
				forced_over += 1
	print("     pressure: runs %s of 600, longest waits %s, frames over after settling %d" % [runs, worst_streak, over])
	check(runs[0] >= runs[1] and runs[1] >= runs[2], "pressure: the more important job runs at least as often")
	check(runs[2] < 600 and runs[2] >= 600 / 6, "pressure: the LOW job is put off, and still runs at least every 6th frame")
	check(worst_streak[0] <= 1 and worst_streak[1] <= 2 and worst_streak[2] <= 5, "starvation bound: never put off more than max_skip frames in a row")
	# frames over: only those where a starved job was forced (bounded by the forced counts)
	check(forced_over == 0, "pressure: frames over the budget only where a starved job had to run (%d over, %d of them without one)" % [over, forced_over])
	check(float(over) / 550.0 < 0.5, "pressure: under half of the frames over (all of them without the scheduler)")

	# the same load with the scheduler off: every frame over
	FrameBudget.reset()
	FrameBudget.budget_us = 14500
	FrameBudget.enabled = false
	over = 0
	all = true
	for n in 100:
		var r := frame(n, n * 30000, 12000, jobs)
		all = all and r[1] == [true, true, true]
		if r[0] > 14500:
			over += 1
	check(all and over == 100, "QC_OLD_FRAME_BUDGET: everything every frame (every frame over)")
	FrameBudget.enabled = true

	# hopeless frames (20 ms fixed): every job at its starvation bound exactly
	FrameBudget.reset()
	FrameBudget.budget_us = 14500
	runs = [0, 0, 0]
	for n in 600:
		var r := frame(n, n * 30000, 20000, jobs)
		for k in 3:
			if r[1][k]:
				runs[k] += 1
	print("     hopeless: runs %s of 600" % [runs])
	check(absi(runs[0] - 300) <= 2 and absi(runs[1] - 200) <= 2 and absi(runs[2] - 100) <= 2,
		"hopeless frames: each job every (max_skip + 1)th frame (HIGH 1/2, NORMAL 1/3, LOW 1/6)")

	# gate: the time of the frames put off is handed over
	FrameBudget.reset()
	FrameBudget.budget_us = 14500
	var stepped := 0.0
	var given := 0.0
	for n in 300:
		var t0 := n * 30000
		FrameBudget.frame_start_at(t0, n)
		given += 0.022
		# (gate() reads the real clock: the frame's start is set far in the past so the frame reads as over budget)
		FrameBudget._start_us = Time.get_ticks_usec() - 20000
		FrameBudget._start_frame = Engine.get_process_frames()
		var step := FrameBudget.gate(&"timed", FrameBudget.NORMAL, 3, 0.022)
		if step >= 0.0:
			stepped += step
			FrameBudget.done(&"timed")
		FrameBudget.frame_end_at(Time.get_ticks_usec())
	var st := FrameBudget.job_stats(&"timed")
	check(absf(stepped - given) < 0.0221 * 3.0 + 0.001, "gate: the put-off frames' dt is handed over (%.3f of %.3f s)" % [stepped, given])
	check(int(st[3]) <= 3 and int(st[1]) > 0, "gate: put off, at most 3 frames in a row")

	# pressure flag: off with room, on over the budget, off again after the frames come back under it
	FrameBudget.reset()
	FrameBudget.budget_us = 14500
	for n in 20:
		frame(n, n * 30000, 9000, [])
	check(not FrameBudget.pressed(), "pressed(): not with room in the frames")
	frame(20, 20 * 30000, 16000, [])
	check(FrameBudget.pressed(), "pressed(): at once after a frame over the budget")
	var back := -1
	for n in range(21, 80):
		frame(n, n * 30000, 9000, [])
		if back < 0 and not FrameBudget.pressed():
			back = n - 20
	check(back >= 1 and back <= 10, "pressed(): off again within 10 frames under the budget (%d)" % back)
	FrameBudget.enabled = false
	frame(80, 80 * 30000, 30000, [])
	check(not FrameBudget.pressed(), "pressed(): never with QC_OLD_FRAME_BUDGET")
	FrameBudget.enabled = true

	# a job that is sometimes dear keeps its room: after a 6 ms run its estimate is at least 3 ms
	FrameBudget.reset()
	FrameBudget.budget_us = 14500
	for n in 20:
		frame(n, n * 30000, 6000, [[&"spiky", FrameBudget.NORMAL, 2, 500]])
	frame(20, 20 * 30000, 6000, [[&"spiky", FrameBudget.NORMAL, 2, 6000]])
	check(float(FrameBudget.job_stats(&"spiky")[4]) >= 3000.0, "a dear run raises the job's estimate at once")
	check(FrameBudget.report().begins_with("[budget] 14.5 ms"), "report line")
	print("frame budget tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)
	return true
