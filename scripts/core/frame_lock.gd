class_name FrameLock
## Frame Pacing: a locked frame rate at half the display rate, as the Red Dead Redemption VR port runs (user request
## 2026-11-07: "45 fps @ 90 Hz" or "36 fps @ 72 Hz"; the 11-07 VrApi log of that port: 45-46 fps of 90, Stale 0,
## VSnc=2, SpaceWarp off). Chosen in the pause menu's Advanced Graphics page ("Frame Pacing",
## QuestPrefs.PREF_FRAME_PACING) or with `--frame-lock=45` / `--frame-lock=36` (questcity_args.txt / the command line).
## Off (the default): the free-running 72 Hz of before, nothing here is set. A VR display setting, not a picture change
## (FORMATS "VR differences (allowed)" > "Frame pacing").
##
## How: the display goes to 90 / 72 Hz (RefreshRate, XR_FB_display_refresh_rate) and the engine (patch 0013, qc14+)
## times each xrWaitFrame so the runtime gives the frame the display slot two vsyncs after the last one (Meta's runtime
## predicts the first vsync it can still reach from the call: the wait is two vsyncs after the previous return,
## corrected by that frame's lead over the runtime's lowest), and the frame is predicted for that slot's display time;
## the compositor re-projects (timewarps) it for the head on the vsync in between. Each frame has 2 vsyncs of time
## (22.2 ms at 90 Hz, 27.8 ms at 72 Hz) and is shown for 2. The vsync is the runtime's own period (11-07: the headset's
## debug.oculus.refreshRate=90 override ran every app at 90 Hz while the interface reported 72).
## The engine reads xr/openxr/qc_frame_lock_interval_ns / _period_ns (0 = off) once a frame; an engine without the patch
## ignores them. `--frame-lock-pacer=maxfps`: Engine.max_fps instead (an unpatched engine; not vsync-aligned, a test).
## Physics stays at 72 ticks (the game logic counts 72 Hz ticks): at 36 fps two ticks a frame, at 45 fps 1 or 2.

const ARG := "--frame-lock="
const ARG_PACER_MAXFPS := "--frame-lock-pacer=maxfps"
## the menu row's values: Off, 45 fps @ 90 Hz, 36 fps @ 72 Hz
const ROW_FPS := [0, 45, 36]
const SET_INTERVAL := "xr/openxr/qc_frame_lock_interval_ns"
const SET_PERIOD := "xr/openxr/qc_frame_lock_period_ns"
## the GPU governor's script, loaded when first needed (no compile-time tie: it reads LaunchGuard, whose users read FrameLock)
const GOVERNOR := "res://scripts/core/gpu_governor.gd"

## the locked rate asked for (0 = off)
static var fps := 0
static var _maxfps_pacer := false
static var _connected := false
static var _set_max_fps := false

## The rate the arguments ask for: 45 or 36, else 0 (off).
static func wanted(args: PackedStringArray) -> int:
	for a in args:
		if a.begins_with(ARG):
			var v := int(a.trim_prefix(ARG))
			return v if v in [45, 36] else 0
	return 0

## The display rate a locked rate runs on (0: not locked).
static func display_hz(lock_fps: int) -> float:
	match lock_fps:
		45:
			return 90.0
		36:
			return 72.0
	return 0.0

static func row_of(args: PackedStringArray) -> int:
	return maxi(ROW_FPS.find(wanted(args)), 0)

static func arg_of_row(row: int) -> PackedStringArray:
	var f: int = ROW_FPS[clampi(row, 0, ROW_FPS.size() - 1)]
	return PackedStringArray([ARG + str(f)] if f > 0 else [])

## Applies the lock the arguments ask for (the refresh rate is RefreshRate's: RefreshRate.wanted follows the lock).
static func apply(args: PackedStringArray) -> void:
	fps = wanted(args)
	_maxfps_pacer = ARG_PACER_MAXFPS in args
	sync()
	# the GPU governor (`--gpu-governor`; off by default since the 11-10 headset A/B) takes its target from the lock:
	# scripts/core/gpu_governor.gd
	(load(GOVERNOR) as GDScript).call("apply", args, fps)

static func _on_rate_changed(_hz: float) -> void:
	sync()

## Sets the engine's interval for the display rate the headset runs now (also after the runtime changes it).
static func sync() -> void:
	var hz := 0.0
	var xr := XRServer.find_interface("OpenXR")
	# the runtime's own rate changes resync it (only on a running interface: a connection to the uninitialized desktop
	# one crashed the headless exit)
	if xr != null and xr.is_initialized() and not _connected and xr.has_signal(&"refresh_rate_changed"):
		xr.connect(&"refresh_rate_changed", _on_rate_changed)
		_connected = true
	if xr != null and xr.is_initialized() and "display_refresh_rate" in xr:
		hz = float(xr.get("display_refresh_rate"))
	if hz <= 0.0:
		hz = display_hz(fps)   # before the session runs: the rate RefreshRate will ask for
	# (Application SpaceWarp: the runtime itself has the app render every second frame; the display rate stays the row's)
	var n := roundi(hz / float(fps)) if fps > 0 and hz > 0.0 and not SpaceWarp.chosen else 0
	var on := n >= 2
	var period := int(1.0e9 / hz) if hz > 0.0 else 0
	if on and not _maxfps_pacer:
		ProjectSettings.set_setting(SET_INTERVAL, n * period)
		ProjectSettings.set_setting(SET_PERIOD, period)
	else:
		ProjectSettings.set_setting(SET_INTERVAL, 0)
		ProjectSettings.set_setting(SET_PERIOD, 0)
	if _maxfps_pacer and on:
		Engine.max_fps = roundi(hz / n)
		_set_max_fps = true
	elif _set_max_fps:
		Engine.max_fps = 0   # only a max_fps this script set goes back
		_set_max_fps = false
	print("[frame_lock] %s (display %.0f Hz, every %d vsyncs, %s)" % [
		"off" if not on else "%.1f fps" % (hz / n), hz, n, "Engine.max_fps" if _maxfps_pacer else "engine patch 0013"])
	# (the governor's target follows the display rate the runtime settled on)
	var gov: Variant = Engine.get_meta(&"qc_gpu_governor") if Engine.has_meta(&"qc_gpu_governor") else null
	if gov != null and is_instance_valid(gov):
		(gov as Object).call("_retune")
