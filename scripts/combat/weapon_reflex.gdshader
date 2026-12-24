// WeaponScope's reflex sight (scripts/combat/weapon_scope.gd): the scope model's own reticle (its emissive quad and
// atlas region) collimated, i.e. drawn at infinity along the shot line. A quad across the sight's window: each pixel's
// view ray, taken in the bore's frame, picks the reticle texel at that angle, so both eyes see the reticle on the same
// far point wherever they sit behind the window, and it is seen only through the window (the housing hides it).
// Headset round 11-02 ("the red dot is not visible through the sight"): drawn at diffuse x the surface's
// emissiveMultiplier (8 on every scope reticle, as the game's HDR and the vehicles' emissive surfaces here); at x 1 it
// was a dull orange on the dark lens tint.
// A file so the shader baker always has it (converter/FORMATS.md "Shader baker").
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
uniform sampler2D reticle_tex : source_color, filter_linear, repeat_disable;
uniform vec3 bore_local = vec3(0.0, 0.0, -1.0);   // the shot line in the quad's frame (the weapon at rest)
uniform vec3 up_local = vec3(0.0, 1.0, 0.0);      // the weapon's up in the quad's frame
uniform vec2 ret_uv_c = vec2(0.0);                // the atlas texel at the reticle's centre
uniform vec2 ret_uv_e = vec2(0.05);               // the quad's edge minus the centre (u along up, v across)
uniform float ret_tan = 0.01;                     // tan of the reticle's half size
uniform float emissive = 1.0;                     // the reticle surface's emissiveMultiplier (weapon_emissivestrong: 8)
void fragment() {
	vec3 dir = normalize(mat3(INV_VIEW_MATRIX) * normalize(VERTEX));
	mat3 m = mat3(MODEL_MATRIX);
	vec3 f = normalize(m * bore_local);
	vec3 u = m * up_local;
	u = normalize(u - f * dot(u, f));
	vec3 s = cross(f, u);
	float dz = dot(dir, f);
	if (dz <= 0.0) {
		discard;
	}
	vec2 q = vec2(dot(dir, s), dot(dir, u)) / (dz * ret_tan);
	if (max(abs(q.x), abs(q.y)) > 1.0) {
		discard;
	}
	vec4 t = texture(reticle_tex, ret_uv_c + vec2(abs(q.y) * ret_uv_e.x, abs(q.x) * ret_uv_e.y));
	if (t.a < 0.02) {
		discard;
	}
	ALBEDO = t.rgb * emissive;
	ALPHA = t.a;
}
