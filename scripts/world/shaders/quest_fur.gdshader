shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx;

// One layer of GTA V's grass_fur lawn (scripts/world/quest_grass.gd). The
// shader's parameters, named by joaat of the public names (FORMATS.md
// "Grass fur"): 8 layers; ComboHeightSamplerFur01 / 23 / 45 / 67 hold the
// strand height of layers 0-1, 2-3, 4-5, 6-7 (rgb, a); furAlphaClip03 / 47 the
// per-layer clip of that height; furShadow03 / 47 the per-layer shading;
// furLayerParams = (layer step m, -, -, shadow strength); furAlphaDistance =
// (fade start, fade end) in m; furUvScales.x the height maps' tiling.
// Layer 0 (clip 0) is the lawn surface itself: it is drawn over the Quest
// pack's base (same mesh, pulled towards the camera) so the lawn takes its
// layer-0 shading at every distance; layers 1-7 are shells along the normal,
// alpha-tested, faded out between the two alpha distances.
// Albedo = DiffuseSampler (UV) x DiffuseHfSampler (UV2), fur restricted by
// FurMaskSampler (UV2, red). Self-contained like the other quest_* shaders
// (the fog block mirrors quest_opaque.gdshader).

uniform sampler2D diffuse_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D hf_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D mask_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D height_tex : filter_linear_mipmap, repeat_enable;
uniform bool has_hf = false;
uniform bool has_mask = false;
uniform int layer = 0;
uniform bool alpha_channel = false;   // odd layers: the height map's alpha
uniform float clip = 0.0;             // furAlphaClip[layer]
uniform float shadow = 1.0;           // furShadow[layer]
uniform float shadow_strength = 1.0;  // furLayerParams.w
uniform float height = 0.0;           // layer x furLayerParams.x (m), x vertex colour b
uniform vec2 alpha_distance = vec2(20.0, 30.0);
uniform float uv_scale = 1.0;
uniform float depth_bias = 0.0;
uniform float ao_power = 1.5;
uniform int debug_view = 0;   // QC_GRASS_DEBUG=1: layer 0 red, shells blue

global uniform vec3 gta_fog_col;
global uniform vec3 gta_fog_east_col;
global uniform vec3 gta_fog_near_col;
global uniform vec3 gta_haze_col;
global uniform vec3 gta_sun_dir;
global uniform vec4 gta_fog_params;
global uniform vec4 gta_haze_params;
global uniform vec4 gta_fog_shape;    // x: extra power of the optical depth, y: 1 / distance (m) where it starts
global uniform float gta_fog_alpha;
global uniform vec4 gta_mist;   // step 2 round 12: ground mist (extinction 1/m, 1 / scale height, base height, 0)
global uniform vec3 gta_art_amb;

float gta_extinction_height(float k, float h0, float h1, float H) {
	h0 = max(h0, 0.0);
	h1 = max(h1, 0.0);
	float x = (h1 - h0) / H;
	float f = abs(x) < 1e-3 ? 1.0 - 0.5 * x : (1.0 - exp(-x)) / x;
	return k * exp(-h0 / H) * f;
}

vec4 gta_fog(vec3 world, vec3 cam) {
	vec3 ray = world - cam;
	float d = length(ray);
	vec3 v = ray / max(d, 1e-4);
	float k = gta_extinction_height(gta_fog_params.x, cam.y - gta_fog_params.w, world.y - gta_fog_params.w, max(gta_fog_params.z, 1.0));
	// step 2 round 8: beyond 1 / gta_fog_shape.y m the optical depth grows as distance^(1 + gta_fog_shape.x)
	float shp = pow(max(d * gta_fog_shape.y, 1.0), gta_fog_shape.x);
	float fog_amt = (1.0 - exp(-max(d - gta_fog_params.y, 0.0) * k * shp)) * gta_fog_alpha;
	// step 2 round 12: ground mist (quest_environment MIST_*): an exponential layer over the ground under the
	// camera (gta_mist: extinction 1/m, 1 / scale height, base height, 0), in the fog's colour
	if (gta_mist.x > 0.0) {
		float mk = gta_extinction_height(gta_mist.x, cam.y - gta_mist.z, world.y - gta_mist.z, 1.0 / max(gta_mist.y, 1e-3));
		fog_amt = 1.0 - (1.0 - fog_amt) * exp(-d * mk);
	}
	// step 2 round 10: gta_fog_shape.z = 1 takes the sun's side of the fog by azimuth only (the
	// horizontal directions of the view and the sun), 0 by the 3D angle
	vec3 fv = normalize(mix(v, vec3(v.x, 0.0, v.z) + vec3(0.0, 1e-4, 0.0), gta_fog_shape.z));
	vec3 fsd = normalize(mix(gta_sun_dir, vec3(gta_sun_dir.x, 0.0, gta_sun_dir.z) + vec3(0.0, 1e-4, 0.0), gta_fog_shape.z));
	float sun_amt = pow(max(dot(fv, fsd), 0.0), gta_haze_params.w);
	vec3 dir_col = mix(gta_fog_east_col, gta_fog_col, sun_amt);
	vec3 fog_c = mix(gta_fog_near_col, dir_col, fog_amt);
	// step 2 round 11: the haze thins with height above the fog base when gta_fog_shape.w = 1 / scale height > 0
	// (quest_environment HAZE_HEIGHT; the hills behind Sandy Shores / Vinewood read milky at 0 = off)
	float hz_h = gta_fog_shape.w > 0.0 ? gta_extinction_height(1.0, cam.y - gta_fog_params.w, world.y - gta_fog_params.w, 1.0 / gta_fog_shape.w) : 1.0;
	float haze_amt = (1.0 - exp(-max(d - gta_haze_params.y, 0.0) * gta_haze_params.x * shp * hz_h)) * gta_haze_params.z;
	float a = 1.0 - (1.0 - fog_amt) * (1.0 - haze_amt);
	vec3 c = a > 1e-4 ? (gta_haze_col * haze_amt * (1.0 - fog_amt) + fog_c * fog_amt) / a : fog_c;
	return vec4(c, a);
}

varying float v_ao;
varying float v_art;

void vertex() {
	VERTEX += NORMAL * height * COLOR.b;
	POSITION = PROJECTION_MATRIX * (MODELVIEW_MATRIX * vec4(VERTEX, 1.0));
	POSITION.z += depth_bias * POSITION.w;
	// vertex colour: r natural AO (^1.5 as the pack), g artificial AO
	v_ao = pow(COLOR.r, ao_power);
	v_art = COLOR.g;
}

void fragment() {
	float m = has_mask ? texture(mask_tex, UV2).r : 1.0;
	float dist = length(VERTEX);
	if (layer > 0) {
		float fade = 1.0 - smoothstep(alpha_distance.x, alpha_distance.y, dist);
		// the strand map at its top level: mip filtering averages the thin
		// strands (mean 0.04-0.09) above the layers' clips, which turned every
		// layer into a solid sheet a few metres out
		vec4 ht = textureLod(height_tex, UV * uv_scale, 0.0);
		float h = (alpha_channel ? ht.a : ht.r) * m * fade;
		if (h <= clip) {
			discard;
		}
	}
	vec3 c = texture(diffuse_tex, UV).rgb;
	if (has_hf) {
		c *= texture(hf_tex, UV2).rgb;
	}
	c *= mix(1.0, shadow, shadow_strength);
	ALBEDO = c;
	if (debug_view == 1) { ALBEDO = layer == 0 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0); }
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	METALLIC = 0.0;
	AO = v_ao;
	AO_LIGHT_AFFECT = 0.0;
	EMISSION = c * gta_art_amb * v_art;
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}
