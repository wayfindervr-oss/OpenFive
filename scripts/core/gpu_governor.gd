## (no class_name: preloaded by its users, so worktree runs need no global class cache rebuild)
extends Node
## GPU governor (11-10, the user's "steady 45 @ 90" goal): a closed loop that keeps the eye frame's GPU time inside the
## Frame Pacing frame. Every frame it reads the XR viewport's measured GPU time and steps the render resolution so the
## GPU stays under a target (0.90 of the locked frame: 20.0 ms at 45 @ 90, 25.0 ms at 36 @ 72), the way the Red Dead
## Redemption VR port holds 45 of 90 with dynamic resolution. FORMATS "GPU governor (11-10)"; a VR / hardware-forced
## difference ("VR differences (allowed)" > "GPU governor").
##
## Lever 1, resolution, with no swapchain reallocation: the frame is drawn into the top-left part of the eye buffer
## (OpenXR's render region: OpenXRAPIExtension.set_render_region; the Mobile renderer draws with that render area) and
## that part is submitted as the projection layer's imageRect; the compositor stretches it over the same field of
## view. The scale is relative to the player's own render scale (the ceiling, 1.0 here) down to an absolute floor
## (FLOOR_ABS 0.65 of the headset's recommended size). Needs engine patch 0014 (qc15+): the stock engine draws one
## frame per step at the new size with the old imageRect and tonemaps the whole buffer; without the patch's marker the
## resolution lever stays off.
## Lever 2, only while the resolution is at its floor and the GPU is still over the target: the sun's far shadow split
## ends nearer (SHADOW_STEPS of the range between the near split's end and the preset's far end; the near split, the
## bias and the splits' mode are untouched, so no pipeline changes). Given back first, before the resolution rises.
##
## Fast down, slow up: over the target the scale drops within two or three frames by the area the model says is needed (at most
## DOWN_MAX_AREA a step), then waits for the change to show in the measurement; it rises UP_STEP at a time only after
## the GPU stayed UP_MARGIN_MS under the target for a whole UP_WINDOW.
##
## Default: OFF (DEFAULT_WITH_LOCK false), on with `--gpu-governor` (args file too; with Frame Pacing the target is 0.90
## of the locked frame, without it 0.90 of the display frame). Headset 11-10: on the Quest 3 both levers at their floor
## take 0.3-0.6 ms off a 19-22 ms GPU frame (the frame is vertex-bound) and move no frame onto the 45 cadence, for a
## softer picture, so it does not ride with Frame Pacing until a lever with real reach exists (FORMATS). With
## DEFAULT_WITH_LOCK true it is on whenever Frame Pacing is. Always off: `--no-gpu-governor`, QC_OLD_GPU_GOVERNOR=1. `--gpu-governor-target=<ms>`, `--gpu-governor-floor=<abs scale>`. Without XR (the desktop) it drives patch
## 0014's rendering/qc_debug_render_region_scale stand-in. Logs `[gpu_gov]` every 5 s; the perf log's gov_* columns.

##
## GPU and jet round (11-12; FORMATS "GPU and jet (11-12)"), all of it inside the governor (still off by default):
## the target is 0.81 of the locked frame (18.0 ms: TARGET_SHARE_V2); the mono lever is taken on the GPU time's trend,
## before the first frame over the target (Loop.PREDICT_*), and after 3 frames instead of 10 while the player moves
## fast (armed); `--gpu-governor-flight` holds every lever to the flight state (in_flight); lever 3, the streamer's
## detail radii, when `--gpu-governor-levers=` names it. QC_OLD_GPU_GOV_V2=1: the loop of 11-10.

## whether Frame Pacing alone turns the governor on (the lead's switch: see the header)
const DEFAULT_WITH_LOCK := false
const ARG_OFF := "--no-gpu-governor"
const ARG_ON := "--gpu-governor"
## GPU and jet round (11-12; FORMATS "GPU and jet (11-12)"): the governor with its levers held to flight.
## `--gpu-governor-flight` starts the loop as `--gpu-governor` does, but its levers act only while the player is in the
## flight state (in_flight: at least FLIGHT_SPEED, over any road car, or at least FLIGHT_CLEAR_M clear of everything
## drawn around and of the sea); on the ground, on foot and in a car at any road speed everything is at the player's
## own settings, and what was taken in the air goes back a step at a time after landing. DEFAULT_FLIGHT_WITH_LOCK:
## Frame Pacing alone starts it in this mode (false: the mono far field's picture has not been looked at in the headset
## by the user).
const ARG_FLIGHT := "--gpu-governor-flight"
const DEFAULT_FLIGHT_WITH_LOCK := false
## `--gpu-governor-levers=mono,res,shadow`: the levers the loop may use (measurement runs; default: all three)
const ARG_LEVERS := "--gpu-governor-levers="
## QC_OLD_GPU_GOV_V2=1: the loop of 11-10 (no trend, no flight state, the mono lever after 10 frames over).
const ENV_OLD_V2 := "QC_OLD_GPU_GOV_V2"
## engine patch 0029's marker: the engine reads the mono split every frame (every 30 frames without it)
const MONO_READ_MARK := "rendering/qc_mono_far_read_patch"
const FLIGHT_SPEED := 55.0
const FLIGHT_SPEED_OUT := 50.0
const FLIGHT_CLEAR_M := 60.0
const FLIGHT_CLEAR_OUT_M := 45.0
## the squares looked at for the clearance: those within this of the camera (m, to the sides)
const FLIGHT_CLEAR_RADIUS := 96.0
## at this speed and above (a car on an open road) the loop is armed: the mono lever after MONO_DOWN_FRAMES_ARMED frames
const ARM_SPEED := 18.0
## frames between two reads of the player's speed and clearance
const STATE_EVERY := 6
const ARG_TARGET := "--gpu-governor-target="
const ARG_FLOOR := "--gpu-governor-floor="
const ENV_OLD := "QC_OLD_GPU_GOVERNOR"
const PATCH_MARK := "xr/openxr/qc_render_region_patch"
const DESKTOP_REGION := "rendering/qc_debug_render_region_scale"
const NODE_NAME := "GpuGovernor"
const META := &"qc_gpu_governor"

## --- the mono far field (GPU round 2, 11-10; engine patches 0010 + 0015, qc17+; FORMATS "GPU round 2 (11-10)") ---
## Instances wholly past a split distance are drawn once (not once per eye) and reprojected into both eyes through
## their depth. `--mono-far=<m>` sets the split at rest (0 = off), with or without the governor; under Frame Pacing with
## no argument it is MONO_WITH_LOCK_M. The governor (when it runs) moves the split nearer under load, through
## MONO_STEPS, before it touches the resolution. Never: QC_OLD_MONO_FAR=1 (critic runs), `--mono-far=0` plus
## `--no-gpu-governor-mono`, an engine without the marker, Application SpaceWarp (its motion-vector pass draws per eye).
const ARG_MONO := "--mono-far="
const ARG_NO_GOV_MONO := "--no-gpu-governor-mono"
const ENV_OLD_MONO := "QC_OLD_MONO_FAR"
const MONO_MARK := "rendering/qc_mono_far_patch"
const MONO_SETTING := "rendering/qc_mono_far_split"
## the split at rest under Frame Pacing when no `--mono-far=` is given (m; 0 = off). User 11-13: "Yes, everywhere"
## (on by default, not 1:1: past 100 m both eyes see one image; FORMATS "Optional modes (not 1:1)" > "Mono far
## field"). Headset sR / sY: jet_low_out App GPU 19.9 -> 16.4-16.7 ms, 40.8 -> 43.5-43.8 fps; freeway -2.5 / -3.0 ms
## p50 / p90 (sD). Critic runs: QC_OLD_MONO_FAR=1; `--mono-far=0`: off.
const MONO_WITH_LOCK_M := 100.0
## the splits the governor steps through under load, after the rest split (only those nearer than it)
const MONO_STEPS := [100.0, 50.0, 30.0]

## Measurement aid (`--mono-far-flip=<s>`, no governor): the rest split on / off every <s> seconds with a `[mono_far] flip`
## line, for screenshot pairs at one pose in one run.
const ARG_MONO_FLIP := "--mono-far-flip="
static var _flip_timer: Timer = null
static var _flip_on := true
static var _flip_split := 0.0

static func _setup_flip(args: PackedStringArray, lock_fps: int) -> void:
	var s := LaunchGuard.num(args, ARG_MONO_FLIP, 0.0, 0.0, 600.0)
	var tree := Engine.get_main_loop() as SceneTree
	if s <= 0.0 or tree == null or not mono_available() or (_flip_timer != null and is_instance_valid(_flip_timer)):
		return
	_flip_split = mono_rest_for(args, lock_fps)
	if _flip_split <= 0.0:
		_flip_split = 50.0
	_flip_timer = Timer.new()
	_flip_timer.wait_time = s
	_flip_timer.autostart = true
	_flip_timer.timeout.connect(_flip)
	tree.root.add_child.call_deferred(_flip_timer)

static func _flip() -> void:
	_flip_on = not _flip_on
	set_mono_split(_flip_split if _flip_on else 0.0)
	print("[mono_far] flip: %s" % (("split %.0f m" % _flip_split) if _flip_on else "off"))

## The vendors plugin's dynamic resolution (XR_META_recommended_layer_resolution, on unless the project setting
## xr/openxr/extensions/meta/dynamic_resolution is false: project.godot / override.cfg) sets the XR render region itself
## before every frame, so a region the governor sets never reaches a frame (GPU round 2, 11-10: the headset draws
## 840 x 880 an eye, the runtime's floor, under Frame Pacing). While it runs the governor leaves the resolution alone.
## Perf integration (11-10): `--meta-dynres=0` (qc_env.gd; engine patch 0021, the setting RUNTIME_DR_TAKEN false) makes
## the engine drop the plugin's region, so the governor owns the render region then as with the plugin's setting false.
const RUNTIME_DR := "xr/openxr/extensions/meta/dynamic_resolution"
const RUNTIME_DR_TAKEN := "xr/openxr/qc_wrapper_render_region"
static func runtime_dr() -> bool:
	var xr := XRServer.find_interface("OpenXR")
	return xr != null and xr.is_initialized() and bool(ProjectSettings.get_setting(RUNTIME_DR, true)) \
		and bool(ProjectSettings.get_setting(RUNTIME_DR_TAKEN, true))

static func mono_available() -> bool:
	return ProjectSettings.has_setting(MONO_MARK) and OS.get_environment(ENV_OLD_MONO) != "1" \
			and (not SpaceWarp.active or OS.get_environment("QC_SW_MONO") == "1")

## The split at rest these arguments ask for (m; 0 = off), whatever the engine.
static func mono_rest_for(args: PackedStringArray, lock_fps: int) -> float:
	if OS.get_environment(ENV_OLD_MONO) == "1":
		return 0.0
	if not LaunchGuard.raw(args, ARG_MONO).is_empty():
		return LaunchGuard.num(args, ARG_MONO, 0.0, 0.0, 1000.0)
	return MONO_WITH_LOCK_M if lock_fps > 0 else 0.0

## The governor's mono levels for a rest split: [rest, then every MONO_STEPS entry nearer than it].
static func mono_steps_for(rest: float) -> Array[float]:
	var out: Array[float] = [rest]
	for s: float in MONO_STEPS:
		if rest <= 0.0 or s < rest - 0.5:
			out.append(s)
	return out

## Hands the engine the split (m; 0 = off, -1 = the engine's own QC_MONO_FAR environment switch, as before 0015).
static func set_mono_split(m: float) -> void:
	if ProjectSettings.has_setting(MONO_MARK):
		ProjectSettings.set_setting(MONO_SETTING, m)

## the GPU's share of the locked frame the loop aims at (20.0 of 22.2 ms). Headset 11-10: the Legion pose holds 97-98 %
## of its frames on the 45 cadence at 19.0-20.1 ms and the levers buy under 1 ms, so a lower target (0.81, 18 ms, the
## first build) only parked the picture at the floor for nothing. (The margin left is the compositor's own passes and
## the render thread's submit)
const TARGET_SHARE := 0.90
## GPU and jet round (11-12): 18.0 of 22.2 ms. The headset's seconds by the runtime's App GPU time (three jet flights
## and six freeway drives of 11-11 / 11-12, tools/perf_gpu1112/gpu_share.py): in the jet 7-15 % of the seconds are
## under 44 fps up to 17 ms of App time, 29-39 % at 17-19, 60 % at 19-21, all of them from 22; on the freeway 32-38 %
## at 15-18, 53 % at 18-20, 75 % at 20-21, 95 % from 21. The time read here is App + ~1.2 ms, so 20.0 holds the frame
## where a third to a half of the seconds already miss; 18.0 is the last step before the jet's rate rises. It can be
## reached now that a lever has reach (the mono far field: -2.5 ms on the freeway, 11-11). QC_OLD_GPU_GOV_V2=1: 0.90.
const TARGET_SHARE_V2 := 0.81
## the lowest render scale, as a share of the headset's recommended eye-buffer size
const FLOOR_ABS := 0.65
## the eye-buffer region's sides are multiples of this (px)
const REGION_QUANT := 8

## The loop itself: no engine calls, so the tests drive it with a modelled GPU (scripts/core/tests/test_gpu_governor.gd).
class Loop:
	## the share of the GPU time taken to scale with the pixel count (the model behind a down step's size; the rest is
	## the tiled GPU's binning and vertex work, FORMATS "GPU round" 11-04). A wrong share only changes how many steps a
	## correction takes.
	const PIXEL_SHARE := 0.5
	## a down step keeps at least this share of the area (about -8 % of each side)
	const DOWN_MAX_AREA := 0.85
	## ... and takes at least this much (a step is never too small to see in the measurement)
	const DOWN_MIN_AREA := 0.97
	## frames after a change before the next decision (the GPU timestamps come back 2-3 frames late)
	const HOLD_FRAMES := 4
	const UP_STEP := 0.02
	const UP_MARGIN_MS := 1.5
	## frames (about one second at 45 fps) the GPU must stay under target - UP_MARGIN_MS before a step up
	const UP_WINDOW := 45
	## the far shadow range kept at each level of lever 2 (level 0 = the preset's)
	const SHADOW_STEPS := [1.0, 0.7, 0.45, 0.25]
	## frames over the target at the resolution floor before a shadow level is taken
	const SHADOW_DOWN_FRAMES := 30
	const SHADOW_UP_MARGIN_MS := 2.5
	const SHADOW_UP_WINDOW := 90

	## Lever 0 (GPU round 2, 11-10), taken first and given back last: the mono far field's split comes nearer (engine
	## patches 0010 + 0015; mono_steps, metres, [0] = the split at rest, 0.0 = off). It is the lever with reach on a
	## vertex-bound GPU (FORMATS "GPU round 2 (11-10)") and costs the picture least, so it goes before the resolution.
	## frames over the target in a row before a mono step
	const MONO_DOWN_FRAMES := 10
	## frames after a mono step before the next decision (the engine reads the split every 30 frames)
	const MONO_HOLD_FRAMES := 40
	const MONO_UP_MARGIN_MS := 3.0
	const MONO_UP_WINDOW := 135
	## a split given back and retaken within this many frames doubles the next wait (to MONO_UP_WINDOW_MAX): no hunting
	## where one step's gain is larger than the margin
	const MONO_RETAKE_FRAMES := 450
	const MONO_UP_WINDOW_MAX := 2700

	## --- GPU and jet round (11-12): the loop acts before the frame is missed and knows the player's state ---
	## The trend: a least-squares line through the last PREDICT_WINDOW down signals (the three-frame medians, so one
	## slow frame is not a trend; a second at 45 fps). While it rises by PREDICT_MIN_RISE_MS or more over the window,
	## the signal is within PREDICT_BAND_MS under the target and the line crosses the target within PREDICT_LEAD
	## frames, the frame counts as over for lever 0 (the mono split: the lever that costs the picture least and takes
	## longest to show), so the step is in before the first missed frame instead of a second after it. Headset 11-11 /
	## 11-12: the 45 cadence breaks at 19.5-20 ms of App GPU time (about 20.7-21.2 here); the jet's GPU time climbs
	## 1.5-2 ms a second coming down over the city (0.035-0.045 ms a frame: a rise of 1.6-2 ms over the window); each
	## onset under the 11-10 loop cost 10 + up to 30 frames over the target, and a second with two missed frames is a
	## second under 44 fps. (Frame-to-frame noise of 1 ms moves the fitted rise by ~0.5 ms: the 1.0 ms floor.)
	const PREDICT_WINDOW := 45
	const PREDICT_LEAD := 45
	const PREDICT_MIN_RISE_MS := 1.0
	const PREDICT_BAND_MS := 3.0
	## frames over the target (or predicted over) before a mono step while armed
	const MONO_DOWN_FRAMES_ARMED := 3
	var use_predict := true
	## the player moves fast (a car on the open road, an aircraft): lever 0 after MONO_DOWN_FRAMES_ARMED frames
	var armed := false
	## false: the levers may not act now (the flight-only governor on the ground): nothing is taken and what is held
	## goes back a step at a time (the shadows, the resolution, then the mono split)
	var allowed := true
	## frames after a mono step before the next decision (MONO_HOLD_FRAMES; 8 on an engine that reads the split every
	## frame: patch 0029)
	var mono_hold_frames := MONO_HOLD_FRAMES
	## (stats) mono steps taken on the trend alone, before a frame was over the target
	var predicted := 0
	var _hist := PackedFloat32Array()
	var _soon := false
	## Lever 3 (`--gpu-governor-levers=...,detail`; off unless named: visible): the streamer's level-1 and level-2 open
	## radii x DETAIL_STEPS (Streamer.set_gov_radii: the speed round's radii rule with the factor from here), so the
	## cells' LOD models hand over to their SLOD1 nearer. From a jet 180 m over the city the LOD models are 125-212 k
	## of the ~800 k triangles in view and SLOD1 in their place 20-40 k more than it has (tools/perf_gpu1112/census.py
	## --k2 0.5: 50-100 k fewer in view; INFERRED 1.2-2.5 ms at the headset's ~25 ms per million in view), and the
	## low pass's 780 LOD cell loads a minute go with them. Taken after the mono split is at its nearest, before the
	## resolution; given back before the mono split, a step every DETAIL_UP_WINDOW frames under the margin (each step
	## back is a burst of loads).
	const DETAIL_STEPS := [1.0, 0.8, 0.65, 0.5]
	const DETAIL_DOWN_FRAMES := 20
	## frames after a detail step before the next decision (the streamer takes it at its next update, up to 0.2 s, and
	## the GPU time follows as the units change)
	const DETAIL_HOLD_FRAMES := 45
	const DETAIL_UP_MARGIN_MS := 3.0
	const DETAIL_UP_WINDOW := 270
	var use_detail := false
	var detail_level := 0
	var _over_detail := 0
	var _under_detail := 0

	var target_ms := 20.0
	## the lowest scale relative to the player's render scale
	var floor_rel := 0.78
	var use_resolution := true
	var use_shadows := true
	var use_mono := false
	var mono_steps: Array[float] = [0.0]
	var mono_level := 0
	var _over_run := 0
	var _under_mono := 0
	var _mono_up_window := MONO_UP_WINDOW
	var _since_mono_up := 1 << 30
	## the render scale relative to the player's (1.0 = theirs)
	var scale := 1.0
	var shadow_level := 0
	var last_ms := 0.0
	var _prev_ms := -1.0
	var _prev2_ms := -1.0
	var _hold := 0
	var _under := 0
	var _under_sh := 0
	var _over_floor := 0
	## statistics since the last take_stats()
	var steps_down := 0
	var steps_up := 0
	var scale_min := 1.0
	var scale_sum := 0.0
	var ms_sum := 0.0
	var ms_max := 0.0
	var over := 0
	var n := 0

	## One measured frame. Returns true when the scale or the shadow level changed.
	func step(gpu_ms: float) -> bool:
		if gpu_ms <= 0.0 or gpu_ms > 200.0:
			return false   # no measurement (the first frames, a loading stall)
		last_ms = gpu_ms
		n += 1
		ms_sum += gpu_ms
		ms_max = maxf(ms_max, gpu_ms)
		scale_sum += scale
		if gpu_ms > target_ms:
			over += 1
		# the down signal: the median of the last three frames (one slow frame alone, e.g. a compositor preemption, moves
		# nothing; a GPU time that alternates between two values still counts)
		var fast := gpu_ms
		if _prev_ms > 0.0 and _prev2_ms > 0.0:
			fast = maxf(minf(gpu_ms, _prev_ms), minf(maxf(gpu_ms, _prev_ms), _prev2_ms))
		elif _prev_ms > 0.0:
			fast = minf(gpu_ms, _prev_ms)
		_prev2_ms = _prev_ms
		_prev_ms = gpu_ms
		_under = _under + 1 if gpu_ms < target_ms - UP_MARGIN_MS else 0
		_under_sh = _under_sh + 1 if gpu_ms < target_ms - SHADOW_UP_MARGIN_MS else 0
		var at_floor := not use_resolution or scale <= floor_rel + 0.0005
		_over_floor = _over_floor + 1 if at_floor and fast > target_ms else 0
		_soon = use_predict and _trend_soon(fast)
		_over_detail = _over_detail + 1 if fast > target_ms else 0
		_under_detail = _under_detail + 1 if gpu_ms < target_ms - DETAIL_UP_MARGIN_MS else 0
		_over_run = _over_run + 1 if (fast > target_ms or _soon) else 0
		_under_mono = _under_mono + 1 if gpu_ms < target_ms - MONO_UP_MARGIN_MS else 0
		_since_mono_up = mini(_since_mono_up + 1, 1 << 30)
		if _hold > 0:
			_hold -= 1
			return false
		if not allowed:
			return _give_back_all()
		var changed := false
		var mono_more := use_mono and mono_level < mono_steps.size() - 1
		if (fast > target_ms or _soon) and mono_more:
			# lever 0 first: the resolution and the shadows wait until the mono split is at its nearest
			if _over_run >= (MONO_DOWN_FRAMES_ARMED if armed else MONO_DOWN_FRAMES):
				mono_level += 1
				if fast <= target_ms:
					predicted += 1
				_hist.clear()
				if _since_mono_up < MONO_RETAKE_FRAMES:
					_mono_up_window = mini(_mono_up_window * 2, MONO_UP_WINDOW_MAX)
				else:
					_mono_up_window = MONO_UP_WINDOW   # (the last give-back held: a new load, not hunting)
				_hold = mono_hold_frames
				_under = 0
				_under_sh = 0
				_under_mono = 0
				_over_run = 0
				return true
		elif fast > target_ms and use_detail and detail_level < DETAIL_STEPS.size() - 1:
			# lever 3 after the mono split: the resolution and the shadows wait until the detail factor is at its lowest
			if _over_detail >= DETAIL_DOWN_FRAMES:
				detail_level += 1
				_hold = DETAIL_HOLD_FRAMES
				_over_detail = 0
				_under = 0
				_under_sh = 0
				_under_detail = 0
				_hist.clear()
				return true
		elif fast > target_ms:
			if not at_floor:
				# gpu = fixed + pixels: the area that brings it to the target, were PIXEL_SHARE of it per pixel
				var want := (target_ms - fast * (1.0 - PIXEL_SHARE)) / (fast * PIXEL_SHARE)
				var area := clampf(want, DOWN_MAX_AREA, DOWN_MIN_AREA)
				scale = maxf(floor_rel, scale * sqrt(area))
				steps_down += 1
				changed = true
			elif use_shadows and shadow_level < SHADOW_STEPS.size() - 1 and _over_floor >= SHADOW_DOWN_FRAMES:
				shadow_level += 1
				_over_floor = 0
				changed = true
		elif shadow_level > 0:
			# the second lever goes back first
			if _under_sh >= SHADOW_UP_WINDOW:
				shadow_level -= 1
				changed = true
		elif use_resolution and scale < 1.0:
			if _under >= UP_WINDOW:
				scale = minf(1.0, scale + UP_STEP)
				steps_up += 1
				changed = true
		elif use_detail and detail_level > 0:
			# lever 3 goes back before the mono split, slowly (each step back is a burst of loads)
			if _under_detail >= DETAIL_UP_WINDOW:
				detail_level -= 1
				_hold = DETAIL_HOLD_FRAMES
				_under_detail = 0
				_under_mono = 0
				_hist.clear()
				return true
		elif use_mono and mono_level > 0 and _under_mono >= _mono_up_window:
			# lever 0 goes back last, one step at a time
			mono_level -= 1
			_since_mono_up = 0
			_hold = mono_hold_frames
			_under = 0
			_under_sh = 0
			_under_mono = 0
			_hist.clear()
			return true
		if changed:
			_hold = HOLD_FRAMES
			_under = 0
			_under_sh = 0
			scale_min = minf(scale_min, scale)
			_hist.clear()
		return changed

	## The down signal's trend says the target is crossed within PREDICT_LEAD frames (see PREDICT_WINDOW).
	func _trend_soon(fast: float) -> bool:
		_hist.append(fast)
		if _hist.size() > PREDICT_WINDOW:
			_hist.remove_at(0)
		if _hist.size() < PREDICT_WINDOW or fast > target_ms or fast < target_ms - PREDICT_BAND_MS:
			return false
		var n := float(PREDICT_WINDOW)
		var sx := (n - 1.0) * n / 2.0
		var sxx := (n - 1.0) * n * (2.0 * n - 1.0) / 6.0
		var sy := 0.0
		var sxy := 0.0
		for i in PREDICT_WINDOW:
			sy += _hist[i]
			sxy += float(i) * _hist[i]
		var slope := (n * sxy - sx * sy) / (n * sxx - sx * sx)   # ms a frame
		return slope * (n - 1.0) >= PREDICT_MIN_RISE_MS and fast + slope * float(PREDICT_LEAD) > target_ms

	## (allowed false) One step back towards the player's own settings: the shadows, the resolution, then the mono split.
	func _give_back_all() -> bool:
		_over_run = 0
		_over_floor = 0
		if shadow_level > 0:
			shadow_level -= 1
			_hold = HOLD_FRAMES
			return true
		if use_resolution and scale < 1.0:
			scale = minf(1.0, scale + UP_STEP)
			steps_up += 1
			_hold = HOLD_FRAMES
			return true
		if use_detail and detail_level > 0:
			detail_level -= 1
			_hold = DETAIL_HOLD_FRAMES
			_hist.clear()
			return true
		if use_mono and mono_level > 0:
			mono_level -= 1
			_hold = mono_hold_frames
			_hist.clear()
			return true
		return false

	func shadow_share() -> float:
		return float(SHADOW_STEPS[shadow_level])

	## the detail radii's factor now (lever 3; 1.0 = the preset's)
	func detail_k() -> float:
		return float(DETAIL_STEPS[clampi(detail_level, 0, DETAIL_STEPS.size() - 1)]) if use_detail else 1.0

	## the mono far field's split now (m; 0 = off)
	func mono_split() -> float:
		return mono_steps[clampi(mono_level, 0, mono_steps.size() - 1)] if use_mono else 0.0

	## [frames, mean gpu ms, max gpu ms, mean scale, min scale, frames over the target, steps down, steps up], then cleared.
	func take_stats() -> Array:
		var out := [n, ms_sum / maxi(n, 1), ms_max, scale_sum / maxi(n, 1) if n > 0 else scale, minf(scale_min, scale), over, steps_down, steps_up]
		n = 0
		ms_sum = 0.0
		ms_max = 0.0
		scale_sum = 0.0
		scale_min = scale
		over = 0
		steps_down = 0
		steps_up = 0
		return out

# ---------------------------------------------------------------------------------------------------------------------

## the running governor (null: off)
static var instance: Node = null
static var _mono_said := ""

## Whether the arguments ask for the governor: `--gpu-governor`, or Frame Pacing with DEFAULT_WITH_LOCK.
static func wanted(args: PackedStringArray, lock_fps: int) -> bool:
	if OS.get_environment(ENV_OLD) == "1" or ARG_OFF in args:
		return false
	return ARG_ON in args or ARG_FLIGHT in args or ((DEFAULT_WITH_LOCK or DEFAULT_FLIGHT_WITH_LOCK) and lock_fps > 0)

## Whether the levers are held to the flight state for these arguments (`--gpu-governor` wins over
## `--gpu-governor-flight`; Frame Pacing alone: DEFAULT_FLIGHT_WITH_LOCK unless DEFAULT_WITH_LOCK).
static func flight_only_for(args: PackedStringArray) -> bool:
	if ARG_ON in args:
		return false
	return ARG_FLIGHT in args or (DEFAULT_FLIGHT_WITH_LOCK and not DEFAULT_WITH_LOCK)

## The flight state for a speed (m/s) and a clearance (m; Streamer.clearance_at), with the state before (hysteresis).
static func in_flight(speed: float, clearance: float, was := false) -> bool:
	if was:
		return speed >= FLIGHT_SPEED_OUT or clearance >= FLIGHT_CLEAR_OUT_M
	return speed >= FLIGHT_SPEED or clearance >= FLIGHT_CLEAR_M

## (tests) x = the speed, y = the clearance handed to the running governor instead of the streamer's (x < 0: none)
static var state_override := Vector2(-1.0, -1.0)

## The loop's target for a frame of `frame_ms` (the arguments' own `--gpu-governor-target=` wins).
static func target_for(args: PackedStringArray, frame_ms: float) -> float:
	var share := TARGET_SHARE if OS.get_environment(ENV_OLD_V2) == "1" else TARGET_SHARE_V2
	return LaunchGuard.num(args, ARG_TARGET, share * frame_ms, 4.0, 60.0)

## The lowest scale relative to the player's render scale `user_scale` (absolute floor / theirs, never above 1).
static func floor_rel_for(args: PackedStringArray, user_scale: float) -> float:
	var abs_floor := LaunchGuard.num(args, ARG_FLOOR, FLOOR_ABS, 0.3, 1.0)
	return clampf(abs_floor / maxf(user_scale, 0.01), 0.3, 1.0)

## The eye-buffer part a relative scale draws into (empty = the whole buffer).
static func region_for(full: Vector2i, rel_scale: float) -> Rect2i:
	if rel_scale >= 0.9995 or full.x < 2 * REGION_QUANT or full.y < 2 * REGION_QUANT:
		return Rect2i()
	var w := clampi(roundi(full.x * rel_scale / REGION_QUANT) * REGION_QUANT, REGION_QUANT, full.x)
	var h := clampi(roundi(full.y * rel_scale / REGION_QUANT) * REGION_QUANT, REGION_QUANT, full.y)
	if w >= full.x and h >= full.y:
		return Rect2i()
	return Rect2i(0, 0, w, h)

## Starts, retunes or stops the governor for these arguments (FrameLock.apply calls it: at launch and when the pause
## menu's Frame Pacing row changes). `lock_fps`: the locked rate (0 = none).
static func apply(args: PackedStringArray, lock_fps: int) -> void:
	var on := wanted(args, lock_fps)
	if not on:
		if instance != null and is_instance_valid(instance):
			instance.call("_release")
			instance.queue_free()
			print("[gpu_gov] off")
		instance = null
		if Engine.has_meta(META):
			Engine.remove_meta(META)
		apply_mono_rest(args, lock_fps)
		return
	if instance == null or not is_instance_valid(instance):
		var tree := Engine.get_main_loop() as SceneTree
		if tree == null:
			return
		instance = (load("res://scripts/core/gpu_governor.gd") as GDScript).new()
		instance.name = NODE_NAME
		tree.root.add_child.call_deferred(instance)
		Engine.set_meta(META, instance)   # (the perf log, the [perf] line and FrameLock find it here: no compile-time tie)
	instance.call("_configure", args, lock_fps)
	if not (instance.get("loop") as Loop).use_mono:
		apply_mono_rest(args, lock_fps)

## The mono far field's split at rest, with no governor moving it: what `--mono-far=` / Frame Pacing ask for. With
## nothing asked for the engine keeps its own QC_MONO_FAR switch (-1: the bench runs' --qc-env).
static func apply_mono_rest(args: PackedStringArray, lock_fps: int) -> void:
	var asked := not LaunchGuard.raw(args, ARG_MONO).is_empty() or (MONO_WITH_LOCK_M > 0.0 and lock_fps > 0) \
			or OS.get_environment(ENV_OLD_MONO) == "1"
	var rest := mono_rest_for(args, lock_fps) if mono_available() else 0.0
	set_mono_split(rest if asked else -1.0)
	_setup_flip(args, lock_fps)
	var said := "[mono_far] %s" % (("split %.0f m" % rest) if rest > 0.0 else "off")
	if asked and said != _mono_said:
		_mono_said = said
		print(said)
	# Perf integration (11-10, headset session sA): at launch Application SpaceWarp still reads on (its "off" waits for
	# the focused session, space_warp.gd), so mono_available() was false here and `--mono-far=50` without the governor
	# stayed "[mono_far] off" for the whole run (m50_a / m50_b: no mono frame drawn). Asked for again once SpaceWarp
	# is off. (The governor's own node already re-reads it.)
	if asked and rest <= 0.0 and not _mono_retry and SpaceWarp.active and ProjectSettings.has_setting(MONO_MARK) \
			and OS.get_environment(ENV_OLD_MONO) != "1" and mono_rest_for(args, lock_fps) > 0.0:
		_mono_retry = true
		_retry_mono_rest(args, lock_fps)

static var _mono_retry := false
const MONO_RETRY_S := 0.5
const MONO_RETRY_MAX := 600   ## (5 minutes: a load that never reaches the focused session gives up)

static func _retry_mono_rest(args: PackedStringArray, lock_fps: int) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		_mono_retry = false
		return
	for i in MONO_RETRY_MAX:
		await tree.create_timer(MONO_RETRY_S).timeout
		if not SpaceWarp.active:
			break
	_mono_retry = false
	# (not while a governor that moves the split itself is running: it owns the setting)
	var gov_mono := instance != null and is_instance_valid(instance) and (instance.get("loop") as Loop).use_mono
	if not SpaceWarp.active and not gov_mono:
		apply_mono_rest(args, lock_fps)

# ---------------------------------------------------------------------------------------------------------------------

var loop := Loop.new()
var _args := PackedStringArray()
var _lock_fps := 0
var _target_arg := false
var _api: Object = null          ## OpenXRAPIExtension (null without OpenXR)
var _region := Rect2i()          ## the region set now
var _full := Vector2i()
var _desktop := false            ## no XR: patch 0014's desktop stand-in
var _sun: DirectionalLight3D = null
var _sun_far := 0.0              ## the preset's far end (m), read while lever 2 is at rest
var _sun_split := 0.0
var _shadow_applied := 0
var _mono_applied := -2.0        ## the split handed to the engine (-2: none yet)
var _log_t := 0.0
var _said := ""
var _vrid := RID()
## the perf log's window (PerfLog reads and clears it: take_row)
var _row_n := 0
var _row_scale := 0.0
var _row_min := 1.0
var _row_ms := 0.0
var _row_over := 0

## the render thread's reading of the viewport's GPU time (a getter on the main thread would wait for the render
## thread: RenderThread)
static var _mx := Mutex.new()
static var _gpu_ms := 0.0
static var _gpu_seq := 0
var _seen_seq := 0
## GPU and jet round (11-12): the player's state (read every STATE_EVERY frames)
var _flight_only := false
var _v2 := true
var _state_n := 0
var _speed := 0.0
var _clear := 0.0
var _flight := false
var _streamer: Node = null
var _detail_applied := 1.0       ## the detail factor the streamer has

static func _read(vrid: RID) -> void:
	var g := RenderingServer.viewport_get_measured_render_time_gpu(vrid)
	_mx.lock()
	_gpu_ms = g
	_gpu_seq += 1
	_mx.unlock()

func _configure(args: PackedStringArray, lock_fps: int) -> void:
	_args = args
	_lock_fps = lock_fps
	_target_arg = not LaunchGuard.raw(args, ARG_TARGET).is_empty()
	_v2 = OS.get_environment(ENV_OLD_V2) != "1"
	_flight_only = _v2 and flight_only_for(args)
	loop.use_predict = _v2
	loop.armed = loop.armed and _v2
	loop.allowed = _flight or not _flight_only
	_retune()

## The target and the floor for the display and render scale as they are now.
func _retune() -> void:
	var xr := XRServer.find_interface("OpenXR")
	var live := xr != null and xr.is_initialized()
	var hz := 0.0
	if live and "display_refresh_rate" in xr:
		hz = float(xr.get("display_refresh_rate"))
	var frame_ms := 0.0
	if _lock_fps > 0:
		frame_ms = 1000.0 / float(_lock_fps)
	elif hz > 0.0:
		frame_ms = 1000.0 / hz
	else:
		frame_ms = 1000.0 / 72.0
	loop.target_ms = target_for(_args, frame_ms)
	var user_scale := 1.0
	if live and "render_target_size_multiplier" in xr:
		user_scale = float(xr.get("render_target_size_multiplier"))
	else:
		user_scale = Quality.render_scale(Quality.launch_preset(), _args)
	loop.floor_rel = floor_rel_for(_args, user_scale)
	_desktop = not live and not OS.has_feature("android")
	# the resolution lever: only an engine with patch 0014 (the marker), and not under Application SpaceWarp (its
	# motion-vector buffers have their own size)
	var levers := LaunchGuard.raw(_args, ARG_LEVERS).split(",", false)
	loop.use_resolution = _res_ok()
	if not loop.use_resolution:
		loop.scale = 1.0
	loop.use_shadows = levers.is_empty() or "shadow" in levers
	if not loop.use_shadows and loop.shadow_level > 0:
		loop.shadow_level = 0
		if is_inside_tree():
			_apply_shadow()
	loop.use_detail = _v2 and "detail" in levers
	if not loop.use_detail and loop.detail_level > 0:
		loop.detail_level = 0
		_apply_detail()
	loop.mono_hold_frames = 8 if (_v2 and ProjectSettings.has_setting(MONO_READ_MARK)) else Loop.MONO_HOLD_FRAMES
	# lever 0, the mono far field's split: from the rest split through MONO_STEPS
	var mono_on := _mono_wanted()
	var steps := mono_steps_for(mono_rest_for(_args, _lock_fps))
	if mono_on != loop.use_mono or steps != loop.mono_steps:
		loop.use_mono = mono_on
		loop.mono_steps = steps
		loop.mono_level = 0
		if mono_on:
			_mono_applied = loop.mono_split()
			set_mono_split(_mono_applied)
			_mono_said = ""
	var steps_s := PackedStringArray()
	for s in steps:
		steps_s.append("%.0f" % s)
	var line := "[gpu_gov] on: target %.1f ms (frame %.1f ms), mono far %s, render scale x%.2f..x1.00 of the player's %.2f%s, far shadows %s" % [
		loop.target_ms, frame_ms, ("/".join(steps_s) + " m") if mono_on else "off",
		loop.floor_rel, user_scale,
		"" if loop.use_resolution else " (resolution lever off: %s)" % ("SpaceWarp" if SpaceWarp.active else ("the runtime's dynamic resolution owns the render region" if runtime_dr() else "engine without patch 0014")),
		"x%.2f at most" % float(Loop.SHADOW_STEPS[-1])]
	line += " [%s=%s]" % [RUNTIME_DR.get_file(), str(ProjectSettings.get_setting(RUNTIME_DR, "unset"))]
	if _v2:
		line += "; %s, the trend on, a mono step shows after %d frames%s%s" % ["levers in flight only" if _flight_only else "levers in every state",
			loop.mono_hold_frames, "" if loop.use_shadows else ", no shadow lever", ", detail radii x%.2f at most" % float(Loop.DETAIL_STEPS[-1]) if loop.use_detail else ""]
	else:
		line += "; the 11-10 loop (%s=1)" % ENV_OLD_V2
	if line != _said:
		_said = line
		print(line)

func _ready() -> void:
	if _mx == null:
		_mx = Mutex.new()   # (a `--script` run whose first compile failed leaves the statics unset)
	process_priority = 1000   # after the game's own nodes
	_vrid = get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(_vrid, true)

func _process(delta: float) -> void:
	if RenderThread.separate:
		RenderingServer.call_on_render_thread(_read.bind(_vrid))
	else:
		_read(_vrid)
	_mx.lock()
	var g := _gpu_ms
	var seq := _gpu_seq
	_mx.unlock()
	_retune_if_changed()   # (every frame: a region must never outlive the swapchain it was sized for)
	if _v2:
		_state_n += 1
		if _state_n >= STATE_EVERY:
			_state_n = 0
			_poll_state()
	if seq != _seen_seq:
		_seen_seq = seq
		if loop.step(g):
			_apply_levers()
		if g > 0.0 and g <= 200.0:
			_row_n += 1
			_row_scale += loop.scale
			_row_min = minf(_row_min, loop.scale)
			_row_ms += g
			if g > loop.target_ms:
				_row_over += 1
	_log_t += delta
	if _log_t >= 5.0:
		_log_t = 0.0
		var st := loop.take_stats()
		if int(st[0]) > 0:
			var line := "[gpu_gov] gpu %.1f ms mean / %.1f max (target %.1f, %d of %d frames over); scale x%.2f mean / x%.2f min, now x%.2f (%s); far shadows x%.2f; steps -%d +%d; mono %s" % [
				float(st[1]), float(st[2]), loop.target_ms, int(st[5]), int(st[0]), float(st[3]), float(st[4]), loop.scale,
				"%d x %d" % [_region.size.x, _region.size.y] if _region != Rect2i() else "full", loop.shadow_share(), int(st[6]), int(st[7]),
				("%.0f m" % loop.mono_split()) if loop.mono_split() > 0.0 else "off"]
			if _v2:
				line += "; %s (%.0f m/s, clear %s m)%s; on the trend %d%s" % ["flight" if _flight else "ground", _speed,
					("%.0f" % _clear) if _clear < 1.0e6 else "inf", ", armed" if loop.armed else "", loop.predicted,
					("; detail x%.2f" % loop.detail_k()) if loop.use_detail else ""]
				loop.predicted = 0
			print(line)

## The player's render scale or the display rate changed (the pause menu; a new swapchain): the floor and the region
## follow.
func _retune_if_changed() -> void:
	var full := _full_size()
	var res_ok := _res_ok()
	# Worst seconds (11-13): the mono lever is re-read too. At launch Application SpaceWarp still reads on (its "off"
	# waits for the focused session), so _configure left use_mono false; with the runtime's dynamic resolution on the
	# resolution lever stays off either way, so nothing re-ran _retune and the mono lever never came (headset sR
	# jet_flight / drv_gov: "mono far off", 167-180 of 170-180 frames over the target in jet_low_out with no step).
	# QC_OLD_GOV_MONO_RECHECK=1: as before.
	var mono_changed := _mono_recheck and _mono_wanted() != loop.use_mono
	if full != _full or res_ok != loop.use_resolution or mono_changed:
		_full = full
		var keep := loop.scale
		_retune()
		loop.scale = maxf(keep, loop.floor_rel) if loop.use_resolution else 1.0
		_region = Rect2i(-1, -1, 0, 0)   # (set again whatever it was: the swapchain may be new)
		_apply_levers()

## Whether lever 0 (the mono split) can run now: the engine's marker, no SpaceWarp, not left out by the arguments.
func _mono_wanted() -> bool:
	var levers := LaunchGuard.raw(_args, ARG_LEVERS).split(",", false)
	return mono_available() and not (ARG_NO_GOV_MONO in _args) and (levers.is_empty() or "mono" in levers)

var _mono_recheck := OS.get_environment("QC_OLD_GOV_MONO_RECHECK") != "1"

## Whether the resolution lever can run: an engine with patch 0014, no Application SpaceWarp, the render region not the
## runtime's, and not left out by `--gpu-governor-levers=`.
func _res_ok() -> bool:
	var levers := LaunchGuard.raw(_args, ARG_LEVERS).split(",", false)
	return ProjectSettings.has_setting(PATCH_MARK) and not SpaceWarp.active and not runtime_dr() \
			and (levers.is_empty() or "res" in levers)

## The player's speed and clearance from the world's streamer (its camera velocity; Streamer.clearance_at): the flight
## state, the armed flag, and in the flight-only mode whether the levers may act.
func _poll_state() -> void:
	if state_override.x >= 0.0:
		_speed = state_override.x
		_clear = state_override.y
	else:
		if _streamer == null or not is_instance_valid(_streamer):
			_streamer = null
			var scene := get_tree().current_scene
			var qw: Node = scene.get_node_or_null("QuestWorld") if scene != null else null
			var sm: Variant = qw.get("streamer") if qw != null and "streamer" in qw else null
			if sm != null and is_instance_valid(sm) and (sm as Object).has_method("clearance_at"):
				_streamer = sm as Node
				_detail_applied = 1.0   # (a new world's streamer starts at the preset's radii)
		var cam := get_viewport().get_camera_3d()
		if _streamer == null or cam == null:
			_speed = 0.0
			_clear = 0.0
		else:
			_speed = (_streamer.get("_vel") as Vector3).length()
			_clear = float(_streamer.call("clearance_at", cam.global_position, FLIGHT_CLEAR_RADIUS))
	_flight = in_flight(_speed, _clear, _flight)
	loop.armed = _flight or _speed >= ARM_SPEED
	loop.allowed = _flight or not _flight_only
	if loop.detail_k() != _detail_applied:
		_apply_detail()

## Lever 3: the streamer's detail radii factor (Streamer.set_gov_radii); kept for the next state read while no world
## is in.
func _apply_detail() -> void:
	if _streamer != null and is_instance_valid(_streamer) and _streamer.has_method("set_gov_radii"):
		_streamer.call("set_gov_radii", loop.detail_k())
		_detail_applied = loop.detail_k()

func _full_size() -> Vector2i:
	var xr := XRServer.find_interface("OpenXR")
	if xr != null and xr.is_initialized():
		return Vector2i(xr.get_render_target_size())
	return Vector2i(get_viewport().get_visible_rect().size)

func _apply_levers() -> void:
	# lever 0: the mono far field's split
	if loop.use_mono and loop.mono_split() != _mono_applied:
		_mono_applied = loop.mono_split()
		set_mono_split(_mono_applied)
	# lever 1: the render region
	var xr := XRServer.find_interface("OpenXR")
	if xr != null and xr.is_initialized():
		if _full == Vector2i():
			_full = _full_size()
		var r := region_for(_full, loop.scale)
		if r != _region:
			if _api == null and ClassDB.class_exists(&"OpenXRAPIExtension"):
				_api = ClassDB.instantiate(&"OpenXRAPIExtension")
			if _api != null:
				_api.call("set_render_region", r)
				_region = r
	elif _desktop and loop.use_resolution:
		ProjectSettings.set_setting(DESKTOP_REGION, loop.scale if loop.scale < 0.9995 else 0.0)
	# lever 2: the far shadow split's end
	if loop.shadow_level != _shadow_applied:
		_apply_shadow()
	# lever 3: the streamer's detail radii
	if loop.detail_k() != _detail_applied:
		_apply_detail()

func _find_sun() -> DirectionalLight3D:
	if _sun != null and is_instance_valid(_sun):
		return _sun
	_sun = null
	var scene := get_tree().current_scene
	var qw: Node = scene.get_node_or_null("QuestWorld") if scene != null else null
	var env: Variant = qw.get("env") if qw != null and "env" in qw else null
	if env != null and is_instance_valid(env) and "sun" in env:
		_sun = (env as Object).get("sun") as DirectionalLight3D
	return _sun

func _apply_shadow() -> void:
	var sun := _find_sun()
	if sun == null or not sun.shadow_enabled or sun.directional_shadow_mode != DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS:
		_shadow_applied = loop.shadow_level   # nothing to move (no far split on this preset)
		return
	if _shadow_applied == 0:
		_sun_far = sun.directional_shadow_max_distance
		_sun_split = sun.directional_shadow_split_1
	# the near split's end stays where it is: near = zn + split_1 * (far - zn)
	var zn := 0.05
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		zn = cam.near
	var near_end := zn + _sun_split * (_sun_far - zn)
	var far := near_end + (_sun_far - near_end) * loop.shadow_share()
	if loop.shadow_level == 0:
		sun.directional_shadow_max_distance = _sun_far
		sun.directional_shadow_split_1 = _sun_split
	else:
		sun.directional_shadow_max_distance = far
		sun.directional_shadow_split_1 = (near_end - zn) / (far - zn)
	# the caster cull's range follows (scripts/world/shadow_cull.gd reads range_m each visit)
	var scene := get_tree().current_scene
	var qw: Node = scene.get_node_or_null("QuestWorld") if scene != null else null
	var sc: Variant = qw.get("shadow_cull") if qw != null and "shadow_cull" in qw else null
	if sc != null and is_instance_valid(sc) and "range_m" in sc:
		(sc as Object).set("range_m", sun.directional_shadow_max_distance)
	_shadow_applied = loop.shadow_level

## Everything back to the player's own settings (the governor is going away).
func _release() -> void:
	loop.scale = 1.0
	loop.shadow_level = 0
	loop.mono_level = 0   # (the rest split; apply() sets what the arguments ask for right after)
	loop.detail_level = 0
	_apply_levers()
	if _desktop:
		ProjectSettings.set_setting(DESKTOP_REGION, 0.0)

func _exit_tree() -> void:
	if instance == self:
		instance = null
	if Engine.has_meta(META) and Engine.get_meta(META) == self:
		Engine.remove_meta(META)

## The perf log's columns (PerfLog): gov_scale (the window's mean scale relative to the player's render scale; 1.00 =
## theirs, -1 = the governor is off), gov_scale_min, gov_shadow (the far shadow range kept now), gov_gpu_ms (the mean
## GPU time the loop saw), gov_over_pct (frames over the target), gov_target_ms.
## gov_mono: the mono far field's split now (m; 0 = off).
const COLUMNS := "gov_scale,gov_scale_min,gov_shadow,gov_gpu_ms,gov_over_pct,gov_target_ms,gov_mono"

static func row() -> String:
	if instance == null or not is_instance_valid(instance):
		return "-1,-1,-1,-1,-1,-1,-1"
	return str(instance.call("take_row"))

func take_row() -> String:
	var k := maxi(_row_n, 1)
	var s := "%.3f,%.3f,%.2f,%.2f,%.1f,%.1f,%.0f" % [_row_scale / k if _row_n > 0 else loop.scale, minf(_row_min, loop.scale),
		loop.shadow_share(), _row_ms / k, 100.0 * _row_over / k, loop.target_ms, loop.mono_split()]
	_row_n = 0
	_row_scale = 0.0
	_row_min = loop.scale
	_row_ms = 0.0
	_row_over = 0
	return s

## " gov=x0.83/17.6ms/sh1.00" for the `[perf]` line: the scale now, the last GPU time, the far-shadow share.
func perf_line() -> String:
	return " gov=x%.2f/%.1fms/sh%.2f/m%.0f%s" % [loop.scale, loop.last_ms, loop.shadow_share(), loop.mono_split(), "/air" if _flight else ""]

static func perf_suffix() -> String:
	if instance == null or not is_instance_valid(instance):
		return ""
	return str(instance.call("perf_line"))
