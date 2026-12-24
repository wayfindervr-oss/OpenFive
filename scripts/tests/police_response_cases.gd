extends Node
## The cases of test_police_response.gd (see there).

class FakePlayer extends StaticBody3D:
	var seated := false

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _types(pd: PoliceDispatch, level: int) -> Dictionary:
	var out := {}
	for s in pd.response(level):
		out[str(s["type"])] = int(s["peds"])
	return out

func run() -> int:
	if not Wanted.exists() or not PedCombat.exists() or not FileAccess.file_exists("res://gamedata/vehicles/polmav/vehicle.json"):
		print("skip  (wanted / ped combat / polmav data not exported)")
		return 0
	var scene := Node3D.new()
	get_tree().root.add_child(scene)
	get_tree().current_scene = scene
	var pd := PoliceDispatch.new()
	scene.add_child(pd)
	var player := FakePlayer.new()
	scene.add_child(player)
	var w := Wanted.new()
	w.process_mode = Node.PROCESS_MODE_DISABLED
	scene.add_child(w)
	pd.player = player
	pd.wanted = w
	await get_tree().process_frame
	for lv in [1, 2]:
		var t := _types(pd, lv)
		check(not t.has("DT_PoliceHelicopter") and not t.has("DT_SwatHelicopter"), "%d stars: no helicopter (%s)" % [lv, t])
	var t3 := _types(pd, 3)
	check(int(t3.get("DT_PoliceHelicopter", 0)) == 3, "3 stars: the police helicopter, 3 peds (%s)" % t3)
	var t4 := _types(pd, 4)
	check(int(t4.get("DT_SwatHelicopter", 0)) == 5 and int(t4.get("DT_SwatAutomobile", 0)) == 6, "4 stars: NOOSE cars and helicopter (%s)" % t4)
	var hs := pd.vehicle_set("POLICE_HELI_1", 0)
	check(hs == ["polmav", "s_m_y_swat_01"], "POLICE_HELI_1 is polmav + S_M_Y_Swat_01 (%s)" % [hs])
	check(pd.vehicle_set("POLICE_HELI_1", 2).is_empty(), "no helicopter on the army base (the set's empty ZoneType item)")
	var rng := RandomNumberGenerator.new()
	check(PedCombat.equip_gun("s_m_y_cop_01", rng) == "WEAPON_PISTOL", "a cop draws the pistol (LOADOUT_COP)")
	var sg := PedCombat.equip_gun("s_m_y_swat_01", rng)
	check(sg == "WEAPON_CARBINERIFLE", "NOOSE draw the carbine rifle (LOADOUT_SWAT EquipThisWeapon: %s)" % sg)
	check(PoliceDispatch.officer_clips(sg) == "weapons@rifle@hi@", "the carbine aims with the rifle clips")
	check(PedCombat.combat_info("s_m_y_swat_01").get("WeaponShootRateModifier") == 1.4, "NOOSE fire at their combat info's rate (SWAT 1.4)")
	check(is_equal_approx(pd.order_distance("DT_PoliceAutomobile"), 200.0), "on foot: units ordered from 200 m")
	player.seated = true
	check(is_equal_approx(pd.order_distance("DT_PoliceAutomobile"), 350.0), "driving: from 350 m (MinInVehicleOrderDistance)")
	player.seated = false
	# a helicopter at 3 stars
	w.level = 3
	w.seen = true
	w.last_seen = Vector3.ZERO
	var cam := Camera3D.new()
	scene.add_child(cam)
	cam.global_position = Vector3(0, 1.6, 0)
	cam.make_current()
	var ready := false
	var t0 := Time.get_ticks_msec()   # (time, not frames: headless frames take under 1 ms)
	while Time.get_ticks_msec() - t0 < 10000:
		if pd._unit_ready("polmav", "s_m_y_swat_01"):
			ready = true
			break
		await get_tree().process_frame
	check(ready, "the helicopter and its crew are prepared on the workers (%d ms)" % (Time.get_ticks_msec() - t0))
	check(HeldWeapon.models_ready(["models/w_ar_carbinerifle.glb"]), "their gun is read before they spawn")
	var u = pd._spawn_heli("polmav", "s_m_y_swat_01", 3, "DT_PoliceHelicopter")
	check(u != null, "a helicopter spawns")
	if u == null:
		return fails
	var start: Vector3 = u.car.global_position
	check(Vector2(start.x, start.z).length() > 150.0, "it starts at the order distance (%.0f m)" % Vector2(start.x, start.z).length())
	check(u.car.is_in_group("qc_police"), "the police see through it")
	check(u.crew.size() == 2 and str(u.crew[0]["weapon"]) == "WEAPON_CARBINERIFLE", "two shooters with carbines aboard (%s)" % [u.crew])
	var dt := 1.0 / 72.0
	for i in 72 * 25:
		pd._fly(u, dt)
		if i % 8 == 0:
			await get_tree().process_frame
	var p: Vector3 = u.car.global_position
	var r := Vector2(p.x, p.z).length()
	check(absf(r - PoliceDispatch.HELI_ORBIT_M) < 12.0, "it circles the last seen position (%.1f m out)" % r)
	check(p.y > PoliceDispatch.HELI_MIN_GROUND_M - 1.0 and p.y < PoliceDispatch.HELI_ALT_M + 10.0, "at its height (%.1f m up)" % p.y)
	check(int(pd.stats["shots"]) > 0, "its crew fires at the player (%d shots)" % int(pd.stats["shots"]))
	return fails
