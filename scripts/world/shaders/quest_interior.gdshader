shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_lambert, specular_schlick_ggx;

// Interior (MLO) prototype material: the archetype .glb's diffuse texture,
// vertex AO (vertex colour r: natural, g: artificial) and GTA emissive
// (emissiveMultiplier; *emissivenight* only at night). Self-contained (no
// preprocessor lines). Interiors are lit by the timecycle's artificial
// interior ambient (light_artificial_int_*: gta_art_amb_int) and the props'
// own lights. quest_interiors.gd derives the alpha-blend variant (decals)
// from this code with depth_draw_never.

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool cutout = false;
uniform float emissive = 0.0;
uniform bool night_only = false;
global uniform float gta_night;
global uniform float gta_emissive_scale;
global uniform vec3 gta_art_amb_int;

void fragment() {
	vec4 t = texture(albedo_tex, UV);
	if (cutout && t.a < 0.5) {
		discard;
	}
	ALBEDO = t.rgb;
	AO = COLOR.r;
	AO_LIGHT_AFFECT = 0.0;
	ROUGHNESS = 0.7;
	SPECULAR = 0.3;
	// indoor fill: the artificial interior ambient, half by the baked artificial
	// AO (vertex g), half flat (the game adds ambient volumes per room)
	EMISSION = t.rgb * gta_art_amb_int * mix(COLOR.g, 1.0, 0.5) + t.rgb * emissive * gta_emissive_scale * (night_only ? gta_night : 1.0);
}
