extends Node3D
## The Quest world: mounts the game-data pack (on the headset), builds the
## timecycle environment with the Quest budget and the cell streamer, and
## places the player rig at the pack's spawn (Legion Square).
## Started by main.gd with `-- --world=quest`.
##
## Desktop controls on top of the player rig: F toggles fly (WASD along the
## view, Space up, C down, Shift x5); M (headset: left menu button) opens the
## fast-travel menu (scripts/world/quest_travel.gd). `--spawn=<landmark>`
## starts at a landmark (manifest "landmarks": spawn + the fidelity poses).
## The rig walks on the game's own collision streamed with the HD sub-chunks;
## it is held in place until that is in.

const Streamer := preload("res://scripts/world/streamer.gd")
const QuestEnv := preload("res://scripts/world/quest_environment.gd")
const BoatDeckGuard := preload("res://scripts/vehicles/boat_deck.gd")   ## boats round 2: the floor guard leaves a rig on a deck alone
## where the pack is looked for (pushed with adb, see FORMATS.md)
const PACK_CANDIDATES := [
	"user://questcity_gamedata.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_gamedata.pck",
]
## a delta pack (build_quest_pack.py --delta: what changed since the full
## pack, e.g. the distant rings' reduced textures), mounted over it
const DELTA_PACK_CANDIDATES := [
	"user://questcity_delta.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_delta.pck",
]
## frame-rate round: a second delta (build_quest_pack.py --delta2: what changed since the delta), mounted over it
const DELTA2_PACK_CANDIDATES := [
	"user://questcity_delta2.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_delta2.pck",
]
## world physics: the collision delta (converter/hidden_collision.py + col_delta.gd: the sub-chunks whose static
## collision held bounds of ymaps the story world does not draw, e.g. Fort Zancudo's MP gates), over the deltas
const COLLISION_PACK_CANDIDATES := [
	"user://questcity_collision.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_collision.pck",
]
## perf round 72 on High (2): the merged LOD cell groups (converter/lod_groups.py: m/cg<n>.res + lod_groups.json, new
## files only), over the world pack and its deltas; the streamer checks the groups against the pack's manifest
const LOD_GROUPS_PACK_CANDIDATES := [
	"user://questcity_lod_groups.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_lod_groups.pck",
]
## GPU vertex round (11-04): the units re-cut into finer pieces (build_quest_pack.py --stage pieces --pieces-out, then
## --stage pieces-pack: the same .res paths, the same triangles), mounted last; `--no-pieces-pack` skips it (A/B)
const PIECES_PACK_CANDIDATES := [
	"user://questcity_pieces.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_pieces.pck",
]
## North Yankton (the prologue; build_quest_pack.py --region yankton): a
## region of its own, streamed instead of the island after a fast travel
const YANKTON_PACK_CANDIDATES := [
	"user://questcity_yankton.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_yankton.pck",
]
## ambient peds and traffic (converter/population.py export, packed by
## converter/godot/pack_dir.gd): mounted here, before main.gd looks for it
## the game's UI data (gamedata/ui: text tables, Scaleform movies, fonts,
## textures as raw files; converter/godot/pack_dir.gd --raw)
const UI_PACK_CANDIDATES := [
	"user://questcity_ui.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_ui.pck",
]
## particle effects (gamedata/ptfx: dictionaries, textures, ambient
## placements, vehicle / weather fx; raw files, read with FileAccess / Image)
const PTFX_PACK_CANDIDATES := [
	"user://questcity_ptfx.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_ptfx.pck",
]
const POP_PACK_CANDIDATES := [
	"user://questcity_population.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_population.pck",
]
## the island-wide population tiles (stability round 2; converter/population.py tiles, packed with
## pack_dir.gd --src): mounted over the population pack (it replaces population.json)
const POP_TILES_PACK_CANDIDATES := [
	"user://questcity_population_tiles.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_population_tiles.pck",
]
## the YND junction data beside the tiles (11-02: converter/population.py junctions, packed with pack_dir.gd --src:
## gamedata/population/junctions/t<i>_<j>.json, read by PopData.with_tiles; absent: the traffic's junctions keep to the
## junction nodes alone, without boxes or "cannot go left")
const POP_JUNCTIONS_PACK_CANDIDATES := [
	"user://questcity_population_junctions.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_population_junctions.pck",
]
## population fixes packed as a delta (pack_dir.gd over the changed folders, e.g. the 10-18 outfit-set fix):
## mounted last, over the population pack and the tiles
const POP_DELTA_PACK_CANDIDATES := [
	"user://questcity_population_delta.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_population_delta.pck",
]
## environment data (converter/environment.py): timecycles of every weather,
## weather cycle, LOD lights, sky / water textures
const ENV_PACK_CANDIDATES := [
	"user://questcity_env.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_env.pck",
]
## the protagonists (converter/export_chars.py: gamedata/chars, packed by converter/godot/pack_dir.gd: ped.json,
## glb, the Quest's ETC2 textures, locomotion / facial clips): the VR body (player.gd) and the pause menu's headshot
## (gfx_ped_headshot.gd) read res://gamedata/chars/<ped>/
const CHARS_PACK_CANDIDATES := [
	"user://questcity_chars.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_chars.pck",
]
## loader jam 10-30: the animation clips as compressed binary resources behind Godot remaps (converter/godot/
## anims_bin.gd + pack_dir.gd --src: <clip>.tres.remap -> <clip>.qcb.res), ~5x fewer bytes and pack reads than the
## text clips; optional (absent: the text clips load as before), mounted only when newer than every pack that holds the
## text clips it stands for. Desktop: QC_ANIMS_BIN_PCK=<path>.
const ANIMS_BIN_PACK_CANDIDATES := [
	"user://questcity_anims_bin.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_anims_bin.pck",
]
## Memory round 10-31: not the story pack. pack_story.gd now packs every clip with its own binary and remap, and the
## story pack mounts after this one (_mount_story_pack_early), so its binaries replace this pack's for the
## dictionaries it carries; a story rebuild no longer turns the binary clips off ("older than questcity_story.pck").
## (A story pack built without binaries, --anims-bin=0 or before 10-31, after this pack: its re-exported clips would
## read this pack's binaries; rebuild this one then.)
const ANIMS_TEXT_PACKS := ["questcity_gamedata.pck", "questcity_weapons.pck", "questcity_population.pck",
	"questcity_population_delta.pck", "questcity_chars.pck"]
const Timecycle := preload("res://scripts/world/quest_timecycle.gd")
const Weather := preload("res://scripts/world/quest_weather.gd")
const PckDir := preload("res://scripts/core/pck_dir.gd")
const Lights := preload("res://scripts/world/quest_lights.gd")
const Precip := preload("res://scripts/world/quest_precipitation.gd")
const Trails := preload("res://scripts/world/quest_trails.gd")
const Interiors := preload("res://scripts/world/quest_interiors.gd")
## frame-rate round: GTA V's own occluders through Godot's occlusion culling (null: off or no occluders.bin)
const Occluders := preload("res://scripts/world/quest_occluders.gd")
var occluders: Node3D
## headset runs without a command line: arguments from this file (one line,
## e.g. `--world=quest --capture=quest_flythrough`), pushed with adb
const ARGS_FILES := [
	"user://questcity_args.txt",
	"/sdcard/Android/data/com.questcity.game/files/questcity_args.txt",
]
const TIMECYCLE := "res://gamedata/quest/timecycle_clear_1400.json"
const FLY_SPEED := 8.0

var streamer: Node3D
## perf round 72 on High: the sun-shadow caster cull (null without the far split)
const ShadowCull := preload("res://scripts/world/shadow_cull.gd")
var shadow_cull: Node

## The quality preset's streaming distances (scripts/main.gd quality):
## "open" scales the cell open radii of every level, "open1" overrides it for
## level 1 (where the HD sub-chunks come in), "hd" scales the HD variant
## distances (the game's coarser drawable LODs nearer), "far" caps the far
## field, "pos" measures the drawable-LOD and level-1 distances to the entities'
## positions (streamer.lod_by_position), "tex" loads the world's texture pages
## of that size and up without their top level(s) (texture_mip_drop.gd; 0 = off).
## "open4" scales the data radius of packs with one level-4 cell per SLOD3 entity (its childLodDist;
## perf round 1: default 1.0 on every preset, the game's own SLOD3 -> SLOD2 hand-over).
## "ultra" keeps the data's distances and textures.
## "vlit" lists the map shaders lit per vertex instead of per pixel
## (_apply_quality_shading).
## Tuning runs: QC_OPEN, QC_OPEN1, QC_OPEN4, QC_HD_SCALE, QC_LODPOS=0|1, QC_TEX_MIN,
## QC_VLIT=opaque,blend,terrain,cutout (empty: per pixel).
const QUALITY_STREAM := Quality.STREAM   # (the table: scripts/core/quality.gd)

## Per-vertex lighting (normal / high): the map shaders' sun and lamp terms are
## evaluated per vertex (Godot's vertex_lighting render mode) instead of per
## pixel. The headset is GPU-bound on pixel shading (desktop proxy at
## Forum Drive: 80% of the world's GPU time is per-pixel, and vertex lighting
## halves it). Flat facades and roads light the same (one normal per face);
## what changes is the specular highlight's shape and the pack v8 detail
## normal's effect on lighting (its albedo grain stays). Cut-outs keep per-pixel
## lighting: their light() (wrapped Lambert, transmission: round 6e) has no
## per-vertex form, and vertex-lit leaves came out darker.
## The cached Shader resources are recompiled in place before any map
## material loads; the pack's materials then share them. `--pixel-lighting`
## turns it off.
const MAP_SHADERS := ["opaque", "cutout", "blend", "terrain"]
var _vlit_shaders: Array[Shader] = []

## Stability round 15: the presets' edits of a map shader (per-vertex lighting, normal maps off, fades off) are
## gathered and its code set once (_commit_map_shaders). Each code set starts a full compile of the shader's variants
## on the pool: the normal preset compiled quest_opaque / blend / terrain three times and quest_cutout twice before the
## first map material loaded (a cold shader cache, i.e. a new APK: ~250 ms of compile each on the desktop).
var _map_codes := {}   ## Shader -> its edited code, not yet set

func _map_code(sh: Shader) -> String:
	return str(_map_codes[sh]) if _map_codes.has(sh) else sh.code

func _commit_map_shaders() -> void:
	for sh in _map_codes:
		var s := sh as Shader
		if s.code != str(_map_codes[sh]):
			s.code = str(_map_codes[sh])
		_vlit_shaders.append(s)   # held: the cache keeps this instance for the pack's materials
	_map_codes.clear()

func _apply_quality_shading() -> void:
	var q: String = str(Engine.get_meta("quality", "ultra"))
	var kinds: Array = QUALITY_STREAM.get(q, {}).get("vlit", [])
	if OS.has_environment("QC_VLIT"):
		kinds = Array(OS.get_environment("QC_VLIT").split(",", false))
	if "--pixel-lighting" in OS.get_cmdline_user_args() + extra_args():
		kinds = []
	# pause menu Graphics > Shader Quality Normal (QuestPrefs): per-vertex in any preset
	if "--vertex-lighting" in OS.get_cmdline_user_args() + extra_args():
		kinds = ["opaque", "blend", "terrain"]
	# pause menu Shader Quality Low: the cut-outs (leaves, fences) per vertex too
	if "--vlit-cutout" in OS.get_cmdline_user_args() + extra_args():
		kinds = ["opaque", "blend", "terrain", "cutout"]
	for k in kinds:
		if not k in MAP_SHADERS:
			continue
		var sh: Shader = load("res://scripts/world/shaders/quest_%s.gdshader" % k)
		if sh == null or _map_code(sh).contains("vertex_lighting"):
			continue
		# (quest_opaque: the pack v8 detail then modulates the albedo, since a
		# per-pixel NORMAL no longer reaches the lighting; step 1 round 9)
		_map_codes[sh] = _map_code(sh).replace("render_mode ", "render_mode vertex_lighting, ").replace(
			"const bool GTA_VERTEX_LIT = false;", "const bool GTA_VERTEX_LIT = true;")
		if k == "cutout" and OS.get_environment("QC_CUT_VSUN") != "0":
			# perf round 3: light()'s sun terms kept per vertex (quest_cutout GTA_CUT_VSUN); light() wrote no
			# specular, so Godot's per-vertex specular stays off
			_map_codes[sh] = _map_code(sh).replace("const bool GTA_CUT_VSUN = false;", "const bool GTA_CUT_VSUN = true;").replace(
				"specular_schlick_ggx", "specular_disabled")
	if not kinds.is_empty():
		print("[quality] %s: per-vertex lighting on %s" % [q, kinds])

## Row 17 (pack MERGE_VERSION 12): the base normal maps (the pack's normal
## pages) on the high and medium presets only (the user's decision 2026-10-11:
## +12-15 % GPU measured on the vertex-lit presets). Off: normal / high, pause menu
## Shader Quality Normal / High (QuestPrefs `--vertex-lighting` /
## `--no-normal-maps`), QC_NORMAL_MAPS=0; `--pixel-lighting` alone (Shader
## Quality Very High) or QC_NORMAL_MAPS=1 turn them on. Off, the map shaders'
## GTA_NORMAL_MAPS is false and normal_page_stub.gd loads every normal page as
## one flat 4 x 4 array (no page read, no VRAM). Before any map material loads.
var normal_stub: ResourceFormatLoader

func normal_maps_on() -> bool:
	var args := OS.get_cmdline_user_args() + extra_args()
	if OS.has_environment("QC_NORMAL_MAPS"):
		return OS.get_environment("QC_NORMAL_MAPS") == "1"
	if "--no-normal-maps" in args or "--vertex-lighting" in args:
		return false
	if "--pixel-lighting" in args:
		return true
	return not QUALITY_STREAM.get(str(Engine.get_meta("quality", "ultra")), {}).has("vlit")

func _apply_normal_maps() -> void:
	if normal_maps_on():
		print("[quality] normal maps on")
		return
	for k in ["opaque", "cutout", "blend"]:
		var sh: Shader = load("res://scripts/world/shaders/quest_%s.gdshader" % k)
		if sh != null and _map_code(sh).contains("const bool GTA_NORMAL_MAPS = true;"):
			_map_codes[sh] = _map_code(sh).replace("const bool GTA_NORMAL_MAPS = true;", "const bool GTA_NORMAL_MAPS = false;")
	normal_stub = preload("res://scripts/world/normal_page_stub.gd").new()
	ResourceLoader.add_resource_format_loader(normal_stub, true)
	print("[quality] normal maps off (normal pages stubbed)")

## Step 1 round 26: the map's distance fades (build_quest_pack FADE_*, the map
## shaders' GTA_FADES). On for ultra / very_high; off for the headset presets normal /
## low (desktop proxy, fast, 1280 x 720: GPU +0.2-0.3 ms, +7-10 %, at Legion and
## Grove with the discard in the opaque shaders; to be measured on the headset),
## QC_FADES=0 or `--no-fades`; QC_FADES=1 or `--fades` turn them on anywhere.
## Off, the dither compiles out of quest_opaque / cutout / blend / terrain (no
## discard left in the opaque shaders: early depth as before). Before any map
## material loads.
func fades_on() -> bool:
	var args := OS.get_cmdline_user_args() + extra_args()
	if OS.has_environment("QC_FADES"):
		return OS.get_environment("QC_FADES") != "0"
	if "--no-fades" in args:
		return false
	if "--fades" in args:
		return true
	return not QUALITY_STREAM.get(str(Engine.get_meta("quality", "ultra")), {}).has("vlit")

func _apply_fades() -> void:
	if fades_on():
		print("[quality] distance fades on")
		return
	for k in ["opaque", "cutout", "blend", "terrain"]:
		var sh: Shader = load("res://scripts/world/shaders/quest_%s.gdshader" % k)
		if sh != null and _map_code(sh).contains("#define GTA_FADES_ON\n"):
			_map_codes[sh] = _map_code(sh).replace("#define GTA_FADES_ON\n", "")
	print("[quality] distance fades off")

## Before anything loads a page: the preset's reduced texture pages.
func _install_mip_drop() -> void:
	var q: String = str(Engine.get_meta("quality", "ultra"))
	var t: int = int(OS.get_environment("QC_TEX_MIN")) if OS.has_environment("QC_TEX_MIN") else int(QUALITY_STREAM.get(q, {}).get("tex", 0))
	# pause menu Graphics > Texture Quality (QuestPrefs `--tex-min=512|1024|0`)
	var tq := _arg_value("--tex-min=")
	if not tq.is_empty() and not OS.has_environment("QC_TEX_MIN"):
		t = LaunchGuard.choice(OS.get_cmdline_user_args() + extra_args(), "--tex-min=", [0, 128, 256, 512, 1024, 2048], t)
	if t <= 0:
		return
	mip_drop = preload("res://scripts/world/texture_mip_drop.gd").new()
	mip_drop.min_size = t
	ResourceLoader.add_resource_format_loader(mip_drop, true)
	print("[quality] %s: world texture pages of %d px and up load without their top level(s)" % [q, t])

## The value of a `--name=value` launch argument (command line, then the args file), or "".
static func _arg_value(prefix: String) -> String:
	for a in OS.get_cmdline_user_args() + extra_args():
		if a.begins_with(prefix):
			return a.trim_prefix(prefix)
	return ""

func _apply_quality_streamer() -> void:
	var q: String = str(Engine.get_meta("quality", "ultra"))
	# pause menu Graphics > Distance Scaling / Advanced Graphics > Extended Distance Scaling
	# (QuestPrefs `--dist-scale=<k>`, `--far=<m>`, 0 = the data's own): over the preset
	var ds := _arg_value("--dist-scale=")
	var fr := _arg_value("--far=")
	# (the QC_* tuning variables apply on "ultra" too: step 1 round 17's HD-variant previews)
	var tuning := OS.has_environment("QC_HD_SCALE") or OS.has_environment("QC_OPEN") or OS.has_environment("QC_OPEN1") or OS.has_environment("QC_OPEN4")
	if not QUALITY_STREAM.has(q) and ds.is_empty() and fr.is_empty() and not tuning:
		return
	var p: Dictionary = QUALITY_STREAM.get(q, {"open": 1.0, "open1": 1.0, "hd": 1.0, "pos": false, "far": streamer.far_distance}).duplicate()
	var argv := OS.get_cmdline_user_args() + extra_args()
	if not ds.is_empty():
		p["open"] = LaunchGuard.num(argv, "--dist-scale=", float(p["open"]), 0.1, 1.0)
		p["open1"] = p["open"]
	if not fr.is_empty():
		# 0 = the data's own far field; else at least 1 km (the menu writes 2-18 km)
		var fv := LaunchGuard.num(argv, "--far=", float(p["far"]), 0.0, 20000.0)
		p["far"] = maxf(fv, 1000.0) if fv > 0.0 else streamer.far_distance
	# perf round 72 on High (4), track B (a visible option, off by default; borderline: near things change):
	# `--hd-scale=<k>` (0.5..1) brings the close-detail hand-over nearer: level 1's open radius (where the full-detail
	# HD sub-chunks replace their level-1 LOD cell) and the HD drawables' own LOD distances x k. The far scenery (levels
	# 2 and up, the far rings) keeps the preset's distances.
	# (the preset's own "hdk": Normal 0.75 since GPU round 2, user OK 2026-11-05)
	var hk := LaunchGuard.num(argv, "--hd-scale=", float(p.get("hdk", 1.0)), 0.5, 1.0)
	if hk < 1.0:
		p["open1"] = float(p["open1"]) * hk
		p["hd"] = float(p["hd"]) * hk
	var k1: float = float(OS.get_environment("QC_OPEN1")) if OS.has_environment("QC_OPEN1") else float(p["open1"])
	var k: float = float(OS.get_environment("QC_OPEN")) if OS.has_environment("QC_OPEN") else float(p["open"])
	for lv in streamer.open_radius:
		streamer.open_radius[lv] = float(streamer.open_radius[lv]) * (k1 if lv == 1 else k)
	# perf round 1: packs with one level-4 cell per SLOD3 entity open it at its childLodDist x "open4" /
	# QC_OPEN4 (default 1.0: the game's own hand-over; 0.5-0.75 drew the downtown towers as their flat
	# SLOD3 from Forum Drive, the blind critic's tell); the 2 km cells of earlier packs keep open_radius[4]
	streamer.open4_scale = float(OS.get_environment("QC_OPEN4")) if OS.has_environment("QC_OPEN4") else float(p.get("open4", 1.0))
	streamer.hd_scale = float(OS.get_environment("QC_HD_SCALE")) if OS.has_environment("QC_HD_SCALE") else float(p["hd"])
	streamer.lod_by_position = OS.get_environment("QC_LODPOS") == "1" if OS.has_environment("QC_LODPOS") else bool(p["pos"])
	streamer.far_distance = minf(streamer.far_distance, float(p["far"]))
	if mip_drop != null:
		streamer.tex_min_size = mip_drop.min_size
	print("[quality] %s: streamer open radii %s, HD variants x%.2f, LOD by position %s, far %.0f m" % [q, streamer.open_radius,
		streamer.hd_scale, streamer.lod_by_position, streamer.far_distance])
var env: Node3D
## time of day + weather (scripts/world/quest_weather.gd); null without environment data
var weather: Node
var timecycle
var lights: Node3D
var precipitation: Node3D
var ground_fx: Node3D               ## weather ground systems (scripts/fx/ptfx_weather.gd)
var trails: Node3D
var interiors: Node3D
var player: Node3D
var flying := false
## set by scripted walks (scripts/capture/quest_walk.gd): they move the rig
## themselves, so the floor guard never re-enables the rig's own physics
var external_drive := false
## set while the rig sits in a vehicle (scripts/vehicles/vehicle_driver.gd): the
## floor guard would see the car body around the rig as "inside geometry"
var guard_paused := false
var _hold := false

## (read once per launch, through the crash-loop guard: scripts/core/launch_guard.gd)
static func extra_args() -> PackedStringArray:
	return LaunchGuard.file_args()

## QC_NEAR_CAST_VARIANT=<k> / `--near-cast-variant=<k>` (streamer.near_cast_variant), -1 when unset
static func near_cast_variant() -> int:
	if OS.has_environment("QC_NEAR_CAST_VARIANT"):
		return int(OS.get_environment("QC_NEAR_CAST_VARIANT"))
	for a in OS.get_cmdline_user_args() + extra_args():
		if a.begins_with("--near-cast-variant="):
			return int(a.trim_prefix("--near-cast-variant="))
	return -1

## the preset's texture-page loader (texture_mip_drop.gd), null when off
var mip_drop: ResourceFormatLoader

func _ready() -> void:
	VehicleReflections.hold = true   # (stability round 15: no probe renders until the world is in)
	MemStats.milestone("world start")   # (memory round 7: the load's steps, `[mem] load` lines)
	_mount_pack()
	MemStats.milestone("packs mounted")
	_install_mip_drop()
	_apply_quality_shading()
	_apply_normal_maps()
	_apply_fades()
	_commit_map_shaders()
	env = QuestEnv.new()
	env.name = "QuestEnvironment"
	add_child(env)
	env.load_timecycle(TIMECYCLE, "GLOBAL")
	streamer = Streamer.new()
	streamer.name = "Streamer"
	# the pack's index (compact: not the manifest JSON, ~400 MB as a Dictionary)
	# desktop calibration (step 1 round 28): QC_QUEST_ROOT=res://gamedata/<sub> streams a side test pack
	# (build_quest_pack QC_PACK_SUB) instead of the island's
	if not OS.has_feature("template") and OS.get_environment("QC_QUEST_ROOT").begins_with("res://"):
		streamer.load_manifest(OS.get_environment("QC_QUEST_ROOT"))
	else:
		streamer.load_manifest()
	env.register_quest_globals(streamer.version)
	MemStats.milestone("manifest")
	_set_detail_array()
	_set_cutout_coverage()
	env.apply_quest_budget()
	if env.far_shadows() and env.FAR_LOD_CAST_LEVEL > 0:
		print("[quest_world] far shadows: %d LOD cell units cast (levels <= %d), %d under %.1f m tall left out" % [
			streamer.cast_lod_levels(env.FAR_LOD_CAST_LEVEL, env.far_lod_cast_min_h()), env.FAR_LOD_CAST_LEVEL,
			streamer.flat_skipped, env.far_lod_cast_min_h()])
	# primitives round (11-04, a measured proposal, off): the far split casts from the open cells' LOD units (needs
	# engine patch 0006; streamer.far_lod_shadow)
	streamer.far_lod_shadow = env.far_shadows() and (OS.get_environment("QC_FAR_LOD_SHADOW") == "1" or "--far-lod-shadow" in OS.get_cmdline_user_args() + extra_args())
	if streamer.far_lod_shadow:
		print("[quest_world] far shadow split: the open level-1 cells cast from their LOD units (near split: HD)")
	# visibility + headlights round (11-06, a measured option, off): HD sub-chunks finer than variant k cast their sun
	# shadow from variant k (streamer.near_cast_variant)
	streamer.near_cast_variant = near_cast_variant()
	if streamer.near_cast_variant >= 0:
		print("[quest_world] near casters: HD deltas finer than variant %d cast from it" % streamer.near_cast_variant)
	add_child(streamer)
	# perf round 72 on High: casters whose shadow cannot reach the view stop casting (shadow_cull.gd)
	if env.far_shadows() and env.SHADOW_CULL:
		shadow_cull = ShadowCull.new()
		shadow_cull.name = "ShadowCull"
		shadow_cull.streamer = streamer
		shadow_cull.sun = env.sun
		shadow_cull.range_m = env.FAR_SHADOW_M
		shadow_cull.cone_deg = env.SHADOW_CULL_CONE_DEG
		shadow_cull.slices = env.SHADOW_CULL_SLICES
		add_child(shadow_cull)
	_apply_quality_streamer()
	_setup_occluders()
	_setup_environment()
	# the Online map extras (an optional mode, off by default: online_extras.gd): a second streamer beside this one
	# when build/questcity_online_extras.pck is there; it draws nothing unless the mode or a story script asks
	OnlineExtras.attach(self, streamer)
	# the story-state map layers (story_layers.gd, user OK 2026-10-29): the building states the island no longer
	# bakes (the stilt house, the trailer park, the billboards ...), each shown by the scripts' IPL state (MapState)
	StoryLayers.attach(self, streamer)
	# stability round 14: the vehicle shaders and their rendering-server getters now, while the render thread is idle
	# (from the area's traffic preload they waited behind the loading screen's pipeline warm-up: a 2.9 s frame)
	GtaVehicleModel.warm_shaders.call_deferred()
	MemStats.milestone("world built")

## Frame-rate round: the pack's occluders.bin (converter/build_quest_occluders.py) on the main / XR viewport.
## QC_OCCLUSION=0 / `--occlusion=0`: off; QC_OCCLUDERS=<path>: another file (desktop).
func _setup_occluders() -> void:
	if not Occluders.wanted(OS.get_cmdline_user_args() + extra_args()):
		print("[occluders] off")
		return
	var path: String = str(streamer.root) + "/occluders.bin"
	if not OS.has_feature("template") and OS.has_environment("QC_OCCLUDERS"):
		path = OS.get_environment("QC_OCCLUDERS")
	var o := Occluders.new()
	if not o.load_file(path):
		o.free()
		return
	o.name = "Occluders"
	occluders = o
	add_child(o)
	o.add_viewport(get_viewport())

## Time of day, weather, night lights, rain / snow, trails, interiors: all
## from gamedata/env (converter/environment.py). Without it the world keeps
## the 14:00 Clear snapshot.
func _setup_environment() -> void:
	timecycle = Timecycle.new()
	if not timecycle.load_file():
		timecycle = null
		return
	weather = Weather.new()
	weather.name = "Weather"
	add_child(weather)
	weather.setup(timecycle, OS.get_cmdline_user_args() + extra_args())
	env.attach_weather(weather, timecycle)
	lights = Lights.new()
	lights.name = "MapLights"
	lights.weather = weather
	lights.env = env
	add_child(lights)
	precipitation = Precip.new()
	precipitation.name = "Precipitation"
	precipitation.weather = weather
	precipitation.timecycle = timecycle
	precipitation.world = self
	add_child(precipitation)
	var gfx_script = load("res://scripts/fx/ptfx_weather.gd")
	if gfx_script != null:
		ground_fx = gfx_script.new()
		ground_fx.name = "WeatherGroundFx"
		ground_fx.weather = weather
		ground_fx.timecycle = timecycle
		ground_fx.world = self
		add_child(ground_fx)
	trails = Trails.new()
	trails.name = "Trails"
	trails.weather = weather
	trails.world = self
	add_child(trails)
	interiors = Interiors.new()
	interiors.name = "Interiors"
	interiors.env = env
	add_child(interiors)
	# fountains and pools (water* shaders): desktop side path until pack v8
	var wp := preload("res://scripts/world/quest_water_props.gd").new()
	wp.name = "WaterProps"
	add_child(wp)
	# headset round 11-02: the map's UV animations (the pack's uv_anims.json: the ferris wheel's lights, signs, water)
	var uva := preload("res://scripts/world/quest_uv_anims.gd").new()
	uva.name = "UvAnims"
	add_child(uva)
	# lamp bulbs and far emissive signs: desktop side path until pack v8
	var np := preload("res://scripts/world/quest_night_props.gd").new()
	np.name = "NightProps"
	add_child(np)
	# power lines and hanging wires (cable shader): their own layer, the pack leaves them out
	var cb := preload("res://scripts/world/quest_cables.gd").new()
	cb.name = "Cables"
	add_child(cb)
	# grass batches and grass_fur lawn layers (high: desktop side path; normal / high /
	# medium: the pack's gamedata/quest/layers copy, merged draws); `--no-grass`
	# (pause menu Graphics > Grass Quality Normal) leaves both layers out
	# (none below normal: the Very Low / Low presets)
	if not ("--no-grass" in OS.get_cmdline_user_args() + extra_args()) and not Quality.below_normal():
		var gr := preload("res://scripts/world/quest_grass.gd").new()
		gr.name = "Grass"
		add_child(gr)
		# procedural plants and objects on tagged collision (high: desktop side path;
		# normal / high / very_high: the pack's copy, 10-12 m, two merged draws)
		var pp := preload("res://scripts/world/quest_procplants.gd").new()
		pp.name = "ProcPlants"
		add_child(pp)
	# shadow-caster diagnostics (desktop only, QC_CAST_PROBE / QC_CAST_OFF)
	if not OS.has_feature("template") and (OS.has_environment("QC_CAST_PROBE") or OS.has_environment("QC_CAST_OFF")):
		var sd := preload("res://scripts/world/quest_shadow_debug.gd").new()
		sd.name = "ShadowDebug"
		sd.world = self
		add_child(sd)

## A clean environment state (captures, fast travel to a scripted moment):
## weather set at once (GTA.Weather name, optional "+snowpass"), snow pass off
## unless asked, wetness and snow cover at the weather's own equilibrium,
## trails cleared.
func reset_environment(weather_name: String, h: int, m: int) -> void:
	if weather == null:
		return
	weather.set_snowpass(false)
	weather.set_weather(weather_name, 0.0)
	weather.set_time(h, m)
	weather.wetness = weather.wet_target()
	weather.snow_cover = 1.0 if weather.snowpass else 0.0
	if trails:
		trails.clear()
	weather.frame_changed.emit()

## Pack v8: the streamed region's shared detail-normal array
## (gamedata/<pack>/detail.png, build_quest_pack.detail_array) as the global
## gta_tex_detail_array the map shaders sample; a flat 1-layer array without it.
func _set_detail_array() -> void:
	# the imported array is a CompressedTexture2DArray (a TextureLayered, not a
	# Texture2DArray): casting it to Texture2DArray gave null, and every map
	# shader sampled the flat fallback (round 6b: the v8 detail maps had no
	# effect on the road, Laplacian sharpness 24 against the game's 74)
	var tex: TextureLayered = null
	var p: String = streamer.root + "/detail.png"
	if ResourceLoader.exists(p):
		tex = load(p) as TextureLayered
		if tex == null or tex.get_layered_type() != TextureLayered.LAYERED_TYPE_2D_ARRAY:
			push_warning("quest_world: %s is not a 2D texture array" % p)
			tex = null
	print("[quest_world] detail array %s: %s" % [p, "%d layers" % tex.get_layers() if tex else "flat fallback"])
	if tex == null:
		var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
		img.fill(Color(0.5, 0.5, 1.0, 1.0))
		var flat := Texture2DArray.new()
		flat.create_from_images([img])
		tex = flat
	# (global_shader_parameter_get_list is editor-only: a flag of our own instead)
	if _detail_global_added:
		RenderingServer.global_shader_parameter_set(&"gta_tex_detail_array", tex)
	else:
		RenderingServer.global_shader_parameter_add(&"gta_tex_detail_array", RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2DARRAY, tex)
		_detail_global_added = true

static var _detail_global_added := false

## Cut-out coverage across mips (quest_cutout.gdshader gta_cutout_cover): the
## alpha x (1 + mip level x this) so chain-link and grilles keep their mesh
## at a distance, as the game's alpha-to-coverage does; the desktop path's
## value (gta_cutout.gdshader mip_alpha_boost). Quality "high" only (an extra
## derivative and log per cut-out pixel). `QC_CUTOUT_COVER=<k>` overrides.
## Step 1 round 16: 0.22 (was 0.3). Grove's chain-link at 12-20 m against the
## game: 0.3 draws the mesh bold and bright, 0.15 and 0 thin it until gates
## vanish; 0.22 keeps the mesh, finer (captures/step1_r16/t_cover*).
const CUTOUT_COVERAGE := 0.22
static var _cover_global_added := false

func _set_cutout_coverage() -> void:
	var k := CUTOUT_COVERAGE if str(Engine.get_meta("quality", "ultra")) == "ultra" else 0.0
	if OS.has_environment("QC_CUTOUT_COVER"):
		k = float(OS.get_environment("QC_CUTOUT_COVER"))
	if _cover_global_added:
		RenderingServer.global_shader_parameter_set(&"gta_cutout_cover", k)
	else:
		RenderingServer.global_shader_parameter_add(&"gta_cutout_cover", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, k)
		_cover_global_added = true

func _mount_pack() -> void:
	_mount_world_packs()
	_mount_story_pack_early()

## Load-hang fix 10-28 (the headset's free roam never finished loading): the story pack (questcity_story.pck, 7.1 GB,
## 41,610 files) was mounted by ScriptHost's constructor ~60 s into the load, while the streamer's threaded loads were
## running. Godot's pack file map (PackedData) is not guarded against changes while loader threads look paths up in
## it; right after that mount files present in the packs failed to open ("Cannot open file .../move_jump/
## jump_launch_l.tres") and the world's loads never completed. It is now mounted here, with the other packs, before
## the streamer or anything else starts a threaded load, whenever this run will boot the scripts (story mode, or free
## roam with its scripts: FreeRoamScripts.wanted and the native VM). ScriptHost's own call then finds it mounted.
func _mount_story_pack_early() -> void:
	var args := OS.get_cmdline_user_args() + extra_args()
	var story := bool(Engine.get_meta("story_mode", false))
	if not story and not (FreeRoamScripts.wanted(args, Game.capture_name) and ClassDB.class_exists("YscVmNative")):
		return
	var t0 := Time.get_ticks_msec()
	ScriptHost.mount_story_pack()
	print("[quest_world] story pack mounted before the world's loads (%d ms): %s" % [Time.get_ticks_msec() - t0, ScriptHost.story_pack])
	# 11-05: the story pack carries older copies of ai/seat_clips.json, anims/index.json and some bicycle clips, which
	# hid the newer delta2 (police passenger exits, boats round 2). The story pack holds no quest / quest_story /
	# population files, so re-mounting delta2 over it only brings back those newer files. QC_OLD_STORY_OVER_DELTA2=1: off.
	if OS.get_environment("QC_OLD_STORY_OVER_DELTA2") == "1" or not OS.has_feature("template"):
		return
	var base := ""
	for p in PACK_CANDIDATES:
		if FileAccess.file_exists(p):
			base = p
			break
	for d in DELTA2_PACK_CANDIDATES:
		if FileAccess.file_exists(d):
			if base != "" and delta_older_than_base(d, base):
				break  # not mounted by _mount_world_packs either
			print("[quest_world] re-mounted %s over the story pack: %s" % [d, ProjectSettings.load_resource_pack(d, true)])
			break
	# missions round 28: the missions delta packs last (built against everything above, delta2 included: a file they
	# carry is newer than any pack's copy)
	ScriptHost.mount_missions_packs(true)

func _mount_world_packs() -> void:
	_mount_anims_bin()
	# desktop proxy runs (stability round 7, the long-drive soak): QC_POP_TILES_PCK=<path> mounts the headset's
	# island population tiles (build/questcity_population_tiles.pck) over the project's five named areas
	# (several packs separated by "|", mounted in order: the tiles, then the population delta)
	if not OS.has_feature("template") and OS.has_environment("QC_POP_TILES_PCK"):
		for tp in OS.get_environment("QC_POP_TILES_PCK").split("|", false):
			print("[quest_world] mounted %s: %s" % [tp, ProjectSettings.load_resource_pack(tp)])
	if not FileAccess.file_exists("res://gamedata/quest_yankton/manifest.json") or OS.has_feature("template"):
		for p in YANKTON_PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				print("[quest_world] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
				break
	if not DirAccess.dir_exists_absolute("res://gamedata/ptfx") or OS.has_feature("template"):
		for p in PTFX_PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				print("[quest_world] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
				break
	if not DirAccess.dir_exists_absolute("res://gamedata/ui") or OS.has_feature("template"):
		for p in UI_PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				print("[quest_world] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
				break
	if not FileAccess.file_exists("res://gamedata/chars/anims/index.json") or OS.has_feature("template"):
		for p in CHARS_PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				print("[quest_world] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
				break
	if not FileAccess.file_exists("res://gamedata/population/population.json") or OS.has_feature("template"):
		for p in POP_PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				print("[quest_world] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
				break
		# the island's population tiles over it (population.py tiles: areas/t*.json + population.json)
		for p in POP_TILES_PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				print("[quest_world] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
				break
		for p in POP_JUNCTIONS_PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				print("[quest_world] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
				break
		for p in POP_DELTA_PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				print("[quest_world] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
				break
	if not FileAccess.file_exists("res://gamedata/env/environment.json") or OS.has_feature("template"):
		for p in ENV_PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				print("[quest_world] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
				break
	if FileAccess.file_exists("res://gamedata/quest/manifest.json") and not OS.has_feature("template"):
		return  # running from the project: the converted files are already in res://
	for p in PACK_CANDIDATES:
		if FileAccess.file_exists(p):
			var ok := ProjectSettings.load_resource_pack(p)
			print("[quest_world] mounted %s: %s" % [p, ok])
			if ok:
				var groups := [DELTA_PACK_CANDIDATES, DELTA2_PACK_CANDIDATES, COLLISION_PACK_CANDIDATES, LOD_GROUPS_PACK_CANDIDATES]
				if "--no-pieces-pack" in OS.get_cmdline_user_args() + extra_args():
					print("[quest_world] --no-pieces-pack: questcity_pieces.pck not mounted")
				else:
					groups.append(PIECES_PACK_CANDIDATES)
				for group in groups:
					for d in group:
						if FileAccess.file_exists(d):
							if delta_older_than_base(d, p):
								push_warning("[quest_world] %s is older than %s (built for an earlier base pack): not mounted, delete it" % [d, p])
							else:
								print("[quest_world] mounted %s: %s" % [d, ProjectSettings.load_resource_pack(d, true)])
							break
				return
	push_error("quest_world: no game-data pack found (adb push build/questcity_gamedata.pck, see FORMATS.md)")

## The binary clips' remap pack (ANIMS_BIN_PACK_CANDIDATES), when it is newer than every text-clip pack on the device
## (a pack of clips re-exported after it was built would otherwise be shadowed by its stale binaries).
func _mount_anims_bin() -> void:
	var cands: Array = ANIMS_BIN_PACK_CANDIDATES.duplicate()
	if not OS.has_feature("template") and OS.has_environment("QC_ANIMS_BIN_PCK"):
		cands = [OS.get_environment("QC_ANIMS_BIN_PCK")]
	for p: String in cands:
		if not FileAccess.file_exists(p):
			continue
		var t0 := Time.get_ticks_msec()
		var why := PckDir.anims_bin_stale(p, ANIMS_TEXT_PACKS)
		if why != "":
			push_warning("[quest_world] %s: %s: not mounted, rebuild it (every clip loads as text)" % [p, why])
			LoaderWatch.notes["clips"] = "TEXT (binary clips not mounted: %s)" % why
			return
		var ok := ProjectSettings.load_resource_pack(p)
		print("[quest_world] mounted %s: %s (checked in %d ms)" % [p, ok, Time.get_ticks_msec() - t0])
		LoaderWatch.notes["clips"] = "binary" if ok else "TEXT (binary clips pack failed to mount)"
		return
	LoaderWatch.notes["clips"] = "TEXT (no binary clips pack)"


## Full rebuild 10-25: a delta / collision pack is only valid over the base pack it was built against, and is always
## pushed after it. One older than the base (on the device's clock: a delta left from the previous base after a
## fresh base was pushed) would put that base's stale units over the new ones, so it is not mounted.
## QC_DELTA_ANY_AGE=1 mounts it anyway.
static func delta_older_than_base(delta_path: String, base_path: String) -> bool:
	if OS.get_environment("QC_DELTA_ANY_AGE") == "1":
		return false
	var td := FileAccess.get_modified_time(delta_path)
	var tb := FileAccess.get_modified_time(base_path)
	return td > 0 and tb > 0 and td < tb

func spawn_position() -> Vector3:
	return streamer.spawn_position()

func attach_player(p: Node3D) -> void:
	player = p
	player.global_position = spawn_position()
	# GTA's draw distance needs a far plane well past the rig's default 400 m
	if "head" in player and player.head is Camera3D:
		player.head.far = 16000.0
		player.head.near = 0.05
		_show_loading()
		var travel := preload("res://scripts/world/quest_travel.gd").new()
		travel.name = "QuestTravel"
		travel.world = self
		add_child(travel)
		for a in OS.get_cmdline_user_args() + extra_args():
			if a.begins_with("--spawn="):
				_spawn_name = a.trim_prefix("--spawn=")
			if a.begins_with("--shots="):
				var sh := preload("res://scripts/world/quest_shots.gd").new()
				sh.name = "QuestShots"
				sh.head = player.head
				sh.interval = maxf(float(a.trim_prefix("--shots=")), 1.0)
				add_child(sh)
	# hold the rig until the ground under it has streamed in
	player.set_physics_process(false)
	_hold = true
	if _spawn_name != "" and not teleport(_spawn_name):
		push_warning("quest_world: no landmark %s" % _spawn_name)

var _spawn_name := ""
var _weather_before := {}   # region -> its weather when the player left it for a region with its own
var _target := Vector3.INF

func _show_loading() -> void:
	if _loading != null and is_instance_valid(_loading):
		_loading.queue_free()
	_loading = preload("res://scripts/world/quest_loading.gd").new()
	_loading.name = "LoadingScreen"
	_loading.head = player.head
	player.add_child(_loading)  # world-locked in the rig's (tracking) space

## Every region's landmarks: the streamed region's (its index's list:
## captures add temporary ones to streamer.man["landmarks"]) and the other
## regions', read once from their indexes and tagged with their "region".
var _other_landmarks: Array = []
var _other_for := ""

func landmarks() -> Array:
	var out: Array = []
	out.append_array(streamer.man.get("landmarks", []))   # (teleport: no "region" = the streamed one)
	if _other_for != streamer.region:
		_other_for = streamer.region
		_other_landmarks = []
		for r in Streamer.REGION_ROOTS:
			if r == streamer.region or not Streamer.has_region(r):
				continue
			for lm in Streamer.read_index(Streamer.REGION_ROOTS[r]).get("landmarks", []):
				var l: Dictionary = lm.duplicate()
				l["region"] = r
				_other_landmarks.append(l)
	out.append_array(_other_landmarks)
	return out

## Fast travel: the loading screen until the landmark's area is fully
## resident (same rule as at start), then a fade in, standing on collision.
func teleport(lm_name: String) -> bool:
	for lm in landmarks():
		if lm["name"] != lm_name:
			continue
		var p: Array = lm["pos"]
		_target = Vector3(p[0], p[1], p[2])
		player.set_physics_process(false)
		_hold = true
		_last_good = Vector3.INF
		player.global_position = _target
		player.rotation.y = deg_to_rad(float(lm.get("yaw", 0.0)))
		SpaceWarp.skip_frame()
		if player is CharacterBody3D:
			player.velocity = Vector3.ZERO
		loaded = false
		_quiet = 0
		_ready_frames = 0
		_t_start = 0
		_show_loading()
		var r := String(lm.get("region", streamer.region))
		var left: String = streamer.region
		if r != streamer.region:
			streamer.switch_region(r)   # North Yankton <-> the island: one region resident at a time
			_set_detail_array()
			_water_grid.clear()   # its water quads load on the next water_height_at
			_water_quads = []
		else:
			streamer.release_all(_target)
		# a landmark with its own weather (North Yankton: falling snow) sets it;
		# back from such a region, the weather held before it returns
		if lm.has("weather"):
			if r != left and weather != null and not _weather_before.has(left):
				_weather_before[left] = weather.forced if weather.forced != "" else weather.cur
			reset_environment(String(lm["weather"]), int(lm.get("hour", 12)), int(lm.get("minute", 0)))
		elif r != left and _weather_before.has(r) and weather != null:
			reset_environment(String(_weather_before[r]), int(weather.hour()), 0)
			_weather_before.erase(r)
		print("[quest_world] fast travel to %s %s (%s)" % [lm_name, _target, streamer.region])
		return true
	return false

## The region a point lies in (Godot coordinates): North Yankton's map sits far east of the island's south-east
## corner (GTA x > 2500, y < -4300: the prologue's bank at (5306, -5208)); everything else is the island.
static func region_for(at: Vector3) -> String:
	return "yankton" if at.x > 2500.0 and -at.z < -4300.0 else "island"

## Fast travel to a point (Godot coordinates; the story start and the scripts' own teleports of the player,
## ScriptHost.move_entity): the same loading screen and hold as teleport(), standing on the floor that streams in
## under `at`; a point in the other region switches the streamed region first (prologue1 puts the player in North
## Yankton, the flow brings him back to the island).
func teleport_to(at: Vector3, yaw_deg := 0.0) -> void:
	var r := region_for(at)
	if r != streamer.region and Streamer.has_region(r):
		streamer.switch_region(r)
		_set_detail_array()
		_water_grid.clear()
		_water_quads = []
	elif r != streamer.region:
		push_error("[quest_world] no %s region to stream for %s (questcity_%s.pck not mounted)" % [r, at, r])
	_target = at
	player.set_physics_process(false)
	_hold = true
	_last_good = Vector3.INF
	player.global_position = _target
	player.rotation.y = deg_to_rad(yaw_deg)
	SpaceWarp.skip_frame()
	if player is CharacterBody3D:
		player.velocity = Vector3.ZERO
	loaded = false
	_quiet = 0
	_ready_frames = 0
	_t_start = 0
	_show_loading()
	streamer.release_all(_target)
	print("[quest_world] fast travel to %s (%s)" % [_target, streamer.region])

## Loading screen (GTA V's own) until everything around spawn is in: every
## cell the streamer wants is loaded and instanced (meshes bring their texture
## arrays), collision is under the rig, and the world has rendered WARM_FRAMES
## frames behind the black void (pipelines compiled); then a 1 s fade.
const WARM_FRAMES := 45
var _loading: Node3D
var _quiet := 0
var _ready_frames := 0
var _t_start := 0
var loaded := false
signal world_loaded(seconds: float)

## Floor under a point: first collision hit on a ray from head height
## (1.8 m above `at`) straight down, or NAN. Starting at the head, not far
## above, means canopies, overhangs and upper plaza levels above the rig are
## never mistaken for its floor.
const HEAD := 1.8
## A ray that lands exactly on a seam between two collision triangles can
## miss; four more rays 0.25 m around it settle that (highest hit wins).
func ground_y(at: Vector3) -> float:
	var best := NAN
	for o in [Vector3.ZERO, Vector3(0.25, 0, 0), Vector3(-0.25, 0, 0), Vector3(0, 0, 0.25), Vector3(0, 0, -0.25)]:
		var hit := _ray(at + o + Vector3.UP * HEAD, at + o + Vector3.DOWN * 60.0)
		if not hit.is_empty() and (is_nan(best) or hit.position.y > best):
			best = hit.position.y
		if not is_nan(best) and o == Vector3.ZERO:
			return best
	return best

## Cutscenes: hide (or show again) the map entities of `model_hash` within
## `radius` m of `pos` (GTA world). Works on the placements the pack keeps
## as units of their own (the cutscene builder's hidden_entities list);
## returns how many were switched (0: not in the pack, a playback gap).
func hide_map_entity(model_hash: int, pos: Vector3, radius: float, hidden: bool) -> int:
	if streamer == null or not streamer.has_method("hide_map_entity"):
		return 0
	return streamer.hide_map_entity(model_hash, pos, radius, hidden)

## The water surface height (Godot y) over a point, from the pack's water.xml
## quads (gamedata/quest/water_quads.json, written with the water meshes): the
## highest quad containing the point, else NAN (no water there; callers such as
## VehicleDynamics fall back to sea level). A 250 m grid indexes the quads.
const WATER_CELL := 250.0
var _water_quads: Array = []
var _water_grid := {}

func water_height_at(at: Vector3) -> float:
	if _water_grid.is_empty():
		_load_water_quads()
	var gx := at.x
	var gy := -at.z
	var best := NAN
	for qi in _water_grid.get(Vector2i(floori(gx / WATER_CELL), floori(gy / WATER_CELL)), []):
		var q: Array = _water_quads[qi]
		if gx >= float(q[0]) and gx <= float(q[1]) and gy >= float(q[2]) and gy <= float(q[3]):
			if is_nan(best) or float(q[4]) > best:
				best = float(q[4])
	return best

func _load_water_quads() -> void:
	_water_grid[Vector2i(1 << 30, 0)] = []   # loaded (even if empty)
	var f := FileAccess.open(streamer.root + "/water_quads.json", FileAccess.READ)   # the streamed region's
	if f == null:
		return
	_water_quads = JSON.parse_string(f.get_as_text())
	for i in _water_quads.size():
		var q: Array = _water_quads[i]
		for cx in range(floori(float(q[0]) / WATER_CELL), floori(float(q[1]) / WATER_CELL) + 1):
			for cy in range(floori(float(q[2]) / WATER_CELL), floori(float(q[3]) / WATER_CELL) + 1):
				var k := Vector2i(cx, cy)
				if not _water_grid.has(k):
					_water_grid[k] = []
				_water_grid[k].append(i)

func _ray(from: Vector3, to: Vector3) -> Dictionary:
	var q := PhysicsRayQueryParameters3D.create(from, to)
	q.hit_back_faces = true
	if player is CollisionObject3D:
		q.exclude = [player.get_rid()]
	return get_world_3d().direct_space_state.intersect_ray(q)

## The floor height at `at` if the rig's capsule can stand there (a floor under the head ray, 1.7 m of
## head room above it, and the capsule resting on it, not sinking through), else NAN.
func _standable(at: Vector3) -> float:
	var gy := ground_y(at)
	if is_nan(gy):
		return NAN
	var foot := Vector3(at.x, gy + 0.05, at.z)
	if not _ray(foot, foot + Vector3.UP * 1.7).is_empty():
		return NAN
	if player is CharacterBody3D:
		var cb := player as CharacterBody3D
		var xf := Transform3D(cb.global_basis, foot)
		if cb.test_move(xf, Vector3.ZERO) or not cb.test_move(xf, Vector3.DOWN * 0.4):
			return NAN   # inside something, or nothing under the capsule
	# something solid under the floor's surface too (not a one-sided sliver over a void)
	if _ray(foot + Vector3.DOWN * 0.1, foot + Vector3.DOWN * 40.0).is_empty() and _ray(foot, foot + Vector3.DOWN * 0.3).is_empty():
		return NAN
	return gy

## The nearest standable spot to `c` (rings of 2 m out to SAFE_SEARCH_M, 12 directions; floors nearest to
## c's height first within a ring), or Vector3.INF.
const SAFE_SEARCH_M := 40.0
func _safe_spot(c: Vector3) -> Vector3:
	var r := 2.0
	while r <= SAFE_SEARCH_M:
		var best := Vector3.INF
		for k in 12:
			var a := TAU * k / 12.0
			var p := c + Vector3(cos(a) * r, 0.0, sin(a) * r)
			var gy := _standable(p)
			if not is_nan(gy) and (best == Vector3.INF or absf(gy - c.y) < absf(best.y - c.y)):
				best = Vector3(p.x, gy, p.z)
		if best != Vector3.INF:
			return best
		r += 2.0
	return Vector3.INF

## Floor guard (runs every physics tick):
##  * the rig is held (no physics) while the collision under it is not loaded;
##  * "fallen" = a surface between the feet and 1.6 m (the rig is inside
##    geometry: sunk through a floor), no floor at all under the head, or the
##    feet more than 0.5 m under the floor below the head;
##    then the rig goes back to the last position where it stood on a floor;
##  * the last good position is recorded while the rig stands on a floor that
##    the head ray agrees with (within 0.5 m).
var _last_good := Vector3.INF
var _good_t := 0.0
var _recoveries := 0
var _rig_log := 0.0
var _hold_nan_t := 0.0

## Perf round 2: the first fade-in waits for the pipeline warm-up (scripts/world/pipeline_warmup.gd)
var _warmup: Node

static var _story_wait := OS.get_environment("QC_STORY_WAIT") != "0"

## The story layers' streamer is still loading what it wants (behind the loading screen only).
func _story_busy() -> bool:
	if not _story_wait or StoryLayers.instance == null or not is_instance_valid(StoryLayers.instance):
		return false
	var s = StoryLayers.instance.streamer
	return s != null and is_instance_valid(s) and s.is_inside_tree() and s.busy()

func _warmup_done() -> bool:
	if _warmup == null:
		_warmup = preload("res://scripts/world/pipeline_warmup.gd").new()
		_warmup.name = "PipelineWarmup"
		_warmup.streamer = streamer
		add_child(_warmup)
	return _warmup.done()

## True while the rig is held (collision under it not loaded yet).
func holding() -> bool:
	return _hold

func _physics_process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_physics_process_body(delta)
	FrameProbe.add("quest_world.physics", Time.get_ticks_usec() - t0)

func _physics_process_body(delta: float) -> void:
	# seated in a vehicle (VehicleDriver sets guard_paused): the car body around the rig is not "inside geometry";
	# the guard ran anyway and sent the seated rig back every physics tick with a warning each time (6,987 in a
	# 200 s desktop freeway drive: log I/O every frame on the headset)
	if player == null or flying or guard_paused:
		return
	_region_guard()
	var pos := player.global_position
	if _hold:
		return
	# water round 10-27: never falling for ever (the 10-26 headset session fell off the Zancudo river mouth's beach into
	# a sea square with no collision and dropped 22 km in 70 s: this guard skipped squares with no sub-chunk, and the
	# rig had no swim state). A rig far under the world goes back: onto the water's surface where there is water
	# (it swims), else to where it last stood.
	if _below_world(pos):
		_recover_below_world(pos)
		return
	var swimming: bool = player is Player and (player as Player).swim.active()
	if swimming or water_height_at(pos) - pos.y > PlayerSwim.SWIM_START_DEPTH - 0.2:   # (or about to: out of a boat)
		return   # (deep water has no floor within the rays' reach, a diver's head is under the surface: not "fallen")
	if BoatDeckGuard.near_deck(get_tree(), pos) != null:
		return   # boats round 2: on (or by) a boat's deck, a floor of its own that moves; the map's floor is not it
	if not streamer.has_collision_cell(pos):
		return   # outside the converted area: no floor to compare with
	if not streamer.collision_ready_at(pos):
		player.set_physics_process(false)
		_hold = true
		print("[quest_world] collision under the rig not loaded at %s: holding" % pos)
		return
	# any surface between the feet and 1.6 m: the capsule (1.8 m) cannot stand
	# there, so the rig is inside geometry (sunk through a floor)
	var up := _ray(pos + Vector3.UP * 0.05, pos + Vector3.UP * 1.6)
	var gy := ground_y(pos)
	var fallen := not up.is_empty() or is_nan(gy) or pos.y < gy - 0.5
	if fallen:
		# (after a fast travel / respawn there is no last good spot yet: back to where it went, never to
		# the pack's spawn on the other side of the map)
		var back := _last_good if _last_good != Vector3.INF else (_target if _target != Vector3.INF else spawn_position())
		var by := ground_y(back)
		if not is_nan(by):
			back.y = by + 0.02
		player.global_position = back
		if player is CharacterBody3D:
			player.velocity = Vector3.ZERO
		_recoveries += 1
		push_warning("quest_world: rig below the floor at %s (floor %.2f, above-hit %s): back to %s" % [
			pos, gy, up.get("position", "none"), back])
		return
	_good_t += delta
	if player is CharacterBody3D and player.is_on_floor() and absf(pos.y - gy) < 0.5 and _good_t > 0.2:
		_good_t = 0.0
		_last_good = pos

## m: under this the rig is below anything in the map (the deepest static bounds of the install reach -462 m: the
## ocean trench; gta5_ybn_boxes_v2), or this far under where it last stood over a square with no collision at all
const WORLD_FLOOR_Y := -500.0
const FALL_LIMIT_M := 50.0
## m under the water's surface: past this a diver is below every sea floor
const DIVE_LIMIT_M := 500.0

func _below_world(pos: Vector3) -> bool:
	if pos.y < WORLD_FLOOR_Y:
		return true
	var wy := water_height_at(pos)
	if not is_nan(wy) and pos.y < wy - DIVE_LIMIT_M:
		return true
	# a square with no collision at all (the pack has none of the game's bounds there: nothing to land on), well under
	# where the rig last stood
	if _last_good != Vector3.INF and pos.y < _last_good.y - FALL_LIMIT_M and is_nan(wy) and streamer != null 			and not streamer.has_collision_cell(pos) and is_nan(ground_y(pos)):
		return true
	return false

func _recover_below_world(pos: Vector3) -> void:
	var wy := water_height_at(pos)
	var back: Vector3
	if not is_nan(wy):
		back = Vector3(pos.x, wy + PlayerSwim.EYE_ABOVE_SURFACE - PlayerSwim.EYE_HEIGHT, pos.z)   # swimming at the surface
	else:
		back = _last_good if _last_good != Vector3.INF else (_target if _target != Vector3.INF else spawn_position())
		var by := ground_y(back)
		if not is_nan(by):
			back.y = by + 0.02
	player.global_position = back
	if player is CharacterBody3D:
		(player as CharacterBody3D).velocity = Vector3.ZERO
	_recoveries += 1
	push_warning("quest_world: rig below the world at %s: back to %s%s" % [pos, back, " (the water's surface)" if not is_nan(wy) else ""])

## Prologue1 on the headset (11-16, FORMATS "Region jumps by any mover"): a jump of the rig into the region the streamer
## does not hold, by anything but the world's own fast travel, is a fast travel there. The new game's first scene
## (PRO_IG_1 in the North Yankton bank) is a synchronized scene holding the player: VrBody stands the VR view at the
## scene's ped behind its comfort fade, a 6.6 km move that never went through ScriptHost.move_entity, and the scripts'
## own catch-all (ScriptHost._follow_player_jump) skips jumps while the world is loading, which the headset's 42 s first
## load still was. The island stayed streamed and the player fell through a grey void, over and over (each fall sent
## back to Legion Square, each scene pose put back in the bank). The world's own moves never cross regions without
## switching first (teleport_to, teleport, the recoveries stay in the streamed region), so a crossing is always someone
## else's. A jump only (more than REGION_JUMP_M since the last check): flying or sailing on past the island's edge is
## not one (the game streams no North Yankton there either). QC_OLD_REGION_GUARD=1: off (as before).
const REGION_JUMP_M := 150.0
var _region_last := Vector3.INF
var _region_guard_on := -1   # (read on first use: the headset's --qc-env= lands after the static initialisers)
## Region jumps the guard turned into fast travels (the test and the logs).
var region_jumps := 0

## The region a move from `last` to `now` jumped into, or "" when it is no jump into another region the world can
## stream: `streamed` is the streamer's region, `have` answers whether a region's pack is mounted (Streamer.has_region).
static func region_jump(last: Vector3, now: Vector3, streamed: String, have: Callable) -> String:
	if last == Vector3.INF or last.distance_to(now) <= REGION_JUMP_M:
		return ""
	var r := region_for(now)
	return r if r != streamed and bool(have.call(r)) else ""

func _region_guard() -> void:
	if _region_guard_on < 0:
		_region_guard_on = 0 if OS.get_environment("QC_OLD_REGION_GUARD") == "1" else 1
	if _region_guard_on == 0 or player == null or streamer == null:
		return
	var p := player.global_position
	var last := _region_last
	_region_last = p
	if flying:
		return
	var r := region_jump(last, p, String(streamer.get("region")), _has_region)
	if r == "":
		return
	region_jumps += 1
	print("[quest_world] the rig jumped %.0f m into %s outside a fast travel: fast travel there" % [last.distance_to(p), r])
	teleport_to(p, rad_to_deg(player.rotation.y))
	_region_last = player.global_position

## Whether a region's pack is mounted (a method so tests can stand in for the files).
func _has_region(r: String) -> bool:
	return Streamer.has_region(r)

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("quest_world", Time.get_ticks_usec() - t0)

func _process_body(delta: float) -> void:
	if weather and streamer:
		streamer.hour = weather.hour()
		streamer.weather_name = String(weather.cur)
	if player == null:
		return
	_region_guard()
	# the game clock and the weather hold until the player is placed and the loading screen has gone
	var holding := not loaded or _hold or (_loading != null and is_instance_valid(_loading))
	if weather:
		weather.load_hold = holding
	Engine.set_meta(&"qc_world_loading", holding)
	if _hold and streamer.collision_ready_at(player.global_position):
		var at := player.global_position if _last_good == Vector3.INF else _last_good
		if not loaded:
			at = spawn_position() if _target == Vector3.INF else _target
		var gy := ground_y(at)
		# (combat round 7: also with no floor at all under the target: the Sandy Shores hospital's respawn point, where
		# the pack has no floor under the forecourt; the rig hung there and was sent back every tick)
		if not loaded and is_nan(_standable(at)):
			# a fast travel / respawn target with no floor the capsule can stand on (stability, 10-14:
			# the WASTED respawn at Pillbox Hill is inside the hospital, whose floors are not in the
			# pack: the rig stood on a car-park slab, fell through and was frozen): the nearest spot
			# within SAFE_SEARCH_M that is
			var safe := _safe_spot(at)
			if safe != Vector3.INF:
				print("[quest_world] no standing room at %s: nearest safe spot %s" % [at, safe])
				_target = safe
				at = safe
				gy = safe.y
		_hold_nan_t = _hold_nan_t + delta if is_nan(gy) else 0.0
		if _hold_nan_t > 10.0:
			# collision is in but has no floor under the rig (a pack without the
			# game's collision here): stop waiting, keep the rig where it is
			_hold = false
			_hold_nan_t = 0.0
			# the player must never be left frozen (stability, 10-14: no movement after a respawn)
			if not flying and not external_drive:
				player.set_physics_process(true)
			push_warning("quest_world: no floor under %s after 10 s; rig released" % at)
		elif not is_nan(gy):
			# stand on the floor that streamed in (never start inside it)
			player.global_position = Vector3(at.x, gy + 0.02, at.z)
			_hold = false
			if not flying and not external_drive:
				player.set_physics_process(true)
			print("[quest_world] collision in, standing at %s" % player.global_position)
	# stability round 12: collision loads in flight (streamer.col_inflight: their BVH builds run on the main thread),
	# a few more behind the loading screen than in play
	streamer.col_inflight = streamer.COL_INFLIGHT * (2 if not loaded else 1) if not OS.has_environment("QC_COL_INFLIGHT") else streamer.col_inflight
	FrameProbe.world_hold(not loaded)   # (a fast travel's loading screen: its compilations are not in-world)
	VehicleReflections.hold = not loaded   # (stability round 15: no probe renders behind the loading screen)
	if not loaded:
		if _t_start == 0:
			_t_start = Time.get_ticks_msec()
		# perf round 72 on High (12): the story layers' streamer too (its shown buildings: Paleto's shops; its warm
		# layers now load beside them, so they no longer land before the island's last unit). QC_STORY_WAIT=0: as before.
		_quiet = 0 if (streamer.busy() or _hold or _story_busy()) else _quiet + 1
		if _quiet > 0:
			_ready_frames += 1
		else:
			_ready_frames = 0
		if _ready_frames >= WARM_FRAMES and _warmup_done():
			loaded = true
			var secs := (Time.get_ticks_msec() - _t_start) / 1000.0
			print("[quest_world] everything around spawn resident in %.1f s (%s); fading in" % [secs, streamer.memory_report()])
			world_loaded.emit(secs)
			FrameProbe.world_in()   # (stability round 15: the in-world pipeline count starts here)
			if _loading:
				_loading.finish()
			# the drive's and the fight's effects (crash fires, explosions) compiled and their textures loaded on a
			# worker now, not on the main thread at the first crash (stability round 12)
			PtfxLibrary.warm_world()
			# a wreck's crackle (vehicle_model.gd set_burnt: a main-thread load at the first explosion, 10s of ms on
			# the desktop proxy) streamed in now
			var crackle := "res://gamedata/vehicles/_shared/vehicle_generic_burnt_out.png"
			if ResourceLoader.exists(crackle):
				LoaderWatch.request(crackle)
	var now := Time.get_ticks_msec() / 1000.0
	# (perf round 10: every 5 s, was every second: a print and a ray each time)
	if now - _rig_log >= 5.0:
		_rig_log = now
		var p := player.global_position
		var gy2 := ground_y(p)
		var sw := ""
		if player is Player and (player as Player).swim.active():
			var s: PlayerSwim = (player as Player).swim
			sw = " swim=%s water=%.2f air=%.2f" % [PlayerSwim.State.keys()[s.state].to_lower(), s.water_y, s.air]
		print("[rig] t=%.0f pos=(%.2f, %.2f, %.2f) floor=%.2f on_floor=%s hold=%s loaded=%s recoveries=%d%s" % [
			now, p.x, p.y, p.z, gy2, player.is_on_floor() if player is CharacterBody3D else false, _hold, loaded, _recoveries, sw])
	if flying:
		_fly(delta)

func _unhandled_input(event: InputEvent) -> void:
	if player == null:
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F:
		flying = not flying
		player.set_physics_process(not flying and not _hold)
		print("[quest_world] fly ", flying)

func _fly(delta: float) -> void:
	var input := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	var head: Node3D = player.head
	var fwd := -head.global_basis.z
	var right := head.global_basis.x
	var up := 0.0
	if Input.is_key_pressed(KEY_SPACE):
		up += 1.0
	if Input.is_key_pressed(KEY_C):
		up -= 1.0
	var v := right * input.x - fwd * input.y + Vector3.UP * up
	var speed := FLY_SPEED * (5.0 if Input.is_action_pressed("sprint") else 1.0)
	player.global_position += v * speed * delta
