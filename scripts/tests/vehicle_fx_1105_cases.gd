extends Node
## Vehicle effects round (11-05): headless checks of the sirens' lamps / rotation / spot and the wheels' skid marks and
## tyre smoke (SirenLights, vehicle_wheel_fx.gd).
##   * synthetic: the sequencer steps, the head / tail lamp levels, a rotating beam's heading and its corona by the
##     camera's angle, the wheelfx ramps and rows, the slip of a locked / spinning / sliding wheel, the skid pool
##     (a ring of SKID_SEGMENTS, the track continuous along its wrap length);
##   * with the export (skipped without it): police3's tail lamps alternate (its settings), sheriff's rotating items
##     turn, a car on a flat floor (VFX group forced TARMAC) leaves marks and smokes in a handbrake turn and a
##     standing burnout, none in a straight cruise; the per-frame cost of the wheel effects.
## Run by test_vehicle_fx_1105.gd.

const WFX := preload("res://scripts/vehicles/vehicle_wheel_fx.gd")
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _seconds(s: float) -> void:
	for i in int(s * Engine.physics_ticks_per_second):
		await get_tree().physics_frame

func run() -> int:
	await get_tree().process_frame
	_synthetic_sirens()
	_synthetic_wheels()
	await _synthetic_pool()
	await _real_sirens()
	await _real_drive()
	return fails

func _synthetic_sirens() -> void:
	# 0x55555555 at 2 multiples: beat 0 (bit 31 = 0) off, beat 1 (bit 30 = 1) on for the first half of each half beat
	check(not SirenLights.seq_on(0x55555555, 2, 0.1), "sequencer: bit 31 of 0x55555555 is off at beat 0")
	check(SirenLights.seq_on(0x55555555, 2, 1.1) and not SirenLights.seq_on(0x55555555, 2, 1.3) and SirenLights.seq_on(0x55555555, 2, 1.6),
		"sequencer: beat 1 lit, two flashes (on 1.1, off 1.3, on 1.6)")
	var sl := SirenLights.new()
	sl.settings = {"sequencerBpm": 60, "timeMultiplier": 1.0, "lightInnerConeAngle": 10.0, "lightOuterConeAngle": 70.0}
	sl.lamp_seq = [[0, 1], [0, 1], [0x55555555, 2], [0xAAAAAAAA, 2]]
	var a := sl.lamp_levels(0.1, true)    # beat 0: right tail (0xAAAAAAAA bit 31 on), left off
	var b := sl.lamp_levels(1.1, true)    # beat 1: left on, right off
	var brake_n: float = SirenLights.VehicleLamps.BRAKE[1] / SirenLights.VehicleLamps.UNIT
	check(a.z == -1.0 and is_equal_approx(a.w, brake_n) and a.x == 0.0 and a.y == 0.0,
		"lamps: beat 0 the right tail lamp at the brake strength, the left dark, the head lamps their own (%s)" % a)
	check(is_equal_approx(b.z, brake_n) and b.w == -1.0, "lamps: beat 1 the left tail lamp (%s)" % b)
	check(not is_equal_approx(sl.lamp_levels(0.1, false).w, brake_n), "lamps: by day the day brake strength")
	sl.items = [{"rotate": true, "rseq": 0xFFFFFFFF, "rstart": 0.0, "rspeed": 0.5, "rdir": false, "rsync": true,
		"flash": false, "seq": 0, "mult": 1, "face": 0.0}]
	check(sl.lit(0, 3.3), "rotating, flash unset: lit by its rotation sequencer alone (flash sequencer 0)")
	# 60 bpm, 0.5 turns a beat: at t = 0.5 s a quarter turn to the left (+ = left)
	var ang := sl.beam_angle(0, 0.5)
	check(is_equal_approx(ang, PI * 0.5), "rotating: a quarter turn in half a beat at 0.5 turns a beat (%.3f)" % ang)
	var dl := SirenLights.beam_dir(PI * 0.5)
	check(dl.distance_to(Vector3(-1, 0, 0)) < 1e-4, "heading pi/2 points left (-X) (%s)" % dl)
	sl.items[0]["rdir"] = true
	check(is_equal_approx(sl.beam_angle(0, 0.5), -PI * 0.5), "rotating with direction set: the other way")
	var ahead := SirenLights.beam_dir(0.0)
	check(SirenLights.beam_factor(ahead, Vector3(0, 0, -10), 10.0, 70.0) == 1.0, "corona: full looking down the beam")
	check(SirenLights.beam_factor(ahead, Vector3(0, 0, 10), 10.0, 70.0) == 0.0, "corona: nothing from behind")
	var mid := SirenLights.beam_factor(ahead, Vector3(sin(deg_to_rad(40.0)), 0, -cos(deg_to_rad(40.0))), 10.0, 70.0)
	check(mid > 0.0 and mid < 1.0, "corona: part at 40 deg off the beam (%.2f)" % mid)
	sl.free()

func _synthetic_wheels() -> void:
	check(WFX._ramp(5.0, [3.0, 7.0]) == 0.5 and WFX._ramp(2.0, [3.0, 7.0]) == 0.0 and WFX._ramp(9.0, [3.0, 7.0]) == 1.0,
		"ramp: (x - min) / (max - min), clamped")
	check(WFX._ramp(5.0, [-1.0, -1.0]) == 0.0, "ramp: -1 = off")
	WFX._doc = {"tables": {"dry": {"TARMAC": {"slip": [3.0, 7.0]}, "GENERIC": {"slip": [-1.0, -1.0]}},
		"wet": {"TARMAC": {"slip": [2.0, 5.0]}}}, "material_groups": ["DEFAULT", "TARMAC"]}
	WFX._doc_loaded = true
	check(WFX.row("TARMAC", false)["slip"] == [3.0, 7.0] and WFX.row("TARMAC", true)["slip"] == [2.0, 5.0], "rows: dry / wet")
	check(WFX.row("NOPE", false)["slip"] == [-1.0, -1.0], "rows: an unknown group takes GENERIC")
	check(WFX.group_of(1) == "TARMAC" and WFX.group_of(99) == "GENERIC", "materials.dat row -> FX group")
	WFX._doc = {}
	WFX._doc_loaded = false
	# the slip of a stub car
	var car := RigidBody3D.new()
	var sc := GDScript.new()
	sc.source_code = "extends RigidBody3D\nvar handbrake := false\nvar brake := 0.0\nvar throttle := 0.0\nvar speed := 0.0\n"
	sc.reload()
	car.set_script(sc)
	get_tree().root.add_child(car)
	car.linear_velocity = Vector3(0, 0, -20)   # 20 m/s ahead
	car.set("speed", 20.0)
	var w := {"point": Vector3(0.8, 0, 1.4), "normal": Vector3.UP, "steer": 0.0, "front": false, "omega": 20.0 / 0.35, "radius": 0.35}
	check(WFX.wheel_slip(car, w, true).x < 0.01, "cruising: no slip")
	car.set("handbrake", true)
	check(absf(WFX.wheel_slip(car, w, true).x - 20.0) < 0.01, "handbrake: a locked rear wheel slips its whole speed")
	car.set("handbrake", false)
	car.set("brake", 1.0)
	check(absf(WFX.wheel_slip(car, w, true).x - 20.0 * WFX.BRAKE_LOCK_K) < 0.01, "full footbrake: BRAKE_LOCK_K of the speed")
	car.set("brake", 0.0)
	car.linear_velocity = Vector3(5, 0, -20)
	check(absf(WFX.wheel_slip(car, w, true).x - 5.0) < 0.01, "sliding 5 m/s sideways: 5 m/s")
	car.linear_velocity = Vector3.ZERO
	car.set("speed", 0.0)
	w["omega"] = 30.0
	var sp := WFX.wheel_slip(car, w, true)
	check(absf(sp.x - 10.5) < 0.01 and absf(sp.y - 10.5) < 0.01, "standing wheelspin: the tyre's surface speed, all spin (%s)" % sp)
	check(WFX.wheel_slip(car, w, false).x < 0.01, "an undriven wheel does not spin")
	w["omega"] = 0.0
	car.set("throttle", 1.0)
	car.set("brake", 1.0)
	check(absf(WFX.wheel_slip(car, w, true).y - WFX.BURNOUT_SPIN) < 0.01, "standing burnout (throttle + brake): BURNOUT_SPIN")
	car.free()

func _synthetic_pool() -> void:
	var img := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 1))
	WFX.texture_override = ImageTexture.create_from_image(img)
	var m: Node = WFX.new()
	get_tree().root.add_child(m)
	var dec := {"diffuse": "t", "cols": 8, "cell": [0, 0], "wrap_length": 1.0}
	var s := {"width": 0.25, "trail": false, "last": Vector3.ZERO, "vlen": 0.0, "alpha": 0.0}
	var n := WFX.SKID_SEGMENTS + 40
	var cds: Array = []
	for i in n + 1:
		var w := {"point": Vector3(0, 0, -i * 0.4), "normal": Vector3.UP}
		m._skid(s, w, 1.0, dec, Color.WHITE, null)
		if not m.last_emit.is_empty() and cds.size() < 3 and i > 0:
			cds.append(m.last_emit["cd"])
	var lay: Dictionary = m._layers["t"]
	var mm: MultiMesh = lay["mm"]
	check(int(m.stats["segments"]) == n, "skids: one segment every 0.4 m (%d of %d)" % [m.stats["segments"], n])
	check(mm.instance_count == WFX.SKID_SEGMENTS and mm.visible_instance_count == WFX.SKID_SEGMENTS and int(lay["next"]) == 40,
		"skids: the pool holds SKID_SEGMENTS (%d), the oldest reused (next %d)" % [mm.visible_instance_count, lay["next"]])
	var c0: Color = cds[0]
	var c1: Color = cds[1]
	check(absf(c1.r - (c0.r + c0.g)) < 1e-3 and absf(c0.g - 0.4) < 1e-3, "skids: the strip runs on along the track (v %.2f + %.2f -> %.2f)" % [c0.r, c0.g, c1.r])
	var xf: Transform3D = m.last_emit["xf"]
	check(absf(xf.basis.x.length() - 0.25) < 1e-4 and absf(xf.basis.z.length() - 0.4) < 1e-3 and xf.origin.y > 0.0,
		"skids: a segment is the tyre's width across, its step along, lifted off the road")
	m.queue_free()
	WFX.texture_override = null
	await get_tree().process_frame

func _real_sirens() -> void:
	if not FileAccess.file_exists("res://gamedata/vehicles/police3/vehicle.json") or not Wanted.exists():
		print("skip  sirens (vehicles / wanted.json not exported)")
		return
	var cam := Camera3D.new()
	get_tree().root.add_child(cam)
	cam.global_position = Vector3(0, 1.5, -9)
	for mdl in ["police3", "sheriff"]:
		var car: GtaVehicle = (load("res://scripts/vehicles/gta_vehicle.gd") as GDScript).new()
		get_tree().root.add_child(car)
		car.spawn(mdl)
		car.freeze = true
		car.global_position = Vector3(0, 0.5, 0)
		var sl := SirenLights.fit(car, mdl)
		check(sl != null, "%s: sirens fitted" % mdl)
		if sl == null:
			car.queue_free()
			continue
		var seen_l := false
		var seen_r := false
		var both := false
		var rot_g: Array = []
		var spot_on := 0
		for f in 120:
			await get_tree().process_frame
			var v := sl.lamp_flash
			seen_l = seen_l or v.z > 0.0
			seen_r = seen_r or v.w > 0.0
			both = both or (v.z > 0.0 and v.w > 0.0)
			for i in sl.items.size():
				if bool(sl.items[i].get("rotate", false)):
					rot_g.append(snappedf(sl.glow_now[i], 0.001))
			if sl._spot != null and sl._spot.visible:
				spot_on += 1
		check(seen_l and seen_r and not both, "%s: the tail lamps flash left and right in turn (never together)" % mdl)
		if mdl == "sheriff":
			var lo := 1e9
			var hi := -1.0
			for g in rot_g:
				lo = minf(lo, g)
				hi = maxf(hi, g)
			check(not rot_g.is_empty() and hi > 0.0 and lo < hi * 0.5, "sheriff: the rotating items' coronas sweep (%.3f..%.3f)" % [lo, hi])
		check(spot_on > 0, "%s: the spot light is used (%d of 120 frames)" % [mdl, spot_on])
		car.queue_free()
		await get_tree().process_frame
	cam.queue_free()

func _real_drive() -> void:
	var mdl := OS.get_environment("QC_TEST_MODEL") if OS.has_environment("QC_TEST_MODEL") else "tailgater"
	if not FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % mdl) or WFX.data().is_empty():
		print("skip  drive (vehicles / wheel_fx.json not exported)")
		return
	var d: Dictionary = WFX.data()
	var tar: Dictionary = WFX.row("TARMAC", false)
	check(tar.get("decal", [])[0] == 3010 and tar.get("fric_fx", [""])[0] == "wheel_fric_hard", "wheelfx.dat TARMAC: decal 3010, wheel_fric_hard")
	check(WFX.group_of((d["material_names"] as Array).find("TARMAC")) == "TARMAC", "materials.dat TARMAC -> its FX group")
	WFX.force_group = "TARMAC"
	var fl := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(600, 1, 600)
	cs.shape = box
	cs.position.y = -0.5
	fl.add_child(cs)
	get_tree().root.add_child(fl)
	var cam := Camera3D.new()
	get_tree().root.add_child(cam)
	var car: GtaVehicle = (load("res://scripts/vehicles/gta_vehicle.gd") as GDScript).new()
	get_tree().root.add_child(car)
	car.spawn(mdl)
	car.global_position = Vector3(0, 1.0, 0)
	await _seconds(1.0)
	var m: Node = WFX.of(car)
	await _seconds(2.0)   # (the tyre effects warm on PtfxLibrary's worker, as the world's do behind the loading screen)
	# cruise: throttle to ~15 m/s, then hold gently
	var cost := {"cruise": [], "turn": [], "burn": [], "start": []}
	var seg0 := int(m.stats["segments"])
	for k in 240:
		car.throttle = 0.6 if car.speed < 15.0 else 0.15
		cam.global_position = car.global_position + Vector3(6, 3, 6)
		await _frame(m, cost, "cruise")
	var cruise_seg := int(m.stats["segments"]) - seg0
	check(cruise_seg == 0, "cruising straight: no skid marks (%d)" % cruise_seg)
	# handbrake turn
	seg0 = int(m.stats["segments"])
	var fric0 := int(m.stats["fric_started"])
	for k in 90:
		car.throttle = 0.0
		car.steer = 1.0
		car.handbrake = true
		cam.global_position = car.global_position + Vector3(6, 3, 6)
		await _frame(m, cost, "turn")
	car.handbrake = false
	car.steer = 0.0
	var hb_seg := int(m.stats["segments"]) - seg0
	check(hb_seg > 10, "handbrake turn: skid marks (%d segments)" % hb_seg)
	check(int(m.stats["fric_started"]) > fric0, "handbrake turn: tyre smoke (wheel_fric_hard started %d)" % (int(m.stats["fric_started"]) - fric0))
	# stop, then a standing burnout: full throttle with the footbrake (the game's controls)
	for k in 180:
		car.brake = 1.0
		car.throttle = 0.0
		await get_tree().physics_frame
	var burn0 := int(m.stats["burn_started"])
	for k in 240:
		car.brake = 1.0
		car.throttle = 1.0
		cam.global_position = car.global_position + Vector3(6, 3, 6)
		await _frame(m, cost, "burn")
	check(int(m.stats["burn_started"]) > burn0, "standing burnout: wheel_burnout started (%d), rear tyre %.1f" % [int(m.stats["burn_started"]) - burn0,
		float(m.cars[0]["w"][2]["temp"]) if m.cars.size() > 0 else -1.0])
	for k in ["cruise", "turn", "burn", "start"]:
		var a: Array = cost[k]
		a.sort()
		if not a.is_empty():
			print("     wheel fx CPU, %s: mean %.0f us, p95 %d, max %d (%d frames)" % [k, a.reduce(func(s, x): return s + x, 0) / float(a.size()),
				a[int(a.size() * 0.95)], a[-1], a.size()])
	print("     PtfxManager %s" % PtfxManager.of(car).status())
	var steady: Array = cost["turn"] + cost["burn"]
	steady.sort()
	check(steady[int(steady.size() * 0.95)] < 1000, "the wheel effects' CPU a frame stays small (p95 %d us, effect starts aside)" % steady[int(steady.size() * 0.95)])
	WFX.force_group = ""
	car.queue_free()
	fl.queue_free()
	cam.queue_free()
	await get_tree().process_frame

## One physics frame; its wheel-effects time into cost[k], or cost["start"] when an effect started in it (the
## PtfxManager's first build of an effect's emitters).
func _frame(m: Node, cost: Dictionary, k: String) -> void:
	var s0 := int(m.stats["fric_started"]) + int(m.stats["burn_started"])
	await get_tree().physics_frame
	await get_tree().process_frame
	var started := int(m.stats["fric_started"]) + int(m.stats["burn_started"]) > s0
	(cost["start"] if started else cost[k]).append(int(m.stats["us"]))
