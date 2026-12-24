extends SceneTree
## Doors (doors round 10-27; scripts/doors/door_system.gd) on a synthetic doors layer (no game data: the converter's
## layout, converter/doors.py): a hinged door in a wall, a sliding door, a player's garage door, each in a doorway.
## Checked: a walking capsule (the player's 0.3 m) pushes the hinged door open and walks through, the door swings
## back shut and latches; the merged copy is hidden while it is open (KnockList "doors"); a door the door system locks
## (ADD_DOOR_TO_SYSTEM + DOOR_SYSTEM_SET_DOOR_STATE through ScriptHost.doors) is a wall; the sliding door opens before
## the walker reaches it; the garage door opens for the player (AutoOpensForSPPlayerPedsOnly); the closest-door
## state natives' entry locks too; the costs.
## Run: Godot --headless --path . --script res://scripts/tests/test_doors.gd

const DIR := "user://qc_test_doors"
const DT := 1.0 / 72.0
const HASH_DOOR := 1001
const HASH_SLIDE := 1002
const HASH_GARAGE := 1003

var fails := 0
var ds: DoorSystem
var walker: CharacterBody3D
var host: Node
var cam: Camera3D

func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	if not cond:
		fails += 1

func _initialize() -> void:
	_run.call_deferred()

func _box(size: Vector3, at: Vector3) -> Dictionary:
	return {"kind": "box", "size": [size.x, size.y, size.z], "xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, at.x, at.y, at.z], "material": 0}

func _tuning(flags: Array, rate: float, latch: bool) -> Dictionary:
	return {"volume_offset": [0, 0, 0], "flags": flags, "radius_mod": 1.0, "rate": rate, "cos_threshold": -1.0,
		"close_taper": false, "use_box": false, "custom_box": false, "box": [[0, 0, 0], [0, 0, 0]],
		"breakable_by_vehicle": false, "breaking_impulse": 0.0, "latch": latch, "mass_mult": 1.0, "weapon_impulse": 1.0,
		"rot_limit": 0.0, "torque_vel_limit": 5.0, "rot_dir": "StdDoorOpenBothDir"}

func _doc(name: String, h: int, kind: String, lo: float, hi: float, y0: float, y1: float, tun: Dictionary) -> Dictionary:
	var w := hi - lo
	return {"name": name, "kind": "drawable", "mass": 40.0, "flags": (1 << 26) | (1 << 17), "hash": h,
		"children": [{"mass": 40.0, "group": 0, "shape": _box(Vector3(w, y1 - y0, 0.1), Vector3((lo + hi) * 0.5, (y0 + y1) * 0.5, 0.0))}],
		"groups": [], "meshes": {}, "tex": "", "layers": 0,
		"door": {"type": kind, "tuning_name": "test", "tuned": false, "tuning": tun,
			"panel": {"axis": "x", "lo": lo, "hi": hi, "far": hi if absf(hi) >= absf(lo) else lo, "length": w,
				"y": [y0, y1], "thick": [-0.05, 0.05], "kind": kind}}}

func _write_layer() -> void:
	DirAccess.make_dir_recursive_absolute(DIR + "/a")
	DirAccess.make_dir_recursive_absolute(DIR + "/t")
	var docs := [_doc("qc_door", HASH_DOOR, "standard", 0.0, 1.2, 0.0, 2.2, _tuning(["DelayDoorClosingForPlayer"], 0.5, true)),
		_doc("qc_slide", HASH_SLIDE, "slide_h", -1.2, 0.0, 0.0, 2.2, _tuning([], 2.0, false)),
		_doc("qc_garage", HASH_GARAGE, "garage", -1.5, 1.5, -1.25, 1.25, _tuning(["AutoOpensForSPPlayerPedsOnly"], 0.5, false))]
	var names: Array = []
	for d in docs:
		names.append(d["name"])
		var f := FileAccess.open("%s/a/%s.json" % [DIR, d["name"]], FileAccess.WRITE)
		f.store_string(JSON.stringify(d))
		f.close()
	var f := FileAccess.open(DIR + "/index.json", FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "tile": 128.0, "archetypes": names}))
	f.close()
	var rows := PackedFloat32Array()
	for p in [[0, Vector3(0, 0, 0)], [1, Vector3(20, 0, 0)], [2, Vector3(40, 1.25, 0)]]:
		rows.append_array(PackedFloat32Array([float(p[0]), 1, 0, 0, 0, 1, 0, 0, 0, 1, p[1].x, p[1].y, p[1].z, 1.0]))
	var t := FileAccess.open(DIR + "/t/0_0.bin", FileAccess.WRITE)
	t.store_buffer("QDR1".to_ascii_buffer())
	t.store_32(3)
	t.store_buffer(rows.to_byte_array())
	t.close()
	var m := FileAccess.open(DIR + "/meshes.bin", FileAccess.WRITE)
	m.store_buffer("QLM1".to_ascii_buffer())
	m.store_32(0)
	m.close()

func _static_box(size: Vector3, at: Vector3) -> void:
	var sb := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var b := BoxShape3D.new()
	b.size = size
	cs.shape = b
	sb.add_child(cs)
	root.add_child(sb)
	sb.global_position = at

## Walks the capsule from `from` toward `to` at 3.2 m/s for `secs`; returns [the last position, the door's largest q].
func _walk(from: Vector3, to: Vector3, secs: float, dr: DoorSystem.Door) -> Array:
	walker.global_position = from
	walker.velocity = Vector3.ZERO
	var qmax := 0.0
	var hid := 0
	for i in int(secs / DT):
		var dir := to - walker.global_position
		dir.y = 0.0
		var v := dir.normalized() * 3.2 if dir.length() > 0.1 else Vector3.ZERO
		walker.velocity = Vector3(v.x, walker.velocity.y - 9.8 * DT if not walker.is_on_floor() else 0.0, v.z)
		walker.move_and_slide()
		cam.global_position = walker.global_position + Vector3(0, 1.65, 0)
		await physics_frame
		if dr != null:
			qmax = maxf(qmax, absf(dr.q))
			if KnockList.points(&"doors").size() > 0:
				hid += 1
	return [walker.global_position, qmax, hid]

func _run() -> void:
	physics_ticks_per_second_set()
	_write_layer()
	cam = Camera3D.new()
	root.add_child(cam)
	cam.current = true
	_static_box(Vector3(200, 1, 200), Vector3(0, -0.5, 0))
	# walls with the doorways (x 0..1.2 at the hinged door, -1.2..0 at the sliding one, -1.5..1.5 at the garage)
	_static_box(Vector3(5, 3, 0.2), Vector3(-2.6, 1.5, 0))
	_static_box(Vector3(5, 3, 0.2), Vector3(3.8, 1.5, 0))
	_static_box(Vector3(5, 3, 0.2), Vector3(20 - 3.8, 1.5, 0))
	_static_box(Vector3(5, 3, 0.2), Vector3(20 + 2.6, 1.5, 0))
	walker = CharacterBody3D.new()
	var cs := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.3
	cap.height = 1.8
	cs.shape = cap
	cs.position.y = 0.9
	walker.add_child(cs)
	root.add_child(walker)
	walker.global_position = Vector3(0.6, 0.05, 3.0)
	var gs := GDScript.new()
	gs.source_code = "extends Node\nvar doors := {}\n"
	gs.reload()
	host = Node.new()
	host.set_script(gs)
	host.name = "ScriptHost"
	root.add_child(host)
	ds = DoorSystem.new()
	ds.root = DIR
	ds.camera = cam
	ds.player = walker
	ds.host = host
	root.add_child(ds)
	cam.global_position = Vector3(0.6, 1.7, 3.0)
	for i in 120:
		await process_frame
		if ds.live_count() >= 3:
			break
	check(ds.live_count() == 3, "doors: the three doors stream in and go live (%d live, %d doors)" % [ds.live_count(), int(ds.stats["doors"])])
	var door: DoorSystem.Door = ds.doors_of("qc_door")[0] if not ds.doors_of("qc_door").is_empty() else null
	var slide: DoorSystem.Door = ds.doors_of("qc_slide")[0] if not ds.doors_of("qc_slide").is_empty() else null
	var garage: DoorSystem.Door = ds.doors_of("qc_garage")[0] if not ds.doors_of("qc_garage").is_empty() else null
	if door == null or slide == null or garage == null:
		check(false, "doors: the test doors exist")
		quit(1)
		return
	# 1. the hinged door: pushed open, walked through
	var t0 := Time.get_ticks_usec()
	var r: Array = await _walk(Vector3(0.6, 0.05, 3.0), Vector3(0.6, 0.05, -3.0), 3.0, door)
	var p: Vector3 = r[0]
	check(p.z < -1.5, "hinged: the walker passes the door (z %.2f)" % p.z)
	check(float(r[1]) > 0.6, "hinged: the door swings open (%.0f deg)" % rad_to_deg(float(r[1])))
	check(int(r[2]) > 0, "hinged: the merged copy is hidden while it is open (%d steps)" % int(r[2]))
	print("     hinged: %.0f deg open at most, step worst %.3f ms" % [rad_to_deg(float(r[1])), float(ds.stats["step_us_max"]) / 1000.0])
	# it swings back and latches (the delay for the player, then the spring)
	walker.global_position = Vector3(0.6, 0.05, -4.0)
	for i in int(6.0 / DT):
		await physics_frame
	check(absf(door.q) < 0.01, "hinged: back shut and latched (%.1f deg)" % rad_to_deg(door.q))
	check(KnockList.points(&"doors").is_empty(), "hinged: shut, the merged copy draws again")
	# 2. locked by the door system (ScriptHost.doors as ADD_DOOR_TO_SYSTEM / DOOR_SYSTEM_SET_DOOR_STATE leave it)
	host.doors[77] = {"model": HASH_DOOR, "pos": [0.0, 0.0, 0.0], "state": 1, "ratio": 0.0}
	await create_timer(0.6).timeout   # (the door system checks every 0.25 s)
	check(door.locked, "locked: the registered door is matched and locked (matched %d)" % int(ds.stats["matched"]))
	r = await _walk(Vector3(0.6, 0.05, 3.0), Vector3(0.6, 0.05, -3.0), 2.5, door)
	p = r[0]
	check(p.z > 0.2 and float(r[1]) < 0.01, "locked: a wall (the walker stops at z %.2f, door %.1f deg)" % [p.z, rad_to_deg(float(r[1]))])
	# a locked door held ajar (DOOR_SYSTEM_SET_OPEN_RATIO with the lock)
	host.doors[77]["ratio"] = 0.5
	await create_timer(1.0).timeout
	check(absf(door.q - deg_to_rad(45.0)) < 0.05, "locked: held at open ratio 0.5 (%.0f deg)" % rad_to_deg(door.q))
	host.doors.erase(77)
	await create_timer(0.6).timeout   # (the door system checks every 0.25 s)
	check(not door.locked, "unlocked: the entry removed (REMOVE_DOOR_FROM_SYSTEM)")
	# the closest-door natives' entry (SET_STATE_OF_CLOSEST_DOOR_OF_TYPE)
	host.doors["closest:1001:0,0,0"] = {"model": HASH_DOOR, "pos": [0.2, 0.1, 0.0], "state": 1, "ratio": 0.0}
	await create_timer(0.6).timeout   # (the door system checks every 0.25 s)
	check(door.locked, "closest-door state: locks the door near its position")
	host.doors.erase("closest:1001:0,0,0")
	await create_timer(0.6).timeout   # (the door system checks every 0.25 s)
	# 2b. a door that opens before its own mesh is read (12-23: 1.5 s in one frame on the headset): it opens, its
	# merged copy stays, no step waits; it draws itself once the read is in
	var sdoc: Dictionary = ds._arch[slide.arch]
	DoorSystem.OLD_DOOR_WAIT = OS.get_environment("QC_OLD_DOOR_WAIT") == "1"   # (as a --script run its static is not read)
	var tri := []
	tri.resize(Mesh.ARRAY_MAX)
	tri[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	var c1 := PackedByteArray()
	c1.resize(12)
	tri[Mesh.ARRAY_CUSTOM1] = c1
	ds._offsets["qc_late"] = 0
	sdoc["meshes"] = {"0": "qc_late"}
	if slide.visual != null:
		slide.visual.free()
		slide.visual = null
	sdoc["_arr_box"] = {"arrays": {"qc_late": tri}}
	sdoc["_arr_task"] = WorkerThreadPool.add_task(func() -> void: OS.delay_msec(3000))
	ds.stats["step_us_max"] = 0
	r = await _walk(Vector3(19.4, 0.05, 4.0), Vector3(19.4, 0.05, 1.0), 1.2, slide)
	var early := not WorkerThreadPool.is_task_completed(int(sdoc.get("_arr_task", -1))) if sdoc.has("_arr_task") else false
	check(early and float(r[1]) > 0.3 and not slide.knocked and slide.visual == null, "late mesh: the door opens (%.2f) under its merged copy" % float(r[1]))
	check(int(ds.stats["step_us_max"]) < 100000, "late mesh: no step waits for the read (worst %.1f ms)" % (float(ds.stats["step_us_max"]) / 1000.0))
	for i in int(5.0 / DT):
		await physics_frame
		if slide.knocked:
			break
	check(slide.visual != null and slide.visual.get_child_count() == 1 and slide.knocked and slide.q > 0.9, "late mesh: drawn by itself once the read is in")
	walker.global_position = Vector3(19.4, 0.05, -12.0)
	for i in int(2.0 / DT):
		await physics_frame
	# 3. the sliding door: opens as the walker comes, the walker passes
	r = await _walk(Vector3(19.4, 0.05, 4.0), Vector3(19.4, 0.05, -3.0), 3.5, slide)
	p = r[0]
	check(float(r[1]) > 0.95 and p.z < -1.5, "sliding: opens for the walker (%.2f) who passes (z %.2f)" % [float(r[1]), p.z])
	walker.global_position = Vector3(19.4, 0.05, -12.0)
	for i in int(2.0 / DT):
		await physics_frame
	check(slide.q < 0.01, "sliding: shut again once nobody is near (%.2f)" % slide.q)
	# 4. the garage: the player's own (AutoOpensForSPPlayerPedsOnly)
	r = await _walk(Vector3(40.0, 0.05, 6.0), Vector3(40.0, 0.05, 2.2), 3.5, garage)
	check(float(r[1]) > 0.95, "garage: opens for the player (%.2f)" % float(r[1]))
	var gx: Transform3D = garage.body.global_transform
	check(gx.basis.y.dot(Vector3.UP) < 0.2, "garage: up under the roof (panel tilt %.2f)" % gx.basis.y.dot(Vector3.UP))
	# far away: no live bodies left
	cam.global_position = Vector3(500, 1.7, 500)
	walker.global_position = Vector3(500, 0.05, 500)
	await create_timer(0.6).timeout   # (the door system checks every 0.25 s)
	check(ds.live_count() == 0, "far: no live doors (%d)" % ds.live_count())
	print("     doors: pushes %d, worst physics step %.3f ms, %.1f s" % [int(ds.stats["pushes"]), float(ds.stats["step_us_max"]) / 1000.0, (Time.get_ticks_usec() - t0) / 1e6])
	print("doors: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func physics_ticks_per_second_set() -> void:
	Engine.physics_ticks_per_second = 72
