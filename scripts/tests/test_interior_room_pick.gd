extends SceneTree
## Release 0.1 (12-23): the real lights of a large interior are the ones around the room the camera is in
## (QuestInteriors._pick_for_room), a small one's stay the ones around its middle, and so do a long tunnel's.
## Run: Godot --headless --path . --script res://scripts/tests/test_interior_room_pick.gd
const Interiors := preload("res://scripts/world/quest_interiors.gd")
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _room(x: float, half: float) -> Dictionary:
	return {"name": "r", "limbo": false, "aabb": [[x - half, 0, -4], [x + half, 4, 4]]}

func _entry(id: String, x: float, half: float) -> Dictionary:
	var ls := []
	for k in 20:   # 20 lamps in the middle, 20 by the far room
		for bx in [0.0, x]:
			ls.append({"pos": [bx + 0.05 * k, 3, 0], "dir": [0, -1, 0], "type": 1, "colour": [1, 1, 1], "intensity": 10.0, "falloff": 4.0,
				"falloff_exponent": 8.0, "cone_inner": 0.0, "cone_outer": 40.0, "hours": 16777215})
	return {"id": id, "name": id, "centre": [0, 0, 0], "light_centre": [0, 0, 0], "radius": 60.0, "portal_list": [],
		"rooms": [{"name": "limbo", "limbo": true, "aabb": [[-30, 0, -5], [30, 4, 5]]}, _room(x, half)], "lights": ls}

func _init() -> void:
	Interiors.OLD_PICK = OS.get_environment("QC_OLD_INTERIOR_PICK") == "1"
	var holder := Node3D.new()
	root.add_child(holder)
	for c in [["bank#0", 18.0, 7.0, 18.0], ["house#0", 5.0, 3.0, 0.0], ["tunnel#0", 30.0, 60.0, 0.0]]:
		var qi = Interiors.new()
		holder.add_child(qi)
		var e := _entry(c[0], c[1], c[2])
		var n := Node3D.new()
		qi.add_child(n)
		qi._loaded["s:" + str(c[0])] = n
		qi._streamed_root_lights("s:" + str(c[0]), n, e)
		var first := n.get_child(0)
		e["room"] = 1
		qi._pick_for_room(e)
		var want: float = 0.0 if Interiors.OLD_PICK else c[3]
		var near := 0
		var lit := 0
		for l in n.get_children():
			if l is Light3D and not l.is_queued_for_deletion():
				lit += 1
				near += int(absf((l as Light3D).position.x - want) < 2.0)
		check(lit == 16 and near == 16, "%s: 16 real lights, %d around x %.0f" % [c[0], near, want])
		if want == 0.0:
			check(n.get_child(0) == first, "%s: its lights were not made again" % c[0])
		check((qi._extra["s:" + str(c[0])] as Array).size() == 24, "%s: the other 24 stay light volumes" % c[0])
		var again := n.get_child(0)
		qi._pick_for_room(e)
		check(n.get_child(0) == again, "%s: the same room again changes nothing" % c[0])
	print("test_interior_room_pick: ", "PASS" if fails == 0 else "FAIL (%d)" % fails)
	quit(1 if fails > 0 else 0)
