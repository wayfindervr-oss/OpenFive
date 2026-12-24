extends SceneTree
## Doors round 11-30 (the user's 11-30 headset play: "open car doors don't interact with anything"), headless on a flat
## floor (VehicleDoors, VehicleDriver's door clips); the cases are in vehicle_doors_cases.gd (loaded at run time, after
## the autoloads):
##  * enter: the animated entry plays the layout's close clip (d_close_in: the standard car's own, the Stratum's and
##    the tow truck's from their clip sets' fallbacks) and the driver's door opens, then ends shut and latched;
##  * an open door on a car pulling away swings shut and latches; a door ajar under hard braking swings to its stop;
##  * an open door hit at its front edge by another car at low speed is pushed shut (latched, not broken);
##  * an open door hit from behind by another car breaks off: a loose part in the world, gone from the car;
##  * a walker (a ped's capsule) pushes an open door; QC_OLD_DOORS (VehicleDoors.enabled off): no door physics.
## Run: Godot --headless --path . --fixed-fps 72 --script res://scripts/tests/test_vehicle_doors.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/vehicle_doors_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
