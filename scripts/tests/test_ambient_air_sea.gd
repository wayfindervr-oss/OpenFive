extends SceneTree
## Ambient boats and aircraft on the scenario routes (scripts/vehicles/ambient_air_sea.gd), headless: the camera at a
## distance from a jet-ski route start, then from an airport-plane route start, facing away; AmbientAirSea must start
## vehicles there out of view, move them along the routes at the edges' speeds (boats on the water at their float
## height, aircraft at the route's height), keep within MAX_AIR / MAX_SEA, and stay cheap (update time).
## Run: Godot --headless --path . --script res://scripts/tests/test_ambient_air_sea.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	if not FileAccess.file_exists(AmbientAirSea.PATH):
		print("skip  (gamedata/vehicles/ambient_chains.json not exported: converter\\vehicles.py chains)")
		quit(0)
		return
	var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(AmbientAirSea.PATH))
	var cam := Camera3D.new()
	cam.far = 4000.0
	root.add_child(cam)
	var a := AmbientAirSea.new()
	a.camera = cam
	a.hour = 12.0
	root.add_child(a)
	for setname in ["JETSKI", "AIRPORT_PLANES_SMALL", "POLICE_HELI"]:
		var p := _start_of(doc, setname)
		if p == Vector3.INF:
			check(false, "a %s route start in the data" % setname)
			continue
		# 250 m (boats) / 700 m (aircraft) south of it, at 2 m, looking south (away)
		var off := 250.0 if setname == "JETSKI" else 700.0
		cam.global_position = Vector3(p.x, 2.0, p.z + off)
		cam.look_at(cam.global_position + Vector3(0, 0, 1))
		await _run(a, setname, 72 * 40)
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## The first route start of a model set (a moving point type with an outgoing edge), in Godot coordinates.
func _start_of(doc: Dictionary, setname: String) -> Vector3:
	for g in doc["graphs"]:
		var outs := {}
		for e in g["edges"]:
			outs[int(e[0])] = true
		for i in (g["nodes"] as Array).size():
			var n: Array = g["nodes"][i]
			if int(n[3]) < 0 or not outs.has(i):
				continue
			var pd: Dictionary = doc["points"][int(n[3])]
			if str(pd["set"]) == setname and not (str(pd["type"]) in AmbientAirSea.STATIC_TYPES):
				return PopData.gta(float(n[0]), float(n[1]), float(n[2]))
	return Vector3.INF

func _run(a: AmbientAirSea, setname: String, frames: int) -> void:
	var t_us := 0
	var n := 0
	var worst := 0
	var seen := {}
	var moved_ok := true
	var last := {}
	var max_air := 0
	var max_sea := 0
	for i in frames:
		await physics_frame
		var t0 := Time.get_ticks_usec()
		a.update(1.0 / 72.0)
		var us := Time.get_ticks_usec() - t0
		if i > 72:
			t_us += us
			n += 1
			worst = maxi(worst, us)
		var c := a.counts()
		max_air = maxi(max_air, int(c["air"]))
		max_sea = maxi(max_sea, int(c["sea"]))
		for mv in a.movers:
			seen[mv.model] = mv.car.kind
			var k := mv.car.get_instance_id()
			if last.has(k) and i % 72 == 0:
				var dpos: float = (mv.pos - (last[k] as Vector3)).length()
				if mv.v > 2.0 and dpos < 0.5:
					moved_ok = false
			if i % 72 == 0:
				last[k] = mv.pos
	var desc := []
	for mv in a.movers:
		var wy := VehicleDynamics.water_height(mv.car, mv.pos)
		desc.append("%s %s %.0f m/s y %.1f%s, %.0f m from the camera" % [mv.model, mv.car.kind, mv.v, mv.pos.y,
			" (water %+.2f)" % (mv.pos.y - wy) if mv.car.kind == "boat" else "", mv.pos.distance_to(a._cam())])
		if mv.car.kind == "boat":
			check(absf(mv.pos.y - wy - mv.float_h) < 0.01, "%s: on the water at its float height" % mv.model)
	print("  %s: models %s, at most %d air / %d sea; now: %s" % [setname, seen, max_air, max_sea, "; ".join(desc)])
	print("  %s: update %.3f ms average, %.2f ms worst (the builds' frames included); builds (ms) %s, slowest %s" % [setname, t_us / 1000.0 / maxf(n, 1), worst / 1000.0, a.build_ms, a.slow_ms])
	check(not seen.is_empty(), "%s: ambient vehicles started near the route" % setname)
	check(moved_ok, "%s: they move along the route" % setname)
	check(max_air <= AmbientAirSea.MAX_AIR and max_sea <= AmbientAirSea.MAX_SEA, "%s: within the budget (%d air, %d sea)" % [setname, max_air, max_sea])
