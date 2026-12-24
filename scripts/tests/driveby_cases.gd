extends Node
## The cases of test_driveby.gd (see there).

const DriveBy := preload("res://scripts/combat/drive_by.gd")

class FakePlayer extends StaticBody3D:
	var seated := false
	var head: Camera3D

class FakeDriver extends Node:
	var current: GtaVehicle
	var driveby := false

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func run() -> int:
	if not DriveBy.exists() or not FileAccess.file_exists("res://gamedata/weapons/weapons.json"):
		print("skip  (driveby.json / weapons not exported: converter/driveby_data.py)")
		return 0
	# the data
	var car_info := DriveBy.seat_info("tailgater", 0)
	check(car_info == "DRIVEBY_STANDARD_FRONT_LEFT", "a car's driver seat: DRIVEBY_STANDARD_FRONT_LEFT (%s)" % car_info)
	check(DriveBy.allows(car_info, "WEAPON_PISTOL") and DriveBy.allows(car_info, "WEAPON_MICROSMG"), "the driver may use the pistol and the micro SMG")
	check(not DriveBy.allows(car_info, "WEAPON_SMG") and not DriveBy.allows(car_info, "WEAPON_CARBINERIFLE") \
		and not DriveBy.allows(car_info, "WEAPON_SAWNOFFSHOTGUN"), "but not the SMG, a rifle or the sawn-off (two-handed)")
	check(not DriveBy.allows(car_info, "WEAPON_GRENADE") and not DriveBy.allows(car_info, WeaponData.UNARMED), "no thrown weapon or fists as a gun")
	var bike_info := DriveBy.seat_info("bati", 0)
	check(bike_info.begins_with("DRIVEBY_BIKE") and DriveBy.allows(bike_info, "WEAPON_SAWNOFFSHOTGUN") and DriveBy.allows(bike_info, "WEAPON_PISTOL"),
		"a bike's rider (%s) may use the pistol and the sawn-off" % bike_info)
	check(DriveBy.in_sweep(car_info, Basis(), Vector3.LEFT) and DriveBy.in_sweep(car_info, Basis(), Vector3.BACK),
		"the standard seat's sweep covers every heading (-180..180)")
	check(is_equal_approx(VehicleDriver.driveby_throttle(1.0), 1.0) and VehicleDriver.driveby_throttle(-1.0) == 0.0 \
		and VehicleDriver.driveby_throttle(0.05) == 0.0, "drive-by throttle: the left stick forward, with the dead zone")
	# the player
	if not FileAccess.file_exists("res://gamedata/vehicles/tailgater/vehicle.json"):
		print("skip  (tailgater not exported: the player part)")
		return fails
	var scene := Node3D.new()
	get_tree().root.add_child(scene)
	get_tree().current_scene = scene
	var player := FakePlayer.new()
	var cam := Camera3D.new()
	player.add_child(cam)
	player.head = cam
	scene.add_child(player)
	var driver := FakeDriver.new()
	driver.name = "VehicleDriver"
	scene.add_child(driver)
	var car := GtaVehicle.new()
	scene.add_child(car)
	check(car.spawn("tailgater"), "the car spawns")
	car.freeze = true
	driver.current = car
	var pw := PlayerWeapons.attach(player)
	for i in 5:
		await get_tree().process_frame
	# 11-01 evening: the gun is posed after VehicleDriver places the seated rig (priority 0) and the vehicle's
	# interpolated visual (-10), before the body follows it (VrBody 100)
	check(pw.process_priority > 0 and pw.process_priority < 100 and pw.process_priority > car.process_priority,
		"the weapons process after the rig's placement, before the body (%d)" % pw.process_priority)
	player.seated = true
	pw.select(pw.weapons.find("WEAPON_CARBINERIFLE"))
	for i in 60:
		if pw.held != null:
			break
		await get_tree().process_frame
	check(pw.toggle_driveby(), "seated: right B draws the drive-by gun")
	for i in 120:
		if pw.held != null and pw.held.weapon_name != "WEAPON_CARBINERIFLE":
			break
		await get_tree().process_frame
	check(pw.driveby and pw.held != null and DriveBy.allows(car_info, pw.held.weapon_name),
		"a carbine in hand: the seat's allowed gun instead (%s)" % (pw.held.weapon_name if pw.held else "none"))
	check(driver.driveby, "the driver's controls switch to the drive-by mapping")
	await get_tree().process_frame
	await get_tree().process_frame
	check(pw.held != null and pw.held.visible, "the gun shows while seated")
	check(car.get_rid() in pw._exclude(), "its shots leave the player's own car")
	pw.toggle_driveby()
	await get_tree().process_frame
	check(not pw.driveby and not driver.driveby and not pw.held.visible, "right B again puts it away (hidden, driving controls back)")
	pw.toggle_driveby()
	player.seated = false
	await get_tree().process_frame
	await get_tree().process_frame
	check(not pw.driveby and not driver.driveby, "getting out ends the drive-by")
	return fails
