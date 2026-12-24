extends SceneTree
## Headless checks of the vehicle runtime.
##  * synthetic (no game files): handling -> physics mapping (gearing, static
##    sag 1 / (fSuspensionForce x wheels), lateral curve peak at
##    fTractionCurveLateral / 2, bias splits), generated vehicle shaders
##    (self-contained, parse as spatial);
##  * with gamedata/vehicles (skipped when not exported): every exported
##    vehicle loads, rests on a flat floor at the predicted sag, accelerates
##    and brakes in a straight line (0-100 km/h, top speed, 100-0 km/h logged).
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicles.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func synthetic_handling() -> Dictionary:
	return {"name": "TEST", "values": {
		"fMass": 1400.0, "fInitialDragCoeff": 8.0, "vecCentreOfMassOffset": [0.0, 0.2, -0.1],
		"vecInertiaMultiplier": [1.0, 1.6, 2.0], "fDriveBiasFront": 0.0, "nInitialDriveGears": 5,
		"fInitialDriveForce": 0.2, "fInitialDriveMaxFlatVel": 145.0, "fBrakeForce": 0.9, "fBrakeBiasFront": 0.425,
		"fSteeringLock": 40.0, "fTractionCurveMax": 2.55, "fTractionCurveMin": 2.25, "fTractionCurveLateral": 22.5,
		"fTractionBiasFront": 0.48, "fSuspensionForce": 2.8, "fSuspensionCompDamp": 1.2, "fSuspensionReboundDamp": 1.8,
		"fSuspensionUpperLimit": 0.09, "fSuspensionLowerLimit": -0.14, "fSuspensionBiasFront": 0.5,
		"fClutchChangeRateScaleUpShift": 2.3, "strModelFlags": "440010"},
		"sub": [{"type": "CCarHandlingData", "fBackEndPopUpCarImpulseMult": 0.1}]}

func _init() -> void:
	var h := VehicleHandling.new().setup(synthetic_handling())
	check(h.gears == 5 and h.ratios.size() == 5, "5 gears")
	check(is_equal_approx(h.ratios[0], VehicleHandling.FIRST_RATIO) and is_equal_approx(h.ratios[4], VehicleHandling.TOP_RATIO), "first / top ratios")
	check(absf(h.gear_top_speed(4) - 145.0 * 1.2 / 0.9 / 3.6) < 0.01, "top-gear redline = MaxFlatVel x 1.2 / 0.9 km/h")
	check(h.com_offset.is_equal_approx(Vector3(0.0, -0.1, -0.2)), "centre of mass offset in Godot axes")
	check(h.inertia_mult.is_equal_approx(Vector3(1.0, 2.0, 1.6)), "inertia multiplier: GTA z (yaw) -> Godot y")
	var k := h.spring_rate(true, 2, 2)
	var sag := (h.mass * VehicleHandling.G / 4.0) / k
	check(absf(sag - 1.0 / (2.8 * 4.0)) < 1e-4, "static sag = 1 / (fSuspensionForce x wheels) (%.3f m)" % sag)
	check(is_equal_approx(h.lateral_mu(h.slip_peak), h.mu_max), "lateral grip peaks at fTractionCurveLateral x TRACTION_LATERAL_K")
	check(h.lateral_mu(h.slip_peak * 0.5) < h.mu_max and h.lateral_mu(h.slip_peak * 3.0) == h.mu_min, "lateral curve rises, then slides at min")
	check(absf(rad_to_deg(h.slip_peak) - 22.5 * VehicleHandling.TRACTION_LATERAL_K) < 1e-3, "peak slip angle 22.5 x TRACTION_LATERAL_K deg")
	check(is_equal_approx(h.axle_grip(true) + h.axle_grip(false), 2.0) and h.axle_grip(true) < 1.0, "traction bias split")
	check(absf(h.shift_up_time - 0.9 / 2.3) < 1e-4, "clutch time 0.9 s / fClutchChangeRateScaleUpShift")
	check(VehicleHandling.torque_curve(0.5) == 1.0 and VehicleHandling.torque_curve(1.0) == 0.0, "torque curve cut at the redline")
	var rx := RegEx.create_from_string("^[0-9]{2}[A-Z]{3}[0-9]{3}$")
	var rng := RandomNumberGenerator.new()
	var plates := {}
	for i in 50:
		var p := VehicleMaterials.random_plate(rng)
		plates[p] = true
		if rx.search(p) == null:
			check(false, "random plate %s in the 12ABC345 format" % p)
	check(plates.size() > 45, "random plates differ (%d of 50 distinct)" % plates.size())
	for mode in ["opaque", "blend", "cutout"]:
		for em in [false, true]:
			var code := VehicleMaterials.shader_code(mode, em)
			check(not code.contains("#include"), "vehicle shader %s/%s self-contained" % [mode, em])
			var sh := Shader.new()
			sh.code = code
			check(sh.get_mode() == Shader.MODE_SPATIAL, "vehicle shader %s/%s parses as spatial" % [mode, em])
	_merge_synthetic()
	await _real_vehicles()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## perf round 9: the merged shaders parse; a synthetic body of four pieces (two of one opaque material, one other
## opaque material, one blended) becomes two surfaces: the opaque three with their slots in CUSTOM0, the blended one
func _merge_synthetic() -> void:
	var VM = GtaVehicleModel.VehicleMerge
	for mode in ["opaque", "blend", "cutout"]:
		for amb in [false, true]:
			var sh := Shader.new()
			sh.code = VM.shader_code(mode, amb, false)
			check(sh.get_mode() == Shader.MODE_SPATIAL and sh.code.contains("slot_data") and not sh.code.contains("texture(albedo_tex,"),
				"merged vehicle shader %s/%s parses" % [mode, amb])
			var names := sh.get_shader_uniform_list().map(func(u): return str(u["name"]))
			check("albedo_tex_0" in names and not ("albedo_tex" in names) and not ("veh_rmap_0" in names), "merged %s/%s samplers" % [mode, amb])
	var im := ImporterMesh.new()
	var keys := ["a", "a", "b", "g"]
	for i in keys.size():
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(i, 0, 0), Vector3(i, 1, 0), Vector3(i, 0, 1)])
		arr[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP])
		arr[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2.ONE, Vector2.ZERO])
		arr[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
		var m := StandardMaterial3D.new()
		m.resource_name = keys[i]
		im.add_surface(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, m)
	var man := {"materials": {"a": {"shader": "vehicle_paint1", "mode": "opaque", "diffuse": "x.png"},
		"b": {"shader": "vehicle_mesh", "mode": "opaque", "diffuse": "y.png"}, "g": {"shader": "vehicle_vehglass", "mode": "blend"}}}
	var m1: ImporterMesh = GtaVehicleModel.merge_same_material(im, man)
	check(m1 != null and m1.get_surface_count() == 3, "same-material merge: 4 pieces -> 3 surfaces")
	var m2: ImporterMesh = VM.merge_mesh(m1, man)
	check(m2 != null and m2.get_surface_count() == 2, "merge: opaque a + b in one surface, the glass apart")
	if m2 == null:
		return
	var s0: Array = m2.get_surface_arrays(0)
	check(m2.get_surface_material(0).resource_name == "merge:opaque:a~nt,b~nt" and s0[Mesh.ARRAY_CUSTOM0] != null
		and (s0[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == 9, "merged surface: 9 vertices, slots in CUSTOM0, no-tangent pieces marked")
	var am := m2.get_mesh()
	var c = am.surface_get_arrays(0)[Mesh.ARRAY_CUSTOM0]
	var cf := (c as PackedByteArray).to_float32_array() if c is PackedByteArray else PackedFloat32Array(c)
	check(cf.size() == 9 and cf[0] == 0.0 and cf[5] == 0.0 and cf[6] == 1.0, "slots 0, 0, 1 by piece (%s)" % [cf])
	check(am.surface_get_material(1).resource_name == "g", "the glass surface after it")

func _real_vehicles() -> void:
	var idx := FileAccess.open("res://gamedata/vehicles/index.json", FileAccess.READ)
	if idx == null:
		print("skip  real vehicles (gamedata/vehicles not exported)")
		return
	var models: Dictionary = JSON.parse_string(idx.get_as_text())
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1600, 1, 8000)   # (-800..800: a plane drifts sideways on its 30 s ground run; the sea from x 1000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var x := 0.0
	var others: Array = []
	for m in models:
		if OS.has_environment("QC_TEST_ONLY") and not (m in OS.get_environment("QC_TEST_ONLY").split(",")):
			continue
		if str(models[m].get("type", "")) not in ["VEHICLE_TYPE_CAR", "VEHICLE_TYPE_BIKE", "VEHICLE_TYPE_QUADBIKE", "VEHICLE_TYPE_BICYCLE"]:
			others.append(m)
			continue
		var car := GtaVehicle.new()
		root.add_child(car)
		check(car.spawn(m), "%s loads" % m)
		var placeholders := 0
		for lk in car.model.body:
			var bm: MeshInstance3D = car.model.body[lk]
			for s in bm.mesh.get_surface_count():
				var src := bm.mesh.surface_get_material(s)
				if src != null and src.resource_name.begins_with("merge:") and not (bm.get_active_material(s) is ShaderMaterial):
					placeholders += 1
		check(placeholders == 0, "%s: every body surface has its vehicle material (merged ones too)" % m)
		car.position = Vector3(x, 1.0, 3500.0)
		x += 40.0
		# settle
		for i in 180:
			await physics_frame
		var w0: Dictionary = car.wheels[0]
		var rest_comp: float = float(w0["travel"]) - car.hd.lower
		var expect := 1.0 / (car.hd.susp_force * car.wheels.size())
		print("  %s rest: travel %+.3f m, compression %.3f m (load-only prediction %.3f), v %.3f" % [m, float(w0["travel"]),
			rest_comp, expect, car.linear_velocity.length()])
		check(car.linear_velocity.length() < 0.05, "%s comes to rest on its wheels" % m)
		check(car.wheels.all(func(w): return w["contact"]), "%s: all wheels on the floor" % m)
		# acceleration run
		car.throttle = 1.0
		var t := 0.0
		var t100 := -1.0
		var vmax := 0.0
		# bikes hold the heading they had once upright (as the game's capture rows
		# hold theirs): off its side stand the riderless bati set off 4 deg askew and
		# ran off the 400 m wide floor at 40 m/s
		var hold_fwd := Vector3.ZERO
		for i in 72 * 40:
			await physics_frame
			if car.is_bike:
				if hold_fwd == Vector3.ZERO and car.speed > 5.0:
					hold_fwd = Vector3(0, 0, -1)
				if hold_fwd != Vector3.ZERO:
					car.steer = _heading_hold(car, hold_fwd)
			t += 1.0 / 72.0
			vmax = maxf(vmax, car.speed)
			if t100 < 0.0 and car.speed >= 100.0 / 3.6:
				t100 = t
		car.throttle = 0.0
		car.brake = 1.0
		var tb := 0.0
		var v0 := car.speed
		var d0 := car.global_position
		var dist100 := -1.0
		var p100 := Vector3.ZERO
		for i in 72 * 15:
			await physics_frame
			if hold_fwd != Vector3.ZERO:
				car.steer = _heading_hold(car, hold_fwd)
			tb += 1.0 / 72.0
			if dist100 < 0.0 and car.speed <= 100.0 / 3.6 and p100 == Vector3.ZERO:
				p100 = car.global_position
			if car.speed < 0.3:
				if p100 != Vector3.ZERO:
					dist100 = p100.distance_to(car.global_position)
				break
		print("  %s: 0-100 km/h %.1f s, top %.1f m/s (%.0f km/h) after 40 s, 100-0 km/h %.1f m, final tilt %.1f deg" % [
			m, t100, vmax, vmax * 3.6, dist100, rad_to_deg(car.global_basis.y.angle_to(Vector3.UP))])
		check(vmax > 20.0, "%s reaches > 20 m/s" % m)
		check(car.global_basis.y.angle_to(Vector3.UP) < deg_to_rad(20.0), "%s stays upright" % m)
		await _wall_and_reverse(car, m)
		if m == "tailgater":
			await _enter_exit(car)
		car.queue_free()

## Into a wall at 10 m/s, then the brake held (reverse at a standstill, as the
## player's brake trigger / S key): the car must back away >= 3 m within 4 s.
	for m in others:
		await _other_class(m, str(models[m].get("type", "")))

## Steering input (+ = right) back to the heading `fwd`: full input 20 deg off it.
func _heading_hold(car: GtaVehicle, fwd: Vector3) -> float:
	var f := -car.global_basis.z
	f.y = 0.0
	var err := fwd.signed_angle_to(f.normalized(), Vector3.UP)   # + = turned left
	return clampf(err / deg_to_rad(20.0), -1.0, 1.0)

func _frames(n: int) -> void:
	for i in n:
		await physics_frame

## Boats, subs, helicopters, planes (VehicleDynamics): sea level 0 at x 1000+
## (no floor there), the floor (x -200..200) for aircraft.
func _other_class(m: String, t: String) -> void:
	var v := GtaVehicle.new()
	root.add_child(v)
	check(v.spawn(m), "%s loads" % m)
	match v.kind:
		"boat":
			v.position = Vector3(1000, 1.0, 0)
			await _frames(72 * 6)
			print("  %s floats: y %.2f, v %.2f m/s, tilt %.1f deg" % [m, v.global_position.y, v.linear_velocity.length(), rad_to_deg(v.global_basis.y.angle_to(Vector3.UP))])
			check(v.linear_velocity.length() < 0.5, "%s settles on the water" % m)
			check(absf(v.global_position.y) < 2.0, "%s floats at the surface" % m)
			v.throttle = 1.0
			for s in 10:
				await _frames(72)
				print("    t %d: speed %.1f, pitch %.1f, roll %.1f, yaw rate %.2f" % [s + 1, v.speed, rad_to_deg(asin(clampf(-v.global_basis.z.y, -1.0, 1.0))), rad_to_deg(asin(clampf(v.global_basis.x.y, -1.0, 1.0))), v.angular_velocity.y])
			print("  %s: %.1f m/s after 10 s full throttle" % [m, v.speed])
			check(v.speed > 5.0, "%s moves forward under power" % m)
			v.steer = 1.0
			for s in 4:
				await _frames(18)
				print("    steer t %.2f: speed %.1f, roll %.1f, yaw rate %.2f" % [(s + 1) * 0.25, v.speed, rad_to_deg(asin(clampf(v.global_basis.x.y, -1.0, 1.0))), v.angular_velocity.y])
			var yaw_rate := v.angular_velocity.y
			print("  %s: yaw rate %.2f rad/s with full right rudder" % [m, yaw_rate])
			check(yaw_rate < -0.05, "%s turns right with right rudder" % m)
			check(v.global_basis.y.angle_to(Vector3.UP) < deg_to_rad(35.0), "%s stays upright" % m)
		"sub":
			v.position = Vector3(1100, 1.0, 0)
			await _frames(72 * 6)
			var y0 := v.global_position.y
			print("  %s floats at y %.2f" % [m, y0])
			check(absf(y0) < 3.0, "%s floats at the surface" % m)
			v.dive_in = 1.0
			await _frames(72 * 8)
			print("  %s dives to y %.2f" % [m, v.global_position.y])
			check(v.global_position.y < y0 - 2.0, "%s dives" % m)
			v.dive_in = -1.0
			var yd := v.global_position.y
			await _frames(72 * 6)
			check(v.global_position.y > yd + 1.0, "%s surfaces" % m)
		"heli":
			v.position = Vector3(-150, 2.0, 3000)
			v.rider = true
			await _frames(72 * 6)
			var g0 := v.global_position.y
			check(v.rotor_spin > 0.99, "%s rotor spun up" % m)
			v.throttle = 1.0
			await _frames(72 * 4)
			v.throttle = 0.0
			var climbed := v.global_position.y - g0
			print("  %s climbs %.1f m in 4 s at full collective" % [m, climbed])
			check(climbed > 5.0, "%s climbs" % m)
			await _frames(72 * 4)
			print("  %s hover: vertical speed %.2f m/s" % [m, v.linear_velocity.y])
			check(absf(v.linear_velocity.y) < 2.0, "%s hovers at neutral collective" % m)
			v.pitch_in = 1.0
			await _frames(72 * 2)
			print("  %s nose pitch %.1f deg after 2 s nose-down input" % [m, rad_to_deg(asin(clampf(-v.global_basis.z.y, -1.0, 1.0)))])
			v.pitch_in = 0.0
			await _frames(72 * 3)
			print("  %s: %.1f m/s forward after nosing down" % [m, v.speed])
			check(v.speed > 3.0, "%s flies forward with the nose down" % m)
		"plane":
			v.position = Vector3(-100, 2.0, 3800)
			v.rider = true
			await _frames(72 * 5)
			v.throttle = 1.0
			var vmax := 0.0
			var t_run := 0.0
			for i in 72 * 30:
				await physics_frame
				vmax = maxf(vmax, v.speed)
				t_run += 1.0 / 72.0
				if v.speed > 35.0:
					break   # rotation speed (as test_air_sea.gd: a pilot rotates, not at the ground run's plateau)
			print("  %s: %.1f m/s after %.0f s full throttle on the runway (y %.1f)" % [m, vmax, t_run, v.global_position.y])
			check(vmax > 25.0, "%s reaches take-off speed" % m)
			var gy := v.global_position.y
			# a pilot's rotation (stick back a third for 1.5 s, then centred: test_air_sea.gd); a held -0.6 for 6 s
			# over-rotated the taildragger Cuban 800 and the Shamal onto their tails
			v.pitch_in = -0.35
			var ymax := gy
			for i in 72 * 6:
				await physics_frame
				ymax = maxf(ymax, v.global_position.y)
				# (vehicles round 10-26: after the 1.5 s rotation the pilot keeps a little back pressure, -0.2, as
				# VehicleTelemetry.takeoff: the flight model's hands-off trim holds the flight path, so a centred stick
				# just after lift-off flew the Cuban 800 / Shamal / Luxor level 1-2 m over the runway)
				if i == 108:
					v.pitch_in = -0.2
			v.pitch_in = 0.0
			print("  %s: climbed %.1f m after pulling up" % [m, ymax - gy])
			check(ymax - gy > 8.0, "%s takes off" % m)
		"train":
			print("  %s: train carriage (TrainSet test below)" % m)
		_:
			print("  %s (%s): model and data only (no class physics yet)" % [m, t])
	v.queue_free()
	if v.kind == "train" and m == "freight":
		await _train_test()

## A freight train on track 0 (trains.json, when exported): every bogie stays on
## the track, carriages keep their gap, the train reaches the track speed.
func _train_test() -> void:
	var f := FileAccess.open("res://gamedata/vehicles/trains.json", FileAccess.READ)
	if f == null or not GtaVehicleModel.exists("freightcar"):
		print("skip  train set (run converter/vehicles.py trains and export freightcar)")
		return
	var data: Dictionary = JSON.parse_string(f.get_as_text())
	var t := TrainSet.new()
	root.add_child(t)
	check(t.setup(data, 0, "freight_config0", 500.0), "train set builds (freight_config0 on track 0)")
	print("  train: %d carriages, track %.0f m, looping %s, speed target %.1f m/s" % [t.carriages.size(), t.length, t.looping, t.target_speed])
	for i in 72 * 20:
		await physics_frame
	var worst := 0.0
	for c in t.carriages:
		var v: GtaVehicle = c["vehicle"]
		for b in ["bogie_f", "bogie_r"]:
			# the bogie's pivot in plan, at the track height (the body sits carriage_vert_offset above it)
			var bp := v.model.bone_position(b)
			var p: Vector3 = v.global_transform * Vector3(bp.x, 0.0, bp.z) - v.global_basis.y * float(c["vert"])
			worst = maxf(worst, t.distance_to_track(p))
	print("  train after 20 s: %.1f m/s, at %.0f m; worst bogie offset from the track %.2f m" % [t.speed, t.distance, worst])
	check(worst < 0.5, "train bogies stay on the track")
	check(t.speed > 5.0, "train reaches its running speed")
	var c0: GtaVehicle = t.carriages[0]["vehicle"]
	var c1: GtaVehicle = t.carriages[1]["vehicle"]
	var g := c0.global_position.distance_to(c1.global_position)
	print("  first two carriages %.1f m apart (origins)" % g)
	check(g > 5.0 and g < 30.0, "carriages coupled at a carriage length")
	t.queue_free()
	await _traffic_test(data)

## Ambient trains (TrainTraffic): near the freight main line by Mission Row a
## random (spawnable) train appears on each active track, none of them a
## script-only config; far away they are removed.
func _traffic_test(data: Dictionary) -> void:
	var focus := Node3D.new()
	root.add_child(focus)
	focus.global_position = Vector3(664.6, 20.9, 948.8)   # GTA (664.6, -948.8, 20.9), track 0
	var tt := TrainTraffic.new()
	root.add_child(tt)
	tt.setup(data, focus, 7)
	tt.update_now()
	var n := tt.train_count()
	var script_only := 0
	for i in tt.trains:
		for ts in tt.trains[i]:
			check(ts.carriages.size() > 0, "ambient train on track %d has carriages" % i)
	for c in data["configs"]:
		if bool(data["configs"][c].get("no_random_spawn", false)):
			script_only += 1
	print("  ambient trains near Mission Row: %d (tracks %s); %d of %d configs are script-only" % [n, tt.trains.keys(), script_only, data["configs"].size()])
	check(n >= 1, "ambient trains spawn near the freight line")
	check(tt.trains.has(0), "the main freight line (track 0) has a train")
	for i in 72 * 5:
		await physics_frame
	var ts0: TrainSet = tt.trains[0][0]
	check(ts0.speed > 1.0, "the ambient train is running")
	focus.global_position = Vector3(-3000, 0, 3000)
	tt.update_now()
	await physics_frame
	print("  after moving 4 km away: %d ambient trains" % tt.train_count())
	check(tt.train_count() == 0, "far trains are removed")
	tt.queue_free()
	focus.queue_free()

func _wall_and_reverse(car: GtaVehicle, m: String) -> void:
	car.brake = 1.0
	car.throttle = 0.0
	for i in 72 * 6:
		await physics_frame
		if absf(car.speed) < 0.2:
			break
	car.brake = 0.0
	var fwd := -car.global_basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var wall := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(30, 4, 1)
	cs.shape = box
	wall.add_child(cs)
	root.add_child(wall)
	wall.global_transform = Transform3D(Basis.looking_at(fwd, Vector3.UP), car.global_position + fwd * 35.0 + Vector3.UP * 1.5)
	await physics_frame
	var hit_v := 0.0
	car.throttle = 1.0
	for i in 72 * 12:
		await physics_frame
		car.throttle = 1.0 if car.speed < 10.0 else 0.0   # hold ~10 m/s into the wall
		hit_v = maxf(hit_v, car.speed)
		if (car.global_position - wall.global_position).dot(fwd) > -4.0 and absf(car.speed) < 0.5 and i > 72:
			break
	car.throttle = 1.0
	for i in 36:
		await physics_frame   # still pushing against the wall
	car.throttle = 0.0
	var p0 := car.global_position
	car.brake = 1.0
	for i in 72 * 4:
		await physics_frame
	var back := (p0 - car.global_position).dot(fwd)
	car.brake = 0.0
	print("  %s: hit the wall at %.1f m/s, backed away %.2f m in 4 s (gear %d)" % [m, hit_v, back, car.gear + 1])
	print("  %s: damage: %d impacts, %d dents, body %.0f, engine %.0f" % [m, car.impacts, car.model.dent_count(), car.body_health, car.engine_health])
	check(car.impacts > 0 and car.model.dent_count() > 0, "%s: the wall impact dents the body" % m)
	check(car.body_health < float(car.model.manifest.get("vehicle", {}).get("defaultBodyHealth", 1000.0)), "%s: the impact costs body health" % m)
	check(back >= 3.0, "%s reverses >= 3 m away from a wall in 4 s" % m)
	wall.queue_free()

## VehicleDriver on a stand-in rig: enter puts the head on the driver's eye,
## facing the car's forward; exit stands the rig beside the driver door.
func _enter_exit(car: GtaVehicle) -> void:
	car.brake = 1.0
	for i in 72 * 3:
		await physics_frame
	var rig := CharacterBody3D.new()
	rig.set_script(load("res://scripts/tests/_rig_stub.gd") if ResourceLoader.exists("res://scripts/tests/_rig_stub.gd") else null)
	var cam := Camera3D.new()
	cam.position.y = 1.65
	rig.add_child(cam)
	rig.set_meta("head", cam)
	root.add_child(rig)
	rig.global_position = car.driver_door_point()
	var d := VehicleDriver.new()
	d.player = rig
	root.add_child(d)
	d.add_vehicle(car)
	check(d.nearest_enterable() == car, "the driver door is within reach")
	await d.enter_vehicle(car, true)
	await process_frame
	var eye := car.driver_eye().origin
	var head: Camera3D = cam
	check(head.global_position.distance_to(eye) < 0.02, "seated: head on the driver's eye (%.3f m)" % head.global_position.distance_to(eye))
	check((-head.global_basis.z).dot(-car.global_basis.z) > 0.99, "seated: looking along the car")
	await d.exit_vehicle(true)
	var out := Vector2(rig.global_position.x, rig.global_position.z).distance_to(Vector2(car.driver_door_point().x, car.driver_door_point().z))
	# (the game's get-out spot since the exit round: the clip's root motion from the seat, VehicleDriver.exit_spot)
	var lo := car.global_transform.affine_inverse() * rig.global_position
	check(d.current == null and out < 1.0 and lo.x < car.hull_min.x, "exit: standing beside the driver door (%.2f m from the door point, x %.2f)" % [out, lo.x])
	d.queue_free()
	rig.queue_free()
