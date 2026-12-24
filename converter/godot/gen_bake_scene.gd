extends SceneTree
## Shader baker (converter/FORMATS.md "Shader baker"): writes the bake list the export's shader baker compiles.
##   Godot --headless --path <project> --script res://converter/godot/gen_bake_scene.gd -- \
##       --census=<user census json>[|<more>] [--out=res://shader_bake]
## <out>/bake_materials.tscn: one MeshInstance3D per shader code with a ShaderMaterial of that code, for
##   - every .gdshader under res://scripts (as the files are: the high preset's map shaders, the effects ...),
##     tests and capture tools left out;
##   - every code in the census files (scripts/core/shader_census.gd: the codes a session built at run time, the
##     presets' map shader edits, built-in materials' generated codes).
## <out>/globals.json: the `global uniform`s those codes use ({name: type}); the editor plugin
## addons/questcity_shader_bake registers them during the export, or their shaders would not compile there.
## Godot's shader cache is keyed by the generated code, so these are the run time's own cache entries.
## The output is generated (gitignored): the census is a desktop session's, the codes are our own.

const SKIP_DIRS := ["res://scripts/tests", "res://scripts/capture", "res://scripts/script_vm/tests"]

const GLOBAL_TYPES := {
	"bool": RenderingServer.GLOBAL_VAR_TYPE_BOOL, "bvec2": RenderingServer.GLOBAL_VAR_TYPE_BVEC2,
	"bvec3": RenderingServer.GLOBAL_VAR_TYPE_BVEC3, "bvec4": RenderingServer.GLOBAL_VAR_TYPE_BVEC4,
	"int": RenderingServer.GLOBAL_VAR_TYPE_INT, "ivec2": RenderingServer.GLOBAL_VAR_TYPE_IVEC2,
	"ivec3": RenderingServer.GLOBAL_VAR_TYPE_IVEC3, "ivec4": RenderingServer.GLOBAL_VAR_TYPE_IVEC4,
	"uint": RenderingServer.GLOBAL_VAR_TYPE_UINT, "uvec2": RenderingServer.GLOBAL_VAR_TYPE_UVEC2,
	"uvec3": RenderingServer.GLOBAL_VAR_TYPE_UVEC3, "uvec4": RenderingServer.GLOBAL_VAR_TYPE_UVEC4,
	"float": RenderingServer.GLOBAL_VAR_TYPE_FLOAT, "vec2": RenderingServer.GLOBAL_VAR_TYPE_VEC2,
	"vec3": RenderingServer.GLOBAL_VAR_TYPE_VEC3, "vec4": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
	"mat2": RenderingServer.GLOBAL_VAR_TYPE_MAT2, "mat3": RenderingServer.GLOBAL_VAR_TYPE_MAT3,
	"mat4": RenderingServer.GLOBAL_VAR_TYPE_MAT4, "sampler2D": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D,
	"sampler2DArray": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2DARRAY, "sampler3D": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER3D,
	"samplerCube": RenderingServer.GLOBAL_VAR_TYPE_SAMPLERCUBE,
}

func _init() -> void:
	var census := ""
	var out := "res://shader_bake"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--census="):
			census = a.trim_prefix("--census=")
		elif a.begins_with("--out="):
			out = a.trim_prefix("--out=")
	var r := generate(census.split("|", false), out)
	print("[bake] %s: %d materials (%d shader files, %d census codes, %d built-in materials), %d global uniforms, save %s" % [out,
		r["materials"], r["files"], r["census"], r["builtin"], r["globals"], error_string(int(r["err"]))])
	quit(0 if int(r["err"]) == OK else 1)

## Writes <out>/bake_materials.tscn and <out>/globals.json; returns the counts and the save error.
static func generate(census_paths: PackedStringArray, out: String, files_root := "res://scripts") -> Dictionary:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(out))
	var root := Node3D.new()
	root.name = "ShaderBake"
	var seen := {}   # code sha1 -> true
	var n_files := 0
	var n_census := 0
	var n_builtin := 0
	var globals := {}
	for p in _files(files_root):
		var sh := load(p) as Shader
		if sh == null or sh.code.is_empty() or seen.has(sh.code.sha1_text()):
			continue
		seen[sh.code.sha1_text()] = true
		_globals(sh.code, globals)
		_add(root, sh)
		n_files += 1
	for path in census_paths:
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null:
			printerr("[bake] no census at %s" % path)
			continue
		var d: Variant = JSON.parse_string(f.get_as_text())
		if not d is Dictionary or not (d as Dictionary).get("codes") is Dictionary:
			printerr("[bake] bad census %s" % path)
			continue
		var codes: Dictionary = (d as Dictionary)["codes"]
		for k in codes:
			var code := str(codes[k])
			if code.is_empty() or seen.has(code.sha1_text()):
				continue
			seen[code.sha1_text()] = true
			_globals(code, globals)
			var sh := Shader.new()
			sh.code = code
			_add(root, sh)
			n_census += 1
		# built-in materials (StandardMaterial3D ...): rebuilt from their settings, no textures
		var mats: Dictionary = (d as Dictionary).get("materials", {})
		for k in mats:
			if seen.has(k):
				continue
			seen[k] = true
			var md: Variant = str_to_var(str(mats[k]))
			if not md is Dictionary or not ClassDB.can_instantiate(str(md.get("class", ""))):
				continue
			var m := ClassDB.instantiate(str(md["class"])) as Material
			if m == null:
				continue
			var props: Dictionary = md.get("props", {})
			for pn in props:
				m.set(StringName(pn), props[pn])
			_add_material(root, m)
			n_builtin += 1
	for c in root.get_children():
		c.owner = root
	var ps := PackedScene.new()
	var err := ps.pack(root)
	if err == OK:
		err = ResourceSaver.save(ps, out.path_join("bake_materials.tscn"))
	var gf := FileAccess.open(out.path_join("globals.json"), FileAccess.WRITE)
	if gf != null:
		gf.store_string(JSON.stringify(globals, "\t", true))
	var res := {"materials": root.get_child_count(), "files": n_files, "census": n_census, "builtin": n_builtin, "globals": globals.size(), "err": err}
	root.free()
	return res

static func _add(root: Node3D, sh: Shader) -> void:
	var m := ShaderMaterial.new()
	m.shader = sh
	_add_material(root, m)

static func _add_material(root: Node3D, m: Material) -> void:
	var mi := MeshInstance3D.new()
	mi.name = "m%04d" % root.get_child_count()
	mi.material_override = m
	root.add_child(mi)

## `global uniform <type> <name>` declarations, the code's and its includes' (recursively)
static func _globals(code: String, out: Dictionary, done: Dictionary = {}) -> void:
	var src := code
	var inc := RegEx.create_from_string("#include\\s+\"([^\"]+)\"")
	for m in inc.search_all(code):
		var p := m.get_string(1)
		if done.has(p):
			continue
		done[p] = true
		var f := FileAccess.open(p, FileAccess.READ)
		if f != null:
			_globals(f.get_as_text(), out, done)
	var re := RegEx.create_from_string("global\\s+uniform\\s+(?:highp\\s+|mediump\\s+|lowp\\s+)?(\\w+)\\s+(\\w+)")
	for m in re.search_all(src):
		var t := m.get_string(1)
		if GLOBAL_TYPES.has(t):
			out[m.get_string(2)] = t

static func _files(dir: String) -> PackedStringArray:
	var out := PackedStringArray()
	if dir in SKIP_DIRS:
		return out
	var d := DirAccess.open(dir)
	if d == null:
		return out
	for f in d.get_files():
		if f.ends_with(".gdshader"):
			out.append(dir.path_join(f))
	for sub in d.get_directories():
		out.append_array(_files(dir.path_join(sub)))
	return out
