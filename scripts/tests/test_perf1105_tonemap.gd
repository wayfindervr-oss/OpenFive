extends SceneTree
## Perf round (11-05) (FORMATS "Perf round (11-05)"): the tonemap as a pass of its own (tonemap_pass.gd) leaves the
## frame as it was: a lit scene with HDR emission, a transparent and the filmic tonemapper the map uses, rendered with
## the tonemap subpass and with the separate pass, with the eye discard on as on the headset (one pass, and a frame
## split by a depth reader).
## Needs a real renderer (not --headless): Godot --path . --position -30000,-30000 --resolution 320x180
##   --rendering-method mobile --script res://scripts/tests/test_perf1105_tonemap.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _render(separate: bool, depth_reader: bool) -> Image:
	var vp := SubViewport.new()
	vp.size = Vector2i(256, 192)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.own_world_3d = true
	var we := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.3, 0.4, 0.6)
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_white = 4.0
	env.tonemap_exposure = 0.8
	we.environment = env
	we.compositor = (load("res://scripts/core/eye_buffer_discard.gd") as GDScript).make_compositor()
	var tp = null
	if separate:
		var fx: Array[CompositorEffect] = we.compositor.compositor_effects
		tp = (load("res://scripts/core/tonemap_pass.gd") as GDScript).new()
		fx.append(tp)
		we.compositor.compositor_effects = fx
	vp.add_child(we)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.shadow_enabled = true
	sun.light_energy = 2.5
	vp.add_child(sun)
	for i in 5:
		var mi := MeshInstance3D.new()
		mi.mesh = BoxMesh.new() if i % 2 == 0 else SphereMesh.new()
		mi.position = Vector3(i * 1.3 - 2.6, 0.5, -4.0 - i * 0.7)
		if i == 1:
			var em := StandardMaterial3D.new()
			em.emission_enabled = true
			em.emission = Color(1.0, 0.6, 0.2)
			em.emission_energy_multiplier = 6.0
			mi.material_override = em
		vp.add_child(mi)
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(30, 30)
	ground.mesh = pm
	vp.add_child(ground)
	var glass := MeshInstance3D.new()
	glass.mesh = QuadMesh.new()
	glass.position = Vector3(-1.0, 1.0, -2.5)
	var gm := StandardMaterial3D.new()
	gm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	gm.albedo_color = Color(0.2, 0.8, 0.4, 0.4)
	glass.material_override = gm
	vp.add_child(glass)
	if depth_reader:
		var q := MeshInstance3D.new()
		q.mesh = QuadMesh.new()
		q.position = Vector3(0, 1, -3)
		var sm := ShaderMaterial.new()
		sm.shader = Shader.new()
		sm.shader.code = "shader_type spatial; render_mode unshaded, blend_mix; uniform sampler2D d : hint_depth_texture;\nvoid fragment() { float z = texture(d, SCREEN_UV).r; ALBEDO = vec3(fract(z * 400.0)); ALPHA = 0.5; }"
		q.material_override = sm
		vp.add_child(q)
	var cam := Camera3D.new()
	cam.position = Vector3(0, 1.6, 1.5)
	vp.add_child(cam)
	cam.current = true
	root.add_child(vp)
	for f in 8:
		await process_frame
	await RenderingServer.frame_post_draw
	var img := vp.get_texture().get_image()
	if tp != null:
		check(tp.calls >= 4, "tonemap pass: the separate post-process path ran (%d frames)" % tp.calls)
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
	for reader in [false, true]:
		var a := await _render(false, reader)
		var b := await _render(true, reader)
		var d0 := _diff(a, b, 0.5)
		var d1 := _diff(a, b, 1.5)
		print("  %s: %d pixels differ at all, %d by more than 1 level" % ["depth reader" if reader else "one pass", d0, d1])
		check(d1 == 0, "tonemap pass: frame identical (%s)" % ["depth reader, split passes" if reader else "one pass"])
	print("test_perf1105_tonemap: %d fail(s)" % fails)
	quit(1 if fails > 0 else 0)
