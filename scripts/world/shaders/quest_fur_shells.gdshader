shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx;

// GTA V's grass_fur lawn on the headset presets (scripts/world/quest_grass.gd,
// step 1 round 10): quest_fur.gdshader's layers in ONE draw. The mesh holds
// every lawn of one fur material in range (world space), one copy of the
// surface per drawn layer, the layer number in CUSTOM0.x; each vertex takes
// that layer's furAlphaClip / furShadow / height map from the arrays below
// (the desktop path binds one material per layer). Layer 0 is the lawn
// surface drawn over the pack's base (depth bias as the decals); shells past
// furAlphaDistance.y collapse in the vertex stage.
// Self-contained (the fog block mirrors quest_opaque.gdshader).

uniform sampler2D diffuse_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D hf_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D mask_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D height01 : filter_linear_mipmap, repeat_enable;
uniform sampler2D height23 : filter_linear_mipmap, repeat_enable;
uniform sampler2D height45 : filter_linear_mipmap, repeat_enable;
uniform sampler2D height67 : filter_linear_mipmap, repeat_enable;
uniform bool has_hf = false;
uniform bool has_mask = false;
uniform float clips[8];            // furAlphaClip03, 47
uniform float shadows[8];          // furShadow03, 47
uniform float layer_step = 0.004;  // furLayerParams.x (m), x vertex colour b
uniform float shadow_strength = 1.0;
uniform vec2 alpha_distance = vec2(20.0, 30.0);
uniform float uv_scale = 1.0;
uniform float depth_bias = 0.00002;
uniform float ao_power = 1.5;
uniform bool vertex_cut = false;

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
	float sun_amt = pow(max(dot(v, gta_sun_dir), 0.0), gta_haze_params.w);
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

varying flat int v_layer;
varying float v_ao;
varying float v_art;

void vertex() {
	// env round 33: CUSTOM0 = the surface's centre (world) and layer + 8 x ceil(radius m) (quest_grass.gd
	// fur_custom0). A shell collapses only when its whole surface is past the fade, every vertex alike: a cut by
	// each vertex's own distance stretched the triangles across it to the origin (the headset's "green bars")
	float w = CUSTOM0.w + 0.5;
	int l = int(mod(w, 8.0));
	float rad = floor(w / 8.0);
	v_layer = l;
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec3 wc = (MODEL_MATRIX * vec4(CUSTOM0.xyz, 1.0)).xyz;
	// (vertex_cut: the old per-vertex cut, for the before / after repro only; QC_FUR_VERTEX_CUT=1)
	float cut_d = vertex_cut ? distance((MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz, cam) : distance(wc, cam) - rad;
	if (l > 0 && cut_d > alpha_distance.y + 2.0) {
		VERTEX = vec3(0.0);   // the whole surface's shell past its fade: degenerate
	} else {
		VERTEX += normalize(NORMAL) * float(l) * layer_step * COLOR.b;
	}
	POSITION = PROJECTION_MATRIX * (MODELVIEW_MATRIX * vec4(VERTEX, 1.0));
	if (l == 0) {
		POSITION.z += depth_bias * POSITION.w;
	}
	v_ao = pow(COLOR.r, ao_power);
	v_art = COLOR.g;
}

void fragment() {
	float m = has_mask ? texture(mask_tex, UV2).r : 1.0;
	float dist = length(VERTEX);
	int l = v_layer;
	if (l > 0) {
		float fade = 1.0 - smoothstep(alpha_distance.x, alpha_distance.y, dist);
		// the strand map at its top level (quest_fur.gdshader)
		vec2 huv = UV * uv_scale;
		vec4 ht = l < 2 ? textureLod(height01, huv, 0.0) : (l < 4 ? textureLod(height23, huv, 0.0) : (l < 6 ? textureLod(height45, huv, 0.0) : textureLod(height67, huv, 0.0)));
		float h = ((l % 2) == 1 ? ht.a : ht.r) * m * fade;
		if (h <= clips[l]) {
			discard;
		}
	}
	vec3 c = texture(diffuse_tex, UV).rgb;
	if (has_hf) {
		c *= texture(hf_tex, UV2).rgb;
	}
	c *= mix(1.0, shadows[l], shadow_strength);
	ALBEDO = c;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	METALLIC = 0.0;
	AO = v_ao;
	AO_LIGHT_AFFECT = 0.0;
	EMISSION = c * gta_art_amb * v_art;
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}
