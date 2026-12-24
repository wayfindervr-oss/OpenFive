shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

// Boats round 2 (11-05): the foam trail a boat leaves on the water (BoatWake). One ribbon a boat, laid on the
// surface just over the water quads. The foam is the game's own water foam map (graphics.ytd waterfoam: one channel
// of turbulent foam, 1024 x 1024, tiling), sampled in world space at two scales so the trail breaks up as the game's
// does; its strength per vertex (COLOR.a: the boat's speed when the sample was laid, fading with age) and across the
// ribbon (UV.x -1 .. 1: a bright prop-wash core, frayed edges). Lit as the water's diffuse terms are: the timecycle's
// natural ambient (gta_amb_down) and the sun / moon (gta_light_col over gta_light_dir).
// INFERRED (no public source for how the game draws its wake; ask for real-game captures): the tile size, the core
// width, the brightness.

global uniform vec3 gta_light_dir;
global uniform vec3 gta_light_col;
global uniform vec3 gta_amb_down;
uniform sampler2D foam_tex : hint_default_black, filter_linear_mipmap, repeat_enable;
uniform float tile_m = 7.0;          // m a foam tile covers on the water
uniform float core = 0.35;           // the bright core's half width (of the ribbon's half width)
uniform float brightness = 0.95;     // foam albedo
uniform float max_alpha = 0.8;       // the densest foam's cover
uniform float far_fade_m = 180.0;    // gone by this distance (the low-LOD wake effect takes over past 200 m)

varying vec3 v_wpos;

void vertex() {
	v_wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float across = abs(UV.x);
	// (the core: the propeller's churn; the edges: the spreading wash, frayed by the foam map)
	float prof = mix(0.55, 1.0, 1.0 - smoothstep(0.0, core, across)) * (1.0 - smoothstep(0.55, 1.0, across));
	float f1 = texture(foam_tex, v_wpos.xz / tile_m).r;
	float f2 = texture(foam_tex, v_wpos.xz / (tile_m * 2.7) + vec2(0.37, 0.11)).r;
	// (patchy: the foam map's thin parts let the water through, as broken foam does; the age (COLOR.a) thins it more)
	float foam = smoothstep(0.3 + 0.35 * (1.0 - COLOR.a), 0.9, f1 * (0.6 + 0.8 * f2));
	// (the edge eaten by the foam: where the map is thin the trail ends ragged)
	float edge = smoothstep(across - 0.2, across + 0.1, f1 + 0.3);
	float d = length(v_wpos - CAMERA_POSITION_WORLD);
	float a = max_alpha * sqrt(COLOR.a) * prof * foam * edge * (1.0 - smoothstep(far_fade_m * 0.7, far_fade_m, d));
	vec3 lit = gta_amb_down + gta_light_col * max(gta_light_dir.y, 0.0) * 0.6;
	ALBEDO = min(vec3(brightness) * lit, vec3(1.0));
	ALPHA = clamp(a, 0.0, 1.0);
}
