shader_type spatial;
render_mode blend_mix, depth_draw_always, cull_disabled, shadows_disabled;

// GTA's small water shaders (water_fountain, water_poolenv ...: the Legion
// Square fountain, pools) for the Quest path. Self-contained. Parameters are
// the drawable's own ShaderFX values (pack v8 / the desktop side path in
// quest_water_props.gd): FogColor (the water's colour), SpecularIntensity /
// SpecularFalloff (sun / moon glint), RippleScale / RippleBumpiness /
// RippleSpeed (graphics.ytd waterbump, normal in G / A, the same texture the
// ocean uses). Reflection: the timecycle sky along the reflected ray with
// Schlick fresnel (no planar reflection: Quest budget).

uniform vec3 fog_color = vec3(0.65, 0.76, 0.78);
uniform float spec_falloff = 2000.0;
uniform float spec_intensity = 10.0;
uniform float ripple_scale = 0.2;
uniform float ripple_bump = 0.5;
uniform float ripple_speed = 1.0;
uniform float body_k = 0.18;       // FogColor x ambient -> the basin's dark body (fitted)
uniform float sky_k = 0.35;      // round 6e: 0.5 -> 0.35 (basin 15-20 % over the game's by day)
uniform float ripple_k = 0.3;    // step 2 round 23: 0.6 -> 0.3 (critic env r22, rows 01 / 06 / 10 / 16 / 17: a full rippled reflective pool, a tiled blue cell pattern at dawn; the game's basin is murky and flat, fine detail 4.1 against our 5.7). round 6e: 0.35 -> 0.6 (critics: "flat disc"; the game's basin is broken up by ripples)
// round 6e: the map's lamps (the fountain's own uplights) light the water: their
// diffuse on the body and sharp glints on the ripples (custom light(); the sun and
// the sky stay in the emission term above). Night reference: basin 36 vs ours 10.
uniform float lamp_albedo = 0.25;
uniform float lamp_glint = 3.0;
uniform float opacity = 0.12;    // shallow, clear: the basin's pebble bed shows through (rain / clear references)
// pack v8 (build_quest_pack WATER_PROP): the parameters come per vertex instead:
// CUSTOM0.rgb FogColor, CUSTOM0.a SpecularIntensity / 16,
// CUSTOM1 (RippleScale, RippleBumpiness, SpecularFalloff, RippleSpeed) half floats
uniform bool use_vertex_params = false;
varying vec3 v_fog;
varying vec4 v_rip;   // ripple scale, ripple bumpiness, specular falloff, ripple speed
varying float v_spec;

global uniform vec3 gta_sky_zenith;
global uniform vec3 gta_sky_horizon;
global uniform vec3 gta_light_dir;
global uniform vec3 gta_light_col;
global uniform vec3 gta_amb_down;
global uniform float gta_night;   // the lamps' terms by night only (the real lights stay on by day; rain noon basin went blue)
global uniform vec4 gta_water_params;   // water_reflection, water_specular_intensity, wind, ripple bumpiness
global uniform sampler2D gta_tex_waterbump : filter_linear_mipmap, repeat_enable;
global uniform vec4 gta_mist;   // step 2 round 14: the ground mist (extinction 1/m, ...): steam over the basin in cold weather
global uniform vec4 gta_fountain;   // step 2 round 14: screen reflection share, ripple distortion, mist share, mist opacity (quest_environment FOUNTAIN_*)
global uniform vec4 gta_wet;        // step 2 round 15: wetness, puddles, snow cover (the snow pass), rain
global uniform vec4 gta_fountain2;  // step 2 round 15: rain: reflection cut, ripple gain, splash share, splash scale (1/m)
global uniform vec4 gta_fountain3;  // step 2 round 16: snow-mist reflection cut, SnowMist (gta_mist.x) at full cut, rain body share
global uniform vec4 gta_fountain4;  // environment round 10-27: day sky reflection share, (unused), day scene reflection share

// step 2 round 14: the scene in the basin (critic env r15: a flat dark disc in every row where the game's water
// mirrors the pillars, the cubes and, at night, the lit windows and lamps, broken by ripples). The game draws its
// water reflections from a reflection pass; ours marches the reflected ray through the depth buffer (16 steps,
// up to ~40 m) and reads the opaque frame. Desktop (high preset) only: quest_water_props compiles this branch
// with FOUNTAIN_SSR defined; without it the shader reads no screen or depth copy (headset budget).
// step 1 round 25: by day the reflections (sky and scene) x FOUNTAIN_DAY_REFL and the water at least FOUNTAIN_DAY_ALPHA
// opaque (night unchanged: fitted on the 23:00 rows). Critics step1 r24, Legion 14:00: our basin a glossy dark mirror
// broken into a tiled pattern of the pillars, where the game's reads as murky flat water over the bed (basin mean
// 61 / 62 / 67, sd 13; ours 75 / 75 / 71, sd 21)
// (environment round 10-27: now gta_fountain4.z, quest_environment FOUNTAIN_DAY_SCENE; was const FOUNTAIN_DAY_REFL 0.25) // step 1 r28: 0.3 read as a dry gravel bed (critics r27); r30: 0.65 read as a translucent water plane, the game's 14:00 basin is near-dry with a wet stain (critics r29)
const float FOUNTAIN_DAY_ALPHA = 0.3;   // r30: 0.55 -> 0.3 (a darker wet bed, little mirror)
#ifdef FOUNTAIN_SSR
uniform sampler2D fountain_screen : hint_screen_texture, filter_linear_mipmap, repeat_disable;
uniform sampler2D fountain_depth : hint_depth_texture, filter_nearest, repeat_disable;
vec4 fountain_ssr(vec3 p0, vec3 r, mat4 view, mat4 proj, mat4 inv_proj) {
	float t = 0.25;
	for (int i = 0; i < 16; i++) {
		vec3 p = p0 + r * t;
		vec4 vp = view * vec4(p, 1.0);
		vec4 cp = proj * vp;
		if (cp.w <= 0.0) {
			break;
		}
		vec2 uv = cp.xy / cp.w * 0.5 + 0.5;
		if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
			break;
		}
		float d = texture(fountain_depth, uv).r;
		vec4 sv = inv_proj * vec4(uv * 2.0 - 1.0, d, 1.0);
		float zs = sv.z / sv.w;
		float dz = zs - vp.z;   // > 0: the ray is behind the visible surface
		if (dz > 0.0 && dz < 0.6 + t * 0.15) {
			vec2 e = smoothstep(vec2(0.0), vec2(0.08), uv) * smoothstep(vec2(0.0), vec2(0.08), 1.0 - uv);
			return vec4(textureLod(fountain_screen, uv, 1.0).rgb, e.x * e.y);
		}
		t *= 1.35;
	}
	return vec4(0.0);
}
#endif

varying vec3 v_wpos;

vec2 bump(vec2 uv) {
	vec4 t = texture(gta_tex_waterbump, uv);
	return vec2(t.a, t.g) * 2.0 - 1.0;
}

void vertex() {
	v_wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	if (use_vertex_params) {
		v_fog = CUSTOM0.rgb;
		v_spec = CUSTOM0.a * 16.0;
		v_rip = CUSTOM1;
	} else {
		v_fog = fog_color;
		v_spec = spec_intensity;
		v_rip = vec4(ripple_scale, ripple_bump, spec_falloff, ripple_speed);
	}
}

void fragment() {
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec3 vd = normalize(cam - v_wpos);
	vec3 fog_c = v_fog;
	float t = TIME * 0.05 * v_rip.w;
	vec2 p = v_wpos.xz * v_rip.x;
	vec2 b = bump(p + vec2(t, t * 0.7)) + bump(p * 1.7 - vec2(t * 1.3, -t * 0.9)) * 0.6;
	// step 2 round 15: rain on the basin (critic env r16: the game's rain basin is dark water broken by drop rings and
	// splashes; ours a smooth light mirror tinted blue): fine fast ripples x gta_fountain2.y, the reflection cut by
	// gta_fountain2.x, flickering splash specks (gta_fountain2.z share, .w scale)
	float rain = clamp(gta_wet.w, 0.0, 1.0);
	b += (bump(v_wpos.xz * gta_fountain2.w * 0.35 + vec2(TIME * 0.41, -TIME * 0.37)) + bump(v_wpos.xz * gta_fountain2.w * 0.6 - vec2(TIME * 0.29, TIME * 0.53))) * rain * gta_fountain2.y;
	float rk = 1.0 - rain * gta_fountain2.x;
	// step 2 round 16: in snow-mist weather (snowlight, snow, blizzard) the mirror goes (critic env r17: a flat glossy pale disc;
	// the references show the dark pebble bed under the steam, sd 12-22 against our mirror's 26-29)
	float mcut = clamp(gta_mist.w / max(gta_fountain3.y, 1e-5), 0.0, 1.0) * gta_fountain3.x;
	rk *= 1.0 - mcut;
	// step 2 round 21: at night the sky's share goes (gta_fountain3.w x gta_night). Critic env r20, Legion 23:00: our basin
	// lit bright blue (the night sky's zenith / horizon colours on the fresnel) where the game's is dark water with the
	// uplights' glints; the scene reflection (SSR: the uplights, the windows) stays
	float nsk = 1.0 - gta_fountain3.w * gta_night;
	vec3 n = normalize(vec3(b.x * v_rip.y * ripple_k, 1.0, b.y * v_rip.y * ripple_k));
	float cosv = clamp(dot(n, vd), 0.0, 1.0);
	float fr = 0.02 + 0.98 * pow(1.0 - cosv, 5.0);
	vec3 r = reflect(-vd, n);
	vec3 sky = mix(gta_sky_horizon, gta_sky_zenith, pow(clamp(r.y, 0.0, 1.0), 0.5));
	vec3 lit = gta_amb_down + gta_light_col * max(gta_light_dir.y, 0.0) * 0.25;
	vec3 c = fog_c * fog_c * lit * body_k * (1.0 - fr) * mix(1.0, gta_fountain3.z, rain);
	// the basin mirrors the dark plaza and structures around it more than the
	// sky (rain reference: a dark rippled surface): sky term x0.5 (fitted)
	c *= mix(1.0, 0.5, gta_fountain3.w * gta_night);
	float dayk = mix(gta_fountain4.z, 1.0, clamp(gta_night, 0.0, 1.0));
	// environment round 10-27: by day the sky's reflection at gta_fountain4.x (was dayk, as the scene's) and added over the
	// bed rather than blended at the water's opacity (below: skyc / ALPHA): a reflection is not dimmed by how much of the
	// bed shows through. Step 1 r32, all four critics: the basin read dry; game 57 / 59 / 66, ours 53 / 55 / 52
	float nightw = clamp(gta_night, 0.0, 1.0);
	float skyk = mix(gta_fountain4.x, 1.0, nightw);
	vec3 skyc = sky * fr * max(gta_water_params.x, 0.25) * sky_k * rk * nsk * skyk;
	vec4 sr = vec4(0.0);
#ifdef FOUNTAIN_SSR
	// the scene's reflection replaces the sky's where the ray finds it (the frame is already exposed and tone-
	// independent here: the opaque pass's linear colour)
	vec3 rr = normalize(reflect(-vd, normalize(vec3(n.x * gta_fountain.y, 1.0, n.z * gta_fountain.y))));
	sr = fountain_ssr(v_wpos, rr, VIEW_MATRIX, PROJECTION_MATRIX, INV_PROJECTION_MATRIX);
	sr.a *= rk * dayk;
	skyc *= 1.0 - sr.a;
	c += sr.rgb * fr * gta_fountain.x * sr.a;
#endif
	// (the splash specks: a new pattern 8 times a second)
	if (rain > 0.0 && gta_fountain2.z > 0.0) {
		float fl = floor(TIME * 8.0);
		vec2 o = fract(vec2(fl * 0.6180339, fl * 0.7548777));
		float spl = smoothstep(0.8, 0.95, texture(gta_tex_waterbump, v_wpos.xz * gta_fountain2.w + o).g);
		c += vec3(dot(gta_amb_down, vec3(0.2126, 0.7152, 0.0722))) * spl * rain * gta_fountain2.z * gta_fountain3.z;
	}
	float sp = pow(max(dot(r, normalize(gta_light_dir)), 0.0), v_rip.z * 0.25) * v_spec * 0.1;
	c += gta_light_col * sp * step(0.0, gta_light_dir.y);
	// the drawable also holds the jets (steep faces): drawn as a faint spray,
	// not as a mirror (they read as white spikes under an overcast sky)
	vec3 gn = normalize(cross(dFdx(v_wpos), dFdy(v_wpos)));
	float jet = 1.0 - smoothstep(0.6, 0.85, abs(gn.y));
	// step 2 round 14: steam over the cold basin (the snow references' water reads light grey, 124 against our dark 62):
	// the ground mist's density decides it, lit by the ambient
	float mist = gta_fountain.z * (1.0 - exp(-gta_mist.w * 150.0));
	c = mix(c, vec3(dot(lit, vec3(0.2126, 0.7152, 0.0722)) * 0.45), mist);
	skyc *= (1.0 - mist) * (1.0 - jet);
	EMISSION = mix(c, lit * fog_c * 0.35, jet);
	ALBEDO = fog_c * lamp_albedo * gta_night;
	AO = 0.0;               // no Godot ambient: the sky term above is the water's ambient
	AO_LIGHT_AFFECT = 0.0;
	ROUGHNESS = 0.1;
	NORMAL = normalize((VIEW_MATRIX * vec4(n, 0.0)).xyz);
	ALPHA = mix(mix(mix(mix(max(opacity, FOUNTAIN_DAY_ALPHA), opacity, clamp(gta_night, 0.0, 1.0)), 0.35, fr), 0.12, jet), 1.0, mist * gta_fountain.w);
	// (a found reflection is opaque in proportion: blended at the bed's 12-35 % it barely showed)
	ALPHA = max(ALPHA, clamp(sr.a * fr * gta_fountain.x * 2.0, 0.0, 0.9));   // grazing views still show the bed (rain reference)
	// step 2 round 15: under the snow pass the basin is snowed over (the snow-pass references: a white basin, no water):
	// the water goes and the bed below takes the map shaders' snow pass
	// (rain: the stirred water hides the pale bed, the game's rain basin reads dark, 51 against our 85)
	// (step 2 round 16: not on the jets' steep faces: at 0.8 their teal body drew a flat blue ring around the rain basin,
	// critic env r17)
	ALPHA = mix(ALPHA, max(ALPHA, 0.8), rain * gta_fountain2.x * (1.0 - jet));
	ALPHA *= 1.0 - smoothstep(0.2, 0.8, gta_wet.z);
	// the sky's reflection on top of the blend: / ALPHA by day (out = EMISSION x ALPHA + bed x (1 - ALPHA)); at night as before
	EMISSION += skyc * mix(1.0 / max(ALPHA, 0.1), 1.0, nightw) * (1.0 - smoothstep(0.2, 0.8, gta_wet.z));
}

// lamps only (the sun is in the emission term): diffuse on the body, glints on the ripples
void light() {
	// perf round 6: a lamp out of its range / cone adds nothing (every lamp term is x ATTENUATION); the Mobile
	// renderer runs light() for each of up to 8 + 8 lamps on every fragment of the meshes they reach
	if (LIGHT_IS_DIRECTIONAL || ATTENUATION > 0.0) {
		if (!LIGHT_IS_DIRECTIONAL) {
			float ndl = max(dot(NORMAL, LIGHT), 0.0);
			DIFFUSE_LIGHT += LIGHT_COLOR * ATTENUATION * ndl / PI;
			vec3 h = normalize(LIGHT + VIEW);
			SPECULAR_LIGHT += LIGHT_COLOR * ATTENUATION * pow(max(dot(NORMAL, h), 0.0), 200.0) * lamp_glint * gta_night;
		}
	}
}
