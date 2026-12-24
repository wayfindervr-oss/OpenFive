extends SceneTree
## Bouncing rigs (11-11; converter/FORMATS.md "Bouncing rigs and the tunnel (11-11)"): the rails pose of long vehicles.
## A synthetic road in a vertical plane (path nodes every 12-25 m: level, 6 % up, a crest to 6 % down, a dip to 4 % up,
## level) is driven on rails (TrafficPopulation._rails_advance + _place_calc, the game's own) by the game's pounder,
## packer, bus and asea at 25 m/s, at 45 fps, at 20 fps and at 20 fps with frames of 150-300 ms. The road is the path's
## own polyline, so the ground under any point is known exactly. Measured every frame, as scripts/capture/rig_bounce.gd
## measures the real traffic:
##   gap     the height of the body's wheel line (the wheels' lowest points at rest) above the road under the front axle
##           and under the rear axles' middle (m; 0 = standing on the road)
##   pitch   the body's pitch off the road's between the two axle points (deg)
## Checked (the new pose): every vehicle's worst |gap| <= GAP_TOL and worst pitch error <= PITCH_TOL at every frame rate,
## and the 20 fps runs within RATE_TOL / RATE_TOL_DEG of the 45 fps run. With QC_OLD_RAIL_AXLES=1 (the pose before) the
## same numbers are printed and the check is that the fault is there (the pounder's wheels over 0.3 m off the road).
## A late step (the traffic's thread without a core for a frame or more): at every placement of the 45 fps run the
## body is carried on for 0.1 / 0.25 / 0.4 / 0.5 s as TrafficPopulation._coast does, and its wheel line measured
## again: along the path (the new coast) within COAST_TOL of the road; in a straight line (QC_OLD_COAST_LINE=1, and
## always printed for comparison) the old figure.
## Run: Godot --headless --path . --script res://scripts/tests/test_rail_axles.gd

const GAP_TOL := 0.03        ## m
const PITCH_TOL := 0.3       ## deg
const RATE_TOL := 0.01       ## m: worst gap at 20 fps against 45 fps
const RATE_TOL_DEG := 0.1
const COAST_TOL := 0.12      ## m: the wheel line off the road while a late step's car is carried on (two chords for a path's corner)
const SPEED := 25.0
const MODELS := ["pounder", "packer", "bus", "asea"]

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## The road's nodes (x along the road = Godot -z, y up).
func _profile() -> PackedVector2Array:
	var pts := PackedVector2Array([Vector2(0, 10)])
	for sg in [[60.0, 0.0], [20.0, 0.06], [25.0, 0.06], [12.0, 0.0], [20.0, -0.06], [25.0, -0.06], [15.0, -0.01], [20.0, 0.04], [20.0, 0.04],
			[18.0, 0.0], [80.0, 0.0]]:
		var last := pts[pts.size() - 1]
		pts.append(Vector2(last.x + float(sg[0]), last.y + float(sg[0]) * float(sg[1])))
	return pts

func _road_y(pts: PackedVector2Array, x: float) -> float:
	for i in pts.size() - 1:
		if x <= pts[i + 1].x or i == pts.size() - 2:
			return lerpf(pts[i].y, pts[i + 1].y, (x - pts[i].x) / (pts[i + 1].x - pts[i].x))
	return pts[pts.size() - 1].y

## One drive: {gap, pitch} (the worst |gap| in m and pitch error in deg).
func _drive(tp: Node, TP: GDScript, car, pts: PackedVector2Array, dts: Callable) -> Dictionary:
	var ag = TP.Agent.new()
	ag.car = car
	ag.ride_h = tp._ride_height(car)
	ag.wb = absf(float(car.wheels[0]["pos"].z) - float(car.wheels[-1]["pos"].z))
	TP._set_axles(ag)
	var segs: Array = []
	for i in pts.size() - 1:
		segs.append({"a": Vector3(0.0, pts[i].y, -pts[i].x), "b": Vector3(0.0, pts[i + 1].y, -pts[i + 1].x), "lane": 0, "end_node": -1,
			"connector": false, "turn": 0.0})
	ag.segs = segs
	ag.s = 30.0
	ag.v = SPEED
	ag.yaw = 0.0
	ag.dist = 20.0
	var zf := -float(ag.ax_f)
	var zr := float(ag.ax_r)
	var worst_gap := 0.0
	var worst_pitch := 0.0
	var coast_new := 0.0
	var coast_line := 0.0
	var k := 0
	tp._place_calc(ag, 0.0)
	while true:
		var dt: float = dts.call(k)
		k += 1
		tp._rails_advance(ag, dt)
		tp._place_calc(ag, dt)
		var xf: Transform3D = ag.pl_xf
		if -xf.origin.z > pts[pts.size() - 1].x - 40.0:
			break
		var pf := xf * Vector3(0.0, -float(ag.ride_h), zf)
		var pr := xf * Vector3(0.0, -float(ag.ride_h), zr)
		var gf := _road_y(pts, -pf.z)
		var gr := _road_y(pts, -pr.z)
		worst_gap = maxf(worst_gap, maxf(absf(pf.y - gf), absf(pr.y - gr)))
		var fwd := -xf.basis.z
		var pitch := rad_to_deg(asin(clampf(fwd.y, -1.0, 1.0)))
		var gpitch := rad_to_deg(atan2(gf - gr, absf(pf.z - pr.z)))
		worst_pitch = maxf(worst_pitch, absf(pitch - gpitch))
		# a late step: carried on from this place
		if -xf.origin.z < pts[pts.size() - 1].x - 60.0:
			for age in [0.1, 0.25, 0.4, 0.5]:
				var line := xf
				line.origin += -xf.basis.z * float(ag.v) * age
				coast_line = maxf(coast_line, _wheel_gap(pts, line, float(ag.ride_h), zf, zr))
				if int(ag.pl_co_n) == 2:
					coast_new = maxf(coast_new, _wheel_gap(pts, TP._coast_pose(xf, ag.pl_co1, ag.pl_co2, age), float(ag.ride_h), zf, zr))
	return {"gap": worst_gap, "pitch": worst_pitch, "frames": k, "coast": coast_new, "coast_line": coast_line, "coast_on": int(ag.pl_co_n) == 2}

func _wheel_gap(pts: PackedVector2Array, xf: Transform3D, ride_h: float, zf: float, zr: float) -> float:
	var pf := xf * Vector3(0.0, -ride_h, zf)
	var pr := xf * Vector3(0.0, -ride_h, zr)
	return maxf(absf(pf.y - _road_y(pts, -pf.z)), absf(pr.y - _road_y(pts, -pr.z)))

func _run() -> void:
	for m in MODELS:
		if not FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % m):
			print("skip  (gamedata vehicles not exported: %s)" % m)
			quit(0)
			return
	var TP: GDScript = load("res://scripts/population/traffic_population.gd")
	var old := OS.get_environment("QC_OLD_RAIL_AXLES") == "1"
	TP.set("OLD_RAIL_AXLES", old)
	var old_coast := OS.get_environment("QC_OLD_COAST_LINE") == "1"
	TP.set("OLD_COAST_LINE", old_coast)
	var tp: Node = TP.new()
	root.add_child(tp)
	# a lane change on a slope (62 m long, 3.5 m sideways, 5.6 m down, as the 11-11 run's asea on the 9 % descent): the
	# step's points lie on the straight line between its ends in height (QC_OLD_STEP_HEIGHT=1: up to 0.16 x the drop off it)
	var old_step := OS.get_environment("QC_OLD_STEP_HEIGHT") == "1"
	TP.set("OLD_STEP_HEIGHT", old_step)
	var step: Array = tp._ease_step(Vector3(0.0, 30.0, 0.0), Vector3(0, 0, -1), Vector3(3.5, 24.4, -62.0), Vector3(0, 0, -1), 0, 0.0, 40)
	var off_line := 0.0
	for c in step:
		var q: Vector3 = c["b"]
		off_line = maxf(off_line, absf(q.y - lerpf(30.0, 24.4, -q.z / 62.0)))
	print("[rail_axles] a lane change over 62 m down 5.6 m: %d pieces, up to %.3f m off the road's line%s" % [step.size(), off_line,
		"  (old step)" if old_step else ""])
	if old_step:
		check(off_line > 0.5, "QC_OLD_STEP_HEIGHT=1: the lane change leaves the road by over 0.5 m (%.2f)" % off_line)
	else:
		check(step.size() >= 4 and off_line <= 0.01, "a lane change on a slope stays on the road's line (%.3f m)" % off_line)
	var pts := _profile()
	var rng := RandomNumberGenerator.new()
	var rates := {
		"45 fps": func(_k: int) -> float: return 1.0 / 45.0,
		"20 fps": func(_k: int) -> float: return 1.0 / 20.0,
		"20 fps + 150-300 ms frames": func(k: int) -> float: return rng.randf_range(0.15, 0.3) if k % 9 == 8 else 1.0 / 20.0,
	}
	for m in MODELS:
		var car = (load("res://scripts/vehicles/gta_vehicle.gd") as GDScript).new()
		root.add_child(car)
		car.spawn(m)
		car.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
		car.freeze = true
		car.set_physics_process(false)
		var res := {}
		for r in rates:
			rng.seed = 7
			res[r] = _drive(tp, TP, car, pts, rates[r])
			print("[rail_axles] %-8s %-27s worst gap %.3f m, worst pitch error %.2f deg (%d frames)%s" % [m, r, res[r]["gap"], res[r]["pitch"],
				res[r]["frames"], "  (old pose)" if old else ""])
		var c: Dictionary = res["45 fps"]
		print("[rail_axles] %-8s a late step's car carried on 0.1-0.5 s: wheels off the road by up to %.3f m in a straight line%s" % [m, c["coast_line"],
			(", %.3f m along the path" % c["coast"]) if c["coast_on"] else ""])
		if not old and not old_coast:
			check(bool(c["coast_on"]) and float(c["coast"]) <= COAST_TOL, "%s: a late step's car stays within %.2f m of the road (%.3f; a straight line: %.3f)" % [m,
				COAST_TOL, c["coast"], c["coast_line"]])
		elif not old:
			check(not bool(c["coast_on"]), "QC_OLD_COAST_LINE=1: no places ahead (the straight line)")
		if old:
			if m == "pounder":
				check(float(res["45 fps"]["gap"]) > 0.3, "old pose: the pounder's wheels over 0.3 m off the road (%.2f m)" % res["45 fps"]["gap"])
		else:
			for r in rates:
				check(float(res[r]["gap"]) <= GAP_TOL, "%s at %s: wheels within %.2f m of the road (%.3f)" % [m, r, GAP_TOL, res[r]["gap"]])
				check(float(res[r]["pitch"]) <= PITCH_TOL, "%s at %s: pitch within %.1f deg of the road's (%.2f)" % [m, r, PITCH_TOL, res[r]["pitch"]])
			for r in ["20 fps", "20 fps + 150-300 ms frames"]:
				check(absf(float(res[r]["gap"]) - float(res["45 fps"]["gap"])) <= RATE_TOL and absf(float(res[r]["pitch"]) - float(res["45 fps"]["pitch"])) <= RATE_TOL_DEG,
					"%s: %s within %.2f m / %.1f deg of 45 fps" % [m, r, RATE_TOL, RATE_TOL_DEG])
		car.queue_free()
	print("PASS" if fails == 0 else "FAIL (%d)" % fails)
	quit(1 if fails > 0 else 0)
