shader_type spatial;
render_mode blend_mix, depth_draw_always, cull_disabled, unshaded;

// Quest water (water.xml quads), self-contained (no preprocessor lines) so it
// compiles the same on the headset. Driven by the game's data:
//   * body colour: graphics.ytd waterfog (the island's water colour map over
//     watertune.xml FogMin..FogMax), falling back to watertune WaterColor; lit
//     by the timecycle's natural ambient and the sun / moon, so it follows the
//     time of day;
//   * waves: two scrolling layers of graphics.ytd waterbump (normal in G / A),
//     strength from weather.xml RippleBumpiness, speed from the wind;
//   * reflection: the timecycle sky (zenith .. azimuth transition colours)
//     along the reflected ray, timecycle water_reflection, Schlick fresnel
//     (f0 0.02); sun / moon highlight with watertune SpecularFalloff x
//     timecycle water_specular_intensity;
//   * fog: the map shaders' GTA fog block.
// No planar reflection of the city (budget): the sky only.

global uniform vec3 gta_sky_zenith;
global uniform vec3 gta_sky_horizon;
global uniform vec3 gta_light_dir;
global uniform vec3 gta_light_col;
global uniform vec3 gta_amb_down;
global uniform vec4 gta_water_params;   // water_reflection, water_specular_intensity, wind, ripple bumpiness
global uniform sampler2D gta_tex_waterbump : filter_linear_mipmap, repeat_enable;
global uniform sampler2D gta_tex_waterfog : source_color, filter_linear, repeat_disable;
global uniform float gta_hour;
// step 2 round 9 (fitted, quest_environment WATER_*): sky reflection x, sun / moon glint exponent x,
// body colour x, swell (a third, long bump layer) amplitude
global uniform vec4 gta_water_tune;
// step 2 round 13: the sky's glow around the sun (rgb, already on the sky's scale; w = its power on the
// reflected direction's angle to the sun): the reflection of the low sun's glowing sky
global uniform vec4 gta_sun_glow;
global uniform vec4 gta_water_sparkle;   // step 2 round 15: sun sparkle share, noise scale (1/m), threshold, reach (m)
global uniform vec4 gta_sea_horizon;     // step 2 round 21: the sky dome's horizon colour (rgb), the far sea's share of it (a)
global uniform vec4 gta_sea_horizon2;    // step 2 round 21: x, y = the distance band (m) over which the far sea takes it
uniform vec3 water_color : source_color = vec3(0.0, 0.098, 0.11);   // watertune WaterColor 0x1A00191C
uniform vec4 fog_rect = vec4(-4000.0, -4000.0, 4500.0, 8000.0);     // watertune FogMin / FogMax (GTA x, y)
uniform float spec_falloff = 1118.0;
uniform float opacity = 0.85;
uniform float reflect_mult = 1.0;
// round 6e: absorption along the view ray through the water (m of path for
// 1/e). The game's sea reads opaque within 1-2 m (dinghy rows off Del Perro:
// no seabed visible; ours showed the sand, rocks and a sunken pier under the
// boat). Shallow shore water stays see-through. Fitted on the dinghy rows.
uniform float absorb_m = 0.6;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;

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

varying vec3 v_wpos;

float gta_extinction_height(float k, float h0, float h1, float H) {
	// mean of k * exp(-h / H) along the segment between heights h0 and h1,
	// written as exp(-h0/H) * (1 - exp(-x)) / x, x = (h1 - h0) / H (stable for small x)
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
	// combine (playtest round 16, the game's 18:00 / 12:00 / 19:00 references above Grapeseed): the haze first, the
	// fog over it (it was the haze over the fog: the GLOBAL keys' deep-blue dusk haze turned the far hills night-blue)
	float a = 1.0 - (1.0 - fog_amt) * (1.0 - haze_amt);
	vec3 c = a > 1e-4 ? (gta_haze_col * haze_amt * (1.0 - fog_amt) + fog_c * fog_amt) / a : fog_c;
	return vec4(c, a);
}

vec2 bump(vec2 uv) {
	vec4 t = texture(gta_tex_waterbump, uv);
	return vec2(t.a, t.g) * 2.0 - 1.0;
}

void vertex() {
	v_wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec3 vd = normalize(cam - v_wpos);
	float dist = length(cam - v_wpos);
	// waves: two layers drifting with the wind (game time from gta_hour keeps them in sync with the clock)
	float t = TIME * (0.6 + gta_water_params.z);
	vec2 p = v_wpos.xz;
	vec2 b = bump(p * 0.045 + vec2(t * 0.011, t * 0.007)) + bump(p * 0.11 - vec2(t * 0.017, -t * 0.013)) * 0.6;
	// the long swell the game's sea shows out to the horizon (lines across the view)
	// (off: WATER_SWELL 0; no extra fetch then)
	vec2 sw = gta_water_tune.w > 0.0 ? bump(p * vec2(0.004, 0.012) + vec2(t * 0.002, 0.0)) * gta_water_tune.w : vec2(0.0);
	float strength = gta_water_params.w * 0.6 * clamp(1.0 - dist / 600.0, 0.15, 1.0);
	vec3 n = normalize(vec3(b.x * strength + sw.x, 1.0, b.y * strength + sw.y));
	float cosv = clamp(dot(n, vd), 0.0, 1.0);
	float fr = 0.02 + 0.98 * pow(1.0 - cosv, 5.0);
	vec3 r = reflect(-vd, n);
	vec3 sky = mix(gta_sky_horizon, gta_sky_zenith, pow(clamp(r.y, 0.0, 1.0), 0.5));
	sky += gta_sun_glow.rgb * pow(max(dot(r, gta_sun_dir), 0.0), gta_sun_glow.w);
	// body: the island's water colour map, lit by the ambient and the sun / moon
	vec2 fuv = vec2((p.x - fog_rect.x) / (fog_rect.z - fog_rect.x), (fog_rect.w + p.y) / (fog_rect.w - fog_rect.y));
	vec3 body = texture(gta_tex_waterfog, fuv).rgb;
	body = (body.r + body.g + body.b) > 0.01 ? body : water_color;
	vec3 lit = gta_amb_down + gta_light_col * max(gta_light_dir.y, 0.0) * 0.5;
	vec3 c = body * lit * 1.5 * gta_water_tune.z * (1.0 - fr);
	c += sky * fr * gta_water_params.x * 0.5 * reflect_mult * gta_water_tune.x;
	float sp = pow(max(dot(r, normalize(gta_light_dir)), 0.0), spec_falloff * 0.25 * gta_water_tune.y) * gta_water_params.y;
	c += gta_light_col * sp * step(0.0, gta_light_dir.y);
	// step 2 round 15: sun sparkle (gta_water_sparkle: share, noise scale 1/m, threshold, reach m). The game's noon sea
	// near the pier glitters with small sun glints on the wave facets (critic env r16: ours a flat teal); fine fast
	// facets, a sharp lobe on the sun, faded out with distance (no shimmer far away). By day only
	if (gta_water_sparkle.x > 0.0 && gta_sun_dir.y > 0.01 && dist < gta_water_sparkle.w) {
		// sparse facets that catch the sun: the product of two drifting fine noise layers, thresholded at
		// gta_water_sparkle.z (the reference's glints show at noon although the view and the sun are ~70 deg apart, so a
		// specular lobe on our gentle normals never reaches them), brighter towards the sun's side
		vec2 q = p * gta_water_sparkle.y;
		float s1 = texture(gta_tex_waterbump, q + vec2(t * 0.013, t * 0.007)).g;
		float s2 = texture(gta_tex_waterbump, q * 1.37 - vec2(t * 0.011, -t * 0.017)).a;
		// step 2 round 16: gathered on the sun's azimuth (critic env r17: ours spread evenly like confetti; the game's glitter
		// lies in a band towards the sun, at the frame's left in the pier 12:00 view): the reflected ray's horizontal direction
		// against the sun's, to the power 6, no floor
		vec2 rh = normalize(r.xz + 1e-5);
		vec2 lh = normalize(gta_light_dir.xz + 1e-5);
		// (step 2 round 16: with the low sun a narrow glitter path on its azimuth, power 60, instead of none: the pier 19:30
		// reference glitters under the sun where ours drew a smooth vertical column)
		float hi_sun = smoothstep(0.15, 0.35, gta_sun_dir.y);
		float g = smoothstep(gta_water_sparkle.z, 1.0, s1 * s2 * 2.0) * 1.6 * pow(max(dot(rh, lh), 0.0), mix(60.0, 6.0, hi_sun));
		c += gta_light_col * g * gta_water_sparkle.x * (1.0 - smoothstep(gta_water_sparkle.w * 0.4, gta_water_sparkle.w, dist)) * mix(4.0, 1.0, hi_sun);   // (round 15: a high sun only, they covered the sea at 19:30; round 16: gathered on the azimuth, x4 for the dim low sun)
	}
	// step 2 round 21: the far sea runs into the sky's horizon colour (gta_sea_horizon: rgb = the dome's colour at the
	// horizon, a = share; xy of gta_sea_horizon2 = the distance band, m). Critic env r20, pier 19:30 / 23:00: a hard
	// horizon line, our far sea darker than the near sea (23:00: six black rows under the horizon, 19:30 74 against the
	// near 95) where the game's far sea lightens into the horizon haze over a few rows
	float hzk = gta_sea_horizon.a * smoothstep(gta_sea_horizon2.x, gta_sea_horizon2.y, dist);
	c = mix(c, gta_sea_horizon.rgb, hzk);
	ALBEDO = c;
	// path length through the water: from this surface point to the scene
	// point behind it (the opaque depth buffer)
	float sd = texture(depth_tex, SCREEN_UV).r;
	vec4 sv = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, sd, 1.0);
	sv.xyz /= sv.w;
	float path = max(length(sv.xyz) - length(VERTEX), 0.0);
	float trans = sd <= 0.0 ? 0.0 : exp(-path / max(absorb_m, 0.01));
	ALPHA = mix(1.0 - trans * (1.0 - opacity), 1.0, fr);
	vec4 fg = gta_fog(v_wpos, cam);
	fg.rgb = mix(fg.rgb, gta_sea_horizon.rgb, hzk);
	FOG = fg;
}
