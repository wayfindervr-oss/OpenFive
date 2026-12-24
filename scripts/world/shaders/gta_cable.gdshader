shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley, specular_disabled;
#include "res://scripts/world/shaders/gta_fog.gdshaderinc"
// GTA V "cable" (power lines): the mesh is a ribbon of zero width; NORMAL is
// the wire direction and UV.x the signed half-width. The vertex shader
// extrudes it sideways, facing the camera, never thinner than min_pixels.
// Distant wires fade through the atmosphere (gta_fog.gdshaderinc).

uniform sampler2D cable_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform bool has_tex = false;
uniform vec3 cable_color : source_color = vec3(0.04, 0.04, 0.04);
uniform float min_pixels = 1.0;

void vertex() {
	vec3 wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 tdir = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec3 to_cam = cam - wpos;
	float dist = length(to_cam);
	vec3 side = normalize(cross(tdir, to_cam / max(dist, 1e-4)));
	// world size of one pixel at this distance
	float px = dist * 2.0 / (PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y);
	float half_w = max(abs(UV.x), px * min_pixels * 0.5) * sign(UV.x == 0.0 ? 1.0 : UV.x);
	wpos += side * half_w;
	VERTEX = (inverse(MODEL_MATRIX) * vec4(wpos, 1.0)).xyz;
	NORMAL = normalize((inverse(MODEL_MATRIX) * vec4(normalize(to_cam), 0.0)).xyz);
}

void fragment() {
	vec3 c = cable_color;
	if (has_tex) {
		c = texture(cable_tex, vec2(0.5, UV.y)).rgb;
	}
	ALBEDO = c;
	ROUGHNESS = 0.8;
	METALLIC = 0.0;
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}
