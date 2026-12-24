extends SceneTree
## Streamer interior index (interiors.json) on a synthetic interior (no game
## data): an instance at GTA (100, 200, 10) turned 90 degrees about z, one
## room 4 x 2 x 3 m in the interior's frame.
## Run: Godot --headless --path . --script res://scripts/tests/test_interior_index.gd

const Streamer := preload("res://scripts/world/streamer.gd")
const C := Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))   # GTA -> Godot (columns)

func g(v: Vector3) -> Vector3:
	return Vector3(v.x, v.z, -v.y)

func _init() -> void:
	var ok := true
	# GTA rotation 90 deg about z, Godot basis = C R C^T
	var R := Basis(Vector3(0, 0, 1), PI / 2)
	var B := C * R * C.inverse()
	var o := g(Vector3(100, 200, 10))
	var e := {"name": "v_test", "id": "v_test#0", "streamed": true,
		"xf": [B.x.x, B.x.y, B.x.z, B.y.x, B.y.y, B.y.z, B.z.x, B.z.y, B.z.z, o.x, o.y, o.z],
		"aabb": [[o.x - 5, o.y - 1, o.z - 5], [o.x + 5, o.y + 5, o.z + 5]], "centre": [o.x, o.y, o.z], "radius": 30.0,
		"rooms": [{"name": "limbo", "limbo": true, "box": [[-50, -50, -50], [50, 50, 50]]},
			{"name": "room", "limbo": false, "box": [[0, 0, 0], [4, 2, 3]], "timecycle": "int_test"}],
		"tc_modifiers": [], "entity_sets": [], "lights": []}
	var dir := "user://test_interior_index"
	DirAccess.make_dir_recursive_absolute(dir)
	var f := FileAccess.open(dir + "/interiors.json", FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "interiors": [e]}))
	f.close()
	var s = Streamer.new()
	s.root = dir
	ok = ok and s.interiors().size() == 1
	# local (3, 1, 1.5) -> GTA world: R (3,1) = (-1, 3) -> (99, 203, 11.5)
	var inside := g(Vector3(99, 203, 11.5))
	var outside := g(Vector3(103, 201, 11.5))   # local (1, -3): outside the room
	var hit: Dictionary = s.interior_entry_at(inside)
	ok = ok and hit.get("id", "") == "v_test#0" and int(hit.get("room", -1)) == 1
	ok = ok and s.interior_entry_at(outside).is_empty()
	ok = ok and s.interior_entry_at(g(Vector3(0, 0, 0))).is_empty()
	s.free()
	print("test_interior_index: ", "PASS" if ok else "FAIL")
	quit(0 if ok else 1)
