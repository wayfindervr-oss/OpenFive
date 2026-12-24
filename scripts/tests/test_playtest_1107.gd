extends SceneTree
## 11-07 playtest fixes (synthetic, no game data): the wheel spray behind the wheels, the windscreen's zone.
## Run: Godot --headless --path . --script res://scripts/tests/test_playtest_1107.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	var cases: Node = load("res://scripts/tests/playtest_1107_cases.gd").new()
	root.add_child(cases)
	var fails: int = cases.call("run")
	# the real-data part (skipped without the export)
	var real: Node = load("res://scripts/tests/playtest_1107_real_cases.gd").new()
	root.add_child(real)
	fails += int(await real.call("run"))
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
