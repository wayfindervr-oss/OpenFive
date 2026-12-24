extends SceneTree
## The 11-07 playtest fixes, synthetic (no game data): the death camera (control locked, the view over the body, the
## rig frozen, given back at the respawn), the hit indicator's envelope and sides, the desktop overlay pass built.
## Run: Godot --headless --path . --script res://scripts/tests/test_flow_1107.gd

## (preloaded: the new classes are not in this worktree's class cache until an import)
const DeathCam := preload("res://scripts/combat/death_camera.gd")
const Overlay := preload("res://scripts/combat/damage_overlay.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

class FakeRig extends Node3D:
	var head: Node3D
	var body = null
	var frozen := false

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	# --- the death camera
	FrontendState.death_lock = false
	var rig := FakeRig.new()
	rig.head = Node3D.new()
	rig.add_child(rig.head)
	root.add_child(rig)
	rig.global_position = Vector3(10, 0, 5)
	rig.head.position = Vector3(0.1, 1.7, 0.0)
	await process_frame
	var cam := DeathCam.new()
	cam.player = rig
	cam.start("wasted")
	check(cam.active() and FrontendState.death_lock and FrontendState.gameplay_input_blocked(), "wasted: the player's control taken at once")
	cam._at_black()
	var focus := rig.global_position + Vector3.UP   # (no body: the rig's own place before the move)
	check(rig.frozen and cam.placed, "at black: the rig held in the air (no gravity)")
	var hp := rig.head.global_position
	check(hp.y > 3.5 and Vector2(hp.x - 10.1, hp.z - 5.0).length() > 1.5, "the view above and back from where the player stood (%s)" % hp)
	var fwd := -rig.head.global_basis.z
	var to := Vector3(10.1, 1.7, 5.0) - hp
	to.y = 0.0
	fwd.y = 0.0
	check(fwd.normalized().dot(to.normalized()) > 0.95, "turned (about UP only) so the gaze heading faces the body")
	check(absf(rig.head.global_basis.y.dot(Vector3.UP) - 1.0) < 1e-4, "the horizon level")
	var vp := DeathCam.view_point(Vector3.ZERO, 0.0)
	check(absf(vp.y - DeathCam.UP_M) < 1e-4 and absf(vp.z - DeathCam.BACK_M) < 1e-4, "the view point: UP_M up, BACK_M behind the body's heading")
	cam.stop()
	check(not rig.frozen and not cam.placed and FrontendState.death_lock, "the respawn: the rig free, the control still off until the fade in")
	DeathCam.release_control()
	check(not FrontendState.gameplay_input_blocked(), "the respawn's fade in: the control back")
	OS.set_environment("QC_OLD_DEATH", "1")
	var c2 := DeathCam.new()
	c2.player = rig
	c2.start("busted")
	check(not c2.active() and not FrontendState.death_lock, "QC_OLD_DEATH=1: no camera, no lock (as before)")
	OS.set_environment("QC_OLD_DEATH", "")
	# --- the hit indicator
	var p := Overlay.DEFAULTS
	check(Overlay.envelope(0.0, p) == 0.0 and absf(Overlay.envelope(50.0, p) - 0.5) < 1e-4, "the hit fades in (ramp up)")
	check(Overlay.envelope(200.0, p) == 1.0, "held")
	check(Overlay.envelope(100.0 + 350.0 + 125.0, p) == 0.5 and Overlay.envelope(2000.0, p) == 0.0, "then fades out")
	var f := Vector3.FORWARD
	check(absf(Overlay.screen_angle(f, Vector3.FORWARD)) < 1e-4, "a hit from ahead: the top edge")
	check(absf(Overlay.screen_angle(f, Vector3.RIGHT) - PI * 0.5) < 1e-4, "from the right: the right edge")
	check(absf(Overlay.screen_angle(f, Vector3.LEFT) + PI * 0.5) < 1e-4, "from the left: the left edge")
	check(absf(absf(Overlay.screen_angle(f, Vector3.BACK)) - PI) < 1e-4, "from behind: the bottom edge")
	var ov := Overlay.new()
	ov.player = rig
	root.add_child(ov)
	ov.on_hit(10.0, rig.head.global_position + Vector3(3, 0, 0))
	await process_frame
	check(ov.hits.size() == 1 and ov._rect != null and ov._mat != null, "a hit: the overlay pass built (desktop: a canvas pass)")
	OS.set_environment("QC_OLD_DAMAGE_OVERLAY", "1")
	ov.on_hit(10.0, Vector3.INF)
	check(ov.hits.size() == 1, "QC_OLD_DAMAGE_OVERLAY=1: no new hit")
	OS.set_environment("QC_OLD_DAMAGE_OVERLAY", "")
	var df: GDScript = load("res://scripts/combat/death_flow.gd")
	check(df != null and df.can_instantiate(), "DeathFlow compiles with the camera")
	# --- the respawn: the view (the head's room-scale offset) over the site's point, not the rig's origin (11-07 evening)
	var flow = df.new()
	root.add_child(flow)
	rig.head.position = Vector3(0.6, 1.7, -0.3)
	rig.rotation.y = 1.1   # (as the death camera left it)
	flow.player = rig
	var site := {"kind": "hospital", "name": "TEST", "pos": [100.0, 200.0, 30.0], "rot": [0, 0, 0], "exit": [104.0, 202.0, 30.0, 45.0]}
	flow._place(site)
	var want := Vector3(104.0, 30.0, -202.0)
	var hv := rig.head.global_position
	check(Vector2(hv.x - want.x, hv.z - want.z).length() < 0.01 and absf(rad_to_deg(rig.rotation.y) - 45.0) < 0.01,
		"the respawn: the view over the site's point (%.3f m off), facing its heading" % Vector2(hv.x - want.x, hv.z - want.z).length())
	OS.set_environment("QC_OLD_RESPAWN_SAFE", "1")
	flow._place(site)
	check(rig.global_position.distance_to(want) < 0.01, "QC_OLD_RESPAWN_SAFE=1: the rig's origin there (before)")
	OS.set_environment("QC_OLD_RESPAWN_SAFE", "")
	check(df.respawn_trouble(null, Vector3.ZERO, Vector3.ZERO) == "", "no world: nothing to check")
	flow.queue_free()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
