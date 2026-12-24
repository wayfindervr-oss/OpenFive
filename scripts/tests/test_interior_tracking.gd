extends SceneTree
## Streamer.interior_tracked (rooms entered and left through their portals) on a
## synthetic interior: one room whose box is a 100 x 100 m square with portals to
## the exterior at two opposite corners (x = 0, y 0..10; x = 100, y 90..100), as
## the diagonal road tunnels cs2_roadsb_tunnel_01-03 are. A road through the box
## that misses the portals never counts as inside; a drive in through a portal
## does; a jump (fast travel) into the box does.
## Run: Godot --headless --path . --script res://scripts/tests/test_interior_tracking.gd

const Streamer := preload("res://scripts/world/streamer.gd")

func g(v: Vector3) -> Vector3:
	return Vector3(v.x, v.z, -v.y)

func _quad_x(x: float, y0: float, y1: float) -> Array:
	return [[x, y0, 0], [x, y0, 10], [x, y1, 10], [x, y1, 0]]

var s

func step(p: Vector3) -> bool:
	s._trk_frame = -1   # one call per frame in the game; here every call is a new frame
	return not (s.interior_tracked(g(p)) as Dictionary).is_empty()

func drive(a: Vector3, b: Vector3, n: int) -> Array:
	var out := []
	for i in n + 1:
		out.append(step(a.lerp(b, float(i) / n)))
	return out

func _init() -> void:
	var ok := true
	var e := {"name": "v_tun", "id": "v_tun#0", "streamed": true,
		"xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0],
		"aabb": [[0, 0, -100], [100, 10, 0]], "centre": [50, 5, -50], "radius": 71.0,
		"rooms": [{"name": "limbo", "limbo": true, "box": [[-1, -1, -1], [101, 101, 11]]},
			{"name": "tunnel", "limbo": false, "box": [[0, 0, 0], [100, 100, 10]], "timecycle": "tunnel_orange"}],
		"portal_list": [{"from": 1, "to": 0, "flags": 0, "corners": _quad_x(0, 0, 10)},
			{"from": 1, "to": 0, "flags": 0, "corners": _quad_x(100, 90, 100)}],
		"tc_modifiers": [], "entity_sets": [], "lights": []}
	var dir := "user://test_interior_tracking"
	DirAccess.make_dir_recursive_absolute(dir)
	var f := FileAccess.open(dir + "/interiors.json", FileAccess.WRITE)
	# interior round 1: a small room (a car park over the tunnel) inside the big box: the smaller room wins
	var c := {"name": "v_park", "id": "v_park#0", "streamed": true,
		"xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 70, 0, -70],
		"aabb": [[70, 0, -80], [80, 10, -70]], "centre": [75, 5, -75], "radius": 32.0,
		"rooms": [{"name": "limbo", "limbo": true, "box": [[-1, -1, -1], [11, 11, 11]]},
			{"name": "park", "limbo": false, "box": [[0, 0, 0], [10, 10, 8]], "timecycle": "carpark"}],
		"portal_list": [{"from": 1, "to": 0, "flags": 0, "corners": _quad_x(0, 0, 10)}],
		"tc_modifiers": [], "entity_sets": [], "lights": []}
	f.store_string(JSON.stringify({"version": 1, "interiors": [e, c]}))
	f.close()
	s = Streamer.new()
	s.root = dir
	# the box test alone calls the middle of the square inside
	ok = ok and not (s.interior_entry_at(g(Vector3(50, 50, 2))) as Dictionary).is_empty()
	# a road across the square at y = 50, missing both portals, 7.5 m steps: never inside
	step(Vector3(-30, 50, 2))
	var r1 := drive(Vector3(-20, 50, 2), Vector3(120, 50, 2), 19)
	ok = ok and not r1.has(true)
	# driving in through the portal at x = 0 (y = 5): inside from the first step past it
	step(Vector3(-30, 5, 2))
	var r2 := drive(Vector3(-15, 5, 2), Vector3(45, 5, 2), 8)
	ok = ok and not r2[0] and not r2[1] and r2[3] and r2[8]
	# and out again the same way: outside once past the portal, though still in the box's
	# corner region only by its portal plane (x < 0 is outside the box anyway)
	var r3 := drive(Vector3(45, 5, 2), Vector3(-15, 5, 2), 8)
	ok = ok and r3[0] and not r3[8]
	# a fast travel (jump > 50 m) into the square: inside by the box
	step(Vector3(-300, 50, 2))
	ok = ok and step(Vector3(50, 50, 2))
	# the small room inside the big box: by the box alone and by a jump, the car park, not the tunnel
	ok = ok and str((s.interior_entry_at(g(Vector3(75, 75, 2))) as Dictionary).get("id", "")) == "v_park#0"
	step(Vector3(-300, 50, 2))
	s._trk_frame = -1
	ok = ok and str((s.interior_tracked(g(Vector3(75, 75, 2))) as Dictionary).get("id", "")) == "v_park#0"
	s.free()
	print("test_interior_tracking: ", "PASS" if ok else "FAIL", " ", r1, r2, r3)
	quit(0 if ok else 1)
