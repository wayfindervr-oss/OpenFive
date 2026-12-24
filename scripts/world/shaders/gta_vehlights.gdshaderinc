// Night lights round 2 (user 10-24 headset: "I don't see the area in front of me illuminated"): the vehicles' lamps on the
// map, per pixel. The normal / high presets light the map per vertex (vertex_lighting), so a SpotLight3D on a road quad
// tens of metres across lit only its corners: the head light's beam vanished on the road (VehicleLightField). Each
// gta_vlN (N < gta_vl_n) is one lamp, columns:
//   [0] xyz position (world), w range (falloffMax x the multipliers)
//   [1] xyz direction (unit), w cos of the outer cone
//   [2] rgb linear colour x energy (the map light volumes' scale: ENERGY_SCALE x VOL_K x pre-exposure, as the bake),
//       w the beam's top cutoff (0: none; else 1 + the cutoff's slope over the lamp's height: the head lamps' low-beam
//       pattern, gameplay fixes 10-25)
//   [3] x beam rim exponent p (> 0: the projector texture's fit, 1 - rim^p over the cone; 0: CodeWalker's smoothstep
//       from cos outer to cos inner), y falloff exponent k, z cos of the inner cone, w the projector's fall below the
//       axis as cos^w of the angle under it (0: none; head lamps, vehicles round 10-26)
// The light model is the bake's and the volumes' (CodeWalker LightPS: saturate((1 - x) / (1 + k x^2)) x cone x N.L),
// added to the emission as albedo x light, so it reads the same on every preset.
global uniform mat4 gta_vl0;
global uniform mat4 gta_vl1;
global uniform mat4 gta_vl2;
global uniform mat4 gta_vl3;
global uniform mat4 gta_vl4;
global uniform mat4 gta_vl5;
global uniform float gta_vl_n;

vec3 gta_vl_one(mat4 L, vec3 wpos, vec3 wnrm) {
	vec3 lv = L[0].xyz - wpos;
	float d = length(lv);
	float x = d / max(L[0].w, 0.01);
	if (x >= 1.0) {
		return vec3(0.0);
	}
	vec3 l = lv / max(d, 1e-4);
	float ndl = max(dot(wnrm, l), 0.0);
	float cs = dot(-l, L[1].xyz);
	float cone;
	if (L[3].x > 0.0) {
		float rim = clamp((1.0 - cs) / max(1.0 - L[1].w, 1e-4), 0.0, 1.0);
		cone = 1.0 - pow(rim, L[3].x);
	} else {
		cone = smoothstep(L[1].w, max(L[3].z, L[1].w + 1e-3), cs);
	}
	if (L[3].w > 0.0) {
		// the projector texture's fall below the beam axis (vehicles round 10-26: cos^n of the angle under the axis,
		// n = the converter's beam_lobe fit; without it the road right ahead of the bumper was the beam's brightest)
		float sa = l.y;            // sin of the pixel's angle below the lamp (l points at the lamp)
		float sb = -L[1].y;        // sin of the axis' dip
		if (sa > sb) {
			float cev = sqrt(max(1.0 - sa * sa, 0.0)) * sqrt(max(1.0 - sb * sb, 0.0)) + sa * sb;
			cone *= pow(max(cev, 0.0), L[3].w);
		}
	}
	if (L[2].w > 0.0) {
		// no light above the low beam's cutoff (slope over the lamp's height), a 2 deg soft edge
		float e = -lv.y / max(length(lv.xz), 0.5);
		cone *= 1.0 - smoothstep(L[2].w - 1.0, L[2].w - 1.0 + 0.035, e);
	}
	float att = clamp((1.0 - x) / (1.0 + L[3].y * x * x), 0.0, 1.0);
	return L[2].rgb * (att * cone * ndl);
}

vec3 gta_vehicle_lights(vec3 wpos, vec3 wnrm) {
	vec3 s = vec3(0.0);
	if (gta_vl_n < 0.5) {
		return s;
	}
	s += gta_vl_one(gta_vl0, wpos, wnrm);
	if (gta_vl_n > 1.5) { s += gta_vl_one(gta_vl1, wpos, wnrm); }
	if (gta_vl_n > 2.5) { s += gta_vl_one(gta_vl2, wpos, wnrm); }
	if (gta_vl_n > 3.5) { s += gta_vl_one(gta_vl3, wpos, wnrm); }
	if (gta_vl_n > 4.5) { s += gta_vl_one(gta_vl4, wpos, wnrm); }
	if (gta_vl_n > 5.5) { s += gta_vl_one(gta_vl5, wpos, wnrm); }
	return s;
}
