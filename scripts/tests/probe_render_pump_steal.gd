extends SceneTree
## Separate render thread deadlock (11-04): in Godot 4.7.2 the render thread is a WorkerThreadPool "pump task"
## (RenderingServerDefault::init, add_task(..., p_pump_task = true)) that waits for commands in
## WorkerThreadPool::yield(). While it yields, _wait_collaboratively() hands it any queued non-pump task. A task run
## there blocks the render thread's command queue until it returns: if that task waits (directly, or on a load another
## thread holds) for a thread that is itself in a synchronous RenderingServer call (push_and_ret / push_and_sync:
## every RS getter from a worker), nothing can move. This probe builds that cycle on purpose:
##   1. every pool thread but the render thread is made busy (high-priority spinners);
##   2. task A is posted: the only thread offered it is the yielding render thread;
##   3. the spinners stop and task B makes a synchronous RS call (mesh_get_surface_count) from a worker;
##   4. A waits (up to HOLD_MS) for B's call to return.
## Stock engine: A runs on the render thread and B's call waits the whole HOLD_MS (a real load never times out: the
## headset's frozen loading screen). With patch 0005 (tools/godot_patches): A never runs on the render thread.
## Run: Godot --headless --path . --render-thread separate --script res://scripts/tests/probe_render_pump_steal.gd
## Prints `[pump_steal] RESULT stolen=<n>/<rounds> worker_cycles=<n> -> DEADLOCK|OK` (exit code 1 when any A ran on
## the render thread).

const HOLD_MS := 3000
const ROUNDS := 6

var _m := Mutex.new()
var _spin_started := 0
var _release := false
var _a_started := false
var _a_on_render := false
var _b_done := false
var _b_ms := 0.0
var _b_on_render := false
var _a_gave_up := false

func _init() -> void:
	_run.call_deferred()

func _spinner() -> void:
	_m.lock()
	_spin_started += 1
	_m.unlock()
	while true:
		_m.lock()
		var r := _release
		_m.unlock()
		if r:
			return
		OS.delay_usec(200)

func _task_a() -> void:
	var on_rt := RenderingServer.is_on_render_thread()
	_m.lock()
	_a_started = true
	_a_on_render = on_rt
	_m.unlock()
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < HOLD_MS:
		_m.lock()
		var d := _b_done
		_m.unlock()
		if d:
			return
		OS.delay_usec(500)
	_a_gave_up = true

func _task_b(mesh: RID) -> void:
	_b_on_render = RenderingServer.is_on_render_thread()
	var t0 := Time.get_ticks_usec()
	RenderingServer.mesh_get_surface_count(mesh)   # FUNC1RC: push_and_ret to the render thread from a worker
	_m.lock()
	_b_ms = (Time.get_ticks_usec() - t0) / 1000.0
	_b_done = true
	_m.unlock()

func _wait_until(cond: Callable, ms: int) -> bool:
	var t0 := Time.get_ticks_msec()
	while not bool(cond.call()):
		if Time.get_ticks_msec() - t0 > ms:
			return false
		await process_frame
	return true

func _run() -> void:
	var n: int = OS.get_processor_count()
	var cfg: int = int(ProjectSettings.get_setting("threading/worker_pool/max_threads", -1))
	if cfg > 0:
		n = cfg
	print("[pump_steal] pool threads %d, render thread model %s" % [n, str(ProjectSettings.get_setting("rendering/driver/threads/thread_model"))])
	var mesh := RenderingServer.mesh_create()
	var deadlocks := 0
	var stolen_n := 0
	for round in ROUNDS:
		_spin_started = 0
		_release = false
		_a_started = false
		_a_on_render = false
		_b_done = false
		_b_ms = 0.0
		_b_on_render = false
		_a_gave_up = false
		var spin_ids: Array[int] = []
		for i in n - 1:
			spin_ids.append(WorkerThreadPool.add_task(_spinner, true, "pump_steal spinner"))
		await _wait_until(func() -> bool: return _spin_started >= n - 1, 2000)
		var a := WorkerThreadPool.add_task(_task_a, true, "pump_steal A")
		var got := await _wait_until(func() -> bool: return _a_started, 1500)
		_m.lock()
		_release = true
		_m.unlock()
		var b := WorkerThreadPool.add_task(_task_b.bind(mesh), true, "pump_steal B")
		# (frames keep going here only while the render thread flushes: a stuck one stalls this loop as well)
		await _wait_until(func() -> bool: return _b_done, HOLD_MS + 4000)
		for id in spin_ids:
			WorkerThreadPool.wait_for_task_completion(id)
		WorkerThreadPool.wait_for_task_completion(a)
		WorkerThreadPool.wait_for_task_completion(b)
		var dead := _a_on_render and _b_ms > HOLD_MS * 0.8
		if _a_on_render:
			stolen_n += 1
		if dead:
			deadlocks += 1
		print("[pump_steal] round %d: A started %s, on render thread %s, B on render thread %s, B's sync call %.1f ms, A gave up %s%s" % [round, got, _a_on_render, _b_on_render, _b_ms, _a_gave_up,
			"  <- cycle (held until A gave up)" if dead else ""])
	RenderingServer.free_rid(mesh)
	# (a stolen A also holds the main thread: its frame tail's RenderingServer sync waits for the render thread, so B
	# is often only posted once A gave up, and then runs on the render thread too; the headset's frozen loading screen)
	print("[pump_steal] RESULT stolen=%d/%d worker_cycles=%d -> %s" % [stolen_n, ROUNDS, deadlocks, "DEADLOCK" if stolen_n > 0 else "OK"])
	quit(1 if stolen_n > 0 else 0)
