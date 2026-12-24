extends SceneTree
## GtaFootsteps "land" sounds (gameplay fixes 10-25: the peds' land layers, melee__0b765e08 / 72dd70a5_*, played
## several times a second on a drive with no fall). Synthetic walkers at 72 fps, the land steps counted:
##   * a ped walking down a 20 % slope, one carried down a 15 % street at 15 m/s: no landing,
##   * a ped back among the nearest four 3 m lower than when it left, a pooled ped moved 2 m down to its next spot
##     and one snapped 1.6 m to the ground in one frame: no landing,
##   * a free fall of 3 m (with a motionless frame every third frame, the clock ticks) then standing: one landing.
## Run: Godot --headless --path . --script res://scripts/tests/test_footstep_lands.gd

const Footsteps := preload("res://scripts/audio/footsteps.gd")

class Counting extends "res://scripts/audio/footsteps.gd":
	var lands := 0
	func _step(_node: Node3D, _shoe: String, gait: String, _is_player: bool) -> void:
		if gait == "land":
			lands += 1

var fails := 0
const DT := 1.0 / 72.0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _ped(at: Vector3) -> Node3D:
	var p := Node3D.new()
	root.add_child(p)
	p.global_position = at
	return p

## `frames` frames of `fs` with `p` moved by move(frame) before each.
func _sim(fs: Counting, p: Node3D, frames: int, move: Callable) -> void:
	for f in frames:
		move.call(f)
		fs._process(DT)

func _run() -> void:
	var fs := Counting.new()
	root.add_child(fs)
	# walking down a 20 % slope at 1.5 m/s for 10 s
	var a := _ped(Vector3.ZERO)
	fs.peds = [a]
	_sim(fs, a, 720, func(_f: int) -> void: a.global_position += Vector3(1.5 * DT, -0.3 * DT, 0.0))
	check(fs.lands == 0, "walking down a slope: no landing (%d)" % fs.lands)
	# carried down a 15 % street at 15 m/s (2.25 m/s down), then level
	fs.lands = 0
	_sim(fs, a, 360, func(f: int) -> void: a.global_position += Vector3(15.0 * DT, (-2.25 * DT) if f < 300 else 0.0, 0.0))
	check(fs.lands == 0, "carried down a steep street: no landing (%d)" % fs.lands)
	# out of the nearest four for 2 s, back 3 m lower
	fs.lands = 0
	fs.peds = []
	_sim(fs, a, 144, func(_f: int) -> void: a.global_position += Vector3(0.0, -3.0 / 144.0, 0.0))
	fs.peds = [a]
	_sim(fs, a, 72, func(_f: int) -> void: pass)
	check(fs.lands == 0, "back among the nearest, lower: no landing (%d)" % fs.lands)
	# a pooled ped moved to its next spot 2 m down, a ground snap of 1.6 m
	fs.lands = 0
	_sim(fs, a, 72, func(f: int) -> void:
		if f == 10:
			a.global_position += Vector3(8.0, -2.0, 0.0)
		elif f == 40:
			a.global_position += Vector3(0.0, -1.6, 0.0))
	check(fs.lands == 0, "moved / snapped down: no landing (%d)" % fs.lands)
	# a free fall of 3 m, every third frame without motion, then standing
	fs.lands = 0
	var state := {"v": 0.0, "y": 0.0}
	_sim(fs, a, 144, func(f: int) -> void:
		if float(state["y"]) > -3.0:
			state["v"] = float(state["v"]) + 9.81 * DT
			if f % 3 != 2:
				var dy := minf(float(state["v"]) * DT * 1.5, 3.0 + float(state["y"]))
				state["y"] = float(state["y"]) - dy
				a.global_position += Vector3(0.0, -dy, 0.0))
	check(fs.lands == 1, "a 3 m fall: one landing (%d)" % fs.lands)
	print("footstep lands: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
