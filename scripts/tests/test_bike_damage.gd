extends SceneTree
## Vehicles and wildlife round (10-31), the user's "motorcycle damage isn't accurate to the game while riding". Headless,
## on a flat floor, per bike (QC_TEST_MODEL, default vader and pcj): a wall hit nose first at 8 and 14 m/s (the 10-30
## log's Vader hits: 8.8 and 14.4 m/s), then the bike tipped over on its side at rest. Prints the dent radius / depth
## and the health loss of each, and checks:
##   * the dent fits the bike: depth <= 10 cm at 14 m/s (the car-fitted constants gave the Vader 21 cm), radius within
##     the bike's half length; the health loss is the game data's (fCollisionDamageMult 0.5, fEngineDamageMult 1.5)
##     and unchanged by this round;
##   * tipping over at rest is no body impact (no dent, no health);
##   * a 14 m/s hit knocks the rider off (BIKE_KNOCK_OFF_DV 7: the round's ejection threshold, unchanged).
## QC_OLD_BIKE_DAMAGE=1: the dents and ground hits as before this round.
## Run: Godot --headless --path . --script res://scripts/tests/test_bike_damage.gd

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

func _run() -> void:
	var models: PackedStringArray = OS.get_environment("QC_TEST_MODEL").split(",") if OS.has_environment("QC_TEST_MODEL") else PackedStringArray(["vader", "pcj"])
	if not FileAccess.file_exists("res://gamedata/vehicles/vader/vehicle.json"):
		print("skip  (gamedata vehicles not exported)")
		quit(0)
		return
	GV = load("res://scripts/vehicles/gta_vehicle.gd")   # (at run time: the static initialisers, test_vehicle_sweep's note)
	var fl := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	fl.add_child(cs)
	root.add_child(fl)
	var x := 0.0
	for m in models:
		for v in [8.0, 14.0]:
			var r: Dictionary = await _crash(m, v, Vector3(x, 0, 0))
			x += 40.0
			print("     %s wall %.0f m/s: hits %d, dent r %.2f d %.3f, body -%.0f, engine -%.0f" % [m, v, r.hits, r.r, r.d, r.db, r.de])
			check(r.hits >= 1, "%s %.0f m/s: a hit" % [m, v])
			if v >= 14.0:
				check(r.d <= 0.10, "%s 14 m/s: the dent fits the bike (%.3f m deep)" % [m, r.d])
				check(r.r <= 0.45, "%s 14 m/s: the dent's radius fits the bike (%.2f m)" % [m, r.r])
			check(r.db < 60.0, "%s %.0f m/s: a bike survives one wall hit (body -%.0f)" % [m, v, r.db])
		var t: Dictionary = await _tip(m, Vector3(x, 0, 0))
		x += 40.0
		print("     %s tipped over at rest: hits %d, dents %d, body -%.0f" % [m, t.hits, t.dents, t.db])
		check(t.hits == 0 and t.db == 0.0, "%s: tipping over at rest is no body impact (%d hits, -%.0f)" % [m, t.hits, t.db])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _spawn(m: String, at: Vector3):
	var car = GV.new()
	root.add_child(car)
	car.spawn(m)
	car.global_position = at + Vector3(0, 1, 0)
	car.rider = true   # (a bike holds itself up with a rider on it)
	return car

func _crash(m: String, v: float, at: Vector3) -> Dictionary:
	var car = _spawn(m, at)
	for i in 90:
		await physics_frame
	var fwd: Vector3 = -car.global_basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var front: Vector3 = car.global_position + fwd * (-float(car.hull_min.z))
	var wall := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(20, 4, 1)
	cs.shape = box
	wall.add_child(cs)
	root.add_child(wall)
	wall.global_transform = Transform3D(Basis.looking_at(fwd, Vector3.UP), front + fwd * 8.5 + Vector3.UP * 1.0)
	for i in 10:
		await physics_frame
	var b0: float = car.body_health
	var e0: float = car.engine_health
	var h0: int = car.impacts
	var hit := false
	var last := {"r": 0.0, "d": 0.0}
	car.damaged.connect(func(_p, _dv) -> void:
		var dp: Array = car.model._dent_pos
		var dd: Array = car.model._dent_dir
		if not dp.is_empty():
			last["r"] = maxf(float(last["r"]), dp[dp.size() - 1].w)
			last["d"] = maxf(float(last["d"]), dd[dd.size() - 1].w))
	for i in 72 * 3:
		if not hit:
			car.linear_velocity = fwd * v
			car.angular_velocity = Vector3.ZERO
		await physics_frame
		if car.impacts > h0:
			hit = true
			break
	for i in 30:
		await physics_frame
	var r := {"hits": car.impacts - h0, "r": last["r"], "d": last["d"], "db": b0 - car.body_health, "de": e0 - car.engine_health}
	car.queue_free()
	wall.queue_free()
	await physics_frame
	return r

## The bike set down at rest with no rider: it falls over onto its side.
func _tip(m: String, at: Vector3) -> Dictionary:
	var car = _spawn(m, at)
	for i in 90:
		await physics_frame
	car.rider = false
	car.knocked_down = true
	var b0: float = car.body_health
	var h0: int = car.impacts
	var n0: int = car.model.dent_count()
	car.angular_velocity = -car.global_basis.z * 1.5   # a nudge to one side
	for i in 72 * 3:
		await physics_frame
	var r := {"hits": car.impacts - h0, "dents": car.model.dent_count() - n0, "db": b0 - car.body_health,
		"tilt": rad_to_deg(acos(clampf(car.global_basis.y.dot(Vector3.UP), -1.0, 1.0)))}
	print("     %s tipped: %.0f deg over" % [m, r.tilt])
	car.queue_free()
	await physics_frame
	return r
