extends SceneTree
## Perf round 72 on High (6), MEASUREMENT ONLY: what an empty script callback costs per frame / tick on this machine
## (the subtree marks' empty _physics_process, idle dials / paused GFX players' _process), and what a subtree mark's
## own _process costs (FrameProbe: a time read, the object count, the section add).
## Run: Godot --headless --path . --script res://scripts/tests/probe_callback_cost.gd

const N := 200
const FRAMES := 300

class Empty extends Node:
	func _physics_process(_d: float) -> void:
		pass

class EmptyProc extends Node:
	func _process(_d: float) -> void:
		pass

class MarkLike extends Node:
	static var prev := -1
	static var delta := {}
	var key := "Main/Something"
	func _process(_d: float) -> void:
		var now := Time.get_ticks_usec()
		FrameProbe.last_mark = key
		var oc := int(Performance.get_monitor(Performance.OBJECT_COUNT))
		if prev >= 0 and oc != prev:
			delta[key] = int(delta.get(key, 0)) + oc - prev
		prev = oc
		if now < 0:
			print(now)

var _t0 := 0
var _phase := 0
var _f := 0
var _nodes: Array = []
var _times: Array = []

func _init() -> void:
	_start.call_deferred()

func _start() -> void:
	_set_phase(0)

func _set_phase(p: int) -> void:
	for n in _nodes:
		n.queue_free()
	_nodes.clear()
	_phase = p
	_f = 0
	for i in N:
		var n: Node = null
		match p:
			1: n = Empty.new()
			2: n = EmptyProc.new()
			3: n = MarkLike.new()
		if n != null:
			root.add_child(n)
			_nodes.append(n)

func _process(_d: float) -> bool:
	var now := Time.get_ticks_usec()
	if _f == 10:
		_t0 = now
	_f += 1
	if _f == FRAMES + 10:
		var per_frame := float(now - _t0) / FRAMES
		_times.append(per_frame)
		if _phase < 3:
			_set_phase(_phase + 1)
		else:
			var base: float = _times[0]
			print("[callback_cost] base frame %.1f us (headless, %d physics ticks a frame at most %d)" % [base, Engine.physics_ticks_per_second, Engine.max_physics_steps_per_frame])
			print("[callback_cost] empty _physics_process: %.3f us a node a frame" % ((_times[1] - base) / N))
			print("[callback_cost] empty _process:         %.3f us a node a frame" % ((_times[2] - base) / N))
			print("[callback_cost] subtree-mark _process:  %.3f us a node a frame" % ((_times[3] - base) / N))
			quit(0)
	return false
