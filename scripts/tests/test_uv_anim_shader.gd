extends SceneTree
## Headset round 11-02: the map shaders' UV animations (gta_uv_anim.gdshaderinc; QuestUvAnims fills gta_uv_anim). A quad
## drawn with quest_opaque on a page whose left half is red and right half green, every vertex at UV (0.25, 0.5) and
## carrying the UV-anim slot 0 (CUSTOM1.z = -64, as build_quest_pack writes it). With the placeholder (no table) the
## UV stays: red. QuestUvAnims with a one-slot table at offset u 0.5: green; the next frame of the clip (offset 0): red
## again. Needs a renderer (not headless):
##   Godot --path . --rendering-method mobile --position -30000,-30000 --script res://scripts/tests/test_uv_anim_shader.gd

const QuestUvAnims := preload("res://scripts/world/quest_uv_anims.gd")
const GtaEnv := preload("res://scripts/world/gta_environment.gd")

var _frames := 0
var _step := 0
var _vp: SubViewport
var _uva: Node
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	var types := {"float": RenderingServer.GLOBAL_VAR_TYPE_FLOAT, "vec2": RenderingServer.GLOBAL_VAR_TYPE_VEC2,
		"vec3": RenderingServer.GLOBAL_VAR_TYPE_VEC3, "vec4": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
		"sampler2D": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, "int": RenderingServer.GLOBAL_VAR_TYPE_INT,
		"sampler2DArray": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2DARRAY, "mat4": RenderingServer.GLOBAL_VAR_TYPE_MAT4}
	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.5, 0.5, 0.5, 1.0))
	var t2 := ImageTexture.create_from_image(img)
	var layer := Image.create(4, 4, true, Image.FORMAT_RGBA8)
	layer.fill(Color(0.5, 0.5, 0.5, 1.0))
	var t2a := Texture2DArray.new()
	t2a.create_from_images([layer])
	var black := ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGBA8))
	var vals := {"float": 0.5, "vec2": Vector2(0.5, 0.5), "vec3": Vector3(0.5, 0.5, 0.5), "vec4": Vector4(0.5, 0.5, 0.5, 0.5),
		"int": 0x7FFFFFFF, "sampler2D": t2, "sampler2DArray": t2a, "mat4": Projection()}
	var code := ""
	for sh in ["quest_opaque", "quest_cutout", "quest_blend"]:
		code += (load("res://scripts/world/shaders/%s.gdshader" % sh) as Shader).code + "\n"
	for inc in ["gta_knock", "gta_uv_anim", "gta_tshadow"]:
		code += "\n" + FileAccess.get_file_as_string("res://scripts/world/shaders/%s.gdshaderinc" % inc)
	var re := RegEx.create_from_string("global uniform (\\w+) (\\w+)")
	var seen := {}
	for m in re.search_all(code):
		var g := m.get_string(2)
		if seen.has(g) or not types.has(m.get_string(1)):
			continue
		seen[g] = true
		var v: Variant = vals[m.get_string(1)]
		if g == "gta_uv_anim" or g == "gta_knock_tex":
			v = black   # the game's placeholders (QuestEnvironment)
		elif g == "gta_knock_box":
			v = Vector4.ZERO
		RenderingServer.global_shader_parameter_add(g, types[m.get_string(1)], v)
		GtaEnv._globals_added[g] = v
	_vp = SubViewport.new()
	_vp.size = Vector2i(64, 64)
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	get_root().add_child(_vp)
	var cam := Camera3D.new()
	cam.position = Vector3(0, 0, 3)
	_vp.add_child(cam)
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0, 0, 0)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(1, 1, 1)
	env.environment = e
	_vp.add_child(env)
	_vp.add_child(DirectionalLight3D.new())
	# the page: left half red, right half green (no mips: the UV is constant, level 0 is read)
	var page := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	for x in 8:
		for y in 8:
			page.set_pixel(x, y, Color(1, 0, 0, 1) if x < 4 else Color(0, 1, 0, 1))
	var arr := Texture2DArray.new()
	arr.create_from_images([page])
	var mat := ShaderMaterial.new()
	mat.shader = load("res://scripts/world/shaders/quest_opaque.gdshader")
	mat.set_shader_parameter("albedo_tex", arr)
	var mi := MeshInstance3D.new()
	mi.mesh = _quad()
	mi.material_override = mat
	_vp.add_child(mi)
	# the cut-out and blend map shaders carry the same UV step: compiled here (behind the camera, not read)
	for sh in ["quest_cutout", "quest_blend"]:
		var m2 := ShaderMaterial.new()
		m2.shader = load("res://scripts/world/shaders/%s.gdshader" % sh)
		m2.set_shader_parameter("albedo_tex", arr)
		var q2 := MeshInstance3D.new()
		q2.mesh = _quad()
		q2.material_override = m2
		q2.position = Vector3(0, 0, 6)
		_vp.add_child(q2)

func _quad() -> ArrayMesh:
	var pos := PackedVector3Array()
	var nrm := PackedVector3Array()
	var uv := PackedVector2Array()
	var col := PackedColorArray()
	var c0 := PackedByteArray()
	var c1 := PackedFloat32Array()
	var c2 := PackedFloat32Array()
	for q in [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]:
		pos.append(Vector3(q.x, q.y, 0))
		nrm.append(Vector3(0, 0, 1))
		uv.append(Vector2(0.25, 0.5))
		col.append(Color(1, 1, 1, 1))
		c0.append_array(PackedByteArray([255, 128, 64, 254]))
		c1.append_array(PackedFloat32Array([0, 0, -64.0, 0]))   # layer 0, no emissive, UV-anim slot 0
		c2.append_array(PackedFloat32Array([0, 0, 0, 0]))
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = pos
	a[Mesh.ARRAY_NORMAL] = nrm
	a[Mesh.ARRAY_TEX_UV] = uv
	a[Mesh.ARRAY_TEX_UV2] = uv
	a[Mesh.ARRAY_COLOR] = col
	a[Mesh.ARRAY_CUSTOM0] = c0
	a[Mesh.ARRAY_CUSTOM1] = c1
	a[Mesh.ARRAY_CUSTOM2] = c2
	a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 2, 1, 0, 3, 2])
	var m := ArrayMesh.new()
	var fmt := (Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | \
		(Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT)
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {}, fmt)
	return m

func _process(_d: float) -> bool:
	_frames += 1
	if _frames < 8:
		return false
	var c := _vp.get_texture().get_image().get_pixel(32, 32)
	print("     step %d centre %s" % [_step, c])
	match _step:
		0:
			check(c.r > c.g + 0.03, "no table: the UV stays (the red half; the test light washes the colours)")
			_uva = QuestUvAnims.new()
			get_root().add_child(_uva)
			# one slot: 2 frames over 1 s, u offsets 0.5 then 0 (the clip's UV0.z), rows identity
			_uva.load_table({"slots": [{"clip": "t", "duration": 1.0, "frames": 3, "uv0": [1.0, 0.0], "uv1": [0.0, 1.0],
				"u": [0.5, 0.0, 0.5], "v": [1.0, 1.0, 1.0]}]})
			_uva.set_process(false)
		1:
			check(c.g > c.r + 0.03, "slot 0 at u + 0.5: the green half")
			_uva.step(0.6)   # frame 1: offset 0
		2:
			check(c.r > c.g + 0.03, "the clip next frame (u + 0): the red half again")
			print("FAILS: %d" % fails)
			quit(1 if fails > 0 else 0)
	_step += 1
	_frames = 0
	return false
