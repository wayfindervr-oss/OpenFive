// WeaponScope's lens (scripts/combat/weapon_scope.gd): the scope camera's picture drawn at infinity in the eyepiece,
// with the scope's reticle over it. A file so the shader baker always has it (converter/FORMATS.md "Shader baker").
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_opaque, shadows_disabled;
uniform sampler2D scene_tex : source_color, filter_linear;   // (the scope render, untone-mapped: the main view tone-maps it)
uniform sampler2D reticle_tex : source_color, filter_linear;
uniform mat3 cam_inv;            // world -> scope camera (the last render's)
uniform mat3 ret_inv;            // world -> the scope's frame now (the reticle and the pupil move with the gun)
uniform float tan_scene = 0.1;   // tan(half the scope camera's fov)
uniform float tan_view = 0.27;   // tan(half VIEW_DEG): the reticle's (and the lens's) extent
uniform float has_reticle = 0.0;
uniform float live = 0.0;
uniform float mask_outer = 3.0;  // the black surround's outer edge, in picture radii
// the reticle: 0 = a texture over the whole picture (hud_reticle's sniper frame); 1 = the scope model's own reticle
// quad (its emissive surface: a mirrored 3 x 3 grid, the atlas's centre texel at the quad's centre, ret_uv_e the
// edge's offset, u along the scope's up, v across), ret_tan = tan of its half size in the eyepiece
uniform float ret_mode = 0.0;
uniform vec2 ret_uv_c = vec2(0.0);
uniform vec2 ret_uv_e = vec2(0.05);
uniform float ret_tan = 0.02;
uniform float ret_emissive = 1.0;   // the model reticle's emissiveMultiplier (headset round 11-02: 8, the game's HDR)
void fragment() {
	vec3 dir = mat3(INV_VIEW_MATRIX) * normalize(VERTEX);
	vec3 d = cam_inv * dir;
	vec3 dr = ret_inv * dir;
	vec3 col = vec3(0.02, 0.02, 0.025);
	if (live > 0.5 && d.z < 0.0 && dr.z < 0.0) {
		vec2 p = d.xy / -d.z;
		vec2 rv = (dr.xy / -dr.z) / tan_view;   // -1..1 over the eyepiece's picture
		float rr = length(rv);
		if (rr > mask_outer) {
			discard;                       // past the scope's black surround: the world shows
		}
		// the game's sniper view: black round the scope's circle (hud_reticle's bg_scope), here a ring round the
		// eyepiece's picture out to mask_outer x its radius, its inner edge soft over the last 4 %
		// the camera's whole picture (tan_scene) over the eyepiece's view (tan_view): an eye ray at tangent t shows the
		// world at t x tan_scene / tan_view, the scope's power (combat round 8: p / tan_scene drew the world at 1x, the
		// picture tiled past the camera's fov)
		vec2 uv = vec2(0.5) + vec2(0.5, -0.5) * p / tan_view;
		col = texture(scene_tex, uv).rgb;
		if (has_reticle > 0.5 && rr <= 1.0) {
			if (ret_mode > 0.5) {
				vec2 q = (dr.xy / -dr.z) / ret_tan;
				if (max(abs(q.x), abs(q.y)) <= 1.0) {
					vec4 r = texture(reticle_tex, ret_uv_c + vec2(abs(q.y) * ret_uv_e.x, abs(q.x) * ret_uv_e.y));
					col = mix(col, r.rgb * ret_emissive, r.a);
				}
			} else {
				vec4 r = texture(reticle_tex, vec2(0.5) + vec2(0.5, -0.5) * rv);
				col = mix(col, r.rgb, r.a);
			}
		}
		col *= 1.0 - smoothstep(0.96, 1.0, rr);
	}
	ALBEDO = col;
}
