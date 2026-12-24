extends SceneTree
## Doors round 11-30: the main thread's cost of the door physics (VehicleDoors), headless on a flat floor; the body is
## vehicle_doors_bench_cases.gd (loaded at run time, after the autoloads).
##  1. "closed": 16 tailgaters driving at ~12 m/s with every door shut (the traffic's case) for 10 s: the mean and p95
##     frame time (one physics tick a frame at --fixed-fps 72). Run once with QC_OLD_DOORS=1 and once without: the two
##     should match (a shut door costs nothing: no node, no per-tick work).
##  2. "open" (doors on only): parked cars with both front doors left open (asleep after 0.5 s) and cars driving off
##     with their driver's door open: VehicleDoors' own time per door per tick, awake and asleep.
## Run: Godot --headless --path . --fixed-fps 72 --script res://scripts/tests/bench_vehicle_doors.gd
## Prints [bench] lines.

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var b: Node = load("res://scripts/tests/vehicle_doors_bench_cases.gd").new()
	root.add_child(b)
	await b.call("run")
	quit(0)
