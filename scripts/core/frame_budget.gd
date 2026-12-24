class_name FrameBudget
extends Node
## Main-thread frame budget (main-thread round 11-10; converter/FORMATS.md "Main-thread round (11-10)").
##
## Under the frame lock (45 fps @ 90 Hz: 22.2 ms a frame) the main thread's work of a frame (the physics ticks'
## callbacks and steps, then every _process) has to end early enough for the render thread's sync. Averaging under
## that is not enough: a frame that runs every system's periodic work at once misses its slot. This scheduler knows the
## frame's deadline, and work that can wait a frame asks it before running:
##
##     if FrameBudget.allow(&"traffic.spawn", FrameBudget.LOW, 6):
##         _spawn(...)
##         FrameBudget.done(&"traffic.spawn")
##
## or, for work stepped by time (the skipped frames' dt is handed over when it runs):
##
##     var step := FrameBudget.gate(&"airsea", FrameBudget.NORMAL, 2, dt)
##     if step >= 0.0:
##         airsea.update(step)
##         FrameBudget.done(&"airsea")
##
## A job runs when the frame is predicted to end inside the budget with it:
##     time since the frame's start + the job's own cost (its running mean) + what the frame still has to do after this
##     point (learnt per job: the time from its ask to the frame's end, without the deferrable jobs that ran in it)
##     + the cost of the more important jobs that ask later in the frame (they keep their room)   <=  budget
## else it is put off. Three rules bound that:
## * starvation: a job put off `max_skip` frames in a row runs whatever the frame (max_skip 2 at 45 fps: at least 15
##   times a second);
## * priority: a less important job needs more room (the later, more important jobs' costs are kept for them), so
##   under pressure the LOW jobs go first and the HIGH ones last;
## * nothing near or in view is ever asked about: callers gate only their far / unseen / bookkeeping part.
## With room in the frame every job runs every frame, exactly as without the scheduler (on foot at 13 ms nothing is
## put off). With no budget (the desktop without `--frame-budget-ms=`, or QC_OLD_FRAME_BUDGET=1) allow() is always true.
##
## The budget: `--frame-budget-ms=<ms>` (0 = off), else by the frame lock: 45 fps -> 14.5 ms, 36 fps -> 20 ms, no lock
## on the headset (72 Hz) -> 10 ms; the rest of the frame is the render thread's sync (3-4 ms) and slack.
## Every REPORT_S with something put off: `[budget] ...` (frames over, each job's share run / forced, its mean cost).

const HIGH := 0     ## put off last (what the player might notice first)
const NORMAL := 1
const LOW := 2      ## put off first (bookkeeping, far spawns, pools)

const REPORT_S := 10.0
const EMA := 0.2

class Job:
	var name: StringName
	var prio := 1
	var est_us := 0.0        ## running mean of its cost when it runs
	var tail_us := 0.0       ## running mean of the frame's other work after its ask (no deferrable jobs)
	var skipped := 0         ## frames in a row it was put off
	var carry := 0.0         ## dt of the frames it was put off (gate)
	var ask_us := 0          ## this frame's ask
	var ask_frame := -1
	var ran := false         ## ran this frame
	var open := false        ## allowed, not yet done
	var cost_us := 0         ## this frame's cost (done)
	var after_us := 0        ## deferrable time run after its ask this frame (others' and its own)
	var order := 0           ## its place in the last frame's asks
	var runs := 0
	var defers := 0
	var forced := 0
	var worst_skip := 0
	var pre_us := 0.0        ## running mean of the frame's time before its ask (main-thread round 5: the lighter frame)
	var early := 0           ## runs in a lighter frame while every frame is over the budget (main-thread round 5)
	var last_run := -10      ## the frame it last ran in
	var own_clock := false   ## this wait began more than a frame after its last run: the job asks when its own clock says so
	var waiting := false     ## (the frame's end, 11-12) handed over with slack(), not yet run
	var fn := Callable()
	var max_skip := 0
	var fn_used := false     ## ran at a frame's end at least once (the report's wording)

static var enabled := OS.get_environment("QC_OLD_FRAME_BUDGET") != "1"
static var budget_us := 0
static var _jobs: Dictionary = {}          ## name -> Job
static var _asked: Array[Job] = []         ## this frame's asks, in order
static var _start_us := 0                  ## this frame's start: its first physics tick, else its first _process
static var _start_frame := -1
static var _end_us := 0                    ## the last frame's end (the last node's _process)
static var _open: Job                      ## the job running now (between allow and done)
# the report's window
static var frames := 0
static var frames_over := 0
static var busy_sum_us := 0
static var busy_worst_us := 0
static var defers_total := 0
static var _report_us := 0
static var log_always := OS.get_environment("QC_BUDGET_LOG") == "1"

## Main-thread round 5 (11-11): the lighter frame. While driving on the headset the main thread is over the budget in
## nine frames of ten (the 11-11 freeway: 60 of 65 frames a window, main 18.3 ms against 14.5): no frame has room, so
## every job was put off its max_skip frames and then ran in whatever frame that was, beside the streamer's update,
## a second physics tick or another forced job (the frames over 22 ms are those meetings: main p95 24.6 ms).
## Under lasting pressure (the frames' running mean over the budget and OVER_RUN_MIN frames over it in a row) a job
## whose prediction is over the budget runs at once in a frame that is lighter than its usual one:
##  * the frame's time up to its ask is no more than the job's running mean of it (one physics tick instead of two, no
##    movie frame, no load handed over before it);
##  * no caller has announced heavy work for this frame (FrameBudget.heavy_at: the streamer's update halves);
##  * no other job has run under pressure in this frame (forced or early).
## Only a job that asks by a clock of its own (weather.env, the spawn passes, the ambience's tick: its wait began more
## than a frame after its last run) does so; one that asks every frame (the parked pass, the radar's tiles: put off to
## run less often) keeps its rhythm of one run in max_skip + 1 frames.
## Otherwise it waits as before and runs at its max_skip-th frame at the latest: the starvation bound is unchanged, and
## a job never runs later than it did. With room in the frames nothing changes (the prediction passes).
## QC_OLD_BUDGET_SPREAD=1: put off max_skip frames under pressure, as before.
static var OLD_SPREAD := OS.get_environment("QC_OLD_BUDGET_SPREAD") == "1"
const OVER_RUN_MIN := 3
static var _over_run := 0                  ## frames over the budget in a row
static var _pressure_runs := 0             ## jobs that ran under pressure this frame (forced, or early in a lighter frame)
static var _heavy: PackedInt64Array = PackedInt64Array([-1, -1])   ## the frames announced heavy (the two latest)
static var early_total := 0

## A caller's unconditional heavy work will run in process frame `frame` (this one or a later one): jobs under
## pressure leave that frame alone if they can.
static func heavy_at(frame: int) -> void:
	if _heavy[0] != frame and _heavy[1] != frame:
		_heavy[0] = _heavy[1]
		_heavy[1] = frame

## `pre`: this frame's time before the ask; `usual`: the job's running mean of it before this ask.
static func _lighter(pre: float, usual: float, frame: int) -> bool:
	if OLD_SPREAD or _over_run < OVER_RUN_MIN or _busy_ema <= float(budget_us):
		return false
	if _pressure_runs > 0 or _heavy[0] == frame or _heavy[1] == frame:
		return false
	return usual > 0.0 and pre <= usual

var is_last := false
var is_slack := false

## Freeway main thread (11-12): the frame's end. While driving on the headset the main thread is over the 14.5 ms
## budget in nine frames of ten, so allow() puts every periodic job off its max_skip frames and then runs it in
## whatever frame that is: its prediction has no frame to pick. The frames differ all the same (one physics tick or
## two, a streamer part or none, a movie's frame, a spawn): the 11-12 freeway's main thread is 17.7 ms at the median
## and 23.2 at the 95th percentile, against a slot of 22.2 ms less the render's sync (1.8). What a job needs to know
## is how long THIS frame took, and that is known at its end. So a job that is self-contained (it reads the state it
## runs at and nobody later in the frame waits for it) hands the scheduler a Callable instead of asking:
##
##     if FrameBudget.slack(&"lamps.refresh", FrameBudget.LOW, 3, _slack_refresh):
##         return          # (it will run at a frame's end, this frame's or one of the next max_skip)
##     ... as before: allow() / run / done()
##
## and a node late in the frame (FrameBudgetSlack, process priority 999: after the game's nodes, before the probe's
## last) runs the waiting jobs in the frames that have the time: the frame's main-thread time so far plus the job's
## running mean cost within `place_us` (the slot less the sync and a margin: 19.0 ms at 45 fps; `--frame-place-ms=`).
## The most overdue first; several in one frame while they fit. A job that has waited max_skip frame ends runs at
## that frame's end whatever its length: the same bound as allow()'s (it never runs in a later frame than it did;
## within that frame it now runs at the end instead of at its node's turn).
## slack() returns false, and the caller goes on as before, when there is no budget (the desktop, the tests), with
## QC_OLD_FRAME_BUDGET=1 or QC_OLD_BUDGET_SLACK=1, or while the frames have room (not pressed(): allow() runs every
## job at its turn then, and nothing changes on foot).
static var OLD_SLACK := OS.get_environment("QC_OLD_BUDGET_SLACK") == "1"
static var place_us := 0
static var _slack: Array[Job] = []         ## the jobs waiting for a frame's end, in the order they asked
static var slack_runs := 0                 ## (tests, measurement) jobs run at a frame's end; of them forced
static var slack_forced := 0
static var _slack_node := false            ## the node that runs them is in the tree (install; tests set it)

## Hands `fn` over to the frame's end. True: it is waiting (or was already); false: the caller runs it now, as before.
static func slack(name: StringName, prio: int, max_skip: int, fn: Callable) -> bool:
	if not _ensured:
		ensure()
	if OLD_SLACK or not enabled or budget_us <= 0 or place_us <= 0 or not _slack_node:
		return false
	var j := _job(name, prio)
	if j.waiting:
		return true
	if not (_last_busy > budget_us or _busy_ema > float(budget_us)):
		return false   # (room in the frames: at its turn, through allow())
	j.waiting = true
	j.fn = fn
	j.max_skip = max_skip   # (j.skipped is kept: frames it was already put off at its turn count towards the bound)
	_slack.append(j)
	return true

## True while `name` waits for a frame's end (tests; a caller that must not ask twice).
static func slack_waiting(name: StringName) -> bool:
	var j: Job = _jobs.get(name)
	return j != null and j.waiting

## The frame's end (FrameBudgetSlack): the waiting jobs that fit, and the ones that have waited their bound.
## `clock`: the time after a job (tests; else the engine's).
static func slack_run_at(now: int, clock: Callable = Callable()) -> void:
	if _slack.is_empty():
		return
	var t := now
	# (the most overdue first: fewest frames left to its bound; the order they asked in otherwise)
	var order: Array[Job] = []
	for left in range(0, 9):
		for j in _slack:
			if clampi(j.max_skip - j.skipped, 0, 8) == left:
				order.append(j)
	for j in order:
		var forced := j.skipped >= j.max_skip
		var fits := float(t - _start_us) + j.est_us <= float(place_us)
		if not fits and not forced:
			j.skipped += 1
			j.defers += 1
			j.worst_skip = maxi(j.worst_skip, j.skipped)
			defers_total += 1
			continue
		_slack.erase(j)
		j.waiting = false
		var fn := j.fn
		j.fn = Callable()
		if not fn.is_valid():
			continue   # (its node went)
		fn.call()
		var t1: int = int(clock.call()) if clock.is_valid() else Time.get_ticks_usec()
		var c := float(maxi(t1 - t, 0))
		j.est_us = c if j.est_us <= 0.0 else (lerpf(j.est_us, c, 0.5) if c > j.est_us else lerpf(j.est_us, c, EMA))
		j.cost_us = int(c)
		j.runs += 1
		j.skipped = 0
		j.last_run = _start_frame
		j.fn_used = true
		slack_runs += 1
		if forced and not fits:
			j.forced += 1
			slack_forced += 1
		else:
			j.early += 1
		t = t1

## ms of main-thread time a frame may have used for a waiting job to run at its end (0: no frame-end placement).
static func place_ms_for(args: PackedStringArray, is_xr: bool) -> float:
	var b := budget_ms_for(args, is_xr)
	for a in args:
		if a.begins_with("--frame-place-ms="):
			return maxf(a.trim_prefix("--frame-place-ms=").to_float(), 0.0)
	# (the budgets leave the sync and the slack: 14.5 of 22.2 ms at 45 fps, 20 of 27.8 at 36, 10 of 13.9 at 72; the
	# placement leaves the sync, 1.8 ms measured, and 1.4 ms)
	return b + 4.5 if b > 0.0 else 0.0

## Installs itself at the first ask (no caller has to set it up): the budget from the launch arguments, the bracket
## nodes on the scene tree's root.
static var _ensured := false

static func ensure() -> void:
	if _ensured:
		return
	_ensured = true
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null:
		return
	var game: Node = tree.root.get_node_or_null("Game")
	if game == null:
		return   # (a test or tool script without the autoloads: no budget, nothing is put off)
	install(tree.root, OS.get_cmdline_user_args() + LaunchGuard.file_args(), bool(game.get("is_xr")), true)

## The budget from the launch arguments and the two bracket nodes under `parent`.
static func install(parent: Node, args: PackedStringArray, is_xr: bool, deferred := false) -> void:
	_ensured = true
	budget_us = int(budget_ms_for(args, is_xr) * 1000.0)
	place_us = int(place_ms_for(args, is_xr) * 1000.0)
	print("[budget] main-thread budget %s%s%s" % ["%.1f ms" % (budget_us / 1000.0) if budget_us > 0 else "off",
		"" if enabled else " (QC_OLD_FRAME_BUDGET=1: nothing is put off)",
		"" if budget_us <= 0 else ((", jobs at the frame's end within %.1f ms" % (place_us / 1000.0)) if not OLD_SLACK and place_us > 0 else ", no jobs at the frame's end")])
	if parent == null or parent.get_node_or_null("FrameBudgetFirst") != null:
		return
	var sl := FrameBudget.new()
	sl.name = "FrameBudgetSlack"
	sl.is_slack = true
	sl.process_priority = 999
	sl.set_physics_process(false)
	_slack_node = true
	if deferred:
		parent.add_child.call_deferred(sl)
	else:
		parent.add_child(sl)
	var first := FrameBudget.new()
	first.name = "FrameBudgetFirst"
	first.process_priority = -1001
	first.process_physics_priority = -1001
	if deferred:
		parent.add_child.call_deferred(first)
	else:
		parent.add_child(first)
	var last := FrameBudget.new()
	last.name = "FrameBudgetLast"
	last.is_last = true
	last.process_priority = 1001
	last.set_physics_process(false)
	if deferred:
		parent.add_child.call_deferred(last)
	else:
		parent.add_child(last)

## ms of main-thread work a frame may take (0: no budget).
static func budget_ms_for(args: PackedStringArray, is_xr: bool) -> float:
	var lock := 0
	for a in args:
		if a.begins_with("--frame-budget-ms="):
			return maxf(a.trim_prefix("--frame-budget-ms=").to_float(), 0.0)
		if a.begins_with("--frame-lock="):
			lock = a.trim_prefix("--frame-lock=").to_int()
	if not is_xr:
		return 0.0
	if lock == 45:
		return 14.5
	if lock == 36:
		return 20.0
	return 10.0

func _physics_process(_d: float) -> void:
	if not is_last and not is_slack:
		frame_start_at(Time.get_ticks_usec(), Engine.get_process_frames())

func _process(_d: float) -> void:
	var now := Time.get_ticks_usec()
	if is_slack:
		if not _slack.is_empty():
			slack_run_at(now)
			FrameProbe.add("budget.slack", Time.get_ticks_usec() - now)
		return
	if is_last:
		frame_end_at(now)
	else:
		frame_start_at(now, Engine.get_process_frames())

## The frame's start (its first physics tick, or its first _process when no tick ran): once per frame.
static func frame_start_at(now: int, frame: int) -> void:
	if frame == _start_frame:
		return
	_start_frame = frame
	_start_us = now
	_asked.clear()
	_open = null
	_pressure_runs = 0

## The frame's end: the jobs' estimates learn from it.
static func frame_end_at(now: int) -> void:
	_end_us = now
	var busy := now - _start_us
	_busy_ema = float(busy) if _busy_ema <= 0.0 else lerpf(_busy_ema, float(busy), 0.5 if float(busy) > _busy_ema else 0.1)
	_last_busy = busy
	frames += 1
	busy_sum_us += busy
	busy_worst_us = maxi(busy_worst_us, busy)
	if budget_us > 0 and busy > budget_us:
		frames_over += 1
		_over_run += 1
	else:
		_over_run = 0
	# the deferrable time that ran after each ask, from the last ask back
	var after := 0
	for i in range(_asked.size() - 1, -1, -1):
		var j := _asked[i]
		j.order = i
		if j.ran:
			after += j.cost_us
		j.after_us = after
		var tail := float(maxi(now - j.ask_us - after, 0))
		# (rises fast, falls slowly: the prediction leans to the dearer frames)
		j.tail_us = tail if j.tail_us <= 0.0 else lerpf(j.tail_us, tail, 0.5 if tail > j.tail_us else 0.1)
	if budget_us > 0 and (defers_total > 0 or log_always) and now - _report_us > REPORT_S * 1e6:
		if _report_us > 0:
			print(report())
		_report_us = now
		reset_stats()

static func _job(name: StringName, prio: int) -> Job:
	var j: Job = _jobs.get(name)
	if j == null:
		j = Job.new()
		j.name = name
		_jobs[name] = j
	j.prio = prio
	return j

## May `name` run this frame? True: run it, then call done(name). False: put off (at most `max_skip` frames in a row).
static func allow(name: StringName, prio: int = NORMAL, max_skip: int = 2) -> bool:
	return allow_at(name, prio, max_skip, Time.get_ticks_usec(), Engine.get_process_frames())

static func allow_at(name: StringName, prio: int, max_skip: int, now: int, frame: int) -> bool:
	if not _ensured:
		ensure()
	var j := _job(name, prio)
	if frame != _start_frame:
		frame_start_at(now, frame)   # (no bracket node, or asked before it: the frame starts here)
	j.ask_us = now
	j.ask_frame = frame
	j.ran = false
	j.cost_us = 0
	_asked.append(j)
	var pre := float(now - _start_us)
	var pre_was := j.pre_us
	if j.skipped == 0:
		j.own_clock = frame - j.last_run > 1
	j.pre_us = pre if j.pre_us <= 0.0 else lerpf(j.pre_us, pre, 0.1)
	if enabled and budget_us > 0 and j.skipped < max_skip:
		# the more important jobs that asked after this one last frame keep their room
		var later := 0.0
		for k: Job in _jobs.values():
			if k.prio < j.prio and k.ask_frame == frame - 1 and k.order > j.order:
				later += k.est_us
		if pre + j.est_us + j.tail_us + later > float(budget_us):
			if not j.own_clock or not _lighter(pre, pre_was, frame):
				j.skipped += 1
				j.defers += 1
				j.worst_skip = maxi(j.worst_skip, j.skipped)
				defers_total += 1
				return false
			j.early += 1
			early_total += 1
			_pressure_runs += 1
	elif enabled and budget_us > 0 and max_skip > 0:
		j.forced += 1
		_pressure_runs += 1
	j.skipped = 0
	j.last_run = frame
	j.ran = true
	j.open = true
	j.runs += 1
	_open = j
	return true

## As allow, for work stepped by time: -1.0 when put off (dt is kept), else dt plus the kept time of the frames put off.
static func gate(name: StringName, prio: int, max_skip: int, dt: float) -> float:
	var ok := allow(name, prio, max_skip)
	var j: Job = _jobs[name]
	if not ok:
		j.carry += dt
		return -1.0
	var step := j.carry + dt
	j.carry = 0.0
	return step

## The job that was allowed has run: its cost is measured from its ask.
static func done(name: StringName) -> void:
	done_at(name, Time.get_ticks_usec())

static func done_at(name: StringName, now: int) -> void:
	var j: Job = _jobs.get(name)
	if j == null or not j.open:
		return   # (not asked, put off, or already done: a caller may call done() on every path)
	j.open = false
	j.cost_us = maxi(now - j.ask_us, 0)
	# (rises at once to half of a dearer run, falls slowly: a job that is sometimes dear keeps its room)
	var c := float(j.cost_us)
	j.est_us = c if j.est_us <= 0.0 else (lerpf(j.est_us, c, 0.5) if c > j.est_us else lerpf(j.est_us, c, EMA))
	if _open == j:
		_open = null

## usec left in this frame's budget for work that ends the frame here (a large number with no budget): loops that
## slice their own work ("while FrameBudget.left_us() > 500: one more").
static func left_us() -> int:
	if not enabled or budget_us <= 0:
		return 1 << 30
	return budget_us - (Time.get_ticks_usec() - _start_us)

## Under pressure: the last frame, or the frames' running mean (rising fast, falling slowly), went over the budget.
## For work too fine to ask about one by one (each far ped, each unseen particle effect, each far car): under
## pressure the caller steps its far / unseen items every 2nd or 3rd frame with the time kept, by its own counter (its
## own starvation bound); with room they step every frame as without the scheduler.
static var _busy_ema := 0.0
static var _last_busy := 0

static func pressed() -> bool:
	if not _ensured:
		ensure()
	return enabled and budget_us > 0 and (_last_busy > budget_us or _busy_ema > float(budget_us))

## True when the scheduler can put work off at all (a budget is set and it is not switched off).
static func active() -> bool:
	return enabled and budget_us > 0

static func reset_stats() -> void:
	frames = 0
	frames_over = 0
	busy_sum_us = 0
	busy_worst_us = 0
	defers_total = 0
	for j: Job in _jobs.values():
		j.runs = 0
		j.defers = 0
		j.forced = 0
		j.worst_skip = 0
		j.early = 0

## Forgets every job (tests).
static func reset() -> void:
	_jobs.clear()
	_asked.clear()
	_start_frame = -1
	_start_us = 0
	_open = null
	_report_us = 0
	_busy_ema = 0.0
	_last_busy = 0
	_over_run = 0
	_pressure_runs = 0
	_heavy = PackedInt64Array([-1, -1])
	early_total = 0
	_slack.clear()
	slack_runs = 0
	slack_forced = 0
	_ensured = true   # (tests set the budget themselves)
	reset_stats()

static func report() -> String:
	var parts: PackedStringArray = []
	var names := _jobs.keys()
	names.sort_custom(func(a, b) -> bool: return (_jobs[a] as Job).defers > (_jobs[b] as Job).defers)
	for n in names:
		var j: Job = _jobs[n]
		var asks := j.runs + j.defers
		if asks == 0:
			continue
		parts.append("%s p%d ran %d %% (forced %d%s, longest wait %d) %.2f ms" % [n, j.prio, roundi(100.0 * j.runs / asks), j.forced,
			(", %s %d" % ["with room at the frame's end" if j.fn_used else "lighter frame", j.early]) if j.early > 0 else "", j.worst_skip, j.est_us / 1000.0])
	return "[budget] %.1f ms: %d frames, %d over (%.1f %%), main mean %.1f worst %.1f ms, put off %d: %s" % [budget_us / 1000.0, frames,
		frames_over, 100.0 * frames_over / maxi(frames, 1), busy_sum_us / 1000.0 / maxi(frames, 1), busy_worst_us / 1000.0,
		defers_total, "; ".join(parts)]

## (tests, captures) one job's counters: [runs, defers, forced, worst_skip, est_us, tail_us]
static func job_stats(name: StringName) -> Array:
	var j: Job = _jobs.get(name)
	if j == null:
		return [0, 0, 0, 0, 0.0, 0.0]
	return [j.runs, j.defers, j.forced, j.worst_skip, j.est_us, j.tail_us]
