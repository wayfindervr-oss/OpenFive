extends Node
## Doors round 11-30 (the user's 11-30 headset play: "open car doors don't interact with anything"), headless on a flat
## floor (VehicleDoors, VehicleDriver's door clips):
##  * enter: the animated entry plays the layout's close clip (d_close_in: the standard car's own, the Stratum's and
##    the tow truck's from their clip sets' fallbacks) and the driver's door opens, then ends shut and latched;
##  * an open door on a car pulling away swings shut and latches; a door ajar under hard braking swings to its stop;
##  * an open door hit at its front edge by another car at low speed is pushed shut (latched, not broken);
##  * an open door hit from behind by another car breaks off: a loose part in the world, gone from the car;
##  * a walker (a ped's capsule) pushes an open door; QC_OLD_DOORS (VehicleDoors.enabled off): no door physics.
## The cases of test_vehicle_doors.gd, which loads this at run time, after the autoloads (a script compiled before the
## Game autoload exists keeps its preloads broken: VehicleDoors' enabled read null).
## Run: Godot --headless --path . --fixed-fps 72 --script res://scripts/tests/test_vehicle_doors.gd

const VehicleDoorsScript := preload("res://scripts/vehicles/vehicle_doors.gd")
const VT := preload("res://scripts/vehicles/vehicle_telemetry.gd")
const DOOR := "door_dside_f"

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame

## Runs every case; the failures' count.
func run() -> int:
	if not FileAccess.file_exists("res://gamedata/vehicles/tailgater/vehicle.json") or VehicleDriver.ee_clip("d_close_in") == null:
		print("skip  (gamedata vehicles / enter_exit clips not exported)")
		return 0
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1000, 1, 1000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	get_tree().root.add_child(floor_body)
	await _test_enter("tailgater", Vector3(0, 0, 0))
	# (LAYOUT_STD_STRATUM / LAYOUT_TRUCK_TOW: their own dictionaries have get_in / get_out but no door clips; those come
	# from the clip set's fallback, veh@low@front_ds@enter_exit / veh@truck@ds@enter_exit)
	for fb in ["stratum", "towtruck"]:
		if FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % fb):
			await _test_enter(fb, Vector3(20, 0, 0), true)
	await _test_pull_away(Vector3(-60, 0, 200))
	await _test_brake(Vector3(-120, 0, 300))
	await _test_hit(false, Vector3(60, 0, 100))
	await _test_hit(true, Vector3(120, 0, 100))
	await _test_walker(Vector3(180, 0, 100))
	await _test_old(Vector3(240, 0, 100))
	print("%d failure(s)" % fails)
	return fails

func _spawn(m: String, at: Vector3, yaw := 0.0) -> GtaVehicle:
	var car := GtaVehicle.new()
	get_tree().root.add_child(car)
	if not car.spawn(m):
		check(false, "%s spawns" % m)
		return null
	await VT.place(get_tree(), car, at, 1.0)
	if yaw != 0.0:
		car.global_transform = Transform3D(Basis(Vector3.UP, yaw), car.global_position)
	return car

## The door's opening angle on the skeleton (rad).
func _angle(car: GtaVehicle, bone: String) -> float:
	var bi := car.model.bone_index(bone)
	var rest := car.model.skeleton.get_bone_rest(bi).basis.get_rotation_quaternion()
	var now := car.model.skeleton.get_bone_pose_rotation(bi)
	return (rest.inverse() * now).get_angle()

## Opens the door as a caller does (one set), then lets it go free.
func _open(car: GtaVehicle, amount: float) -> void:
	car.model.set_door(DOOR, amount)
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame

func _test_enter(m: String, at: Vector3, from_fallback := false) -> void:
	var car := await _spawn(m, at)
	if car == null:
		return
	car.handbrake = true
	var plan := VehicleDriver.ee_plan(car)
	print("  %s: plan dict %s in %s src %s door %s" % [m, plan.get("dict"), plan.get("in"), plan.get("src"), plan.get("door")])
	if from_fallback:
		check((plan.get("src", {}) as Dictionary).has("d_close_in"), "%s: d_close_in comes from the clip set's fallback (%s)" % [m, plan.get("src")])
	check((plan.get("in", []) as Array).has("d_close_in"), "%s: the entry ends with the close clip d_close_in" % m)
	check((plan.get("in", []) as Array).has("d_open_out"), "%s: the entry opens the door with d_open_out" % m)
	var rig := CharacterBody3D.new()
	rig.set_script(load("res://scripts/tests/_rig_stub.gd"))
	var rcs := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.3
	cap.height = 1.8
	rcs.shape = cap
	rcs.position.y = 0.9
	rig.add_child(rcs)
	var cam := Camera3D.new()
	cam.position.y = 1.65
	rig.add_child(cam)
	rig.set_meta("head", cam)
	get_tree().root.add_child(rig)
	var d := VehicleDriver.new()
	d.player = rig
	get_tree().root.add_child(d)
	await _frames(20)
	var door_w := car.global_transform * car.model.bone_position(DOOR)
	rig.global_transform = Transform3D(Basis(Vector3.UP, -PI * 0.5), Vector3(door_w.x - 1.2, at.y, door_w.z + 0.3))
	var trace: Array = []
	var on := [true]
	var rec := func() -> void:
		while on[0]:
			trace.append([d.anim_clip, _angle(car, DOOR)])
			await get_tree().process_frame
	rec.call()
	await d.enter_vehicle(car)
	on[0] = false
	var open_max := 0.0
	var in_close := 0
	var close_start := -1.0
	var close_end := INF
	for s in trace:
		open_max = maxf(open_max, float(s[1]))
		if str(s[0]) == "d_close_in":
			in_close += 1
			if close_start < 0.0:
				close_start = float(s[1])
			close_end = float(s[1])
	var lim := absf(float(car.model.door_joint(DOOR)[1]))
	print("  %s enter: %s, %d frames, door max %.0f deg (stop %.0f), d_close_in %d frames from %.0f to %.0f deg, end %.1f deg" % [m,
		d.last_anim, trace.size(), rad_to_deg(open_max), rad_to_deg(lim), in_close, rad_to_deg(close_start), rad_to_deg(close_end), rad_to_deg(_angle(car, DOOR))])
	check(d.last_anim.get("result") == "done", "%s: animated entry done" % m)
	check(open_max > lim * 0.9, "%s: the door opened to its stop (%.0f deg)" % [m, rad_to_deg(open_max)])
	check(in_close > 10 and close_start > lim * 0.9, "%s: d_close_in plays with the door open (%d frames, %.0f deg)" % [m, in_close, rad_to_deg(close_start)])
	check(close_end < 0.02, "%s: the close clip shuts the door (%.1f deg at its end)" % [m, rad_to_deg(close_end)])
	await _frames(10)
	check(_angle(car, DOOR) < 0.01 and not VehicleDoorsScript.is_open(car, DOOR), "%s: the door ends shut and latched" % m)
	await d.exit_vehicle(true)
	d.queue_free()
	rig.queue_free()
	car.queue_free()
	await _frames(5)

func _test_pull_away(at: Vector3) -> void:
	var car := await _spawn("tailgater", at)
	if car == null:
		return
	await _open(car, 1.0)
	await _frames(20)
	var a0 := _angle(car, DOOR)
	check(VehicleDoorsScript.is_free(car, DOOR), "pull away: the door is free after the caller let go (%.0f deg)" % rad_to_deg(a0))
	car.engine_on = true
	var t := 0.0
	var shut_t := -1.0
	var max_v := 0.0
	while t < 6.0:
		car.throttle = 1.0
		car.steer = VT.heading_hold(car, Vector3.FORWARD)
		await get_tree().physics_frame
		t += 1.0 / 72.0
		max_v = maxf(max_v, car.speed)
		if not VehicleDoorsScript.is_open(car, DOOR):
			shut_t = t
			break
	var n: Node = VehicleDoorsScript.of(car)
	print("  pull away: shut after %.2f s at %.1f m/s (latches %s, events %s)" % [shut_t, max_v, n.get("latches") if n else "-", n.get("events") if n else "-"])
	check(shut_t > 0.0, "pull away: the open door swings shut and latches (%.2f s, %.1f m/s)" % [shut_t, max_v])
	check(_angle(car, DOOR) < 0.01, "pull away: posed shut")
	car.throttle = 0.0
	car.queue_free()
	await _frames(5)

func _test_brake(at: Vector3) -> void:
	var car := await _spawn("tailgater", at)
	if car == null:
		return
	car.engine_on = true
	var t := 0.0
	while car.speed < 16.0 and t < 20.0:
		car.throttle = 1.0
		car.steer = VT.heading_hold(car, Vector3.FORWARD)
		await get_tree().physics_frame
		t += 1.0 / 72.0
	car.throttle = 0.0
	await _open(car, 0.25)
	var a0 := _angle(car, DOOR)
	var a_max := a0
	var lim := absf(float(car.model.door_joint(DOOR)[1]))
	t = 0.0
	while t < 2.0:
		car.brake = 1.0
		car.steer = VT.heading_hold(car, Vector3.FORWARD)
		await get_tree().physics_frame
		t += 1.0 / 72.0
		a_max = maxf(a_max, _angle(car, DOOR))
	print("  hard braking from 16 m/s: door %.0f -> max %.0f deg (stop %.0f), speed now %.1f" % [rad_to_deg(a0), rad_to_deg(a_max), rad_to_deg(lim), car.speed])
	check(a_max > lim - 0.05, "hard braking swings the door ajar at %.0f deg open to its stop (%.0f deg)" % [rad_to_deg(a0), rad_to_deg(a_max)])
	car.brake = 0.0
	car.queue_free()
	await _frames(5)

## Another car (a tailgater) running past the open driver's door, its flank GAP m clear of the car's side: from the
## front at 2.5 m/s (its front face meets the door's outer face) or from behind at 3 m/s (the door's inner face).
func _test_hit(from_behind: bool, at: Vector3) -> void:
	var what := "from behind" if from_behind else "at its front edge"
	var car := await _spawn("tailgater", at)
	if car == null:
		return
	car.handbrake = true
	await _open(car, 1.0)
	await _frames(20)
	check(VehicleDoorsScript.is_free(car, DOOR), "hit %s: the door is free and open (%.0f deg)" % [what, rad_to_deg(_angle(car, DOOR))])
	var sp := 3.0 if from_behind else 2.5
	var gap := 0.2
	var other := await _spawn("tailgater", at + Vector3(-40, 0, 0), 0.0 if from_behind else PI)
	if other == null:
		return
	var side_x := car.global_position.x + car.hull_min.x - gap - other.hull_max.x
	var z0 := car.global_position.z + (10.0 if from_behind else -10.0)
	var yaw := 0.0 if from_behind else PI
	other.global_transform = Transform3D(Basis(Vector3.UP, yaw), Vector3(side_x, other.global_position.y, z0))
	var dir := Vector3(0, 0, -1.0 if from_behind else 1.0)
	var t := 0.0
	var a_min := INF
	var a_max := 0.0
	var broke_t := -1.0
	var shut_t := -1.0
	while t < 9.0:
		other.linear_velocity = Vector3(dir.x * sp, other.linear_velocity.y, dir.z * sp)
		other.angular_velocity = Vector3.ZERO
		await get_tree().physics_frame
		t += 1.0 / 72.0
		var a := _angle(car, DOOR)
		a_min = minf(a_min, a)
		a_max = maxf(a_max, a)
		if broke_t < 0.0 and car.parts_off.has(DOOR):
			broke_t = t
		if shut_t < 0.0 and not VehicleDoorsScript.is_open(car, DOOR) and not car.parts_off.has(DOOR):
			shut_t = t
		if absf(other.global_position.z - z0) > 20.0:
			break
	var n: Node = VehicleDoorsScript.of(car)
	print("  hit %s at %.1f m/s: door %.0f..%.0f deg, broke %.2f s, shut %.2f s; events %s" % [what, sp, rad_to_deg(a_min),
		rad_to_deg(a_max), broke_t, shut_t, n.get("events") if n else "(node gone)"])
	if from_behind:
		check(broke_t > 0.0, "hit from behind: the open door breaks off (%.2f s)" % broke_t)
		var loose: RigidBody3D = null
		for rb in car.loose_parts:
			if is_instance_valid(rb) and (rb as Node).name == "Part_" + DOOR:
				loose = rb
		check(loose != null, "hit from behind: the door is a loose part in the world")
		if loose != null:
			check(loose.global_position.y < car.global_position.y + 2.0, "hit from behind: the loose door is on its way down (y %.2f)" % loose.global_position.y)
	else:
		check(not car.parts_off.has(DOOR), "hit at its front edge at low speed: the door stays on")
		check(shut_t > 0.0 and _angle(car, DOOR) < 0.01, "hit at its front edge at low speed: pushed shut and latched (%.2f s)" % shut_t)
	other.queue_free()
	car.queue_free()
	await _frames(5)

## A ped's capsule (an AnimatableBody3D, as AmbientPed's) walking into the open door from outside pushes it.
func _test_walker(at: Vector3) -> void:
	var car := await _spawn("tailgater", at)
	if car == null:
		return
	car.handbrake = true
	await _open(car, 1.0)
	await _frames(20)
	var a0 := _angle(car, DOOR)
	var ped := AnimatableBody3D.new()
	ped.sync_to_physics = false
	var pcs := CollisionShape3D.new()
	var pc := CapsuleShape3D.new()
	pc.radius = 0.28
	pc.height = 1.7
	pcs.shape = pc
	pcs.position.y = 0.85
	ped.add_child(pcs)
	get_tree().root.add_child(ped)
	# the door's tip, open: 0.85 m out along the open door from the hinge
	var hinge := car.global_transform * car.model.bone_position(DOOR)
	var tip := car.global_transform * (car.model.bone_position(DOOR) + Basis(Vector3.UP, float(car.model.door_joint(DOOR)[1])) * Vector3(0, 0, 0.75))
	var outward := (tip - hinge)
	outward.y = 0.0
	# walks at the door's outer face (from the front of the car), towards the rear
	var start := tip + Vector3(0, 0, -2.0)
	start.y = car.global_position.y - 0.6
	ped.global_position = start
	await _frames(2)
	var t := 0.0
	while t < 2.5:
		ped.global_position += Vector3(0, 0, 1.3 / 72.0)
		await get_tree().physics_frame
		t += 1.0 / 72.0
	var a1 := _angle(car, DOOR)
	print("  walker: door %.0f -> %.0f deg" % [rad_to_deg(a0), rad_to_deg(a1)])
	check(a1 < a0 - 0.15, "a walker pushes the open door (%.0f -> %.0f deg)" % [rad_to_deg(a0), rad_to_deg(a1)])
	check(not car.parts_off.has(DOOR), "a walker does not break the door off")
	ped.queue_free()
	car.queue_free()
	await _frames(5)

func _test_old(at: Vector3) -> void:
	var car := await _spawn("tailgater", at)
	if car == null:
		return
	VehicleDoorsScript.enabled = false
	car.model.set_door(DOOR, 1.0)
	await _frames(10)
	check(VehicleDoorsScript.of(car) == null, "QC_OLD_DOORS: no door physics (the door is only posed)")
	check(_angle(car, DOOR) > 1.0, "QC_OLD_DOORS: the door stays where it was set")
	VehicleDoorsScript.enabled = true
	car.queue_free()
	await _frames(5)
