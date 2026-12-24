extends SceneTree
## Flying and boating fit, round 3 (11-12): the float line's hand-over, simulated (headless, flat sea at sea level, the
## exported models; skips without gamedata). A boat and the submersible float at buoyancy()'s own line as every craft
## does; the player takes the helm (no pedal, no rudder: VehicleDriver's mark only) and the hull must move to the
## game's line and rest attitude without a jump; he lets go and it must stay there.
## Run: Godot --headless --fixed-fps 72 --path . --script res://scripts/tests/test_float_handover.gd
##   QC_TEST_ONLY=seashark,submersible   these models only
## Checks, per craft: before the helm the height is buoyancy()'s line; no frame of the whole run moves the origin
## more than 3 cm or the pitch more than 0.25 degrees; the hull settles at the game's rest height (5 cm) and, the boats,
## at fLowLodAngOffset (0.5 degrees); 4 s after the player has let go it is still there.

const HZ := 72.0
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	await process_frame
	var VT: GDScript = load("res://scripts/vehicles/vehicle_telemetry.gd")
	var GV: GDScript = load("res://scripts/vehicles/gta_vehicle.gd")
	var VD: GDScript = load("res://scripts/vehicles/vehicle_dynamics.gd")
	if not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	var only: PackedStringArray = OS.get_environment("QC_TEST_ONLY").split(",") if OS.has_environment("QC_TEST_ONLY") else PackedStringArray()
	var x := 3000.0
	for name in ["seashark", "jetmax", "dinghy", "marquis", "submersible"]:
		if (not only.is_empty() and not (name in only)) or not FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % name):
			continue
		var v: RigidBody3D = GV.new()
		root.add_child(v)
		if not v.spawn(name):
			check(false, "%s loads" % name)
			v.queue_free()
			continue
		if not VD.float_fit(v):
			print("skip  %s (an old switch is set: no float line)" % name)
			v.queue_free()
			continue
		v.wait_for_ground = false
		x += 60.0
		var line0: float = VD.float_origin_above_water(v)
		v.global_transform = Transform3D(Basis(), Vector3(x, VD.SEA_LEVEL + line0, 3000.0))
		v.linear_velocity = Vector3.ZERO
		v.angular_velocity = Vector3.ZERO
		v.rider = true
		var want_h: float = VD.float_rest_height(v)
		var want_p := 0.0
		if v.kind == "boat":
			want_p = rad_to_deg(VD.f(VD.sub_of(v.hd, "CBoatHandlingData"), "fLowLodAngOffset", 0.0))
		var worst_dz := 0.0
		var worst_dp := 0.0
		var last_y: float = v.global_position.y
		var last_p := 0.0
		var marks := {}
		# 3 s nobody at the helm, 6 s the player's (his mark each frame, no input), 4 s nobody again
		for i in int(13.0 * HZ):
			var tt := i / HZ
			if tt >= 3.0 and tt < 9.0:
				v.mark_player_driven()
			v.throttle = 0.0
			v.brake = 0.0
			v.steer = 0.0
			await physics_frame
			var y: float = v.global_position.y - VD.SEA_LEVEL
			var p := rad_to_deg(asin(clampf(-v.global_basis.z.y, -1.0, 1.0)))
			if i > 0:
				worst_dz = maxf(worst_dz, absf(y - last_y))
				worst_dp = maxf(worst_dp, absf(p - last_p))
			last_y = y
			last_p = p
			for m in [2.9, 3.5, 4.0, 5.0, 8.9, 12.9]:
				if not marks.has(m) and tt >= m:
					marks[m] = [y, p]
		var s := ""
		for m in [2.9, 3.5, 4.0, 5.0, 8.9, 12.9]:
			s += "  %.1f s: %+.3f m %+.2f deg" % [m, marks[m][0], marks[m][1]]
		print("      %s (buoyancy()'s line %+.3f m, the game's %+.3f m %+.2f deg):%s" % [name, line0, want_h, want_p, s])
		check(absf(float(marks[2.9][0]) - line0) < 0.03, "%s before the helm: at buoyancy()'s line (%+.3f m, the line %+.3f)" % [name, marks[2.9][0], line0])
		check(worst_dz < 0.03 and worst_dp < 0.25, "%s: no jump (the most in one frame: %.1f mm, %.3f degrees)" % [name, worst_dz * 1000.0, worst_dp])
		check(absf(float(marks[8.9][0]) - want_h) < 0.05 and (v.kind != "boat" or absf(float(marks[8.9][1]) - want_p) < 0.5),
			"%s at the helm for 6 s: %+.3f m, %+.2f degrees (the game's line %+.3f m, %+.2f)" % [name, marks[8.9][0], marks[8.9][1], want_h, want_p])
		check(absf(float(marks[12.9][0]) - float(marks[8.9][0])) < 0.03 and absf(float(marks[12.9][1]) - float(marks[8.9][1])) < 0.5,
			"%s 4 s after the player let go: still there (%+.3f m, %+.2f degrees)" % [name, marks[12.9][0], marks[12.9][1]])
		check(not VD.fit_on(v, "SUB" if v.kind == "sub" else "BOAT"), "%s: the fit is off again (the model before sails it)" % name)
		v.queue_free()
		await physics_frame
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
