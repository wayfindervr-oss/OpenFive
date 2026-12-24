extends SceneTree
## Stability round 15: the warm list (scripts/world/pipeline_warm_list.gd). Synthetic meshes and shaders: a unit whose
## surface signatures the warm-up drew is not listed; one with a new (shader, vertex format) is, once; the list
## survives a save / load and names the unit for the next session (only while its resource exists).
##   Godot --headless --path . --script res://scripts/tests/test_pipeline_warm_list.gd

const WarmList := preload("res://scripts/world/pipeline_warm_list.gd")

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1

func _mesh(sh: Shader, with_uv2: bool) -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.BACK, Vector3.BACK, Vector3.BACK])
	arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.UP])
	if with_uv2:
		arrays[Mesh.ARRAY_TEX_UV2] = PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.UP])
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var mat := ShaderMaterial.new()
	mat.shader = sh
	m.surface_set_material(0, mat)
	return m

func _initialize() -> void:
	WarmList.path = "user://test_pipeline_warm_units.json"
	if FileAccess.file_exists(WarmList.path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(WarmList.path))
	WarmList.reset()
	var opaque: Shader = load("res://scripts/world/shaders/quest_opaque.gdshader")
	var cutout: Shader = load("res://scripts/world/shaders/quest_cutout.gdshader")
	var a := _mesh(opaque, false)
	var b := _mesh(opaque, true)     # same shader, another vertex format
	var c := _mesh(cutout, false)    # another shader
	check(WarmList.signatures(a, true) != WarmList.signatures(b, true), "the vertex format is in the signature")
	check(WarmList.signatures(a, true) != WarmList.signatures(c, true), "the shader is in the signature")
	check(WarmList.signatures(a, true) != WarmList.signatures(a, false), "the shadow pass is in the signature")
	WarmList.covered(a, true)           # drawn by the warm-up
	WarmList.note("res://scripts/world/shaders/quest_opaque.gdshader", a, true, false)
	check(WarmList.size() == 0, "a unit the warm-up drew is not listed")
	# (an existing resource path stands for the unit, so units() keeps it)
	WarmList.note("res://scripts/world/shaders/quest_blend.gdshader", b, true, false)
	WarmList.note("res://scripts/world/shaders/quest_terrain.gdshader", b, true, true)
	check(WarmList.size() == 1 and WarmList.new_this_session == 1, "a new signature lists its unit once (%d)" % WarmList.size())
	WarmList.note("res://does/not/exist.res", c, false, true)
	check(WarmList.size() == 2, "a second new signature lists another unit")
	WarmList.save()
	WarmList.flush()
	check(FileAccess.file_exists(WarmList.path), "saved")
	WarmList.reset()
	var u := WarmList.units()
	check(u.size() == 1 and u[0][0] == "res://scripts/world/shaders/quest_blend.gdshader" and u[0][1] == true and u[0][2] == false,
		"the next session's warm-up gets the listed unit that still exists (%s)" % [u])
	WarmList.note("res://scripts/world/shaders/quest_blend.gdshader", b, true, false)
	check(WarmList.size() == 2, "a listed signature is known in the next session")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(WarmList.path))
	print("PASS" if fails == 0 else "%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
