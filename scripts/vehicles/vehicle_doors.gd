extends Node
## Open side doors (doors round 11-30, the user's 11-30 headset play: "open car doors don't interact with anything").
## In GTA V a car door left open swings on its hinge with the car's motion: pulling away pushes it shut and it latches
## when it reaches the frame, hard braking swings it open against its stop, driving with it open closes it; another car
## brushing its front edge pushes it shut, one hitting it from behind bends it past its stop and tears it off (a loose
## part on the road); it is pushed by the world, peds and vehicles it meets.
##
## Only open doors are simulated. Whoever opens a door (VehicleDriver's enter / exit clips, the police's exits, a
## script) sets it through GtaVehicleModel.set_door, which calls driven(): the door is held where it was set while the
## caller keeps setting it (once a frame, DRIVE_FRAMES), then it is free. A free door is one degree of freedom, its
## opening theta (0 shut .. the joint limit, the fragment's own: manifest joint_limits, 72 deg on most cars) about the
## bone's hinge axis, with the fragment child's mass (manifest frag_children: 26 kg for a tailgater's front door) spread
## over the door's own box (the parts cut, GtaVehicleModel.part_box; FALLBACK_* until it is in). Each physics tick:
##  * the car's motion: the door's centre feels gravity minus the acceleration of the car-fixed point under it (the
##    car's velocity there, this tick against the last), as a torque about the hinge; the air the car drives through
##    pushes on the door's face (0.5 rho Cd A u_n |u_n| at its centre); the hinge damps (HINGE_C);
##  * contacts: the door's box is a shape query at its pose (it is not a body of its own: what it meets is not pushed
##    back); the deepest contact gives the touched body's velocity, and the door turns so its point there leaves at
##    PUSH_OUT_V relative to it (pushed by the world, peds, other cars). A vehicle or the world (a body of HEAVY_KG or
##    more, or static) pushing it open past its stop bends the stop (plastic) and at BEND_BREAK past it the door breaks
##    off (GtaVehicle._break_off: the existing loose-part path, thrown with the pusher's velocity); a closing speed of
##    BREAK_DV there breaks it at once, TEAR_DV on either face. Peds and light props only push it;
##  * the open stop: a door swinging into it bounces back (STOP_E); the frame: reaching shut it latches (a fixed part
##    again, the door-shut sound) and leaves the simulation. All doors shut: this node frees itself.
## A still door on a still car sleeps (its contacts checked every SLEEP_QUERY_EVERY ticks).
## Constants are INFERRED (no capture of a door's swing yet; public docs give only the natives' behaviour:
## SET_VEHICLE_DOOR_OPEN's "loose" door swings freely, SET_VEHICLE_DOOR_LATCHED, SET_VEHICLE_DOOR_BROKEN).
## Doors sprung by an impact (GtaVehicle._ajar: flap and tear at speed) and the bonnet / boot keep their own path.
## QC_OLD_DOORS=1: none of this (set_door only poses, as before).

const SELF_PATH := "res://scripts/vehicles/vehicle_doors.gd"
const NODE_NAME := "Doors"
const SIDE_DOORS := ["door_dside_f", "door_pside_f", "door_dside_r", "door_pside_r"]
static var enabled := OS.get_environment("QC_OLD_DOORS") in ["", "0"]

const DRIVE_FRAMES := 1          ## process frames a set door is held for after the last set (the callers set every frame)
const LATCH_RAD := 0.012         ## shut within this (rad), closing: latched
const OPEN_AMT := 0.02           ## an opening under this from a caller does not wake the physics
const STOP_E := 0.25             ## the open stop's restitution (INFERRED)
const HINGE_C := 1.2             ## N m s / rad, the hinge's damping (INFERRED: a door swings shut and stays shut)
const RHO := 1.225               ## kg / m3, air
const CD := 1.2                  ## a flat plate across the flow
const AREA_FILL := 0.85          ## the door's face over its box (the window frame's corners, INFERRED)
const A_MAX := 150.0             ## m/s2: larger car accelerations are clipped (a crash's peak)
const DV_SKIP := 35.0            ## m/s: a car velocity change this large in one tick is a teleport / kick: skipped
const PUSH_OUT_V := 0.6          ## m/s: an overlapping door leaves what it meets this fast (on top of its speed)
const BEND_BREAK := 0.35         ## rad past its stop a door pushed open by a vehicle / the world bends before it breaks
const BREAK_DV := 4.0            ## m/s closing speed of a vehicle / the world on a door at its stop, pushing it open: off
const TEAR_DV := 10.0            ## m/s closing speed of a vehicle / the world on either face: off
const HEAVY_KG := 200.0          ## a rigid body this heavy (or a static one) can bend / break a door
const SLEEP_S := 0.5
const SLEEP_QUERY_EVERY := 8
const IDLE_FREE_S := 1.0         ## all doors shut this long: the node goes
const QUERY_MASK := 1            ## the world, vehicles, peds, props (not the ragdolls' layer)
const BREAK_GIVE_UP := 144       ## ticks a breaking door waits to come off before it is held instead
const FROZEN_JUMP := 2.0         ## m a frozen (carried) car moves in one tick past which it was placed, not driven
const TIP_W := 2.5               ## rad/s a door broken off here tips outwards with
## Until the parts cut is in, the door's box in its bone's frame (whose axes are the car's on every door read): the
## cut boxes of tailgater, asea, cavalcade, baller, police3, burrito and bison (FORMATS "Doors round") run from the
## hinge FALLBACK_LEN (front doors) / FALLBACK_LEN_REAR back, FALLBACK_T inwards (the trim inside the skin), from
## FALLBACK_SILL over the hull's bottom to FALLBACK_TOP under its top. A van's rear barn door (a stop past
## BARN_LIM, or its hinge within BARN_REAR of the hull's back) runs inwards from the hinge instead, BARN_T deep.
const FALLBACK_LEN := 1.2
const FALLBACK_LEN_REAR := 1.0
const FALLBACK_T := 0.32
const FALLBACK_SILL := 0.25
const FALLBACK_TOP := 0.04
const BARN_LIM := 2.0
const BARN_REAR := 0.5
const BARN_T := 0.22

class Door:
	var bone := ""
	var bi := -1
	var axis_l := Vector3.UP     ## the hinge axis, bone frame
	var axis_m := Vector3.UP     ## the hinge axis, vehicle frame
	var sgn := 1.0               ## opening sense about the axis
	var lim := 1.2566            ## the open stop (rad)
	var bent := 0.0              ## rad the stop is bent past lim
	var theta := 0.0
	var omega := 0.0
	var latched := true
	var driven_frame := -100
	var driven_theta := 0.0
	var rest := Transform3D()    ## the bone's rest, vehicle frame
	var mass := 15.0
	var inertia := 5.0
	var c0 := Vector3.ZERO       ## the box centre from the hinge, shut (vehicle frame)
	var n0 := Vector3.RIGHT      ## the face's normal, shut (vehicle frame)
	var area := 0.8
	var box := AABB()            ## bone frame
	var box_real := false
	var shape: BoxShape3D
	var prev_v := Vector3.ZERO
	var has_prev := false
	var still_t := 0.0
	var tick := 0
	var breaking := false
	var throw_v := Vector3.ZERO
	var contacts := 0            ## (measurement) ticks with a contact
	var pushed_open := false

var car: GtaVehicle
var doors: Dictionary = {}       ## bone -> Door
var _q: PhysicsShapeQueryParameters3D
var _exclude: Array[RID] = []
var _exclude_t := 0
var _xf_prev := Transform3D()
var _has_xf := false
var _idle_t := 0.0
## (measurement, tests, captures) what happened: latched / broke counts, the last event per bone
var latches := 0
var breaks := 0
var events: Array[String] = []
var usec := 0                    ## main-thread time spent in _physics_process (sum)
var ticks := 0

## The vehicle's door node (create: made when missing), or null.
static func of(v: GtaVehicle, create := false) -> Node:
	if v == null or not is_instance_valid(v):
		return null
	var n := v.get_node_or_null(NODE_NAME)
	if n == null and create and v.is_inside_tree():
		n = (load(SELF_PATH) as GDScript).new()
		n.name = NODE_NAME
		n.set("car", v)
		v.add_child(n)
	return n

## A caller set `bone` to `amount` (GtaVehicleModel.set_door).
static func driven(v: GtaVehicle, bone: String, amount: float) -> void:
	if not enabled or not SIDE_DOORS.has(bone) or v.kind != "car" or v.model == null:
		return
	if v._ajar.has(bone):
		return   # (an impact's sprung door: GtaVehicle._flap_parts)
	var n := of(v, amount > OPEN_AMT)
	if n != null:
		n.call("drive", bone, amount)

## The door's opening now (0 shut .. 1 at its stop; past 1 bent), 0 when it is not simulated.
static func amount(v: GtaVehicle, bone: String) -> float:
	var n := of(v)
	if n == null:
		return 0.0
	var d: Door = (n.get("doors") as Dictionary).get(bone)
	return 0.0 if d == null or d.latched else d.theta / maxf(d.lim, 1e-3)

## Open and simulated (free or held by a caller).
static func is_open(v: GtaVehicle, bone: String) -> bool:
	var n := of(v)
	if n == null:
		return false
	var d: Door = (n.get("doors") as Dictionary).get(bone)
	return d != null and not d.latched

## Free (swinging under the physics, not held by a caller).
static func is_free(v: GtaVehicle, bone: String) -> bool:
	var n := of(v)
	if n == null:
		return false
	var d: Door = (n.get("doors") as Dictionary).get(bone)
	return d != null and not d.latched and Engine.get_process_frames() - d.driven_frame > DRIVE_FRAMES

## Shut and latched now (a script / a reset): the door leaves the simulation.
static func shut(v: GtaVehicle, bone: String) -> void:
	var n := of(v)
	if n != null:
		n.call("_latch_now", bone, false)

var _gravity := Vector3.DOWN * 9.8

func _ready() -> void:
	_gravity = Vector3.DOWN * float(ProjectSettings.get_setting("physics/3d/default_gravity", 9.8))
	_q = PhysicsShapeQueryParameters3D.new()
	_q.collision_mask = QUERY_MASK
	_q.collide_with_areas = false
	process_physics_priority = 10   # (after the car's own step: its velocities are this tick's)

func drive(bone: String, amount: float) -> void:
	var d := _door(bone)
	if d == null:
		return
	var th := maxf(amount, 0.0) * d.lim
	var dt := maxf(get_process_delta_time(), 1.0 / 120.0)
	var frame := Engine.get_process_frames()
	if frame - d.driven_frame <= DRIVE_FRAMES + 1 and not d.latched:
		d.omega = (th - d.theta) / dt
	else:
		d.omega = 0.0
	d.theta = th
	d.driven_frame = frame
	d.driven_theta = th
	d.bent = maxf(d.bent, th - d.lim)
	d.breaking = false
	d.has_prev = false
	d.still_t = 0.0
	if th <= LATCH_RAD:
		d.latched = true
		d.omega = 0.0
		d.theta = 0.0
	else:
		d.latched = false
		_idle_t = 0.0
	_asleep = false
	set_physics_process(true)

func _door(bone: String) -> Door:
	if doors.has(bone):
		return doors[bone]
	var m := car.model
	var bi := m.bone_index(bone)
	if bi < 0 or m.is_detached(bone):
		return null
	var j := m.door_joint(bone)
	if absf(float(j[1])) < 0.05 or not (j[0] as Vector3).is_equal_approx(Vector3.UP):
		return null   # (no rotation limit, or a hinge that is not upright: gull-wing / scissor doors are not swung here)
	var d := Door.new()
	d.bone = bone
	d.bi = bi
	d.axis_l = j[0]
	d.sgn = signf(float(j[1]))
	d.lim = absf(float(j[1]))
	d.rest = m.skeleton.get_bone_global_rest(bi)
	d.axis_m = (d.rest.basis * d.axis_l).normalized()
	d.mass = m.part_mass(bone)
	d.shape = BoxShape3D.new()
	_fit_box(d)
	doors[bone] = d
	return d

## The door's box (the cut's when it is in, else the fallback) and what follows from it: the centre's offset, the
## face's normal and area, the inertia about the hinge.
func _fit_box(d: Door) -> void:
	var b := car.model.part_box(d.bone)
	d.box_real = b.size.length() > 0.1
	if not d.box_real:
		b = fallback_box(d.bone, d.rest.origin, d.lim, car.hull_min, car.hull_max)
	d.box = b
	d.shape.size = b.size.max(Vector3.ONE * 0.04)
	# the door as a plate through its hinge: along the box's long side (back from the hinge on a side door, inwards on
	# a barn door), its mass centred along that side, on the hinge's line across it (the box's depth is the skin's
	# curve and the trim, not where the door's mass hangs: centred on it, a door ajar under 17 deg closed under
	# braking)
	var cl := b.get_center()
	cl = Vector3(0.0, cl.y, cl.z) if b.size.z >= b.size.x else Vector3(cl.x, cl.y, 0.0)
	d.c0 = d.rest.basis * cl
	var perp := d.c0 - d.axis_m * d.c0.dot(d.axis_m)
	var u := perp.normalized() if perp.length() > 0.05 else (d.rest.basis * Vector3.BACK).normalized()
	# the box's reach along u from the hinge, and its height along the axis
	var s_min := INF
	var s_max := -INF
	var h_min := INF
	var h_max := -INF
	for k in 8:
		var p := d.rest * b.get_endpoint(k) - d.rest.origin
		s_min = minf(s_min, p.dot(u))
		s_max = maxf(s_max, p.dot(u))
		h_min = minf(h_min, p.dot(d.axis_m))
		h_max = maxf(h_max, p.dot(d.axis_m))
	s_min = maxf(s_min, 0.0)
	s_max = maxf(s_max, s_min + 0.2)
	d.n0 = d.axis_m.cross(u).normalized()
	d.area = (s_max - s_min) * maxf(h_max - h_min, 0.3) * AREA_FILL
	# a uniform plate from s_min to s_max out from the hinge
	d.inertia = d.mass * (pow(s_max, 3) - pow(s_min, 3)) / (3.0 * (s_max - s_min))

## The door's box (bone frame) before the parts cut is in (see FALLBACK_*): `hinge` the bone's rest origin and
## hull_min / hull_max the car's hull box, all in the vehicle frame.
static func fallback_box(bone: String, hinge: Vector3, lim: float, hull_min: Vector3, hull_max: Vector3) -> AABB:
	var inward := -signf(hinge.x) if absf(hinge.x) > 0.05 else 1.0
	var y0 := hull_min.y + FALLBACK_SILL - hinge.y
	var y1 := hull_max.y - FALLBACK_TOP - hinge.y
	var h := maxf(y1 - y0, 0.5)
	if lim > BARN_LIM or hinge.z > hull_max.z - BARN_REAR:
		var w := maxf(absf(hinge.x) - 0.02, 0.3)
		return AABB(Vector3(minf(0.0, inward * w), y0, -BARN_T), Vector3(w, h, BARN_T))
	var ln := FALLBACK_LEN_REAR if bone.ends_with("_r") else FALLBACK_LEN
	return AABB(Vector3(minf(0.0, inward * FALLBACK_T), y0, 0.0), Vector3(FALLBACK_T, h, ln))

## every open door asleep on a car at rest: only every SLEEP_QUERY_EVERY-th tick runs (their contact checks)
var _asleep := false
var _check_tick := false
var _tick := 0

func _physics_process(dt: float) -> void:
	var t0 := Time.get_ticks_usec()
	if car == null or not is_instance_valid(car) or car.model == null:
		queue_free()
		return
	_tick += 1
	_check_tick = false
	if _asleep:
		if _tick % SLEEP_QUERY_EVERY != 0 and _car_still():
			_xf_prev = car.global_transform
			ticks += 1
			usec += Time.get_ticks_usec() - t0
			return
		_asleep = false
		_check_tick = true
	var xf := car.global_transform
	if not _has_xf:
		_xf_prev = xf
		_has_xf = true
	var frame := Engine.get_process_frames()
	var any := false
	var all_asleep := true
	var space := car.get_world_3d().direct_space_state if car.is_inside_tree() else null
	for bone in doors.keys():
		var d: Door = doors[bone]
		if car.model.is_detached(bone):
			_detached(d)
			doors.erase(bone)
			continue
		if d.breaking:
			any = true
			all_asleep = false
			d.tick += 1
			if not car._break_wait.has(bone):
				if d.tick > BREAK_GIVE_UP:
					# (no geometry to break off: GtaVehicleModel.detach_part had none) held at its bent stop
					d.breaking = false
					d.bent = BEND_BREAK - 0.01
				else:
					car._break_off(bone)   # (asked again: the parts cut came in)
			continue
		if frame - d.driven_frame <= DRIVE_FRAMES:
			any = any or not d.latched
			all_asleep = false
			continue
		if d.latched:
			continue
		any = true
		if space != null:
			_step(d, dt, xf, space)
		all_asleep = all_asleep and not d.latched and d.still_t >= SLEEP_S
	_xf_prev = xf
	if not any:
		_idle_t += dt
		if _idle_t >= IDLE_FREE_S:
			queue_free()
	else:
		_idle_t = 0.0
		_asleep = all_asleep and _car_still()
	ticks += 1
	usec += Time.get_ticks_usec() - t0
	FrameProbe.add("veh.doors", Time.get_ticks_usec() - t0)

## The car at rest (its body's velocities; a frozen car: it did not move this tick).
func _car_still() -> bool:
	if car.freeze:
		return car.global_transform.origin.distance_squared_to(_xf_prev.origin) < 1e-6
	return car.linear_velocity.length_squared() < 0.0025 and car.angular_velocity.length_squared() < 0.0025

## The car-fixed point's velocity at world point p.
func _car_v(p: Vector3, xf: Transform3D, dt: float) -> Vector3:
	if car.freeze:
		var pl := xf.affine_inverse() * p
		var step := p - _xf_prev * pl
		return Vector3.ZERO if step.length() > FROZEN_JUMP else step / maxf(dt, 1e-4)
	return car.linear_velocity + car.angular_velocity.cross(p - xf * car.center_of_mass)

func _step(d: Door, dt: float, xf: Transform3D, space: PhysicsDirectSpaceState3D) -> void:
	d.tick += 1
	# asleep on a car at rest: nothing to do between its contact checks (the car's own velocities, read first, are the
	# cheapest test; the acceleration starts afresh when it wakes)
	if d.still_t >= SLEEP_S and d.tick % SLEEP_QUERY_EVERY != 0 and not _check_tick and _car_still():
		d.has_prev = false
		return
	if not d.box_real and d.tick % 36 == 1 and car.model.part_box(d.bone).size.length() > 0.1:
		_fit_box(d)   # (the cut came in: the door's own box)
	var b := xf.basis
	var rot := Basis(d.axis_m, d.sgn * d.theta)
	var r_m := rot * d.c0
	var dc_m := (d.axis_m * d.sgn).cross(r_m)            # d(centre) / d(theta), vehicle frame
	var p_w := xf * (d.rest.origin + r_m)
	var v_w := _car_v(p_w, xf, dt)
	var a_w := Vector3.ZERO
	if d.has_prev:
		var dv := v_w - d.prev_v
		if dv.length() < DV_SKIP:
			a_w = dv / dt
			if a_w.length() > A_MAX:
				a_w = a_w.normalized() * A_MAX
	d.prev_v = v_w
	d.has_prev = true
	var binv := b.transposed()
	var g := _gravity
	var asleep := d.still_t >= SLEEP_S
	var moving := v_w.length() > 0.05 or a_w.length() > 0.3 or absf(d.omega) > 0.02
	if asleep and not moving and d.tick % SLEEP_QUERY_EVERY != 0 and not _check_tick:
		return
	# the car's motion and the air on the face
	var q := d.mass * (binv * (g - a_w)).dot(dc_m)
	var n_m := rot * d.n0
	var u_m := -(binv * v_w) - dc_m * d.omega
	var un := u_m.dot(n_m)
	q += 0.5 * RHO * CD * d.area * un * absf(un) * n_m.dot(dc_m)
	q -= HINGE_C * d.omega
	d.omega += q / d.inertia * dt
	# what the door meets
	d.pushed_open = false
	var hit := _contact(d, xf, space)
	if hit:
		d.contacts += 1
	if d.breaking:
		return
	d.theta += d.omega * dt
	if d.pushed_open:
		d.bent = maxf(d.bent, d.theta - d.lim)
		if d.bent >= BEND_BREAK:
			_break(d, "bent %.0f deg past its stop" % rad_to_deg(d.bent))
			return
	var stop := d.lim + d.bent
	if d.theta > stop:
		d.theta = stop
		if d.omega > 0.0:
			d.omega = -d.omega * STOP_E
	if d.theta <= LATCH_RAD and d.omega <= 0.0:
		_latch_now(d.bone, true)
		return
	car.model.pose_door(d.bone, d.theta / d.lim)
	if not hit and not moving:
		d.still_t += dt
	else:
		d.still_t = 0.0

## The door's deepest contact: pushes the door out of what it meets (see the notes at the top). True on a contact.
func _contact(d: Door, xf: Transform3D, space: PhysicsDirectSpaceState3D) -> bool:
	if _exclude.is_empty() or Engine.get_physics_frames() - _exclude_t > 36:
		_refresh_exclude()
	var pose := Transform3D(Basis(d.axis_m, d.sgn * d.theta) * d.rest.basis, d.rest.origin)
	_q.shape = d.shape
	_q.transform = xf * pose * Transform3D(Basis(), d.box.get_center())
	_q.exclude = _exclude
	var res := space.get_rest_info(_q)
	if res.is_empty():
		return false
	var p: Vector3 = res["point"]
	var n: Vector3 = res["normal"]   # (out of what is met, towards the door: checked against a wall, doors round notes)
	if n.length() < 0.5:
		return false
	n = n.normalized()
	var hinge_w := xf * d.rest.origin
	var j_w := (xf.basis * (d.axis_m * d.sgn)).cross(p - hinge_w)   # the door's velocity there per rad/s
	var jn := j_w.dot(n)
	if absf(jn) < 0.05:
		return true   # (at the hinge, or met edge-on: turning does not free it)
	var other := instance_from_id(int(res.get("collider_id", 0)))
	var heavy := other == null or other is StaticBody3D or (other is RigidBody3D and (other as RigidBody3D).mass >= HEAVY_KG)
	var vo: Vector3 = res.get("linear_velocity", Vector3.ZERO)
	var v_door := _car_v(p, xf, get_physics_process_delta_time()) + j_w * d.omega
	var vrel := (v_door - vo).dot(n)        # < 0: closing in on it
	var app := maxf(-vrel, 0.0)
	if vrel >= PUSH_OUT_V:
		return true
	var dw := (PUSH_OUT_V - vrel) / jn
	var at_stop := d.theta >= d.lim + d.bent - 0.03
	if heavy and app >= TEAR_DV:
		d.throw_v = vo
		_break(d, "hit at %.1f m/s" % app)
		return true
	if dw > 0.0 and at_stop:
		if not heavy:
			d.omega = minf(d.omega + dw, 0.0)   # (a ped / a light prop cannot push it past its stop)
			return true
		if app >= BREAK_DV:
			d.throw_v = vo
			_break(d, "hit from behind at %.1f m/s at its stop" % app)
			return true
		d.pushed_open = true
	d.omega += dw
	return true

func _refresh_exclude() -> void:
	_exclude = [car.get_rid()]
	for c in car.find_children("*", "CollisionObject3D", true, false):
		_exclude.append((c as CollisionObject3D).get_rid())
	_exclude_t = Engine.get_physics_frames()

func _latch_now(bone: String, sound: bool) -> void:
	var d: Door = doors.get(bone)
	if d == null:
		return
	d.theta = 0.0
	d.omega = 0.0
	d.latched = true
	d.still_t = 0.0
	d.has_prev = false
	d.pushed_open = false
	car.model.pose_door(bone, 0.0)
	latches += 1
	events.append("%s latched" % bone)
	if sound:
		var ea := car.get_node_or_null("EngineAudio")
		if ea != null and ea.has_method("play_sound"):
			ea.call("play_sound", "door_close")

func _break(d: Door, why: String) -> void:
	if car._old_parts:
		# (QC_OLD_PARTS=1: nothing breaks off) held at its bent stop
		d.bent = BEND_BREAK - 0.01
		d.omega = minf(d.omega, 0.0)
		return
	d.breaking = true
	d.omega = 0.0
	d.tick = 0
	if d.throw_v == Vector3.ZERO:
		d.throw_v = car.linear_velocity
	breaks += 1
	events.append("%s broke off (%s)" % [d.bone, why])
	FrameProbe.say("[doors] %s: the %s broke off (%s)" % [car.model_name, d.bone, why])
	car._break_off(d.bone)

## The door came off (here or by the damage's own path): its loose body takes the thrown velocity.
func _detached(d: Door) -> void:
	if not d.breaking:
		return
	for rb in car.loose_parts:
		if is_instance_valid(rb) and (rb as Node).name == "Part_" + d.bone:
			var b := rb as RigidBody3D
			b.linear_velocity = b.linear_velocity.lerp(d.throw_v, 0.6)
			# its top tipping outwards (TIP_W, INFERRED: the loose box stood on its edge without it)
			b.angular_velocity += car.global_basis.z * (TIP_W * -signf(d.rest.origin.x + 1e-4))
			break
