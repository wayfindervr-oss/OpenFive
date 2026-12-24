extends SceneTree
## Tunnel see-through (11-11; converter/FORMATS.md "Bouncing rigs and the tunnel (11-11)"): a visible room's cells open,
## and from inside an interior the rooms of the interior behind a shared opening are visible. Synthetic (no game data):
## two road tunnels in a row along GTA y, as ch1_roadsdint_tun2 / _tun1 are: interior a (y 0..180) and b (y 180..360),
## each one room 20 m wide and 8 m high with an exterior portal at each end; a's north portal and b's south portal are
## the same quad. Each tunnel's room unit is an entity-set unit of a sub-chunk in a level-1 cell of its own, whose
## hand-over box (c_lbox) is the 64 m grid square at the tunnel's middle, as the pack's are.
## Checked: 100 m before a's mouth nothing is on and the boxes are the pack's; 20 m before it a's room is on and its
## cell's box reaches the camera (distance 0: the cell opens before the mouth; by the pack's box it is 78 m away, past
## Normal's 45.5 m); inside a, b's room is on too and b's cell's box reaches the camera; back outside both boxes are
## the pack's again, to the bit. With QC_OLD_ROOM_CELLS / QC_OLD_ROOM_LINKS the old answers.
## Run: Godot --headless --path . --script res://scripts/tests/test_room_cells.gd

const Streamer := preload("res://scripts/world/streamer.gd")
const R1_NORMAL := 45.5

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func g(v: Vector3) -> Vector3:
	return Vector3(v.x, v.z, -v.y)

func _quad(y: float) -> Array:
	return [[-10, y, 0], [-10, y, 8], [10, y, 8], [10, y, 0]]

func _tunnel(name: String, y0: float) -> Dictionary:
	return {"name": name, "id": name + "#0", "streamed": true,
		"xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, -y0],
		"aabb": [[-10, 0, -(y0 + 180.0)], [10, 8, -y0]], "centre": [0, 4, -(y0 + 90.0)], "radius": 116.0,
		"rooms": [{"name": "limbo", "limbo": true, "box": [[-12, -2, -1], [12, 182, 9]]},
			{"name": "tube", "limbo": false, "box": [[-10, 0, 0], [10, 180, 8]], "timecycle": "tunnel_yellow"}],
		"portal_list": [{"from": 1, "to": 0, "flags": 64, "corners": _quad(0)}, {"from": 1, "to": 0, "flags": 64, "corners": _quad(180)}],
		"tc_modifiers": [], "entity_sets": [], "lights": []}

func _streamer(dir: String):
	var s = Streamer.new()
	s.root = dir
	s.es_keys = PackedStringArray(["@a#0:1", "@b#0:1"])
	for k in s.es_keys:
		s._room_iid[k] = String(k).substr(1, String(k).rfind(":") - 1)
		s.es_active[k] = false
	# two level-1 cells, one sub-chunk each, each with its tunnel's room unit
	s.c_level = PackedByteArray([1, 1])
	s.c_sub_off = PackedInt32Array([0, 1, 2])
	s.c_sub = PackedInt32Array([0, 1])
	s.s_es_off = PackedInt32Array([0, 1, 2])
	s.s_es_k = PackedInt32Array([0, 1])
	s.s_es_u = PackedInt32Array([0, 1])
	# the hand-over boxes: the 64 m squares at the tunnels' middles (Godot: z = -y)
	s.c_lbox = PackedFloat32Array([-32, 0, -122, 32, 8, -58, -32, 0, -302, 32, 8, -238])
	s.c_aabb = PackedFloat32Array([-10, 0, -180, 10, 8, 0, -10, 0, -360, 10, 8, -180])
	return s

func _at(s, p: Vector3) -> void:
	s.update_rooms(g(p))
	s._room_cell_boxes(g(p))

func _init() -> void:
	var dir := "user://test_room_cells"
	DirAccess.make_dir_recursive_absolute(dir)
	var f := FileAccess.open(dir + "/interiors.json", FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "interiors": [_tunnel("a", 0.0), _tunnel("b", 180.0)]}))
	f.close()
	var old_cells := OS.get_environment("QC_OLD_ROOM_CELLS") == "1"
	var old_links := OS.get_environment("QC_OLD_ROOM_LINKS") == "1"
	Streamer.OLD_ROOM_CELLS = old_cells
	Streamer.OLD_ROOM_LINKS = old_links
	var s = _streamer(dir)
	var base: PackedFloat32Array = s.c_lbox.duplicate()
	var far := Vector3(0, -100, 1.5)
	var near := Vector3(0, -20, 1.5)
	var inside := Vector3(0, 10, 1.5)
	_at(s, far)
	check(not s.es_active["@a#0:1"] and not s.es_active["@b#0:1"] and s.c_lbox == base, "100 m before the mouth: no room on, the pack's boxes")
	_at(s, near)
	var d_base := Streamer._dist(g(near), base, 0)
	var d_now := Streamer._dist(g(near), s.c_lbox, 0)
	check(s.es_active["@a#0:1"], "20 m before the mouth: the tunnel's room is on")
	check(d_base > R1_NORMAL, "the pack's box is %.0f m from the camera there (past Normal's %.1f m: the cell stayed shut)" % [d_base, R1_NORMAL])
	if old_cells:
		check(d_now == d_base, "QC_OLD_ROOM_CELLS=1: the box as the pack's")
	else:
		check(d_now == 0.0, "its cell's box reaches the camera (%.1f m): the cell opens" % d_now)
		check(Streamer._dist(g(near), s.c_lbox, 1) == Streamer._dist(g(near), base, 1), "the other tunnel's cell is left alone")
	_at(s, inside)
	if old_links:
		check(not s.es_active["@b#0:1"], "QC_OLD_ROOM_LINKS=1: from inside a, b's room is off")
	else:
		check(s.es_active["@a#0:1"] and s.es_active["@b#0:1"], "inside a: b's room (behind the shared opening) is on too")
		check(s._room_near.has("b#0"), "... and b's units load")
		if not old_cells:
			check(Streamer._dist(g(inside), s.c_lbox, 1) == 0.0, "... and b's cell's box reaches the camera")
	# the links are between the two tunnels only, one each way
	if not old_links:
		var ln: Dictionary = s._room_links()
		check(ln.size() == 2 and (ln["a#0"] as Array).size() == 1 and (ln["a#0"] as Array)[0] == [1, "b#0", 1], "one link each way: %s" % [ln])
	_at(s, far)
	check(s.c_lbox == base and s._lbox_base.is_empty(), "back outside: both boxes are the pack's again")
	check(not s.es_active["@a#0:1"] and not s.es_active["@b#0:1"], "... and no room is on")
	# the full loops (QC_ROOMS_FAST=0) give the same answers
	s.free()
	var keep_fast: bool = Streamer.rooms_fast
	Streamer.rooms_fast = false
	s = _streamer(dir)
	_at(s, inside)
	check(s.es_active["@a#0:1"] and (old_links or s.es_active["@b#0:1"]), "the full loops: the same rooms on inside a")
	Streamer.rooms_fast = keep_fast
	s.free()
	print("test_room_cells: ", "PASS" if fails == 0 else "FAIL (%d)" % fails)
	quit(1 if fails > 0 else 0)
