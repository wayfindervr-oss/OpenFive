extends Node
## Help text legibility (11-11): the checks of test_help_text.gd (the launcher), loaded once the autoloads are in. The
## panel's classes pull in, at compile time, scripts that name the Game autoload (GfxPanel3D -> LaunchGuard / FrameProbe
## -> ... -> PlayerWeapons, Melee), which a --script main loop does not know while it is being compiled.

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _ready() -> void:
	_run.call_deferred()

func _switch(old: bool) -> void:
	OS.set_environment("QC_OLD_HELP_TEXT", "1" if old else "")
	GfxPanel3D._old_help = -1

func _run() -> void:
	# the numbers: the script screen on the Quest 3's eye buffer at Normal
	var eye_h := 2208.0 * float(Quality.RENDER_SCALE["normal"])
	var fp := GfxPanel3D.texels_per_eye_pixel(GfxScreen.SIZE.x / GfxScreen.SIZE_M.x, GfxScreen.DIST, eye_h, 96.0)
	check(absf(fp - 1.84) < 0.02, "the script screen at Normal: %.3f panel texels per eye pixel (1.84)" % fp)
	var lo1 := INF
	var hi1 := 0.0
	var lo2 := INF
	var hi2 := 0.0
	for i in 101:
		var d := 0.5 * fp * i / 100.0   # the stroke anywhere between a pixel's centre and its edge
		var w1 := GfxPanel3D.stroke_weight(fp, 1, d)
		var w2 := GfxPanel3D.stroke_weight(fp, GfxPanel3D.EYE_TAPS, d)
		lo1 = minf(lo1, w1)
		hi1 = maxf(hi1, w1)
		lo2 = minf(lo2, w2)
		hi2 = maxf(hi2, w2)
	check(lo1 < 0.1 and hi1 > 0.99, "one fetch: a one-texel stroke counts %.2f - %.2f by where it lies (strokes drop out)" % [lo1, hi1])
	check(lo2 / hi2 >= 0.5 and lo2 > 0.25, "2 x 2 fetches: %.2f - %.2f (no stroke under half the strongest)" % [lo2, hi2])

	# the eye quad
	_switch(false)
	var p := GfxPanel3D.make(Node2D.new(), Vector2i(64, 32), Vector2(0.2, 0.1))
	get_tree().root.add_child(p)
	var std := p.quad.material_override as StandardMaterial3D
	check(std != null, "the handle quad keeps its StandardMaterial3D (the callers' no_depth_test / render_priority)")
	check(p.eye_quad != null and p.eye_quad.get_parent() == p.quad and p.quad.layers == 0 and p.eye_quad.layers != 0,
		"the eye quad draws, under the handle quad (which is in no render layer)")
	var em := p.eye_quad.material_override as ShaderMaterial
	check(em != null and em.shader.code.count("texture(panel_tex") == 4, "its shader: four fetches of the panel's texture")
	check(em != null and em.shader.code.contains("blend_premul_alpha") and em.shader.code.contains("dFdx(UV)"),
		"premultiplied blending, the fetches along the pixel's footprint")
	check(em != null and not em.shader.code.contains("depth_test_disabled"), "depth-tested while the handle's material is")
	check(em != null and em.get_shader_parameter("panel_tex") == std.albedo_texture, "the panel's viewport texture")
	std.no_depth_test = true
	std.render_priority = 90
	p._sync_eye_quad()
	em = p.eye_quad.material_override as ShaderMaterial
	check(em.shader.code.contains("depth_test_disabled") and em.render_priority == 90,
		"follows the handle's material: no depth test, render priority 90")
	std.render_priority = 110
	std.albedo_color = Color(1, 1, 1, 0.5)
	p._sync_eye_quad()
	check(em == p.eye_quad.material_override and em.render_priority == 110 and (em.get_shader_parameter("tint") as Color).a == 0.5,
		"a priority raised later (the death flow) and the tint follow, same material")
	p.quad.visible = false
	check(not p.eye_quad.is_visible_in_tree(), "hidden with the handle quad (a layer showing the panel)")
	p.quad.visible = true
	p.quad.material_override = ShaderMaterial.new()
	p._sync_eye_quad()
	check(not p.eye_quad.visible and p.quad.layers == 1, "a caller's own material on the quad: the quad draws as it is")
	p.queue_free()

	# the script screen: a layer on the headset, from a copy of its viewport
	var rig := Node3D.new()
	get_tree().root.add_child(rig)
	var s := GfxScreen.make(get_tree().root, true, rig)
	check(s.panel.layer_ok and s.panel.layer_copy, "the script screen asks for a composition layer, from a copy")
	check(s.panel._wanted_mode() == 1, "an overlay layer (no depth test, priority 90: over the radar's 80)")
	GfxPanel3D.eye_cover_priority = 100
	check(s.panel._wanted_mode() == 0, "under the pause backdrop: back in the eye buffer")
	GfxPanel3D.eye_cover_priority = -1000
	s.panel._layer_update(null)
	check(s.panel.layer == null and s.panel._copy_vp == null and s.panel.quad.visible,
		"off the headset: no layer, no copy, the quad in the eye buffer")
	check(s.panel.layer_source() == s.panel.viewport, "no copy: the layer's source is the panel's viewport")
	s.panel._make_copy()
	var cv := s.panel._copy_vp
	check(cv != null and s.panel.layer_source() == cv and cv.size == s.panel.viewport.size and cv.transparent_bg
		and cv.msaa_2d == Viewport.MSAA_DISABLED, "the copy: a single-sampled viewport of the panel's size")
	check(s.panel.viewport.msaa_2d == Viewport.MSAA_4X, "the panel's own viewport keeps its 4x MSAA (the glyphs' edges)")
	var tr := cv.get_child(0) as TextureRect
	check(tr != null and tr.texture == s.panel.viewport.get_texture()
		and (tr.material as CanvasItemMaterial).blend_mode == CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA,
		"the copy draws the panel's texture as it is (premultiplied)")
	s.panel.queue_free()

	# QC_OLD_HELP_TEXT=1: as before
	_switch(true)
	var o := GfxPanel3D.make(Node2D.new(), Vector2i(64, 32), Vector2(0.2, 0.1))
	get_tree().root.add_child(o)
	check(o.eye_quad == null and o.quad.layers == 1 and o.quad.material_override is StandardMaterial3D,
		"QC_OLD_HELP_TEXT=1: the quad drawn by its StandardMaterial3D")
	var so := GfxScreen.make(get_tree().root, true, rig)
	check(not so.panel.layer_ok and not so.panel.layer_copy and so.panel._wanted_mode() == 0,
		"QC_OLD_HELP_TEXT=1: the script screen in the eye buffer")
	o.queue_free()
	so.panel.queue_free()
	_switch(false)
	await get_tree().process_frame
	print("[test_help_text] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	get_tree().quit(0 if fails == 0 else 1)
