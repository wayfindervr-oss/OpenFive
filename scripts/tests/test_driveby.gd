extends SceneTree
## Combat round 10-27: the player's drive-by ("aim a gun while driving, as in GTA V"). Headless checks:
##   * the seats' drive-by data (driveby.json from vehiclelayouts.meta): a car's driver may use the one-handed group
##     (pistols, micro SMG ...) but not two-handed guns; a bike's rider adds the sawn-off; the standard sweep;
##   * the drive-by throttle on the left stick;
##   * PlayerWeapons seated in a tailgater: right B draws the seat's allowed gun (a carbine in hand gives way to the
##     pistol), shows it, switches the driver's controls, its shots skip the car's own body; B again puts it away;
##     getting out ends it.
## The cases live in driveby_cases.gd, loaded once the autoloads are in (as test_world_physics.gd).
## Skips the parts whose data is not exported. Run: Godot --headless --path . --script res://scripts/tests/test_driveby.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/driveby_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
