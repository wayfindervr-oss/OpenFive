extends SceneTree
## Headless checks of the Frame Pacing option (scripts/core/frame_lock.gd): the arguments, the refresh rate it asks
## for, the engine settings it writes (no XR here: the rate it will ask for) and the menu row's arguments.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_frame_lock.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

## (run on the first frame: quitting from _init crashes the headless exit)
func _process(_delta: float) -> bool:
	var none := PackedStringArray(["--world=quest"])
	var l45 := PackedStringArray(["--world=quest", "--frame-lock=45"])
	var l36 := PackedStringArray(["--frame-lock=36"])
	check(FrameLock.wanted(none) == 0 and FrameLock.wanted(PackedStringArray(["--frame-lock=50"])) == 0, "off without (or with a bad) --frame-lock")
	check(FrameLock.wanted(l45) == 45 and FrameLock.wanted(l36) == 36, "45 / 36 read")
	check(RefreshRate.wanted(none) == 72.0 and RefreshRate.wanted(PackedStringArray(["--refresh-60"])) == 60.0, "refresh unchanged when off")
	check(RefreshRate.wanted(l45) == 90.0 and RefreshRate.wanted(l36) == 72.0, "45 -> 90 Hz, 36 -> 72 Hz")
	check(RefreshRate.wanted(PackedStringArray(["--refresh-60", "--frame-lock=45"])) == 90.0, "the lock wins over --refresh-60")
	FrameLock.apply(l45)
	check(int(ProjectSettings.get_setting(FrameLock.SET_INTERVAL, 0)) == 2 * int(1.0e9 / 90.0)
		and int(ProjectSettings.get_setting(FrameLock.SET_PERIOD, 0)) == int(1.0e9 / 90.0), "45: two 90 Hz vsyncs")
	check(Engine.max_fps == 0, "the engine pacer leaves max_fps alone")
	FrameLock.apply(l36)
	check(int(ProjectSettings.get_setting(FrameLock.SET_INTERVAL, 0)) == 2 * int(1.0e9 / 72.0), "36: two 72 Hz vsyncs")
	FrameLock.apply(none)
	check(int(ProjectSettings.get_setting(FrameLock.SET_INTERVAL, 1)) == 0 and int(ProjectSettings.get_setting(FrameLock.SET_PERIOD, 1)) == 0, "off: both 0")
	FrameLock.apply(PackedStringArray(["--frame-lock=45", FrameLock.ARG_PACER_MAXFPS]))
	check(Engine.max_fps == 45 and int(ProjectSettings.get_setting(FrameLock.SET_INTERVAL, 1)) == 0, "maxfps pacer: max_fps 45, the engine's off")
	FrameLock.apply(none)
	check(Engine.max_fps == 0, "maxfps pacer off again")
	check(FrameLock.row_of(none) == 0 and FrameLock.row_of(l45) == 1 and FrameLock.row_of(l36) == 2, "menu rows")
	check(FrameLock.arg_of_row(0).is_empty() and FrameLock.arg_of_row(1) == PackedStringArray(["--frame-lock=45"])
		and FrameLock.arg_of_row(2) == PackedStringArray(["--frame-lock=36"]), "row arguments")
	var p = (load("res://scripts/ui/quest_prefs.gd") as GDScript).new()
	p.args = PackedStringArray(["--world=quest", "--frame-lock=36"])
	check(p.engine_default("QC_PREF_FRAME_PACING", 0) == 2, "prefs: the row shows the argument")
	var d = p.defaults_of({"QC_PREF_FRAME_PACING": 0})
	check(int(d["QC_PREF_FRAME_PACING"]) == 0, "prefs: Restore Defaults = Off")
	print("frame lock tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)
	return true
