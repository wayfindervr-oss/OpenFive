shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_lambert, specular_schlick_ggx;

// GTA V grass batch instances (grass_batch shader; scripts/world/quest_grass.gd).
// MultiMesh custom data per instance = the batch record's ground colour (RGB,
// sRGB bytes / 255) and AO byte. The model's vertex colour r runs 0 at the
// root to 1 at the tip of each blade (urbandrygrass_01, proc_drygrasses01):
// the blade takes the ground colour at the root and its own texture at the
// tip. Alpha test at gAlphaTest (0x8409A33A, 0.25 on the batch models).
// Self-contained like the other quest_* shaders (fog block as quest_opaque).

uniform sampler2D diffuse_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float alpha_test = 0.25;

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
global uniform vec4 gta_foliage;
global uniform vec4 gta_wind;   // step 1 round 28 (quest_environment)
global uniform vec4 gta_wind2;  // step 1 round 29: w = grass bend (m)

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

varying vec3 v_ground;
varying float v_tip;
varying float v_ao;
varying flat float v_fade;
varying vec3 v_gn;
// step 1 round 25: past GROUND_NRM_NEAR m the blades take the ground normal (the instance's up axis) for their
// light, fully from GROUND_NRM_FAR m. With their own two-sided card normals the far clumps (Sandy Shores' dry
// grasses and scrub at 25-55 m, the coarser med model) drew as flat light / dark half-cards with dark rims on the
// sand, where the game's read as part of the ground (critics step1 r24, pair 03)
const float GROUND_NRM_NEAR = 10.0;
const float GROUND_NRM_FAR = 25.0;

void vertex() {
	vec3 g = INSTANCE_CUSTOM.rgb;
	v_ground = g * (g * (g * 0.305306011 + 0.682171111) + 0.012522878);  // sRGB -> linear
	// step 1 round 25b: a = (AO x 31 + 32 x fade x 31) / 1024 (quest_grass.gd _pack_ao_fade)
	float aq = floor(INSTANCE_CUSTOM.a * 1024.0 + 0.5);
	v_ao = mod(aq, 32.0) / 31.0;
	v_fade = floor(aq / 32.0) / 31.0;
	v_tip = COLOR.r;
	// step 1 round 28: wind (gta_wind, see quest_cutout): the blade bends by its tip weight (COLOR.r)
	if (gta_wind.z > 0.0) {
		vec3 wp0 = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
		float ph = dot(wp0.xz, vec2(0.61, 0.43));
		float sw = sin(gta_wind.w * 2.3 + ph) * 0.6 + sin(gta_wind.w * 4.1 + ph * 1.9) * 0.4;
		vec3 d = vec3(gta_wind.x, 0.0, gta_wind.y) * (0.3 + 0.7 * sw) * (gta_wind2.w * gta_wind.z * COLOR.r * COLOR.r);
		VERTEX += inverse(mat3(MODEL_MATRIX)) * d;
	}
	v_gn = normalize((MODEL_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
}

void fragment() {
	vec4 t = texture(diffuse_tex, UV);
	ALBEDO = mix(v_ground, t.rgb, v_tip);
	ALPHA = t.a;
	ALPHA_SCISSOR_THRESHOLD = alpha_test;
	// step 1 round 25b: the instance's fade as the game's screen-door dither (4 x 4 ordered)
	if (v_fade < 0.999) {
		ivec2 q = ivec2(FRAGCOORD.xy) & ivec2(3);
		int xy = q.x ^ q.y;
		int bv = ((xy & 1) << 3) | ((q.y & 1) << 2) | (xy & 2) | ((q.y & 2) >> 1);
		if ((float(bv) + 0.5) / 16.0 > v_fade) {
			discard;
		}
	}
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	METALLIC = 0.0;
	AO = v_ao;
	vec3 gnv = normalize((VIEW_MATRIX * vec4(v_gn, 0.0)).xyz);
	NORMAL = normalize(mix(NORMAL, gnv, smoothstep(GROUND_NRM_NEAR, GROUND_NRM_FAR, length(VERTEX))));
	AO_LIGHT_AFFECT = 0.0;
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}

// lit as the pack's other cut-out foliage (quest_cutout.gdshader light():
// wrapped Lambert, part of the sun shadow kept, transmission)
void light() {
	// perf round 6: a lamp out of its range / cone adds nothing (every lamp term is x ATTENUATION); the Mobile
	// renderer runs light() for each of up to 8 + 8 lamps on every fragment of the meshes they reach
	if (LIGHT_IS_DIRECTIONAL || ATTENUATION > 0.0) {
		float ndl = dot(NORMAL, LIGHT);
		float w = clamp((ndl + gta_foliage.x) / (1.0 + gta_foliage.x), 0.0, 1.0);
		float att = LIGHT_IS_DIRECTIONAL ? mix(1.0, ATTENUATION, gta_foliage.y) : ATTENUATION;
		float tr = max(-ndl, 0.0) * gta_foliage.w;
		float lk = LIGHT_IS_DIRECTIONAL ? (w + tr) : max(ndl, 0.0);
		DIFFUSE_LIGHT += LIGHT_COLOR * lk * att / PI;
	}
}
