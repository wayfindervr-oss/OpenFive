shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

// Light pools on the ground under / around the map's lights (the street
// lamps' cones, the fountain uplights raking across the plaza): one additive
// card per light near the camera, laid on the collision floor by
// quest_lights.gd (MultiMesh, one draw call). Self-contained.
//   INSTANCE_CUSTOM  rgb = light colour x intensity x exposure, a = falloff shape
//   UV               card coordinates; the card is an ellipse (x across, y along
//                    the light's horizontal direction for raking uplights)

varying vec4 v_col;

void vertex() {
	v_col = INSTANCE_CUSTOM;
}

void fragment() {
	vec2 q = UV * 2.0 - 1.0;
	float r2 = dot(q, q);
	if (r2 > 1.0) {
		discard;
	}
	// GTA-like falloff: (1 - r^2)^exponent, the exponent from the light's data
	// round 5: a soft gaussian-like core (critics: "hard-edged ovals painted on the ground")
	float k = pow(1.0 - r2, max(v_col.a, 1.5)) * exp(-2.5 * r2);
	ALBEDO = v_col.rgb * k;
}
