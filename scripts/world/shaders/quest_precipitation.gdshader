shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

// Rain / snow near the head (weather.xml WeatherGpuFx drop systems and their
// *_emitter_drop / *_render_drop settings). One static mesh of quads; each
// quad's VERTEX holds its random position in the unit box. Everything moves in
// the vertex shader: falling at the system's speed, drifting with the wind,
// wrapped in a box around the camera that is fixed in the world (the drops do
// not swim with the head: VR-safe), drawn as velocity-aligned streaks (rain)
// or camera-facing flakes (snow). Self-contained (no preprocessor lines).
//   UV   corner (0..1)   CUSTOM0  (random a, b, c, d)

uniform vec3 box_size = vec3(45.0, 18.0, 35.0);   // emitter boxSize (x, z up, y) -> Godot (x, y, z)
uniform float density = 1.0;     // share of the quads in use (weather Rain / Snow)
uniform float fall_speed = 8.0;  // m/s
uniform vec3 wind = vec3(0.0);   // m/s (windInfluence applied)
uniform vec2 width = vec2(0.015, 0.03);
uniform vec2 streak_len = vec2(0.4, 0.6);
uniform vec4 colour : source_color = vec4(0.4, 0.4, 0.4, 0.2);
uniform bool streak = true;
uniform float near_fade = 0.6;   // render fadeNearFar.x .. y
uniform float far_fade = 30.0;
uniform float sim_time = 0.0;    // seconds (set by the script; restart-safe)
uniform sampler2D flake_tex : source_color, filter_linear_mipmap;   // core.ypt ptfx_snow_flake
uniform bool has_flake = false;
uniform float flake_stretch = 1.0;  // snow: flakes drawn as short streaks along their fall
// step 2 round 19: the system's own texture (weather.xml gpufx diffuseName: fxweather.ytd "snow" 2 x 2 flake shapes,
// "rain" 1 x 4 streaks) and its render settings' textureRowsColsStartEnd (rows, columns, first, last frame): each drop
// shows one frame, picked by its random value
uniform sampler2D drop_tex : source_color, filter_linear_mipmap;
uniform bool has_drop_tex = false;
uniform vec4 atlas = vec4(1.0, 1.0, 0.0, 0.0);
uniform float drop_tex_k = 1.0;   // the frame's alpha x this (quest_precipitation SNOW_TEX_K / RAIN_TEX_K)
global uniform vec3 gta_amb_down;
global uniform vec3 gta_light_col;
global uniform vec3 gta_art_amb;

varying float v_alpha;
varying vec2 v_uv;
varying vec4 v_flake;   // step 2 round 16: rotation (rad), sub-window zoom, offset (u, v) of each flake's sprite
varying vec2 v_cell;    // step 2 round 19: the drop's atlas frame (column, row)
varying float v_bokeh;  // step 2 round 21: the flake's near-lens weight (0 far, 1 at the lens)
uniform vec3 bokeh = vec3(0.0, 3.0, 0.5);   // step 2 round 21 (quest_precipitation SNOW_BOKEH_*): growth, reach (m), alpha at the lens

void vertex() {
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec4 r = CUSTOM0;
	float use = step(r.w, density);
	vec3 vel = vec3(wind.x, -fall_speed * mix(0.85, 1.15, r.x), wind.z);
	// world position, wrapped into a box centred on the camera
	vec3 p = VERTEX * box_size + vel * sim_time;
	vec3 base = cam - box_size * 0.5;
	p = base + mod(p - base, box_size);
	vec3 to_cam = cam - p;
	float d = length(to_cam);
	vec3 vd = to_cam / max(d, 1e-3);
	vec3 ax_u;
	vec3 ax_v;
	float w = mix(width.x, width.y, r.y);
	// step 2 round 13: snow flakes spread x0.6..1.6 in size (the game's flakes are irregular, not even dots)
	// step 2 round 16: and one in ten large (x2.2): the blizzard reference shows a few big irregular flakes among the fine ones
	float fs = fract(r.x * 7.31 + r.z * 3.17);
	w *= streak ? 1.0 : (fs > 0.9 ? 2.2 : mix(0.6, 1.4, fs / 0.9));
	// step 2 round 21: flakes near the lens (within bokeh.y m) grow up to 1 + bokeh.x times and go soft (critic env r20: our
	// falling snow small crisp dots where the game's shows large blurred flakes of varied size close to the camera)
	float bw = streak ? 0.0 : 1.0 - smoothstep(bokeh.y * 0.3, bokeh.y, d);
	w *= 1.0 + bokeh.x * bw;
	float l = streak ? mix(streak_len.x, streak_len.y, r.z) : w * flake_stretch;
	if (streak || flake_stretch > 1.01) {
		ax_v = normalize(vel);
		ax_u = normalize(cross(ax_v, vd));
	} else {
		ax_u = normalize(cross(vec3(0.0, 1.0, 0.0), vd));
		ax_v = cross(vd, ax_u);
	}
	vec2 c = UV - 0.5;
	p += ax_u * c.x * w + ax_v * c.y * l;
	// step 2 round 14: flakes fade out over the first 2.4 m (critic env r15: crisp star sprites in front of everything;
	// the game's near flakes are small, soft and barely visible in light snow)
	float nf = streak ? near_fade : max(near_fade, 0.6) * mix(4.0, 0.8, step(0.001, bokeh.x));
	v_alpha = use * smoothstep(nf * 0.5, nf, d) * (1.0 - smoothstep(far_fade * 0.6, far_fade, d)) * mix(1.0, bokeh.z, bw);
	v_bokeh = bw;
	v_uv = UV;
	// step 2 round 16: snow render settings rotSpeedMinMax -5..5 rad/s; each flake shows its own part of the sprite (the
	// game's snow atlas holds four flake shapes, textureRowsColsStartEnd 2 x 2, not in our data: a window into the one
	// ptfx_snow_flake crystal stands in for them)
	v_flake = vec4(r.z * 6.2832 + sim_time * mix(-5.0, 5.0, r.y), mix(0.45, 0.8, fract(r.y * 5.71)), fract(r.x * 3.91) - 0.5, fract(r.z * 4.37) - 0.5);
	float nfr = max(atlas.w - atlas.z + 1.0, 1.0);
	float fi = atlas.z + min(floor(fract(r.y * 13.7 + r.z * 2.9) * nfr), nfr - 1.0);
	v_cell = vec2(mod(fi, max(atlas.y, 1.0)), floor(fi / max(atlas.y, 1.0)));
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(p, 1.0);
	if (use < 0.5) {
		POSITION = vec4(0.0, 0.0, -2.0, 1.0);
	}
}

void fragment() {
	vec2 q = v_uv * 2.0 - 1.0;
	float edge;
	vec2 grid = max(atlas.yx, vec2(1.0));   // (columns, rows)
	if (has_drop_tex && streak) {
		// step 2 round 19: the rain texture's streak (frame per drop), along the fall
		edge = texture(drop_tex, (v_cell + vec2(v_uv.x, 1.0 - v_uv.y)) / grid).a * drop_tex_k;
	} else if (has_drop_tex) {
		// step 2 round 19: the game's own flake shapes (snow 2 x 2), turning (rotSpeedMinMax)
		float cs = cos(v_flake.x);
		float sn = sin(v_flake.x);
		vec2 fq = mat2(vec2(cs, sn), vec2(-sn, cs)) * q;
		vec2 fuv = clamp(0.5 + fq * 0.5, vec2(0.0), vec2(1.0));
		edge = texture(drop_tex, (v_cell + fuv) / grid).a * drop_tex_k * smoothstep(1.0, 0.8, length(q));
	} else if (streak) {
		// a thin, faint streak: bright core, soft sides, tapered ends
		edge = exp(-q.x * q.x * 9.0) * (1.0 - pow(abs(q.y), 3.0));
	} else if (has_flake) {
		// step 2 round 14: a soft blob with a hint of the sprite (the ptfx_snow_flake star read crisp and oversized)
		// step 2 round 16: the sprite's shape leads (critic env r17: "round uniform flake dots"; the references' flakes are
		// irregular): a rotated window into the crystal, its own part per flake, over a smaller soft core
		float b = max(1.0 - dot(q, q), 0.0);
		float cs = cos(v_flake.x);
		float sn = sin(v_flake.x);
		vec2 fq = mat2(vec2(cs, sn), vec2(-sn, cs)) * q;
		vec2 fuv = 0.5 + fq * 0.5 * v_flake.y + v_flake.zw * (1.0 - v_flake.y) * 0.8;
		edge = b * b * b * 0.45 + textureLod(flake_tex, fuv, 1.0).a * 1.1 * smoothstep(1.0, 0.7, length(q));
	} else {
		edge = max(1.0 - dot(q, q), 0.0);
	}
	// lit like GTA's rain (diffuse + ambient), neutral: the drops take the
	// scene's light level, not the orange of the artificial ambient
	// step 2 round 21: near the lens the flake is an out-of-focus disc (soft, even)
	edge = mix(edge, smoothstep(1.0, 0.2, length(q)) * 0.9, v_bokeh);
	vec3 lit = gta_amb_down + gta_art_amb + gta_light_col * 0.15;
	float lum = dot(lit, vec3(0.2126, 0.7152, 0.0722));
	ALBEDO = colour.rgb * lum * 2.0;
	ALPHA = clamp(colour.a * edge * v_alpha, 0.0, 1.0);
}
