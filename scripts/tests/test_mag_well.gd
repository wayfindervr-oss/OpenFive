extends SceneTree
## The 11-07 playtest ("for pistols it's almost impossible to reload due to the positioning in the hand"): the
## magazine is now taken at the magwell's mouth under the grip (PhysicalReloadRig.well / mouth_capture / well_depth),
## not at its seated top inside the frame above the grip. Synthetic geometry only (no game data needed):
##   * a pistol-like well (the seat 2.3 cm up in the frame, the grip's bottom 7.6 cm down, the grip raked 13 deg): the
##     mouth is at the grip's bottom, ~10 cm down the raked line;
##   * a rifle-like well (the magazine mostly outside the receiver): a shallow mouth just under the seat;
##   * taken: 6 cm under the grip on its line, 10 cm to the side of the mouth, anywhere up the well to the seat, the
##     held magazine 60 deg off the well's line;
##   * not taken: 15 cm from the well, above the gun (past the seat), 80 deg off the line;
##   * the two-stage ease: to the mouth, then up the well onto the seat.
## Run: Godot --headless --path . --script res://scripts/tests/test_mag_well.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var R := PhysicalReloadRig
	# a pistol: the magazine's top seats at (-0.054, 0.023) in the frame; its body hangs down the raked grip
	var seat := Vector3(-0.054, 0.023, 0.0)
	var down := Vector3(-0.011, -0.048, 0.0).normalized()
	var depth := R.well_depth(seat, down, -0.076, 0.115)
	check(absf(depth - 0.1016) < 0.002, "pistol: the well is %.3f m deep (seat to the grip's bottom down the rake)" % depth)
	var mouth := seat + down * depth
	check(absf(mouth.y - (-0.076)) < 1e-3, "pistol: the mouth at the grip's bottom (y %.3f)" % mouth.y)
	var up := -down
	check(R.mouth_capture(mouth - up * 0.06, up, mouth, up, depth), "taken 6 cm under the grip on its line")
	check(R.mouth_capture(mouth + Vector3(0, 0, 0.10), up, mouth, up, depth), "taken 10 cm beside the mouth")
	check(R.mouth_capture(mouth + up * depth * 0.5 + Vector3(0, 0, 0.05), up, mouth, up, depth), "taken half way up the well (5 cm off)")
	check(R.mouth_capture(mouth - up * 0.03, up.rotated(Vector3.BACK, deg_to_rad(60.0)), mouth, up, depth), "taken 60 deg off the well's line")
	check(not R.mouth_capture(mouth - up * 0.15, up, mouth, up, depth), "not taken 15 cm under the grip")
	check(not R.mouth_capture(seat + up * 0.08, up, mouth, up, depth), "not taken from above the gun (8 cm past the seat)")
	check(not R.mouth_capture(mouth - up * 0.03, up.rotated(Vector3.BACK, deg_to_rad(80.0)), mouth, up, depth), "not taken 80 deg off the line")
	# a rifle: the magazine sticks out of the receiver: a shallow well
	var rd := R.well_depth(Vector3(0.037, -0.005, 0.0), Vector3(0.1, -0.99, 0.0).normalized(), -0.03, 0.15)
	check(rd > 0.01 and rd < 0.04, "rifle: a shallow well (%.3f m): taken just under the receiver as before" % rd)
	check(R.well_depth(Vector3.ZERO, Vector3.FORWARD, -0.05, 0.1) == R.MOUTH_DEPTH_MIN, "a well that does not go down: the seat is its mouth")
	# the ease: through the mouth, then up the well
	var a := Transform3D(Basis(Vector3.BACK, 0.8), mouth - up * 0.08 + Vector3(0.05, 0, 0))
	var v := Transform3D(Basis(), mouth)
	var b := Transform3D(Basis(), seat)
	var mid := R._ease(a, v, 1.0)
	check(mid.origin.is_equal_approx(mouth) and mid.basis.is_equal_approx(Basis()), "the ease reaches the mouth on the well's line")
	var top := R._ease(v, b, 0.5)
	var off := (top.origin - mouth) - up * (top.origin - mouth).dot(up)
	check(off.length() < 1e-4, "then goes straight up the well")
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
