extends SceneTree
## Animals round 10-27 ("Can you add in animals and hunting?"): headless checks of the ambient animals with the game's
## data (gamedata/population/animals.json + animal_points.json: converter/animals.py; ped_combat.json for the
## relationships). Skips when the animals are not exported.
##   * the data: the land animal scenario types (WORLD_DEER_GRAZING with its base / idle clips, UseRoamTask, MaxNoInRange
##     4 within 100 m; WORLD_MOUNTAIN_LION_WANDER with no clips; PROP_BIRD_TELEGRAPH_POLE at 0.2), the points' grid,
##     the models (move sets, attacks, decision makers), the outfits (the deer's doe and buck);
##   * spawning at the points: a deer at a deer point, at its hours, out of view; MaxNoInRange (one mountain lion);
##     the MAX_LAND budget; the schedule's aerial bird group as a flying bird;
##   * behaviour: a grazing deer plays its base clip and roams; the player close -> it gallops away (WildAnimal:
##     FLEE_RESPONSE_ENCROACHMENT); a pigeon flies off (GULL: GULL_RESPONSE_FLEE -> RESPONSE_TASK_FLY_AWAY) and climbs;
##     a mountain lion near the player attacks (Cougar: COMBAT_RESPONSE_ENCROACHMENT; no BF_AlwaysFlee) and its bite
##     takes DAR_cougar_attack's damage from the player's health; a shot nearby sends a rabbit away;
##   * damage: a bullet ray hits the deer's body capsule (and misses above it); killed, the deer plays its dying clip
##     and lies still as a carcass; no crime is reported for it.
## Run: Godot --headless --path . --script res://scripts/tests/test_animals.gd

var fails = 0
var pop
var animals
var cam: Camera3D
var player: Node3D
var health
var AA: GDScript
var CH: GDScript
var CD: GDScript
var PH: GDScript
var AP: GDScript

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## Steps the animals (and the clips the population advances) for `secs` seconds at 30 Hz.
func _step(secs: float) -> void:
	var dt = 1.0 / 30.0
	for i in int(secs / dt):
		pop._player_vel = Vector3.ZERO
		animals.update(dt, cam.global_position)
		for p in pop.peds:
			if is_instance_valid(p):
				p.advance(dt)

## The model's outfits and every clip dictionary it may play, built now (the running game loads them on workers).
func _ready_model(m: String, tn: String) -> void:
	var info = AnimalData.model(m)
	var dicts: Array = [str(info.get("move", "")), "move_m@generic", "move_f@generic"]
	var ti = AnimalData.type_info(tn)
	for key in ["base", "enter", "exit", "idles"]:
		for e in ti.get(key, []):
			dicts.append(str(e["dict"]))
	if not (info.get("attack", {}) as Dictionary).is_empty():
		dicts.append(str(info["attack"]["dict"]))
	if str(info.get("getup", "")) != "":
		dicts.append(str(info["getup"]))
	for d in dicts:
		if d != "":
			AP.library(d)
	for o in pop.data.pop["peds"].get(m, {}).get("outfits", []):
		AP._template(str(o["dir"]), m)

func _make(m: String, tn: String, at: Vector3) -> Variant:
	_ready_model(m, tn)
	pop._new_left = 1
	return animals._make([m], at, tn, AnimalData.type_info(tn), [])

func _run() -> void:
	if not AnimalData.exists() or not FileAccess.file_exists(AnimalData.POINTS):
		print("skip  (animals not exported: converter/animals.py export)")
		quit(0)
		return
	# -- the data --------------------------------------------------------------------------------------------------
	var deer = AnimalData.type_info("WORLD_DEER_GRAZING")
	check(not deer.is_empty() and str(deer.get("models", "")) == "ANIMAL_DEER", "WORLD_DEER_GRAZING: an animal type of ANIMAL_DEER")
	check((deer.get("base", []) as Array).size() > 0 and str(deer["base"][0]["dict"]).begins_with("creatures@deer@amb@world_deer_grazing@base"),
		"its base clip is creatures@deer@amb@world_deer_grazing@base")
	check("UseRoamTask" in deer.get("flags", []) and int(deer.get("max_in_range", 0)) == 4 and is_equal_approx(float(deer.get("range", 0)), 100.0),
		"UseRoamTask, MaxNoInRange 4 within Range 100 m")
	var lion = AnimalData.type_info("WORLD_MOUNTAIN_LION_WANDER")
	check(not lion.is_empty() and (lion.get("base", []) as Array).is_empty() and int(lion.get("max_in_range", 0)) == 1,
		"WORLD_MOUNTAIN_LION_WANDER: no clips (a wander point), one at a time")
	check(is_equal_approx(float(AnimalData.type_info("PROP_BIRD_TELEGRAPH_POLE").get("probability", 0.0)), 0.2),
		"PROP_BIRD_TELEGRAPH_POLE: SpawnProbability 0.2")
	var aq = false
	for tn in AnimalData.meta().get("types", {}):
		aq = aq or str(tn).contains("SWIM") or str(tn).contains("FISH")
	check(not aq, "no sea animal types (the water round's)")
	var md = AnimalData.model("a_c_deer")
	check(str(md.get("move", "")) == "creatures@deer@move" and "gallop" in md.get("clips", []) and "dying" in md.get("clips", []),
		"a_c_deer: creatures@deer@move with gallop and dying")
	check("BF_AlwaysFlee" in md.get("behaviour_flags", []) and str(md.get("decision_maker", "")) == "WildAnimal",
		"a_c_deer: SCARED_ANIMAL (BF_AlwaysFlee), decision maker WildAnimal")
	var ml = AnimalData.model("a_c_mtlion")
	check(str((ml.get("attack", {}) as Dictionary).get("result", "")) == "AR_cougar_attack" and float(ml["attack"].get("damage", 0)) == 50.0,
		"a_c_mtlion: AR_cougar_attack, DAR_cougar_attack 50 damage")
	check(str(ml.get("rel_group", "")) == "COUGAR" and str(ml.get("decision_maker", "")) == "Cougar", "a_c_mtlion: COUGAR, decision maker Cougar")
	check(str(AnimalData.model("a_c_pigeon").get("kind", "")) == "bird", "a_c_pigeon flies (takeoff / flapping clips)")
	var douts: Array = PopData.population_doc().get("peds", {}).get("a_c_deer", {}).get("outfits", [])
	var comps = []
	for o in douts:
		comps.append(o.get("components", []))
	check(douts.size() == 2 and comps[0] != comps[1], "a_c_deer's two outfits differ (the doe and the buck: %s)" % [comps])
	var t0 = Time.get_ticks_msec()
	AnimalData.warm()
	while not AnimalData.points_ready() and Time.get_ticks_msec() - t0 < 20000:
		await process_frame
	check(AnimalData.points().size() > 5000, "the island's animal points (%d)" % AnimalData.points().size())
	# a deer point and the grid
	var drow = -1
	for k in AnimalData.points().size():
		var r: Array = AnimalData.points()[k]
		if AnimalData.type_name(r) == "WORLD_DEER_GRAZING" and AnimalData.hours_ok(r, 3.0) and AnimalData.hours_ok(r, 15.0):
			drow = k
			break
	check(drow >= 0, "an all-day deer point")
	var dpos = AnimalData.row_pos(AnimalData.points()[drow])
	check(drow in AnimalData.near(dpos + Vector3(30, 0, 0), 40.0), "the grid finds it from 30 m")
	check(not (drow in AnimalData.near(dpos + Vector3(300, 0, 0), 40.0)), "and not from 300 m")
	# -- the population -------------------------------------------------------------------------------------------
	AA = load("res://scripts/population/ambient_animals.gd")
	AP = load("res://scripts/population/ambient_ped.gd")
	CH = load("res://scripts/combat/combat_hits.gd")
	CD = load("res://scripts/combat/combat_death.gd")
	PH = load("res://scripts/combat/player_health.gd")
	pop = load("res://scripts/population/ped_population.gd").new()
	pop.name = "Peds"
	var pd = PopData.new()
	pd.pop = PopData.population_doc()
	pop.data = pd
	root.add_child(pop)
	animals = AA.new()
	animals.pop = pop
	pop.animals = animals
	pop.add_child(animals)
	cam = Camera3D.new()
	root.add_child(cam)
	player = Node3D.new()
	root.add_child(player)
	pop.player_node = player
	pop.camera = cam
	health = PH.new()
	root.add_child(health)
	await process_frame
	pop.hour = 7.0
	# the camera 60 m from the deer point, looking away: a deer spawns there
	cam.global_position = dpos + Vector3(60, 1.7, 0)
	cam.look_at(cam.global_position + Vector3(1, 0, 0))
	player.global_position = cam.global_position - Vector3(0, 1.7, 0)
	_ready_model("a_c_deer", "WORLD_DEER_GRAZING")
	var spawned = null
	for i in 40:
		animals._rolled.clear()
		pop._new_left = 1
		var c = animals.counts()
		if animals._try_point(drow, cam.global_position, c):
			spawned = animals._used.get(drow)
			break
	check(spawned != null and spawned.model == "a_c_deer", "a deer spawns at the deer point (unseen)")
	if spawned == null:
		print("FAILS: %d" % fails)
		quit(1)
		return
	var dp = spawned.p
	check(dp.state == AA.ANIMAL and dp in pop.peds, "it is one of the population's peds (state ANIMAL)")
	check(spawned.mode == AA.Mode.PLAY and dp.clip.begins_with("ax_"), "it plays the grazing scenario (%s)" % dp.clip)
	# MaxNoInRange: a lion point while a lion lives
	var lrow = -1
	for k in AnimalData.points().size():
		if AnimalData.type_name(AnimalData.points()[k]) == "WORLD_MOUNTAIN_LION_WANDER":
			lrow = k
			break
	var lb = _make("a_c_mtlion", "WORLD_MOUNTAIN_LION_WANDER", dpos + Vector3(-500, 0, 0))
	check(lb != null and lb.mode == AA.Mode.WANDER, "a mountain lion of a wander point wanders")
	var lpos = AnimalData.row_pos(AnimalData.points()[lrow])
	cam.global_position = lpos + Vector3(60, 1.7, 0)
	animals._rolled[lrow] = true
	check(not animals._try_point(lrow, cam.global_position, animals.counts()), "a second mountain lion does not spawn (MaxNoInRange 1)")
	cam.global_position = dpos + Vector3(60, 1.7, 0)
	# roaming: TimeTilPedLeaves passes, it walks to a new spot
	_step(30.0)
	var moved = dp.global_position.distance_to(dpos)
	check(moved > 0.5, "the grazing deer roams after its time (%.1f m from the point)" % moved)
	# the player walks up: it gallops away
	player.global_position = dp.global_position + Vector3(6, 0, 0)
	spawned.perceive_t = 0.0
	_step(0.1)
	check(spawned.mode == AA.Mode.FLEE and dp.clip == "am/gallop", "the player 6 m away: the deer gallops off (%s, mode %d)" % [dp.clip, spawned.mode])
	var d0 = dp.global_position.distance_to(player.global_position)
	_step(2.0)
	var d1 = dp.global_position.distance_to(player.global_position)
	check(d1 > d0 + 10.0, "away from the player (%.1f -> %.1f m in 2 s)" % [d0, d1])
	# a pigeon flies off
	var pg = _make("a_c_pigeon", "WORLD_PIGEON_FEEDING", player.global_position + Vector3(-3, 0, 2))
	check(pg != null, "a feeding pigeon")
	if pg != null:
		var y0 = pg.p.global_position.y
		pg.perceive_t = 0.0
		_step(0.1)
		check(pg.mode == AA.Mode.FLY, "the player 3.6 m away: the pigeon flies off (mode %d)" % pg.mode)
		_step(4.0)
		check(pg.p.global_position.y > y0 + 5.0, "and climbs (%.1f m up)" % (pg.p.global_position.y - y0))
	# the mountain lion attacks
	# (the first lion is far off by now: released past DESPAWN_M; a new one 9 m from the player)
	lb = _make("a_c_mtlion", "WORLD_MOUNTAIN_LION_WANDER", player.global_position + Vector3(0, 0, -9))
	if lb != null:
		lb.perceive_t = 0.0
		var h0 = health.health
		_step(0.1)
		check(lb.mode == AA.Mode.ATTACK, "the player 9 m from the lion: it attacks (Cougar COMBAT_RESPONSE_ENCROACHMENT; mode %d)" % lb.mode)
		_step(5.0)
		check(health.health < h0 and int(animals.stats["hits_on_player"]) > 0,
			"its bite takes the player's health (%.0f -> %.0f, %d bites)" % [h0, health.health, animals.stats["hits_on_player"]])
		health.health = PH.MAX
	# a shot near a rabbit
	var rb = _make("a_c_rabbit_01", "WORLD_RABBIT_EATING", player.global_position + Vector3(25, 0, 25))
	if rb != null:
		var muzzle = player.global_position + Vector3.UP * 1.4
		animals.on_shot(muzzle, muzzle + Vector3.UP * 50.0, false)
		check(rb.mode == AA.Mode.FLEE, "a shot fired 35 m away: the rabbit flees (mode %d)" % rb.mode)
	# a bullet into a deer: the body capsule, the death, the carcass (the first one has fled out of range)
	var db = _make("a_c_deer", "WORLD_DEER_GRAZING", player.global_position + Vector3(-30, 0, 30))
	check(db != null, "another deer")
	if db == null:
		quit(1)
		return
	dp = db.p
	_step(0.5)
	var dd: Dictionary = dp.get_meta("qc_body", {})
	check(not dd.is_empty(), "the deer carries its body capsule (%s)" % [dd])
	if dd.is_empty():
		dd = {"a": "", "b": "", "radius": 0.3}   # (11-10: the run goes on to the death and respawn checks)
	var mid: Vector3 = (CH._bone(dp, str(dd.get("a", ""))) + CH._bone(dp, str(dd.get("b", "")))) * 0.5
	var o = mid + Vector3(0, 0, 20)
	var t_hit = CH._ray_segment_capsule(o, (mid - o).normalized(), CH._bone(dp, str(dd["a"])), CH._bone(dp, str(dd["b"])), float(dd["radius"]))
	var o2 = o + Vector3(0, 2.5, 0)
	var t_miss = CH._ray_segment_capsule(o2, (mid + Vector3(0, 2.5, 0) - o2).normalized(), CH._bone(dp, str(dd["a"])), CH._bone(dp, str(dd["b"])), float(dd["radius"]))
	check(t_hit > 0.0 and t_miss < 0.0, "a ray at its body hits (%.1f m), one 2.5 m above misses" % t_hit)
	CD.kill(dp, Vector3(0, 0, -1))
	check(dp.get_meta("qc_dead", false) and not (dp in pop.peds) and animals.corpses.size() == 1, "killed: out of the population, a carcass")
	_step(3.0)
	var last = animals.corpses[0] if not animals.corpses.is_empty() else null
	check(last != null and last.phase == "dead" and dp.clip == "am/dying", "it played its dying clip and lies still (%s, %s)" % [dp.clip, last.phase if last else "-"])
	check(animals.corpses_near(dp.global_position, 5.0).size() == 1, "the carcass is there for the hunting photo")
	# headset bugs 11-10 (4): a killed mountain lion does not come back at the spot
	if lb != null and is_instance_valid(lb.p) and not AA.OLD_RESPAWN:
		var kpos = lb.p.global_position
		CD.kill(lb.p, Vector3(0, 0, -1))
		check(animals.kills.size() >= 1 and str(animals.kills[-1][3]) == "a_c_mtlion", "the kill is in the spawn history (%s)" % [animals.kills[-1] if not animals.kills.is_empty() else "-"])
		var lion_models := AnimalData.models_of_set(AnimalData.set_of(AnimalData.points()[lrow]))
		cam.global_position = lpos + Vector3(60, 1.7, 0)
		cam.look_at(cam.global_position + Vector3(1, 0, 0))
		animals._rolled[lrow] = true
		animals._released_at.erase(lrow)
		check(not animals._try_point(lrow, cam.global_position, animals.counts()), "its body counts: no other mountain lion while it lies there (MaxNoInRange 1)")
		var now = Time.get_ticks_msec()
		check(animals.kill_blocks("WORLD_MOUNTAIN_LION_WANDER", kpos + Vector3(30, 0, 0), 50.0, kpos + Vector3(40, 0, 0), now, lion_models),
			"a lion point 30 m from the kill is blocked (SpawnHistoryRange 50 m)")
		check(not animals.kill_blocks("WORLD_DEER_GRAZING", kpos + Vector3(30, 0, 0), 50.0, kpos, now), "another type is not")
		check(animals.kill_blocks("WORLD_MOUNTAIN_LION_WANDER", kpos, 50.0, kpos, now + int(AA.KILL_HISTORY_S * 1000.0) + 1000, lion_models),
			"after KILL_HISTORY_S with the player still there: still blocked")
		var nk = animals.kills.size()
		check(not animals.kill_blocks("WORLD_MOUNTAIN_LION_WANDER", kpos, 50.0, kpos + Vector3(AA.SPAWN_R + 10.0, 0, 0), now + int(AA.KILL_HISTORY_S * 1000.0) + 1000, lion_models)
			and animals.kills.size() < nk, "after KILL_HISTORY_S with the player gone: the history entry is dropped")
		# no spawn in view at any range: a point 90 m ahead
		cam.global_position = dpos + Vector3(90, 1.7, 0)
		cam.look_at(dpos)
		animals._used.erase(drow)
		animals._released_at.erase(drow)
		animals._rolled[drow] = true
		check(not animals._try_point(drow, cam.global_position, animals.counts()), "a deer point 90 m away in view does not spawn")
		cam.global_position = dpos + Vector3(60, 1.7, 0)
	# the schedule's aerial birds
	var sl = {"max_peds": 20, "peds": [["Birds_City", 50.0], ["Business", 50.0]]}
	_ready_model("a_c_pigeon", "")
	cam.look_at(cam.global_position + Vector3(0, 0, -1))
	for i in 10:
		pop._new_left = 1
		animals._spawn_group_birds(cam.global_position, sl, animals.counts())
	check(int(animals.counts()["flying"]) >= 1 and int(animals.counts()["flying"]) <= AA.MAX_FLYING,
		"Birds_City (aerial, 50 %% of the slot): birds cross the sky (%d)" % animals.counts()["flying"])
	# the budget: the points around a rabbit field never spawn past MAX_LAND
	var field = -1
	var best = 0
	for k in range(0, AnimalData.points().size(), 37):
		var n = AnimalData.near(AnimalData.row_pos(AnimalData.points()[k]), AA.SPAWN_R).size()
		if n > best:
			best = n
			field = k
	if field >= 0:
		cam.global_position = AnimalData.row_pos(AnimalData.points()[field]) + Vector3(0, 300, 0)   # (above: nothing in view)
		cam.look_at(cam.global_position + Vector3.UP, Vector3.FORWARD)
		for k in AnimalData.near(cam.global_position, AA.SPAWN_R):
			_ready_model(str(AnimalData.models_of_set(AnimalData.set_of(AnimalData.points()[k]))[0]) if not AnimalData.models_of_set(AnimalData.set_of(AnimalData.points()[k])).is_empty() else "", AnimalData.type_name(AnimalData.points()[k]))
			animals._rolled[k] = true
			pop._new_left = 1
			animals._try_point(k, cam.global_position, animals.counts())
		check(int(animals.counts()["land"]) <= AA.MAX_LAND and int(animals.counts()["ground_birds"]) <= AA.MAX_GROUND_BIRDS,
			"%d points in range of the busiest spot: the budget holds (%s)" % [best, JSON.stringify(animals.counts())])
	# cost: the AI of the animals out now
	var us0 = Time.get_ticks_usec()
	_step(1.0)
	var per_frame = (Time.get_ticks_usec() - us0) / 30.0 / 1000.0
	print("     animals: %s; %.3f ms a frame (AI + clip advance of %d peds, headless)" % [JSON.stringify(animals.counts()), per_frame, pop.peds.size()])
	print("     stats %s" % JSON.stringify(animals.stats))
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
