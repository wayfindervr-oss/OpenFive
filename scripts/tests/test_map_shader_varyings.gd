extends SceneTree
## Compiles every map shader variant the presets use and draws it for a few frames,
## so the renderer's own limits apply (the Mobile renderer allows 28 varyings: pack
## v11's quest_opaque / blend went to 29 on the Quest). Run with the Mobile renderer:
##   Godot --path . --rendering-method mobile --position -30000,-30000 --script res://scripts/tests/test_map_shader_varyings.gd
## and check the output for "SHADER ERROR" (the script prints the variants it drew).

const SHADERS := ["quest_opaque", "quest_cutout", "quest_blend", "quest_terrain", "quest_grass",
	"quest_water", "quest_water_fountain", "quest_shadow_proxy", "quest_procplant_merged", "quest_procobj_merged", "quest_fur_shells"]

var _frames := 0

func _variant(code: String, fades: bool, vlit: bool, nmaps: bool) -> String:
	if not fades:
		code = code.replace("#define GTA_FADES_ON\n", "")
	if vlit:
		code = code.replace("render_mode ", "render_mode vertex_lighting, ").replace(
			"const bool GTA_VERTEX_LIT = false;", "const bool GTA_VERTEX_LIT = true;").replace(
			"const bool GTA_CUT_VSUN = false;", "const bool GTA_CUT_VSUN = true;")   # perf round 3 (quest_world)
	if not nmaps:
		code = code.replace("const bool GTA_NORMAL_MAPS = true;", "const bool GTA_NORMAL_MAPS = false;")
	return code

## White hills round (10-26): the desktop GPU allows 32 varyings, the Quest 28 (Godot counts 15 of its own plus one
## per user varying), so a shader over the Quest's limit compiled here and failed only on the headset (quest_terrain
## at 14 user varyings on low: every terrain surface drawn in Godot's default white). QC_VARYING_PAD (default 4 =
## 32 - 28) unused varyings are added to every shader drawn here, so this desktop enforces the Quest's limit:
## "SHADER ERROR: Too many varyings" here = white on the headset. QC_VARYING_PAD=0: the shaders as they are.
var _pad_n := int(OS.get_environment("QC_VARYING_PAD")) if OS.has_environment("QC_VARYING_PAD") else 4

func _pad(code: String) -> String:
	var i := code.find("\n", code.find("shader_type"))
	if _pad_n <= 0 or i < 0:
		return code
	var pads := ""
	for k in _pad_n:
		pads += "varying float qc_quest_pad%d;\n" % k
	return code.substr(0, i + 1) + pads + code.substr(i + 1)

func _init() -> void:
	var root3d := Node3D.new()
	get_root().add_child(root3d)
	var cam := Camera3D.new()
	cam.position = Vector3(0, 0, 4)
	root3d.add_child(cam)
	var light := DirectionalLight3D.new()
	light.shadow_enabled = true
	root3d.add_child(light)
	# every global the shaders declare (without them the material is never compiled)
	var types := {"float": RenderingServer.GLOBAL_VAR_TYPE_FLOAT, "vec2": RenderingServer.GLOBAL_VAR_TYPE_VEC2,
		"vec3": RenderingServer.GLOBAL_VAR_TYPE_VEC3, "vec4": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
		"sampler2D": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, "int": RenderingServer.GLOBAL_VAR_TYPE_INT}
	var vals := {"float": 0.5, "vec2": Vector2(0.5, 0.5), "vec3": Vector3(0.5, 0.5, 0.5), "vec4": Vector4(0.5, 0.5, 0.5, 0.5), "int": 0}
	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.5, 0.5, 0.5, 1.0))
	vals["sampler2D"] = ImageTexture.create_from_image(img)
	var re := RegEx.create_from_string("global uniform (\\w+) (\\w+)")
	var seen := {}
	for n in SHADERS:
		var code: String = (load("res://scripts/world/shaders/%s.gdshader" % n) as Shader).code
		for m in re.search_all(code):
			var t := m.get_string(1)
			var g := m.get_string(2)
			if not seen.has(g) and types.has(t):
				seen[g] = true
				RenderingServer.global_shader_parameter_add(g, types[t], vals[t])
	print("[varyings] %d globals registered" % seen.size())
	var x := -6.0
	for n in SHADERS:
		var base: Shader = load(OS.get_environment("QC_SHADER_DIR").path_join(n + ".gdshader") if OS.has_environment("QC_SHADER_DIR") else "res://scripts/world/shaders/%s.gdshader" % n)
		for v in [[true, false, true], [false, false, true], [false, true, false], [true, true, false]]:
			var sh := Shader.new()
			sh.code = _pad(_variant(base.code, v[0], v[1], v[2]))
			var m := ShaderMaterial.new()
			m.shader = sh
			var mi := MeshInstance3D.new()
			var bm := BoxMesh.new()
			mi.mesh = bm
			mi.material_override = m
			mi.position = Vector3(x, 0, 0)
			x += 0.3
			root3d.add_child(mi)
			print("[varyings] drawing %s fades=%s vlit=%s normal_maps=%s" % [n, v[0], v[1], v[2]])
	# perf round 7: the far water without its depth read (streamer._nodepth_shader), the merged ped surfaces
	# (PedMaterials.merged_shader, every warmed variant, with and without the GTA ambient), the SGSR port
	var extra: Array[Shader] = []
	var nd := preload("res://scripts/world/streamer.gd")._nodepth_shader(load("res://scripts/world/shaders/quest_water.gdshader"))
	if nd == null:
		print("SHADER ERROR: quest_water has no depth-free variant")
	else:
		extra.append(nd)
	for amb in [false, true]:
		PedMaterials.use_gta_ambient = amb
		if amb:
			PedMaterials.prepare_globals()
		for v in PedMaterials.WARM_MERGED + [["cutout", true, true, 2], ["blend", false, true, 3], ["hair", false, true, 4]]:
			extra.append(PedMaterials.merged_shader(v[0], v[1], v[2], v[3]))
		# characters round 12: every single-material ped variant (the light() of the ped terms, hair a2c), with
		# the first-person clip
		for mode in PedMaterials.WARM_MODES:
			for skin in [false, true]:
				for fp in [false, true]:
					extra.append(PedMaterials.shader_for(mode, skin, mode != "opaque", fp))
	PedMaterials.use_gta_ambient = false
	for sh0 in extra:
		var sh := Shader.new()
		sh.code = _pad(sh0.code)
		var m := ShaderMaterial.new()
		m.shader = sh
		var mi := MeshInstance3D.new()
		mi.mesh = BoxMesh.new()
		mi.material_override = m
		mi.position = Vector3(x, 0, 0)
		x += 0.3
		root3d.add_child(mi)
	print("[varyings] drawing %d perf round 7 shaders" % extra.size())
	var cr := ColorRect.new()
	cr.size = Vector2(64, 64)
	var cm := ShaderMaterial.new()
	cm.shader = load("res://scripts/core/shaders/sgsr1.gdshader")
	cm.set_shader_parameter("src", vals["sampler2D"])
	cr.material = cm
	get_root().add_child(cr)
	print("[varyings] renderer: ", ProjectSettings.get_setting("rendering/renderer/rendering_method"))

func _process(_d: float) -> bool:
	_frames += 1
	if _frames > 10:
		print("[varyings] done")
		quit()
	return false
