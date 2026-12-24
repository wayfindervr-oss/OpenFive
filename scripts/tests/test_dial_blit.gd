extends SceneTree
## Headset bugs 11-10 (1): the live dials' mipmapped copy must be replaced by each render, not blended over the
## last one (the needle trail). Two parts:
##  - synthetic: a transparent SubViewport with one opaque square that moves across; after each render the copy is
##    blitted with VehicleDials.replace_material() (and, for the before case, the engine default). The square's
##    first spot must be transparent again in the replace copy (and is still drawn with the default: the bug).
##  - dashboard (skips without the exported dashboard movie): a live set's needles swept 0 -> max -> 0, the final
##    copy against a fresh set drawn at rest: no texel may differ by more than a little (no trail).
## Needs a GPU (a DrawableTexture2D has no headless backend): run windowed, parked off-screen:
##   Godot --path . --position -30000,-30000 --resolution 640x360 --script res://scripts/tests/test_dial_blit.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _synthetic(replace: bool) -> Image:
	var vp := SubViewport.new()
	vp.size = Vector2i(64, 64)
	vp.transparent_bg = true
	vp.disable_3d = true
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)
	var sq := ColorRect.new()
	sq.color = Color(1, 0.8, 0, 1)
	sq.size = Vector2(8, 8)
	vp.add_child(sq)
	var tex := DrawableTexture2D.new()
	tex.setup(64, 64, DrawableTexture2D.DRAWABLE_FORMAT_RGBA8, Color(0, 0, 0, 0), true)
	for x in [0, 16, 32, 48]:
		sq.position = Vector2(x, 28)
		await _frames(2)
		if replace:
			tex.blit_rect(Rect2i(0, 0, 64, 64), vp.get_texture(), Color(1, 1, 1, 1), 0, VehicleDials.replace_material())
		else:
			tex.blit_rect(Rect2i(0, 0, 64, 64), vp.get_texture())
		tex.generate_mipmaps()
	await _frames(2)
	var img := tex.get_image()
	vp.queue_free()
	return img

func _dash_type() -> String:
	var idx := FileAccess.open("res://gamedata/vehicles/index.json", FileAccess.READ)
	if idx == null or not GfxLibrary.has_movie("dashboard"):
		return ""
	var models: Variant = JSON.parse_string(idx.get_as_text())
	for m in (["tailgater", "infernus", "sultan"] + Array(models.keys() if models is Dictionary else models)):
		var path := "res://gamedata/vehicles/%s/vehicle.json" % m
		if not FileAccess.file_exists(path):
			continue
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		var t := VehicleDials.dash_type_of(d) if d is Dictionary else ""
		if not t.is_empty() and not VehicleDials.is_aircraft_type(t):
			return t
	return ""

func _live_set(t: String) -> VehicleDials:
	var dl := VehicleDials.new()
	root.add_child(dl)
	dl._setup(t, Vector2i(512, 256), true)
	return dl

func _settle(dl: VehicleDials) -> void:
	await _frames(12)

func _diff(a: Image, b: Image) -> Array:
	# [texels differing by > 0.25 in any channel, max difference]
	var n := 0
	var mx := 0.0
	for y in range(0, a.get_height(), 2):
		for x in range(0, a.get_width(), 2):
			var ca := a.get_pixel(x, y)
			var cb := b.get_pixel(x, y)
			var d: float = max(max(abs(ca.r - cb.r), abs(ca.g - cb.g)), max(abs(ca.b - cb.b), abs(ca.a - cb.a)))
			mx = max(mx, d)
			if d > 0.25:
				n += 1
	return [n, mx]

func _init() -> void:
	await process_frame
	if RenderingServer.get_rendering_device() == null:
		print("skip  (no rendering device: run windowed)")
		quit(0)
		return
	var rep := await _synthetic(true)
	var mix := await _synthetic(false)
	check(rep.get_pixel(4, 32).a < 0.05, "replace blit: the square's first spot is clear again (a=%.2f)" % rep.get_pixel(4, 32).a)
	check(rep.get_pixel(52, 32).a > 0.95, "replace blit: the square's last spot is drawn")
	print("info  default blend_mix blit: first spot a=%.2f (the bug when > 0)" % mix.get_pixel(4, 32).a)
	# (5) the mip levels: written by per-level blits, no memory growth per copy; the engine's generate_mipmaps leaks
	var vp := SubViewport.new()
	vp.size = Vector2i(1024, 1024)
	vp.transparent_bg = true
	vp.disable_3d = true
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	var sq := ColorRect.new()
	sq.color = Color(1, 1, 1, 1)
	sq.size = Vector2(512, 1024)
	vp.add_child(sq)
	root.add_child(vp)
	var tex := DrawableTexture2D.new()
	tex.setup(1024, 1024, DrawableTexture2D.DRAWABLE_FORMAT_RGBA8, Color(0, 0, 0, 0), true)
	await _frames(3)
	var full := Rect2i(0, 0, 1024, 1024)
	var mats := VehicleDials.level_materials(VehicleDials.mip_levels(vp.size))
	check(mats.size() == 11, "1024 px: 11 mip levels (%d)" % mats.size())
	var grow := {}
	for mode in ["levels", "generate_mipmaps"]:
		for warm in 2:
			var m0 := OS.get_static_memory_usage()
			for i in 200:
				if mode == "levels":
					for lv in mats.size():
						tex.blit_rect(full, vp.get_texture(), Color(1, 1, 1, 1), lv, mats[lv])
				else:
					tex.blit_rect(full, vp.get_texture(), Color(1, 1, 1, 1), 0, VehicleDials.replace_material())
					tex.generate_mipmaps()
				if i % 20 == 0:
					await process_frame
			await _frames(3)
			grow[mode] = float(OS.get_static_memory_usage() - m0) / 200.0
		print("info  %s: static memory +%.0f bytes a copy" % [mode, grow[mode]])
	check(grow["levels"] < 256.0, "per-level blits: no growth per copy (%.0f B)" % grow["levels"])
	print("info  engine generate_mipmaps grows %.1f KB a copy (the 11-09 drive's leak)" % (grow["generate_mipmaps"] / 1024.0))
	# the levels' content: the left half white, the right transparent: every level's left quarter opaque, right clear
	# (written again by the level blits: the loop above ended with the engine's own mips)
	for lv in mats.size():
		tex.blit_rect(full, vp.get_texture(), Color(1, 1, 1, 1), lv, mats[lv])
	await _frames(3)
	var img := tex.get_image()
	var ok := true
	for lv in range(0, 9):
		var off := img.get_mipmap_offset(lv)
		var w := maxi(1, 1024 >> lv)
		var l := img.get_data().slice(off, off + 4 * w)   # row 0 of the level
		var a_left := l[4 * (w / 4) + 3]
		var a_right := l[4 * (3 * w / 4) + 3]
		if a_left < 250 or a_right > 5:
			ok = false
			print("info  level %d: alpha left %d right %d" % [lv, a_left, a_right])
	check(ok, "mip levels 0-8 filtered from the render (left opaque, right clear)")
	vp.queue_free()
	var t := _dash_type()
	if t.is_empty():
		print("skip  dashboard sweep (vehicles or dashboard movie not exported)")
	else:
		var rest := _live_set(t)
		rest.update_car(0.0, 0.0, 0.5, 0.5, 1)
		await _settle(rest)
		var swept := _live_set(t)
		swept.update_car(0.0, 0.0, 0.5, 0.5, 1)
		await _settle(swept)
		for i in 21:
			var f := float(i) / 20.0
			swept.update_car(f, f * 160.0, 0.5, 0.5, 1)
			await _frames(3)
		for i in 21:
			var f := 1.0 - float(i) / 20.0
			swept.update_car(f, f * 160.0, 0.5, 0.5, 1)
			await _frames(3)
		swept.update_car(0.0, 0.0, 0.5, 0.5, 1)
		await _settle(swept)
		var a := rest.texture().get_image()
		var b := swept.texture().get_image()
		var d := _diff(a, b)
		var dir := ProjectSettings.globalize_path("res://captures/dial_blit")
		DirAccess.make_dir_recursive_absolute(dir)
		a.save_png(dir + "/rest%s.png" % ("_old" if VehicleDials.old_blit_mix() else ""))
		b.save_png(dir + "/swept%s.png" % ("_old" if VehicleDials.old_blit_mix() else ""))
		print("info  %s sweep 0->max->0: %d texels differ from at rest (max %.2f), blits %d" % [t, d[0], d[1], swept._blits])
		if VehicleDials.old_blit_mix():
			print("info  QC_OLD_DIAL_BLIT_MIX=1: the trail is expected")
		else:
			check(swept._blits > 20, "the live set was copied on each change")
			check(d[0] < 40, "no needle trail after 0 -> max -> 0 (%d texels differ)" % d[0])
	print("dial blit: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
