extends SceneTree
## Headset round 11-02: a car left on its roof smokes, catches fire and explodes (VehicleDamage.flipped_tick), for
## every car (traffic and the player's: the rule is in GtaVehicle's own step). Headless, on a flat floor:
##   * a car laid on its roof: smoking (engine < 400) by ~3 s, burning (<= 0) by ~4.5 s, exploded by ~18 s;
##   * the same car upright beside it: no engine damage;
##   * a car on its roof righted after 2 s: the drain stops, no fire.
## Run: Godot --headless --path . --script res://scripts/tests/test_flipped_car.gd  [QC_TEST_MODEL=<car>]

var fails := 0
var GV: GDScript

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _seconds(s: float) -> void:
	var n := int(s * Engine.physics_ticks_per_second)
	for i in n:
		await physics_frame

func _spawn(m: String, at: Vector3, roof: bool):
	var car = GV.new()
	root.add_child(car)
	car.spawn(m)
	car.global_transform = Transform3D(Basis(Vector3.FORWARD, PI) if roof else Basis(), at + Vector3(0, 1.6, 0))
	return car

func _run() -> void:
	var m := OS.get_environment("QC_TEST_MODEL") if OS.has_environment("QC_TEST_MODEL") else "taxi"
	if not FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % m):
		print("skip  (gamedata vehicles not exported)")
		quit(0)
		return
	GV = load("res://scripts/vehicles/gta_vehicle.gd")
	var fl := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 400)
	cs.shape = box
	cs.position.y = -0.5
	fl.add_child(cs)
	root.add_child(fl)
	var roof = _spawn(m, Vector3(0, 0, 0), true)
	var up = _spawn(m, Vector3(12, 0, 0), false)
	var righted = _spawn(m, Vector3(24, 0, 0), true)
	var t := 0.0
	var smoke_t := -1.0
	var fire_t := -1.0
	var boom_t := -1.0
	var righted_done := false
	while t < 22.0:
		await _seconds(0.25)
		t += 0.25
		if smoke_t < 0.0 and roof.engine_health < VehicleDamage.SMOKE_BELOW:
			smoke_t = t
		if fire_t < 0.0 and roof.engine_health <= 0.0:
			fire_t = t
		var d := roof.get_node_or_null("VehicleDamage") as VehicleDamage
		if boom_t < 0.0 and d != null and d.exploded:
			boom_t = t
		if not righted_done and t >= 2.0:
			righted_done = true
			righted.global_transform = Transform3D(Basis(), righted.global_position + Vector3(0, 1.0, 0))
			righted.linear_velocity = Vector3.ZERO
			righted.angular_velocity = Vector3.ZERO
	print("     %s on its roof: smoke at %.2f s, fire at %.2f s, explosion at %.2f s; up %.0f, righted %.0f" % [m, smoke_t, fire_t, boom_t, up.engine_health, righted.engine_health])
	check(roof.global_basis.y.y < VehicleDamage.FLIP_UP_Y, "the car lies on its roof (up %.2f)" % roof.global_basis.y.y)
	check(smoke_t > 0.0 and smoke_t <= 3.5, "on its roof: smoking within ~3 s (%.2f)" % smoke_t)
	check(fire_t > 0.0 and fire_t <= 5.0, "on its roof: on fire within ~4.5 s (%.2f)" % fire_t)
	check(boom_t > 0.0 and boom_t >= 12.0 and boom_t <= 19.0, "on its roof: explodes after ~15 s (%.2f)" % boom_t)
	check(up.engine_health >= 999.0, "upright: no damage (%.0f)" % up.engine_health)
	check(righted.engine_health > 0.0 and righted.engine_health < 1000.0, "righted after 2 s: the drain stopped before the fire (%.0f)" % righted.engine_health)
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
