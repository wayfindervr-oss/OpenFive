shader_type spatial;
render_mode unshaded, depth_draw_opaque, cull_disabled;

// Row 15 (converter/PACK_REBUILD_QUEUE.md, env round 7): the trees' shadow
// proxies (trees_shadow_proxy, render mask 226 = shadow pass only) and other
// shadow-only models of the map, as the pack's "shadow" surfaces
// (build_quest_pack SHADOW). Drawn only in the sun's shadow pass: elsewhere the
// vertices collapse to one point (no fragments). The sun's pass is the only
// orthographic one (quest_cutout: IN_SHADOW_PASS stayed false in the Mobile
// renderer's directional pass). Alpha cut at 0.5 of texture alpha x COLOR.a x 4
// (the game's AlphaTest x AlphaScale, as quest_cutout).
// Self-contained (no preprocessor lines), as the other quest_* map shaders.

uniform sampler2DArray albedo_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2DArray albedo_tex1 : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2DArray albedo_tex2 : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2DArray albedo_tex3 : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2DArray albedo_tex4 : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2DArray albedo_tex5 : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2DArray albedo_tex6 : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2DArray albedo_tex7 : source_color, filter_linear_mipmap, repeat_enable;
varying flat float v_slot;
varying flat float v_layer;
varying float v_amult;

vec4 page_tex(float s, vec3 c) {
	if (s < 0.5) {
		return texture(albedo_tex, c);
	} else if (s < 1.5) {
		return texture(albedo_tex1, c);
	} else if (s < 2.5) {
		return texture(albedo_tex2, c);
	} else if (s < 3.5) {
		return texture(albedo_tex3, c);
	} else if (s < 4.5) {
		return texture(albedo_tex4, c);
	} else if (s < 5.5) {
		return texture(albedo_tex5, c);
	} else if (s < 6.5) {
		return texture(albedo_tex6, c);
	}
	return texture(albedo_tex7, c);
}

void vertex() {
	float lx = floor(CUSTOM1.x + 0.5);
	v_slot = floor(lx / 128.0);
	v_layer = lx - v_slot * 128.0;
	v_amult = COLOR.a * 4.0;
	if (PROJECTION_MATRIX[3][3] < 0.5) {
		VERTEX = vec3(0.0);   // not the sun's (orthographic) shadow pass: nothing drawn
	}
}

void fragment() {
	float a = page_tex(v_slot, vec3(UV, v_layer)).a * v_amult;
	if (a < 0.5) {
		discard;
	}
	ALBEDO = vec3(0.0);
}
