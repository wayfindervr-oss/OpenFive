extends SceneTree
## Headless checks of the crash-loop guard and the defensive argument values
## (scripts/core/launch_guard.gd). Synthetic: scratch files under user://.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_launch_guard.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _write(p: String, s: String) -> void:
	var f := FileAccess.open(p, FileAccess.WRITE)
	f.store_string(s)
	f.close()

func _rm(p: String) -> void:
	if FileAccess.file_exists(p):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(p))

func _init() -> void:
	var marker := "user://test_lg.marker"
	var args := "user://test_lg_args.txt"
	var cfg := "user://test_lg_prefs.cfg"
	for p in [marker, args, args + ".crashed", cfg]:
		_rm(p)
	LaunchGuard.MARKER_OVERRIDE = marker
	LaunchGuard.ARGS_OVERRIDE = args
	LaunchGuard.CFG_OVERRIDE = cfg
	var menu_line := "--world=quest --vehicles --quality=fast --msaa=0 --far=2000 --render-scale=1.000 --shadow-filter=1 --dist-scale=0.1 --pop-density=0.1 --no-spacewarp"
	_write(args, menu_line)
	var c := ConfigFile.new()
	c.set_value("prefs", "QC_PREF_SPACEWARP", 0)
	c.set_value("prefs", "PREF_GFX_POST_FX", 0)
	c.set_value("prefs", "PREF_SFX_VOLUME", 4)
	c.save(cfg)

	# 1: a clean launch keeps every argument and writes the marker (the old preset name "fast" read as "normal")
	LaunchGuard.reset_for_test()
	var a := LaunchGuard.file_args()
	var migrated := menu_line.replace("--quality=fast", "--quality=normal") + " " + Quality.PRESET_NAMES_ARG
	check(" ".join(a) == migrated and LaunchGuard.strikes == 0, "clean launch: arguments as written, old preset name migrated (%s)" % " ".join(a))
	check(FileAccess.file_exists(marker), "clean launch: marker written")
	LaunchGuard.clear()
	check(not FileAccess.file_exists(marker), "loaded: marker cleared")

	# 2: a launch that crashed before the world was in -> the next drops the menu's settings, keeps the preset
	var now_ms := int(Time.get_unix_time_from_system() * 1000.0)
	LaunchGuard.reset_for_test()
	LaunchGuard.file_args()   # (crashes: no clear)
	LaunchGuard.reset_for_test()
	LaunchGuard.EXIT_OVERRIDE = {"reason": 5, "status": 0, "importance": 100, "time_ms": now_ms}
	a = LaunchGuard.file_args()
	check(LaunchGuard.strikes == 1, "after a failed launch: 1 strike")
	check(" ".join(a) == "--world=quest --vehicles --quality=normal " + Quality.PRESET_NAMES_ARG, "1 strike: menu arguments dropped, preset kept (%s)" % " ".join(a))
	check(FileAccess.get_file_as_string(args) == "--world=quest --vehicles --quality=fast", "1 strike: file rewritten")
	check(FileAccess.get_file_as_string(args + ".crashed") == menu_line, "1 strike: original kept")
	c = ConfigFile.new()
	c.load(cfg)
	check(not c.has_section_key("prefs", "QC_PREF_SPACEWARP") and c.has_section_key("prefs", "PREF_GFX_POST_FX")
		and c.has_section_key("prefs", "PREF_SFX_VOLUME"), "1 strike: menu rows of the dropped settings cleared, others kept")

	# 3: still crashing -> the preset goes too
	LaunchGuard.reset_for_test()
	a = LaunchGuard.file_args()
	check(LaunchGuard.strikes == 2 and " ".join(a) == "--world=quest --vehicles", "2 strikes: preset dropped (%s)" % " ".join(a))
	LaunchGuard.clear()
	LaunchGuard.reset_for_test()
	LaunchGuard.EXIT_OVERRIDE = {}
	LaunchGuard.file_args()
	check(LaunchGuard.strikes == 0, "a good launch resets the count")
	LaunchGuard.clear()

	# preset names: an old file's "low" (the menu's High) and a new file's "low" (Low, marked)
	for case in [["--world=quest --quality=low", "high"], ["--world=quest --quality=low " + Quality.PRESET_NAMES_ARG, "low"],
			["--quality=high", "ultra"], [Quality.PRESET_NAMES_ARG + " --quality=high", "high"], ["--quality=very_low", "very_low"]]:
		_write(args, case[0])
		LaunchGuard.reset_for_test()
		a = LaunchGuard.file_args()
		check(Quality.preset_from(a) == case[1] and Quality.PRESET_NAMES_ARG in a, "preset names: '%s' -> %s" % [case[0], case[1]])
		LaunchGuard.clear()
	_rm(marker)

	# memory round 3 (10-31) / 11-01: the system's exit record of the launch that left the marker
	var line := "--world=quest --quality=normal --pop-density=0.5 --no-spacewarp --shadow-atlas=2048"
	var now := int(Time.get_unix_time_from_system())
	# [record, heartbeat seconds before the death (-1: no heartbeat), strike?, what]
	var cases := [
		[{"reason": 3, "status": 0, "importance": 100, "description": "lmk"}, 5, false, "low-memory kill in front"],
		[{"reason": 3, "status": 0, "importance": 400, "description": "lmk"}, 100, false, "11-01: low-memory kill while cached (procState 19)"],
		[{}, 5, false, "no exit record"],
		[{"reason": 5, "status": 0, "importance": 400}, 5, false, "native crash while cached"],
		[{"reason": 9, "status": 0, "importance": 100}, 5, false, "excessive resources"],
		[{"reason": 13, "status": 0, "importance": 100}, 5, false, "other"],
		[{"reason": 11, "status": 0, "importance": 100}, 3, false, "user stop while the load still drew"],
		[{"reason": 2, "status": 9, "importance": 100}, 3, false, "SIGKILL while the load still drew"],
		[{"reason": 11, "status": 0, "importance": 100}, -1, false, "user stop, no heartbeat"],
		[{"reason": 5, "status": 0, "importance": 100}, 5, true, "native crash"],
		[{"reason": 4, "status": 0, "importance": 100}, 5, true, "Java crash"],
		[{"reason": 6, "status": 0, "importance": 100}, 5, true, "ANR"],
		[{"reason": 7, "status": 0, "importance": 100}, 5, true, "initialization failure"],
		[{"reason": 2, "status": 11, "importance": 100}, 5, true, "SIGSEGV"],
		[{"reason": 2, "status": 6, "importance": 125}, 5, true, "SIGABRT"],
		[{"reason": 11, "status": 0, "importance": 100}, 60, true, "user stop after a 60 s hang"],
		[{"reason": 10, "status": 0, "importance": 100}, 31, true, "user requested after a 31 s hang"],
		[{"reason": 2, "status": 9, "importance": 100}, 45, true, "SIGKILL after a 45 s hang"],
	]
	for cs in cases:
		LaunchGuard.reset_for_test()
		LaunchGuard.EXIT_OVERRIDE = {}
		_write(args, line)
		_rm(marker)
		var beat_ago: int = cs[1]
		_write(marker, ("1\n%d" % (now - beat_ago)) if beat_ago >= 0 else "1")
		var rec: Dictionary = (cs[0] as Dictionary).duplicate()
		if not rec.is_empty():
			rec["time_ms"] = now * 1000
		LaunchGuard.EXIT_OVERRIDE = rec
		a = LaunchGuard.file_args()
		var struck := LaunchGuard.strikes == 1 and not "--pop-density=0.5" in a and not "--shadow-atlas=2048" in a
		var kept := LaunchGuard.strikes == 0 and "--pop-density=0.5" in a and "--shadow-atlas=2048" in a \
			and "--no-spacewarp" in a and FileAccess.get_file_as_string(args) == line
		check(struck if cs[2] else kept, "%s: %s (strikes %d, %s)" % [cs[3], "a strike" if cs[2] else "no strike, the menu's settings kept",
			LaunchGuard.strikes, " ".join(a)])
		LaunchGuard.clear()
	check(LaunchGuard.strike_reason({"reason": 3, "importance": 100}, 0) == "", "strike_reason: low memory is never one")
	# a kill after the world was in (cleared): never a strike, whatever the reason
	LaunchGuard.reset_for_test()
	LaunchGuard.EXIT_OVERRIDE = {}
	_write(args, line)
	LaunchGuard.file_args()
	LaunchGuard.clear()
	LaunchGuard.reset_for_test()
	LaunchGuard.EXIT_OVERRIDE = {"reason": 2, "status": 11, "importance": 100, "time_ms": now * 1000}
	a = LaunchGuard.file_args()
	check(LaunchGuard.strikes == 0 and "--pop-density=0.5" in a, "crashed after the world was in: no strike")
	LaunchGuard.clear()
	# the guard's decision reaches the session log: its lines kept, said again once (replay_log)
	LaunchGuard.reset_for_test()
	LaunchGuard.EXIT_OVERRIDE = {"reason": 3, "status": 0, "importance": 400, "time_ms": now * 1000}
	_write(marker, "1\n%d" % now)
	LaunchGuard.file_args()
	var said := " | ".join(LaunchGuard._lines)
	check("decision: no strike" in said and "low memory" in said and "arguments from" in said, "the decision is kept for the log (%s)" % said)
	LaunchGuard.replay_log()
	check(LaunchGuard._lines.is_empty() and LaunchGuard._replayed, "replayed once")
	LaunchGuard.clear()
	LaunchGuard.reset_for_test()
	LaunchGuard.EXIT_OVERRIDE = {}
	LaunchGuard.file_args()
	check("decision: no strike (the previous launch finished" in " | ".join(LaunchGuard._lines), "a clean start says so too")
	# the heartbeat: connected to the frames, and moves the marker's time on while loading
	_write(marker, "1\n100")
	LaunchGuard._beat_last = 0
	LaunchGuard._beat()
	var mk := FileAccess.get_file_as_string(marker).split("\n")
	check(mk.size() == 2 and int(mk[0]) == 1 and absi(int(mk[1]) - int(Time.get_unix_time_from_system())) <= 2, "heartbeat writes the time (%s)" % ",".join(mk))
	LaunchGuard.clear()
	_rm(marker)

	# defensive values
	var v := PackedStringArray(["--render-scale=abc", "--far=-5", "--msaa=3", "--shadow-atlas=99999", "--dist-scale=nan", "--fxaa=1"])
	check(LaunchGuard.num(v, "--render-scale=", 0.7, 0.5, 2.5) == 0.7, "render scale: junk -> preset value")
	check(LaunchGuard.num(PackedStringArray(["--render-scale=9"]), "--render-scale=", 0.7, 0.5, 2.5) == 2.5, "render scale: clamped")
	check(LaunchGuard.num(v, "--far=", 6000.0, 0.0, 20000.0) == 0.0, "far: negative clamped to 0 (= data's own)")
	check(LaunchGuard.num(v, "--dist-scale=", 0.3, 0.1, 1.0) == 0.3, "dist scale: nan ignored")
	check(LaunchGuard.choice(v, "--msaa=", [0, 2, 4, 8], -1) == -1, "msaa: 3 ignored")
	check(LaunchGuard.choice(v, "--shadow-atlas=", [1024, 2048, 4096], 0) == 0, "shadow atlas: 99999 ignored")
	check(LaunchGuard.choice(v, "--fxaa=", [0, 1], -1) == 1, "fxaa: 1 read")
	check(LaunchGuard.choice(v, "--missing=", [0, 1], -1) == -1, "missing: fallback")

	for p in [marker, args, args + ".crashed", cfg]:
		_rm(p)
	_done = true

var _done := false

## (the main loop is there from the first frame: the heartbeat's frame hook is checked here)
func _process(_delta: float) -> bool:
	if not _done:
		return false
	LaunchGuard._beat_on = false
	LaunchGuard._beat_start()
	check(process_frame.is_connected(LaunchGuard._beat), "heartbeat on the frames")
	print("launch guard tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)
	return true
