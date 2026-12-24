shader_type canvas_item;
// Lens chromatic aberration (step 2 round 12; quest_environment LENS_CA_K, high preset, desktop only).
// The game's "nextgen" timecycle modifier carries chrom_aberration_coeff 0.01 / coeff2 -0.005 and
// lens_dist_coeff -0.04 / cube -0.02 (timecycle_mods: the NG look); how its postfx turns those into a
// shift is not public. Measured on the references instead (FORMATS.md "Environment round 12"): the red
// channel sits radially off the green by ~1.44 px at the frame's half width (1760 px wide), growing as
// the radius squared; blue on green. One full-screen pass over the finished frame: two fetches.

uniform sampler2D screen_tex : hint_screen_texture, filter_linear, repeat_disable;
uniform float ca_k = 0.0;   // red's radial scale per unit radius (radius in half widths); < 0 = inward
uniform float ca_y = 1.0;   // step 2 round 16: the vertical shift's share (the references' fringe is weaker vertically)
// The sun's lens flare. Step 2 round 19: the game's own elements (converter/environment.py lensflare.json from
// common/data/lensflare_<m|f|t>.xml, the current protagonist's; quest_environment._set_flare_elements), one sprite each
// on the sun-centre axis; round 14's four fitted ghosts only when the data is missing (flare_n 0). Gated by the sky
// being seen at the sun (the frame's own brightness there): no flare when a building covers it.
uniform vec2 flare_uv = vec2(-10.0);   // the sun on screen (uv; off screen: no flare)
uniform vec3 flare_col = vec3(0.0);    // sun colour x flare strength (0 = off)
uniform vec3 glare_col = vec3(0.0);    // sun colour x glare strength
uniform float glare_r = 0.35;          // glare e-folding radius (half widths)
// Elements (axis units: half the screen height, x scaled by the aspect; the centre is 0, the sun S; an element sits at
// S x (1 + fDistFromLight): 0 on the sun, -1 the centre, -2.4 1.4 x the sun's offset past the centre):
//   fl_a = (fDistFromLight, half width, half height, intensity = fIntensityScale x fExposureIntensityFactor)
//   fl_b = (r, g, b, texture: 0 animorphic, 1 artefact, 2 chromatic, 3 corona)
//   fl_c = (atlas cell 0-3 (artefact nSubGroup 1-4), ring inner radius (chromatic fDistanceInnerOffset), x offset
//           (fPositionOffsetU), artefact fade weight)
uniform int flare_n = 0;
uniform vec4 fl_a[128];
uniform vec4 fl_b[128];
uniform vec4 fl_c[128];
uniform float atlas_by_column = 0.0;   // 1: flare_artefact's cells run down the columns (nSubGroup 1 TL, 2 BL, 3 TR, 4 BR)
uniform float artefact_fade = 2.0;   // fArtefactDistanceFadeFactor: artefacts x min(|S| x this, 1) (INFERRED)
uniform sampler2D tex_animorphic : source_color, filter_linear, repeat_disable;
uniform sampler2D tex_artefact : source_color, filter_linear, repeat_disable;
uniform sampler2D tex_chromatic : source_color, filter_linear, repeat_disable;
uniform sampler2D tex_corona : source_color, filter_linear, repeat_disable;

void fragment() {
	vec2 uv = SCREEN_UV;
	vec2 size = 1.0 / SCREEN_PIXEL_SIZE;
	vec2 d = uv - 0.5;
	// step 2 round 21: the radius in the frame's own half extents (not aspect-corrected) and the shift as its square: the
	// references' fringe at the top / bottom edges is as strong as at the sides relative to the half extent (red on green,
	// px at 0.4 / 0.6 / 0.8 / 1.0 half widths: x 0.10 / 0.24 / 0.66 / 1.07, y 0.40 / 0.85 near the top and bottom edges;
	// rounds 12-20's aspect-corrected linear law drew x 0.18 / 0.58 / 1.00 / 1.26 and y 0.12 / 0.29: no fringe on the
	// top-left tree, critic env r20)
	vec2 dn = d * 2.0;
	vec2 uv_r = 0.5 + d * (1.0 + ca_k * dot(dn, dn) * vec2(1.0, ca_y));
	vec3 c = texture(screen_tex, uv).rgb;
	c.r = texture(screen_tex, uv_r).r;
	if (dot(flare_col + glare_col, vec3(1.0)) > 0.0 && flare_uv.x > -1.0) {
		float asp = size.x / size.y;
		vec2 sv = texture(screen_tex, clamp(flare_uv, vec2(0.0), vec2(1.0))).rg;
		float seen = smoothstep(0.55, 0.9, max(sv.r, sv.g)) * step(0.0, flare_uv.x) * step(flare_uv.x, 1.0) * step(0.0, flare_uv.y) * step(flare_uv.y, 1.0);
		vec2 ax = flare_uv - 0.5;
		vec2 q = (uv - 0.5) * vec2(asp, 1.0);
		vec3 fl = vec3(0.0);
		if (flare_n > 0) {
			// half-height units (screen height = 2)
			vec2 s = ax * vec2(asp, 1.0) * 2.0;
			vec2 p = q * 2.0;
			float sl = length(s);
			for (int i = 0; i < flare_n; i++) {
				vec4 a = fl_a[i];
				vec4 b = fl_b[i];
				vec4 e = fl_c[i];
				vec2 ep = s * (1.0 + a.x) + vec2(e.z, 0.0);
				vec2 rel = (p - ep) / max(a.yz, vec2(1e-4));
				if (abs(rel.x) > 1.0 || abs(rel.y) > 1.0) {
					continue;
				}
				vec2 tuv = rel * 0.5 + 0.5;
				vec3 t;
				int kind = int(b.w + 0.5);
				if (kind == 0) {
					t = texture(tex_animorphic, tuv).rgb;
				} else if (kind == 1) {
					int cell = int(e.x + 0.5);
					vec2 cxy = atlas_by_column > 0.5 ? vec2(float(cell / 2), float(cell % 2)) : vec2(float(cell % 2), float(cell / 2));
					t = texture(tex_artefact, (tuv + cxy) * 0.5).rgb;
					t *= mix(1.0, min(sl * artefact_fade, 1.0), e.w);
				} else if (kind == 2) {
					// a ring of the spectrum round the light: inner radius e.y, the texture's u across the ring
					float rr = length(rel);
					float u = clamp((rr - e.y) / max(1.0 - e.y, 1e-3), 0.0, 1.0);
					t = texture(tex_chromatic, vec2(u, 0.5)).rgb * step(e.y, rr) * (1.0 - smoothstep(0.85, 1.0, rr));
				} else {
					t = texture(tex_corona, tuv).rgb;
				}
				fl += t * b.rgb * a.w;
			}
			fl *= flare_col;
		} else {
			float g = 0.0;
			// ghosts: (offset along the axis, radius in half heights, weight)
			vec3 gh[4] = vec3[](vec3(-0.42, 0.06, 1.0), vec3(-0.18, 0.025, 0.2), vec3(0.35, 0.03, 0.15), vec3(-0.75, 0.07, 0.15));
			for (int i = 0; i < 4; i++) {
				vec2 gp = ax * gh[i].x * vec2(asp, 1.0);
				float dd = length(q - gp) / gh[i].y;
				// step 2 round 15-18: a soft filled blob (critic env r19, pier 19:30: the game's a soft reddish blob)
				g += gh[i].z * exp(-0.85 * dd * dd) * (1.0 - smoothstep(1.3, 1.8, dd));
			}
			fl = flare_col * g;
		}
		float gl = exp(-length(q - ax * vec2(asp, 1.0)) / glare_r);
		c += (fl + glare_col * gl) * seen;
	}
	COLOR = vec4(c, 1.0);
}
