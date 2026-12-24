extends Node3D
## Night-only emissive geometry (`emissivenight_geomnightonly`: the lamp
## bulbs of prop_streetlight_03, prop_wall_light_09c, prop_traffic_01d ...)
## and emissive signs the Quest pack loses beyond its HD radius (the
## WISDAHL neon, dt1_22_sign_01). The pack drops the first entirely and
## draws the second only as unlit LOD (scripts/world/proposals/pack_v8_env.md
## items 7 and 8). This DESKTOP-ONLY side path draws those surfaces from the
## desktop exports (gamedata/scenes/<pose>.json, gamedata/models/map/*.glb
## extras, gamedata/textures/<key>.dds) with quest_night_emissive.gdshader:
## diffuse x emissiveMultiplier x the emissive scale (pre-exposed), the
## night-only ones gated by gta_night. Not in exported builds.

const SCENES := "res://gamedata/scenes/"
const TEXDIR := "res://gamedata/textures/"
const SHADER := preload("res://scripts/world/shaders/quest_night_emissive.gdshader")
## signs: archetype name fragments of emissive signs drawn by this path
const SIGNS := ["_sign"]

var count := 0
var _tex := {}

func _ready() -> void:
	if OS.has_feature("template") or OS.get_environment("QC_NIGHT_PROPS") == "0":
		return
	# perf round 1: the headset presets draw what the headset draws (the pack has the night-only
	# geometry since MERGE_VERSION 12): this side path cost the desktop proxy ~150-300 draws a frame
	# by day (510 drawables, hidden surfaces included). QC_NIGHT_PROPS=1 keeps it on them.
	if Quality.current() in ["very_low", "low", "normal", "high"] and OS.get_environment("QC_NIGHT_PROPS") != "1":
		return
	var d := DirAccess.open(SCENES)
	if d == null:
		return
	var done := {}
	for f in d.get_files():
		if not f.ends_with(".json") or f.begins_with("timecycle_"):
			continue
		var sc = JSON.parse_string(FileAccess.get_file_as_string(SCENES + f))
		if not sc is Dictionary or not sc.has("instances"):
			continue
		var arch: Dictionary = sc["archetypes"]
		for inst in sc["instances"]:
			var a = arch.get(inst[0])
			if a == null:
				continue
			var m: Array = inst[3]
			var key := "%s@%.1f,%.1f,%.1f" % [inst[0], m[9], m[10], m[11]]
			if done.has(key):
				continue
			done[key] = true
			_add(str(inst[0]), a["glb"], Transform3D(Basis(Vector3(m[0], m[1], m[2]), Vector3(m[3], m[4], m[5]), Vector3(m[6], m[7], m[8])), Vector3(m[9], m[10], m[11])))
	print("[night_props] %d drawables with night-only / sign emissive surfaces (desktop side path)" % count)

static var _glb_cache := {}

func _glb_json(glb: String) -> Dictionary:
	if _glb_cache.has(glb):
		return _glb_cache[glb]
	var j := {}
	var fa := FileAccess.open(glb, FileAccess.READ)
	if fa:
		fa.seek(12)
		var jl := fa.get_32()
		fa.get_32()
		var parsed = JSON.parse_string(fa.get_buffer(jl).get_string_from_utf8())
		if parsed is Dictionary:
			j = parsed
	_glb_cache[glb] = j
	return j

func _wanted(arch_name: String, ex: Dictionary) -> bool:
	var sh := str(ex.get("shader", ""))
	if sh.contains("emissivenight_geomnightonly"):
		return true
	if sh.begins_with("emissive") and SIGNS.any(func(s): return arch_name.contains(s)):
		return true
	return false

func _add(arch_name: String, glb: String, xf: Transform3D) -> void:
	var j := _glb_json(glb)
	var mats: Array = j.get("materials", [])
	var any := false
	for jm in mats:
		if _wanted(arch_name, jm.get("extras", {})):
			any = true
	if not any:
		return
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(ProjectSettings.globalize_path(glb), st) != OK:
		return
	var root := doc.generate_scene(st)
	if root == null:
		return
	for mi: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null or mi.name.contains("med") or mi.name.contains("low") or mi.name.ends_with(":so"):
			mi.visible = false
			continue
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		for si in mi.mesh.get_surface_count():
			var gm = mi.mesh.surface_get_material(si)
			var ex: Dictionary = {}
			for jm in mats:
				if gm and jm.get("name", "") == gm.resource_name:
					ex = jm.get("extras", {})
			mi.set_surface_override_material(si, _material(ex) if _wanted(arch_name, ex) else _hidden())
	add_child(root)
	root.transform = xf
	count += 1

func _hidden() -> Material:
	var m := StandardMaterial3D.new()
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = Color(0, 0, 0, 0)
	return m

func _texture(key: String) -> Texture2D:
	if _tex.has(key):
		return _tex[key]
	var t: Texture2D = null
	var p := TEXDIR + key + ".dds"
	if FileAccess.file_exists(p):
		var img := Image.new()
		if img.load_dds_from_buffer(FileAccess.get_file_as_bytes(p)) == OK:
			if img.is_compressed():
				img.decompress()
			t = ImageTexture.create_from_image(img)
	_tex[key] = t
	return t

func _material(ex: Dictionary) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = SHADER
	var params: Dictionary = ex.get("params", {})
	var em = params.get("emissiveMultiplier", [1.0])
	m.set_shader_parameter("emissive", float(em[0]) if em is Array else 1.0)
	m.set_shader_parameter("night_only", str(ex.get("shader", "")).contains("night"))
	var t := _texture(str(ex.get("textures", {}).get("DiffuseSampler", "")))
	if t:
		m.set_shader_parameter("diffuse_tex", t)
	return m
