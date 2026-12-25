class_name LoaderWatch
extends RefCounted
## What the loader threads are doing (free roam load 10-28 (2): the headset sat 11 minutes on the loading screen with
## the jump clips, requested at 41 s, read at 698 s, and the driver's seat clip, requested at ~60 s, still not in at
## 924 s; the 79 s car-entry stall was a main-thread load() waiting on that request).
##
## Godot's threaded loads (ResourceLoader.load_threaded_request) and our add_task(..., false) jobs share the
## WorkerThreadPool's LOW-priority threads (threading/worker_pool/low_priority_thread_ratio: 6 of 12 on the headset),
## in one FIFO queue. This watch:
##   * request(): ResourceLoader.load_threaded_request with the path and its time recorded;
##   * add_task(): WorkerThreadPool.add_task with the job's queue wait and run time recorded (what holds a thread);
##   * a tiny low-priority probe task once a second: its queue wait is the "low-pool lag" (how long a load
##     requested now waits before a loader thread even looks at it);
##   * sync_load(): ResourceLoader.load on the main thread, timed (a load that waits on a queued threaded request
##     of the same path waits for the whole queue).
## Every REPORT_S while something is late (else every QUIET_S) one line:
##   [loader] t=<s> low lag <ms> (high <ms>) | loads <n> in flight, oldest <s>: <path> <s>, ... | jobs <n> running:
##   <desc> <s>, ... queued <n> (oldest <s>) | slow since last: <path> <s>, ... | lanes: crit <busy>/<max> (served
##   <n>, overflow <n>), <owner> <in flight> (<oldest s>), ... | queued jobs: <desc> <n>, ... | <notes: clips ...>
## Kept on in release builds (one line per 5 s at most; nothing per frame beyond a dictionary check).

const REPORT_S := 5.0
const QUIET_S := 30.0
const LATE_S := 3.0            ## a load or a job this old makes the report a "late" one (every REPORT_S)
const SLOW_LOAD_S := 5.0       ## a finished load this slow is listed once in the next report
const SLOW_SYNC_MS := 100.0    ## a main-thread load this slow is printed at once

static var _mtx := Mutex.new()
static var _loads: Dictionary = {}        ## path -> request time (usec)
static var _jobs_queued: Dictionary = {}  ## key -> [desc, queued usec]
static var _jobs_running: Dictionary = {} ## key -> [desc, queued usec, started usec]
static var _job_key := 0
static var _slow: Array = []              ## [path or job, seconds] finished slowly since the last report
static var _installed := false
static var _next_report := 0.0
static var _next_probe := 0.0
static var _lag_submit := 0
static var _lag_started := 0
static var _lag_last_ms := 0.0
static var _lag_worst_ms := 0.0

## Starts the watch (Game autoload). The report runs on the main loop's process_frame.
static func install() -> void:
	if _installed:
		return
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	_installed = true
	tree.process_frame.connect(tick)
	if not OLD_QUIT:
		tree.set_meta(&"qc_quit_guard", QuitGuard.new())

# -- the status cache (main-thread round 4, 11-10) -----------------------------------------------------------------
## ResourceLoader.load_threaded_get_status takes the loader's global mutex (thread_load_mutex), which a loader thread
## holds while it books a load in or out: the device profile (FORMATS.md "Main-thread round 3") has the main thread
## waiting 63 and 90 ms for it in one minute (the holder had no core), with ~30 call sites asking every frame, several
## of them about the same path (the streamer's collision parts up to three times, this watch's own scan once more).
## poll() is that call answered once per path per process frame on the main thread: the first ask of a frame goes to
## the engine, the others get its answer. request() and take() drop the path's entry (their answers change it). An
## ask from another thread goes to the engine as before. An IN_PROGRESS answer is kept for POLL_KEEP_US (3 ms) at
## most, so code that waits for a load inside one frame (a loop of asks and short sleeps: the script tests' clip
## waits, a blocking fallback) still sees it finish. What can differ: a load that finishes between two asks made
## within 3 ms of one frame is seen finished at the next ask after that (as if it had finished a moment later).
## QC_OLD_LOADER_POLL=1: every ask to the engine.
static var OLD_POLL := OS.get_environment("QC_OLD_LOADER_POLL") == "1"
static var _poll: Dictionary = {}        ## path -> status (this frame's answers)
static var _poll_frame := -1
static var _poll_t: Dictionary = {}      ## path -> usec of an IN_PROGRESS answer
const POLL_KEEP_US := 3000
static var _main_id := OS.get_main_thread_id()
static var polls_asked := 0              ## asks (main thread)
static var polls_engine := 0             ## of them answered by the engine (the mutex taken)
static var _polls_frame0 := 0
static var polls_scan := 0               ## asks of the watch's own in-flight scan
static var polls_done := 0               ## asks of the watch's own finished-untaken check

static func poll(path: String) -> int:
	if _poll == null or OS.get_thread_caller_id() != _main_id:
		return ResourceLoader.load_threaded_get_status(path)
	polls_asked += 1
	if OLD_POLL:
		polls_engine += 1
		return ResourceLoader.load_threaded_get_status(path)
	var f := Engine.get_process_frames()
	if f != _poll_frame:
		_poll_frame = f
		_poll.clear()
		_poll_t.clear()
	var st = _poll.get(path)
	if st != null and (st != ResourceLoader.THREAD_LOAD_IN_PROGRESS or Time.get_ticks_usec() - int(_poll_t.get(path, 0)) < POLL_KEEP_US):
		return st
	polls_engine += 1
	var s := ResourceLoader.load_threaded_get_status(path)
	_poll[path] = s
	if s == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		_poll_t[path] = Time.get_ticks_usec()
	return s

## The path's answer is about to change (a request or a take of it): the next ask goes to the engine.
static func poll_forget(path: String) -> void:
	if _poll != null and OS.get_thread_caller_id() == _main_id:
		_poll.erase(path)

## ResourceLoader.load_threaded_get after a poll() said LOADED / FAILED (the entry dropped with it).
static func got(path: String) -> Resource:
	poll_forget(path)
	_taken(path)
	return ResourceLoader.load_threaded_get(path)

## A finished load is being taken: it leaves the untaken watch here (no status ask needed to see it go).
static func _taken(path: String) -> void:
	if _mtx == null or OLD_POLL:
		return
	_mtx.lock()
	_done.erase(path)
	_untaken_seen.erase(path)
	_mtx.unlock()

## "asks a frame, of them to the engine" since the last call (captures).
static func poll_report() -> String:
	var fr := maxi(Engine.get_process_frames() - _polls_frame0, 1)
	var out := "%.2f asks a frame, %.2f to the engine (%d frames%s; of the asks the watch's in-flight scan %.2f, its untaken check %.2f a frame; %d finished untaken)" % [
		float(polls_asked) / fr, float(polls_engine) / fr, fr, ", QC_OLD_LOADER_POLL" if OLD_POLL else "",
		float(polls_scan) / fr, float(polls_done) / fr, _done.size()]
	polls_asked = 0
	polls_engine = 0
	polls_scan = 0
	polls_done = 0
	_polls_frame0 = Engine.get_process_frames()
	return out

## ResourceLoader.load_threaded_request, watched.
static func request(path: String, type_hint := "", use_sub_threads := false,
		cache_mode := ResourceLoader.CACHE_MODE_REUSE) -> Error:
	poll_forget(path)
	var err := ResourceLoader.load_threaded_request(path, type_hint, use_sub_threads, cache_mode)
	if err == OK and _mtx != null:
		_mtx.lock()
		if not _loads.has(path):
			_loads[path] = Time.get_ticks_usec()
		_mtx.unlock()
	return err

## WorkerThreadPool.add_task, watched (same arguments, same task id).
static func add_task(action: Callable, high_priority := false, description := "") -> int:
	if _mtx == null:
		# a headless --script test compiled this before the Game autoload existed and its static initialisers were
		# skipped (test_animals hung on an invalid task id since 10-28): the task, unwatched
		return WorkerThreadPool.add_task(action, high_priority, description)
	_mtx.lock()
	_job_key += 1
	var key := _job_key
	var desc: String = description if description != "" else str(action.get_method())
	_jobs_queued[key] = [desc, Time.get_ticks_usec()]
	var what: Variant = action
	if not OLD_QUIT:
		var box := RefCounted.new()   # (an engine object without a script: harmless whenever the pool frees it)
		box.set_meta(&"action", action)
		_boxes[key] = [desc, weakref(box)]
		if _boxes.size() >= _boxes_prune_at:
			_boxes_prune()
		what = box
	_mtx.unlock()
	return WorkerThreadPool.add_task(_run_job.bind(what, key), high_priority, description)

static func _run_job(what: Variant, key: int) -> void:
	_mtx.lock()
	var q: Array = _jobs_queued.get(key, ["?", Time.get_ticks_usec()])
	_jobs_queued.erase(key)
	var action: Callable = what if what is Callable else (what as RefCounted).get_meta(&"action", Callable())
	if action.is_null():   # (the game is closing: quit_collect() took it)
		_mtx.unlock()
		return
	var t0 := Time.get_ticks_usec()
	_jobs_running[key] = [q[0], q[1], t0]
	_mtx.unlock()
	action.call()
	var t1 := Time.get_ticks_usec()
	_mtx.lock()
	_jobs_running.erase(key)
	if t1 - t0 > int(SLOW_LOAD_S * 1e6):
		_slow.append(["job " + str(q[0]), (t1 - t0) / 1e6])
	_mtx.unlock()

# -- pool tasks at the quit (12-24) ---------------------------------------------------------------------------------
## The worker pool keeps a task, its Callable included, until somebody waits for it, and is deleted after the script
## language (Main::cleanup: ScriptServer::finish_languages() ... unregister_core_types()). A lambda in a task nobody
## collected then holds the last reference of its script; ~GDScript locks the mutex of the deleted language: SIGSEGV,
## fault address 0x188 (the headset's 12-24 long run; any game that closed itself). The same for a bound object with a
## script (adpcm_voice's and mp3_stream's Shared). So before the language goes:
##   * collect_one_off(): the tasks whose owners never wait for them (Main._exit_tree, the resource cache still up);
##   * quit_collect(): what TaskReaper still has is waited for, and every LoaderWatch job lets go of its action; one that
##     has not started does nothing. QuitGuard, a meta of the SceneTree, calls it as the tree is deleted: after every
##     node and its predelete, before the language ends.
## In play nothing changes: a job's action goes when its task is collected. QC_OLD_QUIT_TASKS=1: as before (and the two
## lag probes' tasks never collected).
static var OLD_QUIT := OS.get_environment("QC_OLD_QUIT_TASKS") == "1"
static var _boxes: Dictionary = {}        ## job key -> [description, WeakRef of the RefCounted that holds the action]
static var _boxes_prune_at := 64

class QuitGuard extends RefCounted:
	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE:
			LoaderWatch.quit_collect()

## (under _mtx) The collected jobs leave the list; looked at again when it has doubled.
static func _boxes_prune() -> void:
	for k in _boxes.keys():
		if (_boxes[k][1] as WeakRef).get_ref() == null:
			_boxes.erase(k)
	_boxes_prune_at = maxi(64, _boxes.size() * 2)

## Jobs still in the pool, by description: waiting, running, or done and collected by nobody.
static func jobs_left() -> Dictionary:
	var out := {}
	if _mtx == null:
		return out
	_mtx.lock()
	_boxes_prune()
	for k in _boxes:
		var d: String = _boxes[k][0]
		out[d] = int(out.get(d, 0)) + 1
	_mtx.unlock()
	return out

## Two texture decodes started as lambdas handed straight to WorkerThreadPool.add_task: the skid marks' is waited for by
## nobody (every session with a car in it), the wake's only by the first boat whose wake is drawn.
const ONE_OFF := {"res://scripts/vehicles/vehicle_wheel_fx.gd": "", "res://scripts/vehicles/boat_wake.gd": "_tex"}

static func collect_one_off() -> int:
	var n := 0
	if OLD_QUIT:
		return n
	for path: String in ONE_OFF:
		if not ResourceLoader.has_cached(path):
			continue   # (never used this session)
		var s: GDScript = load(path)
		var id: Variant = s.get("_tex_task")
		var taken: String = ONE_OFF[path]
		if id is int and id >= 0 and (taken == "" or s.get(taken) == null):
			WorkerThreadPool.wait_for_task_completion(id)
			s.set("_tex_task", -1)
			n += 1
	return n

## See above. Returns [TaskReaper's tasks waited for, actions let go].
static func quit_collect() -> Array[int]:
	if OLD_QUIT or _mtx == null:
		return [0, 0]
	var ids := TaskReaper._ids.duplicate()
	TaskReaper._ids.clear()
	var until := Time.get_ticks_msec() + QUIT_WAIT_MS
	var stuck := 0
	for id: int in ids:
		while not WorkerThreadPool.is_task_completed(id) and Time.get_ticks_msec() < until:
			OS.delay_msec(1)
		if WorkerThreadPool.is_task_completed(id):
			WorkerThreadPool.wait_for_task_completion(id)
		else:
			stuck += 1
	if stuck > 0:
		print("[quit] %d pool tasks still running after %d ms: left to the engine" % [stuck, QUIT_WAIT_MS])
	var held: Array = []   # (they go after the unlock: what they held may ask this watch something as it is freed)
	_mtx.lock()
	for k in _boxes:
		var box: RefCounted = (_boxes[k][1] as WeakRef).get_ref()
		if box != null and box.has_meta(&"action"):
			held.append(box.get_meta(&"action"))
			box.remove_meta(&"action")
	_boxes.clear()
	_mtx.unlock()
	var n := held.size()
	held.clear()
	# (the jobs that waited run through now, empty; the ones under way are waited for, as the pool's end does anyway)
	until = Time.get_ticks_msec() + QUIT_WAIT_MS
	while Time.get_ticks_msec() < until:
		_mtx.lock()
		var busy := _jobs_queued.size() + _jobs_running.size()
		_mtx.unlock()
		if busy == 0:
			break
		OS.delay_msec(1)
	return [ids.size(), n]

## The pool's end (4.7.2, WorkerThreadPool::exit_languages_threads) hangs for ever when low-priority tasks are still
## queued as it begins: its idle threads look once, see the queue, sleep, and nobody wakes them when it is empty. A game
## closed with more jobs waiting than the pool has low-priority threads (a loading screen) never ended.
const QUIT_WAIT_MS := 5000

## ResourceLoader.load on the calling thread, timed: a main-thread load over SLOW_SYNC_MS is printed with its path
## and whether a threaded request of the same path was in flight (the wait behind the loader queue).
static func sync_load(path: String, type_hint := "") -> Resource:
	var queued := ResourceLoader.load_threaded_get_status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS
	var t0 := Time.get_ticks_usec()
	var r := ResourceLoader.load(path, type_hint)
	var ms := (Time.get_ticks_usec() - t0) / 1000.0
	if ms > SLOW_SYNC_MS and OS.get_thread_caller_id() == OS.get_main_thread_id():
		print("[loader] main-thread load %s took %.0f ms%s" % [path, ms,
			" (a threaded request of it was in flight: waited for the loader queue)" if queued else ""])
	return r

## A threaded load of `path` is in flight (requested and not finished): a sync load() of it would wait for it.
static func in_flight(path: String) -> bool:
	return poll(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS or (_crit != null and _crit.has(path))

# -- the critical lane (loader jam 11-01) ------------------------------------------------------------------------
## Godot's threaded loads all go to the pool's LOW-priority FIFO, so a gameplay-critical load (the collision under or
## ahead of a moving car) waits behind every bulk load queued before it (11-01: 124 in flight, the car held at
## "collision ahead not streamed in"). request_critical() loads it in a HIGH-priority pool task instead
## (ResourceLoader.load on that thread: the same resource, into the same cache), at most CRITICAL_MAX at once so the
## high-priority threads (physics islands, pipeline compiles) keep theirs; over the cap, or when the path is already
## in the low FIFO or cached, it is an ordinary request. Callers poll status() / take() instead of
## load_threaded_get_status / load_threaded_get (they answer for both lanes).
const CRITICAL_MAX := 2
static var _crit: Dictionary = {}     ## path -> [task id, request usec, Resource (null until done), done]
static var crit_served := 0           ## loads run on the critical lane
static var crit_overflow := 0         ## asked for over the cap: went to the low FIFO

static func request_critical(path: String, type_hint := "") -> Error:
	if _mtx == null:
		return request(path, type_hint)
	_mtx.lock()
	var have := _crit.has(path)
	var busy := 0
	for k in _crit:
		if not bool(_crit[k][3]):
			busy += 1
	_mtx.unlock()
	if have:
		return OK
	if busy >= CRITICAL_MAX or ResourceLoader.has_cached(path) \
			or poll(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		if busy >= CRITICAL_MAX:
			crit_overflow += 1
		return request(path, type_hint, false, ResourceLoader.CACHE_MODE_REUSE)
	if not ResourceLoader.exists(path, type_hint):
		return ERR_FILE_NOT_FOUND
	var done := Semaphore.new()
	_mtx.lock()
	_crit[path] = [done, Time.get_ticks_usec(), null, false]
	_mtx.unlock()
	if _old_crit:
		var id := WorkerThreadPool.add_task(_crit_load.bind(path, type_hint), true, "critical load")
		_mtx.lock()
		if _crit.has(path):
			_crit[path].append(id)
		_mtx.unlock()
	else:
		_own_load(path, type_hint, true, _crit_done.bind(path))
	crit_served += 1
	return OK

static func _crit_load(path: String, type_hint: String) -> void:
	_crit_done(ResourceLoader.load(path, type_hint, ResourceLoader.CACHE_MODE_REUSE), path)

static func _crit_done(r: Resource, path: String) -> void:
	_mtx.lock()
	var e = _crit.get(path)
	if e != null:
		e[2] = r
		e[3] = true
	_mtx.unlock()
	if e != null:
		(e[0] as Semaphore).post()

# -- loads off the worker pool (memory round 11-02) ----------------------------------------------------------------
## Godot 4.7.2 leaks every resource first loaded on a WorkerThreadPool thread: ResourceLoader.load() there spawns a
## load task and runs it at once in the caller (its "steal"), the spawned task runs later, finds the load done and
## drops the last reference of the load token without deleting it (core/io/resource_loader.cpp, _run_load_task's
## unreference() result ignored). The token keeps its task, the task keeps the resource (and its cache entry): it is
## never freed, whatever trims it. Probe (scripts/tests/probe_load_token_leak.gd, 60 collision parts each): a pool task's
## load() and a pool task's load_threaded_request + get keep 60 of 60 after every holder let go; the main thread, a
## threaded request taken on the main thread and a load on a thread of our own keep 0. The critical lane (above) loaded
## the collision under the car this way since 11-01: every part met on a drive stayed (ConcavePolygonShape3D of
## gamedata/quest/m +1,286 in 12 min of the island soak, with their BVHs and physics shapes).
## So loads that must run off the main thread and not wait in the low FIFO run on LoaderWatch's own threads:
## OWN_THREADS_CRIT high-priority ones for the critical lane, OWN_THREADS for load_off_pool(). QC_OLD_CRIT=1: the
## critical lane as before (pool tasks).
const OWN_THREADS_CRIT := 2
const OWN_THREADS := 2
static var _old_crit := OS.get_environment("QC_OLD_CRIT") == "1"
static var _own_q: Array = []          ## [path, hint, done Callable] (critical jobs in _own_qc)
static var _own_qc: Array = []
static var _own_sem: Semaphore = null
static var _own_sem_c: Semaphore = null
static var _own_threads: Array = []
static var _own_stop := false
static var own_loads := 0              ## loads run on our threads (critical + off-pool)
static var _own_cur: Dictionary = {}   ## our thread id -> [path, started usec] (the load it is in now)

## lead 11-03 (load-screen deadlock, separate render thread only): what our jobs and threads are doing, for the stall
## watchdog (FrameProbe._watchdog, its own thread). try_lock: a deadlocked holder of _mtx must not stop the report.
## Reads only our own bookkeeping, never ResourceLoader (its lock may be the one held).
static func stall_dump() -> String:
	if _mtx == null or not _mtx.try_lock():
		return "[stall] loader: its mutex is held"
	var now := Time.get_ticks_usec()
	var parts := PackedStringArray()
	for k in _jobs_running:
		var j: Array = _jobs_running[k]
		parts.append("%s %.1f s" % [j[0], (now - int(j[2])) / 1e6])
	var q := {}
	for k in _jobs_queued:
		var d := str(_jobs_queued[k][0])
		q[d] = int(q.get(d, 0)) + 1
	var own := PackedStringArray()
	for t in _own_cur:
		own.append("%s %.1f s" % [String(_own_cur[t][0]).trim_prefix("res://gamedata/"), (now - int(_own_cur[t][1])) / 1e6])
	var old: Array = []
	for p in _loads:
		old.append([(now - int(_loads[p])) / 1e6, String(p).trim_prefix("res://gamedata/")])
	var crit := 0
	for k in _crit:
		if not bool(_crit[k][3]):
			crit += 1
	var s := "[stall] loader: jobs running %d [%s], queued %s | own threads [%s], own queue %d + crit %d | crit busy %d | requests %d" % [
		_jobs_running.size(), ", ".join(parts), str(q), ", ".join(own), _own_q.size(), _own_qc.size(), crit, _loads.size()]
	_mtx.unlock()
	old.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var ol := PackedStringArray()
	for i in mini(old.size(), 8):
		ol.append("%s %.0f s" % [old[i][1], old[i][0]])
	return s + " (oldest: " + ", ".join(ol) + ")"

static func _own_start() -> void:
	if _own_sem != null:
		return
	_own_sem = Semaphore.new()
	_own_sem_c = Semaphore.new()
	for i in OWN_THREADS_CRIT:
		var t := Thread.new()
		t.start(_own_loop.bind(true), Thread.PRIORITY_HIGH)
		_own_threads.append(t)
	for i in OWN_THREADS:
		var t := Thread.new()
		t.start(_own_loop.bind(false), Thread.PRIORITY_NORMAL)
		_own_threads.append(t)
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.root != null:
		tree.root.tree_exiting.connect.call_deferred(_own_shutdown)

## Queues a load on our threads; `done` is called there with the resource (null when it failed).
static func _own_load(path: String, type_hint: String, critical: bool, done: Callable) -> void:
	_mtx.lock()
	if _own_stop:   # (12-24: the threads have left, the game is closing: a pool job must not wait for them for ever)
		_mtx.unlock()
		done.call(null)
		return
	_own_start()
	(_own_qc if critical else _own_q).append([path, type_hint, done])
	_mtx.unlock()
	(_own_sem_c if critical else _own_sem).post()

static func _own_loop(critical: bool) -> void:
	var sem: Semaphore = _own_sem_c if critical else _own_sem
	var q: Array = _own_qc if critical else _own_q
	while true:
		sem.wait()
		_mtx.lock()
		var job: Array = q.pop_front() if not q.is_empty() else []
		var stop := _own_stop
		_mtx.unlock()
		if stop:
			return
		if job.is_empty():
			continue
		var tid := OS.get_thread_caller_id()
		_mtx.lock()
		_own_cur[tid] = [String(job[0]), Time.get_ticks_usec()]
		_mtx.unlock()
		var r := ResourceLoader.load(String(job[0]), String(job[1]), ResourceLoader.CACHE_MODE_REUSE)
		_mtx.lock()
		_own_cur.erase(tid)
		_mtx.unlock()
		own_loads += 1
		(job[2] as Callable).call(r)
		# (this thread's locals would keep the last resource alive until the next job)
		r = null
		job = []

static func _own_shutdown() -> void:
	if _own_sem == null:
		return
	_mtx.lock()
	_own_stop = true
	_mtx.unlock()
	for i in OWN_THREADS_CRIT:
		_own_sem_c.post()
	for i in OWN_THREADS:
		_own_sem.post()
	for t: Thread in _own_threads:
		t.wait_to_finish()
	_own_threads.clear()
	var rest := _own_qc + _own_q   # (asked for and not begun: whoever waits for them goes on without)
	_own_qc.clear()
	_own_q.clear()
	for job: Array in rest:
		(job[2] as Callable).call(null)

## ResourceLoader.load that is safe on a WorkerThreadPool task: on a pool thread a resource not cached yet is loaded on
## LoaderWatch's own threads (the task waits for it); elsewhere, or when cached, an ordinary load.
static func load_off_pool(path: String, type_hint := "") -> Resource:
	if WorkerThreadPool.get_caller_task_id() < 0 or ResourceLoader.has_cached(path) or _mtx == null:
		return ResourceLoader.load(path, type_hint)
	var out: Array = []
	var sem := Semaphore.new()
	_own_load(path, type_hint, false, func(r: Resource) -> void:
		out.append(r)
		sem.post())
	sem.wait()
	return out[0]

## ResourceLoader.load_threaded_get_status for either lane.
static func status(path: String) -> int:
	if _mtx == null:
		return ResourceLoader.load_threaded_get_status(path)
	_mtx.lock()
	var e = _crit.get(path)
	_mtx.unlock()
	if e == null:
		return poll(path)
	if not bool(e[3]):
		return ResourceLoader.THREAD_LOAD_IN_PROGRESS
	return ResourceLoader.THREAD_LOAD_LOADED if e[2] != null else ResourceLoader.THREAD_LOAD_FAILED

## ResourceLoader.load_threaded_get for either lane (a critical load still running is waited for: that one load on
## a high-priority thread, never the low FIFO).
static func take(path: String) -> Resource:
	if _mtx == null:
		return ResourceLoader.load_threaded_get(path)
	_mtx.lock()
	var e = _crit.get(path)
	_mtx.unlock()
	if e == null:
		if poll(path) == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE \
				and ResourceLoader.has_cached(path):
			return ResourceLoader.load(path)   # (a critical load reaped before its taker came: still cached)
		poll_forget(path)
		_taken(path)
		return ResourceLoader.load_threaded_get(path)
	if not bool(e[3]):
		(e[0] as Semaphore).wait()   # (that one load on our high-priority thread, never the low FIFO)
		(e[0] as Semaphore).post()
	if (e as Array).size() > 4:
		WorkerThreadPool.wait_for_task_completion(int(e[4]))   # (QC_OLD_CRIT: release the pool task)
	_mtx.lock()
	_crit.erase(path)
	var age := (Time.get_ticks_usec() - int(e[1])) / 1e6
	if age > SLOW_LOAD_S:
		_slow.append(["crit " + path, age])
	_mtx.unlock()
	return e[2]

## Critical loads finished CRIT_REAP_S ago and never taken (a failed part its sub-chunk gave up on, a sub-chunk freed
## meanwhile): their tasks released and their entries dropped.
const CRIT_REAP_S := 30.0

## "World never loaded" round (11-07, FORMATS): the reap counted from the REQUEST, so a main-thread stall of 30 s+
## right after collision was requested (the first world frame's synchronous pipeline compiles: 31-34 s on the
## headset) reaped the finished parts before the streamer had a frame to take them; their status then read
## INVALID_RESOURCE, the sub-chunk under the rig went FAILED, was never retried, and the rig held forever. Now a load
## is reaped CRIT_REAP_S after the loader first saw it finished AND CRIT_REAP_FRAMES frames later.
## QC_OLD_CRIT_REAP=1: from the request, as before.
const CRIT_REAP_FRAMES := 300
static var _old_reap := OS.get_environment("QC_OLD_CRIT_REAP") == "1"
static var _crit_seen := {}   ## path -> [usec, process frame] the reap first saw it finished

static func _crit_reap() -> void:
	var now_us := Time.get_ticks_usec()
	var frame := Engine.get_process_frames()
	var gone: Array = []
	_mtx.lock()
	for k in _crit:
		var e: Array = _crit[k]
		if not bool(e[3]) or not (e.size() > 4 or not _old_crit):
			continue
		if _old_reap:
			if now_us - int(e[1]) > int(CRIT_REAP_S * 1e6):
				gone.append(k)
			continue
		if not _crit_seen.has(k):
			_crit_seen[k] = [now_us, frame]
		var s: Array = _crit_seen[k]
		if now_us - int(s[0]) > int(CRIT_REAP_S * 1e6) and frame - int(s[1]) > CRIT_REAP_FRAMES:
			gone.append(k)
	for k in _crit_seen.keys():
		if not _crit.has(k):
			_crit_seen.erase(k)   # (taken meanwhile)
	var ids: Array = []
	for k in gone:
		if (_crit[k] as Array).size() > 4:
			ids.append(int(_crit[k][4]))
		_crit.erase(k)
	_mtx.unlock()
	for id in ids:
		WorkerThreadPool.wait_for_task_completion(id)

# -- owners (the [loader] line's lanes)---------------------------------------------------------------------------
## The subsystem a load belongs to, from its path (res://gamedata/<folder>/...), for the per-owner queue depth.
static func owner_of(path: String) -> String:
	var p := path.trim_prefix("res://gamedata/").trim_prefix("res://")
	if p.begins_with("quest/") or p.begins_with("quest_lod"):
		return "world"
	if p.begins_with("quest_extras"):
		return "online"
	if p.begins_with("quest_story") or p.begins_with("story"):
		return "story"
	if p.begins_with("population/anims"):
		return "pop.anims"
	if p.begins_with("population/"):
		return "pop"
	if p.begins_with("anims/veh@") or p.begins_with("vehicles/"):
		return "veh"
	if p.begins_with("weapons/"):
		return "weapons"
	var slash := p.find("/")
	return p.substr(0, slash) if slash > 0 else p

## Notes shown at the end of every [loader] line (e.g. "clips": whether the binary clips pack is mounted).
static var notes: Dictionary = {}

## Low-pool lag right now (ms): how long the last probe waited for a low-priority thread, or the current one so far.
static func low_lag_ms() -> float:
	if _lag_submit > 0 and _lag_started == 0:
		return (Time.get_ticks_usec() - _lag_submit) / 1000.0
	return _lag_last_ms

static func _probe() -> void:
	if _lag_submit > 0 and _lag_started == 0:
		return   # the last one is still queued
	if _lag_submit > 0:
		_lag_last_ms = (_lag_started - _lag_submit) / 1000.0
		_lag_worst_ms = maxf(_lag_worst_ms, _lag_last_ms)
	collect_probe(_lag_id)
	_lag_started = 0
	_lag_submit = Time.get_ticks_usec()
	_lag_id = WorkerThreadPool.add_task(_lag_task, false, "loader watch lag")

static var _lag_id := -1

## A lag probe that has run, collected: until 12-24 nobody did, and FrameProbe starts one a frame, so the pool's task
## table grew by one entry a frame for the whole session. Never waits (the worker may be between its last line and
## its end: then TaskReaper has it next frame).
static func collect_probe(id: int) -> void:
	if id < 0 or OLD_QUIT:
		return
	if WorkerThreadPool.is_task_completed(id):
		WorkerThreadPool.wait_for_task_completion(id)
	else:
		TaskReaper.adopt([id] as Array[int])

static func _lag_task() -> void:
	_lag_started = Time.get_ticks_usec()

## Finished loads leave the watch a few per frame (their time taken then: within a few frames of the finish).
const SCAN_PER_FRAME := 48
static var _scan: Array = []

static func _scan_some() -> void:
	if _scan.is_empty():
		_mtx.lock()
		_scan = _loads.keys()
		_mtx.unlock()
	var now_us := Time.get_ticks_usec()
	var n := 0
	while not _scan.is_empty() and n < SCAN_PER_FRAME:
		n += 1
		var p: String = _scan.pop_back()
		polls_scan += 1
		var st := poll(p)
		if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			continue
		_mtx.lock()
		if _loads.has(p):
			var age := (now_us - int(_loads[p])) / 1e6
			if age > SLOW_LOAD_S:
				_slow.append([p, age])
			_loads.erase(p)
			if st == ResourceLoader.THREAD_LOAD_LOADED or st == ResourceLoader.THREAD_LOAD_FAILED:
				_done[p] = now_us   # (finished, not taken yet: watched until a load_threaded_get releases it)
		_mtx.unlock()

# -- untaken loads (memory round 11-02) ---------------------------------------------------------------------------
## Every load_threaded_request needs its load_threaded_get: until then the engine keeps the request's token (a bare
## RefCounted with no reference: ResourceLoader's user_load_tokens) and the loaded resource in it. A finished load
## nobody takes is memory held for the session. Finished requests are watched here (a few per frame) until their status
## turns INVALID_RESOURCE (taken); one still finished untaken_s after it finished counts once in `untaken` (by owner,
## the `[mem] objects` line) and its path in `untaken_paths` (the last few). Diagnostic: nothing is released here.
static var untaken_s := 60.0   ## (a var: the tests shorten it)
const DONE_CHECK_PER_FRAME := 16
static var _done: Dictionary = {}          ## path -> finish usec (finished, not seen taken)
static var _done_scan: Array = []
static var untaken := 0                    ## loads finished untaken_s ago and still not taken (counted once each)
static var untaken_by: Dictionary = {}     ## owner -> count
static var untaken_paths: Array = []       ## the last UNTAKEN_KEEP paths
const UNTAKEN_KEEP := 8
static var _untaken_seen: Dictionary = {}  ## path -> true (counted)

static func _check_done() -> void:
	if _done_scan.is_empty():
		_mtx.lock()
		_done_scan = _done.keys()
		_mtx.unlock()
	var now_us := Time.get_ticks_usec()
	var n := 0
	# (main-thread round 4: this check was 15 of the game's 15.4 status asks a frame in a drive, each one the loader's
	# global mutex, for loads that sit finished and untaken for the session: the map's prop textures. A take through
	# take() / got() leaves the watch at once (_taken); the check is only for takes made past the watch, one path a
	# frame: the `untaken` count is a diagnostic read every few seconds. QC_OLD_LOADER_POLL=1: 16 a frame.)
	while not _done_scan.is_empty() and n < (DONE_CHECK_PER_FRAME if OLD_POLL else 1):
		n += 1
		var p: String = _done_scan.pop_back()
		polls_done += 1
		var st := poll(p)
		_mtx.lock()
		if st != ResourceLoader.THREAD_LOAD_LOADED and st != ResourceLoader.THREAD_LOAD_FAILED:
			_done.erase(p)   # (taken, or requested again: the request watch has it)
			_untaken_seen.erase(p)
		elif _done.has(p) and now_us - int(_done[p]) > int(untaken_s * 1e6) and not _untaken_seen.has(p):
			_untaken_seen[p] = true
			untaken += 1
			var o := owner_of(p)
			untaken_by[o] = int(untaken_by.get(o, 0)) + 1
			untaken_paths.append(p.trim_prefix("res://gamedata/"))
			if untaken_paths.size() > UNTAKEN_KEEP:
				untaken_paths.pop_front()
		_mtx.unlock()

## Loads finished and never taken now (held by the engine for the session).
static func untaken_now() -> int:
	return _untaken_seen.size()

static func tick() -> void:
	ClipFeed.pump()   # (the warm-up loads fed to the loader threads a few at a time)
	_scan_some()
	_check_done()
	var now := Time.get_ticks_msec() / 1000.0
	if now >= _next_probe:
		_next_probe = now + 1.0
		_probe()
		_crit_reap()
	if now < _next_report:
		return
	var line := report()
	var late := line.begins_with("!")
	_next_report = now + (REPORT_S if late else QUIET_S)
	print(line.trim_prefix("!"))

## The report line ("!" first when something is late). Finished loads leave the watch here.
static func report() -> String:
	var now_us := Time.get_ticks_usec()
	var lag := low_lag_ms()
	var loads: Array = []   ## [age s, path]
	_mtx.lock()
	var snap := _loads.duplicate()
	_mtx.unlock()
	var owners: Dictionary = {}   ## owner -> [in flight, oldest s]
	for p in snap:
		if poll(p) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			var age := (now_us - int(snap[p])) / 1e6
			loads.append([age, p])
			var o := owner_of(p)
			var ow: Array = owners.get(o, [0, 0.0])
			owners[o] = [int(ow[0]) + 1, maxf(float(ow[1]), age)]
	_mtx.lock()
	var crit_busy := 0
	var crit_old := 0.0
	for k in _crit:
		if not bool(_crit[k][3]):
			crit_busy += 1
			crit_old = maxf(crit_old, (now_us - int(_crit[k][1])) / 1e6)
	var jobq: Dictionary = {}     ## job description -> queued count
	for k in _jobs_queued:
		var d := str(_jobs_queued[k][0])
		jobq[d] = int(jobq.get(d, 0)) + 1
	var running: Array = []
	for k in _jobs_running:
		var j: Array = _jobs_running[k]
		running.append([(now_us - int(j[2])) / 1e6, j[0]])
	var queued_n := _jobs_queued.size()
	var queued_old := 0.0
	for k in _jobs_queued:
		queued_old = maxf(queued_old, (now_us - int(_jobs_queued[k][1])) / 1e6)
	var slow := _slow.duplicate()
	_slow.clear()
	_mtx.unlock()
	loads.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	running.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	slow.sort_custom(func(a: Array, b: Array) -> bool: return a[1] > b[1])
	var oldest := float(loads[0][0]) if not loads.is_empty() else 0.0
	var late := oldest > LATE_S or lag > LATE_S * 1000.0 or (not running.is_empty() and float(running[0][0]) > LATE_S) \
		or not slow.is_empty()
	var parts := PackedStringArray()
	for i in mini(loads.size(), 5):
		parts.append("%s %.1f s" % [String(loads[i][1]).trim_prefix("res://gamedata/"), loads[i][0]])
	var jobs := PackedStringArray()
	for i in mini(running.size(), 6):
		jobs.append("%s %.1f s" % [running[i][1], running[i][0]])
	var sl := PackedStringArray()
	for i in mini(slow.size(), 5):
		sl.append("%s %.1f s" % [String(slow[i][0]).trim_prefix("res://gamedata/"), slow[i][1]])
	var s := "[loader] t=%.0f low lag %.0f ms (worst %.0f) | loads %d in flight, oldest %.1f s%s | jobs %d running%s, %d queued (oldest %.1f s)%s" % [
		now_us / 1e6, lag, _lag_worst_ms, loads.size(), oldest, (": " + ", ".join(parts)) if not parts.is_empty() else "",
		running.size(), (": " + ", ".join(jobs)) if not jobs.is_empty() else "", queued_n, queued_old,
		(" | slow: " + ", ".join(sl)) if not sl.is_empty() else ""]
	# loader jam 11-01: the depth of each lane (the critical lane, then each owner's loads in flight on the low FIFO
	# with its oldest, most first) and the queued jobs by description: which subsystem fills the queue
	var ol := owners.keys()
	ol.sort_custom(func(a, b) -> bool: return int(owners[a][0]) > int(owners[b][0]))
	var lanes := PackedStringArray(["crit %d/%d%s (served %d, overflow %d)" % [crit_busy, CRITICAL_MAX,
		(" %.1f s" % crit_old) if crit_busy > 0 else "", crit_served, crit_overflow]])
	for o in ol:
		lanes.append("%s %d (%.0f s)" % [o, owners[o][0], owners[o][1]])
	s += " | lanes: " + ", ".join(lanes)
	if not jobq.is_empty():
		var jl := jobq.keys()
		jl.sort_custom(func(a, b) -> bool: return int(jobq[a]) > int(jobq[b]))
		var jq := PackedStringArray()
		for i in mini(jl.size(), 5):
			jq.append("%s %d" % [jl[i], jobq[jl[i]]])
		s += " | queued jobs: " + ", ".join(jq)
	if not notes.is_empty():
		var nl := PackedStringArray()
		for k in notes:
			nl.append("%s %s" % [k, notes[k]])
		s += " | " + ", ".join(nl)
	late = late or crit_old > LATE_S
	_lag_worst_ms = 0.0
	return ("!" if late else "") + s
