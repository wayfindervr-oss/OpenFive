extends SceneTree
## Traffic weave round (10-27; headset video 20261026-195544 at 6:42 / 8:46 / 11:32: traffic cars weaving side to side
## on the Senora Freeway, Route 1 and the Great Ocean Highway as the player drove by at 45-48 m/s). Headless, a flat
## floor and a synthetic YND road (no game road data): a straight two-lane-each-way road at speed class 3 (25 m/s)
## whose nodes, every 12 m, are on the YND's 0.25 m grid (the headings alternate by ~0.6 deg node to node, as on the
## Great Ocean Highway at (-728, 5519)), then a 300 m radius bend. A traffic car (tailgater, mule, benson when exported)
## is driven by TrafficPopulation._drive itself with the player's stand-in 9 m to its side: it goes to physics mode
## (the AI driver) and back on rails as the stand-in drops back, as when the player overtakes. Measured from the
## physics hand-over on: the car's sideways offset from its lane (max, and reversals of more than WEAVE_M each side),
## yaw-rate reversals over FLIP_RATE, and the rails hand-back's offset. QC_OLD_WEAVE=1: the AI drive before this round.
## Skips when no vehicle is exported.
## Run: Godot --headless --path . --script res://scripts/tests/test_traffic_weave.gd

const DT := 1.0 / 72.0
const WEAVE_M := 0.2
const FLIP_RATE := 6.0   ## (traffic_motion_check ZZ_RATE)
const SIDE_M := 5.4   ## the stand-in's lane: the next one over
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## nodes: [x, y] GTA (z 0); links: [a, b, fwd, back, off, flags]
func _data(nodes: Array, links: Array) -> PopData:
	var d := PopData.new()
	var ns: Array = []
	for i in nodes.size():
		ns.append([nodes[i][0], nodes[i][1], 0.0, 3, 0, 32, 8, 0])
	var ls: Array = []
	for l in links:
		ls.append([l[0], l[1], l[2], l[3], l[4], l[5], 10])
	d._load_roads({"nodes": ns, "links": ls})
	return d

## The road: north 900 m (nodes every 12 m on the 0.25 m grid), then a 300 m radius bend to the east over 400 m.
func _road() -> PopData:
	var pts: Array = []
	for i in 76:
		pts.append(Vector2(0.0, i * 12.0))
	var c := Vector2(300.0, 900.0)
	for i in range(1, 34):
		var a := PI - i * 12.0 / 300.0
		pts.append(c + Vector2(cos(a), sin(a)) * 300.0)
	var nodes: Array = []
	for i in pts.size():
		var p: Vector2 = pts[i]
		# (the YND stores node positions in quarter metres; a small tilt makes the rounding alternate node to node)
		var q := Vector2(p.x + p.y * 0.0104, p.y)
		nodes.append([snappedf(q.x, 0.25), snappedf(q.y, 0.25)])
	var links: Array = []
	for i in pts.size() - 1:
		links.append([i, i + 1, 2, 2, 0.0, 0])
	return _data(nodes, links)

func _model(names: Array) -> String:
	for n in names:
		if FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % n):
			return n
	return ""

func _run() -> void:
	# (the class's static switches, read here: under --script its static initialisers may not have run)
	TrafficPopulation.ROAD_JOINS = OS.get_environment("QC_TRAFFIC_ROAD_JOINS") != "0"
	TrafficPopulation.OLD_WEAVE = OS.get_environment("QC_OLD_WEAVE") == "1"
	TrafficPopulation.OLD_MOTION = OS.get_environment("QC_OLD_TRAFFIC") == "1"
	TrafficPopulation.OLD_STOPS = OS.get_environment("QC_OLD_STOPS") == "1"
	TrafficPopulation.LAG_YAW = OS.get_environment("QC_TRAFFIC_LAG_YAW") == "1"
	var models: Array = []
	for m in ["tailgater", "mule", "benson"]:
		if not _model([m]).is_empty():
			models.append(m)
	if models.is_empty():
		print("skip  (gamedata vehicles not exported)")
		quit(0)
		return
	var fl := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	fl.add_child(cs)
	root.add_child(fl)
	var rows: Array[String] = []
	for m in models:
		var r: Dictionary = await _drive(m)
		rows.append("%-9s v %.1f m/s, physics %.1f s: lateral max %.2f m, reversals > %.1f m: %d, yaw flips: %d, yaw rate max %.1f deg/s, hand-back offset %.2f m" % [
			m, r.v, r.phys_s, r.lat_max, WEAVE_M, r.weaves, r.flips, r.rate_max, r.back_off])
		check(r.phys_s > 5.0, "%s: drove in physics mode beside the player (%.1f s)" % [m, r.phys_s])
		check(r.lat_max < 0.6, "%s: keeps within 0.6 m of its lane in physics mode (%.2f)" % [m, r.lat_max])
		check(r.weaves <= 1, "%s: no side-to-side weave (%d reversals over %.1f m)" % [m, r.weaves, WEAVE_M])
		check(r.flips <= 4, "%s: yaw rate steady (%d reversals over %.0f deg/s)" % [m, r.flips, FLIP_RATE])
		check(r.rate_max < 12.0, "%s: no yaw pulse over 12 deg/s (%.1f)" % [m, r.rate_max])
	print("  synthetic two-lane road, 25 m/s, the player's stand-in 9 m aside%s:" % (" [QC_OLD_WEAVE=1]" if TrafficPopulation.OLD_WEAVE else ""))
	for s in rows:
		print("    ", s)
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## The lane line's sideways offset of p (Godot) from the agent's current piece (m, + = right of travel).
func _lat(ag: TrafficPopulation.Agent, p: Vector3) -> float:
	var sg: Dictionary = ag.segs[0]
	var a: Vector3 = sg["a"]
	var b: Vector3 = sg["b"]
	var d := b - a
	d.y = 0.0
	if d.length() < 0.01:
		return 0.0
	d = d.normalized()
	var rel := p - a
	rel.y = 0.0
	return rel.dot(d.cross(Vector3.UP))

func _drive(m: String) -> Dictionary:
	var data := _road()
	var tr := TrafficPopulation.new()
	root.add_child(tr)
	tr.data = data
	var stand := Node3D.new()
	root.add_child(stand)
	stand.global_position = Vector3(0, 0, 5000)   # far at first: on rails
	tr.player_node = stand
	var car := GtaVehicle.new()
	tr.add_child(car)
	car.spawn(m)
	car.controller = tr
	var l := -1
	for i in data.lane_from.size():
		if data.lane_from[i] == 2 and data.lane_to[i] == 3 and data.lane_index[i] == 1:
			l = i
	var ag := TrafficPopulation.Agent.new()
	ag.car = car
	ag.model = m
	ag.ride_h = tr._ride_height(car)
	ag.rest = car.hd.lower + 1.0 / (car.hd.susp_force * maxf(car.wheels.size(), 1))
	ag.front = absf(car.hull_min.z) if car.hull_min.z < 0.0 else 2.2
	if car.wheels.size() >= 2:
		ag.wb = absf(float(car.wheels[0]["pos"].z) - float(car.wheels[-1]["pos"].z))
	var d0 := data.lane_b[l] - data.lane_a[l]
	ag.yaw = atan2(-d0.x, -d0.z)
	ag.segs = [tr._lane_seg(l)]
	ag.s = 1.0
	ag.v = data.lane_speed(l)
	tr.agents = [ag]
	tr._set_kinematic(car, true)
	tr._place(ag, 0.0)
	var r := {"v": ag.v, "phys_s": 0.0, "lat_max": 0.0, "weaves": 0, "flips": 0, "rate_max": 0.0, "back_off": 0.0}
	var side := 0
	var flip_sign := 0
	var flip_t := -10.0
	var prev_yaw := car.rotation.y
	var t := 0.0
	var was_phys := false
	var settle := 0.0
	while t < 40.0:
		var cam := car.global_position
		# the stand-in: from 4 s on beside the car (9 m to its left) for 20 s, then dropping back out of range
		var fwd := -car.global_basis.z
		fwd.y = 0.0
		fwd = fwd.normalized()
		# (the player overtaking in the next lane: from 60 m behind to 60 m ahead at 20 m/s more, then at 8 m/s more)
		var rel := -1000.0
		if t > 4.0 and t < 10.0:
			rel = -60.0 + (t - 4.0) * 20.0
		elif t > 12.0 and t < 27.0:
			rel = -60.0 + (t - 12.0) * 8.0
		stand.global_position = car.global_position + fwd * rel + fwd.cross(Vector3.UP) * -SIDE_M
		tr._drive(ag, DT, cam)
		await physics_frame
		t += DT
		var yaw := car.rotation.y
		var rate := rad_to_deg(angle_difference(prev_yaw, yaw)) / DT
		prev_yaw = yaw
		if ag.physics and not was_phys:
			settle = 0.0
		was_phys = ag.physics
		if t < 4.0 or ag.segs.is_empty():
			continue
		settle += DT
		var lat := _lat(ag, car.global_position)
		if ag.physics:
			r["phys_s"] += DT
		if settle < 0.5 and OS.get_environment("QC_WEAVE_TRACE") != "1":
			continue
		r["lat_max"] = maxf(r["lat_max"], absf(lat))
		r["rate_max"] = maxf(r["rate_max"], absf(rate))
		if not ag.physics and t > 24.0 and r["back_off"] == 0.0:
			r["back_off"] = absf(lat)
		if absf(lat) > WEAVE_M:
			var sg := 1 if lat > 0.0 else -1
			if side != 0 and sg != side:
				r["weaves"] += 1
			side = sg
		if absf(rate) > FLIP_RATE and car.speed > 3.0:
			var fs := 1 if rate > 0.0 else -1
			if flip_sign != 0 and fs != flip_sign and t - flip_t < 2.0:
				r["flips"] += 1
			flip_sign = fs
			flip_t = t
		var tr_on := OS.get_environment("QC_WEAVE_TRACE") == "1" and (int(t * 72.0) % 9 == 0 or (t > 4.0 and t < 4.8))
		if tr_on:
			var nc := 0
			for w in car.wheels:
				nc += 1 if w["contact"] else 0
			print("    pos %s v %s w %s contacts %d freeze %s" % [car.global_position, car.linear_velocity, car.angular_velocity, nc, car.freeze])
		if tr_on:
			print("  %s t %.2f %s v %.1f lat %+.2f rate %+.1f steer %+.3f angle %+.3f" % [m, t, "phys" if ag.physics else "rail",
				car.speed, lat, rate, car.steer, car.steer_angle])
	car.queue_free()
	stand.queue_free()
	tr.queue_free()
	await physics_frame
	return r
