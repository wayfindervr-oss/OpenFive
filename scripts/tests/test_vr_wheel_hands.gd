extends SceneTree
## Hands on the wheel (VrWheelGrip): the cases live in vr_wheel_hands_cases.gd, loaded once the autoloads are in (the
## vehicle scripts reach the Game autoload through the combat scripts, which a --script entry's own parse does not see:
## on 830d06d this file failed to compile, "Identifier not found: Game").
## QC_TEST_ONLY=tailgater,bagger limits the models.
## Run: Godot --headless --path . --script res://scripts/tests/test_vr_wheel_hands.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/vr_wheel_hands_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	quit(1 if fails > 0 else 0)
