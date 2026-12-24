extends SceneTree
## Kerb strikes (the 10-19 headset run, video 4:56: a car hit a kerb at ~20 m/s and rolled over; in the game a kerb
## strike at speed bounces the car, which stays on its wheels). Each car drives at a 0.18 m kerb (GTA's city kerbs
## are 0.15-0.2 m: the pavement slabs of the map collision) at SPEEDS x ANGLES (the angle between the heading and
## the kerb line), coasting from 1 m before it; afterwards the car must be on its wheels (body up within 30 deg of
## vertical), not kicked round (yaw rate under 20 deg/s: the same run's 3:57 "invisible object" was a glancing\n## kerb: the body's sill struck the kerb face; scripts/capture/veh_col_probe.gd found no static collision on that\n## road), and the peak roll is logged.
## QC_TEST_ONLY=a,b picks the models (default tailgater, baller, asea); skipped without gamedata/vehicles.
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_curb.gd

const KERB_H := 0.18
const SPEEDS := [10.0, 20.0, 28.0]
const ANGLES := [5.0, 15.0, 35.0, 60.0, 90.0]

var fails := 0
var flips := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	if not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	var models := ["tailgater", "baller", "asea"]
	if OS.has_environment("QC_TEST_ONLY"):
		models = Array(OS.get_environment("QC_TEST_ONLY").split(","))
	var lane := 0
	for m in models:
		for v in SPEEDS:
			for a in ANGLES:
				await _one(m, v, a, Vector3(lane * 200.0, 0, 0))
				lane += 1
	print("%d flip(s), %d failure(s)" % [flips, fails])
	quit(1 if fails > 0 else 0)

func _box(at: Vector3, size: Vector3) -> StaticBody3D:
	var b := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var bx := BoxShape3D.new()
	bx.size = size
	cs.shape = bx
	b.add_child(cs)
	b.position = at
	root.add_child(b)
	return b

func _one(m: String, v: float, ang: float, o: Vector3) -> void:
	# road (y 0) up to z = 0, pavement (y KERB_H) beyond it, the kerb face along x
	var road := _box(o + Vector3(0, -0.5, 60), Vector3(180, 1, 120))
	var pave := _box(o + Vector3(0, KERB_H - 0.5, -40), Vector3(180, 1, 80))
	var car := GtaVehicle.new()
	root.add_child(car)
	if not car.spawn(m):
		check(false, "%s loads" % m)
		return
	# heading: towards -z, turned `ang` from the kerb line (90 = straight at it)
	var yaw := deg_to_rad(90.0 - ang)
	var fwd := Vector3(-sin(yaw), 0, -cos(yaw))
	var start := o + Vector3(0, 0.6, 0) - fwd * (6.0 / maxf(sin(deg_to_rad(ang)), 0.2))
	car.global_transform = Transform3D(Basis(Vector3.UP, yaw), start)
	car.rider = true
	for i in 60:
		await physics_frame
	car.linear_velocity = fwd * v
	var max_roll := 0.0
	var max_pitch := 0.0
	var min_up := 1.0
	var max_yaw_rate := 0.0
	var v_min := v
	for i in 72 * 4:
		await physics_frame
		# the kerb is reached coasting (no throttle, no brake), the wheel straight
		var up := car.global_basis.y
		min_up = minf(min_up, up.y)
		max_yaw_rate = maxf(max_yaw_rate, absf(rad_to_deg(car.angular_velocity.y)))
		if i < 72:
			v_min = minf(v_min, car.linear_velocity.length())
		max_roll = maxf(max_roll, absf(rad_to_deg(asin(clampf(car.global_basis.x.y, -1, 1)))))
		max_pitch = maxf(max_pitch, absf(rad_to_deg(asin(clampf(-car.global_basis.z.y, -1, 1)))))
	var upright := car.global_basis.y.y > cos(deg_to_rad(30.0))
	if not upright:
		flips += 1
	print("  %s %4.0f m/s %3.0f deg: peak roll %5.1f, pitch %5.1f, yaw rate %5.1f deg/s, speed after 1 s %.1f, min up %.2f, final speed %.1f%s" % [m, v, ang, max_roll, max_pitch, max_yaw_rate, v_min,
		min_up, car.linear_velocity.length(), "" if upright else "  ROLLED OVER"])
	check(upright, "%s at %.0f m/s, %.0f deg to the kerb: on its wheels" % [m, v, ang])
	# the 3:57 jolt: a glancing kerb kicked the car round (until the kerb round 26-41 deg/s at 5 deg, 141 at 35 deg)
	check(max_yaw_rate < 20.0, "%s at %.0f m/s, %.0f deg to the kerb: no yaw kick (%.1f deg/s)" % [m, v, ang, max_yaw_rate])
	car.queue_free()
	road.queue_free()
	pave.queue_free()
	await physics_frame
