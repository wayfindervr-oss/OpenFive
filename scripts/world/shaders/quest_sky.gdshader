shader_type sky;
// perf round 7: no use_half_res_pass. Nothing here reads HALF_RES_COLOR or branches on AT_HALF_RES_PASS, so the
// whole sky ran twice: once into an unused half-resolution buffer (an extra render pass per eye on the Quest's tiled
// GPU) and again at full resolution in the main pass. The image is the main pass's, unchanged.
// Quest sky (self-contained): gta_sky.gdshader's timecycle gradient, sun
// disc and mie glow, plus what the time of day and the weather need:
//   * the moon (skydome.ytd moon-new) with its glow, sky_moon_* timecycle
//     values; stars (skydome.ytd starfield) at sky_stars_iten;
//   * the procedural cloud layer of the timecycle (sky_cloud_gen_threshold /
//     softness / density, base / mid / shadow colours, sky_cloud_hdr), noise
//     from graphics.ytd cloudnoise, projected on a plane;
//   * lightning: a cloud burst brightening around a direction.
// The radiance (ambient) pass returns the natural ambient hemisphere.
// Nothing here uses TIME: the sky (and its radiance) only re-renders when the
// environment changes a parameter (about every 2 s of game time).

uniform vec3 zenith_col = vec3(0.1, 0.3, 0.6);
uniform vec3 zenith_transition_col = vec3(0.3, 0.5, 0.9);
uniform vec3 azimuth_east_col = vec3(0.5);
uniform vec3 azimuth_transition_col = vec3(0.5);
uniform vec3 azimuth_west_col = vec3(0.5);
uniform float zenith_transition_position = 0.3;
uniform float zenith_transition_east_blend = 0.7;
uniform float zenith_transition_west_blend = 0.7;
uniform float zenith_blend_start = 0.0;
uniform float azimuth_transition_position = 0.5;
uniform float sky_hdr = 1.0;
uniform float elev_power = 1.0;
uniform vec3 sun_col = vec3(1.0, 0.7, 0.3);
uniform vec3 sun_disc_col = vec3(1.0, 0.8, 0.4);
uniform float sun_disc_size = 2.0;
uniform float sun_hdr = 1.0;
uniform float sun_influence_radius = 30.0;
uniform float sun_scatter_inten = 4.0;
uniform float sun_mie_phase = 0.9;
uniform float sun_disc_k = 1.0;       // step 2 round 11: the disc's brightness x this
uniform float sun_corona_k = 0.0;     // step 2 round 11: the corona's strength (x sun colour x sky HDR)
uniform float sun_corona_deg = 4.0;   // step 2 round 11: the corona's e-folding angle (deg)
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);   // towards the sun, Godot axes
uniform vec3 east_dir = vec3(1.0, 0.0, 0.0);
uniform vec3 amb_down = vec3(1.0);
uniform vec3 amb_up = vec3(0.5);
uniform float amb_down_wrap = 0.4;
uniform float horizon_ground_mix = 1.0;
uniform float haze_height = 0.0;
uniform float horizon_mix = 0.0;      // quest_environment SKY_HORIZON_MIX (fitted)
uniform float horizon_extent = 0.25;  // sin(elevation) where the horizon band ends

uniform vec3 moon_dir = vec3(0.0, -1.0, 0.0);
uniform vec3 moon_col = vec3(0.7, 0.8, 1.0);
uniform float moon_iten = 0.0;        // sky_moon_iten x sky scale
uniform float moon_disc_size = 3.0;   // degrees
uniform float moon_influence_radius = 10.0;
uniform float moon_scatter_inten = 1.0;
uniform float moon_phase_k = 1.0;     // step 2 round 11: the sun-lit phase on the disc (0 = full disc)
uniform float moon_glow_k = 1.0;      // step 2 round 11: the halo's scale (quest_environment MOON_GLOW_K)
uniform vec3 moon_light_dir = vec3(0.0); // step 2 round 12: towards the light on the disc (0 = the sun's direction)
uniform sampler2D moon_tex : source_color, filter_linear, repeat_disable;
uniform sampler2D star_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform float stars_iten = 0.0;
uniform sampler2D cloud_tex : filter_linear_mipmap, repeat_enable;
uniform bool has_textures = false;
uniform float cloud_threshold = 0.7;
uniform float cloud_softness = 0.3;
uniform float cloud_density = 2.8;
uniform float cloud_density_offset = 0.0;
uniform float cloud_strength = 0.25;
uniform float cloud_fadeout = 0.0;
uniform vec3 cloud_base_col = vec3(1.0);
uniform vec3 cloud_mid_col = vec3(0.8);
uniform vec3 cloud_shadow_col = vec3(0.4);
uniform float cloud_hdr = 1.0;
uniform float cloud_scale = 48.0;
uniform vec2 cloud_offset = vec2(0.0);
uniform float overcast = 0.0;    // 1 - weather Sun visibility: the cloud deck closes
uniform float deck_k = 1.0;      // quest_environment SKY_DECK_K: the flat deck's share under the cloud hats
uniform float deck_tex_k = 0.0;  // step 2 round 12 (SKY_DECK_TEX_K): the procedural layer's light / shadow pattern on the deck
uniform vec3 deck_tint = vec3(1.0);   // step 2 round 21 (SKY_DECK_TINT): the deck's colour x this, per weather
uniform vec4 deck_sun = vec4(1.0, 1.0, 1.0, 1.0);   // step 2 round 21 (SKY_DECK_SUN_*): the deck's tint towards the low sun (rgb), power (w)
uniform float cloud_day = 1.0;  // 0 at night: no lit cloud shapes (the game's night sky)
uniform vec3 flash_dir = vec3(0.0, 1.0, 0.0);
uniform vec3 flash_col = vec3(0.0);
uniform float open_mult = 1.0;
uniform vec3 day_tint = vec3(1.0);   // step 2 round 30: the clear day dome's colour x this (quest_environment SKY_DAY_TINT x the day weight)   // round 6e: night lift of the open (non-urban) sky dome
uniform vec2 city_glow_band = vec2(0.0, 0.08);   // step 2 round 14: (quest_environment CITY_GLOW_BAND / _HEIGHT)
uniform vec4 city_glow_dir = vec4(0.0);   // step 2 round 16: towards the city (xz), the band's directional share (w)
uniform vec4 horizon_dark = vec4(1.0, 1.0, 1.0, 0.0);   // step 2 round 22: the night sky's dark band into the horizon (rgb multiplier, share at elevation 0; quest_environment NIGHT_HORIZON_*)
uniform float horizon_dark_ext = 0.1;   // its height (sin elevation)
uniform vec3 city_glow = vec3(0.0);   // round 6e: urban night sky glow (quest_environment CITY_GLOW_K)   // lightning cloud burst (0 = none)
global uniform vec3 gta_fog_col;
global uniform vec3 gta_fog_east_col;
global uniform vec3 gta_haze_col;
global uniform vec4 gta_fog_params;
global uniform vec4 gta_haze_params;

void sky() {
	vec3 d = normalize(EYEDIR);
	if (AT_CUBEMAP_PASS) {
		float t = clamp(d.y * (1.0 - amb_down_wrap) * 0.5 + 0.5 + amb_down_wrap * 0.5, 0.0, 1.0);
		COLOR = mix(amb_up, amb_down, t);
	} else {
		float el = pow(max(d.y, 0.0), elev_power);
		float ew = dot(normalize(vec2(d.x, d.z) + 1e-5), normalize(east_dir.xz)) * 0.5 + 0.5;
		vec3 az = ew < azimuth_transition_position
			? mix(azimuth_west_col, azimuth_transition_col, ew / max(azimuth_transition_position, 1e-3))
			: mix(azimuth_transition_col, azimuth_east_col, (ew - azimuth_transition_position) / max(1.0 - azimuth_transition_position, 1e-3));
		float zt_blend = mix(zenith_transition_west_blend, zenith_transition_east_blend, ew);
		vec3 zt = mix(az, zenith_transition_col, zt_blend);
		float zp = clamp((el - zenith_blend_start) / max(1.0 - zenith_blend_start, 1e-3), 0.0, 1.0);
		vec3 c = zp < zenith_transition_position
			? mix(az, zt, zp / max(zenith_transition_position, 1e-3))
			: mix(zt, zenith_col, (zp - zenith_transition_position) / max(1.0 - zenith_transition_position, 1e-3));
		// round 6b: the horizon band. The game's sky loses its saturation
		// within ~10 deg of the horizon (8 main poses: 0.256 at the top of the
		// frame -> 0.109 at 3-8 deg) where SKY_ELEV_POWER's curve keeps the
		// zenith-transition blue; the data's own azimuth colour takes over there
		float hz = horizon_mix * (1.0 - smoothstep(0.0, horizon_extent, max(d.y, 0.0)));
		c = mix(c, az, hz);
		c *= sky_hdr * day_tint;
		// stars (behind everything else), fixed to the sky dome
		if (has_textures && stars_iten > 0.0 && d.y > 0.0) {
			vec2 suv = d.xz / (1.0 + d.y) * 2.0;
			c += texture(star_tex, suv).rgb * stars_iten * smoothstep(0.0, 0.3, d.y);
		}
		// sun: mie glow + disc
		float cs = dot(d, normalize(sun_dir));
		float ang = degrees(acos(clamp(cs, -1.0, 1.0)));
		float g = clamp(sun_mie_phase, 0.0, 0.99) * 0.8;
		float mie = (1.0 - g * g) / pow(1.0 + g * g - 2.0 * g * cs, 1.5) / 12.566;
		c += sun_col * mie * sun_scatter_inten * sky_hdr * 0.02 * smoothstep(sun_influence_radius * 3.0, 0.0, ang);
		// step 2 round 11: the sky's own sun glow (a corona in the sun colour around the disc) and the
		// disc's brightness (quest_environment SUN_CORONA_* / SUN_DISC_K). The pier 19:30 reference's sky
		// within ~5 deg of the sun is a saturated 255,230,191 that fades to orange over ~10 deg; ours was a
		// clipped white disc with a pale glow. Bloom is a post effect and stays off (Quest budget)
		c += sun_col * sky_hdr * sun_corona_k * exp(-ang / max(sun_corona_deg, 0.01)) * step(0.0, sun_dir.y + 0.05);
		float disc = smoothstep(sun_disc_size * 0.5, sun_disc_size * 0.4, ang);
		// (step 2 round 13: max() so a dimmed disc never darkens the glow under it)
		c = mix(c, max(c, sun_disc_col * sun_hdr * sun_disc_k), disc * step(0.0, sun_dir.y + 0.05));
		// moon: glow + textured disc
		vec3 md = normalize(moon_dir);
		float mc = dot(d, md);
		float mang = degrees(acos(clamp(mc, -1.0, 1.0)));
		if (moon_iten > 0.0 && md.y > -0.1) {
			// round 6b: a tight halo (squared falloff within 1.5 x the influence
			// radius); the linear 3 x radius glow made a grey wedge over a
			// third of the night sky (population night critics; the game's
			// 23:00 skies stay navy-brown around the moon)
			float mg = smoothstep(moon_influence_radius * 1.5, 0.0, mang);
			c += moon_col * moon_iten * moon_scatter_inten * 0.02 * mg * mg * moon_glow_k;
			if (mang < moon_disc_size) {
				vec3 mx = normalize(cross(vec3(0.0, 1.0, 0.0), md));
				vec3 my = cross(md, mx);
				vec2 muv = vec2(dot(d, mx), -dot(d, my)) / sin(radians(moon_disc_size * 0.5)) * 0.5 + 0.5;
				vec4 mt = has_textures ? texture(moon_tex, muv) : vec4(1.0);
				float inside = step(max(abs(muv.x - 0.5), abs(muv.y - 0.5)), 0.5);
				// step 2 round 11: the phase. The disc is a sphere lit by the sun (pier 23:00 reference:
				// a thin crescent where ours drew the full moon-new disc)
				vec2 pq = vec2(muv.x - 0.5, 0.5 - muv.y) * 2.0;
				vec3 nw = normalize(mx * pq.x + my * pq.y - md * sqrt(max(1.0 - dot(pq, pq), 0.0)));
				vec3 mld = dot(moon_light_dir, moon_light_dir) > 0.5 ? moon_light_dir : normalize(sun_dir);
					float lit_m = mix(1.0, smoothstep(-0.08, 0.08, dot(nw, mld)), moon_phase_k);
				c = mix(c, moon_col * mt.rgb * moon_iten * 8.0 * lit_m, mt.a * inside * mix(1.0, max(lit_m, 0.06), moon_phase_k));
			}
		}
		// clouds: the timecycle's procedural layer on a plane above the camera
		if (has_textures && cloud_strength > 0.0 && d.y > 0.0) {
			// the layer as a plane: 1 unit = the cloud height; cloudnoise tiles every ~6 heights
			vec2 p = d.xz / max(d.y + 0.08, 0.05) * 0.16 / max(cloud_scale, 0.1);
			float n = texture(cloud_tex, p + cloud_offset).r * 0.65 + texture(cloud_tex, p * 2.3 + cloud_offset * 1.7).r * 0.35;
			float cov = clamp((n + cloud_density_offset - cloud_threshold) / max(cloud_softness, 0.01) + 0.5, 0.0, 1.0);
			// sky_cloud_fadeout: the layer fades out towards the horizon (the
			// real game's clear afternoons show no cloud below ~25 deg: all 8
			// 14:00 references and the 25 vehicle rows)
			float fade = smoothstep(0.05 + cloud_fadeout * 0.25, 0.2 + cloud_fadeout * 0.6, d.y);
			float a = clamp(cov * cloud_density * 0.5, 0.0, 1.0) * fade * fade;
			vec3 cc = mix(cloud_shadow_col, cloud_mid_col, cov);
			cc += cloud_base_col * pow(max(cs, 0.0), 8.0) * 0.5;
			float ca = a * clamp(cloud_strength * 4.0, 0.0, 1.0) * cloud_day;
			// overcast: a closed, flat deck (no shapes, no blue gaps) in the
			// cloud mid colour, which the overcast timecycles keep near white
			ca = mix(ca, 0.0, overcast);
			c = mix(c, cc * cloud_hdr, ca);
			// the deck: the timecycle's cloud mid colour at the cloud HDR (round 4:
			// the old desaturated sky gradient stayed blue-grey where the XMAS /
			// SNOW / OVERCAST / RAIN references are a bright white-grey)
			vec3 deck = mix(vec3(dot(c, vec3(0.3333))), cloud_mid_col * cloud_hdr, 0.6);
			// step 2 round 12: the deck keeps the layer's pattern (cloud colour over its mid colour): the game's
			// overcast / rain / snow skies are textured grey, not a flat fill (critic env r13)
			// (centred on the layer's colour at mid noise, so the deck's mean stays)
			float tl = dot(cc, vec3(1.0)) / max(dot(cloud_mid_col, vec3(1.0)), 1e-3);
			float cov50 = clamp((0.5 + cloud_density_offset - cloud_threshold) / max(cloud_softness, 0.01) + 0.5, 0.0, 1.0);
			float tl50 = dot(mix(cloud_shadow_col, cloud_mid_col, cov50), vec3(1.0)) / max(dot(cloud_mid_col, vec3(1.0)), 1e-3);
			deck *= max(1.0 + deck_tex_k * (tl - tl50), 0.0);
			// step 2 round 21: the deck's tint per weather (deck_tint) and a warm break towards the low sun's azimuth (deck_sun:
			// rgb = the tint there, w = its power on the horizontal angle to the sun). Critic env r20: flat grey decks where the
			// game's snow / blizzard skies warm towards the evening sun (snow 18:00 sky R - B +7 at the frame's centre to +19
			// at its right, ours -4), the thunder deck warm brown over the city (41-49, R - B +12..+17; ours blue 61, -22)
			float sh = pow(max(dot(normalize(d.xz + 1e-5), normalize(sun_dir.xz + 1e-5)), 0.0), max(deck_sun.w, 0.01));
			deck *= deck_tint * mix(vec3(1.0), deck_sun.rgb, sh);
			c = mix(c, deck, overcast * deck_k * smoothstep(-0.05, 0.25, d.y));
		}
		// lightning cloud burst
		float fl = max(dot(d, normalize(flash_dir)), 0.0);
		c += flash_col * pow(fl, 4.0);
		if (d.y < 0.0) {
			c = mix(c, c * 0.6, clamp(-d.y * 4.0, 0.0, 1.0) * horizon_ground_mix);
		}
		if (haze_height > 0.0) {
			float L = haze_height / max(d.y, 0.02);
			float fa = 1.0 - exp(-gta_fog_params.x * L);
			float sa = pow(max(dot(d, normalize(sun_dir)), 0.0), gta_haze_params.w);
			vec3 fc = mix(gta_fog_east_col, gta_fog_col, sa);
			c = mix(c, fc, fa);
		}
		c *= open_mult;
		// step 2 round 22: at night away from the city the sky darkens into the horizon (critic env r21, pier 23:00: a hard
		// sea-to-sky line under a bright band; the game's low sky falls from 23,27,38 to 8,21,32 at the horizon, the sea under it
		// 6,17,27): x horizon_dark.rgb (per channel) at horizon_dark.a (the far sea takes the same colour, gta_sea_horizon)
		c *= mix(vec3(1.0), horizon_dark.rgb, horizon_dark.a * (1.0 - smoothstep(0.0, max(horizon_dark_ext, 1e-3), max(d.y, 0.0))));
		// city glow, a little stronger towards the horizon
		// step 2 round 14: half of it even, the rest in a band over the horizon (city_glow_band: its strength there, its e-folding
		// height in sin elevation): the 23:00 references show a warm brown light-pollution band over a dark zenith where
		// ours was an even navy (critic env r15, Vespucci)
		// step 2 round 16: away from the city the band fades (city_glow_dir; the pier's sea horizon)
		float gside = mix(1.0, smoothstep(-1.0, 0.0, dot(normalize(vec2(d.x, d.z) + 1e-5), city_glow_dir.xz)), city_glow_dir.w);
		c += city_glow * (mix(1.0, 0.6, clamp(d.y, 0.0, 1.0)) * 0.5 + city_glow_band.x * gside * exp(-max(d.y, 0.0) / max(city_glow_band.y, 0.01)));
		// round 6e: dither (+-3 %) against the 8-bit banding of the dark night gradient
		// (critic r6e: "visible colour bands")
		float hn = fract(sin(dot(FRAGCOORD.xy, vec2(12.9898, 78.233))) * 43758.5453);
		// step 2 round 8: night only (1 - cloud_day). By day the +-3 % grain doubled
		// the sky's fine detail against the game's smooth gradient (8 main poses:
		// 1.2-1.4 against 0.7-0.8 levels); the bright day gradient does not band
		c *= 1.0 + (hn - 0.5) * 0.06 * (1.0 - cloud_day);
		COLOR = c;
	}
}
