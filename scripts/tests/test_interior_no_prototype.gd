extends SceneTree
## Headless check (synthetic data), release 0.1 (12-23): a world without the prototype interiors index
## (gamedata/env/interiors, which a fresh conversion does not make) still lights the pack's streamed interiors: the
## 0.5 s pass sets env.inside and makes the entry's lamps, and undoes both when the camera leaves.
## Run: Godot --headless --path . --script res://scripts/tests/test_interior_no_prototype.gd

const QI := preload("res://scripts/world/quest_interiors.gd")

class FakeStreamer extends Node3D:
	var list: Array = []
	var extra_interiors: Array = []
	func interiors() -> Array:
		return list
	func all_interiors() -> Array:
		return list
	func interior_tracked(p: Vector3) -> Dictionary:
		return list[0] if p.length() < 5.0 else {}

class FakeWorld extends Node3D:
	var streamer: Node3D
	var lights = null

class FakeEnv extends Node:
	var inside := false
	var weather = null
	var pre_exposure := 1.0

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _lamps(qi: Node) -> int:
	return qi.find_children("*", "Light3D", true, false).size()

func _initialize() -> void:
	await process_frame
	var w := FakeWorld.new()
	root.add_child(w)
	var cam := Camera3D.new()
	w.add_child(cam)
	cam.make_current()
	var qi: Node3D = QI.new()
	var env := FakeEnv.new()
	w.add_child(env)
	qi.env = env
	w.add_child(qi)
	qi.entries = []   # no prototype index, whatever this checkout's gamedata holds
	qi.set_process(false)
	qi._process_body(1.0)
	check(not env.inside and _lamps(qi) == 0, "no streamer yet: nothing to light")
	var st := FakeStreamer.new()
	st.list = [{"id": "bank#0", "name": "bank", "centre": [0.0, 0.0, 0.0], "radius": 40.0, "rooms": [], "lights": [
		{"pos": [0.0, 3.0, 0.0], "dir": [0.0, -1.0, 0.0], "type": 2, "colour": [1.0, 1.0, 1.0], "intensity": 8.0,
		"falloff": 10.0, "falloff_exponent": 32.0, "cone_inner": 0.0, "cone_outer": 60.0, "hours": 0xFFFFFF}]}]
	w.add_child(st)
	w.streamer = st
	qi._process_body(1.0)
	check(env.inside, "in the bank: env.inside")
	check(_lamps(qi) == 1, "in the bank: its lamp is lit")
	cam.position = Vector3(100, 0, 0)
	qi._process_body(1.0)
	await process_frame
	check(not env.inside and _lamps(qi) == 0, "100 m away: outside, the lamp freed")
	print("test_interior_no_prototype: %d failures" % fails)
	quit(1 if fails > 0 else 0)
