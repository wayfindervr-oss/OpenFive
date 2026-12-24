extends Node
## The cases of test_police_round2.gd (see there).

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func run() -> int:
	_rails_join()
	_goal_lane()
	await _leg()
	_speeds()
	_handbrake()
	_skid()
	_clips()
	await _shuffle()
	return fails

## Two lanes meeting at a junction 5 m apart across the road (a lane offset): the old placement jumps the gap, the
## path runs on without a jump.
func _rails_join() -> void:
	var a := PackedVector3Array([Vector3(0, 0, 0), Vector3(3.5, 0, -40.0)])
	var b := PackedVector3Array([Vector3(0, 0, -40.0), Vector3(3.5, 0, -80.0)])
	var path := PoliceApproach.route_path(a, b, [0, 1])
	var total := PoliceApproach.length(path)
	var worst := 0.0
	var prev := PoliceApproach.point(path, 0.0)
	var d := 0.0
	while d < total:
		d += 0.5
		var p := PoliceApproach.point(path, d)
		worst = maxf(worst, p.distance_to(prev))
		prev = p
	check(worst < 0.51, "the path's points 0.5 m apart along it are never more than 0.51 m apart (worst %.2f m)" % worst)
	var old_jump := b[0].distance_to(a[1])
	check(old_jump > 2.5, "the old rails: lane 0 ends %.1f m from where lane 1 starts (the jump)" % old_jump)
	var h0 := PoliceApproach.heading(path, 39.0)
	var h1 := PoliceApproach.heading(path, 41.0)
	check(rad_to_deg(h0.angle_to(h1)) < 15.0, "the heading turns smoothly over the join (%.1f deg in 2 m)" % rad_to_deg(h0.angle_to(h1)))
	var near := PoliceApproach.project(path, Vector3(3.6, 0, -60.0), PoliceApproach.segment(path, 50.0))
	check(absf(PoliceApproach.point(path, near).z + 60.0) < 0.5, "the projection finds the car's place along the path (z %.2f)" % PoliceApproach.point(path, near).z)
	var cut := PoliceApproach.route_path(a, b, [0, 1], 0.5)
	check(absf(PoliceApproach.point(cut, PoliceApproach.length(cut)).z + 60.0) < 0.01, "the goal's share cuts the last lane (ends at z %.2f)" % PoliceApproach.point(cut, PoliceApproach.length(cut)).z)

## A lane passing 12 m from the target whose end is 60 m away, and a short lane whose end is 30 m away.
func _goal_lane() -> void:
	var a := PackedVector3Array([Vector3(-60, 0, 12), Vector3(0, 0, 30)])
	var b := PackedVector3Array([Vector3(60, 0, 12), Vector3(0, 0, 50)])
	var g := PoliceApproach.goal_lane(a, b, PackedInt32Array([0, 1]), Vector3.ZERO)
	check(int(g[0]) == 0 and absf(float(g[1]) - 0.5) < 0.01 and absf(float(g[2]) - 12.0) < 0.01,
		"the goal is the lane point nearest the target (lane %d at %.2f, %.1f m), not the nearest lane end (30 m)" % [g[0], g[1], g[2]])

## The leg over a synthetic plaza: a floor with a 0.15 m kerb (climbed), a wall (stops one step short of it), a drop
## off the floor's edge (stops); a 0.6 m step stops it.
func _leg() -> void:
	var w := Node3D.new()
	add_child(w)
	_box(w, Vector3(0, -0.1, 0), Vector3(40, 0.2, 80))              # the floor: z -40 .. 40
	_box(w, Vector3(0, 0.075, -5), Vector3(40, 0.15, 70))           # the pavement over a kerb from z 30 on
	await get_tree().physics_frame
	await get_tree().physics_frame
	var space := get_viewport().world_3d.direct_space_state
	var ex: Array[RID] = []
	var from := Vector3(0, 0, 36)
	# open: to CLOSE_M from the target
	var leg := PoliceApproach.plan_leg(space, from, Vector3(0, 0, 0), [], ex)
	var e := leg[leg.size() - 1] if not leg.is_empty() else from
	check(not leg.is_empty() and absf(Vector3(e.x, 0, e.z).length() - PoliceApproach.CLOSE_M) < 0.6,
		"over the kerb onto the plaza: the leg ends %.1f m from the target (CLOSE_M %.0f)" % [Vector3(e.x, 0, e.z).length(), PoliceApproach.CLOSE_M])
	check(not leg.is_empty() and absf(e.y - 0.15) < 0.02, "its points lie on the pavement (y %.2f)" % e.y)
	# a wall across the way at z 20
	var wall := _box(w, Vector3(0, 1.5, 20), Vector3(40, 3, 0.5))
	await get_tree().physics_frame
	leg = PoliceApproach.plan_leg(space, from, Vector3(0, 0, 0), [], ex)
	e = leg[leg.size() - 1] if not leg.is_empty() else from
	check(not leg.is_empty() and e.z > 20.25 + PoliceApproach.CAR_HALF.z and e.z < 28.0,
		"a wall across the way: the leg stops short of it, a step back (its end z %.1f, the wall's face 20.25)" % e.z)
	# round the wall's end along a walk route
	wall.global_position = Vector3(-8, 1.5, 20)
	var wb := (wall.get_child(0) as CollisionShape3D).shape as BoxShape3D
	wb.size = Vector3(24, 3, 0.5)
	await get_tree().physics_frame
	leg = PoliceApproach.plan_leg(space, from, Vector3(0, 0, 0), [Vector3(0, 0, 36), Vector3(10, 0, 26), Vector3(10, 0, 14), Vector3(0, 0, 0)], ex)
	e = leg[leg.size() - 1] if not leg.is_empty() else from
	check(not leg.is_empty() and Vector3(e.x, 0, e.z).length() < PoliceApproach.CLOSE_M + 0.6,
		"the straight way shut, round it by the walk route: ends %.1f m from the target" % Vector3(e.x, 0, e.z).length())
	wall.queue_free()
	await get_tree().physics_frame
	# the floor's edge: no ground past z -40
	leg = PoliceApproach.plan_leg(space, Vector3(0, 0, -20), Vector3(0, 0, -70), [], ex)
	e = leg[leg.size() - 1] if not leg.is_empty() else Vector3(0, 0, -20)
	check(e.z > -40.0, "off the floor's edge: stops on it (z %.1f)" % e.z)
	# a 0.6 m step
	_box(w, Vector3(0, 0.3, -32), Vector3(40, 0.6, 16))
	await get_tree().physics_frame
	leg = PoliceApproach.plan_leg(space, Vector3(0, 0, -10), Vector3(0, 0, -45), [], ex)
	e = leg[leg.size() - 1] if not leg.is_empty() else Vector3(0, 0, -10)
	check(e.z > -24.0 and e.y < 0.3, "a 0.6 m step: not climbed (z %.1f, y %.2f)" % [e.z, e.y])
	w.queue_free()

func _box(parent: Node3D, at: Vector3, size: Vector3) -> StaticBody3D:
	var sb := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var b := BoxShape3D.new()
	b.size = size
	cs.shape = b
	sb.add_child(cs)
	parent.add_child(sb)
	sb.global_position = at
	return sb

func _speeds() -> void:
	check(absf(PoliceApproach.speed_to(25.0, 0.0, 7.0, 6.0) - 6.0) < 0.01 and PoliceApproach.speed_to(25.0, 500.0, 7.0, 6.0) == 25.0,
		"the corner's speed: CORNER_V at the turn, the pursuit speed far from it")
	var a := PackedVector3Array([Vector3(0, 0, 0)])
	var b := PackedVector3Array([Vector3(0, 0, -30)])
	var path := PoliceApproach.with_leg(PoliceApproach.route_path(a, b, [0]), PackedVector3Array([Vector3(2, 0, -30), Vector3(4, 0, -30), Vector3(6, 0, -30)]))
	check(absf(PoliceApproach.turn_at(path, 1) - 90.0) < 0.5 and int(path["leg_from"]) == 1 and (path["lane"] as PackedInt32Array)[1] == -1,
		"the leg joins at a 90 deg turn (%.1f), its segments off the lanes" % PoliceApproach.turn_at(path, 1))
	var c := PoliceApproach.cut(path, 22.0)
	check(absf(PoliceApproach.length(c) - 22.0) < 0.01 and (c["lane"] as PackedInt32Array).size() == (c["pts"] as PackedVector3Array).size() - 1,
		"the path cut LEG_BACK_M before its end for the leg's start (%.2f m, %d segments)" % [PoliceApproach.length(c), (c["lane"] as PackedInt32Array).size()])

func _handbrake() -> void:
	var c: Array = PoliceApproach.hb_controls(0.2, 10.0, 15.0, 1)
	check(float(c[0]) == 1.0 and bool(c[2]) and not bool(c[3]), "the swing: the wheel over, the handbrake on")
	c = PoliceApproach.hb_controls(0.6, PoliceApproach.HB_YAW + 1.0, 8.0, -1)
	check(float(c[0]) == 0.0 and not bool(c[2]) and bool(c[3]), "swung HB_YAW: the wheel straight, the handbrake off")
	check(PoliceApproach.hb_controls(PoliceApproach.HB_MAX_S + 0.01, 20.0, 10.0, 1)[3], "the swing ends after HB_MAX_S whatever the yaw")
	check(PoliceApproach.after_swing_brake(5.0, 1.0) == 1.0 and PoliceApproach.after_swing_brake(5.0, 30.0) < 0.1 + 0.06,
		"after the swing the brake is what the stop still needs (%.2f near, %.2f far)" % [PoliceApproach.after_swing_brake(5.0, 1.0), PoliceApproach.after_swing_brake(5.0, 30.0)])

func _skid() -> void:
	check(PoliceApproach.skid_levels(1.0, 5.0, 8.0, 1.0, 0.5) == Vector2.ZERO, "at rest on the handbrake: no squeal")
	check(PoliceApproach.skid_levels(0.0, 0.0, 8.0, 1.0, 15.0).x > 0.9, "a hard stop (8 m/s^2 at 15 m/s): the squeal (%.2f)" % PoliceApproach.skid_levels(0.0, 0.0, 8.0, 1.0, 15.0).x)
	check(PoliceApproach.skid_levels(0.1, 0.5, 2.0, 0.3, 15.0) == Vector2.ZERO, "a gentle stop with a little slip: none")
	check(PoliceApproach.skid_levels(0.8, 0.0, 0.0, 0.0, 17.0) == Vector2.ZERO, "slip off the brakes (a ramp, a bump): none")
	check(PoliceApproach.skid_levels(0.0, 6.0, 0.0, 0.0, 12.0).y > 0.6, "sliding sideways 6 m/s: the side skid (%.2f)" % PoliceApproach.skid_levels(0.0, 6.0, 0.0, 0.0, 12.0).y)

## The game's clips the round plays (skipped without the export): each seat's heavy_brake in its base dictionary; the
## driver's shuffle_seat ending where the passenger's get_out starts.
func _clips() -> void:
	var ds := PoliceArrival.clip("veh@std@ds@base", "heavy_brake")
	var ps := PoliceArrival.clip("veh@std@ps@base", "heavy_brake")
	var sh := PoliceArrival.clip("veh@std@ds@enter_exit", "shuffle_seat")
	var out := PoliceArrival.clip("veh@std@ps@enter_exit", "get_out")
	if ds == null or ps == null or sh == null or out == null:
		print("skip the clips (no gamedata/anims export)")
		return
	check(ds.length > 1.0 and ps.length > 1.0, "heavy_brake for both seats (%.2f / %.2f s)" % [ds.length, ps.length])
	var end := PoliceArrival.mover(sh, sh.length).origin
	var start := PoliceArrival.mover(out, 0.0).origin
	check(end.distance_to(start) < 0.02, "the driver's shuffle_seat ends on the passenger's seat, where its get_out starts (%.3f m)" % end.distance_to(start))
	check(PoliceArrival.mover(sh, 0.0).origin.x < 0.0 and end.x > 0.0, "it crosses from the driver's side to the passenger's")
	var seated := Transform3D(Basis(), Vector3(-0.445, 0.5, 0))
	var across := PoliceArrival.clip_end(seated, sh)
	var out_end := PoliceArrival.clip_end(across, out).origin
	check(out_end.x > 1.2, "after the shuffle the officer gets out on the passenger's side (x %.2f)" % out_end.x)

## police3 with a wall along the driver's side: the driver shuffles (1); both sides walled: it does not (-1); open: 0.
func _shuffle() -> void:
	var sh := PoliceArrival.clip("veh@std@ds@enter_exit", "shuffle_seat")
	if sh == null or not FileAccess.file_exists("res://gamedata/vehicles/police3/vehicle.json"):
		print("skip the shuffle (no export)")
		return
	var car := GtaVehicle.new()
	add_child(car)
	if not car.spawn("police3"):
		print("skip the shuffle (police3 did not spawn)")
		car.queue_free()
		return
	car.freeze = true
	car.global_transform = Transform3D(Basis(), Vector3(0, 0.6, 0))
	var w := Node3D.new()
	add_child(w)
	_box(w, Vector3(0, -0.1, 0), Vector3(30, 0.2, 30))
	await get_tree().physics_frame
	await get_tree().physics_frame
	var space := get_viewport().world_3d.direct_space_state
	var ex: Array[RID] = [car.get_rid()]
	var p0 := PoliceArrival.plan(car, 0)
	var p1 := PoliceArrival.plan(car, 1)
	var seated := car.global_transform * PoliceArrival.seated_local(car, p0, 1.0)
	var out := PoliceArrival.clip(str(p0["exit"]), "get_out")
	var ps_out := PoliceArrival.clip(str(p1["exit"]), "get_out")
	var open := PoliceArrival.shuffle_wanted(space, seated, out, sh, ps_out, ex)
	check(open == 0, "police3 in the open: the driver gets out of its own door (%d)" % open)
	var hx: float = car.hull_min.x if "hull_min" in car else -1.0
	_box(w, Vector3(hx - 0.5, 1.2, 0), Vector3(0.4, 2.4, 8))   # a wall 0.3 m off the driver's flank
	await get_tree().physics_frame
	var left := PoliceArrival.shuffle_wanted(space, seated, out, sh, ps_out, ex)
	check(left == 1, "a wall along the driver's door (x %.2f): it shuffles across to the passenger's (%d)" % [hx - 0.3, left])
	var hx2: float = car.hull_max.x if "hull_max" in car else 1.0
	_box(w, Vector3(hx2 + 0.5, 1.2, 0), Vector3(0.4, 2.4, 8))
	await get_tree().physics_frame
	var both := PoliceArrival.shuffle_wanted(space, seated, out, sh, ps_out, ex)
	check(both == -1, "walled on both sides: no shuffle (%d)" % both)
	car.queue_free()
	w.queue_free()
