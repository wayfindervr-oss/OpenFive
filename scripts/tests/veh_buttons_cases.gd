extends Node
## The cases of test_veh_buttons.gd (see there).

const VehButtons := preload("res://scripts/player/veh_buttons.gd")
const DriveBy := preload("res://scripts/combat/drive_by.gd")

var fails := 0
var rig: CharacterBody3D
var d: VehicleDriver
var pw: PlayerWeapons
var car: GtaVehicle

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

## A Touch button press as the rig fans it out: Player._on_xr_button (get in / out: VehButtons.is_interact) and
## PlayerWeapons._on_button (both controllers' button_pressed).
func press(button: String, left: bool) -> void:
	if VehButtons.is_interact(button, left):
		rig.interacted.emit()
	if pw != null:
		pw._on_button(button, not left)

func _settle(seconds: float) -> void:
	var t := Time.get_ticks_msec()
	while d._busy or Time.get_ticks_msec() - t < int(seconds * 1000.0):
		await get_tree().process_frame
		if Time.get_ticks_msec() - t > 15000:
			break

func run() -> int:
	var was_old: bool = VehButtons.old
	VehButtons.old = false
	# -- the bindings ------------------------------------------------------------------------------------------------
	check(VehButtons.is_interact("by_button", false) and not VehButtons.is_interact("ax_button", false)
		and not VehButtons.is_interact("ax_button", true) and not VehButtons.is_interact("by_button", true),
		"get in / out: the right B only (not right A, left X or left Y)")
	VehButtons.old = true
	check(VehButtons.is_interact("ax_button", false) and VehButtons.is_interact("ax_button", true) and not VehButtons.is_interact("by_button", false),
		"QC_OLD_VEH_BUTTONS: right A / left X as before, not B")
	VehButtons.old = false
	if not FileAccess.file_exists("res://gamedata/vehicles/tailgater/vehicle.json") or not DriveBy.exists() \
			or not FileAccess.file_exists("res://gamedata/weapons/weapons.json"):
		print("skip  (tailgater / driveby.json / weapons not exported: the rest)")
		VehButtons.old = was_old
		return fails
	VehicleDriver.entry_animated = false   # (the fade: the bindings are the test, not the clips)
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 400)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	get_tree().root.add_child(floor_body)
	car = GtaVehicle.new()
	get_tree().root.add_child(car)
	check(car.spawn("tailgater"), "the tailgater spawns")
	car.global_position = Vector3(0, 1.0, 0)
	car.handbrake = true
	for i in 120:
		await get_tree().physics_frame
	rig = CharacterBody3D.new()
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
	d = VehicleDriver.new()
	d.name = "VehicleDriver"
	d.player = rig
	get_tree().root.add_child(d)
	pw = PlayerWeapons.attach(rig)
	for i in 5:
		await get_tree().process_frame
	# beside the driver's door
	var seat := "seat_dside_f" if car.model.bone_index("seat_dside_f") >= 0 else "seat_f"
	var sp := car.model.bone_position(seat)
	var at := car.global_transform * Vector3(car.hull_min.x - 0.5, 0.0, sp.z)
	rig.global_position = Vector3(at.x, 0.0, at.z)
	await get_tree().physics_frame
	check(d.nearest_enterable() == car, "the rig stands at the tailgater's door")
	# -- B in, A / X not ---------------------------------------------------------------------------------------------
	press("ax_button", false)
	press("ax_button", true)
	await _settle(0.6)
	check(d.current == null, "on foot: right A and left X no longer get in")
	pw.wheel_open = true   # (the wheel's B pages it: no get in on that press)
	press("by_button", false)
	pw.wheel_open = false
	await _settle(0.6)
	check(d.current == null, "on foot: right B with the weapon wheel open is the wheel's")
	press("by_button", false)
	await _settle(0.8)
	check(d.current == car and bool(rig.get("seated")), "on foot: right B gets in")
	press("ax_button", false)
	press("ax_button", true)
	await _settle(0.8)
	check(d.current == car, "seated: right A and left X no longer get out")
	# (the left X there raised the drive-by gun instead: down again for the checks below)
	check(pw.driveby, "seated: the left X press raised the drive-by gun instead")
	if pw.driveby:
		pw.toggle_driveby()
	await get_tree().process_frame
	# -- A the handbrake ---------------------------------------------------------------------------------------------
	d.pad = {"a": true}
	for i in 3:
		await get_tree().physics_frame
	check(car.handbrake, "seated: right A held is the handbrake")
	d.pad = {"rgrip": 1.0}
	for i in 3:
		await get_tree().physics_frame
	check(not car.handbrake, "seated: the right grip is no longer the handbrake")
	VehButtons.old = true
	for i in 3:
		await get_tree().physics_frame
	var old_grip := car.handbrake
	d.pad = {"a": true}
	for i in 3:
		await get_tree().physics_frame
	check(old_grip and not car.handbrake, "QC_OLD_VEH_BUTTONS: the right grip the handbrake, A not")
	VehButtons.old = false
	d.pad = {"rt": 0.0}
	await get_tree().physics_frame
	# -- X the drive-by gun ------------------------------------------------------------------------------------------
	var info := DriveBy.seat_info("tailgater", 0)
	pw.select(pw.weapons.find("WEAPON_CARBINERIFLE"))
	for i in 60:
		if pw.held != null:
			break
		await get_tree().process_frame
	pw._on_button("by_button", true)   # (right B seated, the weapons' side only: the rig's would get out)
	await get_tree().process_frame
	check(not pw.driveby, "seated: right B no longer raises the drive-by gun")
	press("ax_button", true)
	for i in 120:
		if pw.held != null and pw.held.weapon_name != "WEAPON_CARBINERIFLE":
			break
		await get_tree().process_frame
	check(pw.driveby and d.driveby and pw.held != null and DriveBy.allows(info, pw.held.weapon_name),
		"seated: left X raises the seat's drive-by gun (%s)" % (pw.held.weapon_name if pw.held else "none"))
	await get_tree().process_frame
	await get_tree().process_frame
	check(pw.held != null and pw.held.visible, "the gun shows in the hand")
	press("ax_button", true)
	await get_tree().process_frame
	check(not pw.driveby and not d.driveby and not pw.held.visible, "seated: left X again lowers it")
	VehButtons.old = true
	pw._on_button("by_button", true)
	await get_tree().process_frame
	check(pw.driveby, "QC_OLD_VEH_BUTTONS: right B raises it as before")
	pw._on_button("by_button", true)
	VehButtons.old = false
	await get_tree().process_frame
	# -- the weapon wheel seated -------------------------------------------------------------------------------------
	pw._on_button("grip_click", true)
	var t0 := Time.get_ticks_msec()
	while not pw.wheel_open and Time.get_ticks_msec() - t0 < 3000:
		await get_tree().process_frame
	check(pw.wheel_open, "seated: the right grip held opens the weapon wheel")
	var entries := pw._wheel_entries()
	var ok_segs := [WeaponData.wheel_index("WEAPON_PISTOL"), WeaponData.wheel_index("WEAPON_MICROSMG"), WeaponData.wheel_index(WeaponData.UNARMED)]
	var bad: Array = []
	var sel: Array = []
	for e in entries:
		if bool(e["selectable"]):
			sel.append(e["name"])
			if not WeaponData.wheel_index(str(e["name"])) in ok_segs:
				bad.append(e["name"])
	check(bad.is_empty() and "WEAPON_PISTOL" in sel and "WEAPON_MICROSMG" in sel and not "WEAPON_CARBINERIFLE" in sel
		and not "WEAPON_GRENADE" in sel, "the wheel offers only the pistol and SMG segments' drive-by weapons (+ unarmed): %s%s" % [sel, (" bad %s" % [bad]) if bad else ""])
	var calls: Array = pw.hud.wheel_calls(entries) if pw.hud != null else []
	var n_off := 0
	var n_on := 0
	for c in calls:
		if bool(c[7]):
			n_on += 1
		else:
			n_off += 1
	check(n_on == sel.size() and n_off > 0, "the movie gets the rest as unselectable (%d selectable, %d not)" % [n_on, n_off])
	var segsel := {}
	for e in entries:
		if bool(e["selected"]):
			segsel[WeaponData.wheel_index(str(e["name"]))] = e
	var seg_smg: Dictionary = segsel.get(WeaponData.wheel_index("WEAPON_MICROSMG"), {})
	check(bool(seg_smg.get("selectable", false)), "the SMG segment shows a drive-by SMG (%s)" % seg_smg.get("name", "none"))
	# B with the wheel open pages it: no get out
	press("by_button", false)
	await _settle(0.5)
	check(d.current == car, "seated: right B with the wheel open pages it (still in)")
	# a rifle picked: refused
	var before := pw.held.weapon_name if pw.held else ""
	pw.hud.current_hash = WeaponData.weapon_hash("WEAPON_CARBINERIFLE")
	pw._on_release("grip_click", true)
	await get_tree().process_frame
	check(not pw.wheel_open and (pw.held.weapon_name if pw.held else "") == before, "a rifle picked in the car: refused")
	# the micro SMG picked: the drive-by gun
	pw._on_button("grip_click", true)
	t0 = Time.get_ticks_msec()
	while not pw.wheel_open and Time.get_ticks_msec() - t0 < 3000:
		await get_tree().process_frame
	pw.hud.current_hash = WeaponData.weapon_hash("WEAPON_MICROSMG")
	pw._on_release("grip_click", true)
	for i in 60:
		if pw.held != null and pw.held.weapon_name == "WEAPON_MICROSMG":
			break
		await get_tree().process_frame
	press("ax_button", true)
	for i in 30:
		await get_tree().process_frame
	check(pw.driveby and pw.held != null and pw.held.weapon_name == "WEAPON_MICROSMG", "the micro SMG picked on the wheel is the drive-by gun X raises (%s)" % (pw.held.weapon_name if pw.held else "none"))
	press("ax_button", true)
	# -- a drive-by shot ---------------------------------------------------------------------------------------------
	pw.select(pw.weapons.find("WEAPON_PISTOL"))
	for i in 60:
		if pw.held != null and pw.held.weapon_name == "WEAPON_PISTOL":
			break
		await get_tree().process_frame
	press("ax_button", true)
	for i in 10:
		await get_tree().process_frame
	check(pw.driveby and pw.held.weapon_name == "WEAPON_PISTOL", "the pistol up for the shot")
	var muzzle := pw.held.muzzle_global()
	var fwd := -pw.held.global_basis.z.normalized()
	var target := StaticBody3D.new()
	var tcs := CollisionShape3D.new()
	var tbox := BoxShape3D.new()
	tbox.size = Vector3(4, 4, 0.5)
	tcs.shape = tbox
	target.add_child(tcs)
	get_tree().root.add_child(target)
	target.global_transform = Transform3D(Basis.looking_at(fwd), muzzle.origin + fwd * 10.0)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var hits: Array = []
	pw.held.fired_shot.connect(func(h: Dictionary) -> void: hits.append(h))
	var clip0 := pw.held.ammo_in_clip
	var fired := pw.held.fire(pw._exclude())
	check(fired and pw.held.ammo_in_clip == clip0 - 1, "a drive-by shot fires (clip %d -> %d)" % [clip0, pw.held.ammo_in_clip])
	var q := PhysicsRayQueryParameters3D.create(muzzle.origin, muzzle.origin + fwd * 30.0)
	q.exclude = pw._exclude()
	var probe := car.get_world_3d().direct_space_state.intersect_ray(q)
	print("  shot: %d hit(s) %s; muzzle %s fwd %s target %s; probe ray %s; gun now %s" % [hits.size(), hits, muzzle.origin, fwd,
		target.global_position, probe.get("collider"), pw.held.muzzle_global().origin])
	# (CombatHits' hit carries the position and kind, not the collider: on the target's near face, ~9.75 m out)
	var hp: Vector3 = hits[0].get("position", Vector3.INF) if hits.size() > 0 else Vector3.INF
	var on_target := hp != Vector3.INF and (target.global_transform.affine_inverse() * hp).abs() < Vector3(2.05, 2.05, 0.3)
	check(on_target and probe.get("collider") == target, "it leaves the car past its own body and hits the target ahead (%s, %.2f m)" % [hp, muzzle.origin.distance_to(hp) if hp != Vector3.INF else -1.0])
	# -- B out (the drive-by ends) ---------------------------------------------------------------------------------
	press("by_button", false)
	await _settle(0.8)
	for i in 3:
		await get_tree().process_frame
	check(d.current == null and not bool(rig.get("seated")), "seated: right B gets out")
	check(not pw.driveby, "getting out ends the drive-by")
	# -- the submersible's ascend on X -----------------------------------------------------------------------------
	var sub := GtaVehicle.new()
	sub.kind = "sub"
	d.current = sub
	d.pad = {"x": true}
	d._sub_controls(sub)
	var up_x := sub.dive_in
	d.pad = {"b": true}
	d._sub_controls(sub)
	check(is_equal_approx(up_x, -1.0) and is_equal_approx(sub.dive_in, 0.0), "the submersible ascends on X (the pad's own), B no longer")
	d.current = null
	d.pad = {}
	sub.free()
	target.queue_free()
	VehButtons.old = was_old
	return fails
