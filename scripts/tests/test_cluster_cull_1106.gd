extends SceneTree
## Engine FPS round (11-06) (FORMATS "Engine FPS round (11-06)", idea 2): engine patch 0011 (qc11), index-range
## cluster culling within merged units. One merged mesh like a map unit (a 400 m grid of boxes and a ground grid in
## two surfaces, ~150 k triangles), clustered by converter/godot/cluster_units.gd's own functions, drawn by a camera
## standing in it that sees part of it, with sun shadows. Frames: the original mesh (stock), the clustered mesh with
## QC_CLUSTER_CULL off (the re-ordered triangles only) and on (one index range per surface). They must match exactly.
## Needs a real renderer: Godot --path . --position -30000,-30000 --resolution 640x360 --rendering-method mobile
##   --script res://scripts/tests/test_cluster_cull_1106.gd

const ClusterUnits := preload("res://converter/godot/cluster_units.gd")

var fails := 0
var vp: SubViewport
var mi: MeshInstance3D

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _unit_mesh() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 110611
	var am := ArrayMesh.new()
	# surface 0: boxes (buildings), in a shuffled order like a merge of many entities
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var boxes: Array = []
	for gx in range(-20, 21):
		for gz in range(-20, 21):
			boxes.append(Vector2(gx, gz))
	boxes.shuffle()
	for b in boxes:
		var c := Vector3(b.x * 10.0, 0.0, b.y * 10.0)
		var s := Vector3(rng.randf_range(2, 6), rng.randf_range(3, 25), rng.randf_range(2, 6))
		var bm := BoxMesh.new()
		bm.size = s
		bm.subdivide_width = 3
		bm.subdivide_height = 6
		bm.subdivide_depth = 3
		var arr := bm.get_mesh_arrays()
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var norms: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
		var ind: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
		for k in ind:
			st.set_normal(norms[k])
			st.set_uv(Vector2(verts[k].x + verts[k].z, verts[k].y) * 0.2)
			st.add_vertex(verts[k] + c + Vector3(0, s.y * 0.5, 0))
	st.index()
	st.commit(am)
	am.surface_set_name(0, "opaque")
	# surface 1: the ground, a 400 m grid
	var pm := PlaneMesh.new()
	pm.size = Vector2(420, 420)
	pm.subdivide_width = 120
	pm.subdivide_depth = 120
	var pa := pm.get_mesh_arrays()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, pa)
	am.surface_set_name(1, "terrain")
	var mat := StandardMaterial3D.new()
	var img := Image.create(64, 64, true, Image.FORMAT_RGBA8)
	for y in 64:
		for x in 64:
			var v := 0.35 + 0.3 * float(((x >> 3) + (y >> 3)) % 2) + 0.1 * rng.randf()
			img.set_pixel(x, y, Color(v, v * 0.95, v * 0.9))
	img.generate_mipmaps()
	mat.albedo_texture = ImageTexture.create_from_image(img)
	am.surface_set_material(0, mat)
	am.surface_set_material(1, mat)
	return am

func _render(mesh: ArrayMesh, cull: bool, ranges := 1) -> Image:
	OS.set_environment("QC_CLUSTER_CULL", str(ranges) if cull else "")
	mi.mesh = mesh
	for f in 40:
		await process_frame
	await RenderingServer.frame_post_draw
	return vp.get_texture().get_image()

func _diff(a: Image, b: Image) -> int:
	var da := a.get_data()
	var db := b.get_data()
	var n := 0
	for i in range(0, da.size(), 4):
		if da[i] != db[i] or da[i + 1] != db[i + 1] or da[i + 2] != db[i + 2]:
			n += 1
	return n

func _run() -> void:
	if RenderingServer.get_rendering_device() == null:
		print("SKIP: needs the RenderingDevice (run without --headless)")
		quit(0)
		return
	OS.set_environment("QC_MONO_STATS", "40")
	vp = SubViewport.new()
	vp.size = Vector2i(640, 360)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.own_world_3d = true
	var we := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.5, 0.65, 0.85)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.3, 0.3, 0.35)
	we.environment = env
	vp.add_child(we)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-40, 30, 0)
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 100.0
	vp.add_child(sun)
	mi = MeshInstance3D.new()
	vp.add_child(mi)
	var cam := Camera3D.new()
	cam.position = Vector3(3, 1.7, 5)
	cam.rotation_degrees = Vector3(-4, 35, 0)
	cam.fov = 75.0
	cam.far = 2000.0
	vp.add_child(cam)
	cam.current = true
	root.add_child(vp)

	var plain := _unit_mesh()
	var clustered := plain.duplicate(true) as ArrayMesh
	ClusterUnits.any_kind = true
	ClusterUnits.tris_per_cluster = 256
	check(ClusterUnits.cluster_mesh(clustered), "the mesh clustered")
	print("  clusters: %s" % [ClusterUnits.stats])
	await _render(plain, false)   # warm-up
	var a := await _render(plain, false)
	var a2 := await _render(plain, false)
	var b := await _render(clustered, false)
	var c := await _render(clustered, true)
	var c2 := await _render(clustered, true)
	var px := a.get_width() * a.get_height()
	check(_diff(a, a2) == 0, "stock frames identical (the test's own noise)")
	var db := _diff(a, b)
	var dc := _diff(a, c)
	print("  re-ordered (cull off) vs stock: %d px (%.4f %%); cull on vs stock: %d px (%.4f %%); cull on twice: %d px" % [db, 100.0 * db / px, dc, 100.0 * dc / px, _diff(c, c2)])
	check(db == 0, "re-ordered triangles: frame identical to stock")
	check(dc == 0, "cluster ranges: frame identical to stock")
	var c4 := await _render(clustered, true, 4)
	var d4 := _diff(a, c4)
	print("  up to 4 ranges a surface vs stock: %d px" % d4)
	check(d4 == 0, "four cluster ranges: frame identical to stock")
	if OS.get_environment("QC_SAVE_CLUSTER_TEST") != "":
		var d := OS.get_environment("QC_SAVE_CLUSTER_TEST")
		a.save_png(d.path_join("cluster_stock.png"))
		c.save_png(d.path_join("cluster_on.png"))
	OS.set_environment("QC_CLUSTER_CULL", "")
	print("test_cluster_cull_1106: %d fail(s)" % fails)
	quit(1 if fails > 0 else 0)
