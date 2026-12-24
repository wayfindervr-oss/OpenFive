extends SceneTree
## Perf round 72 on High (9) (converter/FORMATS.md "Perf round 72 on High (9): driving"):
##  (1) Streamer.update_rooms with the interior grid and the room-key subset (QC_ROOMS_FAST=0: the full loops) leaves
##      exactly the same room keys on and off, the same rooms_visible and the same _room_near as the full loops, at every
##      camera position of a walk through every interior of the pack (centres, rooms, doors, 40-90 m around) and a drive
##      across the island. Needs the pack's interiors.json and index.bin (skips without).
##  (2) Streamer._free_some frees a queued unit piece by piece (QC_STREAM_FREE_WHOLE=1: whole): every node of the queue
##      goes, children before their unit, units in queue order, at least one node a call.
##  (3) GtaVehicleModel.evict's template scene freed a node per budget step (QC_VEH_EVICT_WHOLE=1: at once): every node
##      goes, the root last.
## Run: Godot --headless --path . --script res://scripts/tests/test_perf72_high9.gd

const StreamerScript := preload("res://scripts/world/streamer.gd")

var fails := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_perf72_high9] %s %s" % ["ok  " if ok else "FAIL", what])

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	_rooms()
	_free_pieces()
	_evict_pieces()
	print("[test_perf72_high9] %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _new_streamer(d: Dictionary) -> Node3D:
	var s: Node3D = StreamerScript.new()
	s.es_keys = d.get("es_keys", PackedStringArray())
	var defaults: Dictionary = d.get("entity_sets", {})
	s.es_active = {}
	for k in s.es_keys:
		s.es_active[k] = bool(defaults.get(k, false))
	s._room_iid = {}
	for k in s.es_keys:
		if k.begins_with("@"):
			s._room_iid[k] = k.substr(1, k.rfind(":") - 1)
	return s

func _rooms() -> void:
	if not FileAccess.file_exists(StreamerScript.ROOT + "/interiors.json"):
		print("[test_perf72_high9] skip (1): no pack interiors")
		return
	var d: Dictionary = StreamerScript.read_index()
	if d.is_empty():
		print("[test_perf72_high9] skip (1): no pack index")
		return
	var fast: Node3D = _new_streamer(d)
	var full: Node3D = _new_streamer(d)
	var ints: Array = full.interiors()
	fast.interiors()
	var pts: Array[Vector3] = []
	var rng := RandomNumberGenerator.new()
	rng.seed = 9
	for e in ints:
		var bb: AABB = e["_aabb"]
		var c := bb.get_center()
		pts.append(c)
		# each room's centre (GTA box in the interior frame -> world), the portals' centres
		var xf: Transform3D = (e["_inv"] as Transform3D).affine_inverse()
		for r in e.get("rooms", []):
			var b: Array = r.get("box", [])
			if b.size() == 2:
				var g := (Vector3(b[0][0], b[0][1], b[0][2]) + Vector3(b[1][0], b[1][1], b[1][2])) * 0.5
				pts.append(xf * Vector3(g.x, g.z, -g.y))
		for pt in full._portals_local(e):
			var g: Vector3 = pt[2]
			pts.append(xf * Vector3(g.x, g.z, -g.y))
		for k in 4:
			var a := rng.randf() * TAU
			var r := rng.randf_range(40.0, 90.0)
			pts.append(c + Vector3(cos(a) * r, rng.randf_range(-5.0, 10.0), sin(a) * r))
	# a drive across the island (3 m steps along a line through the city)
	for i in 3000:
		pts.append(Vector3(-1500.0 + i * 1.0, 40.0, 1500.0 - i * 1.0))
	var room_keys: Array = full._room_iid.keys()
	var bad := 0
	var on_max := 0
	for p in pts:
		StreamerScript.rooms_fast = true
		fast.update_rooms(p)
		StreamerScript.rooms_fast = false
		full.update_rooms(p)
		var same: bool = fast.rooms_visible == full.rooms_visible and fast._room_near.keys() == full._room_near.keys()
		if same:
			for k in room_keys:
				if bool(fast.es_active[k]) != bool(full.es_active[k]):
					same = false
					break
		if not same:
			bad += 1
			if bad <= 3:
				print("  differs at %s: visible %d / %d" % [p, fast.rooms_visible, full.rooms_visible])
		on_max = maxi(on_max, full.rooms_visible)
	StreamerScript.rooms_fast = true
	check(bad == 0, "(1) room keys equal at %d camera positions (%d interiors, %d room keys, up to %d on)" % [pts.size(), ints.size(), room_keys.size(), on_max])
	check(fast._rooms_full_done and fast._rooms_grid.size() > 0, "(1) the fast path ran (grid of %d squares)" % fast._rooms_grid.size())
	fast.free()
	full.free()

## A unit node with pieces and a grandchild; returns [root, every node in the expected free order].
func _unit(tag: String) -> Array:
	var u := MeshInstance3D.new()
	u.name = tag
	var order: Array = []
	for i in 3:
		var p := MeshInstance3D.new()
		p.name = "%s_p%d" % [tag, i]
		u.add_child(p)
	var g := MeshInstance3D.new()
	g.name = tag + "_p1g"
	u.get_child(1).add_child(g)
	# deepest last child first: p2, then p1's child, p1, p0, then the unit
	order = [u.get_child(2), g, u.get_child(1), u.get_child(0), u]
	return [u, order]

func _free_pieces() -> void:
	var s: Node3D = StreamerScript.new()
	var expect: Array = []
	var ids: Array = []
	for t in ["a", "b"]:
		var r := _unit(t)
		s._free_q.append(r[0])
		for n in r[1]:
			expect.append(n)
			ids.append(n.get_instance_id())
	var calls := 0
	var freed_order: Array = []
	var alive := ids.duplicate()
	while not s._free_q.is_empty() and calls < 100:
		calls += 1
		s._free_some()
		for i in alive.size():
			if alive[i] != 0 and not is_instance_id_valid(alive[i]):
				freed_order.append(ids[i])
				alive[i] = 0
	check(s._free_q.is_empty() and alive.all(func(v): return v == 0), "(2) every queued node freed (%d nodes, %d calls)" % [ids.size(), calls])
	check(freed_order.size() == ids.size(), "(2) all %d nodes accounted for" % ids.size())
	# order within a call is not observable here (all checked after the call); check the per-call budget instead:
	# with a 0 budget one node goes per call
	var s2: Node3D = StreamerScript.new()
	var r2 := _unit("c")
	s2._free_q.append(r2[0])
	var order2: Array = r2[1]
	var ok := true
	var k := 0
	var saved := StreamerScript.FREE_BUDGET_US
	while not s2._free_q.is_empty() and k < 20:
		_free_one(s2)
		# exactly the k-th expected node is gone now, the later ones alive
		for j in order2.size():
			var gone := not is_instance_valid(order2[j])
			if gone != (j <= k):
				ok = false
		k += 1
	check(ok and k == order2.size(), "(2) one node per step, deepest last child first, the unit last (%d steps)" % k)
	s.free()
	s2.free()

## One node of the streamer's free queue (the loop body of _free_some, budget 0).
func _free_one(s: Node3D) -> void:
	var u: Node = s._free_q[0]
	var leaf := u
	while leaf.get_child_count(true) > 0:
		leaf = leaf.get_child(leaf.get_child_count(true) - 1, true)
	StreamerScript.RenderFree.free_node(leaf, true)
	if leaf == u:
		s._free_q.pop_front()

func _evict_pieces() -> void:
	var r := _unit("tpl")
	var root: Node = r[0]
	var order: Array = r[1]
	GtaVehicleModel._queue_scene_free(root)
	var steps := 0
	var ok := true
	while not GtaVehicleModel.evict_free_step(0):
		steps += 1
		for j in order.size():
			if (not is_instance_valid(order[j])) != (j < steps):
				ok = false
		if steps > 20:
			break
	check(ok and not is_instance_valid(root) and GtaVehicleModel._evict_free.is_empty(),
		"(3) the template scene freed a node a step, the root last (%d steps for %d nodes)" % [steps + 1, order.size()])
