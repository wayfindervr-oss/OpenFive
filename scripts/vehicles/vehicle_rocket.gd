class_name VehicleRocket
extends Node3D
## Vehicle weapons round (11-07): a vehicle weapon's projectile (FORMATS "Vehicle weapons and the siren toggle
## (11-07)"), from its ammo info (vehicle_weapons.json "projectile"):
## * CAmmoProjectileInfo (the Rhino's AMMO_TANK): leaves at LaunchSpeed m/s (+ the vehicle's velocity) and flies
##   straight, GravityFactor x g down;
## * CAmmoRocketInfo (AMMO_SPACE_ROCKET, AMMO_PLANE_ROCKET): leaves at the vehicle's velocity and accelerates at
##   LaunchSpeed against ForwardDragCoeff x v^2 (INFERRED reading of the two fields: the rockets settle at
##   sqrt(LaunchSpeed / ForwardDragCoeff), ~110-120 m/s, rather than leaving at 1250-1500 m/s); with a target it
##   steers towards it (its centre of mass) after TimeBeforeHoming at YawChangeRate x HOMING_RATE_K rad/s, its
##   sideslip decaying at SideDragCoeff x SIDE_DRAG_K /s (INFERRED scales);
## * it explodes on what it hits (a ray each step along its path), with the Explosion tag for that kind (HitCar,
##   HitBike, HitBoat, HitPlane, else Default), or at the end of its LifeTime where it is (the tank shell's air
##   burst at ~200 m); TrailFx follows it (looped, stopped at the end).

const HOMING_RATE_K := 0.3      ## rad/s per unit of YawChangeRate (INFERRED: 10 -> 3 rad/s, a ~37 m turn at 112 m/s)
const MAX_SPEED := 400.0        ## m/s cap (the tank shell's own speed)
const SIDE_DRAG_K := 10.0       ## /s per unit of SideDragCoeff (INFERRED: 2.0 -> the sideslip gone in ~0.05 s)

var rec: Dictionary = {}
var proj: Dictionary = {}
var vel := Vector3.ZERO
var dir := Vector3.FORWARD
var target: Node3D
var shooter: Node3D
var exclude: Array = []
var age := 0.0
var exploded := ""   ## (tests) the tag it went off with, "-" for none
static var last_exploded := ""   ## (tests) the last projectile's, read after it is gone
var _trail := 0
var _rocket := false

static func launch(from: GtaVehicle, r: Dictionary, origin: Vector3, d: Vector3, tgt: Node3D, excl: Array) -> VehicleRocket:
	var p := VehicleRocket.new()
	p.name = "VehicleRocket"
	p.rec = r
	p.proj = r.get("projectile", {})
	p.dir = d.normalized()
	p.target = tgt
	p.shooter = from
	p.exclude = excl
	p._rocket = str(p.proj.get("type", "")) == "CAmmoRocketInfo"
	var base := from.linear_velocity if from != null else Vector3.ZERO
	p.vel = base if p._rocket else base + p.dir * float(p.proj.get("launch_speed", 100.0))
	var root: Node = from.get_tree().current_scene if from.get_tree().current_scene != null else from.get_tree().root
	root.add_child(p)
	p.global_position = origin
	var trail := str(p.proj.get("trail_fx", ""))
	if not trail.is_empty():
		# (the node is never rotated: the trail keeps the launch heading, pointing back along it)
		p._trail = PtfxManager.of(p).start("core", trail, VehicleWeapons.fx_frame(origin, -p.dir), 1.0, true, p,
			VehicleWeapons.fx_frame(Vector3.ZERO, -p.dir))
	return p

## A rocket's speed change over dt (thrust LaunchSpeed against ForwardDragCoeff x v^2).
static func rocket_dv(speed: float, thrust: float, drag: float, dt: float) -> float:
	return (thrust - drag * speed * speed) * dt

func _physics_process(dt: float) -> void:
	age += dt
	var life := float(proj.get("life_time", 5.0))
	if age >= life and life > 0.0:
		_explode(str((proj.get("explosion", {}) as Dictionary).get("Default", "")), global_position)
		return
	if _rocket:
		var thb := float(proj.get("time_before_homing", -1.0))
		if target != null and is_instance_valid(target) and thb >= 0.0 and age >= thb:
			# (at the target's centre of mass: its origin sits at the road, where the rocket would dive into the ground)
			var aim := target.global_position
			if target is RigidBody3D:
				aim = target.global_transform * (target as RigidBody3D).center_of_mass
			var want := (aim - global_position).normalized()
			var rate := float(proj.get("yaw_rate", 10.0)) * HOMING_RATE_K * dt
			var ang := dir.angle_to(want)
			if ang > 1e-4:
				var axis := dir.cross(want)
				if axis.length_squared() > 1e-8:
					dir = dir.rotated(axis.normalized(), minf(ang, rate)).normalized()
		var fwd := vel.dot(dir)
		var side := vel - dir * fwd
		fwd = clampf(fwd + rocket_dv(fwd, float(proj.get("launch_speed", 0.0)), maxf(float(proj.get("forward_drag", 0.1)), 1e-3), dt), 0.0, MAX_SPEED)
		# (SideDragCoeff as a rate, x SIDE_DRAG_K per second: INFERRED; the fins keep the rocket on its heading)
		side *= exp(-float(proj.get("side_drag", 1.0)) * SIDE_DRAG_K * dt)
		vel = dir * fwd + side
	vel += Vector3.DOWN * 9.81 * float(proj.get("gravity_factor", 0.0)) * dt
	var from := global_position
	var to := from + vel * dt
	var q := PhysicsRayQueryParameters3D.create(from, to)
	q.exclude = exclude
	q.collide_with_areas = false
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if not hit.is_empty():
		_explode(_tag_for(hit.get("collider")), hit["position"])
		return
	global_position = to
	if vel.length_squared() > 1.0:
		dir = vel.normalized() if not _rocket else dir

## The explosion tag for what was hit (the ammo's Explosion row: HitCar ... else Default).
func _tag_for(o: Variant) -> String:
	var ex: Dictionary = proj.get("explosion", {})
	var d := str(ex.get("Default", ""))
	var v: Node = o as Node
	while v != null and not (v is GtaVehicle):
		v = v.get_parent()
	if v is GtaVehicle:
		var gv := v as GtaVehicle
		var key := "HitCar"
		match gv.kind:
			"bike":
				key = "HitBike"
			"boat", "sub":
				key = "HitBoat"
			"plane", "heli":
				key = "HitPlane"
		var t := str(ex.get(key, ""))
		return t if not t.is_empty() else d
	return d

func _explode(tag: String, at: Vector3) -> void:
	exploded = tag if not tag.is_empty() else "-"
	last_exploded = exploded
	if _trail != 0:
		PtfxManager.of(self).stop(_trail)
		_trail = 0
	if not tag.is_empty() and shooter != null and is_instance_valid(shooter):
		CombatExplosion.explode(shooter, tag, at)
	set_physics_process(false)
	queue_free()
