extends SceneTree
## Police round 2 (11-05): headless checks of PoliceApproach and the round's clips (police_round2_cases.gd):
##   * the route's polyline runs on through a junction's lane offset (the old rails jumped it), its heading smooth;
##   * the goal is the lane point nearest the target, not the nearest lane end;
##   * the leg off the lanes over a synthetic plaza: over a kerb, short of a wall, round it by a walk route, not off an
##     edge or up a 0.6 m step;
##   * the corner speed, the handbrake turn's controls, the skid levels;
##   * the clips (skipped without the export): heavy_brake for both seats, shuffle_seat into the passenger's get_out.
## Run: Godot --headless --path . --script res://scripts/tests/test_police_round2.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/police_round2_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
