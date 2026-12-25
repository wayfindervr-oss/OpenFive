extends SceneTree
## Headless checks (12-24): a sound played once never leaves a looping player behind (one_shot_loops_1224_cases.gd).
## Run: Godot --headless --path . --script res://scripts/tests/test_one_shot_loops_1224.gd

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var cases: RefCounted = (load("res://scripts/tests/one_shot_loops_1224_cases.gd") as GDScript).new()
	quit(1 if await cases.run(self) > 0 else 0)
