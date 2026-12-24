shader_type sky;
render_mode use_half_res_pass;
// GTA V sky from the timecycle: zenith / zenith-transition / azimuth
// (east, transition, west) gradient, sun disc and mie glow. The radiance
// (ambient) pass returns the timecycle's natural ambient hemisphere instead:
// "down" light from above, "up" light from below.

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
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);   // towards the sun, Godot axes
uniform vec3 east_dir = vec3(1.0, 0.0, 0.0);
uniform vec3 amb_down = vec3(1.0);              // light arriving from above (already scaled)
uniform vec3 amb_up = vec3(0.5);                // light arriving from below
uniform float amb_down_wrap = 0.4;
uniform float horizon_ground_mix = 1.0;
uniform float haze_height = 0.0;   // >0: the map's fog/haze over a sky path of haze_height / sin(elevation)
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
		// azimuth: west .. transition .. east across the horizon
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
		c *= sky_hdr;
		// sun: mie glow + disc
		float cs = dot(d, normalize(sun_dir));
		float ang = degrees(acos(clamp(cs, -1.0, 1.0)));
		float g = clamp(sun_mie_phase, 0.0, 0.99) * 0.8;
		float mie = (1.0 - g * g) / pow(1.0 + g * g - 2.0 * g * cs, 1.5) / 12.566;
		c += sun_col * mie * sun_scatter_inten * sky_hdr * 0.02 * smoothstep(sun_influence_radius * 3.0, 0.0, ang);
		float disc = smoothstep(sun_disc_size * 0.5, sun_disc_size * 0.4, ang);
		c = mix(c, sun_disc_col * sun_hdr, disc);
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
		COLOR = c;
	}
}
