extends SceneTree
## Headless checks of the start picker's rules (scripts/ui/start_picker.gd): which launch arguments
## show or skip it, and the remembered choice (scratch file under user://). The picker in the running
## game (shown before the world, countdown into free roam, story rows starting the ScriptHost) is
## checked by the capture scripts/capture/start_picker_check.gd.
## Run: Godot --headless --path . --script res://scripts/ui/tests/test_start_picker.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _initialize() -> void:
	var cfg := "user://test_start_picker.cfg"
	if FileAccess.file_exists(cfg):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(cfg))
	StartPicker.CFG_OVERRIDE = cfg
	# launch arguments
	check(StartPicker.forced_mode(PackedStringArray(["--scripts", "--world=quest"])) == "story", "--scripts starts the story")
	check(StartPicker.forced_mode(PackedStringArray(["--story-start=armenian2"])) == "story", "--story-start= starts the story")
	check(StartPicker.forced_mode(PackedStringArray(["--no-picker"])) == "free", "--no-picker skips to free roam")
	check(StartPicker.forced_mode(PackedStringArray(["--capture=quest_bench"])) == "free", "--capture= skips the picker")
	check(StartPicker.forced_mode(PackedStringArray(), "quit_after_load") == "free", "a running capture skips the picker")
	check(StartPicker.forced_mode(PackedStringArray(["--world=quest", "--quality=normal"])) == "", "a plain launch shows the picker")
	check(StartPicker.forced_mode(PackedStringArray(["--world=quest", "--quality=high", Quality.PRESET_NAMES_ARG])) == "",
		"the menu's preset and its names marker show the picker")
	check(StartPicker.forced_mode(Quality.migrate_args(PackedStringArray(["--world=quest", "--quality=fast"]))) == "",
		"an old preset name (migrated) shows the picker")
	check(StartPicker.forced_mode(PackedStringArray(["--picker", "--capture=start_picker_check"])) == "", "--picker shows it during a capture")
	# the world: the shipped app loads the game world without any arguments (12-22: it came up empty for a new player)
	check(StartPicker.quest_world_wanted(PackedStringArray(), true), "shipped app, no arguments: the game world")
	check(StartPicker.quest_world_wanted(PackedStringArray(["--quality=normal"]), true), "shipped app, the menu's arguments only: the game world")
	check(not StartPicker.quest_world_wanted(PackedStringArray(["--world=none"]), true), "--world=none: the placeholder")
	check(StartPicker.quest_world_wanted(PackedStringArray(["--world=quest"]), false), "--world=quest on the desktop")
	check(not StartPicker.quest_world_wanted(PackedStringArray(["--world-menu"]), false), "desktop, no --world=: the placeholder")
	# remembered choice
	check(StartPicker.last_row() == StartPicker.FREE, "nothing stored: free roam highlighted")
	StartPicker.remember(StartPicker.REPO)
	check(StartPicker.last_row() == StartPicker.REPO, "story start remembered")
	StartPicker.remember(StartPicker.STORY)
	check(StartPicker.last_row() == StartPicker.STORY, "new game remembered")
	StartPicker.remember(StartPicker.FREE)
	check(StartPicker.last_row() == StartPicker.FREE, "free roam remembered")
	var bad := ConfigFile.new()
	bad.set_value("start", "mode", "nonsense")
	bad.save(cfg)
	check(StartPicker.last_row() == StartPicker.FREE, "unknown stored mode: free roam")
	StartPicker.CFG_OVERRIDE = "user://no_such_dir/x/start.cfg"
	StartPicker.remember(StartPicker.STORY)   # storage fails: a warning, no crash
	check(StartPicker.last_row() == StartPicker.FREE, "unwritable storage: free roam")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(cfg))
	# headset bugs 11-10 (2): in VR the countdown waits for a focused, settled session (hold_step)
	var p := StartPicker.new()
	p.auto_left = StartPicker.AUTO_S
	p.countdown_full = StartPicker.AUTO_S
	var held := 0
	for i in 72 * 3:   # 3 s not focused (the launch, the display's mode switches)
		if p.hold_step(1.0 / 72.0, false):
			held += 1
	check(held == 72 * 3 and is_equal_approx(p.auto_left, StartPicker.AUTO_S) and not p.counting, "not focused: the countdown waits, full")
	var steps := 0
	while p.hold_step(1.0 / 72.0, true) and steps < 1000:
		steps += 1
	check(p.counting and absf(steps / 72.0 - StartPicker.SETTLE_S) < 0.05, "focused: the countdown starts after SETTLE_S (%.2f s)" % (steps / 72.0))
	p.auto_left = 2.0   # (counted down part way)
	check(p.hold_step(1.0 / 72.0, false) and is_equal_approx(p.auto_left, StartPicker.AUTO_S) and not p.counting,
		"focus lost: held again, back to the full countdown")
	var q := StartPicker.new()
	q.auto_left = StartPicker.AUTO_S
	q.countdown_full = StartPicker.AUTO_S
	var t := 0.0
	while q.hold_step(0.5, false) and t < 200.0:
		t += 0.5
	check(q.counting and absf(t - StartPicker.HOLD_MAX_S) < 1.0, "never ready: counts down after HOLD_MAX_S (hands-free launch)")
	check(not q.hold_step(0.5, false), "never ready: once counting it keeps counting")
	p.free()
	q.free()
	print("start picker: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
