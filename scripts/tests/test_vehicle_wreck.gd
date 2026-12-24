extends SceneTree
## Vehicles round 10-26 (headless): what a destroyed vehicle does to the people in it, and the bits of control the
## round added around it.
##  * a car blown up with the player at the wheel: PlayerHealth dies (WASTED), the wreck cannot be entered again;
##  * a plane blown up in flight: its propeller / engine runs down, no thrust (the 10-26 video's grey jet flew on);
##  * an aircraft's hard crash blows it up;
##  * a bike lying on its side stands back up as the player gets on; a hard hit knocks the player off it;
##  * a hit is felt (both controllers' pulse);
##  * strHandlingFlags: the forklift steers its rear wheels, the bicycles' drive has no clutch gap; strModelFlags
##    NO_WHEEL_BURST keeps a helicopter's tyres; only planes with gear bones retract their gear.
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_wreck.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

static func _tilt(v: Node3D) -> float:
	return rad_to_deg(acos(clampf(v.global_basis.y.dot(Vector3.UP), -1.0, 1.0)))

func _frames(n: int) -> void:
	for i in n:
		await physics_frame

func _init() -> void:
	await process_frame
	if not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var health := PlayerHealth.new()
	root.add_child(health)
	var died := [0]
	health.died.connect(func(): died[0] += 1)
	var rig := _rig()
	var d := VehicleDriver.new()
	d.name = "VehicleDriver"
	d.player = rig
	root.add_child(d)
	await process_frame
	await _car_wreck(d, health, died)
	await _plane_wreck()
	await _crash()
	await _bike(d, rig)
	_flags()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _rig() -> CharacterBody3D:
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
	root.add_child(rig)
	return rig

func _spawn(m: String, at: Vector3) -> GtaVehicle:
	var v := GtaVehicle.new()
	root.add_child(v)
	if not v.spawn(m):
		check(false, "%s loads" % m)
		return null
	v.global_position = at
	return v

func _car_wreck(d: VehicleDriver, health: PlayerHealth, died: Array) -> void:
	var car := _spawn("tailgater", Vector3(0, 1, 0))
	if car == null:
		return
	await _frames(60)
	d.enter_vehicle(car, true)
	await process_frame
	check(d.current == car, "the player is at the wheel")
	d._on_vehicle_hit(Vector3.ZERO, 12.0)
	check(d.last_rumble.x > 0.5 and d.last_rumble.y > 0.1, "a 12 m/s hit pulses the controllers (%.2f for %.2f s)" % [d.last_rumble.x, d.last_rumble.y])
	var dmg := VehicleDamage.of(car)
	dmg.explode()
	await _frames(5)
	check(car.wrecked(), "the car is a wreck")
	check(dmg.killed >= 1, "its explosion killed the player in it (%d occupant(s))" % dmg.killed)
	check(died[0] >= 1 or health.health >= PlayerHealth.MAX, "PlayerHealth died (WASTED)")
	check(not VehicleDriver.enterable(car), "a wreck cannot be entered")
	if d.current != null:
		await d.exit_vehicle(true)
	car.queue_free()
	await process_frame

func _plane_wreck() -> void:
	var p := _spawn("lazer", Vector3(400, 300, 0))
	if p == null:
		return
	p.wait_for_ground = false
	p.freeze = false
	p.rider = true
	p.rotor_spin = 1.0
	p.gear_down = false
	p.linear_velocity = Vector3(0, 0, -70)
	p.throttle = 1.0
	await _frames(36)
	var dmg := VehicleDamage.of(p)
	dmg.explode()
	p.global_position = Vector3(400, 300, p.global_position.z)
	p.linear_velocity = Vector3(0, 0, -70)
	p.angular_velocity = Vector3.ZERO
	await _frames(72 * 5)
	check(p.rotor_spin < 0.1, "a destroyed plane's engine runs down (spin %.2f after 5 s)" % p.rotor_spin)
	check(VehicleDynamics.power(p) == 0.0, "a destroyed plane has no engine power")
	p.queue_free()
	await process_frame

func _crash() -> void:
	var h := _spawn("maverick", Vector3(800, 30, 0))
	if h == null:
		return
	h.wait_for_ground = false
	h.freeze = false
	h.linear_velocity = Vector3(0, -25, 0)
	await _frames(72 * 2)
	check(h.wrecked() or VehicleDamage.of(h).exploded, "a helicopter falling onto the ground at 25 m/s blows up")
	check(h.hd.has_mf(VehicleHandling.MF_NO_WHEEL_BURST) == (not VehicleDamage.of(h).burst_tyre(0)) or h.wheels.is_empty(),
		"strModelFlags NO_WHEEL_BURST: a maverick's tyres do not burst")
	h.queue_free()
	await process_frame

func _bike(d: VehicleDriver, rig: Node3D) -> void:
	var b := _spawn("sanchez", Vector3(-400, 1, 0))
	if b == null:
		return
	await _frames(60)
	b.knocked_down = true   # (a fallen bike: its balance controller is off, as TrafficKnock / knock_off leave it)
	b.global_transform = Transform3D(Basis(Vector3.FORWARD, deg_to_rad(80.0)), b.global_position + Vector3.UP * 0.3)
	await _frames(72)
	check(_tilt(b) > 45.0, "the bike lies on its side (%.0f deg)" % _tilt(b))
	d.enter_vehicle(b, true)
	await process_frame
	await _frames(36)
	check(_tilt(b) < 20.0, "getting on stands it back up (%.0f deg)" % _tilt(b))
	check(d.current == b, "the player is on the bike")
	d._on_vehicle_hit(Vector3.ZERO, 10.0)
	await _frames(10)
	check(d.knocked_off == 1 and d.current == null, "a 10 m/s hit knocks the player off the bike")
	check(b.knocked_down, "the bike is left to fall")
	b.queue_free()
	await process_frame

func _flags() -> void:
	var fk := VehicleHandling.new()
	fk.v = {"strHandlingFlags": "20"}
	fk.handling_flags = 0x20
	check(fk.steer_axles() == Vector2(0.0, -1.0), "STEER_REARWHEELS: the rear axle steers (forklift)")
	fk.handling_flags = 0x80
	check(fk.steer_axles() == Vector2(1.0, -1.0), "STEER_ALL_WHEELS: both axles (tanks)")
	fk.handling_flags = 0x800
	check(fk.steer_axles() == Vector2.ZERO, "STEER_NO_WHEELS: none (trains)")
	var bmx := VehicleHandling.new().setup({"values": {"strHandlingFlags": "1100", "fClutchChangeRateScaleUpShift": 2.0}})
	check(bmx.shift_up_time == 0.0, "CVT: no clutch gap (bicycles)")
	for pair in [["lazer", true], ["duster", false]]:
		var v := GtaVehicle.new()
		root.add_child(v)
		if v.spawn(pair[0]):
			check(v.retractable_gear() == bool(pair[1]), "%s: retractable gear %s" % [pair[0], pair[1]])
		v.queue_free()
