extends SceneTree
## Step 1 round 14 test of the decal draw order (build_quest_pack.group_pages:
## blend surfaces in first-use order, not sorted by page): moves the surfaces
## that hold the listed vertices to the end of their unit (drawn last among its
## alpha-blended surfaces), without a rebuild. Calibration only.
##   QC_PROMOTE=<dir> (promote.bin: u32 n, n x (Godot world position 3, uv 2) f32;
##   units.txt), QC_OUT=<dir>, QC_BASE=<dir>|<dir> (first that has the unit, else the pack)
##   Godot --headless --path . --script res://converter/godot/preview_blend_order.gd

func _init() -> void:
	var src := OS.get_environment("QC_PROMOTE")
	var out_dir := OS.get_environment("QC_OUT")
	var bases := OS.get_environment("QC_BASE").split("|", false)
	DirAccess.make_dir_recursive_absolute(out_dir)
	var f := FileAccess.open(src.path_join("promote.bin"), FileAccess.READ)
	var n := f.get_32()
	var r := f.get_buffer(n * 20).to_float32_array()
	var pts := PackedVector3Array()
	var uvs := PackedVector2Array()
	for i in range(0, r.size(), 5):
		pts.append(Vector3(r[i], r[i + 1], r[i + 2]))
		uvs.append(Vector2(r[i + 3], r[i + 4]))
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
		var hit := []
		var rest := []
		for s in mesh.get_surface_count():
			var a := mesh.surface_get_arrays(s)
			var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var t = a[Mesh.ARRAY_TEX_UV]
			var found := 0
			for i in v.size():
				for j in pts.size():
					if v[i].distance_to(pts[j]) < 0.02:
						if t != null:
							var du: Vector2 = (t as PackedVector2Array)[i] - uvs[j]
							du -= du.round()
							if du.length() > 0.01:
								continue
						found += 1
						break
			if found >= 8:
				hit.append(s)
			else:
				rest.append(s)
		if hit.is_empty():
			continue
		var nm := ArrayMesh.new()
		var k := 0
		for s in rest + hit:
			nm.add_surface_from_arrays(mesh.surface_get_primitive_type(s), mesh.surface_get_arrays(s), [], {}, mesh.surface_get_format(s))
			nm.surface_set_material(k, mesh.surface_get_material(s))
			nm.surface_set_name(k, mesh.surface_get_name(s))
			k += 1
		nm.custom_aabb = mesh.custom_aabb
		ResourceSaver.save(nm, out_dir.path_join(u + ".res"))
		print("[blendorder] %s: surfaces %s moved last of %d (from %s)" % [u, str(hit), mesh.get_surface_count(), p.get_base_dir().get_file()])
	quit()
