extends SceneTree
## Who a shot person belongs to, from the hit to the hand-back (round 3, 12-24): shot_react_states.gd's cases, headless.
## Run: Godot --headless --path . --fixed-fps 72 --script res://scripts/tests/test_shot_react_states.gd
## QC_SR_ONLY=<case,case>; QC_SR_PEOPLE=<n>: the long run's people (200).

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/shot_react_states.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
