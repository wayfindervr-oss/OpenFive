extends SceneTree
## Headless checks of the frame-rate round 2 unit pieces (scripts/world/unit_pieces.gd), synthetic meshes only:
##  * small units and short sides are never cut; a large dense one is cut into balanced pieces, at most 2^depth;
##  * every triangle lands in exactly one piece, in its order, with the same vertex data (custom byte channels kept
##    with their stride);
##  * a baked unit's pieces get child instances with their own bounds (streamer._add_pieces) and the warm list
##    sees their surface signatures.
## Run: Godot --headless --path . --script res://scripts/tests/test_unit_pieces.gd

const UnitPieces := preload("res://scripts/world/unit_pieces.gd")
const WarmList := preload("res://scripts/world/pipeline_warm_list.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## A grid of n x n quads over size m (2 triangles each), with a 4-byte custom channel holding the vertex index.
func _grid(n: int, size: float) -> Array:
	var v := PackedVector3Array()
	var c0 := PackedByteArray()
	var ix := PackedInt32Array()
	for j in n + 1:
		for i in n + 1:
			var k := v.size()
			v.append(Vector3(i * size / n, 0.0, j * size / n))
			c0.append_array(PackedByteArray([k & 255, (k >> 8) & 255, (k >> 16) & 255, 7]))
	for j in n:
		for i in n:
			var a := j * (n + 1) + i
			ix.append_array(PackedInt32Array([a, a + 1, a + n + 1, a + 1, a + n + 2, a + n + 1]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_CUSTOM0] = c0
	arr[Mesh.ARRAY_INDEX] = ix
	return arr

func _run() -> void:
	var small := _grid(20, 500.0)   # 800 triangles
	var cx := PackedFloat32Array()
	var cz := PackedFloat32Array()
	UnitPieces.centroids([small], cx, cz)
	check(UnitPieces.leaf_count(UnitPieces.build_tree(cx, cz)) == 1, "a small unit is not cut")
	var big := _grid(160, 1000.0)   # 51,200 triangles over 1 km
	cx = PackedFloat32Array()
	cz = PackedFloat32Array()
	UnitPieces.centroids([big], cx, cz)
	var tree := UnitPieces.build_tree(cx, cz, PackedInt32Array(), 6000, 6000, 96.0, 3)
	var nl := UnitPieces.leaf_count(tree)
	check(nl == 8, "a large unit is cut to 2^depth pieces (%d)" % nl)
	check(UnitPieces.leaf_count(UnitPieces.build_tree(cx, cz, PackedInt32Array(), 6000, 30000, 96.0, 3)) == 1, "a cut whose halves hold too few triangles per surface is not made")
	var narrow := _grid(160, 60.0)
	var nx := PackedFloat32Array()
	var nz := PackedFloat32Array()
	UnitPieces.centroids([narrow], nx, nz)
	check(UnitPieces.leaf_count(UnitPieces.build_tree(nx, nz, PackedInt32Array(), 6000, 6000, 96.0, 3)) == 1, "sides under the minimum are not cut")
	var lv := UnitPieces.triangle_leaves(tree, big)
	var total := 0
	var ok_data := true
	var ok_order := true
	var sizes := []
	var ix: PackedInt32Array = big[Mesh.ARRAY_INDEX]
	var v: PackedVector3Array = big[Mesh.ARRAY_VERTEX]
	for l in nl:
		var sub := UnitPieces.sub_arrays(big, lv, l)
		var six: PackedInt32Array = sub[Mesh.ARRAY_INDEX]
		var sv: PackedVector3Array = sub[Mesh.ARRAY_VERTEX]
		var sc: PackedByteArray = sub[Mesh.ARRAY_CUSTOM0]
		check(sc.size() == sv.size() * 4, "piece %d keeps the custom channel's stride" % l)
		sizes.append(six.size() / 3)
		total += six.size() / 3
		# the piece's triangles are the original ones of that leaf, in order, with their own vertex data
		var t := 0
		for ot in lv.size():
			if lv[ot] != l:
				continue
			for k in 3:
				var o := ix[ot * 3 + k]
				var n := six[t * 3 + k]
				if sv[n] != v[o]:
					ok_order = false
				var key := sc[n * 4] | (sc[n * 4 + 1] << 8) | (sc[n * 4 + 2] << 16)
				if key != o or sc[n * 4 + 3] != 7:
					ok_data = false
			t += 1
	check(total == ix.size() / 3, "every triangle is in exactly one piece (%d)" % total)
	check(ok_order, "pieces keep their triangles in order and their positions")
	check(ok_data, "pieces keep each vertex's custom data")
	check(sizes.min() > 0.8 * sizes.max(), "median cuts balance the pieces (%s)" % [sizes])
	# a baked unit: pieces in the mesh's meta, child instances with their own bounds; warm list signatures
	var mesh := ArrayMesh.new()
	var pieces: Array[ArrayMesh] = []
	var boxes: Array[AABB] = []
	for l in nl:
		var pm := ArrayMesh.new()
		var sub := UnitPieces.sub_arrays(big, lv, l)
		sub[Mesh.ARRAY_CUSTOM0] = null
		pm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, sub)
		pieces.append(pm)
		boxes.append(UnitPieces.arrays_aabb(sub))
	mesh.set_meta(UnitPieces.META_MESHES, pieces)
	mesh.set_meta(UnitPieces.META_AABBS, boxes)
	var path := OS.get_user_data_dir().path_join("test_unit_pieces.res")
	check(ResourceSaver.save(mesh, path, ResourceSaver.FLAG_COMPRESS) == OK, "a unit with pieces saves")
	var back := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as Mesh
	check(back != null and back.has_meta(UnitPieces.META_MESHES) and (back.get_meta(UnitPieces.META_MESHES) as Array).size() == nl,
		"its pieces load back from the .res")
	check(WarmList.signatures(back, false).size() == nl, "the warm list sees every piece's surface")
	var Streamer := load("res://scripts/world/streamer.gd")
	var s = Streamer.new()
	var mi := MeshInstance3D.new()
	mi.name = "c123"
	mi.mesh = back
	mi.set_instance_shader_parameter(&"qc_fade_solo", Vector4(70.0, 0.0, 0.0, 0.0))
	check(not Streamer.pieces_fade, "the pieces' fade codes are off by default")
	Streamer.pieces_fade = true   # (--pieces-fade)
	s._add_pieces(mi, back)
	Streamer.pieces_fade = false
	check(mi.get_child_count() == nl, "one child instance per piece")
	var c0 := mi.get_child(0) as MeshInstance3D
	check(c0.custom_aabb.size.x < 1000.0 and c0.custom_aabb.size.x > 0.0, "a piece is culled by its own bounds")
	# GPU vertex round (11-04): the unit's family fade codes reach its pieces
	check(c0.get_instance_shader_parameter(&"qc_fade_solo") == Vector4(70.0, 0.0, 0.0, 0.0), "a piece takes the unit's fade codes")
	check(c0.get_instance_shader_parameter(&"qc_fade_solo2") == null, "and nothing the unit does not set")
	mi.free()
	# the HD units' own cut settings (QC_PIECE_HD_*), the cell selves' the base ones
	check(UnitPieces.settings_for("c12") == [UnitPieces.TRIS_PER_SURFACE, UnitPieces.MIN_TRIS, UnitPieces.MIN_SIZE, UnitPieces.MAX_DEPTH], "a cell self takes the base cut")
	check(UnitPieces.settings_for("s15240d4") == [UnitPieces.HD_TPS, UnitPieces.HD_MIN, UnitPieces.HD_SIZE, UnitPieces.HD_DEPTH], "an HD variant takes the HD cut")
	check(UnitPieces.settings_for("s15240c") == [UnitPieces.HD_TPS, UnitPieces.HD_MIN, UnitPieces.HD_SIZE, UnitPieces.HD_DEPTH], "an HD core takes the HD cut")
	s.free()
	print("test_unit_pieces: %s (%d failures)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(0 if fails == 0 else 1)
