extends SceneTree
## Traffic sirens round (11-30; the user's headset play: driving police3 with its siren on, the traffic did not react).
## Headless, a flat floor and synthetic YND roads (no game road data): TrafficPopulation's own plan / rails / AI drive,
## stepped as its update does (drive_step), with a scripted emergency vehicle (police3 with its own siren settings and
## SirenLights, PlayerSiren.set_on; a plain car with a bare SirenLights when police3 is not exported) driven along the
## road at EV_V, straddling the kerb lane's line as a driver passing with the siren on does.
##   siren / player     the vehicle is the player's (the cars within 16 m go to the physics AI): the kerb lane's four
##                      cars move over to the kerb (over 0.8 m by the time it reaches them) and slow (under 40 % of the
##                      lane's speed as it passes), the inner lane's car (left of its line) slows where it is without
##                      moving over, the oncoming car slows towards SY_ONC_V and keeps right; it passes them all clear
##                      of their bodies; then they move off, back onto their lanes at the lane's speed
##   siren / AI         the same with the vehicle an AI unit's (the player far away: every car on rails)
##   siren off          the player's vehicle without its siren: nothing changes (no car moves over or slows)
##   kerb               peds standing at the kerb and cars parked half in the kerb lane where the cars pull over: none
##                      is driven at (the move stops short of them), no car leaves the road
##   junction           a crossroads (a junction node with its box): the cross street's car holds at its line while the
##                      siren comes through and goes on after; without the siren it crosses in front of it (as before)
## Every run: no two traffic cars' bodies overlap. QC_OLD_SIREN_YIELD=1: the old behaviour (the siren checks fail; the
## siren-off and the junction's no-siren runs still pass). Skips when no vehicle is exported.
## Run: Godot --headless --path . --script res://scripts/tests/test_traffic_sirens.gd

const DT := 1.0 / 72.0
const EV_V := 20.0
const LANE_V := 12.5        ## PopData.SPEEDS[1]
const NODE_M := 20.0
const KERB_X := 8.1         ## the northbound kerb lane's centre (Godot x): 1.5 lanes of 5.4 m right of the road's line
const INNER_X := 2.7
const EV_X := 5.4           ## the emergency vehicle on the line between the two northbound lanes
var fails := 0
var _m := ""
var _ev_m := ""

class FakePeds extends PedPopulation:
	func acquire_driver(dict := "veh@std@ds@base", clip := "sit") -> AmbientPed:
		return null

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## nodes: [x, y] GTA (z 0); links: [a, b, fwd, back, off, flags]; flags / special: node -> YND flags / special
func _data(nodes: Array, links: Array, flags := {}, special := {}) -> PopData:
	var d := PopData.new()
	var ns: Array = []
	for i in nodes.size():
		ns.append([nodes[i][0], nodes[i][1], 0.0, 1, int(special.get(i, 0)), 32 | int(flags.get(i, 0)), 8, 0])
	var ls: Array = []
	for l in links:
		ls.append([l[0], l[1], l[2], l[3], l[4], l[5], 10])
	d._load_roads({"nodes": ns, "links": ls})
	return d

## A straight road north from GTA y 0 to 1600, two lanes each way, a node every NODE_M.
func _road() -> PopData:
	var nodes: Array = []
	var links: Array = []
	var n := int(1600.0 / NODE_M) + 1
	for i in n:
		nodes.append([0.0, i * NODE_M])
	for i in n - 1:
		links.append([i, i + 1, 2, 2, 0.0, 0])
		links.append([i + 1, i, 2, 2, 0.0, 0])
	return _data(nodes, links)

func _lane(d: PopData, a: int, b: int, k: int) -> int:
	for i in d.lane_from.size():
		if d.lane_from[i] == a and d.lane_to[i] == b and d.lane_index[i] == k:
			return i
	return -1

func _model(names: Array) -> String:
	for n in names:
		if FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % n):
			return n
	return ""

func _run() -> void:
	TrafficPopulation.OLD_SIREN_YIELD = OS.get_environment("QC_OLD_SIREN_YIELD") == "1"
	TrafficPopulation.ROAD_JOINS = OS.get_environment("QC_TRAFFIC_ROAD_JOINS") != "0"
	_m = _model(["tailgater", "asea", "premier", "blista"])
	_ev_m = _model(["police3", "police", "police2", "sheriff"])
	if _m.is_empty():
		print("skip  (gamedata vehicles not exported)")
		quit(0)
		return
	if _ev_m.is_empty():
		_ev_m = _m
	var fl := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(6000, 1, 6000)
	cs.shape = box
	cs.position.y = -0.5
	fl.add_child(cs)
	root.add_child(fl)
	var old := TrafficPopulation.OLD_SIREN_YIELD
	print("  traffic %s, emergency vehicle %s at %.0f m/s%s" % [_m, _ev_m, EV_V, " [QC_OLD_SIREN_YIELD=1]" if old else ""])
	# (QC_SIREN_ONLY=player,ai,off,kerb,junction: those runs only; QC_SIREN_TRACE=1: each car every 0.5 s)
	var only := OS.get_environment("QC_SIREN_ONLY").split(",", false)
	var r: Dictionary
	if only.is_empty() or "player" in only:
		r = await _street(true, true, false)
		_judge_on(r, "siren, the player's vehicle")
	if only.is_empty() or "ai" in only:
		r = await _street(true, false, false)
		_judge_on(r, "siren, an AI unit's vehicle")
	if only.is_empty() or "off" in only:
		r = await _street(false, true, false)
		_judge_off(r, "no siren, the player's vehicle")
	if only.is_empty() or "kerb" in only:
		r = await _street(true, false, true)
		_judge_kerb(r, "siren past peds and parked cars at the kerb")
	if only.is_empty() or "junction" in only:
		var j_on: Dictionary = await _junction(true)
		var j_off: Dictionary = await _junction(false)
		_judge_junction(j_on, j_off)
	if only.is_empty() or "bench" in only:
		await _bench()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## -- the street ----------------------------------------------------------------------------------------------------

func _agent(tr: TrafficPopulation, m: String, l: int, s: float, v: float) -> TrafficPopulation.Agent:
	var car := GtaVehicle.new()
	tr.add_child(car)
	car.spawn(m)
	car.controller = tr
	var ag := TrafficPopulation.Agent.new()
	ag.car = car
	ag.model = m
	ag.ride_h = tr._ride_height(car)
	ag.rest = car.hd.lower + 1.0 / (car.hd.susp_force * maxf(car.wheels.size(), 1))
	ag.front = absf(car.hull_min.z) if car.hull_min.z < 0.0 else 2.2
	ag.rear = car.hull_max.z if car.hull_max.z > 0.0 else 2.2
	if car.wheels.size() >= 2:
		ag.wb = absf(float(car.wheels[0]["pos"].z) - float(car.wheels[-1]["pos"].z))
	TrafficPopulation._set_axles(ag)
	var d0 := tr.data.lane_b[l] - tr.data.lane_a[l]
	ag.yaw = atan2(-d0.x, -d0.z)
	ag.segs = [tr._lane_seg(l)]
	ag.s = s
	ag.v = v
	ag.plan_t = 0.0
	tr._set_kinematic(car, true)
	tr._place(ag, 0.0)
	tr.agents.append(ag)
	return ag

## The emergency vehicle: frozen, placed by the test (as the dispatch's units on rails), its speed set; siren on / off.
func _ev(tr: TrafficPopulation, siren: bool) -> GtaVehicle:
	var ev := GtaVehicle.new()
	tr.get_parent().add_child(ev)
	ev.spawn(_ev_m)
	ev.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	ev.freeze = true
	ev.set_physics_process(false)
	if siren:
		PlayerSiren.set_on(ev, _ev_m, true)
		if not PlayerSiren.is_on(ev):
			# (no siren settings for this model: a bare SirenLights, lights and sound on, as the traffic reads them)
			var sl := SirenLights.new()
			sl.name = "Sirens"
			ev.add_child(sl)
			sl.wailing = true
	return ev

func _ev_place(ev: GtaVehicle, tr: TrafficPopulation, p: Vector3, dir: Vector3, v: float) -> void:
	var y := tr._ride_height(ev)
	ev.global_transform = Transform3D(Basis(Vector3.UP, atan2(-dir.x, -dir.z)), Vector3(p.x, y, p.z))
	ev.speed = v

## Sideways offset of p (Godot) from the agent's current piece (m, + right of travel).
static func _lat(ag: TrafficPopulation.Agent, p: Vector3) -> float:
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

static func _corners(car: Node3D) -> PackedVector2Array:
	var gv := car as GtaVehicle
	var mn: Vector3 = gv.hull_min
	var mx: Vector3 = gv.hull_max
	var xf := car.global_transform
	var out := PackedVector2Array()
	for c in [Vector3(mn.x, 0, mn.z), Vector3(mx.x, 0, mn.z), Vector3(mx.x, 0, mx.z), Vector3(mn.x, 0, mx.z)]:
		var w: Vector3 = xf * (c as Vector3)
		out.append(Vector2(w.x, w.z))
	return out

static func _separated(a: PackedVector2Array, b: PackedVector2Array) -> bool:
	for poly in [a, b]:
		var pp: PackedVector2Array = poly
		for i in pp.size():
			var e := pp[(i + 1) % pp.size()] - pp[i]
			var nrm := Vector2(-e.y, e.x)
			var a0 := INF
			var a1 := -INF
			for q in a:
				a0 = minf(a0, q.dot(nrm))
				a1 = maxf(a1, q.dot(nrm))
			var b0 := INF
			var b1 := -INF
			for q in b:
				b0 = minf(b0, q.dot(nrm))
				b1 = maxf(b1, q.dot(nrm))
			if a1 < b0 or b1 < a0:
				return true
	return false

static func _pt_poly(p: Vector2, poly: PackedVector2Array) -> float:
	var d := INF
	for i in poly.size():
		var q := Geometry2D.get_closest_point_to_segment(p, poly[i], poly[(i + 1) % poly.size()])
		d = minf(d, p.distance_to(q))
	return d

## The gap between two bodies in plan (m; 0: they overlap).
static func _gap(a: PackedVector2Array, b: PackedVector2Array) -> float:
	if not _separated(a, b):
		return 0.0
	var d := INF
	for p in a:
		d = minf(d, _pt_poly(p, b))
	for p in b:
		d = minf(d, _pt_poly(p, a))
	return d

## The street: four cars in the northbound kerb lane 25 m apart, one in the inner lane, one coming south in the
## southbound inner lane, all at the lane's speed; the emergency vehicle from 80 m behind the last kerb car at EV_V,
## on the line between the northbound lanes. `kerb`: peds at the kerb and cars parked half in the kerb lane ahead.
func _street(siren: bool, player: bool, kerb: bool) -> Dictionary:
	var data := _road()
	var tr := TrafficPopulation.new()
	root.add_child(tr)
	tr.data = data
	tr.rng.seed = 3
	var stand := Node3D.new()
	root.add_child(stand)
	stand.global_position = Vector3(0, 0, 5000)
	tr.player_node = stand
	var peds := FakePeds.new()
	tr.peds = peds
	var obst: Array[Node3D] = []
	var parked: Array[Node3D] = []
	if kerb:
		# peds standing 0.3 m past the road's edge every 6 m from GTA y 280 to 380; cars parked from 400 to 460 with their
		# left side 0.6 m inside the kerb lane
		for k in 17:
			var p := AmbientPed.new()
			root.add_child(p)
			p.global_position = Vector3(KERB_X + 2.7 + 0.3, 0.0, -(280.0 + 6.0 * k))
			peds.peds.append(p)
			obst.append(p)
		for k in 4:
			var pk := GtaVehicle.new()
			tr.add_child(pk)
			pk.spawn(_m)
			pk.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
			pk.freeze = true
			pk.set_physics_process(false)
			var hw := (pk.hull_max.x - pk.hull_min.x) * 0.5
			pk.global_transform = Transform3D(Basis.IDENTITY, Vector3(KERB_X + 2.7 - 0.6 + hw, tr._ride_height(pk), -(400.0 + 18.0 * k)))
			var pa := TrafficPopulation.Agent.new()
			pa.car = pk
			pa.model = _m
			pa.parked = true
			tr.parked_cars.append(pa)
			parked.append(pk)
	var cars: Array = []   ## [agent, role]
	for k in 4:
		var y := 200.0 + 25.0 * k
		var i := int(y / NODE_M)
		cars.append([_agent(tr, _m, _lane(data, i, i + 1, 1), y - i * NODE_M, LANE_V), "kerb%d" % k])
	cars.append([_agent(tr, _m, _lane(data, 12, 13, 0), 0.0, LANE_V), "inner"])
	# (from GTA y 700 south: it meets the vehicle ~18 s in, past the kerb cars, and has road left to the run's end)
	cars.append([_agent(tr, _m, _lane(data, 35, 34, 0), 0.0, LANE_V), "oncoming"])
	var ev := _ev(tr, siren)
	var north := Vector3(0, 0, -1)
	var ev_y := 120.0
	_ev_place(ev, tr, Vector3(EV_X, 0, -ev_y), north, EV_V)
	if player:
		tr.player_node = ev
	var res := {"cars": {}, "ev_gap": INF, "ev_gap_who": "", "pair_gap": INF, "ped_gap": INF, "park_gap": INF,
		"yields": 0, "modes": 0, "phys": 0, "kerb": kerb, "edge_max": 0.0}
	for c in cars:
		var ag: TrafficPopulation.Agent = c[0]
		res["cars"][c[1]] = {"lat_max": 0.0, "lat_min": 0.0, "v_min_near": INF, "v_min": INF, "lat_at_pass": NAN,
			"passed_t": -1.0, "v_end": 0.0, "lat_end": 0.0, "phys": false, "hw": (ag.car.hull_max.x - ag.car.hull_min.x) * 0.5,
			"t_back": -1.0, "v_min_after": INF, "v_at_pass": NAN, "heard_ahead": NAN}
	var t := 0.0
	var sim_s := 44.0
	var trace := OS.get_environment("QC_SIREN_TRACE") == "1"
	var trace_t := 0.0
	while t < sim_s:
		ev_y += EV_V * DT
		_ev_place(ev, tr, Vector3(EV_X, 0, -ev_y), north, EV_V)
		var td := Time.get_ticks_usec()
		tr.drive_step(DT, ev.global_position)
		res["drive_us"] = int(res.get("drive_us", 0)) + Time.get_ticks_usec() - td
		res["ticks"] = int(res.get("ticks", 0)) + 1
		await physics_frame
		t += DT
		var evc := _corners(ev)
		var cc: Array = []
		for c in cars:
			var ag: TrafficPopulation.Agent = c[0]
			var st: Dictionary = res["cars"][c[1]]
			var p := ag.car.global_position
			var lat := _lat(ag, p)
			var cy := -p.z
			var ahead := cy - ev_y   ## the car's lead on the vehicle (GTA y)
			if c[1] == "oncoming":
				ahead = cy - ev_y   # (it comes south: still ahead of the vehicle while > 0)
			st["lat_max"] = maxf(st["lat_max"], lat)
			st["lat_min"] = minf(st["lat_min"], lat)
			st["v_min"] = minf(st["v_min"], ag.v)
			if ag.physics:
				st["phys"] = true
			if ahead > 0.0 and ahead < 30.0:
				st["v_min_near"] = minf(st["v_min_near"], ag.v)
			if ag.sy_mode != 0 and is_nan(float(st["heard_ahead"])):
				st["heard_ahead"] = ahead
			if ahead <= 0.0 and float(st["passed_t"]) < 0.0:
				st["passed_t"] = t
				st["lat_at_pass"] = lat
				st["v_at_pass"] = ag.v
			if trace and t >= trace_t:
				print("    t %5.1f %-8s y %6.1f ahead %+6.1f v %4.1f lat %+.2f %s reason %-9s sy %d off %.2f want %.2f cap %.1f heard %s lane %d%s" % [
					t, c[1], cy, ahead, ag.v, lat, "phys" if ag.physics else "rail", ag.reason, ag.sy_mode, ag.sy_off, ag.sy_want,
					minf(ag.sy_cap, 99.0), ag.sy_heard, int(ag.segs[0]["lane"]), " conn" if bool(ag.segs[0]["connector"]) else ""])
			if float(st["passed_t"]) >= 0.0 and t > float(st["passed_t"]) + 3.0:
				st["v_min_after"] = minf(st["v_min_after"], ag.v)
				if float(st["t_back"]) < 0.0 and ag.v > 0.8 * LANE_V and absf(lat) < 0.15:
					st["t_back"] = t - float(st["passed_t"])
			st["v_end"] = ag.v
			st["lat_end"] = lat
			if ag.sy_mode != 0:
				res["modes"] += 1
			var edge := 2.7 - float(st["hw"])
			if c[1].begins_with("kerb"):
				res["edge_max"] = maxf(res["edge_max"], lat - edge)
			var corners := _corners(ag.car)
			cc.append(corners)
			var g := _gap(evc, corners)
			if g < res["ev_gap"]:
				res["ev_gap"] = g
				res["ev_gap_who"] = "%s at t %.1f (lat %.2f, v %.1f)" % [c[1], t, lat, ag.v]
			for o in obst:
				res["ped_gap"] = minf(res["ped_gap"], _pt_poly(Vector2(o.global_position.x, o.global_position.z), corners) if not Geometry2D.is_point_in_polygon(Vector2(o.global_position.x, o.global_position.z), corners) else 0.0)
			for pk in parked:
				res["park_gap"] = minf(res["park_gap"], _gap(_corners(pk), corners))
		if trace and t >= trace_t:
			trace_t += 0.5
		for i in cc.size():
			for j in range(i + 1, cc.size()):
				res["pair_gap"] = minf(res["pair_gap"], _gap(cc[i], cc[j]))
	res["yields"] = tr.siren_yields
	res["siren_us"] = tr.siren_us
	if OS.get_environment("QC_SIREN_TRACE") == "1":
		print("    trace: ", res)
	for c in cars:
		c[0].car.queue_free()
	for o in obst:
		o.queue_free()
	ev.queue_free()
	stand.queue_free()
	tr.queue_free()
	await physics_frame
	return res

func _row(name: String, st: Dictionary) -> String:
	return "%-8s heard %.1f m ahead, lat %+.2f..%+.2f, at the pass lat %+.2f v %.1f, v min %.1f (near %.1f, after %.1f), back on its lane at speed %.1f s after, end v %.1f lat %+.2f%s" % [
		name, st["heard_ahead"], st["lat_min"], st["lat_max"], st["lat_at_pass"], st["v_at_pass"], st["v_min"], st["v_min_near"],
		st["v_min_after"], st["t_back"], st["v_end"], st["lat_end"], " (physics)" if st["phys"] else ""]

func _judge_on(r: Dictionary, what: String) -> void:
	print("  %s: yields %d, the vehicle's least gap to a car %.2f m (%s), cars' least gap %.2f m, drive step %.1f us a tick (of it the siren plans %.1f)" % [what, r["yields"], r["ev_gap"], r["ev_gap_who"], r["pair_gap"],
		float(r["drive_us"]) / maxf(float(r["ticks"]), 1.0), float(r["siren_us"]) / maxf(float(r["ticks"]), 1.0)])
	for k in r["cars"]:
		print("    ", _row(k, r["cars"][k]))
	for k in 4:
		var st: Dictionary = r["cars"]["kerb%d" % k]
		check(float(st["lat_at_pass"]) > 0.8, "%s: kerb%d moved over to the kerb before it was passed (%+.2f m)" % [what, k, st["lat_at_pass"]])
		check(float(st["v_at_pass"]) < 0.4 * LANE_V, "%s: kerb%d slowed for it (%.1f m/s as it was passed, heard %.1f m ahead)" % [what, k, st["v_at_pass"], st["heard_ahead"]])
		check(float(st["t_back"]) >= 0.0 and float(st["t_back"]) < 14.0, "%s: kerb%d back on its lane at the lane's speed after it passed (%.1f s)" % [what, k, st["t_back"]])
	check(float(r["edge_max"]) < 0.05, "%s: no kerb car past the road's edge (%+.2f m)" % [what, r["edge_max"]])
	var inn: Dictionary = r["cars"]["inner"]
	check(absf(float(inn["lat_max"])) < 0.25 and absf(float(inn["lat_min"])) < 0.25, "%s: the inner lane's car (left of its line) did not move over (%+.2f..%+.2f)" % [what, inn["lat_min"], inn["lat_max"]])
	check(float(inn["v_at_pass"]) < 0.4 * LANE_V, "%s: the inner lane's car slowed for it (%.1f m/s as it was passed)" % [what, inn["v_at_pass"]])
	check(float(inn["t_back"]) >= 0.0, "%s: the inner lane's car went on (%.1f s)" % [what, inn["t_back"]])
	var onc: Dictionary = r["cars"]["oncoming"]
	check(float(onc["v_min_near"]) < TrafficPopulation.SY_ONC_V + 1.5, "%s: the oncoming car slowed (%.1f m/s, heard %.1f m ahead)" % [what, onc["v_min_near"], onc["heard_ahead"]])
	check(float(onc["lat_max"]) > 0.3, "%s: the oncoming car kept right (%+.2f m)" % [what, onc["lat_max"]])
	check(float(onc["t_back"]) >= 0.0, "%s: the oncoming car went on (%.1f s)" % [what, onc["t_back"]])
	check(float(r["ev_gap"]) > 0.4, "%s: it passed clear of every car's body (%.2f m)" % [what, r["ev_gap"]])
	check(float(r["pair_gap"]) > 0.0, "%s: no two traffic cars overlap (%.2f m)" % [what, r["pair_gap"]])

func _judge_off(r: Dictionary, what: String) -> void:
	print("  %s: yields %d, the vehicle's least gap to a car %.2f m (%s), cars' least gap %.2f m, drive step %.1f us a tick" % [what, r["yields"], r["ev_gap"], r["ev_gap_who"], r["pair_gap"],
		float(r["drive_us"]) / maxf(float(r["ticks"]), 1.0)])
	for k in r["cars"]:
		print("    ", _row(k, r["cars"][k]))
	check(int(r["yields"]) == 0 and int(r["modes"]) == 0, "%s: no car gave way (%d, %d car-ticks)" % [what, r["yields"], r["modes"]])
	for k in r["cars"]:
		var st: Dictionary = r["cars"][k]
		var tol := 0.6 if st["phys"] else 0.05
		check(absf(float(st["lat_max"])) < tol and absf(float(st["lat_min"])) < tol, "%s: %s kept its lane (%+.2f..%+.2f)" % [what, k, st["lat_min"], st["lat_max"]])
		check(float(st["v_min"]) > 0.8 * LANE_V, "%s: %s did not slow (%.1f m/s)" % [what, k, st["v_min"]])
	check(float(r["pair_gap"]) > 0.0, "%s: no two traffic cars overlap (%.2f m)" % [what, r["pair_gap"]])

func _judge_kerb(r: Dictionary, what: String) -> void:
	print("  %s: yields %d, least gap to a ped %.2f m, to a parked car %.2f m, the vehicle's to a car %.2f m (%s)" % [what, r["yields"], r["ped_gap"], r["park_gap"], r["ev_gap"], r["ev_gap_who"]])
	for k in r["cars"]:
		print("    ", _row(k, r["cars"][k]))
	check(float(r["ped_gap"]) > 0.5, "%s: no car came within 0.5 m of a ped at the kerb (%.2f m)" % [what, r["ped_gap"]])
	check(float(r["park_gap"]) > 0.2, "%s: no car came within 0.2 m of a parked car (%.2f m)" % [what, r["park_gap"]])
	check(float(r["edge_max"]) < 0.05, "%s: no car past the road's edge (%+.2f m)" % [what, r["edge_max"]])
	check(float(r["pair_gap"]) > 0.0, "%s: no two traffic cars overlap (%.2f m)" % [what, r["pair_gap"]])
	var back := 0
	for k in r["cars"]:
		back += 1 if float(r["cars"][k]["t_back"]) >= 0.0 else 0
	check(back == r["cars"].size(), "%s: every car went on after it passed (%d of %d)" % [what, back, r["cars"].size()])

## -- the cost --------------------------------------------------------------------------------------------------------

## The main thread's part (the step's reads, TrafficPopulation._read_sirens) with 0, 1 and 4 sirens on and 10 parked
## cars, per call (us, desktop proxy); the step's own part is the traffic's thread (the street runs' drive_us).
func _bench() -> void:
	var tr := TrafficPopulation.new()
	root.add_child(tr)
	tr.data = _road()
	var cars: Array[GtaVehicle] = []
	for k in 4:
		var c := _ev(tr, false)
		_ev_place(c, tr, Vector3(EV_X, 0, -100.0 - 20.0 * k), Vector3(0, 0, -1), EV_V)
		cars.append(c)
	for k in 10:
		var pk := GtaVehicle.new()
		tr.add_child(pk)
		pk.spawn(_m)
		pk.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
		pk.freeze = true
		pk.set_physics_process(false)
		pk.global_transform = Transform3D(Basis.IDENTITY, Vector3(12.0, 0.5, -300.0 - 10.0 * k))
		var pa := TrafficPopulation.Agent.new()
		pa.car = pk
		pa.parked = true
		tr.parked_cars.append(pa)
	await physics_frame
	var rows: Array[String] = []
	var n_on := 0
	for want in [0, 1, 4]:
		while n_on < want:
			PlayerSiren.set_on(cars[n_on], _ev_m, true)
			if not PlayerSiren.is_on(cars[n_on]):
				var sl := SirenLights.new()
				sl.name = "Sirens"
				cars[n_on].add_child(sl)
				sl.wailing = true
			n_on += 1
		var n := 4000
		var t0 := Time.get_ticks_usec()
		for i in n:
			tr._read_sirens()
		var us := float(Time.get_ticks_usec() - t0) / n
		rows.append("%d on: %.2f us (%d read)" % [want, us, tr._em_pos.size()])
	print("  the main thread's siren read per frame, %d SirenLights in the tree: %s" % [SirenLights.live.size(), ", ".join(rows)])
	check(tr._em_pos.size() == 4, "bench: the 4 sirens on are read (%d)" % tr._em_pos.size())
	for c in cars:
		c.queue_free()
	tr.queue_free()
	await physics_frame

## -- the junction ----------------------------------------------------------------------------------------------------

## A crossroads at GTA (0, 400): the north road (two lanes each way, nodes every 20 m) and an east-west street (one lane
## each way, nodes every 20 m from 12 m either side) crossing at one junction node with a 24 m box. The cross street's
## car stands at its stop sign at the box's east edge, westbound, its wait just begun; the emergency vehicle (the AI's,
## the player far) comes north from 50 m short of the junction at EV_V, so the car's wait ends as it comes. Returns
## when the car's front crossed the box's edge and the vehicle's place then.
func _junction(siren: bool) -> Dictionary:
	var nodes: Array = []
	var links: Array = []
	var ns := 41
	for i in ns:
		nodes.append([0.0, i * NODE_M])   # the north road: node 20 is the junction at y 400
	for i in ns - 1:
		links.append([i, i + 1, 2, 2, 0.0, 0])
		links.append([i + 1, i, 2, 2, 0.0, 0])
	var c := 20
	var west: Array = []
	var east: Array = []
	for k in 6:
		nodes.append([-12.0 - NODE_M * k, 400.0])
		west.append(nodes.size() - 1)
	for k in 6:
		nodes.append([12.0 + NODE_M * k, 400.0])
		east.append(nodes.size() - 1)
	var chain: Array = []
	for k in range(5, -1, -1):
		chain.append(west[k])
	chain.append(c)
	for k in 6:
		chain.append(east[k])
	for i in chain.size() - 1:
		links.append([chain[i], chain[i + 1], 1, 1, 0.0, 0])
		links.append([chain[i + 1], chain[i], 1, 1, 0.0, 0])
	var data := _data(nodes, links, {c: 1}, {east[0]: 16, west[0]: 16})
	var cp := data.node_pos[c]
	data.junc_box[c] = Rect2(cp.x - 12.0, cp.z - 12.0, 24.0, 24.0)
	var tr := TrafficPopulation.new()
	root.add_child(tr)
	tr.data = data
	var stand := Node3D.new()
	root.add_child(stand)
	stand.global_position = Vector3(0, 0, 5000)
	tr.player_node = stand
	tr.peds = FakePeds.new()
	# the cross street's car: westbound, standing with its front at the stop line (the box's east edge)
	var l0 := _lane(data, east[1], east[0], 0)
	var car := _agent(tr, _m, l0, 0.0, 0.0)
	car.s = data.lane_length(l0) - car.front - TrafficPopulation.STOP_GAP - 0.1
	tr._place(car, 0.0)
	var ev := _ev(tr, siren)
	var north := Vector3(0, 0, -1)
	var ev_y := 350.0
	_ev_place(ev, tr, Vector3(EV_X, 0, -ev_y), north, EV_V)
	var res := {"in_t": -1.0, "ev_y_in": NAN, "held": false, "v_min": INF, "gap": INF, "line_x": cp.x + 12.0}
	var t := 0.0
	while t < 20.0:
		ev_y += EV_V * DT
		_ev_place(ev, tr, Vector3(EV_X, 0, -ev_y), north, EV_V)
		tr.drive_step(DT, ev.global_position)
		await physics_frame
		t += DT
		var p := car.car.global_position
		var front := p.x - car.front   # (westbound: -x)
		res["v_min"] = minf(res["v_min"], car.v)
		if car.reason == "siren":
			res["held"] = true
		res["gap"] = minf(res["gap"], _gap(_corners(ev), _corners(car.car)))
		if float(res["in_t"]) < 0.0 and front < cp.x + 12.0 - 0.3:
			res["in_t"] = t
			res["ev_y_in"] = ev_y
	res["holds"] = tr.siren_j_holds
	car.car.queue_free()
	ev.queue_free()
	stand.queue_free()
	tr.queue_free()
	await physics_frame
	return res

func _judge_junction(on: Dictionary, off: Dictionary) -> void:
	print("  junction, siren: the cross street's car went in at %.1f s with the vehicle at y %.1f (held %s, %d hold-plans, least gap %.2f m)" % [
		on["in_t"], on["ev_y_in"], on["held"], on["holds"], on["gap"]])
	print("  junction, no siren: in at %.1f s with the vehicle at y %.1f (least gap %.2f m)" % [off["in_t"], off["ev_y_in"], off["gap"]])
	# (the car's lane crosses the north road at y 402.7; the vehicle's back is past it with its centre past ~405)
	check(bool(on["held"]) and int(on["holds"]) > 0, "junction: the cross street's car held at its line for the siren (%d hold-plans)" % on["holds"])
	check(float(on["in_t"]) > 0.0 and float(on["ev_y_in"]) > 408.0, "junction: it went in once the vehicle had gone through (y %.1f) and did not wait on" % on["ev_y_in"])
	check(float(on["gap"]) > 1.0, "junction: it kept clear of the vehicle (%.2f m)" % on["gap"])
	check(float(off["in_t"]) > 0.0 and float(off["ev_y_in"]) < 408.0, "junction, no siren (as before): it went in without waiting for the vehicle (y %.1f)" % off["ev_y_in"])
