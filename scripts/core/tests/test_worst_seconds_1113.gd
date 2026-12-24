extends SceneTree
## Worst seconds (11-13), headless, synthetic: the interiors' night portal rule (which lights reach an exterior portal,
## the masks it gives), the governor's mono lever re-read once SpaceWarp is off, the bench's GPU read.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_worst_seconds_1113.gd

var _fail := 0

func check(ok: bool, what: String) -> void:
	print("%s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_fail += 1

func _initialize() -> void:
	_run.call_deferred()

## A road tunnel along x: the interior's own axes are GTA's (x, y, z up); xf the identity, so a GTA local point
## (x, y, z) is the world point (x, z, -y). Portals to the outside at x = -64 and x = +64 (y -7..7, z -2..4), one
## inner portal between its two rooms at x = 0.
func _tunnel() -> Dictionary:
	var pl := []
	for x in [-64.0, 64.0]:
		pl.append({"from": 2, "to": 0, "flags": 0, "corners": [[x, 7.0, -2.0], [x, -7.0, -2.0], [x, -7.0, 4.0], [x, 7.0, 4.0]]})
	pl.append({"from": 2, "to": 1, "flags": 0, "corners": [[0.0, 7.0, -2.0], [0.0, -7.0, -2.0], [0.0, -7.0, 4.0], [0.0, 7.0, 4.0]]})
	return {"name": "t", "id": "t#0", "xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0], "portal_list": pl}

func _spot(world: Vector3, dir: Vector3, r: float, cone: float) -> Dictionary:
	return {"pos": [world.x, world.y, world.z], "dir": [dir.x, dir.y, dir.z], "type": 2, "falloff": r, "cone_outer": cone}

func _omni(world: Vector3, r: float) -> Dictionary:
	return {"pos": [world.x, world.y, world.z], "dir": [0, 0, 0], "type": 1, "falloff": r}

func _run() -> void:
	var QI: GDScript = load("res://scripts/world/quest_interiors.gd")
	var e := _tunnel()
	# the sW tunnel's ceiling spots: 50 m, 45-degree cones pointing down from 4 m over the floor, 10-38 m from a portal
	var down := Vector3(0, -1, 0)
	check(not QI.light_reaches_exterior_portal(_spot(Vector3(-30, 4, 0), down, 50.0, 45.0), e), "a ceiling spot pointing down, 34 m from the portal, its range past it: no portal in its cone")
	check(not QI.light_reaches_exterior_portal(_spot(Vector3(26, 4, 0), down, 50.0, 45.0), e), "... the same at the other end (38 m)")
	check(QI.light_reaches_exterior_portal(_spot(Vector3(-60, 4, 0), down, 50.0, 45.0), e), "a ceiling spot 4 m from the portal: its cone reaches the portal's bounds (kept on every layer)")
	check(QI.light_reaches_exterior_portal(_spot(Vector3(-40, 1, 0), Vector3(-1, 0, 0), 30.0, 30.0), e), "a spot aimed at the portal from 24 m with 30 m of range")
	# (the portal's bounding sphere is 7.6 m + 1 m of margin, the light's 1 m: conservative by ~10 m here)
	check(not QI.light_reaches_exterior_portal(_spot(Vector3(-40, 1, 0), Vector3(-1, 0, 0), 14.0, 30.0), e), "... with 14 m of range: short of it")
	check(not QI.light_reaches_exterior_portal(_spot(Vector3(-40, 1, 0), Vector3(1, 0, 0), 30.0, 30.0), e), "... aimed away from it")
	check(QI.light_reaches_exterior_portal(_omni(Vector3(-55, 1, 0), 10.0), e), "an omni within its range of the portal")
	check(not QI.light_reaches_exterior_portal(_omni(Vector3(-20, 1, 0), 10.0), e), "an omni 44 m in with 10 m of range")
	check(not QI.light_reaches_exterior_portal(_omni(Vector3(4, 1, 0), 10.0), e), "the inner portal (between rooms) does not count")
	var e2 := e.duplicate()
	e2.erase("portal_list")
	check(QI.light_reaches_exterior_portal(_spot(Vector3(-30, 4, 0), down, 50.0, 45.0), e2), "an entry without portals: every light as before")
	# conservative: 2,000 random spots; any whose cone (sampled) hits a point of an exterior portal must be kept
	var rng := RandomNumberGenerator.new()
	rng.seed = 1113
	var missed := 0
	var kept := 0
	for i in 2000:
		var p := Vector3(rng.randf_range(-70, 70), rng.randf_range(-3, 6), rng.randf_range(-8, 8))
		var d := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1))
		if d.length() < 0.1:
			continue
		d = d.normalized()
		var r := rng.randf_range(2, 60)
		var cone := rng.randf_range(5, 89)
		var reach: bool = QI.light_reaches_exterior_portal(_spot(p, d, r, cone), e)
		kept += int(reach)
		if reach:
			continue
		# sample the two exterior portals' quads (world: x, z up -> y, -y -> z)
		for x in [-64.0, 64.0]:
			for k in 200:
				var q := Vector3(x, rng.randf_range(-2, 4), -rng.randf_range(-7, 7))
				var v := q - p
				if v.length() <= r and v.length() > 0.001 and rad_to_deg(v.angle_to(d)) <= cone:
					missed += 1
					break
	check(missed == 0, "conservative: no spot left off whose cone and range reach a sampled portal point (%d missed, %d of 2000 kept)" % [missed, kept])
	# the masks: state 2 (night, outside, the option on) puts the lights that reach no portal on the outside mask
	var qi: Node3D = QI.new()
	var l1 := OmniLight3D.new()
	l1.set_meta("portal_reach", false)
	var l2 := OmniLight3D.new()
	l2.set_meta("portal_reach", true)
	var l3 := OmniLight3D.new()   # (made before the switch: no meta, as before)
	qi.set("_masks_inside", 2)
	check(qi.call("_mask_of", l1) == QI.OUTSIDE_MASK, "night outside, option on: a light reaching no portal lights rooms, peds and vehicles only")
	check(qi.call("_mask_of", l2) == 0xFFFFF and qi.call("_mask_of", l3) == 0xFFFFF, "... one reaching a portal (or made before) every layer")
	qi.set("_masks_inside", 1)
	check(qi.call("_mask_of", l1) == 0xFFFFF, "night with the option off (state 1): every layer, as before")
	qi.set("_masks_inside", 0)
	check(qi.call("_mask_of", l2) == QI.OUTSIDE_MASK, "day outside: the outside mask, as before")
	OS.set_environment("QC_INTERIOR_NIGHT_PORTALS", "")
	OS.set_environment("QC_OLD_INTERIOR_NIGHT_PORTALS", "")
	check(not QI.night_portals_on(), "the night portal rule is off by default (headset sX, 11-13)")
	OS.set_environment("QC_INTERIOR_NIGHT_PORTALS", "1")
	check(QI.night_portals_on(), "QC_INTERIOR_NIGHT_PORTALS=1: on")
	OS.set_environment("QC_INTERIOR_NIGHT_PORTALS", "")
	OS.set_environment("QC_OLD_INTERIOR_NIGHT_PORTALS", "")
	for n in [l1, l2, l3, qi]:
		n.free()
	# the governor: the mono lever comes once SpaceWarp is off (it read on at _configure: headset sR "mono far off")
	var Gov: GDScript = load("res://scripts/core/gpu_governor.gd")
	var had_mark := ProjectSettings.has_setting(Gov.MONO_MARK)
	if not had_mark:
		ProjectSettings.set_setting(Gov.MONO_MARK, true)
	var sw0: bool = SpaceWarp.active
	SpaceWarp.active = true
	# (no resolution lever, as on the headset where the runtime's dynamic resolution owns the region: nothing else
	# makes _retune run again)
	var gargs := PackedStringArray(["--frame-lock=45", "--gpu-governor-flight", "--gpu-governor-levers=mono,shadow"])
	var g: Node = Gov.new()
	root.add_child(g)
	g.call("_configure", gargs, 45)
	g.call("_retune_if_changed")
	var loop: Object = g.get("loop")
	check(not loop.get("use_mono"), "SpaceWarp on at the start: no mono lever")
	SpaceWarp.active = false
	g.call("_retune_if_changed")
	check(loop.get("use_mono"), "SpaceWarp off: the mono lever is taken up on the next frame")
	SpaceWarp.active = true
	g.call("_retune_if_changed")
	check(not loop.get("use_mono"), "... and dropped if SpaceWarp comes back")
	g.queue_free()
	var g_old: Node = Gov.new()
	g_old.set("_mono_recheck", false)
	root.add_child(g_old)
	g_old.call("_configure", gargs, 45)
	g_old.call("_retune_if_changed")
	SpaceWarp.active = false
	g_old.call("_retune_if_changed")
	check(not (g_old.get("loop") as Object).get("use_mono"), "QC_OLD_GOV_MONO_RECHECK=1: as before (the lever never comes: the headset's sR)")
	g_old.queue_free()
	SpaceWarp.active = sw0
	if not had_mark:
		ProjectSettings.set_setting(Gov.MONO_MARK, null)
	# the bench's GPU read: one thread here (headless), so the plain call; the switch reads the environment
	var QB: GDScript = load("res://scripts/capture/quest_bench.gd")
	check(QB.gpu_async == (OS.get_environment("QC_OLD_BENCH_GPU_SYNC") != "1"), "the bench reads the GPU time on the render thread unless QC_OLD_BENCH_GPU_SYNC=1")
	print("[test_worst_seconds_1113] %d failed" % _fail)
	quit(1 if _fail > 0 else 0)
