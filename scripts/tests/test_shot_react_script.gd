extends SceneTree
## Mission characters (ScriptPed) being shot: the contracts the game's scripts hold us to (shot reactions for missions,
## 12-24). The set is shot_react_script_cases.gd, written before the work and kept fixed.
## Run: Godot --headless --fixed-fps 72 --path . --script res://scripts/tests/test_shot_react_script.gd
##   QC_SRS_ONLY=dead,live ... picks groups; QC_OLD_SHOT_REACT_SCRIPT=1 (or QC_OLD_SHOT_REACT=1): the clips of 0.1; the
##   same contracts hold, the checks that ask for a body are left out.

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var s: Node = load("res://scripts/tests/shot_react_script_cases.gd").new()
	root.add_child(s)
	var fails: int = await s.run()
	print("FAILS: ", fails)
	quit(1 if fails > 0 else 0)
