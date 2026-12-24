extends SceneTree
## Does a mesh on a render layer the camera does not draw still cast its directional (and omni) shadow?
## (first-person head, 10-28 (2): the head hidden from the player's camera by layer, its shadow kept.)
## Run (not headless): Godot --path . --position -30000,-30000 --script res://scripts/tests/probe_layer_shadow.gd
## Writes user://probe_layer_shadow.png and prints the ground brightness under the box.

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var root3 := Node3D.new()
	get_root().add_child(root3)
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.2, 0.3, 0.5)
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.1, 0.1, 0.1)
	root3.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.shadow_enabled = true
	sun.rotation_degrees = Vector3(-60, 30, 0)
	root3.add_child(sun)
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(20, 20)
	ground.mesh = pm
	root3.add_child(ground)
	var box := MeshInstance3D.new()
	box.mesh = BoxMesh.new()
	box.position = Vector3(0, 1.5, 0)
	box.layers = 1 << 14
	if OS.has_environment("QC_CTRL"):   # control: a shadows-only box on the camera's layers
		box.layers = 1
		box.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	root3.add_child(box)
	var cam := Camera3D.new()
	root3.add_child(cam)
	cam.look_at_from_position(Vector3(0, 8, 8), Vector3.ZERO)
	cam.cull_mask = 0xFFFFF & ~(1 << 14)
	cam.make_current()
	for i in 10:
		await process_frame
	await RenderingServer.frame_post_draw
	var img := get_root().get_texture().get_image()
	img.save_png("user://probe_layer_shadow.png")
	# the shadow falls away from the sun: sample a row of the ground and report the darkest vs. the median
	print("[probe_layer_shadow] centre %s, corner %s" % [img.get_pixel(img.get_width() / 2, img.get_height() / 2), img.get_pixel(10, img.get_height() - 10)])
	var lo := 1.0
	var hi := 0.0
	for x in range(0, img.get_width(), 8):
		for y in range(img.get_height() / 2, img.get_height(), 8):
			var l := img.get_pixel(x, y).get_luminance()
			lo = minf(lo, l)
			hi = maxf(hi, l)
	print("[probe_layer_shadow] ground luminance min %.3f max %.3f (a shadow: min well below max) -> %s" % [lo, hi, ProjectSettings.globalize_path("user://probe_layer_shadow.png")])
	quit(0)
