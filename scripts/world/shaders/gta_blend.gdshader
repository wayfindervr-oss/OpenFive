shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_back, diffuse_burley, specular_schlick_ggx;
#include "res://scripts/world/shaders/gta_fog.gdshaderinc"
#include "res://scripts/world/shaders/gta_common.gdshaderinc"
uniform float alpha_cut = 0.5;

void fragment() {
	vec3 alb; float a; float r; float s; vec3 nm; bool un; vec3 em; float ao;
	gta_surface(UV, UV2, COLOR, alb, a, r, s, nm, un, em, ao);
	ALBEDO = alb;
	if (two_sided_lighting && !FRONT_FACING) { NORMAL = -NORMAL; }
	ALPHA = a;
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
