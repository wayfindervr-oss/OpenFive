shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, unshaded, shadows_disabled, fog_disabled;

// Step 2 round 15: steam over a fountain basin in cold weather (critic env r16: in the snowing references a low steam
// layer drifts over the Legion basin and out across the ground; ours drew a mirror disc).
// Step 2 round 16: soft upright sprites instead of horizontal discs (critic env r17: the discs, seen at a grazing angle,
// drew the steam as bright horizontal streaks confined to the basin, read as a glossy pale disc). A MultiMesh of
// STEAM_SPRITES quads scattered over the basin (quest_water_props), each turned about the vertical towards the camera.
// Step 2 round 22: the sprites draw the game's own mist puffs (fxweather.ytd "mist": 1 x 2 frames, white, the shape in
// alpha; gamedata/env/tex/mist.png) at the weather mist systems' size and colour (snowheavy / blizzard_render_ground:
// 7 m wide, 1.5-3 m tall, colour 0.5 grey), low over the basin and out across the plaza (critic env r21: our
// water-bump noise read as steam-sprite puffs over a flat pale disc; the game shows low mist rolling over the ground).
// Opacity: the ground mist's density (gta_mist.w, the weather's SnowMist) x gta_fountain_steam.x, x the sprite's share;
// lit as the scene's ambient grey. Off under the snow pass and when SnowMist is 0.
//   INSTANCE_CUSTOM  x: frame / seed, y: this sprite's share, z: drift phase

global uniform vec4 gta_mist;
global uniform vec4 gta_wet;
global uniform vec4 gta_fountain_steam;   // opacity per mist density, (unused), drift (m/s), light share
global uniform vec3 gta_amb_down;
global uniform vec3 gta_light_dir;
global uniform vec3 gta_light_col;

uniform sampler2D mist_tex : filter_linear_mipmap, repeat_disable;
uniform sampler2D steam_depth : hint_depth_texture, filter_nearest;   // (desktop side path only)
varying vec2 v_uv;
varying vec3 v_seed;

void vertex() {
	vec3 c = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	vec2 sz = vec2(length(MODEL_MATRIX[0].xyz), length(MODEL_MATRIX[1].xyz));
	// a slow drift along the sprite's own phase (the game's mist particles move with the wind)
	c.x += sin(TIME * gta_fountain_steam.z * 0.2 + INSTANCE_CUSTOM.z * 6.283) * 0.6;
	c.z += cos(TIME * gta_fountain_steam.z * 0.15 + INSTANCE_CUSTOM.z * 4.1) * 0.6;
	vec3 to = INV_VIEW_MATRIX[3].xyz - c;
	to.y = 0.0;
	to = normalize(to + vec3(1e-4, 0.0, 0.0));
	vec3 right = normalize(cross(vec3(0.0, 1.0, 0.0), to));
	vec3 wp = c + right * VERTEX.x * sz.x + vec3(0.0, VERTEX.y * sz.y, 0.0);
	v_uv = UV;
	v_seed = INSTANCE_CUSTOM.xyz;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(wp, 1.0);
}

void fragment() {
	float dens = (1.0 - exp(-gta_mist.w * gta_fountain_steam.x)) * (1.0 - smoothstep(0.2, 0.8, gta_wet.z));
	if (dens <= 0.001) {
		discard;
	}
	// one of the texture's two puffs (textureRowsCols 1 x 2), mirrored on odd seeds
	float fr = v_seed.x < 0.5 ? 0.0 : 1.0;
	float u = fract(v_seed.x * 2.0) < 0.5 ? v_uv.x : 1.0 - v_uv.x;
	float a = texture(mist_tex, vec2((u + fr) * 0.5, v_uv.y)).a;
	vec3 lit = gta_amb_down + gta_light_col * max(gta_light_dir.y, 0.0) * 0.25;
	ALBEDO = vec3(dot(lit, vec3(0.2126, 0.7152, 0.0722)) * gta_fountain_steam.w);
	// soft where the sprite cuts the ground, the rim and the pillars
	float zs = texture(steam_depth, SCREEN_UV).r;
	vec4 sp = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, zs, 1.0);
	float soft = clamp((VERTEX.z - sp.z / sp.w) / 0.8, 0.0, 1.0);
	// (the game's fadeNearFar: no sprite within half a metre of the eye)
	float nearf = smoothstep(0.5, 2.0, -VERTEX.z);
	ALPHA = clamp(dens * a * v_seed.y * soft * nearf, 0.0, 1.0);
}
