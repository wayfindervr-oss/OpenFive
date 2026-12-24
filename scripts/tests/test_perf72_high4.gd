extends SceneTree
## Perf round 72 on High (4) (FORMATS "Perf round 72 on High (4)"): the eye buffers' discard (eye_buffer_discard.gd) marks
## the 3D buffers and leaves the frame as it was (one pass, and a frame split by a depth reader).
## Needs a real renderer (not --headless): Godot --path . --position -30000,-30000 --resolution 320x180
##   --script res://scripts/tests/test_perf72_high4.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## a small lit scene in a SubViewport (one pass: no depth / screen readers), rendered with or without the effect
func _render(discard: bool, depth_reader: bool) -> Image:
	var vp := SubViewport.new()
	vp.size = Vector2i(256, 192)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.own_world_3d = true
	var we := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.3, 0.4, 0.6)
	we.environment = env
	var eff = null
	if discard:
		we.compositor = (load("res://scripts/core/eye_buffer_discard.gd") as GDScript).make_compositor()
		eff = we.compositor.compositor_effects[0]
	vp.add_child(we)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.shadow_enabled = true
	vp.add_child(sun)
	for i in 5:
		var mi := MeshInstance3D.new()
		mi.mesh = BoxMesh.new() if i % 2 == 0 else SphereMesh.new()
		mi.position = Vector3(i * 1.3 - 2.6, 0.5, -4.0 - i * 0.7)
		vp.add_child(mi)
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(30, 30)
	ground.mesh = pm
	vp.add_child(ground)
	if depth_reader:
		# a transparent quad that reads the depth texture: the frame splits into passes and the depth is copied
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
	if eff != null:
		check(eff.marked >= 2, "eye discard: the 3D colour and depth marked (%d)" % eff.marked)
	vp.queue_free()
	await process_frame
	return img

func _diff(a: Image, b: Image) -> int:
	var n := 0
	for y in a.get_height():
		for x in a.get_width():
			var c1 := a.get_pixel(x, y)
			var c2 := b.get_pixel(x, y)
			if absf(c1.r - c2.r) > 1.5 / 255.0 or absf(c1.g - c2.g) > 1.5 / 255.0 or absf(c1.b - c2.b) > 1.5 / 255.0:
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
		var d := _diff(a, b)
		check(d == 0, "eye discard: frame identical (%s): %d pixels differ" % ["depth reader, split passes" if reader else "one pass", d])
	print("test_perf72_high4: %d fail(s)" % fails)
	quit(1 if fails > 0 else 0)
