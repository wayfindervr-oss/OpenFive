shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx;

// GTA V procedural objects (litter, leaves, cans, stones) on the headset
// presets (scripts/world/quest_procplants.gd, step 1 round 10): every object in
// range baked into ONE mesh (world space, triangle soup), every diffuse
// texture a layer of one array (converter/build_quest_layers.py; layers of
// opaque materials carry alpha 1). The pack's simplifications for the map
// (FORMATS.md "Quest budget simplifications"): diffuse x vertex AO (colour
// r ^ ao_power), Lambert, no normal / spec maps, hard 0.5 alpha cut.
//   CUSTOM1  texture layer (x 255), decal flag (depth bias as quest_blend)
//   UV2      the object's root (Godot x, z): distance fade by a stable hash
// Self-contained (the fog block mirrors quest_opaque.gdshader).

uniform sampler2DArray diffuse_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec2 fade = vec2(7.5, 10.0);
uniform float ao_power = 1.5;
uniform float depth_bias = 0.00002;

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

varying flat float v_layer;
varying float v_ao;

void vertex() {
	vec2 root = UV2;
	float d = distance(root, INV_VIEW_MATRIX[3].xz);
	float h = fract(sin(root.x * 12.9898 + root.y * 78.233) * 43758.5453);
	float t = clamp((d - fade.x) / max(fade.y - fade.x, 0.01), 0.0, 1.0);
	if (h < t) {
		VERTEX = vec3(0.0);
	}
	POSITION = PROJECTION_MATRIX * (MODELVIEW_MATRIX * vec4(VERTEX, 1.0));
	if (CUSTOM1.g > 0.5) {
		POSITION.z += depth_bias * POSITION.w;
	}
	v_layer = floor(CUSTOM1.r * 255.0 + 0.5);
	v_ao = pow(COLOR.r, ao_power);
}

void fragment() {
	vec4 t = texture(diffuse_tex, vec3(UV, v_layer));
	ALBEDO = t.rgb;
	ALPHA = t.a;
	ALPHA_SCISSOR_THRESHOLD = 0.5;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	METALLIC = 0.0;
	AO = v_ao;
	AO_LIGHT_AFFECT = 0.0;
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}
