shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

// The map's light sources as glow sprites (GTA's distant lights / LOD light
// coronas): one point per light (lodlights + distlodlights ymaps), drawn
// with graphics.ytd distant_light. Self-contained (no preprocessor lines).
//   VERTEX     light position (world)
//   COLOR      rgb = light colour (sRGB), a = intensity / 64
//   CUSTOM0    x = hour flags (24 bits; the HD light's where matched), y = 2 + cos(outer cone) on spot lights, z =
//              category (0 small, 1 medium, 2 large), w = corona intensity (CLODLight coronaIntensity, byte / 32)
//   CUSTOM1    step 2 round 19, the HD drawable light's own corona (CLightAttr, lights_hd.bin): x = size (m), y =
//              intensity in CUSTOM0.w's units (0: no corona), z = the distance it is drawn to (its entity's lodDist;
//              0 = unmatched: the LOD corona everywhere), w = z bias (m)
//   CUSTOM2    x = the halo's weight (light-intensity units: the HD corona intensity x quest_lights HALO_CORONA_K)
// Round 5: two modes per light, as the game draws them. Within the LOD-light
// corona range of its category (visualsettings lodlight.small / medium /
// large.corona.range 150 / 180 / 1250 m) a light is a CORONA: graphics.ytd
// "corona", world size lodlight.corona.size x misc.coronas.sizeScaleGlobal,
// intensity corona x misc.coronas.intensityScaleGlobal (the lamp-head halos
// the critics missed). Beyond it, a DISTANT LIGHT: graphics.ytd
// "distant_light", at least distantlights.sizeMin px (8, at 1080 lines) x
// sizeUpscale: thousands of these over the far city merge into the warm
// horizon glow of the night references.
// On at hour h when bit h of the flags is set (the game's own time flags:
// street lights 20:00 -> 06:00); the switch fades over FADE_MINUTES at the
// end of the hour.

uniform sampler2D sprite_tex : source_color, filter_linear;
uniform sampler2D corona_tex : source_color, filter_linear_mipmap;
uniform vec3 corona_range = vec3(150.0, 180.0, 1250.0);   // lodlight.<cat>.corona.range
uniform float corona_size = 1.5;      // lodlight.corona.size x misc.coronas.sizeScaleGlobal (m)
uniform float corona_scale = 0.5;     // misc.coronas.intensityScaleGlobal
uniform float corona_k = 1.0;         // GTA corona HDR -> our pre-exposed output (fitted)
uniform float corona_max_px = 320.0;
uniform float corona_pow = 1.0;       // step 2 round 11: falloff power (quest_lights CORONA_POW)
uniform float distant_min_px = 8.0;   // distantlights.sizeMin x sizeUpscale x viewport / 1080
uniform float size_world = 0.92;      // visualsettings distantlights.size x timecycle sprite_size
uniform float size_min_px = 2.0;
uniform float size_max_px = 7.0;   // small, crisp halos (the game's lamp coronas)
uniform float brightness = 2.0;       // distantlights.streetlight.HDRIntensity
uniform float px_per_rad = 1000.0;    // unused since night lights round 1 (kept for old callers): see ref_px_per_rad
// night lights round 1: every pixel size in this shader (distant_min_px, corona_max_px, size_max_px, the halo's) is
// given in the references' pixels (990 lines at a vertical FOV of 50 deg: 990 / 0.8727 px per radian) and drawn at the
// same ANGLE in the view being rendered, whose pixels per radian come from VIEWPORT_SIZE and PROJECTION_MATRIX (per
// eye in VR). Before, the scale came from the root viewport's size and the camera node's fov: on the headset an
// XRCamera3D's fov (75) is not the eye's (~96 deg on Quest 3) and the window is not the eye buffer, so the lamp
// coronas and their halos were drawn too large in angle (the user's 10-23 "white circles"). On the desktop captures
// (1760 x 990, fov 50) the result is unchanged.
uniform float ref_px_per_rad = 1134.4;
uniform float near_fade = 6.0;        // m: sprites fade in past the real-light radius around the camera
uniform float corona_white = 0.0;     // step 2 round 16: the core's whitening (quest_lights CORONA_WHITE)
// env round 23 (pack row 4): the LOD light colour (lodlights RGBI) taken as linear, as quest_lights' real lights (LIGHT_COL_LINEAR);
// squared as sRGB the sodium street lamps (1, 0.47, 0.04) drew red-orange points at Legion 23:00 where the game's are warm yellow
uniform bool col_linear = false;
uniform float corona_size_scale = 0.75;   // misc.coronas.sizeScaleGlobal (the HD coronas' own size x this)
// step 2 round 19: the corona's pull towards the camera (visualsettings misc.coronas.*; the combination INFERRED): the
// light's own z bias x mix(1, zBiasMultiplier, (d - zBiasDistanceNear) / (Far - Near)) + the corona's size x
// zBias.fromFinalSizeMultiplier, clamped to zBias.min / max. x = min, y = max, z = multiplier, w = size multiplier
uniform vec4 zbias = vec4(0.0, 0.35, 30.0, 0.1);
uniform vec2 zbias_dist = vec2(50.0, 500.0);
// step 2 round 17: the lamp halo (quest_lights HALO_*). The night references' lamp heads carry a soft halo of a near
// constant screen size whatever their distance (Vespucci at ~20 and ~60 m, the pier at ~60 and ~150 m: linear light
// 1 / 0.45 / 0.13 / 0.07 at 0 / 4 / 8 / 10 px of 990 lines, gone by ~16 px): the game's bloom on its coronas. Bloom
// is a post pass (off on the Quest); the halo is drawn here, in the same sprite: x = amplitude per unit of light
// intensity (pre-exposed), y = e-folding radius (px at the viewport height), z = distance where it has faded out (m),
// w = amplitude cap
uniform vec4 halo = vec4(0.0, 4.0, 400.0, 1.5);
uniform float halo_px_scale = 1.0;    // unused since night lights round 1 (ang)
// step 2 round 18: the halo's shape exp(-(r / e) ^ halo_pow) (quest_lights HALO_POW; 1 = round 17's exponential)
uniform float halo_pow = 1.0;
// step 2 round 18: spot coronas' direction term (quest_lights CORONA_DIR_K): x = share, y = fade-off start (m), z = fade-off
// length (m) (visualsettings misc.coronas.dir.mult.fadeoff.*): 1 inside the cone, 0 outside, back to 1 with the distance
uniform vec3 corona_dir = vec3(0.0, 30.0, 80.0);
uniform bool cull_dim = false;   // Night frame cost (11-12): see the end of vertex(); quest_lights sets it (QC_OLD_SPRITE_CULL=1: false)
global uniform float gta_hour;
global uniform vec4 gta_wet;   // w = rain: halos soften and spread in rain
global uniform vec4 gta_sprite_params;   // sprite_size, sprite_brightness, twinkle, lodlight_range_mult
global uniform vec3 gta_fog_col;
global uniform vec4 gta_fog_params;
global uniform vec4 gta_haze_params;
global uniform float gta_fog_alpha;

varying vec4 v_col;
varying float v_corona;
varying vec4 v_halo;   // amplitude, e-folding radius / sprite half size, core size / sprite size, sprite half size (px)

float on_at(float flags, float h) {
	int f = int(flags);
	int hi = int(floor(h)) % 24;
	return float((f >> hi) & 1);
}

void vertex() {
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	// this view's pixels per radian (vertical), and the angular scale against the references'
	float ppr = VIEWPORT_SIZE.y / max(2.0 * atan(1.0 / max(PROJECTION_MATRIX[1][1], 1e-3)), 1e-3);
	float ang = ppr / ref_px_per_rad;
	float d = length(wp - cam);
	// step 2 round 19: the HD corona (its own size and intensity) while its entity is drawn, the LOD one beyond
	bool hd = CUSTOM1.z > 0.0 && d < CUSTOM1.z;
	float c_int = hd ? CUSTOM1.y : CUSTOM0.w;
	float c_size = hd ? CUSTOM1.x * corona_size_scale : corona_size;
	// pulled towards the camera so lamps set into walls / the ground are not cut in half (GTA's corona z bias)
	float zb_l = CUSTOM1.z > 0.0 ? CUSTOM1.w : 0.1;
	float zb = clamp(zb_l * mix(1.0, zbias.z, clamp((d - zbias_dist.x) / max(zbias_dist.y - zbias_dist.x, 1.0), 0.0, 1.0)) + c_size * zbias.w, zbias.x, zbias.y);
	vec3 pull = (cam - wp) / max(d, 1e-3) * min(zb, d * 0.5);
	float h = gta_hour;
	float fr = fract(h);
	float now = on_at(CUSTOM0.x, h);
	float next = on_at(CUSTOM0.x, h + 1.0);
	float on = mix(now, next, smoothstep(1.0 - 10.0 / 60.0, 1.0, fr));
	// distance attenuation: GTA's distant-light fog + the map's haze
	float fog = 1.0 - exp(-d * (gta_fog_params.x + gta_haze_params.x) * 0.5);
	int cat = int(clamp(CUSTOM0.z, 0.0, 2.0));
	float crange = corona_range[cat] * gta_sprite_params.w;
	// corona near the light, distant light beyond (cross-fade over the last 10 %)
	float cw = 1.0 - smoothstep(crange * 0.9, crange, d);
	v_corona = step(0.5, cw);
	float soft = 1.0 + 1.5 * gta_wet.w;
	float core = 0.0;
	float vis = on * (1.0 - fog * gta_fog_alpha);
	if (v_corona > 0.5) {
		vis *= smoothstep(0.5, 1.5, d);
		// step 2 round 18: spot lights seen from outside their cone (corona_dir)
		if (CUSTOM0.y > 0.5 && corona_dir.x > 0.0) {
			float co = CUSTOM0.y - 2.0;
			float ca = dot(normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz), (cam - wp) / max(d, 1e-3));
			float dm = mix(1.0, smoothstep(co, mix(co, 1.0, 0.5), ca), corona_dir.x);
			vis *= mix(dm, 1.0, clamp((d - corona_dir.y) / corona_dir.z, 0.0, 1.0));
		}
		v_col = vec4(col_linear ? COLOR.rgb : COLOR.rgb * COLOR.rgb, c_int * corona_scale * corona_k * gta_sprite_params.y * vis);
		float px = c_size * ppr / max(d, 0.1);
		core = vis > 0.001 && c_int > 0.0 ? min(px * soft, corona_max_px * ang) : 0.0;
	} else {
		v_col = vec4(col_linear ? COLOR.rgb : COLOR.rgb * COLOR.rgb, COLOR.a * 64.0 * brightness * gta_sprite_params.y * vis);
		float px = size_world * gta_sprite_params.x * ppr / max(d, 0.1);
		core = vis > 0.001 ? clamp(px * soft, distant_min_px * ang, max(size_max_px, distant_min_px) * ang * soft) : 0.0;
	}
	// step 2 round 17: the halo (see the halo uniform), faded out by halo.z m; round 19: by its weight (CUSTOM2.x: the
	// HD corona's intensity, the light's intensity where unmatched)
	float ha = min(CUSTOM2.x * halo.x * gta_sprite_params.y * vis, halo.w) * (1.0 - smoothstep(halo.z * 0.4, halo.z, d)) * step(0.5, d);
	float he = halo.y * ang * soft;
	float hs = ha > 0.01 ? he * 2.0 * pow(log(ha / 0.004), 1.0 / halo_pow) : 0.0;   // out to where it falls under 0.004 (none under 0.01: by day)
	POINT_SIZE = max(core, hs);
	v_halo = vec4(ha, he / max(POINT_SIZE * 0.5, 1e-3), core / max(POINT_SIZE, 1e-3), POINT_SIZE * 0.5);
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(wp + pull, 1.0);
	// Night frame cost (11-12): a point whose brightest pixel stays under the fragment's discard threshold (0.002) is
	// moved outside the clip volume instead of rasterized. The bound is exact: the core is at most max(rgb) x its k (the
	// textures, their powers and windows are <= 1; the whitening mix keeps the max component), the halo at most v_halo.x.
	// So every pixel such a point covers was discarded before: the image is the same (by day the lights that are off,
	// size 0 but still rasterized as a 1 px point, are skipped the same way). cull_dim false: as before.
	if (cull_dim) {
		float kmax = v_corona > 0.5 ? min(v_col.a * 0.05, 6.0) : min(v_col.a * 0.05, 4.0);
		float peak = (core > 0.0 ? max(v_col.r, max(v_col.g, v_col.b)) * kmax : 0.0) + max(v_halo.x, 0.0);
		if (peak < 0.002) {
			POSITION = vec4(0.0, 0.0, -2.0, 1.0);
			POINT_SIZE = 1.0;
		}
	}
}

void fragment() {
	float rr = length(POINT_COORD * 2.0 - 1.0);
	vec3 c = vec3(0.0);
	// the core in its own share of the sprite (the halo may make the sprite larger)
	float cf = v_halo.z;
	vec2 cuv = (POINT_COORD - 0.5) / max(cf, 1e-3) + 0.5;
	float inside = cf > 0.0 && max(abs(cuv.x - 0.5), abs(cuv.y - 0.5)) <= 0.5 ? 1.0 : 0.0;
	float rc = rr / max(cf, 1e-3);
	if (v_corona > 0.5) {
		// corona: the texture's sharp core and long soft tail, peak capped
		// step 2 round 16: windowed to zero at the sprite's rim (critic env r17, Del Perro's near lamp: the tail's floor at the
		// quad's edge, x6 under additive blending, drew a visible rectangular box around the starburst), and a white-hot core
		// (the pier 23:00 lamps: the game's tight white glows, ours yellow halos): the colour goes to white where the core
		// saturates (CORONA_WHITE)
		float g = inside * pow(texture(corona_tex, cuv).r, corona_pow) * (1.0 - smoothstep(0.55, 1.0, rc));
		float k = min(v_col.a * 0.05, 6.0);
		vec3 cc = mix(v_col.rgb, vec3(max(v_col.r, max(v_col.g, v_col.b))), clamp(g * k * corona_white, 0.0, 1.0));
		c = cc * g * k;
	} else {
		float g = inside * texture(sprite_tex, cuv).r;
		// the night pre-exposure (x190) drove every sprite far past white, so
		// the texture's falloff was lost (flat balls, rounds 3 / 4): peak capped
		float k = min(v_col.a * 0.05, 4.0);
		c = v_col.rgb * g * g * k;
	}
	// step 2 round 17: the halo, in the light's colour going white where it saturates, windowed at the sprite's rim
	float hh = v_halo.x * exp(-pow(rr / max(v_halo.y, 1e-3), halo_pow)) * (1.0 - smoothstep(0.8, 1.0, rr));
	vec3 hn = v_col.rgb / max(max(v_col.r, max(v_col.g, v_col.b)), 1e-3);
	c += mix(hn, vec3(1.0), clamp(hh * corona_white * 0.5, 0.0, 1.0)) * hh;
	ALBEDO = c;
	if (max(c.r, max(c.g, c.b)) < 0.002) {
		discard;
	}
}
