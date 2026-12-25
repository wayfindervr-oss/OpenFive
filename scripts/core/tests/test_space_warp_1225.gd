extends SceneTree
## Application SpaceWarp's switch (12-25; scripts/core/space_warp.gd): off on every preset; the menu row turns it on only on an
## engine whose motion-vector pass is right (the mark of engine patch 0036); no row and no effect without it; Frame Pacing's
## own lock stands back while it is chosen. Run: Godot --headless --path . --script res://scripts/core/tests/test_space_warp_1225.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	fails += 0 if cond else 1
	print("ok   " + what if cond else "FAIL: " + what)

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	var tmp := OS.get_user_data_dir().path_join("test_space_warp_1225")
	DirAccess.make_dir_recursive_absolute(tmp)
	QuestPrefs.CFG_OVERRIDE = tmp.path_join("prefs.cfg")
	QuestPrefs.ARGS_OVERRIDE = tmp.path_join("args.txt")
	var had := ProjectSettings.has_setting(SpaceWarp.MARK)
	var row := {"kind": "option", "pref": QuestPrefs.PREF_SPACEWARP, "item": {}}
	var on := PackedStringArray(["--spacewarp"])
	ProjectSettings.set_setting(SpaceWarp.MARK, null)
	check(not SpaceWarp.offered() and not SpaceWarp.wanted("normal", on), "an engine without the fix: never on")
	check(not GfxPauseMenu.row_shown(row), "... and no row")
	var p := QuestPrefs.get_prefs()
	p.values[QuestPrefs.PREF_SPACEWARP] = 1
	check(p.get_value(QuestPrefs.PREF_SPACEWARP) == 0, "... a stored On reads Off (the preset is not Custom for it)")
	ProjectSettings.set_setting(SpaceWarp.MARK, true)
	check(SpaceWarp.offered() and GfxPauseMenu.row_shown(row), "the fixed engine: the row is there")
	for q: String in Quality.ORDER:
		check(not SpaceWarp.wanted(q, PackedStringArray()), "off by default on %s" % q)
	check(SpaceWarp.wanted("normal", on), "the row's argument turns it on")
	check(not SpaceWarp.wanted("normal", PackedStringArray(["--spacewarp", "--no-spacewarp"])), "--no-spacewarp wins")
	FrameLock.fps = 45
	SpaceWarp.chosen = false
	FrameLock.sync()
	var lock := int(ProjectSettings.get_setting(FrameLock.SET_INTERVAL, 0))
	SpaceWarp.chosen = true
	FrameLock.sync()
	check(lock > 0 and int(ProjectSettings.get_setting(FrameLock.SET_INTERVAL, 0)) == 0, "Frame Pacing 45 @ 90 locks (%d ns), and not on top of SpaceWarp" % lock)
	SpaceWarp.chosen = false
	FrameLock.fps = 0
	FrameLock.sync()
	ProjectSettings.set_setting(SpaceWarp.MARK, true if had else null)
	print("FAILS: %d" % fails)
	quit(1 if fails else 0)
