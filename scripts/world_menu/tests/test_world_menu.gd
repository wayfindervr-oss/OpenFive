extends SceneTree
## Headless checks of the optional World menu (scripts/world_menu/world_menu.gd; user-approved 2026-10-26, off by
## default; FORMATS "Optional modes (not 1:1)" > "World menu"):
##  * Off (the default): the pause row reads Off, the combo, F8 and open_menu() reach nothing;
##  * the pause row On: written as --world-menu, applied live; the Display page carries the row;
##  * the combo (right grip held + left menu, not with the left grip), F8, closing; captures never see it;
##  * every page and every action's effect on a stand-in scene (weather, time, the cheats through CheatInput, the
##    player, vehicles: a real exported vehicle spawned, damaged, repaired, cleaned; travel to a named zone; densities,
##    animals, police);
##  * the mode Off again: everything it holds is released.
## Run: Godot --headless --path . --script res://scripts/world_menu/tests/test_world_menu.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	# (loaded now: the scripts it pulls in compile once the autoloads exist)
	var cases: RefCounted = load("res://scripts/world_menu/tests/world_menu_cases.gd").new()
	var fails: int = await cases.run(self)
	print("[test_world_menu] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)
