extends SceneTree
## Preview of step 1 round 12's map-content rules on an existing pack, without
## a rebuild (calibration only). converter/optional_preview.py writes, in <dir>:
##   units.txt       the HD units to rewrite
##   u/<unit>.rem    per vertex of a dropped placement: Godot world position, uv
##   u/<unit>.tint   per vertex of a re-rowed tinted primitive: position, uv,
##                   old sRGB, new sRGB (0..1)
## Each unit is read from the first QC_BASE directory that has it ("|"
## separated; earlier previews), else from the pack. Triangles whose three
## vertices match a dropped placement's (position within the unit's 16-bit
## step, uv mod 1) are cut; vertices matching a tint row whose colour is the old
## tint take the new one. The unit goes to QC_OUT; QC_RES_OVERRIDE=<QC_OUT>|...
## then loads it (streamer.gd, desktop only).
##   Godot --headless --path . --script res://converter/godot/preview_optional_fix.gd
##     QC_OPT=<dir>  QC_OUT=<dir>  [QC_BASE=<dir>|<dir>]

const CELL := 0.1

class PointMap:
	var pos := PackedVector3Array()
	var uv := PackedVector2Array()
	var grid := {}
	var box := AABB()

	func key(p: Vector3) -> Vector3i:
		return Vector3i(floori(p.x / CELL), floori(p.y / CELL), floori(p.z / CELL))

	func add(p: Vector3, t: Vector2) -> void:
		var i := pos.size()
		pos.append(p)
		uv.append(t)
		box = AABB(p, Vector3.ZERO) if i == 0 else box.expand(p)
		var a := key(p - Vector3.ONE * 0.05)
		var b := key(p + Vector3.ONE * 0.05)
		for x in range(a.x, b.x + 1):
			for y in range(a.y, b.y + 1):
				for z in range(a.z, b.z + 1):
					var k := Vector3i(x, y, z)
					if not grid.has(k):
						grid[k] = PackedInt32Array()
					var l: PackedInt32Array = grid[k]
					l.append(i)
					grid[k] = l

	## every point within tol (and uv within 0.01 mod 1)
	func find_all(p: Vector3, t: Vector2, has_uv: bool, tol: float) -> PackedInt32Array:
		var out := PackedInt32Array()
		if pos.is_empty() or not box.grow(0.05).has_point(p):
			return out
		var k := key(p)
		if not grid.has(k):
			return out
		for j in (grid[k] as PackedInt32Array):
			if p.distance_to(pos[j]) > tol:
				continue
			var du := t - uv[j]
			du -= du.round()
			if has_uv and du.length() > 0.01:
				continue
			out.append(j)
		return out

func _rows(path: String, cols: int) -> PackedFloat32Array:
	if not FileAccess.file_exists(path):
		return PackedFloat32Array()
	var f := FileAccess.open(path, FileAccess.READ)
	var n := f.get_32()
	return f.get_buffer(n * cols * 4).to_float32_array()

func _init() -> void:
	var src := OS.get_environment("QC_OPT")
	var out_dir := OS.get_environment("QC_OUT")
	var bases := OS.get_environment("QC_BASE").split("|", false)
	# keep mode: QC_KEEP_ANY=1 keeps a triangle with any kept vertex (LOD meshes re-quantized in the pack)
	var keep_any := OS.get_environment("QC_KEEP_ANY") == "1"
	DirAccess.make_dir_recursive_absolute(out_dir)
	var t0 := Time.get_ticks_msec()
	var tot_cut := 0
	var tot_col := 0
	var n_units := 0
	for u in FileAccess.get_file_as_string(src.path_join("units.txt")).split("\n", false):
		u = u.strip_edges()
		var p := "res://gamedata/quest/m/%s.res" % u
		for b in bases:
			if FileAccess.file_exists(b.path_join(u + ".res")):
				p = b.path_join(u + ".res")
				break
		var mesh: ArrayMesh = load(p)
		if mesh == null:
			continue
		var rem := PointMap.new()
		var r := _rows(src.path_join("u/%s.rem" % u), 5)
		for i in range(0, r.size(), 5):
			rem.add(Vector3(r[i], r[i + 1], r[i + 2]), Vector2(r[i + 3], r[i + 4]))
		# step 1 round 19 (lod_switch_preview.py): u/<unit>.keep = the only
		# placements of this (LOD cell) unit that stay; every other triangle is cut
		var kp := PointMap.new()
		var kr := _rows(src.path_join("u/%s.keep" % u), 5)
		for i in range(0, kr.size(), 5):
			kp.add(Vector3(kr[i], kr[i + 1], kr[i + 2]), Vector2(kr[i + 3], kr[i + 4]))
		var kept := 0
		# step 1 round 19: u/<unit>.paint = position, uv, sRGB multiplier of the vertex colour
		var pp := PointMap.new()
		var pr := _rows(src.path_join("u/%s.paint" % u), 8)
		var pmul := PackedColorArray()
		for i in range(0, pr.size(), 8):
			pp.add(Vector3(pr[i], pr[i + 1], pr[i + 2]), Vector2(pr[i + 3], pr[i + 4]))
			pmul.append(Color(pr[i + 5], pr[i + 6], pr[i + 7]))
		var tin := PointMap.new()
		var tc := _rows(src.path_join("u/%s.tint" % u), 11)
		var old_c := PackedColorArray()
		var new_c := PackedColorArray()
		for i in range(0, tc.size(), 11):
			tin.add(Vector3(tc[i], tc[i + 1], tc[i + 2]), Vector2(tc[i + 3], tc[i + 4]))
			old_c.append(Color(tc[i + 5], tc[i + 6], tc[i + 7]))
			new_c.append(Color(tc[i + 8], tc[i + 9], tc[i + 10]))
		var nm := ArrayMesh.new()
		var cut := 0
		var recol := 0
		for s in mesh.get_surface_count():
			var a := mesh.surface_get_arrays(s)
			var fmt := mesh.surface_get_format(s)
			var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var has_uv: bool = a[Mesh.ARRAY_TEX_UV] != null
			var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV] if has_uv else PackedVector2Array()
			var has_col: bool = a[Mesh.ARRAY_COLOR] != null
			var col: PackedColorArray = a[Mesh.ARRAY_COLOR] if has_col else PackedColorArray()
			var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX]
			var ext := AABB()
			for i in v.size():
				ext = AABB(v[i], Vector3.ZERO) if i == 0 else ext.expand(v[i])
			# 16-bit positions over the surface box: up to two steps of error
			var tol := maxf(0.006, ext.get_longest_axis_size() / 65535.0 * 2.0)
			var gone := PackedByteArray()
			gone.resize(v.size())
			var col_changed := false
			for i in v.size():
				var t: Vector2 = uv[i] if has_uv else Vector2.ZERO
				if not rem.pos.is_empty() and not rem.find_all(v[i], t, has_uv, tol).is_empty():
					gone[i] = 1
				if not kp.pos.is_empty() and kp.find_all(v[i], t, has_uv, tol).is_empty():
					gone[i] = 2
				if has_col and not pp.pos.is_empty():
					var pj := pp.find_all(v[i], t, has_uv, tol)
					if not pj.is_empty():
						var m := pmul[pj[0]]
						col[i] = Color(col[i].r * m.r, col[i].g * m.g, col[i].b * m.b, col[i].a)
						recol += 1
						col_changed = true
				if has_col and not tin.pos.is_empty():
					for j in tin.find_all(v[i], t, has_uv, tol):
						var c := col[i]
						var o := old_c[j]
						if absf(c.r - o.r) < 0.012 and absf(c.g - o.g) < 0.012 and absf(c.b - o.b) < 0.012:
							col[i] = Color(new_c[j].r, new_c[j].g, new_c[j].b, c.a)
							recol += 1
							col_changed = true
							break
			var keep := PackedInt32Array()
			for t3 in range(0, idx.size(), 3):
				if gone[idx[t3]] and gone[idx[t3 + 1]] and gone[idx[t3 + 2]]:
					cut += 1
					continue
				# keep mode: a triangle with any vertex outside the kept placements goes
				if not kp.pos.is_empty() and ((gone[idx[t3]] == 2 and gone[idx[t3 + 1]] == 2 and gone[idx[t3 + 2]] == 2) if keep_any
						else (gone[idx[t3]] == 2 or gone[idx[t3 + 1]] == 2 or gone[idx[t3 + 2]] == 2)):
					cut += 1
					continue
				if not kp.pos.is_empty():
					kept += 1
				keep.append(idx[t3])
				keep.append(idx[t3 + 1])
				keep.append(idx[t3 + 2])
			a[Mesh.ARRAY_INDEX] = keep if not keep.is_empty() else PackedInt32Array([0, 0, 0])
			if col_changed:
				a[Mesh.ARRAY_COLOR] = col
			nm.add_surface_from_arrays(mesh.surface_get_primitive_type(s), a, [], {}, fmt)
			nm.surface_set_material(s, mesh.surface_get_material(s))
			nm.surface_set_name(s, mesh.surface_get_name(s))
		if cut == 0 and recol == 0:
			continue
		nm.custom_aabb = mesh.custom_aabb
		ResourceSaver.save(nm, out_dir.path_join(u + ".res"))
		tot_cut += cut
		tot_col += recol
		n_units += 1
		print("[optfix] %s: %d triangles cut, %d vertices re-tinted%s (from %s)" % [u, cut, recol,
			(", %d kept of %d keep rows" % [kept, kr.size() / 5]) if not kp.pos.is_empty() else "",
			p.get_file() if p.begins_with("res://") else p.get_base_dir().get_file()])
	print("[optfix] %d units written, %d triangles cut, %d vertices re-tinted in %d s" % [n_units, tot_cut, tot_col, (Time.get_ticks_msec() - t0) / 1000])
	quit()
