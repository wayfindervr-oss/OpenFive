extends Node
## Global game state and event bus (autoload "Game").
##
## Runs in two modes:
##   XR      — on Quest 3 (or a PC OpenXR runtime), rendering to the headset.
##   Desktop — flat-screen fallback with mouse/keyboard, used for development
##             and for critic captures (see tools/capture.ps1).
##
## Command-line user args (after `--`):
##   --flat               force desktop mode even if an OpenXR runtime exists
##   --capture=<name>     run the named scripted capture (scripts/capture/<name>.gd); window kept off-screen
##   --offscreen          keep the desktop window off every monitor (as captures do)

signal wanted_level_changed(level: int)
signal mission_started(mission_id: StringName)
signal mission_passed(mission_id: StringName)
signal mission_failed(mission_id: StringName, reason: String)
signal phone_call_incoming(caller: String, lines: Array)
signal text_message_received(sender: String, body: String)

## (preloaded: usable before the class cache knows file_log.gd's class_name)
const FileLogger := preload("res://scripts/core/file_log.gd")
const LoaderWatchScript := preload("res://scripts/core/loader_watch.gd")

var is_xr := false
var xr_interface: XRInterface
var capture_name := ""
var wanted_level := 0:
	set(value):
		value = clampi(value, 0, 6)
		if value != wanted_level:
			wanted_level = value
			wanted_level_changed.emit(value)

## Perf integration (11-10): one line with the custom engine's switches as they stand, and what `--engine-set=` /
## `--meta-dynres=` set or refused (scripts/core/qc_env.gd).
static func engine_line() -> String:
	const QE := preload("res://scripts/core/qc_env.gd")
	var parts := PackedStringArray()
	for k: String in ["physics/3d/solver/qc_inline_group_max", "rendering/driver/threads/qc_wake_bytes",
			"rendering/limits/skeleton/qc_skip_unchanged_binds", QE.DYNRES_SETTING, "xr/openxr/extensions/meta/dynamic_resolution"]:
		parts.append("%s=%s" % [k.get_file(), str(ProjectSettings.get_setting(k, "unset"))])
	var line := "[game] engine: %s; set by arguments: %s" % [" ".join(parts), str(QE.engine_applied) if not QE.engine_applied.is_empty() else "nothing"]
	if not QE.engine_refused.is_empty():
		line += "; REFUSED: %s" % ", ".join(QE.engine_refused)
	return line

func _enter_tree() -> void:
	# GPU round 2 (11-05): `--qc-env=K=V,K2=V2` sets QC_* environment switches on a headset run (Android has no other way
	# to pass them), before the main scene's scripts load. A switch read by a script the Game autoload itself loads
	# earlier (its static vars) does not see it. Measurement only; only QC_ names are set
	# Main-thread round 2 (11-10): the QcEnv autoload (qc_env.gd, the first one) has set them already, before this
	# script and every class it names loaded; this pass sets the same values again and says them in the log.
	for a in OS.get_cmdline_user_args() + LaunchGuard.file_args():
		if a.begins_with("--qc-env="):
			for kv in a.trim_prefix("--qc-env=").split(",", false):
				var p := kv.split("=", true, 1)
				if p.size() == 2 and p[0].begins_with("QC_"):
					OS.set_environment(p[0], p[1])
					print("[game] env %s=%s (--qc-env)" % [p[0], p[1]])
	# the game's own log file first (file_log.gd; release builds have no logcat output), `--no-file-log` off
	FileLogger.install(OS.get_cmdline_user_args() + LaunchGuard.file_args())
	# perf integration (11-10): the engine's switches as this run has them (`--engine-set=`, `--meta-dynres=`: qc_env.gd
	# set them in its _init; "unset" = an engine without that patch, or a setting the engine defines at its first use)
	print(engine_line())
	# crash-loop guard (launch_guard.gd): the launch marker, before anything reads the arguments file
	LaunchGuard.start()
	# (the guard decided while the arguments were read, before the file log opened: its lines again, into the log)
	LaunchGuard.replay_log()
	# the loader threads' periodic [loader] line (loader_watch.gd: free roam load 10-28 (2))
	LoaderWatchScript.install()
	# memory round 10-31: QC_MEMTRACE=1 prints Godot's static memory every 0.5 s from a thread (the load's steps)
	if OS.get_environment("QC_MEMTRACE") == "1":
		MemStats.start_trace()
	var force_flat := false
	for arg in OS.get_cmdline_user_args():
		if arg == "--flat":
			force_flat = true
		elif arg.begins_with("--capture="):
			capture_name = arg.trim_prefix("--capture=")
			force_flat = true

	xr_interface = XRServer.find_interface("OpenXR")
	if not force_flat and xr_interface and xr_interface.is_initialized():
		is_xr = true
		get_viewport().use_xr = true
		# Quest 3 refresh is driven by the OpenXR runtime; 72 Hz is our locked target.
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
		print("[Game] XR mode, runtime: ", xr_interface.get_name())
	else:
		print("[Game] Desktop mode")
	_park_offscreen = not is_xr and OS.get_name() == "Windows" \
		and (not capture_name.is_empty() or "--offscreen" in OS.get_cmdline_user_args())
	set_process(_park_offscreen)
	if _park_offscreen:
		_park_window()
		# the window is re-centred when it is first shown, after _enter_tree:
		# park again one frame later and at 0.5 s / 2 s (the all-interiors pack
		# delays the first frame by several seconds)
		_park_window.call_deferred()
		for t in [0.5, 2.0]:
			get_tree().create_timer(t).timeout.connect(_park_window)
		get_window().visibility_changed.connect(_park_window)

## Captures and `--offscreen` runs keep the window off every monitor. Godot here ignores the
## `--position` launch flag (the window shows at the top-left about 10 s in), and the user's real-game
## reference captures are screen grabs, so any window on screen ends up in them. The window still
## renders while parked. Re-parked every frame, since streaming or a resize can move it back.
const PARK_AT := Vector2i(-30000, -30000)
var _park_offscreen := false

func _notification(what: int) -> void:
	# the headset may stop or kill the app after these: the log's buffered lines out first
	if what in [NOTIFICATION_WM_CLOSE_REQUEST, NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_APPLICATION_FOCUS_OUT,
			NOTIFICATION_PREDELETE, NOTIFICATION_CRASH, NOTIFICATION_OS_MEMORY_WARNING] and FileLogger.instance != null:
		if what == NOTIFICATION_OS_MEMORY_WARNING:
			print("[game] OS memory warning")
		# (at the Game node's end: the writer thread joined, so the engine never frees a running thread)
		FileLogger.instance.call("stop" if what == NOTIFICATION_PREDELETE else "flush")

func _process(_delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	if DisplayServer.window_get_position() != PARK_AT:
		_park_window()
		FrameProbe.add("game.park", Time.get_ticks_usec() - t0)
	else:
		FrameProbe.add("game.park_check", Time.get_ticks_usec() - t0)

func _park_window() -> void:
	DisplayServer.window_set_position(PARK_AT)
