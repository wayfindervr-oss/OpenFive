extends RefCounted
## The parts of scripts/core/tests/test_gpu_jet_1112.gd that use the streamer and the bench (loaded at run time).

const Streamer := preload("res://scripts/world/streamer.gd")
const Bench := preload("res://scripts/capture/quest_bench.gd")

var t: SceneTree

func _init(tree: SceneTree) -> void:
	t = tree

func check(ok: bool, what: String) -> void:
	t.check(ok, what)

## Streamer.clearance_at: squares on a 64 m grid with the tops of what is drawn over them.
func clearance() -> void:
	var s = Streamer.new()
	s.man = {"grids": {"0": 64.0}}
	# sub-chunk 0 in square (0, 0): top 20 m; 1 in (1, 0): top 70 m; 2 in (4, 0): a tower, top 300 m; 3 in (8, 0):
	# map of unknown height
	s.s_ctop = PackedFloat32Array([20.0, 70.0, 300.0, NAN])
	for i in 4:
		var gx: int = [0, 1, 4, 8][i]
		s._subs_by_grid[Vector2i(gx, 0)] = [i]
	# Godot (x, z) of GTA square (gx, 0): x in [gx, gx + 1] * 64, z in [-64, 0]
	check(is_equal_approx(s.clearance_at(Vector3(-200.0, 100.0, -32.0), 96.0), 100.0), "over open sea at 100 m: 100 m clear (the sea)")
	check(is_equal_approx(s.clearance_at(Vector3(-60.0, 100.0, -32.0), 96.0), 80.0), "100 m up, 60 m beside a 20 m square: 80 m clear")
	check(is_equal_approx(s.clearance_at(Vector3(20.0, 100.0, -32.0), 96.0), 30.0), "... with a 70 m top within 96 m: 30 m clear")
	check(is_equal_approx(s.clearance_at(Vector3(20.0, 100.0, -32.0), 10.0), 80.0), "... looking 10 m to the sides only: 80 m")
	check(s.clearance_at(Vector3(280.0, 250.0, -32.0), 96.0) == 0.0, "beside the tower, under its top: 0")
	check(is_equal_approx(s.clearance_at(Vector3(280.0, 400.0, -32.0), 96.0), 100.0), "100 m over the tower's top: 100 m")
	check(s.clearance_at(Vector3(540.0, 900.0, -32.0), 96.0) == 0.0, "over map of unknown height: 0 (never flight by guess)")
	check(s.clearance_at(Vector3(-200.0, -5.0, -32.0), 96.0) == 0.0, "under the sea's level: 0")
	check(is_equal_approx(s.clearance_at(Vector3(20.0, 100.0, -200.0), 96.0), 100.0), "three squares to the north of everything: the sea's 100 m")
	s.man = {}
	check(s.clearance_at(Vector3(0.0, 500.0, 0.0), 96.0) == 0.0, "no pack: 0")
	# the governor's detail lever: the level-1 and level-2 open radii x the factor, back at 1.0
	Streamer.speed_radii = false
	s.open_radius = {1: 34.0, 2: 120.0, 3: 225.0, 4: 450.0}
	s._dirty = false
	s.set_gov_radii(0.65)
	s._speed_radii()
	check(s._dirty and is_equal_approx(float(s.open_radius[1]), 34.0 * 0.65) and is_equal_approx(float(s.open_radius[2]), 78.0)
		and is_equal_approx(float(s.open_radius[3]), 225.0) and is_equal_approx(float(s.open_radius[4]), 450.0),
		"set_gov_radii(0.65): levels 1 and 2 x0.65, the far field's radii untouched, the next update told")
	s.set_gov_radii(0.1)
	s._speed_radii()
	check(is_equal_approx(float(s.open_radius[2]), 120.0 * Streamer.SPEED_K_MIN), "never under x%.2f" % Streamer.SPEED_K_MIN)
	s.set_gov_radii(1.0)
	s._speed_radii()
	check(is_equal_approx(float(s.open_radius[1]), 34.0) and is_equal_approx(float(s.open_radius[2]), 120.0), "set_gov_radii(1.0): the preset's radii again")
	s.free()

class FakeStreamer:
	extends Node
	var u_aabb := PackedFloat32Array()
	var u_id := PackedStringArray()
	var c_aabb := PackedFloat32Array()
	var c_level := PackedByteArray()
	var _shown := {}

## The bench's hole sampler in slices against the one-frame walk (_is_hole), on random boxes.
func holes() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 1112
	var sm := FakeStreamer.new()
	var nu := 700
	sm.u_aabb.resize(nu * 6)
	for u in nu:
		var c := Vector3(rng.randf_range(-3000.0, 3000.0), 0.0, rng.randf_range(-3000.0, 3000.0))
		var h := rng.randf_range(20.0, 260.0)
		sm.u_aabb[u * 6] = c.x - h; sm.u_aabb[u * 6 + 1] = 0.0; sm.u_aabb[u * 6 + 2] = c.z - h
		sm.u_aabb[u * 6 + 3] = c.x + h; sm.u_aabb[u * 6 + 4] = 50.0; sm.u_aabb[u * 6 + 5] = c.z + h
		sm.u_id.append(("w%d" if u % 23 == 0 else "c%d") % u)
		if u % 3 != 0:
			sm._shown[u] = true
	var nc := 4000
	sm.c_aabb.resize(nc * 6)
	sm.c_level.resize(nc)
	for ci in nc:
		var c := Vector3(rng.randf_range(-3200.0, 3200.0), 0.0, rng.randf_range(-3200.0, 3200.0))
		var h := rng.randf_range(30.0, 130.0)
		sm.c_aabb[ci * 6] = c.x - h; sm.c_aabb[ci * 6 + 1] = 0.0; sm.c_aabb[ci * 6 + 2] = c.z - h
		sm.c_aabb[ci * 6 + 3] = c.x + h; sm.c_aabb[ci * 6 + 4] = 50.0; sm.c_aabb[ci * 6 + 5] = c.z + h
		sm.c_level[ci] = 1 + ci % 4
	var bench = Bench.new()
	var keys: Array = sm._shown.keys()
	var same := 0
	var holes_n := 0
	var covered_n := 0
	var most_slices := 0
	var n := 400
	for k in n:
		var p := Vector3(rng.randf_range(-3600.0, 3600.0), 100.0, rng.randf_range(-3600.0, 3600.0))
		var want: bool = bench._is_hole(sm, p)
		var i := 0
		var ci := -1
		var ans := -1
		var slices := 0
		while ans < 0 and slices < 1000:
			var r: Array = Bench.hole_walk(p, keys, i, ci, sm.u_aabb, sm.u_id, sm.c_aabb, sm.c_level, Bench.HOLE_UNITS_FRAME, Bench.HOLE_CELLS_FRAME)
			ans = r[0]
			i = r[1]
			ci = r[2]
			slices += 1
		most_slices = maxi(most_slices, slices)
		if (ans == 1) == want and ans >= 0:
			same += 1
		if want:
			holes_n += 1
		else:
			covered_n += 1
	check(same == n, "the sliced walk answers as the one-frame walk on %d points (%d holes, %d covered)" % [n, holes_n, covered_n])
	check(holes_n > 20 and covered_n > 20, "... with both answers in the set")
	check(most_slices > 3 and most_slices <= ceili(float(keys.size()) / Bench.HOLE_UNITS_FRAME) + ceili(float(nc) / Bench.HOLE_CELLS_FRAME) + 1,
		"a point takes up to %d slices of %d units / %d cells" % [most_slices, Bench.HOLE_UNITS_FRAME, Bench.HOLE_CELLS_FRAME])
	bench.free()
	sm.free()

const Marks := preload("res://scripts/world/quest_uv_anim_marks.gd")

## A unit mesh for the UV marks: `n_led` LED vertices (the fix's emissive code, UVs in the sheet's first cell) at
## `at`, three plain ones beside them, and the bake's two padding vertices 600 m apart (so the mesh's own AABB is huge).
static func _unit_mesh(at: Vector3, n_led: int) -> ArrayMesh:
	var v := PackedVector3Array()
	var uv := PackedVector2Array()
	var c1 := PackedByteArray()
	var n := n_led + 3 + 2
	c1.resize(n * 8)
	for i in n:
		if i < n_led:
			v.append(at + Vector3(i * 0.5, 0.0, 0.0))
			uv.append(Vector2(0.01, 0.02))
			c1.encode_half(i * 8 + 2, -97.0)
		elif i < n_led + 3:
			v.append(at + Vector3(0.0, 1.0 + i, 0.0))
			uv.append(Vector2(0.5, 0.5))
			c1.encode_half(i * 8 + 2, -49.0)
		else:
			v.append(at + (Vector3(-300.0, -50.0, -300.0) if i == n - 2 else Vector3(300.0, 50.0, 300.0)))
			uv.append(Vector2.ZERO)
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_CUSTOM1] = c1
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_POINTS, arr, [], {}, Mesh.ARRAY_CUSTOM_RGBA_HALF << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
	return m

## QuestUvAnimMarks.apply with the unit's own bounds: only units that can hold an LED vertex are read back.
func uv_marks() -> void:
	var hub: Vector3 = Marks.FIXES[0][2]
	var keep_slots: Dictionary = Marks._slots
	var keep_loaded: bool = Marks._loaded
	Marks._slots = {str(Marks.FIXES[0][0]): {str(Marks.FIXES[0][1]): 3}}
	Marks._loaded = true
	Marks._nothing = {}
	Marks.tight_box = true
	var near_at := hub + Vector3(5.0, 2.0, -4.0)
	var far_at := hub + Vector3(200.0, 0.0, 120.0)
	var tight_far := AABB(far_at - Vector3(1, 1, 1), Vector3(4, 8, 2))
	var tight_near := AABB(near_at - Vector3(1, 1, 1), Vector3(4, 8, 2))
	check(_unit_mesh(far_at, 0).get_aabb().grow(32.0).has_point(hub), "(a unit 233 m from the wheel: its padded mesh AABB holds the hub)")
	var s0: int = Marks.scans
	var p0: int = Marks.patched
	Marks.apply(_unit_mesh(far_at, 0), tight_far, "res://far.res")
	check(Marks.scans == s0, "... with its own bounds it is not read")
	Marks.apply(_unit_mesh(far_at, 0), AABB(), "res://far2.res")
	check(Marks.scans == s0 + 1 and Marks.patched == p0, "... with no bounds given it is read as before (nothing to mark)")
	Marks.tight_box = false
	Marks.apply(_unit_mesh(far_at, 0), tight_far, "res://far.res")
	check(Marks.scans == s0 + 2, "QC_OLD_UV_MARKS_BOX=1: read by the padded AABB")
	Marks.tight_box = true
	Marks.apply(_unit_mesh(near_at, 4), tight_near, "res://near.res")
	check(Marks.scans == s0 + 3 and Marks.patched == p0 + 4, "the unit with the LED vertices: read, %d vertices marked" % (Marks.patched - p0))
	Marks.apply(_unit_mesh(near_at, 4), tight_near, "res://near.res")
	check(Marks.scans == s0 + 4 and Marks.patched == p0 + 8, "... and again when it is loaded again (a new resource)")
	Marks.apply(_unit_mesh(near_at, 0), tight_near, "res://near_lod.res")
	check(Marks.scans == s0 + 5 and Marks.patched == p0 + 8, "a unit in reach with no LED vertex: read once")
	Marks.apply(_unit_mesh(near_at, 0), tight_near, "res://near_lod.res")
	check(Marks.scans == s0 + 5, "... not read again when it is loaded again")
	var m := _unit_mesh(near_at, 4)
	Marks.apply(m, tight_near, "res://near3.res")
	var s1: int = Marks.scans
	Marks.apply(m, tight_near, "res://near3.res")
	check(Marks.scans == s1, "the same resource is handled once")
	Marks._slots = keep_slots
	Marks._loaded = keep_loaded
	Marks._nothing = {}
	check(FileAccess.get_file_as_string("res://scripts/world/quest_uv_anim_marks.gd").contains("OS.get_environment(\"QC_OLD_UV_MARKS_BOX\") != \"1\""), "QC_OLD_UV_MARKS_BOX=1 switches it off")

## tools/perf_gpu1112/census.py flies the bench's own path.
func census_path() -> void:
	var src := FileAccess.get_file_as_string("res://tools/perf_gpu1112/census.py")
	if src.is_empty():
		check(false, "tools/perf_gpu1112/census.py not found")
		return
	var a := src.find("JET_PATH = [")
	var b := src.find("\n]", a)
	var re := RegEx.new()
	re.compile("\\[\\s*(-?[0-9.]+),\\s*(-?[0-9.]+),\\s*(-?[0-9.]+),\\s*(-?[0-9.]+),\\s*\"([a-z_]*)\"\\s*\\]")
	var rows := re.search_all(src.substr(a, b - a))
	var ok := rows.size() == Bench.JET_PATH.size()
	if ok:
		for i in rows.size():
			var q: Array = Bench.JET_PATH[i]
			for k in 4:
				if not is_equal_approx(float(rows[i].get_string(k + 1)), float(q[k])):
					ok = false
			if rows[i].get_string(5) != str(q[4]):
				ok = false
	check(ok, "census.py's JET_PATH is the bench's (%d points)" % rows.size())
