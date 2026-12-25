extends SceneTree
## How people react to being shot, in numbers (shot reactions round 12-24): the fixed test set of shot_react_cases.gd,
## run the same way on the code before the round (QC_OLD_SHOT_REACT=1, or a checkout of 9bbe915e with these two files)
## and after it, on either physics engine (override.cfg `physics/3d/physics_engine`).
## Run: Godot --headless --fixed-fps 72 --path . --script res://scripts/tests/test_shot_react.gd
##   QC_SR_ONLY=matrix,burst,fighter ... picks groups; QC_SR_CASE=chest/pistol/stand/live one matrix case

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var s: Node = load("res://scripts/tests/shot_react_cases.gd").new()
	root.add_child(s)
	var fails: int = await s.run()
	print("FAILS: ", fails)
	quit(1 if fails > 0 else 0)
