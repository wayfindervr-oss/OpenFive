extends Node3D
## Map drawables with GTA water shaders (water_fountain, water_poolenv, ...):
## the Legion Square fountain (dt1_13_fountainwater), pools, troughs. The
## Quest pack drops every water* shader (build_quest_pack.classify), so these
## basins render dry. Until pack v8 carries them (scripts/world/proposals/
## pack_v8_env.md), this DESKTOP-ONLY side path reads the desktop exports
## (gamedata/scenes/<pose>.json + gamedata/models/map/<archetype>.glb, glTF
## material extras: shader + params) and draws their meshes with
## quest_water_fountain.gdshader (the same shader the pack path will use).
## Not in exported builds (OS.has_feature("template")).

const SCENES := "res://gamedata/scenes/"
const SHADER := preload("res://scripts/world/shaders/quest_water_fountain.gdshader")
## shader-parameter hashes (joaat of the names in the drawable's ShaderFX)
const P_FOG_COLOR := "0xE9C969FB"         # FogColor
const P_SPEC_FALLOFF := "0xEBDBA3F6"      # SpecularFalloff
const P_SPEC_INTENSITY := "0xA95FC535"    # SpecularIntensity
const P_RIPPLE_SCALE := "0xD3CD3E65"      # RippleScale
const P_RIPPLE_BUMP := "0xB9470B30"       # RippleBumpiness
const P_RIPPLE_SPEED := "0x45E94323"      # RippleSpeed
## the small water shaders drawn here (the river / ocean LODs are water.xml's job)
const SHADERS := ["water_fountain", "water_poolenv", "water_shallow", "water_decal", "water_terrainfoam"]

var count := 0
## step 2 round 14: on the high (desktop) preset the basin mirrors the scene through the depth buffer
## (quest_water_fountain.gdshader FOUNTAIN_SSR; QC_FOUNTAIN_SSR=0 turns it off)
var _shader: Shader = SHADER

func _ssr_shader() -> Shader:
	if str(Engine.get_meta("quality", "ultra")) != "ultra" or OS.get_environment("QC_FOUNTAIN_SSR") == "0":
		return SHADER
	var s := Shader.new()
	s.code = SHADER.code.replace("shader_type spatial;", "shader_type spatial;\n#define FOUNTAIN_SSR")
	return s

func _ready() -> void:
	if OS.has_feature("template") or OS.get_environment("QC_WATER_PROPS") == "0":
		return
	_shader = _ssr_shader()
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
			if a == null or not str(a["glb"]).contains("water"):
				continue
			var m: Array = inst[3]
			var key := "%s@%.1f,%.1f,%.1f" % [inst[0], m[9], m[10], m[11]]
			if done.has(key):
				continue
			done[key] = true
			_add(a["glb"], Transform3D(Basis(Vector3(m[0], m[1], m[2]), Vector3(m[3], m[4], m[5]), Vector3(m[6], m[7], m[8])), Vector3(m[9], m[10], m[11])))
	print("[water_props] %d water drawables (desktop side path), %d steam layers" % [count, steam_layers])

func _add(glb: String, xf: Transform3D) -> void:
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(ProjectSettings.globalize_path(glb), st) != OK:
		return
	var mats: Array = st.json.get("materials", [])
	var root := doc.generate_scene(st)
	if root == null:
		return
	var meshes := root.find_children("*", "MeshInstance3D", true, false)
	var any := false
	var fountain: Array[MeshInstance3D] = []
	for mi: MeshInstance3D in meshes:
		if mi.mesh == null:
			continue
		for si in mi.mesh.get_surface_count():
			var ex: Dictionary = {}
			var gm = mi.mesh.surface_get_material(si)
			for jm in mats:
				if gm and jm.get("name", "") == gm.resource_name:
					ex = jm.get("extras", {})
			if not str(ex.get("shader", "")) in SHADERS:
				mi.set_surface_override_material(si, _hidden())
				continue
			mi.set_surface_override_material(si, _material(ex.get("params", {})))
			any = true
			if str(ex.get("shader", "")) == "water_fountain" and not fountain.has(mi):
				fountain.append(mi)
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if not any:
		root.queue_free()
		return
	# the lowest LOD only when the glb holds several (keep "high")
	for mi: MeshInstance3D in meshes:
		if mi.name.contains("low") or mi.name.contains("med") or mi.name.contains("vlow"):
			mi.visible = false
	add_child(root)
	root.transform = xf
	count += 1
	if not fountain.is_empty():
		_add_steam(fountain)

## step 2 round 15: steam over a fountain basin (quest_fountain_steam.gdshader; drawn only while the weather's SnowMist
## is on, see the shader).
## step 2 round 16: STEAM_SPRITES soft upright sprites (one MultiMesh, one draw) instead of three horizontal discs (critic
## env r17: seen at a grazing angle the discs drew bright streaks confined to the basin, a glossy pale disc where the game
## shows a soft steam band over the dark pebble bed and out over the ring). Scattered over STEAM_SPREAD x the basin's half
## width, STEAM_WIDTH x the half width wide, STEAM_HEIGHT m tall, centred STEAM_LIFT m over the water (deterministic)
## step 2 round 22: the game's mist puffs (gamedata/env/tex/mist.png, fxweather.ytd) at the weather mist systems' size
## (snowheavy / blizzard_render_ground sizeMinMax: 7 m wide, 1.5-3 m tall), standing on the ground (their bottom
## STEAM_SINK m under the water, the depth fade cuts them soft), over the basin and out to STEAM_SPREAD x its half width
## (critic env r21: steam-sprite puffs over a flat pale disc; the game's mist rolls low across the plaza). STEAM_SHARE:
## the sprite's opacity share (the texture's alpha peaks at 0.55)
const STEAM_SHADER := preload("res://scripts/world/shaders/quest_fountain_steam.gdshader")
const MIST_TEX := "res://gamedata/env/tex/mist.png"
const STEAM_SPRITES := 28
const STEAM_SPREAD := 2.1
const STEAM_WIDTH := Vector2(5.0, 7.5)
const STEAM_HEIGHT := Vector2(1.0, 2.0)
const STEAM_SINK := 0.4
const STEAM_SHARE := Vector2(0.3, 0.6)
var steam_layers := 0
var _steam_nodes: Array[GeometryInstance3D] = []

## the steam is drawn only while the weather has SnowMist (no draw calls otherwise)
func _process(_delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(_delta)
	FrameProbe.add("quest_water_props", Time.get_ticks_usec() - t0)

func _process_body(_delta: float) -> void:
	if _steam_nodes.is_empty():
		return
	var e = get_parent().get("env") if get_parent() else null
	var on: bool = e != null and e.has_method("_weather_param") and float(e.MIST_K) > 0.0 and float(e._weather_param("SnowMist")) > 0.0
	if _steam_nodes[0].visible != on:
		for d in _steam_nodes:
			d.visible = on

func _add_steam(mis: Array[MeshInstance3D]) -> void:
	var box := AABB()
	var first := true
	for mi in mis:
		if mi.visible == false:
			continue
		var b: AABB = mi.global_transform * mi.get_aabb()
		box = b if first else box.merge(b)
		first = false
	if first:
		return
	var c := box.get_center()
	var hw := maxf(box.size.x, box.size.z) * 0.5
	if not FileAccess.file_exists(MIST_TEX):
		return
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(MIST_TEX)) != OK:
		return
	img.generate_mipmaps()
	var q := QuadMesh.new()
	q.size = Vector2(1.0, 1.0)
	var m := ShaderMaterial.new()
	m.shader = STEAM_SHADER
	m.set_shader_parameter("mist_tex", ImageTexture.create_from_image(img))
	m.render_priority = 1
	q.material = m
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = q
	mm.instance_count = STEAM_SPRITES
	var rng := RandomNumberGenerator.new()
	rng.seed = 1607
	for i in STEAM_SPRITES:
		var a := rng.randf() * TAU
		var rr := sqrt(rng.randf()) * hw * STEAM_SPREAD
		var w := rng.randf_range(STEAM_WIDTH.x, STEAM_WIDTH.y)
		var h := rng.randf_range(STEAM_HEIGHT.x, STEAM_HEIGHT.y)
		var pos := Vector3(c.x + cos(a) * rr, box.end.y + h * 0.5 - STEAM_SINK, c.z + sin(a) * rr)
		mm.set_instance_transform(i, Transform3D(Basis.IDENTITY.scaled(Vector3(w, h, 1.0)), pos))
		mm.set_instance_custom_data(i, Color(rng.randf(), rng.randf_range(STEAM_SHARE.x, STEAM_SHARE.y), rng.randf(), 0.0))
	var d := MultiMeshInstance3D.new()
	d.multimesh = mm
	d.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	d.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	d.extra_cull_margin = 8.0
	d.name = "FountainSteam"
	add_child(d)
	d.visible = false
	_steam_nodes.append(d)
	steam_layers = STEAM_SPRITES
	print("[water_props] steam over the basin at %s, %d sprites over %.1f m" % [str(Vector3(c.x, box.end.y, c.z)), STEAM_SPRITES, hw * STEAM_SPREAD])

func _hidden() -> Material:
	var m := StandardMaterial3D.new()
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = Color(0, 0, 0, 0)
	return m

func _p(params: Dictionary, k: String, def: float) -> float:
	var v = params.get(k, params.get(k.to_lower(), null))
	return float(v[0]) if v is Array and v.size() > 0 else def

func _material(params: Dictionary) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = _shader
	var fc = params.get(P_FOG_COLOR, params.get(P_FOG_COLOR.to_lower(), [0.65, 0.76, 0.78, 0.0]))
	m.set_shader_parameter("fog_color", Vector3(float(fc[0]), float(fc[1]), float(fc[2])))
	m.set_shader_parameter("spec_falloff", _p(params, P_SPEC_FALLOFF, 2000.0))
	m.set_shader_parameter("spec_intensity", _p(params, P_SPEC_INTENSITY, 10.0))
	m.set_shader_parameter("ripple_scale", _p(params, P_RIPPLE_SCALE, 0.2))
	m.set_shader_parameter("ripple_bump", _p(params, P_RIPPLE_BUMP, 0.5))
	m.set_shader_parameter("ripple_speed", _p(params, P_RIPPLE_SPEED, 1.0))
	return m
