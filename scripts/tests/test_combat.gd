extends SceneTree
## Headless checks of the combat round 1 runtime (needs gamedata/weapons from converter/weapons.py export;
## the data checks skip without it): the capsule ray test, the damage fall-off, a pistol's clip / cadence /
## reload from the game data, a shot into a wall and one into a ped (damage, death at the game's threshold).
## Run: Godot --headless --path . --script res://scripts/tests/test_combat.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	# capsule maths (no data needed)
	var t := CombatHits._ray_capsule(Vector3(0, 1, -5), Vector3(0, 0, 1), Vector3.ZERO, 0.3, 1.75)
	check(absf(t - 4.7) < 1e-3, "ray hits a ped capsule's side at 4.7 m (%.3f)" % t)
	t = CombatHits._ray_capsule(Vector3(0, 3, -5), Vector3(0, 0, 1), Vector3.ZERO, 0.3, 1.75)
	check(t < 0.0, "ray over the head misses")
	var info := {"damage": 30.0, "damage_falloff": [40.0, 120.0, 0.3]}
	check(is_equal_approx(CombatHits.damage_at(info, 10.0), 30.0), "full damage inside the fall-off start")
	check(is_equal_approx(CombatHits.damage_at(info, 120.0), 9.0), "x0.3 at the fall-off end")
	check(is_equal_approx(CombatHits.damage_at(info, 80.0), 19.5), "half way: x0.65")
	if not WeaponData.exists("WEAPON_PISTOL"):
		print("skip data checks: gamedata/weapons not exported")
		_done()
		return
	var pi := WeaponData.get_info("WEAPON_PISTOL")
	check(WeaponData.clip_size(pi) == 12 and is_equal_approx(float(pi["time_between_shots"]), 0.37), "pistol: clip 12, 0.37 s (weapons.meta)")
	var wall := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(10, 10, 0.5)
	cs.shape = box
	wall.add_child(cs)
	wall.position = Vector3(0, 0, -20)
	root.add_child(wall)
	var ped := Node3D.new()
	ped.add_to_group("qc_shootable_peds")
	ped.position = Vector3(3, 0, -10)
	root.add_child(ped)
	var w := HeldWeapon.new()
	root.add_child(w)
	check(w.setup("WEAPON_PISTOL"), "pistol model loads (glb + bones)")
	w.global_transform = Transform3D(Basis(), Vector3(0, 1.4, 0))
	await physics_frame
	await physics_frame
	var last := {"hit": {}}  # (a lambda captures locals by value: keep the result in a shared dictionary)
	w.fired_shot.connect(func(h: Dictionary) -> void: last["hit"] = h)
	check(w.fire(), "first shot fires")
	check(not w.fire(), "second shot within TimeBetweenShots does not")
	var hit: Dictionary = last["hit"]
	check(hit.get("kind", "") == "world" and absf(float(hit.get("distance", 0)) - 19.75) < 0.3, "shot hits the wall at ~19.75 m (%s)" % [hit.get("distance")])
	check(w.ammo_in_clip == 11, "clip 12 -> 11")
	# at the ped (aim along the ray to its chest)
	w.look_at(ped.global_position + Vector3(0, 1.2, 0), Vector3.UP)
	var shots := 0
	var killed := false
	for i in 12:
		await create_timer(0.4).timeout
		last["hit"] = {}
		if w.fire():
			shots += 1
			killed = killed or bool((last["hit"] as Dictionary).get("killed", false))
			if killed:
				break
	# 200 health, dead under 100: 26 (pistol) x 4 = 104 -> the 4th body shot kills
	check(killed and shots == 4, "pistol kills an ambient-health ped with the 4th body shot (%d shots)" % shots)
	check(ped.get_meta("qc_dead", false), "the ped is marked dead")
	# (a) all firearm classes: the generic arsenal, the game's reload, pooled ammo, default components
	var arms := WeaponData.firearms()
	var groups := {}
	for n in arms:
		groups[WeaponData.get_info(n)["group"]] = true
	check(groups.size() >= 6 and "WEAPON_SNIPERRIFLE" in arms and "WEAPON_MG" in arms, "firearms span %d groups (%d weapons)" % [groups.size(), arms.size()])
	check(absf(WeaponData.reload_seconds(pi) - 1.8333) < 0.01, "pistol reload = its first-person reload_aim clip (%.3f s)" % WeaponData.reload_seconds(pi))
	check("COMPONENT_PISTOL_CLIP_01" in w.components, "the pistol's default clip model is attached")
	var pool := {}
	var a := HeldWeapon.new()
	a.pool = pool
	root.add_child(a)
	a.setup("WEAPON_PISTOL")
	var b := HeldWeapon.new()
	b.pool = pool
	root.add_child(b)
	b.setup("WEAPON_COMBATPISTOL")
	a.ammo_reserve -= 10
	check(a.ammo_key == b.ammo_key and b.ammo_reserve == a.ammo_reserve, "pistols share the %s pool" % a.ammo_key)
	a.ammo_in_clip = 0
	a.start_reload()
	await create_timer(2.0).timeout
	check(a.ammo_in_clip == 12 and not a.reloading, "reload refills the clip after the clip's length")
	var s := HeldWeapon.new()
	root.add_child(s)
	check(s.setup("WEAPON_SNIPERRIFLE") and s.scope != null, "the sniper rifle carries its default scope (lens view)")
	_done()

func _done() -> void:
	print("%d failure(s)" % fails)
	quit(1 if fails else 0)
