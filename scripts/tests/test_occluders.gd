extends SceneTree
## Frame-rate round: scripts/world/quest_occluders.gd reads occluders.bin (converter/build_quest_occluders.py) and keeps
## one OccluderInstance3D per tile near the camera. Synthetic file: two tiles, one box (8 vertices, 12 triangles) each.
##   Godot --headless --path . --script res://scripts/tests/test_occluders.gd

const Occluders := preload("res://scripts/world/quest_occluders.gd")

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1

func _box(c: Vector3, h: Vector3) -> Array:
	var v := PackedVector3Array()
	for sx in [-1, 1]:
		for sy in [-1, 1]:
			for sz in [-1, 1]:
				v.append(c + Vector3(sx * h.x, sz * h.z, -sy * h.y))
	var t := PackedInt32Array([0, 1, 3, 0, 3, 2, 4, 6, 7, 4, 7, 5, 0, 4, 5, 0, 5, 1, 2, 3, 7, 2, 7, 6, 0, 2, 6, 0, 6, 4, 1, 5, 7, 1, 7, 3])
	return [v, t]

func _write(path: String, tiles: Array) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer("QOCC".to_ascii_buffer())
	f.store_32(1)
	f.store_float(256.0)
	f.store_32(tiles.size())
	var v0 := 0
	var i0 := 0
	for t in tiles:
		var v: PackedVector3Array = t[2][0]
		var ix: PackedInt32Array = t[2][1]
		var lo := v[0]
		var hi := v[0]
		for p in v:
			lo = lo.min(p)
			hi = hi.max(p)
		f.store_32(t[0])
		f.store_32(t[1])
		f.store_32(v0)
		f.store_32(v.size())
		f.store_32(i0)
		f.store_32(ix.size())
		for k in 3:
			f.store_float(lo[k])
		for k in 3:
			f.store_float(hi[k])
		v0 += v.size()
		i0 += ix.size()
	for t in tiles:
		for p in t[2][0]:
			f.store_float(p.x)
			f.store_float(p.y)
			f.store_float(p.z)
	for t in tiles:
		for i in t[2][1]:
			f.store_16(i)
	f.close()

func _init() -> void:
	var path := OS.get_user_data_dir() + "/test_occluders.bin"
	# tile (0, 0): a box at GTA (100, 200, 30); tile (8, 0): one 2 km east
	_write(path, [[0, 0, _box(Vector3(100, 30, -200), Vector3(5, 2, 3))], [8, 0, _box(Vector3(2100, 30, -200), Vector3(5, 2, 3))]])
	var o: Node3D = Occluders.new()
	root.add_child(o)
	check(o.load_file(path), "loads a v1 file")
	check(o._heads.size() == 2, "two tiles read")
	check(not o.load_file(OS.get_user_data_dir() + "/no_such_file.bin"), "no file: false")
	o.update(Vector3(90, 2, -190))
	check(o.tiles_loaded == 1 and o.tris_loaded == 12, "the near tile is loaded, the far one not (%d tiles, %d tris)" % [o.tiles_loaded, o.tris_loaded])
	var node: OccluderInstance3D = o.get_child(0) as OccluderInstance3D
	var occ := node.occluder as ArrayOccluder3D
	check(occ != null and occ.vertices.size() == 8 and occ.indices.size() == 36, "the tile's soup: 8 vertices, 36 indices")
	var lo := Vector3.INF
	for p in occ.vertices:
		lo = lo.min(p)
	check(lo.is_equal_approx(Vector3(95, 27, -202)), "vertices in Godot space (%s)" % lo)
	o.update(Vector3(2090, 2, -190))
	check(o.tiles_loaded == 1, "moving 2 km: the far tile in, the near one out (%d)" % o.tiles_loaded)
	o.set_enabled(false)
	check(o.tiles_loaded == 0, "off: every tile dropped")
	o.update(Vector3(90, 2, -190))
	check(o.tiles_loaded == 0, "off: nothing loads")
	check(Occluders.wanted(PackedStringArray(["--occlusion=0"])) == (OS.has_environment("QC_OCCLUSION") and OS.get_environment("QC_OCCLUSION") != "0"), "--occlusion=0 turns it off")
	DirAccess.remove_absolute(path)
	print("test_occluders: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(1 if fails else 0)
