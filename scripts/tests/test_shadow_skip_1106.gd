extends SceneTree
## Experimental FPS round (11-06) (FORMATS "Experimental FPS round (11-06)"): engine patch 0009 (qc9) skips the sun's
## PCF taps where they cannot change the pixel. This draws a sun-lit, two-split shadowed scene (faces towards and away
## from the sun, shadows across both splits, walls past the far split's end) with the stock sampling (code 1, as
## QC_OLD_SHADOW_SKIP=1) and with the skip (code 0): per-pixel Burley / Lambert, per-vertex lit, and a map-like shader
## (lambert, schlick_ggx, vertex_lighting). The frames must match exactly. Code 2 (the PCF early-out option) is only
## reported: a difference there also shows the patched engine is the one running (stock ignores every code).
## Needs a real renderer (not --headless): Godot --path . --position -30000,-30000 --resolution 320x180
##   --rendering-method mobile --script res://scripts/tests/test_shadow_skip_1106.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _mat(kind: int) -> Material:
	match kind:
		0:
			return StandardMaterial3D.new()   # per pixel, Burley
		1:
			var m := StandardMaterial3D.new()
			m.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
			m.roughness = 0.4
			return m
		2:
			var m := StandardMaterial3D.new()
			m.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
			return m
	var sm := ShaderMaterial.new()
	sm.shader = Shader.new()
	sm.shader.code = "shader_type spatial; render_mode vertex_lighting, ambient_light_disabled, diffuse_lambert, specular_schlick_ggx;\nvoid fragment() { ALBEDO = vec3(0.7, 0.6, 0.5); ROUGHNESS = 0.6; EMISSION = vec3(0.05); }"
	return sm

func _render(code: int) -> Image:
	var vp := SubViewport.new()
	vp.size = Vector2i(320, 200)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.own_world_3d = true
	var we := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.3, 0.4, 0.6)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.25, 0.25, 0.3)
	we.environment = env
	vp.add_child(we)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-35, 60, 0)
	sun.shadow_enabled = true
	sun.light_energy = 2.0
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	sun.directional_shadow_max_distance = 30.0
	sun.directional_shadow_split_1 = 0.33
	sun.directional_shadow_fade_start = 0.8
	sun.shadow_blur = 1.5
	sun.set_param(Light3D.PARAM_SPOT_ANGLE, -float(code) if code > 0 else 45.0)
	vp.add_child(sun)
	# rows of boxes and spheres in every material, near (first split), mid (second) and past the far end
	var i := 0
	for z in [-4.0, -8.0, -16.0, -24.0, -40.0, -60.0]:
		for x in [-6.0, -3.0, 0.0, 3.0, 6.0]:
			var mi := MeshInstance3D.new()
			mi.mesh = BoxMesh.new() if i % 2 == 0 else SphereMesh.new()
			var s: float = 1.0 + absf(z) * 0.06
			mi.scale = Vector3(s, s * 2.0, s)
			mi.position = Vector3(x * s, s, z)
			mi.rotation_degrees = Vector3(0, i * 23.0, 0)
			mi.material_override = _mat(i % 4)
			vp.add_child(mi)
			i += 1
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(200, 200)
	pm.subdivide_width = 40
	pm.subdivide_depth = 40
	ground.mesh = pm
	ground.material_override = _mat(3)
	vp.add_child(ground)
	var cam := Camera3D.new()
	cam.position = Vector3(0, 2.5, 3.0)
	cam.rotation_degrees = Vector3(-8, 0, 0)
	cam.far = 500.0
	vp.add_child(cam)
	cam.current = true
	root.add_child(vp)
	for f in 16:
		await process_frame
	await RenderingServer.frame_post_draw
	var img := vp.get_texture().get_image()
	vp.queue_free()
	await process_frame
	return img

## pixels whose channels differ by more than `lv` levels
func _diff(a: Image, b: Image, lv: float) -> int:
	var n := 0
	for y in a.get_height():
		for x in a.get_width():
			var c1 := a.get_pixel(x, y)
			var c2 := b.get_pixel(x, y)
			if absf(c1.r - c2.r) > lv / 255.0 or absf(c1.g - c2.g) > lv / 255.0 or absf(c1.b - c2.b) > lv / 255.0:
				n += 1
	return n

func _run() -> void:
	if RenderingServer.get_rendering_device() == null:
		print("SKIP: needs the RenderingDevice (run without --headless)")
		quit(0)
		return
	RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_LOW)
	# (a first frame set right after start can catch the pipelines still compiling: one render thrown away)
	await _render(0)
	var stock := await _render(1)
	var stock2 := await _render(1)
	var skip := await _render(0)
	var eo := await _render(2)
	print("  stock vs stock: %d pixels differ" % _diff(stock, stock2, 0.5))
	var d0 := _diff(stock, skip, 0.5)
	print("  stock vs skip: %d pixels differ at all, %d by more than 1 level" % [d0, _diff(stock, skip, 1.5)])
	var e0 := _diff(stock, eo, 0.5)
	print("  stock vs early-out (option): %d pixels differ at all, %d by more than 2 levels, %d by more than 8%s" % [
		e0, _diff(stock, eo, 2.5), _diff(stock, eo, 8.5), "" if e0 > 0 else " (none: a stock engine, or no penumbra)"])
	check(_diff(stock, stock2, 0.5) == 0, "two stock frames identical (the test's own noise)")
	check(d0 == 0, "shadow skip: frame identical to the stock sampling")
	if OS.get_environment("QC_SAVE_SKIP_TEST") != "":
		var d := OS.get_environment("QC_SAVE_SKIP_TEST")
		stock.save_png(d.path_join("skip_stock.png"))
		skip.save_png(d.path_join("skip_skip.png"))
		eo.save_png(d.path_join("skip_eo.png"))
	print("test_shadow_skip_1106: %d fail(s)" % fails)
	quit(1 if fails > 0 else 0)
