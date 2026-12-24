extends SceneTree
## Hand pickup (optional mode 11-17: scripts/physics/hand_pickup.gd, BreakableProps' hand API). Headless, synthetic
## props layer (no game data), a flat floor, two proxy hands (Node3D with the "grip" meta, their transform the grip
## pose). The cases live in hand_pickup_cases.gd, loaded once the autoloads are in (HandPickup reaches Game).
## Run: Godot --headless --path . --script res://scripts/tests/test_hand_pickup.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/hand_pickup_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
