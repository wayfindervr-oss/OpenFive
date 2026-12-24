extends RefCounted
## Builds Godot materials from the GTA shader data the converter keeps in
## glTF material extras (shader name, textures by parameter, parameters).
## Textures are DDS files (original compressed blocks, full mip chain) in
## res://gamedata/textures/<key>.dds.

const TEX_DIR := "res://gamedata/textures/%s.dds"

const SH_OPAQUE := preload("res://scripts/world/shaders/gta_opaque.gdshader")
const SH_CUTOUT := preload("res://scripts/world/shaders/gta_cutout.gdshader")
const SH_BLEND := preload("res://scripts/world/shaders/gta_blend.gdshader")
const SH_TERRAIN := preload("res://scripts/world/shaders/gta_terrain.gdshader")
const SH_WATER := preload("res://scripts/world/shaders/gta_water.gdshader")
const SH_CABLE := preload("res://scripts/world/shaders/gta_cable.gdshader")
const SH_FUR_SHELL := preload("res://scripts/world/shaders/gta_fur_shell.gdshader")
## grass_fur shells drawn on top of the base layer (GTA draws its fur as
## stacked shells; desktop only, the Quest budget will cut these)
const FUR_SHELLS := 8
const FUR_LENGTH := 0.08
const FUR_LAYER_PARAMS := ["ComboHeightSamplerFur01", "ComboHeightSamplerFur23", "0x958EB755", "0x533D9FB8"]

## terrain layer mask order, see gta_terrain.gdshader
const TERRAIN_BLEND_MODE := 1
const FUR_BASE_SCALE := 0.5
const AO_POWER := 1.5
## Leaves transmit light (GTA's tree shaders light both sides of the cards);
## approximated with Godot's backlight.
const TREE_BACKLIGHT := 0.3
const TREE_ALPHA_CUT := 0.35
const TREE_AO := 1.0

static func _envf(name: String, def: float) -> float:
	return float(OS.get_environment(name)) if OS.has_environment(name) else def

## Exponent on the baked vertex AO: GTA darkens ambient further with SSAO
## (timecycle ssao_inten 4), which the Quest budget rules out.
var ao_power := float(OS.get_environment("QC_AO_POWER")) if OS.has_environment("QC_AO_POWER") else AO_POWER

## further texture folders searched before TEX_DIR (each "<dir>/%s.dds"; a
## layer's own exported textures, e.g. the procedural objects')
var extra_tex_dirs: PackedStringArray = []
var _tex_cache := {}
var _mat_cache := {}
var missing_textures := 0
var loaded_textures := 0
var water_material: ShaderMaterial

func texture(key: String) -> Texture2D:
	if _tex_cache.has(key):
		return _tex_cache[key]
	var t: Texture2D = null
	var bytes := PackedByteArray()
	for d in extra_tex_dirs:
		if FileAccess.file_exists(d % key):
			bytes = FileAccess.get_file_as_bytes(d % key)
			break
	if bytes.is_empty():
		bytes = FileAccess.get_file_as_bytes(TEX_DIR % key)
	if bytes.size() > 0:
		var img := Image.new()
		if img.load_dds_from_buffer(bytes) == OK:
			t = ImageTexture.create_from_image(img)
			loaded_textures += 1
	if t == null:
		missing_textures += 1
	_tex_cache[key] = t
	return t

static func _p(params: Dictionary, name: String, i: int, def: float) -> float:
	var v = params.get(name)
	if v is Array and v.size() > i:
		return float(v[i])
	return def

## extras: {"shader", "bucket", "textures": {param: key}, "params": {name: [floats]}}
func material(extras: Dictionary) -> Material:
	var key := JSON.stringify(extras)
	if _mat_cache.has(key):
		return _mat_cache[key]
	var m := _build(extras)
	if m is ShaderMaterial:
		(m as ShaderMaterial).set_shader_parameter("ao_power", ao_power)
	_mat_cache[key] = m
	return m

func _build(ex: Dictionary) -> Material:
	var sh: String = ex.get("shader", "default")
	var texs: Dictionary = ex.get("textures", {})
	var params: Dictionary = ex.get("params", {})
	var m := ShaderMaterial.new()
	if sh.begins_with("terrain_"):
		m.shader = SH_TERRAIN
		var any_bump := false
		for i in 4:
			var t := texture(texs.get("TextureSampler_layer%d" % i, "")) if texs.has("TextureSampler_layer%d" % i) else null
			if t:
				m.set_shader_parameter("layer%d" % i, t)
			var b := texture(texs.get("BumpSampler_layer%d" % i, "")) if texs.has("BumpSampler_layer%d" % i) else null
			if b:
				m.set_shader_parameter("bump%d" % i, b)
				any_bump = true
		m.set_shader_parameter("has_bump", any_bump)
		if texs.has("lookupSampler"):
			var lt := texture(texs["lookupSampler"])
			if lt:
				m.set_shader_parameter("lookup_tex", lt)
				m.set_shader_parameter("has_lookup", true)
		m.set_shader_parameter("bumpiness", _p(params, "bumpiness", 0, 1.0))
		m.set_shader_parameter("spec_intensity", _p(params, "specularIntensityMult", 0, 0.0))
		m.set_shader_parameter("spec_falloff", _p(params, "specularFalloffMult", 0, 20.0))
		m.set_shader_parameter("blend_mode", int(OS.get_environment("QC_TERRAIN_MODE")) if OS.has_environment("QC_TERRAIN_MODE") else TERRAIN_BLEND_MODE)
		m.set_shader_parameter("debug_view", _debug_view())
		return m
	if sh == "cable":
		m.shader = SH_CABLE
		return m
	if sh.begins_with("water"):
		if sh == "water_fountain" or sh == "water_poolenv" or sh == "water_shallow":
			return _shallow_water()
		return water_material if water_material else _default_water()
	if sh == "decal_shadow_only" or sh.contains("emissivenight_geomnightonly") or texs.is_empty():
		# drawn only in the shadow pass / only at night / no texture at all: keep it out of the colour pass
		return null
	# GTA's own render bucket decides the pass: 0 opaque, 1 alpha blend, 2 decal, 3 cutout (alpha test)
	var bucket := int(ex.get("bucket", 0))
	if bucket == 3 or sh.begins_with("cloth"):
		# cloth (banners, flags, awnings) is two-sided in GTA
		m.shader = SH_CUTOUT
		if sh == "trees_shadow_proxy":
			# shadow-pass stand-in for the crown: the game's own AlphaTest x AlphaScale,
			# and no mip coverage boost (shadow-map texel density inflates it)
			m.set_shader_parameter("alpha_cut", _p(params, "AlphaTest", 0, 0.5))
			m.set_shader_parameter("alpha_scale", _p(params, "AlphaScale", 0, 1.0))
			m.set_shader_parameter("use_vertex_alpha", false)
			m.set_shader_parameter("mip_alpha_boost", 0.0)
		elif sh.begins_with("trees"):
			# Tree vertex colours drive wind and shading, not alpha; AlphaTest/AlphaScale
			# (0.6-0.8) are not a plain cut-off on the texture alpha (with them most
			# leaves would vanish), so the texture alpha is cut at one half.
			# Vertex colour r on leaf cards is the crown's ambient occlusion (0.1-0.4
			# inside palm crowns), which gives GTA's dark undersides.
			m.set_shader_parameter("alpha_cut", _envf("QC_TREE_CUT", TREE_ALPHA_CUT))
			m.set_shader_parameter("use_vertex_alpha", false)
			m.set_shader_parameter("ao_strength", _envf("QC_TREE_AO", TREE_AO))
		else:
			var at := _p(params, "AlphaTest", 0, -1.0)
			m.set_shader_parameter("alpha_cut", clampf(at / 255.0 if at > 1.0 else (at if at > 0.0 else 0.5), 0.05, 0.95))
			m.set_shader_parameter("alpha_scale", _p(params, "AlphaScale", 0, 1.0))
	elif bucket == 1 or bucket == 2:
		m.shader = SH_BLEND
		m.set_shader_parameter("depth_bias", 0.00002 if bucket == 2 else 0.0)
		m.render_priority = 1 if bucket == 2 else 0
	else:
		m.shader = SH_OPAQUE
	m.set_shader_parameter("debug_view", _debug_view())
	var diff := ""
	for p in ["DiffuseSampler", "DiffuseTexSampler", "DiffuseSampler2", "DiffuseHfSampler"]:
		if texs.has(p):
			diff = texs[p]
			break
	var dt := texture(diff) if diff != "" else null
	m.set_shader_parameter("has_diffuse", dt != null)
	if dt:
		m.set_shader_parameter("diffuse_tex", dt)
	if texs.has("BumpSampler"):
		var nt := texture(texs["BumpSampler"])
		if nt:
			m.set_shader_parameter("normal_tex", nt)
			m.set_shader_parameter("has_normal", true)
	if texs.has("SpecSampler"):
		var st := texture(texs["SpecSampler"])
		if st:
			m.set_shader_parameter("spec_tex", st)
			m.set_shader_parameter("has_spec", true)
	# trees_tnt: on the palms' dead-frond skirts the palette column (vertex blue 0)
	# is a near-black green (40,46,38) while the game shows the plain diffuse
	# brown, so tree tints are not a diffuse multiply; left out.
	if texs.has("TintPaletteSampler") and not sh.begins_with("trees"):
		var tt := texture(texs["TintPaletteSampler"])
		if tt:
			m.set_shader_parameter("tint_tex", tt)
			m.set_shader_parameter("has_tint", true)
			var h := float(tt.get_height())
			m.set_shader_parameter("tint_row", (_p(params, "tintPaletteSelector", 0, 0.0) + 0.5) / maxf(h, 1.0))
	if texs.has("DiffuseHfSampler"):
		var hf := texture(texs["DiffuseHfSampler"])
		if hf:
			m.set_shader_parameter("hf_tex", hf)
			m.set_shader_parameter("has_hf", true)
			# GTA draws grass_fur as stacked shells whose lower layers are shaded;
			# only the base layer is drawn here (VR budget), darkened by the
			# shells' average occlusion, measured on Vespucci's lawn: x0.6 linear.
			m.set_shader_parameter("hf_scale", FUR_BASE_SCALE)
	if sh.begins_with("trees"):
		m.set_shader_parameter("two_sided_lighting", true)
		m.set_shader_parameter("backlight", _envf("QC_TREE_BACK", TREE_BACKLIGHT))
	m.set_shader_parameter("bumpiness", _p(params, "bumpiness", 0, 1.0))
	if params.has("specMapIntMask"):
		m.set_shader_parameter("spec_mask", Vector3(_p(params, "specMapIntMask", 0, 1.0), _p(params, "specMapIntMask", 1, 0.0), _p(params, "specMapIntMask", 2, 0.0)))
	m.set_shader_parameter("spec_intensity", _p(params, "specularIntensityMult", 0, 0.0))
	m.set_shader_parameter("spec_falloff", _p(params, "specularFalloffMult", 0, 20.0))
	if sh.begins_with("grass_fur") and dt != null:
		_add_fur_shells(m, texs, dt, params)
	if sh.contains("emissive") and not sh.contains("night"):
		m.set_shader_parameter("emissive", _p(params, "emissiveMultiplier", 0, 1.0))
	return m

var _shadow_mat: StandardMaterial3D

func uses_normal_map(m: Material) -> bool:
	if not m is ShaderMaterial:
		return false
	var sm := m as ShaderMaterial
	return sm.get_shader_parameter("has_normal") == true or sm.get_shader_parameter("has_bump") == true

func is_fur(m: Material) -> bool:
	return m is ShaderMaterial and m.next_pass is ShaderMaterial and (m.next_pass as ShaderMaterial).shader == SH_FUR_SHELL

func is_cable(m: Material) -> bool:
	return m is ShaderMaterial and (m as ShaderMaterial).shader == SH_CABLE

## Material for shadow-pass-only geometry without textures (shadow proxies).
func shadow_material() -> Material:
	if _shadow_mat == null:
		_shadow_mat = StandardMaterial3D.new()
		_shadow_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	return _shadow_mat

## Calibration passes (QC_PASS=albedo|sun|amb) and debug views (QC_MATDEBUG=n).
static func _debug_view() -> int:
	var dv := OS.get_environment("QC_MATDEBUG")
	if not dv.is_empty():
		return int(dv)
	match OS.get_environment("QC_PASS"):
		"albedo", "depth":
			return 3
		"sun", "amb":
			return 4
	var d := OS.get_environment("QC_MATDEBUG")
	return int(d) if not d.is_empty() else 0

var _shallow: ShaderMaterial

## Fountains and pools: clear shallow water, the floor shows through.
func _shallow_water() -> ShaderMaterial:
	if _shallow == null:
		_shallow = ShaderMaterial.new()
		_shallow.shader = SH_WATER
		_shallow.set_shader_parameter("water_color", Color(0.09, 0.085, 0.07))
		_shallow.set_shader_parameter("opacity", 0.85)
		# GTA reflects the surroundings (mostly dark walls) in pools, not open sky
		_shallow.set_shader_parameter("reflect_mult", 0.03)
	return _shallow

## grass_fur parameters (unnamed hashes, read from the data): four vec4s give the
## 16 layer heights as fractions (0, .04, .04, .06 / .08 .. .13 / .35 .. .66 /
## .78 .. 1.0, rising).
const FUR_LAYER_HEIGHT_PARAMS := ["0x114D742C", "0xFF245382", "0x41D91335", "0x2A670F69"]

func _add_fur_shells(base: ShaderMaterial, texs: Dictionary, dt: Texture2D, params: Dictionary) -> void:
	var layers: Array = []
	for p in FUR_LAYER_PARAMS:
		layers.append(texture(texs[p]) if texs.has(p) else null)
	var hf: Texture2D = texture(texs["DiffuseHfSampler"]) if texs.has("DiffuseHfSampler") else null
	var mask: Texture2D = texture(texs["FurMaskSampler"]) if texs.has("FurMaskSampler") else null
	var heights: Array = []
	for hp in FUR_LAYER_HEIGHT_PARAMS:
		for c in 4:
			heights.append(_p(params, hp, c, -1.0))
	var have_heights: bool = heights.min() >= 0.0
	# shell length is ours (0xF6DFE913 = (20, 30) / (10, 25) on these lawns does
	# not read as a length: 0.2-0.3 m shells spill over kerbs and look blotchy)
	var length := FUR_LENGTH
	var prev: Material = base
	for i in FUR_SHELLS:
		var layer := int(float(i + 1) / FUR_SHELLS * 15.0)   # 16 layers: texture layer/4, channel layer%4
		var hfrac: float = heights[layer] if have_heights else float(i + 1) / FUR_SHELLS
		var lt: Texture2D = layers[layer / 4]
		if lt == null:
			continue
		var sm := ShaderMaterial.new()
		sm.shader = SH_FUR_SHELL
		sm.set_shader_parameter("diffuse_tex", dt)
		sm.set_shader_parameter("layer_tex", lt)
		sm.set_shader_parameter("channel", layer % 4)
		sm.set_shader_parameter("height", length * hfrac)
		sm.set_shader_parameter("shade", lerpf(0.5, 0.95, hfrac))
		sm.set_shader_parameter("ao_power", ao_power)
		if hf:
			sm.set_shader_parameter("hf_tex", hf)
			sm.set_shader_parameter("has_hf", true)
			sm.set_shader_parameter("hf_scale", FUR_BASE_SCALE)
		if mask:
			sm.set_shader_parameter("mask_tex", mask)
			sm.set_shader_parameter("has_mask", true)
		sm.render_priority = i
		prev.next_pass = sm
		prev = sm

func _default_water() -> ShaderMaterial:
	water_material = ShaderMaterial.new()
	water_material.shader = SH_WATER
	return water_material
