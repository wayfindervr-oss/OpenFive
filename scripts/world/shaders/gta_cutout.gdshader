shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley, specular_schlick_ggx;
#include "res://scripts/world/shaders/gta_fog.gdshaderinc"
#include "res://scripts/world/shaders/gta_common.gdshaderinc"
uniform float alpha_cut = 0.5;
// Cut-out coverage: mipmapping averages thin alpha (chain-link, grass blades,
// leaf edges) below the threshold, so far-away cut-outs vanish. Alpha is
// rescaled by the mip level (coverage kept), then resolved with
// alpha-to-coverage on the MSAA samples, as dithered/A2C edges look in GTA.
uniform float mip_alpha_boost = 0.3;

float mip_level(vec2 uv, vec2 size) {
	vec2 dx = dFdx(uv * size);
	vec2 dy = dFdy(uv * size);
	return max(0.0, 0.5 * log2(max(dot(dx, dx), dot(dy, dy))));
}

void fragment() {
	vec3 alb; float a; float r; float s; vec3 nm; bool un; vec3 em; float ao;
	gta_surface(UV, UV2, COLOR, alb, a, r, s, nm, un, em, ao);
	ALBEDO = alb;
	if (two_sided_lighting && !FRONT_FACING) { NORMAL = -NORMAL; }
	vec2 tsize = vec2(textureSize(diffuse_tex, 0));
	// the directional shadow pass renders with an orthographic projection: no
	// coverage boost there (shadow texel density would inflate thin cut-outs)
	bool shadow_pass = PROJECTION_MATRIX[3][3] > 0.5;
	if (!shadow_pass) {
		a *= 1.0 + mip_level(UV, tsize) * mip_alpha_boost;
	}
	ALPHA = a;
	ALPHA_SCISSOR_THRESHOLD = alpha_cut;
	ALPHA_ANTIALIASING_EDGE = 0.25;
	ALPHA_TEXTURE_COORDINATE = UV * tsize;
	ROUGHNESS = r;
	SPECULAR = s;
	METALLIC = 0.0;
	if (un) { NORMAL_MAP = nm; }
	float fr = spec_fresnel_f0 + (1.0 - spec_fresnel_f0) * pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 5.0);
	EMISSION = em + gta_sky_reflect * gta_reflect_scale * fr * s * (1.0 - r);
	BACKLIGHT = alb * backlight;
	AO = ao;
	AO_LIGHT_AFFECT = 0.0;
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}
