extends Node3D
## The map's own light sources at night (converter/environment.py ->
## gamedata/env/lights.bin: every LOD light of the island, from the
## lodlights / distlodlights ymaps: position, direction, colour, intensity,
## falloff, cone, hour flags, street-light flag, size category).
##
## Budget (FORMATS.md "Environment / Lights"):
##   * real lights: the nearest MAX_SPOT spot and MAX_OMNI omni lights that
##     are on at this hour, within REAL_RADIUS, no shadows, re-picked every
##     0.25 s and faded by distance (no pops). The Mobile renderer shades at
##     most 8 omni + 8 spot lights per mesh; merged map meshes are 64 m.
##   * everything else: one point sprite per light (graphics.ytd
##     distant_light), one mesh per 4 km tile (about 12 tiles island-wide,
##     1 draw call each), switched by the lights' own hour flags in the shader.
## Hours: each light's own flags (bit h = on at hour h); street lights carry
## 20:00 -> 06:00 like visualsettings distantlights.streetLightHourStart/End.

const LIGHTS_BIN := "res://gamedata/env/lights.bin"
const F := 17
## step 2 round 19: the HD drawables' own lights (converter/environment.py --stage hdlights): per lights.bin light
## (same order) the CLightAttr of the HD entity light at its position (91 % of the island's lights): 0 matched,
## 1 corona size (m), 2 corona intensity, 3 corona z bias, 4 time flags, 5 intensity, 6 falloff, 7 falloff exponent,
## 8 / 9 cone inner / outer, 10 / 11 flags, 12 match distance, 13 the entity's lodDist
const LIGHTS_HD_BIN := "res://gamedata/env/lights_hd.bin"
const HF := 14
## the LOD light's corona byte is ~8 x the HD corona intensity (23,000 matched lights; 0 where the HD corona size is 0)
## and lights.bin holds byte / 32: an HD corona intensity x this is in lights.bin's corona units (CORONA_K's fit)
const HD_CORONA_UNITS := 0.25
const TILE := 4096.0
const CELL := 128.0
var MAX_SPOT := 8
## real spot slots lent to the player's vehicle headlight (VehicleHeadlight: the real light count stays MAX_SPOT)
var reserved_spots := 0
## night lights round 1: the most slots head lights may hold (the player's + the nearest traffic's: TrafficCoronas
## TRAFFIC_HEADLIGHTS; INFERRED 3, the game lights the road with nearby cars' lamps)
var MAX_HEADLIGHT_SPOTS := 3
## the player's head light holds a slot (VehicleHeadlight): the spot anchor's per-mesh slot is kept free then
var player_headlight := false
var MAX_OMNI := 4
const REAL_RADIUS := 90.0
const SPRITE_SHADER := preload("res://scripts/world/shaders/quest_light_sprite.gdshader")
const POOL_SHADER := preload("res://scripts/world/shaders/quest_light_pool.gdshader")
## light pools on the ground: the nearest MAX_POOLS lights that are on, within
## POOL_RADIUS, one additive card each laid on the collision floor (one
## MultiMesh draw call); brightness POOL_K x intensity x exposure / (1 + h^2 / 20)
var MAX_POOLS := 64
const POOL_RADIUS := 70.0
var POOL_K := 0.0018   # round 5: 0.0025 -> 0.0018 (Vespucci / Del Perro night 1-1.5 EV over)
## corona brightness (GTA corona HDR -> our pre-exposed output; fitted on the
## 23:00 / 03:00 Legion and the Vespucci / pier night references)
var CORONA_K := 2.0   # step 2 round 13: 1 -> 2 (critic env r14: the night lamp coronas at Vespucci and the pier were missing; night rows +0.002 to +0.006 SSIM)
## step 2 round 11: a power on the corona texture's falloff (1 = as drawn; >1 a tighter, crisper halo). Left at 1:
## at the pier 23:00 the game's lamp coronas are brighter in the core (252 against our 150-225) and keep a 70-85
## halo out to 14 px; 1.6 made ours smaller still (36 at 6 px against the game's 134)
var CORONA_POW := 1.8   # step 2 round 16: 1 -> 1.8 (critic env r17: the pier 23:00 lamps' wide yellow halos, the game's tight white glows)
## step 2 round 15: the corona intensity of omni lights whose LOD light has none (0 = none, as before).
## step 2 round 19: only for lights without an HD match (lights_hd.bin): the Del Perro pier's lamp heads (lights.bin
## 5223-5226) carry their own CLightAttr corona (size 0.5 m, intensity 0.1), which their LOD byte rounds to 0
var CORONA_FALLBACK := 0.22
## step 2 round 19: matched lights draw their HD corona (own size x misc.coronas.sizeScaleGlobal, own intensity) while
## their entity is drawn (its lodDist x this; the game's HD light exists with its entity), the LOD corona beyond
## (lodlight.corona.size, the LOD byte). 0 = LOD coronas everywhere (round 18)
var CORONA_HD := 1.0
## step 2 round 16: the corona's colour goes white where its core saturates (x this per unit of core level)
var CORONA_WHITE := 0.5   # env round 24: 1.5 -> 0.5 with SPRITE_COL_LINEAR
## env round 23 (pack row 4): the sprites' colour taken as linear like the real lights' (LIGHT_COL_LINEAR); QC_TUNE key
var SPRITE_COL_LINEAR := true   # env round 24: on, with CORONA_WHITE 1.5 -> 0.5 (Legion 23:00 far sodium lamps: halo mean 82,54,51 -> 82,61,49, core top 221,185,168 -> 221,199,161; game 87,63,42 / 249,225,115)
## step 2 round 17: the lamp halo drawn with every corona / distant light (quest_light_sprite `halo`): amplitude per unit
## of light intensity x 1e-3 (x sprite brightness x pre-exposure), e-folding radius (px at 990 lines), fade-out distance
## (m), amplitude cap. The night references' lamp heads carry a soft halo of a near constant screen size (their bloom on
## the coronas: linear 1 / 0.45 / 0.13 / 0.07 at 0 / 4 / 8 / 10 px, at 20 to 150 m); ours had a 4 px core and nothing
## around it (critic env r18 item 1). Bloom stays off on the Quest: this is a few ALU per sprite pixel.
var HALO_K := 1.0
var HALO_E := 3.7   # step 2 round 18: 2.5 -> 3.7 with HALO_POW 1.5, HALO_MAX 3 -> 1.8, HALO_FAR 700 -> 250 m (lead check: large fuzzy blobs on every lamp, the shore lights at the pier haloed)
var HALO_FAR := 250.0
var HALO_MAX := 1.8
## step 2 round 18: the halo's shape exp(-(r / HALO_E) ^ HALO_POW) (1 = round 17's exponential, whose long tail drew
## large fuzzy blobs; the references' lamp heads fall as a stretched exponential, power ~1.5: Vespucci far lamps
## linear 1 / 0.72 / 0.37 / 0.16 / 0.056 / 0.018 at 0 / 2 / 4 / 6 / 8 / 10 px over the background)
var HALO_POW := 1.5
## step 2 round 19: the halo per light from its own corona (lights_hd.bin): weight = HALO_HD_MIX x HALO_CORONA_K x the
## HD corona intensity (0 where the HD corona size is 0: no corona, no bloom) + (1 - HALO_HD_MIX) x the light's
## intensity (round 17's rule, kept for unmatched lights). HALO_CORONA_K 32: a corona of intensity 1 haloes like a
## round-18 lamp of intensity 32 (the street lamps' own pair)
var HALO_HD_MIX := 1.0
var HALO_CORONA_K := 32.0
## step 2 round 18: spot lights' coronas (and their halo) x a direction term: 1 inside the cone, falling to 0 outside
## it, blended to 1 with the distance over visualsettings misc.coronas.dir.mult.fadeoff.start / .dist (30 / 80 m; the
## semantics INFERRED from the key names and the Vespucci 23:00 frame: the near double lamp head 25 m away, seen from
## outside its downward cone, is dull (99-121) while the same lamps at 50-150 m are bright points)
var CORONA_DIR_K := 1.0
var _corona_dir_fade := Vector2(30.0, 80.0)
## step 2 round 19: the hours are the HD lights' own CLightAttr time flags where matched (lights_hd.bin), the LOD
## light's otherwise. The round 15 / 16 LIGHT_HOUR_LEAD (spots read 0.5 h ahead, then 0) is gone: the HD flags of
## Legion's uplights, washers and fountain lights equal their LOD flags (20:00 -> 06:00), so nothing lights at 19:30
## (the bulbs seen lit in that frame are emissive). Island-wide 878 matched lights differ, all HD 0xf0003f (20:00 ->
## 05:59) against LOD 0xe0007f / 0xe0001f / 0xffffff
## distantlights.sizeMin x sizeUpscale (px at 1080 lines), scaled to the viewport
var _distant_min_px := 12.0
## pools: colour pulled towards its grey by this (the references' lamp pools
## read near white; ours were yellow-orange), radius cap (m)
var POOL_DESAT := 0.45
var POOL_MAX_R := 4.5
## uplights (fountain / facade floor lights): their raking spill on the plaza
## (23:00 / 03:00 Legion references: bright fans around the fountain)
var UPLIGHT_K := 0.7
## GTA light intensity -> Godot energy: the environment's HDR scale (as the
## sun, 0.028 x pi) / 4; GTA's light falloff is steeper than Godot's (its
## falloffExponent), so the pools are matched in brightness at mid range
## the light colour taken as linear (Godot's light_color is sRGB)
var LIGHT_COL_LINEAR := true   # round 6e: Vespucci 23:00 lamp area B/R 0.35 -> 0.50 (the game 0.66)
var ENERGY_SCALE := 0.028 * PI / 4.0 * 0.45   # round 6e: x0.6 -> x0.45 (pool cards no longer double the real lights; Vespucci 23:00 lamp area 1.3x the game's at 0.6); round 5: x0.6 (the Del Perro pier lamp's cone 1 EV over the reference)

var weather: Node
var env: Node
var data := PackedFloat32Array()
var count := 0
var hd := PackedFloat32Array()   ## lights_hd.bin (empty: not exported)
var hd_matched := 0
var _grid := {}      # Vector2i -> PackedInt32Array
var _spots: Array[SpotLight3D] = []
var _omnis: Array[OmniLight3D] = []
var _sprite_mat: ShaderMaterial
var _sprite_nodes: Array[MeshInstance3D] = []
var _t := 0.0
var real_on := 0
var pools_on := 0
var _pool_mm: MultiMesh
var _ground := {}   # light index -> floor y under / at the light (NAN = none)
## light volumes (round 6e, quest_light_volume.gdshader): the lights that are on
## within VOL_RADIUS, beyond the real ones, up to MAX_VOLUMES, drawn as
## additive spheres that light the scene from the depth buffer (not bound by
## the Mobile renderer's 8 + 8 lights per mesh). Energy as the real lights
## (ENERGY_SCALE x exposure) x VOL_K (fitted on the 23:00 Legion reference).
const VOL_SHADER := preload("res://scripts/world/shaders/quest_light_volume.gdshader")
var MAX_VOLUMES := 128
const VOL_RADIUS := 80.0
var VOL_K := 1.2   # step 2 round 15: 0.6 -> 1.2 (Legion 23:00 cubes and pillars under their uplights 37 / 11 against the game's 54 / 30). step 2 round 13: 0.35 -> 0.6 (critic env r14: the pillar uplights did not wash up the pillars; Legion 23:00 SSIM +0.004 with CORONA_K 2)   # round 6e: at 1.0 the Legion 23:00 palms and pillar bases glowed (palms 24,43,55 vs the game 27,27,33); refit with the night ambient
## the volume's albedo estimate: the screen colour over the ambient it was lit by
## (gta_amb_down x VOL_AMB_K), capped; 0 = the old flat VOL_ALBEDO x chroma (round 6e)
## step 2 round 12: the volumes' attenuation with the light's own falloff exponent (quest_light_volume cw_k)
var VOL_CW_FALLOFF := 1.0
var VOL_AMB_K := 0.5   # Legion 23:00: at 1.0 the plaza ring lost its light (27 vs the game's 37), at 0.25 the left palm read neon again
var volumes_on := 0
## step 2 round 10: the far tier of the volumes (see _update_volumes): up to FAR_VOLUMES lights
## beyond VOL_RADIUS out to their category's visualsettings lodlight.*.range, at most FAR_RADIUS m
var FAR_VOLUMES := 384   # high; the low preset 64 (_build_volumes); 48 spent every slot on the street lamps and left the WISDAHL capsules out
var FAR_RADIUS := 250.0
var _lod_range := [250.0, 750.0, 2500.0]
var far_on := 0
## a capsule LOD light's length = its decoded extent field x this (dt1_22_sign_01: 17.1 / 7.75)
var CAPSULE_EXTENT_K := 2.2
## step 2 round 11: the capsule's half length is capped (m). Two pier capsules (lights.bin 5288 / 5342, range 1 m,
## extent field 31.75 = the byte's top end) became 70 m strips: the "huge hard white pool" across the far pier deck
## at 23:00 (critic r11) that the reference does not have. 9 m keeps the one fitted pair (WISDAHL, 8.5 m)
var CAPSULE_MAX_HALF := 9.0
## step 2 round 21: the capsule volumes' energy x this. Critic env r20, Legion 23:00: the WISDAHL neon a solid salmon bar with
## unreadable letters; with the volumes off the letters read red on the dark panel as in the game's frame, whose panel keeps a
## faint red glow (sign box mean 116,78,74)
var CAPSULE_K := 0.3
## step 2 round 21: the corona core's size cap (px at 990 lines). Critic env r20, Legion 23:00: white floodlight blobs on the
## hotel facade (HD coronas of 1-2 m at ~100 m, 15-20 px) where the game's are small points
var CORONA_MAX_PX := 14.0
## lights from other sources drawn as volumes too (quest_interiors: a streamed
## interior's props' lights beyond its real ones), as dictionaries with the
## interiors.json light fields (pos, dir, colour, intensity, falloff,
## cone_inner, cone_outer, type) plus "energy" (already in our units, before
## exposure). Ranked with the map's lights.
var extra_lights: Array = []
var _vol_mm: MultiMesh
var _vol_mi: MultiMeshInstance3D
## GPU round (low preset): in full daylight (the sun 0.2 or more over the horizon: the volumes' day factor at 1, the map
## lamps drawn at 5 %) and with no interior light among them, the volumes are hidden instead of drawn at 5 %. Their
## shader reads the depth and screen textures, and one such material in view makes Godot's Mobile renderer split the
## frame into separate opaque / transparent / tonemap passes (each eye pixel stored and reloaded on the Quest's tiled
## GPU, and Meta's subsampled foveation turned off): every daytime frame on the presets with volumes paid that. QC_TUNE key.
var VOL_DAY_OFF := true
## an empty volume set hidden (QC_TUNE key; see _update_volumes)
var VOL_EMPTY_HIDE := true
var vol_day_hidden := false
var _vol_mat: ShaderMaterial
var _real_ids := {}
var sprite_tiles := 0

## Pre-baked night lighting (FORMATS "Pre-baked night lighting", converter gta5/bakedlights.py): the static map's
## units carry the light of the fixed map lights per vertex (CUSTOM3); `baked_lights.bin` in the pack root (one byte per
## lights.bin light, 1 = baked into every static unit it reaches) names them. While the bake is live those lights are
## not shaded on the map again (no pool or volume; a real light still lights the peds, vehicles and anything else not
## on the map's layers: BAKED_LIGHT_MASK); the map shaders scale the bake by gta_baked_lights: per hour
## class (A 0xF0003F, B 0xE0007F, C always) on / off by the hour x ENERGY_SCALE x VOL_K x pre-exposure x the day fade
## (the light volumes' model, which the bake follows). Wet ground (rain) falls back to the live lights: the bake has
## no specular, and the lamps' glints on wet roads are the real lights'. QC_BAKED_LIGHTS=0 turns the bake off (A/B);
## QC_BAKED_LIGHTS_BIN=<res path> reads another list (desktop test packs through QC_RES_OVERRIDE).
const BAKED_BIN := "res://gamedata/quest/baked_lights.bin"
const BAKED_CLASS_MASKS := [0xF0003F, 0xE0007F, 0xFFFFFF]
## wetness above which the live lights take over (quest_weather.wetness)
const BAKED_WET_MAX := 0.05
## a baked light's real light: every render layer but the map units' (1 and streamer.ROOM_LAYER); peds (layer 1 +
## PED_LAYER) and vehicles (VEHICLE_LAYER) keep it
const BAKED_LIGHT_MASK := 0xFFFFF & ~(1 | (1 << 16))
var baked := PackedByteArray()
var baked_count := 0
var baked_live := false
## Interiors round 2 (FORMATS "Interiors round 2: baked interior lights"): baked_interiors.json beside baked_lights.bin
## names the sealed interiors (every room's modifier takes all daylight away) whose units carry their own lights
## (CUSTOM3 a = 255). The shaders scale those vertices by gta_baked_lights.w = INTERIOR_BAKE_K x pre-exposure: always
## on (the sealed rule keeps such lamps on at every hour), no day fade, wet or dry; quest_interiors then shades those
## lights live only on peds and vehicles (BAKED_LIGHT_MASK) and draws no volumes for them. INTERIOR_BAKE_K: the
## exterior bake's scale (ENERGY_SCALE x VOL_K, one light model) x INTERIOR_BAKE_FIT (fitted on the dt1_05 car park).
## FITTED (interiors round 2, dt1_05 car park 12:00 / 21:00 on normal, the light meter counting the bake): 12 / 25 / 40 /
## 60 / 120 -> MAE 25.5 / 22.2 / 20.7 / 21.3 / 27.2; 40 brings the ceiling and walls to the game's (+0.1..+0.7 EV, were
## +1.6..+2.2), the floor stays -1.5 EV under it (between the spots our light model leaves gaps the game's floor has not)
var INTERIOR_BAKE_FIT := 40.0
var baked_interiors := {}   # interior id ("name#n") -> its light count
## (StoryLayers.ROOT + this: the story layers' baked interiors)
const STORY_BAKED_INTERIORS := "/baked_interiors.json"

func interior_bake_k() -> float:
	return ENERGY_SCALE * VOL_K * INTERIOR_BAKE_FIT

## Whether interior `id`'s lights are baked into its units (and so must not light the map live again).
func interior_baked(id: String) -> bool:
	return baked_interiors.has(id)

func _load_baked() -> void:
	if OS.get_environment("QC_BAKED_LIGHTS") == "0":
		return
	var path := OS.get_environment("QC_BAKED_LIGHTS_BIN") if OS.has_environment("QC_BAKED_LIGHTS_BIN") else BAKED_BIN
	var ipath := path.get_base_dir().path_join("baked_interiors.json")
	if FileAccess.file_exists(ipath) and OS.get_environment("QC_BAKED_INTERIORS") != "0":
		var d = JSON.parse_string(FileAccess.get_file_as_string(ipath))
		if d is Dictionary and d.get("interiors") is Dictionary:
			baked_interiors = d["interiors"]
	# story-state interiors (10-30): the story layers' pack bakes its interiors' lights the same way (ids "<mlo>#s<n>")
	if FileAccess.file_exists(StoryLayers.ROOT + STORY_BAKED_INTERIORS) and OS.get_environment("QC_BAKED_INTERIORS") != "0":
		var ds = JSON.parse_string(FileAccess.get_file_as_string(StoryLayers.ROOT + STORY_BAKED_INTERIORS))
		if ds is Dictionary and ds.get("interiors") is Dictionary:
			baked_interiors.merge(ds["interiors"])
	if not FileAccess.file_exists(path):
		return
	var b := FileAccess.get_file_as_bytes(path)
	if b.size() != count:
		push_warning("quest_lights: %s has %d lights, lights.bin %d: ignored" % [path, b.size(), count])
		return
	baked = b
	for i in count:
		baked_count += 1 if baked[i] != 0 else 0

## Whether light i is drawn by the static map's bake now (then not shaded live).
func _is_baked(i: int) -> bool:
	return baked_live and i >= 0 and i < baked.size() and baked[i] != 0

func _update_baked(hour: float) -> void:
	var on := not baked.is_empty() and weather != null and float(weather.get("wetness")) <= BAKED_WET_MAX
	baked_live = on
	var v := Vector4.ZERO
	if on:
		var pe: float = env.pre_exposure if env else 1.0
		var day: float = clampf(env.sun_direction().y * 5.0, 0.0, 1.0) if env else 0.0
		var k := ENERGY_SCALE * VOL_K * pe * (1.0 - 0.95 * day)
		var hb := int(floor(hour)) % 24
		v = Vector4(k if (BAKED_CLASS_MASKS[0] >> hb) & 1 else 0.0, k if (BAKED_CLASS_MASKS[1] >> hb) & 1 else 0.0,
			k if (BAKED_CLASS_MASKS[2] >> hb) & 1 else 0.0, 1.0)
	# the sealed interiors' own lights (a = 255 vertices): on whenever the bake is loaded, wet or dry, day or night
	v.w = interior_bake_k() * (env.pre_exposure if env else 1.0) if not baked_interiors.is_empty() else 0.0
	RenderingServer.global_shader_parameter_set("gta_baked_lights", v)

func _ready() -> void:
	add_to_group(&"quest_lights")   # (BreakableProps finds the lamps of the posts it breaks)
	# calibration runs: QC_TUNE keys that name a property here (POOL_K, ...)
	var tune = JSON.parse_string(OS.get_environment("QC_TUNE")) if not OS.get_environment("QC_TUNE").is_empty() else null
	if tune is Dictionary:
		for k in tune:
			if k in self:
				set(k, tune[k])
	# perf round 72 on High (4), track B (a visible option, off by default): `--night-lights=<k>` (0..1) keeps k of the
	# real spot / omni lights, the ground pools and the light volumes (the nearest / strongest first, as picked)
	var nk := LaunchGuard.num(OS.get_cmdline_user_args() + LaunchGuard.file_args(), "--night-lights=", 1.0, 0.0, 1.0)
	if nk < 1.0:
		MAX_SPOT = roundi(MAX_SPOT * nk)
		MAX_OMNI = roundi(MAX_OMNI * nk)
		MAX_POOLS = roundi(MAX_POOLS * nk)
		MAX_VOLUMES = roundi(MAX_VOLUMES * nk)
		FAR_VOLUMES = roundi(FAR_VOLUMES * nk)
	if not FileAccess.file_exists(LIGHTS_BIN):
		push_warning("quest_lights: %s missing" % LIGHTS_BIN)
		return
	data = FileAccess.get_file_as_bytes(LIGHTS_BIN).to_float32_array()
	count = data.size() / F
	_load_hd()
	_load_baked()
	for i in count:
		var k := Vector2i(int(floor(data[i * F] / CELL)), int(floor(data[i * F + 2] / CELL)))
		if not _grid.has(k):
			_grid[k] = PackedInt32Array()
		_grid[k].append(i)
	for i in MAX_SPOT:
		var s := SpotLight3D.new()
		s.shadow_enabled = false
		s.visible = false
		add_child(s)
		_spots.append(s)
	for i in MAX_OMNI:
		var o := OmniLight3D.new()
		o.shadow_enabled = false
		o.visible = false
		add_child(o)
		_omnis.append(o)
	_build_anchors()
	_build_sprites()
	_build_pools()
	_build_volumes()
	print("[lights] %d map lights (%d with their HD light), %d sprite tiles, real lights %d spot + %d omni within %d m, %d baked into the map" % [count, hd_matched, sprite_tiles, MAX_SPOT, MAX_OMNI, REAL_RADIUS, baked_count])

## lights_hd.bin (index-aligned with lights.bin): the HD time flags replace the LOD ones in `data` (every reader,
## ptfx_manager's local lights too, then sees them)
func _load_hd() -> void:
	if not FileAccess.file_exists(LIGHTS_HD_BIN) or OS.get_environment("QC_NO_HD_LIGHTS") == "1":
		push_warning("quest_lights: %s missing: LOD corona / hours only" % LIGHTS_HD_BIN)
		return
	var h := FileAccess.get_file_as_bytes(LIGHTS_HD_BIN).to_float32_array()
	if h.size() != count * HF:
		push_warning("quest_lights: %s has %d lights, lights.bin %d: ignored" % [LIGHTS_HD_BIN, h.size() / HF, count])
		return
	hd = h
	var n := 0
	for i in count:
		if hd[i * HF] > 0.5:
			n += 1
			if hd[i * HF + 4] > 0.0:
				data[i * F + 15] = hd[i * HF + 4]
	hd_matched = n

func _build_sprites() -> void:
	_sprite_mat = ShaderMaterial.new()
	_sprite_mat.shader = SPRITE_SHADER
	var tex: Texture2D = env.texture("distant_light") if env and env.has_method("texture") else null
	if tex:
		_sprite_mat.set_shader_parameter("sprite_tex", tex)
	var tcy = weather.tc if weather else null
	if tcy:
		_sprite_mat.set_shader_parameter("size_world", tcy.vs("distantlights.size", 0.8))
		_sprite_mat.set_shader_parameter("brightness", tcy.vs("distantlights.streetlight.HDRIntensity", 2.0))
		_sprite_mat.set_shader_parameter("corona_range", Vector3(tcy.vs("lodlight.small.corona.range", 150.0),
			tcy.vs("lodlight.medium.corona.range", 180.0), tcy.vs("lodlight.large.corona.range", 1250.0)))
		_sprite_mat.set_shader_parameter("corona_size", tcy.vs("lodlight.corona.size", 2.0) * tcy.vs("misc.coronas.sizeScaleGlobal", 0.75))
		_sprite_mat.set_shader_parameter("corona_scale", tcy.vs("misc.coronas.intensityScaleGlobal", 0.5))
		_distant_min_px = tcy.vs("distantlights.sizeMin", 8.0) * tcy.vs("distantlights.sizeUpscale", 1.5)
		_corona_dir_fade = Vector2(tcy.vs("misc.coronas.dir.mult.fadeoff.start", 30.0), tcy.vs("misc.coronas.dir.mult.fadeoff.dist", 80.0))
	_sprite_mat.set_shader_parameter("corona_dir", Vector3(CORONA_DIR_K, _corona_dir_fade.x, maxf(_corona_dir_fade.y, 1.0)))
	_sprite_mat.set_shader_parameter("halo_pow", HALO_POW)
	_sprite_mat.set_shader_parameter("corona_k", CORONA_K)
	_sprite_mat.set_shader_parameter("corona_pow", CORONA_POW)
	var zb := Vector4(0.0, 0.35, 30.0, 0.1)
	var zn := Vector2(50.0, 500.0)
	if tcy:
		zb = Vector4(tcy.vs("misc.coronas.zBias.min", 0.0), tcy.vs("misc.coronas.zBias.max", 0.35), tcy.vs("misc.coronas.zBiasMultiplier", 30.0), tcy.vs("misc.coronas.zBias.fromFinalSizeMultiplier", 0.1))
		zn = Vector2(tcy.vs("misc.coronas.zBiasDistanceNear", 50.0), tcy.vs("misc.coronas.zBiasDistanceFar", 500.0))
	_sprite_mat.set_shader_parameter("zbias", zb)
	_sprite_mat.set_shader_parameter("zbias_dist", zn)
	_sprite_mat.set_shader_parameter("corona_size_scale", tcy.vs("misc.coronas.sizeScaleGlobal", 0.75) if tcy else 0.75)
	_sprite_mat.set_shader_parameter("corona_white", CORONA_WHITE)
	_sprite_mat.set_shader_parameter("col_linear", SPRITE_COL_LINEAR)
	_sprite_mat.set_shader_parameter("corona_max_px", CORONA_MAX_PX)
	# Night frame cost (11-12): points that would draw nothing are clipped in the vertex stage (quest_light_sprite cull_dim)
	_sprite_mat.set_shader_parameter("cull_dim", OS.get_environment("QC_OLD_SPRITE_CULL") != "1")
	# distantlights.sizeMin x sizeUpscale are px at 1080 lines: in the references' 990-line pixels
	_sprite_mat.set_shader_parameter("distant_min_px", _distant_min_px * 990.0 / 1080.0)
	_sprite_mat.set_shader_parameter("halo", Vector4(HALO_K * 1e-3, HALO_E, HALO_FAR, HALO_MAX))
	var ct: Texture2D = env.texture("corona") if env and env.has_method("texture") else null
	if ct:
		_sprite_mat.set_shader_parameter("corona_tex", ct)
	# per tile two meshes: lights on all day (0xFFFFFF) and timed ones; a mesh
	# whose lights are all off at this hour is hidden (no draw, no vertices)
	var tiles := {}
	_sprite_tile.resize(count)
	_sprite_tile.fill(-1)
	_sprite_vtx.resize(count)
	_sprite_vtx.fill(-1)
	for i in count:
		var always := 1 if int(data[i * F + 15]) == 0xFFFFFF else 0
		var k := Vector3i(int(floor(data[i * F] / TILE)), int(floor(data[i * F + 2] / TILE)), always)
		if not tiles.has(k):
			tiles[k] = PackedInt32Array()
		tiles[k].append(i)
	for k in tiles:
		var idx: PackedInt32Array = tiles[k]
		var n := idx.size()
		var pos := PackedVector3Array()
		pos.resize(n)
		var colr := PackedColorArray()
		colr.resize(n)
		var nrm := PackedVector3Array()
		nrm.resize(n)
		var cust := PackedFloat32Array()
		cust.resize(n * 4)
		var cust1 := PackedFloat32Array()
		cust1.resize(n * 4)
		var cust2 := PackedFloat32Array()
		cust2.resize(n * 4)
		var mn := Vector3.INF
		var mx := -Vector3.INF
		var hours_union := 0
		for j in n:
			var b := idx[j] * F
			var p := Vector3(data[b], data[b + 1], data[b + 2])
			pos[j] = p
			_sprite_tile[idx[j]] = _sprite_nodes.size()   # (this tile's node is appended below)
			_sprite_vtx[idx[j]] = j
			mn = mn.min(p)
			mx = mx.max(p)
			colr[j] = Color(data[b + 6], data[b + 7], data[b + 8], clampf(data[b + 9] / 64.0, 0.0, 1.0))
			cust[j * 4] = data[b + 15]
			hours_union |= int(data[b + 15])
			# (step 2 round 18: on spot lights y = 2 + cos(outer cone), the direction in NORMAL: the corona's direction term;
			# round 19: the HD light's own outer cone where matched: within 0.6 deg of the LOD byte's for 95 % of the spots)
			var spot := ((int(data[b + 16]) & 0xFF) >> 2 & 7) == 2
			var h := idx[j] * HF
			var matched := hd.size() > 0 and hd[h] > 0.5
			var cone_o: float = hd[h + 9] if matched and hd[h + 9] > 0.0 else data[b + 13]
			cust[j * 4 + 1] = 2.0 + cos(deg_to_rad(clampf(cone_o, 1.0, 179.0))) if spot else 0.0
			var dv := Vector3(data[b + 3], data[b + 4], data[b + 5])
			nrm[j] = dv.normalized() if dv.length_squared() > 1e-6 else Vector3.DOWN
			cust[j * 4 + 2] = floorf(data[b + 16] / 256.0)
			cust[j * 4 + 3] = data[b + 14]   # corona intensity
			# step 2 round 15: omni lamps whose LOD light carries no corona (the Del Perro pier's lamp heads, lights.bin
			# 5223-5226: corona byte 0) draw one at CORONA_FALLBACK; the game's halo there comes from the lamp drawable's own
			# light (CLightAttr corona), which our data does not carry (pack item)
			if not matched and data[b + 14] <= 0.0 and ((int(data[b + 16]) & 0xFF) >> 2 & 7) == 1:
				cust[j * 4 + 3] = CORONA_FALLBACK
			# step 2 round 19: CUSTOM1 = the HD corona (size m, intensity in lights.bin units, 0 where its size is 0), the
			# distance it is drawn to (the entity's lodDist x CORONA_HD; 0 = LOD corona only), its z bias (m)
			var hd_ci := 0.0
			if matched:
				hd_ci = hd[h + 2] * HD_CORONA_UNITS if hd[h + 1] > 0.0 else 0.0
				cust1[j * 4] = hd[h + 1]
				cust1[j * 4 + 1] = hd_ci
				cust1[j * 4 + 2] = maxf(hd[h + 13], 1.0) * CORONA_HD
				cust1[j * 4 + 3] = hd[h + 3]
			# CUSTOM2.x = the halo's weight (in light-intensity units, quest_light_sprite `halo`)
			var w_int := data[b + 9]
			cust2[j * 4] = lerpf(w_int, HALO_CORONA_K * hd_ci / HD_CORONA_UNITS, HALO_HD_MIX) if matched else w_int
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = pos
		arr[Mesh.ARRAY_COLOR] = colr
		arr[Mesh.ARRAY_NORMAL] = nrm
		arr[Mesh.ARRAY_CUSTOM0] = cust
		arr[Mesh.ARRAY_CUSTOM1] = cust1
		arr[Mesh.ARRAY_CUSTOM2] = cust2
		var fmt := (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT) 			| (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT)
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_POINTS, arr, [], {}, fmt)
		am.surface_set_material(0, _sprite_mat)
		am.custom_aabb = AABB(mn - Vector3.ONE, mx - mn + Vector3.ONE * 2.0)
		var mi := MeshInstance3D.new()
		mi.mesh = am
		mi.name = "LightSprites_%d_%d_%s" % [k.x, k.y, "day" if k.z == 1 else "timed"]
		mi.set_meta("hours", hours_union)
		_sprite_nodes.append(mi)
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
		add_child(mi)
		sprite_tiles += 1

func _build_pools() -> void:
	var m := ShaderMaterial.new()
	m.shader = POOL_SHADER
	var q := QuadMesh.new()
	q.size = Vector2(2, 2)
	q.orientation = PlaneMesh.FACE_Y
	q.material = m
	_pool_mm = MultiMesh.new()
	_pool_mm.transform_format = MultiMesh.TRANSFORM_3D
	_pool_mm.use_custom_data = true
	_pool_mm.mesh = q
	_pool_mm.instance_count = MAX_POOLS
	_pool_mm.visible_instance_count = 0
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = _pool_mm
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 16384.0
	mi.name = "LightPools"
	add_child(mi)

func _build_volumes() -> void:
	if OS.get_environment("QC_LIGHT_VOLUMES") == "0" or Quality.normal_or_lower(str(Engine.get_meta("quality", ""))):
		return
	if str(Engine.get_meta("quality", "ultra")) != "ultra" and not OS.get_environment("QC_TUNE").contains("FAR_VOLUMES"):
		FAR_VOLUMES = mini(FAR_VOLUMES, 64)
	var tcy = weather.tc if weather else null
	if tcy:
		_lod_range = [tcy.vs("lodlight.small.range", 250.0), tcy.vs("lodlight.medium.range", 750.0), tcy.vs("lodlight.large.range", 2500.0)]
	_vol_mat = ShaderMaterial.new()
	_vol_mat.shader = VOL_SHADER
	_vol_mat.set_shader_parameter("amb_k", VOL_AMB_K)
	_vol_mat.set_shader_parameter("cw_k", VOL_CW_FALLOFF)
	var s := SphereMesh.new()
	s.radius = 1.0
	s.height = 2.0
	s.radial_segments = 16
	s.rings = 8
	s.material = _vol_mat
	_vol_mm = MultiMesh.new()
	_vol_mm.transform_format = MultiMesh.TRANSFORM_3D
	_vol_mm.use_colors = true
	_vol_mm.use_custom_data = true
	_vol_mm.mesh = s
	_vol_mm.instance_count = MAX_VOLUMES + FAR_VOLUMES
	_vol_mm.visible_instance_count = 0
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = _vol_mm
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	mi.extra_cull_margin = 16384.0
	mi.name = "LightVolumes"
	add_child(mi)
	_vol_mi = mi

## The lights on now within VOL_RADIUS that are not real lights, strongest
## first by what they can light (as _pick_real), as volumes.
func _update_volumes(p: Vector3, hour: float) -> void:
	if _vol_mm == null:
		return
	var reach := int(ceil(VOL_RADIUS / CELL))
	var g := Vector2i(int(floor(p.x / CELL)), int(floor(p.z / CELL)))
	# GPU round (low): full daylight with no interior light in reach -> no volumes (VOL_DAY_OFF)
	vol_day_hidden = VOL_DAY_OFF and env != null and env.sun_direction().y >= 0.2 and not _extra_in_reach(p)
	if vol_day_hidden:
		_vol_mi.visible = false
		volumes_on = 0
		far_on = 0
		_vol_mm.visible_instance_count = 0
		return
	var cand := []
	for dx in range(-reach, reach + 1):
		for dz in range(-reach, reach + 1):
			for i in _grid.get(Vector2i(g.x + dx, g.y + dz), PackedInt32Array()):
				if _real_ids.has(i) or _is_baked(i):
					continue
				var b: int = i * F
				if not _lit(b, hour):
					continue
				var lp := Vector3(data[b], data[b + 1], data[b + 2])
				var d := p.distance_to(lp)
				var rng := maxf(data[b + 10], 0.5)
				if d > VOL_RADIUS + rng:
					continue
				cand.append([-data[b + 9] * minf(rng, 12.0) * minf(rng, 12.0) / (d * d + 4.0), i])
	for j in extra_lights.size():
		var l: Dictionary = extra_lights[j]
		var lp := Vector3(l["pos"][0], l["pos"][1], l["pos"][2])
		var d := p.distance_to(lp)
		var rng := maxf(float(l.get("falloff", 4.0)), 0.5)
		if d > VOL_RADIUS + rng:
			continue
		cand.append([-float(l.get("intensity", 1.0)) * minf(rng, 12.0) * minf(rng, 12.0) / (d * d + 4.0), -1 - j])
	cand.sort_custom(func(a, c): return a[0] < c[0])
	if cand.size() > MAX_VOLUMES:
		cand.resize(MAX_VOLUMES)
	# step 2 round 10: the far tier. GTA draws its LOD lights as lights out to visualsettings
	# lodlight.small / medium / large.range (250 / 750 / 2500 m), not only as coronas: the WISDAHL
	# sign's red glow at 138 m from Legion Square is its two capsule LOD lights on the red panel.
	# Lights between VOL_RADIUS and their category's range (capped at FAR_RADIUS: the Quest CPU pick)
	# that are on now, the FAR_VOLUMES strongest by what they light, as volumes too
	# not by day: the sun swamps them (the volumes are drawn at 5 % then) and the low preset paid ~0.3 ms for them
	if FAR_VOLUMES > 0 and (env == null or env.sun_direction().y < 0.2):
		var far := []
		var freach := int(ceil(FAR_RADIUS / CELL))
		for dx in range(-freach, freach + 1):
			for dz in range(-freach, freach + 1):
				for i in _grid.get(Vector2i(g.x + dx, g.y + dz), PackedInt32Array()):
					var b: int = i * F
					if not _lit(b, hour) or _is_baked(i):
						continue
					var lp := Vector3(data[b], data[b + 1], data[b + 2])
					var d := p.distance_to(lp)
					var rng := maxf(data[b + 10], 0.5)
					if d <= VOL_RADIUS + rng or d > minf(FAR_RADIUS, _lod_range[clampi(int(data[b + 16] / 256.0), 0, 2)]):
						continue
					if _cam_fwd != Vector3.ZERO and _cam_fwd.dot((lp - p) / d) < 0.3:
						continue   # behind / beside the view: lights nothing we see at this range
					far.append([-data[b + 9] * minf(rng, 12.0) * minf(rng, 12.0) / (d * d), i])
		far.sort_custom(func(a, c): return a[0] < c[0])
		if far.size() > FAR_VOLUMES:
			far.resize(FAR_VOLUMES)
		cand.append_array(far)
		far_on = far.size()
	var pe: float = env.pre_exposure if env else 1.0
	# by day the lamps are swamped (as the pools)
	var day: float = clampf(env.sun_direction().y * 5.0, 0.0, 1.0) if env else 0.0   # round 6e: by sun height only (under rain the sun's visibility is ~0 and the fountain's blue uplights lit the wet plaza at noon: critic r6e "blue puddle blobs")
	pe *= 1.0 - 0.95 * day
	var n := 0
	for c in cand:
		if n >= MAX_VOLUMES + FAR_VOLUMES:
			break
		var i: int = c[1]
		var pos: Vector3
		var rng: float
		var typ: int
		var dir: Vector3
		var col: Color
		var e: float
		var cone_o: float
		var cone_i: float
		if i >= 0:
			var b: int = i * F
			pos = Vector3(data[b], data[b + 1], data[b + 2])
			rng = maxf(data[b + 10], 0.5)
			typ = (int(data[b + 16]) & 0xFF) >> 2 & 7
			dir = Vector3(data[b + 3], data[b + 4], data[b + 5])
			col = Color(data[b + 6], data[b + 7], data[b + 8])
			e = data[b + 9] * ENERGY_SCALE * pe * VOL_K
			cone_o = data[b + 13]
			cone_i = data[b + 12]
		else:
			var l: Dictionary = extra_lights[-1 - i]
			pos = Vector3(l["pos"][0], l["pos"][1], l["pos"][2])
			rng = maxf(float(l.get("falloff", 4.0)), 0.5)
			typ = int(l.get("type", 1))
			dir = Vector3(l["dir"][0], l["dir"][1], l["dir"][2]) if l.has("dir") else Vector3.DOWN
			col = Color(l["colour"][0], l["colour"][1], l["colour"][2])
			# interior lights: lit by the interior's exposure (pre_exposure inside)
			e = float(l.get("energy", 0.0)) * (env.pre_exposure if env else 1.0) * VOL_K
			cone_o = float(l.get("cone_outer", 45.0))
			cone_i = float(l.get("cone_inner", 30.0))
		var cos_o := -2.0
		var cos_i := -2.0
		var vreach := rng
		if typ == 2 and dir.length() > 0.1:
			cos_o = cos(deg_to_rad(clampf(cone_o, 1.0, 89.0)))
			cos_i = cos(deg_to_rad(clampf(cone_i, 0.5, 88.0)))
		elif typ == 4 and i >= 0 and dir.length() > 0.1:
			# step 2 round 10: a capsule light (GTA light type 4: neon tubes, strip lights) lights
			# by the distance to its segment along the light's direction. The LOD field holds the
			# extent byte / 4 (environment.py); x CAPSULE_EXTENT_K = the drawable's own extent
			# (dt1_22_sign_01: CLightAttr extent 17.1 m, LOD 7.75). Flag: cos outer -3, half length in a
			cos_o = -3.0
			cos_i = minf(cone_o * CAPSULE_EXTENT_K * 0.5, CAPSULE_MAX_HALF)
			vreach = rng + cos_i
			e *= CAPSULE_K
		_vol_mm.set_instance_transform(n, Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * vreach), pos))
		_vol_mm.set_instance_color(n, Color(col.r * e, col.g * e, col.b * e, cos_i))
		var dn := dir.normalized() if dir.length() > 0.1 else Vector3.DOWN
		# step 2 round 12: the falloff exponent rides on the direction's length (1 + k; the shader normalizes it)
		dn *= 1.0 + (maxf(data[i * F + 11], 0.0) if i >= 0 else float(extra_lights[-1 - i].get("falloff_exponent", 0.0)))
		_vol_mm.set_instance_custom_data(n, Color(dn.x, dn.y, dn.z, cos_o))
		n += 1
	volumes_on = n
	_vol_mm.visible_instance_count = n
	# GPU round (low): an empty volume set is hidden too. Its material in the render list alone splits the frame into
	# separate passes (desktop proxy, 19:15 at Paleto Bay with no volume on: opaque / transparent / tonemap as three
	# passes, the transparent one 0.64 ms). With the pre-baked night lighting (every map light baked while dry) the
	# set is empty almost everywhere outdoors.
	_vol_mi.visible = n > 0 or not VOL_EMPTY_HIDE

## an interior's light (extra_lights, drawn at full strength by day) within the volumes' reach of p
func _extra_in_reach(p: Vector3) -> bool:
	for l in extra_lights:
		var lp := Vector3(l["pos"][0], l["pos"][1], l["pos"][2])
		if p.distance_to(lp) <= VOL_RADIUS + maxf(float((l as Dictionary).get("falloff", 4.0)), 0.5):
			return true
	return false

func _floor_at(i: int, from: Vector3) -> float:
	if _ground.has(i):
		return _ground[i]
	var space := get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(from + Vector3.UP * 0.3, from + Vector3.DOWN * 40.0)
	q.hit_back_faces = true
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return NAN   # collision not loaded here yet: try again next time
	_ground[i] = hit.position.y
	return hit.position.y

## Pools for the nearest lights that are on (downward lamps: their cone on
## the floor; uplights: a raking ellipse around their base).
func _update_pools(p: Vector3, hour: float) -> void:
	var reach := int(ceil(POOL_RADIUS / CELL))
	var g := Vector2i(int(floor(p.x / CELL)), int(floor(p.z / CELL)))
	var cand := []
	for dx in range(-reach, reach + 1):
		for dz in range(-reach, reach + 1):
			for i in _grid.get(Vector2i(g.x + dx, g.y + dz), PackedInt32Array()):
				var b: int = i * F
				if not _lit(b, hour):
					continue
				var d := p.distance_to(Vector3(data[b], data[b + 1], data[b + 2]))
				if d < POOL_RADIUS:
					cand.append([d, i])
	cand.sort_custom(func(a, c): return a[0] < c[0])
	var pe: float = env.pre_exposure if env else 1.0
	# by day the sun swamps the lamps' pools (the game's lights are on, unseen)
	var day: float = clampf(env.sun_direction().y * 5.0, 0.0, 1.0) if env else 0.0   # round 6e: by sun height only (under rain the sun's visibility is ~0 and the fountain's blue uplights lit the wet plaza at noon: critic r6e "blue puddle blobs")
	pe *= 1.0 - 0.95 * day
	var n := 0
	for c in cand:
		if n >= MAX_POOLS:
			break
		var i: int = c[1]
		# round 6e: a light that is a real light, or drawn as a light volume,
		# already lights its floor; its card doubled it (Vespucci 23:00: the lamp
		# area 1.9x the game's, 1.35x without the cards)
		# (pre-baked night lighting: a baked lamp's pool stays only over a floor its bake cannot sample: flag 2)
		if _is_baked(i):
			if baked[i] == 1:
				continue
		elif _real_ids.has(i) or _vol_mm != null:
			continue
		var b: int = i * F
		var pos := Vector3(data[b], data[b + 1], data[b + 2])
		var dir := Vector3(data[b + 3], data[b + 4], data[b + 5])
		var gy := _floor_at(i, pos)
		if is_nan(gy):
			continue
		var h := maxf(pos.y - gy, 0.0)
		var rng := maxf(data[b + 10], 0.5)
		var cone := deg_to_rad(clampf(data[b + 13], 5.0, 85.0))
		var centre := Vector3(pos.x, gy + 0.03, pos.z)
		var rx: float
		var rz: float
		var along := Vector3(dir.x, 0.0, dir.z)
		if dir.y < -0.3:
			# a lamp shining down: its cone where it meets the floor
			if h > rng:
				continue
			# round 6b: wider (6 -> 9 m): the game's sodium pools spread along the
			# pavement and the road (23:00 traffic / Legion references)
			rx = clampf(h * tan(cone), 0.6, minf(rng * 0.6, 9.0))
			rz = rx
			if along.length() > 0.05:
				centre += along.normalized() * minf(h * along.length() / -dir.y, rng * 0.5)
		elif dir.y > 0.3:
			# an uplight at floor level: its spill rakes across the ground
			# (round 6e: lit by the light volumes when they are on; the cards
			# were the critics' "white ovals that light nothing")
			if h > 1.5 or _vol_mm != null:
				continue
			rx = minf(rng * 0.12, 1.2)
			rz = rx * (2.5 if along.length() > 0.05 else 1.6)
			if along.length() > 0.05:
				centre += along.normalized() * rz * 0.6
		else:
			if h > rng:
				continue
			rx = minf(rng * 0.5, maxf(h, 0.6))
			rz = rx
		var fwd := along.normalized() if along.length() > 0.05 else Vector3.FORWARD
		var right := fwd.cross(Vector3.UP).normalized()
		var pb := Basis(right * rx, Vector3.UP, -fwd * rz)
		var col := Color(data[b + 6], data[b + 7], data[b + 8])
		var e := data[b + 9] * POOL_K * pe / (1.0 + h * h / 20.0) * (UPLIGHT_K if dir.y > 0.3 else 1.0)
		_pool_mm.set_instance_transform(n, Transform3D(pb, centre))
		_pool_mm.set_instance_custom_data(n, Color(col.r * col.r * e, col.g * col.g * e, col.b * col.b * e, clampf(data[b + 11] / 32.0, 0.5, 4.0)))
		n += 1
	pools_on = n
	_pool_mm.visible_instance_count = n

## Sprite meshes drawn now (shown and in the camera frustum) and their points.
func sprite_stats(cam: Camera3D) -> Dictionary:
	var meshes := 0
	var points := 0
	var planes := XrView.frustum(cam) if cam else []
	for mi in _sprite_nodes:
		if not mi.is_visible_in_tree():
			continue
		var ab: AABB = mi.get_aabb()
		var inside := true
		for pl in planes:
			var c := ab.get_center()
			var r := ab.size.length() * 0.5
			if pl.distance_to(c) > r:
				inside = false
				break
		if inside:
			meshes += 1
			points += mi.mesh.surface_get_array_len(0)
	return {"meshes": meshes, "points": points}

## Anchor lights (stability round 2, the night stalls): one omni and one spot light, on at night, energy ~0,
## reaching every mesh around the camera. Godot's Mobile renderer specialises each material's pipeline on
## whether the instance has omni / spot lights at all; as the real lights were re-picked (every 0.25 s) meshes
## went from none to some, and each new (material, lights) pipeline compiled on the render thread: 200-1700 ms
## "render" frames at night (desktop proxy, Grove Street 23:00 Low: worst 1702 ms, mean frame 59 ms; without real
## lights 62 / 26 ms). With the anchors every mesh always has both kinds, so only the lit variants are used,
## and they compile with the material at load. They add nothing to the image (energy 1e-4 x the pre-exposure).
## QC_NO_LIGHT_ANCHORS=1 turns them off.
const ANCHOR_RANGE := 3000.0
## GPU round (low): the anchors' reach (m; QC_TUNE key, 0 = ANCHOR_RANGE). A mesh only needs the lit variant where a
## real light can reach it (the map's real lights within REAL_RADIUS and their ranges, the head lamps, the interiors'
## lamps near the camera); over 3 km every distant LOD unit ran the omni and spot loops for nothing from 19:00.
var ANCHOR_REACH := 0.0
## Night frame cost (11-12): the anchors' default reach is ANCHOR_NEAR m, not ANCHOR_RANGE. The real lights that light
## the map are the player's head lamp, the interiors' lamps and the script / weapon lights near the camera (the map's
## own lamps are baked: their real lights skip the map's layers); over 3 km the anchors made every LOD unit in view run
## an omni and a spot loop (per vertex on Normal) at night for nothing. A mesh beyond the reach that a real light still
## reaches takes the lit variant as before the anchors. The anchors are black: the image is the same by construction.
## QC_OLD_ANCHOR_REACH=1: 3 km, as before.
const ANCHOR_NEAR := 160.0
static var OLD_ANCHOR_REACH := OS.get_environment("QC_OLD_ANCHOR_REACH") == "1"

func _anchor_reach() -> float:
	if ANCHOR_REACH > 0.0:
		return ANCHOR_REACH
	return ANCHOR_RANGE if OLD_ANCHOR_REACH else ANCHOR_NEAR

## (night_cost_probe) the reach the anchors take by default
func anchor_near_reach() -> float:
	return ANCHOR_NEAR
const ANCHOR_ON_H := 19.0
const ANCHOR_OFF_H := 7.0
var _anchors: Array[Light3D] = []

## Night frame cost, part 2 (11-13, headset session sV, the user's settings at 22:00): with the engine's merged light
## variants on (patch 0026, project setting rendering/rendering_device/vulkan/qc_merge_single_light_variants) the
## anchors are no longer built. Their 160 m still made every near vertex run two light loops: night freeway with them
## 56-58 % of frames on the 45 cadence, App GPU 26.8 ms; without them 89-90 %, 22.1-22.8 ms. The [spike] lines with
## pipeline compiles were as many without them (27-37 a drive) as with them (32-40), and the worst frames no longer
## (156-356 ms against 316-375). The anchors' image is black, so nothing changes on screen.
## QC_OLD_LIGHT_ANCHORS=1: the anchors again (at their 160 m reach). QC_NO_LIGHT_ANCHORS=1 still turns them off.
static var OLD_LIGHT_ANCHORS := OS.get_environment("QC_OLD_LIGHT_ANCHORS") == "1"

func _build_anchors() -> void:
	if OS.get_environment("QC_NO_LIGHT_ANCHORS") == "1" or not OLD_LIGHT_ANCHORS:
		return
	var o := OmniLight3D.new()
	o.omni_range = _anchor_reach()
	var s := SpotLight3D.new()
	s.spot_range = _anchor_reach()
	s.spot_angle = 89.0
	s.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
	for l: Light3D in [o, s]:
		l.name = "LightAnchor"
		l.shadow_enabled = false
		l.light_energy = 1e-4
		l.light_specular = 0.0
		l.light_color = Color.BLACK
		add_child(l)
		_anchors.append(l)

## spot anchors lit now (each holds a per-mesh spot slot)
func _anchor_spots() -> int:
	var n := 0
	for l in _anchors:
		if l is SpotLight3D and l.visible:
			n += 1
	return n

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("lights", Time.get_ticks_usec() - t0)

func _process_body(delta: float) -> void:
	if count == 0 or weather == null:
		return
	_t += delta
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	# the spot anchor above the camera pointing down covers everything around; the omni at the camera. On from
	# ANCHOR_ON_H to ANCHOR_OFF_H only (the street lights' 20:00 -> 06:00 with an hour's margin): by day they
	# cost the desktop proxy up to ~1-2 ms of GPU (two more light loops on every surface) for no real light;
	# turning on at 19:00 compiles the lit variants once (a single stall at dusk instead of hundreds at night)
	var hn: float = weather.hour()
	var anchors_on := hn >= ANCHOR_ON_H or hn < ANCHOR_OFF_H
	for l in _anchors:
		l.visible = anchors_on
		l.global_position = cam.global_position + (Vector3.UP * (_anchor_reach() * 0.5) if l is SpotLight3D else Vector3.ZERO)
	# night lights round 1: the sprites' pixel sizes are in the references' pixels (990 lines at fov 50), scaled in the
	# shader by the rendered view's own pixels per radian (VIEWPORT_SIZE, PROJECTION_MATRIX: per eye on the headset)
	# GPU round (low): the 0.25 s update is spread over three frames (real lights, then pools, then volumes), so the
	# frame where the dusk turns many lights on at once carries a third of it (the 10-26 drive: `lights` 54 ms in one
	# frame at 19:09 on the headset). QC_TUNE LIGHTS_SPREAD false: all in one frame as before.
	# main-thread round 5b (11-11, user OK 11-11): each of the update's three passes waits for a lighter frame under
	# the frame budget, 3 frames at most each (FrameBudget, LOW): a lamp's real light, pool or volume can come on or go
	# up to 9 frames (0.2 s at 45 fps) later than the 0.25 s tick had it. QC_OLD_LIGHT_BUDGET=1: on its tick, as before.
	if not OLD_LIGHT_BUDGET and (_phase > 0 or _t >= 0.25):
		var job: StringName = PASS_JOBS[clampi(_phase, 0, 2)]   # (a job each: each asks on the tick's clock)
		# freeway main thread (11-12): under lasting pressure the pass is handed to the frame's end (FrameBudget.slack:
		# run in a frame that has the time, within the same 3 frames). QC_OLD_BUDGET_SLACK=1: asked here, as before.
		if FrameBudget.slack(job, FrameBudget.LOW, 3, _slack_pass):
			return
		if not FrameBudget.allow(job, FrameBudget.LOW, 3):
			return
		_pass_body(cam)
		FrameBudget.done(job)
		return
	_pass_body(cam)

static var OLD_LIGHT_BUDGET := OS.get_environment("QC_OLD_LIGHT_BUDGET") == "1"
const PASS_JOBS: Array[StringName] = [&"lights.real", &"lights.pools", &"lights.volumes"]

## (the frame's end) the pass that was due, with the camera of now
func _slack_pass() -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam == null or count == 0 or weather == null:
		return
	var t0 := Time.get_ticks_usec()
	_pass_body(cam)
	FrameProbe.add("lights", Time.get_ticks_usec() - t0)

func _pass_body(cam: Camera3D) -> void:
	if _phase > 0:
		var hp: float = weather.hour()
		if _phase == 1:
			_update_pools(cam.global_position, hp)
			_phase = 2 if LIGHTS_SPREAD else 0
			if not LIGHTS_SPREAD:
				_update_volumes(cam.global_position, hp)
		else:
			_update_volumes(cam.global_position, hp)
			_phase = 0
		return
	if _t < 0.25:
		return
	_t = 0.0
	var h: float = weather.hour()
	var hb := int(floor(h)) % 24
	for mi in _sprite_nodes:
		var u: int = mi.get_meta("hours")
		mi.visible = ((u >> hb) & 1) == 1 or ((u >> ((hb + 1) % 24)) & 1) == 1 and fposmod(h, 1.0) > 0.8
	_cam_fwd = -cam.global_transform.basis.z
	_update_baked(h)
	# (more lamps out than the shaders' list: the nearest again once the camera has moved on)
	if _off.size() > SHOT_MAX and not OLD_LAMPS and cam.global_position.distance_to(_shot_at) > 64.0:
		_update_shot_list()
	_pick_real(cam.global_position, h)
	if LIGHTS_SPREAD:
		_phase = 1
	else:
		_update_pools(cam.global_position, h)
		_update_volumes(cam.global_position, h)

## Whether the light at data offset b is on at this hour by its own hour flags (the HD light's where matched).
func _lit(b: int, hour: float) -> bool:
	if not _off.is_empty() and _off.has(b / F):
		return false
	var hb := int(floor(hour)) % 24
	return ((int(data[b + 15]) >> hb) & 1) == 1

## World physics round (BreakableProps): a lamp whose post a car broke, or whose glass was shot out (lights round
## 11-07), stays dark until the prop is put back: its real light, pool and volume; its corona / distant sprite (the
## vertex's hour flags in its tile's sprite mesh set to 0: the shader keeps it off); and its share of the map's
## pre-baked light (the map shaders' gta_shot_lights list, nearest SHOT_MAX lamps that are out). QC_OLD_LAMPS=1: only
## the real light, pool and volume, as before (the sprite and the bake stay lit).
var _off := {}   ## light index -> true
var OLD_LAMPS := OS.get_environment("QC_OLD_LAMPS") == "1"
func set_light_off(i: int, off: bool) -> void:
	if i < 0 or i >= count:
		return
	if off:
		if _off.has(i):
			return
		_off[i] = true
	else:
		if not _off.has(i):
			return
		_off.erase(i)
	if OLD_LAMPS:
		return
	_set_sprite_off(i, off)
	_update_shot_list()

func is_light_off(i: int) -> bool:
	return _off.has(i)

## light index -> its sprite tile (index in _sprite_nodes) and vertex (_build_sprites; -1 none)
var _sprite_tile := PackedInt32Array()
var _sprite_vtx := PackedInt32Array()

## The light's point in its tile's sprite mesh: CUSTOM0.x (its hour flags) 0 while it is off (the sprite shader draws
## a point only in its hours), its own flags back when it is on (one 4-byte write to the vertex's attribute buffer).
func _set_sprite_off(i: int, off: bool) -> void:
	if i >= _sprite_tile.size() or _sprite_tile[i] < 0:
		return
	var mi: MeshInstance3D = _sprite_nodes[_sprite_tile[i]]
	var am := mi.mesh as ArrayMesh
	if am == null:
		return
	var fmt := am.surface_get_format(0)
	var n := am.surface_get_array_len(0)
	var stride := RenderingServer.mesh_surface_get_format_attribute_stride(fmt, n)
	var off0 := RenderingServer.mesh_surface_get_format_offset(fmt, n, Mesh.ARRAY_CUSTOM0)
	var v := PackedFloat32Array([0.0 if off else data[i * F + 15]]).to_byte_array()
	RenderingServer.mesh_surface_update_attribute_region(am.get_rid(), 0, _sprite_vtx[i] * stride + off0, v)

## lights round 11-07: the map shaders' list of lamps that are out (gta_shot_lights.gdshaderinc), nearest first
const SHOT_MAX := 32
static var _shot_img: Image
static var _shot_tex: ImageTexture
var _shot_at := Vector3.INF   ## the camera position the list was picked for

func _update_shot_list() -> void:
	if _shot_img == null:
		_shot_img = Image.create(SHOT_MAX, 1, false, Image.FORMAT_RGBAF)
		_shot_tex = ImageTexture.create_from_image(_shot_img)
	var cam := get_viewport().get_camera_3d() if is_inside_tree() and get_viewport() else null
	var at := cam.global_position if cam else Vector3.ZERO
	_shot_at = at
	# (only lamps baked into the map: the dimming takes a share of the bake away)
	var ids: Array = _off.keys().filter(func(x) -> bool: return int(x) < baked.size() and baked[int(x)] != 0)
	if ids.size() > SHOT_MAX:
		ids.sort_custom(func(a, b) -> bool:
			return at.distance_squared_to(Vector3(data[int(a) * F], data[int(a) * F + 1], data[int(a) * F + 2])) \
				< at.distance_squared_to(Vector3(data[int(b) * F], data[int(b) * F + 1], data[int(b) * F + 2])))
	var box := AABB()
	var r_max := 0.0
	for k in SHOT_MAX:
		if k < ids.size():
			var b := int(ids[k]) * F
			var p := Vector3(data[b], data[b + 1], data[b + 2])
			var rng := clampf(data[b + 10], 1.0, 40.0)
			_shot_img.set_pixel(k, 0, Color(p.x, p.y, p.z, rng))
			box = AABB(p, Vector3.ZERO) if k == 0 else box.expand(p)
			r_max = maxf(r_max, rng)
		else:
			_shot_img.set_pixel(k, 0, Color(0, 0, 0, 0))
	_shot_tex.update(_shot_img)
	var r := box.size.length() * 0.5 + r_max if not ids.is_empty() else 0.0
	var c := box.get_center()
	BreakableProps._set_global(&"gta_shot_tex", RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, _shot_tex)
	BreakableProps._set_global(&"gta_shot_box", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(c.x, c.y, c.z, r))

## The light indices within r m of p.
func lights_near(p: Vector3, r: float) -> PackedInt32Array:
	var out := PackedInt32Array()
	var reach := int(ceil(r / CELL))
	var g := Vector2i(int(floor(p.x / CELL)), int(floor(p.z / CELL)))
	for dx in range(-reach, reach + 1):
		for dz in range(-reach, reach + 1):
			for i in _grid.get(Vector2i(g.x + dx, g.y + dz), PackedInt32Array()):
				var b: int = i * F
				if p.distance_to(Vector3(data[b], data[b + 1], data[b + 2])) <= r:
					out.append(i)
	return out

## GPU round (low): the 0.25 s light update spread over frames (see _process_body); QC_TUNE key
var LIGHTS_SPREAD := true
var _phase := 0
## the camera's forward direction at the last pick (Vector3.ZERO before the first)
var _cam_fwd := Vector3.ZERO

## The lights that light most in view now become real (shadowless) lights.
func _pick_real(p: Vector3, hour: float) -> void:
	var reach := int(ceil(REAL_RADIUS / CELL))
	var g := Vector2i(int(floor(p.x / CELL)), int(floor(p.z / CELL)))
	var cand_s := []
	var cand_o := []
	for dx in range(-reach, reach + 1):
		for dz in range(-reach, reach + 1):
			for i in _grid.get(Vector2i(g.x + dx, g.y + dz), PackedInt32Array()):
				var b: int = i * F
				if not _lit(b, hour):
					continue
				var lp := Vector3(data[b], data[b + 1], data[b + 2])
				var d := p.distance_to(lp)
				if d > REAL_RADIUS:
					continue
				var typ := (int(data[b + 16]) & 0xFF) >> 2 & 7
				# round 6c: ranked by what the light can light in view, not by
				# distance: intensity x reach^2 / distance^2, x0.25 behind the
				# camera. Nearest-first spent all 8 spots at Legion on 2 m floor
				# lights (drawn as pool cards anyway) and left the pillar washers
				# (intensity 32, 10 m) dark (critics: "uplights light nothing")
				var lreach := minf(maxf(data[b + 10], 0.5), 12.0)
				var score := data[b + 9] * lreach * lreach / (d * d + 4.0)
				if _cam_fwd != Vector3.ZERO and _cam_fwd.dot((lp - p).normalized()) < 0.2 and d > lreach:
					score *= 0.25
				if typ == 2:
					cand_s.append([-score, i, d])
				else:
					cand_o.append([-score, i, d])
	cand_s.sort_custom(func(a, b): return a[0] < b[0])
	cand_o.sort_custom(func(a, b): return a[0] < b[0])
	real_on = 0
	_real_ids.clear()
	# (the player's headlight holds reserved_spots of the slots: VehicleHeadlight)
	# night lights round 1: the spot anchor (on at night) is a spot light on every mesh too: the Mobile renderer keeps 8
	# spot lights per mesh and drops the rest in no set order, so 8 map spots + the anchor dropped one at random per
	# mesh (the player's headlight among them: the 10-23 "no beam on the road"). The anchor's slot is kept free while
	# the player's head light is on only (the map spot given up is drawn as a light volume instead: kept free always,
	# or for the traffic's lamps too, the desktop proxy's night GPU went +0.3-0.7 ms with the population on)
	var n_spot := maxi(MAX_SPOT - reserved_spots - (_anchor_spots() if player_headlight else 0), 0)
	for k in n_spot:
		if k < cand_s.size():
			_real_ids[cand_s[k][1]] = true
	for k in MAX_OMNI:
		if k < cand_o.size():
			_real_ids[cand_o[k][1]] = true
	for k in MAX_SPOT:
		var s := _spots[k]
		if k < cand_s.size() and k < n_spot:
			_setup_light(s, cand_s[k][1], cand_s[k][2])
			real_on += 1
		else:
			s.visible = false
	for k in MAX_OMNI:
		var o := _omnis[k]
		if k < cand_o.size():
			_setup_light(o, cand_o[k][1], cand_o[k][2])
			real_on += 1
		else:
			o.visible = false

func _setup_light(l: Light3D, i: int, d: float) -> void:
	var b := i * F
	var pos := Vector3(data[b], data[b + 1], data[b + 2])
	var lc := Color(data[b + 6], data[b + 7], data[b + 8])
	l.light_color = lc.linear_to_srgb() if LIGHT_COL_LINEAR else lc
	var fade := clampf((REAL_RADIUS - d) / (REAL_RADIUS * 0.3), 0.0, 1.0)
	l.light_energy = data[b + 9] * ENERGY_SCALE * fade * (env.pre_exposure if env else 1.0)
	l.light_specular = 0.5
	var rng := maxf(data[b + 10], 0.5)
	if l is SpotLight3D:
		var s := l as SpotLight3D
		s.spot_range = rng
		s.spot_angle = clampf(data[b + 13], 1.0, 89.0)
		s.spot_angle_attenuation = clampf(1.0 - data[b + 12] / maxf(data[b + 13], 1.0), 0.05, 1.0)
		s.spot_attenuation = 2.0
	else:
		var o := l as OmniLight3D
		o.omni_range = rng
		o.omni_attenuation = 2.0
	var dir := Vector3(data[b + 3], data[b + 4], data[b + 5])
	if dir.length() < 0.1:
		dir = Vector3.DOWN
	l.light_cull_mask = BAKED_LIGHT_MASK if _is_baked(i) else 0xFFFFF
	l.global_position = pos
	var up := Vector3.UP if absf(dir.normalized().y) < 0.99 else Vector3.FORWARD
	l.look_at(pos + dir, up)
	l.visible = l.light_energy > 0.001
