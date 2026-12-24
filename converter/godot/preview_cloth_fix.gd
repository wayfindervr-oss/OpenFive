extends SceneTree
## Preview of step 1 round 7's map changes on an existing pack, without a
## rebuild (calibration only). converter/cloth_preview.py writes, in <dir>:
##   cloth_map.bin   per moved cloth vertex (Godot world space): old position,
##                   uv, new position, new normal (the re-settled cloth)
##   remove_map.bin  per vertex of a dropped priority-3 placement: position, uv
##   units.txt       the units to rewrite
## Each unit is read from QC_BASE (an earlier preview, e.g. the normal fix) when
## it has the unit, else from the pack. Vertices matching an old cloth vertex
## (position within the unit's 16-bit position step, same uv) take the new
## position and normal; triangles whose three vertices match a dropped
## placement's are cut. The unit goes to QC_OUT; any run with
## QC_RES_OVERRIDE=<QC_OUT> then loads it (streamer.gd, desktop only).
##   Godot --headless --path . --script res://converter/godot/preview_cloth_fix.gd
##     QC_CLOTH=<dir>  QC_OUT=<dir>  [QC_BASE=<dir>|<dir> (first that has the unit)]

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
		# each point goes into every cell its +-5 cm box touches: a lookup reads one cell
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

	## index of the nearest point within tol (and uv within 0.01), else -1
	func find(p: Vector3, t: Vector2, has_uv: bool, tol: float) -> int:
		if pos.is_empty() or not box.grow(0.05).has_point(p):
			return -1
		var k := key(p)
		if not grid.has(k):
			return -1
		var best := -1
		var bd := INF
		for j in (grid[k] as PackedInt32Array):
			var d := p.distance_to(pos[j])
			if d > tol:
				continue
			# the pack shifts each primitive's UVs by a whole number (merge_unit: 16-bit range)
			var du := t - uv[j]
			du -= du.round()
			if has_uv and du.length() > 0.01:
				continue
			if d < bd:
				bd = d
				best = j
		return best

var _cloth := PointMap.new()
var _new := PackedVector3Array()
var _nrm := PackedVector3Array()
var _rem := PointMap.new()
var _blocks: Array = []   ## [box, pos, nrm, uv, idx, uv key -> uv]

func _uv_key(t: Vector2) -> Vector2i:
	var f := t - t.floor()
	return Vector2i(roundi(f.x * 512.0) % 512, roundi(f.y * 512.0) % 512)

func _load_blocks(path: String) -> void:
	if not FileAccess.file_exists(path):
		return
	var f := FileAccess.open(path, FileAccess.READ)
	var nb := f.get_32()
	for b in nb:
		var lo := Vector3(f.get_float(), f.get_float(), f.get_float())
		var hi := Vector3(f.get_float(), f.get_float(), f.get_float())
		var nv := f.get_32()
		var nt := f.get_32()
		f.get_32()
		var pos := PackedVector3Array()
		var nrm := PackedVector3Array()
		var uv := PackedVector2Array()
		var idx := PackedInt32Array()
		for i in nv:
			pos.append(Vector3(f.get_float(), f.get_float(), f.get_float()))
		for i in nv:
			nrm.append(Vector3(f.get_float(), f.get_float(), f.get_float()))
		for i in nv:
			uv.append(Vector2(f.get_float(), f.get_float()))
		for i in nt * 3:
			idx.append(f.get_32())
		var keys := {}
		for t in uv:
			keys[_uv_key(t)] = t
		_blocks.append([AABB(lo, hi - lo), pos, nrm, uv, idx, keys])

## Replaces a block's old cloth in one surface: vertices in the block's box whose uv
## (mod 1) is one of the block's are the old cloth; their triangles are cut and the
## block's mesh appended with the other attributes of one old cloth vertex.
func _apply_block(a: Array, blk: Array) -> int:
	var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	if a[Mesh.ARRAY_TEX_UV] == null:
		return 0
	var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
	var box: AABB = blk[0]
	var keys: Dictionary = blk[5]
	var old := PackedByteArray()
	old.resize(v.size())
	var tpl := -1
	for i in v.size():
		if box.has_point(v[i]) and keys.has(_uv_key(uv[i])):
			old[i] = 1
			if tpl < 0:
				tpl = i
	if tpl < 0:
		return 0
	var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX]
	var keep := PackedInt32Array()
	var cut := 0
	for t in range(0, idx.size(), 3):
		# any old cloth corner: the pack's pennant tips carry uvs the new export
		# rounds differently, and all-three left their tips hanging (paleto test)
		if old[idx[t]] or old[idx[t + 1]] or old[idx[t + 2]]:
			cut += 1
			continue
		keep.append(idx[t])
		keep.append(idx[t + 1])
		keep.append(idx[t + 2])
	if cut == 0:
		return 0
	var shift: Vector2 = (uv[tpl] - (keys[_uv_key(uv[tpl])] as Vector2)).round()
	var nv := v.size()
	var bp: PackedVector3Array = blk[1]
	var bn: PackedVector3Array = blk[2]
	var bu: PackedVector2Array = blk[3]
	var bi: PackedInt32Array = blk[4]
	for k in Mesh.ARRAY_MAX:
		if k == Mesh.ARRAY_INDEX or a[k] == null:
			continue
		var arr = a[k]
		if k == Mesh.ARRAY_VERTEX:
			arr.append_array(bp)
		elif k == Mesh.ARRAY_NORMAL:
			arr.append_array(bn)
		elif k == Mesh.ARRAY_TEX_UV:
			for t in bu:
				arr.append(t + shift)
		else:
			var stride: int = arr.size() / nv
			for j in bp.size():
				for s in stride:
					arr.append(arr[tpl * stride + s])
		a[k] = arr
	for t in bi:
		keep.append(t + nv)
	a[Mesh.ARRAY_INDEX] = keep
	return cut

func _load(path: String, cols: int) -> Array:
	var rows: Array = []
	if not FileAccess.file_exists(path):
		return rows
	var f := FileAccess.open(path, FileAccess.READ)
	var n := f.get_32()
	for i in n:
		var r := PackedFloat32Array()
		for k in cols:
			r.append(f.get_float())
		rows.append(r)
	return rows

func _init() -> void:
	var src := OS.get_environment("QC_CLOTH")
	var out_dir := OS.get_environment("QC_OUT")
	var bases := OS.get_environment("QC_BASE").split("|", false)
	DirAccess.make_dir_recursive_absolute(out_dir)
	for r in _load(src.path_join("cloth_map.bin"), 11):
		_cloth.add(Vector3(r[0], r[1], r[2]), Vector2(r[3], r[4]))
		_new.append(Vector3(r[5], r[6], r[7]))
		_nrm.append(Vector3(r[8], r[9], r[10]))
	for r in _load(src.path_join("remove_map.bin"), 5):
		_rem.add(Vector3(r[0], r[1], r[2]), Vector2(r[3], r[4]))
	_load_blocks(src.path_join("cloth_geo.bin"))
	print("[clothfix] %d cloth mesh blocks" % _blocks.size())
	print("[clothfix] %d cloth rows, %d removal rows" % [_cloth.pos.size(), _rem.pos.size()])
	var t0 := Time.get_ticks_msec()
	var tot_moved := 0
	var tot_cut := 0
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
		var nm := ArrayMesh.new()
		var moved := 0
		var cut := 0
		var aabb := mesh.custom_aabb
		for s in mesh.get_surface_count():
			var a := mesh.surface_get_arrays(s)
			var fmt := mesh.surface_get_format(s)
			var sbox := AABB()
			var v0: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			for i in v0.size():
				sbox = AABB(v0[i], Vector3.ZERO) if i == 0 else sbox.expand(v0[i])
			var replaced := 0
			for blk in _blocks:
				if (blk[0] as AABB).intersects(sbox.grow(0.01)):
					var c := _apply_block(a, blk)
					if c > 0:
						replaced += 1
						moved += (blk[1] as PackedVector3Array).size()
						cut += c
			var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var n: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
			var has_uv: bool = a[Mesh.ARRAY_TEX_UV] != null
			var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV] if has_uv else PackedVector2Array()
			var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX]
			var ext := AABB()
			for i in v.size():
				ext = AABB(v[i], Vector3.ZERO) if i == 0 else ext.expand(v[i])
			# 16-bit positions over the surface box: up to two steps of error
			var tol := maxf(0.006, ext.get_longest_axis_size() / 65535.0 * 2.0)
			var gone := PackedByteArray()
			gone.resize(v.size())
			var changed := replaced > 0
			for i in v.size():
				var t: Vector2 = uv[i] if has_uv else Vector2.ZERO
				if _rem.find(v[i], t, has_uv, tol) >= 0:
					gone[i] = 1
				var j := _cloth.find(v[i], t, has_uv, tol)
				if j >= 0:
					v[i] = _new[j]
					n[i] = _nrm[j]
					moved += 1
					changed = true
			var keep := PackedInt32Array()
			for t3 in range(0, idx.size(), 3):
				if gone[idx[t3]] and gone[idx[t3 + 1]] and gone[idx[t3 + 2]]:
					cut += 1
					continue
				keep.append(idx[t3])
				keep.append(idx[t3 + 1])
				keep.append(idx[t3 + 2])
			if keep.size() != idx.size():
				changed = true
				a[Mesh.ARRAY_INDEX] = keep
			if changed:
				a[Mesh.ARRAY_VERTEX] = v
				a[Mesh.ARRAY_NORMAL] = n
				if aabb.has_volume():
					for i in v.size():
						aabb = aabb.expand(v[i])
			if (a[Mesh.ARRAY_INDEX] as PackedInt32Array).is_empty():
				# a surface left without triangles: one degenerate triangle keeps the surface slots
				a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 0, 0])
			nm.add_surface_from_arrays(mesh.surface_get_primitive_type(s), a, [], {}, fmt)
			nm.surface_set_material(s, mesh.surface_get_material(s))
			nm.surface_set_name(s, mesh.surface_get_name(s))
		if moved == 0 and cut == 0:
			continue
		nm.custom_aabb = aabb
		ResourceSaver.save(nm, out_dir.path_join(u + ".res"))
		tot_moved += moved
		tot_cut += cut
		print("[clothfix] %s: %d cloth vertices moved, %d triangles cut (from %s)" % [u, moved, cut, "base" if not p.begins_with("res://") else "pack"])
	print("[clothfix] %d vertices moved, %d triangles cut in %d s" % [tot_moved, tot_cut, (Time.get_ticks_msec() - t0) / 1000])
	quit()
