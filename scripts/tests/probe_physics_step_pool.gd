extends SceneTree
## Stability round 14 diagnostic: what holds Godot's physics step (the headset's 1-4.5 s "physics step" frames).
## A few rigid bodies on a floor (so the step has islands to solve on the WorkerThreadPool), then per phase:
##   idle      nothing else running
##   low       the pool's low-priority threads busy (tasks sleeping 300 ms each)
##   high      high-priority tasks sleeping 300 ms each (as many as the pool has threads)
##   loads     threaded loads of the pack's collision parts (when gamedata/quest is there)
## Prints the worst physics step (last physics callback -> the next process frame) of each phase.
##   Godot --headless --path . --script res://scripts/tests/probe_physics_step_pool.gd

var _node: Node3D
var _phase := 0
var _frames := 0
var _worst := 0.0
var _ph_end := 0
var _tasks: Array[int] = []
var _loads: Array = []
const PHASES := ["idle", "low", "high", "high_few", "loads"]
const FRAMES := 40

class Probe:
	extends Node
	var owner_tree: SceneTree
	func _physics_process(_d: float) -> void:
		owner_tree.set("_ph_end", Time.get_ticks_usec())

func _initialize() -> void:
	_node = Node3D.new()
	root.add_child(_node)
	var floor_body := StaticBody3D.new()
	var fs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(200, 1, 200)
	fs.shape = box
	floor_body.add_child(fs)
	_node.add_child(floor_body)
	for i in 8:
		var rb := RigidBody3D.new()
		var cs := CollisionShape3D.new()
		var b := BoxShape3D.new()
		cs.shape = b
		rb.add_child(cs)
		rb.position = Vector3(i * 3.0, 2.0 + i, 0.0)
		_node.add_child(rb)
	var p := Probe.new()
	p.owner_tree = self
	p.process_physics_priority = 1000
	root.add_child(p)
	print("pool threads %d (low-priority ratio %s)" % [OS.get_processor_count(), ProjectSettings.get_setting("threading/worker_pool/low_priority_thread_ratio", "?")])
	process_frame.connect(_on_frame)

func _on_frame() -> void:
	var now := Time.get_ticks_usec()
	if _ph_end > 0:
		_worst = maxf(_worst, (now - _ph_end) / 1000.0)
	_frames += 1
	if _frames == 3:
		_start(PHASES[_phase])
	if _frames >= FRAMES:
		print("%-6s worst physics step %.1f ms" % [PHASES[_phase], _worst])
		for t in _tasks:
			WorkerThreadPool.wait_for_task_completion(t)
		_tasks.clear()
		for l in _loads:
			ResourceLoader.load_threaded_get(l)
		_loads.clear()
		_phase += 1
		_frames = 0
		_worst = 0.0
		if _phase >= PHASES.size():
			quit()

func _start(phase: String) -> void:
	_worst = 0.0
	match phase:
		"low":
			for i in OS.get_processor_count() * 2:
				_tasks.append(WorkerThreadPool.add_task(func() -> void: OS.delay_msec(300), false))
		"high":
			for i in OS.get_processor_count() * 2:
				_tasks.append(WorkerThreadPool.add_task(func() -> void: OS.delay_msec(300), true))
		"high_few":
			# fewer than the pool's threads (the headset's pipeline compiles beside a pool with spare threads)
			for i in maxi(OS.get_processor_count() - 4, 1):
				_tasks.append(WorkerThreadPool.add_task(func() -> void: OS.delay_msec(300), true))
		"loads":
			var dir := "res://gamedata/quest/m"
			var d := DirAccess.open(dir)
			if d == null:
				print("SKIP loads (no %s)" % dir)
				return
			var n := 0
			for f in d.get_files():
				if f.contains("_col") and f.ends_with(".res") and n < 48:
					_loads.append(dir.path_join(f))
					ResourceLoader.load_threaded_request(dir.path_join(f), "", false)
					n += 1
			print("loads: %d collision parts requested" % n)
