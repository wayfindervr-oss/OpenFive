// ---- lights round 11-07: map lamps that are out (shot out, or their post broken by a car) ----
// The static map's units carry the fixed map lights pre-baked per vertex (CUSTOM3, gta_baked_vertex). A lamp that is
// out takes its own share of that light away here: the bake near it is scaled down by (1 - (1 - d / range)^2), the
// shape of the lamp's own pool falling off over its range (d the vertex's distance to the lamp; INFERRED: the bake is a
// sum per vertex, the lamp's share is not stored on its own). QuestLights sets the list (QuestLights.SHOT_MAX nearest
// lamps that are out). gta_shot_box: xyz the centre and w the radius of a sphere round them all (w <= 0: none, the
// only cost one uniform test); gta_shot_tex: GTA_SHOT_MAX x 1 RGBA float, xyz the lamp (world), w its range (m).
global uniform vec4 gta_shot_box;
global uniform sampler2D gta_shot_tex : filter_nearest;
const int GTA_SHOT_MAX = 32;   // QuestLights.SHOT_MAX
float gta_shot_dim(vec3 wpos) {
	if (gta_shot_box.w <= 0.0 || distance(wpos, gta_shot_box.xyz) > gta_shot_box.w) {
		return 1.0;
	}
	float k = 1.0;
	int n = min(GTA_SHOT_MAX, textureSize(gta_shot_tex, 0).x);
	for (int i = 0; i < n; i++) {
		vec4 s = texelFetch(gta_shot_tex, ivec2(i, 0), 0);
		if (s.w <= 0.0) {
			break;
		}
		float f = 1.0 - clamp(distance(wpos, s.xyz) / s.w, 0.0, 1.0);
		k *= 1.0 - f * f;
	}
	return k;
}
