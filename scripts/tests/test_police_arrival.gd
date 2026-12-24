extends SceneTree
## Police arrival round (11-04), the 11-04 headset video: cars stopped dead, officers appeared outside at once, two
## came through a shed's wall on the Del Perro Pier deck. Headless checks (PoliceArrival, police_arrival_cases.gd):
##   * the arrival's speed profile on a point-mass car: a visible slow-down under the brake, stopped at the stop point
##     (no dead stop, no overshoot);
##   * an officer steered around a synthetic shed (a box in its way to the target): never inside it, gets there;
##     the old straight line passes through it;
##   * officers keep apart (separation);
##   * the seats' exit plans of police3 (needs the export: skipped without it): the driver's veh@std@ds@enter_exit
##     and the front passenger's veh@std@ps@enter_exit, their doors, get_out ending beside each door.
## Run: Godot --headless --path . --script res://scripts/tests/test_police_arrival.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/police_arrival_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
