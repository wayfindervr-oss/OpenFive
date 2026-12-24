extends SceneTree
## World physics round (scripts/physics): cars hitting peds, the ragdolls, the breakable props. Headless, on a flat
## floor. The cases live in world_physics_cases.gd, loaded once the autoloads are in (the combat scripts the cases
## reach use the Game autoload, which a --script entry's own parse would not see yet).
## QC_TEST_ONLY=runover,pool,dodge,props picks cases. Skips the parts whose exported data is missing.
## Run: Godot --headless --path . --script res://scripts/tests/test_world_physics.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/world_physics_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
