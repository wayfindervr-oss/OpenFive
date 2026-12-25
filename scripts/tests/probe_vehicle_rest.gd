extends SceneTree
## Which vehicles come to rest (GtaVehicle._rest_tick) left alone with the handbrake on, on the flat and on a slope:
## the ones that do not, with their speeds. Run: Godot --headless --path . --script res://scripts/tests/probe_vehicle_rest.gd
## [-- --models=bus,taxi] [--slope=6]

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: RefCounted = load("res://scripts/tests/probe_vehicle_rest_cases.gd").new()
	await cases.run(self)
	cases = null
	quit(0)
