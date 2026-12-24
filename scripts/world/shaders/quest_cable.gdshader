shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, diffuse_lambert, specular_disabled, shadows_disabled;

// Quest variant of GTA V's "cable" shader (power lines), for
// scripts/world/quest_cables.gd (data: converter/build_quest_cables.py).
// Self-contained (no preprocessor lines): the fog block mirrors
// quest_opaque.gdshader / gta_fog.gdshaderinc; keep them in step.
//
// The mesh is a ribbon of zero width: NORMAL is the wire direction, UV.x the
// signed half width (m, x shader_radiusScale), UV.y the distance along. The
// vertex shader extrudes it sideways facing the camera. A wire narrower than
// min_pixels is drawn min_pixels wide with its alpha scaled by the covered
// fraction, raised to shader_fadeExponent (thin, distant wires fade out
// instead of turning into solid one-pixel lines).
// Colour: shader_cableDiffuse (0 on the map's cables) lit, plus
// shader_cableAmbient (0.4) x the scene's ambient light.

uniform vec3 cable_diffuse : source_color = vec3(0.0);
uniform float cable_ambient = 0.4;
uniform float fade_exponent = 1.0;
uniform float min_pixels = 2.0;
// round 5: 0.12 -> 0.03, refitted once the minimum width works: the Grove
// Street near wire is (69, 36, 48) in the reference, ours was (97, 99, 99)
uniform float ambient_scale = 0.03;
uniform float width_scale = 1.0;   // debug / tuning: the data's half width x this
uniform float px_per_m = 0.00094;   // pixel size at 1 m: 2 / (projection[1][1] x render height)

varying float v_alpha;

global uniform vec3 gta_fog_col;
global uniform vec3 gta_fog_east_col;
global uniform vec3 gta_fog_near_col;
global uniform vec3 gta_haze_col;
global uniform vec3 gta_sun_dir;
global uniform vec4 gta_fog_params;   // extinction (1/m), start (m), scale height (m), base height (m)
global uniform vec4 gta_haze_params;  // extinction (1/m), start (m), alpha, sun power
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

void vertex() {
	// the instance carries a translation only (quest_cables.gd)
	vec3 origin = MODEL_MATRIX[3].xyz;
	vec3 wpos = VERTEX + origin;
	vec3 tdir = normalize(NORMAL);
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec3 to_cam = cam - wpos;
	float dist = max(length(to_cam), 1e-4);
	vec3 side = cross(tdir, to_cam / dist);
	float sl = length(side);
	side = sl > 1e-4 ? side / sl : vec3(0.0, 1.0, 0.0);
	// world size of one pixel at this distance (per eye on the headset)
	// (px_per_m from quest_cables.gd: PROJECTION_MATRIX / VIEWPORT_SIZE read as
	// 0 in this vertex stage, so the minimum width never applied: round 5)
	float px = dist * px_per_m;
	float hw = abs(UV.x) * width_scale;
	float want = px * min_pixels * 0.5;
	v_alpha = hw >= want ? 1.0 : pow(clamp(hw / max(want, 1e-6), 0.0, 1.0), fade_exponent);
	wpos += side * max(hw, want) * (UV.x < 0.0 ? -1.0 : 1.0);
	VERTEX = wpos - origin;
	NORMAL = normalize(to_cam);
}

void fragment() {
	ALBEDO = cable_diffuse;
	EMISSION = vec3(cable_ambient * ambient_scale);
	ROUGHNESS = 1.0;
	ALPHA = v_alpha;
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}
