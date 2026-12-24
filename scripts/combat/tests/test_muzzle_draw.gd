extends SceneTree
## The muzzle flash and impact effects still draw with the ptfx stamp guard (ptfx_shader.gd: particles a
## process pass has not written are not drawn). An empty scene on black, the pistol's first-person flash and
## a concrete impact started 1.5 m in front of the camera; pass when lit pixels appear within 6 frames.
## Needs a GPU window (not --headless) and the exported ptfx (gamedata/ptfx); skips without them.
##   Godot --path . --position -30000,-30000 --resolution 640x360 --script res://scripts/combat/tests/test_muzzle_draw.gd

var _cam: Camera3D
var _frame := 0
var _lit := []

func _init() -> void:
	if DisplayServer.get_name() == "headless" or not PtfxLibrary.exists():
		print("[test_muzzle_draw] SKIP (headless or no ptfx data)")
		quit(0)
		return
	var root := Node3D.new()
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color.BLACK
	root.add_child(env)
	_cam = Camera3D.new()
	root.add_child(_cam)
	get_root().add_child.call_deferred(root)
	process_frame.connect(_tick)

func _tick() -> void:
	_frame += 1
	if _frame == 3:
		var m := PtfxManager.of(_cam)
		var at := Transform3D(Basis(Vector3.RIGHT, -PI * 0.5), Vector3(0, 0, -1.5))  # +Y towards -Z
		var only := OS.get_environment("QC_TEST_FX")  # diagnostics: one of the two effects
		var h1 := m.start("core", "muz_pistol_fp", at) if only != "impact" else 0
		var h2 := m.start("core", "bul_concrete", Transform3D(Basis(), Vector3(0.3, -0.3, -2.0))) if only != "flash" else 0
		print("[test_muzzle_draw] handles %d %d" % [h1, h2])
	elif _frame > 3:
		await RenderingServer.frame_post_draw
		var img := get_root().get_texture().get_image()
		if OS.get_environment("QC_TEST_SAVE") != "":  # diagnostics: keep each frame
			img.save_png(OS.get_environment("QC_TEST_SAVE").path_join("f%02d.png" % _frame))
		var n := 0
		for y in range(0, img.get_height(), 4):
			for x in range(0, img.get_width(), 4):
				if img.get_pixel(x, y).get_luminance() > 0.05:
					n += 1
		_lit.append(n)
		if _lit.size() >= 6:
			var ok := false
			for v in _lit:
				ok = ok or int(v) > 0
			print("[test_muzzle_draw] %s lit samples per frame %s" % ["PASS" if ok else "FAIL", _lit])
			quit(0 if ok else 1)
