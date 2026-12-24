class_name PoliceApproach
extends RefCounted
## Police round 2 (11-05): where a responding unit drives to and how it gets there (converter/FORMATS.md "Police
## round 2 (11-05)"). Static helpers used by PoliceDispatch:
##   route path   the unit's lanes as one polyline: where a lane does not start where the one before ends (a junction's
##                lanes are offset across the road: the round 1 rails jumped 2.5-6.4 m there), the corner is cut over
##                a blend either side of it, so the rails move along a continuous line (QC_OLD_POLICE_RAILS=1: the
##                old lane-by-lane placement and its jumps)
##   goal         the lane point nearest the target (the projection onto the lane, not its end), searched out to
##                REACH_M (QC_OLD_POLICE_REACH=1: the nearest lane end within 80 m, else no unit at all)
##   leg          from the route's end off the lane network towards the target (pavements, plazas, the pier deck),
##                the line checked for ground and obstacles with the car's box (straight, else the walk network's
##                route), ending CLOSE_M short of the target or where the way is shut (QC_OLD_POLICE_CLOSE=1: the car
##                stops at the lane)
##   stop         over HB_MIN_V a share of the units stop with a handbrake turn (the car swings across, sliding),
##                the others brake hard in a line; the tyres squeal with the slide and the hard brake (the surface's
##                skid loops: PoliceTyres) (QC_OLD_POLICE_SKID=1: neither)

static var OLD_RAILS := OS.get_environment("QC_OLD_POLICE_RAILS") == "1"
static var OLD_CLOSE := OS.get_environment("QC_OLD_POLICE_CLOSE") == "1"
static var OLD_REACH := OS.get_environment("QC_OLD_POLICE_REACH") == "1"
static var OLD_SKID := OS.get_environment("QC_OLD_POLICE_SKID") == "1"
static var OLD_ENGINE := OS.get_environment("QC_OLD_POLICE_ENGINE") == "1"   ## (PoliceDispatch._unit_engines)

const REACH_M := [80.0, 160.0, 320.0, 640.0]   ## the goal lane is searched within these, nearest first
const CLOSE_M := 10.0         ## INFERRED: the leg ends this far from the target (the game's units pull up close)
const LEG_PLAN_M := 120.0     ## the leg is planned when the route's end is this close (its collision streamed in)
const LEG_BACK_M := 8.0       ## INFERRED: the leg leaves the route this far before its end (room for the turn)
const LEG_STEP := 2.0         ## the leg's line is checked every this
const LEG_UP_MAX := 0.35      ## a rise the car climbs between two checks (a kerb is 0.15-0.25 m)
const LEG_DOWN_MAX := 0.8     ## a drop it rolls off
const LEG_SPEED := 12.0       ## INFERRED: m/s at most off the lane network
const CORNER_V := 6.0         ## INFERRED: m/s at most into a turn of 60 deg or more (the leg's start)
const CAR_HALF := Vector3(1.3, 0.5, 2.6)   ## the box swept along the leg (police3: 2.0 x 5.0 m, and room either side)
const CAR_LIFT := 0.35        ## its bottom over the ground (kerbs and steps under it pass)
const JOIN_GAP := 0.3         ## a lane starting further than this from the one before's end is a corner to cut
const JOIN_BLEND := 6.0       ## the cut's length either side of the corner (at most half of each lane)
const GRID_SIDE_M := 0.9      ## the surface grid's leg: its side samples this far either side of the centre line
const GRID_UP_MAX := 0.5      ## one quantum of the grid (0.5 m): a ramp's steps pass, a bollard's top does not
const GRID_DOWN_MAX := 1.0
const HB_MIN_V := 11.0        ## INFERRED: a handbrake-turn stop from this speed up
const HB_CHANCE := 0.5        ## INFERRED: the share of units that stop so
const HB_MAX_S := 1.2         ## the swing lasts at most this
const HB_YAW := 65.0          ## deg: the swing ends when the car has turned this far
const HB_ROOM := 4.0          ## the side swung towards must be free this far
const HB_DECEL := 9.0         ## FITTED (the Legion run: 17 -> 5 m/s in 1.1 s of the swing): the swing's deceleration,
                              ## where it begins (its brake distance before the stop)

## The route as one polyline: {"pts": PackedVector3Array, "cum": PackedFloat32Array (length to each point),
## "lane": PackedInt32Array (each segment's lane: segment i runs pts[i] -> pts[i+1])}. `end_t`: the share of the
## last lane driven (the goal's projection; 1 = to its end).
static func route_path(lane_a: PackedVector3Array, lane_b: PackedVector3Array, lanes: Array, end_t := 1.0) -> Dictionary:
	var pts := PackedVector3Array()
	var lane := PackedInt32Array()
	for i in lanes.size():
		var l := int(lanes[i])
		var a := lane_a[l]
		var b := lane_b[l]
		if i == lanes.size() - 1:
			b = a.lerp(b, clampf(end_t, 0.0, 1.0))
		if pts.is_empty():
			pts.append(a)
		elif pts[pts.size() - 1].distance_to(a) > JOIN_GAP and not OLD_RAILS:
			# the corner: the previous lane's end pulled back, this one's start pushed on, joined straight
			var prev_a := pts[pts.size() - 2] if pts.size() >= 2 else pts[pts.size() - 1]
			var pe := pts[pts.size() - 1]
			var back := minf(JOIN_BLEND, pe.distance_to(prev_a) * 0.5)
			var on := minf(JOIN_BLEND, a.distance_to(b) * 0.5)
			pts[pts.size() - 1] = pe + (prev_a - pe).normalized() * back if back > 0.01 else pe
			a = a + (b - a).normalized() * on if on > 0.01 else a
			lane.append(l)
			pts.append(a)
		elif pts[pts.size() - 1].distance_to(a) > JOIN_GAP:
			lane.append(l)
			pts.append(a)
		lane.append(l)
		pts.append(b)
	return {"pts": pts, "cum": cumulate(pts), "lane": lane}

static func cumulate(pts: PackedVector3Array) -> PackedFloat32Array:
	var cum := PackedFloat32Array()
	var s := 0.0
	for i in pts.size():
		if i > 0:
			s += pts[i].distance_to(pts[i - 1])
		cum.append(s)
	return cum

static func length(path: Dictionary) -> float:
	var cum: PackedFloat32Array = path.get("cum", PackedFloat32Array())
	return cum[cum.size() - 1] if not cum.is_empty() else 0.0

## The segment holding arc length `d` (0 .. size - 2).
static func segment(path: Dictionary, d: float) -> int:
	var cum: PackedFloat32Array = path["cum"]
	if cum.size() < 2:
		return 0
	return clampi(cum.bsearch(d, true) - 1, 0, cum.size() - 2)

## The point at arc length `d` (past the end: on along the last segment).
static func point(path: Dictionary, d: float) -> Vector3:
	var pts: PackedVector3Array = path["pts"]
	var cum: PackedFloat32Array = path["cum"]
	if pts.size() == 1:
		return pts[0]
	var i := segment(path, d)
	var sl := maxf(cum[i + 1] - cum[i], 1e-4)
	if d > cum[cum.size() - 1]:
		return pts[i + 1] + (pts[i + 1] - pts[i]) / sl * (d - cum[cum.size() - 1])
	return pts[i].lerp(pts[i + 1], clampf((d - cum[i]) / sl, 0.0, 1.0))

## The flat heading at `d`: from the point `span` behind to the one `span` ahead (smooth through the corners).
static func heading(path: Dictionary, d: float, span := 2.5) -> Vector3:
	var h := point(path, d + span) - point(path, maxf(d - span, 0.0))
	h.y = 0.0
	return h.normalized() if h.length_squared() > 1e-6 else Vector3.FORWARD

## The arc length of the path point nearest `p`, searched from segment `from` over the next `span` segments.
static func project(path: Dictionary, p: Vector3, from: int, span := 4) -> float:
	var pts: PackedVector3Array = path["pts"]
	var cum: PackedFloat32Array = path["cum"]
	var best := INF
	var bd := cum[clampi(from, 0, cum.size() - 1)] if not cum.is_empty() else 0.0
	for i in range(maxi(from - 1, 0), mini(from + span, pts.size() - 1)):
		var a := pts[i]
		var ab := pts[i + 1] - a
		var t := clampf((p - a).dot(ab) / maxf(ab.length_squared(), 1e-6), 0.0, 1.0)
		var dd := (a + ab * t).distance_squared_to(p)
		if dd < best:
			best = dd
			bd = cum[i] + t * ab.length()
	return bd

## The lane whose nearest point is nearest `p` among `cand`: [lane, share along it, distance]; [-1, 1, INF] none.
static func goal_lane(lane_a: PackedVector3Array, lane_b: PackedVector3Array, cand: PackedInt32Array, p: Vector3) -> Array:
	var best := [-1, 1.0, INF]
	for l in cand:
		var a := lane_a[l]
		var ab := lane_b[l] - a
		var t := clampf((p - a).dot(ab) / maxf(ab.length_squared(), 1e-6), 0.0, 1.0)
		var d := (a + ab * t).distance_to(p)
		if d < float(best[2]):
			best = [l, t, d]
	return best

## The speed the car may have `d` m before a point it must pass at `v_end` (v^2 = v_end^2 + 2 a d), at most `cruise`.
static func speed_to(cruise: float, d: float, decel: float, v_end: float) -> float:
	return minf(cruise, sqrt(v_end * v_end + 2.0 * maxf(decel, 0.5) * maxf(d, 0.0)))

# -- the leg off the lane network ----------------------------------------------------------------------------------

static var _box: BoxShape3D
static var why := ""   ## (diagnostics: what ended the last clear_run)

static func _ground(space: PhysicsDirectSpaceState3D, p: Vector3, exclude: Array[RID]) -> float:
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 2.5, p + Vector3.DOWN * 4.0)
	q.exclude = exclude
	q.collision_mask = 1
	var hit := space.intersect_ray(q)
	if hit.is_empty() or hit["collider"] is GtaVehicle:
		return NAN
	return float((hit["position"] as Vector3).y)

## How far the car can go from `from` along the flat line to `to` (at most its length): every LEG_STEP the ground
## (no gap, no rise over LEG_UP_MAX, no drop over LEG_DOWN_MAX) and the car's box swept to it (CAR_LIFT over the
## ground) against the world. [the reach in m, the points on the ground every LEG_STEP].
static func clear_run(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3, exclude: Array[RID], grid := false) -> Array:
	if grid:
		return clear_run_grid(from, to)
	if _box == null:
		_box = BoxShape3D.new()
		_box.size = CAR_HALF * 2.0
	var flat := Vector3(to.x - from.x, 0.0, to.z - from.z)
	var total := flat.length()
	var pts: Array = []
	if total < 0.5:
		return [0.0, pts]
	var dir := flat / total
	var basis := Basis.looking_at(dir, Vector3.UP)
	var y := _ground(space, from, exclude)
	if is_nan(y):
		return [0.0, pts]
	var prev := Vector3(from.x, y, from.z)
	var done := 0.0
	while done < total - 0.01:
		var step := minf(LEG_STEP, total - done)
		var nxt := prev + dir * step
		var gy := _ground(space, Vector3(nxt.x, prev.y, nxt.z), exclude)
		if is_nan(gy) or gy - prev.y > LEG_UP_MAX or prev.y - gy > LEG_DOWN_MAX:
			why = "ground %.2f -> %.2f at %s" % [prev.y, gy, nxt]
			break
		nxt.y = gy
		var q := PhysicsShapeQueryParameters3D.new()
		q.shape = _box
		q.collision_mask = 1
		q.exclude = exclude
		var lift := Vector3.UP * (CAR_HALF.y + CAR_LIFT + maxf(gy - prev.y, 0.0))
		q.transform = Transform3D(basis, prev + lift)
		q.motion = nxt - prev
		var r := space.cast_motion(q)
		if r.size() >= 2 and float(r[0]) < 1.0:
			done += step * float(r[0])
			if OS.get_environment("QC_DBG") == "1":
				q.transform = Transform3D(basis, prev + lift + q.motion * minf(float(r[1]), 1.0))
				q.motion = Vector3.ZERO
				var info := space.get_rest_info(q)
				var c: Object = instance_from_id(int(info["collider_id"])) if not info.is_empty() else null
				why = "box at %s: %s" % [prev, (c as Node).get_path() if c is Node else "?"]
			break
		done += step
		prev = nxt
		pts.append(prev)
	return [done, pts]

## The map's own surface height under a Godot point (GtaSurfaces: the topmost upward-facing static collision of each
## 1 m cell, exported from the game's bounds for the footsteps; there everywhere, streamed or not), NAN none / not
## loaded yet.
static func surface_y(p: Vector3) -> float:
	return GtaSurfaces.height_at(p.x, -p.z)

## clear_run where the map's collision is not streamed in (the route's end far from the player: the pier's entrance
## is 160-170 m from it): the surface grid every 1 m under the car's centre line and its sides (GRID_SIDE_M); a step
## between two of them over GRID_UP_MAX (the grid's 0.5 m quanta: one) or a drop over GRID_DOWN_MAX ends it. What
## stands on the ground (a bollard, a wall, a tree's trunk) is a step in the grid; a thing thinner than a cell may be
## missed (the leg is checked again with the collision once it is in: PoliceDispatch._replan_leg).
static func clear_run_grid(from: Vector3, to: Vector3) -> Array:
	var flat := Vector3(to.x - from.x, 0.0, to.z - from.z)
	var total := flat.length()
	var pts: Array = []
	if total < 0.5:
		return [0.0, pts]
	var dir := flat / total
	var side := dir.cross(Vector3.UP) * GRID_SIDE_M
	var prev_y := surface_y(from)
	if is_nan(prev_y):
		return [0.0, pts]
	var done := 0.0
	var k := 0
	while done < total - 0.01:
		var step := minf(1.0, total - done)
		var c := from + dir * (done + step)
		var y := surface_y(c)
		var ok := not is_nan(y) and y - prev_y <= GRID_UP_MAX and prev_y - y <= GRID_DOWN_MAX
		if ok:
			for o in [side, -side]:
				var ys := surface_y(c + o)
				if is_nan(ys) or absf(ys - y) > GRID_UP_MAX:
					ok = false
		if not ok:
			why = "grid %.1f -> %.1f at %s" % [prev_y, y, c]
			break
		done += step
		prev_y = y
		k += 1
		if k % int(LEG_STEP) == 0 or done >= total - 0.01:
			pts.append(Vector3(c.x, y, c.z))
	return [done, pts]

## The leg from the route's end `from` towards `target`: straight when it gets there, else along `walk` (the walk
## network's route to the target, may be empty) as far as it is clear; whichever ends nearer the target.
## The points (ground heights) from the first step on, ending CLOSE_M short of the target at most; [] no leg.
static func plan_leg(space: PhysicsDirectSpaceState3D, from: Vector3, target: Vector3, walk: Array, exclude: Array[RID], grid := false) -> PackedVector3Array:
	var flat := Vector3(target.x - from.x, 0.0, target.z - from.z)
	var want := flat.length() - CLOSE_M
	var out := PackedVector3Array()
	if want < LEG_STEP:
		return out
	var end := from + flat.normalized() * want
	var straight: Array = clear_run(space, from, end, exclude, grid)
	var best: Array = straight[1]
	var best_left := _left(best, from, target)
	if float(straight[0]) < want - 0.5 and walk.size() >= 2:
		# along the walk network's route (its first point the node nearest the route's end), each leg checked
		var pts: Array = []
		var at := from
		for i in walk.size():
			var w: Vector3 = walk[i]
			if Vector3(w.x - at.x, 0.0, w.z - at.z).length() < 1.0:
				continue   # (the walk node at the route's end itself)
			var to_t := Vector3(target.x - w.x, 0.0, target.z - w.z).length()
			var aim := w
			if to_t < CLOSE_M:
				# (the last stretch: up to CLOSE_M short of the target)
				var back := Vector3(at.x - target.x, 0.0, at.z - target.z)
				if back.length() <= CLOSE_M:
					break
				aim = target + back.normalized() * CLOSE_M
			var run: Array = clear_run(space, at, aim, exclude, grid)
			pts.append_array(run[1])
			var seg_len := Vector3(aim.x - at.x, 0.0, aim.z - at.z).length()
			if float(run[0]) < seg_len - 0.5 or (run[1] as Array).is_empty():
				break
			at = (run[1] as Array)[-1]
			if aim != w:
				break
		if _left(pts, from, target) < best_left - 1.0:
			best = pts
	if _left(best, from, target) > CLOSE_M + 0.5 and not best.is_empty():
		# (shut short of the target: the stop one step back from what shuts it, not nose against it; the car's own
		# line cuts the corners a little)
		best = best.slice(0, best.size() - 1)
	for p in best:
		out.append(p)
	return out

static func _left(pts: Array, from: Vector3, target: Vector3) -> float:
	var e: Vector3 = pts[-1] if not pts.is_empty() else from
	return Vector3(target.x - e.x, 0.0, target.z - e.z).length()

## The path ending at arc length `d`.
static func cut(path: Dictionary, d: float) -> Dictionary:
	var seg := segment(path, d)
	var pts: PackedVector3Array = (path["pts"] as PackedVector3Array).slice(0, seg + 1)
	var lane: PackedInt32Array = (path["lane"] as PackedInt32Array).slice(0, seg + 1)
	var e := point(path, d)
	if pts[pts.size() - 1].distance_to(e) > 0.05:
		pts.append(e)
	else:
		lane = lane.slice(0, maxi(lane.size() - 1, 0))
	lane = lane.slice(0, pts.size() - 1)
	return {"pts": pts, "cum": cumulate(pts), "lane": lane}

## The path with the leg appended (its segments' lane -1).
static func with_leg(path: Dictionary, leg: PackedVector3Array) -> Dictionary:
	var pts: PackedVector3Array = (path["pts"] as PackedVector3Array).duplicate()
	var lane: PackedInt32Array = (path["lane"] as PackedInt32Array).duplicate()
	for p in leg:
		if pts[pts.size() - 1].distance_to(p) < 0.2:
			continue
		pts.append(p)
		lane.append(-1)
	return {"pts": pts, "cum": cumulate(pts), "lane": lane, "leg_from": (path["pts"] as PackedVector3Array).size() - 1}

## The turn (deg, flat) at the path's point `i` (between the segments into and out of it).
static func turn_at(path: Dictionary, i: int) -> float:
	var pts: PackedVector3Array = path["pts"]
	if i <= 0 or i >= pts.size() - 1:
		return 0.0
	var a := pts[i] - pts[i - 1]
	var b := pts[i + 1] - pts[i]
	a.y = 0.0
	b.y = 0.0
	if a.length_squared() < 1e-4 or b.length_squared() < 1e-4:
		return 0.0
	return rad_to_deg(a.angle_to(b))

# -- the stop: the handbrake turn --------------------------------------------------------------------------------------

## The controls of a handbrake-turn stop at time `t` into it, the car turned `yawed` deg so far, at speed `v`:
## [steer (-1..1, by `side`), brake, handbrake, done]. The rear slides on the handbrake with the wheel full over
## until the car has swung HB_YAW (or HB_MAX_S, or slowed to 3 m/s); then the footbrake to the stop.
static func hb_controls(t: float, yawed: float, v: float, side: int) -> Array:
	var swinging := t < HB_MAX_S and absf(yawed) < HB_YAW and v > 3.0
	if swinging:
		return [float(side), 0.25, true, false]
	return [0.0, 1.0, false, true]

## After the swing: the footbrake (0.15..1) the stop `d_stop` m on needs at `v` (v^2 / 2d over a 9 m/s^2 brake).
static func after_swing_brake(v: float, d_stop: float) -> float:
	return clampf(v * v / (2.0 * maxf(d_stop, 0.5)) / 9.0, 0.15, 1.0)

## The surface skid loop's level from the car's tyres: the wheels' slip (GtaVehicle wheel "slip"), the body's
## sideways speed over 2..8 m/s (as GtaVehicleSfx's side skid) and the footbrake's deceleration over 5..8 m/s^2
## (INFERRED: the game's cars squeal under a hard stop; ours brake under the ABS fit, without a wheel slip). `slip` is
## the low-passed slip (PoliceTyres: a bump's 0.1 s spike on the straight is not a skid). [main skid, side skid] 0..1.
static func skid_levels(slip: float, side_v: float, decel: float, brake: float, v: float, handbrake := false) -> Vector2:
	if v < 1.0:
		return Vector2.ZERO   # (at rest on the handbrake: no squeal)
	# (the slip only under the brakes: driving down a ramp or over bumps the wheels' slip reads 0.3-1 for moments)
	var main := clampf((slip - 0.15) / 0.6, 0.0, 1.0) if brake > 0.3 or handbrake else 0.0
	if brake > 0.5 and v > 3.0:
		main = maxf(main, clampf((decel - 5.0) / 3.0, 0.0, 1.0) * clampf((v - 3.0) / 5.0, 0.0, 1.0))
	return Vector2(main, clampf((side_v - 2.0) / 6.0, 0.0, 1.0))
