extends SceneTree
## Vehicle weapons and the siren toggle (11-07) (FORMATS "Vehicle weapons and the siren toggle (11-07)"), headless:
##  * the horn button in a police car: a tap switches its siren on and off (PlayerSiren), a hold is the horn;
##  * the Buzzard's seat weapons (vehicle_weapons.json): its minigun fires at the data's rate, the next weapon is its
##    rockets, a rocket flies, settles near sqrt(LaunchSpeed / ForwardDragCoeff) and blows up on a wall ahead;
##  * a rocket fired near a parked car homes onto it and goes off with the ammo's HitCar explosion;
##  * the Rhino's cannon: a shell at its LaunchSpeed, the TANKSHELL explosion on the wall; its turret turns.
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_weapons.gd

var fails := 0
var VW: GDScript
var VR: GDScript
var PS: GDScript

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _frames(n: int) -> void:
	for i in n:
		await physics_frame

func _box(pos: Vector3, size: Vector3) -> void:
	var b := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var bx := BoxShape3D.new()
	bx.size = size
	cs.shape = bx
	b.add_child(cs)
	root.add_child(b)
	b.global_position = pos

func _spawn(m: String, at: Vector3) -> Node3D:
	var v = (load("res://scripts/vehicles/gta_vehicle.gd") as GDScript).new()
	root.add_child(v)
	if not v.spawn(m):
		v.queue_free()
		return null
	v.global_position = at
	return v

func _rockets() -> Array:
	return root.find_children("VehicleRocket*", "", true, false)

func _run() -> void:
	VW = load("res://scripts/vehicles/vehicle_weapons.gd")
	VR = load("res://scripts/vehicles/vehicle_rocket.gd")
	PS = load("res://scripts/vehicles/player_siren.gd")
	if VW.data().is_empty() or not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("SKIP: gamedata/weapons/vehicle_weapons.json or the vehicles not exported (converter/weapons.py vehicles)")
		quit(0)
		return
	_box(Vector3(0, -0.5, 0), Vector3(2000, 1, 2000))
	# the rocket's speed model: thrust against drag settles at sqrt(thrust / drag)
	var s := 0.0
	for i in 72 * 20:
		s += VR.rocket_dv(s, 1250.0, 0.1, 1.0 / 72.0)
	check(absf(s - sqrt(1250.0 / 0.1)) < 1.0, "a space rocket settles at %.1f m/s (sqrt(1250 / 0.1) = 111.8)" % s)
	await _siren()
	await _buzzard()
	await _homing()
	await _rhino()
	print("test_vehicle_weapons: %d fail(s)" % fails)
	quit(1 if fails > 0 else 0)

func _siren() -> void:
	var car := _spawn("police", Vector3(-200, 1, 0))
	if car == null:
		check(false, "police loads")
		return
	await _frames(10)
	var ps: RefCounted = PS.new()
	print("  (police siren settings: %d keys, skeleton %s)" % [(load("res://scripts/combat/siren_lights.gd") as GDScript).settings_for("police").size(), car.model.skeleton != null])
	var dt := 1.0 / 72.0
	var horn := false
	for i in 7:   # a ~0.1 s tap
		horn = horn or ps.update(car, "police", true, dt)
	ps.update(car, "police", false, dt)
	check(not horn and PS.is_on(car), "police: a tap switches the siren on, no horn")
	for i in 7:
		ps.update(car, "police", true, dt)
	ps.update(car, "police", false, dt)
	check(not PS.is_on(car), "police: a second tap switches it off")
	var held := false
	for i in 40:   # 0.55 s
		held = ps.update(car, "police", true, dt)
	ps.update(car, "police", false, dt)
	check(held and not PS.is_on(car) and int(ps.toggled) == 2, "police: holding the button is the horn, the siren stays off")
	var other := _spawn("tailgater", Vector3(-220, 1, 0))
	if other != null:
		check(ps.update(other, "tailgater", true, dt), "tailgater (no sirens): the button is the horn at once")
		other.queue_free()
	car.queue_free()
	await _frames(2)

func _buzzard() -> void:
	var b := _spawn("buzzard", Vector3(0, 0.5, 0))
	if b == null:
		check(false, "buzzard loads")
		return
	await _frames(30)
	b.freeze = true
	b.global_transform = Transform3D(Basis(), b.global_position + Vector3(0, 1.0, 0))   # (level: on its skids the nose sits 14 deg up)
	var list: Array = VW.usable("buzzard", 0)
	check(list.size() == 2 and str(list[0]["name"]) == "VEHICLE_WEAPON_PLAYER_BUZZARD" and str(list[1]["name"]) == "VEHICLE_WEAPON_SPACE_ROCKET",
		"buzzard: the pilot's weapons are the minigun and the rockets (the searchlight is not a gun): %s" % [list.map(func(x): return x["name"])])
	var w: Node = VW.attach(b, null, 0)
	check(w != null, "buzzard: weapons attached")
	if w == null:
		b.queue_free()
		return
	w.firing = true
	await _frames(72)
	w.firing = false
	var rate := float(w.shots)
	check(rate >= 20 and rate <= 27, "buzzard minigun: %d shots in 1 s (TimeBetweenShots 0.04: 25)" % w.shots)
	w.cycle()
	check(w.weapon_name() == "VEHICLE_WEAPON_SPACE_ROCKET", "the next weapon: the rockets")
	_box(Vector3(0, 2, -90), Vector3(40, 10, 1))
	var before := _rockets().size()
	w.firing = true
	await _frames(2)
	w.firing = false
	var rs := _rockets()
	check(rs.size() > before, "a rocket is launched")
	if not rs.is_empty():
		print("  (rocket at %s dir %s; buzzard fwd %s)" % [rs[rs.size() - 1].global_position, rs[rs.size() - 1].dir, -b.global_basis.z])
	if rs.size() > before:
		var r: Node = rs[rs.size() - 1]
		var v_max := 0.0
		VR.last_exploded = ""
		var tag := ""
		for i in 72 * 3:
			if not is_instance_valid(r):
				break
			v_max = maxf(v_max, (r.vel as Vector3).length())
			pass
			await physics_frame
		tag = str(VR.last_exploded)
		check(tag == "EXP_TAG_PLANE_ROCKET", "the rocket goes off on the wall 90 m ahead with its Default explosion (%s, top speed %.0f m/s)" % [tag, v_max])
	w.queue_free()
	b.queue_free()
	for r2 in _rockets():
		r2.queue_free()
	await _frames(2)

func _homing() -> void:
	var b := _spawn("buzzard", Vector3(300, 0.5, 0))
	var t := _spawn("asea", Vector3(312, 0.5, -180))
	if b == null or t == null:
		check(false, "buzzard / asea load")
		return
	await _frames(30)
	b.freeze = true
	b.global_transform = Transform3D(Basis(), b.global_position + Vector3(0, 1.0, 0))
	var w: Node = VW.attach(b, null, 0)
	w.cycle()
	w.firing = true
	await _frames(2)
	w.firing = false
	var rs := _rockets()
	check(not rs.is_empty() and rs[rs.size() - 1].target == t, "the rocket locks onto the car 180 m ahead, 4 deg off the nose")
	if not rs.is_empty():
		var r: Node = rs[rs.size() - 1]
		VR.last_exploded = ""
		var tag := ""
		for i in 72 * 4:
			if not is_instance_valid(r):
				break
			if i % 18 == 0:
				print("  (homing t %.2f rocket %s dist %.1f target %s)" % [i / 72.0, r.global_position, r.global_position.distance_to(t.global_position), t.global_position])
			await physics_frame
		tag = str(VR.last_exploded)
		check(tag == "EXP_TAG_CAR", "the homing rocket hits the car (HitCar: %s)" % tag)
	w.queue_free()
	b.queue_free()
	for r2 in _rockets():
		r2.queue_free()
	if is_instance_valid(t):
		t.queue_free()
	await _frames(2)

func _rhino() -> void:
	var tk := _spawn("rhino", Vector3(-400, 0.5, 0))
	if tk == null:
		check(false, "rhino loads")
		return
	await _frames(30)
	var w: Node = VW.attach(tk, null, 0)
	check(w != null and w.weapon_name() == "VEHICLE_WEAPON_TANK", "rhino: the cannon")
	if w == null:
		tk.queue_free()
		return
	_box(Vector3(-400, 2, -60), Vector3(40, 10, 1))
	w.firing = true
	await _frames(2)
	w.firing = false
	var rs := _rockets()
	check(not rs.is_empty() and absf((rs[rs.size() - 1].vel as Vector3).length() - 400.0) < 20.0, "the shell leaves at its LaunchSpeed (400 m/s)")
	if not rs.is_empty():
		var r: Node = rs[rs.size() - 1]
		VR.last_exploded = ""
		var tag := ""
		for i in 72:
			if not is_instance_valid(r):
				break
			pass
			await physics_frame
		tag = str(VR.last_exploded)
		check(tag == "EXP_TAG_TANKSHELL", "the shell goes off on the wall 60 m ahead (%s)" % tag)
	tk.queue_free()
	await _frames(2)
