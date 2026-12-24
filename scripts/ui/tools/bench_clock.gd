extends Node
## Per-frame main-thread clock for the UI benches and tests (11-30: Performance.TIME_PROCESS is the worst frame of the
## last second, refreshed once a second, so it cannot give a frame's own time). Two stamp nodes bracket every node's
## _process (process priority -10^6 / +10^6) and _physics_process; the draw is timed from RenderingServer.frame_pre_draw
## to frame_post_draw (on the desktop the draw runs on the main thread; the headset draws on its render thread).
## Read in a node processed right after this one (priority FIRST + 1): the previous frame's `proc_ms` (every node's
## _process), `phys_prev_ms` (its physics steps) and `draw_ms` (its draw).
## No game classes referenced (the --script launchers load it before or after the autoloads alike).

const FIRST := -1000000
const LAST := 1000000

var proc_ms := 0.0
var phys_ms := 0.0
var phys_prev_ms := 0.0
var draw_ms := 0.0
var _p0 := 0
var _ph0 := 0
var _ph_acc := 0
var _d0 := 0
var _end: Node

class _End extends Node:
	var clock: Node
	func _process(_d: float) -> void:
		clock._proc_end()
	func _physics_process(_d: float) -> void:
		clock._phys_end()

func _ready() -> void:
	process_priority = FIRST
	process_physics_priority = FIRST
	process_mode = Node.PROCESS_MODE_ALWAYS
	_end = _End.new()
	_end.clock = self
	_end.process_priority = LAST
	_end.process_physics_priority = LAST
	_end.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_end)
	RenderingServer.frame_pre_draw.connect(func() -> void: _d0 = Time.get_ticks_usec())
	RenderingServer.frame_post_draw.connect(func() -> void:
		if _d0 > 0:
			draw_ms = (Time.get_ticks_usec() - _d0) / 1000.0)

## Real-time pacing (frames per second, 0: none): each frame starts no sooner than 1 / pace_fps after the last one
## (a wait before the frame's measured work). Engine.max_fps does nothing under --fixed-fps; the movies' tweens run on
## the wall clock (Avm1 GetTime), so an unpaced desktop run stretches every tween over far more frames than the
## headset's 45 or 72 a second, and a faster path more than a slower one.
var pace_fps := 72.0
var _last_start := 0

func _process(_d: float) -> void:
	if pace_fps > 0.0:
		var period := int(1000000.0 / pace_fps)
		var now := Time.get_ticks_usec()
		if _last_start > 0 and now - _last_start < period:
			OS.delay_usec(period - (now - _last_start))
		_last_start = Time.get_ticks_usec()
	# (a new frame: its physics steps ran before this)
	phys_prev_ms = phys_ms
	phys_ms = _ph_acc / 1000.0
	_ph_acc = 0
	_p0 = Time.get_ticks_usec()

func _proc_end() -> void:
	proc_ms = (Time.get_ticks_usec() - _p0) / 1000.0

func _physics_process(_d: float) -> void:
	_ph0 = Time.get_ticks_usec()

func _phys_end() -> void:
	_ph_acc += Time.get_ticks_usec() - _ph0
