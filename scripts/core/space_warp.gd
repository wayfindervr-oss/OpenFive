class_name SpaceWarp
## Application SpaceWarp on the Quest (Meta's XR_FB_space_warp through
## godot_openxr_vendors' OpenXRFbSpaceWarpExtension; Mobile renderer, Vulkan).
## The runtime then runs the app at half the display rate (36 of 72 Hz) and
## synthesizes every other frame from the app's motion vectors and depth, so a
## GPU-bound 36 fps frame is shown at 72.
##
## The project setting xr/openxr/extensions/meta/application_space_warp asks
## the runtime for the extension at startup; the vendors plugin then has it ON
## by default, so every preset sets it explicitly here: on in the levels up to High but Normal (Quality.SPACEWARP), off
## in very_high and ultra (ultra draws exactly as before: no motion-vector pass).
## `--spacewarp` / `--no-spacewarp` override the preset (command line or
## questcity_args.txt).
##
## Off at start-up is never set before the session is running (stability, 10-14 headset report: the
## game would not start after the pause menu wrote `--no-spacewarp`, while switching it off in the
## menu during play worked). The vendors plugin creates its motion-vector swapchains on session ready
## only while the extension is enabled (OpenXRFbSpaceWarpExtension._on_state_ready returns early
## otherwise) and fills the projection layers' space-warp info from them when the main swapchains are
## made; switching off before that left the session without them. So at start-up it stays on until
## the session is focused and DISABLE_AFTER_FRAMES frames have been submitted, then goes off: the same
## path as the menu's live switch. QC_SPACEWARP_EARLY_OFF=1 or `--spacewarp-early-off` restore the old immediate switch (the
## device test that confirms the cause).
##
## Godot 4.7 core also has XR_EXT_frame_synthesis (OpenXRFrameSynthesisExtension,
## xr/openxr/extensions/frame_synthesis); it is left off: with both requested
## the two would chain their motion vectors into the same projection layer.

## perf round 3: normal off (the goal is 72 fps rendered on Normal, FORMATS "Perf round 3"); the menu row switches it
const PRESETS := Quality.SPACEWARP   # (the table: scripts/core/quality.gd)
const DISABLE_AFTER_FRAMES := 30

static var active := false
static var _pending_off := false

static func _ext() -> Object:
	return Engine.get_singleton(&"OpenXRFbSpaceWarpExtension") if Engine.has_singleton(&"OpenXRFbSpaceWarpExtension") else null

## The value a preset and the arguments ask for.
## User 10-31: SpaceWarp ALWAYS off (black sprites in the left lens with it on). The menu row and `--spacewarp` no
## longer turn it on; only QC_SPACEWARP_FORCE=1 (a device test) does.
static func wanted(_quality: String, _args: PackedStringArray) -> bool:
	return OS.get_environment("QC_SPACEWARP_FORCE") == "1"

## Sets space warp for the preset; returns whether it is on. `startup`: called before the XR session
## runs (main.gd): an "off" waits for the focused session (see above).
static func apply(quality: String, args: PackedStringArray, startup := false) -> bool:
	var want := wanted(quality, args)
	var ext := _ext()
	if ext == null:
		active = false
		print("[quality] %s: space warp unavailable (no OpenXRFbSpaceWarpExtension)" % quality)
		return false
	if not want and startup and OS.get_environment("QC_SPACEWARP_EARLY_OFF") != "1" and not "--spacewarp-early-off" in args:
		_defer_off(quality)
		active = bool(ext.call(&"is_enabled"))
		return active
	_pending_off = false
	ext.call(&"set_space_warp_enabled", want)
	active = bool(ext.call(&"is_enabled"))
	print("[quality] %s: space warp %s (requested %s)" % [quality, "on" if active else "off", want])
	return active

static func _defer_off(quality: String) -> void:
	_pending_off = true
	var xr := XRServer.find_interface("OpenXR")
	print("[quality] %s: space warp off requested: kept on until the session is focused" % quality)
	var off_later := func() -> void:
		var tree := Engine.get_main_loop() as SceneTree
		if tree == null:
			return
		for i in DISABLE_AFTER_FRAMES:
			await tree.process_frame
		if not _pending_off:
			return   # the menu changed it meanwhile
		_pending_off = false
		var ext := _ext()
		if ext:
			ext.call(&"set_space_warp_enabled", false)
			active = bool(ext.call(&"is_enabled"))
			print("[quality] %s: space warp off (after the session was focused)" % quality)
	if xr != null and xr.has_signal(&"session_focussed"):
		xr.connect(&"session_focussed", off_later, CONNECT_ONE_SHOT)
	else:
		off_later.call()

## The view jumps (fast travel, snap turn): no frame is synthesized from the
## motion vectors across the cut.
static func skip_frame() -> void:
	if not active:
		return
	var ext := _ext()
	if ext:
		ext.call(&"skip_space_warp_frame")
