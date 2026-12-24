extends SceneTree
## Traffic weave round (10-27; headset video 20261026-195544 at 6:42 / 8:46 / 11:32: traffic cars weaving at speed).
## The path TrafficPopulation._extend builds over synthetic YND roads (no game files), driven on rails at the road's
## speed (TrafficPopulation._place every 1/72 s on a bare body), each case with the round's joins and with
## QC_OLD_WEAVE's (OLD_WEAVE true: before):
##  1. a lane that ends (Route 1 at (495, 6560): two lanes one way and one back, then one each way): a car in the
##     outer lane merges over ~60 m (heading at most 10 deg off the road; before: a 2.7 m step over the 6 m link);
##  2. a wider road going on as one-lane links along its centre line ((-633, -8): 5 m over a 6 m link before);
##  3. a straight highway whose nodes are on the YND's quarter-metre grid (headings alternating ~1.2 deg node to node,
##     the Great Ocean Highway at (-728, 5519)): the rails yaw rate stays under 8 deg/s (before: 10 deg/s pulses, one
##     way then the other);
##  1b. the lane end at a junction: the junction (its give-way) stays on the path, on the merge curve at the node;
##  4. every case: no piece of the path points back against the one before it, and every piece's cached length is its
##     own (before: a lane cut at its start kept its uncut length).
## Run: Godot --headless --path . --script res://scripts/tests/test_traffic_weave_paths.gd

const DT := 1.0 / 72.0
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## nodes: [x, y] GTA (z 0, speed class 3); links: [a, b, fwd, back, off, flags]
func _data(nodes: Array, links: Array, junction: Array = []) -> PopData:
	var d := PopData.new()
	var ns: Array = []
	for i in nodes.size():
		ns.append([nodes[i][0], nodes[i][1], 0.0, 3, 0, 32 | (1 if i in junction else 0), 8, 0])
	var ls: Array = []
	for l in links:
		ls.append([l[0], l[1], l[2], l[3], l[4], l[5], 10])
	d._load_roads({"nodes": ns, "links": ls})
	return d

func _lane(d: PopData, a: int, b: int, k: int) -> int:
	for i in d.lane_from.size():
		if d.lane_from[i] == a and d.lane_to[i] == b and d.lane_index[i] == k:
			return i
	return -1

## Drives a car on rails from `lane` (2 m in) for `metres`: the largest heading off the road's direction (deg, the
## road along +y GTA), the largest |yaw rate| (deg/s), reversed pieces and stale lengths seen in the path.
func _drive(tr: TrafficPopulation, car: GtaVehicle, lane: int, metres: float) -> Dictionary:
	var d := tr.data
	var ag := TrafficPopulation.Agent.new()
	ag.car = car
	ag.dist = 1000.0
	var d0 := d.lane_b[lane] - d.lane_a[lane]
	ag.yaw = atan2(-d0.x, -d0.z)
	ag.segs = [tr._lane_seg(lane)]
	ag.s = 2.0
	ag.v = d.lane_speed(lane)
	ag.vt = ag.v
	tr.agents = [ag]
	tr._place(ag, 0.0)
	var r := {"off": 0.0, "rate": 0.0, "reversed": 0, "stale": 0}
	var prev_yaw := ag.yaw
	var went := 0.0
	var t := 0.0
	while went < metres and t < 30.0:
		tr._extend(ag)
		_check(tr, ag, r)
		if ag.dead_end and ag.segs.size() == 1:
			break
		ag.s += ag.v * DT
		went += ag.v * DT
		while ag.segs.size() > 1 and ag.s > tr._seg_len(ag.segs[0]):
			ag.s -= tr._seg_len(ag.segs[0])
			ag.segs.pop_front()
		ag.s = minf(ag.s, tr._seg_len(ag.segs[0]))
		tr._place(ag, DT)
		t += DT
		var rate := rad_to_deg(absf(angle_difference(prev_yaw, ag.yaw))) / DT
		prev_yaw = ag.yaw
		if t > 0.5:
			r["rate"] = maxf(r["rate"], rate)
		if OS.get_environment("QC_WEAVE_TRACE") == "1" and rate > 8.0:
			var sg0: Dictionary = ag.segs[0]
			print("    trace y %.1f x %.2f rate %.1f piece %s%d (%.2f,%.2f)->(%.2f,%.2f) s %.2f" % [-car.global_position.z, car.global_position.x, rate,
				"c" if sg0["connector"] else "", sg0["lane"], sg0["a"].x, -sg0["a"].z, sg0["b"].x, -sg0["b"].z, ag.s])
		var f := -car.global_basis.z
		r["off"] = maxf(r["off"], rad_to_deg(absf(atan2(f.x, -f.z))))   # (off GTA +y, the road's direction)
	return r

func _check(tr: TrafficPopulation, ag: TrafficPopulation.Agent, r: Dictionary) -> void:
	var prev := Vector3.ZERO
	for sg in ag.segs:
		var a: Vector3 = sg["a"]
		var b: Vector3 = sg["b"]
		if sg.has("len") and absf(float(sg["len"]) - a.distance_to(b)) > 0.01:
			r["stale"] += 1
		var dv := b - a
		dv.y = 0.0
		if dv.length() < 0.02:
			continue
		dv = dv.normalized()
		if prev != Vector3.ZERO and prev.dot(dv) < 0.0:
			r["reversed"] += 1
		prev = dv

func _run() -> void:
	# (the class's static switches, set here: under --script its static initialisers may not have run)
	TrafficPopulation.ROAD_JOINS = true
	TrafficPopulation.OLD_MOTION = false
	TrafficPopulation.OLD_STOPS = false
	TrafficPopulation.LAG_YAW = false
	var tr := TrafficPopulation.new()
	root.add_child(tr)
	var car := GtaVehicle.new()
	tr.add_child(car)
	car.freeze = true
	for old in [false, true]:
		TrafficPopulation.OLD_WEAVE = old
		var tag := "before" if old else "weave"
		# 1. a lane ends: 0..8 two lanes north and one south (lane offset 0: lanes at +2.7 / +8.1 m), then one each way
		var nodes: Array = []
		for i in 25:
			nodes.append([0.0, i * 12.0])
		nodes[9] = [0.0, 9 * 12.0 - 6.0]   # (a short 6 m link where the lane ends: Route 1's 614 -> 615 is 5.8 m)
		var links: Array = []
		for i in 24:
			links.append([i, i + 1, 2 if i < 8 else 1, 1, 0.0, 0])
		tr.data = _data(nodes, links)
		tr.rng.seed = 5
		var r1 := _drive(tr, car, _lane(tr.data, 2, 3, 1), 200.0)
		print("     [%s] lane ends: heading off the road up to %.1f deg, yaw rate up to %.1f deg/s, reversed %d, stale %d" % [
			tag, r1["off"], r1["rate"], r1["reversed"], r1["stale"]])
		if not old:
			check(float(r1["off"]) < 10.0, "lane ends: the outer lane merges at most 10 deg off the road (%.1f)" % r1["off"])
			check(float(r1["rate"]) < 15.0, "lane ends: yaw rate under 15 deg/s at 25 m/s (%.1f)" % r1["rate"])
		else:
			check(float(r1["off"]) > 15.0 and float(r1["rate"]) > 50.0, "lane ends before: a swerve over 15 deg (%.1f), %.0f deg/s" % [
				r1["off"], r1["rate"]])
		# 1b. the same lane end at a junction node (no light): the merge starts back along the path and the junction's
		# give-way stays known (the merge curve's piece ending nearest the node carries it)
		if not old:
			tr.data = _data(nodes, links, [8])   # (node 8: where the two lanes become one)
			var ag := TrafficPopulation.Agent.new()
			ag.segs = [tr._lane_seg(_lane(tr.data, 2, 3, 1))]
			ag.s = 1.0
			for i in 30:   # (on 30 m: the merge node comes within the planned 60 m)
				tr._extend(ag)
				ag.s += 1.0
				while ag.segs.size() > 1 and ag.s > tr._seg_len(ag.segs[0]):
					ag.s -= tr._seg_len(ag.segs[0])
					ag.segs.pop_front()
			tr._extend(ag)
			var along := -ag.s
			var at_j := -1.0
			for sg in ag.segs:
				along += tr._seg_len(sg)
				if int(sg["end_node"]) == 8 and at_j < 0.0:
					at_j = along
			var node_d := (tr.data.node_pos[8] - tr.data.node_pos[2]).length() - 31.0
			check(absf(at_j - node_d) < 2.0, "lane ends at a junction: the junction (its give-way) still on the path, %.1f m on (the node: %.1f)" % [
				at_j, node_d])
		# 2. a two-lane-one-way-plus-one-back road (lane +2.7) going on as one-lane one-way links on its centre line
		links = []
		for i in 24:
			links.append([i, i + 1, 2 if i < 8 else 1, 1 if i < 8 else 0, 0.0, 0])
		tr.data = _data(nodes, links)
		var r2 := _drive(tr, car, _lane(tr.data, 2, 3, 0), 200.0)
		print("     [%s] one-lane links on the centre line: heading off the road up to %.1f deg, yaw rate up to %.1f deg/s, reversed %d, stale %d" % [
			tag, r2["off"], r2["rate"], r2["reversed"], r2["stale"]])
		if not old:
			check(float(r2["off"]) < 10.0, "one-lane links: the 2.7 m step at most 10 deg off the road (%.1f)" % r2["off"])
		else:
			check(float(r2["off"]) > 15.0, "one-lane links before: a swerve over 15 deg (%.1f)" % r2["off"])
		# 3. a straight highway on the quarter-metre node grid (a slight tilt: the rounding alternates node to node)
		nodes = []
		for i in 40:
			nodes.append([snappedf(i * 12.0 * 0.0104, 0.25), i * 12.0])
		links = []
		for i in 39:
			links.append([i, i + 1, 1, 1, 0.0, 0])
		tr.data = _data(nodes, links)
		var r3 := _drive(tr, car, _lane(tr.data, 1, 2, 0), 400.0)
		print("     [%s] quarter-metre node grid: yaw rate up to %.1f deg/s, reversed %d, stale %d" % [tag, r3["rate"], r3["reversed"], r3["stale"]])
		if not old:
			check(float(r3["rate"]) < 8.0, "node grid: rails yaw rate under 8 deg/s at 25 m/s (%.1f)" % r3["rate"])
			for r in [r1, r2, r3]:
				check(int(r["reversed"]) == 0 and int(r["stale"]) == 0, "path: no piece turned back (%d), no stale length (%d)" % [r["reversed"], r["stale"]])
		else:
			check(float(r3["rate"]) > 9.0, "node grid before: yaw pulses over 9 deg/s (%.1f)" % r3["rate"])
	TrafficPopulation.OLD_WEAVE = false
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
