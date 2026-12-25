extends SceneTree
## Headless checks of the 12-24 session's smaller freezes, each once as before (its QC_OLD_* switch) and once as now,
## counting the work done in the frame, not timing it. The cases: small_freezes_1224_cases.gd (loaded once the autoloads
## are in, as test_police_response.gd). The radio wheel and the menu's movies need gamedata/ui and skip without it.
## Run: Godot --headless --path . --script res://scripts/tests/test_small_freezes_1224.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/small_freezes_1224_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("[test_small_freezes_1224] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)
