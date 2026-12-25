extends SceneTree
## Ragdolls on bullet hits, a blast, a fall and a knock-down (Jolt trial 12-08), measured on whichever physics engine
## the project runs (an override.cfg with [physics] 3d/physics_engine="Jolt Physics" for Jolt: tools/jolt_trial.ps1).
## The cases live in ragdoll_hits_cases.gd (loaded once the autoloads are in). QC_TEST_ONLY=burst,corpse,... picks.
## Skips without the ped / ragdoll / weapon data.
## Run: Godot --headless --path . --script res://scripts/tests/test_ragdoll_hits.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/ragdoll_hits_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
