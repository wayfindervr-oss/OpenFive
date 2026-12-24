extends SceneTree
## The 11-06 playtest: a civilian in a fist fight with the player kept punching after the player opened fire. Checks
## PedCombat.armed_threat on real peds (gamedata/peds; skipped without them):
##   * a Salton local (combat info DEFAULT, no BF_CanFightArmedPedsWhenNotArmed; its bravery's ThreatResponseArmed
##     Fight 0 : Flee 1) fighting with its fists breaks off and flees when the player's gun is out and a gun event
##     reaches it (PedReactions._react: a shot heard, the gun aimed at it);
##   * with the player unarmed (or holding a melee weapon) it fights on;
##   * a hillbilly (GANG: armed Fight 1) and an officer (COP: BF_CanFightArmedPedsWhenNotArmed) keep fighting;
##   * QC_OLD_MELEE_STAYS=1 keeps the old behaviour (the fighter ignores the gun).
## Run: Godot --headless --path . --script res://scripts/tests/test_ped_melee_flee.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _spawn(model: String) -> AmbientPed:
	if not DirAccess.dir_exists_absolute("res://gamedata/population/peds/" + model):
		return null
	var p := AmbientPed.new()
	root.add_child(p)
	if not p.setup(model, "peds/%s/0" % model, false, ""):
		p.queue_free()
		return null
	p.set_lod(0)
	return p

func _fist_fight(pc: PedCombat, p: AmbientPed) -> void:
	pc.engage(p)
	var f: Dictionary = pc.fighters[p]
	f["mode"] = PedCombat.Mode.MELEE
	f["weapon"] = WeaponData.UNARMED

func _run() -> void:
	if not PedCombat.exists() or not DirAccess.dir_exists_absolute("res://gamedata/population/peds/a_m_m_salton_01"):
		print("skip  (ped data not exported)")
		quit(0)
		return
	var pc := PedCombat.new()
	pc.rng.seed = 7
	root.add_child(pc)
	PedCombat._instance = pc   # (PedReactions finds it through PedCombat.of)
	var shop := _spawn("a_m_m_salton_01")
	check(shop != null, "a Salton local loads")
	if shop == null:
		quit(1)
		return
	var ci := PedCombat.combat_info(shop.model)
	check(not (PedCombat.ARMED_FLAG in str(ci.get("BehaviourFlags", "")).split(" ")), "its combat info lacks %s" % PedCombat.ARMED_FLAG)
	_fist_fight(pc, shop)
	pc.player_weapon_override = WeaponData.UNARMED
	check(not pc.armed_threat(shop, Vector3.ZERO) and pc.is_fighting(shop), "the player unarmed: it fights on")
	pc.player_weapon_override = "WEAPON_BAT"
	check(not pc.armed_threat(shop, Vector3.ZERO) and pc.is_fighting(shop), "the player with a bat: it fights on")
	pc.player_weapon_override = "WEAPON_PISTOL"
	OS.set_environment("QC_OLD_MELEE_STAYS", "1")
	check(not pc.armed_threat(shop, Vector3.ZERO) and pc.is_fighting(shop), "QC_OLD_MELEE_STAYS=1: it ignores the gun (as before)")
	OS.set_environment("QC_OLD_MELEE_STAYS", "")
	check(pc.armed_threat(shop, Vector3(3, 0, 0)) and not pc.is_fighting(shop) and not bool(shop.get_meta("qc_fights", true)),
		"the player's gun: it breaks off the fist fight")
	if PedReactions.exists():
		var a: Dictionary = PedReactions.of(pc).active.get(shop, {})
		check(not a.is_empty() and int(a["task"]) == PedReactions.Task.FLEE, "and flees")
	# through PedReactions' events (the shot the player fires, the gun aimed at it)
	var shop2 := _spawn("a_m_m_salton_01")
	if shop2 != null and PedReactions.exists() and PedReactions.ready():
		_fist_fight(pc, shop2)
		PedReactions.of(pc)._react(shop2, "EVENT_SHOT_FIRED", Vector3(5, 0, 0))
		check(not pc.is_fighting(shop2), "a shot heard (EVENT_SHOT_FIRED from the player): it breaks off")
	else:
		print("skip  the event path (PedReactions' tables not warmed in this run)")
	var cop: Dictionary = (PedCombat.doc().get("combat_infos", {}) as Dictionary).get("COP", {})
	check(PedCombat.ARMED_FLAG in str(cop.get("BehaviourFlags", "")).split(" "), "the COP combat info carries %s (officers fight on)" % PedCombat.ARMED_FLAG)
	for m in ["a_m_m_hillbilly_01", "s_m_y_cop_01"]:
		var o := _spawn(m)
		if o == null:
			print("skip  %s (not exported)" % m)
			continue
		_fist_fight(pc, o)
		check(not pc.armed_threat(o, Vector3.ZERO) and pc.is_fighting(o), "%s (%s) fights on against the gun" % [m, PedCombat.model_info(m).get("combat_info", "")])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
