extends SceneTree
## Windowed checks of the render region the GPU governor steps (engine patch 0014, qc15+) and of the governor's node
## end to end, on a synthetic scene (no game data): needs a GPU and the patched editor; skips on the stock engine and
## headless.
##   1. A 3D frame drawn into a part of its buffers (the desktop stand-in rendering/qc_debug_render_region_scale, the
##      same renderer path as the XR render region), with MSAA 2x and the separate tonemap pass (tonemap_pass.gd, our
##      Normal / High default): the part holds the whole view, tonemapped once, matching the full frame scaled down.
##   2. The governor on a fragment-heavy scene with a target under its GPU time: the scale comes down and the measured
##      GPU time with it; with the load gone the scale climbs back.
## Run: <qc15 editor> --path . --resolution 1280x720 --position -30000,-30000 --script res://scripts/core/tests/test_render_region.gd

const Gov := preload("res://scripts/core/gpu_governor.gd")
const TonemapPass := preload("res://scripts/core/tonemap_pass.gd")
const SIZE := 512

var fails := 0
var _frame := 0
var _sv: SubViewport
var _full: Image
var _quads: Array[MeshInstance3D] = []
var _base_ms := 0.0
var _base_n := 0
var _loaded_ms := 0.0
var _loaded_n := 0
var _scale_loaded := 1.0
var _phase := 0
var _phase_frame := 0
var _target := 0.0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _scene(parent: Node, heavy: bool) -> void:
	var cam := Camera3D.new()
	cam.transform = Transform3D(Basis(), Vector3(0, 1.5, 6)).looking_at(Vector3(0, 0.8, 0))
	cam.fov = 60.0
	var comp := Compositor.new()
	comp.compositor_effects = [TonemapPass.new()]
	cam.compositor = comp
	parent.add_child(cam)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.shadow_enabled = true
	parent.add_child(sun)
	var we := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.25, 0.45, 0.8)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.4, 0.4, 0.4)
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	we.environment = env
	parent.add_child(we)
	var cols := [Color(0.9, 0.2, 0.2), Color(0.2, 0.8, 0.3), Color(0.9, 0.8, 0.2), Color(0.8, 0.8, 0.8)]
	for i in 4:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(1.2, 1.0 + 0.5 * i, 1.2)
		mi.mesh = bm
		var m := StandardMaterial3D.new()
		m.albedo_color = cols[i]
		mi.material_override = m
		mi.position = Vector3(-3.0 + 2.0 * i, bm.size.y * 0.5, -0.5 * i)
		parent.add_child(mi)
	var floor_mi := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(30, 30)
	floor_mi.mesh = pm
	var fm := StandardMaterial3D.new()
	fm.albedo_color = Color(0.45, 0.42, 0.4)
	floor_mi.material_override = fm
	parent.add_child(floor_mi)
	if heavy:
		# a per-pixel load: screen-filling blended quads with a long fragment loop
		var sh := Shader.new()
		sh.code = "shader_type spatial;\nrender_mode unshaded, blend_mix, depth_draw_never, cull_disabled;\nvoid fragment() {\n\tfloat a = 0.0;\n\tfor (int i = 0; i < 160; i++) {\n\t\ta += sin(UV.x * float(i) * 3.1 + a) * cos(UV.y * float(i) * 2.3);\n\t}\n\tALBEDO = vec3(0.5 + 0.01 * a);\n\tALPHA = 0.02;\n}\n"
		for i in 24:
			var q := MeshInstance3D.new()
			var qm := QuadMesh.new()
			qm.size = Vector2(40, 24)
			q.mesh = qm
			var smat := ShaderMaterial.new()
			smat.shader = sh
			q.material_override = smat
			q.position = Vector3(0, 1.5, 3.0 - 0.02 * i)
			parent.add_child(q)
			_quads.append(q)

func _initialize() -> void:
	if DisplayServer.get_name() == "headless" or not ProjectSettings.has_setting(Gov.PATCH_MARK):
		print("SKIP: needs a window and an engine with patch 0014 (qc15+)")
		_phase = -1
		return
	_sv = SubViewport.new()
	_sv.size = Vector2i(SIZE, SIZE)
	_sv.own_world_3d = true
	_sv.msaa_3d = Viewport.MSAA_2X
	_sv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_sv)
	_scene(_sv, false)
	root.msaa_3d = Viewport.MSAA_2X
	_scene(root, true)
	for q in _quads:
		q.visible = false
	RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)

func _gpu() -> float:
	return RenderingServer.viewport_get_measured_render_time_gpu(root.get_viewport_rid())

func _mad(a: Image, b: Image) -> float:
	var s := 0.0
	var n := 0
	for y in range(2, a.get_height() - 2, 3):
		for x in range(2, a.get_width() - 2, 3):
			var ca := a.get_pixel(x, y)
			var cb := b.get_pixel(x, y)
			s += absf(ca.r - cb.r) + absf(ca.g - cb.g) + absf(ca.b - cb.b)
			n += 3
	return s / maxi(n, 1)

func _process(_delta: float) -> bool:
	if _phase < 0:
		quit(0)
		return true
	_frame += 1
	_phase_frame += 1
	match _phase:
		0:   # the full frame
			if _phase_frame == 12:
				_full = _sv.get_texture().get_image()
				ProjectSettings.set_setting(Gov.DESKTOP_REGION, 0.5)
				_next()
		1:   # the same view in the top-left quarter
			if _phase_frame == 12:
				var img := _sv.get_texture().get_image()
				ProjectSettings.set_setting(Gov.DESKTOP_REGION, 0.0)
				var part := img.get_region(Rect2i(0, 0, SIZE / 2, SIZE / 2))
				var small := _full.duplicate() as Image
				small.resize(SIZE / 2, SIZE / 2, Image.INTERPOLATE_BILINEAR)
				var d := _mad(part, small)
				check(d < 0.02, "region x0.5: the part holds the whole view, tonemapped as the full frame (mean abs diff %.4f)" % d)
				var corner := img.get_region(Rect2i(0, 0, SIZE / 2, SIZE / 2))
				corner.resize(SIZE, SIZE, Image.INTERPOLATE_BILINEAR)
				var whole := _mad(img, _full)
				check(whole > 3.0 * d + 0.01 or d < 0.004, "... and it is not just the full frame again (full vs region frame %.4f)" % whole)
				part.save_png("user://render_region_part.png")
				_full.save_png("user://render_region_full.png")
				_next()
		2:   # back to full: identical to before
			if _phase_frame == 12:
				var img := _sv.get_texture().get_image()
				var d := _mad(img, _full)
				check(d < 0.002, "region off: the full frame again (mean abs diff %.5f)" % d)
				for q in _quads:
					q.visible = true
				_next()
		3:   # the load's GPU time at full resolution
			if _phase_frame > 30:
				_base_ms += _gpu()
				_base_n += 1
			if _phase_frame == 90:
				_base_ms /= _base_n
				_target = _base_ms * 0.7
				print("load: %.2f ms GPU at full resolution; governor target %.2f ms" % [_base_ms, _target])
				check(_base_ms > 1.0, "the synthetic load is measurable (%.2f ms)" % _base_ms)
				Gov.apply(PackedStringArray(["--gpu-governor", "--gpu-governor-target=%.3f" % _target, "--gpu-governor-floor=0.5"]), 0)
				_next()
		4:   # the governor brings it down
			var g: Node = Gov.instance
			if _phase_frame > 150:
				_loaded_ms += _gpu()
				_loaded_n += 1
			if _phase_frame == 240:
				_loaded_ms /= _loaded_n
				var lp: Gov.Loop = g.get("loop")
				_scale_loaded = lp.scale
				print("governed: %.2f ms GPU at x%.3f (target %.2f)" % [_loaded_ms, lp.scale, _target])
				check(lp.scale < 0.97, "over the target: the scale came down (x%.3f)" % lp.scale)
				check(_loaded_ms <= _target * 1.08 or lp.scale <= lp.floor_rel + 0.001, "... and the measured GPU time is at the target (%.2f of %.2f ms) or the scale at its floor" % [_loaded_ms, _target])
				check(_loaded_ms < _base_ms * 0.92, "... the region does cut the GPU time (%.2f -> %.2f ms)" % [_base_ms, _loaded_ms])
				check(float(ProjectSettings.get_setting(Gov.DESKTOP_REGION, 0.0)) > 0.0, "the desktop stand-in carries the scale")
				check(Gov.row().split(",").size() == Gov.COLUMNS.split(",").size() and Gov.perf_suffix().begins_with(" gov=x"), "perf log columns and the [perf] suffix while on")
				for q in _quads:
					q.visible = false
				_next()
		5:   # the load is gone: slow up
			if _phase_frame == 60 * 6:
				var lp: Gov.Loop = (Gov.instance as Node).get("loop")
				print("relieved: x%.3f after %d frames" % [lp.scale, _phase_frame])
				check(lp.scale > _scale_loaded + 0.03, "load gone: the scale climbs back (x%.3f -> x%.3f)" % [_scale_loaded, lp.scale])
				Gov.apply(PackedStringArray(["--world=quest"]), 0)
				check(Gov.instance == null and float(ProjectSettings.get_setting(Gov.DESKTOP_REGION, 0.0)) == 0.0, "governor off: the full buffer again")
				_next()
		6:
			if _phase_frame == 5:
				print("render region tests: %d failed" % fails)
				quit(1 if fails > 0 else 0)
				return true
	return false

func _next() -> void:
	_phase += 1
	_phase_frame = 0
