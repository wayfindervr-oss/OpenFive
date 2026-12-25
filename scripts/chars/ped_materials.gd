class_name PedMaterials
extends RefCounted
## Materials for exported peds (gamedata/chars/<ped>/ped.json "materials").
##
## One self-contained spatial shader per variant (no #include: includes did not
## resolve on the headset), generated from a template:
##   mode   opaque | cutout (alpha scissor) | blend (alpha) | hair (round 12:
##          alpha test + alpha to coverage; hair_mode below)
##   skin   heads and hands (spec / saturation factors); the skin lighting itself
##          is per pixel in light() from the spec map's skin mask (round 12, SSS_LO)
## Inputs follow the GTA ped shaders: DiffuseSampler (alpha = coverage),
## BumpSampler (tangent-space XY, Z rebuilt at export), SpecSampler (intensity:
## rgb . specMapIntMask x specularIntensityMult; glossiness: green x
## specularFalloffMult as a Blinn-Phong exponent -> GGX roughness), bumpiness as
## normal-map depth.
## Not reproduced: wrinkle maps (animated wrinkles), environment effects
## (dirt, wet, snow, blood: *_enveff), the anisotropic hair specular
## (AnisoNoiseSpecSampler), palette tinting.

static var _shaders: Dictionary = {}
## GTA ambient for peds (set by PedLight before peds are built, i.e. when the
## timecycle environment runs): Godot's sky ambient off, the timecycle's natural
## ambient hemisphere (globals ped_amb_down / ped_amb_up, written by PedLight)
## instead. Off: Godot's environment ambient (stage captures, tools).
static var use_gta_ambient := false
const GLOBALS := ["ped_amb_down", "ped_amb_up"]
static var _textures: Dictionary = {}
## vec3 globals registered by the ped and vehicle materials (shared registry:
## RenderingServer.global_shader_parameter_get_list() is editor-only and logs
## an error at run time)
static var _registered_globals := {}
## hair surfaces (mode "hair"): "hash" = dithered alpha in the opaque pass (round 7:
## the game's hair is alpha-tested strands with dithered edges; no sorting), "blend"
## = the round 2-6 alpha blend over a depth prepass (QC_HAIR_MODE=blend), "a2c" (round 12, the default) below
## specular intensity factors (skin: heads and hands; the rest), fitted in round 7;
## QC_PED_SKIN_SPEC_K / QC_PED_SPEC_K override them for sweeps
## albedo saturation (linear, about the luminance) of skin and of everything else; round 10 knobs
## QC_PED_SKIN_SAT / QC_PED_CLOTH_SAT, fitted on the standing shots' regions (FORMATS Characters round 10)
const SKIN_SAT := 0.85
const CLOTH_SAT := 0.85
static var skin_sat := float(OS.get_environment("QC_PED_SKIN_SAT")) if OS.has_environment("QC_PED_SKIN_SAT") else SKIN_SAT
static var cloth_sat := float(OS.get_environment("QC_PED_CLOTH_SAT")) if OS.has_environment("QC_PED_CLOTH_SAT") else CLOTH_SAT
## round 11: ambient specular ("sheen") factor; QC_PED_SHEEN_K
const SHEEN_K := 0.0
static var sheen_k := float(OS.get_environment("QC_PED_SHEEN_K")) if OS.has_environment("QC_PED_SHEEN_K") else SHEEN_K
## round 9: both critics of the r8 set read the skin's specular as wet / hot (deltoids, cheeks); halved.
## FITTED by eye on the critics' notes (the luminance metrics do not move: < 2 %)
const SKIN_SPEC_K := 0.5
static var skin_spec_k :=float(OS.get_environment("QC_PED_SKIN_SPEC_K")) if OS.has_environment("QC_PED_SKIN_SPEC_K") else SKIN_SPEC_K
static var spec_k := float(OS.get_environment("QC_PED_SPEC_K")) if OS.has_environment("QC_PED_SPEC_K") else 1.0
## texture LOD bias of the ped textures and a normal-map depth factor (round 7 sweep knobs: QC_PED_MIP_BIAS,
## QC_PED_BUMP_K)
static var mip_bias := float(OS.get_environment("QC_PED_MIP_BIAS")) if OS.has_environment("QC_PED_MIP_BIAS") else 0.0
## skin (heads, hands): an extra texture LOD bias, a stand-in for the game's skin blur (round 8: the
## game's skin reads smooth where ours showed every pore); QC_PED_SKIN_MIP_BIAS
static var skin_mip_bias := float(OS.get_environment("QC_PED_SKIN_MIP_BIAS")) if OS.has_environment("QC_PED_SKIN_MIP_BIAS") else 0.0
static var bump_k := float(OS.get_environment("QC_PED_BUMP_K")) if OS.has_environment("QC_PED_BUMP_K") else 1.0
static var hair_mode := OS.get_environment("QC_HAIR_MODE") if OS.has_environment("QC_HAIR_MODE") else HAIR_MODE
## round 12: "a2c" = alpha-tested strands with alpha to coverage (the cut sharpened by the alpha's own screen
## derivatives, ALPHA_ANTIALIASING_EDGE): no per-pixel noise, so the hair does not speckle when the head moves;
## with MSAA the edges take the coverage steps, without it they are a clean alpha test. HAIR_CUT: the cut-off.
## Hair loses coverage in the smaller mips (thin strands average to a low alpha), so the alpha is raised by
## HAIR_MIP_K per mip level below 0 (screen-space LOD from the UV derivatives).
const HAIR_MODE := "a2c"
const HAIR_CUT := 0.5
const HAIR_MIP_K := 0.3
static var hair_cut := float(OS.get_environment("QC_HAIR_CUT")) if OS.has_environment("QC_HAIR_CUT") else HAIR_CUT
static var hair_mip_k := float(OS.get_environment("QC_HAIR_MIP_K")) if OS.has_environment("QC_HAIR_MIP_K") else HAIR_MIP_K

## Round 12: the game's ped lighting terms (light() of every ped shader, "gta"; QC_PED_LIGHT=godot keeps
## Godot's built-in Lambert / wrapped Lambert + GGX of rounds 2-11):
## * skin mask = the spec map's blue channel (every protagonist and ped spec map: ~0.9 on bare skin, in the
##   head / hand textures and on Franklin's arms and legs in his vest / shorts textures, ~0.3 on cloth, 0 on
##   shoes and straps, 1.0 in the teeth / eyes texture; the same on the ambient peds): sss = (blue - SSS_LO) / (SSS_HI - SSS_LO), clamped. Materials without a spec map:
##   1 for skin components (head / hand), else 0.
## * subsurface stand-ins on skin (no extra pass): the diffuse normal moves SKIN_SOFT of the way from the
##   normal map back to the surface normal (the game's skin blur softens pores and wrinkles in the lighting,
##   the specular keeps them), and a per-channel wrap (red furthest) warms the terminator.
## * specular: GGX on the full normal map (as Godot's), F0 from the spec map x specularIntensityMult.
const SSS_LO := 0.55
const SSS_HI := 0.85
const SKIN_SOFT := 0.6
const SKIN_WRAP := Vector3(0.12, 0.048, 0.032)
static var light_model := OS.get_environment("QC_PED_LIGHT") if OS.has_environment("QC_PED_LIGHT") else "gta"
static var skin_soft := float(OS.get_environment("QC_PED_SKIN_SOFT")) if OS.has_environment("QC_PED_SKIN_SOFT") else SKIN_SOFT
static var skin_wrap_k := float(OS.get_environment("QC_PED_SKIN_WRAP_K")) if OS.has_environment("QC_PED_SKIN_WRAP_K") else 1.0
## Round 12: the ped diffuse's transfer. Round 10 found every ped material more saturated than the game's
## (fitted: saturation 0.7) and round 10 / 11 per-material luminance errors of opposite signs under one light
## (Trevor's white T-shirt +12..+37 %, Michael's mid-grey suit -10..-15 %, Trevor's dark jeans -19 %): both
## are what a flatter transfer from the texture to the albedo gives (bright textures darker, dark ones lighter,
## colours less saturated). albedo = gain x raw^gamma (raw = the texture's stored sRGB value; 2.2 = the sRGB
## decode, the round 2-11 path, sampled by the hardware). FITTED on the standing shots' regions (21 regions,
## log luminance ratio rms / mean |RGB diff|): 2.2 x 1 (sat 0.7) 0.198 / 11.7, 1.6 x 0.53 (sat 0.85) 0.179 / 10.2,
## 1.1 x 0.34 (sat 1) 0.157 / 11.1 but grey, flat faces; 1.6 kept (the gain holds a mid-grey texture where it was).
const ALBEDO_GAMMA := 1.6
const ALBEDO_GAIN := 0.53
static var albedo_gamma := float(OS.get_environment("QC_PED_ALBEDO_GAMMA")) if OS.has_environment("QC_PED_ALBEDO_GAMMA") else ALBEDO_GAMMA
static var albedo_gain := float(OS.get_environment("QC_PED_ALBEDO_GAIN")) if OS.has_environment("QC_PED_ALBEDO_GAIN") else ALBEDO_GAIN

## Perf round 10: with the round-12 light() a shader's diffuse render mode is ignored (Godot runs the light()
## function instead of its built-in diffuse / specular), so the skin and cloth variants are one program: the
## shader caches key them as one (fewer variants to compile) and PedMerge puts skin and cloth in one surface.
static func skin_is_uniform() -> bool:
	return light_model == "gta"

static func _skin_key(skin: bool) -> bool:
	return skin and not skin_is_uniform()

## The skin weight of a material without a spec map (with one, its blue channel; see SSS_LO).
static func sss_default(desc: Dictionary) -> float:
	return 1.0 if bool(desc.get("skin", false)) and not desc.has("spec") else 0.0

static func ensure_global(g: String, type := RenderingServer.GLOBAL_VAR_TYPE_VEC3, value: Variant = Vector3.ZERO) -> void:
	if _registered_globals.has(g):
		return
	_registered_globals[g] = true
	RenderingServer.global_shader_parameter_add(g, type, value)

## First-person body (VrBody): the player's own body is seen from inside it. Its
## materials use a variant that discards the fragments of the neck, collar and
## shoulders near the eyes (global qc_fp_eye: xyz = the HMD's world position, w =
## radius, 0 = off): within w of the eye and more than FP_CLIP_BELOW below it,
## so hands raised to the face stay drawn, and not more than FP_CLIP_AHEAD ahead of
## the eye along the view's level forward, so arms raised in front of the face
## stay drawn (the 10-14 headset video: aiming, the cuffs and forearms within the
## radius were cut into white torn shapes; the neck and collar sit 0.22 m behind
## the eyes, VrBody.NECK_BACK_FIRST_PERSON). Only this variant has a discard (the
## other peds keep early depth testing).
const FP_EYE_GLOBAL := "qc_fp_eye"
const FP_CLIP_BELOW := 0.04
const FP_CLIP_AHEAD := 0.12
## Combat round 7 (the 10-20 17:45 playtest, 4:27-4:31: walking while aiming the upper arm rose into the clip and was
## drawn as an open sleeve in front of the view): the arms are never clipped. VrBodyIK sets, per side, the shoulder
## (xyz; w = the sleeve's radius, 0 = off), the elbow and the wrist (world space, after the arm solve); fragments
## within the radius of the arm from FP_ARM_FROM of the upper arm on stay drawn. The game's first-person view draws
## the arms whole (its camera sits clear of them).
const FP_ARM_GLOBALS := ["qc_fp_arm_l0", "qc_fp_arm_l1", "qc_fp_arm_l2", "qc_fp_arm_r0", "qc_fp_arm_r1", "qc_fp_arm_r2"]
const FP_ARM_RADIUS := 0.085
const FP_ARM_FROM := 0.15

## GDScript mirror of the variant's discard (checks): whether a world point `p` of the player's body is not drawn,
## for the eye `eye` (xyz, w radius), the view's forward `fwd` and the arms [[shoulder, elbow, wrist, radius] x 2].
static func fp_discarded(p: Vector3, eye: Vector4, fwd: Vector3, arms: Array) -> bool:
	var d := p - Vector3(eye.x, eye.y, eye.z)
	var f := Vector3(fwd.x, 0.0, fwd.z) + Vector3(1e-5, 0.0, 0.0)
	if not (eye.w > 0.0 and d.y < -FP_CLIP_BELOW and d.length() < eye.w and d.dot(f.normalized()) < FP_CLIP_AHEAD):
		return false
	for arm in arms:
		var r: float = arm[3]
		if r <= 0.0:
			continue
		var a: Vector3 = (arm[0] as Vector3).lerp(arm[1], FP_ARM_FROM)
		if _seg_dist(p, a, arm[1]) < r or _seg_dist(p, arm[1], arm[2]) < r:
			return false
	return true

static func _seg_dist(p: Vector3, a: Vector3, b: Vector3) -> float:
	var ab := b - a
	var t := clampf((p - a).dot(ab) / maxf(ab.dot(ab), 1e-6), 0.0, 1.0)
	return p.distance_to(a + ab * t)

static func shader_code(mode: String, skin: bool, double_sided: bool, gta_ambient := false, fp_clip := false) -> String:
	var rm := PackedStringArray()
	if gta_ambient:
		rm.append("ambient_light_disabled")
	rm.append("cull_disabled" if double_sided else "cull_back")
	rm.append("diffuse_lambert_wrap" if skin else "diffuse_lambert")
	rm.append("specular_schlick_ggx")
	if mode == "blend":
		rm.append("depth_draw_opaque")
	elif mode == "hair" and hair_mode == "blend":
		rm.append("depth_prepass_alpha")
	elif mode == "hair" and hair_mode == "a2c":
		rm.append("alpha_to_coverage")
	var s := "shader_type spatial;\nrender_mode %s;\n" % ", ".join(rm)
	s += """
uniform sampler2D albedo_tex : %ALBHINT%filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D spec_tex : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool has_normal = false;
uniform bool has_spec = false;
uniform float bumpiness = 1.0;
uniform float spec_intensity = 0.1;
uniform float roughness_value = 0.5;
uniform float spec_falloff = 50.0;
uniform vec3 spec_mask = vec3(1.0, 0.0, 0.0);
uniform float alpha_cut = 0.33;
uniform float mip_bias = 0.0;
uniform float albedo_sat = 1.0;
uniform float sheen_k = 0.0;
uniform float sss_default = 0.0;
%GLOBALS%%FPGLOBAL%
uniform vec3 cloth_swing = vec3(0.0);
%VARYINGS%void vertex() {
	// round 11: simulated cloth panels (vertex colour alpha < 1: 1 - a = 0 at the waist .. 1 at the hem)
	// swing back against the travel (z), out to their own side (x) and up (y) by cloth_swing (model space)
	float cw = 1.0 - COLOR.a;
	if (cw > 0.01) {
		VERTEX += vec3(sign(VERTEX.x) * cloth_swing.x, cloth_swing.y, cloth_swing.z) * cw * cw;
	}
}
void fragment() {
%FPCLIP%	vec4 a = texture(albedo_tex, UV, mip_bias);
	vec3 alb = %ALBEXPR%;
	ALBEDO = mix(vec3(dot(alb, vec3(0.2126, 0.7152, 0.0722))), alb, albedo_sat);
	if (has_normal) {
		NORMAL_MAP = texture(normal_tex, UV, mip_bias).rgb;
		NORMAL_MAP_DEPTH = bumpiness;
	}
	float rough = roughness_value;
	float s = 1.0;
	float sss = sss_default;
	if (has_spec) {
		// spec map: intensity = rgb . specMapIntMask (red by default), glossiness in green:
		// Blinn-Phong exponent = specularFalloffMult * green -> GGX roughness; blue: the skin mask (round 12)
		vec3 sm = texture(spec_tex, UV, mip_bias).rgb;
		s = dot(sm, spec_mask);
		rough = sqrt(sqrt(2.0 / (spec_falloff * max(sm.g, 0.02) + 2.0)));
		sss = clamp((sm.b - %SSSLO%) * %SSSK%, 0.0, 1.0);
	}
	SPECULAR = clamp(s * spec_intensity * 0.5, 0.0, 1.0);  // 0.5 = Godot's 4 % dielectric F0 at full intensity
	ROUGHNESS = rough;
	METALLIC = 0.0;
%LIGHTFRAG%%AMBIENT%"""
	if gta_ambient:
		s = s.replace("%GLOBALS%", "global uniform vec3 ped_amb_down;\nglobal uniform vec3 ped_amb_up;\n")
		# hemisphere: sky ambient on upward faces, ground bounce on downward ones
		# hemisphere: sky ambient on upward faces, ground bounce on downward ones;
		# occluded by the vertex AO (colour 0 red: eye sockets, mouth, under the hair)
		s = s.replace("%AMBIENT%", "\tvec3 wn = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);\n" +
			"\tEMISSION = ALBEDO * mix(ped_amb_up, ped_amb_down, clamp(wn.y * 0.5 + 0.5, 0.0, 1.0)) * COLOR.r;\n" +
			# round 11: the ambient's specular part (Godot's ambient is off on peds, so its radiance never
			# reached them): the hemisphere along the reflection, x the material's own specular strength
			# (spec map x specularIntensityMult) x a Schlick-like rim, x sheen_k (fitted)
			"\tvec3 wv = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);\n" +
			"\tvec3 rr = reflect(-wv, wn);\n" +
			"\tfloat fr = 0.25 + 0.75 * pow(1.0 - clamp(dot(wn, wv), 0.0, 1.0), 5.0);\n" +
			"\tEMISSION += mix(ped_amb_up, ped_amb_down, clamp(rr.y * 0.5 + 0.5, 0.0, 1.0)) * clamp(s * spec_intensity, 0.0, 1.0) * fr * sheen_k * COLOR.r;\n")
	else:
		s = s.replace("%GLOBALS%", "").replace("%AMBIENT%", "")
	if fp_clip:
		var g := "global uniform vec4 %s;\n" % FP_EYE_GLOBAL
		for a in FP_ARM_GLOBALS:
			g += "global uniform vec4 %s;\n" % a
		# the distance from a point to the arm's segment from FP_ARM_FROM of the upper arm (clear of the shoulder's
		# own torso skin) through the elbow to the wrist
		g += "float fp_seg(vec3 p, vec3 a, vec3 b) {\n\tvec3 ab = b - a;\n\tfloat t = clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-6), 0.0, 1.0);\n\treturn length(p - a - ab * t);\n}\n"
		g += "bool fp_arm(vec3 p, vec4 s, vec4 e, vec4 w) {\n\tif (s.w <= 0.0) { return false; }\n" + \
			("\tvec3 a = mix(s.xyz, e.xyz, %.3f);\n" % FP_ARM_FROM) + \
			"\treturn fp_seg(p, a, e.xyz) < s.w || fp_seg(p, e.xyz, w.xyz) < s.w;\n}\n"
		s = s.replace("%FPGLOBAL%", g)
		s = s.replace("%FPCLIP%", ("\tvec3 fp_w = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;\n\tvec3 fp_d = fp_w - %s.xyz;\n" % FP_EYE_GLOBAL) +
			"\tvec3 fp_f = -INV_VIEW_MATRIX[2].xyz;\n\tfp_f.y = 0.0;\n" +
			("\tif (%s.w > 0.0 && fp_d.y < -%.3f && length(fp_d) < %s.w && dot(fp_d, normalize(fp_f + vec3(1e-5, 0.0, 0.0))) < %.3f\n" % [FP_EYE_GLOBAL, FP_CLIP_BELOW, FP_EYE_GLOBAL, FP_CLIP_AHEAD]) +
			("\t\t&& !fp_arm(fp_w, %s, %s, %s) && !fp_arm(fp_w, %s, %s, %s)) { discard; }\n" % FP_ARM_GLOBALS))
	else:
		s = s.replace("%FPGLOBAL%", "").replace("%FPCLIP%", "")
	if mode == "cutout":
		s += "\tALPHA = a.a;\n\tALPHA_SCISSOR_THRESHOLD = alpha_cut;\n"
	elif mode == "hair" and hair_mode == "a2c":
		s += _hair_a2c("a.a", "albedo_tex")
	elif mode == "hair" and hair_mode != "blend":
		s += "\tALPHA = a.a;\n\tALPHA_HASH_SCALE = 1.0;\n"
	elif mode == "blend" or mode == "hair":
		s += "\tALPHA = a.a;\n"
	s += "}\n"
	return _finish(s)

## Round 12: alpha-tested hair with alpha to coverage (HAIR_MODE): the alpha raised per mip level (coverage
## kept at a distance), the cut sharpened by its screen derivatives.
static func _hair_a2c(alpha: String, tex: String, size_expr := "") -> String:
	var sz := size_expr if size_expr != "" else "vec2(textureSize(%s, 0))" % tex
	return ("\tvec2 h_uv = UV * %s;\n" % sz) + \
		"\tfloat h_lod = max(0.0, 0.5 * log2(max(max(dot(dFdx(h_uv), dFdx(h_uv)), dot(dFdy(h_uv), dFdy(h_uv))), 1e-8)));\n" + \
		("\tALPHA = clamp(%s * (1.0 + %s * h_lod), 0.0, 1.0);\n" % [alpha, _f(hair_mip_k)]) + \
		("\tALPHA_SCISSOR_THRESHOLD = %s;\n\tALPHA_ANTIALIASING_EDGE = %s;\n\tALPHA_TEXTURE_COORDINATE = h_uv;\n" % [_f(hair_cut), _f(hair_cut)])

static func _f(v: float) -> String:
	var t := "%.5f" % v
	return t

## Round 12: the template's light-model tokens. "gta": a light() of the ped terms (see SKIN_SOFT): the surface
## normal and skin weight pass to it in varyings; "godot": the built-in diffuse / specular modes.
static func _finish(s: String) -> String:
	var raw := absf(albedo_gamma - 2.2) > 1e-4 or absf(albedo_gain - 1.0) > 1e-4
	s = s.replace("%ALBHINT%", "" if raw else "source_color, ")
	s = s.replace("%ALBEXPR%", ("pow(max(a.rgb, vec3(0.0)), vec3(%s)) * %s" % [_f(albedo_gamma), _f(albedo_gain)]) if raw else "a.rgb")
	s = s.replace("%SSSLO%", _f(SSS_LO)).replace("%SSSK%", _f(1.0 / (SSS_HI - SSS_LO)))
	if light_model != "gta":
		return s.replace("%VARYINGS%", "").replace("%LIGHTFRAG%", "")
	s = s.replace("%VARYINGS%", LIGHT_VARYINGS)
	s = s.replace("%LIGHTFRAG%", LIGHT_FRAG)
	return s + _light_fn()

const LIGHT_VARYINGS := "varying vec3 v_ngeo;\nvarying float v_sss;\nvarying float v_f0;\n"
const LIGHT_FRAG := "\tv_ngeo = NORMAL;\n\tv_sss = sss;\n\tv_f0 = 0.16 * SPECULAR * SPECULAR;\n"

static func _light_fn() -> String:
	var w := SKIN_WRAP * skin_wrap_k
	return """
void light() {
	// diffuse: the skin's softened normal and per-channel wrap (v_sss 0: Lambert on the normal map)
	vec3 nd = normalize(mix(NORMAL, normalize(v_ngeo), v_sss * %SOFT%));
	vec3 w = v_sss * vec3(%WR%, %WG%, %WB%);
	vec3 dif = clamp((vec3(dot(nd, LIGHT)) + w) / (1.0 + w), 0.0, 1.0);
	DIFFUSE_LIGHT += dif * ATTENUATION * LIGHT_COLOR / PI;
	// specular: Godot's GGX (D_GGX, the correlated Smith approximation, Schlick F) on the full normal map
	float ndl = clamp(dot(NORMAL, LIGHT), 0.0, 1.0);
	if (ndl > 0.0 && v_f0 > 0.0) {
		vec3 h = normalize(LIGHT + VIEW);
		float ndv = clamp(dot(NORMAL, VIEW), 1e-4, 1.0);
		float ndh = clamp(dot(NORMAL, h), 0.0, 1.0);
		float ldh = clamp(dot(LIGHT, h), 0.0, 1.0);
		float al = ROUGHNESS * ROUGHNESS;
		float k = al / (1.0 - ndh * ndh + ndh * ndh * al * al);
		float d = k * k / PI;
		float vis = 0.5 / mix(2.0 * ndl * ndv, ndl + ndv, al);
		float f90 = clamp(50.0 * v_f0, 0.0, 1.0);
		float f = v_f0 + (f90 - v_f0) * pow(1.0 - ldh, 5.0);
		SPECULAR_LIGHT += ndl * d * vis * f * ATTENUATION * LIGHT_COLOR * SPECULAR_AMOUNT;
	}
}
""".replace("%SOFT%", _f(skin_soft)).replace("%WR%", _f(w.x)).replace("%WG%", _f(w.y)).replace("%WB%", _f(w.z))

## Perf round 7: the shader of a merged ped surface (PedMerge: up to n components, the vertex's slot in UV2.x).
## The same terms as shader_code(), per slot: each slot's samplers and parameters, selected per pixel. Textures
## are sampled with textureGrad on the surface's own UV derivatives x 2^mip_bias (the implicit LOD plus the bias
## of texture(..., bias)) so the selection branch keeps the same filtering.
## Perf round 8: mode "mixed" (PedMerge.mixed): slots of the opaque-pass modes (opaque, cutout, hashed hair) and
## both sidednesses in one surface: cull_disabled, per slot slot_ds (0: its back faces discarded, as cull_back
## left them undrawn) and slot_kind (0 opaque: alpha 1, which the alpha hash keeps; 1 cutout: discarded under
## alpha_cut, as ALPHA_SCISSOR; 2 hair: the alpha hash on the texture's alpha). The discards come after every
## texture read (the derivatives of a quad stay defined).
static func merged_shader_code(mode: String, skin: bool, double_sided: bool, n: int, gta_ambient := false) -> String:
	var mixed := mode == "mixed"
	var s := shader_code("opaque" if mixed else mode, skin, true if mixed else double_sided, gta_ambient, false)
	var head := s.substr(0, s.find("uniform sampler2D albedo_tex"))
	if mixed and hair_mode == "a2c":
		head = head.replace("render_mode ", "render_mode alpha_to_coverage, ")
	var gta_light := light_model == "gta"
	var raw := absf(albedo_gamma - 2.2) > 1e-4 or absf(albedo_gain - 1.0) > 1e-4
	var amb_start := s.find("\tvec3 wn = ")
	var amb := ""
	if gta_ambient and amb_start >= 0:
		var amb_end := s.find("\n", s.rfind("EMISSION +=")) + 1
		amb = s.substr(amb_start, amb_end - amb_start)
	var u := ""
	for i in n:
		u += "uniform sampler2D albedo_tex_%d : %sfilter_linear_mipmap_anisotropic, repeat_enable;\n" % [i, "" if raw else "source_color, "]
		u += "uniform sampler2D normal_tex_%d : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;\n" % i
		u += "uniform sampler2D spec_tex_%d : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;\n" % i
	u += """uniform float has_normal[%N%];
uniform float has_spec[%N%];
uniform float bumpiness[%N%];
uniform float spec_intensity[%N%];
uniform float roughness_value[%N%];
uniform float spec_falloff[%N%];
uniform vec3 spec_mask[%N%];
uniform float alpha_cut[%N%];
uniform float mip_bias[%N%];
uniform float albedo_sat[%N%];
uniform float sss_default[%N%];
uniform float sheen_k = 0.0;
""".replace("%N%", str(n))
	if mixed:
		u += "uniform float slot_ds[%d];\nuniform float slot_kind[%d];\n" % [n, n]
	if gta_ambient:
		u += "global uniform vec3 ped_amb_down;\nglobal uniform vec3 ped_amb_up;\n"
	u += """uniform vec3 cloth_swing = vec3(0.0);
varying flat int v_slot;
%VARYINGS%void vertex() {
	float cw = 1.0 - COLOR.a;
	if (cw > 0.01) {
		VERTEX += vec3(sign(VERTEX.x) * cloth_swing.x, cloth_swing.y, cloth_swing.z) * cw * cw;
	}
	v_slot = int(UV2.x + 0.5);
}
"""
	var pick := func(tex: String) -> String:
		var o := ""
		for i in n:
			o += ("\t%sif (ci == %d) { r = textureGrad(%s_%d, UV, gx, gy); }\n" % ["" if i == 0 else "else ", i, tex, i])
		return o
	var f := "void fragment() {\n\tint ci = clamp(v_slot, 0, %d);\n" % (n - 1)
	f += "\tfloat mb = exp2(mip_bias[ci]);\n\tvec2 gx = dFdx(UV) * mb;\n\tvec2 gy = dFdy(UV) * mb;\n"
	f += "\tvec4 r = vec4(0.0);\n" + pick.call("albedo_tex") + "\tvec4 a = r;\n"
	f += "\tvec3 alb = %s;\n" % (("pow(max(a.rgb, vec3(0.0)), vec3(%s)) * %s" % [_f(albedo_gamma), _f(albedo_gain)]) if raw else "a.rgb")
	f += "\tALBEDO = mix(vec3(dot(alb, vec3(0.2126, 0.7152, 0.0722))), alb, albedo_sat[ci]);\n"
	f += "\tif (has_normal[ci] > 0.5) {\n" + pick.call("normal_tex").indent("\t") + "\t\tNORMAL_MAP = r.rgb;\n\t\tNORMAL_MAP_DEPTH = bumpiness[ci];\n\t}\n"
	f += "\tfloat rough = roughness_value[ci];\n\tfloat s = 1.0;\n\tfloat sss = sss_default[ci];\n"
	f += "\tif (has_spec[ci] > 0.5) {\n" + pick.call("spec_tex").indent("\t") + "\t\tvec3 sm = r.rgb;\n\t\ts = dot(sm, spec_mask[ci]);\n"
	f += "\t\trough = sqrt(sqrt(2.0 / (spec_falloff[ci] * max(sm.g, 0.02) + 2.0)));\n"
	f += "\t\tsss = clamp((sm.b - %s) * %s, 0.0, 1.0);\n\t}\n" % [_f(SSS_LO), _f(1.0 / (SSS_HI - SSS_LO))]
	f += "\tSPECULAR = clamp(s * spec_intensity[ci] * 0.5, 0.0, 1.0);\n\tROUGHNESS = rough;\n\tMETALLIC = 0.0;\n"
	if gta_light:
		f += LIGHT_FRAG
	f += amb.replace("spec_intensity", "spec_intensity[ci]")
	if mixed:
		f += "\tfloat al = 1.0;\n\tif (slot_kind[ci] > 1.5) {\n\t\tal = a.a;\n\t} else if (slot_kind[ci] > 0.5 && a.a < alpha_cut[ci]) {\n\t\tdiscard;\n\t}\n"
		f += "\tif (!FRONT_FACING && slot_ds[ci] < 0.5) {\n\t\tdiscard;\n\t}\n"
		if hair_mode == "a2c":
			f += _tex_size_pick(n) + _hair_a2c("al", "", "tsz")
		else:
			f += "\tALPHA = al;\n\tALPHA_HASH_SCALE = 1.0;\n"
	elif mode == "cutout":
		f += "\tALPHA = a.a;\n\tALPHA_SCISSOR_THRESHOLD = alpha_cut[ci];\n"
	elif mode == "hair" and hair_mode == "a2c":
		f += _tex_size_pick(n) + _hair_a2c("a.a", "", "tsz")
	elif mode == "hair" and hair_mode != "blend":
		f += "\tALPHA = a.a;\n\tALPHA_HASH_SCALE = 1.0;\n"
	elif mode == "blend" or mode == "hair":
		f += "\tALPHA = a.a;\n"
	f += "}\n"
	u = u.replace("%VARYINGS%", LIGHT_VARYINGS if gta_light else "")
	return head + u + f + (_light_fn() if gta_light else "")

## the selected slot's albedo size (merged hair: ALPHA_TEXTURE_COORDINATE)
static func _tex_size_pick(n: int) -> String:
	var o := "\tvec2 tsz = vec2(1.0);\n"
	for i in n:
		o += "\t%sif (ci == %d) { tsz = vec2(textureSize(albedo_tex_%d, 0)); }\n" % ["" if i == 0 else "else ", i, i]
	return o

static func merged_shader(mode: String, skin: bool, double_sided: bool, n: int) -> Shader:
	skin = _skin_key(skin)
	var key := "merged%d/%s/%s/%s/%s/%s" % [n, mode, skin, double_sided, use_gta_ambient, hair_mode]
	_shader_mutex.lock()
	if not _shaders.has(key):
		if use_gta_ambient:
			for g in GLOBALS:
				ensure_global(g)
		var sh := Shader.new()
		sh.code = merged_shader_code(mode, skin, double_sided, n, use_gta_ambient)
		_shaders[key] = sh
	var out: Shader = _shaders[key]
	_shader_mutex.unlock()
	return out

## The material of a merged surface: descs = the slots' material descriptions in slot order (ped.json "materials").
static func build_merged(descs: Array, tex_dir: String) -> ShaderMaterial:
	var d0: Dictionary = descs[0]
	var mode := str(d0.get("mode", "opaque"))
	var ds0 := bool(d0.get("double_sided", false))
	var n := descs.size()
	# perf round 8: slots of several opaque-pass variants (PedMerge.mixed) take the mixed shader
	var mixed := false
	for d in descs:
		if str((d as Dictionary).get("mode", "opaque")) != mode or bool((d as Dictionary).get("double_sided", false)) != ds0:
			mixed = true
	var m := ShaderMaterial.new()
	m.shader = merged_shader("mixed" if mixed else mode, bool(d0.get("skin", false)), false if mixed else ds0, n)
	if mixed:
		var kinds := PackedFloat32Array()
		var dss := PackedFloat32Array()
		for d in descs:
			var md := str((d as Dictionary).get("mode", "opaque"))
			kinds.append(2.0 if md == "hair" else (1.0 if md == "cutout" else 0.0))
			dss.append(1.0 if bool((d as Dictionary).get("double_sided", false)) else 0.0)
		m.set_shader_parameter("slot_kind", kinds)
		m.set_shader_parameter("slot_ds", dss)
	var arr := {"has_normal": [], "has_spec": [], "bumpiness": [], "spec_intensity": [], "roughness_value": [], "spec_falloff": [],
		"spec_mask": [], "alpha_cut": [], "mip_bias": [], "albedo_sat": [], "sss_default": []}
	for i in n:
		var desc: Dictionary = descs[i]
		var sk := bool(desc.get("skin", false))
		if desc.has("diffuse"):
			m.set_shader_parameter("albedo_tex_%d" % i, load_texture(tex_dir.path_join(desc["diffuse"])))
		if desc.has("normal"):
			m.set_shader_parameter("normal_tex_%d" % i, load_texture(tex_dir.path_join(desc["normal"])))
		if desc.has("spec"):
			m.set_shader_parameter("spec_tex_%d" % i, load_texture(tex_dir.path_join(desc["spec"])))
		arr["has_normal"].append(1.0 if desc.has("normal") else 0.0)
		arr["has_spec"].append(1.0 if desc.has("spec") else 0.0)
		arr["bumpiness"].append(float(desc.get("bumpiness", 1.0)) * bump_k)
		arr["mip_bias"].append(mip_bias + (skin_mip_bias if sk else 0.0))
		arr["albedo_sat"].append(skin_sat if sk else cloth_sat)
		arr["sss_default"].append(sss_default(desc))
		arr["spec_intensity"].append(float(desc.get("spec_intensity", 0.1)) * (skin_spec_k if sk else spec_k))
		arr["roughness_value"].append(float(desc.get("roughness", 0.5)))
		arr["spec_falloff"].append(float(desc.get("spec_falloff", 50.0)))
		var mask: Array = desc.get("spec_mask", [1.0, 0.0, 0.0])
		arr["spec_mask"].append(Vector3(mask[0], mask[1], mask[2]))
		arr["alpha_cut"].append(0.33)
	for k in arr:
		if k == "spec_mask":
			m.set_shader_parameter(k, PackedVector3Array(arr[k]))
		else:
			m.set_shader_parameter(k, PackedFloat32Array(arr[k]))
	m.set_shader_parameter("sheen_k", sheen_k)
	if mode == "blend" or (mode == "hair" and hair_mode == "blend"):
		m.render_priority = 1
	return m

static var _hidden_mat: StandardMaterial3D
## An invisible material (layers left out).
static func hidden() -> StandardMaterial3D:
	if _hidden_mat == null:
		_hidden_mat = StandardMaterial3D.new()
		_hidden_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_hidden_mat.albedo_color = Color(0, 0, 0, 0)
	return _hidden_mat

## gta_ambient: the variant asked for (12-24: a worker must not flip use_gta_ambient to warm the other one)
static func shader_for(mode: String, skin: bool, double_sided: bool, fp_clip := false, gta_ambient := use_gta_ambient) -> Shader:
	var key := "%s/%s/%s/%s/%s/%s" % [mode, skin, double_sided, gta_ambient, fp_clip, hair_mode]
	_shader_mutex.lock()
	if not _shaders.has(key):
		if gta_ambient:
			for g in GLOBALS:
				ensure_global(g)
		if fp_clip:
			ensure_global(FP_EYE_GLOBAL, RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4.ZERO)
			for a in FP_ARM_GLOBALS:
				ensure_global(a, RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4.ZERO)
		var sh := Shader.new()
		sh.code = shader_code(mode, skin, double_sided, gta_ambient, fp_clip)
		_shaders[key] = sh
	var out: Shader = _shaders[key]
	_shader_mutex.unlock()
	return out

## Stability (10-14 "slows down when peds load in"): the first material of each shader variant compiled the
## shader on the main thread when an outfit was committed (50-160 ms each on the desktop proxy, several times
## that on the headset). warm_variants() compiles every ambient variant (mode x skin x double-sided) on the
## ped preloader's worker before any outfit commits; prepare_globals() first, on the main thread.
static var _shader_mutex := Mutex.new()
static var _warm_keep: Array = []
const WARM_MODES := ["opaque", "cutout", "blend", "hair"]

static func prepare_globals() -> void:
	if use_gta_ambient or cut_warm():
		for g in GLOBALS:
			ensure_global(g)

## 12-24: a cutscene lights its peds with the GTA ambient (CutsceneLighting.begin), another variant of each ped shader:
## the first one of a session made them, and all their pipelines, in play (pro_mcs_1: 250 ms + a 4.4 s frame on the
## headset). They are made here with the others, and PipelineWarmup draws CUT_SURFACES. Only with the cutscenes' data in;
## not the merged variants (cutscene actors are ScriptPeds, never merged). QC_OLD_CUT_PED_WARM=1: as before.
static var OLD_CUT_WARM := OS.get_environment("QC_OLD_CUT_PED_WARM") == "1"
const CUT_DATA := "res://gamedata/cutscenes/pro_mcs_1/scene.json"   ## (the story's first)

## What the 338 exported ped models' outfit surfaces are: [mode, skin, double sided, tangents, second UV set]. The far
## LODs of the opaque ones have neither tangents nor UV2, another vertex format. (The animals' cutout fur, 7 surfaces,
## and Mr K's blend without UV2 are left to their first draw.)
const CUT_SURFACES := [["opaque", false, false, true, true], ["opaque", true, false, true, true],
	["hair", false, true, true, false], ["blend", false, true, true, true],
	["opaque", false, false, false, false], ["opaque", true, false, false, false]]

static func cut_warm() -> bool:
	return not OLD_CUT_WARM and FileAccess.file_exists(CUT_DATA)

## lead 11-03 (load-screen deadlock): the ped preload worker's current step, for the stall watchdog's dump
static var worker_crumb := ""

static func warm_variants() -> void:
	for mode in WARM_MODES:
		for skin in [false, true]:
			for ds in [false, true]:
				var m := ShaderMaterial.new()
				worker_crumb = "warm shader_for %s/%s/%s" % [mode, skin, ds]
				var sh := shader_for(mode, skin, ds, false)
				worker_crumb = "warm set_shader %s/%s/%s" % [mode, skin, ds]
				m.shader = sh
				worker_crumb = "warm keep %s/%s/%s" % [mode, skin, ds]
				_shader_mutex.lock()
				_warm_keep.append(m)
				_shader_mutex.unlock()
	# perf round 7: the merged high-LOD variants the outfits use (PedMerge; survey of the 98 outfits: opaque cloth
	# x 2-4 components, hair x 2, skin x 2)
	for v in WARM_MERGED:
		var mm := ShaderMaterial.new()
		worker_crumb = "warm merged %s" % str(v)
		mm.shader = merged_shader(v[0], v[1], v[2], v[3])
		worker_crumb = "warm merged done %s" % str(v)
		_shader_mutex.lock()
		_warm_keep.append(mm)
		_shader_mutex.unlock()
	if cut_warm() and not use_gta_ambient:
		for v in CUT_SURFACES + [["cutout", true, true], ["cutout", false, true]]:
			worker_crumb = "warm cutscene %s" % str(v)
			var cm := ShaderMaterial.new()
			cm.shader = shader_for(v[0], v[1], v[2], false, true)
			_shader_mutex.lock()
			_warm_keep.append(cm)
			_shader_mutex.unlock()

const WARM_MERGED := [["opaque", false, false, 2], ["opaque", false, false, 3], ["opaque", false, false, 4],
	# (12-23) the cops' and sheriffs' outfits merge to 5, two of the crowd's too, a_m_y_beach_02/0 to 6: made in play, 82-85 ms
	["opaque", false, false, 5], ["opaque", false, false, 6],
	["mixed", false, false, 2], ["mixed", false, false, 3], ["mixed", false, false, 4], ["mixed", true, false, 2],
	["hair", false, true, 2], ["opaque", true, false, 2],
	# perf round 10 (PedMerge.shared_skin): skin and cloth in one mixed surface, up to 8 components
	["mixed", false, false, 5], ["mixed", false, false, 6], ["mixed", false, false, 7], ["mixed", false, false, 8]]

## Loads a texture written by the exporter: the imported (compressed) resource
## when Godot has imported gamedata/, else the PNG at runtime (desktop tools).
static func load_texture(path: String) -> Texture2D:
	if _textures.has(path):
		return _textures[path]
	if OS.has_feature("template"):
		push_warning("[peds] texture loaded on the main thread (not preloaded): %s" % path)
	var tex: Texture2D = null
	# imported (VRAM compressed + mipmaps: converter writes the .import files);
	# QC_PED_RUNTIME_TEX=1 forces the runtime PNG fallback (comparisons)
	if ResourceLoader.exists(path) and OS.get_environment("QC_PED_RUNTIME_TEX") != "1":
		tex = load(path) as Texture2D
	if tex == null:
		if OS.has_feature("template"):
			push_warning("ped texture not imported, decoding the PNG at runtime: " + path)
		var img := Image.load_from_file(ProjectSettings.globalize_path(path))
		if img == null or img.is_empty():
			push_warning("ped texture missing: " + path)
			return null
		img.generate_mipmaps()
		tex = ImageTexture.create_from_image(img)
	_textures[path] = tex
	return tex

static func build(desc: Dictionary, tex_dir: String, fp_clip := false) -> ShaderMaterial:
	var mode := str(desc.get("mode", "opaque"))
	var m := ShaderMaterial.new()
	var tsf := Time.get_ticks_usec()
	m.shader = shader_for(mode, bool(desc.get("skin", false)), bool(desc.get("double_sided", false)), fp_clip)
	if fp_clip:
		m.set_meta(&"qc_fp_clip", true)   # (tests: the first-person variant asked for)
	FrameProbe.add("mat.shader", Time.get_ticks_usec() - tsf)
	if desc.has("diffuse"):
		m.set_shader_parameter("albedo_tex", load_texture(tex_dir.path_join(desc["diffuse"])))
	if desc.has("normal"):
		m.set_shader_parameter("normal_tex", load_texture(tex_dir.path_join(desc["normal"])))
		m.set_shader_parameter("has_normal", true)
	if desc.has("spec"):
		m.set_shader_parameter("spec_tex", load_texture(tex_dir.path_join(desc["spec"])))
		m.set_shader_parameter("has_spec", true)
	m.set_shader_parameter("bumpiness", float(desc.get("bumpiness", 1.0)) * bump_k)
	m.set_shader_parameter("mip_bias", mip_bias + (skin_mip_bias if bool(desc.get("skin", false)) else 0.0))
	m.set_shader_parameter("albedo_sat", skin_sat if bool(desc.get("skin", false)) else cloth_sat)
	m.set_shader_parameter("sss_default", sss_default(desc))
	m.set_shader_parameter("sheen_k", sheen_k)
	m.set_shader_parameter("spec_intensity", float(desc.get("spec_intensity", 0.1)) * (skin_spec_k if bool(desc.get("skin", false)) else spec_k))
	m.set_shader_parameter("roughness_value", float(desc.get("roughness", 0.5)))
	m.set_shader_parameter("spec_falloff", float(desc.get("spec_falloff", 50.0)))
	var mask: Array = desc.get("spec_mask", [1.0, 0.0, 0.0])
	m.set_shader_parameter("spec_mask", Vector3(mask[0], mask[1], mask[2]))
	if mode == "blend" or (mode == "hair" and hair_mode == "blend"):
		m.render_priority = 1
	return m
