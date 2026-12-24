// Terrain sun shadows for the low sun (environment round 10-26; converter gta5/terrainshadow.py, FORMATS "Environment
// round 10-26"). gta_tsh_a / _b: the map's "shadow height" (m) on a grid for the two slice hours around the clock, mixed
// by gta_tsh_k.x; a point lower than it cannot see the sun past the map (a ridge between them). quest_environment sets
// them (strength gta_tsh_k.y = 0: off, no fetch) and gta_tsh_k.w: the distance within which the sun's shadow map (low /
// high presets) shades instead (0 on normal: no sun shadows there). The map shaders take the sun's diffuse back out of
// the shadowed part (EMISSION -= albedo x sun x N.L x this).
global uniform sampler2D gta_tsh_a : filter_linear, repeat_disable;
global uniform sampler2D gta_tsh_b : filter_linear, repeat_disable;
global uniform vec4 gta_tsh_grid;   // x0, z0 (m, Godot), 1 / width (m), 1 / depth (m)
global uniform vec4 gta_tsh_k;      // slice mix, strength, soft band (m), near distance (m)
global uniform float gta_tsh_bias;  // m added to the shadow height (the LOD meshes' ridges sit lower than the map's)

float gta_terrain_shadow(vec3 wpos, vec3 cam) {
	if (gta_tsh_k.y <= 0.0) {
		return 0.0;
	}
	vec2 uv = (wpos.xz - gta_tsh_grid.xy) * gta_tsh_grid.zw;
	if (uv.x <= 0.0 || uv.y <= 0.0 || uv.x >= 1.0 || uv.y >= 1.0) {
		return 0.0;
	}
	float s = mix(textureLod(gta_tsh_a, uv, 0.0).r, textureLod(gta_tsh_b, uv, 0.0).r, gta_tsh_k.x);
	float sh = smoothstep(-gta_tsh_k.z, gta_tsh_k.z, s + gta_tsh_bias - wpos.y);
	if (gta_tsh_k.w > 0.0) {
		sh *= smoothstep(gta_tsh_k.w * 0.85, gta_tsh_k.w, distance(wpos, cam));
	}
	return sh * gta_tsh_k.y;
}
