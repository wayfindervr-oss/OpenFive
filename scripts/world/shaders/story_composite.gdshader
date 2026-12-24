shader_type spatial;
// A rayfire composite's animated pieces (scripts/world/story_composite.gd): one skinned mesh per model, its pieces'
// albedo textures in one array (layer = UV2.x), so a model is one or two draws (opaque, cut-out) instead of one per
// texture. Lit like the glTF materials it replaces (no normal maps: the collapse lasts ~19 s, budget-forced).

uniform sampler2DArray albedo_array : source_color, filter_linear_mipmap, repeat_enable;
uniform float alpha_scissor = 0.0;

void fragment() {
	vec4 c = texture(albedo_array, vec3(UV, UV2.x));
	ALBEDO = c.rgb;
	ROUGHNESS = 0.9;
	if (alpha_scissor > 0.0) {
		ALPHA = c.a;
		ALPHA_SCISSOR_THRESHOLD = alpha_scissor;
	}
}
