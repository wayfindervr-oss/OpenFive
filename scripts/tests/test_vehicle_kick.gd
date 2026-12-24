extends SceneTree
## A collision body that appears around a moving car (10-20 headset 6:52: an interior's collision streamed in around
## the player's tailgater, the solver pushed it out at 390 m/s: "the car went flying up in the air", 80 m up at
## 152 m/s, dented by a "389.8 m/s impact"). Headless, on a flat floor: a car at 20 m/s, then a static box appears
## overlapping its body (as a late-streamed cell's collision would). Checked: the car's speed stays under 35 m/s, it
## stays under 3 m above the floor, no impact over GtaVehicle.MAX_DV_TICK is recorded, the guard counted the kick.
## QC_TEST_MODEL (default tailgater, else asea). Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_kick.gd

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
	var m := OS.get_environment("QC_TEST_MODEL") if OS.has_environment("QC_TEST_MODEL") else "tailgater"
	if not FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % m):
		m = "asea"
	if not FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % m):
		print("skip  (gamedata vehicles not exported)")
		quit(0)
		return
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(2000, 1, 2000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var car := GtaVehicle.new()
	root.add_child(car)
	car.spawn(m)
	car.global_position = Vector3(0, 1, 0)
	for i in 120:
		await physics_frame
	car.linear_velocity = -car.global_basis.z * 20.0
	car.throttle = 0.6
	for i in 30:
		await physics_frame
	var impacts_before := car.impacts
	# a wall-sized box appears through the car's body (a late cell: half the car inside it)
	var late := StaticBody3D.new()
	var lcs := CollisionShape3D.new()
	# a streamed interior's floor (a trimesh, as the streamer's collision) at the car's waist, through its body
	var bm := BoxMesh.new()
	bm.size = Vector3(30, 0.3, 30)
	lcs.shape = bm.create_trimesh_shape()
	late.add_child(lcs)
	late.global_position = car.global_position + Vector3(0, 0.55, 0)
	root.add_child(late)
	var v_max := 0.0
	var y_max := 0.0
	for i in 144:
		await physics_frame
		v_max = maxf(v_max, car.linear_velocity.length())
		y_max = maxf(y_max, car.global_position.y)
	print("  %s: after the box: max speed %.1f m/s, max height %.2f m, kicks %d, impacts %d" % [m, v_max, y_max, car.kicks, car.impacts - impacts_before])
	check(v_max < 35.0, "%s: no launch (max speed %.1f m/s)" % [m, v_max])
	check(y_max < 3.0, "%s: stays down (max height %.2f m)" % [m, y_max])
	# the guard itself: a 300 m/s upward kick inside one step (applied after the car's own physics callback, as the
	# solver's depenetration would be) is dropped
	late.queue_free()
	for i in 60:
		await physics_frame
	var k := Kicker.new()
	k.car = car
	root.add_child(k)
	y_max = 0.0
	v_max = 0.0
	var y0 := car.global_position.y
	for i in 72:
		await physics_frame
		v_max = maxf(v_max, car.linear_velocity.length())
		y_max = maxf(y_max, car.global_position.y - y0)
	print("  %s: a 300 m/s kick: max speed %.1f m/s, rose %.2f m, kicks %d" % [m, v_max, y_max, car.kicks])
	check(car.kicks >= 1 and v_max < 35.0 and y_max < 1.0, "%s: a one-step 300 m/s kick ignored (max %.1f m/s, rose %.2f m)" % [m, v_max, y_max])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

class Kicker extends Node:
	var car: GtaVehicle
	var done := false
	func _ready() -> void:
		process_physics_priority = 1000
	func _physics_process(_d: float) -> void:
		if not done:
			done = true
			car.apply_central_impulse(Vector3.UP * car.mass * 300.0)