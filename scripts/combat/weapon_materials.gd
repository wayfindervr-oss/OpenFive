class_name WeaponMaterials
extends RefCounted
## The weapon models' materials from the game's shader parameters (converter/weapons.py _spec_extras: the glTF
## material extras "qc_spec"). The weapon shaders (weapon_normal_spec_detail_palette, normal_spec_decal) are lit
## with a spec map: intensity = SpecSampler rgb . specMapIntMask (red when the shader has no mask) x
## specularIntensityMult, glossiness = SpecSampler green x specularFalloffMult, a Blinn-Phong exponent for the
## direct lights (light(), as the vehicle paint: vehicle_materials.gd); no environment specular. The palette shaders' colour is detail x the palette's tint row at the
## diffuse alpha's column (qc_palette: TextureSamplerDiffPal), the row per instance (pal_row: the shop's tints).
## Not reproduced: DetailSampler (detailSettings.xy = 0 on the weapons checked: no detail), specularFresnel (the
## ped materials leave it out too).
##
## Before (combat round 2): the glTF import's StandardMaterial3D at the exporter's flat roughness 0.75 and 4 %
## specular everywhere: the near-black guns (albedo ~13/255) picked up a broad reflection of the plaza and read
## khaki-grey or brown in the bar's first-person frames, the game's black with sharp sun highlights.

const SHADER_CODE := """shader_type spatial;
render_mode %MODE%;
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D spec_tex : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D pal_tex : source_color, filter_nearest, repeat_disable;
uniform bool has_pal = false;
instance uniform float pal_row = 0.0;   // the tint (the palette's row: 0..7 the game's tints; HeldWeapon.set_tint)
uniform bool has_normal = false;
uniform float bumpiness = 1.0;
uniform float spec_intensity = 1.0;
uniform float spec_falloff = 40.0;
uniform vec3 spec_mask = vec3(1.0, 0.0, 0.0);
uniform float env_spec = 1.0;   // the environment reflection's scale (0: round 2b's none)
// combat round 4: the spent cases (ShellEject's MultiMesh) fade by their Colour alpha as a screen-door dither of the
// instance's custom data .r (opaque pass, no sorting); off on the weapons
uniform bool mm_fade = false;
varying float v_spec;
varying float v_gloss;
varying float v_fade;
void vertex() {
	v_fade = mm_fade ? INSTANCE_CUSTOM.r : 1.0;
}
void fragment() {
	if (v_fade < 0.999 && fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715)))) >= v_fade) {
		discard;
	}
	vec4 a = texture(albedo_tex, UV);
	ALBEDO = a.rgb;
	if (has_pal) {
		// weapon_*_palette: detail x palette[tint row, column = diffuse alpha] (TextureSamplerDiffPal, 128 x 32)
		vec2 ps = vec2(textureSize(pal_tex, 0));
		// column = the diffuse alpha in steps of 5 (alpha x 255 / 5; combat round 3, FITTED to the bar frames): the
		// weapons' alphas sit on multiples of 5 (35, 40 ... 100 on the combat pistol), and read as alpha x 127 the
		// combat pistol's slide took row 0's tan cells and the pistol's its grey ones, where both are black in the
		// game's first-person frames; the rifles and shotguns read black either way
		float col = clamp(floor(a.a * 255.0 / 5.0 + 0.5), 0.0, ps.x - 1.0);
		vec3 pc = texture(pal_tex, vec2((col + 0.5) / ps.x, (pal_row + 0.5) / ps.y)).rgb;
		ALBEDO = a.rgb * pc;
	}
	if (has_normal) {
		NORMAL_MAP = texture(normal_tex, UV).rgb;
		NORMAL_MAP_DEPTH = bumpiness;
	}
	vec3 sm = texture(spec_tex, UV).rgb;
	v_spec = clamp(dot(sm, spec_mask) * spec_intensity, 0.0, 1.0);
	v_gloss = max(spec_falloff * max(sm.g, 0.02), 1.0);
	// environment specular (combat round 3): the game's deferred lighting reflects the scene's reflection probe on
	// every specular surface, at the spec map's intensity and gloss; the bar's first-person frames show the sky's
	// blue-grey sheen along the rifle's receiver and the shotgun's barrel, where ours read flat black. Round 2b had
	// none (the exporter's flat roughness 0.75 had given the guns a broad khaki sheen off the plaza): here the
	// reflection is the gloss's own (Blinn-Phong exponent -> GGX roughness sqrt(2 / (n + 2))) at the dielectric 4 %
	// scaled by the spec map. The direct light's specular is GTA's Blinn-Phong in light()
	SPECULAR = 0.5 * v_spec * env_spec;
	ROUGHNESS = clamp(sqrt(2.0 / (v_gloss + 2.0)), 0.05, 1.0);
	METALLIC = 0.0;
%ALPHA%}
void light() {
	float nl = clamp(dot(NORMAL, LIGHT), 0.0, 1.0);
	DIFFUSE_LIGHT += ATTENUATION * LIGHT_COLOR * nl / PI;
	vec3 h = normalize(LIGHT + VIEW);
	float nh = clamp(dot(NORMAL, h), 0.0, 1.0);
	float norm = (v_gloss + 8.0) / (8.0 * PI);
	SPECULAR_LIGHT += ATTENUATION * LIGHT_COLOR * nl * v_spec * norm * pow(nh, v_gloss) / PI;
}
"""

static var _shaders: Dictionary = {}
static var _mutex := Mutex.new()

static func _shader(blend: bool) -> Shader:
	_mutex.lock()
	if not _shaders.has(blend):
		var sh := Shader.new()
		var code := SHADER_CODE.replace("%MODE%", "blend_mix, depth_draw_opaque, cull_disabled" if blend else "blend_mix, cull_back")
		sh.code = code.replace("%ALPHA%", "\tALPHA = a.a;\n" if blend else "")
		_shaders[blend] = sh
	var s: Shader = _shaders[blend]
	_mutex.unlock()
	return s

static func _image(ti: int, textures_js: Array, images: Array) -> Texture2D:
	if ti < 0 or ti >= textures_js.size():
		return null
	var img := int((textures_js[ti] as Dictionary).get("source", -1))
	return images[img] as Texture2D if img >= 0 and img < images.size() else null

## Replaces the generated materials of a parsed weapon model (`root`, from `st`) with the game-parameter ones.
## Returns how many materials were replaced. Safe on a worker thread (no scene tree access).
static func apply(root: Node3D, st: GLTFState) -> int:
	var js: Dictionary = st.json
	var mats_js: Array = js.get("materials", [])
	var gen: Array = st.get_materials()
	var textures_js: Array = js.get("textures", [])
	var images: Array = st.get_images()
	var swap := {}   ## generated Material -> ShaderMaterial
	for i in mini(mats_js.size(), gen.size()):
		var ex: Variant = (mats_js[i] as Dictionary).get("extras", {})
		# headset round 11-02: an emissive surface's emissiveMultiplier (the scopes' reticles), read by WeaponScope
		if ex is Dictionary and (ex as Dictionary).has("qc_emissive") and gen[i] is Material:
			(gen[i] as Material).set_meta(&"qc_emissive", float(ex["qc_emissive"]))
		if not (ex is Dictionary) or not (ex as Dictionary).has("qc_spec"):
			continue
		var q: Dictionary = ex["qc_spec"]
		var pal_img := _image(int((ex as Dictionary).get("qc_palette", {}).get("texture", -1)), textures_js, images)
		var base := gen[i] as BaseMaterial3D
		if base == null:
			continue
		var ti := int(q.get("texture", -1))
		var img := -1
		if ti >= 0 and ti < textures_js.size():
			img = int((textures_js[ti] as Dictionary).get("source", -1))
		if ti >= 0 and (img < 0 or img >= images.size()):
			continue
		# texture -1: a shader without a spec map (the casings, converter/weapon_shells.py): white, the
		# parameters alone
		var blend := base.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
		var m := ShaderMaterial.new()
		m.shader = _shader(blend)
		m.resource_name = base.resource_name
		m.set_shader_parameter("albedo_tex", base.albedo_texture)
		if base.normal_enabled and base.normal_texture != null:
			m.set_shader_parameter("normal_tex", base.normal_texture)
			m.set_shader_parameter("has_normal", true)
		if img >= 0:
			m.set_shader_parameter("spec_tex", images[img])
		if pal_img != null:
			m.set_shader_parameter("pal_tex", pal_img)
			m.set_shader_parameter("has_pal", true)
		m.set_shader_parameter("bumpiness", float(q.get("bumpiness", 1.0)))
		m.set_shader_parameter("spec_intensity", float(q.get("intensity", 1.0)))
		m.set_shader_parameter("spec_falloff", float(q.get("falloff", 40.0)))
		var mk: Array = q.get("mask", [1.0, 0.0, 0.0])
		m.set_shader_parameter("spec_mask", Vector3(float(mk[0]), float(mk[1]), float(mk[2])))
		if blend:
			m.render_priority = 1
		swap[base] = m
	if swap.is_empty():
		return 0
	for mi in root.find_children("*", "MeshInstance3D", true, false):
		var mesh := (mi as MeshInstance3D).mesh
		if mesh == null:
			continue
		for si in mesh.get_surface_count():
			var sm := mesh.surface_get_material(si)
			if swap.has(sm):
				mesh.surface_set_material(si, swap[sm])
	return swap.size()
