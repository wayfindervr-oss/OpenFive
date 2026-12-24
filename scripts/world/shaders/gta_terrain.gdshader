shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;
#include "res://scripts/world/shaders/gta_fog.gdshaderinc"
// GTA V terrain_cb_*_4lyr*: four tiled layers blended by a mask: vertex
// colour 1 (CUSTOM0), or the lookup (mask) texture on UV2 for the *_blend /
// *_lod variants. blend_mode 0: g mixes layers 0/1 and 2/3, b mixes the two
// pairs; blend_mode 1: the other way round. Vertex colour 0 r = ambient occlusion.

uniform sampler2D layer0 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D layer1 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D layer2 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D layer3 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D bump0 : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D bump1 : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D bump2 : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D bump3 : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D lookup_tex : filter_linear_mipmap, repeat_enable;
uniform bool has_bump = false;
uniform bool has_lookup = false;
uniform int blend_mode = 0;
uniform float bumpiness = 1.0;
uniform float spec_intensity = 0.0;
uniform float spec_falloff = 20.0;
uniform float ao_strength = 1.0;
uniform float ao_power = 1.0;
uniform int debug_view = 0;

varying vec4 v_c1;

void vertex() {
	v_c1 = CUSTOM0;
}

void fragment() {
	vec4 w = has_lookup ? texture(lookup_tex, UV2) : v_c1;
	float pa = blend_mode == 0 ? w.g : w.b;
	float pb = blend_mode == 0 ? w.b : w.g;
	vec4 c0 = texture(layer0, UV);
	vec4 c1 = texture(layer1, UV);
	vec4 c2 = texture(layer2, UV);
	vec4 c3 = texture(layer3, UV);
	vec4 c = mix(mix(c0, c1, pa), mix(c2, c3, pa), pb);
	ALBEDO = c.rgb;
	if (has_bump) {
		vec2 n0 = texture(bump0, UV).rg, n1 = texture(bump1, UV).rg, n2 = texture(bump2, UV).rg, n3 = texture(bump3, UV).rg;
		vec2 n = mix(mix(n0, n1, pa), mix(n2, n3, pa), pb) * 2.0 - 1.0;
		n *= bumpiness;
		NORMAL_MAP = vec3(n * 0.5 + 0.5, sqrt(clamp(1.0 - dot(n, n), 0.0, 1.0)) * 0.5 + 0.5);
	}
	ROUGHNESS = clamp(pow(2.0 / (max(spec_falloff, 1.0) + 2.0), 0.25), 0.05, 1.0);
	SPECULAR = clamp(spec_intensity * 0.5, 0.0, 1.0);
	METALLIC = 0.0;
	AO = mix(1.0, pow(COLOR.r, ao_power), ao_strength);
	if (debug_view == 3) { EMISSION = c.rgb; ALBEDO = vec3(0.0); }
	if (debug_view == 4) { ALBEDO = vec3(1.0); SPECULAR = 0.0; ROUGHNESS = 1.0; }
	AO_LIGHT_AFFECT = 0.0;
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}
