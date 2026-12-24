extends SceneTree
## Vehicle effects round (11-05): headless checks of the sirens' lamps / rotation / spot and the wheels' skid marks and
## tyre smoke (SirenLights, vehicle_wheel_fx.gd); the cases are in vehicle_fx_1105_cases.gd (loaded at run time, after
## the autoloads).
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_fx_1105.gd  [QC_TEST_MODEL=<car>]

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/vehicle_fx_1105_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
