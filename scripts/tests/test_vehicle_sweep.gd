extends SceneTree
## Every exported vehicle through the telemetry set (vehicles round 10-26; VehicleTelemetry), headless, on a flat floor
## (and open water for boats), against its class's expected ranges, plus the handling field audit (HandlingFields:
## every field of every vehicle's handling.meta record is either applied or listed as not applied with its reason).
## A vehicle "verified" has run its class's whole set with every number in range. Prints, per class, N of M verified
## and the out-of-range ones; writes every number to captures/veh_sweep/sweep[_<shard>].csv.
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_sweep.gd
##   QC_TEST_ONLY=mesa,sanchez     these models only
##   QC_SHARD=0/3                  every third model from the first (three processes cover the set)
##   QC_SWEEP_QUICK=1              the cheap runs only (accel, circle, step / takeoff / hover / boat)
##   QC_SWEEP_RUNS=circle,step     these runs only

## (loaded at run time, after the autoloads: a preload compiles GtaVehicle's chain before the Game autoload exists and
## its static initialisers are then skipped: the plates' random generator was null)
var VT: GDScript
var HF: GDScript

## The class ranges (INFERRED sanity bounds of GTA V's vehicles, not fits: what no vehicle of the class does in the
## game; the lawn mower tops out at 7 m/s, the open-wheel cars brake at ~3 g, a chopper barely lifts its front, the
## airliners' rudders are weak). [min, max] per measure; NAN bounds are open.
const RANGES := {
	"car": {"vmax": [5.0, 110.0], "decel_g": [0.4, 3.2], "circle.rolled": [0.0, 0.0], "step.rolled": [0.0, 0.0],
		"slalom.rolled": [0.0, 0.0], "circle.roll": [-8.0, 8.0], "step.roll_peak": [0.0, 25.0], "rest_tilt": [0.0, 6.0],
		# (cars' half stick is logged, not judged: the 10-20 drive logs' free-driving medians, tailgater 20.8 deg/s at
		# 8-14 m/s and 9.3 at 14-22, sandking2 10.1, sit below the scripted steer steps the cars' steering was fitted on
		# (the angle lags the stick in free driving); ours 23-37 / 18-29)
		},
	"bike": {"vmax": [6.0, 90.0], "decel_g": [0.4, 2.2], "circle.rolled": [0.0, 0.0], "slalom.rolled": [0.0, 0.0],
		"wheelie.pitch_peak": [3.0, 120.0], "stoppie.pitch_min": [-90.0, -3.0], "plain_brake.stoppie_s": [0.0, 0.3],
		# MEASURED (10-20 drive logs, raw half stick: ruffian / nemesis / sanchez2 medians 22-47 deg/s at 8-14 m/s, 13-24
		# at 14-22 m/s), widened by half for the spread between bikes
		"half11.yaw_rate": [11.0, 70.0], "half18.yaw_rate": [6.0, 36.0]},
	"bicycle": {"vmax": [5.0, 25.0], "decel_g": [0.3, 2.2], "circle.rolled": [0.0, 0.0]},
	"plane": {"takeoff.t_off": [2.0, 40.0], "takeoff.climb_8s": [10.0, NAN], "takeoff.roll_dev": [0.0, 20.0],
		"rates.roll_rate": [15.0, 320.0], "rates.pitch_rate": [2.0, 150.0], "rates.yaw_rate": [0.3, 60.0],
		"rates.hands_off_roll": [0.0, 20.0]},
	"heli": {"hover.climb_4s": [5.0, NAN], "hover.hover_vz": [-2.0, 2.0], "hover.roll_rate_1s": [5.0, 250.0],
		"hover.pitch_rate_1s": [5.0, 250.0], "hover.yaw_rate_1s": [5.0, 250.0]},
	"boat": {"boat.float_y": [-2.5, 2.5], "boat.vmax": [4.0, 60.0], "boat.yaw_rate": [2.0, 120.0], "boat.tilt": [0.0, 40.0]},
	"sub": {"boat.float_y": [-4.0, 2.5]},
}

var fails := 0
var rows: Array[String] = []
var counts := {}     # class -> [verified, total]
var flagged := {}    # class -> [model: reasons]

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	await process_frame
	VT = load("res://scripts/vehicles/vehicle_telemetry.gd")
	HF = load("res://scripts/vehicles/handling_fields.gd")
	var f := FileAccess.open("res://gamedata/vehicles/index.json", FileAccess.READ)
	if f == null:
		print("skip  (gamedata/vehicles not exported)")
		quit(0)
		return
	var models: Dictionary = JSON.parse_string(f.get_as_text())
	_floor()
	if OS.has_environment("QC_SWEEP_ROWS"):
		await _rows(OS.get_environment("QC_SWEEP_ROWS"))
		print("%d failure(s)" % fails)
		quit(1 if fails > 0 else 0)
		return
	var only: PackedStringArray = OS.get_environment("QC_TEST_ONLY").split(",") if OS.has_environment("QC_TEST_ONLY") else PackedStringArray()
	var shard := [0, 1]
	if OS.has_environment("QC_SHARD"):
		var s := OS.get_environment("QC_SHARD").split("/")
		shard = [int(s[0]), maxi(int(s[1]), 1)]
	# (QC_TEST_ONLY models with an export but no index entry are run as cars: a partial index.json, e.g. one a
	# single-class export rewrote, still lets the named models run)
	for m in only:
		if not models.has(m) and FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % m):
			models[m] = {"type": "VEHICLE_TYPE_CAR"}
			print("note  %s: not in index.json, run as a car" % m)
	var names: Array = models.keys()
	names.sort()
	# the field audit: every vehicle's handling fields, applied or listed (cheap: the whole set in every shard 0)
	if shard[0] == 0:
		_audit(names)
	var i := -1
	for m in names:
		i += 1
		if not only.is_empty() and not (m in only):
			continue
		if i % shard[1] != shard[0]:
			continue
		await _vehicle(str(m), str(models[m].get("type", "")))
	_write()
	print("")
	print("== vehicles verified per class (telemetry set in the class ranges)")
	var classes: Array = counts.keys()
	classes.sort()
	for c in classes:
		print("  %-10s %d of %d" % [c, counts[c][0], counts[c][1]])
		for line in flagged.get(c, []):
			print("      %s" % line)
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## Steering and braking fit (11-11). QC_SWEEP_ROWS=<rows csv> (bar/veh_telemetry_rows.csv: the real game's capture
## rows, tools/gta5_capture/QuestCityVehTelemetry.3.cs): every car row is run on our side through the same phases and
## inputs (VehicleTelemetry.row) and written frame by frame in the logger's own format to QC_SWEEP_ROWS_OUT (default
## captures/veh_telemetry/<name>.csv); scripts/vehicles/tools/veh_telemetry_compare.py lays them against the game's
## bar/veh_telemetry/<name>.csv. QC_TEST_ONLY=<models> narrows it. Rows of other classes' tests are skipped.
func _rows(path: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		check(false, "QC_SWEEP_ROWS: %s opens" % path)
		return
	var dir := OS.get_environment("QC_SWEEP_ROWS_OUT") if OS.has_environment("QC_SWEEP_ROWS_OUT") else ProjectSettings.globalize_path("res://captures/veh_telemetry")
	DirAccess.make_dir_recursive_absolute(dir)
	var only: PackedStringArray = OS.get_environment("QC_TEST_ONLY").split(",") if OS.has_environment("QC_TEST_ONLY") else PackedStringArray()
	var n := 0
	var x := -4500.0
	while not f.eof_reached():
		var line := f.get_line().strip_edges()
		if line.is_empty() or line.begins_with("#") or line.begins_with("name,"):
			continue
		var c := line.split(",")
		if c.size() < 7 or not (c[6].split(":")[0] in VT.ROW_TESTS) or (not only.is_empty() and not (c[1] in only)):
			continue
		if not FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % c[1]):
			print("skip  %s (%s not exported)" % [c[0], c[1]])
			continue
		var v := GtaVehicle.new()
		root.add_child(v)
		if not v.spawn(c[1]):
			check(false, "%s loads" % c[1])
			v.queue_free()
			continue
		await VT.place(self, v, Vector3(x, 0.0, 5500.0))
		x += 150.0
		if x > 800.0:
			x = -4500.0
		v.rider = true
		var o := FileAccess.open(dir.path_join(c[0] + ".csv"), FileAccess.WRITE)
		o.store_line("# questcity_veh_telemetry v2 source=questcity")
		o.store_line("# model=%s test=%s" % [c[1], c[6]])
		o.store_line("# handling mass=%s steering_lock=%s traction_max=%s brake_force=%s" % [v.hd.mass, v.hd.steer_lock,
			v.hd.f("fTractionCurveMax"), v.hd.f("fBrakeForce")])
		o.store_line(VT.ROW_HEADER)
		VT.row_game = {}
		if OS.has_environment("QC_ROW_GAME"):
			VT.load_row_game(OS.get_environment("QC_ROW_GAME").path_join(c[0] + ".csv"))   # (round 5: the game's own throttle)
		var ok: bool = await VT.row(self, v, c[6], o)
		o.close()
		n += 1
		print("  row %s (%s %s): %s" % [c[0], c[1], c[6], "written" if ok else "the run-up did not reach its speed"])
		v.queue_free()
		await process_frame
	print("%d rows -> %s" % [n, dir])

func _floor() -> void:
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(6000, 1, 12000)   # x -5000..1000 (the sea, no floor, beyond x 1000)
	cs.shape = box
	cs.position = Vector3(-2000, -0.5, 0)
	body.add_child(cs)
	root.add_child(body)

## The class a vehicle is judged as (VehicleDynamics.kind_of; bicycles apart from motorbikes; trains / trailers: none).
static func class_of(v: GtaVehicle, type: String) -> String:
	if type == "VEHICLE_TYPE_BICYCLE":
		return "bicycle"
	if type == "VEHICLE_TYPE_TRAILER":
		return "trailer"
	match v.kind:
		"bike":
			return "car" if type == "VEHICLE_TYPE_QUADBIKE" else "bike"
		"heli":
			return "heli"
		"plane":
			return "plane"
		"boat":
			return "car" if type in ["VEHICLE_TYPE_AMPHIBIOUS_AUTOMOBILE", "VEHICLE_TYPE_AMPHIBIOUS_QUADBIKE"] else "boat"
		"sub":
			return "sub"
		"train":
			return "train"
	return "car"

var _x := -4500.0

func _vehicle(m: String, type: String) -> void:
	var v := GtaVehicle.new()
	root.add_child(v)
	if not v.spawn(m):
		check(false, "%s loads" % m)
		v.queue_free()
		return
	var cls := class_of(v, type)
	var quick := OS.get_environment("QC_SWEEP_QUICK") not in ["", "0"]
	var r := {}
	if not counts.has(cls):
		counts[cls] = [0, 0]
	counts[cls][1] += 1
	if cls in ["train", "trailer"]:
		print("  %s (%s): not driven on its own (a train carriage / a trailer): the field audit only" % [m, cls])
		counts[cls][0] += 1
		v.queue_free()
		await process_frame
		return
	var at := Vector3(_x, 0.0, 5000.0)
	_x += 60.0
	if _x > 800.0:
		_x = -4500.0
	var t0 := Time.get_ticks_msec()
	match cls:
		"car", "bike", "bicycle":
			await VT.place(self, v, at)
			r["rest_tilt"] = VT.tilt_deg(v)
			if cls != "car":
				v.rider = true
			if _want("accel"):
				_merge(r, "", await VT.accel(self, v))
			if not quick and _want("brake"):
				await VT.place(self, v, at)
				var b: Dictionary = await VT.brake(self, v, minf(100.0 / 3.6, float(r.get("vmax", 30.0)) * 0.9))
				_merge(r, "", {"decel_g": b.get("decel_g", NAN), "brake_dist": b.get("dist", NAN), "brake_from": b.get("from", NAN), "brake_dive": b.get("dive", NAN)})
			if _want("circle"):
				await VT.place(self, v, at)
				_merge(r, "circle.", await VT.circle(self, v))
			if cls == "car" and _want("step"):
				await VT.place(self, v, at)
				# (the slow ones: the golf caddy, the Airtug, at 0.8 of their top speed)
				_merge(r, "step.", await VT.step(self, v, minf(VT.STEP_SPEED, float(r.get("vmax", VT.STEP_SPEED / 0.8)) * 0.8)))
			if not quick and _want("slalom"):
				await VT.place(self, v, at)
				_merge(r, "slalom.", await VT.slalom(self, v))
			if cls in ["bike", "car"] and _want("half"):
				# half stick at 11 and 18 m/s, against the 10-20 drive logs' medians (bikes: ruffian, nemesis, sanchez2; cars:
				# tailgater, sandking2)
				for sp in [11.0, 18.0]:
					await VT.place(self, v, at)
					_merge(r, "half%d." % int(sp), await VT.circle(self, v, sp, 0.5))
			if cls == "bike":
				if _want("wheelie"):
					await VT.place(self, v, at)
					_merge(r, "wheelie.", await VT.wheelie(self, v))
					for lean in [0.0, 0.5]:
						await VT.place(self, v, at)
						_merge(r, "hold%.0f." % (lean * 10.0), await VT.wheelie_hold(self, v, lean))
				if _want("stoppie"):
					await VT.place(self, v, at)
					_merge(r, "stoppie.", await VT.stoppie(self, v))
				if not quick and _want("plain_brake"):
					await VT.place(self, v, at)
					var pb: Dictionary = await VT.bike_brake_plain(self, v)
					r["plain_brake.stoppie_s"] = pb.get("stoppie_s", NAN)
		"plane":
			await VT.place(self, v, Vector3(-3000.0 + _x * 0.1, 0.0, 4000.0))
			if _want("takeoff"):
				_merge(r, "takeoff.", await VT.takeoff(self, v))
			if not quick and _want("rates"):
				_merge(r, "rates.", await VT.plane_rates(self, v, 600.0))
		"heli":
			await VT.place(self, v, at)
			_merge(r, "hover.", await VT.heli(self, v))
		"boat", "sub":
			v.global_position = Vector3(1500.0 + float(counts[cls][1]) * 40.0, 1.0, 0.0)
			v.wait_for_ground = false
			_merge(r, "boat.", await VT.boat(self, v))
	var bad := _judge(cls, r)
	var line := "%s,%s,%s" % [m, cls, ",".join(r.keys().map(func(k): return "%s=%s" % [k, _fmt(r[k])]))]
	rows.append(line)
	print("  %s [%s] %.1f s: %s" % [m, cls, (Time.get_ticks_msec() - t0) / 1000.0, " ".join(r.keys().map(func(k): return "%s %s" % [k, _fmt(r[k])]))])
	if bad.is_empty():
		counts[cls][0] += 1
	else:
		if not flagged.has(cls):
			flagged[cls] = []
		flagged[cls].append("%s: %s" % [m, "; ".join(bad)])
		printerr("  OUT OF RANGE %s [%s]: %s" % [m, cls, "; ".join(bad)])
	v.queue_free()
	await process_frame

## QC_SWEEP_RUNS=circle,step: only these runs (all by default)
static func _want(run: String) -> bool:
	if not OS.has_environment("QC_SWEEP_RUNS"):
		return true
	return run in OS.get_environment("QC_SWEEP_RUNS").split(",")

static func _fmt(x) -> String:
	if typeof(x) == TYPE_FLOAT:
		return "nan" if is_nan(x) else "%.3f" % x
	return str(x)

static func _merge(r: Dictionary, prefix: String, d: Dictionary) -> void:
	for k in d:
		r[prefix + str(k)] = d[k]

func _judge(cls: String, r: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var rg: Dictionary = RANGES.get(cls, {})
	for k in rg:
		if not r.has(k):
			continue
		var x := float(r[k])
		var lo := float(rg[k][0])
		var hi := float(rg[k][1])
		if is_nan(x):
			out.append("%s not measured" % k)
		elif (not is_nan(lo) and x < lo) or (not is_nan(hi) and x > hi):
			out.append("%s %.2f outside [%s, %s]" % [k, x, _fmt(lo), _fmt(hi)])
	return out

## Every handling field of every exported vehicle is in HandlingFields (applied, or not applied with a reason).
func _audit(names: Array) -> void:
	var unknown := {}
	var seen := {}
	for m in names:
		var j: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/vehicles/%s/vehicle.json" % m))
		if not (j is Dictionary):
			continue
		var h: Dictionary = (j as Dictionary).get("handling", {})
		for k in (h.get("values", {}) as Dictionary):
			seen["CHandlingData." + str(k)] = true
		for s in h.get("sub", []):
			var t := str((s as Dictionary).get("type", ""))
			for k in (s as Dictionary):
				if str(k) != "type":
					seen[t + "." + str(k)] = true
	var applied := 0
	var listed := 0
	for key in seen:
		var st: String = HF.status(key)
		if st == "":
			unknown[key] = true
		elif st.begins_with("applied"):
			applied += 1
		else:
			listed += 1
	var u: Array = unknown.keys()
	u.sort()
	print("  handling fields seen: %d (applied %d, not applied with a reason %d, unknown %d%s)" % [seen.size(), applied, listed,
		u.size(), (": " + ", ".join(u)) if not u.is_empty() else ""])
	check(u.is_empty(), "every handling field of every exported vehicle is accounted for (HandlingFields)")

func _write() -> void:
	var dir := "res://captures/veh_sweep"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var name := "sweep.csv" if not OS.has_environment("QC_SHARD") else "sweep_%s.csv" % OS.get_environment("QC_SHARD").replace("/", "of")
	var f := FileAccess.open(dir.path_join(name), FileAccess.WRITE)
	if f == null:
		return
	f.store_line("# vehicles round 10-26 telemetry sweep (scripts/tests/test_vehicle_sweep.gd): model, class, key=value ...")
	for line in rows:
		f.store_line(line)
