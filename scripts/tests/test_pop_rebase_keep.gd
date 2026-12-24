extends SceneTree
## Stability round 14: a tile rebase keeps the cars and peds out (TP._remap_agent / _remap_parked,
## PP._remap_walk). Synthetic tiles: the old data holds one road, the new data the same road behind other
## nodes (every index shifted) and not its last link.
##   Godot --headless --path . --script res://scripts/tests/test_pop_rebase_keep.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1

func _tile(extra: int, with_last: bool) -> Dictionary:
	var keys: Array = []
	var nodes: Array = []
	for i in extra:
		keys.append([9, i])
		nodes.append([500.0 + i * 30.0, 500.0, 0.0, 1, 0, 32, 5])
	for i in 4:
		keys.append([1, i])
		nodes.append([0.0, i * 40.0, 0.0, 1, 0, 32, 5])
	var links: Array = [[extra + 0, extra + 1, 1, 0, 0.0, 0], [extra + 1, extra + 2, 1, 0, 0.0, 0]]
	if with_last:
		links.append([extra + 2, extra + 3, 1, 0, 0.0, 0])
	var walk_nodes: Array = []
	for i in extra:
		walk_nodes.append([600.0 + i, 600.0, 0.0, 1.0, 3, 1])
	walk_nodes.append([10.0, 20.0, 0.25, 1.0, 3, 1])
	walk_nodes.append([10.0, 24.0, 0.25, 1.0, 3, 1])
	return {"zones": [], "schedule": "", "roads": {"node_keys": keys, "nodes": nodes, "links": links}, "lights": [],
		"walk": {"nodes": walk_nodes, "edges": [[extra, extra + 1]], "crossings": []},
		"parked": [[20.0, 30.0, 0.0, 0.0, 1, 0, 0]], "scenarios": []}

var TP: GDScript
var PP: GDScript

func _initialize() -> void:
	# (loaded here, not referenced by class name: their dependencies use the Game autoload)
	TP = load("res://scripts/population/traffic_population.gd")
	PP = load("res://scripts/population/ped_population.gd")
	var old := PopData.new()
	old._merge_tile(_tile(0, true))
	var nd := PopData.new()
	nd._merge_tile(_tile(5, false))
	check(old.lane_from.size() == 3 and nd.lane_from.size() == 2, "lanes: old 3, new 2 (%d, %d)" % [old.lane_from.size(), nd.lane_from.size()])
	var rev := {}
	for k in old._node_key:
		rev[int(old._node_key[k])] = k
	var ag = TP.Agent.new()
	ag.segs = [{"a": old.lane_a[0], "b": old.lane_b[0], "lane": 0, "end_node": old.lane_to[0], "connector": false, "turn": 0.0},
		{"a": old.lane_b[0], "b": old.lane_a[1], "lane": 1, "end_node": -1, "connector": true, "turn": 0.0},
		{"a": old.lane_a[1], "b": old.lane_b[1], "lane": 1, "end_node": old.lane_to[1], "connector": false, "turn": 0.0},
		{"a": old.lane_b[1], "b": old.lane_a[2], "lane": 2, "end_node": -1, "connector": true, "turn": 0.0},
		{"a": old.lane_a[2], "b": old.lane_b[2], "lane": 2, "end_node": old.lane_to[2], "connector": false, "turn": 0.0}]
	ag.last_lane = 0
	check(TP._remap_agent(ag, old, nd, rev), "the car on the road stays")
	check(ag.segs.size() == 3, "its path up to the lane the new data lacks (%d segments)" % ag.segs.size())
	var l0 := int(ag.segs[0]["lane"])
	check(nd.lane_a[l0].distance_to(old.lane_a[0]) < 0.01 and nd.lane_b[l0].distance_to(old.lane_b[0]) < 0.01, "its lane is the same road in the new data")
	check(int(ag.segs[0]["end_node"]) == nd.lane_to[l0] and not bool(ag.segs[-1]["connector"]), "end nodes mapped, the path ends on a lane")
	var gone = TP.Agent.new()
	gone.segs = [{"a": old.lane_a[2], "b": old.lane_b[2], "lane": 2, "end_node": old.lane_to[2], "connector": false, "turn": 0.0}]
	check(not TP._remap_agent(gone, old, nd, rev), "a car on a lane the new data lacks goes back to the pool")
	var pk = TP.Agent.new()
	pk.cg = 0
	check(TP._remap_parked(pk, old, nd) == 0, "a parked car keeps its generator")
	var w: int = PP._remap_walk(1, old, nd)
	check(w == 6 and nd.walk_pos[w].distance_to(old.walk_pos[1]) < 0.01, "a walker's node maps by position (%d)" % w)
	print("PASS" if fails == 0 else "%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
