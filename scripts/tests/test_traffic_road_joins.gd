extends SceneTree
## Traffic driving round (10-26: "AI traffic turns sharply for no reason" at the same spots for every car): the
## path TrafficPopulation._extend builds over synthetic YND roads (no game files).
##  * a two-lane one-way link splitting into two one-lane links (the downtown fork at 203, -1088): the one-lane links'
##    nodes lie on their lanes, so each lane goes on from the wide link's lane with no sideways step;
##  * two two-lane links whose lane offsets differ (0.357 / 0.286 lane widths): the lanes meet halfway;
##  * a bend between links: an arc of KINK_R, not a short curve;
##  * straight through a junction: the lane on is the nearest one (not a random lane of the road).
## Each against QC_TRAFFIC_ROAD_JOINS=0 (ROAD_JOINS false): the steps as before.
## Run: Godot --headless --path . --script res://scripts/tests/test_traffic_road_joins.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

## nodes: [x, y] GTA (z 30); links: [a, b, fwd, back, off, flags]; junction: node indices flagged junction
func _data(nodes: Array, links: Array, junction: Array = []) -> PopData:
	var d := PopData.new()
	var ns: Array = []
	for i in nodes.size():
		ns.append([nodes[i][0], nodes[i][1], 30.0, 1, 0, 32 | (1 if i in junction else 0), 8, 0])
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

## The path of an agent starting on `lane` (s = 1 m), extended: its points, and the largest heading change between
## consecutive pieces (deg) and sideways step (m) where a piece does not start where the last one ended.
func _path(tr: TrafficPopulation, lane: int) -> Dictionary:
	var ag := TrafficPopulation.Agent.new()
	ag.segs = [tr._lane_seg(lane)]
	ag.s = 1.0
	tr._extend(ag)
	var worst_turn := 0.0
	var worst_gap := 0.0
	var worst_rate := 0.0   ## heading change per metre over pieces of at least 0.5 m (deg / m)
	var lanes: Array = []
	var prev_d := Vector3.ZERO
	var prev_b := Vector3.INF
	for sg in ag.segs:
		var a: Vector3 = sg["a"]
		var b: Vector3 = sg["b"]
		lanes.append(int(sg["lane"]))
		if prev_b != Vector3.INF:
			worst_gap = maxf(worst_gap, Vector2(a.x - prev_b.x, a.z - prev_b.z).length())
		var dv := b - a
		dv.y = 0.0
		var L := dv.length()
		if L > 0.05:
			var dn := dv / L
			if prev_d != Vector3.ZERO:
				var t := rad_to_deg(acos(clampf(prev_d.dot(dn), -1.0, 1.0)))
				worst_turn = maxf(worst_turn, t)
				worst_rate = maxf(worst_rate, t / maxf(L, 0.5))
			prev_d = dn
		prev_b = b
	return {"turn": worst_turn, "gap": worst_gap, "rate": worst_rate, "segs": ag.segs, "lanes": lanes}

func _init() -> void:
	var on := TrafficPopulation.ROAD_JOINS
	for joins in [true, false]:
		TrafficPopulation.ROAD_JOINS = joins
		var tag := "joins" if joins else "before"
		# 1. the fork: A -> B two lanes one way, B -> C and B -> D one lane each (junction links), on to E / F
		var d := _data([[203.25, -1076.5], [203.25, -1088.25], [205.25, -1100.25], [200.5, -1100.25], [205.25, -1124.0],
			[200.5, -1124.0]], [[0, 1, 2, 0, 0.0, 0], [1, 2, 1, 0, 0.0, 2], [1, 3, 1, 0, 0.0, 2], [2, 4, 1, 0, 0.0, 0],
			[3, 5, 1, 0, 0.0, 0]])
		var tr := TrafficPopulation.new()
		tr.data = d
		tr.rng.seed = 3
		for k in 2:
			var p := _path(tr, _lane(d, 0, 1, k))
			var to: int = d.lane_to[int(p["lanes"][-1])]
			if joins and float(p["turn"]) >= 12.0:
				for sg in p["segs"]:
					print("     %s %s -> %s turn %.2f" % ["C" if sg["connector"] else "L", sg["a"], sg["b"], sg["turn"]])
			if joins:
				check(to == (4 if k == 0 else 5), "fork, lane %d: on to the fork's %s side (node %d)" % [k, "east" if k == 0 else "west", to])
				check(float(p["turn"]) < 12.0, "fork, lane %d: heading changes at most %.1f deg (< 12) on to node %d" % [k, p["turn"], to])
				check(float(p["gap"]) < 0.05, "fork, lane %d: no sideways step (%.2f m)" % [k, p["gap"]])
			else:
				check(float(p["turn"]) > 10.0, "fork, lane %d before: the step's kink %.1f deg (> 10: the zig-zag)" % [k, p["turn"]])
		# 2. lane offsets 0.357 -> 0.286 lane widths on a straight two-way road (two lanes each way)
		d = _data([[0.0, 0.0], [0.0, -20.0], [0.0, -40.0], [0.0, -60.0]], [[0, 1, 2, 2, 0.357, 0], [1, 2, 2, 2, 0.286, 0],
			[2, 3, 2, 2, 0.357, 0]])
		tr.data = d
		var p2 := _path(tr, _lane(d, 0, 1, 0))
		if joins:
			check(float(p2["gap"]) < 0.05 and float(p2["turn"]) < 2.0, "offset change: lanes meet halfway (step %.2f m, kink %.2f deg)" % [
				p2["gap"], p2["turn"]])
		else:
			check(float(p2["rate"]) > 2.0, "offset change before: a short S-step (%.1f deg / m)" % p2["rate"])
		# 3. a 12 deg bend between two long links
		var bx := 40.0 * sin(deg_to_rad(12.0))
		var by := 40.0 * cos(deg_to_rad(12.0))
		d = _data([[0.0, 0.0], [0.0, -40.0], [bx, -40.0 - by]], [[0, 1, 1, 0, 0.0, 0], [1, 2, 1, 0, 0.0, 0]])
		tr.data = d
		var p3 := _path(tr, _lane(d, 0, 1, 0))
		var curve := 0.0
		for sg in p3["segs"]:
			if bool(sg["connector"]):
				curve += (sg["b"] as Vector3).distance_to(sg["a"])
		if joins:
			check(curve > 6.0 and float(p3["rate"]) < 3.0, "a 12 deg bend: an arc of %.1f m (> 6), at most %.1f deg / m" % [curve, p3["rate"]])
		else:
			check(curve < 3.0, "a 12 deg bend before: a %.1f m curve" % curve)
		# 4. straight through a junction J: the lane on keeps the side (A -> J two lanes one way, J -> K two lanes)
		d = _data([[0.0, 0.0], [0.0, -30.0], [0.0, -60.0], [30.0, -30.0]], [[0, 1, 2, 0, 0.0, 0], [1, 2, 2, 0, 0.0, 0],
			[1, 3, 1, 0, 0.0, 0]], [1])
		tr.data = d
		var kept := 0
		var straight := 0
		for i in 200:
			for k in 2:
				var ag := TrafficPopulation.Agent.new()
				ag.segs = [tr._lane_seg(_lane(d, 0, 1, k))]
				ag.s = 1.0
				tr._extend(ag)
				for sg in ag.segs:
					var l := int(sg["lane"])
					if not bool(sg["connector"]) and d.lane_from[l] == 1 and d.lane_to[l] == 2:
						straight += 1
						if d.lane_index[l] == k:
							kept += 1
						break
		if joins:
			check(straight > 50 and kept == straight, "through a junction: the lane kept %d of %d" % [kept, straight])
		else:
			check(kept < straight, "through a junction before: the lane kept %d of %d" % [kept, straight])
		tr.free()
	TrafficPopulation.ROAD_JOINS = on
	print("%d failures" % fails)
	quit(1 if fails else 0)
