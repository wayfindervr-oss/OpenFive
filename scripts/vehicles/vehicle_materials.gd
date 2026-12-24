class_name VehicleMaterials
extends RefCounted
## Materials for exported vehicles (gamedata/vehicles/<model>/vehicle.json
## "materials", converter/gta5/vehexport.py).
##
## One self-contained spatial shader per (mode, kind) (no #include: includes
## did not resolve on the headset), generated from a template. Inputs follow
## the GTA vehicle shaders:
##   DiffuseSampler (alpha = coverage on glass / lights / decals),
##   BumpSampler (tangent-space XY, Z rebuilt at export) x bumpiness,
##   SpecSampler (rgb . specMapIntMask) x specularIntensityMult, glossiness
##     from specularFalloffMult (Blinn-Phong exponent -> GGX roughness),
##   specularFresnel, reflectivePower (as a clear-coat layer on paint),
##   DirtSampler + DirtColor x the vehicle's dirt level,
##   paint: matDiffuseColor.y = 1-based slot in the carvariations colour list
##     (primary, secondary, pearl, wheel, interior, dashboard); the slot's
##     carcols colour multiplies the diffuse (paint shaders and door shuts),
##   vertex colour 0 red = ambient occlusion (not on light / glass shaders),
##   emissiveMultiplier on vehicle_lightsemissive / dash shaders, lit only
##     when the vehicle's lights are on (all light ids together: the per-light
##     ids are not decoded yet).
## Not reproduced: metallic flake / pearlescent layer (carcols MetallicSettings),
## livery choice (DiffuseSampler2 is the texture the drawable names; see
## diffuse2_strength), licence plate text, dirt normal maps, damage
## (vehicle deformation), snow / wet environment effects (*_enveff),
## script render targets (dials).

## Headset debugging: `--veh-env=KEY=VAL,KEY2=VAL` (command line or
## questcity_args.txt) sets those environment variables before the first
## vehicle is built, so every QC_* switch of the vehicle code (QC_VEH_MATDBG,
## QC_VEH_PROBE=0, QC_PROBE_UP ...) can be tried on the Quest, where no
## environment can be passed.
static var _arg_env_done := false

static func apply_arg_env() -> void:
	if _arg_env_done:
		return
	_arg_env_done = true
	var args := OS.get_cmdline_user_args()
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.root != null and tree.root.has_node("Game"):
		args += load("res://scripts/world/quest_world.gd").extra_args()
	for a in args:
		if a.begins_with("--veh-env="):
			for kv in a.trim_prefix("--veh-env=").split(",", false):
				var p := kv.split("=", true, 1)
				if p.size() == 2:
					OS.set_environment(p[0], p[1])
					print("[vehicle] env %s=%s (from --veh-env)" % [p[0], p[1]])

## Livery round (11-16: the parked polmav on the Vespucci pad drew plain white). DiffuseSampler2 carries two kinds of
## texture: the shared rust layer (vehicle_generic_worn_rst*, the fitted "worn" strength, 0.4) and the model's own
## livery (<model>_sign_N, *_livery*, decals ...). Every layer went over the paint at the rust's 0.4, so an opaque
## livery (polmav_sign_1, policenew_sign_1: DXT1, alpha 255 everywhere) showed at 40 %: the black lower body and the
## POLICE lettering faded to a near-white grey. Now a livery covers by its own alpha (strength 1), as the game's
## paint shaders blend the second diffuse; the rust keeps the fitted 0.4. QC_OLD_LIVERY_K=1: every layer at 0.4.
static var OLD_LIVERY_K := OS.get_environment("QC_OLD_LIVERY_K") == "1"

## How strongly a material's DiffuseSampler2 texture `tex` covers the paint (x its alpha).
static func diffuse2_strength(tex: String) -> float:
	# (the shared vehicle_generic_* layers keep the fitted strength: the rust, and asea2 / policeold's opaque
	# vehicle_generic_detail2, which at full strength would replace their paint; not checked against the game)
	if OLD_LIVERY_K or tex.get_file().to_lower().begins_with("vehicle_generic_"):
		return float(tuning()["worn"])
	return 1.0

static var _shaders: Dictionary = {}
static var _textures: Dictionary = {}
## GTA ambient (as the peds', PedMaterials.use_gta_ambient): Godot's sky
## ambient off, the timecycle's natural ambient hemisphere instead (globals
## ped_amb_down / ped_amb_up, written by update_ambient() / PedLight), x the
## vertex AO. On wherever a QuestEnvironment runs (GtaVehicleModel turns it
## on before building materials). Off: Godot's ambient (stage captures).
static var use_gta_ambient := false
## vehicles carry a reflection probe (GtaVehicle) in the Quest world
static var use_probe := false
## the camera-centred reflection map is in use (VehicleReflectionMap; vehicles round 25)
static var use_rmap := false
const GLOBALS := ["ped_amb_down", "ped_amb_up", "veh_env_sky", "veh_env_mid", "veh_env_ground"]
## The reflection map's globals (VehicleReflectionMap): six cube faces and
## veh_rmap_par (x: on). rmap() picks the face of a world direction as the map's
## cameras are set up (+X, -X, +Y, -Y, +Z, -Z; the faces are sRGB-encoded
## frames, linearised here); rmap_graded() is what paint, glass and chrome
## reflect: the scenery below and at the horizon pulled towards neutral grey and
## dimmed (the game's map holds low-detail, evenly lit scenery), the sky as is.
const RMAP_GLOBALS := ["veh_rmap_0", "veh_rmap_1", "veh_rmap_2", "veh_rmap_3", "veh_rmap_4", "veh_rmap_5"]
const RMAP_GLSL := """global uniform sampler2D veh_rmap_0 : filter_linear;
global uniform sampler2D veh_rmap_1 : filter_linear;
global uniform sampler2D veh_rmap_2 : filter_linear;
global uniform sampler2D veh_rmap_3 : filter_linear;
global uniform sampler2D veh_rmap_4 : filter_linear;
global uniform sampler2D veh_rmap_5 : filter_linear;
global uniform vec4 veh_rmap_par;
uniform float rmap_k = 1.0;        // FITTED: the map's overall level in the reflections
uniform float rmap_scene = 0.5;    // FITTED: the scenery's level (at / below the horizon)
uniform float rmap_sat = 0.3;      // FITTED: the scenery's saturation (0 grey)
uniform float rmap_mirror = 0.6;   // FITTED: mirror reflectance
uniform float rmap_rim = 0.2;      // FITTED: alloy rims' reflectance
uniform float rmap_f0 = 0.08;      // FITTED: paint / glass reflectance at normal incidence with the map
uniform float rmap_sky = 0.5;      // FITTED: the sky fallback's level with the map (it draws no sky)
vec4 _rmap_face(sampler2D t, vec3 d, vec3 f, vec3 u) {
	vec3 rt = cross(f, u);
	float z = max(dot(d, f), 1e-4);
	vec2 uv = vec2(dot(d, rt) / z * 0.5 + 0.5, 0.5 - dot(d, u) / z * 0.5);
	vec4 c = texture(t, clamp(uv, vec2(0.002), vec2(0.998)));
	return vec4(pow(c.rgb, vec3(2.2)), c.a);
}
vec4 rmap(vec3 d) {
	vec3 ad = abs(d);
	if (ad.x >= ad.y && ad.x >= ad.z) {
		return d.x > 0.0 ? _rmap_face(veh_rmap_0, d, vec3(1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0)) : _rmap_face(veh_rmap_1, d, vec3(-1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0));
	}
	if (ad.y >= ad.z) {
		return d.y > 0.0 ? _rmap_face(veh_rmap_2, d, vec3(0.0, 1.0, 0.0), vec3(0.0, 0.0, 1.0)) : _rmap_face(veh_rmap_3, d, vec3(0.0, -1.0, 0.0), vec3(0.0, 0.0, -1.0));
	}
	return d.z > 0.0 ? _rmap_face(veh_rmap_4, d, vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 0.0)) : _rmap_face(veh_rmap_5, d, vec3(0.0, 0.0, -1.0), vec3(0.0, 1.0, 0.0));
}
// fb: the shader's own fallback (sky gradient above, neutral ground below) where
// the map holds no scenery (alpha 0; the map's world draws no sky)
vec3 rmap_graded(vec3 d, vec3 fb) {
	vec4 m = rmap(d);
	vec3 c = m.rgb;
	float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
	vec3 scene = mix(vec3(l), c, rmap_sat) * rmap_scene;
	return mix(fb, mix(scene, c, smoothstep(0.02, 0.2, d.y)), m.a) * rmap_k;
}
"""
static var _amb_frame := -1

const PAINT_SLOTS := ["primary", "secondary", "pearl", "wheel", "interior", "dashboard"]

static func shader_code(mode: String, emissive: bool, gta_ambient := false) -> String:
	var rm := PackedStringArray()
	# Godot's sky ambient stays on for the diffuse; its specular (the radiance map)
	# is off (SPECULAR / METALLIC 0): the Quest sky's radiance holds only the warm
	# ambient hemisphere, which gave black paint an olive sheen (critics r2 / r3).
	# Direct light: our light() with GTA's Blinn-Phong (specularIntensityMult x
	# spec map, specularFalloffMult exponent); reflections: the street environment.
	rm.append("cull_back" if mode == "opaque" else "cull_disabled")
	if mode == "blend":
		# QC_VEH_GLASS_SHADOW=1 (round 26 test): blended surfaces write depth (and cast sun shadows)
		rm.append("depth_draw_always" if OS.get_environment("QC_VEH_GLASS_SHADOW") == "1" else "depth_draw_opaque")
	var s := "shader_type spatial;\nrender_mode %s;\n" % ", ".join(rm)
	s += """
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap, repeat_enable;
uniform sampler2D spec_tex : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform sampler2D dirt_tex : hint_default_black, filter_linear_mipmap, repeat_enable;
uniform sampler2D diffuse2_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D font_tex : hint_default_black, filter_linear_mipmap, repeat_enable;
uniform sampler2D font_normal_tex : hint_normal, filter_linear_mipmap, repeat_enable;
uniform bool has_font_normal = false;
uniform bool has_albedo = true;
uniform bool has_normal = false;
uniform bool has_spec = false;
uniform bool has_dirt = false;
// the body's mud map (vehicle_genericmud_car) is laid out over the second UV set (UV2); UV0 tiles the paint's flake / spec
// 40-80 times over the body, and the mud sampled there drew dense horizontal stripes on dark paint (10-20 headset 3:08)
uniform bool dirt_uv2 = false;
uniform bool has_diffuse2 = false;
uniform float worn_k = 1.0;        // FITTED: strength of the worn / rust layer (DiffuseSampler2 of vehicle_paint6)
uniform bool use_vertex_ao = true;
uniform vec3 paint_color : source_color = vec3(1.0);
uniform float bumpiness = 1.0;
uniform float spec_intensity = 0.2;
uniform float spec_falloff = 100.0;
uniform float spec_fresnel = 0.75;
uniform vec3 spec_mask = vec3(1.0, 0.0, 0.0);
uniform float spec_scale = 1.0;     // FITTED: GTA spec intensity -> our Blinn-Phong scale
uniform float metal_k = 0.0;        // FITTED: spec map -> mirror-like chrome (rims, trim, exhausts)
uniform float env_refl = 0.0;
uniform float reflective_k = 0.0;   // reflectivePower of the material (paint 0.45, glass 0.5-1)       // FITTED: street reflection on paint / glass
uniform float glass_alpha = 1.0;    // FITTED: glass coverage scale
uniform float dash_dim = 1.0;
uniform float albedo_bias = 0.0;    // text round 2 (11-08): mip bias of the albedo fetch (the dial faces / the dials render target)
uniform float probe_refl = 0.0;     // FITTED: reflection-probe (scene) reflection on paint
uniform float probe_rough = 0.08;   // FITTED: paint reflection sharpness
// wheels (vehicle_tire): the rim tile of the tyre atlas is its glossy texels
// (spec green > ~0.6; rubber, calipers and discs are matt). It takes the
// carvariations wheel colour and reflects like lacquered alloy: a dielectric
// (dark faces seen head on, a bright lip at grazing angles) with gloss from
// spec green, strength from spec red, plus a clear coat
uniform bool is_tire = false;
uniform vec3 rim_tint : source_color = vec3(1.0);
uniform float rim_spec = 1.0;       // FITTED: rim reflection strength (x spec red)
uniform float rim_coat = 1.0;       // FITTED: rim clear coat
// the atlas has two rim tiles: painted (spec b ~0.1, diffuse (77, 80, 85)) and
// polished (spec b ~0.86, diffuse (54, 59, 60)); models mix them (buffalo2
// painted, bagger polished, tailgater / infernus two-tone). Painted texels take
// the carvariations wheel colour (rim_paint 1: the colour itself, as a paint
// shader's white base), polished texels are chrome (rim_chrome x chrome_f0)
uniform float rim_paint = 0.0;      // FITTED
uniform float rim_chrome = 0.0;     // FITTED
uniform float wheel_ao = 1.0;       // FITTED: non-rim texels of the tyre atlas
uniform float rim_sun = 1.0;        // FITTED: rim sun-glint strength
// the machined lip / spoke edges: rim texels seen edge-on reflect as bright metal
// (the references' bright lip around dark faces); weight (1 - N.V)^rim_lip_pow
uniform float rim_lip = 0.0;        // FITTED
uniform float rim_lip_pow = 2.0;    // FITTED
// tyre rubber: dirt cover scale on vehicle_tire (dust greyed the bodhi2 tyres)
uniform float tyre_dirt = 1.0;      // FITTED
uniform float rim_gloss = 100.0;    // FITTED: rim sun-glint exponent
// unlit lamps (vehicle_lightsemissive with the lights off): the lens texture is
// the lit look; off, the game shows a darker smoked lens over the reflector
uniform float lamp_off = 1.0;       // FITTED
// mirror glass: the generic detail atlas' mirror tile is near-black diffuse
// (10, 10, 10) with spec (200, 190, 236) (rear-view and side mirrors, found
// with QC_VEH_MATDBG / QC_VEH_UVDBG); those texels are a mirror reflecting
// the scene's VehicleReflections probe (at the camera: in the driver's view a
// few decimetres from the mirrors)
uniform float mirror_f0 = 0.0;      // FITTED; 0 = off
uniform float clearcoat_k = 0.0;    // FITTED: paint clear coat (probe on)
// chrome from the spec map's blue channel (vehicle_mesh / vehicle_tire): the
// texels the references show as chrome (bike engine / frame / forks, rims,
// trim) are white-lavender in the spec map (r, g, b high); gloss-only plastic
// (grilles, window trim) is green (b low). Reflection = spec b x chrome_b,
// a neutral bright metal (chrome_f0) with gloss from spec g. 0 = off.
uniform float chrome_b = 0.0;       // FITTED
uniform vec3 dbg_col = vec3(0.0);
uniform float amb_ground = 1.0;     // FITTED: the ground-bounce (light_natural_amb_up) share on vehicles
uniform float amb_pow = 1.0;        // FITTED: sky share of the hemisphere ambient = (n.y / 2 + 1 / 2)^amb_pow
uniform float refl_ground = 1.0;    // FITTED: probe reflection of the ground (reflected ray below the horizon) on paint / glass
uniform float paint_sky = 0.0;      // FITTED: the sky's horizon colour in the paint's reflection (Schlick), with the probe on
uniform float mirror_rough = 0.0;   // FITTED
// the mirrors of the vehicle the camera sits in (within mirror_near m): the probe sits at
// the head there, so its street behind is the mirror's real content; the round-3 fit
// (0.45, sharp) instead of the headset's toned-down far values (2026-10-09: other cars'
// mirrors showed the world behind the player). Vehicles round 26.
uniform float mirror_near_f0 = 0.45;
uniform float mirror_near_rough = 0.0;
uniform float mirror_near = 3.0;
uniform float near_chrome = 0.3;    // FITTED (round 26): chrome reflection near the camera
uniform float spec_refl = -1.0;     // FITTED: paint reflectance (Godot SPECULAR, probe on); < 0 = from reflectivePower
uniform float chrome_f0 = 0.75;     // FITTED
uniform vec3 dirt_color : source_color = vec3(0.23, 0.22, 0.2);
uniform float dirt_level = 0.0;
uniform float burnt = 0.0;          // combat round 4: a blown-up vehicle (VehicleDamage.explode), 0..1
uniform vec3 burnt_color = vec3(0.0144);   // linear; GtaVehicleModel.set_burnt: vehicle_generic_burnt_int's mean
uniform float dirt_k = 1.5;         // FITTED: dirt map x dirt level -> dirt cover
uniform float emissive_mult = 0.0;
uniform float lights_on = 0.0;
// the lamps one by one (VehicleLamps): the lamp id in the vertex colour's alpha byte (lamp_ids: the
// vehicle_lightsemissive surfaces); lamp_main = head, tail, brake, reverse, lamp_ind = indicators left, right: per
// vehicle (instance uniforms: the materials are the model's, shared by every vehicle of it)
uniform bool lamp_ids = false;
instance uniform vec4 lamp_main = vec4(0.0);
instance uniform vec2 lamp_ind = vec2(0.0);
// vehicle effects round (11-05): the siren settings' head / tail light sequencers (SirenLights -> set_lamp_flash):
// head left, head right, tail left, tail right: > 0 the lamp at that level, < 0 dark, 0 the lamp's own level
instance uniform vec4 lamp_flash = vec4(0.0);
float lamp_flashed(float own, float f) {
	return f > 0.0 ? f : (f < 0.0 ? 0.0 : own);
}
float lamp_level(bool ids, float ca) {
	if (!ids) {
		return lights_on;
	}
	int id = int(ca * 255.0 + 0.5);
	if (id == 1) { return lamp_flashed(lamp_main.x, lamp_flash.x); }
	if (id == 2) { return lamp_flashed(lamp_main.x, lamp_flash.y); }
	if (id == 3) { return lamp_flashed(lamp_main.y, lamp_flash.z); }
	if (id == 4) { return lamp_flashed(lamp_main.y, lamp_flash.w); }
	if (id >= 9 && id <= 11) { return lamp_main.z; }
	if (id == 12 || id == 13) { return lamp_main.w; }
	if (id == 5 || id == 7) { return lamp_ind.x; }
	if (id == 6 || id == 8) { return lamp_ind.y; }
	return lights_on;
}
uniform float alpha_cut = 0.33;
// licence plate text (vehicle_licenseplate): text box in plate UV 0xB3C19D6B,
// font grid 0x4DADDE1A (16 x 4: 0-9 A-Z), 8 glyph cells; glyph codes 0..35
uniform bool is_plate = false;
uniform bool plate_uv2 = false;
uniform vec4 plate_box = vec4(0.043, 0.38, 0.945, 0.841);
uniform vec2 font_grid = vec2(16.0, 4.0);
uniform int plate_glyphs[8];
// distMapCenterVal (0x601E5D15): the glyph edge in the font's distance map;
// FontNormalScale (0x0572EB1B): the embossed letters' normal (x plate_emboss, FITTED)
uniform float dist_center = 0.5;
uniform float plate_aa = 1.0;
uniform float font_normal_scale = 1.0;
uniform vec3 plate_text_color : source_color = vec3(0.07, 0.07, 0.17);   // measured on the reference plates (LicensePlateFontTint is white; round 14: darker, less blue)
// deformation: up to 12 impact dents in the vehicle's frame
uniform vec4 dent_pos[12];
uniform vec4 dent_dir[12];
uniform int dent_count = 0;
instance uniform float deform_on = 1.0;
varying float v_spec;
varying float v_gloss;
// UV0 at full precision: the paint's spec / flake map tiles to UV0 values of 40-80
// (tailgater body 0..80); a reduced-precision interpolant (mobile GPUs) would step it
// by 1/16 of a tile there. A precaution (vehicles round 23), no visible change on the desktop
varying highp vec2 v_uv;
%GLOBALS%
void vertex() {
	v_uv = UV;
	if (deform_on > 0.5 && dent_count > 0) {
		// crumple: the push varies with a value noise of the vertex position (~12 cm
		// cells) between 0.35 and 1.35 of the dent's depth, plus a sideways ripple, so
		// panels fold instead of moving back as one smooth sheet (feel round: a
		// 13 cm smooth push of the whole nose read as no damage at all)
		vec3 cp = VERTEX * 8.0;
		vec3 ci = floor(cp);
		vec3 cf = fract(cp);
		cf = cf * cf * (3.0 - 2.0 * cf);
		float n000 = fract(sin(dot(ci, vec3(12.9898, 78.233, 37.719))) * 43758.5453);
		float n100 = fract(sin(dot(ci + vec3(1, 0, 0), vec3(12.9898, 78.233, 37.719))) * 43758.5453);
		float n010 = fract(sin(dot(ci + vec3(0, 1, 0), vec3(12.9898, 78.233, 37.719))) * 43758.5453);
		float n110 = fract(sin(dot(ci + vec3(1, 1, 0), vec3(12.9898, 78.233, 37.719))) * 43758.5453);
		float n001 = fract(sin(dot(ci + vec3(0, 0, 1), vec3(12.9898, 78.233, 37.719))) * 43758.5453);
		float n101 = fract(sin(dot(ci + vec3(1, 0, 1), vec3(12.9898, 78.233, 37.719))) * 43758.5453);
		float n011 = fract(sin(dot(ci + vec3(0, 1, 1), vec3(12.9898, 78.233, 37.719))) * 43758.5453);
		float n111 = fract(sin(dot(ci + vec3(1, 1, 1), vec3(12.9898, 78.233, 37.719))) * 43758.5453);
		float nz = mix(mix(mix(n000, n100, cf.x), mix(n010, n110, cf.x), cf.y), mix(mix(n001, n101, cf.x), mix(n011, n111, cf.x), cf.y), cf.z);
		for (int i = 0; i < dent_count; i++) {
			float d = distance(VERTEX, dent_pos[i].xyz);
			float w = clamp(1.0 - d / dent_pos[i].w, 0.0, 1.0);
			float f = w * w * (3.0 - 2.0 * w);
			vec3 side = normalize(cross(dent_dir[i].xyz, vec3(0.31, 0.83, 0.47)));
			VERTEX += (dent_dir[i].xyz * (0.35 + nz) + side * (nz - 0.5) * 0.6) * dent_dir[i].w * f;
		}
	}
}

void fragment() {
	vec2 duv = dirt_uv2 ? UV2 : v_uv;
	vec4 a = has_albedo ? texture(albedo_tex, v_uv, albedo_bias) : vec4(1.0);
	float _lamp = lamp_level(lamp_ids, COLOR.a);
	vec3 col = a.rgb * paint_color * dash_dim * mix(lamp_off, 1.0, clamp(_lamp, 0.0, 1.0));
	vec3 sp = has_spec ? texture(spec_tex, v_uv).rgb : vec3(1.0);
	if (is_tire) {
		float rm = smoothstep(0.55, 0.75, sp.g);
		float polished = smoothstep(0.3, 0.6, sp.b);
		// rubber, discs and calipers inside the wheel: darker than our lighting
		// leaves them (critics: flat white discs, saturated calipers, light tyres)
		col *= mix(wheel_ao, 1.0, rm);
		if (rim_paint > 0.0) {
			col = mix(col, rim_tint * rim_paint, rm * (1.0 - polished));
		} else {
			col *= mix(vec3(1.0), rim_tint, rm);
		}
		%RIMDBG%
	}
	if (has_diffuse2) {
		vec4 d2 = texture(diffuse2_tex, UV2);
		col = mix(col, d2.rgb, d2.a * worn_k);
	}
	vec2 font_dn = vec2(0.0);
	if (is_plate) {
		vec2 t = ((plate_uv2 ? UV2 : UV) - plate_box.xy) / (plate_box.zw - plate_box.xy);
		if (t.x >= 0.0 && t.x < 1.0 && t.y >= 0.0 && t.y < 1.0) {
			float fx = t.x * 8.0;
			int gi = plate_glyphs[clamp(int(floor(fx)), 0, 7)];
			if (gi >= 0) {
				vec2 cell = vec2(float(gi % int(font_grid.x)), float(gi / int(font_grid.x)));
				vec2 fuv = (cell + vec2(fract(fx), t.y)) / font_grid;
				// the font is a distance map (strokes peak ~0.59, the edge at
				// distMapCenterVal): read at the base level (mips average the thin
				// strokes below the edge), anti-aliased over ~one screen pixel
				// (round 14; round 6 had 0.34 - 0.48 on mips: bold, smeared)
				float g = textureLod(font_tex, fuv, 0.0).r;
				float e = clamp(fwidth(g) * plate_aa, 0.02, 0.2);
				float cov = smoothstep(dist_center - e, dist_center + e, g);
				col = mix(col, plate_text_color, cov);
				if (has_font_normal) {
					font_dn = (texture(font_normal_tex, fuv).xy - 0.5) * font_normal_scale;
				}
			}
		}
	}
	if (use_vertex_ao) {
		col *= COLOR.r;
	}
	if (has_dirt && dirt_level > 0.0) {
		float d = clamp(texture(dirt_tex, duv).g * dirt_level * dirt_k * (is_tire ? tyre_dirt : 1.0), 0.0, 1.0);
		col = mix(col, dirt_color, d);
	}
	if (has_normal) {
		NORMAL_MAP = texture(normal_tex, v_uv).rgb;
		NORMAL_MAP.xy += font_dn;
		NORMAL_MAP_DEPTH = bumpiness;
	}
	float s = 1.0;
	if (has_spec) {
		s = dot(sp, spec_mask);
	}
	float chrome = is_tire ? 0.0 : clamp(s * metal_k, 0.0, 1.0);
	// chrome within mirror_near m of the camera: the cabin's vents and trim, a ridden
	// bike's engine. The probe sits at the head there and holds the open, sunlit street
	// these surfaces do not see (game, measured round 26: infernus vents 23 vs ours 91;
	// bagger engine close-up p50 47 vs 60)
	chrome *= mix(near_chrome, 1.0, smoothstep(mirror_near, mirror_near * 2.0, length(VERTEX)));
	float rim = is_tire ? smoothstep(0.55, 0.75, sp.g) : 0.0;
	float bchrome = (has_spec && chrome_b > 0.0) ? clamp(sp.b * chrome_b, 0.0, 1.0) * smoothstep(0.35, 0.6, sp.g) : 0.0;
	v_spec = s * spec_intensity * spec_fresnel * spec_scale;
	v_gloss = spec_falloff;
	if (is_tire) {
		// rims: a sharp, strong sun glint on the lacquered alloy (the references'
		// bright lip and spoke ridges over dark faces)
		float rr = smoothstep(0.55, 0.75, sp.g);
		v_spec *= mix(1.0, rim_sun, rr);
		v_gloss = mix(v_gloss, rim_gloss, rr);
	}
	// indirect specular: with the vehicle's reflection probe (the street itself)
	// the paint and chrome reflect the scene; without one (probe_refl 0) only the
	// procedural street term below
	ALBEDO = probe_refl > 0.0 ? col : col * (1.0 - chrome);
	CLEARCOAT = probe_refl > 0.0 ? max(clearcoat_k, rim * rim_coat) : 0.0;
	CLEARCOAT_ROUGHNESS = probe_rough;
	SPECULAR = probe_refl > 0.0 ? clamp(probe_refl * max(reflective_k, chrome), 0.0, 1.0) : 0.0;
	METALLIC = probe_refl > 0.0 ? chrome : 0.0;
	ROUGHNESS = probe_refl > 0.0 ? mix(1.0, probe_rough, clamp(max(reflective_k, chrome) * 3.0, 0.0, 1.0)) : 1.0;
	if (spec_refl >= 0.0 && probe_refl > 0.0) {
		SPECULAR = spec_refl;
	}
	if (is_tire && probe_refl > 0.0) {
		SPECULAR = clamp(sp.r * rim_spec, 0.0, 1.0) * rim;
		ROUGHNESS = mix(1.0, probe_rough, rim);
		if (rim_lip > 0.0) {
			float lip = rim * rim_lip * pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), rim_lip_pow);
			ALBEDO = mix(ALBEDO, vec3(chrome_f0), lip);
			METALLIC = max(METALLIC, lip);
		}
		float pol = rim * smoothstep(0.3, 0.6, sp.b) * rim_chrome;
		if (pol > 0.0) {
			ALBEDO = mix(ALBEDO, vec3(chrome_f0), pol);
			METALLIC = pol;
		}
	}
	if (mirror_f0 > 0.0 && probe_refl > 0.0 && has_spec && max(a.r, max(a.g, a.b)) < 0.06 && sp.b > 0.85 && sp.b > sp.g) {
		float nm = 1.0 - smoothstep(mirror_near, mirror_near * 2.0, length(VERTEX));
		ALBEDO = vec3(mix(mirror_f0, mirror_near_f0, nm));
		METALLIC = 1.0;
		// the game's mirrors show a low-res, blurred reflection (critics: ours too sharp)
		ROUGHNESS = mix(mirror_rough, mirror_near_rough, nm);
		// a flat glass: the mirror tile's normal map turned the sharp near reflection into
		// swirls (critic r26: "psychedelic smears" in every first-person mirror)
		NORMAL_MAP_DEPTH = 0.0;
	}
	if (bchrome > 0.0 && probe_refl > 0.0) {
		ALBEDO = mix(ALBEDO, vec3(chrome_f0), bchrome);
		METALLIC = bchrome;
		ROUGHNESS = mix(0.6, probe_rough, sp.g);
	}
	if (refl_ground < 1.0 && spec_refl >= 0.0 && probe_refl > 0.0) {
		// the street below the horizon in the reflection: the game's reflection
		// map holds a dark, low-detail ground; our probe holds the sunlit road
		vec3 gn = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
		vec3 gv = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
		float gk = mix(refl_ground, 1.0, smoothstep(-0.15, 0.05, reflect(-gv, gn).y));
		SPECULAR *= gk;
		CLEARCOAT *= gk;
	}
	if (burnt > 0.0) {
		// a blown-up vehicle (VehicleDamage.explode -> GtaVehicleModel.set_burnt): the game's own burnt-out textures
		// (vehshare.ytd): the charred grey of vehicle_generic_burnt_int (burnt_color, its mean texel) with the crackle
		// of vehicle_generic_burnt_out's red channel, bound in the dirt slot (the merged surfaces read it there too);
		// matte. The mix of the two is INFERRED (the game's shader code is not public). Until the 10-20 fix: a flat
		// near-black, and the merged surfaces' paint showed through as "greyed"
		float crk = has_dirt ? texture(dirt_tex, v_uv).r : 0.5;
		vec3 bc = burnt_color * mix(0.55, 1.9, crk);
		col = mix(col, bc, burnt);
		ALBEDO = mix(ALBEDO, bc, burnt);
		METALLIC *= 1.0 - burnt;
		SPECULAR *= 1.0 - burnt;
		CLEARCOAT *= 1.0 - burnt;
		v_spec *= 1.0 - 0.9 * burnt;
		ROUGHNESS = mix(ROUGHNESS, 1.0, burnt);
	}
	vec3 emit = vec3(0.0);
%AMBIENT%%REFL%"""
	if gta_ambient:
		s = s.replace("%GLOBALS%", "global uniform vec3 ped_amb_down;\nglobal uniform vec3 ped_amb_up;\n" +
			"global uniform vec3 veh_env_sky;\nglobal uniform vec3 veh_env_mid;\nglobal uniform vec3 veh_env_ground;\n" +
			"global uniform vec3 gta_sky_zenith;\nglobal uniform vec3 gta_sky_horizon;\n" + RMAP_GLSL)
		# hemisphere: sky ambient on upward faces, ground bounce on downward ones
		s = s.replace("%AMBIENT%", "\tvec3 wn = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);\n" +
			"\temit += (probe_refl > 0.0 ? col : ALBEDO) * (1.0 - METALLIC) * mix(ped_amb_up * amb_ground, ped_amb_down, pow(clamp(wn.y * 0.5 + 0.5, 0.0, 1.0), amb_pow));\n")
		# the street reflection: sky above the horizon, a neutral building band at
		# it, the road below (globals veh_env_*), Schlick fresnel on paint / glass,
		# full (tinted by the texture) on chrome
		s = s.replace("%REFL%", """	{
		vec3 wn2 = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
		vec3 wv = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
		vec3 r = reflect(-wv, wn2);
		float hy = r.y;
		// the sky: the timecycle's own sky colours (gta_sky_horizon -> zenith, as the
		// water reflects them); facades and road: neutral greys scaled from the
		// ambient hemisphere's luminance (veh_env_mid / veh_env_ground .x)
		vec3 skyc = mix(gta_sky_horizon, gta_sky_zenith, smoothstep(0.08, 0.7, hy)) * veh_env_sky.x;
		vec3 envc = hy > 0.08 ? mix(vec3(veh_env_mid.x), skyc, smoothstep(0.08, 0.25, hy))
			: (hy > -0.05 ? vec3(veh_env_mid.x) : vec3(veh_env_ground.x));
		bool rmap_on = veh_rmap_par.x > 0.5;
		vec3 env_fb = envc;
		if (rmap_on) {
			env_fb *= mix(1.0, rmap_sky, smoothstep(0.08, 0.25, hy));
			// the camera-centred reflection map (VehicleReflectionMap), graded
			envc = rmap_graded(r, env_fb);
		}
		float cosv = clamp(dot(wn2, wv), 0.0, 1.0);
		float f0 = rmap_on ? rmap_f0 : 0.04;
		float fr = f0 + (1.0 - f0) * pow(1.0 - cosv, 5.0);
		if (probe_refl > 0.0 && paint_sky > 0.0) {
			// near-horizontal reflections only (the hood already reads too bright)
			emit += gta_sky_horizon * veh_env_sky.x * fr * paint_sky * (1.0 - smoothstep(0.1, 0.5, hy));
		}
		if (probe_refl <= 0.0) {
			emit += envc * fr * env_refl;
			emit += envc * col * chrome;
			// mirror glass (the generic detail atlas' mirror tile, as the probe path):
			// the map's street behind, darkened by the mirror's own reflectance
			// rims: the probe path's silver alloy (SPECULAR on the probe), here from the map
			if (rmap_on && is_tire) {
				emit += rmap_graded(r, env_fb) * rim * rmap_rim;
			}
			if (rmap_on && mirror_f0 > 0.0 && has_spec && max(a.r, max(a.g, a.b)) < 0.06 && sp.b > 0.85 && sp.b > sp.g) {
				vec4 mm = rmap(r);
				emit += mix(env_fb, mm.rgb, mm.a) * rmap_mirror;
			}
		}
	}
""")
	else:
		s = s.replace("%GLOBALS%", "").replace("%AMBIENT%", "").replace("%REFL%", "")
	if emissive:
		s += "\temit += a.rgb * emissive_mult * _lamp;\n"
	s += "\tEMISSION = emit;\n"
	s = s.replace("%RIMDBG%", "if (sp.g > 0.6) { col = sp.b > 0.5 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 1.0, 0.0); }" if OS.get_environment("QC_VEH_RIMDBG") == "1" else "")
	# measurement switches (paint stripes, 10-20 headset): QC_VEH_DBG_OFF=dirt,ao,env,amb drops that term
	for t in OS.get_environment("QC_VEH_DBG_OFF").split(",", false):
		match t:
			"dirt": s = s.replace("if (has_dirt && dirt_level > 0.0) {", "if (false) {")
			"ao": s = s.replace("if (use_vertex_ao) {", "if (false) {")
			"env": s = s.replace("emit += envc * fr * env_refl;", "")
			"amb": s = s.replace("\temit += (probe_refl > 0.0 ? col : ALBEDO)", "\temit += 0.0 * (probe_refl > 0.0 ? col : ALBEDO)")
	if OS.get_environment("QC_VEH_UVDBG") == "1":
		# debug: UV0 as colour (r = u, g = v), b = material colour hue
		s = s.replace("	vec3 emit = vec3(0.0);", "	vec3 emit = vec3(0.0);\n	ALBEDO = vec3(0.0); SPECULAR = 0.0; METALLIC = 0.0; emit = vec3(fract(UV), dbg_col.b);")
	if OS.get_environment("QC_VEH_MATDBG") == "1":
		# debug: one flat colour per material (dbg_col), unlit
		s = s.replace("	vec3 emit = vec3(0.0);", "	vec3 emit = vec3(0.0);\n	ALBEDO = vec3(0.0); SPECULAR = 0.0; METALLIC = 0.0; emit = dbg_col;")
	if OS.get_environment("QC_VEH_SPECDBG") == "1":
		# debug: spec map channels as colour (r = red, g = green, b = blue) on every material
		s = s.replace("	vec3 emit = vec3(0.0);", "	vec3 emit = vec3(0.0);\n	ALBEDO = vec3(0.0); SPECULAR = 0.0; METALLIC = 0.0; emit = sp * 0.6;")
	if OS.get_environment("QC_VEH_MIRROR") == "1":
		# debug: a perfect mirror (what the reflection probe holds)
		s += "\tALBEDO = vec3(1.0); METALLIC = 1.0; ROUGHNESS = 0.0; SPECULAR = 0.5; EMISSION = vec3(0.0);\n"
	if mode == "cutout":
		s += "\tALPHA = a.a;\n\tALPHA_SCISSOR_THRESHOLD = alpha_cut;\n"
	elif mode == "blend":
		s += "\tALPHA = a.a * glass_alpha;\n"
	s += "}\n"
	s += """
// GTA-style direct light: Lambert diffuse and normalised Blinn-Phong specular
// with the material's falloff (a sharp sun highlight on paint, broad on rubber)
void light() {
	float nl = clamp(dot(NORMAL, LIGHT), 0.0, 1.0);
	DIFFUSE_LIGHT += ATTENUATION * LIGHT_COLOR * nl / PI;
	vec3 h = normalize(LIGHT + VIEW);
	float nh = clamp(dot(NORMAL, h), 0.0, 1.0);
	float norm = (v_gloss + 8.0) / (8.0 * PI);
	SPECULAR_LIGHT += ATTENUATION * LIGHT_COLOR * nl * v_spec * norm * pow(nh, v_gloss) / PI;
}
"""
	return s

## Perf round 2: the shader and texture caches are read by the vehicle parts worker (GtaVehicleModel.
## request_parts) while the main thread fills them: both behind this lock. On a worker (`worker_mode`, set per
## thread call by the caller's flag) a texture not in the cache is never loaded there: build() reports it in
## `missing` and the main thread builds that vehicle as before.
static var _cache_lock := Mutex.new()

## GPU round 3 (11-06): the blend-mode shader (glass, lenses, decals) without its CLEARCOAT writes. Clear coat there is
## always 0 (clearcoat_k is set for paint only, rim * rim_coat for tyres only, both opaque), but writing CLEARCOAT at all
## compiles Godot's clear-coat lobe and its second reflection sample into every glass pixel, and from the driver's seat
## the windscreen and windows cover most of the view (in-car bench: the glass is 3.5-4.5 ms of the ~5.9 ms a seated
## car costs). With clear coat 0 that lobe adds 0 and scales the base layer by 1 (Godot's light / reflection code:
## Fc = clearcoat * ..., attenuation 1 - Fc), so the image is the same. Off until measured: QC_VEH_BLEND_NO_COAT=1 (headset: --qc-env=QC_VEH_BLEND_NO_COAT=1).
static var BLEND_NO_COAT := OS.get_environment("QC_VEH_BLEND_NO_COAT") == "1"
## GPU round 4 (11-06): the same for the glass shaders only (shader name containing "glass", blend mode), as their own
## shader variant: the blend-mode mirrors and trim (vehicle_mesh*, whose mirror path changed with BLEND_NO_COAT) keep
## clear coat. QC_VEH_GLASS_NO_COAT=1 (off; headset: --qc-env=QC_VEH_GLASS_NO_COAT=1).
static var GLASS_NO_COAT := OS.get_environment("QC_VEH_GLASS_NO_COAT") == "1"
## GPU round 4 (11-06): the glass drawn one-sided (cull_back) instead of both sides. The models carry two glass layers,
## vehicle_vehglass (facing out) and vehicle_vehglass_inner (facing in); with both drawn double-sided, the driver looks
## through both layers on every window, each shaded in full. One-sided, each side sees one layer: from inside the inner
## one, from outside the outer one. VISIBLE (one layer of tint / dirt / reflection less from each side): measurement
## and captures for the user; QC_VEH_GLASS_CULL=1 (off).
static var GLASS_CULL := OS.get_environment("QC_VEH_GLASS_CULL") == "1"
const COAT_LINES := ["\tCLEARCOAT = probe_refl > 0.0 ? max(clearcoat_k, rim * rim_coat) : 0.0;\n\tCLEARCOAT_ROUGHNESS = probe_rough;\n",
	"\t\tCLEARCOAT *= gk;\n", "\t\tCLEARCOAT *= 1.0 - burnt;\n"]

static func shader_for(mode: String, emissive: bool, no_coat := false, cull_back := false) -> Shader:
	no_coat = no_coat or (mode == "blend" and BLEND_NO_COAT)
	var key := "%s/%s/%s/%s/%s" % [mode, emissive, use_gta_ambient, no_coat, cull_back]
	_cache_lock.lock()
	var sh: Shader = _shaders.get(key)
	_cache_lock.unlock()
	if sh == null:
		if use_gta_ambient:
			ensure_globals()
		sh = Shader.new()
		sh.code = shader_code(mode, emissive, use_gta_ambient)
		if cull_back:
			sh.code = sh.code.replace("render_mode cull_disabled", "render_mode cull_back")
			# the double-sided twin (GtaVehicleModel.glass_two_sided: a cracked car's glass)
			sh.set_meta("two_sided", shader_for(mode, emissive, no_coat, false))
		if no_coat:
			for cl in COAT_LINES:
				sh.code = sh.code.replace(cl, "")
			if sh.code.contains("CLEARCOAT"):
				push_warning("[veh] blend shader: CLEARCOAT lines not found; clear coat kept")
		_cache_lock.lock()
		_shaders[key] = sh
		_cache_lock.unlock()
	return sh

## Stability round 7: forgets the cached textures under `prefix` (an evicted vehicle model's folder).
static func evict_dir(prefix: String) -> void:
	_cache_lock.lock()
	for p in _textures.keys():
		if String(p).begins_with(prefix):
			_textures.erase(p)
	_cache_lock.unlock()

static func cache_texture(path: String, tex: Texture2D) -> void:
	var key := shared_key(path)
	_cache_lock.lock()
	if key == "":
		_textures[path] = tex
	elif not _textures.has(key) and tex != null:
		_textures[key] = tex   # (a later model's copy of it is dropped: every car samples this one)
	_cache_lock.unlock()

## Stability round 19: the exporter writes the game's shared vehicle textures (vehshare: vehicle_generic_*, the plates,
## black / blank / nodirt) into every model's own tex folder, and each model loaded its own copy: of the pack's 7,784
## vehicle textures 7,009 are byte-identical copies of a name another model has (239 x the 2048 x 2048
## vehicle_generic_detail2); the desktop census showed three of them resident at once, 21 MB each. Those names are
## now one texture for every model (cached under "shared:<name>", never evicted with a model: a bounded set, ~70).
## Two vehicle_generic names differ between models in the pack (a model's own ytd overriding vehshare) and stay per
## model. QC_VEH_TEX_SHARE=0: one copy per model, as before.
static var share_textures := OS.get_environment("QC_VEH_TEX_SHARE") != "0"

## Text round 2 (11-08, user OK): the mip bias of the dial faces and the dials render target (DIAL_MIP_BIAS);
## QC_OLD_DIAL_MIP=1 or QC_DIAL_MIP_BIAS=<b> (a measurement) override it.
const DIAL_MIP_BIAS := -0.5

static func dial_mip_bias() -> float:
	if OS.get_environment("QC_OLD_DIAL_MIP") == "1":
		return 0.0
	if OS.has_environment("QC_DIAL_MIP_BIAS"):
		return float(OS.get_environment("QC_DIAL_MIP_BIAS"))
	return DIAL_MIP_BIAS
const SHARED_EXCEPT := ["vehicle_generic_mesh3.png", "vehicle_generic_glassdirt_snow.png"]
const SHARED_NAMES := ["black.png", "blank.png", "blank_normal_n.png", "nodirt.png", "normal_flat_small_n.png",
	"plate01.png", "plate01_n_n.png", "plate02.png", "plate02_n_n.png", "plate03.png", "plate03_n_n.png",
	"plate04.png", "plate04_n_n.png", "plate05.png", "plate05_n_n.png"]

## The cache key a vehicle texture shares with every model ("" = its own path).
static func shared_key(path: String) -> String:
	if not share_textures or not path.begins_with(GtaVehicleModel.VEH_DIR):
		return ""
	var f := path.get_file()
	if (f.begins_with("vehicle_generic") and not f in SHARED_EXCEPT) or f in SHARED_NAMES:
		return "shared:" + f
	return ""

## A shared texture already in the cache for this path (no request needed).
static func has_shared(path: String) -> bool:
	var key := shared_key(path)
	if key == "":
		return false
	_cache_lock.lock()
	var have := _textures.has(key)
	_cache_lock.unlock()
	return have

## A texture written by the exporter: the imported (VRAM-compressed) resource
## when gamedata/ was imported (the headset's population pack ships only the
## ETC2 imports, not the PNGs: every runtime PNG read failed there), else the
## PNG at runtime, mipmapped (desktop tools without an import).
static func load_texture(path: String, missing: Array = []) -> Texture2D:
	var key := shared_key(path)
	_cache_lock.lock()
	var have := _textures.has(path)
	var cached: Texture2D = _textures.get(path)
	if not have and key != "" and _textures.has(key):
		have = true
		cached = _textures[key]
	_cache_lock.unlock()
	if have:
		return cached
	if OS.get_thread_caller_id() != OS.get_main_thread_id():
		missing.append(path)
		return null
	var tex: Texture2D = null
	if ResourceLoader.exists(path):
		tex = load(path) as Texture2D   # usually already loaded by a threaded request (GtaVehicleModel.request_template)
	if tex == null:
		var img := Image.load_from_file(ProjectSettings.globalize_path(path))
		if img == null or img.is_empty():
			push_warning("vehicle texture missing: " + path)
		else:
			img.generate_mipmaps()
			tex = ImageTexture.create_from_image(img)
	cache_texture(path, tex)
	return tex

## Paint colour (linear) of a material: the colour of its slot, or white.
static func paint_for(desc: Dictionary, colours: Dictionary) -> Color:
	var slot := str(desc.get("paint", ""))
	var shader := str(desc.get("shader", ""))
	# door shuts and decals (the steering-wheel stitching, matDiffuseColor
	# (2, 1, 1)) take their slot's paint too
	if slot.is_empty() and (shader == "vehicle_shuts" or shader.begins_with("vehicle_decal")):
		var mdc: Array = desc.get("mat_diffuse_color", [])
		if mdc.size() >= 2 and int(round(mdc[0])) == 2 and int(round(mdc[1])) >= 1 and int(round(mdc[1])) <= 6:
			slot = PAINT_SLOTS[int(round(mdc[1])) - 1]
	# plain vehicle_mesh surfaces with matDiffuseColor (2, 1..4) take that body
	# colour too (the dinghy's hull, (2, 1, 1): red in the reference); (2, 5, 5)
	# trim keeps its texture
	if slot.is_empty() and shader == "vehicle_mesh":
		var mdc2: Array = desc.get("mat_diffuse_color", [])
		if mdc2.size() >= 2 and int(round(mdc2[0])) == 2 and int(round(mdc2[1])) >= 1 and int(round(mdc2[1])) <= 4:
			slot = PAINT_SLOTS[int(round(mdc2[1])) - 1]
	if slot.is_empty() or not colours.has(slot):
		return Color(1, 1, 1)
	var rgb: Array = colours[slot]["rgb"]
	return Color8(int(rgb[0]), int(rgb[1]), int(rgb[2]))

## The paint_color uniform of a material for these colours: the slot's colour (paint_for) x the FITTED paint_albedo
## on paint slots. 11-01 evening headset ("some cars look washed out, flat"): the traffic's repaint per spawn
## (TrafficPopulation._paint) set paint_for() alone, so every traffic car's paint was 1 / 0.6 brighter in sRGB (x3.1
## linear) than the fitted build: white bodies flat white, greens pale. Both paths use this now.
static func paint_param(desc: Dictionary, colours: Dictionary) -> Color:
	if str(desc.get("shader", "")) == "vehicle_licenseplate":
		# the plate background's FITTED level (build: critics, plate too bright); the traffic's repaint set it to white
		var pl: float = tuning()["plate"]
		return Color(pl, pl, pl)
	var pc := paint_for(desc, colours)
	if is_paint_slot(desc):
		var pa: float = tuning()["paint_albedo"]
		pc = Color(pc.r * pa, pc.g * pa, pc.b * pa) if pc != Color(1, 1, 1) else pc
	return pc

static func build(desc: Dictionary, tex_dir: String, colours: Dictionary, missing: Array = []) -> ShaderMaterial:
	var mode := str(desc.get("mode", "opaque"))
	var kind := str(desc.get("emissive_kind", ""))
	var shader_name := str(desc.get("shader", ""))
	var m := ShaderMaterial.new()
	# GPU round 4: the glass shaders (vehicle_vehglass, vehicle_vehglass_inner ...) without clear coat (GLASS_NO_COAT)
	var glass := mode == "blend" and shader_name.contains("glass")
	m.shader = shader_for(mode, kind != "", GLASS_NO_COAT and glass, GLASS_CULL and glass)
	var diffuse_key := "diffuse" if desc.has("diffuse") else ("plate_bg" if desc.has("plate_bg") else "")
	if diffuse_key != "":
		m.set_shader_parameter("albedo_tex", load_texture(tex_dir.path_join(desc[diffuse_key]), missing))
	else:
		m.set_shader_parameter("has_albedo", false)
	var nk := "normal" if desc.has("normal") else ("plate_bg_normal" if desc.has("plate_bg_normal") else "")
	if nk != "":
		m.set_shader_parameter("normal_tex", load_texture(tex_dir.path_join(desc[nk]), missing))
		m.set_shader_parameter("has_normal", true)
	if desc.has("spec") and OS.get_environment("QC_VEH_NOSPEC") != "1":
		m.set_shader_parameter("spec_tex", load_texture(tex_dir.path_join(desc["spec"]), missing))
		m.set_shader_parameter("has_spec", true)
	if desc.has("dirt"):
		m.set_shader_parameter("dirt_tex", load_texture(tex_dir.path_join(desc["dirt"]), missing))
		m.set_shader_parameter("has_dirt", true)
		m.set_shader_parameter("dirt_uv2", str(desc["dirt"]).contains("genericmud") and OS.get_environment("QC_VEH_DIRT_UV0") != "1")
	m.set_shader_parameter("paint_color", paint_param(desc, colours))
	var is_paint := shader_name.begins_with("vehicle_paint")
	# GTA defaults for parameters a shader does not carry
	m.set_shader_parameter("spec_intensity", float(desc.get("spec_intensity", 0.15 if is_paint else 0.2)))
	m.set_shader_parameter("spec_falloff", float(desc.get("spec_falloff", 180.0 if is_paint else 100.0)))
	m.set_shader_parameter("spec_fresnel", float(desc.get("spec_fresnel", 0.97 if is_paint else 0.75)))
	m.set_shader_parameter("bumpiness", float(desc.get("bumpiness", 1.0)))
	var mask: Array = desc.get("spec_mask", [1.0, 0.0, 0.0])
	m.set_shader_parameter("spec_mask", Vector3(mask[0], mask[1], mask[2]))
	if desc.has("diffuse2"):
		m.set_shader_parameter("diffuse2_tex", load_texture(tex_dir.path_join(desc["diffuse2"]), missing))
		m.set_shader_parameter("has_diffuse2", true)
		m.set_shader_parameter("worn_k", diffuse2_strength(str(desc["diffuse2"])))
	# FITTED against the vehicle references (round 3; QC_VEH_* override for fitting)
	var k := tuning()
	m.set_shader_parameter("spec_scale", k["paint_spec"] if is_paint else k["spec"])
	var metal := shader_name == "vehicle_tire" or shader_name.begins_with("vehicle_mesh")
	m.set_shader_parameter("metal_k", (k["tire_metal"] if shader_name == "vehicle_tire" else k["metal"]) if metal else 0.0)
	if shader_name == "vehicle_tire":
		m.set_shader_parameter("is_tire", true)
		var wc: Dictionary = colours.get("wheel", {})
		if wc.has("rgb") and k["rim_tint"] > 0.0:
			# rim_tint: fraction of the carvariations wheel colour (0 white .. 1 full)
			m.set_shader_parameter("rim_tint", Color.WHITE.lerp(Color8(int(wc["rgb"][0]), int(wc["rgb"][1]), int(wc["rgb"][2])), clampf(k["rim_tint"], 0.0, 1.0)))
	m.set_shader_parameter("rim_spec", k["rim_spec"])
	m.set_shader_parameter("rim_paint", k["rim_paint"])
	m.set_shader_parameter("rim_sun", k["rim_sun"])
	m.set_shader_parameter("rim_lip", k["rim_lip"])
	m.set_shader_parameter("rim_lip_pow", k["rim_lip_pow"])
	m.set_shader_parameter("tyre_dirt", k["tyre_dirt"])
	m.set_shader_parameter("rim_gloss", k["rim_gloss"])
	m.set_shader_parameter("lamp_off", k["lamp_off"] if kind == "lights" else 1.0)
	# the lamps one by one (VehicleLamps: the lamp id in the vertex colour's alpha); QC_VEH_LAMP_IDS=0: all together
	m.set_shader_parameter("lamp_ids", shader_name == "vehicle_lightsemissive" and OS.get_environment("QC_VEH_LAMP_IDS") != "0")
	m.set_shader_parameter("wheel_ao", k["wheel_ao"])
	m.set_shader_parameter("mirror_f0", k["mirror"] if metal else 0.0)
	m.set_shader_parameter("rim_chrome", k["rim_chrome"])
	# worn / matte carcols colours (colour names "Worn ...", "Matte ..."): no clear
	# coat, low reflectance (the bodhi2's Worn Red reads matte and faded)
	var worn := false
	if is_paint:
		var slot := str(desc.get("paint", ""))
		var nm := str(colours.get(slot, {}).get("name", "")).to_lower()
		worn = nm.contains("worn") or nm.contains("matte")
	m.set_shader_parameter("amb_pow", k["amb_pow"])
	m.set_shader_parameter("amb_ground", k["amb_ground"] if is_paint else 1.0)
	m.set_shader_parameter("mirror_rough", k["mirror_rough"])
	m.set_shader_parameter("mirror_near_f0", k["mirror_near_f0"])
	m.set_shader_parameter("mirror_near_rough", k["mirror_near_rough"])
	m.set_shader_parameter("mirror_near", k["mirror_near"])
	m.set_shader_parameter("near_chrome", k["near_chrome"])
	m.set_shader_parameter("paint_sky", k["paint_sky"] if is_paint and not worn else 0.0)
	m.set_shader_parameter("refl_ground", k["refl_ground"])
	m.set_shader_parameter("spec_refl", (k["worn_refl"] if worn else k["paint_refl"]) if is_paint else (k["glass_refl"] if shader_name.contains("glass") and k["glass_refl"] >= 0.0 else -1.0))
	if worn:
		m.set_shader_parameter("spec_scale", k["worn_spec"])
		var pw := paint_for(desc, colours)
		m.set_shader_parameter("paint_color", Color(pw.r * k["worn_albedo"], pw.g * k["worn_albedo"], pw.b * k["worn_albedo"]))
	m.set_shader_parameter("dbg_col", Color.from_hsv(fposmod(float(str(desc.get("_name", shader_name + str(desc.get("diffuse", "")))).hash() % 997) / 997.0, 1.0), 0.9, 0.9))
	m.set_shader_parameter("chrome_b", k["chrome_b"] if metal else 0.0)
	m.set_shader_parameter("chrome_f0", k["chrome_f0"])
	m.set_shader_parameter("rim_coat", k["rim_coat"])
	m.set_shader_parameter("clearcoat_k", (k["worn_coat"] if worn else k["clearcoat"]) if is_paint else 0.0)
	# dash with the engine off: the script render targets (script_rt_* : the
	# radio / dial screens the game's scripts draw while running) are not drawn;
	# the dial faces and the rest of the dash keep their diffuse (the reference
	# driver's views show light dial faces and a pale unlit LCD)
	var rt := kind == "dash" and str(desc.get("diffuse", "")).begins_with("script_rt")
	m.set_shader_parameter("dash_dim", k["dash_off"] if rt else 1.0)
	# text round 2 (11-08, user OK): the dial faces (*dial* diffuse: schaf_generic_dial_detail ...) and the dials render
	# target fetch half a mip level sharper (their numerals are ~1 texel per screen pixel at the driver's eye)
	m.set_shader_parameter("albedo_bias", dial_mip_bias() if str(desc.get("diffuse", "")).to_lower().contains("dial") else 0.0)
	# lamp lenses reflect too (vehicles round 26: vehicle_lightsemissive has reflectivePower 0.5;
	# the tailgater's unlit tail lamp reads (75, 33, 38) in the reference, a neutral
	# reflection over the red, against our (40, 8, 3) without it); QC_VEH_LAMP_REFL=0: off
	var lens: bool = shader_name.contains("lights") and float(k["lamp_refl"]) > 0.0
	m.set_shader_parameter("reflective_k", float(desc.get("reflective", 0.0)) * (k["lamp_refl"] if lens else 1.0)
		if (is_paint or shader_name.contains("glass") or shader_name == "vehicle_shuts" or lens) else 0.0)
	m.set_shader_parameter("probe_refl", k["probe"] if use_probe else 0.0)
	for rk in ["rmap_k", "rmap_scene", "rmap_sat", "rmap_mirror", "rmap_rim", "rmap_f0", "rmap_sky"]:
		m.set_shader_parameter(rk, k[rk])
	m.set_shader_parameter("probe_rough", k["probe_rough"])
	if shader_name == "vehicle_licenseplate":
		m.set_shader_parameter("is_plate", true)
		# FITTED: plate background brightness (critics: plate too bright / glowing)
		m.set_shader_parameter("paint_color", Color(k["plate"], k["plate"], k["plate"]))
		m.set_shader_parameter("plate_uv2", OS.get_environment("QC_PLATE_UV2") == "1")
		if desc.has("plate_font"):
			m.set_shader_parameter("font_tex", load_texture(tex_dir.path_join(desc["plate_font"]), missing))
		if desc.has("plate_font_normal") and k["plate_emboss"] > 0.0:
			m.set_shader_parameter("font_normal_tex", load_texture(tex_dir.path_join(desc["plate_font_normal"]), missing))
			m.set_shader_parameter("has_font_normal", true)
		var pp: Dictionary = desc.get("params", {})
		m.set_shader_parameter("plate_aa", k["plate_aa"])
		m.set_shader_parameter("dist_center", float(pp.get("0x601E5D15", [0.5])[0]) - k["plate_bias"])
		# FontNormalScale over the plate's bumpiness (NORMAL_MAP_DEPTH carries the latter)
		m.set_shader_parameter("font_normal_scale", k["plate_emboss"] * float(pp.get("0x0572EB1B", [1.0])[0]) / maxf(float(desc.get("bumpiness", 1.0)), 0.01))
		var box: Array = pp.get("0xB3C19D6B", [0.043, 0.38, 0.945, 0.841])
		m.set_shader_parameter("plate_box", Vector4(box[0], box[1], box[2], box[3]))
		var grid: Array = pp.get("0x4DADDE1A", [16.0, 4.0])
		m.set_shader_parameter("font_grid", Vector2(grid[0], grid[1]))
		m.set_shader_parameter("plate_glyphs", plate_glyphs(DEFAULT_PLATE))
	var reflects := is_paint or metal or shader_name.contains("glass") or shader_name == "vehicle_shuts"
	m.set_shader_parameter("env_refl", k["refl"] * (1.0 if is_paint else 0.6) if reflects else 0.0)
	var dc: Array = desc.get("dirt_color", [0.23, 0.22, 0.2])
	# DirtColor is linear (0.23, 0.22, 0.2 -> sRGB ~(132, 129, 124), the light dust
	# of the references); the uniform is source_color (sRGB)
	m.set_shader_parameter("dirt_color", Color(dc[0], dc[1], dc[2]).linear_to_srgb())
	m.set_shader_parameter("dirt_k", k["dirt"])
	m.set_shader_parameter("emissive_mult", float(desc.get("emissive", 1.0)))
	m.set_shader_parameter("glass_alpha", k["glass_alpha"] if shader_name.contains("glass") else (0.0 if rt and mode == "blend" else 1.0))
	# lamps take the vertex AO too (light_ao 1): unlit lenses sit in their housings
	var lamp := shader_name.contains("lights") or shader_name.contains("emissive")
	m.set_shader_parameter("use_vertex_ao", k["ao"] > 0.5 and not (shader_name.contains("glass")
		or (lamp and k["light_ao"] < 0.5) or (shader_name == "vehicle_licenseplate" and k["plate_ao"] < 0.5)))
	if mode == "blend":
		m.render_priority = 1
	return m

static var _globals_ready := false

## Registers the shared ambient globals once (PedMaterials may have done it:
## the list is checked once, then never again; it is an editor-speed call).
static func ensure_globals() -> void:
	if _globals_ready:
		return
	_globals_ready = true
	for g in GLOBALS:
		PedMaterials.ensure_global(g)
	var blank := ImageTexture.create_from_image(Image.create(1, 1, false, Image.FORMAT_RGB8))
	for g in RMAP_GLOBALS:
		PedMaterials.ensure_global(g, RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, blank)
	PedMaterials.ensure_global("veh_rmap_par", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4.ZERO)

## The timecycle's natural ambient hemisphere (light_natural_amb_down/up_col x
## intensity) on the environment's ambient scale (HDR_SCALE x pre-exposure x
## AMB_SCALE) x k_amb (PedLight.K_AMB, the peds' fit, by default): the values
## PedLight writes for the peds; once per frame, harmless when PedLight runs too.
static var k_amb := -1.0
## FITTED on the five driver's-view references (vehicles round 3, mean car-region
## error 31.7 / 31.1 / 33.1 at 6 / 12 / 20; the peds' K is 6): the cabin takes
## twice the peds' hemisphere ambient (with Godot's sky ambient kept on)
## round 5 (environment round 4: brighter shade): 6, as the peds' (driver's views
## 26.0 / 24.8 / 41.4 / 42.4 / 21.6 -> 21.3 / 20.9 / 35.0 / 40.9 / 15.1)
const K_AMB := 6.0

static func update_ambient(env: Node) -> void:
	var f := Engine.get_process_frames()
	if f == _amb_frame or env == null or not ("tc" in env) or env.tc == null or env.tc.is_empty():
		return
	_amb_frame = f
	if k_amb < 0.0:
		k_amb = float(OS.get_environment("QC_VEH_AMB_K")) if OS.has_environment("QC_VEH_AMB_K") else K_AMB
	var tc: Dictionary = env.tc
	var amb_s: float = float(env.get("HDR_SCALE")) * float(env.get("pre_exposure")) \
		* float(env.get("AMB_SCALE") if env.get("AMB_SCALE") != null else 1.0) * k_amb
	# the scene's night cut of the natural sky ambient (QuestEnvironment
	# NIGHT_AMB_K while the sun is down): without it cars stayed lit as by day
	# in the night traffic frames
	if env.get("natural_amb_scale") != null:
		amb_s *= float(env.get("natural_amb_scale"))
	var down := Vector3(float(tc.get("light_natural_amb_down_col_r", 0.0)), float(tc.get("light_natural_amb_down_col_g", 0.0)),
		float(tc.get("light_natural_amb_down_col_b", 0.0))) * float(tc.get("light_natural_amb_down_intensity", 0.0))
	var up := Vector3(float(tc.get("light_natural_amb_up_col_r", 0.0)), float(tc.get("light_natural_amb_up_col_g", 0.0)),
		float(tc.get("light_natural_amb_up_col_b", 0.0))) * float(tc.get("light_natural_amb_up_intensity", 0.0)) \
		* float(tc.get("light_natural_amb_up_intensity_mult", 1.0))
	ensure_globals()
	RenderingServer.global_shader_parameter_set("ped_amb_down", down * amb_s)
	RenderingServer.global_shader_parameter_set("ped_amb_up", up * amb_s)
	# the reflected street (FITTED, round 3): sky = the up hemisphere x env_sky,
	# building band = the mean x env_mid, road = the down hemisphere x env_ground
	var t := tuning()
	var lum := func(v: Vector3) -> float: return v.x * 0.299 + v.y * 0.587 + v.z * 0.114
	RenderingServer.global_shader_parameter_set("veh_env_sky", Vector3.ONE * float(t["env_sky"]))
	RenderingServer.global_shader_parameter_set("veh_env_mid", Vector3.ONE * lum.call((up + down) * 0.5 * amb_s) * float(t["env_mid"]))
	RenderingServer.global_shader_parameter_set("veh_env_ground", Vector3.ONE * lum.call(down * amb_s) * float(t["env_ground"]))

static var _tuning: Dictionary = {}

## Fitted shading constants (vehicles round 3), each overridable for fitting
## runs: QC_VEH_PAINT_SPEC, QC_VEH_SPEC, QC_VEH_CLEARCOAT, QC_VEH_METAL.
static func tuning() -> Dictionary:
	if _tuning.is_empty():
		# fitted on the 10 side / wheel references (car-masked mean RGB error:
		# 29.5 first pass -> 28.7 spec / clear coat x2 -> 28.0 paint albedo 0.8
		# -> 27.9 metal 1 / spec 4) and glass on the driver's views
		# (round 3b: paint spec 1 and no clear coat -- Godot's radiance holds only the
		# ambient hemisphere, so both gave a uniform grey sheen; the structured
		# street reflection below replaces them: black-car side error 18-24 -> 23-24
		# with the reflections the critic asked for)
		# 2026-10-09 headset: user found chrome and mirrors mirror-sharp on every car (the probe follows the camera, so far cars show the world behind the player). Toned down: metal 0.6 -> 0.35, probe_rough 0.04 -> 0.3, mirror 0.45 -> 0.15, mirror_rough 0 -> 0.5
		var d := {"paint_spec": 1.0, "spec": 1.0, "clearcoat": 1.0, "metal": 0.35, "ao": 1.0, "glass_alpha": 1.0, "paint_albedo": 0.6,
			"refl": 0.5, "env_sky": 1.0, "env_mid": 0.1, "env_ground": 0.12, "dash_off": 0.0, "probe": 0.6, "probe_rough": 0.3, "under_ao": 0.55,
			"tire_metal": 0.0, "rim_tint": 1.0, "light_ao": 1.0, "rim_spec": 1.0, "rim_coat": 1.0, "chrome_b": 0.0, "chrome_f0": 0.5, "plate_ao": 1.0, "worn": 0.4, "paint_refl": 0.6, "rim_paint": 0.0, "rim_chrome": 0.0, "mirror": 0.15, "dirt": 0.3, "wheel_ao": 0.6, "lamp_off": 0.4, "plate": 0.7, "rim_sun": 8.0, "rim_gloss": 30.0, "worn_refl": 0.2, "worn_coat": 0.0, "worn_spec": 0.3, "worn_albedo": 1.0, "rim_lip": 1.0, "rim_lip_pow": 4.0, "tyre_dirt": 0.5, "glass_refl": 0.75, "amb_pow": 1.0, "refl_ground": 1.0, "paint_sky": 0.05, "plate_emboss": 1.0, "plate_aa": 1.0, "plate_bias": 0.08, "mirror_rough": 0.5, "amb_ground": 1.0, "rmap_k": 1.0, "rmap_scene": 0.5, "rmap_sat": 0.3, "rmap_mirror": 0.6, "rmap_rim": 0.2, "rmap_f0": 0.08, "rmap_sky": 0.5, "lamp_refl": 1.0, "mirror_near_f0": 0.45, "mirror_near_rough": 0.0, "mirror_near": 3.0, "near_chrome": 0.3}
		for key in d:
			var ev := "QC_VEH_" + str(key).to_upper()
			if OS.has_environment(ev):
				d[key] = float(OS.get_environment(ev))
		_tuning = d
	return _tuning

static func is_paint_slot(desc: Dictionary) -> bool:
	return str(desc.get("paint", "")) != "" or str(desc.get("shader", "")) == "vehicle_shuts"

## The text the reference rows set with SET_VEHICLE_NUMBER_PLATE_TEXT (the
## capture script, so both sides match); veh_ref_shots sets it on ours. Every
## other vehicle gets a random plate (random_plate). It is also the template's
## text, which each instance replaces on load.
const DEFAULT_PLATE := "QUESTCTY"

## A random plate in the game's ambient format: two digits, three letters,
## three digits ("12ABC345"; INFERRED from in-game plates: to confirm with a
## capture row logging GET_VEHICLE_NUMBER_PLATE_TEXT of ambient cars).
## Until vehicles round 23 every car read QUESTCTY.
static func random_plate(rng: RandomNumberGenerator = null) -> String:
	var r := rng
	if r == null:
		r = RandomNumberGenerator.new()
		r.randomize()
	var s := ""
	for i in 8:
		if i >= 2 and i <= 4:
			s += String.chr(65 + r.randi_range(0, 25))
		else:
			s += String.chr(48 + r.randi_range(0, 9))
	return s

## Glyph cells of the plate font (vehicle_generic_plate_font, 16 x 4 grid:
## 0-9 then A-Z), 8 characters left-aligned in the text box (-1 = blank).
static func plate_glyphs(text: String) -> PackedInt32Array:
	var out := PackedInt32Array()
	var t := text.to_upper()
	for i in 8:
		var g := -1
		if i < t.length():
			var ch := t.unicode_at(i)
			if ch >= 48 and ch <= 57:
				g = ch - 48
			elif ch >= 65 and ch <= 90:
				g = 10 + ch - 65
		out.append(g)
	return out
