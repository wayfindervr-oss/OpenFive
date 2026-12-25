class_name QuestPrefs
extends RefCounted
## The pause menu's settings (the game's PREF_* rows of pausemenu.xml) and what
## each one does in QuestCity.
##
## Storage:
##  * rows that drive the engine are written as launch arguments to
##    user://questcity_args.txt (the file QuestWorld.extra_args() reads first,
##    before the /sdcard copy), so the next launch starts with them;
##  * every row's index (including the rows with no meaning in VR, which stay
##    visible but inert) is kept in user://questcity_prefs.cfg so the menu
##    shows what the player chose.
## Rows marked "live" also apply at once (audio buses, HUD, radar, subtitles,
## FXAA / MSAA, shadow atlas and filter, SpaceWarp, turn speed); "restart" rows
## take effect at the next launch (the game's Graphics pages ask for a restart
## for the same kind of setting, see GfxPauseMenu).
##
## ENGINE maps a pref to [kind, steps or option, live?, restart?, note].
## kind: "list" (option value list from pausemenu.xml or filled by code),
## "slider" (0..steps), "inert" (shown as the game shows it, does nothing here).

const ARGS_FILE := "user://questcity_args.txt"
const SDCARD_ARGS_FILE := "/sdcard/Android/data/com.questcity.game/files/questcity_args.txt"
const CFG_FILE := "user://questcity_prefs.cfg"
const PRESETS := Quality.ORDER   # very_low, low, normal, high, very_high, ultra
## The Graphics Preset row (top of the Graphics page; user-approved 10-28, FORMATS "VR differences (allowed)" >
## "Graphics Preset"): Very Low ... Ultra (the levels of PRESETS), then Custom. Choosing a level writes
## `--quality=` and puts every row of PRESET_ROWS back to that level's values (level_value: the tables of
## scripts/core/quality.gd); changing one of those rows afterwards shows Custom. Not stored: shown from the rows.
const PREF_GFX_PRESET := "QC_PREF_GFX_PRESET"
const PRESET_CUSTOM := 6
## The rows the Graphics Preset sets (both Graphics pages)
const PRESET_ROWS := ["PREF_GFX_POST_FX", "PREF_GFX_TEXTURE_QUALITY", "PREF_GFX_SHADER_QUALITY", "PREF_GFX_SHADOW_QUALITY",
	"PREF_GFX_SHADOW_SOFTNESS", "PREF_GFX_PARTICLES_QUALITY", "PREF_GFX_GRASS_QUALITY", "PREF_GFX_FXAA", "PREF_GFX_MSAA",
	"PREF_GFX_REFLECTION_QUALITY", "PREF_GFX_CITY_DENSITY", "PREF_GFX_DIST_SCALE", "PREF_ADV_GFX_MAX_LOD", "PREF_GFX_SCALING",
	"QC_PREF_SPACEWARP", "PREF_GFX_ANISOTROPIC_FILTERING"]
## the prefs file's "meta/preset_names": 2 since the presets took the menu's names (10-28; Quality.OLD_NAMES). The
## file holds indices (unchanged order), the names are in the arguments file (migrated: Quality.migrate_args).
const PRESET_NAMES_VERSION := 2
## Levels below the game's lowest ("Normal") on some Graphics rows: a VR / Quest-forced addition (FORMATS "VR
## differences (allowed)"; scripts/core/quality.gd). pref -> how many entries go in front of the game's own list,
## labelled with the game's own text ("Very Low", "Low"). Stored indices count them (prefs file "meta/levels" 1;
## older files are moved up on load).
const LOWER := {"PREF_GFX_POST_FX": 2, "PREF_GFX_TEXTURE_QUALITY": 2, "PREF_GFX_SHADER_QUALITY": 1,
	"PREF_GFX_SHADOW_QUALITY": 2, "PREF_GFX_REFLECTION_QUALITY": 2}
## the game text (global table, by hash) of the added entries: "Very Low", "Low"
const LOWER_LABELS := ["17fc7dba", "13d7c301"]
const LEVELS_VERSION := 1
## The SpaceWarp row: no row of the game's Graphics pages covers it (see GfxPauseMenu.EXTRA_ROWS)
const PREF_SPACEWARP := "QC_PREF_SPACEWARP"
## The vehicle entry row (Camera page): getting in / out with the game's first-person clips (On) or the comfort fade
## (Off); VehicleDriver.entry_animated, `--veh-entry=fade`. A VR addition (FORMATS "VR differences (allowed)").
const PREF_VEH_ENTRY := "QC_PREF_VEH_ENTRY"
## The first-person body row (Camera page): Hands only (0, the default: the arms between the shoulder and the wrist
## are not drawn, VrBodyHands) or Full arms (1, `--full-arms`). User-approved 2026-10-20 (FORMATS "VR differences (allowed)").
const PREF_FP_BODY := "QC_PREF_FP_BODY"
## The Realism: Fuel row (Display page): Off (0, the default) / On (1, `--realism-fuel`). An OPTIONAL MODE, not in GTA V
## (user-approved 2026-10-20; FORMATS "Optional modes (not 1:1)"): scripts/realism/realism_fuel.gd.
const PREF_REALISM_FUEL := "QC_PREF_REALISM_FUEL"
## The Online map extras row (Display page): Off (0, the default) / On (1, `--online-extras`). An OPTIONAL MODE, not in
## GTA V's story mode (user-approved 2026-10-25; FORMATS "Optional modes (not 1:1)"): scripts/world/online_extras.gd.
const PREF_ONLINE_EXTRAS := "QC_PREF_ONLINE_EXTRAS"
## The World menu row (Display page): Off (0, the default) / On (1, `--world-menu`). An OPTIONAL MODE, not in GTA V
## (user-approved 2026-10-26; FORMATS "Optional modes (not 1:1)" > "World menu"): scripts/world_menu/world_menu.gd.
const PREF_WORLD_MENU := "QC_PREF_WORLD_MENU"
## The FPS Counter row (Display page): On (1, the default; user request 10-28) / Off (0, `--no-fps-counter`). Not in GTA V
## (FORMATS "VR differences (allowed)" > "FPS counter"): scripts/core/perf_hud.gd.
const PREF_FPS_COUNTER := "QC_PREF_FPS_COUNTER"
## The Character switching row (Display page): Off (0, the default) / On (1, `--char-switch`). An OPTIONAL MODE: the
## game's own character switch in free roam (user-approved 2026-10-27; FORMATS "Optional modes (not 1:1)" >
## "Character switching in free roam"): scripts/switch/free_roam_switch.gd.
const PREF_CHAR_SWITCH := "QC_PREF_CHAR_SWITCH"
## The Self Radio Volume Match row (Audio page): On (1, the default, as the user asked on 10-30) / Off (0: the player's
## tracks at their own level, 0 dB, as the game plays them). An OPTIONAL MODE, not in GTA V (user-approved 2026-10-30;
## FORMATS "Optional modes (not 1:1)" > "Self Radio volume match"): each user track at the stations' playback loudness
## (GtaSelfRadio.track_gain_db). A live row (no restart, no launch argument).
const PREF_SR_LEVEL := "QC_PREF_SR_LEVEL"
## The Physical reloading row (Display page): On (1, the default, as the user asked on 11-05) / Off (0,
## `--no-physical-reload`). An OPTIONAL MODE, not in GTA V (user-approved 2026-11-05; FORMATS "Optional modes (not 1:1)"
## > "Physical reloading"): the VR hands drop, load and rack the magazine (scripts/combat/physical_reload*.gd). Live.
const PREF_PHYSICAL_RELOAD := "QC_PREF_PHYSICAL_RELOAD"
## The Hand pickup row (Display page): On (1, the default, as the user asked on 11-17) / Off (0, `--no-hand-pickup`). An
## OPTIONAL MODE, not in GTA V (user-approved 2026-11-17; FORMATS "Optional modes (not 1:1)" > "Hand pickup"): the VR
## hands take, carry and throw loose map props (scripts/physics/hand_pickup.gd). Live.
const PREF_HAND_PICKUP := "QC_PREF_HAND_PICKUP"
## The Refresh Rate row (Advanced Graphics page): 72 Hz (0, the default) / 60 Hz (1, `--refresh-60`). A VR display
## setting (user request 2026-11-06; FORMATS "VR differences (allowed)" > "Refresh rate"): scripts/core/refresh_rate.gd. Live.
const PREF_REFRESH_RATE := "QC_PREF_REFRESH_RATE"
## The Frame Pacing row (Advanced Graphics page): Off (0, the default: free-running 72 Hz) / 45 fps @ 90 Hz (1,
## `--frame-lock=45`) / 36 fps @ 72 Hz (2, `--frame-lock=36`). A VR display setting (user request 2026-11-07; FORMATS
## "VR differences (allowed)" > "Frame pacing"): scripts/core/frame_lock.gd. Live.
const PREF_FRAME_PACING := "QC_PREF_FRAME_PACING"

## Rows wired to the engine. Everything else visible in the menu is inert.
const ENGINE := {
	# Graphics
	PREF_GFX_PRESET: "preset",                 # Very Low ... Ultra -> `--quality=` very_low ... ultra; Custom
	# Post FX Quality: shown at the preset's level; does nothing of its own (the game's post effects -- motion blur,
	# depth of field, bloom, lens effects -- are off on every preset, CLAUDE.md budget). Until 10-28 it chose the preset.
	"PREF_GFX_POST_FX": "post_fx",
	"PREF_GFX_TEXTURE_QUALITY": "tex",         # Normal / High / Very High -> pages from 512 / 1024 px one level down / full
	"PREF_GFX_SHADER_QUALITY": "shading",      # Normal / High / Very High -> per-vertex / per-pixel / per-pixel + normal maps
	"PREF_GFX_SHADOW_QUALITY": "atlas",        # Normal / High / Very High -> shadow atlas 1024 / 2048 / 4096
	"PREF_GFX_SHADOW_SOFTNESS": "shadow_filter",  # Sharp / Soft / Softer / Softest -> soft shadow filter quality 0..3
	"PREF_GFX_PARTICLES_QUALITY": "ptfx",      # Normal = no ambient particle effects
	"PREF_GFX_GRASS_QUALITY": "grass",         # Normal = no grass / procedural plants
	"PREF_GFX_FXAA": "fxaa",
	"PREF_GFX_MSAA": "msaa",
	"PREF_GFX_ANISOTROPIC_FILTERING": "aniso",   # Off / x2 / x4 / x8 / x16 -> the viewport's anisotropic level (live)
	"PREF_GFX_REFLECTION_QUALITY": "reflections",   # Very Low = no vehicle / wet reflection probe, Low = refreshed x1/4
	"PREF_GFX_CITY_DENSITY": "density",        # slider: peds and traffic density, 0 = off
	"PREF_GFX_DIST_SCALE": "dist",             # slider: streamer open radii
	"PREF_ADV_GFX_MAX_LOD": "far",             # slider: far-field distance
	"PREF_GFX_SCALING": "render_scale",        # Frame Scaling Mode -> XR render target size
	PREF_SPACEWARP: "spacewarp",
	PREF_VEH_ENTRY: "veh_entry",
	PREF_FP_BODY: "fp_body",
	PREF_REALISM_FUEL: "realism_fuel",
	PREF_ONLINE_EXTRAS: "online_extras",
	PREF_WORLD_MENU: "world_menu",
	PREF_FPS_COUNTER: "fps_counter",
	PREF_CHAR_SWITCH: "char_switch",
	PREF_SR_LEVEL: "sr_level",
	PREF_PHYSICAL_RELOAD: "physical_reload",
	PREF_HAND_PICKUP: "hand_pickup",
	PREF_REFRESH_RATE: "refresh",
	PREF_FRAME_PACING: "frame_lock",
	# Audio
	"PREF_SFX_VOLUME": "sfx",
	"PREF_MUSIC_VOLUME": "music",
	"PREF_DIAG_BOOST": "dialogue",
	"PREF_RADIO_STATION": "radio",
	"PREF_UR_PLAYMODE": "ur_mode",             # Self Radio Mode: Radio / Sequential / Random (GtaSelfRadio)
	"PREF_UR_AUTOSCAN": "ur_autoscan",         # Auto-Scan for Music: a quick scan at start-up (GtaUserMusic)
	# Display
	"PREF_RADAR_MODE": "radar",
	"PREF_DISPLAY_HUD": "hud",
	"PREF_SUBTITLES": "subtitles",
	"PREF_SAFEZONE_SIZE": "safezone",
	# Gamepad
	"PREF_FPS_LOOK_SENSITIVITY": "turn_speed",
	"PREF_VIBRATION": "vibration",
}
## Settings audit (user 2026-11-07: "if we have a setting that isn't connected to anything, then don't display it"):
## ENGINE knobs that reach nothing. post_fx writes no argument and nothing reads it (the game's post effects are off on
## every preset); vibration has no reader (no haptics path reads the pref).
const INERT_KNOBS := ["post_fx", "vibration"]

## Whether a pref row does anything here: an ENGINE row whose knob reaches the engine (launch arguments, apply_live,
## a live hook, a reader: AudioBuses, GameUi, the subtitles bridge, Self Radio, the player's turn speed ...).
## Everything else on the game's pages is inert (GfxPauseMenu hides it unless QC_OLD_SHOW_ALL_ROWS=1).
static func is_active(pref: String) -> bool:
	return ENGINE.has(pref) and not (str(ENGINE[pref]) in INERT_KNOBS)

## Rows with no meaning in VR: the value they show, chosen to say what QuestCity does
## (no motion blur, no AO, VSync by the compositor, story mode only, no head bob ...).
## Sliders not listed sit at the middle step.
const INERT_DEFAULTS := {
	"PREF_GFX_DXVERSION": 2, "PREF_VID_VSYNC": 1, "PREF_VID_PAUSE_ON_FOCUS_LOSS": 1,
	"PREF_GFX_MB_STRENGTH": 0, "PREF_ADV_GFX_SHADOWS_DIST_MULT": 0, "PREF_AUDIO_MUTE_ON_FOCUS_LOSS": 1,
	"PREF_TARGET_CONFIG": 3, "PREF_RETICULE_SIZE": 0, "PREF_STARTUP_FLOW": 0, "PREF_LANDING_PAGE": 0,
}
const RESTART := ["preset", "tex", "shading", "ptfx", "grass", "density", "dist", "far", "render_scale", "radio", "reflections"]
## Sliders: 10 steps (0..10) for every MENU_OPTION_SLIDER row; the game fills the step
## count in code, 10 is what its PC menu shows for the volume rows.
const SLIDER_STEPS := 10
## Round 10: the Gamepad page's sensitivity sliders cannot be 10-step rows. The slider fill is
## PauseMenuColourBar.setPercentageBar: Math.round(w * p / 100) units with w 125 and p = 100 / steps *
## index (PauseMenuSettingsTextItem.barValsList), and the references show both sensitivities at 45 units
## (61.9 px of the 172-px bar, every ui_pause_*_04 and gamepad walk frame): 10 steps give 37.5 or 50.
## The count is set in code (no data file has it); 14 steps at index 5 gives round(44.6) = 45.
const SLIDER_STEPS_GAMEPAD_SENS := 14
const GAMEPAD_SENS := ["PREF_CONTROLLER_SENSITIVITY", "PREF_LOOK_AROUND_SENSITIVITY",
	"PREF_FPS_LOOK_SENSITIVITY", "PREF_FPS_AIM_SENSITIVITY"]

## The step count of a slider row.
static func slider_steps(pref: String) -> int:
	return SLIDER_STEPS_GAMEPAD_SENS if pref in GAMEPAD_SENS else SLIDER_STEPS
const SCALING := [1.0, 0.5, 0.667, 0.75, 0.834, 1.25, 1.5, 1.75, 2.0, 2.5]   # MENU_OPTION_GFX_SCALING (Off = x1)

## captures and tests point these at scratch files (never the player's own)
static var ARGS_OVERRIDE := ""
static var CFG_OVERRIDE := ""
static var _inst: QuestPrefs

static func args_path() -> String:
	return ARGS_OVERRIDE if not ARGS_OVERRIDE.is_empty() else ARGS_FILE

static func cfg_path() -> String:
	return CFG_OVERRIDE if not CFG_OVERRIDE.is_empty() else CFG_FILE
signal changed(pref: String)

var values: Dictionary = {}     # pref -> int (option index / slider step)
var cfg := ConfigFile.new()
var args := PackedStringArray()
## live hooks (set by the game: GameUi, main.gd): pref -> Callable(value)
var hooks: Dictionary = {}

static func get_prefs() -> QuestPrefs:
	if _inst == null:
		_inst = QuestPrefs.new()
		_inst.load_all()
	return _inst

static func read_args() -> PackedStringArray:
	if ARGS_OVERRIDE.is_empty():
		return LaunchGuard.file_args()   # (the crash-loop guard's view of the file)
	for p in [args_path()]:
		if FileAccess.file_exists(p):
			var line := FileAccess.get_file_as_string(p).strip_edges()
			if not line.is_empty():
				return Quality.migrate_args(line.split(" ", false))
	return PackedStringArray()

func load_all() -> void:
	args = read_args()
	cfg.load(cfg_path())
	for k in cfg.get_section_keys("prefs") if cfg.has_section("prefs") else PackedStringArray():
		values[k] = int(cfg.get_value("prefs", k, 0))
	# a prefs file from before the Very Low / Low entries: its indices move up by the entries added in front
	if int(cfg.get_value("meta", "levels", 0)) < LEVELS_VERSION:
		for k in LOWER:
			if values.has(k):
				values[k] = int(values[k]) + int(LOWER[k])
				cfg.set_value("prefs", k, values[k])
		cfg.set_value("meta", "levels", LEVELS_VERSION)
		cfg.save(cfg_path())
	# (the preset names: nothing to move in this file, its indices keep their order; the arguments file's old names
	# were migrated as it was read, and are written back in the new names with the marker at the next change)
	if int(cfg.get_value("meta", "preset_names", 0)) < PRESET_NAMES_VERSION:
		cfg.set_value("meta", "preset_names", PRESET_NAMES_VERSION)
		cfg.save(cfg_path())

func default_preset() -> String:
	return Quality.default_preset()

## The preset as written (or the device default). The arguments are in the new names here (LaunchGuard.file_args
## and read_args migrate a file's old `--quality=`, Quality.cmdline_args the command line's).
func preset() -> String:
	var q := Quality.preset_from(args)
	if q.is_empty():
		q = Quality.preset_from(Quality.cmdline_args())
	return q if not q.is_empty() else default_preset()

func has_arg(a: String) -> bool:
	return a in args or a in OS.get_cmdline_user_args()

func arg_value(prefix: String, default := "") -> String:
	for a in args:
		if a.begins_with(prefix):
			return a.trim_prefix(prefix)
	for a in OS.get_cmdline_user_args():
		if a.begins_with(prefix):
			return a.trim_prefix(prefix)
	return default

## The value a row shows: the stored choice, else what the engine runs with now.
func get_value(pref: String, default := 0) -> int:
	if pref == PREF_SPACEWARP and not SpaceWarp.offered():
		return 0   # (no row then: a stored On must not show the preset as Custom)
	if values.has(pref):
		return int(values[pref])
	return engine_default(pref, default)

## A preset's streaming value (Quality.STREAM; "ultra" has no entry: the data's own distances and textures)
static func _stream(q: String, key: String) -> Variant:
	return Quality.STREAM.get(q, {}).get(key, {"open": 1.0, "far": 0.0, "tex": 0}[key])

## What a Graphics row shows on level `lvl` (Quality.ORDER index) with none of the row's own arguments: the
## values a fresh install of that preset runs with. The Graphics Preset row sets these, and shows the level only
## while every row of PRESET_ROWS is at them.
static func level_value(pref: String, lvl: int) -> int:
	return knob_value(str(ENGINE.get(pref, "")), str(PRESETS[clampi(lvl, 0, PRESETS.size() - 1)]), PackedStringArray())

## A Graphics row's value on preset `q` with the launch arguments `a` (the row's own arguments first, then the
## preset's value from the tables of scripts/core/quality.gd). -1: not a preset row's knob.
static func knob_value(knob: String, q: String, a: PackedStringArray) -> int:
	match knob:
		"post_fx":
			return PRESETS.find(q)
		"tex":
			var t := int(LaunchGuard.raw(a, "--tex-min=")) if not LaunchGuard.raw(a, "--tex-min=").is_empty() else int(_stream(q, "tex"))
			return {128: 0, 256: 1, 512: 2, 1024: 3}.get(t, 4)
		"shading":
			if "--vlit-cutout" in a:
				return 0
			if "--vertex-lighting" in a:
				return 1
			if "--pixel-lighting" in a:
				return 2 if "--no-normal-maps" in a else 3
			var vlit: Array = Quality.STREAM.get(q, {}).get("vlit", [])
			return 0 if "cutout" in vlit else (1 if not vlit.is_empty() else 3)
		"atlas":
			# (no sun shadows up to Normal: Quality.sun_shadows)
			if "--no-shadows" in a or (not Quality.sun_shadows(q) and LaunchGuard.raw(a, "--shadow-atlas=").is_empty()):
				return 0
			var at := int(LaunchGuard.raw(a, "--shadow-atlas="))
			if at == 0:
				at = int(Quality.SHADOW_ATLAS.get(q, 2048))
			return 1 if at <= 512 else (2 if at <= 1024 else (3 if at <= 2048 else 4))
		"reflections":
			return LaunchGuard.choice(a, "--reflections=", [0, 1, 2], int(Quality.REFLECTIONS.get(q, 2)))
		"shadow_filter":
			return LaunchGuard.choice(a, "--shadow-filter=", [0, 1, 2, 3], int(Quality.SHADOW_FILTER.get(q, 2)))
		"ptfx":
			# (no ambient particle effects up to Normal: main.gd)
			return 0 if "--no-ptfx" in a or Quality.normal_or_lower(q) else 2
		"grass":
			# (no grass / plant layers below Normal: quest_world.gd; the headset layers from Normal to Very High,
			# the desktop side path on Ultra; any level above the first draws them)
			if "--no-grass" in a or Quality.below_normal(q):
				return 0
			return {"normal": 1, "high": 1, "very_high": 2}.get(q, 3)
		"fxaa":
			return LaunchGuard.choice(a, "--fxaa=", [0, 1], 1 if q == "ultra" else 0)
		"msaa":
			return {0: 0, 2: 1, 4: 2, 8: 3}.get(LaunchGuard.choice(a, "--msaa=", [0, 2, 4, 8], 2), 1)
		"aniso":
			# Off, x2, x4, x8, x16: the option list's order exactly (Quality.ANISO)
			return Quality.aniso(q, a)
		"density":
			if "--no-population" in a:
				return 0
			var d := LaunchGuard.num(a, "--pop-density=", float(Quality.POP_DENSITY.get(q, 1.0)), 0.0, 1.0)
			return clampi(roundi(d * SLIDER_STEPS), 0, SLIDER_STEPS)
		"dist":
			var k := LaunchGuard.num(a, "--dist-scale=", float(_stream(q, "open")), 0.0, 10.0)
			return clampi(roundi(k * SLIDER_STEPS), 1, SLIDER_STEPS)
		"far":
			var f := LaunchGuard.num(a, "--far=", float(_stream(q, "far")), 0.0, 1.0e6)
			return SLIDER_STEPS if f <= 0.0 else clampi(roundi(f / 2000.0), 0, SLIDER_STEPS)
		"render_scale":
			var m := LaunchGuard.num(a, "--render-scale=", float(Quality.RENDER_SCALE.get(q, 1.0)), 0.5, 2.5)
			var best := 0
			for i in SCALING.size():
				if absf(SCALING[i] - m) < absf(SCALING[best] - m):
					best = i
			return best
		"spacewarp":
			if "--spacewarp" in a:
				return 1
			if "--no-spacewarp" in a:
				return 0
			return 1 if bool(Quality.SPACEWARP.get(q, false)) else 0
	return -1

## The Graphics Preset row: the level (Quality.ORDER index) while every row of PRESET_ROWS is at that level's
## values, else PRESET_CUSTOM. `overlay`: pref -> value not applied yet (the Graphics pages' pending changes); a
## level chosen in it counts as applied (choosing a level resets every row; only rows changed after it count).
func preset_row(overlay: Dictionary = {}) -> int:
	var lvl := PRESETS.find(preset())
	var chosen := int(overlay.get(PREF_GFX_PRESET, -1))
	if chosen >= PRESET_CUSTOM:
		return PRESET_CUSTOM
	if chosen >= 0:
		for p in PRESET_ROWS:
			if overlay.has(p) and int(overlay[p]) != level_value(p, chosen):
				return PRESET_CUSTOM
		return chosen
	for p in PRESET_ROWS:
		if int(overlay.get(p, get_value(p))) != level_value(p, lvl):
			return PRESET_CUSTOM
	return lvl

func engine_default(pref: String, fallback: int) -> int:
	var q := preset()
	var knob: String = ENGINE.get(pref, "")
	if knob == "preset":
		return preset_row()
	if pref in PRESET_ROWS:
		return knob_value(knob, q, args + OS.get_cmdline_user_args())
	match knob:
		"veh_entry":
			return 0 if has_arg("--veh-entry=fade") else 1
		"fp_body":
			return 1 if has_arg("--full-arms") else 0
		"realism_fuel":
			return 1 if has_arg("--realism-fuel") else 0
		"online_extras":
			return 1 if has_arg("--online-extras") else 0
		"world_menu":
			return 1 if has_arg("--world-menu") else 0
		"fps_counter":
			return 0 if has_arg("--no-fps-counter") else 1
		"physical_reload":
			return 0 if has_arg("--no-physical-reload") else 1
		"hand_pickup":
			return 0 if has_arg("--no-hand-pickup") else 1
		"refresh":
			return 1 if has_arg(RefreshRate.ARG_60) else 0
		"frame_lock":
			return FrameLock.row_of(args + OS.get_cmdline_user_args())
		"char_switch":
			return 1 if has_arg("--char-switch") else 0
		"sfx", "music":
			return SLIDER_STEPS
		"dialogue":
			return 0
		"radio", "ur_mode":
			return 0   # Self Radio Mode: Radio (INFERRED default)
		"ur_autoscan":
			return 1   # On (INFERRED default: the player's music is picked up without a menu visit)
		"sr_level":
			return 1   # On (the user's 10-30 request: every station at the same volume)
		"radar", "hud", "subtitles", "vibration":
			return 1
		"safezone":
			return 7
		"turn_speed":
			return SLIDER_STEPS_GAMEPAD_SENS / 2
	return int(INERT_DEFAULTS.get(pref, fallback))

## Sets a row's value: stores it, updates the launch arguments for engine rows,
## runs the live hook. Returns true when the change needs a restart to take effect.
func set_value(pref: String, v: int) -> bool:
	if pref == PREF_GFX_PRESET:
		return set_preset(v)
	var before := get_value(pref)
	values[pref] = v
	cfg.set_value("prefs", pref, v)
	cfg.save(cfg_path())
	var knob: String = ENGINE.get(pref, "")
	if knob.is_empty():
		changed.emit(pref)
		return false
	_write_knob(knob, v)
	save_args()
	apply_live(pref)
	changed.emit(pref)
	# the sun's shadows on / off (Shadow Quality Very Low) take a restart; the atlas size is live
	return knob in RESTART or (knob == "atlas" and (v == 0) != (before == 0))

## The Graphics Preset row: level `lvl` (Quality.ORDER index) written as `--quality=` (new names, with the
## marker) and every row of PRESET_ROWS back to that level's values (their stored choices and launch arguments
## dropped: exactly a fresh install of that preset). Custom (PRESET_CUSTOM) changes nothing. Returns true (a
## preset takes a restart) unless nothing changed.
func set_preset(lvl: int) -> bool:
	if lvl < 0 or lvl >= PRESETS.size():
		changed.emit(PREF_GFX_PRESET)
		return false
	for p in PRESET_ROWS:
		values.erase(p)
		if cfg.has_section_key("prefs", p):
			cfg.erase_section_key("prefs", p)
		var k: String = ENGINE.get(p, "")
		if KNOB_ARGS.has(k):
			_replace(KNOB_ARGS[k], PackedStringArray())
	cfg.save(cfg_path())
	_write_knob("preset", lvl)
	save_args()
	for p in PRESET_ROWS:
		apply_live(p)
	changed.emit(PREF_GFX_PRESET)
	return true

func _replace(prefixes: Array, add: PackedStringArray) -> void:
	var out := PackedStringArray()
	for a in args:
		var keep := true
		for p in prefixes:
			if a == p or (str(p).ends_with("=") and a.begins_with(p)):
				keep = false
		if keep:
			out.append(a)
	out.append_array(add)
	args = out

func _write_knob(knob: String, v: int) -> void:
	match knob:
		"preset":
			# (the new names, marked: Quality.preset_from reads an unmarked "low" / "high" as an old name)
			_replace(["--quality=", Quality.PRESET_NAMES_ARG], PackedStringArray(["--quality=" + PRESETS[clampi(v, 0, PRESETS.size() - 1)],
				Quality.PRESET_NAMES_ARG]))
		"tex":
			_replace(["--tex-min="], PackedStringArray(["--tex-min=%d" % [128, 256, 512, 1024, 0][clampi(v, 0, 4)]]))
		"shading":
			var add := PackedStringArray()
			match v:
				0: add = ["--vertex-lighting", "--vlit-cutout", "--no-normal-maps"]
				1: add = ["--vertex-lighting", "--no-normal-maps"]
				2: add = ["--pixel-lighting", "--no-normal-maps"]
				_: add = ["--pixel-lighting"]
			_replace(["--vertex-lighting", "--vlit-cutout", "--pixel-lighting", "--no-normal-maps"], add)
		"atlas":
			if v <= 0:
				_replace(["--shadow-atlas=", "--no-shadows"], PackedStringArray(["--no-shadows"]))
			else:
				_replace(["--shadow-atlas=", "--no-shadows"], PackedStringArray(["--shadow-atlas=%d" % [512, 1024, 2048, 4096][clampi(v - 1, 0, 3)]]))
		"reflections":
			_replace(["--reflections="], PackedStringArray(["--reflections=%d" % v]) if v < 2 else PackedStringArray())
		"shadow_filter":
			_replace(["--shadow-filter="], PackedStringArray(["--shadow-filter=%d" % clampi(v, 0, 3)]))
		"ptfx":
			_replace(["--no-ptfx"], PackedStringArray(["--no-ptfx"]) if v == 0 else PackedStringArray())
		"grass":
			_replace(["--no-grass"], PackedStringArray(["--no-grass"]) if v == 0 else PackedStringArray())
		"fxaa":
			_replace(["--fxaa="], PackedStringArray(["--fxaa=%d" % v]))
		"msaa":
			_replace(["--msaa="], PackedStringArray(["--msaa=%d" % [0, 2, 4, 8][clampi(v, 0, 3)]]))
		"aniso":
			_replace(["--aniso="], PackedStringArray(["--aniso=%d" % clampi(v, 0, 4)]))
		"density":
			if v <= 0:
				_replace(["--no-population", "--pop-density="], PackedStringArray(["--no-population"]))
			else:
				_replace(["--no-population", "--pop-density="], PackedStringArray(["--pop-density=%.1f" % (float(v) / SLIDER_STEPS)]))
		"dist":
			_replace(["--dist-scale="], PackedStringArray(["--dist-scale=%.1f" % (float(maxi(v, 1)) / SLIDER_STEPS)]))
		"far":
			_replace(["--far="], PackedStringArray(["--far=%d" % (0 if v >= SLIDER_STEPS else maxi(v, 1) * 2000)]))
		"render_scale":
			_replace(["--render-scale="], PackedStringArray(["--render-scale=%.3f" % SCALING[clampi(v, 0, SCALING.size() - 1)]]))
		"spacewarp":
			_replace(["--spacewarp", "--no-spacewarp"], PackedStringArray(["--spacewarp" if v == 1 else "--no-spacewarp"]))
		"veh_entry":
			_replace(["--veh-entry="], PackedStringArray([] if v == 1 else ["--veh-entry=fade"]))
		"fp_body":
			_replace(["--full-arms"], PackedStringArray(["--full-arms"] if v == 1 else []))
		"realism_fuel":
			_replace(["--realism-fuel"], PackedStringArray(["--realism-fuel"] if v == 1 else []))
		"online_extras":
			_replace(["--online-extras"], PackedStringArray(["--online-extras"] if v == 1 else []))
		"world_menu":
			_replace(["--world-menu"], PackedStringArray(["--world-menu"] if v == 1 else []))
		"fps_counter":
			_replace(["--no-fps-counter"], PackedStringArray([] if v == 1 else ["--no-fps-counter"]))
		"physical_reload":
			_replace(["--no-physical-reload"], PackedStringArray([] if v == 1 else ["--no-physical-reload"]))
		"hand_pickup":
			_replace(["--no-hand-pickup"], PackedStringArray([] if v == 1 else ["--no-hand-pickup"]))
		"refresh":
			_replace([RefreshRate.ARG_60], PackedStringArray([RefreshRate.ARG_60] if v == 1 else []))
		"frame_lock":
			_replace([FrameLock.ARG], FrameLock.arg_of_row(v))
		"char_switch":
			_replace(["--char-switch"], PackedStringArray(["--char-switch"] if v == 1 else []))
		"radio":
			var st := radio_stations()
			if v <= 0 or v > st.size():
				_replace(["--fav-radio="], PackedStringArray())
			else:
				_replace(["--fav-radio="], PackedStringArray(["--fav-radio=" + str(st[v - 1])]))
		_:
			pass   # live-only rows (audio, HUD ...) are kept in the prefs file

func save_args() -> void:
	var f := FileAccess.open(args_path(), FileAccess.WRITE)
	if f:
		f.store_string(" ".join(args))
		f.close()
	else:
		push_error("pause menu: cannot write %s (%s)" % [args_path(), FileAccess.get_open_error()])

## The launch arguments each engine knob writes (Restore Defaults drops them).
const KNOB_ARGS := {
	"preset": ["--quality=", Quality.PRESET_NAMES_ARG], "tex": ["--tex-min="], "shading": ["--vertex-lighting", "--vlit-cutout", "--pixel-lighting", "--no-normal-maps"],
	"atlas": ["--shadow-atlas=", "--no-shadows"], "reflections": ["--reflections="], "shadow_filter": ["--shadow-filter="], "ptfx": ["--no-ptfx"], "grass": ["--no-grass"],
	"fxaa": ["--fxaa="], "msaa": ["--msaa="], "aniso": ["--aniso="], "density": ["--no-population", "--pop-density="], "dist": ["--dist-scale="],
	"far": ["--far="], "render_scale": ["--render-scale="], "spacewarp": ["--spacewarp", "--no-spacewarp"], "radio": ["--fav-radio="], "veh_entry": ["--veh-entry="], "fp_body": ["--full-arms"], "realism_fuel": ["--realism-fuel"],
	"online_extras": ["--online-extras"], "world_menu": ["--world-menu"], "fps_counter": ["--no-fps-counter"], "char_switch": ["--char-switch"],
	"physical_reload": ["--no-physical-reload"], "hand_pickup": ["--no-hand-pickup"], "refresh": ["--refresh-60"],
	"frame_lock": ["--frame-lock="]}

## What Restore Defaults would put each pref at, without changing anything: the engine's own
## value with the prefs' launch arguments dropped. `fallbacks`: pref -> the value a row the engine
## does not drive shows (the menu's sliders sit at the middle step).
func defaults_of(fallbacks: Dictionary) -> Dictionary:
	var tmp := QuestPrefs.new()
	tmp.args = args.duplicate()
	for p in fallbacks:
		var k: String = ENGINE.get(p, "")
		if KNOB_ARGS.has(k):
			tmp._replace(KNOB_ARGS[k], PackedStringArray())
	var out := {}
	for p in fallbacks:
		out[p] = tmp.engine_default(p, int(fallbacks[p]))
	return out

## Restore Defaults on a page: every row of the page back to the engine's own value.
func restore(prefs: Array) -> void:
	for p in prefs:
		values.erase(p)
		if cfg.has_section_key("prefs", p):
			cfg.erase_section_key("prefs", p)
	cfg.save(cfg_path())
	var knobs: Array = []
	for p in prefs:
		if ENGINE.has(p):
			knobs.append(ENGINE[p])
	for k in knobs:
		if KNOB_ARGS.has(k):
			_replace(KNOB_ARGS[k], PackedStringArray())
	save_args()
	for p in prefs:
		apply_live(p)

# ---------------------------------------------------------------------------
# live application

func apply_live(pref: String) -> void:
	var v := get_value(pref)
	match ENGINE.get(pref, ""):
		"sfx", "music", "dialogue":
			AudioBuses.apply(self)
		"fxaa", "msaa", "aniso", "atlas", "shadow_filter":
			var tree := Engine.get_main_loop() as SceneTree
			if tree != null:
				apply_render(tree.root)
		"spacewarp":
			SpaceWarp.apply(preset(), args + OS.get_cmdline_user_args())
		"veh_entry":
			VehicleDriver.entry_animated = v == 1
		"fp_body":
			VrBody.apply_hands_only_all(v == 0)
		"realism_fuel":
			RealismFuel.set_enabled(v == 1)
		"online_extras":
			OnlineExtras.set_enabled(v == 1)
		"world_menu":
			WorldMenuMode.set_enabled(v == 1)
		"fps_counter":
			PerfHud.set_counter(v == 1)
		"char_switch":
			CharSwitchMode.set_enabled(v == 1)
		"sr_level":
			GtaSelfRadio.apply_level_all()
		"refresh":
			RefreshRate.apply(args + OS.get_cmdline_user_args())
		"frame_lock":
			# the display rate follows the lock (RefreshRate.wanted); RefreshRate then syncs the lock's interval to it
			FrameLock.apply(args + OS.get_cmdline_user_args())
			RefreshRate.apply(args + OS.get_cmdline_user_args())
		"physical_reload":
			# (loaded, not named: keeps the weapon scripts out of the prefs' compile dependencies)
			load("res://scripts/combat/physical_reload.gd").set_enabled(v == 1)
		"hand_pickup":
			load("res://scripts/physics/hand_pickup.gd").set_enabled(v == 1)
	if hooks.has(pref):
		(hooks[pref] as Callable).call(v)

## The car radio's station list (the game fills MENU_OPTION_DISPLAY_RADIO_STATIONS in code
## from the stations it has): the radio manifest's non-hidden stations in wheel order.
## Stability round 15: the list kept after the first read (radio.json is 1.1 MB: the pause menu's Audio page parsed it
## at every fill, ~40 ms of its ~45 on the desktop). Only a list that was read is kept (the audio pack may mount later).
static var _radio_stations: Array = []

static func radio_stations() -> Array:
	if not _radio_stations.is_empty():
		return _radio_stations.duplicate()
	var out: Array = []
	var p := "res://gamedata/audio/radio.json"
	if not FileAccess.file_exists(p):
		return out
	var m: Variant = JSON.parse_string(FileAccess.get_file_as_string(p))
	if not (m is Dictionary):
		return out
	var st: Array = (m as Dictionary).get("stations", [])
	st = st.filter(func(s: Dictionary) -> bool: return str(s["key"]).begins_with("radio_") and not bool(s.get("hidden", false)))
	st.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a.get("wheel", 0)) < int(b.get("wheel", 0)))
	for s in st:
		out.append(s["key"])
	_radio_stations = out.duplicate()
	return out

## First Person Look-Around Sensitivity 0..14 -> smooth-turn speed factor (7 = as built, x1;
## x0.5 .. x1.5 over the slider).
static func turn_scale(v: int) -> float:
	return 0.5 + float(v) / float(SLIDER_STEPS_GAMEPAD_SENS)

static func radio_station_label(key: String) -> String:
	return key.to_upper()

## The favourite station (Audio > Radio Station) or "" for none.
func favourite_radio() -> String:
	return arg_value("--fav-radio=", "")

## Engine settings that can change at any time (render, startup): called from main.gd once
## the world exists and again when a live row changes.
func apply_render(vp: Viewport) -> void:
	if vp == null:
		return
	# every value checked (launch_guard.gd): a value out of its set is ignored, numbers clamped
	var all := args + OS.get_cmdline_user_args()
	var aa := LaunchGuard.choice(all, "--fxaa=", [0, 1], -1)
	if aa >= 0:
		vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA if aa == 1 else Viewport.SCREEN_SPACE_AA_DISABLED
	var ms := LaunchGuard.choice(all, "--msaa=", [0, 2, 4, 8], -1)
	if ms >= 0:
		var want_ms: int = {0: Viewport.MSAA_DISABLED, 2: Viewport.MSAA_2X, 4: Viewport.MSAA_4X, 8: Viewport.MSAA_8X}[ms]
		if vp.msaa_3d != want_ms:
			vp.msaa_3d = want_ms
	# perf round 72 on High (2): Anisotropic Filtering (the row's `--aniso=`, else the preset's Quality.ANISO)
	var an := Quality.aniso(preset(), all)
	if int(vp.anisotropic_filtering_level) != an:
		vp.anisotropic_filtering_level = an as Viewport.AnisotropicFiltering
	var at := LaunchGuard.choice(all, "--shadow-atlas=", [512, 1024, 2048, 4096], 0)
	if at > 0:
		RenderingServer.directional_shadow_atlas_set_size(at, true)
		Engine.set_meta(&"qc_shadow_atlas", at)   # (the sun's constant bias follows it: quest_environment far_bias_for_atlas)
	var sf := LaunchGuard.choice(all, "--shadow-filter=", [0, 1, 2, 3], -1)
	if sf >= 0:
		RenderingServer.directional_soft_shadow_filter_set_quality(
			[RenderingServer.SHADOW_QUALITY_HARD, RenderingServer.SHADOW_QUALITY_SOFT_VERY_LOW,
			RenderingServer.SHADOW_QUALITY_SOFT_LOW, RenderingServer.SHADOW_QUALITY_SOFT_MEDIUM][sf])
		Engine.set_meta(&"qc_shadow_filter", sf)   # (the sun's constant bias follows it: quest_environment far_bias_filter_scale)
	var rs := LaunchGuard.num(all, "--render-scale=", 0.0, 0.5, 2.5)
	var xr := XRServer.primary_interface
	# (set only when it changes: a new multiplier makes OpenXR rebuild its swapchains)
	if rs > 0.0 and xr and "render_target_size_multiplier" in xr 			and not is_equal_approx(float(xr.render_target_size_multiplier), rs):
		xr.render_target_size_multiplier = rs
	AudioBuses.apply(self)
