extends SceneTree
## Aircraft generators and taken slots (11-15 playtest). Headless:
##   1. Taken slots, every vehicle kind (car, bike, boat, plane, helicopter): a car generator the player took a vehicle
##      from is not refilled while that vehicle is about, also after its state is wiped (TrafficPopulation.rebase does
##      that when the island tiles under the player change), and is refilled once the vehicle is beyond the generator's
##      range; the same for a static scenario point (AmbientAirSea: the moored boat the playtest saw come back on top
##      of the one taken). Each also with the old rule (QC_OLD_TAKEN_SLOTS), which refills at once (the bug shown).
##   2. Static aircraft points (synthetic): a parked plane / helicopter stands on the ground with its gear down.
##   3. With the real data (skips without gamedata): AmbientAirSea keeps the aircraft points (LSIA, Sandy Shores,
##      McKenzie, Zancudo, the helipads), and a Sandy point at 16:00 asks for its plane; the LSIA car generators'
##      aircraft (cuban800, mammatus, velum, shamal, luxor) resolve and spawn from TrafficPopulation's parked pass.
## Synthetic fixtures except part 3; the vehicles are the exported models (skips without gamedata/vehicles).
## Run: Godot --headless --path . --script res://scripts/tests/test_taken_slots.gd

const KINDS := ["blista", "sanchez", "seashark", "cuban800", "polmav"]
var fails := 0
var _x := -2600.0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	if FileAccess.open("res://gamedata/vehicles/index.json", FileAccess.READ) == null:
		print("skip  (gamedata/vehicles not exported)")
		_done()
		return
	TrafficPopulation.OLD_BUDGET = true   # (no frame budget in a headless test: every parked pass runs)
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(3000, 1, 8000)   # x -3300..-300: land; the sea (no floor, level 0) from x 0
	cs.shape = box
	cs.position = Vector3(-1800, -0.5, 0)
	floor_body.add_child(cs)
	root.add_child(floor_body)
	await physics_frame
	for m in KINDS:
		if not GtaVehicleModel.exists(m):
			check(false, "%s exported" % m)
			continue
		for old in [false, true]:
			await _cargen(m, old)
	for m in ["seashark", "cuban800", "polmav"]:
		if GtaVehicleModel.exists(m):
			for old in [false, true]:
				await _point(m, old)
	await _real()
	_done()

func _done() -> void:
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _wet(m: String) -> bool:
	return str(TrafficPopulation._model_kind.get(m, "car")) in ["boat", "sub"]

## A camera `back` m behind `p` (on +z), looking away from it (-z is forward): `p` is out of view.
func _cam_at(p: Vector3, back := 10.0) -> Camera3D:
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.global_position = p + Vector3(0, 2, -back)
	return cam

func _pass(tp: TrafficPopulation, cam: Camera3D, n := 3) -> void:
	for i in n:
		tp._parked_t = 0.0
		tp._update_parked(0.5, cam.global_position, {"max_parked": 20})
		await physics_frame

func _cargen(m: String, old: bool) -> void:
	TrafficPopulation.OLD_TAKEN = old
	TrafficPopulation._cg_taken.clear()
	var tag := "%s%s" % [m, " (QC_OLD_TAKEN_SLOTS)" if old else ""]
	var tp := TrafficPopulation.new()
	tp.data = PopData.new()
	tp.rng.seed = 5
	root.add_child(tp)
	tp._fixed_models()
	var a := tp._make(m)
	var b := tp._make(m)
	if a == null or b == null:
		check(false, "%s builds" % m)
		tp.queue_free()
		return
	tp._pool[m] = [a, b]
	_x += 120.0
	var gp := Vector3(_x + 2800.0, 1.0, 0.0) if _wet(m) else Vector3(_x, 1.5, 3000.0)
	# 3683: Force Spawn + Ignore Density, day and night, both players (no roll, the Quest cap)
	var c := {"pos": gp, "yaw": 0.0, "model": PopData.joaat(m), "flags": 3683, "group": 0}
	tp.data.parked = [c]
	var airsea := tp._is_airsea(c)
	var rng_m := TrafficPopulation.AIRSEA_RANGE if airsea else TrafficPopulation.PARKED_RANGE
	var cam := _cam_at(gp)
	tp.camera = cam
	tp._parked_first = false
	await _pass(tp, cam, 1)
	check(tp.parked_cars.size() == 1, "%s: the generator spawns its vehicle" % tag)
	if tp.parked_cars.is_empty():
		tp.queue_free()
		cam.queue_free()
		return
	var took: GtaVehicle = tp.parked_cars[0].car
	var rig := Node3D.new()
	root.add_child(rig)
	tp.player_node = rig
	check(tp.player_took(took), "%s: the player takes it" % tag)
	# the player at the wheel, a few metres off the spot (pulled out / under way)
	took.global_position = gp + Vector3(12.0, 0.0, 0.0)
	rig.global_position = took.global_position
	await _pass(tp, cam)
	var kept1 := tp.parked_cars.is_empty()
	tp._cg_state.clear()   # (as TrafficPopulation.rebase: the island tiles under the player changed)
	await _pass(tp, cam)
	var kept2 := tp.parked_cars.is_empty()
	if old:
		check(kept1 and not kept2, "%s: (old rule) not refilled while the state lasts (%s), refilled on top once a rebase wipes it (%s)" % [tag, kept1, not kept2])
	else:
		check(kept1, "%s: not refilled while the player has its vehicle beside the spot" % tag)
		check(kept2, "%s: still not refilled after the generator states are wiped (rebase)" % tag)
		# the vehicle away beyond the generator's range, the camera away past the despawn distance and back: refilled
		took.global_position = gp + Vector3(rng_m + 20.0, 0.0, 0.0)
		rig.global_position = took.global_position
		cam.global_position = gp + Vector3(0, 2, -(TrafficPopulation.AIRSEA_DESPAWN + 60.0))
		await _pass(tp, cam)
		cam.global_position = gp + Vector3(0, 2, -10.0)
		await _pass(tp, cam)
		check(tp.parked_cars.size() == 1, "%s: refilled once the vehicle taken is %.0f m away (beyond the generator's range)" % [tag, rng_m + 20.0])
		# a spawn needs its spot clear: the vehicle taken left back on the spot blocks it
		for ag in tp.parked_cars.duplicate():
			tp._release(ag)
		tp.parked_cars.clear()
		tp._cg_state.clear()
		TrafficPopulation._cg_taken.clear()
		took.global_position = gp + Vector3(1.0, 0.0, 0.0)
		await _pass(tp, cam)
		check(tp.parked_cars.is_empty(), "%s: no spawn on top of the vehicle the player left on the spot" % tag)
	tp.queue_free()
	took.queue_free()
	cam.queue_free()
	rig.queue_free()
	await physics_frame
	TrafficPopulation.OLD_TAKEN = false
	TrafficPopulation._cg_taken.clear()

func _airsea_node() -> AmbientAirSea:
	OS.set_environment("QC_AIRSEA", "0")   # (no chains file read: the points are the test's)
	var a := AmbientAirSea.new()
	root.add_child(a)
	OS.set_environment("QC_AIRSEA", "")
	a.enabled = true
	a._task = -1
	a.hour = 12.0
	return a

func _point(m: String, old: bool) -> void:
	AmbientAirSea.OLD_TAKEN = old
	var tag := "point %s%s" % [m, " (QC_OLD_TAKEN_SLOTS)" if old else ""]
	var a := _airsea_node()
	var wet := _wet(m)
	_x += 120.0
	var p := Vector3(_x + 2800.0, 0.3, 400.0) if wet else Vector3(_x, 0.2, 2600.0)
	a._idle_pts = [{"pos": p, "yaw": 0.0, "set": "TEST", "boats": [m], "start": 0, "end": 0, "prob": 0,
		"type": "WORLD_VEHICLE_BOAT_IDLE" if wet else "WORLD_VEHICLE_PARK_PERPENDICULAR_NOSE_IN", "air": not wet}]
	var cam := _cam_at(p)
	a.camera = cam
	var car := GtaVehicle.new()
	a.add_child(car)
	if not car.spawn(m):
		check(false, "%s builds" % tag)
		a.queue_free()
		return
	a._start(car, m, ["idle", 0, not wet])
	var cnt := a.counts()
	check(a.movers.size() == 1 and int(cnt["idle_air" if not wet else "idle"]) == 1, "%s: stands at its point (%s)" % [tag, cnt])
	if not wet and not old:
		await physics_frame
		var y := car.global_position.y
		check(y > 0.1 and y < 4.0 and car.gear_down and absf(car.global_basis.y.angle_to(Vector3.UP)) < 0.01,
			"%s: parked on the ground under the point, level, gear down (origin y %.2f)" % [tag, y])
	var rig := Node3D.new()
	root.add_child(rig)
	a.player_node = rig
	check(a.player_took(car), "%s: the player takes it" % tag)
	car.global_position = p + Vector3(12.0, 0.0, 0.0)
	rig.global_position = car.global_position
	a._try_idle(cam.global_position)
	var refilled := not a._wait.is_empty()
	if old:
		check(refilled, "%s: (old rule) a new one asked for at once on the point taken" % tag)
	else:
		check(not refilled, "%s: no new one on the point while the vehicle taken is within %.0f m" % [tag, AmbientAirSea.IDLE_RANGE])
		car.global_position = p + Vector3(AmbientAirSea.IDLE_RANGE + 20.0, 0.0, 0.0)
		rig.global_position = car.global_position
		a._try_idle(cam.global_position)
		check(not a._wait.is_empty(), "%s: the point is used again once the vehicle is beyond %.0f m" % [tag, AmbientAirSea.IDLE_RANGE])
		a._wait.clear()
		# a traffic vehicle on the spot blocks the point (a helipad is a car generator and a scenario point at once)
		var tp := TrafficPopulation.new()
		tp.data = PopData.new()
		root.add_child(tp)
		var ag := TrafficPopulation.Agent.new()
		var other := GtaVehicle.new()
		tp.add_child(other)
		other.global_position = p + Vector3(2.0, 0.0, 0.0)
		ag.car = other
		tp.parked_cars.append(ag)
		a.traffic = tp
		a._try_idle(cam.global_position)
		check(a._wait.is_empty(), "%s: not used while a generator's vehicle stands on its spot" % tag)
		a._wait.clear()
		tp.parked_cars.clear()
		tp.queue_free()
	a.queue_free()
	car.queue_free()
	cam.queue_free()
	rig.queue_free()
	await physics_frame
	AmbientAirSea.OLD_TAKEN = false

func _real() -> void:
	if not FileAccess.file_exists(AmbientAirSea.PATH) or not FileAccess.file_exists("res://gamedata/population/areas/airport.json"):
		print("skip  real data (gamedata/vehicles/ambient_chains.json, gamedata/population/areas/airport.json)")
		return
	# the static aircraft points: (GTA x, y, radius) -> wanted at least n
	var places := [["LSIA", -1300.0, -2950.0, 700.0, 4], ["Sandy Shores airfield", 1697.0, 3279.0, 150.0, 1],
		["McKenzie airstrip", 2141.0, 4812.0, 150.0, 1], ["Fort Zancudo", -2287.0, 3182.0, 150.0, 1],
		["Mission Row / Davis / Vespucci / hospital helipads", 0.0, 0.0, 1800.0, 5]]
	for old in [false, true]:
		AmbientAirSea.OLD_IDLE_AIR = old
		var a := _airsea_node()
		a._doc = JSON.parse_string(FileAccess.get_file_as_string(AmbientAirSea.PATH))
		a._index()
		var line := ""
		for pl in places:
			var n := 0
			for ip in a._idle_pts:
				var q: Vector3 = ip["pos"]
				if bool(ip["air"]) and Vector2(q.x - float(pl[1]), -q.z - float(pl[2])).length() < float(pl[3]):
					n += 1
			line += "%s %d, " % [pl[0], n]
			if not old:
				check(n >= int(pl[4]), "static aircraft points at %s: %d (at least %d)" % [pl[0], n, int(pl[4])])
		print("     %s: %s" % ["QC_OLD_AIRSEA_IDLE_AIR=1" if old else "now", line])
		if old:
			check(a._idle_pts.filter(func(ip): return bool(ip["air"])).is_empty(), "(old rule) no aircraft point kept")
		else:
			# Sandy's PLANE_COUNTRYSIDE point (hours 15-20) at 16:00, the camera beside it looking away: its plane is asked for
			var sandy := PopData.gta(1697.51, 3279.18, 40.15)
			var cam := _cam_at(sandy, 20.0)
			a.camera = cam
			a.hour = 16.0
			a._try_idle(cam.global_position)
			var w: Array = a._wait.keys()
			check(w.size() == 1 and str(w[0]) in ["cuban800", "stunt", "mammatus"], "Sandy Shores airfield at 16:00: a PLANE_COUNTRYSIDE plane asked for (%s)" % [w])
			a._wait.clear()
			a.hour = 12.0
			a._try_idle(cam.global_position)
			check(a._wait.is_empty(), "Sandy Shores airfield at 12:00: none (the point's hours are 15-20)")
			cam.queue_free()
		a.queue_free()
		await physics_frame
	AmbientAirSea.OLD_IDLE_AIR = false
	# LSIA's car generators: the hangars' aircraft resolve as fixed aircraft and spawn from the parked pass
	var d := PopData.new()
	if not d.load_area("airport"):
		check(false, "the airport area loads")
		return
	var tp := TrafficPopulation.new()
	tp.data = d
	tp.rng.seed = 2
	root.add_child(tp)
	tp._fixed_models()
	var want := {}
	for k in d.parked.size():
		var c: Dictionary = d.parked[k]
		var m := str(tp._hash_model.get(int(c["model"]), ""))
		if str(TrafficPopulation._model_kind.get(m, "")) in ["plane", "heli"]:
			want[k] = m
			check(TrafficPopulation.cg_allowed(int(c["flags"]), false) and tp._is_airsea(c), "LSIA generator %d (%s, flags %d): a fixed aircraft, allowed by day" % [k, m, int(c["flags"])])
	check(want.size() >= 2, "LSIA's airport area has aircraft generators (%s)" % [want.values()])
	for m in want.values():
		if not tp._pool.has(m):
			var car := tp._make(m)
			tp._pool[m] = [car] if car != null else []
	for k in want:
		var cp: Vector3 = d.parked[k]["pos"]
		var cam := _cam_at(cp)
		tp.camera = cam
		tp._parked_first = false
		await _pass(tp, cam, 1)
		var got := tp.parked_cars.any(func(ag): return ag.cg == k)
		check(got, "LSIA generator %d: its %s is parked on it" % [k, want[k]])
		cam.queue_free()
	tp.queue_free()
	await physics_frame
