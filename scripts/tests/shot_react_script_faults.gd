extends "res://scripts/tests/shot_react_script_cases.gd"
## The cases of test_shot_react_script_faults.gd, on the stage of the contract set.
##   stay      the dead stay where they lie: a group member (the player 10 m off, then in a car), on a route, in a sequence,
##             given a task, a dead passenger rides on
##   rise      a gunman shot again while he gets up ends in his aim, not in the get-up clip
##   gun       a gun freed with its ped (a player switch): the next death falls, the next shot fires
##   wait      revived while he waits for his body
##   full      shot while he gets up with every body taken: no jump, dead or alive
##   scene     a cutscene, or being hidden, in the middle of a fall: he ends lying
##   many      thirty corpses do not make a bullet dear
##   held      shot again and again, also while he gets up: "body" is RagdollPool.holds all the time, then he is his own
##   long      120 characters shot in mixed ways, wounded, killed, twice, moved, posed, revived, deleted in the middle: nothing grows
##   sweep     no script tests `x is T` before is_instance_valid(x)

const FAULTS := ["stay", "rise", "gun", "wait", "full", "scene", "many", "held", "long", "sweep"]
const Tuning := preload("res://scripts/physics/shot_tuning.gd")

func run_faults() -> int:
	old = OS.get_environment("QC_OLD_SHOT_REACT") == "1" or OS.get_environment("QC_OLD_SHOT_REACT_SCRIPT") == "1"
	if not ScriptPed.exists(MODEL) or not PedRagdoll.available() or not WeaponData.exists("WEAPON_PISTOL"):
		print("skip  (peds / ragdolls / weapons not exported)")
		return 0
	await _stage()
	var only := OS.get_environment("QC_SRS_ONLY")
	for g: String in FAULTS:
		if only == "" or g in only.split(","):
			var n := fails
			await call("_fault_" + g)
			await _clear()
			print("[srf] %-6s %d failed" % [g, fails - n])
	print("[srf] %d checks, %d failed" % [checks, fails])
	return fails

func _head(w: Watch) -> float:
	return w.at("SKEL_Head").y - FLOOR_Z

## The worst height of the head and the way the entity went over `s` seconds.
func _over(h: int, w: Watch, s: float) -> Array:
	var c0 := coords(h)
	var hi := 0.0
	var way := 0.0
	for i in int(s * 72.0):
		await get_tree().process_frame
		hi = maxf(hi, _head(w))
		way = maxf(way, Vector2(coords(h).x - c0.x, coords(h).y - c0.y).length())
	return [hi, way]

func _fault_stay() -> void:
	for bone: String in ["SKEL_Spine3", "SKEL_Head"]:   # (the dying clip; the ragdoll)
		# a companion, the player 10 m away, then in a car with a free seat
		var g := ped(Vector3(0.0, -10.0, ROOT_Z))
		await ticks(4)
		nat("SET_PED_AS_GROUP_MEMBER", [g, int(nat("GET_PLAYER_GROUP", [0]))])
		weak(g)
		fire(g, bone)
		await ticks(72 * 5)
		var w := watch(g)
		var o: Array = await _over(g, w, 6.0)
		check(float(o[0]) < 0.75 and float(o[1]) < 0.1, "stay: %s: a dead companion lies and does not follow (head %.2f, way %.2f m)" % [bone, o[0], o[1]])
		check(int(nat("IS_PED_GROUP_MEMBER", [g, 0])) == 1, "stay: %s: and is still in the group (a revival finds him there)" % bone)
		var car := Node3D.new()
		add_child(car)
		car.global_position = NativesWorld.to_godot(4, 0, FLOOR_Z)
		var ch := host.register_entity(car, "vehicle", 1)
		made.append(ch)
		host.entity_state(host.player_handle())["vehicle"] = ch
		host.entity_state(host.player_handle())["seat"] = -1
		o = await _over(g, w, 8.0)
		check(not host.entity_state(g).has("vehicle") and float(o[1]) < 0.1 and float(o[0]) < 0.75, "stay: %s: nor takes a seat in the player's car (way %.2f m)" % [bone, o[1]])
		host.entity_state(host.player_handle()).erase("vehicle")
		host.entity_state(host.player_handle()).erase("seat")
		player.global_position = NativesWorld.to_godot(0, 0, FLOOR_Z)
		w.queue_free()
		host.delete_entity(g)
		# on a route
		var r := ped()
		await ticks(6)
		var rc := coords(r)
		WaypointRoute.put("_srf_route", WaypointRoute.from_rows("_srf_route", [[rc.x, rc.y, FLOOR_Z, 0.0, 64, 0], [rc.x, rc.y + 40.0, FLOOR_Z, 0.0, 64, 0]], false))
		NativesWaypoints.start(host, r, ["waypoint", "_srf_route", 0, 0, -1])
		await ticks(40)
		weak(r)
		fire(r, bone)
		check(NativesWaypoints.task_status(host, r, NativesWaypoints.TASK_WAYPOINT) == 7, "stay: %s: a dead man follows no route (task status)" % bone)
		await ticks(72 * 4)
		w = watch(r)
		o = await _over(r, w, 5.0)
		check(float(o[0]) < 0.75 and float(o[1]) < 0.1, "stay: %s: shot on his route he does not walk on (head %.2f, way %.2f m)" % [bone, o[0], o[1]])
		w.queue_free()
		# in a sequence, and given another task once he is dead
		var q := ped()
		await ticks(6)
		var qc := coords(q)
		var id := host.open_sequence()
		nat("TASK_GO_STRAIGHT_TO_COORD", [0, f(qc.x), f(qc.y + 9.0), f(qc.z), f(1.0), 20000, f(40000.0), f(0.1)])
		host.close_sequence(id)
		nat("TASK_PERFORM_SEQUENCE", [q, id])
		await ticks(30)
		weak(q)
		fire(q, bone)
		await ticks(72 * 4)
		w = watch(q)
		nat("TASK_GO_STRAIGHT_TO_COORD", [q, f(qc.x), f(qc.y + 9.0), f(qc.z), f(1.0), 20000, f(40000.0), f(0.1)])
		o = await _over(q, w, 3.0)
		check(float(o[0]) < 0.75 and float(o[1]) < 0.1, "stay: %s: a task given to a dead man moves nobody (head %.2f, way %.2f m)" % [bone, o[0], o[1]])
		nat("TASK_PERFORM_SEQUENCE", [q, id])
		o = await _over(q, w, 3.0)
		check(float(o[0]) < 0.75 and float(o[1]) < 0.1, "stay: %s: nor a sequence (head %.2f, way %.2f m)" % [bone, o[0], o[1]])
		# the player walks into him
		player.global_position = host.entity(q).global_position + Vector3(0.3, 0, -1.2)
		for i in 60:
			player.global_position.z += 0.03
			await get_tree().process_frame
		check(int(nat("IS_PED_RAGDOLL", [q])) == 0 and not host.entity_state(q).has("reaction"), "stay: %s: a corpse walked into takes no fright" % bone)
		player.global_position = NativesWorld.to_godot(0, 0, FLOOR_Z)
		w.queue_free()
	# a dead passenger rides on
	var car2 := Node3D.new()
	add_child(car2)
	car2.global_position = NativesWorld.to_godot(60, 60, FLOOR_Z)
	var c2 := host.register_entity(car2, "vehicle", 1)
	made.append(c2)
	var p := ped(Vector3(60, 60, ROOT_Z))
	host.entity_state(p)["vehicle"] = c2
	host.entity_state(p)["seat"] = 0
	await ticks(6)
	weak(p)
	fire(p)
	for i in 72:
		car2.global_position += Vector3(0.1, 0, 0)
		await get_tree().process_frame
	check(host.entity(p).global_position.distance_to(car2.global_position) < 2.5, "stay: a dead passenger rides on with the car (%.1f m)" % host.entity(p).global_position.distance_to(car2.global_position))
	# back to life: he follows again
	var g2 := ped(Vector3(0.0, -10.0, ROOT_Z))
	await ticks(4)
	nat("SET_PED_AS_GROUP_MEMBER", [g2, 0])
	weak(g2)
	fire(g2)
	await ticks(72 * 4)
	nat("SET_ENTITY_HEALTH", [g2, 200, 0, 0])
	await ticks(72 * 9)
	check(coords(g2).distance_to(coords(host.player_handle())) < 5.0, "stay: revived, the companion follows again (%.1f m)" % coords(g2).distance_to(coords(host.player_handle())))

func _gunman(to: Vector3) -> Array:
	var a := ped()
	var b := ped(coords(a) + to)
	look(a)
	await ticks(8)
	host.entity(b).set_meta("qc_health", 1e9)
	strong(a)
	host.entity_state(a)["weapon"] = YscVm.wrap32(YscVm.joaat("weapon_pistol"))
	host.combat.arm(a)
	nat("TASK_COMBAT_PED", [a, b, 0, 16])
	await ticks(60)
	return [a, b]

func _getting_up(h: int) -> bool:
	var n := 0
	while n < 72 * 8:
		await get_tree().process_frame
		n += 1
		var r := rag(h)
		if r != null and r.sim == null and r.mode == PedRagdoll.Mode.GETUP and r.brain == null:
			return true
	return false

func _fault_rise() -> void:
	if old:
		return
	for rep in 3:
		var ab: Array = await _gunman(Vector3(0, 9, 0))
		var a: int = ab[0]
		fire(a, "SKEL_Spine3", "WEAPON_PUMPSHOTGUN", Vector3(1, 0, 0))
		check(await _getting_up(a), "rise: %d: he goes down and gets up" % rep)
		await ticks(50)   # (half risen)
		fire(a, "SKEL_Spine3", "WEAPON_PISTOL", Vector3(1, 0, 0))
		await ticks(3)
		var r := rag(a)
		check(r != null and r.brain != null and not str(r.brain.clip0).begins_with("get_up"), "rise: %d: the get-up is not taken for his aim (%s)" % [rep, r.brain.clip0 if r != null and r.brain != null else "?"])
		await until_back(a)
		var w := watch(a)
		var lo := INF
		for i in 50:
			await get_tree().process_frame
			lo = minf(lo, pelvis_h(w))
		check(lo > 0.8, "rise: %d: back on his feet he stays up (hips %.2f)" % [rep, lo])
		w.queue_free()
		for h: int in ab:
			host.delete_entity(h)
		await ticks(3)

func _fault_gun() -> void:
	# the player's switch into an armed companion and back; an enemy's round then
	var c := ped(Vector3(30, -30, ROOT_Z), "player_one") if ScriptPed.exists("player_one") else ped(Vector3(30, -30, ROOT_Z))
	var e := ped(Vector3(30, -38, ROOT_Z))
	await ticks(20)
	var pistol := YscVm.wrap32(YscVm.joaat("weapon_pistol"))
	host.entity_state(c)["weapon"] = pistol
	host.combat.arm(c)
	var was := host.player_handle()
	host.change_player_ped(c)
	await ticks(5)
	host.change_player_ped(was)
	await ticks(20)
	look(c)
	var gun: Variant = host.entity_state(c).get("gun_node")
	check(is_instance_valid(gun), "gun: the companion left behind has his gun again")
	# he fires: the round is a round
	host.entity(e).set_meta("qc_health", 1e9)
	host.entity_state(c)["accuracy"] = 100
	var hits: int = host.combat.stats.hits
	nat("TASK_COMBAT_PED", [c, e, 0, 16])
	await ticks(72 * 4)
	check(host.combat.stats.hits > hits, "gun: and his rounds hit (%d)" % (host.combat.stats.hits - hits))
	# a gun freed by anything else, then his death
	var g2: Variant = host.entity_state(c).get("gun_node")
	if is_instance_valid(g2):
		(g2 as Node).free()
	host.entity(c).set_meta("qc_health", 101.0)
	var w := watch(c)
	host.combat.damage(c, 50.0, e, pistol)
	check(dead_answers(c) == [1, 1, 1, 1], "gun: killed")
	await ticks(72 * 5)
	check(_head(w) < 0.75, "gun: he falls although his gun was freed before him (head %.2f)" % _head(w))
	w.queue_free()

func _fault_wait() -> void:
	if old:
		return
	var a := ped()
	var b := ped(coords(a) + Vector3(2, 0, 0))
	await ticks(10)
	weak(a)
	weak(b)
	var w := watch(b)
	fire(a, "SKEL_Head")
	fire(b, "SKEL_Head")
	check(RagdollPool.of(self)._shot_queue.size() == 1, "wait: he waits for his body")
	nat("SET_ENTITY_HEALTH", [b, 200, 0, 0])
	check(RagdollPool.of(self)._shot_queue.is_empty(), "wait: revived, he waits no more")
	var lo := INF
	for i in 72 * 4:
		await get_tree().process_frame
		lo = minf(lo, _head(w))
	check(lo > 1.3 and dead_answers(b) == [0, 0, 0, 0] and not host.entity_state(b).has("body"), "wait: and stays on his feet (head %.2f)" % lo)
	w.queue_free()

func _fault_full() -> void:
	if old:
		return
	for dead in [false, true]:
		var name := "full %s" % ("killed" if dead else "alive")
		var h := ped()
		await ticks(8)
		strong(h)
		fire(h, "SKEL_Spine3", "WEAPON_PUMPSHOTGUN")
		check(await _getting_up(h), name + ": he gets up")
		var hs: Array[int] = []
		for i in 4:
			hs.append(ped(coords(h) + Vector3(-6.0 + i * 3.0, 8.0, 0)))
		look(h)
		await ticks(1)
		for x in hs:
			weak(x)
			fire(x, "SKEL_Head")
		await ticks(6)
		check(RagdollPool.of(self).count_live() == RagdollPool.MAX_LIVE, name + ": every body is taken (%d)" % RagdollPool.of(self).count_live())
		if dead:
			weak(h)
		else:
			strong(h)
		var w := watch(h)
		await ticks(3)
		var y0 := _head(w)
		w.pop = 0.0
		fire_at(w.at("SKEL_Spine3"))
		await ticks(2)
		var y1 := _head(w)
		check(absf(y1 - y0) < 0.25, name + ": no jump (head %.2f -> %.2f)" % [y0, y1])
		check(dead_answers(h) == ([1, 1, 1, 1] if dead else [0, 0, 0, 0]), name + ": the script's answers")
		await ticks(72 * 6)
		check(_head(w) < 0.75 if dead else pelvis_h(w) > 0.7, name + ": he ends %s (head %.2f)" % ["lying" if dead else "standing", _head(w)])
		w.queue_free()
		host.delete_entity(h)
		for x in hs:
			host.delete_entity(x)
		await ticks(3)

class FakeCut extends CutsceneRuntime:
	func playing() -> bool:
		return true
	func active() -> bool:
		return true
	func advance(_d: float) -> void:
		pass

func _fault_scene() -> void:
	for what: String in ["a cutscene", "hidden, then shown"]:
		for bone: String in ["SKEL_Head", "SKEL_Spine3"]:
			var h := ped()
			await ticks(8)
			weak(h)
			var w := watch(h)
			fire(h, bone)
			await ticks(18)
			var was: Variant = host.cutscene_runtime
			var cut := FakeCut.new(host)
			if what == "a cutscene":
				host.cutscene_runtime = cut
			else:
				nat("SET_ENTITY_VISIBLE", [h, 0, 0])
			await ticks(72 * 5)
			if what == "a cutscene":
				host.cutscene_runtime = was
			else:
				nat("SET_ENTITY_VISIBLE", [h, 1, 0])
			await ticks(20)
			check(_head(w) < 0.75 and pelvis_h(w) < 0.4, "scene: %s, %s: he ends lying (head %.2f hips %.2f)" % [what, bone, _head(w), pelvis_h(w)])
			check(dead_answers(h) == [1, 1, 1, 1] and not host.entity_state(h).has("body"), "scene: %s, %s: dead, nothing running" % [what, bone])
			w.queue_free()
			host.delete_entity(h)
			await ticks(2)

func _fault_many() -> void:
	if old:
		return
	var at := Vector3(-300, 700, ROOT_Z)
	var hs: Array[int] = []
	for i in 30:
		hs.append(ped(at + Vector3((i % 10) * 4.0, (i / 10) * 14.0, 0)))
	await ticks(10)
	var aim := NativesWorld.to_godot(at.x + 200.0, at.y, ROOT_Z + 0.4)
	var t0 := _shot_us(aim)
	for i in hs.size():
		weak(hs[i])
		fire(hs[i])
		if i % 4 == 3:
			await ticks(20)
	await ticks(72 * 5)
	check(RagdollPool.of(self).corpse_list().size() >= 30, "many: thirty corpses (%d)" % RagdollPool.of(self).corpse_list().size())
	var t1 := _shot_us(aim)
	print("[srf] a shell of 8 pellets past them: %.0f us, with 30 corpses %.0f us" % [t0, t1])
	check(t1 - t0 < 30.0 * 8.0 * 3.0, "many: under 3 us a corpse and pellet (%.1f)" % ((t1 - t0) / 240.0))
	# (and the one in the way is still hit)
	var w := watch(hs[4])
	var res := fire_at(w.at("SKEL_Pelvis"))
	check(bool(res.get("corpse", false)), "many: a corpse in the way takes the bullet")
	w.queue_free()

## The median cost of eight rays of CombatHits.shoot at a point nobody is near.
func _shot_us(aim: Vector3) -> float:
	var info := WeaponData.get_info("WEAPON_PUMPSHOTGUN")
	var ts: Array = []
	for k in 15:
		var t := Time.get_ticks_usec()
		for i in 8:
			CombatHits.shoot(player, aim + Vector3(0, 0, -6), Vector3(0.01 * i, 0, 1).normalized(), info)
		ts.append(Time.get_ticks_usec() - t)
	ts.sort()
	return float(ts[7])

func _fault_held() -> void:
	if old:
		return
	var h := ped()
	await ticks(8)
	strong(h)
	var w := watch(h)
	var apart := 0
	var rises := 0
	for k in 12:
		fire_at(w.at("SKEL_Spine3"), "WEAPON_PUMPSHOTGUN" if k % 3 == 0 else "WEAPON_PISTOL")
		for i in 60 + (k % 4) * 45:
			await get_tree().process_frame
			var b := host.entity(h).get_node_or_null("ShotBody") as AmbientPed
			if b != null and host.entity_state(h).has("body") != RagdollPool.holds(b):
				apart += 1
			var r := rag(h)
			if r != null and r.sim == null and i == 0:
				rises += 1
	check(apart == 0, "held: the host and the pool agree on who has him (%d frames apart)" % apart)
	check(await until_back(h) < 8.9, "held: he is his own again after 12 hits in 18 s")
	await ticks(40)
	check(pelvis_h(w) > 0.7 and clean(h) == "" and not host.entity_state(h).has("body"), "held: on his feet, nothing left (%.2f %s)" % [pelvis_h(w), clean(h)])
	w.queue_free()

## What the tree holds, by parent and class (a growth names itself).
func _kinds() -> Dictionary:
	var out := {}
	for n in get_tree().root.find_children("*", "", true, false):
		var k := "%s/%s" % [n.get_parent().name.rstrip("0123456789@") if n.get_parent() != null else &"", n.get_class()]
		out[k] = int(out.get(k, 0)) + 1
	return out

func _counts() -> Dictionary:
	var pool := RagdollPool.of(self)
	pool.count_live()
	pool.corpse_list()
	return {"nodes": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)), "orphans": int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)),
		"objects": int(Performance.get_monitor(Performance.OBJECT_COUNT)), "states": host._state.size(), "live": pool.live.size(), "queue": pool._shot_queue.size() + pool._queue.size(),
		"corpses": pool.corpses.size(), "fighters": PedCombat.of(self).fighters.size()}

func _fault_long() -> void:
	var r := RandomNumberGenerator.new()
	r.seed = 7
	var bones := ["SKEL_Head", "SKEL_Spine3", "SKEL_Spine1", "SKEL_L_UpperArm", "SKEL_R_Calf"]
	var guns := ["WEAPON_PISTOL", "WEAPON_CARBINERIFLE", "WEAPON_PUMPSHOTGUN"]
	var first := {}
	var kinds := {}
	var last := {}
	var shot := 0
	for turn in 12:
		var hs: Array[int] = []
		var at := Vector3(-300.0 + turn * 40.0, 900.0, ROOT_Z)
		for i in 10:
			var h := ped(at + Vector3((i % 5) * 3.0, (i / 5) * 12.0, 0))
			hs.append(h)
			if i % 3 == 0:
				host.entity_state(h)["weapon"] = YscVm.wrap32(YscVm.joaat("weapon_pistol"))
				host.combat.arm(h)
				nat("TASK_COMBAT_PED", [h, hs[0], 0, 16])
			elif i % 3 == 1:
				var c := coords(h)
				nat("TASK_GO_STRAIGHT_TO_COORD", [h, f(c.x), f(c.y + 20.0), f(c.z), f(1.0 + i % 2), 60000, f(40000.0), f(0.1)])
		look(hs[4])
		await ticks(20)
		for h in hs:
			shot += 1
			if r.randf() < 0.5:
				weak(h)
			else:
				strong(h)
			fire(h, bones[r.randi() % 5], guns[r.randi() % 3])
			if r.randf() < 0.5:
				await ticks(r.randi() % 30)
		for k in 3:
			for h: int in hs.duplicate():
				if host.entity(h) == null:
					continue
				var x := r.randf()
				if x < 0.15:
					host.delete_entity(h)
				elif x < 0.25:
					set_coords(h, coords(h) + Vector3(1, 1, 0))
				elif x < 0.3:
					host.play_anim(h, CLIP[0], CLIP[1], 1.0, -1, 1)
				elif x < 0.4:
					nat("SET_ENTITY_HEALTH", [h, 200, 0, 0])
				elif x < 0.45:
					nat("SET_ENTITY_HEALTH", [h, 0, 0, 0])
				elif x < 0.65:
					fire(h, bones[r.randi() % 5], guns[r.randi() % 3])
				elif x < 0.7:
					nat("CLEAR_PED_TASKS_IMMEDIATELY", [h])
				await ticks(r.randi() % 25)
		for h in hs:
			if host.entity(h) != null:
				host.delete_entity(h)
		await ticks(60 if turn != 1 and turn != 11 else 72 * 6)   # (counted: once the last blood has gone)
		last = _counts()
		if turn == 1:
			first = last.duplicate()
			kinds = _kinds()
	print("[srf] long: %d shot; after 20 %s, after 120 %s" % [shot, str(first), str(last)])
	var now := _kinds()
	for k: String in now:
		if int(now[k]) > int(kinds.get(k, 0)):
			print("[srf] long: more %s: %d -> %d" % [k, kinds.get(k, 0), now[k]])
	for k: String in ["nodes", "orphans", "states", "live", "queue", "corpses", "fighters"]:
		check(int(last[k]) <= int(first[k]) + (8 if k == "nodes" else 0), "long: %s do not grow (%d -> %d)" % [k, first[k], last[k]])
	check(int(last["objects"]) <= int(first["objects"]) + 150, "long: objects do not grow (%d -> %d)" % [first["objects"], last["objects"]])

## `x is T` on a freed x leaves the function (gdscript_vm.cpp, OPCODE_TYPE_TEST_*: in release builds too, and silently
## there); `x as T` reads the freed object in a release build. So is_instance_valid(x) comes first.
func _fault_sweep() -> void:
	# (the capture groups: the value tested, the value asked about)
	var is_re := RegEx.create_from_string("(?<![\\w.])([A-Za-z_][\\w.]*(?:\\[[^\\]]*\\])?|[A-Za-z_]\\w*\\.get\\(\"\\w+\"\\)) is (?:not )?[A-Z]\\w*\\)? (?:and|or) (?:not )?is_instance_valid\\(([^)]*)\\)")
	var as_re := RegEx.create_from_string("^\\s*var (\\w+) := [\\w\\[\\]\".()]* as [A-Z]\\w*$")
	var bad: Array = []
	var stack := ["res://scripts"]
	while not stack.is_empty():
		var d: String = stack.pop_back()
		for s in DirAccess.get_directories_at(d):
			if s != "tests":
				stack.append(d.path_join(s))
		for fn in DirAccess.get_files_at(d):
			if not fn.ends_with(".gd"):
				continue
			var lines := FileAccess.get_file_as_string(d.path_join(fn)).split("\n")
			for i in lines.size():
				var l: String = lines[i].strip_edges(false, true)
				for m in is_re.search_all(l):
					var a := m.get_string(1).replace(".get(\"", "[\"").replace("\")", "\"]")
					if a == m.get_string(2) and l.find("is_instance_valid(%s)" % m.get_string(2)) > m.get_start():
						bad.append("%s:%d" % [d.path_join(fn).trim_prefix("res://scripts/"), i + 1])
				var c := as_re.search(l)
				if c != null and not "get_node" in l and ("is_instance_valid(%s)" % c.get_string(1)) in "\n".join(lines.slice(i + 1, i + 4)):
					bad.append("%s:%d (as)" % [d.path_join(fn).trim_prefix("res://scripts/"), i + 1])
	check(bad.is_empty(), "sweep: %d places test or cast before is_instance_valid: %s" % [bad.size(), ", ".join(bad)])
