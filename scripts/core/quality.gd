class_name Quality
extends RefCounted
## The graphics presets, cheapest first (scripts/main.gd `--quality=`), named as the pause menu's levels
## (Settings > Graphics > Graphics Preset: Very Low / Low / Normal / High / Very High / Ultra). Before 10-28 they
## were "lowest" / "lower" / "fast" / "low" / "medium" / "high" (OLD_NAMES; the migration: preset_from()).
## "very_low" and "low" are below the game's Normal (a VR / Quest-forced addition: the Quest 3 has to hold
## 72 fps, FORMATS "VR differences (allowed)"); they cut further than "normal":
##   low:      XR render target x0.6, foveation 2, no sun shadows, open radii x0.25 (level 1 x0.3), HD
##             drawable-LOD distances x0.3, far rings 4 km, world texture pages from 256 px one level down,
##             per-vertex lighting on the cut-outs too, no grass / plant layers, no ambient particles,
##             peds and traffic x0.7, vehicle reflections refreshed at a quarter of the rate
##   very_low: render target x0.5, foveation 3, open radii x0.2 (level 1 x0.25), HD x0.25, far 3 km, pages
##             from 128 px, peds and traffic x0.5, no vehicle reflection probe
## Both run with Application SpaceWarp on (as high).
## Tables keyed by preset that predate these (grass, plants, lights) read them as "normal" (base()).
##
## Every per-preset value the pause menu's Graphics rows show comes from the tables here (QuestPrefs.knob_value
## reads them with no arguments for a level's own values), so the Graphics Preset row and the rows cannot drift.

const ORDER := ["very_low", "low", "normal", "high", "very_high", "ultra"]
## below the game's own lowest menu level (Normal)
const BELOW_NORMAL := ["very_low", "low"]

## The names before 10-28 -> the names now. "low" and "high" are in both schemes with different meanings, so a
## `--quality=` is read as an old name unless its argument list carries PRESET_NAMES_ARG (every writer since
## 10-28: the pause menu, the repo's tools); "very_low" / "normal" / "very_high" / "ultra" are new names either way.
const OLD_NAMES := {"lowest": "very_low", "lower": "low", "fast": "normal", "low": "high", "medium": "very_high", "high": "ultra"}
const PRESET_NAMES_ARG := "--preset-names=2"

## The default preset: Normal on the headset (user OK 12-23 for release 0.1: ~45 fps driving on Quest 3 against ~32 on
## High, the default since 10-28), Ultra on the desktop.
static func default_preset() -> String:
	return "normal" if OS.has_feature("android") else "ultra"

## The preset one argument list asks for (new name), "" when it has none or an unknown one. An old-scheme
## name (no PRESET_NAMES_ARG in the same list) is mapped through OLD_NAMES, with a one-line note.
static func preset_from(args: PackedStringArray) -> String:
	var raw := ""
	for a in args:
		if a.begins_with("--quality="):
			raw = a.trim_prefix("--quality=").to_lower()
			break
	if raw.is_empty():
		return ""
	if PRESET_NAMES_ARG in args or (raw in ORDER and not OLD_NAMES.has(raw)):
		return raw if raw in ORDER else ""
	if OLD_NAMES.has(raw):
		print("[quality] --quality=%s without %s: an old preset name, read as \"%s\"" % [raw, PRESET_NAMES_ARG, OLD_NAMES[raw]])
		return str(OLD_NAMES[raw])
	return ""

## The arguments with their `--quality=` in the new names and the marker added (old-scheme lists migrated; a list
## with no `--quality=` is returned as it is). Each source (command line, each arguments file) separately.
static func migrate_args(args: PackedStringArray) -> PackedStringArray:
	var q := preset_from(args)
	if q.is_empty():
		return args
	var out := PackedStringArray()
	for a in args:
		if a.begins_with("--quality="):
			a = "--quality=" + q
		if a != PRESET_NAMES_ARG:
			out.append(a)
	out.append(PRESET_NAMES_ARG)
	return out

static var _cmdline: PackedStringArray
static var _cmdline_read := false

## OS.get_cmdline_user_args() migrated (migrate_args).
static func cmdline_args() -> PackedStringArray:
	if not _cmdline_read:
		_cmdline_read = true
		_cmdline = migrate_args(OS.get_cmdline_user_args())
	return _cmdline

## The launch's preset: the command line's, else the arguments files' (LaunchGuard.file_args, already
## migrated per file), else the default.
static func launch_preset() -> String:
	var q := preset_from(cmdline_args())
	if q.is_empty():
		q = preset_from(LaunchGuard.file_args())
	return q if not q.is_empty() else default_preset()

## XR render target multiplier per preset (pause menu Frame Scaling Mode: `--render-scale=`)
## High 0.8 -> 0.75 with the shadow atlas 1024 and SHADOW_FILTER below: cut A of perf round 72 on High (4), user OK 2026-10-29
## (FORMATS "Perf round 72 on High (4)": about -2 to -4.5 ms GPU on the headset, slightly softer picture and shadows)
const RENDER_SCALE := {"very_low": 0.5, "low": 0.6, "normal": 0.7, "high": 0.75, "very_high": 0.9, "ultra": 1.0}
## Streaming per preset (quest_world.gd QUALITY_STREAM: what each key does there); no entry ("ultra") = the
## data's own distances and textures
const STREAM := {
	# the pause menu's Very Low / Low presets
	"very_low": {"open": 0.2, "open1": 0.25, "hd": 0.25, "pos": true, "far": 3000.0, "tex": 128, "vlit": ["opaque", "blend", "terrain", "cutout"]},
	"low": {"open": 0.25, "open1": 0.3, "hd": 0.3, "pos": true, "far": 4000.0, "tex": 256, "vlit": ["opaque", "blend", "terrain", "cutout"]},
	## Normal: "hdk" 0.75 = the earlier close-detail hand-over (`--hd-scale=0.75`), user OK 2026-11-05 (GPU round 2:
	## -3.6 ms GPU at Grove on Normal); `--hd-scale=1` restores the old hand-over
	"normal": {"open": 0.3, "open1": 0.35, "hd": 0.4, "hdk": 0.75, "pos": true, "far": 6000.0, "tex": 512, "vlit": ["opaque", "blend", "terrain"]},
	"high": {"open": 0.45, "open1": 0.45, "hd": 0.5, "pos": true, "far": 8000.0, "tex": 1024, "vlit": ["opaque", "blend", "terrain"]},
	"very_high": {"open": 0.9, "open1": 0.9, "hd": 1.0, "pos": false, "far": 12000.0, "tex": 0},
}
## the sun's shadow atlas per preset with sun shadows (main.gd _apply_quality; the levels up to Normal have none,
## sun_shadows(); "ultra" the project's)
## High back to 2048 (10-30): at 1024 the 10-29 headset session showed shadow acne again (cut A's atlas half).
const SHADOW_ATLAS := {"high": 2048, "very_high": 2048, "ultra": 2048}
## the sun's soft shadow filter per preset (RenderingServer.ShadowQuality: 0 hard, 1 very low, 2 low, 3 medium; the
## pause menu's Shadow Softness `--shadow-filter=` wins); no entry = QuestEnvironment.SHADOW_FILTER_QUALITY (2).
## High 1: cut A, user OK 2026-10-29.
const SHADOW_FILTER := {"high": 1}
## Anisotropic filtering per preset (Settings > Graphics > Anisotropic Filtering: 0 Off, 1 x2, 2 x4, 3 x8, 4 x16;
## `--aniso=0..4`, the viewport's anisotropic_filtering_level; perf round 72 on High (2)). The game's own presets
## (x64a.rpf data/presets.meta, CSettingsManager::Presets) turn it off at every tier (AnisotropicFiltering 0, 1 on
## medium: one sample), so the headset presets do too; Ultra (the desktop, the critics' side) keeps x16, the setting
## the reference captures were taken with (FORMATS "Anisotropy 16x").
const ANISO := {"very_low": 0, "low": 0, "normal": 0, "high": 0, "very_high": 0, "ultra": 4}

static func aniso(q: String, args: PackedStringArray) -> int:
	return LaunchGuard.choice(args, "--aniso=", [0, 1, 2, 3, 4], int(ANISO.get(q, 4)))

## Vehicle reflection level per preset (VehicleReflections.level: 0 no probe, 1 a quarter of the rate, 2 full)
const REFLECTIONS := {"very_low": 0, "low": 1}
## Peds and traffic density per preset when no `--pop-density=` is given (population.gd)
const POP_DENSITY := {"very_low": 0.5, "low": 0.7}
## Application SpaceWarp per preset (space_warp.gd); perf round 3: Normal off (72 rendered)
## User 10-31: always off on every preset (black sprites in the left lens); space_warp.gd ignores the menu row too.
const SPACEWARP := {"very_low": false, "low": false, "normal": false, "high": false, "very_high": false, "ultra": false}
## foveation level per preset, -1 = the project's (off) (pause menu: `--foveation=0..3`, fixed). Perf round 3:
## normal at most 3, dynamic (FOVEATION_DYNAMIC: the runtime raises it only while the GPU is short of time;
## VR-forced, FORMATS "VR differences (allowed)")
const FOVEATION := {"very_low": 3, "low": 2, "normal": 3, "high": 3}   # high: user OK 10-25
const FOVEATION_DYNAMIC := {"normal": true, "high": true}

static func render_scale(q: String, args: PackedStringArray) -> float:
	return LaunchGuard.num(args, "--render-scale=", float(RENDER_SCALE.get(q, 1.0)), 0.5, 2.5)

static func foveation(q: String, args: PackedStringArray) -> int:
	return LaunchGuard.choice(args, "--foveation=", [0, 1, 2, 3], int(FOVEATION.get(q, -1)))

## OpenXR performance level hint (OpenXRInterface.PerfSettingsLevel: 0 power savings, 1 sustained low,
## 2 sustained high, 3 boost) per preset; -1 = the runtime's default. `--perf-level=0..3`.
const PERF_LEVEL := {"very_low": 2, "low": 2, "normal": 2, "high": 2}
static var perf_level_set := -1

static func perf_level(q: String, args: PackedStringArray) -> int:
	perf_level_set = LaunchGuard.choice(args, "--perf-level=", [0, 1, 2, 3], int(PERF_LEVEL.get(q, -1)))
	return perf_level_set

## main-thread round 3 (11-10): the CPU and the GPU level apart (`--cpu-level=0..3`, `--gpu-level=0..3`); `lvl` when unset
static var cpu_level_set := -1
static var gpu_level_set := -1

static func cpu_level(args: PackedStringArray, lvl: int) -> int:
	cpu_level_set = LaunchGuard.choice(args, "--cpu-level=", [0, 1, 2, 3], lvl)
	return cpu_level_set

static func gpu_level(args: PackedStringArray, lvl: int) -> int:
	gpu_level_set = LaunchGuard.choice(args, "--gpu-level=", [0, 1, 2, 3], lvl)
	return gpu_level_set

## GPU round (11-04, FORMATS "GPU round (11-04)"): Godot's Mobile renderer binds the runtime's foveation map (the
## fragment density map of XR_FB_foveation_vulkan) only when the XR viewport's vrs_mode is VRS_XR
## (render_forward_mobile.cpp: `render_buffers->get_vrs_mode() == VIEWPORT_VRS_XR`). The project never set it, so the
## foveation levels above (user OK 10-25) reached the runtime but no pass used them: every bin of every headset trace
## ran at "Fov 1/1", and level 0 measured the same as level 3. `--vrs-xr` binds the map (a proposal: it changes the
## periphery, so it is off until the lead / user approve it); `--vrs-xr=0` / no argument: as before.
const VRS_XR := {}

static func vrs_xr(q: String, args: PackedStringArray) -> bool:
	var r := ""
	for a in args:
		if a == "--vrs-xr":
			r = "1"
		elif a.begins_with("--vrs-xr="):
			r = a.trim_prefix("--vrs-xr=")
	if r.is_empty():
		return bool(VRS_XR.get(q, false))
	return r != "0"

static func apply_vrs(vp: Viewport, q: String, args: PackedStringArray) -> void:
	if vp == null or not vp.use_xr:
		return
	var on := vrs_xr(q, args) and foveation(q, args) > 0
	vp.vrs_mode = Viewport.VRS_XR if on else Viewport.VRS_DISABLED
	print("[quality] %s: XR foveation map %s" % [q, "bound (vrs_mode XR)" if on else "not bound (vrs_mode off)"])

## GPU round (11-04), a measurement only (never on by default; it changes the picture): `--gpu-exp=static-pos` drops
## every vertex collapse (`VERTEX = vec3(0.0);`: hidden LOD members, knocked props, faded-out family models,
## night-only / timed geometry) from the map shaders before any material compiles, so their positions no longer
## read the CUSTOM1 / CUSTOM2 attributes. The headset's binning passes then fetch the position stream only: the
## bound on what a position-only binning would save (FORMATS "GPU round (11-04)").
const GPU_EXP_SHADERS := ["quest_opaque", "quest_cutout", "quest_terrain", "quest_blend"]

static func apply_gpu_experiment(args: PackedStringArray) -> void:
	var e := LaunchGuard.raw(args, "--gpu-exp=")
	if e != "static-pos":
		return
	var n := 0
	for s in GPU_EXP_SHADERS:
		var sh := load("res://scripts/world/shaders/%s.gdshader" % s) as Shader
		if sh == null:
			continue
		var c := sh.code
		n += c.count("VERTEX = vec3(0.0);")
		sh.code = c.replace("VERTEX = vec3(0.0);", "VERTEX = VERTEX;")
	print("[quality] gpu experiment static-pos: %d vertex collapses dropped (measurement only)" % n)

static func foveation_dynamic(q: String, args: PackedStringArray) -> bool:
	return bool(FOVEATION_DYNAMIC.get(q, false)) and LaunchGuard.raw(args, "--foveation=").is_empty()

## Perf round 7: the 3D upscaler of the eye buffers (`--upscaler=off|bilinear|fsr`, `--upscale-scale=0.5..1`):
## the eyes are shaded at render target x upscale-scale and brought up to the render target by Godot's bilinear
## blit or FSR 1.0 (EASU + RCAS) before the compositor. Off (native) on every preset: on the desktop proxy neither
## beat the plain lower render scale (`--render-scale=`, which the compositor resamples for free) per ms
## (FORMATS "Perf round 7"). SGSR (scripts/core/shaders/sgsr1.gdshader) was measured on the proxy only: Godot
## has no hook for an upscaler of its own between the 3D pass and the XR swapchain.
const UPSCALER := {}
const UPSCALE_SCALE := 0.85

static func apply_upscaler(vp: Viewport, q: String, args: PackedStringArray) -> void:
	var mode := LaunchGuard.raw(args, "--upscaler=")
	if mode.is_empty():
		mode = str(UPSCALER.get(q, "off"))
	var s := LaunchGuard.num(args, "--upscale-scale=", UPSCALE_SCALE, 0.5, 1.0)
	match mode:
		"bilinear":
			vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
			vp.scaling_3d_scale = s
		"fsr":
			vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR
			vp.scaling_3d_scale = s
			vp.fsr_sharpness = 0.2
		_:
			return
	print("[quality] %s: upscaler %s from x%.2f of the render target" % [q, mode, s])

## for the perf log: "off" or "<mode>:<internal scale>"
static func upscaler_label(vp: Viewport) -> String:
	if vp.scaling_3d_mode == Viewport.SCALING_3D_MODE_BILINEAR and is_equal_approx(vp.scaling_3d_scale, 1.0):
		return "off"
	var names := ["bilinear", "fsr", "fsr2", "metalfx_s", "metalfx_t"]
	return "%s:%.2f" % [names[clampi(int(vp.scaling_3d_mode), 0, names.size() - 1)], vp.scaling_3d_scale]

static func current() -> String:
	return str(Engine.get_meta("quality", "ultra"))

## The preset that tables written before the lower levels use for it.
static func base(q: String = "") -> String:
	if q.is_empty():
		q = current()
	return "normal" if q in BELOW_NORMAL else q

## Normal or one of the levels below it
static func normal_or_lower(q: String = "") -> bool:
	return base(q) == "normal"

static func below_normal(q: String = "") -> bool:
	return (current() if q.is_empty() else q) in BELOW_NORMAL

## The sun casts shadows (High and up; main.gd, quest_environment.gd)
static func sun_shadows(q: String) -> bool:
	return not normal_or_lower(q)
