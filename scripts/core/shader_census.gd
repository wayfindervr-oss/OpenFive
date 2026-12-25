class_name ShaderCensus
extends Node
## Shader baker (converter/FORMATS.md "Shader baker"): the shader codes a session really uses, for the export's
## bake list. Godot's shader baker (export option shader_baker/enabled) compiles only the shaders of Material
## resources it finds in the exported project; ours are built in code (ShaderMaterial.new(), Shader.new() + code,
## the presets' edits of the map shaders), so it never sees them. Godot's shader cache is keyed by the generated
## code (ShaderRD: <shader>/<group sha256>/<code sha1>.vulkan.cache), so a baked material whose code is identical
## to one made at run time is the same cache entry: the census records the codes, tools/shader_bake/gen_bake_scene.gd
## writes them as materials for the baker, and the run time loads the baked binary instead of compiling.
## On with `--shader-census` or QC_SHADER_CENSUS=1 (desktop proxy runs): every CENSUS_S and at exit it merges
## what it saw into user://shader_census.json (headset: DEVICE_OUT) ({"codes": {sha1: code}, "materials": {..}}). Read only: it changes nothing it walks.

const OUT := "user://shader_census.json"
## the headset: where adb can pull it (`--shader-census` in questcity_args.txt)
const DEVICE_OUT := "/sdcard/Android/data/com.questcity.game/files/shader_census.json"

static func out_path() -> String:
	return DEVICE_OUT if OS.has_feature("android") else OUT
const CENSUS_S := 20.0

## Static Shader / Material caches of the code-built shaders (script path, static var): variants made and kept
## while not in the tree at the census time.
const CACHES := [
	["res://scripts/chars/ped_materials.gd", "_shaders"],
	["res://scripts/chars/ped_materials.gd", "_hidden_mat"],
	["res://scripts/vehicles/vehicle_materials.gd", "_shaders"],
	["res://scripts/vehicles/vehicle_merge.gd", "_shaders"],
	["res://scripts/combat/weapon_materials.gd", "_shaders"],
	["res://scripts/fx/ptfx_shader.gd", "_shaders"],
	["res://scripts/fx/ptfx_gpu.gd", "_shader"],
	["res://scripts/population/traffic_coronas.gd", "_corona_sh"],
	["res://scripts/population/traffic_lamps.gd", "_lamp_sh"],
	["res://scripts/world/streamer.gd", "_nodepth_shaders"],
	["res://scripts/world/streamer.gd", "_bare_mat"],
	["res://scripts/combat/siren_lights.gd", "_mat"],
	["res://scripts/vehicles/gta_vehicle.gd", "_under_sh"],
	["res://scripts/combat/weapon_scope.gd", "_lens_shader"],
	["res://scripts/ui/gfx_renderer.gd", "_add_shader"],
]

var codes: Dictionary = {}   ## sha1 -> code
var materials: Dictionary = {}   ## "mat:" sha1 -> var_to_str({class, props}) of a built-in material
var _t := 0.0
var path := out_path()   ## (tests point it elsewhere before adding the node)

static func wanted() -> bool:
	if OS.get_environment("QC_SHADER_CENSUS") == "1" or "--shader-census" in OS.get_cmdline_user_args():
		return true
	# (the args file, through the launch guard; loaded here so the census has no compile-time dependencies)
	var lg: Script = load("res://scripts/core/launch_guard.gd")
	return lg != null and "--shader-census" in Array(lg.call("file_args"))

func _ready() -> void:
	load_file()
	print("[shader_census] on: %d codes, %d built-in materials from earlier sessions (%s)" % [codes.size(), materials.size(),
		ProjectSettings.globalize_path(path)])

## Merges what earlier sessions recorded at `path`.
func load_file() -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f != null:
		var d: Variant = JSON.parse_string(f.get_as_text())
		if d is Dictionary and (d as Dictionary).get("codes") is Dictionary:
			codes = (d as Dictionary)["codes"]
		if d is Dictionary and (d as Dictionary).get("materials") is Dictionary:
			materials = (d as Dictionary)["materials"]

func _process(d: float) -> void:
	_t += d
	if _t >= CENSUS_S:
		_t = 0.0
		collect()
		save()

func _exit_tree() -> void:
	collect()
	save()

func save() -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify({"codes": codes, "materials": materials}, "\t", true))

## Walks the tree (or `from`) and the static caches; returns the number of new codes and materials.
func collect(from: Node = null) -> int:
	var n0 := codes.size() + materials.size()
	var seen := {}
	_walk(from if from != null else get_tree().root, seen)
	for c in CACHES:
		var s: Variant = load(str(c[0]))
		if s is Script:
			_add_any((s as Script).get(str(c[1])), seen)
	# the map shaders as the presets left them (QuestWorld edits the cached files' code in place) and every
	# other file shader that is loaded: load() returns the cached instance
	for p in _gdshader_files("res://scripts"):
		if ResourceLoader.has_cached(p):
			_add_any(load(p), seen)
	var added := codes.size() + materials.size() - n0
	if added > 0:
		print("[shader_census] +%d (%d codes, %d built-in materials)" % [added, codes.size(), materials.size()])
	return added

static func _gdshader_files(dir: String) -> PackedStringArray:
	var out := PackedStringArray()
	var d := DirAccess.open(dir)
	if d == null:
		return out
	for f in d.get_files():
		if f.ends_with(".gdshader"):
			out.append(dir.path_join(f))
	for sub in d.get_directories():
		out.append_array(_gdshader_files(dir.path_join(sub)))
	return out

func _walk(n: Node, seen: Dictionary) -> void:
	if n is GeometryInstance3D:
		var g := n as GeometryInstance3D
		_add_any(g.material_override, seen)
		_add_any(g.material_overlay, seen)
		if n is MeshInstance3D:
			var mi := n as MeshInstance3D
			for i in mi.get_surface_override_material_count():
				_add_any(mi.get_surface_override_material(i), seen)
			_add_mesh(mi.mesh, seen)
		elif n is MultiMeshInstance3D:
			var mm := (n as MultiMeshInstance3D).multimesh
			if mm != null:
				_add_mesh(mm.mesh, seen)
		elif n is GPUParticles3D:
			var gp := n as GPUParticles3D
			_add_any(gp.process_material, seen)
			for i in gp.draw_passes:
				_add_mesh(gp.get_draw_pass_mesh(i), seen)
		elif n is CPUParticles3D:
			_add_mesh((n as CPUParticles3D).mesh, seen)
	elif n is CanvasItem:
		_add_any((n as CanvasItem).material, seen)
		if n is GPUParticles2D:
			_add_any((n as GPUParticles2D).process_material, seen)
	elif n is WorldEnvironment:
		_add_env((n as WorldEnvironment).environment, seen)
	elif n is FogVolume:
		_add_any((n as FogVolume).material, seen)
	if n is Camera3D:
		_add_env((n as Camera3D).environment, seen)
	for c in n.get_children(true):
		_walk(c, seen)

func _add_env(e: Environment, seen: Dictionary) -> void:
	if e != null and e.sky != null:
		_add_any(e.sky.sky_material, seen)

func _add_mesh(m: Mesh, seen: Dictionary) -> void:
	if m == null or seen.has(m):
		return
	seen[m] = true
	for i in m.get_surface_count():
		_add_any(m.surface_get_material(i), seen)

func _add_any(v: Variant, seen: Dictionary) -> void:
	if v == null:
		return
	if v is Dictionary:
		for k in v:
			_add_any(k, seen)
			_add_any(v[k], seen)
		return
	if v is Array:
		for x in v:
			_add_any(x, seen)
		return
	if not is_instance_valid(v) or not v is Object:
		return
	if seen.has(v):
		return
	seen[v] = true
	if v is Shader:
		_add_code((v as Shader).code)
	elif v is ShaderMaterial:
		_add_any((v as ShaderMaterial).shader, seen)
		_add_any((v as ShaderMaterial).next_pass, seen)
	elif v is Material:
		# a built-in material (StandardMaterial3D, CanvasItemMaterial, ParticleProcessMaterial ...): its code is
		# generated from its settings, so the census keeps the class and the plain (non-resource) properties;
		# the generator rebuilds it without textures (they are uniforms: not in the code)
		var m := v as Material
		var props := {}
		for p in m.get_property_list():
			if int(p["usage"]) & PROPERTY_USAGE_STORAGE and int(p["type"]) != TYPE_OBJECT and str(p["name"]) != "resource_name":
				props[str(p["name"])] = m.get(str(p["name"]))
		var s := var_to_str({"class": m.get_class(), "props": props})
		var h := "mat:" + s.sha1_text()
		if not materials.has(h):
			materials[h] = s
		_add_any(m.next_pass, seen)

func _add_code(code: String) -> void:
	if code.is_empty() or not code.contains("shader_type"):
		return
	var h := code.sha1_text()
	if not codes.has(h):
		codes[h] = code
