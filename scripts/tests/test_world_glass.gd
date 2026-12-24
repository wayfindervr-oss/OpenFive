extends SceneTree
## Glass round 11-03 (the headset report: stuck in a store, no grenade death, the police unable to shoot in): synthetic,
## no game data (a doors layer in the converter's layout, as test_doors.gd; an explosion row in explosion.ymt's fields).
## Checked:
##   * a drawable door's GLASS_SHOOT_THROUGH box (v_ilev_cs_door01's panes) is tagged "through": a bullet ray and a
##     sight ray pass it to the target behind; its frame stops them;
##   * a fragment door's glass group (v_ilev_247door's V_ILev_247DrGls: a non-root group with a 112 child) is a "pane":
##     a bullet (CombatHits.shoot) passes, breaks it (DamageHealth 1), the pane's collision goes, the door draws itself
##     (its merged copy knocked) without the pane's mesh;
##   * GLASS_BULLETPROOF stops a bullet but not sight;
##   * a blast: the player inside endRadius takes damageAtCentre..damageAtEdge through PlayerHealth (a grenade at the
##     feet kills: dead below 100), not behind a wall (occlusion), not when seated; a pane in reach shatters;
##   * the door: the player pushes a hinged door open past a ped standing on its far side (the player resolved after
##     the peds; the old order's walk is printed for comparison).
## Run: Godot --headless --path . --script res://scripts/tests/test_world_glass.gd

const DIR := "user://qc_test_world_glass"
const DT := 1.0 / 72.0
const H_CS := 2001
const H_FRAG := 2002
const H_PLAIN := 2003

var fails := 0
var ds   ## DoorSystem (the combat classes load at run time: their autoload references (Game) do not compile in a
         ## --script run before the tree is up)
var DS: GDScript
var WG: GDScript
var CH: GDScript
var CE: GDScript
var PH: GDScript
var KL: GDScript
var walker: CharacterBody3D
var cam: Camera3D
var peds_holder: Node

func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	if not cond:
		fails += 1

func _initialize() -> void:
	_run.call_deferred()

func _box(size: Vector3, at: Vector3, material: int) -> Dictionary:
	return {"kind": "box", "size": [size.x, size.y, size.z], "xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, at.x, at.y, at.z], "material": material}

func _tuning() -> Dictionary:
	return {"volume_offset": [0, 0, 0], "flags": ["DelayDoorClosingForPlayer"], "radius_mod": 1.0, "rate": 0.5,
		"cos_threshold": -1.0, "close_taper": false, "use_box": false, "custom_box": false, "box": [[0, 0, 0], [0, 0, 0]],
		"breakable_by_vehicle": false, "breaking_impulse": 0.0, "latch": false, "mass_mult": 1.0, "weapon_impulse": 1.0,
		"rot_limit": 0.0, "torque_vel_limit": 5.0, "rot_dir": "StdDoorOpenBothDir"}

## A door panel x 0..1.2, y 0..2.2: `children` its bound
func _doc(name: String, h: int, kind: String, children: Array, groups: Array) -> Dictionary:
	return {"name": name, "kind": kind, "mass": 40.0, "flags": (1 << 26) | (1 << 17), "hash": h, "children": children,
		"groups": groups, "meshes": {}, "tex": "", "layers": 0,
		"door": {"type": "standard", "tuning_name": "test", "tuned": false, "tuning": _tuning(),
			"panel": {"axis": "x", "lo": 0.0, "hi": 1.2, "far": 1.2, "length": 1.2, "y": [0.0, 2.2], "thick": [-0.05, 0.05], "kind": "standard"}}}

func _write_layer() -> void:
	DirAccess.make_dir_recursive_absolute(DIR + "/a")
	DirAccess.make_dir_recursive_absolute(DIR + "/t")
	# the clothes store's door: frame (56) + two shoot-through panes (112), one group (a drawable)
	var cs := _doc("qc_cs_door", H_CS, "drawable", [
		{"mass": 5.0, "group": 0, "shape": _box(Vector3(0.1, 2.2, 0.1), Vector3(0.05, 1.1, 0.0), 56)},
		{"mass": 5.0, "group": 0, "shape": _box(Vector3(0.1, 2.2, 0.1), Vector3(1.15, 1.1, 0.0), 56)},
		{"mass": 5.0, "group": 0, "shape": _box(Vector3(1.0, 2.0, 0.05), Vector3(0.6, 1.1, 0.0), 112)}],
		[{"name": "qc_cs_door", "parent": 255, "damage_health": 0.0}])
	# the 24/7's door: a fragment, the frame group 0 and the glass group 1 (parent 0, health 1)
	var frag := _doc("qc_247_door", H_FRAG, "frag", [
		{"mass": 5.0, "group": 0, "shape": _box(Vector3(0.1, 2.2, 0.1), Vector3(0.05, 1.1, 0.0), 55)},
		{"mass": 5.0, "group": 0, "shape": _box(Vector3(0.1, 2.2, 0.1), Vector3(1.15, 1.1, 0.0), 55)},
		{"mass": 5.0, "group": 1, "shape": _box(Vector3(1.0, 2.0, 0.04), Vector3(0.6, 1.1, 0.0), 112)}],
		[{"name": "frame", "parent": 255, "strength": 100.0, "damage_health": 1000.0},
		 {"name": "glass", "parent": 0, "strength": -1.0, "damage_health": 1.0}])
	var plain := _doc("qc_plain_door", H_PLAIN, "drawable", [
		{"mass": 40.0, "group": 0, "shape": _box(Vector3(1.2, 2.2, 0.1), Vector3(0.6, 1.1, 0.0), 0)}], [])
	var docs := [cs, frag, plain]
	var names: Array = []
	for d in docs:
		names.append(d["name"])
		var f := FileAccess.open("%s/a/%s.json" % [DIR, d["name"]], FileAccess.WRITE)
		f.store_string(JSON.stringify(d))
		f.close()
	var f := FileAccess.open(DIR + "/index.json", FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "tile": 128.0, "archetypes": names}))
	f.close()
	# placements: the cs door at x 0, the 24/7 door at x 10 and x 30 (the blast's), the plain door at x 20
	var rows := PackedFloat32Array()
	for p in [[0, Vector3(0, 0, 0)], [1, Vector3(10, 0, 0)], [2, Vector3(20, 0, 0)], [1, Vector3(30, 0, 0)]]:
		rows.append_array(PackedFloat32Array([float(p[0]), 1, 0, 0, 0, 1, 0, 0, 0, 1, p[1].x, p[1].y, p[1].z, 1.0]))
	var t := FileAccess.open(DIR + "/t/0_0.bin", FileAccess.WRITE)
	t.store_buffer("QDR1".to_ascii_buffer())
	t.store_32(4)
	t.store_buffer(rows.to_byte_array())
	t.close()
	var m := FileAccess.open(DIR + "/meshes.bin", FileAccess.WRITE)
	m.store_buffer("QLM1".to_ascii_buffer())
	m.store_32(0)
	m.close()

func _static_box(size: Vector3, at: Vector3, tag := "") -> StaticBody3D:
	var sb := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var b := BoxShape3D.new()
	b.size = size
	cs.shape = b
	if tag != "":
		cs.set_meta(&"qc_glass", tag)
	sb.add_child(cs)
	root.add_child(sb)
	sb.global_position = at
	return sb

func _ray(from: Vector3, to: Vector3, sight := false) -> Dictionary:
	var q := PhysicsRayQueryParameters3D.create(from, to)
	q.exclude = [walker.get_rid()]
	return WG.ray(walker.get_world_3d().direct_space_state, q, sight)

func _walk(from: Vector3, to: Vector3, secs: float) -> Vector3:
	walker.global_position = from
	walker.velocity = Vector3.ZERO
	for i in int(secs / DT):
		var dir := to - walker.global_position
		dir.y = 0.0
		var v := dir.normalized() * 3.2 if dir.length() > 0.1 else Vector3.ZERO
		walker.velocity = Vector3(v.x, 0.0, v.z)
		walker.move_and_slide()
		cam.global_position = walker.global_position + Vector3(0, 1.65, 0)
		await physics_frame
	return walker.global_position

func _run() -> void:
	await process_frame
	DS = load("res://scripts/doors/door_system.gd")
	WG = load("res://scripts/combat/world_glass.gd")
	CH = load("res://scripts/combat/combat_hits.gd")
	CE = load("res://scripts/combat/combat_explosion.gd")
	PH = load("res://scripts/combat/player_health.gd")
	KL = load("res://scripts/physics/knock_list.gd")
	_write_layer()
	cam = Camera3D.new()
	root.add_child(cam)
	cam.current = true
	_static_box(Vector3(200, 1, 200), Vector3(0, -0.5, 0))
	# walls around the doorways (x 0..1.2 at each door)
	for x in [0.0, 10.0, 20.0, 30.0]:
		_static_box(Vector3(4, 3, 0.2), Vector3(x - 2.0, 1.5, 0))
		_static_box(Vector3(4, 3, 0.2), Vector3(x + 3.2, 1.5, 0))
	walker = CharacterBody3D.new()
	var wcs := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.3
	cap.height = 1.8
	wcs.shape = cap
	wcs.position.y = 0.9
	walker.add_child(wcs)
	root.add_child(walker)
	walker.global_position = Vector3(0.6, 0.05, 6.0)
	var gs := GDScript.new()
	gs.source_code = "extends Node\nvar doors := {}\nvar peds\n"
	gs.reload()
	var host := Node.new()
	host.set_script(gs)
	host.name = "ScriptHost"
	root.add_child(host)
	# a population stand-in: population.peds.peds (DoorSystem's pushers)
	var pg := GDScript.new()
	pg.source_code = "extends Node\nvar peds: Array = []\n"
	pg.reload()
	peds_holder = Node.new()
	peds_holder.set_script(pg)
	root.add_child(peds_holder)
	var pop := Node.new()
	pop.set_script(gs)
	pop.set("peds", peds_holder)
	root.add_child(pop)
	ds = DS.new()
	ds.root = DIR
	ds.camera = cam
	ds.player = walker
	ds.host = host
	ds.population = pop
	root.add_child(ds)
	cam.global_position = Vector3(15, 1.7, 6.0)
	for i in 120:
		await process_frame
		if ds.live_count() >= 4:
			break
	check(ds.live_count() == 4, "doors: the four doors go live (%d)" % ds.live_count())
	var csd = ds.doors_of("qc_cs_door")[0]
	var frags: Array = ds.doors_of("qc_247_door")
	frags.sort_custom(func(a, b) -> bool: return a.xf.origin.x < b.xf.origin.x)
	var fd = frags[0]
	var fd2 = frags[1]
	await physics_frame
	# 1. shoot-through glass: bullets and sight pass the pane to a target behind, the frame stops them
	var target := _static_box(Vector3(3, 3, 0.2), Vector3(0.6, 1.5, -4.0))
	await physics_frame
	var r := _ray(Vector3(0.6, 1.2, 3.0), Vector3(0.6, 1.2, -6.0))
	check(not r.is_empty() and r["collider"] == target and (r.get("glass", []) as Array).size() == 1 and str(r["glass"][0]["kind"]) == "through",
		"through: a bullet ray passes the cs door's GLASS_SHOOT_THROUGH pane to the target (%s, glass %d)" % [str(r.get("collider")), (r.get("glass", []) as Array).size()])
	r = _ray(Vector3(0.05, 1.2, 3.0), Vector3(0.05, 1.2, -6.0))
	check(not r.is_empty() and r["collider"] == csd.body, "through: the door's frame stops it")
	r = _ray(Vector3(0.6, 1.2, 3.0), Vector3(0.6, 1.2, -3.0), true)
	check(r.is_empty(), "through: sight passes (the police see the player through the door glass)")
	target.queue_free()
	# 2. bulletproof glass: stops a bullet, not sight
	var proof := _static_box(Vector3(2, 2, 0.05), Vector3(50, 1.2, 0), "proof")
	await physics_frame
	r = _ray(Vector3(50, 1.2, 3.0), Vector3(50, 1.2, -3.0))
	check(not r.is_empty() and r["collider"] == proof, "proof: GLASS_BULLETPROOF stops a bullet")
	r = _ray(Vector3(50, 1.2, 3.0), Vector3(50, 1.2, -3.0), true)
	check(r.is_empty(), "proof: but not sight")
	# 3. a breakable pane: a bullet passes, breaks it
	var shooter := Node3D.new()
	root.add_child(shooter)
	shooter.global_position = Vector3(10.6, 1.2, 4.0)
	var info := {"damage": 26.0, "range": 60.0, "damage_falloff": [0.0, 0.0, 1.0], "fx": {}}
	var res: Dictionary = CH.shoot(shooter, Vector3(10.6, 1.2, 4.0), Vector3(0, 0, -1), info, [walker.get_rid()])
	check(int(res.get("glass", 0)) == 1, "pane: the bullet passed the 24/7 door's pane (glass %d, kind %s)" % [int(res.get("glass", 0)), str(res.get("kind"))])
	check(fd.broken.has(1), "pane: broken by the bullet (DamageHealth 1)")
	await physics_frame
	await physics_frame
	var left := 0
	for c in fd.body.get_children():
		if c is CollisionShape3D and str(c.get_meta(&"qc_glass", "")) == "pane":
			left += 1
	check(left == 0, "pane: its collision is gone (%d pane shapes left)" % left)
	r = _ray(Vector3(10.6, 1.2, 3.0), Vector3(10.6, 1.2, -3.0))
	check(r.is_empty() and (WG.last_passed as Array).is_empty(), "pane: the next ray meets nothing there")
	check(fd.knocked, "pane: the door draws itself (its merged copy knocked: %s)" % str(KL.points(&"doors")))
	# 4. a blast: the player, occlusion, the pane in reach
	var health = PH.new()
	health.flow_handles = true
	root.add_child(health)
	var pwg := GDScript.new()
	pwg.source_code = "extends Node3D\nvar player: Node3D\nvar health\n"
	pwg.reload()
	var pw := Node3D.new()
	pw.set_script(pwg)
	pw.set("player", walker)
	pw.set("health", health)
	root.add_child(pw)
	pw.add_to_group("qc_player_weapons")
	var grenade := {"damageAtCentre": 500.0, "damageAtEdge": 75.0, "endRadius": 5.0, "forceFactor": 0.0,
		"bNoOcclusion": false, "bDamageObjects": true, "fragDamage": 1500.0}
	walker.global_position = Vector3(60, 0.05, 5.0)
	await physics_frame
	# behind a wall: no damage
	_static_box(Vector3(6, 4, 0.3), Vector3(60, 1.5, 3.5))
	await physics_frame
	CE._damage(shooter, grenade, Vector3(60, 0.1, 2.0))
	check(health.health == PH.MAX and not health.dead, "blast: behind a wall the player is not hurt (%.0f)" % health.health)
	# ~4.9 m away in the open: damaged, alive (lerp 500 -> 75 at 4.88 / 5: ~85)
	CE._damage(shooter, grenade, Vector3(60, 0.1, 9.8))
	var hurt: float = PH.MAX - health.health
	check(hurt > 50.0 and not health.dead, "blast: 4.9 m away in the open the player takes %.0f (alive)" % hurt)
	health.health = PH.MAX
	# at the feet: dead (the player's own grenade)
	var died := [false]
	health.died.connect(func() -> void: died[0] = true)
	CE._damage(shooter, grenade, Vector3(60, 0.1, 5.3))
	check(health.dead and died[0], "blast: a grenade at the feet kills the player (health %.0f, died %s)" % [health.health, str(died[0])])
	# seated: left to the vehicle
	health.dead = false
	health.health = PH.MAX
	walker.set_meta("x", 1)
	var seat_gs := GDScript.new()
	seat_gs.source_code = "extends CharacterBody3D\nvar seated := true\n"
	seat_gs.reload()
	var seated := CharacterBody3D.new()
	seated.set_script(seat_gs)
	root.add_child(seated)
	seated.global_position = Vector3(70, 0.05, 5.0)
	pw.set("player", seated)
	CE._damage(shooter, grenade, Vector3(70, 0.1, 5.5))
	check(health.health == PH.MAX, "blast: a seated player is left to the vehicle (%.0f)" % health.health)
	pw.set("player", walker)
	# the second 24/7 door's pane within the blast shatters
	CE._damage(shooter, grenade, Vector3(30.6, 1.0, 2.0))
	check(fd2.broken.has(1), "blast: the 24/7 door's pane 2 m away shatters (glass_blast)")
	check(not csd.broken.has(0), "blast: the shoot-through door glass far away is untouched")
	# 5. the door: a ped standing just past the plain door does not hold it against the player
	var ped := Node3D.new()
	root.add_child(ped)
	ped.global_position = Vector3(20.9, 0.0, -0.75)
	(peds_holder.get("peds") as Array).append(ped)
	var p := await _walk(Vector3(20.3, 0.05, 3.0), Vector3(20.3, 0.05, -3.0), 3.0)
	check(p.z < -1.0, "door order: the walker pushes through past a ped on the far side (z %.2f)" % p.z)
	DS.OLD_DOOR_ORDER = true
	var pd = ds.doors_of("qc_plain_door")[0]
	walker.global_position = Vector3(20.3, 0.05, 6.0)
	for i in int(5.0 / DT):
		await physics_frame
	pd.q = 0.0
	pd.vel = 0.0
	var p2 := await _walk(Vector3(20.3, 0.05, 3.0), Vector3(20.3, 0.05, -3.0), 3.0)
	print("     (QC_OLD_DOOR_ORDER: the walker reached z %.2f)" % p2.z)
	DS.OLD_DOOR_ORDER = false
	print("world glass: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
