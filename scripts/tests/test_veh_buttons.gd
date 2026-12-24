extends SceneTree
## Controls round 12-01 (the user's vehicle buttons: B gets in / out, A seated the handbrake, X seated the drive-by gun,
## the weapon wheel seated with the pistols and SMGs only; VehButtons). Headless, on a flat floor with a tailgater:
##   * the bindings: right B gets in and out, right A and left X no longer do (and with QC_OLD_VEH_BUTTONS they do);
##     B with the weapon wheel / the phone / the shop up is theirs;
##   * seated, the right A (the test pad's "a") is the handbrake, the right grip ("rgrip") no longer;
##   * seated, left X raises and lowers the drive-by gun (right B does not); the right grip held opens the weapon wheel
##     with only the seat's drive-by weapons selectable (the pistol and SMG segments), a pick of an unselectable one is
##     refused, a pistol / SMG pick is the drive-by gun;
##   * a drive-by shot fires from the vehicle (past its own body, into a target beside it);
##   * the submersible's ascend on the pad's X.
## The cases live in veh_buttons_cases.gd, loaded once the autoloads are in (as test_driveby.gd).
## Run: Godot --headless --path . --script res://scripts/tests/test_veh_buttons.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/veh_buttons_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
