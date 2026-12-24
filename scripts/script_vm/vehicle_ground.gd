extends RefCounted
## SET_VEHICLE_ON_GROUND_PROPERLY (traffic round 11-05 m, the side item: the army truck with its right wheels on the
## pavement, headset 11-04).
##
## Round l's note named ScriptHost.create_vehicle as the likely source ("no ground placement"). Checked: a script's
## GtaVehicle is already put on the ground there, by the vehicle itself (GtaVehicle._settle_on_ground on its first
## physics frame: one ray under its centre, the wheels' rest height on that hit, then its suspension takes over). That
## is how the game's CREATE_VEHICLE behaves too: a physical vehicle that settles where the script put it, kerb and all.
## What was missing is the native scripts call to place a vehicle "properly": it answered TRUE and did nothing, so a
## vehicle a script set down with SET_ENTITY_COORDS (a saved vehicle restored, a mission car moved) kept the script's
## height and pose. The game's version probes the ground under each wheel and sets the body's height, pitch and roll
## to it (its name and TRUE / FALSE answer, nativedb; the per-wheel fit INFERRED from what it does in game).
##
## place() rays down under every wheel's contact point (the body at the script's position and heading, level), fits a
## plane through the hits, turns the body onto it (the heading kept) and raises it so no wheel at its rest length is
## under its hit. The rays look only PROBE_UP above and PROBE_DOWN below the vehicle: one a script put on a roof, a
## ramp or a trailer deck stays there (the hits are that surface). With a wheel that finds nothing (collision not
## streamed in yet, or over a drop) it answers FALSE and the vehicle's own first-frame settle is left to it.
## QC_OLD_VEH_GROUND=1: TRUE and nothing done, as before.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
static var OLD_VEH_GROUND := OS.get_environment("QC_OLD_VEH_GROUND") == "1"
const PROBE_UP := 2.0     ## m above the vehicle's origin the wheel rays start
const PROBE_DOWN := 3.0   ## m below it they end
const LIFT := 0.01        ## m above the hit (as _settle_on_ground)
const RAY_MASK := 0xFFFFFFFF & ~(1 << 9)   ## (GtaVehicle.WHEEL_RAY_MASK: not the ragdolls' bodies)

## Places `v` on the ground under its wheels; true when every wheel found ground.
static func place(v: Node3D) -> bool:
	if not (v is GtaVehicle) or not v.is_inside_tree():
		return true   # (a logical vehicle, headless: nothing to place)
	var car := v as GtaVehicle
	if car.wheels.is_empty():
		return true   # (boats and subs float; the water holds them)
	var space := car.get_world_3d().direct_space_state
	var p := car.global_position
	var yaw_b := Basis(Vector3.UP, NativesWorld.gyaw(car))
	var pts: Array[Vector3] = []   ## the ground under each wheel (world)
	var bottoms: Array[Vector3] = []   ## each wheel's contact point at rest (vehicle frame)
	for w in car.wheels:
		var wp: Vector3 = w["pos"]
		var b := Vector3(wp.x, wp.y + float(w.get("rest", 0.0)) - float(w.get("radius", 0.35)), wp.z)
		var at := p + yaw_b * Vector3(b.x, 0.0, b.z)
		var q := PhysicsRayQueryParameters3D.create(Vector3(at.x, p.y + PROBE_UP, at.z), Vector3(at.x, p.y - PROBE_DOWN, at.z))
		q.exclude = [car.get_rid()]
		q.hit_back_faces = true
		q.collision_mask = RAY_MASK
		var hit := space.intersect_ray(q)
		if hit.is_empty():
			car.wait_for_ground = true   # (its own settle, once the collision is in)
			return false
		pts.append(hit["position"])
		bottoms.append(b)
	var n := ground_normal(pts)
	# the body on that plane, its heading kept
	var fwd := -yaw_b.z
	fwd = (fwd - n * fwd.dot(n)).normalized()
	var basis := Basis(n.cross(-fwd).normalized(), n, -fwd)
	# raised so no wheel's contact point is under its ground
	var lift := -INF
	for i in pts.size():
		var wb := p + basis * bottoms[i]
		lift = maxf(lift, pts[i].y - wb.y)
	car.global_transform = Transform3D(basis, Vector3(p.x, p.y + lift + LIFT, p.z))
	car.linear_velocity = Vector3.ZERO
	car.angular_velocity = Vector3.ZERO
	car.wait_for_ground = false
	return true

## The up normal of the least-squares plane y = a + gx x + gz z through `pts` (UP for fewer than 3 or a degenerate set).
static func ground_normal(pts: Array[Vector3]) -> Vector3:
	if pts.size() < 3:
		return Vector3.UP
	var c := Vector3.ZERO
	for q in pts:
		c += q
	c /= float(pts.size())
	var sxx := 0.0
	var sxz := 0.0
	var szz := 0.0
	var sxy := 0.0
	var szy := 0.0
	for q in pts:
		var d := q - c
		sxx += d.x * d.x
		sxz += d.x * d.z
		szz += d.z * d.z
		sxy += d.x * d.y
		szy += d.z * d.y
	var det := sxx * szz - sxz * sxz
	if absf(det) < 1e-6:
		return Vector3.UP
	var gx := (sxy * szz - szy * sxz) / det
	var gz := (szy * sxx - sxy * sxz) / det
	return Vector3(-gx, 1.0, -gz).normalized()
