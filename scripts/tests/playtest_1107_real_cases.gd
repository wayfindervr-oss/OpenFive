extends Node
## 11-07 playtest fixes on the real data (skipped without the export). Run by test_playtest_1107.gd.
##   * the taxi shot from ahead at standing eye height (1.6 m, 6 m off its nose) at the windscreen's lower / middle /
##     upper glass: the zone the bullet takes with QC_OLD_GLASS_SLACK (ZONE_SLACK) and with GLASS_SLACK, the crack
##     decals added;
##   * a car on a flat floor with the surface forced to DIRT_DRY: the wheel effects' throw (their GTA +Y in Godot
##     world) against the car's travel, moving (a handbrake slide) and in a standing burnout.

const WFX := preload("res://scripts/vehicles/vehicle_wheel_fx.gd")
const GODOT := Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))
var fails := 0
var _floor: StaticBody3D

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
	_floor = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(600, 1, 600)
	cs.shape = box
	cs.position.y = -0.5
	_floor.add_child(cs)
	get_tree().root.add_child(_floor)
	var cam := Camera3D.new()
	get_tree().root.add_child(cam)
	cam.global_position = Vector3(0, 2, 8)
	await _glass(true)
	await _glass(false)
	await _dirt()
	return fails

func _spawn(m: String, at: Vector3) -> GtaVehicle:
	var car: GtaVehicle = (load("res://scripts/vehicles/gta_vehicle.gd") as GDScript).new()
	get_tree().root.add_child(car)
	car.spawn(m)
	car.global_position = at + Vector3.UP * 1.0
	return car

func _glass(old: bool) -> void:
	VehicleHits.old_glass_slack = old
	var car := _spawn("taxi", Vector3(0, 0, 0) if old else Vector3(40, 0, 0))
	await _phys(90)
	car.freeze = true
	var boxes := car.model.glass_boxes()
	check(boxes.has("windscreen"), "taxi: a windscreen glass box (%s)" % [boxes.keys()])
	if not boxes.has("windscreen"):
		car.queue_free()
		return
	var wb: AABB = boxes["windscreen"]
	var fwd := -car.global_basis.z
	var ground := car.global_position.y + car.hull_min.y
	var eye := car.global_position + fwd * (absf(car.hull_min.z) + 6.0)
	eye.y = ground + 1.6
	var shooter := Node3D.new()
	get_tree().root.add_child(shooter)
	var zones: Array = []
	var d0 := VehicleHits.decal_count()
	for f in [0.2, 0.35, 0.5, 0.7, 0.85]:
		# a point on the glass: the box's centre line at that share of its height (the pane runs corner to corner)
		var p_l := Vector3(wb.get_center().x, wb.position.y + wb.size.y * f, lerpf(wb.position.z, wb.end.z, f))   # (-Z ahead: the pane's foot is its front)
		var target: Vector3 = car.global_transform * p_l
		var r := CombatHits.shoot(shooter, eye, (target - eye).normalized(), WeaponData.get_info("WEAPON_PISTOL"))
		zones.append("%.2f:%s" % [f, r.get("zone", r.get("kind", "?"))])
		await _phys(2)
	var glass_n := zones.filter(func(z: String) -> bool: return z.ends_with(":glass")).size()
	var dec := VehicleHits.decal_count() - d0
	print("     %s: zones %s, decals +%d, windscreen broken %s" % ["ZONE_SLACK (old)" if old else "GLASS_SLACK", zones, dec,
		car.model.is_broken("windscreen")])
	if old:
		check(glass_n < 5, "the old reach: shots at the taxi's windscreen from eye height land on the bonnet (%d of 5 glass)" % glass_n)
	else:
		check(glass_n == 5, "GLASS_SLACK: every shot at the windscreen from eye height is a glass hit (%d of 5)" % glass_n)
		# (weaponfx.dat's duplicate-reject radius: a hole next to an earlier one adds no decal)
		check(dec >= 3, "  and leaves crack decals (+%d of 5 shots)" % dec)
	car.queue_free()
	shooter.queue_free()
	VehicleHits.old_glass_slack = false
	await _phys(2)

## The direction (Godot world) a running wheel effect throws: its GTA +Y.
static func _throw(inst: PtfxInstance) -> Vector3:
	return (GODOT * (inst.xform.basis * Vector3(0, 1, 0))).normalized()

func _dirt() -> void:
	if WFX.data().is_empty():
		print("skip  dirt (wheel_fx.json not exported)")
		return
	WFX.force_group = "DIRT_DRY"
	var car := _spawn("tailgater", Vector3(-60, 0, 0))
	await _phys(60)
	var m: Node = WFX.of(car)
	var mgr := PtfxManager.of(car)
	var cam := get_viewport().get_camera_3d()
	# up to speed, then a handbrake slide: the effects running against the travel
	for k in 200:
		car.throttle = 1.0 if car.speed < 14.0 else 0.2
		cam.global_position = car.global_position + Vector3(6, 3, 6)
		await get_tree().physics_frame
	var seen := 0
	var against := 0
	for k in 60:
		car.throttle = 0.0
		car.handbrake = true
		car.steer = 0.6
		cam.global_position = car.global_position + Vector3(6, 3, 6)
		await get_tree().physics_frame
		await get_tree().process_frame
		var v := car.linear_velocity
		v.y = 0.0
		if v.length() < 2.0:
			continue
		for st in m.cars:
			for s in st["w"]:
				var h := int(s["fric_h"])
				if h != 0 and mgr.instances.has(h):
					seen += 1
					var fwd := -car.global_basis.z
					var travel_dir := fwd * signf(car.speed)
					if _throw(mgr.instances[h]).dot(travel_dir) < -0.5:
						against += 1
	car.handbrake = false
	car.steer = 0.0
	var fx_name := str((WFX.row("DIRT_DRY", false).get("fric_fx", [""]) as Array)[0])
	print("     dirt slide (%s): %d effect-frames, %d thrown against the travel" % [fx_name, seen, against])
	check(seen > 0, "dirt slide: the friction effect runs (%s)" % fx_name)
	check(seen > 0 and against == seen, "dirt slide: every frame it throws back, against the car's travel (%d / %d)" % [against, seen])
	# stop, then a standing burnout: thrown backwards (gear ahead)
	for k in 150:
		car.brake = 1.0
		car.throttle = 0.0
		await get_tree().physics_frame
	seen = 0
	against = 0
	var flips := 0
	var gear_prev := car.gear
	var since_flip := 99
	for k in 120:
		car.brake = 1.0
		car.throttle = 1.0
		cam.global_position = car.global_position + Vector3(6, 3, 6)
		await get_tree().physics_frame
		await get_tree().process_frame
		since_flip += 1
		if signi(car.gear) != signi(gear_prev) and (car.gear < 0) != (gear_prev < 0):
			flips += 1
			since_flip = 0
		gear_prev = car.gear
		if since_flip <= 1:
			continue   # (the frame the gear flips ahead / astern: the effect follows its offset a frame late)
		for st in m.cars:
			for s in st["w"]:
				for hk in ["fric_h", "burn_h"]:
					var h := int(s[hk])
					if h != 0 and mgr.instances.has(h):
						seen += 1
						# (the footbrake at a standstill selects reverse: a tyre spinning astern throws ahead)
						var drive := -car.global_basis.z * (-1.0 if car.gear < 0 else 1.0)
						var dt := _throw(mgr.instances[h]).dot(drive)
						if dt < -0.5:
							against += 1
						elif seen - against <= 4:
							print("     (burnout frame %d: %s dot %.2f, speed %.2f, gear %d, spin %s)" % [k, hk, dt, car.speed,
								car.gear, s.get("sl", Vector2.ZERO)])
	print("     dirt burnout: %d effect-frames, %d thrown against the drive (its gear); %d gear flips (their frame skipped)" % [seen, against, flips])
	check(seen > 0 and against == seen, "dirt burnout: thrown out against the drive, behind a forward spin (%d / %d)" % [against, seen])
	WFX.force_group = ""
	car.queue_free()
	await _phys(2)
