extends SceneTree
## The faults a review found in the mission characters' shot reactions (12-24), a case each: shot_react_script_faults.gd.
## Run: Godot --headless --fixed-fps 72 --path . --script res://scripts/tests/test_shot_react_script_faults.gd   (QC_SRS_ONLY=name,...)

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var s: Node = load("res://scripts/tests/shot_react_script_faults.gd").new()
	root.add_child(s)
	var fails: int = await s.run_faults()
	print("FAILS: ", fails)
	quit(1 if fails > 0 else 0)
