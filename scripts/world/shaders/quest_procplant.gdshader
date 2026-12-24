shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_lambert, specular_schlick_ggx;

// GTA V procedural plants (plantsmgr `grass<nn>` drawables with a
// `txgrass<nn>` texture; scripts/world/quest_procplants.gd). One material per
// plant info: its Color (sRGB) as plant_color. MultiMesh custom data per
// instance = the collision ground colour under the plant (sRGB bytes / 255)
// and its brightness ((Intensity + IntensityVar * u) / 255).
// Not from the data: the root's blend towards the ground colour over the
// lowest root_blend of the model's height (the game's plants carry a ground
// colour; how its shader uses it is not public), the distance fade (instances
// thinned by a stable hash between fade.x and fade.y), no wind.

#include "res://scripts/world/shaders/gta_fog.gdshaderinc"

uniform sampler2D diffuse_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float alpha_test = 0.5;
uniform vec3 plant_color = vec3(1.0);
uniform float model_height = 1.0;
uniform float root_blend = 0.3;
uniform vec2 fade = vec2(22.0, 30.0);

global uniform vec4 gta_foliage;

varying vec3 v_ground;
varying float v_bright;
varying float v_tip;

vec3 srgb_to_linear(vec3 c) {
	return c * (c * (c * 0.305306011 + 0.682171111) + 0.012522878);
}

void vertex() {
	vec3 origin = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	float d = distance(origin, INV_VIEW_MATRIX[3].xyz);
	float h = fract(sin(float(INSTANCE_ID) * 12.9898 + origin.x * 0.37 + origin.z * 0.73) * 43758.5453);
	float t = clamp((d - fade.x) / max(fade.y - fade.x, 0.01), 0.0, 1.0);
	if (h < t) {
		VERTEX = vec3(0.0);   // faded out: degenerate
	}
	v_ground = srgb_to_linear(INSTANCE_CUSTOM.rgb);
	v_bright = INSTANCE_CUSTOM.a;
	v_tip = clamp(VERTEX.y / max(model_height, 0.01), 0.0, 1.0);
}

void fragment() {
	vec4 t = texture(diffuse_tex, UV);
	vec3 plant = t.rgb * srgb_to_linear(plant_color) * v_bright;
	ALBEDO = mix(v_ground * v_bright, plant, smoothstep(0.0, max(root_blend, 1e-3), v_tip));
	ALPHA = t.a;
	ALPHA_SCISSOR_THRESHOLD = alpha_test;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	METALLIC = 0.0;
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}

// lit as the grass batches (quest_grass.gdshader light(): wrapped Lambert,
// transmission) but with the full sun shadow: the plants stand in the ground's
// shadow (Forum Drive: the tree's shadow lies on the game's blades; the
// foliage's partial shadow left them lit)
void light() {
	// perf round 6: a lamp out of its range / cone adds nothing (every lamp term is x ATTENUATION); the Mobile
	// renderer runs light() for each of up to 8 + 8 lamps on every fragment of the meshes they reach
	if (LIGHT_IS_DIRECTIONAL || ATTENUATION > 0.0) {
		float ndl = dot(NORMAL, LIGHT);
		float w = clamp((ndl + gta_foliage.x) / (1.0 + gta_foliage.x), 0.0, 1.0);
		float att = ATTENUATION;
		float tr = max(-ndl, 0.0) * gta_foliage.w;
		float lk = LIGHT_IS_DIRECTIONAL ? (w + tr) : max(ndl, 0.0);
		DIFFUSE_LIGHT += LIGHT_COLOR * lk * att / PI;
	}
}
