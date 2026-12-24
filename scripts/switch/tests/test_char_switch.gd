extends SceneTree
## Headless checks of the optional Character switching mode in free roam (scripts/switch/; user-approved 2026-10-27,
## off by default; FORMATS "Optional modes (not 1:1)" > "Character switching in free roam" and "Character switch round
## 10-27"). Free roam's own boot (the game's scripts) on a stand-in rig:
##   1. Off (the default): the game's wheel opens but offers no one else, holding it to Franklin switches nobody;
##   2. On: the story state the switch scripts read is set; the wheel offers Franklin and Trevor;
##   3. Michael -> Franklin -> Trevor -> Michael -> Franklin through the game's wheel (INPUT_CHARACTER_WHEEL held, the
##      wheel stick): each switch is the scripts' (player_controller_b's START_PLAYER_SWITCH, the target placed in one
##      of their timetable scenes); switching back finds each character where they were, with their own health, rig
##      weapons (carried, ammo, the drawn one and its clip), special meter, VR body and phone (iFruit / Badger / Facade);
##   4. Off again: the new game's state is back, the wheel offers no one else;
##   5. the controls: a tap of the left Y is the phone, a hold the wheel (the right stick picks), the desktop's Left Alt.
## Run: Godot --headless --path . --script res://scripts/switch/tests/test_char_switch.gd
## Skips without the native VM or the game's scripts (gamedata/scripts).

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	# (loaded now: the scripts it pulls in compile once the autoloads exist)
	var cases: RefCounted = load("res://scripts/switch/tests/char_switch_cases.gd").new()
	var fails: int = cases.run(self)
	print("[test_char_switch] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)
