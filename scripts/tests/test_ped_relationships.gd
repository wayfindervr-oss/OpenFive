extends SceneTree
## Combat round 10-27, the 10-26 playtest: "I had a weird experience in blaine county where everyone started
## attacking me" (session 18:30, Sandy Shores: ped_combat.gun the top frame section 7 s after the pistol came out).
## Headless checks of the ambient peds' event responses with the game's data (ped_combat.json "relationships" and the
## models' rel_group from relationships.dat / peds.ymt; reactions.json from events.meta):
##   * the relationship groups and relations read as the file has them (a hillbilly likes hillbillies; civilians are
##     neutral to each other and to the player);
##   * a shot fired by a fighting hillbilly is not the player's: the other hillbillies (friendly with the shooter:
##     DEFAULT_RESPONSE_SHOT_FIRED is InvalidIfFriendlyWithTarget) do not respond, and nobody takes up the fight
##     against the player because of it (before: every hillbilly within SHOT_HEAR_M joined, and their shots pulled in
##     the next ring); civilians flee from it;
##   * the player's own shot still makes the hillbillies fight (their bravery's ThreatResponse weights: Fight 1.0);
##   * a ped knocked down by a traffic car (EVENT_DAMAGE by the car) does not fight the player;
##   * a Lost biker seeing a fellow Lost killed by the player takes up the fight (GANG_RESPONSE_SEEN_PED_KILLED:
##     ValidOnlyIfFriendlyWithTarget -> RESPONSE_TASK_COMBAT; that decision never applied before).
## Skips when the data is not exported. Run: Godot --headless --path . --script res://scripts/tests/test_ped_relationships.gd

var fails := 0
var pop: Node   ## PedPopulation (loaded at run time: its compile chain reaches the Game autoload)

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
	pop.add_child(p)
	if p.setup(model, "peds/%s/0" % model, model.begins_with("a_f_"), ""):
		p.play("loco", "", "idle", 0.0)
	else:
		p.model = model   # (a model exported as merged parts only: a bare ped, enough for the decisions)
	p.global_position = at
	pop.peds.append(p)
	return p

func _reset(peds: Array) -> void:
	var pc := PedCombat.of(pop)
	var pr := PedReactions.of(pop)
	for p in peds:
		pc.fighters.erase(p)
		pr.active.erase(p)
		(p as AmbientPed).set_meta("qc_fights", false)
		(p as AmbientPed).state = AmbientPed.WANDER

func _run() -> void:
	var have := PedCombat.exists() and PedReactions.exists() and PedCombat.doc().has("relationships")
	for m in ["a_m_m_hillbilly_01", "a_m_y_business_01", "g_m_y_lost_01"]:
		have = have and DirAccess.dir_exists_absolute("res://gamedata/peds/" + m)
	if not have:
		print("skip  (ped / relationship data not exported: converter/ped_combat.py)")
		quit(0)
		return
	pop = load("res://scripts/population/ped_population.gd").new()
	pop.name = "Peds"
	pop.set("data", load("res://scripts/population/pop_data.gd").new())
	root.add_child(pop)
	var pc := PedCombat.of(pop)
	var pr := PedReactions.of(pop)
	await process_frame
	pc.set_process(false)
	pr.set_process(false)
	# the data
	check(PedReactions.rel_group(null) == "PLAYER", "the player's group is PLAYER")
	var hb := _spawn("a_m_m_hillbilly_01", Vector3(0, 0, -20))
	check(PedReactions.rel_group(hb) == "AMBIENT_GANG_HILLBILLY", "a_m_m_hillbilly_01 is AMBIENT_GANG_HILLBILLY (%s)" % PedReactions.rel_group(hb))
	check(PedReactions.friendly("AMBIENT_GANG_HILLBILLY", "AMBIENT_GANG_HILLBILLY"), "hillbillies like hillbillies")
	check(not PedReactions.friendly("CIVMALE", "CIVMALE"), "civilians are neutral to each other (the file's Respect lines are commented out)")
	check(PedReactions.relation("AMBIENT_GANG_HILLBILLY", "PLAYER") == "Neutral", "hillbillies are neutral to the player")
	# a fighting hillbilly's shot: the others stay out of it
	var shooter := hb
	var others: Array = []
	for i in 4:
		others.append(_spawn("a_m_m_hillbilly_01", Vector3(6.0 * (i - 1.5), 0, -32)))
	var civ := _spawn("a_m_y_business_01", Vector3(4, 0, -26))
	var all: Array = others + [civ, shooter]
	pc.engage(shooter)
	var fights0 := int(pc.stats["fights"])
	var player_pos := Vector3.ZERO
	for k in 5:
		var muzzle := shooter.global_position + Vector3.UP * 1.4
		pr.shot(muzzle, (player_pos - muzzle).normalized(), player_pos, false, shooter, shooter)
	var joined := 0
	for o in others:
		if pc.is_fighting(o):
			joined += 1
	check(joined == 0 and int(pc.stats["fights"]) == fights0, "a hillbilly's own shots pull no other hillbilly into the fight (%d joined)" % joined)
	var civ_task := int((pr.active.get(civ, {}) as Dictionary).get("task", -1))
	check(civ_task == PedReactions.Task.FLEE, "a civilian flees from the hillbilly's shots (task %d)" % civ_task)
	check(not pc.is_fighting(civ), "the civilian does not turn on the player because of them")
	# the player's own shot
	_reset(all)
	var muzzle_p := player_pos + Vector3.UP * 1.4
	pr.shot(muzzle_p, Vector3.FORWARD, muzzle_p + Vector3.FORWARD * 100.0, false)
	var fighting := 0
	for o in others:
		if pc.is_fighting(o):
			fighting += 1
	check(fighting == others.size(), "the player's shot: the hillbillies fight (their bravery's Fight 1.0; %d of %d)" % [fighting, others.size()])
	# knocked down by a traffic car
	_reset(all)
	var car := Node3D.new()
	root.add_child(car)
	car.global_position = Vector3(1, 0, -32)
	pr.ped_hit(others[0], car.global_position, false, car)
	check(not pc.is_fighting(others[0]), "a hillbilly knocked down by a traffic car does not fight the player")
	pr.ped_hit(others[1], player_pos, false)
	check(pc.is_fighting(others[1]), "one the player hurts does (EVENT_DAMAGE -> RESPONSE_TASK_COMBAT)")
	# a Lost biker sees a fellow Lost killed by the player
	_reset(all)
	var lost_a := _spawn("g_m_y_lost_01", Vector3(-10, 0, -40))
	var lost_b := _spawn("g_m_y_lost_01", Vector3(-12, 0, -44))
	lost_a.set_meta("qc_dead", true)
	pr.ped_hit(lost_a, player_pos, true)
	check(pc.is_fighting(lost_b), "a Lost biker whose fellow is killed by the player fights (GANG ValidOnlyIfFriendlyWithTarget)")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
