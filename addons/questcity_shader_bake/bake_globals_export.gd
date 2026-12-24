@tool
extends EditorExportPlugin
## (plugin.gd) Registers the bake list's global uniforms when an export begins customising resources.

const GLOBALS := "res://shader_bake/globals.json"

func _get_name() -> String:
	return "QuestCityShaderBakeGlobals"

func _begin_customize_resources(_platform: EditorExportPlatform, _features: PackedStringArray) -> bool:
	register()
	return false

static func register() -> int:
	var f := FileAccess.open(GLOBALS, FileAccess.READ)
	if f == null:
		return 0
	var d: Variant = JSON.parse_string(f.get_as_text())
	if not d is Dictionary:
		return 0
	var types := {
		"bool": RenderingServer.GLOBAL_VAR_TYPE_BOOL, "int": RenderingServer.GLOBAL_VAR_TYPE_INT,
		"uint": RenderingServer.GLOBAL_VAR_TYPE_UINT, "float": RenderingServer.GLOBAL_VAR_TYPE_FLOAT,
		"vec2": RenderingServer.GLOBAL_VAR_TYPE_VEC2, "vec3": RenderingServer.GLOBAL_VAR_TYPE_VEC3,
		"vec4": RenderingServer.GLOBAL_VAR_TYPE_VEC4, "ivec2": RenderingServer.GLOBAL_VAR_TYPE_IVEC2,
		"ivec3": RenderingServer.GLOBAL_VAR_TYPE_IVEC3, "ivec4": RenderingServer.GLOBAL_VAR_TYPE_IVEC4,
		"mat3": RenderingServer.GLOBAL_VAR_TYPE_MAT3, "mat4": RenderingServer.GLOBAL_VAR_TYPE_MAT4,
		"sampler2D": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, "sampler2DArray": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2DARRAY,
		"sampler3D": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER3D, "samplerCube": RenderingServer.GLOBAL_VAR_TYPE_SAMPLERCUBE,
	}
	var defaults := {
		"bool": false, "int": 0, "uint": 0, "float": 0.0, "vec2": Vector2.ZERO, "vec3": Vector3.ZERO, "vec4": Vector4.ZERO,
		"ivec2": Vector2i.ZERO, "ivec3": Vector3i.ZERO, "ivec4": Vector4i.ZERO, "mat3": Basis(), "mat4": Projection(),
		"sampler2D": null, "sampler2DArray": null, "sampler3D": null, "samplerCube": null,
	}
	var have := RenderingServer.global_shader_parameter_get_list()
	var n := 0
	for name in d:
		var t := str(d[name])
		if not types.has(t) or StringName(name) in have:
			continue
		RenderingServer.global_shader_parameter_add(StringName(name), types[t], defaults[t])
		n += 1
	print("[shader_bake] registered %d global uniforms for the bake list" % n)
	return n
