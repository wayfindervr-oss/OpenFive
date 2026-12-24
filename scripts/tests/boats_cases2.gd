extends Node
## Boats round 2 (11-05, headless; loaded by boats_cases.gd, which passes itself as `t` for check / _board_one):
##   5. sides: every entry point's water entry (the right side's @ps / fps sets, the stern climbs, the Dinghy's
##      passenger seat + shuffle_seat), aboard from the right side;
##   6. deck: the boat's deck from its bound composite, out onto it with the game's get_out, standing on it while the
##      boat moves and rocks, walking on it, back in from the deck;
##   7. reverse: the top speed astern (fInitialDriveMaxFlatVel through the reverse gear, as the cars');
##   8. hull view: the swimmer's view kept out of the hull.

const BoatBoarding := preload("res://scripts/vehicles/boat_boarding.gd")
const BoatDeckScript := preload("res://scripts/vehicles/boat_deck.gd")

var t: Node   ## boats_cases.gd (check, _board_one, _seconds, SeaStub)

func check(cond: bool, what: String) -> void:
	t.call("check", cond, what)

func _seconds(s: float) -> void:
	for i in int(s * Engine.physics_ticks_per_second):
		await get_tree().physics_frame

func _sea() -> Node:
	return t.call("make_sea")

func _only(default: Array) -> Array:
	return Array(OS.get_environment("QC_TEST_ONLY").split(",")) if OS.has_environment("QC_TEST_ONLY") else default

# -- 5. sides ----------------------------------------------------------------------------------------------------------
func sides_cases() -> void:
	if not FileAccess.file_exists("res://gamedata/chars/player_zero/ped.json") or not GtaVehicleModel.exists("seashark") \
			or not ClipDicts.has_clip("veh@boat@jetski@front@ps", "get_in_from_water"):
		print("skip  sides cases (gamedata chars / vehicles / the @ps boat clips not exported: converter gta5.seatclips)")
		return
	var sea := _sea()
	# the right side's first clip (dictionary, clip) per boat
	var want := {"seashark": ["veh@boat@jetski@front@ps", "get_in_from_water"], "dinghy": ["veh@boat@dinghy@fps@enter_exit", "get_in_from_water"],
		"jetmax": ["veh@boat@speed@fps@enter_exit", "climb_up_water"], "speeder": ["veh@boat@speed@fps@enter_exit", "climb_up_water"],
		"predator": ["veh@boat@predator@ps@enter_exit", "climb_up_water"]}
	var x := 4000.0
	for mn in ["seashark", "dinghy", "jetmax", "speeder", "tropic", "suntrap", "squalo", "predator", "marquis"]:
		if not GtaVehicleModel.exists(mn):
			continue
		var b := GtaVehicle.new()
		get_tree().root.add_child(b)
		b.spawn(mn)
		b.global_transform = Transform3D(Basis(), Vector3(x, VehicleDynamics.float_origin_above_water(b), 0))
		x += 60.0
		await get_tree().process_frame
		var ps := BoatBoarding.water_plans(b)
		var rows := []
		for p in ps:
			var pt: Vector3 = p["point"]
			rows.append("%s %s (%.2f, %.2f, %.2f) %s" % [p["ep"], p["side"], pt.x, pt.y, pt.z, p["seq"]])
		print("     %s: %d water entries\n       %s" % [mn, ps.size(), "\n       ".join(rows)])
		check(ps.size() >= 1, "%s: water entries from its layout's entry points (%d)" % [mn, ps.size()])
		var right := {}
		for p in ps:
			if str(p["side"]) == "SIDE_RIGHT" and right.is_empty():
				right = p
		if want.has(mn):
			check(not right.is_empty() and str(right["seq"][0][0]) == str(want[mn][0]) and str(right["seq"][0][1]) == str(want[mn][1]),
				"%s: the right side climbs with its own set (%s)" % [mn, right.get("seq", "none")])
			if not right.is_empty():
				var pt: Vector3 = right["point"]
				check(pt.x > 0.5, "%s: the right side's entry point is right of the hull (x %.2f)" % [mn, pt.x])
				var last: Array = right["seq"][right["seq"].size() - 1]
				var end := (right["anchor"] as Transform3D) * VehicleDriver._mv(BoatBoarding._anim(last), 1e6)
				var seat := b.model.bone_position("seat_dside_f" if b.model.bone_index("seat_dside_f") >= 0 else "seat_f")
				check(end.origin.distance_to(seat) < 0.02, "%s: the right side's sequence ends on the driver's seat (%.3f m)" % [mn, end.origin.distance_to(seat)])
		if mn == "dinghy":
			check(not right.is_empty() and (right["seq"] as Array).size() == 2 and str(right["seq"][1][1]) == "shuffle_seat",
				"dinghy: from the right into the passenger's seat, then shuffle_seat across (%s)" % [right.get("seq", "none")])
		if mn == "jetmax":
			var rear := 0
			for p in ps:
				if str(p["side"]) == "SIDE_REAR" and str(p["seq"][0][0]) == "veh@boat@speed@rear@enter_exit":
					rear += 1
			check(rear >= 1, "jetmax: the stern climbs (veh@boat@speed@rear@enter_exit climb_up_water) are entries too (%d)" % rear)
		b.queue_free()
	await get_tree().process_frame
	# aboard from the right side, the clips played through, seated, off into the water
	OS.set_environment("QC_OLD_BOAT_DECK", "1")
	var exp_r := {"seashark": "get_in_from_water", "dinghy": "get_in_from_water", "jetmax": "climb_up_water", "speeder": "climb_up_water",
		"predator": "climb_up_water"}
	for mn in _only(exp_r.keys()):
		if GtaVehicleModel.exists(mn) and exp_r.has(mn):
			await t.call("_board_one", mn, str(exp_r[mn]), x, "SIDE_RIGHT")
			x += 80.0
	OS.unset_environment("QC_OLD_BOAT_DECK")
	# QC_OLD_BOAT_SIDES=1: the driver's entry point alone, as round 1
	OS.set_environment("QC_OLD_BOAT_SIDES", "1")
	var b2 := GtaVehicle.new()
	get_tree().root.add_child(b2)
	b2.spawn("seashark")
	var only_l := BoatBoarding.water_plans(b2)
	check(only_l.size() == 1 and str(only_l[0]["seq"][0][0]) == "veh@boat@jetski@front@ds", "QC_OLD_BOAT_SIDES=1: the driver's entry point alone (%s)" % [only_l.map(func(p): return p["seq"])])
	OS.unset_environment("QC_OLD_BOAT_SIDES")
	b2.queue_free()
	sea.queue_free()

# -- 6. deck -----------------------------------------------------------------------------------------------------------
## A rig with the player's capsule (Player._ready: radius 0.3, height 1.8) that walks (`walk`, world m/s) and falls as
## Player does: move_and_slide, so a moving floor carries it.
class WalkRig extends CharacterBody3D:
	signal interacted
	var seated := false
	var head: Camera3D = null
	var body: Node = null
	var walk := Vector3.ZERO
	func _ready() -> void:
		var cs := CollisionShape3D.new()
		var cap := CapsuleShape3D.new()
		cap.radius = 0.3
		cap.height = 1.8
		cs.shape = cap
		cs.position.y = 0.9
		add_child(cs)
		floor_snap_length = 0.4
	func _physics_process(dt: float) -> void:
		if seated:
			return
		velocity.x = walk.x
		velocity.z = walk.z
		if is_on_floor():
			velocity.y = 0.0
		else:
			velocity.y -= 9.8 * dt
		move_and_slide()

func deck_cases() -> void:
	if not FileAccess.file_exists(BoatDeckScript.PATH) or not GtaVehicleModel.exists("jetmax") \
			or not FileAccess.file_exists("res://gamedata/chars/player_zero/ped.json"):
		print("skip  deck cases (gamedata/physics/boat_decks.json: converter gta5.boatdecks; vehicles / chars)")
		return
	var sea := _sea()
	var want := {"jetmax": "get_out", "speeder": "get_out", "dinghy": "get_out_to_stand", "tropic": "get_out", "suntrap": "get_out",
		"squalo": "get_out", "predator": "get_out", "marquis": "get_out"}
	var x := 8000.0
	for mn in _only(want.keys()):
		if GtaVehicleModel.exists(mn) and want.has(mn):
			await _deck_one(mn, str(want[mn]), x)
			x += 100.0
	# the Seashark has no deck to stand on: its get_out ends beside it, over the water
	if GtaVehicleModel.exists("seashark"):
		var s := GtaVehicle.new()
		get_tree().root.add_child(s)
		s.spawn("seashark")
		s.global_transform = Transform3D(Basis(), Vector3(x, VehicleDynamics.float_origin_above_water(s), 0))
		await _seconds(0.5)
		var drv := VehicleDriver.new()
		var rig := WalkRig.new()
		var c2 := Camera3D.new()
		rig.add_child(c2)
		rig.head = c2
		get_tree().root.add_child(rig)
		drv.player = rig
		get_tree().root.add_child(drv)
		check(drv._deck_exit(s).is_empty(), "seashark: no deck exit (%s)" % drv.boat_why)
		drv.queue_free()
		rig.queue_free()
		s.queue_free()
	OS.set_environment("QC_OLD_BOAT_DECK", "1")
	var j := GtaVehicle.new()
	get_tree().root.add_child(j)
	j.spawn("jetmax")
	await _seconds(0.3)
	check(j.get_node_or_null("BoatDeck") == null, "QC_OLD_BOAT_DECK=1: no deck")
	OS.unset_environment("QC_OLD_BOAT_DECK")
	j.queue_free()
	sea.queue_free()

func _deck_one(mn: String, exit_clip: String, x: float) -> void:
	var b := GtaVehicle.new()
	get_tree().root.add_child(b)
	b.spawn(mn)
	b.global_transform = Transform3D(Basis(Vector3.UP, 0.4), Vector3(x, VehicleDynamics.float_origin_above_water(b), 0))
	await _seconds(2.0)
	var deck := b.get_node_or_null("BoatDeck")
	check(deck != null, "%s: its deck (BoatDeck from the bound composite)" % mn)
	if deck == null:
		b.queue_free()
		return
	var rig := WalkRig.new()
	var cam := Camera3D.new()
	cam.position = Vector3(0, 1.65, 0)
	rig.add_child(cam)
	rig.head = cam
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
	rig.global_position = b.global_position + Vector3(0, 8, 0)   # (near: the deck takes the rig's collision)
	rig.seated = true
	await _seconds(0.2)
	check((rig.collision_mask & BoatDeckScript.DECK_MASK) != 0, "%s: near a deck the player collides with it" % mn)
	# (as after boarding from the water: the swimmer's skirt still in the saved mask)
	rig.collision_mask |= BoatDeckScript.SKIRT_MASK
	await d.enter_vehicle(b, true)
	check(d.current == b, "%s: seated" % mn)
	await _seconds(1.0)
	var xp := d.boat_exit_plan(b)
	var on_deck := not xp.is_empty() and xp.has("spot") and (xp["spot"] as Dictionary).has("deck")
	check(on_deck and str(xp["seq"][0][1]) == exit_clip, "%s: out onto the deck with %s (%s; %s)" % [mn, exit_clip, xp.get("seq", "none"), d.boat_why])
	if not on_deck:
		d.queue_free()
		body.queue_free()
		rig.queue_free()
		b.queue_free()
		await get_tree().process_frame
		return
	await d.exit_vehicle()
	check(d.current == null and str(d.last_anim.get("result", "")) == "done" and str((d.last_anim.get("seq", [[0, ""]]) as Array)[0][1]) == exit_clip,
		"%s: got out with %s (%s)" % [mn, exit_clip, d.last_anim.get("result", "")])
	b.handbrake = false
	await _seconds(1.5)
	var loc := b.global_transform.affine_inverse() * rig.global_position
	var fl := BoatDeckScript.floor_at(b, rig.global_position + Vector3.UP * 0.1)
	print("     %s: standing at %s in the boat's frame, the deck floor %.2f, the feet %.2f" % [mn, loc, fl, rig.global_position.y])
	check(BoatDeckScript.standing_on(rig) == b, "%s: standing on its deck after the get_out" % mn)
	check(not is_nan(fl) and absf(rig.global_position.y - fl) < 0.1, "%s: the feet on the deck floor (%.3f m off)" % [mn, rig.global_position.y - fl])
	# under way: the deck carries the rig (5 s)
	b.engine_on = true
	b.throttle = 0.7
	var loc0 := loc
	var max_drift := 0.0
	for i in 72 * 5:
		await get_tree().physics_frame
		var l := b.global_transform.affine_inverse() * rig.global_position
		max_drift = maxf(max_drift, Vector2(l.x - loc0.x, l.z - loc0.z).length())
	var still_on := BoatDeckScript.standing_on(rig) == b
	print("     %s: under way %.1f m/s, the rig moved %.2f m over the deck at most, on it %s" % [mn, b.linear_velocity.length(), max_drift, still_on])
	check(b.linear_velocity.length() > 3.0, "%s: the boat under way (%.1f m/s)" % [mn, b.linear_velocity.length()])
	check(still_on and max_drift < 1.5, "%s: the player stays on the moving deck (drift %.2f m)" % [mn, max_drift])
	# rocking: a roll and pitch kick
	b.throttle = 0.0
	b.apply_torque_impulse((b.global_basis.z * 2.0 + b.global_basis.x * 1.5) * b.mass)
	var max_roll := 0.0
	var on_n := 0
	for i in 72 * 3:
		await get_tree().physics_frame
		max_roll = maxf(max_roll, rad_to_deg(acos(clampf(b.global_basis.y.y, -1.0, 1.0))))
		on_n += int(BoatDeckScript.standing_on(rig) == b)
	await _seconds(0.5)
	var l2 := b.global_transform.affine_inverse() * rig.global_position
	var aboard := absf(l2.x) < b.hull_max.x + 0.1 and l2.z > b.hull_min.z - 0.1 and l2.z < b.hull_max.z + 0.1 and l2.y > b.hull_min.y
	print("     %s: rocked to %.1f deg, the rig at %s in the boat's frame, on the deck %.0f %% of the time" % [mn, max_roll, l2, 100.0 * on_n / (72.0 * 3.0)])
	check(aboard and BoatDeckScript.standing_on(rig) == b, "%s: aboard after the boat rocks (%.1f deg)" % [mn, max_roll])
	# walking on the deck (1.2 s at 1 m/s aft)
	b.linear_velocity = Vector3.ZERO
	b.angular_velocity = Vector3.ZERO
	await _seconds(1.0)
	var l3 := b.global_transform.affine_inverse() * rig.global_position
	var l4 := l3
	# (aft first: the helm seats stand forward of most get_out spots; else forward)
	var toward := -signf(l3.z) if absf(l3.z) > 1.0 else 1.0   # (toward the middle when near either end: a walk off the stern is a swim)
	for dir in [toward, -toward]:
		rig.walk = b.global_basis.z * dir
		await _seconds(1.2)
		rig.walk = Vector3.ZERO
		await _seconds(0.3)
		l4 = b.global_transform.affine_inverse() * rig.global_position
		if l3.distance_to(l4) > 0.3:
			break
		l3 = l4
	print("     %s: walked %.2f m on the deck (%s -> %s)" % [mn, l3.distance_to(l4), l3, l4])
	check(l3.distance_to(l4) > 0.3 and BoatDeckScript.standing_on(rig) == b, "%s: walks on the deck (%.2f m)" % [mn, l3.distance_to(l4)])
	# back in from the deck
	var dp := BoatBoarding.deck_entry_plan(b)
	check(not dp.is_empty(), "%s: a deck entry (%s)" % [mn, dp.get("seq", "none")])
	if not dp.is_empty():
		var s0 := BoatBoarding.point_world(b, dp)
		var fl0 := BoatDeckScript.floor_at(b, s0)
		rig.global_position = Vector3(s0.x, (fl0 if not is_nan(fl0) else s0.y) + 0.05, s0.z)
		await _seconds(0.5)
		check(d.nearest_enterable() == b, "%s: on its deck by the helm, the boat is the one to get into" % mn)
		var ep := d.boat_entry_plan(b)
		check(not ep.is_empty() and ep.get("seq") == dp.get("seq"), "%s: in from the deck with %s (%s)" % [mn, dp["seq"], d.boat_why])
		await d.enter_vehicle(b)
		check(d.current == b and str(d.last_anim.get("result", "")) == "done", "%s: back in from the deck (%s)" % [mn, d.last_anim.get("result", "")])
	d.queue_free()
	body.queue_free()
	rig.queue_free()
	b.queue_free()
	await get_tree().process_frame

# -- 7. reverse ----------------------------------------------------------------------------------------------------------
## Full brake from a standstill for 15 s: astern at most the reverse top speed (VehicleDynamics.reverse_top), and
## reaching most of it; QC_OLD_BOAT_REVERSE=1 runs away as before.
func reverse_cases() -> void:
	if not GtaVehicleModel.exists("jetmax"):
		print("skip  reverse cases (vehicles not exported)")
		return
	var sea := _sea()
	var x := 12000.0
	for mn in _only(["seashark", "jetmax", "dinghy", "squalo", "tropic", "marquis"]):
		if not GtaVehicleModel.exists(mn):
			continue
		for old in [false, true]:
			if old:
				OS.set_environment("QC_OLD_BOAT_REVERSE", "1")
			var b := GtaVehicle.new()
			get_tree().root.add_child(b)
			b.spawn(mn)
			b.global_transform = Transform3D(Basis(), Vector3(x, VehicleDynamics.float_origin_above_water(b), 0))
			x += 300.0
			await _seconds(1.0)
			b.engine_on = true
			b.brake = 1.0
			var vmin := 0.0
			for i in 72 * 15:
				await get_tree().physics_frame
				vmin = minf(vmin, b.linear_velocity.dot(-b.global_basis.z))
			var top := VehicleDynamics.reverse_top(b)
			print("     %s%s: astern %.1f m/s after 15 s at full brake (reverse top %.1f m/s)" % [mn, " (QC_OLD_BOAT_REVERSE=1)" if old else "", -vmin, top])
			if old:
				check(-vmin > top * 1.5, "%s: QC_OLD_BOAT_REVERSE=1 runs away astern as before (%.1f m/s)" % [mn, -vmin])
				OS.unset_environment("QC_OLD_BOAT_REVERSE")
			else:
				check(-vmin <= top * 1.05 and -vmin > top * 0.6, "%s: astern tops out at its reverse speed (%.1f of %.1f m/s)" % [mn, -vmin, top])
			b.queue_free()
			await get_tree().process_frame
	sea.queue_free()

# -- 10. wake --------------------------------------------------------------------------------------------------------------
## Under way a boat lays its foam trail on the water (BoatWake: samples behind the stern at the water's height, the
## ribbon drawn with the game's foam map); stopped, the trail fades out within LIFE_S; QC_BOAT_WAKE=0 none.
func wake_cases() -> void:
	var BW: GDScript = load("res://scripts/vehicles/boat_wake.gd")
	if not FileAccess.file_exists(str(BW.get("TEX"))) or not GtaVehicleModel.exists("jetmax"):
		print("skip  wake cases (gamedata/env/tex/waterfoam.png: converter environment.py textures; vehicles)")
		return
	var sea := _sea()
	var cam := Camera3D.new()
	get_tree().root.add_child(cam)
	cam.current = true
	var x := 20000.0
	for mn in _only(["jetmax", "seashark", "dinghy", "marquis"]):
		if not GtaVehicleModel.exists(mn):
			continue
		var b := GtaVehicle.new()
		get_tree().root.add_child(b)
		b.spawn(mn)
		b.global_transform = Transform3D(Basis(), Vector3(x, VehicleDynamics.float_origin_above_water(b), 0))
		x += 500.0
		await _seconds(1.0)
		var w: Node = b.get_node_or_null("BoatWake")
		check(w != null, "%s: its wake (BoatWake)" % mn)
		if w == null:
			b.queue_free()
			continue
		check(int(w.get("last_samples")) == 0, "%s: at rest, no wake" % mn)
		b.engine_on = true
		b.throttle = 1.0
		var us := 0
		var frames := 0
		for i in 72 * 6:
			cam.global_position = b.global_position + Vector3(15, 8, 15)
			var t0 := Time.get_ticks_usec()
			await get_tree().process_frame
			us += Time.get_ticks_usec() - t0
			frames += 1
		var mi: MeshInstance3D = w.get_node("WakeRibbon")
		var n := int(w.get("last_samples"))
		var s: Array = w.get("_samples")
		var wy := 0.0
		for e in s:
			wy = maxf(wy, absf((e[0] as Vector3).y - BW.get("LIFT")))
		var length := (s[0][0] as Vector3).distance_to(s[s.size() - 1][0]) if s.size() > 1 else 0.0
		print("     %s: under way %.1f m/s, %d wake samples over %.0f m, on the water (max %.3f m off), ribbon drawn %s" % [mn, b.linear_velocity.length(), n, length, wy, mi.visible])
		check(n > 8 and mi.visible and length > 5.0, "%s: under way, a trail behind it (%d samples, %.0f m)" % [mn, n, length])
		check(wy < 0.01, "%s: the trail lies on the water (%.3f m)" % [mn, wy])
		b.throttle = 0.0
		b.engine_on = false
		b.linear_velocity = Vector3.ZERO
		await _seconds(float(BW.get("LIFE_S")) + 1.0)
		check(int(w.get("last_samples")) <= 1 and not mi.visible, "%s: stopped, the trail fades out (%d samples)" % [mn, int(w.get("last_samples"))])
		b.queue_free()
		await get_tree().process_frame
	OS.set_environment("QC_BOAT_WAKE", "0")
	var b2 := GtaVehicle.new()
	get_tree().root.add_child(b2)
	b2.spawn("jetmax")
	await _seconds(0.3)
	check(b2.get_node_or_null("BoatWake") == null, "QC_BOAT_WAKE=0: no wake")
	OS.unset_environment("QC_BOAT_WAKE")
	b2.queue_free()
	cam.queue_free()
	sea.queue_free()

# -- 9. moored / idle boats ----------------------------------------------------------------------------------------------
## The camera 80 m from a static boat point (its hours: noon), out of view of it: a boat comes to stand at the point,
## engine off, on the water at the point's heading; it stays; past IDLE_GONE out of view it goes.
func idle_cases() -> void:
	if not FileAccess.file_exists(AmbientAirSea.PATH):
		print("skip  idle boat cases (ambient_chains.json not exported)")
		return
	var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(AmbientAirSea.PATH))
	if not doc.has("idle"):
		print("skip  idle boat cases (ambient_chains.json has no \"idle\" points: re-export with converter vehicles.py chains)")
		return
	var sea := _sea()
	var cam := Camera3D.new()
	cam.far = 4000.0
	get_tree().root.add_child(cam)
	cam.current = true
	var a := AmbientAirSea.new()
	a.camera = cam
	a.hour = 12.0
	get_tree().root.add_child(a)
	for i in 10:
		await get_tree().physics_frame
		a.update(1.0 / 72.0)
	var pts: Array = a.get("_idle_pts")
	print("     idle boat points with exported boats: %d" % pts.size())
	check(pts.size() > 20, "the static boat points are read (%d)" % pts.size())
	# a point open at noon on the water, the jetty jet skis or a BOAT_IDLE one
	var pick := -1
	for i in pts.size():
		var ip: Dictionary = pts[i]
		if a._hour_ok(int(ip["start"]), int(ip["end"])) and str(ip["type"]) == "WORLD_VEHICLE_BOAT_IDLE":
			pick = i
			break
	check(pick >= 0, "a BOAT_IDLE point open at noon")
	if pick < 0:
		a.queue_free()
		cam.queue_free()
		sea.queue_free()
		return
	var p: Vector3 = pts[pick]["pos"]
	cam.global_position = p + Vector3(80, 10, 0)
	cam.look_at(p + Vector3(160, 10, 0))   # (facing away from it)
	var got: AmbientAirSea.Mover = null
	for i in 72 * 12:
		await get_tree().physics_frame
		a.update(1.0 / 72.0)
		for mv in a.movers:
			if mv.idle >= 0 and got == null:
				got = mv   # (the nearest free point's: maybe a neighbour of the one picked)
		if got != null and i > 72 * 2:
			break
	check(got != null, "a boat comes to stand at a static point within IDLE_RANGE (%s)" % (got.model if got != null else "none"))
	if got != null:
		pick = got.idle
		p = pts[pick]["pos"]
		var at := got.car.global_position
		var yaw_err := absf(wrapf(got.car.global_rotation.y - float(pts[pick]["yaw"]), -PI, PI))
		print("     %s at the %s %s point %s: %.2f m off it (level), heading off %.1f deg, engine %s, counts %s" % [got.model, pts[pick]["type"], pts[pick]["set"], p,
			Vector2(at.x - p.x, at.z - p.z).length(), rad_to_deg(yaw_err), got.car.engine_on, a.counts()])
		check(Vector2(at.x - p.x, at.z - p.z).length() < 0.1 and yaw_err < 0.05 and not got.car.engine_on, "%s: moored at the point, at its heading, engine off" % got.model)
		var c: Dictionary = a.counts()
		var moving := a.movers.filter(func(m): return not m.air and m.idle < 0).size()
		check(int(c["idle"]) >= 1 and int(c["sea"]) == moving, "it counts as idle, not as a moving boat (%s)" % c)
		cam.global_position = p + Vector3(400, 10, 0)
		for i in 72 * 4:
			await get_tree().physics_frame
			a.update(1.0 / 72.0)
		var still := false
		for mv in a.movers:
			still = still or mv.idle == pick
		check(not still, "past IDLE_GONE, out of view, it goes")
	OS.set_environment("QC_BOAT_IDLE", "0")
	var a2 := AmbientAirSea.new()
	check(not bool(a2.get("_idle_on")), "QC_BOAT_IDLE=0: no idle boats")
	a2.free()
	OS.unset_environment("QC_BOAT_IDLE")
	a.queue_free()
	cam.queue_free()
	sea.queue_free()
	await get_tree().process_frame

# -- 8. hull view ----------------------------------------------------------------------------------------------------------
## A swimmer (the player's capsule at the surface) pushed against a boat stops at its hull (the deck shape); the eye put
## inside the hull fades the view, out of it the view comes back.
class Swim2:
	var water_y := 0.0
	var on := true
	func active() -> bool:
		return on

class SwimRig2 extends CharacterBody3D:
	signal interacted
	var seated := false
	var head: Camera3D = null
	var swim = null
	var body: Node = null

func hull_cases() -> void:
	if not FileAccess.file_exists(BoatDeckScript.PATH) or not GtaVehicleModel.exists("jetmax"):
		print("skip  hull view cases (gamedata/physics/boat_decks.json / vehicles not exported)")
		return
	var sea := _sea()
	var x := 16000.0
	for mn in _only(["jetmax", "seashark", "dinghy", "tropic"]):
		if not GtaVehicleModel.exists(mn):
			continue
		var b := GtaVehicle.new()
		get_tree().root.add_child(b)
		b.spawn(mn)
		b.global_transform = Transform3D(Basis(), Vector3(x, VehicleDynamics.float_origin_above_water(b), 0))
		x += 100.0
		await _seconds(1.0)
		b.freeze = true   # (held still: the test moves the swimmer, not the boat)
		var rig := SwimRig2.new()
		var cs := CollisionShape3D.new()
		var cap := CapsuleShape3D.new()
		cap.radius = 0.3
		cap.height = 1.8
		cs.shape = cap
		cs.position.y = 0.9
		rig.add_child(cs)
		var cam := Camera3D.new()
		cam.position = Vector3(0, PlayerSwim.EYE_HEIGHT, 0)
		rig.add_child(cam)
		rig.head = cam
		rig.swim = Swim2.new()
		get_tree().root.add_child(rig)
		var d := VehicleDriver.new()
		d.player = rig
		get_tree().root.add_child(d)
		# swimming at the surface 3 m off the boat's left side, swum straight at its middle
		var feet_y := PlayerSwim.EYE_ABOVE_SURFACE - PlayerSwim.EYE_HEIGHT
		rig.global_position = Vector3(b.global_position.x + b.hull_min.x - 3.0, feet_y, b.global_position.z)
		await _seconds(0.3)
		for i in 72 * 3:
			# (PlayerSwim's surface swim: the stroke level, the height pulled back to the surface, SURFACE_PULL)
			rig.velocity = Vector3(1.5, (feet_y - rig.global_position.y) * PlayerSwim.SURFACE_PULL, 0)
			rig.move_and_slide()
			await get_tree().physics_frame
		var eye := cam.global_position
		var stopped_in := BoatDeckScript.inside(b, eye)
		var le := b.global_transform.affine_inverse() * eye
		var lx := le.x
		print("     %s: swum at the hull: the eye stopped at %s in the boat's frame (hull x %.2f .. %.2f, y %.2f .. %.2f), inside %s, the feet %.2f" % [mn, le, b.hull_min.x, b.hull_max.x, b.hull_min.y, b.hull_max.y, stopped_in, rig.global_position.y])
		check(not stopped_in and lx < 0.0, "%s: the swimmer stops at the hull's side, the eye outside it" % mn)
		check(d.hull_fade < 0.05, "%s: beside the hull, no fade (%.2f)" % [mn, d.hull_fade])
		# the tracked head leaned into the hull (its middle at the waterline)
		var mid := b.global_transform * Vector3(0.0, (b.hull_min.y + 0.0) * 0.5, 0.0)   # (half way down to the keel, under the floor)
		cam.global_position = mid
		var inside_mid := BoatDeckScript.inside(b, cam.global_position)
		for i in 30:
			await get_tree().process_frame
		print("     %s: the eye at the hull's middle: inside %s, fade %.2f" % [mn, inside_mid, d.hull_fade])
		check(inside_mid and d.hull_fade > 0.95, "%s: the eye inside the hull fades the view (%.2f)" % [mn, d.hull_fade])
		cam.position = Vector3(0, PlayerSwim.EYE_HEIGHT, 0)
		rig.global_position = Vector3(b.global_position.x + b.hull_min.x - 3.0, feet_y, b.global_position.z)
		for i in 30:
			await get_tree().process_frame
		check(d.hull_fade < 0.05, "%s: out of the hull the view comes back (%.2f)" % [mn, d.hull_fade])
		d.queue_free()
		rig.queue_free()
		b.queue_free()
		await get_tree().process_frame
	sea.queue_free()
