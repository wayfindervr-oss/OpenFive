extends SceneTree
## Boats round 11-04 (headless): the cases live in boats_cases.gd, loaded once the autoloads are in (the vehicle
## scripts reach the Game autoload, which a --script entry's own parse does not see).
## Run: Godot --headless --path . --script res://scripts/tests/test_boats.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/boats_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	quit(1 if fails > 0 else 0)
