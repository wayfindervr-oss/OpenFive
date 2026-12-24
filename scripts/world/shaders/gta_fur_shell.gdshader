shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley, specular_schlick_ggx;
#include "res://scripts/world/shaders/gta_fog.gdshaderinc"
// One shell of GTA V's grass_fur: the lawn surface pushed out along its
// normal; strands come from the fur layer textures (ComboHeightSamplerFur01/23
// and two more, 4 channels each = 16 layers, coverage falling with height),
// restricted by FurMaskSampler (UV2) and coloured like the base layer.

uniform sampler2D diffuse_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D hf_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D layer_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D mask_tex : filter_linear_mipmap, repeat_enable;
uniform bool has_hf = false;
uniform bool has_mask = false;
uniform float hf_scale = 1.0;
uniform int channel = 0;
uniform float height = 0.01;
uniform float shade = 1.0;       // darker near the ground
uniform float ao_power = 1.0;
uniform float strand_gain = 3.0;
uniform float strand_scale = 1.0;   // strand texture tiling relative to UV0

void vertex() {
	VERTEX += NORMAL * height;
}

void fragment() {
	vec4 l = texture(layer_tex, UV * strand_scale);
	float strand = channel == 0 ? l.r : (channel == 1 ? l.g : (channel == 2 ? l.b : l.a));
	float m = has_mask ? texture(mask_tex, UV2).r : 1.0;
	vec3 c = texture(diffuse_tex, UV).rgb;
	if (has_hf) {
		c *= texture(hf_tex, UV2).rgb * hf_scale;
	}
	ALBEDO = c * shade;
	ALPHA = strand * strand_gain * smoothstep(0.3, 0.7, m);
	ALPHA_SCISSOR_THRESHOLD = 0.5;
	ROUGHNESS = 0.9;
	SPECULAR = 0.1;
	AO = pow(COLOR.r, ao_power);
	AO_LIGHT_AFFECT = 0.0;
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}
