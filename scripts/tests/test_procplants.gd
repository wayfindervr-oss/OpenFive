extends SceneTree
## Headless checks of the procedural plants runtime scatter
## (quest_procplants.gd) against the converter's reference
## (converter/tests/test_procplants.py golden values): the 32-bit hash, the
## triangle key, the plant count and the first plant of a synthetic 4 m
## triangle; density weight 0 and untagged triangles give none.
## Run: Godot --headless --path . --script res://scripts/tests/test_procplants.gd

const Plants := preload("res://scripts/world/quest_procplants.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _plants() -> Object:
	var p = Plants.new()
	p.plants = [
		{"tag": "Lawn", "model": 17, "texture": 11, "color": [0xC7, 0xD8, 0xC4], "ground": [0x6F, 0x6E, 0x5C],
		 "scale_xy": 1.0, "scale_z": 0.8, "var_xy": 0.5, "var_z": 0.25, "range_xyz": 0.5, "range_z": 1.0,
		 "density": 2.0, "density_range": 1.0, "flags": 1 | 64, "intensity": 200, "intensity_var": 55},
		{"tag": "Lawn", "model": 4, "texture": 9, "color": [255, 255, 255], "ground": [0x6F, 0x6E, 0x5C],
		 "scale_xy": 0.5, "scale_z": 0.5, "var_xy": 0.0, "var_z": 0.0, "range_xyz": 0.0, "range_z": 0.0,
		 "density": 0.5, "density_range": 0.0, "flags": 2, "intensity": 255, "intensity_var": 0},
	]
	p.tag_plants = [PackedInt32Array(), PackedInt32Array([0]), PackedInt32Array()]
	return p

func _ground(alpha: int) -> PackedByteArray:
	var g := PackedByteArray()
	for q in 3:
		g.append_array(PackedByteArray([82, 102, 101, alpha]))
	return g

## Procedural objects (step 1 round 9): converter/tests/test_procplants.py
## obj_golden (2 objects on the 4 m triangle; the first's position, scale, yaw).
func _objects(a: Vector3, b: Vector3, c: Vector3) -> void:
	var p = _plants()
	p.objs = [{"tag": "Litter", "model": "ng_proc_paper_02a", "spacing": 2.0, "rot_min": [0.0, 0.0, 0.0],
		"rot_max": [0.0, 0.0, 6.28125], "scale": [1.0, 1.4], "scale_z": [-1.0, -1.0], "z": [0.01, 0.02],
		"dist": [15.0, 35.0], "tint": [1, 128], "flags": 1 | 16}]
	p.tag_objs = [PackedInt32Array(), PackedInt32Array([0]), PackedInt32Array([0])]
	var out := {}
	var n: int = p.scatter_triangle_objects(a, b, c, 1, true, _ground(15), out)
	check(n == 2, "object count 2 (got %d)" % n)
	var rows: Dictionary = Plants.join_rows(out)
	var r: PackedFloat32Array = rows.get(0, PackedFloat32Array())
	if r.size() >= 12:
		var gta := Vector3(r[3], -r[11], r[7])
		check(gta.distance_to(Vector3(1.3167, 2.648, 0.016)) < 2e-3, "first object position (%s)" % gta)
		var sxy := Vector3(r[0], r[4], r[8]).length()
		check(absf(sxy - 1.2659) < 1e-3, "first object scale (%.4f)" % sxy)
		var yaw := fposmod(atan2(-r[8], r[0]), TAU)
		check(absf(yaw - 1.7846) < 1e-3, "first object yaw (%.4f)" % yaw)
	else:
		check(false, "first object row")
	out = {}
	check(p.scatter_triangle_objects(a, b, c, 1, true, _ground(0x30), out) == 0, "objects: density weight 0: none")
	check(p.scatter_triangle_objects(a, b, c, 2, true, _ground(15), out) == 2, "objects on a litter-only tag")

func _init() -> void:
	check(Plants.h32(0) == 0 and Plants.h32(1) == 1753845952 and Plants.h32(12345) == 2435775735 and Plants.h32(4294967295) == 1734902346, "h32 golden values")
	check(absf(Plants.hash01(123456789, 7, 3, 2) - 0.34368156315758824) < 1e-9, "hash01 golden value")
	var a := Vector3(0, 0, 0)
	var b := Vector3(4, 0, 0)
	var c := Vector3(0, 4, 0)
	check(Plants.tri_key(a, b, c) == 3799629028, "triangle key golden value")
	var p = _plants()
	var out := {}
	var n: int = p.scatter_triangle(a, b, c, 1, true, _ground(15), out)
	check(n == 20, "plant count 20 (got %d)" % n)
	var rows: Dictionary = Plants.join_rows(out)
	check(rows.keys() == [0], "only the LOD0 plant info")
	var r: PackedFloat32Array = rows.get(0, PackedFloat32Array())
	if r.size() >= 16:
		var gta := Vector3(r[3], -r[11], r[7])
		check(gta.distance_to(Vector3(0.0567, 0.075, 0.0)) < 2e-3, "first plant position (%s)" % gta)
		var sxy := Vector3(r[0], r[4], r[8]).length()
		var sz := Vector3(r[1], r[5], r[9]).length()
		check(absf(sxy * 64.0 - 84.0) < 0.01 and absf(sz * 64.0 - 46.0) < 0.01, "first plant scales (%.3f, %.3f)" % [sxy * 64.0, sz * 64.0])
		var yaw := fposmod(atan2(r[2], r[0]), TAU) / TAU * 256.0
		check(absf(yaw - 96.0) < 0.01 or absf(yaw - (256.0 - 96.0)) < 0.01, "first plant yaw byte 96 (%.2f)" % yaw)
		check(absf(r[15] * 255.0 - 201.0) < 0.6, "first plant brightness 201 (%.1f)" % (r[15] * 255.0))
		check(absf(r[12] * 255.0 - 82.0) < 0.01, "ground colour from the bound")
	else:
		check(false, "first plant row")
	out = {}
	check(p.scatter_triangle(a, b, c, 1, true, _ground(0x30), out) == 0, "density weight 0: none")
	check(p.scatter_triangle(a, b, c, 2, true, _ground(15), out) == 0, "litter-only tag: none")
	check(p.scatter_triangle(a, c, b, 1, true, _ground(15), out) == 0, "facing down: none")
	_objects(a, b, c)
	print("%d failure(s)" % fails)
	quit(1 if fails else 0)
