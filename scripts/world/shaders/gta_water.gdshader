shader_type spatial;
render_mode blend_mix, depth_draw_always, cull_disabled, diffuse_burley, specular_disabled;
#include "res://scripts/world/shaders/gta_fog.gdshaderinc"
// Godot's own specular would reflect the radiance map, which here holds the
// ambient hemisphere (bright blue at grazing angles); the sky term below replaces it.
// Ocean/river/fountain surface (water.xml quads and water_* drawables): a
// body colour plus the sky reflected with water's fresnel (f0 0.02).

global uniform vec3 gta_sky_reflect;
uniform vec3 water_color : source_color = vec3(0.05, 0.16, 0.2);
uniform float opacity = 0.85;
uniform float reflect_mult = 1.0;

void fragment() {
	float fr = 0.02 + 0.98 * pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 5.0);
	ALBEDO = water_color;
	ALPHA = mix(opacity, 1.0, fr);
	EMISSION = gta_sky_reflect * fr * reflect_mult;
	ROUGHNESS = 0.05;
	SPECULAR = 0.5 * reflect_mult;
	METALLIC = 0.0;
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}
