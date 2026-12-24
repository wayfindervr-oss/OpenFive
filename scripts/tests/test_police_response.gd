extends SceneTree
## Combat round 10-27, the 10-26 playtest: "the cop response seems off". Headless checks of the dispatch against the
## game's dispatch.meta / loadouts.meta / combatbehaviour.meta (gamedata/weapons/wanted.json, ped_combat.json):
##   * the wanted responses run the helicopter services: none at 1-2 stars, DT_PoliceHelicopter (3 peds) from 3,
##     DT_SwatHelicopter (5) from 4, from POLICE_HELI_1 (polmav + S_M_Y_Swat_01);
##   * officers carry their loadout's gun: S_M_Y_Cop_01 the pistol, S_M_Y_Swat_01 the carbine rifle (EquipThisWeapon),
##     aimed with the rifle clip set;
##   * the order distance is the on-foot one on foot and MinInVehicleOrderDistance (350 m) while the player drives;
##   * a helicopter flies in from out of view, circles the last seen position about HELI_ORBIT_M out and HELI_ALT_M up,
##     and its crew fires at a player it can see.
## Skips when the data is not exported. Run: Godot --headless --path . --script res://scripts/tests/test_police_response.gd
## The cases live in police_response_cases.gd, loaded once the autoloads are in (the combat scripts they reach use the Game autoload,
## which a --script entry's own parse would not see yet; as test_world_physics.gd).

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	await process_frame
	var cases: Node = load("res://scripts/tests/police_response_cases.gd").new()
	root.add_child(cases)
	var fails: int = await cases.call("run")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
