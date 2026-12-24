// ---- world physics round: knocked-over map props (scripts/physics/breakable_props.gd) ----
// A prop a car breaks or knocks away leaves the merged map: its vertices collapse here and BreakableProps draws it
// as bodies. A merged placement is known by its distance-fade pivot (CUSTOM2.xyz = the placement's position minus
// the vertex, on HD orphans with a fade code: build_quest_pack fade_array), so no pack data is added for this.
// gta_knock_box: xyz the centre and w the radius of a sphere around every knocked pivot (w <= 0: none knocked, the
// only cost one uniform test); gta_knock_tex: GTA_KNOCK_MAX x 1 RGBA float, xyz a knocked pivot (world), w 1.
global uniform vec4 gta_knock_box;
global uniform sampler2D gta_knock_tex : filter_nearest;
const int GTA_KNOCK_MAX = 48;   // KnockList.MAX: the props' 32 and the doors' 16
bool gta_knocked(vec3 vtx, vec4 c2, mat4 model) {
	if (gta_knock_box.w <= 0.0 || abs(c2.w) < 2.0) {
		return false;
	}
	vec3 piv = (model * vec4(vtx + c2.xyz, 1.0)).xyz;
	if (distance(piv, gta_knock_box.xyz) > gta_knock_box.w) {
		return false;
	}
	int n = min(GTA_KNOCK_MAX, textureSize(gta_knock_tex, 0).x);   // (the placeholder before BreakableProps is 4 wide)
	for (int i = 0; i < n; i++) {
		vec4 k = texelFetch(gta_knock_tex, ivec2(i, 0), 0);
		if (k.w < 0.5) {
			break;
		}
		if (distance(k.xyz, piv) < 0.08) {
			return true;
		}
	}
	return false;
}
