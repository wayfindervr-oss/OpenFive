extends SceneTree
## World physics round: the map shaders hide a knocked-over prop by its distance-fade pivot (gta_knock.gdshaderinc).
## Two quads (pixels x 51 and 77 of the 128 x 64 view) drawn with quest_opaque, each a "placement" whose vertices carry CUSTOM2 = its pivot minus the vertex and
## a fade code (as build_quest_pack writes the HD orphans); the camera looks at both. Knocking the left one's pivot
## (BreakableProps' list: gta_knock_tex + gta_knock_box) must remove it and leave the right one; an empty list draws
## both. Needs a renderer (not headless):
##   Godot --path . --rendering-method mobile --position -30000,-30000 --script res://scripts/tests/test_knock_shader.gd

var _frames := 0
var _step := 0
var _vp: SubViewport
var _left := Vector3(-1.2, 0, 0)
var _right := Vector3(1.2, 0, 0)
var _img: Image
var _tex: ImageTexture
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
		"sampler2DArray": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2DARRAY}
	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.5, 0.5, 0.5, 1.0))
	var t2 := ImageTexture.create_from_image(img)
	var layer := Image.create(4, 4, true, Image.FORMAT_RGBA8)
	layer.fill(Color(0.5, 0.5, 0.5, 1.0))
	var t2a := Texture2DArray.new()
	t2a.create_from_images([layer])
	var vals := {"float": 0.5, "vec2": Vector2(0.5, 0.5), "vec3": Vector3(0.5, 0.5, 0.5), "vec4": Vector4(0.5, 0.5, 0.5, 0.5),
		"int": 0x7FFFFFFF, "sampler2D": t2, "sampler2DArray": t2a}
	var code: String = (load("res://scripts/world/shaders/quest_opaque.gdshader") as Shader).code + "\n" + \
		FileAccess.get_file_as_string("res://scripts/world/shaders/gta_knock.gdshaderinc") + "\n" + \
		FileAccess.get_file_as_string("res://scripts/world/shaders/gta_uv_anim.gdshaderinc")
	var re := RegEx.create_from_string("global uniform (\\w+) (\\w+)")
	for m in re.search_all(code):
		var g := m.get_string(2)
		if g == "gta_knock_tex" or g == "gta_knock_box" or not types.has(m.get_string(1)):
			continue
		RenderingServer.global_shader_parameter_add(g, types[m.get_string(1)], vals[m.get_string(1)])
	_img = Image.create(32, 1, false, Image.FORMAT_RGBAF)
	_tex = ImageTexture.create_from_image(_img)
	RenderingServer.global_shader_parameter_add(&"gta_knock_tex", RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, _tex)
	RenderingServer.global_shader_parameter_add(&"gta_knock_box", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4.ZERO)
	_vp = SubViewport.new()
	_vp.size = Vector2i(128, 64)
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	get_root().add_child(_vp)
	var cam := Camera3D.new()
	cam.position = Vector3(0, 0, 4)
	_vp.add_child(cam)
	var light := DirectionalLight3D.new()
	_vp.add_child(light)
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0, 0, 0)
	env.environment = e
	_vp.add_child(env)
	# the material: quest_opaque on a one-layer white page
	var page := Image.create(8, 8, true, Image.FORMAT_RGBA8)
	page.fill(Color(1, 1, 1, 1))
	var arr := Texture2DArray.new()
	arr.create_from_images([page])
	var mat := ShaderMaterial.new()
	mat.shader = load("res://scripts/world/shaders/quest_opaque.gdshader")
	mat.set_shader_parameter("albedo_tex", arr)
	var mi := MeshInstance3D.new()
	mi.mesh = _quads()
	mi.material_override = mat
	_vp.add_child(mi)

## Two 1.6 m quads facing the camera, one per "placement"; CUSTOM2 = pivot - vertex, w = a fade code far away.
func _quads() -> ArrayMesh:
	var pos := PackedVector3Array()
	var nrm := PackedVector3Array()
	var uv := PackedVector2Array()
	var col := PackedColorArray()
	var c0 := PackedByteArray()
	var c1 := PackedFloat32Array()
	var c2 := PackedFloat32Array()
	var idx := PackedInt32Array()
	for piv in [_left, _right]:
		var b := pos.size()
		for q in [Vector2(-0.8, -0.8), Vector2(0.8, -0.8), Vector2(0.8, 0.8), Vector2(-0.8, 0.8)]:
			var v: Vector3 = piv + Vector3(q.x, q.y, 0)
			pos.append(v)
			nrm.append(Vector3(0, 0, 1))
			uv.append(Vector2(0.5, 0.5))
			col.append(Color(1, 1, 1, 1))
			c0.append_array(PackedByteArray([255, 128, 64, 254]))
			c1.append_array(PackedFloat32Array([0, 0, 0, 0]))
			var d: Vector3 = piv - v
			c2.append_array(PackedFloat32Array([d.x, d.y, d.z, 500.0]))
		idx.append_array(PackedInt32Array([b, b + 2, b + 1, b, b + 3, b + 2]))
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
	a[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	var fmt := (Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | \
		(Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT)
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {}, fmt)
	return m

func _lit(img: Image, x: int) -> bool:
	var c := img.get_pixel(x, 32)
	return c.r + c.g + c.b > 0.05

func _process(_d: float) -> bool:
	_frames += 1
	if _frames < 8:
		return false
	var img := _vp.get_texture().get_image()
	if OS.get_environment("QC_TEST_DBG") == "1":
		var mxc := Color(0, 0, 0)
		for x in range(0, 128, 8):
			for y in range(0, 64, 8):
				var c := img.get_pixel(x, y)
				if c.r + c.g + c.b > mxc.r + mxc.g + mxc.b:
					mxc = c
		print("     dbg step %d brightest %s at 32: %s at 96: %s" % [_step, mxc, img.get_pixel(51, 32), img.get_pixel(77, 32)])
	match _step:
		0:
			check(_lit(img, 51) and _lit(img, 77), "nothing knocked: both placements drawn")
			_img.set_pixel(0, 0, Color(_left.x, _left.y, _left.z, 1.0))
			_tex.update(_img)
			RenderingServer.global_shader_parameter_set(&"gta_knock_box", Vector4(_left.x, _left.y, _left.z, 0.5))
		1:
			check(not _lit(img, 51), "the knocked placement is gone from the merged mesh")
			check(_lit(img, 77), "the other placement of the same mesh stays")
			RenderingServer.global_shader_parameter_set(&"gta_knock_box", Vector4.ZERO)
		2:
			check(_lit(img, 51) and _lit(img, 77), "the list cleared: both drawn again")
			print("FAILS: %d" % fails)
			quit(1 if fails > 0 else 0)
	_step += 1
	_frames = 0
	return false
