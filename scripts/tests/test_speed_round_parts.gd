extends RefCounted
## The parts of test_speed_round.gd that use the streamer, the props layer and the bench (loaded at run time).

const Streamer := preload("res://scripts/world/streamer.gd")
const UnitPieces := preload("res://scripts/world/unit_pieces.gd")
const Bench := preload("res://scripts/capture/quest_bench.gd")

var t: SceneTree

func _init(tree: SceneTree) -> void:
	t = tree

func check(ok: bool, what: String) -> void:
	t.check(ok, what)

static func _box(a: PackedFloat32Array, i: int, lo: Vector3, hi: Vector3) -> void:
	a[i * 6] = lo.x; a[i * 6 + 1] = lo.y; a[i * 6 + 2] = lo.z
	a[i * 6 + 3] = hi.x; a[i * 6 + 4] = hi.y; a[i * 6 + 5] = hi.z

## Three sub-chunks on a 64 m grid: 0 in square (0, 0), drawn 0-10 m high; 1 in square (1, 0), drawn 0-5 m; 2 in
## square (5, 0): a tower 0-300 m whose box reaches over square (1, 0) too; 3 in square (9, 0): nothing drawn.
func _col_streamer() -> Node:
	var s = Streamer.new()
	Streamer.col_reach = true
	s.man = {"grids": {"0": 64.0}}
	s.s_col = PackedByteArray([1, 1, 1, 1])
	s.s_grid = PackedInt32Array([0, 0, 1, 0, 5, 0, 9, 0])
	s.s_aabb = PackedFloat32Array()
	s.s_aabb.resize(24)
	_box(s.s_aabb, 0, Vector3(0, 0, -64), Vector3(64, 10, 0))
	_box(s.s_aabb, 1, Vector3(64, 0, -64), Vector3(128, 5, 0))
	_box(s.s_aabb, 2, Vector3(100, 0, -64), Vector3(384, 300, 0))
	s.s_aabb[18] = NAN
	s.s_cbox = PackedFloat32Array()
	s.s_cbox.resize(24)
	for i in 4:
		var gx: int = s.s_grid[i * 2]
		_box(s.s_cbox, i, Vector3(gx * 64.0, -1000, -64), Vector3((gx + 1) * 64.0, 3000, 0))
		s._subs_by_grid[Vector2i(gx, 0)] = [i]
		s._sub_at[Vector2i(gx, 0)] = true
	s._build_col_tops(64.0)
	return s

func col_reach() -> void:
	var s = _col_streamer()
	check(is_equal_approx(s.s_ctop[0], 10.0), "a square's top is its sub-chunk's (%.1f)" % s.s_ctop[0])
	check(is_equal_approx(s.s_ctop[1], 300.0), "a box of another square's sub-chunk over the square raises its top (%.1f)" % s.s_ctop[1])
	check(is_nan(s.s_ctop[3]), "a square nothing drawn overlaps has no top (any height)")
	# at rest: the reach is collision_radius, one point
	s._vel = Vector3.ZERO
	var cc: Array = s._col_centres(Vector3(32, 2, -32))
	check((cc[0] as Array).size() == 1 and is_equal_approx(cc[1], s.collision_radius), "at rest: the camera's point, the full reach")
	var rv: float = s._col_reach_v()
	check(is_equal_approx(rv, s.collision_radius), "level: the vertical reach is collision_radius")
	check(s._col_d(0, Vector3(32, 2, -32), cc[0], cc[1], rv) < s.collision_radius, "on the ground: the square under the camera is wanted")
	var up := Vector3(32, 10.0 + s.collision_radius + 1.0, -32)
	var d_up: float = s._col_d(0, up, [up], cc[1], rv)
	check(d_up >= s.collision_radius and d_up <= s.collision_radius * 1.5, "just over the reach above its top: not requested, kept (%.0f)" % d_up)
	var high := Vector3(32, 900, -32)
	check(s._col_d(0, high, [high], cc[1], rv) > s.collision_radius * 1.5, "900 m up: released")
	check(s._col_d(1, Vector3(96, 300, -32), [Vector3(96, 300, -32)], cc[1], rv) < s.collision_radius, "level with the tower's top over the next square: wanted")
	check(s._col_d(3, Vector3(600, 900, -32), [Vector3(600, 900, -32)], cc[1], rv) < s.collision_radius, "no top known: wanted at any height, as before")
	# falling: the reach grows with the descent
	s._vel = Vector3(0, -60, 0)
	check(is_equal_approx(s._col_reach_v(), 60.0 * s.LOOKAHEAD + s.COL_FALL_M), "falling at 60 m/s: reach %.0f m" % s._col_reach_v())
	check(s._col_d(0, Vector3(32, 200, -32), [Vector3(32, 200, -32)], s.collision_radius, s._col_reach_v()) < s.collision_radius, "falling from 190 m over it: wanted")
	# at speed without the corridor (perf integration 11-10: the default): the three discs of before, the full reach
	Streamer.col_corridor = false
	s._vel = Vector3(45, 0, 0)
	cc = s._col_centres(Vector3(-120, 2, -32))
	check(is_equal_approx(cc[1], s.collision_radius) and (cc[0] as Array).size() == 3, "45 m/s, no corridor: the full reach %.0f m, %d discs" % [cc[1], (cc[0] as Array).size()])
	var side0 := Vector3(-120, 2, -64 - 50)
	var cs0: Array = s._col_centres(side0)
	check(s._col_d(0, side0, cs0[0], cs0[1], s._col_reach_v()) < s.collision_radius, "no corridor: a square 50 m beside the way at 45 m/s is wanted")
	check(s._col_d(0, Vector3(32, 900, -32), [Vector3(32, 900, -32)], cs0[1], s._col_reach_v()) > s.collision_radius * 1.5, "no corridor: the height rule still releases 900 m up")
	# at speed: the corridor (QC_COL_CORRIDOR=1)
	Streamer.col_corridor = true
	s._vel = Vector3(45, 0, 0)
	cc = s._col_centres(Vector3(-120, 2, -32))
	check(is_equal_approx(cc[1], s.COL_SIDE_FAST) and (cc[0] as Array).size() >= 4, "45 m/s: reach %.0f m to the sides, %d points ahead" % [cc[1], (cc[0] as Array).size()])
	var last: Vector3 = (cc[0] as Array)[-1]
	check(is_equal_approx(last.x, -120.0 + 45.0 * s.LOOKAHEAD), "the last point is LOOKAHEAD seconds ahead")
	check(s._col_d(0, Vector3(-120, 2, -32), cc[0], cc[1], s._col_reach_v()) < s.collision_radius, "a square on the way ahead is wanted")
	var side := Vector3(-120, 2, -64 - 50)
	var cs: Array = s._col_centres(side)
	var d_side: float = s._col_d(0, side, cs[0], cs[1], s._col_reach_v())
	check(is_equal_approx(d_side, s.collision_radius), "a square 50 m beside the way at 45 m/s: not requested, kept while loaded")
	s._vel = Vector3.ZERO
	cs = s._col_centres(Vector3(32, 2, -64 - 50))
	check(s._col_d(0, Vector3(32, 2, -64 - 50), cs[0], cs[1], s._col_reach_v()) < s.collision_radius, "the same 50 m at rest: wanted")
	Streamer.col_corridor = false
	# collision_ready_at: nothing to wait for high over a square; on the ground it waits
	check(s.collision_ready_at(Vector3(32, 900, -32)), "collision_ready_at 900 m over a square: nothing to wait for")
	check(not s.collision_ready_at(Vector3(32, 2, -32)), "collision_ready_at on the ground with nothing loaded: waits")
	s._cols[0] = {"state": Streamer.READY}
	check(s.collision_ready_at(Vector3(32, 2, -32)), "collision_ready_at with the square's collision in")
	Streamer.col_reach = false
	check(not s.collision_ready_at(Vector3(40, 900, -32)) or s._cols.has(0), "(switch off: the square answers at any height)")
	Streamer.col_reach = true
	s.free()

static func _tri(off: float) -> ArrayMesh:
	var m := ArrayMesh.new()
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(off, 0, 0), Vector3(off + 1, 0, 0), Vector3(off, 1, 0)])
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	m.surface_set_material(0, StandardMaterial3D.new())
	return m

func _tree_sig(n: Node, depth := 0) -> Array:
	var out := []
	var g := n as GeometryInstance3D
	out.append([depth, n.get_class(), String(n.name) if depth == 0 else "", g.cast_shadow if g else -1, g.custom_aabb if g else AABB(),
		g.layers if g else 0, n.get_child_count()])
	for c in n.get_children():
		out.append_array(_tree_sig(c, depth + 1))
	return out

## One unit baked in N pieces, saved under user://, handed over whole (the old way) and under the budget.
func budget() -> void:
	const N := 60
	var dir := "user://speed_round_test"
	DirAccess.make_dir_recursive_absolute(dir + "/m")
	var mesh := _tri(0.0)
	var pieces := []
	var boxes := []
	for i in N:
		pieces.append(_tri(float(i)))
		boxes.append(AABB(Vector3(i, 0, 0), Vector3(1, 1, 0.1)))
	mesh.set_meta(UnitPieces.META_MESHES, pieces)
	mesh.set_meta(UnitPieces.META_AABBS, boxes)
	var err := ResourceSaver.save(mesh, dir + "/m/c1.res")
	check(err == OK, "the test unit saved (%d)" % err)
	var sigs := []
	var frames := []
	for mode in [false, true]:
		Streamer.show_budget = mode
		var s = Streamer.new()
		s.show_pieces_min_us = 0
		t.root.add_child(s)
		s.set_process(false)   # (after the add: entering the tree turns it on)
		s.root = dir
		s.u_id = PackedStringArray(["c1"])
		s.u_aabb = PackedFloat32Array([0, 0, 0, 60, 1, 1])
		s.u_tris = PackedInt32Array([1]); s.u_gpu = PackedInt32Array([1]); s.u_shadow = PackedByteArray([1]); s.u_level = PackedByteArray([1])
		s.u_pg_off = PackedInt32Array([0, 0]); s.u_pg = PackedInt32Array()
		s.n_base = 1
		s._now = Time.get_ticks_msec() / 1000.0
		s._request(0)
		var n := 0
		var polls_with_node := 0
		var early_ready := false
		while n < 2000 and (not s._st.has(0) or s._st[0]["state"] != Streamer.READY):
			await t.process_frame
			s._frame_t0 = Time.get_ticks_usec() - 10000000   # (the frame's budget already spent: the least a frame does)
			s._poll()
			n += 1
			if s.get_child_count() > 0:
				polls_with_node += 1
				if OS.has_environment("QC_TEST_VERBOSE"):
					print("   poll %d: %d pieces" % [n, s.get_child(0).get_child_count()])
				if s._st[0]["state"] == Streamer.READY and s.get_child(0).get_child_count() < N:
					early_ready = true
		check(s._st.has(0) and s._st[0]["state"] == Streamer.READY, "%s: the unit is READY" % ("budget" if mode else "whole"))
		var mi: Node = s._st[0]["node"]
		check(mi != null and mi.get_child_count() == N and not early_ready, "%s: %d pieces, READY with the last one" % ["budget" if mode else "whole", N])
		sigs.append(_tree_sig(mi))
		frames.append(polls_with_node)
		s.queue_free()
	Streamer.show_budget = true
	check(sigs[0] == sigs[1], "the same node tree both ways (%d nodes)" % (sigs[0] as Array).size())
	check(frames[0] == 1 and frames[1] > 1, "whole: in one frame; under a spent budget: over %d frames" % frames[1])
	DirAccess.remove_absolute(dir + "/m/c1.res")

func behind() -> void:
	var s = Streamer.new()
	s.u_aabb = PackedFloat32Array([-50, 0, -10, -20, 5, 10,   -10, 0, -10, 30, 5, 10,   100, 0, -10, 130, 5, 10,   NAN, 0, 0, 0, 0, 0])
	s._vel = Vector3(40, 0, 0)
	var cam := Vector3.ZERO
	check(s._is_behind(0, cam), "a box wholly behind the camera along its velocity is behind")
	check(not s._is_behind(1, cam), "a box the camera is inside is not")
	check(not s._is_behind(2, cam), "a box ahead is not")
	check(not s._is_behind(3, cam), "a unit with no box is not")
	s._vel = Vector3(-40, 0, 0)
	check(s._is_behind(2, cam) and not s._is_behind(0, cam), "the other way round with the velocity reversed")
	s.free()

func speed_radii() -> void:
	check(is_equal_approx(Streamer.speed_k(0.0), 1.0) and is_equal_approx(Streamer.speed_k(47.0), 1.0) and is_equal_approx(Streamer.speed_k(55.0), 1.0),
		"up to 55 m/s (every road car): the radii as they are")
	check(is_equal_approx(Streamer.speed_k(85.0), 0.65) and is_equal_approx(Streamer.speed_k(120.0), 0.45) and is_equal_approx(Streamer.speed_k(400.0), 0.4),
		"85 m/s x%.2f, 120 m/s x%.2f, never under x%.2f" % [Streamer.speed_k(85.0), Streamer.speed_k(120.0), Streamer.speed_k(400.0)])
	var s = Streamer.new()
	Streamer.speed_radii = true
	s.open_radius = {1: 34.0, 2: 120.0, 3: 225.0, 4: 450.0}
	s._vel = Vector3(85, 0, 0)
	s._speed_radii()
	check(is_equal_approx(s.open_radius[1], 34.0 * 0.65) and is_equal_approx(s.open_radius[2], 120.0 * 0.65) and is_equal_approx(s.open_radius[3], 225.0)
		and is_equal_approx(s.open_radius[4], 450.0), "at 85 m/s levels 1 and 2 are scaled, the far field is not: %s" % [s.open_radius])
	s._vel = Vector3(120, 0, 0)
	s._speed_radii()
	check(is_equal_approx(s.open_radius[2], 120.0 * 0.45), "at 120 m/s from the preset's radius, not the scaled one (%.1f)" % s.open_radius[2])
	s._vel = Vector3(20, 0, 0)
	s._speed_radii()
	check(is_equal_approx(s.open_radius[1], 34.0) and is_equal_approx(s.open_radius[2], 120.0), "slower again: the preset's radii back")
	Streamer.speed_radii = false
	s._vel = Vector3(120, 0, 0)
	s._speed_radii()
	check(is_equal_approx(s.open_radius[2], 120.0), "switched off: the radii at any speed")
	s.free()

func velocity() -> void:
	var s = Streamer.new()
	# a jet at 120 m/s, frames of 30 ms with a 2 ms catch-up frame after each long one (the headset's pattern)
	var t := 1000000
	var x := 0.0
	var lowest := INF
	for i in 400:
		var dt_us := 2000 if i % 5 == 4 else (60000 if i % 5 == 3 else 30000)
		t += dt_us
		x += 120.0 * dt_us / 1e6
		s._note_velocity(Vector3(x, 900, 0), t)
		if i > 100:
			lowest = minf(lowest, s._vel.length())
	check(lowest > 110.0 and s._vel.length() < 125.0, "120 m/s through 2 ms catch-up frames: the estimate stays (lowest %.0f m/s)" % lowest)
	s._note_velocity(Vector3(x + 2000.0, 30, 500), t + 14000)
	check(s._vel == Vector3.ZERO, "a fast travel zeroes it")
	s.free()

func props() -> void:
	var root := "res://gamedata/quest/layers/props"
	if not FileAccess.file_exists(root + "/index.json"):
		print("[test_speed_round] skip: no props layer (%s)" % root)
		return
	var bp = BreakableProps.new()
	BreakableProps.stream_fast = true
	bp._index = JSON.parse_string(FileAccess.get_file_as_string(root + "/index.json"))
	bp._names = PackedStringArray(bp._index.get("archetypes", []))
	BreakableProps.lamp_groups({"_kids": [], "groups": []})
	var tiles := 0
	var cells := 0
	var same := true
	for k in [Vector2i(1, 7), Vector2i(1, 8), Vector2i(2, 7), Vector2i(0, 7), Vector2i(-13, -36), Vector2i(15, -30), Vector2i(-1, 11)]:
		var path := "%s/t/%d_%d.bin" % [root, k.x, k.y]
		if not FileAccess.file_exists(path):
			continue
		bp._load_tile_worker(k, path)
		var out: Dictionary = bp._tile_out[k]
		for a in out["docs"]:
			if not bp._arch.has(a):
				bp._arch[a] = out["docs"][a]
				if not ((out["docs"][a] as Dictionary).get("_lamps", []) as Array).is_empty():
					bp._lamp_arch[a] = true
		for a in bp._arch:
			bp._arch[a]["_tex_req"] = "-"   # (no texture / mesh reads from _index_lamps here)
			bp._arch[a]["_arrays"] = {}
		var tile := {"rows": out["rows"], "cells": out["cells"]}
		bp._index_lamps(tile)
		var old: Dictionary = tile["lamps"]
		var new: Dictionary = out["lamps"]
		tiles += 1
		cells += old.size()
		if old.size() != new.size():
			same = false
		for c in old:
			if not new.has(c) or (new[c] as PackedInt32Array) != (old[c] as PackedInt32Array):
				same = false
	check(tiles > 0 and same, "the worker's lamp cells are _index_lamps' (%d tiles, %d cells with lamps)" % [tiles, cells])
	bp.free()

func jet_path() -> void:
	var p: Array = Bench.jet_path()
	var pos: PackedVector3Array = p[0]
	var spd: PackedFloat32Array = p[1]
	var seg: PackedInt32Array = p[2]
	var names: Array = p[3]
	check(names == ["jet_low_out", "jet_cruise_north", "jet_cruise_south", "jet_low_back"], "the jet path's segments: %s" % [names])
	var length := 0.0
	var top := 0.0
	var vmax := 0.0
	var vmin := INF
	var ordered := true
	var step_max := 0.0
	for i in pos.size():
		top = maxf(top, pos[i].y)
		vmax = maxf(vmax, spd[i])
		vmin = minf(vmin, spd[i])
		if i > 0:
			length += pos[i].distance_to(pos[i - 1])
			step_max = maxf(step_max, pos[i].distance_to(pos[i - 1]))
			if seg[i] < seg[i - 1]:
				ordered = false
	check(length > 20000.0 and length < 30000.0, "the path is %.1f km" % (length / 1000.0))
	check(top > 880.0 and top < 960.0, "the cruise is at %.0f m" % top)
	check(is_equal_approx(vmax, Bench.JET_CRUISE) and vmin >= 30.0, "speeds %.0f-%.0f m/s" % [vmin, vmax])
	check(ordered and step_max < 60.0, "segments in order, samples at most %.0f m apart" % step_max)
	check(pos[0].distance_to(pos[pos.size() - 1]) < 5.0, "it ends where it starts")
	var k2: Array = Bench.jet_path(0.5)
	check(is_equal_approx((k2[1] as PackedFloat32Array)[100], spd[100] * 0.5), "--bench-jet-speed scales the speeds")
