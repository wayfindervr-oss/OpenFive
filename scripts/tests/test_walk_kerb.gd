extends SceneTree
## Stability round 14: kerb walk nodes beside a highway or inside a lane are not walked (PopData.walk_blocked).
## Synthetic: a two-lane highway link and a two-lane town link (GTA coordinates), kerb, footpath and density
## nodes around them.
##   Godot --headless --path . --script res://scripts/tests/test_walk_kerb.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1

func _initialize() -> void:
	var d := PopData.new()
	# nodes: [x, y, z, speed, special, flags, density]; flags bit 5 vehicle node, bit 2 highway
	var roads := {"nodes": [
		[0.0, 0.0, 10.0, 3, 0, 32 | 4, 0], [0.0, 100.0, 10.0, 3, 0, 32 | 4, 0],      # highway, along +y at x 0
		[200.0, 0.0, 10.0, 1, 0, 32, 0], [200.0, 100.0, 10.0, 1, 0, 32, 0]],          # town road at x 200
		"links": [[0, 1, 2, 0, 0.0, 0], [2, 3, 1, 1, 0.0, 0]]}
	d._load_roads(roads)
	# walk nodes: [x, y, z, ext, density, foot]
	var walk := {"nodes": [
		[8.0, 50.0, 10.0, 1.0, 0, 2],     # 0 kerb strip 5 m from the highway lanes (x +-2.7): out
		[8.0, 52.0, 10.0, 1.0, 0, 2],     # 1 its neighbour: out
		[8.0, 50.0, 10.0, 1.0, 0, 1],     # 2 a footpath there: kept (the navmesh's own pavement)
		[30.0, 50.0, 10.0, 1.0, 0, 2],    # 3 kerb far from the highway: kept
		[202.5, 50.0, 10.0, 1.0, 0, 2],   # 4 kerb inside a town lane: out
		[207.0, 50.0, 10.0, 1.0, 0, 2],   # 5 kerb beside the town road: kept
		[207.0, 52.0, 10.0, 1.0, 0, 2],   # 6 its neighbour: kept
		[8.0, 54.0, 10.0, 1.0, 3, 0],     # 7 a density polygon beside the highway: kept (the game's ped density)
		[8.0, 50.0, 40.0, 1.0, 0, 2]],    # 8 kerb on a bridge 30 m over the highway: kept
		"edges": [[0, 1], [1, 3], [5, 6], [4, 5], [2, 7]], "crossings": []}
	d._load_walk(walk)
	var out := func(i: int) -> bool: return d.walk_weight[i] == 0.0 and (d.walk_adj[i] as Array).is_empty()
	check(out.call(0) and out.call(1), "the kerb strip beside the highway is not walked")
	check(not out.call(2), "a footpath beside the highway stays")
	check(not out.call(3) and (d.walk_adj[3] as Array).is_empty(), "the far kerb node stays (its edge to the strip is gone)")
	check(out.call(4), "a kerb node inside a town lane is not walked")
	check(not out.call(5) and not out.call(6) and (d.walk_adj[5] as Array).has(6), "the town road's kerb stays walked")
	check(not out.call(7), "a density polygon stays")
	check(not out.call(8), "a kerb node 30 m above the highway stays")
	check(d.walk_blocked_count == 3, "three nodes out (%d)" % d.walk_blocked_count)
	print("PASS" if fails == 0 else "%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
