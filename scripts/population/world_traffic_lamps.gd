class_name WorldTrafficLamps
extends Node3D
## The traffic-light lamps as world content: drawn whether or not the ambient
## population runs (`--no-population`, `--no-peds`, `--no-traffic`); off with
## `--no-traffic-lamps` (main.gd). The props carry no lit lens geometry, so the
## game lights them in code: here the area's PopData (lights + lamp anchors) and
## a TrafficLights on the engine clock (TrafficLights.use_clock), the same clock
## the population's cars stop by, so lamps and cars agree without sharing state.
## The area follows the camera (PopData.area_for, checked once a second); outside
## the population areas the island's junctions from lamps.json (PopData.load_lamps).

const LAMP_CELL := 200.0     ## m, lamps.json subsets are loaded per cell of the camera
const LAMP_RADIUS := 450.0   ## m around the cell's centre (lit lenses read to ~300 m)

var world: Node              ## QuestWorld (optional)
var camera: Camera3D         ## defaults to the viewport camera
var area := ""
var data: PopData
var lights: TrafficLights
var lamps: TrafficLamps
var _check_t := 0.0

func _process(dt: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(dt)
	FrameProbe.add("lamps", Time.get_ticks_usec() - t0)

func _process_body(dt: float) -> void:
	if not PopData.exists():
		return
	_check_t -= dt
	if _check_t <= 0.0:
		_check_t = 1.0
		var c := camera if camera else get_viewport().get_camera_3d()
		# with the island's population tiles the lamps always come from lamps.json: the tiles' lights carry
		# the same stable ids (phase offsets) as lamps.json, a named area's lights do not
		var want := PopData.area_for(c.global_position) if c and not PopData.tiles_exist() else ""
		# outside the population areas: the island's junctions (lamps.json) around
		# the camera, reloaded per LAMP_CELL cell
		if want.is_empty() and c and PopData.lamps_exist():
			want = "lamps:%d,%d" % [floori(c.global_position.x / LAMP_CELL), floori(c.global_position.z / LAMP_CELL)]
		if want != area:
			var tl := Time.get_ticks_usec()
			_load(want, c.global_position if c else Vector3.ZERO, true)
			FrameProbe.add("lamps.load", Time.get_ticks_usec() - tl)
	_poll_job()
	if not _release_wait.is_empty():
		_release_step()
	if lights:
		lights.advance(dt)
	if lamps:
		var h := 14.0
		if world and "weather" in world and world.weather != null and world.weather.has_method("hour"):
			h = float(world.weather.hour())
		lamps.night = h >= 20.0 or h < 6.0

## Perf round 2: the cell's lamps.json subset (or the area) is read, and its TrafficLights built, on a worker;
## the old lamps stay until the new ones are in (on the main thread each 200 m cell cost 75-160 ms on the
## desktop proxy: the freeway drive crossed one every ~7 s).
var _job := -1
var _job_name := ""
var _job_out: Array = []

## `spread`: the running game (on a worker, swapped in when done); else at once (tests)
func _load(name: String, at: Vector3 = Vector3.ZERO, spread := false) -> void:
	area = name
	if name.is_empty():
		_swap(null, null)
		return
	if not spread:
		_job_name = name
		_load_job(name, at)
		_swap(_job_out[0], _job_out[1])
		_job_out = []
		return
	if _job >= 0:
		return   # the running job finishes first; _poll_job then sees the area changed and asks again
	_job_name = name
	_job_out = []
	_job = LoaderWatch.add_task(_load_job.bind(name, at), false, "traffic lamps")

func _load_job(name: String, at: Vector3) -> void:
	var d := PopData.new()
	var ok := false
	if name.begins_with("lamps:"):
		# the cell's centre, so every load of a cell holds the same junctions
		var c := Vector3((floorf(at.x / LAMP_CELL) + 0.5) * LAMP_CELL, 0.0, (floorf(at.z / LAMP_CELL) + 0.5) * LAMP_CELL)
		ok = d.load_lamps(c, LAMP_RADIUS)
	else:
		ok = d.load_area(name)
	if not ok:
		_job_out = [null, null]
		return
	var l := TrafficLights.new().setup(d)
	l.use_clock = true
	l.advance(0.0)
	# (freeway main thread 11-12: the cell's lamp list made here, on the worker, not in the swap's frame)
	_job_out = [d, l] if OLD_LAMP_SWAP else [d, l, TrafficLamps.lamp_list(d, l)]

func _poll_job() -> void:
	if _job < 0 or not WorkerThreadPool.is_task_completed(_job):
		return
	# main-thread round 5b (11-11, user OK 11-11): a loaded cell's lamps are swapped in in a lighter frame under the
	# frame budget, 4 frames at most (the old cell's lamps stay meanwhile). QC_OLD_LIGHT_BUDGET=1: at once.
	var gated := OS.get_environment("QC_OLD_LIGHT_BUDGET") != "1"
	if gated and not FrameBudget.allow(&"lamps.swap", FrameBudget.LOW, 4):
		return
	_swap_done = gated
	FrameProbe.wait_task(_job, "world_traffic_lamps")
	_job = -1
	var out := _job_out
	_job_out = []
	if _job_name != area:
		area = ""   # the camera moved on meanwhile: asked again at the next check
		_check_t = 0.0
		return
	_swap(out[0] if out.size() > 0 else null, out[1] if out.size() > 1 else null, out[2] if out.size() > 2 else null)
	if _swap_done:
		FrameBudget.done(&"lamps.swap")

var _swap_done := false

## Freeway main thread (11-12): a cell's swap was 11.8 ms on the headset's freeway, once every ~9 s (the frame
## budget's `lamps.swap`). Three parts of it leave the swap's frame: the cell's lamp list (every head's place, facing
## and phase: plain data) is made by the loading worker; the lens disc is one mesh for every set; and the old cell's
## data and lights (a PopData of every junction within 450 m) are let go on a worker, RELEASE_AFTER_FRAMES frames
## later (once the old lamps' node, freed at the frame's end, has let go of them), not in the swap's frame.
## What the swap still does: the new set's MultiMesh and its first refresh. QC_OLD_LAMP_SWAP=1: all in the swap's
## frame, as before.
static var OLD_LAMP_SWAP := OS.get_environment("QC_OLD_LAMP_SWAP") == "1"
const RELEASE_AFTER_FRAMES := 3
var _release_wait: Array = []   ## [[box, frames waited]]
var released := 0               ## (tests, measurement) boxes handed to a worker

func _swap(d: PopData, l: TrafficLights, list: Variant = null) -> void:
	var tsw := Time.get_ticks_usec()
	if not OLD_LAMP_SWAP and (data != null or lights != null) and is_inside_tree():
		_release_wait.append([[data, lights], 0])
	if lamps:
		lamps.queue_free()
		lamps = null
	data = d
	lights = l
	if d == null or l == null:
		return
	lamps = TrafficLamps.new()
	lamps.name = "Lamps"
	lamps.setup(data, lights, list)
	add_child(lamps)
	FrameProbe.add("lamps.swap", Time.get_ticks_usec() - tsw)

## Once a frame: the old cells' boxes that have waited go to a worker (their frees are its).
func _release_step() -> void:
	for i in range(_release_wait.size() - 1, -1, -1):
		var e: Array = _release_wait[i]
		e[1] = int(e[1]) + 1
		if int(e[1]) >= RELEASE_AFTER_FRAMES:
			_release_wait.remove_at(i)
			var box: Array = e[0]
			released += 1
			TaskReaper.adopt([LoaderWatch.add_task(func() -> void: box.clear(), false, "traffic lamps release")])

func _exit_tree() -> void:
	if _job >= 0:
		FrameProbe.wait_task(_job, "world_traffic_lamps")
		_job = -1