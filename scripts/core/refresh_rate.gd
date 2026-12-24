class_name RefreshRate
## The headset's display refresh rate: 72 Hz (the default; CLAUDE.md's 72 fps gate) or 60 Hz, chosen in the pause menu's
## Advanced Graphics page ("Refresh Rate", QuestPrefs.PREF_REFRESH_RATE) or with `--refresh-60` (questcity_args.txt / the
## command line). User request 2026-11-06: 60 Hz gives each frame 16.7 ms instead of 13.9 ms, at the cost of more flicker.
## A VR display setting, not a picture change (FORMATS "VR differences (allowed)" > "Refresh rate").
##
## Set through OpenXRInterface.display_refresh_rate (XR_FB_display_refresh_rate). The runtime only takes it while the
## session runs, so at start-up the request waits for the session and a few submitted frames, like SpaceWarp's switch.

const ARG_60 := "--refresh-60"
const WAIT_FRAMES := 30

static var requested := 72.0
## the start-up request has been made (the display's mode switch is under way or done): the start picker's countdown
## waits for it (headset bugs 11-10 (2))
static var settled := false

static func wanted(args: PackedStringArray) -> float:
	# Frame Pacing (scripts/core/frame_lock.gd): 45 fps runs on 90 Hz, 36 fps on 72 Hz
	var lock_hz := FrameLock.display_hz(FrameLock.wanted(args))
	if lock_hz > 0.0:
		return lock_hz
	return 60.0 if ARG_60 in args else 72.0

static func _xr() -> XRInterface:
	return XRServer.find_interface("OpenXR")

## Applies the rate the arguments ask for. `startup`: called before the XR session runs (main.gd).
static func apply(args: PackedStringArray, startup := false) -> void:
	requested = wanted(args)
	var xr := _xr()
	if xr == null:
		return
	if not startup and xr.is_initialized():
		_set_rate(xr)
		return
	var later := func() -> void:
		var tree := Engine.get_main_loop() as SceneTree
		if tree == null:
			return
		for i in 600:   # up to ~10 s for the session to start
			await tree.process_frame
			if xr.is_initialized() and float(xr.get("display_refresh_rate")) > 0.0:
				break
		for i in WAIT_FRAMES:
			await tree.process_frame
		_set_rate(xr)
	later.call()

static func _set_rate(xr: XRInterface) -> void:
	if not "display_refresh_rate" in xr:
		print("[refresh] display_refresh_rate unavailable on this interface")
		settled = true
		return
	var rates: Array = xr.call("get_available_display_refresh_rates") if xr.has_method("get_available_display_refresh_rates") else []
	var hz := requested
	if not rates.is_empty() and not rates.has(hz):
		var best := float(rates[0])
		for r in rates:
			if absf(float(r) - hz) < absf(best - hz):
				best = float(r)
		hz = best
	xr.set("display_refresh_rate", hz)
	print("[refresh] requested %.0f Hz (available %s): now %.0f Hz" % [requested, str(rates), float(xr.get("display_refresh_rate"))])
	FrameLock.sync()   # the lock's interval for the rate the headset runs now
	settled = true
