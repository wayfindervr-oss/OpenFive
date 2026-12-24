extends SceneTree
## Per-room interior visibility (Streamer.update_rooms) on a synthetic
## interior (no game data): an unrotated instance at GTA (0, 0, 0) with three
## rooms in a row along x (1: 0..4, 2: 4..8, 3: 50..54) and portals
## limbo->1 at x=0, 1->2 at x=4, 2->3 at x=50 (far down a corridor).
## Run: Godot --headless --path . --script res://scripts/tests/test_interior_rooms.gd

const Streamer := preload("res://scripts/world/streamer.gd")

func g(v: Vector3) -> Vector3:
	return Vector3(v.x, v.z, -v.y)

func _quad(x: float) -> Array:
	return [[x, -1, 0], [x, 1, 0], [x, 1, 2], [x, -1, 2]]

func _init() -> void:
	var ok := true
	var e := {"name": "v_test", "id": "v_test#0", "streamed": true,
		"xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0],
		"aabb": [[0, 0, -2], [54, 3, 2]], "centre": [27, 1, 0], "radius": 52.0,
		"rooms": [{"name": "limbo", "limbo": true, "box": [[-60, -60, -60], [60, 60, 60]]},
			{"name": "a", "limbo": false, "box": [[0, -2, 0], [4, 2, 3]]},
			{"name": "b", "limbo": false, "box": [[4, -2, 0], [8, 2, 3]]},
			{"name": "c", "limbo": false, "box": [[50, -2, 0], [54, 2, 3]]}],
		"portal_list": [{"from": 0, "to": 1, "flags": 0, "corners": _quad(0)},
			{"from": 1, "to": 2, "flags": 0, "corners": _quad(4)},
			{"from": 2, "to": 3, "flags": 0, "corners": _quad(50)}],
		"tc_modifiers": [], "entity_sets": [], "lights": []}
	var dir := "user://test_interior_rooms"
	DirAccess.make_dir_recursive_absolute(dir)
	var f := FileAccess.open(dir + "/interiors.json", FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "interiors": [e]}))
	f.close()
	var s = Streamer.new()
	s.root = dir
	for k in ["@v_test#0:1", "@v_test#0:2", "@v_test#0:3", "@v_test#0:1!"]:
		s._room_iid[k] = "v_test#0"
	# inside room 1: rooms 1 and 2 (portal at 4 m), not 3 (portal 49 m away)
	s.update_rooms(g(Vector3(2, 0, 1)))
	ok = ok and s.es_active["@v_test#0:1"] and s.es_active["@v_test#0:2"] and not s.es_active["@v_test#0:3"]
	ok = ok and s._room_near.has("v_test#0")
	# outside, 10 m from the door: room 1 through the door, 2 through 1, not 3
	s.update_rooms(g(Vector3(-10, 0, 1)))
	ok = ok and s.es_active["@v_test#0:1"] and s.es_active["@v_test#0:2"] and not s.es_active["@v_test#0:3"]
	# outside, 40 m from the door: nothing visible, still loaded (within 60 m)
	s.update_rooms(g(Vector3(-40, 0, 1)))
	ok = ok and not s.es_active["@v_test#0:1"] and s._room_near.has("v_test#0")
	# 100 m away: not even loaded
	s.update_rooms(g(Vector3(-100, 0, 1)))
	ok = ok and not s._room_near.has("v_test#0")
	# inside room 3: 3, and 2 through the far portal (at 0..4 m), 1 beyond (45 m limit from the camera: 46 m away)
	s.update_rooms(g(Vector3(52, 0, 1)))
	ok = ok and s.es_active["@v_test#0:3"] and s.es_active["@v_test#0:2"] and not s.es_active["@v_test#0:1"]
	# view backdrop of room 1 ("!"): only from inside room 1, not from room 2 or outside
	s.update_rooms(g(Vector3(2, 0, 1)))
	ok = ok and s.es_active["@v_test#0:1!"]
	s.update_rooms(g(Vector3(6, 0, 1)))
	ok = ok and not s.es_active["@v_test#0:1!"] and s.es_active["@v_test#0:1"]
	s.update_rooms(g(Vector3(-10, 0, 1)))
	ok = ok and not s.es_active["@v_test#0:1!"]
	# clock / weather ymap group: vb_36_evening 18-23 h in CLEAR / EXTRASUNNY
	var mask := 0
	for h in range(18, 24):
		mask |= 1 << h
	s.map_groups = {"%vb_36_evening": {"hours": mask, "weathers": ["CLEAR", "EXTRASUNNY"]}}
	s.hour = 11.0; s.weather_name = "CLEAR"; s.update_map_groups()
	ok = ok and not s.es_active["%vb_36_evening"]
	s.hour = 19.5; s.update_map_groups()
	ok = ok and s.es_active["%vb_36_evening"]
	s.weather_name = "RAIN"; s.update_map_groups()
	ok = ok and not s.es_active["%vb_36_evening"]
	s.free()
	print("test_interior_rooms: ", "PASS" if ok else "FAIL")
	quit(0 if ok else 1)
