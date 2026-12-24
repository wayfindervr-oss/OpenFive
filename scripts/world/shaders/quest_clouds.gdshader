shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

// Cloud hats (quest_clouds.gd; step 2 round 9). The game's clouds_* shaders are
// not public: this is our own lighting model on the game's data. Textures:
// *_ap (G = the sky's transmittance, density = 1 - G), *_nrm (tangent-space
// normal, RG). Colours and terms: cloudkeyframes.xml of the weather's cloud
// setting at the hour (CloudColor, CloudLightColor, CloudAmbientColor,
// CloudSkyColor, CloudBounceColor, CloudEast / WestColor, CloudScaleFillColors,
// CloudDensityShift_Scale_ScatteringConst_Scale,
// CloudPiercingLightPower_Strength_NormalStrength_Thickness,
// CloudScaleDiffuseFillAmbient_WrapAmount). How they combine is fitted against
// the reference skies (k: quest_environment CLOUD_*).

uniform sampler2D density_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D normal_tex : filter_linear_mipmap, repeat_enable;
uniform bool has_normal = false;
uniform bool soft = false;
uniform vec2 uv_off = vec2(0.0);
uniform vec3 c_base = vec3(0.5);
uniform vec3 c_light = vec3(1.0);
uniform vec3 c_amb = vec3(0.5);
uniform vec3 c_sky = vec3(0.5);
uniform vec3 c_bounce = vec3(0.5);
uniform vec3 c_east = vec3(0.5);
uniform vec3 c_west = vec3(0.5);
uniform vec4 fill_scales = vec4(1.0);
uniform vec4 dens = vec4(0.0, 1.0, 0.8, 1.0);     // density shift, scale, scattering const, scale
uniform vec4 pierce = vec4(10.0, 1.0, 10.0, 1.0);  // piercing light power, strength, normal strength, thickness
uniform vec4 sdfa = vec4(1.0, 1.0, 1.0, 0.3);      // scale diffuse, fill, ambient, wrap amount
uniform vec3 light_dir = vec3(0.0, 1.0, 0.0);      // towards the sun / moon
uniform float hdr = 1.0;                           // the sky's scale (pre-exposed)
uniform vec4 k = vec4(1.0, 1.0, 1.0, 1.0);         // fitted: brightness, diffuse share, alpha, piercing
uniform vec4 k2 = vec4(1.0, 1.0, 1.0, 0.0);        // step 2 round 11, fitted: base share, N.L power, density power
uniform vec3 glow = vec3(0.0);                     // step 2 round 17: the city glow on the hats at night (pre-exposed, sky units)

varying vec3 w_pos;
varying vec4 v_col;

void vertex() {
	w_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_col = COLOR;
	// step 2 round 12: drawn at the far plane (reversed Z: depth ~0), behind every surface. The domes are
	// scaled down and follow the camera, so their low rim could pass in front of distant towers: the Legion
	// 19:30 Cirrus band over the left tower, the grey cloud blobs over the 12:00 rooftops (critic env r13)
	POSITION = PROJECTION_MATRIX * (MODELVIEW_MATRIX * vec4(VERTEX, 1.0));
	POSITION.z = POSITION.w * 1e-6;
}

void fragment() {
	vec2 uv = UV + uv_off;
	float d = 1.0 - texture(density_tex, uv).g;
	d = clamp((d + dens.x) * dens.y, 0.0, 1.0);
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec3 V = normalize(w_pos - cam);   // from the eye into the cloud
	vec3 L = normalize(light_dir);
	// the cloud's surface faces the eye; the normal map tilts it
	vec3 Nw = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	if (dot(Nw, V) > 0.0) {
		Nw = -Nw;
	}
	vec3 n = Nw;
	if (has_normal) {
		vec2 t = texture(normal_tex, uv).rg * 2.0 - 1.0;
		vec3 Tw = normalize((INV_VIEW_MATRIX * vec4(TANGENT, 0.0)).xyz);
		vec3 Bw = normalize((INV_VIEW_MATRIX * vec4(BINORMAL, 0.0)).xyz);
		n = normalize(Nw + (Tw * t.x + Bw * t.y) * clamp(pierce.z / 20.0, 0.0, 2.0));
	}
	float wrap = clamp(sdfa.w, 0.0, 1.0);
	float ndl = clamp((dot(n, L) + wrap) / (1.0 + wrap), 0.0, 1.0);
	// sky fill from above, bounce from below (CloudScaleFillColors x / y)
	float up = clamp(n.y * 0.5 + 0.5, 0.0, 1.0);
	vec3 fill = mix(c_bounce * fill_scales.y, c_sky * fill_scales.x, up);
	// east / west tint of the view direction
	float ew = clamp(V.x * 0.5 + 0.5, 0.0, 1.0);
	vec3 side = mix(c_west, c_east, ew);
	// light through thin cloud towards the sun
	float pl = pow(max(dot(V, L), 0.0), max(pierce.x, 1.0)) * pierce.y * (1.0 - d * pierce.w) * k.w;
	// the cloud's own colour, the sun / moon light on its lit side, a little sky fill;
	// the ambient / east-west terms washed the clouds into the sky (pier 19:30: the game's
	// clouds are darker than the sky where dense)
	// step 2 round 11: k2 (fitted on the recaptured 12:00 / 14:00 cumulus): the shaded body's share
	// (x), the contrast of the lit side (y: a power on the wrapped N.L) and a power on the density
	// (z: denser bodies, crisper edges). Round 9's flat sum drew the hats as an even white sheet
	// where the game's cumulus have blue-grey shaded bases under white lit tops
	ndl = pow(ndl, k2.y);
	vec3 diffuse = c_light * ndl * 0.35 * k.y;
	vec3 col = c_base * k2.x + diffuse + fill * 0.1 + c_light * pl * 0.1 + side * 0.0;
	ALBEDO = col * hdr * k.x + glow;
	float a = pow(d, k2.z) * v_col.a * k.z;
	// step 2 round 21: the hats fade out towards the horizon (k2.w: sin elevation where they are whole; quest_environment
	// CLOUD_HORIZON_FADE). Critic env r20, pier 19:30 / 23:00: a streaky lit band of hat over the sea horizon where the
	// game's sky runs into the haze with no cloud
	a *= k2.w > 0.0 ? smoothstep(0.0, k2.w, V.y) : 1.0;
	ALPHA = clamp(a, 0.0, 1.0);
}
