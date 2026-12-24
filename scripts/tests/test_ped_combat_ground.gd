extends SceneTree
## Peds attacking the player sunk into the road and standing inside each other (the 10-20 21:05 headset video,
## 10:16-10:32, a country road near GTA 1100,-2690): headless repro.
##   * a road's collision floor at y = 0 (a static body), its walk network 1.2 m lower (the nodes of a path below
##     the embankment), the player standing on the road;
##   * four melee fighters engaged from 6-9 m away, three of them starting sunk 1.2 m (where the walk nodes held
##     them), one exactly inside another;
##   * PedCombat drives them for 6 s (72 Hz).
## Checked: every fighter's feet within 0.1 m of the floor; no two fighters closer than 0.8 m; one fighter strikes
## (MELEE_ACTIVE) while the others hold their ring (beyond MELEE_REACH_M + 0.6); a ped walking away off the network
## (PedPopulation._snap_height, OFF_NODE_M) stands on the floor, one on its segment keeps the nodes' height.
## Skips when the ped data is not exported. Run: Godot --headless --path . --script res://scripts/tests/test_ped_combat_ground.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _spawn(model: String, at: Vector3) -> AmbientPed:
	var p := AmbientPed.new()
	root.add_child(p)
	if not p.setup(model, "peds/%s/0" % model, false, ""):
		p.queue_free()
		return null
	p.set_lod(0)
	p.play("loco", "", "idle", 0.0)
	p.global_position = at
	return p

func _run() -> void:
	if not PedCombat.exists() or not DirAccess.dir_exists_absolute("res://gamedata/peds/a_m_y_hipster_01"):
		print("skip  (ped data not exported)")
		quit(0)
		return
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(200, 1, 200)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var target := Node3D.new()
	root.add_child(target)
	target.global_position = Vector3(0, 0, 0)
	await physics_frame
	await physics_frame
	var pc := PedCombat.new()
	root.add_child(pc)
	pc.set_process(false)   # driven below (no PlayerWeapons in this scene)
	var starts := [Vector3(0, -1.2, -6), Vector3(4, -1.2, -6), Vector3(4, 0, -6), Vector3(-5, -1.2, -7)]
	var peds: Array = []
	for s in starts:
		var p := _spawn("a_m_y_hipster_01", s)
		if p == null:
			check(false, "ped loads")
			quit(1)
			return
		p.set_collider(true)
		peds.append(p)
		pc.engage(p)
		pc.fighters[p]["mode"] = PedCombat.Mode.MELEE
		pc.fighters[p]["weapon"] = WeaponData.UNARMED
	var dt := 1.0 / 72.0
	var min_sep := INF
	var strikes0 := int(pc.stats["strikes"])
	for i in 72 * 6:
		pc._rank_melee(target)
		for p in peds:
			pc._fight(p, pc.fighters[p], target, null, dt)
			(p as AmbientPed).advance(dt)
		if i > 72 * 3:
			for a in peds.size():
				for b in range(a + 1, peds.size()):
					var r: Vector3 = (peds[a] as Node3D).global_position - (peds[b] as Node3D).global_position
					r.y = 0.0
					min_sep = minf(min_sep, r.length())
		await physics_frame
	var worst_y := 0.0
	var dists: Array = []
	for p in peds:
		var at: Vector3 = (p as Node3D).global_position
		worst_y = maxf(worst_y, absf(at.y))
		dists.append(snappedf(Vector2(at.x, at.z).length(), 0.01))
	dists.sort()
	print("     fighters' distances to the player %s, worst height %.3f m, closest pair %.2f m" % [dists, worst_y, min_sep])
	check(worst_y < 0.1, "fighters stand on the floor (worst %.3f m off)" % worst_y)
	check(min_sep >= 0.8, "fighters keep apart (closest %.2f m)" % min_sep)
	check(int(pc.stats["strikes"]) > strikes0, "the front fighter strikes")
	check(float(dists[0]) <= PedCombat.MELEE_REACH_M + 0.3 and float(dists[1]) > PedCombat.MELEE_REACH_M + 0.6,
		"one at the target, the others holding their ring (%s)" % [dists])
	# the population's own snap: off the network the floor, on it the nodes
	var pop := PedPopulation.new()
	pop.data = PopData.new()
	pop.data.walk_pos = PackedVector3Array([Vector3(20, -1.2, 0), Vector3(30, -1.2, 0)])
	pop.data.walk_ext = PackedFloat32Array([0.5, 0.5])
	var off: AmbientPed = peds[0]
	pc.fighters.erase(off)
	off.node_cur = 0
	off.node_next = 1
	off.global_position = Vector3(25, -1.2, 6)   # 6 m off the segment
	pop._snap_height(off)
	check(absf(off.global_position.y) < 0.05, "off the walk network: on the floor (%.2f)" % off.global_position.y)
	off.global_position = Vector3(25, 0.0, 0.3)   # on the segment
	pop._snap_height(off)
	check(absf(off.global_position.y + 1.2) < 0.01, "on the walk network: the nodes' height (%.2f)" % off.global_position.y)
	pop.free()
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
