class_name TrafficKnock
extends RefCounted
## Struck traffic (user 10-24 headset: "motorcycles are solid bricks and damaged my car"). Traffic bikes and parked
## cars are frozen kinematic bodies (on rails / static: TrafficPopulation); the vehicle damage round counts a frozen
## body as immovable, so a 1,500 kg car into a 200 kg bike took a wall's damage and the bike did not move. In GTA V a
## struck ambient vehicle is a full physics body with its handling.meta fMass, and a bike's rider comes off.
##   * wake: a frozen traffic vehicle that a moving vehicle is about to touch (their collision boxes, swept over the
##     next LOOK_S at the closing velocity, overlap) becomes a dynamic body with its real mass (a bike + its rider's
##     RIDER_MASS) and its rail velocity, one physics step or more before the contact, so the solver and the damage
##     (GtaVehicle.impact_dv) both see the true mass ratio;
##   * knock down: a ridden bike struck at KNOCK_DV or more loses its balance controller (it falls over) and its
##     rider is thrown with the bike's velocity, as the world-physics ragdoll (RagdollPool), hurt like a ped a car hits
##     (PedImpacts.DAMAGE_K on the bike's velocity change: dead below CombatHits.PED_DEAD_BELOW);
##   * nothing here touches the render or the per-frame cost of the cars on rails: the check runs only for frozen
##     vehicles within TrafficPopulation.COLLIDE_NEAR of the player (those whose collision is on).
## INFERRED: LOOK_S, MARGIN, KNOCK_DV (the game's rider-off threshold is code, not data).

const LOOK_S := 0.25
const MARGIN := 0.3
const KNOCK_DV := 2.5
const RIDER_MASS := 80.0
## (Jolt round 2, INFERRED: the game's rider-off is code) a thrown rider clears its bike: the bike's velocity, the hit's
## velocity change again on top (the rider is struck too, and keeps going where the bike is stopped by its own fall) and a
## lift; its ragdoll ignores the bike for RIDER_CLEAR_S. QC_OLD_RAGDOLL_HITS=1: the bike's velocity and 0.2 dv lift only.
const RIDER_CLEAR_S := 0.5
const RIDER_LIFT := 0.3
## QC_TRAFFIC_KNOCK=0: the old frozen bodies (A/B, the before numbers)
static func on() -> bool:
	return OS.get_environment("QC_TRAFFIC_KNOCK") != "0"

## The box of a vehicle in the ground plane: [centre (x, z), axis x, axis z, half extents (x, z)].
static func _box2(car: GtaVehicle) -> Array:
	var xf := car.global_transform
	var c := xf * ((car.hull_min + car.hull_max) * 0.5)
	var ax := Vector2(xf.basis.x.x, xf.basis.x.z)
	var az := Vector2(xf.basis.z.x, xf.basis.z.z)
	ax = ax.normalized() if ax.length_squared() > 1e-6 else Vector2(1, 0)
	az = az.normalized() if az.length_squared() > 1e-6 else Vector2(0, 1)
	var h := (car.hull_max - car.hull_min) * 0.5
	return [Vector2(c.x, c.z), ax, az, Vector2(h.x, h.z), c.y, h.y]

static func _proj(b: Array, axis: Vector2) -> float:
	var h: Vector2 = b[3]
	return h.x * absf((b[1] as Vector2).dot(axis)) + h.y * absf((b[2] as Vector2).dot(axis))

## Two ground-plane boxes overlap (separating axes), box a moved by `off`, both grown by MARGIN.
static func _overlap(a: Array, b: Array, off: Vector2) -> bool:
	var d: Vector2 = (b[0] as Vector2) - ((a[0] as Vector2) + off)
	for axis in [a[1], a[2], b[1], b[2]]:
		if absf(d.dot(axis)) > _proj(a, axis) + _proj(b, axis) + MARGIN:
			return false
	return true

## Whether `mover` touches `target` (moving at target_v) within look seconds.
static func closing(mover: GtaVehicle, target: GtaVehicle, target_v: Vector3, look := LOOK_S) -> bool:
	var a := _box2(mover)
	var b := _box2(target)
	if absf(float(a[4]) - float(b[4])) > float(a[5]) + float(b[5]) + MARGIN:
		return false   # (a bridge over the road)
	var rv3 := mover.linear_velocity - target_v
	var rv := Vector2(rv3.x, rv3.z)
	var reach := rv.length() * look + (a[3] as Vector2).length() + (b[3] as Vector2).length() + MARGIN
	if ((a[0] as Vector2) - (b[0] as Vector2)).length() > reach:
		return false
	for k in 5:
		if _overlap(a, b, rv * (look * float(k) / 4.0)):
			return true
	return false

## The frozen traffic vehicle as a free body: its handling mass (+ the rider's), moving at v.
static func wake(car: GtaVehicle, v: Vector3, ridden: bool) -> void:
	car.wait_for_ground = false
	car.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	car.freeze = false
	car.set_physics_process(true)
	car.set_process(true)
	car.process_mode = Node.PROCESS_MODE_INHERIT
	car.collision_layer = 1
	car.collision_mask = 1
	car.contact_monitor = true
	if car.hd != null:
		car.mass = car.hd.mass + (RIDER_MASS if ridden and car.is_bike else 0.0)
	car.linear_velocity = v
	car.angular_velocity = Vector3.ZERO

## A struck bike goes down: no balance controller, no drive, its rider's mass off.
static func knock_down(car: GtaVehicle) -> void:
	car.knocked_down = true
	car.throttle = 0.0
	car.brake = 0.0
	car.handbrake = false
	car.steer = 0.0
	if car.hd != null:
		car.mass = car.hd.mass

## The rider off a struck bike (dv: the bike's velocity change): thrown with the bike's velocity and a lift, as a ragdoll
## near the camera (RagdollPool), else stood up beside it walking away. The ped goes back to `peds` (its population).
static func throw_rider(peds: PedPopulation, p: AmbientPed, car: GtaVehicle, dv: float) -> String:
	if p == null or not is_instance_valid(p) or peds == null:
		return "none"
	var xf := p.global_transform
	if p.get_parent() != peds:
		p.reparent(peds)
	p.global_transform = xf
	p.process_mode = Node.PROCESS_MODE_INHERIT
	var vel := car.linear_velocity
	var hit_vel := vel + Vector3.UP * (0.2 * dv)
	if not PedRagdoll.old_hits():
		var hd := Vector3(vel.x, 0.0, vel.z)
		hit_vel = vel + (hd.normalized() * dv if hd.length_squared() > 0.01 else Vector3.ZERO) + Vector3.UP * (RIDER_LIFT * dv)
	var dmg := PedImpacts.DAMAGE_K * dv * dv
	if p.get_meta("qc_invincible", false):
		dmg = 0.0
	var h := float(p.get_meta("qc_health", CombatHits.PED_HEALTH)) - dmg
	p.set_meta("qc_health", h)
	var killed := h < CombatHits.PED_DEAD_BELOW
	var at := p.global_position + Vector3.UP * 0.9
	var top := p.global_position.y + 1.0
	if RagdollPool.wants(p):
		if killed:
			if RagdollPool.of(peds).kill(p, vel, hit_vel, at, top):
				_clear_bike(p, car)
				return "killed"
		else:
			if ShotTuning.on:
				RagdollPool._hold(p, car.global_position, false)
			else:
				p.state = PedImpacts.KNOCKED
			var from := car.global_position
			var r := RagdollPool.of(peds).knock(p, PedImpacts.STAGGER_DICT, PedImpacts.stagger_clip_for(p, hit_vel),
				vel, hit_vel, at, top, 0.0, func(ped: AmbientPed, alive: bool) -> void:
					_walk_away(ped, alive, from))
			if r != null:
				r.ignore_for(car, RIDER_CLEAR_S)
				return "thrown"
	if killed:
		CombatDeath.kill(p, vel, "", "", true)
		return "killed"
	# (no ragdoll: beyond its range or none exported) stood up beside the bike
	p.global_position = car.global_position + car.global_basis.x * 1.0
	_walk_away(p, true, car.global_position)
	return "stood"

## (a death's ragdoll may start a physics step later: RagdollPool builds one a step)
static func _clear_bike(p: AmbientPed, car: GtaVehicle) -> void:
	var r := p.get_node_or_null("PedRagdoll") as PedRagdoll
	if r != null:
		r.ignore_for(car, RIDER_CLEAR_S)
		return
	await p.get_tree().physics_frame
	if is_instance_valid(p) and is_instance_valid(car):
		r = p.get_node_or_null("PedRagdoll") as PedRagdoll
		if r != null:
			r.ignore_for(car, RIDER_CLEAR_S)

static func _walk_away(ped: AmbientPed, alive: bool, from: Vector3) -> void:
	if not alive or ped == null or not is_instance_valid(ped) or ped.get_meta("qc_dead", false):
		return
	if ShotTuning.on and RagdollPool.holds(ped) and RagdollPool.hand_back(ped):
		return
	var away := ped.global_position - from
	away.y = 0.0
	ped.away_dir = away.normalized() if away.length_squared() > 0.01 else -ped.global_basis.z
	ped.node_cur = -1
	ped.node_next = -1
	ped.state = AmbientPed.AWAY
	ped.state_t = 0.0
	ped.play("loco", "", "walk", 0.3)
