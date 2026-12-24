extends Node
## Boats round 11-04 (headless; the cases, loaded by test_boats.gd once the autoloads are in).
##   1. the driver's view in boats: the seated eye from the seat's own sitting clip (GtaVehicle.seated_eyes), at the
##      seated head's height (the Seashark's over its handlebars), the cars' / Marquis' / Predator's game offsets
##      reproduced by the same head rule;
## (further sections are added by the round's later items)
## Skips what needs gamedata (chars, vehicles, anims) when it is not exported.

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

## A stand-in for the Player rig: what VehicleDriver.seated_eye reads (body).
class RigStub extends Node3D:
	var body: Node = null
	var head: Node3D = null

func run() -> int:
	var only := OS.get_environment("QC_TEST_PART")
	if only == "" or only == "eye":
		await _eye_cases()
	if only == "" or only == "board":
		await _board_cases()
	if only == "" or only == "fx":
		await _fx_cases()
	if only == "" or only == "traffic":
		await _traffic_cases()
	# boats round 2 (11-05): boats_cases2.gd
	var c2: Node = load("res://scripts/tests/boats_cases2.gd").new()
	c2.set("t", self)
	add_child(c2)
	for part in ["sides", "deck", "reverse", "hull", "idle", "wake"]:
		if only == "" or only == part:
			await c2.call(part + "_cases")
	c2.queue_free()
	print("%d failure(s)" % fails)
	return fails

# -- 2. aboard from the water, off into it ----------------------------------------------------------------------------
## The player's swim as VehicleDriver reads it (active, the surface height).
class FakeSwim:
	var water_y := 0.0
	var on := true
	func active() -> bool:
		return on

class SwimRig extends CharacterBody3D:
	signal interacted
	var seated := false
	var head: Camera3D = null
	var swim = null
	var body: Node = null

## The open sea at 0 for VehicleDynamics.water_quad_height (QuestWorld.water_height_at).
class SeaStub extends Node:
	func water_height_at(_p: Vector3) -> float:
		return 0.0

const BoatBoarding := preload("res://scripts/vehicles/boat_boarding.gd")

## The open sea at 0 as "QuestWorld" under the root (boats_cases2.gd).
func make_sea() -> Node:
	var sea := SeaStub.new()
	sea.name = "QuestWorld"
	get_tree().root.add_child(sea)
	return sea

func _board_cases() -> void:
	if not FileAccess.file_exists("res://gamedata/chars/player_zero/ped.json") or not GtaVehicleModel.exists("seashark") \
			or not ClipDicts.has_clip("veh@boat@jetski@front@ds", "get_in_from_water"):
		print("skip  boarding cases (gamedata chars / vehicles / boat clips not exported)")
		return
	var sea := SeaStub.new()
	sea.name = "QuestWorld"
	get_tree().root.add_child(sea)
	var expect := {"seashark": "get_in_from_water", "dinghy": "get_in_from_water", "jetmax": "climb_up_water",
		"speeder": "climb_up_water", "tropic": "climb_up_water", "squalo": "climb_up_water", "predator": "climb_up_water",
		"marquis": "climb_up_water"}
	var models: Array = expect.keys()
	if OS.has_environment("QC_TEST_ONLY"):
		models = Array(OS.get_environment("QC_TEST_ONLY").split(","))
	var x := 3000.0
	# (round 1's water exits: the deck exit is boats round 2's own section, _deck_cases)
	OS.set_environment("QC_OLD_BOAT_DECK", "1")
	for mn in models:
		if not GtaVehicleModel.exists(mn):
			print("skip  %s (not exported)" % mn)
			continue
		await _board_one(mn, str(expect.get(mn, "")), x)
		x += 80.0
	OS.unset_environment("QC_OLD_BOAT_DECK")
	sea.queue_free()

func _seconds(s: float) -> void:
	for i in int(s * Engine.physics_ticks_per_second):
		await get_tree().physics_frame

func _board_one(mn: String, kind: String, x: float, side := "") -> void:
	var b := GtaVehicle.new()
	get_tree().root.add_child(b)
	b.spawn(mn)
	b.global_transform = Transform3D(Basis(Vector3.UP, 0.5), Vector3(x, VehicleDynamics.float_origin_above_water(b), 0))
	await _seconds(2.0)
	var wp := BoatBoarding.water_plan(b)
	if side != "":
		# boats round 2: the entry point on `side` (SIDE_RIGHT ...)
		wp = {}
		for p in BoatBoarding.water_plans(b):
			if str(p.get("side", "")) == side:
				wp = p
				break
	check(not wp.is_empty() and str(wp.get("kind", "")) == kind, "%s%s: its water entry is %s (%s %s)" % [mn, (" " + side) if side != "" else "", kind, wp.get("ep", ""), wp.get("seq", [])])
	if wp.is_empty():
		b.queue_free()
		return
	var rig := SwimRig.new()
	var cam := Camera3D.new()
	rig.add_child(cam)
	rig.head = cam
	var sw := FakeSwim.new()
	rig.swim = sw
	get_tree().root.add_child(rig)
	var lh := Node3D.new()
	var rh := Node3D.new()
	rig.add_child(lh)
	rig.add_child(rh)
	var body := VrBody.new()
	get_tree().root.add_child(body)
	body.setup("player_zero", cam, lh, rh)
	rig.body = body
	var d := VehicleDriver.new()
	d.player = rig
	get_tree().root.add_child(d)
	# the swimmer 1.2 m out from the entry point, away from the hull, eyes just over the surface
	var pw := BoatBoarding.point_world(b, wp)
	var out := Vector3(pw.x - b.global_position.x, 0.0, pw.z - b.global_position.z).normalized()
	var eye := Vector3(pw.x, PlayerSwim.EYE_ABOVE_SURFACE, pw.z) + out * 1.2
	rig.global_position = eye - Vector3.UP * PlayerSwim.EYE_HEIGHT
	cam.position = Vector3(0, PlayerSwim.EYE_HEIGHT, 0)
	var local_pt: Vector3 = wp["point"]
	print("     %s: in-water entry point (model frame) (%.2f, %.2f, %.2f), %.2f m under the surface" % [mn, local_pt.x, local_pt.y, local_pt.z, -pw.y])
	check(d.nearest_enterable() == b, "%s: a swimmer 1.2 m from its entry point finds it" % mn)
	var far := eye + out * 3.0
	rig.global_position = far - Vector3.UP * PlayerSwim.EYE_HEIGHT
	check(not BoatBoarding.in_reach(b, wp, far), "%s: 4.2 m out, the climb is out of reach" % mn)
	rig.global_position = eye - Vector3.UP * PlayerSwim.EYE_HEIGHT
	var plan := d.boat_entry_plan(b)
	check(not plan.is_empty() and plan.get("seq") == wp.get("seq"), "%s: the boat entry plan from the water is that entry point's (%s)" % [mn, plan.get("ep", "")])
	var t0 := Time.get_ticks_msec()
	await d.enter_vehicle(b)
	var secs := (Time.get_ticks_msec() - t0) / 1000.0
	var res := str(d.last_anim.get("result", ""))
	check(d.current == b and res == "done" and str(d.last_anim.get("what", "")) == "enter", "%s: climbed aboard with %s (%s, %.1f s)" % [mn, d.last_anim.get("seq", []), res, secs])
	var vmax := float(d.last_anim.get("view_speed_max", 99.0))
	print("     %s: the view's fastest move while climbing %.2f m/s" % [mn, vmax])
	check(vmax < 4.5, "%s: the view moves smoothly while climbing (at most %.2f m/s)" % [mn, vmax])
	await get_tree().process_frame
	var eye_now := cam.global_position
	var de := eye_now.distance_to(b.driver_eye().origin)
	check(de < 0.15, "%s: the view ends on the driver's eye (%.3f m)" % [mn, de])
	check(body.seat_node == b.model, "%s: the body sits in the boat" % mn)
	# off into the water
	sw.on = false
	var xp := d.boat_exit_plan(b)
	check(not xp.is_empty(), "%s: on open water the exit is into it (%s)" % [mn, xp.get("seq", [])])
	await d.exit_vehicle()
	check(d.current == null and str(d.last_anim.get("result", "")) == "done" and str(d.last_anim.get("what", "")) == "exit",
		"%s: off into the water with %s (%s)" % [mn, d.last_anim.get("seq", []), d.last_anim.get("result", "")])
	var feet_y := rig.global_position.y
	check(absf(feet_y - (PlayerSwim.EYE_ABOVE_SURFACE - PlayerSwim.EYE_HEIGHT)) < 0.05, "%s: the player ends swimming at the surface (feet %.2f)" % [mn, feet_y])
	var beside := Vector2(rig.global_position.x, rig.global_position.z).distance_to(Vector2(b.global_position.x, b.global_position.z))
	print("     %s: out %.2f m from the boat's origin" % [mn, beside])
	d.queue_free()
	body.queue_free()
	rig.queue_free()
	b.queue_free()
	await get_tree().process_frame

func _eye_cases() -> void:
	if not FileAccess.file_exists("res://gamedata/chars/player_zero/ped.json") or not GtaVehicleModel.exists("seashark") \
			or not FileAccess.file_exists("res://gamedata/ai/seat_clips.json"):
		print("skip  eye cases (gamedata chars / vehicles / seat clips not exported)")
		return
	var rig := RigStub.new()
	get_tree().root.add_child(rig)
	var head := Node3D.new()
	rig.add_child(head)
	head.position = Vector3(0, 1.65, 0)
	rig.head = head
	var lh := Node3D.new()
	var rh := Node3D.new()
	rig.add_child(lh)
	rig.add_child(rh)
	var body := VrBody.new()
	get_tree().root.add_child(body)
	body.setup("player_zero", head, lh, rh)
	rig.body = body
	var drv := VehicleDriver.new()
	drv.player = rig
	# the head rule against the game's own offsets (cars, the two boats that have one)
	for mn in ["asea", "tailgater", "marquis", "predator"]:
		if not GtaVehicleModel.exists(mn):
			print("skip  %s (not exported)" % mn)
			continue
		var v := await _vehicle(mn)
		var pov := VehicleHandling.gta_vec(v.model.manifest.get("pov_camera_offset", [0, 0, 0.6]))
		check(not GtaVehicle.uses_seated_eye(v.kind, pov), "%s keeps its PovCameraOffset (%.2f m)" % [mn, pov.length()])
		var seat := v.model.bone_position("seat_dside_f")
		var e := drv.seated_eye(v)
		var d := e.distance_to(seat + pov)
		print("     %s: head-rule eye %s, game eye %s: %.3f m apart" % [mn, e - seat, pov, d])
		check(d < 0.06, "%s: the head rule lands within 6 cm of the game's eye (%.3f m)" % [mn, d])
		v.queue_free()
	for mn in ["seashark", "dinghy", "jetmax", "speeder", "tropic", "suntrap", "squalo"]:
		if not GtaVehicleModel.exists(mn):
			print("skip  %s (not exported)" % mn)
			continue
		var v := await _vehicle(mn)
		var pov := VehicleHandling.gta_vec(v.model.manifest.get("pov_camera_offset", [0, 0, 0.6]))
		check(GtaVehicle.uses_seated_eye(v.kind, pov), "%s: the seated eye (PovCameraOffset %.2f m)" % [mn, pov.length()])
		var seat := v.model.bone_position("seat_dside_f")
		var before := (v.global_transform.affine_inverse() * v.driver_eye().origin)
		GtaVehicle.seated_eyes[mn] = drv.seated_eye(v)
		var after := (v.global_transform.affine_inverse() * v.driver_eye().origin)
		var dict := VehicleDriver.driver_seat_dict(v)
		print("     %s (%s/%s): eye over the seat %.3f m (was %.3f), %.3f m back" % [mn, dict, VehicleDriver.seat_clip_name(dict),
			after.y - seat.y, before.y - seat.y, after.z - seat.z])
		check(after.y - seat.y > 0.6 and after.y - seat.y < 0.85, "%s: the eye at the seated head's height over the seat (%.3f m)" % [mn, after.y - seat.y])
		check(VehicleDriver.seat_clip_name(dict) != "sit" or ClipDicts.has_clip(dict, "sit"), "%s: a sitting clip of its own seat (%s)" % [mn, dict])
		if v.model.bone_index("hbgrip_l") >= 0:
			var grip := v.model.bone_position("hbgrip_l")
			check(after.y > grip.y + 0.3, "%s: the eye over the handlebars (%.2f vs grips %.2f)" % [mn, after.y, grip.y])
		v.queue_free()
	OS.set_environment("QC_OLD_BOAT_EYE", "1")
	check(not GtaVehicle.uses_seated_eye("boat", Vector3.ZERO), "QC_OLD_BOAT_EYE=1: the seat bone + offset, as before")
	OS.unset_environment("QC_OLD_BOAT_EYE")
	drv.free()
	body.queue_free()
	rig.queue_free()

func _vehicle(mn: String) -> GtaVehicle:
	var v := GtaVehicle.new()
	get_tree().root.add_child(v)
	v.spawn(mn)
	v.freeze = true
	v.global_transform = Transform3D(Basis(Vector3.UP, 0.3), Vector3(5, 0, 5))
	await get_tree().process_frame
	return v

# -- 3. wake and spray -------------------------------------------------------------------------------------------------
const MOVING_TEST := 0.6

func _fx_cases() -> void:
	if not GtaVehicleModel.exists("seashark") or not FileAccess.file_exists("res://gamedata/ptfx/vehicle_fx.json") \
			or not FileAccess.file_exists("res://gamedata/ptfx/core/water_boat_wash.json"):
		print("skip  fx cases (gamedata vehicles / ptfx not exported)")
		return
	var BoatFxScript: GDScript = load("res://scripts/vehicles/boat_fx.gd")
	var rec: Dictionary = BoatFxScript.record("VFXVEHICLEINFO_JETSKI_GENERIC", PtfxVehicle.info_for("VFXVEHICLEINFO_JETSKI_GENERIC"))
	check(str(rec.get("boatBowPtFxForwardName", "")) == "water_jetski_bow1" and str(rec.get("boatPropellerPtFxName", "")) == "water_jetski_prop",
		"the Seashark's record names its bow / prop effects (%s, %s)" % [rec.get("boatBowPtFxForwardName"), rec.get("boatPropellerPtFxName")])
	check(not bool(rec.get("boatWashPtFxEnabled", true)), "the Seashark's record has no wash (boatWashPtFxEnabled false)")
	var sea := SeaStub.new()
	sea.name = "QuestWorld"
	get_tree().root.add_child(sea)
	var x := 6000.0
	for mn in ["seashark", "jetmax", "dinghy", "tropic", "marquis"]:
		if not GtaVehicleModel.exists(mn):
			print("skip  %s (not exported)" % mn)
			continue
		var b := GtaVehicle.new()
		get_tree().root.add_child(b)
		b.spawn(mn)
		b.global_transform = Transform3D(Basis(), Vector3(x, VehicleDynamics.float_origin_above_water(b), 0))
		x += 200.0
		await _seconds(1.0)
		var fx: Node = b.get_node_or_null("BoatFx")
		check(fx != null, "%s: BoatFx attached (%s)" % [mn, fx.get("info_name") if fx != null else "-"])
		if fx == null:
			b.queue_free()
			continue
		check((fx.get("last") as Dictionary).is_empty(), "%s: at rest, no spray" % mn)
		b.engine_on = true
		b.throttle = 1.0
		await _seconds(6.0)
		var last: Dictionary = fx.get("last")
		var info: Dictionary = fx.get("info")
		print("     %s: under way %.1f m/s, playing %s" % [mn, b.speed, last])
		check(last.has("bow") and str(last["bow"]) == str(info.get("boatBowPtFxForwardName", "")), "%s: the bow spray under way (%s)" % [mn, last.get("bow", "-")])
		check(last.has("prop0") and str(last["prop0"]) == str(info.get("boatPropellerPtFxName", "")), "%s: the propeller wash (%s)" % [mn, last.get("prop0", "-")])
		check(last.has("wash") == bool(info.get("boatWashPtFxEnabled", false)), "%s: the hull wash as its record says (%s)" % [mn, last.get("wash", "off")])
		var m := PtfxManager.of(b)
		var running := 0
		for k in (fx.get("_h") as Dictionary):
			if m.exists(int(fx.get("_h")[k][0])):
				running += 1
		check(running == (fx.get("_h") as Dictionary).size() and running > 0, "%s: %d effects running in the PtfxManager (missing %s)" % [mn, running, m.missing])
		fx.set("mounted", true)
		await _seconds(0.5)
		var mnt := str(info.get("boatBowPtFxForwardMountedName", ""))
		if mnt != "":
			check(str((fx.get("last") as Dictionary).get("bow", "")) == mnt, "%s: on the player's boat the bow takes its mounted variant (%s)" % [mn, mnt])
		# astern (the held brake reverses a stopped boat, as a car): the reverse spray
		b.throttle = 0.0
		b.linear_velocity = Vector3.ZERO
		b.brake = 1.0
		await _seconds(4.0)
		check(str((fx.get("last") as Dictionary).get("bow", "")) == str(info.get("boatBowPtFxReverseName", "")) or b.speed > -MOVING_TEST,
			"%s: astern, the bow takes its reverse effect (%s at %.1f m/s)" % [mn, (fx.get("last") as Dictionary).get("bow", "-"), b.speed])
		b.brake = 0.0
		b.engine_on = false
		b.linear_velocity = Vector3.ZERO
		await _seconds(1.0)
		check(not (fx.get("last") as Dictionary).has("bow"), "%s: stopped, the bow spray ends (%s)" % [mn, fx.get("last")])
		b.queue_free()
		await get_tree().process_frame
	sea.queue_free()

# -- 4. boats driven by peds -------------------------------------------------------------------------------------------
## The first route start of a model set (a moving point type with an outgoing edge), in Godot coordinates.
func _start_of(doc: Dictionary, setname: String) -> Vector3:
	for g in doc["graphs"]:
		var outs := {}
		for e in g["edges"]:
			outs[int(e[0])] = true
		for i in (g["nodes"] as Array).size():
			var n: Array = g["nodes"][i]
			if int(n[3]) < 0 or not outs.has(i):
				continue
			var pd: Dictionary = doc["points"][int(n[3])]
			if str(pd["set"]) == setname and not (str(pd["type"]) in AmbientAirSea.STATIC_TYPES):
				return PopData.gta(float(n[0]), float(n[1]), float(n[2]))
	return Vector3.INF

## A stand-in for PedPopulation's driver pool (the zone's popgroup driver of a boat without its own).
class PoolPed extends Node3D:
	var root_height := 1.0

class FakePeds extends Node3D:
	var out := 0
	func acquire_driver(_dict: String, _clip: String) -> Node3D:
		var p := PoolPed.new()
		p.name = "PoolDriver"
		add_child(p)
		out += 1
		return p
	func release_driver(p: Node3D) -> void:
		out -= 1
		p.queue_free()

func _traffic_cases() -> void:
	if not FileAccess.file_exists(AmbientAirSea.PATH) or not GtaVehicleModel.exists("seashark"):
		print("skip  boat traffic cases (ambient_chains.json / seashark not exported)")
		return
	var BD: GDScript = load("res://scripts/vehicles/boat_drivers.gd")
	var sh := GtaVehicle.new()
	get_tree().root.add_child(sh)
	sh.spawn("seashark")
	check(BD.own_driver(sh) == "a_m_y_jetski_01", "the Seashark's own driver (vehicles.meta drivers): %s" % BD.own_driver(sh))
	sh.queue_free()
	var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(AmbientAirSea.PATH))
	var p := _start_of(doc, "JETSKI")
	check(p != Vector3.INF, "a JETSKI route start in the data")
	if p == Vector3.INF:
		return
	var cam := Camera3D.new()
	cam.far = 4000.0
	get_tree().root.add_child(cam)
	cam.current = true   # (BoatFx measures its ranges from the viewport's camera)
	OS.set_environment("QC_BOAT_IDLE", "0")   # (boats round 2: no moored boats here: the camera follows movers[0])
	var a := AmbientAirSea.new()
	OS.unset_environment("QC_BOAT_IDLE")
	a.camera = cam
	a.hour = 12.0
	var fp := FakePeds.new()
	get_tree().root.add_child(fp)
	a.peds = fp
	get_tree().root.add_child(a)
	# 300 m south of it, LOOKING AT it (the in-view start past SEA_VIEW_MIN)
	cam.global_position = Vector3(p.x, 2.0, p.z + 300.0)
	cam.look_at(Vector3(p.x, 2.0, p.z))
	var first_t := -1.0
	var driven := {}
	var fx_seen := {}
	var near_d := INF
	for i in 72 * 60:
		await get_tree().physics_frame
		a.update(1.0 / 72.0)
		if first_t < 0.0 and not a.movers.is_empty():
			first_t = i / 72.0
		for mv in a.movers:
			if mv.air:
				continue
			var drv: Node3D = mv.car.get_meta("boat_driver") if mv.car.has_meta("boat_driver") else null
			if drv != null and is_instance_valid(drv):
				var seat := mv.car.model.bone_position("seat_dside_f" if mv.car.model.bone_index("seat_dside_f") >= 0 else "seat_f")
				var off := drv.transform.origin + Vector3(0, float(drv.get("root_height")), 0) - seat
				driven[mv.model] = "%s (%s, seat offset %.2f m, posed %s)" % [drv.name, drv.get("model_name") if "model_name" in drv else "pool", off.length(), drv.has_meta("posed")]
			var fx: Node = mv.car.get_node_or_null("BoatFx")
			if fx != null and mv.v > 2.0 and mv.pos.distance_to(cam.global_position) < 120.0 and (fx.get("last") as Dictionary).has("bow"):
				fx_seen[mv.model] = (fx.get("last") as Dictionary).duplicate()
			near_d = minf(near_d, mv.pos.distance_to(cam.global_position))
		# the camera follows the first boat once out, 40 m off (the driver range and the spray range)
		if not a.movers.is_empty() and i % 36 == 0:
			var mv0 = a.movers[0]
			cam.global_position = mv0.pos + Vector3(30, 8, 30)
			cam.look_at(mv0.pos)
	print("     boat traffic: first boat after %.1f s (camera facing the start 300 m off), drivers %s, spray %s" % [first_t, driven, fx_seen])
	check(first_t >= 0.0, "a boat starts with the camera facing its route 300 m off (in view past SEA_VIEW_MIN)")
	check(not driven.is_empty(), "the ambient boats have drivers (%s)" % driven)
	for mn in driven:
		if mn == "seashark":
			check(str(driven[mn]).contains("a_m_y_jetski_01") and str(driven[mn]).contains("posed true"), "the Seashark's driver is its own a_m_y_jetski_01, seated and posed (%s)" % driven[mn])
	check(not fx_seen.is_empty() and (fx_seen.values()[0] as Dictionary).has("bow"), "the ambient boats under way throw their bow spray (%s)" % fx_seen)
	a.queue_free()
	cam.queue_free()
	await get_tree().process_frame
