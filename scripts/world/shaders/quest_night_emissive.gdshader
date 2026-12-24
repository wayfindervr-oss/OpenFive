shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

// Emissive geometry the Quest pack misses (quest_night_props.gd; pack v8
// items 7 / 8): lamp bulbs (emissivenight_geomnightonly) and signs (the
// WISDAHL neon). GTA's emissive shaders light themselves: diffuse x
// emissiveMultiplier (HDR), here x gta_emissive_scale (the map shaders' scale,
// pre-exposed); the night-only kind only inside visualsettings
// emissive.night.start / end (gta_night). Added on top of the scene (the pack
// draws the signs' unlit LOD, the bulbs not at all).

uniform sampler2D diffuse_tex : source_color, filter_linear_mipmap;
uniform float emissive = 1.0;
uniform bool night_only = true;
global uniform float gta_night;
global uniform float gta_emissive_scale;
// step 2 round 10: the signs (plain emissive shader, as the lit windows) take the map's emissive scale too
// (quest_environment MAP_EMISSIVE_K, step 2 round 9): the WISDAHL letters drew white where the game's are pink
// under the panel's red capsule glow; the night-only bulbs keep the full scale
global uniform float gta_map_emis_k;

void fragment() {
	vec4 t = texture(diffuse_tex, UV);
	float on = night_only ? gta_night : 1.0;
	ALBEDO = t.rgb * t.a * emissive * gta_emissive_scale * on * (night_only ? 1.0 : gta_map_emis_k);
}
