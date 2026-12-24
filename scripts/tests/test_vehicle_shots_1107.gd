extends SceneTree
## Playtest 11-07 evening: a car under fire catches fire and explodes, bullet holes on the visible body, lamps shot
## out (vehicle_shots_1107_cases.gd; real data, skipped without it).
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_shots_1107.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/vehicle_shots_1107_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
