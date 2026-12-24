extends SceneTree
## Engine FPS round (11-06) (FORMATS "Engine FPS round (11-06)"): engine patch 0010 (qc10), hybrid mono far field.
## A stereo (multiview) city-like scene through Godot's own "Native mobile" XR interface: tiled textured ground to
## 1.2 km, buildings with window stripes 15-900 m out, cutout trees, a far alpha-blended block against the sky,
## sun shadows (two splits, 100 m), depth fog, a procedural sky, and unshaded marker poles at known distances.
## Each eye of each frame is read back from the render target's array layers. Rendered with QC_MONO_FAR unset (the
## stock path) and set (instances wholly past the split drawn once, mono, and reprojected into both eyes).
## Reports, per eye: pixels that differ (> 2 / > 8 levels) against the stock frame, the stock frame's own noise, and
## each pole's stereo disparity (left - right centroid, px) stock against mono. Checks: stock == stock exactly; off
## after on == stock exactly (the switch restores the stock path); poles' disparity error under 0.25 px.
## Needs a real renderer (not --headless) and a multiview-capable GPU; run with the qc10 editor:
##   Godot --path . --position -30000,-30000 --resolution 1280x720 --rendering-method mobile
##     --script res://scripts/tests/test_mono_far_1106.gd
## QC_SAVE_MONO_TEST=<dir> saves the frames (left | right) and x8 difference images there. QC_MONO_TEST_SPLITS
## (default "50") lists the splits to try.

var fails := 0
var xr: XRInterface
var vp: SubViewport
var tex_ground: ImageTexture
var tex_wall: ImageTexture
var tex_leaf: ImageTexture

const POLES := [30.0, 60.0, 120.0, 250.0, 500.0]

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _noise_image(w: int, h: int, kind: int) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var rng := RandomNumberGenerator.new()
	rng.seed = 1106 + kind
	for y in h:
		for x in w:
			var n := rng.randf()
			var c: Color
			match kind:
				0:   # ground: asphalt grain, lane-ish stripes, a checker of slabs
					var slab := 0.08 if ((x >> 5) + (y >> 5)) % 2 == 0 else 0.0
					var stripe := 0.5 if (x % 64) < 3 else 0.0
					var g := 0.28 + slab + 0.12 * n + stripe
					c = Color(g, g * 0.97, g * 0.93)
				1:   # wall: window grid, sharp edges
					var win := (x % 16) >= 4 and (x % 16) < 12 and (y % 16) >= 5 and (y % 16) < 13
					c = Color(0.15, 0.2, 0.28) if win else Color(0.62 + 0.08 * n, 0.55 + 0.06 * n, 0.45)
				_:   # leaves: alpha-scissored blobs
					var dx := float(x % 16) - 7.5
					var dy := float(y % 16) - 7.5
					var a := 1.0 if dx * dx + dy * dy < 40.0 + 20.0 * n else 0.0
					c = Color(0.18 + 0.1 * n, 0.35 + 0.15 * n, 0.12, a)
			img.set_pixel(x, y, c)
	img.generate_mipmaps()
	return img

func _mat_tex(t: Texture2D, uv_scale: Vector3, cutout := false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_texture = t
	m.uv1_scale = uv_scale
	m.uv1_triplanar = true
	m.roughness = 0.8
	if cutout:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		m.alpha_scissor_threshold = 0.5
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		m.uv1_triplanar = false
	return m

func _build_world() -> void:
	vp = SubViewport.new()
	vp.use_xr = true
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.own_world_3d = true
	# (GPU round 2, 11-10: QC_MONO_TEST_MSAA=2 / 4, the headset's eye buffers are MSAA 2x)
	vp.msaa_3d = {"2": Viewport.MSAA_2X, "4": Viewport.MSAA_4X}.get(OS.get_environment("QC_MONO_TEST_MSAA"), Viewport.MSAA_DISABLED)
	var we := WorldEnvironment.new()
	var env := Environment.new()
	# (BG_SKY with a ProceduralSkyMaterial leaves the sky pixels undrawn in a MobileVR multiview SubViewport on this
	# PC, stock engine too: stale pixels. The clear colour with fog still draws Godot's fog-only sky pass.)
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.45, 0.6, 0.85)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.35, 0.37, 0.42)
	# (the sky's radiance converges over frames: no reflections from it, so two frames of a still scene match)
	env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	# (no fog: Godot's fog-only sky pass also left stale sky pixels in some runs here, stock engine included; the
	# clear colour is then written by the pass's own clear. Fog is per fragment from the same view-space position in
	# both passes, as the shaders compute it from the scene UBO's main view.)
	env.fog_enabled = false
	we.environment = env
	vp.add_child(we)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-38, 35, 0)
	sun.shadow_enabled = true
	sun.light_energy = 1.6
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	sun.directional_shadow_max_distance = 100.0
	sun.directional_shadow_split_1 = 0.4
	vp.add_child(sun)

	var m_ground := _mat_tex(tex_ground, Vector3(0.05, 0.05, 0.05))
	var m_wall := _mat_tex(tex_wall, Vector3(0.12, 0.12, 0.12))
	var m_leaf := _mat_tex(tex_leaf, Vector3(3, 3, 1), true)
	var m_glass := StandardMaterial3D.new()
	m_glass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m_glass.albedo_color = Color(0.3, 0.5, 0.9, 0.5)
	# ground: 40 m tiles (each its own instance, so the far ones go mono and the near ones stay)
	var tile := PlaneMesh.new()
	tile.size = Vector2(40, 40)
	tile.subdivide_width = 4
	tile.subdivide_depth = 4
	for iz in range(-30, 2):
		for ix in range(-8, 9):
			var g := MeshInstance3D.new()
			g.mesh = tile
			g.material_override = m_ground
			g.position = Vector3(ix * 40.0, 0.0, iz * 40.0)
			vp.add_child(g)
	# buildings, kept clear of the poles' bearings
	var rng := RandomNumberGenerator.new()
	rng.seed = 61106
	var box := BoxMesh.new()
	var n := 0
	while n < 90:
		var d := 20.0 * pow(45.0, rng.randf())   # 20 .. 900 m, log spread; the near ones only off to the sides
		var bearing := rng.randf_range(-55.0, 55.0)
		var clear := absf(bearing) > 3.0 and (d > 70.0 or absf(bearing) > 35.0)
		for i in POLES.size():
			if absf(bearing - _pole_bearing(i)) < 7.0:
				clear = false
		if not clear:
			continue
		var w := rng.randf_range(4.0, 10.0) * (1.0 + d / 200.0)
		var h := rng.randf_range(4.0, 14.0) * (1.0 + d / 150.0)
		var b := MeshInstance3D.new()
		b.mesh = box
		b.material_override = m_wall
		b.scale = Vector3(w, h, w)
		var a := deg_to_rad(bearing)
		b.position = Vector3(sin(a) * d, h * 0.5, -cos(a) * d)
		b.rotation_degrees = Vector3(0, rng.randf_range(0, 90), 0)
		vp.add_child(b)
		n += 1
	# cutout trees (crossed quads) 25 .. 350 m
	var quad := QuadMesh.new()
	quad.size = Vector2(6, 8)
	for i in 60:
		var d := 25.0 * pow(14.0, rng.randf())
		var a := deg_to_rad(rng.randf_range(-50.0, 50.0))
		for k in 2:
			var t := MeshInstance3D.new()
			t.mesh = quad
			t.material_override = m_leaf
			t.position = Vector3(sin(a) * d, 4.0, -cos(a) * d)
			t.rotation_degrees = Vector3(0, 45.0 + 90.0 * k, 0)
			vp.add_child(t)
	# a far alpha-blended block against the sky (the mono pass's transparents over nothing)
	var gb := MeshInstance3D.new()
	gb.mesh = box
	gb.material_override = m_glass
	gb.scale = Vector3(30, 20, 30)
	gb.position = Vector3(-120, 95, -320)
	vp.add_child(gb)
	# the marker poles: white, unshaded, no fog, on a black board 1 m behind, tilted 3 degrees so that the rows sample
	# every sub-pixel phase of the edges (a slanted-edge target: the row-averaged centroid is sub-pixel accurate in a
	# hard-edged stock frame and in a resampled one alike)
	var white := StandardMaterial3D.new()
	white.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	white.disable_fog = true
	white.albedo_color = Color(1, 1, 1)
	var black := white.duplicate() as StandardMaterial3D
	black.albedo_color = Color(0, 0, 0)
	for i in POLES.size():
		var d: float = POLES[i]
		var a := deg_to_rad(_pole_bearing(i))
		var width := d * 0.004   # ~0.23 degrees wide at any distance
		var height := d * 0.45
		var pivot := Node3D.new()
		pivot.position = Vector3(sin(a) * d, 1.7 + d * 0.12, -cos(a) * d)
		pivot.rotation = Vector3(0, -a, 0)   # facing the camera
		vp.add_child(pivot)
		var p := MeshInstance3D.new()
		p.mesh = box
		p.material_override = white
		p.scale = Vector3(width, height, width)
		p.rotation_degrees = Vector3(0, 0, 3.0)
		pivot.add_child(p)
		var b := MeshInstance3D.new()
		b.mesh = box
		b.material_override = black
		b.scale = Vector3(width * 14.0, height * 1.1, 0.2)
		b.position = Vector3(0, 0, -1.0)
		pivot.add_child(b)
	var origin := XROrigin3D.new()
	origin.position = Vector3(0, 1.7, 0)
	vp.add_child(origin)
	var cam := XRCamera3D.new()
	cam.far = 4000.0
	cam.near = 0.05
	origin.add_child(cam)
	cam.current = true
	root.add_child(vp)

func _pole_bearing(i: int) -> float:
	return -36.0 + 18.0 * i

func _pole_color(i: int) -> Color:
	return [Color(1, 0, 1), Color(0, 1, 1), Color(1, 1, 0), Color(1, 0, 0), Color(0, 0, 1)][i]

## both eyes of the next rendered frame (after `frames` frames), from the render target's array layers
func _render(split: String, frames := 40) -> Array:
	if OS.get_environment("QC_MONO_TEST_SETTING") == "1" and ProjectSettings.has_setting("rendering/qc_mono_far_patch"):
		# (GPU round 2, 11-10: engine patch 0015's project setting, the GPU governor's way in; "" = off)
		ProjectSettings.set_setting("rendering/qc_mono_far_split", float(split) if not split.is_empty() else 0.0)
	else:
		OS.set_environment("QC_MONO_FAR", split)
	for f in frames:
		await process_frame
	await RenderingServer.frame_post_draw
	var rd := RenderingServer.get_rendering_device()
	var rd_tex := RenderingServer.texture_get_rd_texture(vp.get_texture().get_rid())
	var fmt := rd.texture_get_format(rd_tex)
	var eyes: Array = []
	for layer in 2:
		var data := rd.texture_get_data(rd_tex, layer)
		var img := Image.create_from_data(fmt.width, fmt.height, false, Image.FORMAT_RGBA8, data)
		eyes.append(img)
	return eyes

## pixels whose channels differ by more than `lv` levels
func _diff(a: Image, b: Image, lv: int) -> int:
	var da := a.get_data()
	var db := b.get_data()
	var n := 0
	var i := 0
	while i < da.size():
		if absi(da[i] - db[i]) > lv or absi(da[i + 1] - db[i + 1]) > lv or absi(da[i + 2] - db[i + 2]) > lv:
			n += 1
		i += 4
	return n

func _diff_image(a: Image, b: Image) -> Image:
	var o := Image.create(a.get_width(), a.get_height(), false, Image.FORMAT_RGBA8)
	for y in a.get_height():
		for x in a.get_width():
			var c1 := a.get_pixel(x, y)
			var c2 := b.get_pixel(x, y)
			var d := minf(1.0, (absf(c1.r - c2.r) + absf(c1.g - c2.g) + absf(c1.b - c2.b)) * 8.0)
			o.set_pixel(x, y, Color(d, d, d, 1.0))
	return o

## per row, the centroids (px) of every bright run (<= 14 px) bounded by dark pixels: the white poles on their black
## boards. Each centroid is taken over the run +- 3 px, weighted by linear luminance (proportional to coverage).
func _runs(img: Image) -> Dictionary:
	var out := {}
	var w := img.get_width()
	for y in range(int(img.get_height() * 0.04), int(img.get_height() * 0.6)):
		var x := 3
		var list: Array = []
		while x < w - 3:
			var c := img.get_pixel(x, y)
			if minf(c.r, minf(c.g, c.b)) > 0.55:
				var x1 := x
				while x1 < w - 3 and minf(img.get_pixel(x1, y).r, minf(img.get_pixel(x1, y).g, img.get_pixel(x1, y).b)) > 0.04:
					x1 += 1
				var x0 := x
				while x0 > 3 and minf(img.get_pixel(x0 - 1, y).r, minf(img.get_pixel(x0 - 1, y).g, img.get_pixel(x0 - 1, y).b)) > 0.04:
					x0 -= 1
				var dark_l := maxf(img.get_pixel(x0 - 1, y).r, img.get_pixel(x0 - 2, y).r) < 0.06
				var dark_r := maxf(img.get_pixel(x1, y).r, img.get_pixel(mini(x1 + 1, w - 1), y).r) < 0.06
				if x1 - x0 <= 14 and dark_l and dark_r:
					var sw := 0.0
					var sx := 0.0
					for xx in range(x0 - 3, x1 + 3):
						var lin := img.get_pixel(xx, y).srgb_to_linear().r
						sw += lin
						sx += lin * (xx + 0.5)
					if sw > 0.0:
						list.append(sx / sw)
				x = x1 + 1
			else:
				x += 1
		if not list.is_empty():
			out[y] = list
	return out

## each pole's expected pixel x in an eye (labels the runs; the measurement itself is the stock / mono comparison)
func _expected_x(eye: int, i: int, size: Vector2i) -> float:
	var d: float = POLES[i]
	var a := deg_to_rad(_pole_bearing(i))
	var p := Vector3(sin(a) * d, 1.7 + d * 0.12, -cos(a) * d)
	var origin := Transform3D(Basis(), Vector3(0, 1.7, 0))
	var view := xr.get_transform_for_view(eye, origin)
	var proj := xr.get_projection_for_view(eye, float(size.x) / size.y, 0.05, 4000.0)
	var c: Vector4 = proj * _v4(view.affine_inverse() * p)
	return (c.x / c.w * 0.5 + 0.5) * size.x

func _v4(v: Vector3) -> Vector4:
	return Vector4(v.x, v.y, v.z, 1.0)

## per pole: the mean shift (px) of its centroid, `b` against `a`, over the rows both show it; NAN if not seen
func _pole_shift(a: Image, b: Image, eye: int) -> Array:
	var ra := _runs(a)
	var rb := _runs(b)
	var sums: Array = []
	var counts: Array = []
	for i in POLES.size():
		sums.append(0.0)
		counts.append(0)
	var size := a.get_size()
	var ex: Array = []
	for i in POLES.size():
		ex.append(_expected_x(eye, i, size))
	for y in ra:
		if not rb.has(y):
			continue
		for xa in ra[y]:
			var best := -1
			for i in POLES.size():
				if absf(float(xa) - float(ex[i])) < 30.0 and (best < 0 or absf(float(xa) - float(ex[i])) < absf(float(xa) - float(ex[best]))):
					best = i
			if best < 0:
				continue
			for xb in rb[y]:
				if absf(float(xb) - float(xa)) < 4.0:
					sums[best] = float(sums[best]) + (float(xb) - float(xa))
					counts[best] = int(counts[best]) + 1
	var out: Array = []
	for i in POLES.size():
		out.append(float(sums[i]) / int(counts[i]) if int(counts[i]) >= 10 else NAN)
	return out

func _side_by_side(l: Image, r: Image) -> Image:
	var o := Image.create(l.get_width() * 2, l.get_height(), false, Image.FORMAT_RGBA8)
	o.blit_rect(l, Rect2i(Vector2i.ZERO, l.get_size()), Vector2i.ZERO)
	o.blit_rect(r, Rect2i(Vector2i.ZERO, r.get_size()), Vector2i(l.get_width(), 0))
	return o

func _run() -> void:
	if RenderingServer.get_rendering_device() == null:
		print("SKIP: needs the RenderingDevice (run without --headless)")
		quit(0)
		return
	xr = XRServer.find_interface("Native mobile")
	if xr == null:
		print("SKIP: no Native mobile XR interface")
		quit(0)
		return
	xr.set("iod", 6.3)
	xr.set("oversample", 1.5)
	xr.set("k1", 0.0)
	xr.set("k2", 0.0)
	if not xr.initialize():
		print("SKIP: the Native mobile XR interface did not initialise")
		quit(0)
		return
	XRServer.primary_interface = xr
	OS.set_environment("QC_MONO_STATS", "40")
	tex_ground = ImageTexture.create_from_image(_noise_image(256, 256, 0))
	tex_wall = ImageTexture.create_from_image(_noise_image(128, 128, 1))
	tex_leaf = ImageTexture.create_from_image(_noise_image(64, 64, 2))
	_build_world()
	var save_dir := OS.get_environment("QC_SAVE_MONO_TEST")
	var splits := OS.get_environment("QC_MONO_TEST_SPLITS")
	if splits == "":
		splits = "50"
	await _render("", 60)   # warm-up (pipelines)
	var stock: Array = await _render("")
	var stock2: Array = await _render("")
	var s0: Image = stock[0]
	print("  eye render target %dx%d" % [s0.get_width(), s0.get_height()])
	var px: int = s0.get_width() * s0.get_height()
	var noise := [_diff(stock[0], stock2[0], 0), _diff(stock[1], stock2[1], 0)]
	print("  stock vs stock: %d / %d pixels differ (left / right)" % noise)
	check(int(noise[0]) == 0 and int(noise[1]) == 0, "two stock frames identical (the test's own noise)")
	if save_dir != "" and int(noise[0]) + int(noise[1]) > 0:
		_side_by_side(_diff_image(stock[0], stock2[0]), _diff_image(stock[1], stock2[1])).save_png(save_dir.path_join("mono_stock_noise_diff8.png"))
	# the measurement's own noise: stock against stock (0 by construction when the frames match)
	for sp in splits.split(","):
		var mono: Array = await _render(sp)
		var mono2: Array = await _render(sp)
		for e in 2:
			var d2 := _diff(stock[e], mono[e], 2)
			var d8 := _diff(stock[e], mono[e], 8)
			print("  split %s m, %s eye: %.3f %% of pixels differ at all, %.3f %% > 2 levels, %.3f %% > 8 (mono vs mono: %d px at all)" % [
				sp, "left" if e == 0 else "right", 100.0 * _diff(stock[e], mono[e], 0) / px, 100.0 * d2 / px, 100.0 * d8 / px, _diff(mono[e], mono2[e], 0)])
		var worst := 0.0
		var seen := 0
		var sl := _pole_shift(stock[0], mono[0], 0)
		var sr := _pole_shift(stock[1], mono[1], 1)
		for i in POLES.size():
			var err: float = float(sl[i]) - float(sr[i])   # the stereo disparity error (left shift - right shift)
			print("  split %s m, pole at %.0f m: position shift mono - stock: left %.3f px, right %.3f px; disparity error %.3f px%s" % [
				sp, POLES[i], sl[i], sr[i], err, " (drawn mono)" if POLES[i] >= float(sp) + 1.0 else " (near: stereo)"])
			if not is_nan(err):
				worst = maxf(worst, maxf(absf(err), maxf(absf(float(sl[i])), absf(float(sr[i])))))
				seen += 1
		check(seen >= 3, "split %s m: at least 3 poles measured (%d)" % [sp, seen])
		check(worst < 0.25, "split %s m: every pole's position and disparity within 0.25 px of stock (worst %.3f px)" % [sp, worst])
		if save_dir != "":
			_side_by_side(stock[0], stock[1]).save_png(save_dir.path_join("mono_stock.png"))
			_side_by_side(mono[0], mono[1]).save_png(save_dir.path_join("mono_split%s.png" % sp))
			_side_by_side(_diff_image(stock[0], mono[0]), _diff_image(stock[1], mono[1])).save_png(save_dir.path_join("mono_split%s_diff8.png" % sp))
	var back: Array = await _render("")
	var b0 := _diff(stock[0], back[0], 0) + _diff(stock[1], back[1], 0)
	check(b0 == 0, "switch off again: identical to the stock frames (%d px differ)" % b0)
	xr.uninitialize()
	print("test_mono_far_1106: %d fail(s)" % fails)
	quit(1 if fails > 0 else 0)
