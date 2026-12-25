extends SceneTree
## Long sessions, round 2 (12-24; FORMATS "Long sessions"): the engines and vehicles a session leaves behind, counted.
##  * a vehicle nobody drives sleeps where it stands (its physics steps stop) and wakes for a contact, a velocity, the
##    throttle, a move and the player; where its ground streamed out it stays, instead of falling for ever;
##  * a car left on the move switches its engine off once it has stopped;
##  * a car the player left goes when it is out of range and view (the last one later), never a script's or the
##    player's own;
##  * at most ENGINES_MAX engines synthesise, none out of earshot, none parked; one that comes near again has no ignition;
##  * the minute lines name them.
## Needs gamedata/vehicles/tailgater and the engine banks (skipped without).
## Run: Godot --headless --path . --script res://scripts/tests/test_long_session_vehicles.gd
## (QC_OLD_VEHICLE_REST=1, QC_OLD_VEHICLE_UPKEEP=1, QC_OLD_ENGINE_CAP=1 and QC_OLD_PARKED_ENGINES=1 each fail)


func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	# (loaded at run time: a parse-time reference compiles the game scripts before the autoloads exist)
	var cases: RefCounted = load("res://scripts/tests/long_session_vehicles_cases.gd").new()
	var fails: int = await cases.run(self)
	cases = null
	quit(0 if fails == 0 else 1)
