extends Node
## Playtest 11-07 evening, on the real data (skipped without it): a car under sustained pistol fire
##   * damage: a taxi shot at its door (mid car, away from the engine) and one at its rear (the tank's fallback
##     place), with QC_OLD_VEH_SHOT_DAMAGE (as before) and without: shots to smoke / fire / explosion;
##   * holes: shots at the bonnet from standing eye height ahead: the hit on the visible body (VehicleSurface), how far
##     under the hull's point, the hole decals;
##   * lamps: a shot at each head lamp and a tail lamp: broken, the zone "lamp".
## Run by test_vehicle_shots_1107.gd.

const Surface := preload("res://scripts/combat/vehicle_surface.gd")
var fails := 0
var _shooter: Node3D

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _phys(n: int) -> void:
	for i in n:
		await get_tree().physics_frame

func run() -> int:
	if not FileAccess.file_exists("res://gamedata/vehicles/taxi/vehicle.json") or not VehicleHits.exists():
		print("skip  (vehicles / impacts.json not exported)")
		return 0
	var fl := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(800, 1, 800)
	cs.shape = box
	cs.position.y = -0.5
	fl.add_child(cs)
	get_tree().root.add_child(fl)
	_shooter = Node3D.new()
	get_tree().root.add_child(_shooter)
	await _holes()
	await _lamps()
	for old in [true, false]:
		await _sustained(old, "door")
		await _sustained(old, "rear")
	Surface.clear()
	return fails

func _spawn(at: Vector3) -> GtaVehicle:
	var car: GtaVehicle = (load("res://scripts/vehicles/gta_vehicle.gd") as GDScript).new()
	get_tree().root.add_child(car)
	car.spawn("taxi")
	car.global_position = at + Vector3.UP * 1.0
	await _phys(80)
	car.freeze = true
	return car

func _shoot(car: GtaVehicle, from: Vector3, at_local: Vector3) -> Dictionary:
	var to: Vector3 = car.global_transform * at_local
	return CombatHits.shoot(_shooter, from, (to - from).normalized(), WeaponData.get_info("WEAPON_PISTOL"))

func _holes() -> void:
	var car := await _spawn(Vector3(0, 0, 0))
	var fwd := -car.global_basis.z
	var eye := car.global_position + fwd * (absf(car.hull_min.z) + 6.0)
	eye.y = car.global_position.y + car.hull_min.y + 1.6
	# (the bonnet bone is its hinge, at the windscreen's foot: the panel's middle is ~0.6 m ahead of it)
	var bonnet := (car.model.bone_position("bonnet") if car.model.bone_index("bonnet") >= 0 else Vector3(0, 0.4, -1.1)) + Vector3(0, 0, -0.6)
	# the first hit starts the model's surface on its worker; then the next ones land on it
	VehicleHits.old_body_holes = false
	_shoot(car, eye, bonnet + Vector3(0.3, 0.0, 0.0))
	for i in 120:
		await get_tree().process_frame
		if Surface.ray(car, Vector3(0, 5, -1.2), Vector3.DOWN, 10.0).size() > 0:
			break
	var d0 := VehicleHits.decal_count()
	var on_body := 0
	var gaps: Array = []
	var hull_gaps: Array = []
	for k in 4:
		var target := bonnet + Vector3(-0.4 + 0.25 * k, 0.0, -0.15 + 0.1 * k)
		var to: Vector3 = car.global_transform * target
		var dir := (to - eye).normalized()
		# the hull's own point along the same ray (where the hole went before): the physics ray
		var q := PhysicsRayQueryParameters3D.create(eye, eye + dir * 20.0)
		var hh := car.get_world_3d().direct_space_state.intersect_ray(q)
		var h0 := int(Surface.stats["hits"])
		var r := _shoot(car, eye, target)
		var hp: Vector3 = r.get("position", Vector3.ZERO)
		if str(r.get("zone", "")) == "body" and int(Surface.stats["hits"]) > h0:
			on_body += 1
		gaps.append(snappedf(hp.distance_to(to), 0.01))
		if not hh.is_empty():
			hull_gaps.append(snappedf((hh["position"] as Vector3).distance_to(to), 0.01))
		await _phys(2)
	var dec := VehicleHits.decal_count() - d0
	print("     holes: %d / 4 on the visible body; hit to the bonnet's surface %s m, the hull's point to it %s m; decals +%d; surface %s" % [
		on_body, gaps, hull_gaps, dec, Surface.stats])
	check(on_body == 4, "bonnet shots from eye height land on the visible body (%d / 4)" % on_body)
	check(gaps.all(func(g): return float(g) < 0.15), "each within 0.15 m of the aim point on the panel (%s)" % [gaps])
	check(dec >= 3, "and leave their holes (+%d)" % dec)
	car.queue_free()
	await _phys(2)

func _lamps() -> void:
	var car := await _spawn(Vector3(40, 0, 0))
	var fwd := -car.global_basis.z
	var broken: Array = []
	var zones: Array = []
	for b in ["headlight_l", "headlight_r", "taillight_l"]:
		if car.model.bone_index(b) < 0:
			continue
		var lp := car.model.bone_position(b)
		var from: Vector3 = car.global_transform * (lp + Vector3(0, 0.6, -6.0 if b.begins_with("head") else 6.0))
		var r := _shoot(car, from, lp)
		zones.append("%s:%s" % [b, r.get("zone", r.get("kind", "?"))])
		if car.model.is_broken(b):
			broken.append(b)
		await _phys(2)
	print("     lamps: %s, broken %s" % [zones, broken])
	check(broken.size() == 3, "head and tail lamps shot out (%s)" % [broken])
	car.queue_free()
	await _phys(2)

func _sustained(old: bool, where: String) -> void:
	VehicleHits.old_shot_damage = old
	VehicleDamage._old_shot_damage = old
	var car := await _spawn(Vector3(80 + (0 if old else 40), 0, (0 if where == "door" else 30)))
	var side := car.global_basis.x
	# the door: mid car, away from the engine; the tank: its place (petroltank bone, else the fallback low at the rear),
	# shot from the side
	var tank := VehicleDamage.petrol_point_of(car)
	var at_local := Vector3(car.hull_min.x, 0.1, 0.1) if where == "door" else Vector3(car.hull_min.x, tank.y, tank.z)
	var from: Vector3 = car.global_transform * at_local - side * 4.0 + Vector3.UP * 0.4
	var dmg := VehicleDamage.of(car)
	var smoke := -1
	var fire := -1
	var shots := 0
	var t := 0.0
	var boom_t := -1.0
	while shots < 400 and not dmg.exploded:
		var jitter := Vector3(0, randf_range(-0.1, 0.1), randf_range(-0.2, 0.2))
		_shoot(car, from, at_local + jitter)
		shots += 1
		if smoke < 0 and car.engine_health < VehicleDamage.SMOKE_BELOW:
			smoke = shots
		if fire < 0 and (car.engine_health <= 0.0 or dmg.petrol_tank_health <= 0.0):
			fire = shots
		await _phys(6)   # (a pistol's rate: ~10 shots a second)
		t += 0.1
	# after the last shot: the burn's own clock to the explosion
	var wait := 0.0
	while not dmg.exploded and wait < 20.0 and (car.engine_health <= 0.0 or dmg.petrol_tank_health <= 0.0):
		await _phys(6)
		wait += 0.1
	print("     %s, shots at the %s: smoke at %d, fire at %d, exploded %s after %d shots + %.1f s (engine %.0f, tank %.0f)" % [
		"old" if old else "new", where, smoke, fire, dmg.exploded, shots, wait, car.engine_health, dmg.petrol_tank_health])
	if old:
		if where == "door":
			check(not dmg.exploded, "before: 400 shots at the door never blow the taxi up (the playtest)")
	else:
		check(dmg.exploded, "sustained fire at the %s: on fire at shot %d, blown up (%d shots + %.1f s)" % [where, fire, shots, wait])
	car.queue_free()
	VehicleHits.old_shot_damage = false
	VehicleDamage._old_shot_damage = false
	await _phys(4)
