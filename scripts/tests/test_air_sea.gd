extends SceneTree
## Boats and aircraft from the car generators, end to end (vehicles round: "are planes and boats in free roam?"):
## each model is spawned by TrafficPopulation._spawn_parked from a fixed-model generator (a boat on the water,
## an aircraft on the floor), found and entered by VehicleDriver (the traffic hand-over), driven / flown / sailed
## through the Touch controllers' mapping (VehicleDriver.pad: the same code path as the hands), got out of, and
## its cockpit dials checked. Also the CCarGen flag rules (TrafficPopulation.cg_allowed).
## Run: Godot --headless --path . --script res://scripts/tests/test_air_sea.gd   (QC_TEST_ONLY=a,b to pick)

const MODELS := ["seashark", "dinghy", "marquis", "cuban800", "shamal", "titan", "lazer", "velum", "polmav"]

var fails := 0
var rows: Array = []

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_flags()
	var idx := FileAccess.open("res://gamedata/vehicles/index.json", FileAccess.READ)
	if idx == null:
		print("skip  (gamedata/vehicles not exported)")
		_done()
		return
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(3000, 1, 8000)   # x -3300..-300: the aircraft; the sea (no floor, level 0) from x 0
	cs.shape = box
	cs.position = Vector3(-1800, -0.5, 0)
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var x_air := -1700.0
	var x_sea := 200.0
	for m in MODELS:
		if OS.has_environment("QC_TEST_ONLY") and not (m in OS.get_environment("QC_TEST_ONLY").split(",")):
			continue
		if not GtaVehicleModel.exists(m):
			check(false, "%s exported (converter\\vehicles.py export --models %s)" % [m, m])
			continue
		await _one(m, x_air, x_sea)
		x_air += 60.0
		x_sea += 80.0
	print("\n  model     kind   placed            entered  moved                          exited  dials")
	for r in rows:
		print("  " + r)
	_done()

func _done() -> void:
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _flags() -> void:
	var TP := TrafficPopulation
	check(TP.cg_allowed(3680, false) and TP.cg_allowed(3680, true), "flags 3680 (day + night, both players): any hour")
	check(TP.cg_allowed(1568, false) and not TP.cg_allowed(1568, true), "flags 1568 (During Day): day only")
	check(not TP.cg_allowed(64 | 512, false) and TP.cg_allowed(64 | 512, true), "At Night: night only")
	check(not TP.cg_allowed(1024 | 32 | 64, false), "Network Player only: not in story mode")

func _frames(n: int) -> void:
	for i in n:
		await physics_frame

func _rig() -> CharacterBody3D:
	var rig := CharacterBody3D.new()
	rig.set_script(load("res://scripts/tests/_rig_stub.gd"))
	var cam := Camera3D.new()
	cam.position.y = 1.65
	rig.add_child(cam)
	rig.set_meta("head", cam)
	root.add_child(rig)
	return rig

func _one(m: String, x_air: float, x_sea: float) -> void:
	var tp := TrafficPopulation.new()
	tp.data = PopData.new()
	tp.rng.seed = 3
	root.add_child(tp)
	tp._fixed_models()
	var kind := str(TrafficPopulation._model_kind.get(m, "car"))
	var wet := kind in ["boat", "sub"]
	var car := tp._make(m)
	if car == null:
		check(false, "%s builds" % m)
		tp.queue_free()
		return
	tp._pool[m] = [car]
	# the generator: a boat's 1 m above the sea (the marinas' are 0.5-2 m), an aircraft's 1.5 m above the floor
	var gp := Vector3(x_sea, 1.0, 0.0) if wet else Vector3(x_air, 1.5, 3800.0)
	var c := {"pos": gp, "yaw": 0.0, "model": PopData.joaat(m), "flags": 3680, "group": 0}
	tp.data.parked = [c]
	check(tp._is_airsea(c), "%s: a fixed boat / aircraft generator (%s)" % [m, kind])
	await physics_frame
	var r := tp._spawn_parked(0, c, {})
	check(r == 1 and tp.parked_cars.size() == 1, "%s: spawned on its generator" % m)
	if r != 1:
		tp.queue_free()
		return
	var placed := car.global_position
	var placed_s := "y %.2f" % placed.y
	if wet:
		check(absf(placed.y - VehicleDynamics.float_origin_above_water(car)) < 0.01, "%s: placed on the water (origin %.2f m above it)" % [m, placed.y])
	else:
		check(placed.y > 0.1 and placed.y < 4.0, "%s: placed on the ground (origin y %.2f)" % [m, placed.y])
	# the player: found at the driver's door, gets in (traffic hand-over), out, in again
	var rig := _rig()
	rig.global_position = car.driver_door_point()
	var d := VehicleDriver.new()
	d.player = rig
	root.add_child(d)
	var found := d.nearest_enterable() == car
	await d.enter_vehicle(car, true)
	await process_frame
	var seated := d.current == car and not car.freeze and car.controller == null and tp.parked_cars.is_empty()
	check(found and seated, "%s: found at the door (%s), seated, handed over by the traffic (%s)" % [m, found, seated])
	# at rest after the hand-over: the placement was the vehicle's own rest height (no drop / jump)
	d.pad = {"rt": 0.0}
	await _frames(72 * 3)
	var drift := car.global_position.y - placed.y
	var tilt := rad_to_deg(car.global_basis.y.angle_to(Vector3.UP))
	placed_s += ", rest %+.2f m %.1f deg" % [drift, tilt]
	check(absf(drift) < 0.3 and tilt < 4.0, "%s: settles where it was placed (%+.2f m, tilt %.1f deg)" % [m, drift, tilt])
	var dials := "none"
	if d._dials != null and is_instance_valid(d._dials):
		dials = "aircraft" if d._dials.aircraft else "car"
	if kind in ["heli", "plane"]:
		# VDT_MAVERICK: aircraft_dials.gfx; VDT_LAZER (the jets): dials_lazer.gfx once exported (gauges round 11-30),
		# else dashboard.gfx as before (VehicleDials.movie_for)
		var want := "aircraft" if VehicleDials.is_aircraft_type(VehicleDials.dash_type_of(car.model.manifest)) else "car"
		check(dials == want, "%s: the cockpit dials are live (%s movie)" % [m, dials])
	var moved := ""
	match kind:
		"boat":
			moved = await _sail(m, car, d)
		"heli":
			moved = await _hover(m, car, d)
		"plane":
			moved = await _fly(m, car, d)
	d.pad = {}
	# out: stopped first (a boat drifts; an aircraft lands back on the floor first in _fly / _hover)
	await d.exit_vehicle(true)
	var gap := rig.global_position.distance_to(car.driver_door_point())
	var out_ok := d.current == null and gap < 3.0
	check(out_ok, "%s: got out beside it (%.1f m from the driver's door)" % [m, gap])
	rows.append("%-9s %-6s %-17s %-8s %-30s %-7s %s" % [m, kind, placed_s, found and seated, moved, out_ok, dials])
	d.queue_free()
	rig.queue_free()
	car.queue_free()
	tp.queue_free()
	await physics_frame

func _level(car: GtaVehicle, alt: float) -> void:
	car.global_transform = Transform3D(Basis(), Vector3(car.global_position.x, alt, car.global_position.z))
	car.linear_velocity = Vector3(0, 0, -45.0)
	car.angular_velocity = Vector3.ZERO

## body rates: yaw about the body's up (+ = left), roll about its forward (+ = right wing down)
func _yaw_rate(car: GtaVehicle) -> float:
	return car.angular_velocity.dot(car.global_basis.y)

func _roll_rate(car: GtaVehicle) -> float:
	return car.angular_velocity.dot(-car.global_basis.z)

func _sail(m: String, car: GtaVehicle, d: VehicleDriver) -> String:
	d.pad = {"rt": 1.0}
	await _frames(72 * 8)
	var v := car.speed
	check(v > 5.0, "%s: right trigger: under way (%.1f m/s after 8 s)" % [m, v])
	d.pad = {"rt": 1.0, "stick": Vector2(1.0, 0.0)}
	await _frames(72 * 1)
	var yr := _yaw_rate(car)
	check(yr < -0.05, "%s: left stick right: turns right (yaw rate %.2f rad/s)" % [m, yr])
	d.pad = {"lt": 1.0}
	await _frames(72 * 6)
	d.pad = {}
	await _frames(72 * 4)
	return "%.1f m/s, turn %.2f rad/s" % [v, yr]

func _hover(m: String, car: GtaVehicle, d: VehicleDriver) -> String:
	# rotor spin-up (engine on with the rider), then collective
	d.pad = {"rt": 0.0}
	await _frames(72 * 5)
	var y0 := car.global_position.y
	d.pad = {"rt": 1.0}
	await _frames(72 * 4)
	var climb := car.global_position.y - y0
	check(climb > 5.0, "%s: right trigger: climbs (%.1f m in 4 s)" % [m, climb])
	d.pad = {"stick": Vector2(0.0, 1.0)}
	await _frames(72 * 2)
	d.pad = {}
	await _frames(72 * 3)
	var fwd := car.speed
	check(fwd > 3.0, "%s: left stick forward: noses down, flies forward (%.1f m/s)" % [m, fwd])
	var y_0 := _yaw_rate(car)
	d.pad = {"rgrip": 1.0}
	await _frames(36)
	var yr := _yaw_rate(car) - y_0
	check(yr < -0.05, "%s: right grip: yaws right (%+.2f rad/s)" % [m, yr])
	d.pad = {}
	await _frames(36)
	var r_0 := _roll_rate(car)
	d.pad = {"stick": Vector2(1.0, 0.0)}
	await _frames(18)
	var roll := _roll_rate(car) - r_0
	check(roll > 0.05, "%s: left stick right: rolls right (%+.2f rad/s)" % [m, roll])
	# down again: collective down until on the floor
	d.pad = {"lt": 1.0}
	for i in 72 * 20:
		await physics_frame
		if car.global_position.y < y0 + 0.5 and car.linear_velocity.length() < 1.0:
			break
	d.pad = {}
	await _frames(72)
	return "climb %.0f m, %.1f m/s, yaw %+.2f, roll %+.2f" % [climb, fwd, yr, roll]

func _fly(m: String, car: GtaVehicle, d: VehicleDriver) -> String:
	d.pad = {"rt": 1.0}
	var vmax := 0.0
	var t_to := -1.0
	var gy := car.global_position.y
	var t := 0.0
	var ymax := gy
	for i in 72 * 40:
		await physics_frame
		t += 1.0 / 72.0
		vmax = maxf(vmax, car.speed)
		ymax = maxf(ymax, car.global_position.y)
		if i % 360 == 0:
			print("    %s t %.0f s: %.1f m/s, y %.1f, gear contact %s" % [m, t, car.speed, car.global_position.y, car.wheels.filter(func(w): return w["contact"]).size()])
		if (car.speed > 35.0 or t > 30.0) and t_to < 0.0:
			# rotate at speed: left stick back a third, 1.5 s, then centred (a pilot's input, not a held full stick)
			d.pad = {"rt": 1.0, "stick": Vector2(0.0, -0.35)}
			t_to = t
		if t_to > 0.0 and t > t_to + 1.5:
			d.pad = {"rt": 1.0}
		if t_to > 0.0 and t > t_to + 6.0:
			break
	var climb := ymax - gy
	check(vmax > 25.0, "%s: right trigger: take-off speed (%.1f m/s)" % [m, vmax])
	check(climb > 8.0, "%s: left stick back: takes off (%.1f m above the runway)" % [m, climb])
	d.pad = {"rt": 1.0, "l3": true}
	await _frames(2)
	var gear_up := not car.gear_down
	d.pad = {"rt": 1.0}
	await _frames(2)
	check(gear_up, "%s: left stick click: landing gear up" % m)
	# roll and rudder from level flight at 45 m/s (set: the climb's own attitude would mask the response), 0.25 s
	var alt := car.global_position.y
	_level(car, alt)
	d.pad = {"rt": 1.0, "stick": Vector2(1.0, 0.0)}
	await _frames(18)
	var roll := _roll_rate(car)
	check(roll > 0.05, "%s: left stick right: banks right (roll rate %+.2f rad/s)" % [m, roll])
	_level(car, alt)
	d.pad = {"rt": 1.0, "rgrip": 1.0}
	await _frames(18)
	var yr := _yaw_rate(car)
	check(yr < -0.01, "%s: right grip: rudder right (yaw rate %+.2f rad/s)" % [m, yr])
	# back on the floor for the exit (placed: the test is the controls, not a landing)
	car.linear_velocity = Vector3.ZERO
	car.angular_velocity = Vector3.ZERO
	car.gear_down = true
	car.global_transform = Transform3D(Basis(), Vector3(car.global_position.x, gy, 3800.0))
	d.pad = {"lt": 1.0}
	await _frames(72 * 2)
	return "%.0f m/s, climb %.0f m, roll %+.2f, yaw %+.2f" % [vmax, climb, roll, yr]
