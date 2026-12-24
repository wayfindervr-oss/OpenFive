// ---- headset round 11-02: the map's UV animations (converter/uv_anims.py, scripts/world/quest_uv_anims.gd) ----
// A surface whose archetype has a "<archetype>_uv_<shader>" clip (the Del Perro ferris wheel's LED sheet, signs, running
// water) carries CUSTOM1.z = -(64 + slot) (build_quest_pack UVANIM_Z0). gta_uv_anim (slots x 2, RGBA float) holds the
// slot's globalAnimUV0 / UV1 rows now: uv' = (row0.xy . uv + row0.z, row1.xy . uv + row1.z); w 1 = set (the placeholder
// before QuestUvAnims, or an older pack's table, leaves the UV as it is).
global uniform sampler2D gta_uv_anim : filter_nearest;
vec2 gta_uv_anim_apply(vec2 uv, float z) {
	if (z > -63.5) {
		return uv;
	}
	int s = int(-z - 64.0 + 0.5);
	if (s >= textureSize(gta_uv_anim, 0).x) {
		return uv;
	}
	vec4 a = texelFetch(gta_uv_anim, ivec2(s, 0), 0);
	vec4 b = texelFetch(gta_uv_anim, ivec2(s, 1), 0);
	if (a.w < 0.5) {
		return uv;
	}
	return vec2(dot(a.xy, uv) + a.z, dot(b.xy, uv) + b.z);
}
