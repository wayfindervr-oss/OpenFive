extends RefCounted
## The World menu's headless cases, run by test_world_menu.gd once the autoloads are up (the combat and vehicle
## scripts this pulls in need the Game autoload to compile).

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

class StubUi extends Node:
	var player: Node3D
	var pause_open := false
	var save_open := false
	var frontend_open := false

class StubWeather extends RefCounted:
	var forced := ""
	var snowpass := false
	var frozen := false
	var minutes_per_second := 0.5
	var _hour := 14
	var calls: Array = []
	func set_weather(n: String, m := -1.0) -> void:
		forced = n
		calls.append(["set", n, m])
	func use_cycle() -> void:
		forced = ""
		calls.append(["cycle"])
	func set_time(h: int, _m: int) -> void:
		_hour = h
	func hour() -> float:
		return float(_hour)
	func set_snowpass(on: bool) -> void:
		snowpass = on

class StubHost extends Node:
	var cheat_input := CheatInput.new()
	var weather_release_at := 100.0
	var stats := {}
	var player_model := "player_zero"
	var paused := false
	var weather: Object
	func set_clock(h: int, m: int, _s: int) -> void:
		weather.set_time(h, m)
	func pause_clock(on: bool) -> void:
		paused = on
	func player_stats() -> Dictionary:
		return {}

class StubWeapons extends Node:
	var all_weapons: Array = ["WEAPON_PISTOL", "WEAPON_SMG"]
	var weapons: Array = []
	var ammo := {}
	var held: Variant = null
	var cash := 100
	var health: PlayerHealth
	var wanted: Wanted
	var dispatch: Node
	var given: Array = []
	func owns(w: String) -> bool:
		return w in weapons
	func give_weapon(w: String) -> void:
		weapons.append(w)
		given.append(w)
	func add_ammo(w: String, n: int) -> void:
		ammo[w] = int(ammo.get(w, 0)) + n

class StubDispatch extends Node:
	var units: Array = []

class StubDriver extends Node:
	var current: Node3D = null
	var vehicles: Array[GtaVehicle] = []
	func add_vehicle(v: GtaVehicle) -> void:
		vehicles.append(v)

class StubPop extends Node:
	var density := 0.7
	var peds := StubDensity.new()
	var traffic := StubDensity.new()

class StubDensity extends Node:
	var density := 1.0

class StubWorld extends Node:
	var to: Vector3 = Vector3.INF
	func teleport_to(at: Vector3, _yaw := 0.0) -> void:
		to = at

func _key(menu: WorldMenu, k: Key) -> void:
	var e := InputEventKey.new()
	e.keycode = k
	e.pressed = true
	menu._input(e)

var tree: SceneTree

func run(p_tree: SceneTree) -> int:
	tree = p_tree
	var root := tree.root
	var tmp := OS.get_user_data_dir().path_join("test_world_menu")
	DirAccess.make_dir_recursive_absolute(tmp)
	QuestPrefs.CFG_OVERRIDE = tmp.path_join("prefs.cfg")
	QuestPrefs.ARGS_OVERRIDE = tmp.path_join("args.txt")
	for f in [QuestPrefs.CFG_OVERRIDE, QuestPrefs.ARGS_OVERRIDE]:
		DirAccess.remove_absolute(f)

	# --- the scene: a stand-in GameUi under a main node, the player, the stand-ins of the world's systems
	var main := Node3D.new()
	main.name = "Main"
	root.add_child(main)
	var ui := StubUi.new()
	ui.name = "GameUi"
	var player := Node3D.new()
	player.name = "Player"
	main.add_child(player)
	ui.player = player
	main.add_child(ui)
	var menu := WorldMenu.attach(ui)
	var w := StubWeather.new()
	var host := StubHost.new()
	host.weather = w
	var pw := StubWeapons.new()
	pw.add_to_group("qc_player_weapons")
	pw.health = PlayerHealth.new()
	pw.wanted = Wanted.new()
	pw.dispatch = StubDispatch.new()
	main.add_child(pw)
	main.add_child(pw.dispatch)
	var drv := StubDriver.new()
	main.add_child(drv)
	var pop := StubPop.new()
	main.add_child(pop)
	var world := StubWorld.new()
	main.add_child(world)
	menu.refs = {"weather": w, "host": host, "weapons": pw, "driver": drv, "population": pop, "world": world,
		"spawn_parent": main}
	await tree.process_frame

	# --- Off: nothing reachable
	var prefs := QuestPrefs.get_prefs()
	check(prefs.get_value(QuestPrefs.PREF_WORLD_MENU) == 0, "pause row default Off")
	check(not WorldMenu.is_enabled(), "mode off by default")
	check(not menu.menu_button(), "Off: the left menu button is not taken (the pause menu gets it)")
	check(not menu.open_menu() and not menu.open, "Off: the menu does not open")
	_key(menu, KEY_F8)
	check(not menu.open, "Off: F8 does nothing")
	menu._process(0.1)
	check(menu.view == null and menu.screen == null, "Off: nothing is built or drawn")

	# --- the pause row
	prefs.set_value(QuestPrefs.PREF_WORLD_MENU, 1)
	check(WorldMenuMode.enabled and prefs.has_arg("--world-menu"), "row On: written as --world-menu, live")
	if PauseMenuXml.available():
		var pm := GfxPauseMenu.new()
		var row: Dictionary = {}
		for r in pm.page_rows("MENU_UNIQUE_ID_SETTINGS_DISPLAY"):
			if str(r["pref"]) == QuestPrefs.PREF_WORLD_MENU:
				row = r
		check(not row.is_empty() and row["label"] == "World menu" and (row["values"] as Array).size() == 2,
			"Display page: 'World menu' Off / On (%s)" % str(row.get("values", [])))
		pm.free()
	else:
		print("skip  pause row (pausemenu.xml not exported)")

	# --- opening: the combo, F8, captures
	check(WorldMenu.combo(0.9, 0.0) and not WorldMenu.combo(0.9, 0.9) and not WorldMenu.combo(0.2, 0.0),
		"combo: right grip held, left grip not (left grip + menu stays the travel menu)")
	check(not menu.menu_button() and not menu.open, "menu button without the right grip: not taken")
	check(WorldMenu.blocked_for("quest_bench", PackedStringArray()) and not WorldMenu.blocked_for("quest_bench",
		PackedStringArray(["--world-menu-check"])) and not WorldMenu.blocked_for("", PackedStringArray()),
		"captures never open it unless --world-menu-check")
	ui.pause_open = true
	check(not menu.open_menu(), "not over the pause menu")
	ui.pause_open = false
	_key(menu, KEY_F8)
	check(menu.open and FrontendState.open, "F8 opens it; the pad is the menu's (FrontendState)")
	check(menu.view != null and menu.screen != null, "the view is built on its screen")
	check(menu.menu_button() and not menu.open and not FrontendState.open, "the menu button closes it")
	check(menu.open_menu(), "open again")
	var root_rows: Array = menu.stack[-1]["rows"]
	check(root_rows.size() == 7, "root: Weather, Time of Day, Cheats, Player, Vehicles, Travel, World (%d)" % root_rows.size())
	if GfxText.raw_hash(0x5b3b4864, PackedStringArray(["dir_mnu"])) != "":
		check(str(root_rows[0]["label"]) == GfxText.raw_hash(0x5b3b4864, PackedStringArray(["dir_mnu"])),
			"row names are the game's text (Director Mode's Weather: %s)" % root_rows[0]["label"])
	await tree.process_frame   # (the view draws)

	# --- weather
	menu.input("accept")
	check(menu.stack[-1]["id"] == "weather", "Weather page")
	menu.input("right")
	var wk: Array = menu.selected()["keys"]
	check(w.forced == str(wk[1]) and w.calls[-1][2] == WorldMenu.WEATHER_TRANSITION_S * 0.5,
		"weather set and held over the transition (%s, %s game min)" % [w.forced, str(w.calls[-1])])
	check(host.weather_release_at == -1.0, "a weather cheat's pending release is dropped")
	menu.input("left")
	check(w.forced == "" and w.calls[-1][0] == "cycle", "back to the weather cycle")
	menu.input("down")
	menu.input("accept")
	check(w.snowpass, "snow on the ground")
	menu.input("back")

	# --- time
	menu.select("time")
	menu.input("accept")
	menu.input("right")
	check(w._hour == 15, "hour 14 -> 15 (%d)" % w._hour)
	menu.input("down")
	menu.input("accept")
	check(w.frozen and host.paused, "Freeze Time")
	menu.input("down")
	menu.input("right")
	check(is_equal_approx(w.minutes_per_second, 1.0), "time speed x2 (%.2f game min/s)" % w.minutes_per_second)
	menu.input("back")

	# --- cheats: entered as the PC console enters them
	menu.select("cheats")
	menu.input("accept")
	check((menu.stack[-1]["rows"] as Array).size() == WorldMenu.CHEATS.size(), "every cheat listed (%d)" % WorldMenu.CHEATS.size())
	menu.select("cheat", "PAINKILLER")
	menu.input("accept")
	host.cheat_input.update({})
	check(host.cheat_input.check_text(YscVm.joaat("PAINKILLER")), "PAINKILLER reaches cheat_controller's console check")
	menu.select("cheat", "BUZZOFF")
	menu.input("accept")
	host.cheat_input.update({})
	check(host.cheat_input.check_text(YscVm.joaat("BUZZOFF")), "BUZZOFF too")
	menu.input("back")
	menu.refs.erase("host")
	menu.select("cheats")
	menu.input("accept")
	check(not bool(menu.selected()["enabled"]), "no scripts: the cheat rows are disabled")
	menu.input("accept")
	check(menu.message != "", "and say so (%s)" % menu.message)
	menu.input("back")
	menu.refs["host"] = host

	# --- player
	menu.select("player")
	menu.input("accept")
	menu.select("invincible")
	menu.input("accept")
	check(pw.health.invincible and menu.invincible, "Invincibility on")
	pw.health.invincible = false   # (a cheat running out)
	menu._process(0.016)
	check(pw.health.invincible, "Invincibility holds")
	menu.select("all_weapons")
	menu.input("accept")
	check(pw.given == ["WEAPON_PISTOL", "WEAPON_SMG"] and PlayerAbilities.has_parachute, "all weapons given (%s)" % str(pw.given))
	pw.health.health = 120.0
	menu.select("heal")
	menu.input("accept")
	check(pw.health.health == PlayerHealth.MAX and pw.health.armour == 100.0, "health and armour full")
	menu.select("wanted")
	menu.input("right")
	menu.input("right")
	check(pw.wanted.level == 2, "wanted level set (2)")
	menu.select("never_wanted")
	menu.input("accept")
	check(pw.wanted.level == 0 and pw.wanted.max_level == 0, "never wanted: cleared, max 0")
	pw.wanted.set_level(3)
	menu._process(0.016)
	check(pw.wanted.level == 0, "never wanted holds")
	menu.input("accept")
	check(pw.wanted.max_level == 5, "never wanted off: max back to 5")
	menu.select("infinite_ammo")
	menu.input("accept")
	pw.weapons = ["WEAPON_PISTOL"]
	pw.ammo = {}
	menu._process(0.016)
	var pinfo := WeaponData.get_info("WEAPON_PISTOL")
	if int(pinfo.get("ammo_max", 0)) > 0:
		check(int(pw.ammo.get(str(pinfo.get("ammo", "WEAPON_PISTOL")), 0)) == int(pinfo["ammo_max"]), "infinite ammo tops the pool up")
	else:
		print("skip  infinite ammo pool (no weapons data)")
	menu.select("cash")
	menu.input("accept")
	check(pw.cash == 10100, "cash +$10,000 into the tracked wallet (%d)" % pw.cash)
	menu.input("back")

	# --- world
	menu.select("world")
	menu.input("accept")
	menu.select("ped_density")
	menu.input("left")
	check(is_equal_approx(pop.density, 0.6) and is_equal_approx(pop.peds.density, 0.6), "pedestrian density 70 -> 60 %")
	menu.select("veh_density")
	for i in 10:
		menu.input("left")
	check(is_equal_approx(pop.traffic.density, 0.0), "vehicle density to 0 %")
	menu.select("animals")
	menu.input("accept")
	check(not AmbientAnimals.enabled, "animals off")
	menu.select("police")
	menu.input("accept")
	check(menu.police_off and pw.wanted.police_ignore and pw.dispatch.process_mode == Node.PROCESS_MODE_DISABLED, "police off")
	menu.input("back")

	# --- travel
	menu.select("travel")
	menu.input("accept")
	check(not bool(menu.selected()["enabled"]), "no waypoint: the waypoint row is disabled (%s %s)" % [menu.stack[-1]["id"], str(menu.selected())])
	var zs := menu.zones()
	if zs.is_empty() or not FileAccess.file_exists("res://gamedata/audio/surfaces/1_-7.bin"):
		print("skip  zones (gamedata/ui/world_zones.json or the surfaces grid not present)")
	else:
		var leg: Dictionary = {}
		for z in zs:
			if z["label"] == "LEGSQU":
				leg = z
		check(not leg.is_empty() and menu.select("zone", leg), "Legion Square listed (%d zones)" % zs.size())
		menu.input("accept")
		check(world.to != Vector3.INF and not menu.open, "travel: the world's fast travel to %s, menu closed" % world.to)
		var g := NativesWorld_to_gta(world.to)
		var bx: Array = leg["boxes"][0]
		check(g.x >= float(bx[0]) - 1 and g.x <= float(bx[2]) + 1 and g.y >= float(bx[1]) - 1 and g.y <= float(bx[3]) + 1,
			"inside the zone's box (GTA %.0f, %.0f)" % [g.x, g.y])
		menu.open_menu()
	WorldMenu.waypoint = Vector2(200.0, -900.0)
	menu.stack = [menu._page("travel")]
	check(bool(menu.selected()["enabled"]), "a waypoint set: the row is enabled")
	WorldMenu.waypoint = Vector2(NAN, NAN)

	# --- vehicles
	var model := "tailgater"
	if not GtaVehicleModel.exists(model):
		print("skip  vehicles (gamedata/vehicles/%s not exported)" % model)
	else:
		menu.stack = [menu._page("vehicles")]
		check(not bool(menu.stack[-1]["rows"][1]["enabled"]), "on foot: Repair disabled")
		menu.input("accept")
		check(menu.stack[-1]["id"] == "classes" and (menu.stack[-1]["rows"] as Array).size() > 5,
			"spawn: the vehicle classes (%d)" % (menu.stack[-1]["rows"] as Array).size())
		check(menu.select("models", "VC_SEDAN"), "the Sedans class")
		menu.input("accept")
		check(menu.select("spawn", model), "%s listed as %s" % [model, menu.selected().get("label", "")])
		menu.input("accept")
		for i in 400:
			menu._process(0.016)
			if menu.spawned != null:
				break
		var v := menu.spawned
		check(v != null and v.is_inside_tree() and v.visible and drv.vehicles.has(v), "spawned over frames, given to the driver")
		if v != null:
			check(v.global_position.distance_to(player.global_position) > 4.0, "ahead of the player")
			drv.current = v
			v.body_health = 100.0
			v.engine_health = 50.0
			v.model.add_dent(Vector3.ZERO, 0.3, Vector3.FORWARD, 0.05)
			menu.stack = [menu._page("vehicles")]
			menu.select("repair")
			menu.input("accept")
			check(v.engine_health == 1000.0 and v.body_health > 900.0 and v.model.dent_count() == 0, "repair: health and dents back")
			menu.select("clean")
			menu.input("accept")
			check(menu.actions_log[-1][0] == "clean", "clean")
			check(not menu.travel_xy(0.0, 0.0) and menu.message != "", "travel refused in a vehicle")
			drv.current = null

	# --- Off again: released
	prefs.set_value(QuestPrefs.PREF_WORLD_MENU, 0)
	check(not WorldMenuMode.enabled and not menu.open and not prefs.has_arg("--world-menu"), "row Off: mode off, menu closed")
	check(not pw.health.invincible and not menu.invincible, "Off: invincibility released")
	check(AmbientAnimals.enabled and not pw.wanted.police_ignore and pw.dispatch.process_mode == Node.PROCESS_MODE_INHERIT,
		"Off: animals and police back")
	check(is_equal_approx(pop.density, 0.7) and is_equal_approx(pop.traffic.density, 1.0), "Off: densities back")
	check(not menu.open_menu(), "Off: nothing opens")

	return fails

static func NativesWorld_to_gta(p: Vector3) -> Vector3:
	var a: Array = preload("res://scripts/script_vm/natives/natives_world.gd").to_gta(p)
	return Vector3(a[0], a[1], a[2])
