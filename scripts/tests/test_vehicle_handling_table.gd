extends SceneTree
## Vehicle handling and minimap round (11-01), the user: "match all vehicles to how they should be performing". Every
## drivable car, bike, quad and bicycle (gamedata/vehicles/index.json) on a flat floor, headless, 72 Hz:
##   accel   full throttle from rest for ACCEL_S: 0-100 km/h, top speed (its gear and rev there), and the acceleration
##           in every 4 m/s speed band (gear held, no shift: the game's own bands are measured the same way)
##   brake   full brake from min(100 km/h, 0.9 x top): stopping distance, the mean deceleration (g), and the median
##           deceleration over 0.25 s windows above 6 m/s (the game's figure below is measured that way)
## The game's side (MEASURED, bar/drive_logs: the installed game's own 10-20 drive logs; GAME below, written by the
## round's scratch analysis of those logs: full throttle, flat (|forward z| < 0.03, grade-corrected), no steering,
## clutch in, one gear across the 0.25 s window; full brake windows above 6 m/s; the quickest 0-100 launch on the flat,
## a person driving): judged with the tolerances below. Every model (logged or not) is held to the data-only checks:
## not pinned on its top gear's rev limiter, never over the wiki's top-gear redline speed (fInitialDriveMaxFlatVel x
## 1.2 / 0.9 km/h), a finite 0-100 for any vehicle whose top is past 100 km/h, braking 0.8-3.2 g (the game's
## open-wheel cars ~3 g), no roll-over. Prints the table and writes captures/veh_table/table[_<shard>].csv.
## Run: Godot --headless --path . --fixed-fps 72 --script res://scripts/tests/test_vehicle_handling_table.gd
##   QC_TEST_ONLY=tailgater,nemesis   these models only
##   QC_TABLE_REFS=1                  only the models with game logs
##   QC_SHARD=0/4                     every fourth model from the first

const HZ := 72.0
const ACCEL_S := 60.0
## the game's 10-20 drive logs (bar/drive_logs), MEASURED 11-01: bands {speed band start (m/s): [median accel m/s2,
## samples]}, brake_g (median of full-brake windows, NAN under 20 windows), t100 (the quickest flat launch, NAN none)
const GAME := {
	"bfinjection": {"bands": {4: [9.21, 123], 8: [6.03, 74], 12: [5.63, 106], 16: [5.14, 131], 20: [3.64, 92], 24: [3.25, 80], 28: [2.34, 66]}, "brake_g": NAN, "t100": 5.99},
	"bjxl": {"bands": {4: [8.15, 65], 8: [3.96, 155], 12: [3.68, 227], 16: [3.42, 163], 20: [2.57, 405], 24: [2.19, 357], 28: [1.31, 177]}, "brake_g": NAN, "t100": NAN},
	"bobcatxl": {"bands": {4: [7.02, 117], 8: [2.97, 149], 12: [2.78, 177], 16: [2.63, 128], 20: [1.60, 206], 24: [1.28, 187]}, "brake_g": NAN, "t100": 12.00},
	"buffalo": {"bands": {4: [11.52, 47], 8: [11.98, 23], 12: [5.15, 156], 16: [4.72, 163], 20: [3.69, 183], 24: [2.77, 135], 28: [2.42, 105], 32: [1.55, 86], 36: [1.42, 34]}, "brake_g": 2.33, "t100": 6.74},
	"bullet": {"bands": {4: [9.10, 77], 12: [6.21, 70], 16: [7.21, 68], 20: [4.68, 76], 24: [3.84, 161], 28: [3.63, 152], 32: [2.47, 68], 36: [1.89, 145], 40: [1.32, 86], 44: [2.13, 24]}, "brake_g": 2.22, "t100": 5.99},
	"dloader": {"bands": {4: [7.11, 75], 8: [5.56, 156], 12: [3.66, 278], 16: [1.72, 758], 20: [1.39, 122]}, "brake_g": NAN, "t100": NAN},
	"feltzer2": {"bands": {4: [10.23, 33], 8: [12.72, 22], 12: [10.60, 30], 16: [7.76, 51], 20: [5.63, 63], 28: [5.93, 80], 32: [2.94, 121], 36: [2.51, 103], 40: [1.09, 209], 48: [-0.34, 51]}, "brake_g": NAN, "t100": 5.05},
	"gresley": {"bands": {4: [8.95, 63], 8: [3.85, 69], 12: [3.71, 178], 16: [3.43, 196], 20: [2.33, 306], 24: [2.08, 228], 28: [1.30, 86]}, "brake_g": 1.88, "t100": NAN},
	"nemesis": {"bands": {8: [11.64, 31], 12: [10.28, 29], 16: [5.57, 28], 20: [3.64, 60], 24: [2.97, 76], 28: [1.94, 73], 32: [0.48, 202], 36: [-0.05, 580]}, "brake_g": NAN, "t100": 5.41},
	"picador": {"bands": {4: [11.63, 63], 8: [4.36, 111], 12: [4.12, 325], 16: [3.86, 284], 20: [2.70, 226], 24: [2.30, 74], 28: [1.38, 188], 32: [1.20, 192], 36: [0.61, 344], 40: [0.28, 370]}, "brake_g": 1.97, "t100": NAN},
	"regina": {"bands": {8: [2.44, 207], 12: [2.33, 277], 16: [2.20, 363], 20: [1.30, 736], 24: [1.07, 352], 28: [0.43, 243]}, "brake_g": NAN, "t100": NAN},
	"ruffian": {"bands": {12: [6.96, 40], 16: [6.49, 53], 20: [3.96, 85], 24: [3.37, 119], 28: [2.36, 67]}, "brake_g": NAN, "t100": 4.92},
	"sabregt": {"bands": {4: [7.88, 67], 8: [5.84, 29], 12: [5.08, 152], 16: [4.84, 143], 20: [3.22, 110], 24: [2.92, 235], 28: [2.01, 202], 32: [1.53, 139], 36: [0.96, 370], 40: [0.61, 363], 44: [0.12, 157]}, "brake_g": NAN, "t100": 7.23},
	"sadler": {"bands": {4: [6.87, 26], 20: [1.74, 113], 24: [1.49, 93]}, "brake_g": 2.02, "t100": 12.03},
	"sanchez2": {"bands": {20: [3.27, 66], 24: [2.35, 66], 28: [1.27, 63], 32: [1.16, 67], 36: [0.22, 52]}, "brake_g": NAN, "t100": 5.99},
	"sandking2": {"bands": {4: [8.08, 33], 8: [6.54, 80], 12: [3.76, 155], 16: [3.48, 107], 20: [2.34, 148], 24: [0.60, 394], 28: [1.31, 201], 32: [0.96, 203], 36: [0.35, 36]}, "brake_g": NAN, "t100": 7.66},
	"serrano": {"bands": {8: [4.24, 21], 12: [4.21, 57], 16: [3.54, 74], 28: [1.39, 36]}, "brake_g": NAN, "t100": 8.89},
	"tailgater": {"bands": {4: [8.65, 92], 8: [8.36, 49], 12: [3.76, 216], 16: [3.44, 199], 20: [2.78, 145], 24: [1.93, 113], 28: [1.30, 289], 32: [0.83, 241], 36: [0.32, 237], 40: [-0.11, 247]}, "brake_g": 2.24, "t100": 8.73},
	"tornado3": {"bands": {4: [6.81, 103], 8: [2.84, 359], 12: [2.74, 626], 16: [2.63, 550], 20: [1.59, 892], 24: [1.39, 495], 28: [1.15, 123]}, "brake_g": 1.35, "t100": 13.03},
	"utillitruck2": {"bands": {4: [3.93, 80], 8: [3.88, 139], 12: [3.47, 125], 16: [1.45, 217], 20: [0.95, 307], 24: [0.77, 105], 28: [0.68, 58]}, "brake_g": 1.24, "t100": NAN},
	"voltic": {"bands": {4: [11.40, 76], 8: [11.34, 48], 12: [8.33, 56], 16: [6.97, 76], 20: [5.54, 39], 24: [5.49, 64], 28: [3.97, 61], 32: [3.17, 85], 36: [1.95, 141], 44: [0.44, 79]}, "brake_g": 2.39, "t100": 4.05},
	"voodoo2": {"bands": {4: [6.21, 58], 8: [3.03, 72], 12: [2.87, 132], 16: [2.76, 170], 20: [1.72, 197]}, "brake_g": 1.34, "t100": NAN},
}
## Judged bands: from 8 m/s (the launch band's wheelspin and clutch slip are a person's), at least BAND_MIN_N game
## windows. A band passes within max(BAND_TOL x game, BAND_TOL_ABS); a model passes with BAND_PASS of its bands.
const BAND_MIN_N := 40
const BAND_TOL := 0.30
const BAND_TOL_ABS := 0.7
const BAND_PASS := 0.75
## 0-100: the game's quickest flat launch (a person on a keyboard / pad: the script's launch is cleaner), ours within
## -25 % / +20 % of it. Braking: the game's median, ours within BRAKE_TOL.
const T100_LO := 0.75
const T100_HI := 1.20
const BRAKE_TOL := 0.15
## Braking sanity per class (test_vehicle_sweep's RANGES: what no vehicle of the class does in the game)
const BRAKE_RANGE := {"car": [0.4, 3.2], "quad": [0.4, 3.2], "bike": [0.4, 2.2], "bicycle": [0.3, 2.2]}
## Measured differences the round leaves (FORMATS "Vehicle handling and minimap round (11-01)"): printed with their
## reason, not judged. The game-log ones are one log each, the cause not in the data the physics reads.
const KNOWN := {
	"nemesis": "its one log holds 4th at 36-38 m/s (rpm 0.82, accel ~0, the drive 0.6 x its ratio there); the sanchez2 and ruffian logs, same drag model, match or run above ours",
	"bfinjection": "the game's drive is 1.4 x its fInitialDriveForce x ratio in every gear (strHandlingFlags OFFROAD_ABILITIES_X2; the wheel rays read no surface, one log)",
	"sanchez2": "the game's drive is 1.2 x its ratio in 3rd and 4th (one log; nemesis and ruffian, same class, 0.95-1.0)",
	"feltzer2": "28-36 m/s bands mix 3rd and 4th in the log (80-121 windows), 1.1-1.8 m/s2 above any car's gear-held rate there",
	"sandking2": "8-12 m/s: the game still in 1st; 24-28 m/s: 0.60 m/s2 over 394 windows where the bands either side run 2.3 / 1.3 (an incline the grade filter passes)",
	"utillitruck2": "the game shifts 1 -> 2 at rpm 0.98 (16-18 m/s) where most cars shift at 0.81 (the open first-gear question of the handling-fit round)",
	"verus": "0.31 g: the quads' CBikeHandlingData brake (1 g x fBrakeForce 0.26); no quad brake log (the 10-26 sweep's out-of-range list)",
	"stryder": "4.2 g: three wheels on the cars' brake (the 10-26 sweep's out-of-range list)",
}
## top speed on the flat (test_vehicle_top_speed's GAME_TOP: the band where the game's acceleration falls to ~0)
const GAME_TOP := {"tailgater": [36.0, 42.0], "picador": [40.0, 46.0], "nemesis": [36.0, 40.0], "feltzer2": [48.0, 52.0],
	"voltic": [44.0, 48.0], "sanchez2": [36.0, 40.0]}

var fails := 0
var VT: GDScript
var rows: Array[String] = []
var summary := {}   # class -> [n, judged against the game, passing]

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	await process_frame
	VT = load("res://scripts/vehicles/vehicle_telemetry.gd")
	var f := FileAccess.open("res://gamedata/vehicles/index.json", FileAccess.READ)
	if f == null:
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	var models: Dictionary = JSON.parse_string(f.get_as_text())
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1200, 1, 12000)
	cs.shape = box
	cs.position = Vector3(0, -0.5, -5800)
	body.add_child(cs)
	root.add_child(body)
	var only: PackedStringArray = OS.get_environment("QC_TEST_ONLY").split(",") if OS.has_environment("QC_TEST_ONLY") else PackedStringArray()
	var refs_only := OS.get_environment("QC_TABLE_REFS") not in ["", "0"]
	var shard := [0, 1]
	if OS.has_environment("QC_SHARD"):
		var s := OS.get_environment("QC_SHARD").split("/")
		shard = [int(s[0]), maxi(int(s[1]), 1)]
	var names: Array = models.keys()
	names.sort()
	rows.append("model,class,mass,gears,t100_s,top_ms,top_gear,top_rev,redline_top_ms,wiki_top_ms,brake_from_ms,brake_dist_m,brake_mean_g,brake_med_g,band_ratio_med,game_t100,game_brake_g,game_bands_pass,rolled")
	var i := -1
	var x := -500.0
	for m in names:
		var type := str((models[m] as Dictionary).get("type", ""))
		if not type in ["VEHICLE_TYPE_CAR", "VEHICLE_TYPE_BIKE", "VEHICLE_TYPE_QUADBIKE", "VEHICLE_TYPE_BICYCLE",
				"VEHICLE_TYPE_AMPHIBIOUS_AUTOMOBILE", "VEHICLE_TYPE_AMPHIBIOUS_QUADBIKE", "VEHICLE_TYPE_SUBMARINECAR"]:
			continue
		if not only.is_empty() and not (m in only):
			continue
		if refs_only and not GAME.has(m):
			continue
		i += 1
		if i % int(shard[1]) != int(shard[0]):
			continue
		await _run(str(m), type, Vector3(x, 0.0, 0.0))
		x += 12.0
		if x > 500.0:
			x = -500.0
	print("     summary (class: vehicles, judged against the game's logs, passing those):")
	for c in summary:
		print("       %s: %d, %d judged, %d pass" % [c, summary[c][0], summary[c][1], summary[c][2]])
	var out := "res://captures/veh_table/table%s.csv" % ("" if not OS.has_environment("QC_SHARD") else "_%d" % int(shard[0]))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://captures/veh_table"))
	var fo := FileAccess.open(out, FileAccess.WRITE)
	if fo:
		fo.store_string("\n".join(rows) + "\n")
		print("     wrote %s (%d rows)" % [ProjectSettings.globalize_path(out), rows.size() - 1])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _class(type: String) -> String:
	match type:
		"VEHICLE_TYPE_BIKE": return "bike"
		"VEHICLE_TYPE_QUADBIKE", "VEHICLE_TYPE_AMPHIBIOUS_QUADBIKE": return "quad"
		"VEHICLE_TYPE_BICYCLE": return "bicycle"
	return "car"

func _run(m: String, type: String, at: Vector3) -> void:
	var v = load("res://scripts/vehicles/gta_vehicle.gd").new()
	root.add_child(v)
	if not v.spawn(m):
		print("skip  %s (not exported)" % m)
		v.queue_free()
		await process_frame
		return
	if v.wheels.is_empty():
		v.queue_free()
		await process_frame
		return
	var cls := _class(type)
	await VT.place(self, v, at)
	if v.kind == "bike":
		v.rider = true
	v.engine_on = true
	var hd = v.hd
	# --- accel
	var t := 0.0
	var t100 := NAN
	var top := 0.0
	var top_gear := 0
	var rolled := false
	var bands := {}
	var prev: float = v.speed
	var prev_gear: int = v.gear
	var win: Array[float] = []   # speeds of the last 0.25 s (the game's window)
	var wgear: Array[int] = []
	var wshift: Array[bool] = []
	var nwin := int(0.25 * HZ)
	for k in int(ACCEL_S * HZ):
		v.throttle = 1.0
		v.brake = 0.0
		v.steer = VT.heading_hold(v, Vector3.FORWARD)
		await physics_frame
		t += 1.0 / HZ
		if v.speed > top:
			top = v.speed
			top_gear = v.gear
		if is_nan(t100) and v.speed >= 100.0 / 3.6:
			t100 = t
		win.append(v.speed)
		wgear.append(v.gear)
		wshift.append(v.shift_t > 0.0)
		if win.size() > nwin:
			win.pop_front()
			wgear.pop_front()
			wshift.pop_front()
			if wgear[0] == wgear[-1] and not wshift.has(true) and win[0] >= 4.0:
				var b := int(floorf(win[0] / 4.0)) * 4
				if not bands.has(b):
					bands[b] = []
				(bands[b] as Array).append((win[-1] - win[0]) / (float(nwin - 1) / HZ))
		if VT.rolled_over(v):
			rolled = true
			break
	var red: float = hd.gear_top_speed(hd.gears - 1)
	var top_rev: float = top / red
	var wiki_top: float = hd.f("fInitialDriveMaxFlatVel", 0.0) * 1.2 / 0.9 / 3.6
	# --- brake (from rest again: the same floor)
	await VT.place(self, v, at + Vector3(0, 0, -2000.0 if not rolled else 0.0))
	v.engine_on = true
	var from: float = minf(100.0 / 3.6, 0.9 * top)
	var br := {"dist": NAN, "decel_g": NAN, "from": NAN}
	var brake_med := NAN
	if not rolled and await VT.run_up(self, v, from, 40.0):
		var v0: float = v.speed
		var p0: Vector3 = v.global_position
		var bt := 0.0
		var sp: Array[float] = []
		var dec: Array[float] = []
		for k in int(15.0 * HZ):
			v.throttle = 0.0
			v.brake = 1.0
			v.steer = VT.heading_hold(v, Vector3.FORWARD)
			await physics_frame
			bt += 1.0 / HZ
			sp.append(v.speed)
			if sp.size() > nwin and sp[sp.size() - 1 - nwin] > 6.0:
				dec.append((sp[sp.size() - 1 - nwin] - sp[-1]) / (float(nwin) / HZ) / 9.81)
			if v.speed < 0.3:
				break
		v.brake = 0.0
		br = {"from": v0, "dist": Vector2(p0.x, p0.z).distance_to(Vector2(v.global_position.x, v.global_position.z)),
			"decel_g": v0 / maxf(bt, 0.01) / 9.81}
		if not dec.is_empty():
			dec.sort()
			brake_med = dec[dec.size() / 2]
	# --- judge
	if not summary.has(cls):
		summary[cls] = [0, 0, 0]
	summary[cls][0] += 1
	var line := "%-12s %-7s %5.0f kg %d gears | 0-100 %5.1f s | top %5.1f m/s (gear %d, rev %.2f; wiki %4.1f) | brake from %4.1f: %5.1f m, %.2f g (median %.2f g)" % [
		m, cls, hd.mass, hd.gears, t100, top, top_gear + 1, top_rev, wiki_top, float(br["from"]), float(br["dist"]),
		float(br["decel_g"]), brake_med]
	var ok := true
	var reasons: Array[String] = []
	if rolled:
		ok = false
		reasons.append("rolled over at full throttle")
	if top_rev >= 0.995 and hd.gears > 1:
		ok = false
		reasons.append("pinned on the rev limiter (rev %.3f)" % top_rev)
	if top > wiki_top * 1.02 and wiki_top > 0.0:
		ok = false
		reasons.append("top %.1f over the wiki's top-gear redline %.1f" % [top, wiki_top])
	if top > 100.0 / 3.6 + 1.0 and is_nan(t100):
		ok = false
		reasons.append("no 0-100")
	var brng: Array = BRAKE_RANGE.get(cls, [0.4, 3.2])
	if not is_nan(float(br["decel_g"])) and (float(br["decel_g"]) < float(brng[0]) or float(br["decel_g"]) > float(brng[1])):
		ok = false
		reasons.append("braking %.2f g outside %.1f-%.1f" % [float(br["decel_g"]), brng[0], brng[1]])
	var ratio_med := NAN
	var g_pass := ""
	if GAME.has(m):
		summary[cls][1] += 1
		var g: Dictionary = GAME[m]
		var gb: Dictionary = g["bands"]
		var judged := 0
		var passed := 0
		var ratios: Array[float] = []
		var bl := PackedStringArray()
		for b in gb:
			var gv: Array = gb[b]
			if int(b) < 8 or int(gv[1]) < BAND_MIN_N or not bands.has(int(b)):
				continue
			var ours := _median(bands[int(b)])
			var game := float(gv[0])
			judged += 1
			var good := absf(ours - game) <= maxf(BAND_TOL * absf(game), BAND_TOL_ABS)
			if good:
				passed += 1
			if absf(game) > 0.5:
				ratios.append(ours / game)
			bl.append("%d: %.2f/%.2f%s" % [b, ours, game, "" if good else "!"])
		if not ratios.is_empty():
			ratio_med = _median(ratios)
		g_pass = "%d/%d" % [passed, judged]
		var gl := "       vs game: bands (ours/game m/s2) %s" % ", ".join(bl)
		if judged > 0 and float(passed) < BAND_PASS * float(judged):
			ok = false
			reasons.append("acceleration bands %d of %d within tolerance" % [passed, judged])
		if not is_nan(float(g["t100"])):
			gl += " | 0-100 %.1f / game %.1f" % [t100, float(g["t100"])]
			if is_nan(t100) or t100 < T100_LO * float(g["t100"]) or t100 > T100_HI * float(g["t100"]):
				ok = false
				reasons.append("0-100 %.1f s against the game's %.1f" % [t100, float(g["t100"])])
		if not is_nan(float(g["brake_g"])):
			gl += " | brake %.2f / game %.2f g" % [brake_med, float(g["brake_g"])]
			if is_nan(brake_med) or absf(brake_med - float(g["brake_g"])) > BRAKE_TOL * float(g["brake_g"]):
				ok = false
				reasons.append("braking %.2f g against the game's %.2f" % [brake_med, float(g["brake_g"])])
		if GAME_TOP.has(m):
			var gt: Array = GAME_TOP[m]
			gl += " | top %.1f / game %.0f-%.0f" % [top, gt[0], gt[1]]
			if top < float(gt[0]) - 2.0 or top > float(gt[1]) + 3.0:
				ok = false
				reasons.append("top %.1f against the game's %.0f-%.0f m/s" % [top, gt[0], gt[1]])
		if ok:
			summary[cls][2] += 1
		print("     " + line)
		print(gl)
	else:
		print("     " + line)
	if KNOWN.has(m) and not ok:
		print("known %s %s (not judged: %s)" % [m, "; ".join(reasons), KNOWN[m]])
	else:
		check(ok, "%s %s" % [m, "within the checks" if reasons.is_empty() else "; ".join(reasons)])
	rows.append("%s,%s,%.0f,%d,%.2f,%.2f,%d,%.3f,%.2f,%.2f,%.2f,%.2f,%.3f,%.3f,%.3f,%s,%s,%s,%d" % [m, cls, hd.mass, hd.gears,
		t100, top, top_gear + 1, top_rev, red, wiki_top, float(br["from"]), float(br["dist"]), float(br["decel_g"]),
		brake_med, ratio_med, str(GAME.get(m, {}).get("t100", "")), str(GAME.get(m, {}).get("brake_g", "")), g_pass,
		1 if rolled else 0])
	v.queue_free()
	await process_frame

static func _median(a: Array) -> float:
	if a.is_empty():
		return NAN
	var s := a.duplicate()
	s.sort()
	return float(s[s.size() / 2])
