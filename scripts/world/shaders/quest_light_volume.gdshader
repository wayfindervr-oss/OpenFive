shader_type spatial;
render_mode blend_add, depth_draw_never, depth_test_disabled, cull_front, unshaded, shadows_disabled, fog_disabled;

// Light volumes (round 6e): the map's many small lights beyond the 8 + 8 real
// ones the Mobile renderer shades per mesh (fountain uplights, floor lights,
// wall washers). One unit sphere per light (MultiMesh, one draw call), scaled
// to the light's range. The fragment rebuilds the scene point under the pixel
// from the depth buffer, and its normal from the point's screen derivatives,
// then adds the light as a deferred renderer would:
//   colour x intensity x falloff (1 - (d / range)^2)^exp x spot cone x N.L x albedo
// The scene's albedo is not available after shading: it is taken as
// VOL_ALBEDO, tinted by the screen colour's chroma (a lit red wall stays red).
// Back faces only, no depth test: the volume covers the pixels whatever the
// camera's position; points outside the range are discarded.
//   INSTANCE_CUSTOM  dir.xyz (towards where the light points), cos outer cone (-2 = omni)
//   COLOR            rgb = colour x intensity x exposure, a = cos inner cone

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear;
uniform float falloff_exp = 2.0;
// step 2 round 12: the light's own falloff exponent (|custom.xyz| - 1, lights.bin falloffExponent) in the
// attenuation CodeWalker's public LightPS.hlsli uses: saturate((1 - d) / (1 + k d^2)), d = distance / range.
// k is 8-256 for the map's lamps: their light stays near the source (the Legion palms' crowns 8 m above
// their uplights were lit neon green with (1 - d^2)^2). cw_k: 1 = that curve, 0 = the old one
uniform float cw_k = 0.0;
uniform float albedo_k = 0.35;
uniform float tint_k = 0.6;
// round 6e: albedo from the screen colour over the ambient that lit it (amb_k x gta_amb_down),
// capped at albedo_cap: a dark palm frond no longer takes the same light as a pale wall
// (critic r6e: "neon self-lit palms"); 0 keeps the flat estimate
uniform float amb_k = 0.0;
uniform float albedo_cap = 0.6;
global uniform vec3 gta_amb_down;
global uniform float gta_dither;   // step 2 round 22: interiors' output dither (quest_environment INTERIOR_DITHER)

varying vec3 v_centre;
varying float v_range;
varying vec4 v_custom;
varying vec4 v_col;

void vertex() {
	v_centre = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	v_range = length(MODEL_MATRIX[0].xyz);
	v_custom = INSTANCE_CUSTOM;
	v_col = COLOR;
}

void fragment() {
	float depth = texture(depth_tex, SCREEN_UV).r;
	vec4 view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
	view.xyz /= view.w;
	vec3 wpos = (INV_VIEW_MATRIX * vec4(view.xyz, 1.0)).xyz;
	vec3 lc = v_centre;
	float range = v_range;
	if (v_custom.w < -2.5) {
		// step 2 round 10: capsule (custom.w -3, COLOR.a = half length along custom.xyz): the
		// nearest point of the segment is the light's position for this pixel
		vec3 ax = normalize(v_custom.xyz);
		lc = v_centre + ax * clamp(dot(wpos - v_centre, ax), -v_col.a, v_col.a);
		range = v_range - v_col.a;
	}
	vec3 L = lc - wpos;
	float d = length(L);
	if (d > range || depth <= 0.0) {
		discard;
	}
	vec3 l = L / max(d, 1e-4);
	float x = d / range;
	float att = pow(max(1.0 - x * x, 0.0), falloff_exp);
	float kexp = length(v_custom.xyz) - 1.0;
	if (cw_k > 0.0 && kexp > 0.01) {
		att = mix(att, clamp((1.0 - x) / (1.0 + kexp * x * x), 0.0, 1.0), cw_k);
	}
	float cone = 1.0;
	if (v_custom.w > -1.5) {
		float c = dot(-l, normalize(v_custom.xyz));
		cone = smoothstep(v_custom.w, max(v_col.a, v_custom.w + 0.01), c);
	}
	vec3 n = normalize(cross(dFdx(wpos), dFdy(wpos)));
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	if (dot(n, cam - wpos) < 0.0) {
		n = -n;
	}
	float ndl = max(dot(n, l), 0.0);
	// step 2 round 22: the screen colour averaged over 4 bilinear taps (16 texels, +-3 px): one 8-bit texel's chroma
	// (s / lum) stepped the tint per channel on dim walls into concentric rings in the lamp pools (critic env r21,
	// Franklin's hall: R / G / B stepping 3-4 levels at different radii; gone with the volumes off)
	vec2 px = 1.0 / vec2(textureSize(screen_tex, 0));
	vec3 s = (texture(screen_tex, SCREEN_UV + px * vec2(2.5, 1.5)).rgb + texture(screen_tex, SCREEN_UV + px * vec2(-1.5, 2.5)).rgb
		+ texture(screen_tex, SCREEN_UV + px * vec2(-2.5, -1.5)).rgb + texture(screen_tex, SCREEN_UV + px * vec2(1.5, -2.5)).rgb) * 0.25;
	float lum = max(dot(s, vec3(0.2126, 0.7152, 0.0722)), 0.004);
	vec3 tint = mix(vec3(1.0), clamp(s / lum, vec3(0.0), vec3(2.0)), tint_k);
	vec3 alb = albedo_k * tint;
	if (amb_k > 0.0) {
		float a = max(dot(gta_amb_down, vec3(0.2126, 0.7152, 0.0722)) * amb_k, 1e-5);
		alb = min(s / a, vec3(albedo_cap));
	}
	ALBEDO = v_col.rgb * att * cone * ndl * alb;
	// step 2 round 22: TPDF dither (gta_dither, inside interiors) on the pool: the 3D buffer stores ~8 bits of linear light,
	// and the pool's smooth falloff over a dim wall stepped by one level (3-4 sRGB levels) into concentric rings
	if (gta_dither > 0.0) {
		vec2 fc = FRAGCOORD.xy;
		float dn = fract(sin(dot(fc, vec2(12.9898, 78.233))) * 43758.5453) + fract(sin(dot(fc, vec2(39.3468, 11.135))) * 24634.6345) - 1.0;
		ALBEDO = max(ALBEDO + vec3(dn * gta_dither) * step(1e-6, att * cone), vec3(0.0));
	}
}
