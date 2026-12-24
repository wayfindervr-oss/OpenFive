extends SceneTree
## Stability round 12: a sub-chunk's collision in parts (converter/godot/quest_bake.gd _trimesh_parts,
## Streamer.split_faces; the streamer loads s<id>_col.res, then s<id>_col1.res ... one at a time). A part's BVH is
## built on the main thread as it loads (the physics server runs the loader thread's shape commands there), so no
## part may hold more than Streamer.COL_PART_FACES triangles.
## Checked on a synthetic 100 x 100 m terrain of 20,000 triangles: every part within the cap, every triangle in
## exactly one part, the parts' boxes compact (their summed area within 1.6x the terrain's). With the install's
## converted pack present: its largest collision file split, the slowest part's shape build against the whole one.
## Run: Godot --headless --path . --script res://scripts/tests/test_collision_parts.gd

const Streamer := preload("res://scripts/world/streamer.gd")
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _initialize() -> void:
	var faces := PackedVector3Array()
	var n := 100
	for x in n:
		for z in n:
			var a := Vector3(x, sin(x * 0.3) * 2.0, z)
			var b := Vector3(x + 1, 0.0, z)
			var c := Vector3(x, 0.0, z + 1)
			var d := Vector3(x + 1, cos(z * 0.2), z + 1)
			faces.append_array([a, b, c, b, d, c])
	var parts := Streamer.split_faces(faces, Streamer.COL_PART_FACES)
	var total := 0
	var biggest := 0
	var area := 0.0
	var seen := {}
	for p in parts:
		var f := p as PackedVector3Array
		total += f.size() / 3
		biggest = maxi(biggest, f.size() / 3)
		var bb := AABB(f[0], Vector3.ZERO)
		for v in f:
			bb = bb.expand(v)
		area += bb.size.x * bb.size.z
		for i in range(0, f.size(), 3):
			seen["%s|%s|%s" % [f[i], f[i + 1], f[i + 2]]] = true
	check(parts.size() >= 10, "20,000 triangles in %d parts" % parts.size())
	check(biggest <= Streamer.COL_PART_FACES, "largest part %d triangles (cap %d)" % [biggest, Streamer.COL_PART_FACES])
	check(total == faces.size() / 3 and seen.size() == total, "every triangle once (%d of %d)" % [total, faces.size() / 3])
	check(area <= 1.6 * 101.0 * 101.0, "parts compact: boxes %.0f m2 for a %.0f m2 terrain" % [area, 101.0 * 101.0])
	check(Streamer.split_faces(faces.slice(0, 300), Streamer.COL_PART_FACES).size() == 1, "a small shape stays whole")
	# the streamer's side: a sub-chunk baked in three parts (s5_col.res, s5_col1.res, s5_col2.res) comes in one part
	# at a time, onto one body; READY with the last
	DirAccess.make_dir_recursive_absolute("user://qc_col_test/m")
	var pf := Streamer.split_faces(faces.slice(0, 3 * 5000), Streamer.COL_PART_FACES)
	for k in pf.size():
		var ps := ConcavePolygonShape3D.new()
		ps.set_faces(pf[k])
		ResourceSaver.save(ps, "user://qc_col_test/m/s5_col.res" if k == 0 else "user://qc_col_test/m/s5_col%d.res" % k)
	var big := "res://gamedata/quest/m/s12679_col.res"
	if ResourceLoader.exists(big):
		var s := ResourceLoader.load(big) as ConcavePolygonShape3D
		var all := s.get_faces()
		var t0 := Time.get_ticks_usec()
		var w := ConcavePolygonShape3D.new()
		w.set_faces(all)
		var whole_ms := (Time.get_ticks_usec() - t0) / 1000.0
		var worst := 0.0
		var bp := Streamer.split_faces(all, Streamer.COL_PART_FACES)
		for f in bp:
			var t1 := Time.get_ticks_usec()
			var ps := ConcavePolygonShape3D.new()
			ps.set_faces(f)
			worst = maxf(worst, (Time.get_ticks_usec() - t1) / 1000.0)
		print("     %s: %d triangles; one shape %.1f ms, %d parts, slowest part %.1f ms" % [big.get_file(), all.size() / 3, whole_ms, bp.size(), worst])
		if all.size() / 3 > Streamer.COL_PART_FACES:
			check(worst < whole_ms / 10.0, "the slowest part builds in under a tenth of the whole")
		else:
			print("     (the pack is baked in parts already: its biggest file is one part)")
	else:
		print("SKIP the install's pack (no gamedata/quest)")
	_runtime.call_deferred(pf)

func _runtime(pf: Array) -> void:
	await process_frame
	var st := Streamer.new()
	st.set_process(false)
	st.root = "user://qc_col_test"
	root.add_child(st)
	var p0: String = st._col_part(5, 0)
	var c := {"state": Streamer.LOADING, "body": RID(), "shapes": [], "req": [], "todo": st._col_parts(5), "path": p0}
	check((c["todo"] as Array).size() == pf.size(), "all %d parts found (%d)" % [pf.size(), (c["todo"] as Array).size()])
	st._cols[5] = c
	# the parts load together, at most 2 at once here (the cap counts parts)
	var t_end := Time.get_ticks_msec() + 5000
	var most := 0
	while st._cols[5]["state"] != Streamer.READY and Time.get_ticks_msec() < t_end:
		var busy := 0
		for p in c["req"]:
			var s := ResourceLoader.load_threaded_get_status(p)
			if s == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
				busy += 1
			elif s == ResourceLoader.THREAD_LOAD_LOADED and not st._body_q.has(p):
				st._body_q[p] = [0.0, 5]
		busy += st._request_parts(c, 2 - busy)
		most = maxi(most, busy)
		st._make_bodies()
		OS.delay_msec(2)
	check(most <= 2 or pf.size() <= 2, "never more than the cap loading at once (%d)" % most)
	var body: RID = st._cols[5]["body"]
	check(st._cols[5]["state"] == Streamer.READY, "the parted sub-chunk READY after its %d parts" % pf.size())
	check(body.is_valid() and PhysicsServer3D.body_get_shape_count(body) == pf.size(), "one body with %d shapes (%d)" % [
		pf.size(), PhysicsServer3D.body_get_shape_count(body) if body.is_valid() else -1])
	st._free_col(st._cols[5])
	st.queue_free()
	print("PASS" if fails == 0 else "FAIL (%d)" % fails)
	quit(1 if fails else 0)
