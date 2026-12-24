extends SceneTree
## Needle angle against speed and rpm for every dashboard layout the exported
## vehicles use (vehicles.meta dashboardType -> dashboard.gfx DIAL_* class), run
## through VehicleDials as the seated player sees it (roadmap step 4, "Vehicles:
## feel round"): the layout number the movie gets, the class's constants
## (TOP_SPEED, *_MIN_ROT / *_MAX_ROT) and the speedo / rev needles' _rotation at
## 0, 50, 100 % of TOP_SPEED and at idle / redline.
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_dials.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _gm(p: GfxPlayer, o: Variant, k: String) -> Variant:
	return p.vm.get_member(o, k) if o != null else null

func _init() -> void:
	var idx := FileAccess.open("res://gamedata/vehicles/index.json", FileAccess.READ)
	if idx == null or not GfxLibrary.has_movie("dashboard"):
		print("skip  (vehicles or dashboard movie not exported)")
		quit(0)
		return
	await process_frame
	var models: Dictionary = JSON.parse_string(idx.get_as_text())
	var by_type := {}
	for m in models:
		var path := "res://gamedata/vehicles/%s/vehicle.json" % m
		if not FileAccess.file_exists(path):
			continue
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		var t := VehicleDials.dash_type_of(d) if d is Dictionary else ""
		if t.is_empty() or VehicleDials.is_aircraft_type(t):
			continue
		if not by_type.has(t):
			by_type[t] = []
		by_type[t].append(m)
	for t in by_type:
		var dl := VehicleDials.new()
		root.add_child(dl)
		dl._setup(t, Vector2i(512, 256))
		await process_frame
		var p := dl.player
		var tl: Variant = p.get_value_path("TIMELINE")
		var dash: Variant = _gm(p, tl, "currentDash")
		var n := VehicleDials.type_number(p, t)
		var top: Variant = _gm(p, dash, "TOP_SPEED")
		var smin: Variant = _gm(p, dash, "SPEED_MIN_ROT")
		var smax: Variant = _gm(p, dash, "SPEED_MAX_ROT")
		var rmin: Variant = _gm(p, dash, "RPM_MIN_ROT")
		var rmax: Variant = _gm(p, dash, "RPM_MAX_ROT")
		var dials: Variant = _gm(p, _gm(p, tl, "CONTENT"), "DIALS")
		var rows := []
		var monotonic := true
		var prev := -INF
		var top_f: float = float(top) if top != null else 170.0
		# gauges round 2 (11-30): VDT_PEYOTE's speedometer is not turned. Its speedo_dialMC is a 150-frame clip whose
		# needle is keyed along the face frame by frame, and SET_DASHBOARD_DIALS steps it:
		# gotoAndStop(floor(getDialAngle(SPEED_MIN_ROT 0, SPEED_MAX_ROT 150, speed / TOP_SPEED 150))), its _rotation
		# staying 0. Such a speedo (more than one frame) is checked by its frame. (The PEYOTE symbol has no rpm_dialMC:
		# the layout has no rev counter; the rpm range printed is BaseVehicleDashboard's default.)
		var sp_clip: Variant = _gm(p, dials, "speedo_dialMC")
		var total: Variant = _gm(p, sp_clip, "_totalframes")
		var stepped := total != null and int(total) > 1
		var frames_ok := true
		for frac in [0.0, 0.5, 1.0]:
			dl.update_car(0.2 + 0.8 * frac, top_f * frac, VehicleDials.REST_FUEL, 0.5, 2)
			await process_frame
			var sr: Variant = _gm(p, sp_clip, "_rotation")
			var rr: Variant = _gm(p, _gm(p, dials, "rpm_dialMC"), "_rotation")
			var fr: Variant = _gm(p, sp_clip, "_currentframe")
			rows.append([frac, sr, rr, fr] if stepped else [frac, sr, rr])
			if stepped:
				# the movie's frame: floor of the dial angle, frames 1..total (gotoAndStop below 1 is frame 1)
				var want := clampi(int(floor(float(smin) + (float(smax) - float(smin)) * frac)), 1, int(total))
				if fr == null or int(fr) != want:
					frames_ok = false
				var a2 := float(fr) if fr != null else -1.0
				if prev > -INF and a2 <= prev:
					monotonic = false
				prev = a2
			elif sr != null:
				# _rotation wraps to -180..180: unwrap against the previous sample
				var a := float(sr)
				while prev > -INF and a < prev - 1.0:
					a += 360.0
				if prev > -INF and a <= prev:
					monotonic = false
				prev = a
		print("  %s (%s) n %d: TOP_SPEED %s, speed %s..%s, rpm %s..%s, needles [frac, speedo, rpm%s] %s" % [t, ", ".join(PackedStringArray(by_type[t])), n,
			top, smin, smax, rmin, rmax, ", speedo frame of %s" % total if stepped else "", rows])
		check(n >= 0 or t == "VDT_DEFAULT", "%s: the movie gets the layout's own number (not VDT_DEFAULT)" % t)
		if stepped:
			check(frames_ok and monotonic, "%s: the speedo's frame follows the speed (frame-stepped speedo, %s frames)" % [t, total])
		elif rows[0][1] != null:
			check(absf(float(rows[0][1]) - float(smin)) < 1.0, "%s: speedo at 0 sits on SPEED_MIN_ROT" % t)
			check(monotonic, "%s: the speedo needle follows the speed" % t)
		dl.queue_free()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
