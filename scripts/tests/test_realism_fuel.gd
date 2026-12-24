extends SceneTree
## Headless checks of the optional Realism: Fuel mode (scripts/realism; user-approved 2026-10-20, off by default):
##  * Off: nothing drains, the vehicle's fuel fields stay neutral, the dial shows the rest value, the engine runs;
##  * drain: full load and idle rates against RealismFuel.use_rate over a simulated minute;
##  * near empty: misfires cut the drive (fuel_feed 0); empty: the engine stops, no drive, no restart;
##  * refuel at a pump placement (gamedata/population/fuel_pumps.json, else a synthetic one): the car beside it
##    fills while the button is held, the free-roam wallet pays, the engine can start again;
##  * the pause row: default Off, On written as --realism-fuel and applied live, Off restores every vehicle;
##  * the Display page carries the row (when the game's pausemenu.xml is exported).
## Run: Godot --headless --path . --script res://scripts/tests/test_realism_fuel.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _car(tank_l: float) -> GtaVehicle:
	var v := GtaVehicle.new()
	v.model = GtaVehicleModel.new()
	v.model.manifest = {"type": "VEHICLE_TYPE_CAR", "handling": {"values": {"fPetrolTankVolume": tank_l}}}
	v.kind = "car"
	v.rider = true
	v.engine_on = true
	root.add_child(v)
	v.add_to_group(GtaVehicle.GROUP)   # (spawn() does it)
	v.set_physics_process(false)
	return v

func _run() -> void:
	var tmp := OS.get_user_data_dir().path_join("test_realism_fuel")
	DirAccess.make_dir_recursive_absolute(tmp)
	QuestPrefs.CFG_OVERRIDE = tmp.path_join("prefs.cfg")
	QuestPrefs.ARGS_OVERRIDE = tmp.path_join("args.txt")
	RealismWallet.CFG_OVERRIDE = tmp.path_join("wallet.cfg")
	for f in [QuestPrefs.CFG_OVERRIDE, QuestPrefs.ARGS_OVERRIDE, RealismWallet.CFG_OVERRIDE]:
		DirAccess.remove_absolute(f)
	RealismWallet.reset_cache()

	# --- Off: no change
	RealismFuel.enabled = false
	var v := _car(65.0)
	v.throttle = 1.0
	v.rev_frac = 1.0
	for i in 600:
		RealismFuel.tick(v, 0.1)
	check(v.fuel_tank == -1.0 and v.fuel_litres == -1.0 and v.fuel_feed == 1.0 and not v.fuel_empty, "Off: no fuel state, nothing drained")
	check(v.engine_running(), "Off: the engine runs")
	check(RealismFuel.dial_fuel(v, VehicleDials.REST_FUEL) == VehicleDials.REST_FUEL, "Off: the fuel needle at the rest value")
	check(not RealismFuel.low(v), "Off: no petrol lamp")
	check(QuestPrefs.get_prefs().get_value(QuestPrefs.PREF_REALISM_FUEL) == 0, "pause row default Off")

	# --- On: drain
	RealismFuel.set_enabled(true)
	RealismFuel.ensure(v, 1.0)
	check(is_equal_approx(v.fuel_tank, 65.0) and is_equal_approx(v.fuel_litres, 65.0), "tank from fPetrolTankVolume (65 l), full")
	var l0 := v.fuel_litres
	for i in 600:
		RealismFuel.tick(v, 0.1)
	var used := l0 - v.fuel_litres
	var want := RealismFuel.use_rate(65.0, 1.0, 1.0) * 60.0
	check(absf(used - want) < 0.01, "full load: %.3f l a minute (expected %.3f)" % [used, want])
	check(absf(want - 65.0 * (60.0 / RealismFuel.FULL_LOAD_S + 60.0 / RealismFuel.IDLE_S)) < 1e-4, "full-load rate = tank / FULL_LOAD_S + idle")
	v.throttle = 0.0
	v.rev_frac = 0.0
	l0 = v.fuel_litres
	for i in 600:
		RealismFuel.tick(v, 0.1)
	check(absf((l0 - v.fuel_litres) - 65.0 * 60.0 / RealismFuel.IDLE_S) < 0.002, "idle: %.4f l a minute" % (l0 - v.fuel_litres))
	v.engine_on = false
	v.rider = false
	l0 = v.fuel_litres
	RealismFuel.tick(v, 10.0)
	check(v.fuel_litres == l0, "engine off: no use")
	v.rider = true
	v.engine_on = true
	check(absf(RealismFuel.dial_fuel(v, VehicleDials.REST_FUEL) - v.fuel_litres / 65.0) < 1e-5, "On: the needle shows the level")

	# --- random level for a traffic car, kept by the vehicle
	var t := _car(80.0)
	RealismFuel.ensure(t)
	var lvl := t.fuel_litres / t.fuel_tank
	check(lvl >= RealismFuel.LEVEL_RANGE.x and lvl <= RealismFuel.LEVEL_RANGE.y, "traffic car: random level %.2f" % lvl)
	RealismFuel.ensure(t)
	check(is_equal_approx(t.fuel_litres / t.fuel_tank, lvl), "the vehicle keeps its level")
	var bike := _car(0.0)
	RealismFuel.ensure(bike)
	check(not RealismFuel.tracked(bike), "no tank (fPetrolTankVolume 0): not tracked")

	# --- near empty: misfires; then empty: cut-out
	v.throttle = 1.0
	v.rev_frac = 0.8
	v.fuel_litres = 65.0 * RealismFuel.SPUTTER_FRAC * 0.5
	var misfired := false
	var steps := 0
	while not v.fuel_empty and steps < 20000:
		RealismFuel.tick(v, 1.0 / 60.0)
		if v.fuel_feed == 0.0 and not v.fuel_empty:
			misfired = true
		steps += 1
	check(misfired, "near empty: misfires (the drive cut)")
	check(RealismFuel.low(v), "petrol lamp on when low")
	check(v.fuel_empty and v.fuel_litres == 0.0, "empty after %.1f s" % (steps / 60.0))
	check(not v.engine_running(), "empty: the engine stops")
	check(v._drive_force() == 0.0, "empty: no drive (coasting)")
	v.engine_on = true
	RealismFuel.tick(v, 0.1)
	check(not v.engine_running(), "empty: no restart")

	# --- refuel at a pump
	var pumps := RealismPumps.new()
	root.add_child(pumps)
	var n := 0
	if FileAccess.file_exists(RealismPumps.PUMPS_FILE):
		n = pumps.load_pumps()
	if n == 0:
		var f := FileAccess.open(tmp.path_join("pumps.json"), FileAccess.WRITE)
		f.store_string(JSON.stringify({"pumps": [[-70.0, -1760.0, 28.5, 50.0, "prop_gas_pump_1a"]]}))
		f.close()
		n = pumps.load_pumps(tmp.path_join("pumps.json"))
	check(n > 0, "pump placements loaded (%d)" % n)
	var pp: Vector3 = pumps.pumps[0]
	check(pumps.pump_at(pp + Vector3(30.0, 0.0, 0.0)) == -1, "30 m away: not at a pump")
	v.global_position = pp + Vector3(2.5, 0.3, 0.0)
	check(pumps.pump_at(v.global_position) >= 0, "beside the pump: at it")
	var cash0 := RealismWallet.cash(self)
	check(RealismWallet.source_name(self) == "free" and cash0 == RealismWallet.FREE_ROAM_START, "free-roam wallet: $%d" % cash0)
	pumps.step(v, 0.1, false)
	check(pumps.shown_text() == RealismPumps.PROMPT, "prompt shown: '%s'" % pumps.shown_text())
	var fill_s := 0.0
	while v.fuel_litres < v.fuel_tank - 0.001 and fill_s < 120.0:
		pumps.step(v, 0.1, true)
		fill_s += 0.1
	pumps.step(v, 0.1, false)
	check(absf(v.fuel_litres - 65.0) < 0.01, "filled to 65 l in %.1f s" % fill_s)
	check(not v.fuel_empty and v.engine_running(), "refuelled: the engine starts again")
	var paid := cash0 - RealismWallet.cash(self)
	check(absi(paid - roundi(65.0 * RealismPumps.PRICE_PER_L)) <= 1, "paid $%d for 65 l" % paid)
	var c := ConfigFile.new()
	check(c.load(RealismWallet.CFG_OVERRIDE) == OK and int(c.get_value("wallet", "cash", -1)) == cash0 - paid, "wallet saved")
	# a broke player cannot fill
	RealismWallet.spend(self, RealismWallet.cash(self))
	v.fuel_litres = 10.0
	for i in 30:
		pumps.step(v, 0.1, true)
	check(v.fuel_litres < 10.6 and pumps.shown_text() == RealismPumps.BROKE, "no money: no fuel ('%s')" % pumps.shown_text())

	# --- pause row: On / Off live; Off restores
	var prefs := QuestPrefs.get_prefs()
	prefs.set_value(QuestPrefs.PREF_REALISM_FUEL, 0)
	check(not RealismFuel.enabled and not prefs.has_arg("--realism-fuel"), "row Off: mode off")
	v.fuel_litres = 0.0
	v.fuel_empty = true
	v.fuel_feed = 0.0
	RealismFuel.enabled = true
	prefs.set_value(QuestPrefs.PREF_REALISM_FUEL, 0)
	RealismFuel.set_enabled(false)
	check(not v.fuel_empty and v.fuel_feed == 1.0 and v.engine_running(), "Off restores the vehicle (engine runs)")
	prefs.set_value(QuestPrefs.PREF_REALISM_FUEL, 1)
	check(RealismFuel.enabled and prefs.has_arg("--realism-fuel"), "row On: written as --realism-fuel, live")
	prefs.set_value(QuestPrefs.PREF_REALISM_FUEL, 0)
	check(not RealismFuel.enabled and not prefs.has_arg("--realism-fuel"), "row Off again")

	# --- the Display page row
	if PauseMenuXml.available():
		var pm := GfxPauseMenu.new()
		var rows: Array = pm.page_rows("MENU_UNIQUE_ID_SETTINGS_DISPLAY")
		var row: Dictionary = {}
		for r in rows:
			if str(r["pref"]) == QuestPrefs.PREF_REALISM_FUEL:
				row = r
		check(not row.is_empty() and row["label"] == "Realism: Fuel" and (row["values"] as Array).size() == 2, "Display page: 'Realism: Fuel' Off / On (%s)" % str(row.get("values", [])))
		pm.free()
	else:
		print("skip  pause row (pausemenu.xml not exported)")
	for i in 3:
		await process_frame
	quit(1 if fails > 0 else 0)
