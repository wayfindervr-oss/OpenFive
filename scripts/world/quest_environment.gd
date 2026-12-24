extends "res://scripts/world/gta_environment.gd"
## gta_environment (timecycle sky, sun, ambient, fog) with the Quest 3
## budget applied (FORMATS.md, "Quest budget simplifications"):
##   * one shadowed directional light: the 40 m near split plus a far split to
##     150 m (FAR_SHADOW_M; HD and LOD / SLOD1 casters; 250 m until perf round 72 on
##     High (10), user OK 2026-10-30), 2048 shadow atlas,
##     soft PCF quality 2 at blur 0.5 (no PCSS sun size);
##   * sky radiance 32 px, updated only when the sky changes;
##   * no SSAO / SSR / glow / volumetric fog (Environment defaults, kept off).
## The timecycle fog stays (it is a few ALU in the map shaders).
##
## Time of day and weather (roadmap step 2, FORMATS.md "Environment"): with
## a quest_weather.gd node attached (attach_weather), every frame change
## re-samples the full timecycle of the current / next weather and re-applies
## sky, sun or moon, ambient, fog, haze, clouds, exposure; plus the Quest map
## shaders' globals (night emissive, artificial ambient, wetness, snow cover,
## water) and lightning bursts.

var QUEST_SHADOW_DISTANCE := 40.0
## step 1 round 30: desktop high preset only, sun shadows to this distance in 4 cascades (0 = off; QC_TUNE key)
var HIGH_FAR_SHADOW_M := 0.0
## shadows round 1 (user request 10-24: shade under overpasses and between downtown towers switched on 40 m ahead):
## a far split. The near 40 m stays as it was (the first of Godot's two PSSM splits) and a second split reaches
## FAR_SHADOW_M (0 = off: the single 40 m map), blended into the near one (FAR_SHADOW_BLEND: no seam) and faded
## out over its last share (FAR_SHADOW_FADE_START). Presets with sun shadows only (normal and below have none).
## QC_TUNE keys.
## Perf round 72 on High (10), user OK 10-30: 150 m (was 250; CLAUDE.md's budget line). `--shadow-far=250`: before.
var FAR_SHADOW_M := 150.0
var FAR_SHADOW_BLEND := true
var FAR_SHADOW_FADE_START := 0.85
## the atlas with the far split (each split gets half of it: 2048 -> 2048 x 1024 each); 0 = the preset's own
var FAR_SHADOW_ATLAS := 0
## scenery lighting round 10-28: measurement hook for a third split (4 = Godot's 4 splits at 40 / MID / MID2 / FAR_SHADOW_M;
## 2 = the approved layout). QC_TUNE keys; not a shipped setting
var FAR_SHADOW_SPLITS := 2
var FAR_SHADOW_MID_M := 100.0
var FAR_SHADOW_MID2_M := 170.0
## the sun shadow biases while the far split is on (QC_TUNE keys; see apply_quest_budget)
var FAR_SHADOW_BIAS := 0.1
var FAR_SHADOW_NORMAL_BIAS := 1.5
## map round 32: the shadow blur while the far split is on. The near split is 2048 x 1024 there (half the single
## map's density on one axis), so blur 0.5 drew the near shadows twice as wide as the 40 m map did (the pier's
## ferris-wheel shadow, Vespucci's tables, Forum's dapple soft where the game's are crisp: critics r32). 0.25 is
## as crisp as a 4096 atlas (FAR_SHADOW_ATLAS 4096) at no cost; Legion plaza fine detail 1.74 -> 1.75 (no acne)
var FAR_SHADOW_BLUR := 0.25
## with the far split, the LOD cells' units up to this level cast too (0 = HD units only, as the pack bakes them)
var FAR_LOD_CAST_LEVEL := 2
## GPU round (low preset): LOD casters whose bounds are under this height (m) cast nothing (0 = all cast); -1 = the
## preset's (FAR_LOD_CAST_MIN_H_LOW on low, 0 elsewhere). QC_TUNE key. Flat LOD ground (roads, lots, low terrain pieces)
## casts only onto itself in the far split: at 18:00 it drew acne bands on the far roads; 1,716 of the 11,293 casters,
## 6-29 shadow draws fewer a frame (FORMATS "GPU round (low preset)")
var FAR_LOD_CAST_MIN_H := -1.0
const FAR_LOD_CAST_MIN_H_LOW := 8.0
## perf round 72 on High: map units whose shadow cannot fall in the view do not cast (scripts/world/shadow_cull.gd;
## with the far split). QC_TUNE keys: SHADOW_CULL (false: off), SHADOW_CULL_CONE_DEG, SHADOW_CULL_SLICES
var SHADOW_CULL := true
var SHADOW_CULL_CONE_DEG := 80.0
var SHADOW_CULL_SLICES := 6

func far_lod_cast_min_h() -> float:
	if FAR_LOD_CAST_MIN_H >= 0.0:
		return FAR_LOD_CAST_MIN_H
	# (11-03: every headset preset with the far split, not High only: Normal has sun shadows since 10-31 and its far
	# roads showed the acne bands again; "ultra" is the desktop fidelity preset)
	return FAR_LOD_CAST_MIN_H_LOW if str(Engine.get_meta("quality", "ultra")) != "ultra" else 0.0
const QUEST_SHADOW_ATLAS := 2048
## Godot's directional_shadow_fade_start (share of the range; its default 0.8
## faded the shadows out from 32 m: step 2 round 7 keeps them to 38 m) and
## pancake size (m)
var SHADOW_FADE_START := 0.95
var SHADOW_PANCAKE := 20.0
## sun shadow filtering (round 6b): RenderingServer.ShadowQuality (0 hard ..
## 5 ultra), the sun's angular diameter for PCSS (the real sun: 0.53 deg) and
## the shadow blur (PCSS off: acne, see apply_quest_budget). Step 2 round 7:
## quality 3 / blur 2 drew the pier's ferris-wheel shadow and the Vespucci
## table shadows as wide dithered smears where the game's are crisp; quality 2
## (fewer taps, cheaper on the headset) at blur 0.5 matches them
var SHADOW_FILTER_QUALITY := 2
var SUN_ANGULAR_DEG := 0.0
var SHADOW_BLUR_K := 0.5
const QUEST_SKY := preload("res://scripts/world/shaders/quest_sky.gdshader")
const EYE_DISCARD := preload("res://scripts/core/eye_buffer_discard.gd")
const TONEMAP_PASS := preload("res://scripts/core/tonemap_pass.gd")
const QuestClouds := preload("res://scripts/world/quest_clouds.gd")
## the cloud hats (null without gamedata/env/clouds) and their fitted terms
## (quest_clouds.gdshader k: brightness, diffuse share, alpha, piercing light)
var clouds: Node3D = null
var CLOUD_K := Vector4(1.0, 1.0, 1.0, 1.0)
## the hats' fade under a closed deck (1 = round 9: gone; 0 = drawn over the deck). Step 2 round 11: 0.75, a faint
## texture over the deck (the overcast reference's deck is a near-even 226 grey; at 0 every HEAVYclouds hat darkened it,
## overcast MAD on the hat mask 11.3 without a hat, 16.5-20.5 with one at full alpha)
## step 2 round 30: the day cloud hats' sunlit and base colours x these (rgb). Step 1 r30 critics: undersides blue-white,
## tops dark and blue (Sandy: our cloud base 202,204,211 / tops 228,227,228 against the game's warm 204,203,201 / 236,230,221)
var CLOUD_LIGHT_TINT: Array = [1.2, 1.0, 0.75]
var CLOUD_BASE_TINT: Array = [1.1, 0.97, 0.8]
## step 2 round 31: the tints in these weathers only (fitted on the clear 14:00 poses; on SMOG's hats they cost MAD 11.8 -> 12.6)
var CLOUD_TINT_WEATHERS: Array = ["CLEAR", "EXTRASUNNY", "CLOUDS"]
var CLOUD_DECK_FADE := 0.75
## the sky shader's flat deck under the hats (1 = round 4's flat fill)
var SKY_DECK_K := 1.0
## the hats' shading (quest_clouds.gdshader k2): shaded body share, N.L power, density power
## step 2 round 31: the base share outside CLOUD_TINT_WEATHERS (the round-30 value: smog MAD 12.5 at 0.25, 11.8 at 0.4)
var CLOUD_BASE_K_OTHER := 0.4
var CLOUD_BASE_K := 0.25   # step 2 round 30: 0.4 -> 0.25 with the cloud tints (step 1 r30: undersides too bright, 220-230 against 202-222)
var CLOUD_NDL_POW := 3.0
var CLOUD_DENSITY_POW := 2.0
## x CLOUD_K.x (brightness) and x CLOUD_K.y (the sun's diffuse share) (QC_TUNE-able floats)
var CLOUD_BRIGHT_K := 1.0
var CLOUD_DIFFUSE_K := 1.0
var _cloud_weather := ""
const TEX_DIR := "res://gamedata/env/tex/"

## GTA's sun and moon orbits (time.xml suninfo sun_roll / mooninfo moon_roll,
## CodeWalker's Renderer.UpdateGlobalLights): the sun runs half a circle from
## the east horizon at 06:00 to the west horizon at 20:00 (day phase
## pi x (0.5 + (h - 6) / 14)) in a plane tilted by sun_roll (122 deg) about the
## east axis, so it culminates at 13:00 in the south at 58 deg; the moon runs
## the night (phase pi x (h > 12 ? h - 7 : h + 17) / 9) tilted by -moon_roll.
## No date term (CodeWalker has none, and nothing in time.xml takes one).
## Checks against the references: 14:00 = bearing 203, elevation 56 (Round 1's
## shadow fit 205 / 55); 19:30 = 267 / 5 (the Round 2 sunset-glow fit 260 / 4);
## 12:00 = 157 / 56 (palm shadows towards the camera at Legion Square, as the
## round-2 critic saw; the round-3 "300 / 50" search result was wrong).
const SUN_FIT_HOUR := 14.0
const SUN_ROLL_DEFAULT := 122.0
const MOON_ROLL_DEFAULT := -122.0
var MOON_DIM := 0.3   # replaced by visualsettings misc.MoonDimMult once loaded
## GTA HDR emissive multiplier -> Godot emission (same scale as the lights)
var EMISSIVE_SCALE := 0.028 * PI
## the map shaders' emissive surfaces (pack v3 emissive code: lit windows, signs) x this on
## top of EMISSIVE_SCALE (step 2 round 9; particles keep EMISSIVE_SCALE, ptfx_manager). Fitted on
## the night rows' lit windows (share of pixels over 150 in the facade / skyline boxes: Legion
## 23:00 0.0213 at 1, 0.0072 at 0.25, the game 0.0065; p99.5 240 / 178 / 166; Vespucci 0.036 /
## 0.015 / 0.007). The windows in these frames are not night-flagged (a scale on the night-only
## code left the frames unchanged), so this scales every map emissive
## env round 24: the map emissives follow the scene's pre-exposure to this power (1 = fully exposure-adapted). Critic env r22 / r23:
## the WISDAHL neon and the pier's bulbs unlit at 06:00 / 19:30 where the game's glow (QC_TUNE key)
var EMISSIVE_EXPOSURE_POW := 1.0
var MAP_EMISSIVE_K := 0.16   # step 2 round 22: 0.2 -> 0.16 (critic env r21: night too bright; Legion 23:00 tower 44,38,38 against the game's 36,31,30). step 2 round 21: 0.25 -> 0.2 (critic env r20, Legion 23:00: windows 10-15 % over the game's; top 2 % of the far tower 187,181,158 against 169,159,138)
## step 2 round 15: the night-only emissive (lamp bulbs) switches on this many hours before visualsettings
## emissive.night.start (the Legion 19:30 reference shows the plaza's uplight bulbs lit while their lights, by their HD time flags, are off)
var EMISSIVE_NIGHT_LEAD := 0.0   # (1.0 = fully on at 19:30: tried, the Legion 19:30 frame did not change; the bulbs there are not night-only emissive)
## exposure: visualsettings Exposure.curve (EV = offset + scale * L^power, L
## an estimate of the scene's mean luminance from the timecycle lights),
## relative to its value at the 14:00 Clear calibration frame
var EXPOSURE_ANCHOR := 0.0
var ADAPT_GAMMA := 1.81
## round 3 refit on the 14 Legion poses (rms 0.49 EV): the game's adaptation
## follows the lit surfaces (light_dir x weather Sun x sun height + natural +
## artificial ambient), not the sky; the environment references sit 1.0 EV
## below the 14:00 anchor of Rounds 1-3 (that frame matched the older
## legion_square capture). Round 4 (time.xml key hours, GTA sun orbit, less
## fog): -0.25 EV, fitted on the 8 main poses and the 25 vehicle rows at 14:00
## (median luminance was 0.4 - 0.5 EV low; the vehicle critics' "too dark")
var EXPOSURE_SURF_WEIGHT := 1.0
var EXPOSURE_BIAS_EV := -0.05   # round 6: vehicle rows want +0.05, the env-session rows -0.25 (two capture sessions)
## round 6e: exposure per hour, relative to the 14:00 anchor (fitted on the
## recaptured verified-clock references, distant-shadow pixels and sky left out:
## 12:00 Clear / Foggy / Xmas -0.21 .. -0.32 EV, 06:00 -0.24, 23:00 / 03:00 /
## thunder -0.23 .. -0.29; the 14:00 main rows and 19:30 sit at 0). [hour, EV], linear between keys
## exposure round (10-25): 14:00 0 -> -0.12 with the URBAN region over the whole city (converter environment.py
## URBAN_AREAS): the city's 14:00 rows (Legion, Grove x3, Vinewood, Del Perro, Vespucci) sat +0.12 EV over the game
var EV_HOUR_KEYS := [[0.0, -0.25], [6.0, -0.25], [12.0, -0.25], [14.0, -0.12], [19.5, 0.0], [21.0, -0.25], [24.0, -0.25]]

## exposure round (10-25): + this in NOON_SUN_WEATHERS, [hour, EV], linear between keys, 0 outside
## (INFERRED, fitted: the CLEAR 12:00 rows, Legion / Grapeseed hillside x2 / pier water, sat 0.22-0.35 EV under the
## game while the other weathers' 12:00 rows, fitted with their own scene EVs, match)
var NOON_SUN_KEYS := [[10.0, 0.0], [12.0, 0.3], [14.0, 0.0]]
var NOON_SUN_WEATHERS := ["CLEAR", "EXTRASUNNY"]

func _ev_hour_fix(h: float) -> float:
	return _keys_at(EV_HOUR_KEYS, h, float(EV_HOUR_KEYS[-1][1]))

## [hour, value] keys, linear between them; `outside` before the first / after the last
static func _keys_at(keys: Array, h: float, outside: float) -> float:
	if keys.is_empty() or h < float(keys[0][0]):
		return outside
	for k in range(1, keys.size()):
		var a: Array = keys[k - 1]
		var b: Array = keys[k]
		if h <= float(b[0]):
			return lerpf(float(a[1]), float(b[1]), clampf((h - float(a[0])) / maxf(float(b[0]) - float(a[0]), 1e-3), 0.0, 1.0))
	return outside

var SKY_EXPOSURE_POWER := 0.15
## round 6b: + 0.12 once the sun is down (+0.9 EV on the night sky at x170
## pre-exposure): the open night skies (both piers, Vespucci 23:00) were
## 0.45 - 0.6 x the game's; the twilight skies keep their round 5 fit
var SKY_NIGHT_POWER := 0.12
var SKY_TWILIGHT_POWER := 0.3
## round 6e: extra night power for the open (non-urban) sky, and the urban city glow (fitted)
var SKY_NIGHT_OPEN_POWER := 0.1   # pier 23:00 zenith 31,43,64 (game) / 33,51,72 at 0.25; Vespucci's (inland, 25,25,29) went blue 29,43,62 at 0.21: the glow carries the rest
var _sky_open_mult := 1.0
## step 2 round 14: the city glow's share in a band over the horizon and the band's height (sin elevation)
## step 2 round 22 (quest_sky horizon_dark): at night, looking away from the city, the low sky x NIGHT_HORIZON_TINT (per channel)
## at NIGHT_HORIZON_K, fading out by sin elevation NIGHT_HORIZON_EXT; the far sea follows (_sky_at_horizon). Critic env r21, pier
## 23:00: a hard sea line under a bright purple band (ours 48,43,50 just over it; the game's sky darkens into a blue 8,21,32)
var NIGHT_HORIZON_K := 1.0
var NIGHT_HORIZON_TINT := Vector3(0.15, 0.4, 0.65)
var NIGHT_HORIZON_EXT := 0.2
var CITY_GLOW_BAND := 2.5
var CITY_GLOW_BAND_HEIGHT := 0.12
## step 2 round 16: the band lies towards the city (CITY_GLOW_CENTRE, GTA x / y: downtown Los Santos): beyond
## CITY_GLOW_NEAR..FAR m from it the band fades out on the side facing away (critic env r17, pier 23:00: a hard brown line
## over the sea horizon where the game's is a dark navy 11,21,32 against our 50-57)
var CITY_GLOW_CENTRE := Vector2(150.0, -900.0)
var CITY_GLOW_NEAR := 800.0
var CITY_GLOW_FAR := 1800.0
var CITY_GLOW_K := 0.45   # Legion 23:00 zenith 30,29,41 (game) / 20,23,32 at 0.15
## round 6b: the horizon band of the sky takes the timecycle's azimuth colour
## (quest_sky horizon_mix / horizon_extent; fitted on the 8 main poses' sky bands)
## step 2 round 30: the clear day sky dome x this (rgb; quest_sky day_tint). Step 1 r30 critics: the sky's top band green-cyan (G / B 0.89-0.94 over the 8 main poses against the game's 0.83-0.90; B 201-213 against 202-237)
var SKY_DAY_TINT: Array = [0.85, 0.93, 1.25]   # fitted: G / B 0.89-0.94 -> 0.85-0.90 (game 0.83-0.90), top band B 201-213 -> 208-221
var SKY_HORIZON_MIX := 0.4
var SKY_HORIZON_EXTENT := 0.25
## the sun's direct light on the map (x the timecycle's light_dir_mult; peds and
## vehicles keep their own fits): fitted with DIR_AMB_SCALE in step 2 round 7
var SUN_K := 1.0
## the map's sky ambient by day (see _on_frame); fitted with SUN_K and DIR_AMB_SCALE
var SKY_AMB_DAY_K := 1.0
## direct sun fades in over the first ~4 deg above the horizon (sd.y)
var HORIZON_FADE := 0.15   # round 5: 0.07 -> 0.15 (~9 deg; pier 19:30 deck lit 1.2 EV over the reference)
## step 2 round 11: the urban zones' low-sun cut (sin elevation where the direct light is gone / full)
var URBAN_SUN_LO := 0.09
var URBAN_SUN_HI := 0.2
var MOON_LIGHT_LIFT := 6.0
## the moon as a light (x MoonDimMult): only the GLOBAL keys have one at night
## (light_dir_mult 0.09; URBAN 0), so it lights the beaches and the piers alone
## step 2 round 16: the moon's light colour at this saturation (critic env r17, Vespucci 23:00: "a strong blue arcade light
## washing the pavement" was the moonlight, cut by the palms' and tables' shadows (it stayed with every map light off);
## pavement 63,71,79 against the game's warm 64,66,59)
var MOON_SATURATION := 0.3
var MOON_LIGHT_K := 0.3   # step 2 round 22: 0.4 -> 0.3 (critic env r21: Legion 23:00 facades front-lit). step 2 round 15: 0 -> 0.4 (critic env r16: the pier deck warm brown where the game's is moonlit blue-grey; Vespucci 23:00 SSIM 0.707 -> 0.722 at 0.5). round 6e: at 1.0 the Vespucci 23:00 grass away from the lamps was 2x the game's (61,80,52 vs 29,32,20); at 0 (35,39,21)
## starfield brightness: the references show sparse stars that our 32 px
## projected starfield lost to its mips (round 4, fitted by eye: x3)
var STARS_K := 3.0
## artificial exterior ambient (light_artificial_ext_*, orange) x this: with
## pack v3's real artificial AO the night facades glowed orange-pink where the
## 23:00 / 03:00 / Vespucci / pier references are dark grey with lit windows
var ART_AMB_SCALE := 0.07   # step 2 round 22: 0.1 -> 0.07 (see MAP_EMISSIVE_K). step 2 round 21: 0.15 -> 0.1 (critic env r20, Legion 23:00: far facades warmer and brighter than the game's; tower median 39,32,37 against 29,26,27). step 2 round 15: 0.3 -> 0.15 with NIGHT_AMB_K 0.9 (critic env r16: floodlit far facades; Legion 23:00 far facade 59 -> 49, game 43; night rows SSIM +0.01 to +0.03). round 6e: with the night sky-ambient cut working (NIGHT_AMB_K 0.6) the orange artificial ambient balances the blue sky: Legion 23:00 / 03:00 B/R 1.11 / 0.96 vs the game 1.10 / 0.98 (0.1 left it blue, 1.35)
## round 6c: 0.35 -> 1.0. The cut never reached the materials before 6c (it
## went through env.ambient_light_energy), so the night rows were fitted with
## none; applied for real at 0.35 the night medians fell to 0.5-0.65 x the game's
## (Legion 23:00 21 vs 33, 03:00 14 vs 29, run r6c_envI)
## step 2 round 16: the map's natural ambient (down and up terms) at night at this saturation (critic env r17: Legion's pillars
## and walls blue-violet at 23:00 / 03:00, b / r 1.9 against the game's 1.3; the uplit pillar bases 34,34,60 against 53,53,62)
var NIGHT_AMB_SAT := 0.4
## step 2 round 17: the night saturation of the sky (down) term alone (NIGHT_AMB_SAT stays on the up term)
var NIGHT_AMB_DOWN_SAT := 1.0
var NIGHT_AMB_K := 0.85   # step 2 round 22: 0.9 -> 0.85 (see MOON_LIGHT_K). step 2 round 15: 0.6 -> 0.9 (see ART_AMB_SCALE)
## saturation of the artificial exterior ambient colour (sodium orange): at 1 the Del Perro
## pier deck at 23:00 read orange-red (46,18,10) where the game's is grey (34,30,33) (round 6e)
var ART_SATURATION := 0.3
## step 2 round 17: the artificial (city) ambient outside the urban timecycle zones x this (critic env r18: the pier 23:00
## deck warm and bright, 34,30,28 against the game's moonlit 24,29,37, 33,28,25 with every map light off)
var ART_AMB_OPEN_K := 1.0
## step 2 round 17 (step 1 round 19 items): quest_blend's decals: the view-space pull towards the camera (m; round 15's 4 cm put
## Paleto's APARTMENT FOR RENT sign, closer than 4 cm to its wall, under the wall's plaster decal again; step 1 round 17's
## 5e-8 depth bias, ~5 mm at 74 m, showed it) and a calibration hook drawing every decal as a multiply (1; the pack flags the
## multiply decals themselves, PACK_REBUILD_QUEUE.md)
## step 1 round 26: the map's distance fades (build_quest_pack FADE_*, the map shaders' gta_fade): the band (m, visualsettings
## lod.fadedist.hd 20) and on (1) / off (0) (QC_TUNE keys; QC_FADES=0 also compiles the dither out, quest_world)
## step 1 round 28: foliage wind: heading (deg, Godot -z = north) and strength scale (QC_TUNE keys)
var WIND_HEADING_DEG := -1.0   # < 0: quest_weather's drifting heading
## foliage sway (gta_wind2): crown bend (m at full wind and weight), leaf flutter (m), LOD cards' share, grass bend (m)
var WIND_AMP := 0.35
var WIND_FLUTTER := 0.04
var WIND_LOD_K := 0.15
var WIND_GRASS_AMP := 0.12
var WIND_K := 1.0
var MAP_FADE_BAND := 20.0
var MAP_FADE_ON := 1.0
var DECAL_PULL_M := 0.005
## lead, after step 1 round 21: decals lying flat (ground: Vespucci's kerb over the grass) keep the 4 cm pull;
## 5 mm only on walls (Paleto's sign); blended on the decal's world normal in quest_blend
var DECAL_PULL_FLAT_M := 0.04
var DECAL_MUL_ALL := 0.0
## step 2 round 17: the day ambient's tint per channel (see _on_frame; 1 = the data's)
## scenery lighting round 10-28: 0.93 / 1.02 / 1.02 -> 1 / 1 / 1 (the data's colour). Measured on the game's near-grey pixels
## (Legion main + both basin close-ups): its concrete is neutral to blue (R - G +0..+1, B - G +4..+6 in the 20-100 levels),
## ours was green-shifted (R - G -1..-3, B - G -4..+1); with the round 17 tint off, AMB_DAY_SATURATION 1 and the 14:00 wall
## tint neutral: R - G -0.5..+1.5, B - G +1..+6
var AMB_DAY_TINT_R := 1.0
var AMB_DAY_TINT_G := 1.0
var AMB_DAY_TINT_B := 1.0
## step 2 round 21: the ambient's tint under the snow pass (red / blue; green 1)
var SNOW_PASS_TINT_R := 1.04
var SNOW_PASS_TINT_B := 0.95
## step 1 round 29: 14:00 1 / 1 / 1 -> 1.05 / 1.01 / 0.975 (critics r27 / r28, Legion: blue-purple concrete; shaded left wall box 0-120 x 120-540: game 51.3 / 52.0 / 58.3, r28 48.9 / 51.6 / 59.7)
## step 2 round 18: a tint per hour of the day on the ambient of vertical faces (gta_amb_wall_tint; floors keep the sky's colour) (see _amb_tint_at; [] = none). Critic env r19
## pairs 01 / 11 / 19: blue-violet shaded concrete at 06:00, 12:00 and 19:30 (box means, game / round 17: 12:00 wall
## 49,49,53 / 44,47,55, 06:00 30,35,44 / 31,37,52, 19:30 29,26,36 / 20,25,41) while 14:00 (the main pose) fits
## scenery lighting round 10-28: 14:00 1.05 / 1.01 / 0.975 -> 1 / 1 / 1 (see AMB_DAY_TINT_R)
var AMB_TINT_KEYS: Array = [[5.0, 1.0, 1.0, 1.0], [6.0, 0.97, 0.96, 0.83], [9.0, 1.05, 1.02, 0.95], [12.0, 1.17, 1.06, 0.96], [14.0, 1.0, 1.0, 1.0], [19.0, 1.0, 1.0, 1.0], [19.5, 1.15, 0.92, 0.8], [20.0, 1.0, 1.0, 1.0]]
## the sky ambient under a closed cloud deck by day (round 6c; fitted: 0.55
## matched OVERCAST but took rain / snow / blizzard 15-25 % under the game)
var COVER_AMB_K := 0.7
## the natural (sky) ambient factor applied this frame: lerp(1, NIGHT_AMB_K,
## sun below x (1 - cloud cover)), without the interior zero. Read by PedLight
## and the vehicle materials (their own timecycle ambient takes the same cut).
var natural_amb_scale := 1.0
## the share of the Mobile 3D buffer's 2.0 range the scene is lit into
## (round 6e; 1.0 = old behaviour). See _on_frame.
var HDR_HEADROOM := 0.5
## interiors: artificial interior ambient (light_artificial_int_*) x this
## (fitted on the two Franklin's hall references, 21:00)
var INTERIOR_AMB_SCALE := 12.0   # step 2 round 21: 16 -> 12 with quest_interiors LAMP_K 1 -> 40 and INTERIOR_PRE_EXPOSURE 3.4 -> 4.5 (critic env r20, Franklin's hall: an even olive fill, the ceiling lamp lighting nothing; the game's rooms are lit by their lamps with falloff). round 6e: streamed interiors (map shaders, raw artificial AO, room modifier): Franklin hall medians 57 / 69 vs the game 59 / 62; 1.3 was the prototype shader's
## inside an interior the game adapts to the room (its lamps), not to the
## street: a fixed pre-exposure there (fitted on the two Franklin's hall
## references at 21:00); quest_interiors.gd sets `inside`
var INTERIOR_PRE_EXPOSURE := 4.5   # step 2 round 21: 3.4 -> 4.5 (see INTERIOR_AMB_SCALE). round 4: 5.5 -> 3.4 (sky ambient x1.25 raised the interior fill; Franklin front / back 1.1 / 0.3 EV over)
## env round 34: INTERIOR_PRE_EXPOSURE (4.5) was fitted on Franklin's hall while its walls were the house's LOD model (dark,
## its shell v_57_franklin_int dropped; env rounds 30 / 33); with the shell back (an "@<id>:0^" unit, the LOD handed over
## to the MLO) the hall at 4.5 is 2x the game (mean 140 / 128 against 66 / 72): 1.0 fits both hall rows (QC_TUNE sweep 0.8-2.2,
## front / back MAD 16.6 / 20.5 on v14 -> 14-16 / 17-18). Used for interiors whose pack carries that shell unit.
var INTERIOR_PRE_EXPOSURE_SHELL := 1.0
## night lights round 2 (user 10-24 headset: the Sandy Shores 24/7 "washed out", near-white walls, shelves and floor): every
## streamed interior takes INTERIOR_PRE_EXPOSURE_SHELL, not only those with a limbo `:0^` unit. The 4.5 compensated v14's
## dark LOD walls in Franklin's hall alone (env round 34: the LOD hand-over and the shell fixed it there); an MLO with no
## limbo entity (v_shop_247: rooms 1 and 2 only) has its own walls and was lit 4.5x (2.2 EV) over. INFERRED for the shops
## (no shop reference in bar/): fitted on the hall only. QC_TUNE key STREAMED_ROOMS_SHELL (false: the old rule).
var STREAMED_ROOMS_SHELL := true
var inside := false
var _inside_shell := false
## step 2 round 22: inside interiors, the map shaders' output dither (gta_dither, linear units; quest_opaque) against the 3D
## buffer's quantisation rings on the dim walls, and the decals' share of the artificial ambient (gta_decal.w; they carry no
## artificial AO of their own). Critic env r21, Franklin's hall: concentric bands in the lamps' falloff; sunlit-looking
## dirt decals on the carpet
var INTERIOR_DITHER := 0.002
var DECAL_ART_INT := 0.3
## the room modifier applied this frame ({var: [value, value2]}), and whether
## the camera is in a streamed interior (pack interiors.json) rather than a glb prototype
var room_mod := {}
var room_mod_name := ""
var _inside_streamed := false
## Interior round 1 (10-25): the sun / moon inside a streamed interior. The game lights a room by the
## directional light through its cascade shadows (walls and roof occlude it), so a sealed room gets none:
## its references (dt1_05 car park 12:00 = 21:00, the kt1_04 road tunnel at noon) show no sunlight at all.
## Without a sun shadow map (normal and below) nothing occludes it, so inside a streamed interior the sun is
## off; with one, only in rooms whose timecycle modifier takes away all daylight (natural_ambient_multiplier
## 0: carpark, tunnel_white, shop247_none; INFERRED as the designers' "no daylight" mark), since the 40 m map
## leaves the far end of a long room unshadowed. QC_TUNE key INTERIOR_SUN_RULE (false: the old rule, sun kept).
var INTERIOR_SUN_RULE := true
var INTERIOR_ART_HEMI := true

## Interior round 1 (10-25): the game's exposure adapts to the room (eye adaptation: it meters the frame; visualsettings
## Adaptation.*). Fixed at 1.0 inside (fitted on Franklin's hall), the darker rooms read 2.5-4.4 EV under the game
## (the dt1_05 car park, the kt1_04 road tunnel: art. ambient 0.6x / 0.3x the hall's, lamps that barely reach their
## floors) and the 24/7 +0.5 EV over. No frame read-back on the headset: a CPU light meter of what we draw. INTERIOR_METER_N
## rays from the camera (a fan over the view, down to the floor) hit the room's collision; at each hit the light we
## draw there is summed: the artificial hemisphere (as gta_art_amb / _up) plus every real interior lamp (energy x
## Godot's window x 1 / d^attenuation x cone x N.L / pi). The pre-exposure is (INTERIOR_METER_REF / mean)^INTERIOR_ADAPT
## (EV per stop, fitted on the five interior references with Franklin's hall as the anchor), clamped to
## INTERIOR_ADAPT_EV_MAX and eased at INTERIOR_ADAPT_RATE EV/s (the game's Adaptation.max.step.size 3). INFERRED fit;
## QC_TUNE keys INTERIOR_ADAPT (0: off), INTERIOR_METER_REF.
var INTERIOR_ADAPT := 2.8
var INTERIOR_METER_REF := 0.338
var INTERIOR_ADAPT_EV_MAX := Vector2(0.0, 4.5)
var INTERIOR_ADAPT_RATE := 3.0
## environment round 10-26: the game adapts down in a room brighter than the hall too (the Sandy 24/7 front: meter 0.70,
## frame +0.62 EV over the game's with the lift-only rule). EV per meter stop above INTERIOR_METER_REF (0: lift only)
## and the most it takes away. QC_TUNE keys INTERIOR_ADAPT_DOWN, INTERIOR_ADAPT_DOWN_MAX
var INTERIOR_ADAPT_DOWN := 0.8   # fitted (10-26): 0.6 / 0.8 / 1.0 -> the 24/7 front +0.08 / ~-0.1 / -0.32 EV (MAE 24.9 / - / 20.4, was 39.0 / +0.62)
var INTERIOR_ADAPT_DOWN_MAX := 2.0
var INTERIOR_METER_N := 16
var _int_ev := 0.0
var _int_ev_set := false
var _int_meter_t := 0
var interior_meter := 0.0   # the last mean (diagnostics: quest_env_poses [room])
func _interior_adapt_ev(cam: Camera3D, fr: Dictionary) -> float:
	var now := Time.get_ticks_msec()
	var m := _interior_meter(cam, fr)
	if m <= 0.0:
		return _int_ev
	interior_meter = m
	var stops := log(INTERIOR_METER_REF / m) / log(2.0)
	var target := clampf(INTERIOR_ADAPT * stops, INTERIOR_ADAPT_EV_MAX.x, INTERIOR_ADAPT_EV_MAX.y)
	if stops < 0.0 and INTERIOR_ADAPT_DOWN > 0.0:
		target = maxf(INTERIOR_ADAPT_DOWN * stops, -INTERIOR_ADAPT_DOWN_MAX)
	if not _int_ev_set:
		_int_ev = target
		_int_ev_set = true
	else:
		var dt := clampf(float(now - _int_meter_t) / 1000.0, 0.0, 1.0)
		_int_ev = move_toward(_int_ev, target, INTERIOR_ADAPT_RATE * dt)
	_int_meter_t = now
	return _int_ev

## Release 0.1 (12-23): how strong the light meter takes a light's colour to be. Its luminance, as fitted on the
## references (warm to white rooms), but for a nearly pure colour its strongest channel: by luminance a red lamp counts
## 0.21, so the prologue's red emergency rooms (cashdepotemergency) read as dark, went to the exposure limit (11x) and
## the red clipped flat. INFERRED (no reference of a red room in bar/). QC_OLD_METER_COLOUR=1: luminance only.
const METER_SAT := Vector2(0.7, 1.0)
static var OLD_METER_COLOUR := OS.get_environment("QC_OLD_METER_COLOUR") == "1"
static func meter_level(c: Vector3) -> float:
	var l := c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722
	var hi := maxf(c.x, maxf(c.y, c.z))
	if OLD_METER_COLOUR or hi <= 0.0:
		return l
	var sat := 1.0 - minf(c.x, minf(c.y, c.z)) / hi
	return lerpf(l, hi, smoothstep(METER_SAT.x, METER_SAT.y, sat))

func _interior_meter(cam: Camera3D, fr: Dictionary) -> float:
	var w3 := cam.get_world_3d()
	if w3 == null:
		return 0.0
	var space := w3.direct_space_state
	var mult := _mod_value("artificial_int_ambient_multiplier", 1.0)
	var k := HDR_SCALE * AMB_SCALE * INTERIOR_AMB_SCALE * mult
	var lum := meter_level
	var dn: float = lum.call(Vector3(float(fr.get("light_artificial_int_down_col_r", 1.0)), float(fr.get("light_artificial_int_down_col_g", 1.0)),
		float(fr.get("light_artificial_int_down_col_b", 1.0)))) * float(fr.get("light_artificial_int_down_intensity", 0.0)) * k
	var up: float = lum.call(Vector3(float(fr.get("light_artificial_int_up_col_r", 1.0)), float(fr.get("light_artificial_int_up_col_g", 1.0)),
		float(fr.get("light_artificial_int_up_col_b", 1.0)))) * float(fr.get("light_artificial_int_up_intensity", 0.0)) * k
	var lights: Array = []
	var qi = get_parent().get("interiors") if get_parent() else null
	if qi and qi.has_method("real_lights"):
		lights = qi.real_lights()
	# interiors round 2: a baked interior's lights are in its units (quest_lights interior_bake_k x the bake's model)
	var bdl: Array = qi.baked_light_dicts() if qi and qi.has_method("baked_light_dicts") else []
	var ml = get_parent().get("lights") if get_parent() else null
	var bk: float = ml.interior_bake_k() if ml and ml.has_method("interior_bake_k") and not bdl.is_empty() else 0.0
	var now := Time.get_ticks_msec()
	if not bdl.is_empty() and now - _meter_t < METER_EVERY_MS and _meter_last > 0.0:
		return _meter_last   # (the baked lights' sum is ~150 lights x 16 rays: every METER_EVERY_MS)
	_meter_t = now
	var o := cam.global_position
	var sum := 0.0
	var n := 0
	for i in INTERIOR_METER_N:
		# all round the camera, not the view (a head turn must not pump the exposure): INTERIOR_METER_N / 2 headings
		# at 20 and 45 deg down
		var half := maxi(int(INTERIOR_METER_N / 2.0), 1)
		var yaw := TAU * float(i % half) / float(half)
		var pitch := deg_to_rad(-20.0 if i < half else -45.0)
		var dir := Vector3.FORWARD.rotated(Vector3.UP, yaw)
		dir = (dir * cos(pitch) + Vector3.UP * sin(pitch)).normalized()
		var q := PhysicsRayQueryParameters3D.create(o, o + dir * 60.0)
		q.hit_back_faces = true
		var hit := space.intersect_ray(q)
		if hit.is_empty():
			continue
		var p: Vector3 = hit["position"]
		var nr: Vector3 = (hit["normal"] as Vector3).normalized()
		if nr.dot(-dir) < 0.0:
			nr = -nr
		var e := lerpf(up, dn, clampf(0.5 + 0.5 * nr.y, 0.0, 1.0))
		for lt in lights:
			var l := lt as Light3D
			var lp := l.global_position
			var L := lp - p
			var d := L.length()
			var rng: float = (l as SpotLight3D).spot_range if l is SpotLight3D else (l as OmniLight3D).omni_range
			if d >= rng or d < 1e-3:
				continue
			var ld := L / d
			var ndl := nr.dot(ld)
			if ndl <= 0.0:
				continue
			var att: float = (l as SpotLight3D).spot_attenuation if l is SpotLight3D else (l as OmniLight3D).omni_attenuation
			var x := pow(d / rng, 4.0)
			var win := maxf(1.0 - x, 0.0)
			var a := win * win * pow(maxf(d, 1e-4), -att)
			if l is SpotLight3D:
				var c := (-l.global_transform.basis.z).dot(-ld)
				var ca := cos(deg_to_rad((l as SpotLight3D).spot_angle))
				if c <= ca:
					continue
			e += float(l.get_meta("base_energy", l.light_energy)) * lum.call(Vector3(l.light_color.r, l.light_color.g, l.light_color.b)) * a * ndl / PI
		if bk > 0.0:
			for bl in bdl:
				e += bk * baked_light_at(bl, p, nr)
		sum += e
		n += 1
	_meter_last = sum / float(n) if n > 0 else 0.0
	return _meter_last

const METER_EVERY_MS := 100
var _meter_t := 0
var _meter_last := 0.0

## The light (luminance) one baked interior light (interiors.json dict, Godot space) throws on a point with normal nr,
## by the converter's model (gta5/bakedlights.py light_sum: CodeWalker's (1 - x) / (1 + k x^2), the spot smoothstep,
## capsules from the nearest point of their segment x CAPSULE_K 0.3), without the bake's 8-bit rounding.
static func baked_light_at(l: Dictionary, p: Vector3, nr: Vector3) -> float:
	var lp := Vector3(l["pos"][0], l["pos"][1], l["pos"][2])
	var rng := maxf(float(l.get("falloff", 1.0)), 0.5)
	var typ := int(l.get("type", 1))
	var dv := Vector3(l["dir"][0], l["dir"][1], l["dir"][2]) if l.has("dir") else Vector3.DOWN
	var has_dir := dv.length() > 0.1
	var dn := dv.normalized() if has_dir else Vector3.DOWN
	var half := minf(float(l.get("extent", 0.0)) * 0.5, 9.0) if typ == 4 and has_dir else 0.0
	if (p - lp).length_squared() > (rng + half) * (rng + half):
		return 0.0
	var lc := lp
	if half > 0.0:
		lc = lp + dn * clampf((p - lp).dot(dn), -half, half)
	var L := lc - p
	var d := L.length()
	var x := d / rng
	if x >= 1.0 or d < 1e-4:
		return 0.0
	var ld := L / d
	var ndl := maxf(nr.dot(ld), 0.0)
	if ndl <= 0.0:
		return 0.0
	var k := float(l.get("falloff_exponent", 0.0))
	var att := clampf((1.0 - x) / (1.0 + k * x * x), 0.0, 1.0) if k > 0.01 else pow(maxf(1.0 - x * x, 0.0), 2.0)
	var cone := 1.0
	if typ == 2 and has_dir:
		var e0 := cos(deg_to_rad(clampf(float(l.get("cone_outer", 45.0)), 1.0, 89.0)))
		var e1 := maxf(cos(deg_to_rad(clampf(float(l.get("cone_inner", 0.0)), 0.5, 88.0))), e0 + 0.01)
		var t := clampf((-ld.dot(dn) - e0) / (e1 - e0), 0.0, 1.0)
		cone = t * t * (3.0 - 2.0 * t)
	var c: Array = l.get("colour", [1.0, 1.0, 1.0])
	var lumc := float(c[0]) * 0.2126 + float(c[1]) * 0.7152 + float(c[2]) * 0.0722
	return float(l["intensity"]) * (0.3 if typ == 4 else 1.0) * att * cone * ndl * lumc

## The timecycle modifier of the streamed interior room at p ("" when none).
func _room_modifier(p: Vector3) -> String:
	_inside_streamed = false
	_inside_shell = false
	var qw := get_parent()
	var st = qw.get("streamer") if qw else null
	if st == null or not st.has_method("interior_tracked"):
		return ""
	var e: Dictionary = st.interior_tracked(p)   # the room by its portals (streamer.gd)
	if e.is_empty():
		return ""
	_inside_streamed = true
	_inside_shell = st.has_method("has_inside_shell") and st.has_inside_shell(str(e.get("id", "")))
	var rooms: Array = e.get("rooms", [])
	var ri := int(e.get("room", -1))
	if ri < 0 or ri >= rooms.size():
		return ""
	var r: Dictionary = rooms[ri]
	for k in ["timecycle", "timecycle2"]:
		var n := str(r.get(k, "")).to_lower()
		if not n.is_empty() and not n.begins_with("0x") and timecycle.doc.get("tc_modifiers", {}).has(n):
			return n
	return ""

## A room-modifier variable that is not a frame variable (the ambient multipliers).
## step 2 round 31: the map's timecycle modifier boxes (converter/tcmod_boxes.py). The game's local looks (per area grade,
## haze, light pollution) come from these ymap boxes; the water_* ones are left out (their light_dir_col etc. are the
## underwater look: applied as is, water_salton's box over Sandy Shores put out the sun). QC_TUNE key TCMOD_BOXES
## step 2 round 32: the boxes' modifiers with each variable's second value as its weight (QC_TUNE key)
var TCMOD_VAR_WEIGHT := true
var TCMOD_BOXES := false   # off: the modifier values' second column is not understood (applied as round 6e's room modifiers, lightpolution (22-3 h) blew the night rows out: thunder MAD 13 -> 144, Legion 23:00 9 -> 14); by day +-0.1
var TCMOD_SKIP_PREFIX: Array = ["water_"]
var _tcmod := []   # [min Vector3 (GTA), max Vector3, range, share, h0, h1, name]
var _tcmod_loaded := false
func _tcmod_at(p: Vector3, h: float) -> Array:
	if not _tcmod_loaded:
		_tcmod_loaded = true
		var path := "res://gamedata/env/tcmod_boxes.json"
		if FileAccess.file_exists(path):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
			var mods: Dictionary = timecycle.doc.get("tc_modifiers", {}) if timecycle else {}
			if d is Dictionary:
				for b in d.get("boxes", []):
					var nm := str(b["name"])
					if not mods.has(nm) or TCMOD_SKIP_PREFIX.any(func(s): return nm.begins_with(s)):
						continue
					_tcmod.append([Vector3(b["min"][0], b["min"][1], b["min"][2]), Vector3(b["max"][0], b["max"][1], b["max"][2]),
						float(b["range"]), float(b["percentage"]) / 100.0, int(b["hours"][0]), int(b["hours"][1]), nm])
			print("[env] %d timecycle modifier boxes" % _tcmod.size())
	var g := Vector3(p.x, -p.z, p.y)
	var out := []
	var hi := int(floor(h)) % 24
	for b in _tcmod:
		var mn: Vector3 = b[0]
		var mx: Vector3 = b[1]
		var q := g.clamp(mn, mx)
		var dist := q.distance_to(g)
		var rng: float = b[2]
		if dist > rng and dist > 0.0:
			continue
		var h0: int = b[4]
		var h1: int = b[5]
		# (hours: start..end inclusive, wrapping midnight; 0 / 0 and 0 / 23 = all day)
		var on_h := h0 == h1 or (h0 == 0 and h1 >= 23) or (hi >= h0 and hi <= h1 if h0 <= h1 else (hi >= h0 or hi <= h1))
		if not on_h:
			continue
		var s: float = float(b[3]) * (1.0 - clampf(dist / maxf(rng, 1e-3), 0.0, 1.0))
		if s > 0.001:
			out.append([b[6], s])
	return out

func _mod_value(k: String, def: float) -> float:
	var v = room_mod.get(k)
	return float(v[0]) if v is Array and v.size() > 0 else def
## relief from the albedo on the Quest map shaders (no normal maps in the
## pack): height in m per unit of albedo luminance, faded out from
## BUMP_FADE_START to BUMP_FADE_END metres (fitted on the vehicle rows' road)
var BUMP_HEIGHT := 0.0   # off: no visible gain on the vehicle rows' road at 0.004 / 0.012 (r4h / r4i)
var BUMP_FADE_START := 8.0
var BUMP_FADE_END := 20.0
## UV derivative scale of the map albedo fetch (a mip bias; 1 = Godot's own
## choice): the game's frames are crisper than ours at the same resolution
## (critics: "soft, blurry asphalt"), together with 4x anisotropic filtering
var TEX_SHARP := 1.0
## cut-outs (leaves, fences): wrapped Lambert (0 = plain) and the share of the
## shadow they receive (quest_cutout.gdshader light()). Round 6b: 0.5 / 0.45
## -> 0.3 / 0.7: the canopies were lighter and yellower than the game's (leaf
## pixels of the vehicle rows: game 41,58,43, ours 56,69,39); the game's
## crowns are mostly lit by the bluish sky ambient (at 0 / 1 the hue matched,
## blue / green 0.75 vs 0.74, but 25 % too dark)
var FOLIAGE_WRAP := 0.15   # step 2 round 17: 0.3 -> 0.15 with FOLIAGE_TRANSMIT 0.5 -> 0 (step 1 critic r19, Legion 14:00: the palms behind the plaza pale with washed-out sunlit fronds; crowns 92,95,89 -> 81,86,85, game 82,89,92)
## step 2 round 23 (gta_tree, quest_cutout trees*): the crown occlusion's share (step 1 round 14's TREE_OCC_K 0.8), the fronds'
## natural ambient x TREE_AMB_K, their albedo's share of a yellow-green tint. Critic env r22 (rows 01 / 10 / 17 / 18): dark palm
## silhouettes where the game's fronds read lit yellow-green even under cloud (frond median, game / ours: clear 67 / 55, rain 98 / 71,
## snowlight 106 / 64; G - R +2.7 / -0.7)
var TREE_OCC_SHARE := 0.8
var TREE_AMB_K := 1.4
var TREE_TINT_K := 1.0
var FOLIAGE_SHADOW := 0.7
## share of tree-leaf cells that cast a sun shadow (quest_cutout, round 6c; fitted)
var FOLIAGE_CAST := 1.0
## light transmitted through backlit leaves (quest_cutout light(); round 6e, fitted)
## step 2 round 18: lamp light through cloth canopies from their back face (gta_cloth.x; quest_cutout light())
var CLOTH_LAMP_TRANSMIT := 0.0
var FOLIAGE_TRANSMIT := 0.0   # step 2 round 17: 0.5 -> 0 (see FOLIAGE_WRAP)
## detail normal test (desktop side path until pack v8): QC_DETAIL_TEST=1 puts
## the road's own values (IM_Road_001: ENV_NOISE_CONCRETE, detailSettings
## 1.35 / 0 / 7.5 / 8) on every upward face within DETAIL_DIST m
var DETAIL_DIST := 25.0
## pack v8 detail maps: slope scale and fade (m) of the per-material detail
## normal (quest_opaque gta_detail_v8); fitted on the vehicle rows' road sharpness
var DETAIL_V8_K := 3.0
var DETAIL_V8_FADE_START := 15.0
var DETAIL_V8_FADE_END := 25.0
## cap of the detail's light modulation (quest_opaque: (N - grad h).L / N.L)
var DETAIL_V8_COMP := 3.0
## the detail modulation's darkening and brightening scales (round 6e, fitted on the road grain)
var DETAIL_V8_DARK := 0.7
var DETAIL_V8_BRIGHT := 1.5
## wet ground (gta_wet_look): the wet film's roughness and specular, the
## puddles' roughness, the film's albedo darkening (round 5 values; refitted 6b)
var WET_FILM_ROUGH := 0.25
## step 2 round 9: 0.15 -> 0.04. The wet film's specular took the bright fog / overcast sky
## back onto the ground: at wetness 1 the foggy row's floor was 124 (dry 138) against the game's
## 85. With 0.04 and WET_DESAT 0.8 it is 109 and grey; the four rows after the rain (overcast,
## foggy, smog, xmas) MAD 24.5 / 18.4 / 36.8 / 20.7 -> 19.4 / 17.5 / 34.8 / 16.6, SSIM -0.007.
## Darker (WET_DARKEN 0.75-0.8) matched the floor's mean but lost SSIM (-0.02 to -0.06), and the
## drying mottle (WET_MOTTLE 1, our puddle_layout noise) is not the game's pattern (SSIM -0.07 to -0.13)
var WET_FILM_SPEC := 0.04
var WET_PUDDLE_ROUGH := 0.06
var WET_DARKEN := 0.6
## puddle coverage: visualsettings puddles.depth x this (round 6c: the Legion
## 12:00 rain reference shows dark wet tiles with a faint sheen and no large
## mirror pools; ours had pools over a third of the plaza)
var PUDDLE_DEPTH_K := 0.5
## sea (quest_water gta_water_tune; step 2 round 9): sky reflection x (by day; WATER_REFLECT_LOW_K
## with the sun below ~6 deg), glint exponent x, body x, swell. Fitted on the three pier_water rows:
## reflection x2 took 23:00 SSIM 0.657 -> 0.688 and 19:30 MAD 46.6 -> 45.0 but noon 23.6 -> 25.0
## (the game's noon sea is body colour), so it applies with the sun low only; the glint exponent x4
## shrinks the 19:30 sun streak (MAD 45.0 -> 43.2). A long swell layer and a brighter body made
## noon worse (SSIM 0.674 -> 0.608): off
var WATER_REFLECT_K := 1.0
var WATER_REFLECT_LOW_K := 2.0
var WATER_GLINT_K := 4.0
## step 2 round 13: the sea's sky term at night, and the sun's sky glow in the reflection (gta_sun_glow)
var WATER_REFLECT_NIGHT_K := 3.0   # step 2 round 16: 1 -> 3 (critic env r17: the pier 23:00 sea pitch black; game / before / after just under the horizon 15,19,27 / 10,11,11 / 19,20,25, mid sea 22,25,32 / 6,13,17 / 16,21,27)
## step 2 round 13: the sea's body colour at night (the waterfog map lit by the night ambient drew a teal sea)
var WATER_BODY_NIGHT_K := 0.3   # step 2 round 14: 0.6 -> 0.3 (critic env r15: the pier 23:00 sea still glowed teal)
## step 2 round 15: sun sparkle on the sea (quest_water gta_water_sparkle): share, noise scale (1/m), threshold,
## reach (m)
var WATER_SPARKLE_K := 2.0
var WATER_SPARKLE_SCALE := 0.05
var WATER_SPARKLE_THRESHOLD := 0.85
var WATER_SPARKLE_REACH := 250.0
## step 2 round 21: the far sea runs into the sky's horizon colour (quest_water gta_sea_horizon): share, colour scale and the
## distance band (m). Critic env r20, pier 19:30 / 23:00: a hard horizon line over a far sea darker than the near one
var SEA_HORIZON_K := 0.9
## step 2 round 23: by day (sun above sin 0.3) the far sea's share of the sky colour is SEA_HORIZON_DAY_K (critic env r22, pier 12:00:
## a bright band at the sea horizon, the sea under it 216 / 181 against the game's darker 172 / 149; 201 / 161 at 0.4)
var SEA_HORIZON_DAY_K := 0.4
var SEA_HORIZON_COL_K := 1.0
var SEA_HORIZON_NEAR := 400.0
var SEA_HORIZON_FAR := 4000.0
var WATER_SUN_GLOW_K := 1.0
var WATER_SUN_GLOW_POW := 2.0
## step 2 round 10, on the recaptured pier_water rows: x2.2 (the island's waterfog colour map is the body; the
## near sea band 100 -> 111-114 against the game's 115, mean SSIM 0.587 -> 0.591, MAD 29.7 -> 29.4; x1.6 0.590 / 29.5,
## x3.0 0.592 / 29.6; a weaker reflection (x0.7) took the band darker: 96-100)
var WATER_BODY_K := 2.2
var WATER_SWELL := 0.0
## step 2 round 11: the water's and the wet film's sky colour under a closed deck takes the deck's (1 = full)
var REFL_DECK_K := 1.0
## step 2 round 9: the wet film greys the surface (x this desaturation at full wetness) and,
## once it has stopped raining, dries in patches: the wetness per texel goes from
## 0.75 + 0.5 n to WET_MOTTLE_BASE + WET_MOTTLE_GAIN n (n the puddle_layout noise) by WET_MOTTLE x (1 - rain)
## step 2 round 11: 0.8 -> 0.5. 0.8 was fitted on the old references, whose overcast / foggy / smog rows came
## after the rain (wet); in the recaptured capture order they are dry, and the rain / xmas rows keep their
## colour (rain row: SSIM 0.651 -> 0.661, MAD 15.8 -> 13.6 with the wall terms below)
var WET_DESAT := 0.15   # step 2 round 21: 0.5 -> 0.15 (critic env r20: cold desaturated rain / light-snow rows; lower-frame chroma rain 5.8 / snowlight 8.3 against the game's 9.4 / 17.8)
var WET_MOTTLE := 0.0
var WET_MOTTLE_BASE := 0.2
var WET_MOTTLE_GAIN := 1.6
## step 2 round 11 (fitted on the recaptured rain / xmas rows, see FORMATS.md "Environment round 11"): walls and
## tilted faces take this share of the wet darkening and of the desaturation (the game's wet walls keep their
## colour: Legion's yellow wall in rain 123,113,80 against our 92,90,85 at full desaturation); the puddles' edge
## widened by PUDDLE_EDGE_K x puddles.range and their mirror x PUDDLE_MIRROR_K (soft darkening, not a mirror decal)
var WET_WALL_DARK := 0.6
var WET_WALL_DESAT := 0.5
var PUDDLE_EDGE_K := 3.0
var PUDDLE_MIRROR_K := 0.3
## the snow pass (step 2 round 11): melt patches on dark materials, the grout grid's darkening, the snow on
## foliage cut-outs. Melt 0.8 and foliage 0.3 were tried against the critic's notes on the 17:07 frames; the
## unsharpened 21:19 recapture shows white-topped palms and no melt patches (snow-pass SSIM 0.808 / 0.742 / 0.673
## -> 0.780 / 0.701 / 0.649 with them), so both stay at the old look
var SNOW_MELT_K := 0.3
var SNOW_GROUT_K := 0.55   # step 2 round 22: 0.8 -> 0.55 (snow-pass floors at 10-20 m: the grout grid 2x the game's fine detail, 3.6 against 1.6)
## step 2 round 13: foliage 0.85 -> 0.3 (critic env r14: our palms solid white where the game's keep green / brown
## under white tops; snow-pass rows SSIM +0.002 to +0.008, MAD -0.6 to -1.0)
## step 2 round 22 (gta_snow_foliage): the foliage snow from / to the seen face's n.y, and on trees* from / to the crown
## occlusion (vertex green: 0.12 on the dead-frond skirt, 0.44-0.57 on the fronds). Critic env r21: creamy yellow palms
var SNOW_FOLIAGE_NY_LO := -0.3
var SNOW_FOLIAGE_NY_HI := 0.3
var SNOW_FOLIAGE_OCC_LO := 0.2
var SNOW_FOLIAGE_OCC_HI := 0.42
var SNOW_FOLIAGE_K := 0.9   # step 2 round 22: 0.6 -> 0.9 with the face / skirt cuts. step 2 round 15: 0.3 -> 0.6 with the snow after the crown occlusion (critic env r16: palms lightly frosted grey, the game's laden white)
## step 2 round 12: the wet film's per-texel noise (the puddle mask at 1.1 m) x this on the ground (gta_snow_look.w).
## At 1 (rounds 5-11) the wet and snowing plaza wore a grey-pink camouflage of 0.3-1 m blotches (critic env r13);
## the game's wet tiles are even, with the tile texture's own speckle showing. 0 = an even film
var WET_NOISE := 0.0
## step 2 round 12: ground mist (gta_mist, every gta_fog copy but the cut-out's): an exponential layer of
## MIST_HEIGHT m scale height over the ground under the camera, extinction MIST_K x the weather's SnowMist (SNOWLIGHT
## 0.2, SNOW / BLIZZARD 0.1) per metre, in the fog's own colour. Below the base (the fountain basin) it is densest. The game draws it as its SYSTEM_TYPE_MIST / _GROUND GPU particles
## (VFX_SNOW_HEAVY_*, BLIZZARD_*: big soft sheets whose count is not in the data, round 10); a layer of the
## same height and density is the Quest-budget stand-in (no particles, no depth reads)
var MIST_K := 0.04
var MIST_HEIGHT := 0.5
## step 2 round 18: the ground layer's share per weather (gta_mist.x; the fountain steam and basin keep the full SnowMist in
## gta_mist.w). The snowlight reference (SnowMist 0.2, the densest) shows no grey layer at the wall and pillar bases, only the
## basin's steam (critic env r19 pair 04: the gradient rising from the bases read as an artefact); the blizzard's does show it
var MIST_LAYER_WEATHER_K := {"SNOWLIGHT": 0.0}
## step 2 round 12: the procedural cloud layer's texture on the closed deck (quest_sky deck_tex_k)
var SKY_DECK_TEX_K := 0.5
## step 2 round 21 (quest_sky deck_tint / deck_sun): the closed deck's colour per weather, and its warm break towards the low
## sun (the sun colour's chroma at this share, a power on the horizontal angle to the sun). Critic env r20: flat structureless
## grey decks; the snow 18:00 reference's sky warms to the right (R - B +7 -> +19, ours -4), the thunder 23:00 deck is warm
## brown (41-49, R - B +12..+17) where ours was blue (61, -22)
var SKY_DECK_TINT := {"SNOW": [1.08, 1.0, 0.9], "BLIZZARD": [1.02, 1.0, 0.97], "THUNDER": [1.35, 1.0, 0.6]}
var SKY_DECK_SUN_K := 0.35
var SKY_DECK_SUN_POW := 2.0
## step 2 round 12: the low sun's cut (URBAN_SUN_LO / HI) outside the urban zones too (1 = everywhere)
var LOW_SUN_GLOBAL := 1.0
## step 2 round 16: outside the urban zones the low sun keeps this share, without cast shadows (critic env r17, pier 19:30:
## the sunset grade missing on lit surfaces, the stairs facade cool 39,39,48 against the game's warm 58,39,41; round 12's
## cut was for the deck's long hard shadows, which the shadow fade still removes)
var LOW_SUN_OPEN_K := 0.05   # step 2 round 21: 0.07 -> 0.05 (critic env r20, pier 19:30: the deck too bright and evenly lit; right deck 80,52,50 against 64,42,43). (0.15: stairs 83,62,61, 0.6: 132,97,85, 0: 39,39,48)
## step 2 round 12: the evening's low sun (see _on_frame): the scene's exposure down, the sky's up (EV)
var DUSK_EV := 1.2
var DUSK_SKY_EV := 1.0
var DAWN_SKY_EV := 1.5
var DUSK_FOG_EV := 0.0
## step 2 round 13: the fog's sun-side power at dusk (0 = the data's fog_sun_lighting_calc_pow)
var DUSK_FOG_SUN_POW := 8.0   # step 2 round 22: 2 -> 8, the data's (critic env r21: Legion 19:30 facades pink-lit where the game's are navy; the sun side of the fog widened over them)
## step 2 round 13: fog extinction x (1 + RAIN_FOG_K x rain): the rain row's far facades were crisp and front-lit
## where the game's are washed into the grey
var RAIN_FOG_K := 5.0   # step 2 round 22: 10 -> 5 (critic env r21: the rain row's far blocks flat grey cards; tall block detail 3.8 -> 5.0 against the game's 6.8)
## step 2 round 13: fog extinction x (1 + DUSK_FOG_K) while the evening sun is low (the pier 19:30 reference's horizon is
## lost in an orange haze; ours was crisp)
var DUSK_FOG_K := 0.5   # step 2 round 22: 1 -> 0.5 (Legion 19:30 far facades 38,39,45 against the game's 31,37,54). (step 2 round 16: 2.5 tried: the Legion 19:30 far facades lighter, 44,47,55 against the game's navy 30,35,53)
## step 2 round 16: at dusk the light from below (the ground's warm bounce) x DUSK_AMB_UP_K (critic env r17: Legion 19:30's
## far facades front-lit brick, 38,41,49 sd 12.7, where the game's are backlit navy silhouettes, 30,35,53 sd 5.8)
var DUSK_AMB_UP_K := 0.35
## step 2 round 18: the sky's own haze towards the horizon, per weather (the sky shader's haze_height, m; gta_environment
## SKY_HAZE_HEIGHT elsewhere). Critic env r19 pier rows: a hard sea horizon where the game's sky fades into a hazy band
## (pier 12:00 15 px soft ramp; 19:30 the band under the bright sky darker, 186,148,143 against our 253,222,196). Round 16
## tried 100 m everywhere and lost the rain row (MAD +3.4): here per weather
var SKY_HAZE_WEATHER := {"CLEAR": 70.0}   # step 2 round 22: 40 -> 70 (critic env r21, pier 23:00: a bright band over a hard sea line; the game's night sky darkens into the horizon)
## step 2 round 18: the sky dome's EV per weather (dome only, not the fog on the sky's scale). Critic env r19: flat dull skies
## under the deck; the references' deck is near white (box over the plaza between the towers, game / round 17: rain
## 245,246,248 / 214,214,215, snowlight 254 / 237, snow 18:00 146,138,134 / 115,117,120; overcast 240 / 233)
## step 2 round 21: RAIN 0.45 -> 0.6 (sky 226 against the game's blown 249), THUNDER -0.3 (60 against 44)
var SKY_WEATHER_EV := {"RAIN": 0.6, "SNOWLIGHT": 0.4, "OVERCAST": 0.1, "THUNDER": -0.3, "SNOW": 0.15}
## step 2 round 21: the scene's EV per weather (pre-exposure; the dome follows only by SKY_EXPOSURE_POWER). Snowlight: the
## scene 0.2 EV under the game's (0.5 with the round 21 wet look; walls 28 against 52)
## step 2 round 22: the scene's EV under the snow pass per weather (x the snow cover). Critic env r21: the snow / blizzard snow-pass
## floors a blue-grey sheet (204,203,203 / 214,211,208 against the game's near-white 229,227,223 / 224,222,218; walls, cube tops and
## the yellow wall 0.2-0.3 EV under the game's too); the xmas snow pass matched (193 against 190)
var SNOWPASS_WEATHER_EV := {"SNOW": 0.3, "BLIZZARD": 0.2}
var SCENE_WEATHER_EV := {"SNOWLIGHT": 0.75, "THUNDER": 0.5}   # (thunder: the wet night plaza 0.65 EV under the game's with the round 21 wet look)
## step 2 round 18: the haze's extinction at night outside the urban zones x this (critic env r19: Vespucci / pier 23:00 distant
## pier, city and hills too bright and clear; Vespucci far pier 37,34,23 in the game against our 59,57,57)
var NIGHT_HAZE_OPEN_K := 3.0
## step 2 round 16: fog extinction x (1 + k) per weather type (critic env r17: the smog row's far hotel clearer than the
## game's; xmas: the game's background is washed blue, palms box sd 38 against our 56)
var WEATHER_FOG_K := {"SMOG": 0.6, "XMAS": 0.6}
var _dusk := 0.0
## step 2 round 13: the cloud hats' alpha at night x this (the pier 23:00 Cirrus hat drew a dappled mackerel
## sky where the game's is soft haze or clear)
var CLOUD_NIGHT_K := 1.5   # step 2 round 16: 0.3 -> 0.12 (critic env r17, pier 23:00: a tiled pattern of dark cloud blobs near the moon; the game's night clouds are faint lilac wisps)
## step 2 round 14: the cloud hats' alpha at dusk x this
var CLOUD_DUSK_K := 1.0
## step 2 round 17: the city glow's share on the night cloud hats (quest_clouds glow)
var CLOUD_GLOW_K := 2.0
## step 2 round 17: the hats' brightness at dusk x this (the 19:30 references: grey cloud masses darker than the sky)
var CLOUD_DUSK_BRIGHT := 0.7
## step 2 round 17: the night zenith colour's share on the night cloud hats (quest_clouds glow)
var CLOUD_SKY_GLOW_K := 1.5
## step 2 round 21: the hats fade out below this sin elevation (quest_clouds k2.w; 0 = off). Critic env r20, pier 19:30 /
## 23:00: a streaky lit hat band over the sea horizon; the references show haze and no cloud within a few degrees of it
var CLOUD_HORIZON_FADE := 0.1
## step 2 round 13: the ground mist's base this far below the ground under the camera (m): the mist gathers
## in the fountain basin instead of a band over the whole plaza
var MIST_SINK := 0.0
## step 2 round 13: no cut of the warm ground ambient (DECK_AMB_UP_K) while it snows (SNOW 18:00 walls lavender)
var DECK_UP_SNOW_EXEMPT := 0.6
## step 2 round 13: patchy wet sheen (gta_wet_look4: share of the film's gloss broken into patches, patch scale 1/m)
var WET_SHEEN_PATCH := 0.0
var WET_SHEEN_SCALE := 0.12
## step 2 round 13: the snow pass's even share on tilted faces (gta_wet_look4.z)
var SNOW_TILT_K := 0.32   # step 2 round 21: 0.38 -> 0.32 (critic env r20: the snow-cover cube tops near-white pink). step 2 round 18: 0.5 -> 0.38 as a screen blend (lead check, snow / blizzard snow pass: red cubes with pale tops 177,153,146; ours near-white 175,163,155; screen 0.25: 159,134,127, 0.5: 176,165,157). step 2 round 15: 0.35 -> 0.5, from 0 elevation (SNOW_TILT_LO): the cubes' hard two-tone line (critic env r16; right cube face 150,116,109 -> 161,135,135, game 170,142,137)
## step 2 round 15: the tilted share's low edge (sin of the face's elevation where it starts; gta_wet_look4.w)
var SNOW_TILT_LO := 0.0
## step 2 round 14: the wet ground's sky sheen in patches and its bright specks (gta_wet_look5)
var WET_SKY_K := 0.04   # step 2 round 21: 0.15 -> 0.04 (critic env r20: a grey veil over the wet plaza; rain floor 0.28 EV over the game's, 0.05 after)
## step 2 round 15: WET_SKY_SCALE 0.35 -> 0 (an even sheen: the patches tiled into a cellular camouflage, critic env r16)
var WET_SKY_SCALE := 0.0
## step 2 round 16: 0.2 / 6 per m -> 0.5 / 2.5 per m (the shaders' fine layer gated by a coarse one; critic env r17: wet tiles "nearly dry";
## at 1.0 / 1.5 the mottling read as bright confetti blobs)
var WET_SPECK_K := 0.12   # step 2 round 22: 0 -> 0.12 (critic env r21: the rain tiles dry and matte; the references' pale specks on the wet red strip). step 2 round 21: 0.3 -> 0 (critic env r20: a repeating blotch speckle on the wet plaza; the references show the tiles' own texture, darkened). step 2 round 18: 0.9 -> 0.3 with the hashed noise (critic env r19: the mottling read as a tiled decal)
var WET_SPECK_SCALE := 1.5
## step 2 round 18: the mottling is hashed value noise (gta_wet_look6): the clumps' and the grain's smoothstep thresholds
var WET_SPECK_CLUMP_LO := 0.3
var WET_SPECK_CLUMP_HI := 0.7
var WET_SPECK_GRAIN_LO := 0.35
var WET_SPECK_GRAIN_HI := 0.75
## step 2 round 14: the fountain basin (gta_fountain): the scene's reflection share (high preset), the ripples' distortion
## of it, the steam over the basin in cold weather (x the ground mist) and its opacity
var FOUNTAIN_SSR_K := 1.0
var FOUNTAIN_RIPPLE_K := 1.0
var FOUNTAIN_MIST_K := 0.0   # step 2 round 22: 0.3 -> 0 (critic env r21: a flat pale grey-blue disc; the game's misty basin is dark wet water under the mist sprites)
var FOUNTAIN_MIST_ALPHA := 0.0   # step 2 round 22: 0.3 -> 0 (see FOUNTAIN_MIST_K)
## step 2 round 15: rain on the basin (gta_fountain2): the reflection's cut at full rain, the drop ripples' gain, the
## splash specks' share and scale (1/m)
var FOUNTAIN_RAIN_REFL_CUT := 0.7
var FOUNTAIN_RAIN_RIPPLE := 0.8
var FOUNTAIN_SPLASH_K := 1.5
var FOUNTAIN_SPLASH_SCALE := 3.0
## step 2 round 15: the steam layers over the basin in cold weather (quest_water_props, quest_fountain_steam.gdshader;
## gta_fountain_steam): opacity per unit of the ground mist's density (gta_mist.x), noise scale (1/m), drift (m/s), light
var FOUNTAIN_STEAM_K := 200.0   # step 2 round 16: 200 -> 350 and light 0.5 -> 0.85 (the game's steam 125-139 over the basin; ours 105-118)
var FOUNTAIN_STEAM_SCALE := 0.08
var FOUNTAIN_STEAM_SPEED := 0.25
var FOUNTAIN_STEAM_LIGHT := 0.38   # step 2 round 23: 0.45 -> 0.38 (critic env r22, snowlight: a cold-white mist slab)
## step 2 round 16 (gta_fountain3): in snow-mist weather the basin's mirror is cut by FOUNTAIN_MIST_REFL_CUT at full
## SnowMist (gta_mist.x = MIST_K x SnowMist, full at FOUNTAIN_MIST_FULL); in rain the water's body x FOUNTAIN_RAIN_BODY
## (critic env r17: the snow rows' basin a flat glossy pale disc where the game shows its pebble bed under steam; the rain
## basin 90 against the game's dark 58)
var FOUNTAIN_MIST_REFL_CUT := 0.5   # step 2 round 22: 0.9 -> 0.5 (the cold basin keeps part of its mirror: the references' rippled grey water)
var FOUNTAIN_MIST_FULL := 0.004
## step 2 round 21 (gta_fountain3.w): at night the basin's sky reflection x (1 - this) and its body x (1 - this / 2) (critic env
## r20, Legion 23:00: the basin bright blue where the game's is dark water with the uplights' glints)
var FOUNTAIN_NIGHT_SKY_CUT := 0.85
var FOUNTAIN_RAIN_BODY := 0.5
## environment round 10-27 (gta_fountain4): by day the basin's sky reflection at this share (step 1 r25-r30 cut the sky and
## the scene alike to 0.25; the scene keeps that cut, quest_water_fountain FOUNTAIN_DAY_REFL), added on top of the bed
## instead of blended at the water's opacity (step 1 r32, all four critics: the basin read dry, no sky blue). Tested and not
## kept: cutting the scene reflection inside the map's reducewaterref boxes (water_reflection_far_clip 0 over Legion): the
## Legion reference mirrors the pillars, so that modifier does not reach the fountain (FORMATS "Environment round 10-27")
var FOUNTAIN_DAY_SKY := 0.16   # FITTED (Legion 14:00 basin 53,55,52 -> 58,61,58 at 0.16; 113,120,123 at 1, 50,53,50 at 0.08; game 57,59,66)
## the scene's (screen-space, high preset) reflection share by day (gta_fountain4.z; was the shader's FOUNTAIN_DAY_REFL 0.25)
var FOUNTAIN_DAY_SCENE := 0.25
## step 2 round 12: the ambient from below under a closed deck by day (see _on_frame)
var DECK_AMB_UP_K := 0.3
## step 2 round 14: the map shaders' own natural ambient (quest_opaque / blend / terrain / cutout gta_ambient;
## gta_amb_shape): the down / up blend's slope on the normal's height, the specular share, an offset on the blend,
## a power on the blend in the open (AMB_POW) and under a closed deck by day (AMB_DECK_POW)
var AMB_SLOPE := 0.5
var AMB_SPEC_K := 0.75   # step 2 round 15: 1 -> 0.75 (step 1 round 17: Paleto's dumpster washed out by the hemisphere's specular on the pack's constant spec 0.58; box 27 game, 33 at 1, 29 at 0.75, 10 at 0; main poses SSIM 0.653 either way)
var AMB_T_OFFSET := 0.0
var AMB_POW := 1.0
var AMB_DECK_POW := 3.0
## step 2 round 14: the directional ambient as a flat term in the map shaders' ambient (0 = off)
var DIR_AMB_FLAT_K := 0.0
## step 2 round 15: the same in the urban timecycle zones under an open sky (Legion 12:00 shaded walls 33,36,46 against the game's 46,46,51; 41,42,51 at 1, 48,48,55 at 2; the closed-deck rows keep their fits)
var DIR_AMB_FLAT_URBAN_K := 1.5
## (by day only: faded in between these sin elevations of the sun; dawn / dusk keep their own fits)
var DIR_AMB_FLAT_LO := 0.2
var DIR_AMB_FLAT_HI := 0.5
## step 2 round 14: the blend's power at night (the sky term on upward faces: the facades go dark)
var AMB_NIGHT_POW := 1.0
## step 2 round 14: by day the map's sky term at this saturation (AMB_SATURATION stays for the sky shader / night) and x AMB_DAY_DOWN_K
var AMB_DAY_SATURATION := 1.0   # scenery lighting round 10-28: 0.8 -> 1 (the data's sky colour; see AMB_DAY_TINT_R)
var AMB_SNOW_UP_K := 0.5
var AMB_SNOW_SATURATION_K := 0.0
## step 2 round 15: the ground's light from below under the snow pass (white ground): its saturation and scale
var SNOW_PASS_UP_SAT := 1.0
var SNOW_PASS_UP_K := 1.0
## environment round 10-27: AMB_DAY_DOWN_K 0.7 -> 0.45, round 30's Sandy Shores fit. Its trade-off (Forum / Del Perro /
## Vinewood rose with it) is gone since the exposure round (10-25) made them URBAN: GLOBAL by day is now Sandy, Paleto and
## the countryside. Sandy MAE 12.57 -> 11.59, shaded faces 102,102,93 -> 97,97,87 (game 85,84,81); Paleto 16.73 -> 17.36
## (its near-black utility box face). FITTED.
var AMB_DAY_DOWN_K := 0.45   # outside the urban timecycle zones
var AMB_DAY_DOWN_URBAN_K := 1.6   # in them (environment round 10-27: 1.2 with flat 1.2 and walls x1.8 fixed Vespucci's shade but cost the city's lit ground: not kept)
func AMB_DAY_DOWN_K_at(sd: Vector3) -> float:
	var u: float = timecycle.urban if timecycle and not inside else 0.0
	# (the open sky only: under a closed deck the overcast / rain / snow rows keep their fits)
	var open := 1.0 - clampf(maxf(1.0 - sun_visibility(), cloud_cover()) * 2.5, 0.0, 1.0)
	return lerpf(1.0, lerpf(AMB_DAY_DOWN_K, AMB_DAY_DOWN_URBAN_K, u), clampf(sd.y * 5.0, 0.0, 1.0) * open)
## step 2 round 12: the sun's glint on water (gta_light_col) keeps this share under the low-sun cut (the pier 19:30
## reference shows a faint orange sparkle where ours drew a mirror disc)
var LOW_SUN_GLINT := 0.1   # step 2 round 16: 0.25 -> 0.1 (critic env r17, pier 19:30: a smooth vertical sun column; the water's sparkle takes the glitter path)
var _ground_y := 0.0
var _ground_probe_at := Vector3.INF
## step 2 round 12: lens chromatic aberration on the high (desktop) preset (quest_lens.gdshader: red's radial
## scale per half width of radius; 0 = no pass). Every reference frame shows red / cyan fringes towards the
## frame's edges (the "nextgen" timecycle modifier's chrom_aberration_coeff); QC_LENS=0 turns it off
## step 2 round 16: 0.0016 -> 0.0019, vertical x LENS_CA_Y 0.8 (critic env r17: the fringe on the top-left tree still missing;
## red on green there, game / ours: x 1.22-1.43 / 1.08 px, y 0.81-0.88 / 0.85 px over six rows; after: x 1.21-1.36, y ~0.84)
## step 2 round 21: k is now per squared radius in the frame's half extents (quest_lens), vertical share 1
## (measured red on green, px at 0.4 / 0.6 / 0.8 / 1.0 half widths, game / k 0.0015 y 1: x 0.10 / 0.24 / 0.66 / 1.07 against
## 0.06 / 0.23 / 0.91 / 1.33, y 0.41 / 0.82 against 0.11 / 0.66: the game's vertical share is stronger)
var LENS_CA_K := 0.0012
var LENS_CA_Y := 1.6
var _lens: CanvasLayer = null
var _lens_mat: ShaderMaterial = null
## step 2 round 14: the sun's lens flare sprites in the lens pass (x Lensflare_visibility x the sun colour) and the glare
## around the sun (x the low-sun weight: the pier 19:30 wash); 0 = off
var FLARE_K := 3.0
var GLARE_K := 0.5
var GLARE_R := 0.35

## step 2 round 14: the sun's screen position and the flare / glare colours for the lens pass
func _update_flare(sd: Vector3) -> void:
	if _lens_mat == null:
		return
	var cam := get_viewport().get_camera_3d()
	var uv := Vector2(-10.0, -10.0)
	if cam and sd.y > -0.02 and not inside:
		var wp := cam.global_position + sd * 1000.0
		if not cam.is_position_behind(wp):
			var sp := XrView.unproject(cam, wp)   # (XR: safe with the separate render thread)
			if sp != Vector2.INF:
				uv = sp / get_viewport().get_visible_rect().size
	var sc := vec("sky_sun_col")
	var lo := 1.0 - smoothstep(0.08, 0.3, sd.y)
	var vis := sun_visibility()
	_lens_mat.set_shader_parameter("flare_uv", uv)
	_lens_mat.set_shader_parameter("flare_col", sc * FLARE_K * v("Lensflare_visibility", 1.0) * vis)
	_lens_mat.set_shader_parameter("glare_col", sc * GLARE_K * lo * vis)
	_lens_mat.set_shader_parameter("glare_r", GLARE_R)

func _add_lens_pass() -> void:
	var k := LENS_CA_K
	if OS.has_environment("QC_LENS") and not OS.has_feature("template"):
		k = LENS_CA_K if OS.get_environment("QC_LENS") == "1" else 0.0
	if _lens or absf(k) < 1e-6 or get_viewport().use_xr:
		return
	# under every UI layer, over the 3D frame (FXAA and the tonemap are done by then)
	_lens = CanvasLayer.new()
	_lens.layer = -100
	_lens.name = "LensPass"
	var r := ColorRect.new()
	r.set_anchors_preset(Control.PRESET_FULL_RECT)
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var m := ShaderMaterial.new()
	m.shader = preload("res://scripts/world/shaders/quest_lens.gdshader")
	m.set_shader_parameter("ca_k", k)
	m.set_shader_parameter("ca_y", LENS_CA_Y)
	r.material = m
	_lens_mat = m
	_lens.add_child(r)
	add_child(_lens)
	var nf := _set_flare_elements(m)
	print("[quest_environment] lens pass: chromatic aberration k %.5f, %d flare elements (%s)" % [k, nf, _flare_who])

## step 2 round 19: the sun flare's elements from the game's data (gamedata/env/lensflare.json: lensflare_m / _f / _t.xml,
## the protagonist's: --ped=player_zero / player_one / player_two; default Trevor, the references' protagonist (the pause
## menu headshot's default); QC_LENS_FLARE=michael|franklin|trevor|fitted). Sizes: an element's fSize is its half extent
## in screen heights x FLARE_SIZE_K (the pier 19:30 ghost: lensflare_t's -1.420 element, 0.045 = the reference's ~45 px
## of 990), animorphic streaks x fAnimorphicScaleFactorU wide and x V (or the texture's 1 : 8) high; intensity
## fIntensityScale x fExposureIntensityFactor (the other fields' semantics INFERRED from their names and values,
## FORMATS.md "Environment round 19"). Returns the element count (0: no data, the fitted ghosts stay).
var FLARE_SIZE_K := 1.0
## flare_artefact's 2 x 2 cells by column (nSubGroup 1 TL, 2 BL, 3 TR, 4 BR): the pier 19:30 ghost (subgroup 2) is the
## reference's soft disc, not the hard-edged octagon of row order (R - G excess at the disc 35 against the game's 38)
var FLARE_ATLAS_BY_COLUMN := 1.0
var _flare_who := ""
func _set_flare_elements(m: ShaderMaterial) -> int:
	var p := "res://gamedata/env/lensflare.json"
	if not FileAccess.file_exists(p) or OS.get_environment("QC_LENS_FLARE") == "fitted":
		return 0
	var doc: Variant = JSON.parse_string(FileAccess.get_file_as_string(p))
	if not (doc is Dictionary):
		return 0
	var who := "trevor"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--ped="):
			who = {"player_zero": "michael", "player_one": "franklin"}.get(a.trim_prefix("--ped="), "trevor")
	if OS.has_environment("QC_LENS_FLARE"):
		who = OS.get_environment("QC_LENS_FLARE")
	var f: Dictionary = (doc as Dictionary).get("flares", {}).get(who, {})
	if f.is_empty():
		return 0
	_flare_who = who
	var st: Dictionary = f.get("settings", {})
	var ints := float(st.get("fExposureIntensityFactor", 0.010584))
	var fa := PackedVector4Array()
	var fb := PackedVector4Array()
	var fc := PackedVector4Array()
	for e in f.get("elements", []):
		if fa.size() >= 128:
			break
		var kind := int(e.get("nTexture", 1))
		var sz := float(e.get("fSize", 0.0)) * FLARE_SIZE_K * 2.0   # half-height units
		if sz <= 0.0:
			continue
		var hw := sz
		var hh := sz
		if kind == 0:
			# a streak: the texture's 8 : 1 shape, stretched by U (and V where set)
			var u := maxf(float(e.get("fAnimorphicScaleFactorU", 1.0)), 0.05)
			var vv := float(e.get("fAnimorphicScaleFactorV", 0.0))
			hw = sz * u
			hh = hw * (vv if vv > 0.0 else 0.125)
		var col: Array = e.get("color", [1.0, 1.0, 1.0])
		fa.append(Vector4(float(e.get("fDistFromLight", 0.0)), hw, hh, float(e.get("fIntensityScale", 0.0)) * ints))
		fb.append(Vector4(col[0], col[1], col[2], float(kind)))
		fc.append(Vector4(maxf(float(e.get("nSubGroup", 1)) - 1.0, 0.0), float(e.get("fDistanceInnerOffset", 0.0)) / maxf(sz, 1e-3),
			float(e.get("fPositionOffsetU", 0.0)) * 2.0, 1.0 if kind == 1 else 0.0))
	var n := fa.size()
	fa.resize(128)
	fb.resize(128)
	fc.resize(128)
	m.set_shader_parameter("fl_a", fa)
	m.set_shader_parameter("fl_b", fb)
	m.set_shader_parameter("fl_c", fc)
	m.set_shader_parameter("flare_n", n)
	m.set_shader_parameter("artefact_fade", float(st.get("fArtefactDistanceFadeFactor", 2.0)))
	m.set_shader_parameter("atlas_by_column", FLARE_ATLAS_BY_COLUMN)
	for t in ["animorphic", "artefact", "chromatic", "corona"]:
		var tx := _load_tex("flare_" + t)
		if tx == null:
			m.set_shader_parameter("flare_n", 0)
			return 0
		m.set_shader_parameter("tex_" + t, tx)
	return n

## a weather parameter (weather.xml), blended between the current and the next weather
func _weather_param(n: String) -> float:
	if weather == null or timecycle == null:
		return 0.0
	var a := float(timecycle.types.get(weather.cur, {}).get("params", {}).get(n, 0.0))
	var b := float(timecycle.types.get(weather.nxt, {}).get("params", {}).get(n, 0.0))
	return lerpf(a, b, clampf(float(weather.blend), 0.0, 1.0)) if weather.nxt != weather.cur else a

## step 2 round 18: the ambient's tint per hour (AMB_TINT_KEYS: [hour, r, g, b] rows, linear between them, 1 outside)
func _amb_tint_at(h: float) -> Vector3:
	var keys: Array = AMB_TINT_KEYS
	if keys.is_empty():
		return Vector3.ONE
	for i in keys.size():
		var a: Array = keys[i]
		var b: Array = keys[(i + 1) % keys.size()]
		var ha := float(a[0])
		var hb := float(b[0]) if i + 1 < keys.size() else float(b[0]) + 24.0
		var hh := h if h >= ha else h + 24.0
		if hh >= ha and hh <= hb:
			var t := (hh - ha) / maxf(hb - ha, 1e-3)
			return Vector3(lerpf(float(a[1]), float(b[1]), t), lerpf(float(a[2]), float(b[2]), t), lerpf(float(a[3]), float(b[3]), t))
	return Vector3.ONE

func _mist_params() -> Vector4:
	var amount := _weather_param("SnowMist")
	if MIST_K <= 0.0 or amount <= 0.0 or inside:
		return Vector4.ZERO
	# the ground under the camera (one ray when the camera has moved half a metre)
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam and cam.global_position.distance_to(_ground_probe_at) > 0.5:
		_ground_probe_at = cam.global_position
		var q := PhysicsRayQueryParameters3D.create(_ground_probe_at, _ground_probe_at - Vector3(0.0, 60.0, 0.0))
		var hit := get_world_3d().direct_space_state.intersect_ray(q)
		_ground_y = float((hit["position"] as Vector3).y) if not hit.is_empty() else _ground_probe_at.y - 1.7
	var lk := float(MIST_LAYER_WEATHER_K.get(str(weather.cur), 1.0)) if weather else 1.0
	return Vector4(MIST_K * amount * lk, 1.0 / maxf(MIST_HEIGHT, 0.05), _ground_y - MIST_SINK, MIST_K * amount)

## step 2 round 22: the fog colours (fog / east / near) x this per weather type ([r, g, b], blended cur -> nxt). Critic env
## r21: flat grey far facades in the fog rows; the references' far blocks are blue-grey (foggy B - R +15 against our +8,
## rain +18 / +10, smog 85,90,90 against our yellow 101,98,82: the smog keys' yellow fog_near_col)
var FOG_TINT_WEATHER := {"FOGGY": [0.94, 1.0, 1.06], "RAIN": [0.97, 1.05, 1.18]}
func _fog_tint() -> Vector3:
	if weather == null or FOG_TINT_WEATHER.is_empty():
		return Vector3.ONE
	var a: Array = FOG_TINT_WEATHER.get(str(weather.cur), [1.0, 1.0, 1.0])
	var b: Array = FOG_TINT_WEATHER.get(str(weather.nxt), [1.0, 1.0, 1.0])
	var t := clampf(float(weather.blend), 0.0, 1.0) if weather.nxt != weather.cur else 0.0
	return Vector3(lerpf(float(a[0]), float(b[0]), t), lerpf(float(a[1]), float(b[1]), t), lerpf(float(a[2]), float(b[2]), t))
## environment round 10-26: the fog colours (fog / east / near) x this by hour, per weather ([hour, k], linear between
## keys, 1 outside). CLEAR's dusk fog_hdr runs 12 / 35.4 / 2 at 17 / 18 / 19 h (every other weather 5-15 / 5-10 / 2-6):
## at 18:00 the dusk_hills near ground sat under a bright yellow veil (+1.0..+1.3 EV over the game's, mid hills
## +0.2..+0.6), at 19:00 the far valley was dark and blue where the game's is a grey haze. FITTED on the four 18:00 and
## two 19:00 references (x0.6 at 18:00: MAE 26-35 -> 18-22; x1.6 at 19:00: 21.7 / 22.0 -> 19.6 / 19.3). INFERRED:
## how the game weighs those keys is not known.
var FOG_COLOUR_HOUR_KEYS := {"CLEAR": [[17.0, 1.0], [18.0, 0.6], [19.0, 1.6], [19.5, 1.0]]}
func _set_fog_globals(sd: Vector3) -> void:
	super(sd)
	var k := _fog_tint()
	if weather and FOG_COLOUR_HOUR_KEYS.has(str(weather.cur)):
		k *= _keys_at(FOG_COLOUR_HOUR_KEYS[str(weather.cur)], fmod(hour, 24.0), 1.0)
	if k != Vector3.ONE:
		for n in ["gta_fog_col", "gta_fog_east_col", "gta_fog_near_col"]:
			var c: Variant = global_value(n)
			if c is Vector3:
				_set_global(n, RenderingServer.GLOBAL_VAR_TYPE_VEC3, (c as Vector3) * k)
## m of water over the camera (QuestWorld.water_height_at), < 0 above the surface or with no water there
var underwater_depth := -1.0
var _qw: Node = null

func _camera_water_depth(cam: Camera3D) -> float:
	if _qw == null or not is_instance_valid(_qw):
		if Engine.get_process_frames() % 60 != 0:
			return -1.0   # (looked up once a second until there is a world)
		_qw = get_tree().root.find_child("QuestWorld", true, false)
		if _qw == null or not _qw.has_method("water_height_at"):
			_qw = null
			return -1.0
	var wy: float = _qw.water_height_at(cam.global_position)
	return -1.0 if is_nan(wy) else wy - cam.global_position.y

func _fog_density(d: float) -> float:
	var r: float = clampf(float(weather.rain), 0.0, 1.0) if weather else 0.0
	# (rain: by day only; at night the thicker fog swallowed the lit windows: thunder 23:00 SSIM 0.62 -> 0.52)
	var day := clampf(sun_direction().y * 5.0, 0.0, 1.0)
	var wk := 0.0
	if weather:
		wk = lerpf(float(WEATHER_FOG_K.get(weather.cur, 0.0)), float(WEATHER_FOG_K.get(weather.nxt, 0.0)), clampf(float(weather.blend), 0.0, 1.0)) if weather.nxt != weather.cur else float(WEATHER_FOG_K.get(weather.cur, 0.0))
	return super(d) * (1.0 + RAIN_FOG_K * r * day) * (1.0 + DUSK_FOG_K * _dusk) * (1.0 + wk)
func _detail_params() -> Vector4:
	if OS.get_environment("QC_DETAIL_TEST") != "1" or OS.has_feature("template"):
		return Vector4.ZERO
	var k := float(OS.get_environment("QC_DETAIL_K")) if OS.has_environment("QC_DETAIL_K") else 1.0
	return Vector4(1.35 * k, DETAIL_DIST, 7.5, 8.0)
func _detail_tex(fallback: Texture2D) -> Texture2D:
	var p := "res://gamedata/env/detail/env_noise_concrete.png"
	if not FileAccess.file_exists(p):
		return fallback
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(p)) != OK:
		return fallback
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)
## fitted on the FOGGY / BLIZZARD / RAIN references (fog_density 67 / 43 / 23
## against 8 at 14:00 Clear: distant buildings stay visible)
func _init_fog() -> void:
	# step 2 round 10: 0.7 -> 1.0 (the data's density, linear). On the recaptured FOGGY 12:00 frame (regressed on
	# the same session's CLEAR frame per depth bin, 8 px blocks) the game's transmittance at 10-30 / 30-60 / 60-100 /
	# 100-150 / 150-250 m is 0.53 / 0.44 / 0.40 / 0.32 / 0.19; ours was 0.64 / 0.58 / 0.55 / 0.47 / 0.39 at 0.7 and is
	# 0.58 / 0.49 / 0.45 / 0.34 / 0.25 at 1.0 (foggy SSIM 0.731 -> 0.751, MAD 12.6 -> 10.9; the other noon rows +-0.003)
	FOG_DENSITY_POWER = 1.0
	# round 4 (8 main poses, 25 vehicle rows at 14:00): the extinction of
	# Round 1 (8.3) was fitted with the 14:00 fog_density read between the
	# 13 h and 16 h keys (8); with time.xml's 12 h key the 14:00 value is 11
	# and the distant skylines whitened (critic: "haze over the skyline the
	# game does not have"). Fog 4.0, haze 5.0.
	FOG_DENSITY_K = 4.0
	HAZE_DENSITY_K = 5.0
	# step 2 round 8: the game's far field is hazed out faster than an exponential
	# (single-scattering fit of the 8 main poses against our no-fog render and depth
	# pass, pooled beyond 300 m: transmittance 0.73 / 0.41 / 0.07 / 0.00 at 0.5 / 1 /
	# 2 / 4 km where ours was 0.72 / 0.51 / 0.26 / 0.07, the in-scatter colour the
	# same within 6 levels); within 800 m the data's exponential holds, beyond it the
	# optical depth grows as d^1.6 (fitted on the far distance bins: 1.59 / 794 m)
	FOG_SHAPE_POWER = 1.6
	FOG_SHAPE_START = 800.0
	# shade: the sky hemisphere at full saturation and x1.25 (the shaded
	# ground and the trees were crushed, L5 / L50 low), sun colour x0.75
	# saturation (lit ground too yellow / olive against the game's grey)
	AMB_SATURATION = 0.35   # round 6e: 0.6 -> 0.35 with SUN_SATURATION 0.55 (Legion frame B/R: overcast 0.98 -> 0.91, the game 0.92; snow 18:00 0.99 -> 0.94 (0.83); clear 0.81 -> 0.84 (0.88); critic r6e "lavender walls"); round 6: fitted with env_grade.py on the vehicle rows (saturation 0.279 vs the game 0.287)
	AMB_SCALE = 2.8   # round 6: 3.3 (crates in shade too dark); 6b: shade percentile 42 / 100 vs the game 35 / 86 (vehicle rows / main poses)
	# step 2 round 7 (after the placement-normal fix, MERGE_VERSION 9): 0.55 -> 0.8.
	# A per-light fit (sun / bounce / sky passes of our own renders against the 8
	# main 14:00 poses, 16 px blocks within 120 m, per channel) wants the sun
	# x1.10 / 1.03 / 0.78 in R / G / B, i.e. saturation 0.85; 0.8 matches the
	# frames' saturation and blue / red (0.258 / 0.772 vs the game 0.253 / 0.777)
	SUN_SATURATION = 0.8   # round 6e: 0.75 -> 0.55 (see AMB_SATURATION); round 6: 0.9 (sunlit whites); 6b: 0.75, overall saturation 0.308 -> 0.280 (game 0.291), road blue / red 0.63 -> 0.68 (game 0.72)
	# 6b: the warm ground bounce (timecycle light_directional_amb_*) x2.5: the
	# shaded plaza walls at Legion 12:00 clear were 37,37,43 (blue / red 1.16, the
	# critics' "lavender concrete") against the game's 55,53,56 (1.03); at 2.5:
	# 51,48,52 (1.03). Step 2 round 7: that fit (and 6e's) was made on packs whose
	# entity normals were turned the wrong way (build_quest_pack MERGE_VERSION
	# 9); with the normals right the per-light fit puts the bounce at 0 (-0.13 to
	# +0.02 over the variants: anti-sun, from below, per channel) and the sky
	# ambient at x1.5 by day (SKY_AMB_DAY_K): the bounce lit every facade turned
	# away from the sun (Legion's background 144 against the game's 78)
	DIR_AMB_SCALE = 0.0
	SKY_AMB_DAY_K = 1.5
	# the horizon band of the sky: 0.4 -> 0.25 (rows 240-360 of the frames were
	# 8-25 levels over the game's where the zenith rows matched)
	SKY_HORIZON_MIX = 0.25
	# step 2 round 9: the ambient hemisphere without the timecycle's light_amb_down_wrap.
	# The URBAN SNOW / BLIZZARD keys set it to 1, which turned the whole hemisphere into the
	# blue natural "down" colour and dropped the warm "up" one (x8.5 there): Legion's plaza
	# walls in those rows were lavender (blue / red 1.28-1.37 against the game's neutral
	# 0.96-1.02). CodeWalker's public ambient term (Common.hlsli AmbientLight: up x (1 - bf) +
	# down x bf, bf = n.z / 2 + 1/2) has no wrap; with none the walls go to 1.11-1.16 and the
	# env set's MAD from 24.0 to 23.4 (blizzard -2.3, the snow-pass rows -1.5 to -2.3, 19:30 -1.6)
	AMB_WRAP_K = 0.0
	# step 2 round 13: the ground's (up) ambient at its full timecycle saturation (the down one keeps AMB_SATURATION):
	# the SNOW keys' warm x8.5 ground term, desaturated with the sky's, left the snowy plaza walls lavender (b / r
	# 1.22 against the game's 0.97; 1.15 with this alone, 1.02-1.08 with DECK_UP_SNOW_EXEMPT)
	AMB_UP_SATURATION = 1.0
	# step 2 round 10: sun shadow acne. At 0.02 / 0.6 (gta_environment) the 40 m cascade striped the Sandy Shores
	# rooftop diagonally (gone with QC_NOSHADOW=1) and darkened Legion's lit yellow wall (L 116.5 against the game's
	# 127.5). 0.05 / 1.0: stripes gone, the wall 121.6; Legion SSIM 0.681 -> 0.707, Sandy 0.706 -> 0.720, the pier and
	# Forum +-0.004 (0.1 / 1.5: the same stripes gone, Forum -0.011: contact shadows at the feet of props thin out)
	SHADOW_BIAS = 0.05
	SHADOW_NORMAL_BIAS = 1.0
	# step 2 round 30: the haze colour x 0.85 (step 1 r30, Sandy Shores: the far hills blue and bright, 191,197,207 against
	# the game's 185,187,190)
	HAZE_COLOUR_K = 0.85
const EXPOSURE_L_REF := 10.0

var weather: Node = null
var timecycle = null
var moon: Vector3 = Vector3.DOWN
var _tex := {}
var _flash: DirectionalLight3D
var _flash_t := -1.0
var _flash_seq: Array = []
var _flash_dir := Vector3.UP
var _rng := RandomNumberGenerator.new()
var _cloud_off := Vector2.ZERO
var _last_hour := -1.0
var applies := 0
## fitting hook (desktop): QC_URBAN_FORCE=<w> sets the URBAN region's weight everywhere (-1: the camera's)
var _urban_force := float(OS.get_environment("QC_URBAN_FORCE")) if OS.has_environment("QC_URBAN_FORCE") and not OS.has_feature("template") else -1.0
## 2^(exposure EV - the 14:00 Clear EV): multiplies every light (see _on_frame)
var pre_exposure := 1.0

func _init() -> void:
	sky_shader = QUEST_SKY
	_init_fog()

func apply_quest_budget() -> void:
	# perf round 72 on High (4), track B (visible options; High keeps 40 / 150 m since round 10, 250 before): `--shadow-near=<m>`
	# moves the near split's end, `--shadow-far=<m>` the far split's (FORMATS "Perf round 72 on High (4)")
	var pa := OS.get_cmdline_user_args() + LaunchGuard.file_args()
	QUEST_SHADOW_DISTANCE = LaunchGuard.num(pa, "--shadow-near=", QUEST_SHADOW_DISTANCE, 10.0, 80.0)
	# GPU round 2 (user OK 2026-11-05): Normal's far split ends at 100 m (-2.0 ms GPU at Grove on Normal);
	# `--shadow-far=150` restores it
	if str(Engine.get_meta("quality", "")) == "normal":
		FAR_SHADOW_M = 100.0
	FAR_SHADOW_M = LaunchGuard.num(pa, "--shadow-far=", FAR_SHADOW_M, 0.0, 400.0)
	if sun:
		sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
		sun.directional_shadow_max_distance = QUEST_SHADOW_DISTANCE
		sun.directional_shadow_fade_start = SHADOW_FADE_START
		sun.directional_shadow_pancake_size = SHADOW_PANCAKE
		# experimental FPS round (11-06): engine patch 0009 (qc9) skips the sun's PCF taps where they cannot change the
		# pixel (past the far split's end; vertex-lit triangles with no sun light). A negative spot angle (a parameter
		# directional lights never read) = -code: bit 0 the stock sampling (QC_OLD_SHADOW_SKIP=1), bit 1 the PCF
		# early-out (a visible option, off: QC_SHADOW_EARLY_OUT=1 / `--shadow-early-out`). Stock / qc5 engines: inert.
		var sk_code := 0
		if OS.get_environment("QC_OLD_SHADOW_SKIP") == "1":
			sk_code |= 1
		if OS.get_environment("QC_SHADOW_EARLY_OUT") == "1" or "--shadow-early-out" in pa:
			sk_code |= 2
		sun.set_param(Light3D.PARAM_SPOT_ANGLE, -float(sk_code) if sk_code > 0 else 45.0)
		# round 6b: soft sun shadows (fidelity first; the frame-rate cost is a
		# later Quest item). Hard 2x2 PCF drew the leaf cut-outs' shadows as
		# blocky pixel clusters where the game's tree shadows are soft dapple
		# (vehicle critics r17 #1). A soft PCF kernel (filter quality, blur);
		# PCSS from the sun's angular size (0.53 deg) striped the plaza tiles
		# with shadow acne at the Quest biases, so SUN_ANGULAR_DEG stays 0.
		sun.light_angular_distance = SUN_ANGULAR_DEG
		sun.shadow_blur = SHADOW_BLUR_K
		# (pause menu Shadow Quality Very Low: `--no-shadows`)
		# (10-31, user: sun shadows on Normal: an explicit Shadow Quality row `--shadow-atlas=` turns them on there)
		var sa := OS.get_cmdline_user_args() + LaunchGuard.file_args()
		if OS.get_environment("QC_NOSHADOW") == "1" or (Quality.normal_or_lower(str(Engine.get_meta("quality", ""))) \
				and LaunchGuard.raw(sa, "--shadow-atlas=").is_empty()) or "--no-shadows" in sa:
			sun.shadow_enabled = false  # measurement runs only
		# step 1 round 30 (option, off by default): on the desktop high preset only, sun shadows to
		# HIGH_FAR_SHADOW_M in 4 cascades (the game's own cascades reach far past 40 m: Sandy's shaded station at
		# 60-100 m, critics r29). The Quest presets keep the 40 m orthographic map (CLAUDE.md budget).
		if HIGH_FAR_SHADOW_M > 0.0 and str(Engine.get_meta("quality", "ultra")) == "ultra":
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
			sun.directional_shadow_max_distance = HIGH_FAR_SHADOW_M
			sun.directional_shadow_split_1 = 40.0 / HIGH_FAR_SHADOW_M * 0.5
			sun.directional_shadow_split_2 = 40.0 / HIGH_FAR_SHADOW_M
			sun.directional_shadow_split_3 = 0.5
			RenderingServer.directional_shadow_atlas_set_size(4096, true)
			return
		if FAR_SHADOW_M > QUEST_SHADOW_DISTANCE and sun.shadow_enabled:
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
			sun.directional_shadow_max_distance = FAR_SHADOW_M
			# The near split ends at znear + split_1 * (max - znear) (renderer_scene_cull), so 40 / far put its end a few mm
			# off 40 m depending on the far end; the shadow window snaps to a grid of its radius, so 150 m shifted the near
			# shadows by up to a texel far from the origin (engine round 10-30). Solving for znear keeps the end at 40 m.
			# QC_SPLIT_EXACT=0: before.
			var zn := 0.05
			var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
			if cam:
				zn = cam.near
			sun.directional_shadow_split_1 = (QUEST_SHADOW_DISTANCE - zn) / (FAR_SHADOW_M - zn) \
				if OS.get_environment("QC_SPLIT_EXACT") != "0" else QUEST_SHADOW_DISTANCE / FAR_SHADOW_M
			# scenery lighting round 10-28 (measurement hook, off): FAR_SHADOW_SPLITS 4 cuts the far range into three
			# (QUEST_SHADOW_DISTANCE / FAR_SHADOW_MID_M / FAR_SHADOW_MID2_M / FAR_SHADOW_M) to cost a denser 40-100 m split
			if FAR_SHADOW_SPLITS == 4:
				sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
				sun.directional_shadow_split_2 = FAR_SHADOW_MID_M / FAR_SHADOW_M
				sun.directional_shadow_split_3 = FAR_SHADOW_MID2_M / FAR_SHADOW_M
			sun.directional_shadow_blend_splits = FAR_SHADOW_BLEND
			sun.directional_shadow_fade_start = FAR_SHADOW_FADE_START
			# 10-26: the near split is 2048 x 1024 here (half the old map's density on one axis) and striped the ground
			# with acne at 0.05 / 1.0 (user's headset video, Legion's plaza). Legion 12:00 low, ground half, fine-detail
			# energy (luminance minus a 3 px blur) against the single 40 m map 5.01: 0.05 / 1.0 5.29, atlas 4096 5.08,
			# normal 2.0 5.08, 0.1 / 1.5 5.02 (no stripes, no cost)
			sun.shadow_bias = FAR_SHADOW_BIAS
			sun.shadow_normal_bias = FAR_SHADOW_NORMAL_BIAS
			sun.shadow_blur = FAR_SHADOW_BLUR
	# perf round 72 on High (4): this call ran after main.gd's preset atlas (High 1024) and after QuestPrefs'
	# `--shadow-atlas=` (the pause menu's Shadow Quality), so every preset drew QUEST_SHADOW_ATLAS (2048) whatever either
	# asked. The menu's value now wins; with none, 2048 as before (the picture High has shipped with).
	# (10-29, cut A: with no menu value, the preset's Quality.SHADOW_ATLAS: High 1024, Very High / Ultra 2048 as before)
	var atlas := FAR_SHADOW_ATLAS if FAR_SHADOW_ATLAS > 0 and far_shadows() else int(Quality.SHADOW_ATLAS.get(Quality.current(), QUEST_SHADOW_ATLAS))
	atlas = LaunchGuard.choice(pa, "--shadow-atlas=", [512, 1024, 2048, 4096], atlas)
	RenderingServer.directional_shadow_atlas_set_size(atlas, true)
	Engine.set_meta(&"qc_shadow_atlas", atlas)
	_bias_atlas = -1
	# (the pause menu's `--shadow-filter=0..3` wins over the preset's, as `--shadow-atlas=` above; perf round 72 on High (4))
	var sfq := LaunchGuard.choice(pa, "--shadow-filter=", [0, 1, 2, 3], -1)
	var sf_preset := int(Quality.SHADOW_FILTER.get(Quality.current(), SHADOW_FILTER_QUALITY))
	var filt := sf_preset if sfq < 0 else sfq
	RenderingServer.directional_soft_shadow_filter_set_quality(filt)
	Engine.set_meta(&"qc_shadow_filter", filt)   # (the sun's constant bias follows it: far_bias_filter_scale)
	# step 2 round 7: the game's frames are anti-aliased (FXAA): the fine detail
	# (luminance minus a 5 px box blur) of ours was 1.4x theirs at every distance
	# (5-40 m: 15.9 vs 11.3; 400-1500 m: 17.4 vs 12.6) and FXAA brings it to theirs
	# (11.7 / 12.9); the critics' "distance too clear and crisp". The high
	# (desktop fidelity) preset only: the headset presets keep their budget.
	if str(Engine.get_meta("quality", "ultra")) == "ultra" and is_inside_tree():
		get_viewport().screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
		_add_lens_pass()
	# perf round 72 on High (4): the eye buffers' colour and depth are not stored after the frame (EyeBufferDiscard)
	var we := get_node_or_null("GtaWorldEnvironment") as WorldEnvironment
	if we != null and we.compositor == null and EYE_DISCARD.wanted(pa):
		we.compositor = EYE_DISCARD.make_compositor()
		print("[quest_environment] eye buffers: colour and depth discarded after the frame")
	# perf round (11-05): the tonemap as its own pass (fewer eye-pass bins; on by default on Normal / High since GPU
	# round 3, `--no-tonemap-pass` off: TonemapPass)
	if we != null and TONEMAP_PASS.wanted(pa, Quality.launch_preset()):
		if we.compositor == null:
			we.compositor = Compositor.new()
		var fx: Array[CompositorEffect] = we.compositor.compositor_effects
		fx.append(TONEMAP_PASS.new())
		we.compositor.compositor_effects = fx
		print("[quest_environment] tonemap: a separate pass (Normal / High default; --no-tonemap-pass: the subpass)")
	if env:
		env.ssao_enabled = false
		env.ssr_enabled = false
		env.glow_enabled = false
		env.volumetric_fog_enabled = false
		env.sdfgi_enabled = false
		if env.sky:
			env.sky.radiance_size = Sky.RADIANCE_SIZE_32
			env.sky.process_mode = Sky.PROCESS_MODE_QUALITY
	print("[quest_environment] shadow %d m orthogonal%s, atlas %d, filter quality %d, sun %.2f deg, blur %.2f" % [QUEST_SHADOW_DISTANCE,
		(" + far split to %d m%s" % [FAR_SHADOW_M, " (blended)" if FAR_SHADOW_BLEND else ""]) if far_shadows() else "",
		atlas, filt, SUN_ANGULAR_DEG, sun.shadow_blur if sun else SHADOW_BLUR_K])

## GPU round (low preset), the 10-26 evening session's acne report: with the far split the sun's normal bias is
## FAR_SHADOW_NORMAL_BIAS at FAR_LOW_SUN_DEG_HI degrees of sun elevation and up, rising linearly to
## FAR_LOW_SUN_NORMAL_BIAS at FAR_LOW_SUN_DEG_LO and below (a grazing sun is where a flat receiver self-shadows inside
## the filter's kernel). QC_TUNE keys; FAR_LOW_SUN_NORMAL_BIAS = FAR_SHADOW_NORMAL_BIAS turns it off.
var FAR_LOW_SUN_NORMAL_BIAS := 2.5
var FAR_LOW_SUN_DEG_LO := 8.0
var FAR_LOW_SUN_DEG_HI := 20.0

func low_sun_normal_bias(elev_deg: float) -> float:
	var t := clampf((FAR_LOW_SUN_DEG_HI - elev_deg) / maxf(FAR_LOW_SUN_DEG_HI - FAR_LOW_SUN_DEG_LO, 0.01), 0.0, 1.0)
	return lerpf(FAR_SHADOW_NORMAL_BIAS, FAR_LOW_SUN_NORMAL_BIAS, t)

var _bias_atlas := -1

func _low_sun_bias() -> void:
	# (11-03: every headset preset, not High only: Normal with sun shadows (10-31) had the low-sun acne back)
	if not far_shadows() or str(Engine.get_meta("quality", "ultra")) == "ultra":
		return
	# the constant bias for the atlas drawn now (the environment's own, or the pause menu's Shadow Quality since)
	# (11-11: and for the filter drawn now, far_bias_filter_scale)
	var at := int(Engine.get_meta(&"qc_shadow_atlas", 0))
	var fq := int(Engine.get_meta(&"qc_shadow_filter", -1))
	if at != _bias_atlas or fq != _bias_filter:
		_bias_atlas = at
		_bias_filter = fq
		sun.shadow_bias = far_bias_for_atlas(at) * far_bias_filter_scale(fq)
		print("[quest_environment] sun shadow bias %.3f for the %d atlas, filter %d (normal %.2f)" % [sun.shadow_bias, at, fq, sun.shadow_normal_bias])
	var nb := low_sun_normal_bias(rad_to_deg(asin(clampf(sun_direction().y, -1.0, 1.0))))
	if absf(sun.shadow_normal_bias - nb) > 0.01:
		sun.shadow_normal_bias = nb

## Headset bugs 11-10 (3): Godot scales the normal bias by each split's texel (light_storage: normal bias x
## shadow_texel_size) but the constant bias by the split's depth range and the blur only (bias / 100 x (z_max - z_min) x
## shadow_blur), not by the texel: FAR_SHADOW_BIAS was tuned at the 2048 atlas (10-26), and a 1024 atlas doubles each
## texel's depth step under the same constant bias (the acne of 10-29 and 11-10 at 1024). The constant bias is scaled
## with the texel: x 2048 / atlas below 2048 (1024 -> x2; 2048 and 4096 unchanged). QC_OLD_SHADOW_BIAS_ATLAS=1: as
## before. FAR_SHADOW_BIAS_REF_ATLAS: QC_TUNE key.
var FAR_SHADOW_BIAS_REF_ATLAS := 2048
func far_bias_for_atlas(atlas: int) -> float:
	if OS.get_environment("QC_OLD_SHADOW_BIAS_ATLAS") == "1" or atlas <= 0:
		return FAR_SHADOW_BIAS
	return FAR_SHADOW_BIAS * maxf(1.0, float(FAR_SHADOW_BIAS_REF_ATLAS) / float(atlas))

## Shadow acne (11-11): Godot multiplies the directional constant bias by the soft filter's radius too (light_storage:
## bias / 100 x depth range x shadow_blur x directional_shadow_quality_radius; renderer_scene_render_rd: hard 1.0, very
## low 1.5, low and medium 2.0). FAR_SHADOW_BIAS was tuned under the presets' filter 2 (radius 2.0): the pause menu's
## Shadow Softness "sharp" (`--shadow-filter=0`, the user's setting) halved the constant bias the tuning relied on, and
## High's filter 1 took a quarter off. The constant bias is scaled back to the tuned filter's: x 2.0 / the filter's
## radius (hard x2, very low x1.33; low and up unchanged). QC_OLD_SHADOW_BIAS_FILTER=1: as before. QC_TUNE key
## FAR_SHADOW_BIAS_REF_RADIUS.
const SHADOW_FILTER_RADIUS: Array[float] = [1.0, 1.5, 2.0, 2.0, 3.0, 4.0]
var FAR_SHADOW_BIAS_REF_RADIUS := 2.0
var _bias_filter := -2
func far_bias_filter_scale(filter: int) -> float:
	if OS.get_environment("QC_OLD_SHADOW_BIAS_FILTER") == "1" or filter < 0 or filter >= SHADOW_FILTER_RADIUS.size():
		return 1.0
	return maxf(1.0, FAR_SHADOW_BIAS_REF_RADIUS / SHADOW_FILTER_RADIUS[filter])

## the far shadow split is on (apply_quest_budget)
func far_shadows() -> bool:
	return sun != null and sun.shadow_enabled and (sun.directional_shadow_mode == DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
		or (FAR_SHADOW_SPLITS == 4 and sun.directional_shadow_mode == DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS and HIGH_FAR_SHADOW_M <= 0.0))

## Every global the Quest shaders declare must exist before the first map
## material compiles; registered with neutral values (14:00 dry daylight, an
## old pack) so the world renders the same without environment data.
func register_quest_globals(pack_version: int) -> void:
	var white := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	white.fill(Color(0.5, 0.5, 0.5, 0.5))
	var wt := ImageTexture.create_from_image(white)
	var black := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	var bt := ImageTexture.create_from_image(black)
	var f := RenderingServer.GLOBAL_VAR_TYPE_FLOAT
	var v3 := RenderingServer.GLOBAL_VAR_TYPE_VEC3
	var v4 := RenderingServer.GLOBAL_VAR_TYPE_VEC4
	var s2 := RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D
	var m4 := RenderingServer.GLOBAL_VAR_TYPE_MAT4
	for g in [["gta_hour", f, 14.0], ["gta_night", f, 0.0], ["gta_timed_on", RenderingServer.GLOBAL_VAR_TYPE_INT, 0x7FFFFFFF], ["gta_map_emis_k", f, MAP_EMISSIVE_K],["gta_emissive_scale", f, EMISSIVE_SCALE],
			["gta_art_amb", v3, Vector3.ZERO], ["gta_art_amb_up", v3, Vector3.ZERO], ["gta_art_amb_int", v3, Vector3.ONE * 0.04], ["gta_wet", v4, Vector4.ZERO], ["gta_puddle_params", v4, Vector4(0.015, 0.15, 0.9, 0.5)],
			["gta_pack_v3", f, 1.0 if pack_version >= 3 else 0.0],
			["gta_sky_zenith", v3, Vector3(0.1, 0.2, 0.5)], ["gta_sky_horizon", v3, Vector3(0.5, 0.6, 0.7)],
			["gta_light_dir", v3, Vector3(0.3, 0.8, 0.5).normalized()], ["gta_light_col", v3, Vector3.ONE * 4.0],
			["gta_amb_down", v3, Vector3.ONE * 0.5], ["gta_water_params", v4, Vector4(0.25, 3.0, 0.5, 0.42)], ["gta_water_tune", v4, Vector4(WATER_REFLECT_K, WATER_GLINT_K, WATER_BODY_K, WATER_SWELL)],
			["gta_sprite_params", v4, Vector4(1, 1, 0, 1)], ["gta_decal", v4, Vector4(DECAL_PULL_M, DECAL_MUL_ALL, DECAL_PULL_FLAT_M, 1.0)], ["gta_fade", v4, Vector4(MAP_FADE_BAND, MAP_FADE_ON, 0.0, 0.0)], ["gta_wind", v4, Vector4(0.0, 0.0, 0.0, 0.0)], ["gta_wind2", v4, Vector4(0.35, 0.04, 0.15, 0.12)], ["gta_dither", f, 0.0],
			["gta_bump", v4, Vector4(BUMP_HEIGHT, BUMP_FADE_START, BUMP_FADE_END, TEX_SHARP)],
			["gta_foliage", v4, Vector4(FOLIAGE_WRAP, FOLIAGE_SHADOW, FOLIAGE_CAST, FOLIAGE_TRANSMIT)], ["gta_cloth", v4, Vector4(CLOTH_LAMP_TRANSMIT, 0.0, 0.0, 0.0)], ["gta_sun_vdir", v3, Vector3.UP], ["gta_sun_vcol", v3, Vector3.ZERO],
			["gta_detail", v4, _detail_params()], ["gta_detail_v8", v4, Vector4(DETAIL_V8_K, DETAIL_V8_FADE_START, DETAIL_V8_FADE_END, DETAIL_V8_COMP)], ["gta_detail_v8b", v4, Vector4(DETAIL_V8_DARK, DETAIL_V8_BRIGHT, 0.0, 0.0)],
			["gta_wet_look", v4, Vector4(WET_FILM_ROUGH, WET_FILM_SPEC, WET_PUDDLE_ROUGH, WET_DARKEN)], ["gta_wet_look2", v4, Vector4(WET_DESAT, WET_MOTTLE, WET_MOTTLE_BASE, WET_MOTTLE_GAIN)], ["gta_tex_detail", s2, _detail_tex(wt)],
			["gta_wet_look3", v4, Vector4(WET_WALL_DARK, WET_WALL_DESAT, PUDDLE_EDGE_K, PUDDLE_MIRROR_K)], ["gta_snow_look", v4, Vector4(SNOW_MELT_K, SNOW_GROUT_K, SNOW_FOLIAGE_K, WET_NOISE)],
			["gta_tree", v4, Vector4(TREE_OCC_SHARE, TREE_AMB_K, TREE_TINT_K, 0.0)], ["gta_snow_foliage", v4, Vector4(SNOW_FOLIAGE_NY_LO, SNOW_FOLIAGE_NY_HI, SNOW_FOLIAGE_OCC_LO, SNOW_FOLIAGE_OCC_HI)],
			["gta_tex_puddle_layout", s2, wt], ["gta_tex_waterbump", s2, wt], ["gta_tex_waterfog", s2, bt], ["gta_mist", v4, Vector4.ZERO],
			["gta_amb_nat_down", v3, Vector3.ONE * 0.5], ["gta_amb_nat_up", v3, Vector3.ONE * 0.25], ["gta_amb_wall_tint", v3, Vector3.ONE], ["gta_amb_shape", v4, Vector4(AMB_SLOPE, AMB_SPEC_K, AMB_T_OFFSET, AMB_POW)],
			["gta_sun_glow", v4, Vector4(0.0, 0.0, 0.0, 8.0)],["gta_wet_look4", v4, Vector4(WET_SHEEN_PATCH, WET_SHEEN_SCALE, SNOW_TILT_K, SNOW_TILT_LO)],
			["gta_wet_look5", v4, Vector4(WET_SKY_K, WET_SKY_SCALE, WET_SPECK_K, WET_SPECK_SCALE)], ["gta_wet_look6", v4, Vector4(WET_SPECK_CLUMP_LO, WET_SPECK_CLUMP_HI, WET_SPECK_GRAIN_LO, WET_SPECK_GRAIN_HI)],
			["gta_fountain", v4, Vector4(FOUNTAIN_SSR_K, FOUNTAIN_RIPPLE_K, FOUNTAIN_MIST_K, FOUNTAIN_MIST_ALPHA)],
			["gta_water_sparkle", v4, Vector4(WATER_SPARKLE_K, WATER_SPARKLE_SCALE, WATER_SPARKLE_THRESHOLD, WATER_SPARKLE_REACH)],
			["gta_sea_horizon", v4, Vector4.ZERO], ["gta_sea_horizon2", v4, Vector4(SEA_HORIZON_NEAR, SEA_HORIZON_FAR, 0.0, 0.0)],
			["gta_fountain2", v4, Vector4(FOUNTAIN_RAIN_REFL_CUT, FOUNTAIN_RAIN_RIPPLE, FOUNTAIN_SPLASH_K, FOUNTAIN_SPLASH_SCALE)],
			["gta_fountain_steam", v4, Vector4(FOUNTAIN_STEAM_K, FOUNTAIN_STEAM_SCALE, FOUNTAIN_STEAM_SPEED, FOUNTAIN_STEAM_LIGHT)],
			["gta_fountain3", v4, Vector4(FOUNTAIN_MIST_REFL_CUT, FOUNTAIN_MIST_FULL, FOUNTAIN_RAIN_BODY, FOUNTAIN_NIGHT_SKY_CUT)],
			["gta_fountain4", v4, Vector4(FOUNTAIN_DAY_SKY, 1.0, FOUNTAIN_DAY_SCENE, 0.0)],
			# world physics round: the knocked-over props (gta_knock.gdshaderinc; BreakableProps sets them; none knocked)
			["gta_knock_box", v4, Vector4.ZERO], ["gta_knock_tex", s2, bt],
			# lights round 11-07: map lamps that are out (gta_shot_lights.gdshaderinc; QuestLights sets them; none out)
			["gta_shot_box", v4, Vector4.ZERO], ["gta_shot_tex", s2, bt],
			# headset round 11-02: the map's UV animations (gta_uv_anim.gdshaderinc; QuestUvAnims fills it; none set)
			["gta_uv_anim", s2, bt],
			# pre-baked night lighting (quest_lights._update_baked; 0 = no baked light)
			["gta_baked_lights", v4, Vector4.ZERO],
			# night lights round 2: the vehicles' lamps on the map, per pixel (VehicleLightField; 0 = none)
			["gta_vl0", m4, Projection()], ["gta_vl1", m4, Projection()], ["gta_vl2", m4, Projection()],
			["gta_vl3", m4, Projection()], ["gta_vl4", m4, Projection()], ["gta_vl5", m4, Projection()], ["gta_vl_n", f, 0.0],
			# environment round 10-26: terrain sun shadows (gta_tshadow.gdshaderinc; strength 0 = off)
			["gta_tsh_a", s2, bt], ["gta_tsh_b", s2, bt], ["gta_tsh_grid", v4, Vector4.ZERO], ["gta_tsh_k", v4, Vector4.ZERO], ["gta_tsh_bias", f, 0.0]]:
		if not _globals_added.has(g[0]):
			_set_global(g[0], g[1], g[2])

# -- sun and moon -------------------------------------------------------------

static func _dir(bearing: float, elevation: float) -> Vector3:
	var bb := deg_to_rad(bearing)
	var e := deg_to_rad(elevation)
	return Vector3(sin(bb) * cos(e), sin(e), -cos(bb) * cos(e))   # Godot axes

static func _gta_to_godot(g: Vector3) -> Vector3:
	return Vector3(g.x, g.z, -g.y)

## Rotation about the GTA east (x) axis by `a` radians (y towards z).
static func _pitch(g: Vector3, a: float) -> Vector3:
	return Vector3(g.x, g.y * cos(a) - g.z * sin(a), g.y * sin(a) + g.z * cos(a))

## Towards the sun at hour h (Godot axes), time.xml sun_roll (deg).
static func sun_orbit(h: float, sun_roll := SUN_ROLL_DEFAULT) -> Vector3:
	var day := PI * (0.5 + (fposmod(h, 24.0) - 6.0) / 14.0)
	var g := _pitch(Vector3(sin(day), -cos(day), 0.0), deg_to_rad(sun_roll))
	return _gta_to_godot(g).normalized()

## Towards the moon at hour h (Godot axes), time.xml moon_roll (deg).
static func moon_orbit(h: float, moon_roll := MOON_ROLL_DEFAULT) -> Vector3:
	h = fposmod(h, 24.0)
	var night := PI * ((h - 7.0) if h > 12.0 else (h + 17.0)) / 9.0
	var g := _pitch(Vector3(-sin(night), 0.0, -cos(night)), deg_to_rad(-moon_roll))
	return _gta_to_godot(g).normalized()

func _roll(sun: bool) -> float:
	if timecycle == null:
		return SUN_ROLL_DEFAULT if sun else MOON_ROLL_DEFAULT
	return timecycle.sun_info("sun_roll", SUN_ROLL_DEFAULT) if sun else timecycle.moon_info("moon_roll", MOON_ROLL_DEFAULT)

## orbit fit terms (round 6e, fitted on the same-session sun rows 13:00-16:00):
## a yaw about the vertical (deg, + = clockwise seen from above, i.e. towards
## the west in the afternoon) and an hour offset of the orbit's clock
var SUN_YAW_OFFSET := 0.0
var SUN_HOUR_OFFSET := 0.0

func sun_direction() -> Vector3:
	if sun_bearing_elevation.size() == 2:
		return super.sun_direction()
	var d := sun_orbit(hour + SUN_HOUR_OFFSET, _roll(true))
	return d.rotated(Vector3.UP, -deg_to_rad(SUN_YAW_OFFSET)) if SUN_YAW_OFFSET != 0.0 else d

func moon_direction() -> Vector3:
	return moon_orbit(hour, _roll(false))

## step 2 round 11: where the sky draws the moon. The orbit above (CodeWalker's night phase) puts
## the 23:00 moon at bearing 45, 24 deg (NE); the recaptured pier 23:00 reference shows a thin
## crescent at bearing 251, 14.6 deg (WSW, setting after the sun), and no other env reference has
## the moon in view. Fitted on that one frame (INFERRED): the sun's own orbit MOON_SKY_LAG hours
## later, turned MOON_SKY_YAW deg. The night light keeps moon_direction (its energy is 0 there:
## MOON_LIGHT_K), so the lighting fits are unchanged.
var MOON_SKY_LAG := 4.5
var MOON_SKY_YAW := -8.0
## the moon's halo x this: the round 6b halo, never in view before, lit a third of the pier 23:00 sky
## where the reference shows the crescent with no visible halo
var MOON_GLOW_K := 0.03   # step 2 round 16: 0.1 -> 0.03 (pier 23:00: our halo still a bright 15 deg glow; the reference shows none)
## the sky shader's sun: disc brightness x SUN_DISC_K and a corona of SUN_CORONA_K x the sun colour x the
## sky HDR falling off over SUN_CORONA_DEG (fitted on the pier 19:30 reference, the only row with the sun in view)
var SUN_DISC_K := 0.05
var SUN_CORONA_K := 2.0
var SUN_CORONA_DEG := 4.0
## step 2 round 13: the low sun (below ~11 deg): disc share, corona strength and width (see _on_frame)
var SUN_DISC_LOW_K := 0.0
var SUN_CORONA_LOW_K := 2.0   # step 2 round 21: 3 -> 2 (pier 19:30: the sky by the sun still clipped white, 255,255,210-233 against the game's warm 255,221-247,167-198). step 2 round 18: 6 -> 3 (critic env r19, pier 19:30: the sky by the sun white-clipped, 254,254,230 against the game's orange 252,192,142)
var SUN_CORONA_LOW_DEG := 20.0   # step 2 round 24: 10 -> 20 (critic env r22 / r23, Legion 19:30: the sky round the sun just past the frame's right edge 187,168,169 against the game's bright 234,213,212; 195,174,171 at 20, pier 19:30 MAD +0.4)
## step 2 round 12: the light on the moon's disc. Lit from the true sun (round 11) the 23:00 disc drew nearly full
## (the sun below the horizon behind the viewer); the pier 23:00 reference shows a thin crescent whose lit limb faces
## the lower right. The disc is lit from MOON_ELONGATION deg off the line of sight beyond it, towards the limb at
## MOON_LIMB_DEG (clockwise from the disc's up). INFERRED from that one frame; < 0 = the sun's direction
var MOON_ELONGATION := 30.0
var MOON_LIMB_DEG := 135.0
func _moon_light_dir(md: Vector3) -> Vector3:
	if MOON_ELONGATION < 0.0:
		return Vector3.ZERO
	var right := md.cross(Vector3.UP).normalized()
	var upv := right.cross(md).normalized()
	var a := deg_to_rad(MOON_LIMB_DEG)
	var t := (upv * cos(a) + right * sin(a)).normalized()
	var e := deg_to_rad(MOON_ELONGATION)
	return (md * cos(e) + t * sin(e)).normalized()

func moon_sky_direction() -> Vector3:
	return sun_orbit(hour - MOON_SKY_LAG, _roll(true)).rotated(Vector3.UP, -deg_to_rad(MOON_SKY_YAW))

## By day the directional light is the sun; once it is below the horizon the
## timecycle's light_dir values describe moonlight, from the moon (or from the
## higher of the two while both are down: 20:00 .. 20:30, 05:30 .. 06:00).
func light_direction() -> Vector3:
	var sd := sun_direction()
	if sd.y > 0.0:
		return sd
	var md := moon_direction()
	if md.y > 0.0:
		# the moon's orbit is low (24 deg at 23:00, NE): as a light it lit the
		# camera-facing facades of the 23:00 / 03:00 Legion poses far above the
		# plaza, where the game's are dark with lit windows; the timecycle's
		# night light_dir is taken from higher above (fitted, MOON_LIGHT_LIFT)
		return (md + Vector3.UP * MOON_LIGHT_LIFT).normalized()
	var d := md if md.y > sd.y else sd
	return Vector3(d.x, 0.05, d.z).normalized()   # both down: grazing light from the higher one

## How much of the timecycle's direct light reaches the ground: weather.xml
## "Sun" of the current / next weather (EXTRASUNNY 1, CLEAR 0.8, CLOUDS 0.5,
## OVERCAST 0.3, SNOW / BLIZZARD 0.2, RAIN 0.1, THUNDER 0), relative to CLEAR
## (the weather the light scale was calibrated on). The timecycle keeps
## light_dir_mult high under OVERCAST (45 at noon); the game's overcast frames
## have no sun shadows, so the direct light and its shadow follow this.
func sun_visibility() -> float:
	if weather == null:
		return 1.0
	return clampf(weather.sun_amount / SUN_CLEAR, 0.0, 1.25) * (1.0 - CLOUD_SUN_BLOCK * cloud_cover())

## Round 4: how closed the timecycle's procedural cloud layer is (low
## sky_cloud_gen_threshold = dense cover, x density): XMAS / SNOW / OVERCAST
## share threshold 0.365 at noon and their references show a closed white-grey
## deck and no sun shadows, although weather.xml gives XMAS Sun 1.0 and its
## light_dir_mult is 36; CLEAR / SMOG (0.65 - 0.76) stay sunny, as in theirs.
func cloud_cover() -> float:
	if tc.is_empty():
		return 0.0
	var thr := v("sky_cloud_gen_threshold", 0.7)
	return smoothstep(CLOUD_COVER_OPEN, CLOUD_COVER_CLOSED, thr) * clampf(v("sky_cloud_density_mult", 2.8) / 2.8, 0.0, 1.0)
const CLOUD_COVER_OPEN := 0.62
const CLOUD_COVER_CLOSED := 0.4
var CLOUD_SUN_BLOCK := 0.9
## under a closed deck the game stays darker than our light estimate asks
## (12:00 overcast / foggy / rain / snow rows 0.2 - 0.8 EV over; fitted)
var COVER_EV := 0.5
var DAWN_EV := 1.2
const SUN_CLEAR := 0.8

## Compass bearing / elevation (deg) of a Godot direction.
static func bearing_elevation(d: Vector3) -> Vector2:
	return Vector2(fposmod(rad_to_deg(atan2(d.x, -d.z)), 360.0), rad_to_deg(asin(clampf(d.y, -1.0, 1.0))))

# -- dynamic environment -----------------------------------------------------

func attach_weather(w: Node, tcy) -> void:
	weather = w
	timecycle = tcy
	_load_textures()
	_flash = DirectionalLight3D.new()
	_flash.name = "LightningBurst"
	_flash.shadow_enabled = false
	_flash.light_energy = 0.0
	_flash.visible = false
	add_child(_flash)
	MOON_DIM = tcy.vs("misc.MoonDimMult", 0.3)
	var w_cur: String = weather.cur
	weather.cur = "CLEAR"
	weather.nxt = "CLEAR"
	var sa: float = weather.sun_amount
	weather.sun_amount = SUN_CLEAR
	EXPOSURE_ANCHOR = _exposure_ev(tcy.sample("CLEAR", SUN_FIT_HOUR), SUN_FIT_HOUR)
	weather.sun_amount = sa
	weather.cur = w_cur
	weather.frame_changed.connect(_on_frame)
	# step 2 round 9: the game's cloud hats (quest_clouds.gd); QC_CLOUDS=0 leaves them out
	# Quest budget: the high (desktop fidelity) preset only for now. The domes are 4-6
	# alpha-blended layers over the upper half of the view; the normal / high headset
	# presets keep their GPU cost (QC_CLOUDS=1 forces them on)
	var want_clouds := str(Engine.get_meta("quality", "ultra")) == "ultra" or OS.get_environment("QC_CLOUDS") == "1"
	if want_clouds and OS.get_environment("QC_CLOUDS") != "0":
		var c := QuestClouds.new()
		if c.load_data():
			c.name = "CloudHats"
			add_child(c)
			clouds = c
	_on_frame()

func _load_tex(name: String) -> Texture2D:
	var p := TEX_DIR + name + ".png"
	if not FileAccess.file_exists(p):
		return null
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(p)) != OK:
		return null
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)

func _load_textures() -> void:
	for n in ["moon-new", "starfield", "cloudnoise", "distant_light", "corona", "waterbump", "waterbump2",
			"puddle_layout", "puddle_ripples", "waterfog"]:
		var t := _load_tex(n)
		if t:
			_tex[n] = t
	if _tex.has("moon-new") and _tex.has("starfield") and _tex.has("cloudnoise"):
		sky_mat.set_shader_parameter("moon_tex", _tex["moon-new"])
		sky_mat.set_shader_parameter("star_tex", _tex["starfield"])
		sky_mat.set_shader_parameter("cloud_tex", _tex["cloudnoise"])
		sky_mat.set_shader_parameter("has_textures", true)
	for n in ["puddle_layout", "puddle_ripples", "waterbump", "waterbump2", "waterfog"]:
		if _tex.has(n):
			_set_global("gta_tex_" + n.replace("-", "_"), RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, _tex[n])
	print("[env] textures: ", _tex.keys())

func texture(name: String) -> Texture2D:
	return _tex.get(name)

## Mean scene luminance estimate (GTA HDR units) -> exposure EV from the
## visualsettings curve, clamped to the timecycle's postfx_exposure_min/max.
func _exposure_ev(fr: Dictionary, h: float) -> float:
	var saved := hour
	hour = h
	var ld := light_direction()
	var is_sun := sun_direction().y > 0.0
	hour = saved
	# mean albedo 0.18; under the snow pass most of the view is snow (albedo ~0.62)
	var albedo := lerpf(0.18, 0.62, weather.snow_cover * 0.75 if weather else 0.0)
	var dir_k := sun_visibility() * (1.0 if is_sun else MOON_DIM)
	var surf := (float(fr.get("light_dir_mult", 0.0)) * dir_k * maxf(ld.y, 0.0) + float(fr.get("light_natural_amb_down_intensity", 0.0))
		+ float(fr.get("light_artificial_ext_down_intensity", 0.0))) * albedo
	# the sky fills a good part of a street-level view: its mean (sky_hdr x the
	# zenith-transition colour's luminance) counts half
	var sky_lum := float(fr.get("sky_hdr", 0.0)) * float(fr.get("sky_zenith_transition_col_inten", 1.0)) * (
		0.2126 * float(fr.get("sky_zenith_transition_col_r", 0.5)) + 0.7152 * float(fr.get("sky_zenith_transition_col_g", 0.5))
		+ 0.0722 * float(fr.get("sky_zenith_transition_col_b", 0.5)))
	var L := surf * EXPOSURE_SURF_WEIGHT + sky_lum * (1.0 - EXPOSURE_SURF_WEIGHT)
	# our estimate is not the game's measured luminance: its log is stretched by
	# ADAPT_GAMMA (fitted on the environment references: the real game adapts
	# about 0.87 EV per stop of light, the curve on our estimate gave 0.52)
	L = EXPOSURE_L_REF * pow(maxf(L, 1e-6) / EXPOSURE_L_REF, ADAPT_GAMMA)
	var sc: float = timecycle.vs("Exposure.curve.scale", -106.2)
	var pw: float = timecycle.vs("Exposure.curve.power", 0.007)
	var off: float = timecycle.vs("Exposure.curve.offset", 104.7)
	var ev: float = off + sc * pow(maxf(L, 1e-4), pw)
	return clampf(ev, float(fr.get("postfx_exposure_min", -3.5)), float(fr.get("postfx_exposure_max", 5.0)))

func _on_frame() -> void:
	if weather == null:
		return
	hour = weather.hour()
	_low_sun_bias()
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam and timecycle:
		timecycle.urban = 0.0 if inside else timecycle.urban_weight(cam.global_position.x, -cam.global_position.z)
		if _urban_force >= 0.0:
			timecycle.urban = _urban_force
	var fr: Dictionary = weather.current_frame()
	var flash := _flash_strength()
	if flash > 0.0:
		timecycle.apply_modifier(fr, "lightning", flash)
	# round 6e: inside a streamed interior the room's own timecycle modifier
	# (interiors.json rooms[].timecycle, timecycle_mods_*.xml) sets the room's
	# light: its artificial interior ambient, and multipliers on the natural
	# (sky) and artificial ambient that are not frame variables
	# step 2 round 31: the map's timecycle modifier boxes (ymap CTimeCycleModifier, gamedata/env/tcmod_boxes.json) the camera
	# stands in (fading out over each box's range), outdoors
	if cam and not inside and TCMOD_BOXES:
		for bm in _tcmod_at(cam.global_position, hour):
			timecycle.apply_modifier(fr, bm[0], bm[1], TCMOD_VAR_WEIGHT)
	# water round 10-27: the camera under the water's surface (a diver, a submarine): the game's "underwater" timecycle
	# modifier (its dark blue fog, light and ambient), and "underwater_deep" faded in with the depth (watertune.xml
	# DeepWaterModDepth / DeepWaterModFade: full at 90 m, from 10 m: INFERRED reading). Frame values only: no extra pass.
	underwater_depth = _camera_water_depth(cam) if cam and not inside else -1.0
	if underwater_depth > 0.0:
		timecycle.apply_modifier(fr, "underwater", 1.0, TCMOD_VAR_WEIGHT)
		var wt: Dictionary = timecycle.doc.get("watertune", {})
		var dd := float(wt.get("DeepWaterModDepth", 90.0))
		var df := maxf(float(wt.get("DeepWaterModFade", 80.0)), 1.0)
		var deep := clampf((underwater_depth - (dd - df)) / df, 0.0, 1.0)
		if deep > 0.0:
			timecycle.apply_modifier(fr, "underwater_deep", deep, TCMOD_VAR_WEIGHT)
	room_mod = {}
	room_mod_name = ""
	if inside and cam:
		var mn := _room_modifier(cam.global_position)
		if not mn.is_empty():
			timecycle.apply_modifier(fr, mn, 1.0)
			room_mod = timecycle.doc.get("tc_modifiers", {}).get(mn, {})
			room_mod_name = mn
	tc = fr
	# Exposure is applied to the light, not the image ("pre-exposure"): the
	# Mobile renderer keeps its 3D buffer in 10 bits, so a dark night frame
	# scaled up by the tonemapper bands badly. Every timecycle light, sky, fog
	# and emissive value is multiplied by 2^(EV - EV at 14:00 Clear) instead.
	var ev := _exposure_ev(fr, hour) - EXPOSURE_ANCHOR + EXPOSURE_BIAS_EV + _ev_hour_fix(fmod(hour, 24.0)) - COVER_EV * cloud_cover() * clampf(sun_direction().y * 5.0, 0.0, 1.0)   # by day only (thunder 23:00 went 1.8 EV dark)
	if weather and NOON_SUN_WEATHERS.has(str(weather.cur)):
		ev += _keys_at(NOON_SUN_KEYS, fmod(hour, 24.0), 0.0)
	# dawn / dusk with the sun at the horizon: the game stays ~1.3 EV darker
	# than our light estimate asks (06:00 Legion; fitted, DAWN_EV)
	var sy0 := sun_direction().y
	ev -= DAWN_EV * (1.0 - smoothstep(0.03, 0.08, absf(sy0)))
	# step 2 round 12: the evening sun low over the horizon (19:30, 5 deg): the game's scene is backlit, its
	# ground 0.9-1.4 EV under ours while its sky is 0.4-0.9 EV over (Legion / pier_water 19:30 references:
	# ground 45 / 39 against 63 / 62, sky 188 / 199 against 139 / 176). The scene takes DUSK_EV less, the sky
	# (and the fog on its scale) DUSK_SKY_EV more
	var dusk := (1.0 - smoothstep(0.1, 0.2, sy0)) * smoothstep(-0.02, 0.02, sy0) * (1.0 if hour > 12.0 else 0.0)
	ev -= DUSK_EV * dusk
	_dusk = dusk
	# step 2 round 13: the dawn sky likewise (06:00, sun at the horizon: the game's sky 169,182,199 against our
	# 102,123,146 while the plaza matched); the sky only, the scene keeps DAWN_EV
	var dawn := (1.0 - smoothstep(0.1, 0.2, sy0)) * smoothstep(-0.06, 0.0, sy0) * (1.0 if hour <= 12.0 else 0.0)
	# step 2 round 21: the scene's EV per weather (SCENE_WEATHER_EV; the sky dome keeps SKY_WEATHER_EV)
	if weather and SCENE_WEATHER_EV.has(str(weather.cur)):
		ev += float(SCENE_WEATHER_EV[str(weather.cur)])
	# step 2 round 22: under the snow pass, per weather (SNOWPASS_WEATHER_EV x the cover)
	if weather and SNOWPASS_WEATHER_EV.has(str(weather.cur)):
		ev += float(SNOWPASS_WEATHER_EV[str(weather.cur)]) * clampf(float(weather.snow_cover), 0.0, 1.0)
	pre_exposure = pow(2.0, ev)
	if inside:
		pre_exposure = INTERIOR_PRE_EXPOSURE_SHELL if (_inside_shell or (_inside_streamed and STREAMED_ROOMS_SHELL)) else INTERIOR_PRE_EXPOSURE
		if _inside_streamed and INTERIOR_ADAPT > 0.0 and cam:
			pre_exposure *= pow(2.0, _interior_adapt_ev(cam, fr))
	else:
		_int_ev_set = false
	# round 6e: HDR headroom. The Mobile renderer's 3D buffer clips the
	# pre-exposed scene at 2.0, so our brightest pixels stopped at ~240 where
	# the game's highlights reach 255 (FX / env critics: "highlight ceiling").
	# Everything is lit at HDR_HEADROOM x and the tonemapper's exposure takes
	# it back (after apply_values below), so the buffer holds up to 2 / HDR_HEADROOM.
	var pe_raw := pre_exposure
	pre_exposure = pe_raw * HDR_HEADROOM
	var hs := HDR_SCALE
	var ss := SKY_SCALE
	HDR_SCALE *= pre_exposure
	# the sky (and the fog / haze colours, on the sky's scale) take only part of
	# the adaptation: at night the real game's sky stays dark while the lit
	# streets are exposed up (fitted on the 23:00 / 03:00 references)
	# round 4: around sunrise / sunset the real sky is far brighter than
	# that rule gave (06:00: sky 150-178 against our 94-121; 19:30 likewise),
	# while the night sky (sun far below) matched: the sky takes more of the
	# adaptation while the sun is within ~15 deg of the horizon
	var sy := sun_direction().y
	var twi := 1.0 - smoothstep(0.03, 0.1, absf(sy))   # round 5: only with the sun within ~5 deg (19:30 pier sky went white)
	var nsky := clampf(-sy * 6.0, 0.0, 1.0)
	# round 6e: the open (GLOBAL) night sky gets SKY_NIGHT_OPEN_POWER more (pier 23:00
	# zenith 11,20,32 against the game's 30,43,64); the urban sky keeps its value and
	# takes the city glow instead (sky shader city_glow)
	var urb: float = timecycle.urban if timecycle else 0.0
	SKY_SCALE *= pow(pe_raw * pow(2.0, DUSK_EV * dusk), SKY_EXPOSURE_POWER + SKY_TWILIGHT_POWER * twi + SKY_NIGHT_POWER * nsky) * HDR_HEADROOM * pow(2.0, DUSK_FOG_EV * dusk + DAWN_SKY_EV * dawn)
	# (the open-sky lift goes to the sky dome only, not to the fog on the sky's scale:
	# applied to the fog it doubled the Vespucci / pier 23:00 frames)
	_sky_open_mult = pow(pe_raw, SKY_NIGHT_OPEN_POWER * (1.0 - urb) * nsky)
	# step 2 round 13: the dusk sky's lift on the dome only (DUSK_SKY_EV); the fog on the sky's scale takes DUSK_FOG_EV
	# (at 0.6 / 1.0 on both the far facades at Legion 19:30 were fogged grey-bright, 49,52,58, where the game's are
	# backlit navy silhouettes, 30,35,53)
	_sky_open_mult *= pow(2.0, (DUSK_SKY_EV - DUSK_FOG_EV) * dusk)
	# step 2 round 18: the sky dome's own EV per weather (SKY_WEATHER_EV)
	if weather and SKY_WEATHER_EV.has(str(weather.cur)):
		_sky_open_mult *= pow(2.0, float(SKY_WEATHER_EV[str(weather.cur)]))
	var sd := apply_values()
	env.tonemap_exposure /= HDR_HEADROOM
	# step 2 round 18: at night outside the urban zones the haze's extinction x NIGHT_HAZE_OPEN_K (it fades to the night's
	# near-black haze colour)
	var nopen: float = clampf(-sun_direction().y * 6.0, 0.0, 1.0) * (1.0 - (timecycle.urban if timecycle else 0.0))
	if nopen > 0.0 and NIGHT_HAZE_OPEN_K != 1.0 and not inside:
		var hp2: Vector4 = global_value("gta_haze_params")
		hp2.x *= lerpf(1.0, NIGHT_HAZE_OPEN_K, nopen)
		_set_global("gta_haze_params", RenderingServer.GLOBAL_VAR_TYPE_VEC4, hp2)
	# step 2 round 18: the sky's haze towards the horizon per weather (SKY_HAZE_WEATHER, m of atmosphere; gta_sky haze_height)
	if weather and SKY_HAZE_WEATHER.has(str(weather.cur)):
		sky_mat.set_shader_parameter("haze_height", float(SKY_HAZE_WEATHER[str(weather.cur)]))
	# step 2 round 13: the evening sun's side of the fog widens (fog_sun_lighting_calc_pow 8 -> DUSK_FOG_SUN_POW):
	# the pier 19:30 reference is an orange haze over the whole view, ours took the red sun-side colour only
	# within ~20 deg of the sun and was blue elsewhere
	if dusk > 0.0 and DUSK_FOG_SUN_POW > 0.0:
		var hp: Vector4 = global_value("gta_haze_params")
		hp.w = lerpf(hp.w, DUSK_FOG_SUN_POW, dusk)
		_set_global("gta_haze_params", RenderingServer.GLOBAL_VAR_TYPE_VEC4, hp)
	if not OS.get_environment("QC_PASS").is_empty() and not OS.has_feature("template"):
		# calibration passes (albedo / sun / amb / depth) survive the frame update:
		# no fog, linear tonemap, the pass's lights only
		_calibration_pass(OS.get_environment("QC_PASS"))
	applies += 1
	var md := moon_direction()
	# direct light: weather Sun visibility; at night the moon, dimmed by
	# visualsettings misc.MoonDimMult, casts no visible shadow
	var vis := sun_visibility()
	var sun_up := sd.y > 0.0
	sun.light_energy *= vis * (SUN_K if sun_up else MOON_DIM * MOON_LIGHT_K)
	# the sun at the horizon lights nothing: beyond the 40 m shadow range the
	# city and the hills shade the streets (06:00 references: no direct light
	# on the east-facing facades; 19:30 at 5 deg still lights them warm)
	if sun_up:
		sun.light_energy *= smoothstep(0.0, HORIZON_FADE, sd.y)
		bounce.light_energy *= smoothstep(0.0, HORIZON_FADE, sd.y)
		# step 2 round 11: in the city a low sun is blocked by the blocks around the view. Beyond the
		# 40 m cascade nothing casts, so at Legion 19:30 (sun 267 / 5 deg) the far facades and the palm
		# crowns were lit pink where the game's are backlit silhouettes in shade (critic r11). In the
		# urban timecycle zones the direct light fades out below URBAN_SUN_HI (sin elevation)
		var urb_s: float = timecycle.urban if timecycle else 0.0
		# step 2 round 12: LOW_SUN_GLOBAL takes the cut outside the city too (pier 19:30: the game's deck is
		# backlit, unlit by the 5 deg sun and with no cast shadows, where ours was front-lit with long shadows)
		var urb_open: float = 1.0 - (timecycle.urban if timecycle else 0.0)
		urb_s = lerpf(urb_s, 1.0, LOW_SUN_GLOBAL)
		var low_cut := lerpf(1.0, smoothstep(URBAN_SUN_LO, URBAN_SUN_HI, sd.y), urb_s)
		sun.light_energy *= maxf(low_cut, LOW_SUN_OPEN_K * urb_open)
	sun.shadow_opacity = clampf(vis, 0.0, 1.0) if sun_up else 0.0
	if not sun_up and MOON_SATURATION < 1.0:
		var mc := sun.light_color
		var mg := (mc.r + mc.g + mc.b) / 3.0
		sun.light_color = Color(mg + (mc.r - mg) * MOON_SATURATION, mg + (mc.g - mg) * MOON_SATURATION, mg + (mc.b - mg) * MOON_SATURATION)
	if sun_up and LOW_SUN_OPEN_K > 0.0:
		sun.shadow_opacity *= lerpf(1.0, smoothstep(URBAN_SUN_LO, URBAN_SUN_HI, sd.y), (1.0 - (timecycle.urban if timecycle else 0.0)) * LOW_SUN_GLOBAL)
	bounce.light_energy *= clampf(vis, 0.0, 1.0)
	# inside an interior: round 6e keeps the sun / moon (the shadow map's walls
	# and roof occlude it; the game lights rooms through their windows); the
	# bounce has no occlusion, so it goes. The prototype glb interiors (no
	# shadow-casting shell) still lose the sun.
	if inside:
		bounce.light_energy = 0.0
		if not _inside_streamed:
			sun.light_energy = 0.0
		elif INTERIOR_SUN_RULE and (not sun.shadow_enabled or _mod_value("natural_ambient_multiplier", 1.0) <= 0.0):
			sun.light_energy = 0.0
	# a light at zero energy still costs a pass over every lit pixel (step 2 r7:
	# DIR_AMB_SCALE 0 by default, the bounce is off)
	if OS.get_environment("QC_PASS").is_empty():
		bounce.visible = bounce.light_energy > 0.0
	# round 5: at night the facades must go dark with only their windows lit
	# (every night critic, r4 / r5): a diagnostic without ambient matched the
	# 23:00 references; the natural sky ambient is cut to NIGHT_AMB_K while the
	# sun is down (the timecycle's night ambient is tuned for the game's SSAO /
	# deferred ambient, which darkens vertical faces far more than ours)
	# under a closed deck (thunder, rain) the clouds return the city light: no cut
	var nightk := lerpf(1.0, NIGHT_AMB_K, clampf(-sd.y * 6.0, 0.0, 1.0) * (1.0 - cloud_cover()))
	# round 6c: by day under a closed deck the scene is lit by the sky ambient
	# alone, and the game's walls / ground are darker than ours (Legion 12:00
	# overcast walls 85 vs 52; foggy / smog / xmas medians 118-125 vs 85-95)
	# the deck as the sky draws it: max(1 - sun visibility, cloud cover)
	var deck := clampf(maxf(1.0 - sun_visibility(), cloud_cover()), 0.0, 1.0)
	# not while it snows: the snowy ground returns the deck's light (BLIZZARD /
	# SNOW 18:00 fell to 0.77-0.83 x the game's with the cut, run r6c_envJ)
	var wt: Dictionary = timecycle.types.get(weather.cur, {}) if timecycle else {}
	deck *= 1.0 - clampf(float(wt.get("params", {}).get("Snow", 0.0)), 0.0, 1.0)
	nightk *= lerpf(1.0, COVER_AMB_K, clampf(deck * 2.5, 0.0, 1.0) * clampf(sd.y * 5.0, 0.0, 1.0))
	natural_amb_scale = nightk
	env.ambient_light_energy = 0.0 if inside else 1.0
	# round 6c: the cut goes into the sky's ambient hemisphere (the radiance the
	# map materials read). env.ambient_light_energy does not reach them: the
	# Legion 12:00 overcast walls stayed at 65 with this cut at 1 / 0.7 / 0.55
	# (runs r6c_envD / F / H) but fell to 28 with AMB_SCALE 0. So the round 5
	# night cut (NIGHT_AMB_K, applied the same way) never took effect either.
	# apply_values() above re-sets amb_up / amb_down every frame: no compounding
	# inside: the room modifier's natural_ambient_multiplier instead (Franklin's
	# frankilnsaunts_new: 0.1)
	var amb_k := nightk if not inside else _mod_value("natural_ambient_multiplier", 1.0)
	# step 2 round 7: the map's sky ambient by day (sun up) x SKY_AMB_DAY_K (peds and
	# vehicles read natural_amb_scale, their own fit, unchanged)
	if not inside:
		amb_k *= lerpf(1.0, SKY_AMB_DAY_K, clampf(sd.y * 5.0, 0.0, 1.0))
	sky_mat.set_shader_parameter("amb_down", (sky_mat.get_shader_parameter("amb_down") as Vector3) * amb_k)
	# step 2 round 12: under a closed deck by day the light from below (amb_up, the ground's bounce) x DECK_AMB_UP_K:
	# the overcast / foggy / xmas walls were 0.6-0.8 EV over the game's dark navy (Legion overcast 78,76,90 against
	# 47,47,56: "lavender walls", critic env r13) while the ground matched
	# (step 2 round 13: DECK_UP_SNOW_EXEMPT lifts the cut while it snows: the SNOW keys' warm ground ambient, x8.5, is
	# what keeps the game's snowy walls neutral)
	var snow_x := 1.0 - DECK_UP_SNOW_EXEMPT * clampf(float(wt.get("params", {}).get("Snow", 0.0)) * 4.0, 0.0, 1.0)
	var up_k := lerpf(1.0, DECK_AMB_UP_K, clampf(deck * 2.5, 0.0, 1.0) * clampf(sd.y * 5.0, 0.0, 1.0) * snow_x) if not inside else 1.0
	sky_mat.set_shader_parameter("amb_up", (sky_mat.get_shader_parameter("amb_up") as Vector3) * amb_k * up_k)
	# step 2 round 14: the map shaders evaluate this hemisphere themselves (Godot's radiance map saturated at the snow
	# rows' levels); the calibration passes without ambient zero it
	var qp := OS.get_environment("QC_PASS")
	var amb_on := 0.0 if qp == "albedo" or qp == "sun" or qp == "depth" else 1.0
	# the timecycle's directional ambient, flat on every face as CodeWalker's public BasicLighting adds it (ambcolour +
	# light x lit), x light_directional_amb_bounce_enabled (CLEAR 1, OVERCAST / XMAS 0, RAIN 0.45, SNOW 1): with it the
	# shaded walls of the clear / snow rows lift and the overcast ones stay dark, as in the references
	var dflat := vec("light_directional_amb_col") * v("light_directional_amb_intensity") * v("light_directional_amb_intensity_mult", 1.0) \
		* v("light_directional_amb_bounce_enabled", 1.0) * HDR_SCALE * AMB_SCALE * lerpf(DIR_AMB_FLAT_K, DIR_AMB_FLAT_URBAN_K * (1.0 - clampf(maxf(1.0 - vis, cloud_cover()) * 2.5, 0.0, 1.0)), timecycle.urban if timecycle else 0.0) * smoothstep(DIR_AMB_FLAT_LO, DIR_AMB_FLAT_HI, sd.y) * (0.0 if inside else 1.0)
	# by day the sky term at AMB_DAY_SATURATION (the sky shader's copy keeps AMB_SATURATION; the night fits keep theirs):
	# the 14:00 Clear plaza's shaded faces were 12-19 levels low and short in blue against the game's, its red cubes
	# over-saturated in shade (UI builder's plate measurement, master d5398ea)
	var md0 := sky_mat.get_shader_parameter("amb_down") as Vector3
	var mg0 := (md0.x + md0.y + md0.z) / 3.0
	md0 = Vector3(mg0, mg0, mg0) + (md0 - Vector3(mg0, mg0, mg0)) * lerpf(1.0, AMB_DAY_SATURATION / maxf(AMB_SATURATION, 1e-3), clampf(sd.y * 5.0, 0.0, 1.0) * (1.0 - clampf(maxf(1.0 - vis, cloud_cover()) * 2.5, 0.0, 1.0)))
	# while it snows the sky term goes neutral (AMB_SNOW_SATURATION_K: the snow-pass floors read blue-white, 204,208,220
	# against the game's warm 224,222,218)
	var snoww := clampf((float(wt.get("params", {}).get("Snow", 0.0)) - 0.3) / 0.4, 0.0, 1.0) if not inside else 0.0
	mg0 = (md0.x + md0.y + md0.z) / 3.0
	md0 = Vector3(mg0, mg0, mg0) + (md0 - Vector3(mg0, mg0, mg0)) * lerpf(1.0, AMB_SNOW_SATURATION_K, snoww)
	var nsat := lerpf(1.0, NIGHT_AMB_SAT, clampf(-sd.y * 6.0, 0.0, 1.0)) if not inside else 1.0
	# step 2 round 17: the sky (down) term its own night saturation (NIGHT_AMB_DOWN_SAT): the night references' open ground is
	# moonlit blue-grey (Legion floor 31,33,43, pier deck 24,29,37) where ours read warm (42,38,38 / 33,28,25 with every map
	# light off) while the walls want the neutral round 16 fit (NIGHT_AMB_SAT, kept on the ground's bounce)
	md0 = _saturate(md0, lerpf(1.0, NIGHT_AMB_DOWN_SAT, clampf(-sd.y * 6.0, 0.0, 1.0)) if not inside else 1.0)
	_set_global("gta_amb_nat_down", RenderingServer.GLOBAL_VAR_TYPE_VEC3, (md0 * AMB_DAY_DOWN_K_at(sd) + dflat) * amb_on)
	# while it snows by day the ground's warm term x AMB_SNOW_UP_K (the SNOW / BLIZZARD walls and cubes were lit from below
	# 0.3-0.5 EV over the references while the floor matched)
	var snow_up := lerpf(1.0, AMB_SNOW_UP_K, clampf((float(wt.get("params", {}).get("Snow", 0.0)) - 0.3) / 0.4, 0.0, 1.0) * clampf(sd.y * 5.0, 0.0, 1.0)) if not inside else 1.0
	var aup := (sky_mat.get_shader_parameter("amb_up") as Vector3) * snow_up
	# step 2 round 15: under the snow pass the ground is white: its light from below goes neutral (SNOW_PASS_UP_SAT) and
	# x SNOW_PASS_UP_K (the snow-pass references' cubes: lower faces 78,42,38 against our saturated 95,42,34)
	var scov: float = clampf(float(weather.snow_cover), 0.0, 1.0) if weather and not inside else 0.0
	if scov > 0.0:
		var ag := (aup.x + aup.y + aup.z) / 3.0
		aup = (Vector3(ag, ag, ag) + (aup - Vector3(ag, ag, ag)) * lerpf(1.0, SNOW_PASS_UP_SAT, scov)) * lerpf(1.0, SNOW_PASS_UP_K, scov)
	aup = _saturate(aup, nsat)
	# step 2 round 17: by day both ambient terms x (AMB_DAY_TINT_R, _G, _B) (step 1 critic r19, Legion 14:00: the shaded
	# concrete walls and colonnade blue-purple, R >= G, where the game's are neutral grey with G > R)
	if not inside:
		var dayw := clampf(sd.y * 5.0, 0.0, 1.0)
		var tint := Vector3(lerpf(1.0, AMB_DAY_TINT_R, dayw), lerpf(1.0, AMB_DAY_TINT_G, dayw), lerpf(1.0, AMB_DAY_TINT_B, dayw))
		# step 2 round 21: under the snow pass the tint goes (critic env r20: the snow-pass floors blue-white, 200,204,206
		# against the game's warm 229,227,222)
		tint = tint.lerp(Vector3(SNOW_PASS_TINT_R, 1.0, SNOW_PASS_TINT_B), scov)
		aup *= tint
		dflat *= tint
		_set_global("gta_amb_nat_down", RenderingServer.GLOBAL_VAR_TYPE_VEC3, (md0 * tint * AMB_DAY_DOWN_K_at(sd) + dflat) * amb_on)
	if not inside:
		aup *= lerpf(1.0, DUSK_AMB_UP_K, _dusk)
	_set_global("gta_amb_nat_up", RenderingServer.GLOBAL_VAR_TYPE_VEC3, (aup + dflat) * amb_on)
	# step 2 round 18: the ambient on vertical faces tinted per hour (AMB_TINT_KEYS; the map shaders' gta_amb_hemi x
	# mix(1, tint, 1 - |n.y|): walls take it, floors keep the sky's colour)
	# (clear skies only: under a closed deck the blizzard's walls went warm, 112,103,94 against the game's 100,95,97)
	var wtk := 1.0 - clampf(maxf(1.0 - vis, cloud_cover()) * 2.5, 0.0, 1.0)
	_set_global("gta_amb_wall_tint", RenderingServer.GLOBAL_VAR_TYPE_VEC3, Vector3.ONE if inside else Vector3.ONE.lerp(_amb_tint_at(weather.hour() if weather else 12.0), wtk))
	_set_global("gta_amb_shape", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(AMB_SLOPE, AMB_SPEC_K, AMB_T_OFFSET, lerpf(lerpf(AMB_POW, AMB_DECK_POW, clampf(maxf(1.0 - vis, cloud_cover()) * 2.5, 0.0, 1.0) * clampf(sd.y * 5.0, 0.0, 1.0)), AMB_NIGHT_POW, clampf(-sd.y * 6.0, 0.0, 1.0))))
	sky_mat.set_shader_parameter("overcast", clampf(maxf(1.0 - vis, cloud_cover()), 0.0, 1.0))
	sky_mat.set_shader_parameter("deck_k", SKY_DECK_K)
	sky_mat.set_shader_parameter("deck_tex_k", SKY_DECK_TEX_K)
	# step 2 round 21: the deck's tint per weather and its warm break towards the low sun
	var dtint := Vector3.ONE
	if weather and SKY_DECK_TINT.has(str(weather.cur)):
		var tt: Array = SKY_DECK_TINT[str(weather.cur)]
		dtint = Vector3(float(tt[0]), float(tt[1]), float(tt[2]))
	sky_mat.set_shader_parameter("deck_tint", dtint)
	var ssc := vec("sky_sun_col")
	var sl := maxf(ssc.dot(Vector3(0.2126, 0.7152, 0.0722)), 1e-3)
	var sw := SKY_DECK_SUN_K * (1.0 - smoothstep(0.15, 0.5, sd.y)) * smoothstep(-0.02, 0.05, sd.y)
	var stn := Vector3.ONE.lerp(Vector3(clampf(ssc.x / sl, 0.0, 2.0), clampf(ssc.y / sl, 0.0, 2.0), clampf(ssc.z / sl, 0.0, 2.0)), sw)
	sky_mat.set_shader_parameter("deck_sun", Vector4(stn.x, stn.y, stn.z, SKY_DECK_SUN_POW))
	sky_mat.set_shader_parameter("horizon_mix", SKY_HORIZON_MIX)
	sky_mat.set_shader_parameter("horizon_extent", SKY_HORIZON_EXTENT)
	sky_mat.set_shader_parameter("cloud_day", clampf(sd.y * 6.0 + 0.3, 0.0, 1.0))
	# moon, stars, clouds
	var msd := moon_sky_direction()
	sky_mat.set_shader_parameter("moon_dir", msd)
	sky_mat.set_shader_parameter("moon_col", vec("sky_moon_col"))
	sky_mat.set_shader_parameter("moon_iten", v("sky_moon_iten") * SKY_SCALE * 4.0 * (1.0 if msd.y > -0.05 else 0.0))
	sky_mat.set_shader_parameter("moon_disc_size", v("sky_moon_disc_size", 3.0))
	sky_mat.set_shader_parameter("moon_influence_radius", v("sky_moon_influence_radius", 10.0))
	sky_mat.set_shader_parameter("moon_scatter_inten", v("sky_moon_scatter_inten", 1.0))
	sky_mat.set_shader_parameter("moon_glow_k", MOON_GLOW_K)
	sky_mat.set_shader_parameter("moon_light_dir", _moon_light_dir(msd))
	# step 2 round 13: the sun low over the horizon (pier 19:30): the game shows no hard disc, a wide blown warm
	# glow instead (its bloom and lens flare are post effects); the disc x SUN_DISC_LOW_K, the corona
	# SUN_CORONA_LOW_K wide over SUN_CORONA_LOW_DEG, blended in below ~11 deg
	var lo := 1.0 - smoothstep(0.08, 0.2, sd.y)
	sky_mat.set_shader_parameter("sun_disc_k", SUN_DISC_K * lerpf(1.0, SUN_DISC_LOW_K, lo))
	sky_mat.set_shader_parameter("sun_corona_k", lerpf(SUN_CORONA_K, SUN_CORONA_LOW_K, lo))
	sky_mat.set_shader_parameter("sun_corona_deg", lerpf(SUN_CORONA_DEG, SUN_CORONA_LOW_DEG, lo))
	sky_mat.set_shader_parameter("stars_iten", v("sky_stars_iten") * SKY_SCALE * STARS_K * clampf(-sd.y * 8.0, 0.0, 1.0))
	# round 6e: the city's light in the urban night sky. The timecycle has no sky term
	# for it (the game's glow is its night bloom, intensity 1 above 0.15: a Quest
	# budget gate); the artificial exterior ambient's colour and intensity stand in
	# full in the urban zones, 0.4 outside them (Vespucci 23:00, inland: 25,25,29 in the
	# game; 34,37,49 at full glow, 13,21,32 with none)
	var urb_g: float = timecycle.urban if timecycle else 0.0
	var glow := _saturate(vec("light_artificial_ext_down_col"), 0.5) * v("light_artificial_ext_down_intensity") * SKY_SCALE * CITY_GLOW_K * lerpf(0.4, 1.0, urb_g) * clampf(-sd.y * 6.0, 0.0, 1.0)
	sky_mat.set_shader_parameter("city_glow", glow)
	sky_mat.set_shader_parameter("city_glow_band", Vector2(CITY_GLOW_BAND, CITY_GLOW_BAND_HEIGHT))
	var gcam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var gdir := Vector4(0.0, 0.0, 0.0, 0.0)
	if gcam:
		var to_c := Vector2(CITY_GLOW_CENTRE.x - gcam.global_position.x, -CITY_GLOW_CENTRE.y - gcam.global_position.z)
		gdir = Vector4(to_c.normalized().x, 0.0, to_c.normalized().y, smoothstep(CITY_GLOW_NEAR, CITY_GLOW_FAR, to_c.length()))
	sky_mat.set_shader_parameter("city_glow_dir", gdir)
	# step 2 round 22: the night sky's dark band into the horizon away from the city (NIGHT_HORIZON_*: per-channel multiplier,
	# share, height): x the night, x the city direction's distance weight, x how far the view looks away from the city
	var hd_k := 0.0
	if gcam:
		var fw := -gcam.global_transform.basis.z
		var fxz := Vector2(fw.x, fw.z).normalized() if Vector2(fw.x, fw.z).length() > 1e-4 else Vector2.ZERO
		hd_k = NIGHT_HORIZON_K * clampf(-sd.y * 6.0, 0.0, 1.0) * gdir.w * (1.0 - smoothstep(-0.6, 0.2, fxz.dot(Vector2(gdir.x, gdir.z))))
	sky_mat.set_shader_parameter("horizon_dark", Vector4(NIGHT_HORIZON_TINT.x, NIGHT_HORIZON_TINT.y, NIGHT_HORIZON_TINT.z, hd_k))
	sky_mat.set_shader_parameter("horizon_dark_ext", NIGHT_HORIZON_EXT)
	sky_mat.set_shader_parameter("open_mult", _sky_open_mult)
	# step 2 round 30: the day dome's tint (SKY_DAY_TINT), by day and under an open sky only
	var dw := clampf(sd.y * 5.0, 0.0, 1.0) * (1.0 - clampf((1.0 - minf(sun_visibility(), 1.0)) * 2.5, 0.0, 1.0))
	sky_mat.set_shader_parameter("day_tint", Vector3.ONE.lerp(Vector3(float(SKY_DAY_TINT[0]), float(SKY_DAY_TINT[1]), float(SKY_DAY_TINT[2])), dw))
	sky_mat.set_shader_parameter("cloud_threshold", v("sky_cloud_gen_threshold", 0.7))
	sky_mat.set_shader_parameter("cloud_softness", v("sky_cloud_gen_softness", 0.3))
	sky_mat.set_shader_parameter("cloud_density", v("sky_cloud_density_mult", 2.8))
	sky_mat.set_shader_parameter("cloud_density_offset", v("sky_cloud_gen_density_offset", 0.0))
	sky_mat.set_shader_parameter("cloud_strength", v("sky_cloud_overall_strength", 0.25))
	sky_mat.set_shader_parameter("cloud_fadeout", v("sky_cloud_fadeout", 0.0))
	sky_mat.set_shader_parameter("cloud_base_col", vec("sky_cloud_base_col"))
	sky_mat.set_shader_parameter("cloud_mid_col", vec("sky_cloud_mid_col"))
	sky_mat.set_shader_parameter("cloud_shadow_col", vec("sky_cloud_shadow_col") * v("sky_cloud_shadow_strength", 1.0))
	sky_mat.set_shader_parameter("cloud_hdr", v("sky_cloud_hdr", 1.0) * SKY_SCALE)
	sky_mat.set_shader_parameter("cloud_scale", v("sky_cloud_gen_scale", 48.0) / 48.0)
	# clouds drift with the wind (game minutes -> plane offset)
	_cloud_off = Vector2(fposmod(weather.game_minutes * 0.0004 * (0.5 + weather.wind), 1.0), v("sky_cloud_offset", 0.05))
	sky_mat.set_shader_parameter("cloud_offset", _cloud_off)
	if clouds:
		var wn: String = weather.cur if weather.blend < 0.5 else weather.nxt
		var cset := str(timecycle.types.get(wn, {}).get("clouds", "")) if timecycle else ""
		if wn != _cloud_weather:
			_cloud_weather = wn
			clouds.set_fragment(clouds.pick(cset, hash(wn)))
		# under a closed deck (overcast, rain, snow: the sky shader's deck) the hats fade out:
		# the game's rain / overcast / snow skies are an even white-grey (the hats over them
		# added dark layers: rain row MAD +6.5, overcast +2.2)
		clouds.k2 = Vector4(CLOUD_BASE_K if weather and CLOUD_TINT_WEATHERS.has(str(weather.cur)) else CLOUD_BASE_K_OTHER, CLOUD_NDL_POW, CLOUD_DENSITY_POW, CLOUD_HORIZON_FADE)
		# step 2 round 17: at night the hats take the city's light from below (CLOUD_GLOW_K x the sky's city glow): the night
		# references show dim cloud masses lighter than the sky between them (pier 23:00 top 35,40,56 sd 9.2 against our
		# even 27,35,49 sd 4.8); unlit, the hats drew the dark blobs of round 16
		# (+ CLOUD_SKY_GLOW_K x the night zenith colour: away from the city the masses read moonlit blue-grey, the pier's)
		clouds.glow = glow * CLOUD_GLOW_K + vec("sky_zenith_col") * v("sky_zenith_col_inten", 1.0) * v("sky_hdr", 32.0) * SKY_SCALE * _sky_open_mult \
			* CLOUD_SKY_GLOW_K * clampf(-sd.y * 6.0, 0.0, 1.0)
		# step 2 round 21: the hats under a deck take its weather tint too (thunder: the warm brown night deck)
		clouds.glow *= dtint
		var deck_k := 1.0 - CLOUD_DECK_FADE * clampf(maxf(1.0 - sun_visibility(), cloud_cover()), 0.0, 1.0)
		deck_k *= lerpf(1.0, CLOUD_NIGHT_K, clampf(-sd.y * 6.0, 0.0, 1.0))
		# step 2 round 14: at dusk x CLOUD_DUSK_K (critic env r15, pier 19:30: a repeating lavender deck where the game shows
		# faint warm wisps)
		deck_k *= lerpf(1.0, CLOUD_DUSK_K, _dusk)
		# step 2 round 30: by day under an open sky the hats' sunlit / base colours x CLOUD_LIGHT_TINT / CLOUD_BASE_TINT
		var cdw := clampf(sun_direction().y * 5.0, 0.0, 1.0) * (1.0 - _dusk) * (1.0 if weather and CLOUD_TINT_WEATHERS.has(str(weather.cur)) else 0.0)
		clouds.light_tint = Vector3.ONE.lerp(Vector3(float(CLOUD_LIGHT_TINT[0]), float(CLOUD_LIGHT_TINT[1]), float(CLOUD_LIGHT_TINT[2])), cdw)
		clouds.base_tint = Vector3.ONE.lerp(Vector3(float(CLOUD_BASE_TINT[0]), float(CLOUD_BASE_TINT[1]), float(CLOUD_BASE_TINT[2])), cdw)
		clouds.apply(cset, hour, light_direction(), v("sky_hdr", 32.0) * SKY_SCALE * _sky_open_mult, _cloud_off * 0.0, Vector4(CLOUD_K.x * CLOUD_BRIGHT_K * lerpf(1.0, CLOUD_DUSK_BRIGHT, _dusk), CLOUD_K.y * CLOUD_DIFFUSE_K, CLOUD_K.z * deck_k, CLOUD_K.w))
	_set_quest_globals(fr, sd, md)
	_update_flare(sd)
	HDR_SCALE = hs
	SKY_SCALE = ss

## Globals read by the Quest map / water / light / precipitation shaders.
func _set_quest_globals(fr: Dictionary, sd: Vector3, md: Vector3) -> void:
	_set_global("gta_fade", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(MAP_FADE_BAND, MAP_FADE_ON, 0.0, 0.0))
	_set_global("gta_decal", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(DECAL_PULL_M, DECAL_MUL_ALL, DECAL_PULL_FLAT_M, DECAL_ART_INT if inside else 1.0))
	var tcy = timecycle
	var h := hour
	# emissive "night" shaders: visualsettings emissive.night.start/end (20 -> 6), 30 game-minute fade
	var ns: float = tcy.vs("emissive.night.start.time", 20.0)
	var ne: float = tcy.vs("emissive.night.end.time", 6.0)
	var night := _window(h + EMISSIVE_NIGHT_LEAD, ns, ne, 0.5)
	_set_global("gta_hour", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, h)
	_set_global("gta_night", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, night)
	_set_global("gta_map_emis_k", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, MAP_EMISSIVE_K)
	_set_global("gta_emissive_scale", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, EMISSIVE_SCALE * pow(pre_exposure, EMISSIVE_EXPOSURE_POW))
	# artificial exterior ambient (the city's light at night): light_artificial_ext_*
	var art_d := _saturate(vec("light_artificial_ext_down_col"), ART_SATURATION) * v("light_artificial_ext_down_intensity") * HDR_SCALE * AMB_SCALE * ART_AMB_SCALE
	var art_u := _saturate(vec("light_artificial_ext_up_col"), ART_SATURATION) * v("light_artificial_ext_up_intensity") * HDR_SCALE * AMB_SCALE * ART_AMB_SCALE
	var art_i := (vec("light_artificial_int_down_col") * v("light_artificial_int_down_intensity")
		+ vec("light_artificial_int_up_col") * v("light_artificial_int_up_intensity")) * 0.5 * HDR_SCALE * AMB_SCALE * INTERIOR_AMB_SCALE
	# round 6e: inside an interior the map shaders' artificial ambient is the
	# interior one (the streamed interiors of the all-interiors pack are drawn
	# by the map shaders, which read gta_art_amb, not the prototype's
	# gta_art_amb_int: Franklin's hall rendered near black)
	var art_flat: Vector3 = art_i * _mod_value("artificial_int_ambient_multiplier", 1.0) if inside else (art_d + art_u) * 0.5 * lerpf(ART_AMB_OPEN_K, 1.0, timecycle.urban if timecycle else 1.0)
	# interior round 1: inside, the artificial ambient is a hemisphere as the natural one (gta_amb_hemi): the down
	# colour x intensity on up-facing faces, the up one on down-facing faces, their mean (the old flat value) on walls
	# (the shop247 modifier: down 1.0, up 0.5: the 24/7's ceiling tiles were +2.4 EV over the game's). Outside both
	# globals carry the flat mean (unchanged). QC_TUNE key INTERIOR_ART_HEMI (false: flat inside too)
	var art_dn := art_flat
	var art_up := art_flat
	if inside and INTERIOR_ART_HEMI:
		var dn := vec("light_artificial_int_down_col") * v("light_artificial_int_down_intensity")
		var up := vec("light_artificial_int_up_col") * v("light_artificial_int_up_intensity")
		var k := HDR_SCALE * AMB_SCALE * INTERIOR_AMB_SCALE * _mod_value("artificial_int_ambient_multiplier", 1.0)
		art_dn = dn * k
		art_up = up * k
	_set_global("gta_art_amb", RenderingServer.GLOBAL_VAR_TYPE_VEC3, art_dn)
	_set_global("gta_art_amb_up", RenderingServer.GLOBAL_VAR_TYPE_VEC3, art_up)
	_set_global("gta_art_amb_int", RenderingServer.GLOBAL_VAR_TYPE_VEC3, art_i)
	_set_global("gta_dither", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, INTERIOR_DITHER if inside else 0.0)
	# weather state: wetness, puddles, snow cover, rain
	var w := weather
	_set_global("gta_wet", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(w.wetness, clampf(w.wetness * 1.5 - 0.3, 0.0, 1.0), w.snow_cover, w.rain))
	_set_global("gta_puddle_params", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(
		tcy.vs("puddles.scale", 0.015), tcy.vs("puddles.range", 0.15), tcy.vs("puddles.depth", 0.9) * PUDDLE_DEPTH_K, tcy.vs("puddles.strength", 0.5)))
	# water: sky colours for the reflection, sun / moon for the highlight
	var ld := light_direction()
	var skyz := vec("sky_zenith_col") * v("sky_zenith_col_inten", 1.0) * v("sky_hdr", 32.0) * SKY_SCALE
	var skyh := vec("sky_azimuth_transition_col") * v("sky_azimuth_transition_col_inten", 1.0) * v("sky_hdr", 32.0) * SKY_SCALE
	# step 2 round 11: under a closed deck the water mirrors the deck as the sky shader draws it
	# (grey: the luminance mixed with the cloud mid colour), not the timecycle's blue zenith (the
	# Legion fountain read navy in the overcast / snow / blizzard rows where the game's is murky grey)
	var dk := clampf(maxf(1.0 - sun_visibility(), cloud_cover()), 0.0, 1.0) * REFL_DECK_K
	if dk > 0.0:
		var cm := vec("sky_cloud_mid_col") * v("sky_cloud_hdr", 1.0) * SKY_SCALE
		for i in 2:
			var sc: Vector3 = skyz if i == 0 else skyh
			var l := sc.dot(Vector3(0.2126, 0.7152, 0.0722))
			var deck_c := Vector3(l, l, l).lerp(cm, 0.6)
			if i == 0:
				skyz = sc.lerp(deck_c, dk)
			else:
				skyh = sc.lerp(deck_c, dk)
	_set_global("gta_sky_zenith", RenderingServer.GLOBAL_VAR_TYPE_VEC3, skyz)
	_set_global("gta_sky_horizon", RenderingServer.GLOBAL_VAR_TYPE_VEC3, skyh)
	# step 2 round 21: the far sea takes the dome's horizon colour as quest_sky draws it in the view's direction
	var shz := _sky_at_horizon() * SEA_HORIZON_COL_K
	_set_global("gta_sea_horizon", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(shz.x, shz.y, shz.z, lerpf(SEA_HORIZON_DAY_K, SEA_HORIZON_K, maxf(1.0 - smoothstep(0.1, 0.3, sun_direction().y), _dusk))))
	_set_global("gta_sea_horizon2", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(SEA_HORIZON_NEAR, SEA_HORIZON_FAR, 0.0, 0.0))
	_set_global("gta_light_dir", RenderingServer.GLOBAL_VAR_TYPE_VEC3, ld)
	var lc := vec("light_dir_col") * v("light_dir_mult") * HDR_SCALE * LIGHT_PI * sun_visibility() * (1.0 if sd.y > 0.0 else MOON_DIM * MOON_LIGHT_K)
	# step 2 round 12: the low-sun cut (as the sun light's), down to LOW_SUN_GLINT
	if sd.y > 0.0:
		var urb_l: float = lerpf(timecycle.urban if tcy else 0.0, 1.0, LOW_SUN_GLOBAL)
		lc *= lerpf(1.0, lerpf(LOW_SUN_GLINT, 1.0, smoothstep(URBAN_SUN_LO, URBAN_SUN_HI, sd.y)), urb_l)
	_set_global("gta_light_col", RenderingServer.GLOBAL_VAR_TYPE_VEC3, lc)
	var amb := vec("light_natural_amb_down_col") * v("light_natural_amb_down_intensity") * HDR_SCALE * AMB_SCALE
	_set_global("gta_amb_down", RenderingServer.GLOBAL_VAR_TYPE_VEC3, amb + art_d)
	# step 2 round 13: at night (sun below ~7 deg) the sea's sky term x WATER_REFLECT_NIGHT_K (the pier 23:00 sea
	# glowed teal towards the horizon where the game's is near black)
	var wr := lerpf(WATER_REFLECT_LOW_K, WATER_REFLECT_K, smoothstep(0.1, 0.35, sd.y)) * lerpf(1.0, WATER_REFLECT_NIGHT_K, clampf(-sd.y * 8.0, 0.0, 1.0))
	_set_global("gta_water_tune", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(wr, WATER_GLINT_K, WATER_BODY_K * lerpf(1.0, WATER_BODY_NIGHT_K, clampf(-sd.y * 8.0, 0.0, 1.0)), WATER_SWELL))
	# step 2 round 13: the sky's glow around the sun for the sea's reflection (the sky shader's corona and mie in the
	# sun colour); the sea mirrored only the timecycle's zenith / horizon colours, so at 19:30 it stayed cool blue
	# where the game's is warm towards the sun (the reflection of the glowing sky)
	var sglow := vec("sky_sun_col") * v("sky_hdr", 32.0) * SKY_SCALE * WATER_SUN_GLOW_K * clampf(sd.y * 20.0 + 1.0, 0.0, 1.0) * (1.0 - smoothstep(0.1, 0.3, sd.y))
	_set_global("gta_sun_glow", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(sglow.x, sglow.y, sglow.z, WATER_SUN_GLOW_POW))
	_set_global("gta_water_params", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(
		v("water_reflection", 0.25), v("water_specular_intensity", 3.0), w.wind, float(tcy.param(w.cur, "RippleBumpiness", 0.42))))
	_set_global("gta_fountain4", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(FOUNTAIN_DAY_SKY, 1.0, FOUNTAIN_DAY_SCENE, 0.0))
	# distant / LOD lights: sprite size and brightness from the timecycle
	_set_global("gta_sprite_params", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(
		v("sprite_size", 1.0), v("sprite_brightness", 1.0) * pre_exposure, v("sprite_distant_light_twinkle", 0.0), v("lodlight_range_mult", 1.0)))
	if absf(h - _last_hour) > 0.25:
		_last_hour = h
		var be := bearing_elevation(sd)
		print("[env] %02d:%02d %s->%s %.2f sun %.0f/%.0f light %s x%.2f exposure %.2f night %.2f wet %.2f snow %.2f" % [
			int(h), int(fposmod(h * 60.0, 60.0)), w.cur, w.nxt, w.blend, be.x, be.y,
			"sun" if sd.y > 0.0 else "moon", sun.light_energy, pre_exposure, night, w.wetness, w.snow_cover])

func _sky_p3(n: String, def := Vector3.ZERO) -> Vector3:
	var x: Variant = sky_mat.get_shader_parameter(n)
	if x is Vector3:
		return x
	if x is Color:
		return Vector3(x.r, x.g, x.b)
	return def

func _sky_pf(n: String, def := 0.0) -> float:
	var x: Variant = sky_mat.get_shader_parameter(n)
	return float(x) if x != null else def

## step 2 round 21: quest_sky's colour at the horizon (elevation 0) in the camera's horizontal view direction, from the
## sky material's own parameters (the azimuth gradient x sky HDR, the haze, the open-sky lift, the city glow band; the sun's
## glow is the water's gta_sun_glow). The far sea blends into it (gta_sea_horizon)
func _sky_at_horizon() -> Vector3:
	if sky_mat == null:
		return Vector3.ZERO
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var f := Vector3(0.0, 0.0, -1.0)
	if cam:
		f = -cam.global_transform.basis.z
	var dxz := Vector2(f.x, f.z)
	dxz = dxz.normalized() if dxz.length() > 1e-4 else Vector2(0.0, -1.0)
	var ed := _sky_p3("east_dir", Vector3(1.0, 0.0, 0.0))
	var ew := dxz.dot(Vector2(ed.x, ed.z).normalized()) * 0.5 + 0.5
	var atp := _sky_pf("azimuth_transition_position", 0.5)
	var aw := _sky_p3("azimuth_west_col")
	var at := _sky_p3("azimuth_transition_col")
	var ae := _sky_p3("azimuth_east_col")
	var az := aw.lerp(at, ew / maxf(atp, 1e-3)) if ew < atp else at.lerp(ae, (ew - atp) / maxf(1.0 - atp, 1e-3))
	var c := az * _sky_pf("sky_hdr", 1.0) * _sky_p3("day_tint", Vector3.ONE)
	var hh := _sky_pf("haze_height", 0.0)
	if hh > 0.0:
		var fp: Variant = global_value("gta_fog_params")
		var hp: Variant = global_value("gta_haze_params")
		var fk: float = (fp as Vector4).x if fp is Vector4 else 0.0
		var L := hh / 0.02
		var fa := 1.0 - exp(-fk * L)
		var sdir := _sky_p3("sun_dir", Vector3.UP).normalized()
		var sa := pow(maxf(Vector3(dxz.x, 0.0, dxz.y).dot(sdir), 0.0), (hp as Vector4).w if hp is Vector4 else 8.0)
		var fe: Vector3 = global_value("gta_fog_east_col") if global_value("gta_fog_east_col") is Vector3 else Vector3.ZERO
		var fc0: Vector3 = global_value("gta_fog_col") if global_value("gta_fog_col") is Vector3 else Vector3.ZERO
		c = c.lerp(fe.lerp(fc0, sa), fa)
	c *= _sky_pf("open_mult", 1.0)
	var hdk: Variant = sky_mat.get_shader_parameter("horizon_dark")
	if hdk is Vector4:
		var h4: Vector4 = hdk
		c *= Vector3.ONE.lerp(Vector3(h4.x, h4.y, h4.z), h4.w)
	var gd: Variant = sky_mat.get_shader_parameter("city_glow_dir")
	var gside := 1.0
	if gd is Vector4:
		var g4: Vector4 = gd
		gside = lerpf(1.0, smoothstep(-1.0, 0.0, dxz.dot(Vector2(g4.x, g4.z))), g4.w)
	var band: Variant = sky_mat.get_shader_parameter("city_glow_band")
	var bx: float = (band as Vector2).x if band is Vector2 else 0.0
	c += _sky_p3("city_glow") * (0.5 + bx * gside)
	return c

## 1 inside the [start, end) hour window (wrapping midnight), fading over `fade` hours.
static func _window(h: float, start: float, end: float, fade: float) -> float:
	var on_t := fposmod(h - start, 24.0)
	var len := fposmod(end - start, 24.0)
	if on_t <= len:
		return clampf(minf(on_t, len - on_t) / maxf(fade, 1e-3), 0.0, 1.0)
	return 0.0

# -- lightning ---------------------------------------------------------------

## vfxlightningsettings.xml: a strike starts with probability
## 1/lightningOccurranceChance per 1/30 s while the weather has Lightning;
## a burst sequence of BurstSeqCount flashes (BurstDuration min..max, intensity
## BurstIntensity min..max / max) lights the scene through the "lightning"
## timecycle modifier, a shadowless directional light (LightColor) from a
## random direction, and a cloud burst in the sky.
## Wet ground reflects the street (round 5): the critics' "puddles are flat
## stains, no reflections" (rounds 3-4). The radiance map holds only the
## ambient hemisphere, so wet surfaces had nothing to mirror. While the ground
## is wet a ReflectionProbe around the camera (box-projected, re-rendered after
## WET_PROBE_STEP m of travel) gives the map materials' low-roughness wet
## specular the buildings and lights. Quest budget: one 6-face probe render
## per WET_PROBE_STEP m, only in wet weather (QC_WET_PROBE=0 turns it off).
const WET_PROBE_STEP := 8.0
const WET_SETTLE := [0.3, 1.5, 4.0, 8.0]
var _wet_t := 0.0
var _wet_next := 0
var _wet_frames := 0
var _wet_key := ""
var _wet_probe: ReflectionProbe
var _wet_probe_at := Vector3.INF

func _update_wet_probe() -> void:
	var on: bool = weather.wetness > 0.15 and not inside and OS.get_environment("QC_WET_PROBE") != "0" and VehicleReflections.level() > 0
	if not on:
		if _wet_probe:
			_wet_probe.visible = false
		return
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	if _wet_probe == null:
		_wet_probe = ReflectionProbe.new()
		_wet_probe.name = "WetProbe"
		_wet_probe.update_mode = ReflectionProbe.UPDATE_ONCE
		_wet_probe.box_projection = true
		_wet_probe.size = Vector3(160, 60, 160)
		_wet_probe.max_distance = 600.0
		_wet_probe.ambient_mode = ReflectionProbe.AMBIENT_DISABLED
		_wet_probe.cull_mask = 0xFFFFF & ~(1 << 18) & ~(1 << 15)   # not the vehicles' own layer (1 << 15: the player's lit vehicle, VehicleHeadlight)
		add_child(_wet_probe)
	_wet_probe.visible = true
	var p := cam.global_position
	if p.distance_to(_wet_probe_at) > WET_PROBE_STEP:
		_wet_probe_at = p
		_wet_probe.global_position = p + Vector3(0, 2.0, 0)
		_wet_probe.origin_offset = Vector3.ZERO
		_wet_t = 0.0
		_wet_next = 0
	# and when the weather or the quarter hour changes (same place, new light)
	var key := "%s|%d" % [weather.cur, int(weather.hour() * 4.0)]
	if key != _wet_key:
		_wet_key = key
		_wet_t = 0.0
		_wet_next = 0
	# round 6c: an UPDATE_ONCE probe does not re-render by itself (setting its
	# size to itself did nothing): UPDATE_ALWAYS for two frames, at WET_SETTLE s
	# after each move, as the streamed street arrives (it had rendered once, at
	# creation, before the street loaded: puddles mirrored an empty scene)
	_wet_t += get_process_delta_time()
	if _wet_frames > 0:
		_wet_frames -= 1
		if _wet_frames == 0:
			_wet_probe.update_mode = ReflectionProbe.UPDATE_ONCE
	elif _wet_next < WET_SETTLE.size() and _wet_t >= float(WET_SETTLE[_wet_next]):
		_wet_next += 1
		_wet_probe.update_mode = ReflectionProbe.UPDATE_ALWAYS
		# perf round 8: one frame of UPDATE_ALWAYS queues the probe and Godot then renders it one face per frame
		# (back to UPDATE_ONCE before it renders); two frames rendered all six faces at once and then again
		_wet_frames = 1 if VehicleReflections.progressive else 2

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("environment", Time.get_ticks_usec() - t0)

## perf round 3: the directional light for the vertex-lit cut-outs' sun terms (quest_cutout GTA_CUT_VSUN): its
## direction (towards it, world) and linear colour x energy as Godot passes it to light() (LIGHT_COLOR / PI)
## Environment round 10-26: terrain sun shadows for the low sun (converter gta5/terrainshadow.py, env pack
## terrain_shadow.bin: per slice hour the map's "shadow height" on a 32 m grid; the map shaders take the sun's diffuse
## back out under it, gta_tshadow.gdshaderinc). The game's evening frames have whole valleys in the hills' shadow (its
## cascades reach kilometres at a low sun); ours drew none past 250 m (normal: none at all): the dusk_hills 18:00 / 19:00
## near ground +1.0..+1.9 EV over the game's. TSH_K: strength (0: off), TSH_SOFT: the penumbra band (m).
## QC_TERRAIN_SHADOW=<path> reads another file (fitting runs), =0 none.
const TSH_PATH := "res://gamedata/env/terrain_shadow.bin"
var TSH_K := 1.0
var TSH_SOFT := 12.0
var TSH_BIAS := 15.0   # fitted: 0 / 15 / 30 m -> dusk_hills 19:00 MAE 24.3, 28.2 / 21.7, 22.0 / 21.3, 21.7
var _tsh_head := {}
var _tsh_data := PackedByteArray()
var _tsh_off := 0
var _tsh_tex := {}   # slice index -> ImageTexture (the two in use)
var _tsh_pair := Vector2i(-1, -1)
var _tsh_loaded := false

func _tsh_load() -> void:
	_tsh_loaded = true
	var path := OS.get_environment("QC_TERRAIN_SHADOW") if OS.has_environment("QC_TERRAIN_SHADOW") and not OS.has_feature("template") else TSH_PATH
	if path == "0" or not FileAccess.file_exists(path):
		return
	var raw := FileAccess.get_file_as_bytes(path)
	if raw.size() < 8 or raw.slice(0, 4).get_string_from_ascii() != "QTSH":
		push_warning("[env] terrain shadow: not a QTSH file: " + path)
		return
	var n := raw.decode_u32(4)
	var head = JSON.parse_string(raw.slice(8, 8 + n).get_string_from_utf8())
	if not head is Dictionary:
		return
	_tsh_head = head
	_tsh_data = raw
	_tsh_off = 8 + n
	var cell := float(head["cell"])
	_set_global("gta_tsh_grid", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(float(head["x0"]), float(head["z0"]),
		1.0 / (float(head["w"]) * cell), 1.0 / (float(head["h"]) * cell)))
	print("[env] terrain shadow: %d x %d cells of %.0f m, %d slices (%s)" % [int(head["w"]), int(head["h"]), cell, (head["hours"] as Array).size(), path])

func _tsh_texture(i: int) -> Texture2D:
	if _tsh_tex.has(i):
		return _tsh_tex[i]
	var w := int(_tsh_head["w"])
	var h := int(_tsh_head["h"])
	var sz := w * h * 2
	var img := Image.create_from_data(w, h, false, Image.FORMAT_RH, _tsh_data.slice(_tsh_off + i * sz, _tsh_off + (i + 1) * sz))
	var t := ImageTexture.create_from_image(img)
	_tsh_tex[i] = t
	return t

func _update_tshadow() -> void:
	if not _tsh_loaded:
		_tsh_load()
	var k := 0.0
	var a := -1
	var b := -1
	var fr := 0.0
	if not _tsh_head.is_empty() and TSH_K > 0.0 and not inside and sun_bearing_elevation.is_empty() and sun_direction().y > 0.0:
		var hs: Array = _tsh_head["hours"]
		var h := fmod(hour + SUN_HOUR_OFFSET, 24.0)
		for i in range(hs.size() - 1):
			var h0 := float(hs[i])
			var h1 := float(hs[i + 1])
			if h >= h0 and h <= h1 and h1 - h0 < 0.5:
				a = i
				b = i + 1
				fr = (h - h0) / maxf(h1 - h0, 1e-3)
				break
		if a >= 0:
			k = TSH_K
		else:
			# within half a slice step outside a run of slices: the nearest one, fading out
			for i in hs.size():
				var d := absf(h - float(hs[i]))
				if d < 0.25:
					a = i
					b = i
					k = TSH_K * (1.0 - d / 0.25)
					break
	# as the sun's own shadow (shadow_opacity = the weather's sun visibility): under a closed deck there is little to
	# shade (Legion 18:00 snow: at full strength 14.1 / 19.5 -> 15.1 / 20.9 MAE, the plaza in the blocks' shadow)
	k *= clampf(sun_visibility(), 0.0, 1.0)
	if k <= 0.0:
		_set_global("gta_tsh_k", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4.ZERO)
		return
	if _tsh_pair != Vector2i(a, b):
		for key in _tsh_tex.keys():
			if key != a and key != b:
				_tsh_tex.erase(key)
		_set_global("gta_tsh_a", RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, _tsh_texture(a))
		_set_global("gta_tsh_b", RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, _tsh_texture(b))
		_tsh_pair = Vector2i(a, b)
	# with a sun shadow map (low / high) its range shades; the terrain map takes over past it
	var near := sun.directional_shadow_max_distance if sun and sun.shadow_enabled else 0.0
	_set_global("gta_tsh_k", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(fr, k, TSH_SOFT, near))
	_set_global("gta_tsh_bias", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, TSH_BIAS)

func _update_sun_vlit() -> void:
	if sun == null:
		return
	_update_tshadow()
	var on := sun.is_visible_in_tree()
	var c := sun.light_color.srgb_to_linear() * (sun.light_energy if on else 0.0)
	_set_global("gta_sun_vdir", RenderingServer.GLOBAL_VAR_TYPE_VEC3, sun.global_transform.basis.z.normalized())
	_set_global("gta_sun_vcol", RenderingServer.GLOBAL_VAR_TYPE_VEC3, Vector3(c.r, c.g, c.b))

func _process_body(delta: float) -> void:
	if weather == null:
		return
	# step 1 round 28: foliage wind (quest_cutout / quest_grass gta_wind): the weather's wind strength, a fixed heading,
	# the time from the world clock (game minutes x 2 = the real seconds at the game's 30x clock): a capture at a
	# frozen world time is deterministic, and the trees move as the clock runs
	# (step 1 round 29: the heading and gusting speed from quest_weather; WIND_HEADING_DEG >= 0 pins the heading)
	var wh := deg_to_rad(WIND_HEADING_DEG if WIND_HEADING_DEG >= 0.0 else float(weather.wind_heading))
	_set_global("gta_wind", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(sin(wh), -cos(wh), clampf(float(weather.wind_now) * WIND_K, 0.0, 1.0), fmod(float(weather.game_minutes) * 2.0, 3600.0)))
	_set_global("gta_wind2", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(WIND_AMP, WIND_FLUTTER, WIND_LOD_K, WIND_GRASS_AMP))
	_update_sun_vlit()
	_update_wet_probe()
	if _lens_mat and not tc.is_empty():
		_update_flare(sun_direction())
	var lt: Dictionary = timecycle.doc.get("lightning", {})
	if _flash_t < 0.0 and weather.lightning > 0.0:
		var chance := float(lt.get("lightningOccurranceChance", 200.0))
		if _rng.randf() < weather.lightning * delta * 30.0 / maxf(chance, 1.0):
			_start_flash(lt)
	if _flash_t >= 0.0:
		_flash_t += delta
		var s := _flash_strength()
		_flash.visible = s > 0.0
		_flash.light_energy = s * float(lt.get("DirectionalBurstSettings.BurstIntensityMax", 8.0)) * HDR_SCALE * LIGHT_PI * 4.0 * pre_exposure
		sky_mat.set_shader_parameter("flash_col", _flash.light_color.srgb_to_linear() * s * 2.0)
		if _flash_t > _flash_seq[-1][1]:
			_flash_t = -1.0
			_flash.visible = false
			sky_mat.set_shader_parameter("flash_col", Vector3.ZERO)
		_on_frame()

func _start_flash(lt: Dictionary) -> void:
	var n := int(lt.get("DirectionalBurstSettings.BurstSeqCount", 7))
	var dmin := float(lt.get("DirectionalBurstSettings.BurstDurationMin", 0.05))
	var dmax := float(lt.get("DirectionalBurstSettings.BurstDurationMax", 0.15))
	var imin := float(lt.get("DirectionalBurstSettings.BurstIntensityMin", 0.1))
	var imax := float(lt.get("DirectionalBurstSettings.BurstIntensityMax", 8.0))
	_flash_seq.clear()
	var t := 0.0
	for i in n:
		var d := _rng.randf_range(dmin, dmax)
		_flash_seq.append([t, t + d, _rng.randf_range(imin, imax) / imax])
		t += d + _rng.randf_range(0.0, dmax)
	var az := _rng.randf_range(-PI, PI)
	var el := deg_to_rad(_rng.randf_range(float(lt.get("DirectionalBurstSettings.RootOrbitYVarianceMin", 50.0)),
		float(lt.get("DirectionalBurstSettings.RootOrbitYVarianceMax", 60.0))))
	_flash_dir = Vector3(sin(az) * cos(el), sin(el), cos(az) * cos(el))
	var c := str(lt.get("CloudBurstSettings.LightColor", "0xFFA1D3FF"))
	var argb := c.hex_to_int()
	_flash.light_color = Color8((argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF)
	_flash.look_at_from_position(Vector3.ZERO, -_flash_dir, Vector3.UP)
	sky_mat.set_shader_parameter("flash_dir", _flash_dir)
	_flash_t = 0.0
	print("[env] lightning: %d bursts over %.2f s" % [n, t])

## Strike / test hook (e.g. a capture forcing a flash).
func strike() -> void:
	_start_flash(timecycle.doc.get("lightning", {}))

func _flash_strength() -> float:
	if _flash_t < 0.0:
		return 0.0
	for b in _flash_seq:
		if _flash_t >= b[0] and _flash_t <= b[1]:
			var k: float = (_flash_t - float(b[0])) / maxf(b[1] - b[0], 1e-3)
			return float(b[2]) * (1.0 - k * k)
	return 0.0
