extends SceneTree
## Headless checks of the main-thread round 2 (11-10):
## * QcEnv (scripts/core/qc_env.gd): `--qc-env=` words set the QC_ switches (and only those); it is the project's
##   first autoload, so the switches are there before any other script loads; run with
##   `-- --qc-env=QC_T2_PROBE=7,NOT_QC=1` the test also checks its own command line was applied before this script ran.
## * VehicleHull (scripts/vehicles/vehicle_hull.gd): the reduced hull is a subset of the points, inside the full
##   hull, and nowhere more than the bound from it (checked against directions it was not built from and by a second
##   measure against the engine's own hull of the result); a box keeps its 8 corners; a car-like body with a small roof sign keeps the sign; the worker-thread path
##   (request / pump) gives the same points as reduce_sync; QC_OLD_HULL_FULL leaves the shape alone.
## * With the vehicles pack (res://gamedata/vehicles): every vehicle's hull (its manifest's points with the body's
##   floor and kerb lifts left out: the lifts only raise points) reduced, the error measured for each: all <= 3 cm,
##   the worst and the point counts printed. Skips without the pack.
## * The radar's blips kept across a changed set (GfxRadar._blips_keep): a scripted run of set changes (a blip added at
##   the end, one removed, a colour changed, one put in before the others, two swapped, all gone and back) gives the
##   same blip sprites in the same draw order at the same places, visible flags and colours as making them all again
##   (QC_OLD_BLIP_INCR), with fewer sprites attached. Skips without the UI pack.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_main_thread2_1110.gd [-- --qc-env=QC_T2_PROBE=7,NOT_QC=1]

const QcEnvScript := preload("res://scripts/core/qc_env.gd")

## what the engine's own hull of a point set may differ from the exact one (its builder's coordinate grid), m
const ENGINE_GRID_M := 0.002

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## The furthest the full set reaches beyond the reduced one along `n` directions spread over the sphere (a lower bound
## of the Hausdorff distance, from directions the reduction did not use).
func _support_gap(full: PackedVector3Array, red: PackedVector3Array, n: int) -> float:
	var worst := 0.0
	for i in n:
		# Fibonacci sphere
		var y := 1.0 - 2.0 * (float(i) + 0.5) / float(n)
		var r := sqrt(maxf(1.0 - y * y, 0.0))
		var a := float(i) * 2.399963229728653
		var d := Vector3(cos(a) * r, y, sin(a) * r)
		var fa := -INF
		var fb := -INF
		for q in full:
			fa = maxf(fa, q.dot(d))
		for q in red:
			fb = maxf(fb, q.dot(d))
		worst = maxf(worst, fa - fb)
	return worst

func _is_subset(red: PackedVector3Array, full: PackedVector3Array) -> bool:
	var have := {}
	for q in full:
		have[q] = true
	for q in red:
		if not have.has(q):
			return false
	return true

func _ellipsoid(n: int, sd: int) -> PackedVector3Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = sd
	var pts := PackedVector3Array()
	for i in n:
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		pts.append(Vector3(d.x * 1.0, d.y * 0.7, d.z * 2.4) * (1.0 if i % 3 != 0 else rng.randf()))
	return pts

func _run() -> void:
	# -- QcEnv
	check(str(ProjectSettings.get_setting("autoload/QcEnv", "")).ends_with("qc_env.gd"), "QcEnv is an autoload")
	var first := ""
	for p in ProjectSettings.get_property_list():
		if str(p["name"]).begins_with("autoload/"):
			first = str(p["name"])
			break
	check(first == "autoload/QcEnv", "QcEnv is the first autoload (%s)" % first)
	OS.set_environment("QC_T2_A", "")
	var n := int(QcEnvScript.apply(PackedStringArray(["--world=quest", "--qc-env=QC_T2_A=1,QC_T2_B=x=y,OTHER=2", "--qc-env=QC_T2_C=3"])))
	check(n == 3 and OS.get_environment("QC_T2_A") == "1" and OS.get_environment("QC_T2_B") == "x=y" and OS.get_environment("QC_T2_C") == "3",
		"QcEnv.apply sets the QC_ switches of every --qc-env word (%d)" % n)
	check(not OS.has_environment("OTHER") or OS.get_environment("OTHER") != "2", "QcEnv.apply leaves other names alone")
	if "--qc-env=QC_T2_PROBE=7,NOT_QC=1" in OS.get_cmdline_user_args():
		# (set by the autoload's _init, before this script was loaded: a static var here would have seen it)
		check(OS.get_environment("QC_T2_PROBE") == "7" and str((QcEnvScript.applied as Dictionary).get("QC_T2_PROBE", "")) == "7",
			"the command line's --qc-env was applied by the autoload before the test's script ran")
	else:
		print("     (run with `-- --qc-env=QC_T2_PROBE=7,NOT_QC=1` for the autoload's own pass)")

	# -- VehicleHull
	var tol := 0.03
	var box := PackedVector3Array()
	for x in [-1.0, 1.0]:
		for y in [-0.5, 0.5]:
			for z in [-2.0, 2.0]:
				box.append(Vector3(x, y, z))
	for i in 200:
		box.append(Vector3(sin(i * 1.7) * 0.9, cos(i * 2.3) * 0.45, sin(i * 0.37) * 1.9))   # inside
	var rb: Dictionary = VehicleHull.reduce_sync(box, tol)
	check((rb["points"] as PackedVector3Array).size() == 8 and float(rb["err"]) < 1e-5, "hull: a box keeps its 8 corners (%d points, err %.5f)" % [
		(rb["points"] as PackedVector3Array).size(), float(rb["err"])])
	var ball := _ellipsoid(900, 11)
	var t0 := Time.get_ticks_usec()
	var re: Dictionary = VehicleHull.reduce_sync(ball, tol)
	var us := Time.get_ticks_usec() - t0
	var red: PackedVector3Array = re["points"]
	var gap := _support_gap(ball, red, 2000)
	check(red.size() < ball.size() / 3 and _is_subset(red, ball), "hull: an ellipsoid of %d points -> %d of its own points (%d rounds, %d ms)" % [
		ball.size(), red.size(), int(re["rounds"]), us / 1000])
	check(float(re["err"]) <= tol + 1e-6 and gap <= float(re["err"]) + 1e-4, "hull: reported error %.4f m <= %.2f, and no direction of 2000 reaches further (%.4f)" % [
		float(re["err"]), tol, gap])
	# the engine's own hull of the result (the physics shape's faces) is as far from the points as reported
	var eng := VehicleHull.distance_to_triangles(ball, VehicleHull.hull_triangles(red))
	# (the engine's hull builder snaps the corners to a grid of the extent / 10216, Bullet's btConvexHullComputer: 0.5 mm
	# on a 5 m body, so its faces sit up to about a millimetre off the exact ones; ENGINE_GRID_M allows for it)
	check(absf(eng - float(re["err"])) < ENGINE_GRID_M, "hull: measured against the engine's hull of the result: %.5f m (reported %.5f)" % [eng, float(re["err"])])
	# tighter bound, more points; looser, fewer
	var r1: Dictionary = VehicleHull.reduce_sync(ball, 0.01)
	var r3: Dictionary = VehicleHull.reduce_sync(ball, 0.10)
	check((r1["points"] as PackedVector3Array).size() > red.size() and (r3["points"] as PackedVector3Array).size() < red.size()
		and float(r1["err"]) <= 0.01 + 1e-6 and float(r3["err"]) <= 0.10 + 1e-6,
		"hull: the bound drives the count (1 cm: %d, 3 cm: %d, 10 cm: %d points)" % [(r1["points"] as PackedVector3Array).size(), red.size(),
		(r3["points"] as PackedVector3Array).size()])
	# a car-like body with a taxi's roof sign (a 0.3 x 0.14 x 0.1 m box on the roof): the sign stays covered
	var car := PackedVector3Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	for i in 500:
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		car.append(Vector3(d.x * 0.95, 0.75 + d.y * 0.6, d.z * 2.3))
	var sign_top := 0.75 + 0.6 + 0.14
	for x in [-0.15, 0.15]:
		for z in [-0.05, 0.05]:
			car.append(Vector3(x, sign_top, z))
	var rc: Dictionary = VehicleHull.reduce_sync(car, tol)
	var top := -INF
	for q in rc["points"] as PackedVector3Array:
		top = maxf(top, q.y)
	check(float(rc["err"]) <= tol + 1e-6 and sign_top - top <= tol + 1e-6, "hull: a roof sign 0.14 m above the roof stays covered (top %.3f of %.3f m, %d -> %d points, err %.4f)" % [
		top, sign_top, car.size(), (rc["points"] as PackedVector3Array).size(), float(rc["err"])])
	# the worker path: the shape's points swapped to the same set
	var sh := ConvexPolygonShape3D.new()
	sh.points = ball
	VehicleHull.OLD_HULL_FULL = false
	VehicleHull.request("test|ball", ball, sh)
	var guard := 0
	while (VehicleHull._jobs as Array).size() > 0 and guard < 100000:
		VehicleHull.pump()
		OS.delay_usec(200)
		guard += 1
	check(sh.points == red and (VehicleHull.report.get("test|ball", []) as Array).size() == 5 and int(VehicleHull.report["test|ball"][1]) == red.size(),
		"hull: request / pump (the scans on a worker thread) swaps the shape to the same %d points (%d pumps; shape %d, report %s)" % [red.size(), guard,
		sh.points.size(), str(VehicleHull.report.get("test|ball"))])
	var sh2 := ConvexPolygonShape3D.new()
	sh2.points = ball
	VehicleHull.OLD_HULL_FULL = true
	VehicleHull.request("test|ball_old", ball, sh2)
	VehicleHull.finish_all()
	check(sh2.points.size() == ball.size() and not VehicleHull.report.has("test|ball_old"), "hull: QC_OLD_HULL_FULL leaves the full points")
	VehicleHull.OLD_HULL_FULL = false

	# -- every vehicle of the pack
	var vdir := "res://gamedata/vehicles"
	if not DirAccess.dir_exists_absolute(vdir):
		print("SKIP every vehicle's hull: no %s" % vdir)
	else:
		var worst := 0.0
		var worst_m := ""
		var n_models := 0
		var sum_from := 0
		var sum_to := 0
		var most := 0
		var most_m := ""
		var over := PackedStringArray()
		var lines := PackedStringArray()
		var eng_worst := 0.0
		var tv := Time.get_ticks_usec()
		for m in DirAccess.get_directories_at(vdir):
			var mp := "%s/%s/vehicle.json" % [vdir, m]
			if not FileAccess.file_exists(mp):
				continue
			var man: Variant = JSON.parse_string(FileAccess.get_file_as_string(mp))
			if not (man is Dictionary) or not ((man as Dictionary).get("hull") is Array):
				continue
			var pts := PackedVector3Array()
			for p in (man as Dictionary)["hull"]:
				pts.append(Vector3(p[0], p[1], p[2]))
			if pts.size() < 5:
				continue
			var r: Dictionary = VehicleHull.reduce_sync(pts, tol)
			var k := (r["points"] as PackedVector3Array).size()
			n_models += 1
			sum_from += pts.size()
			sum_to += k
			var e := float(r["err"])
			# the bounding box (the body's inertia and centre of mass) is unchanged within the bound
			var ymax := -INF
			var ymax_r := -INF
			for q in pts:
				ymax = maxf(ymax, q.y)
			for q in r["points"] as PackedVector3Array:
				ymax_r = maxf(ymax_r, q.y)
			# (the error again, against the engine's own hull of the reduced points: the shape the physics uses)
			var e_eng := VehicleHull.distance_to_triangles(pts, VehicleHull.hull_triangles(r["points"])) if k < pts.size() else 0.0
			eng_worst = maxf(eng_worst, absf(e_eng - e))
			if e > tol + 1e-6 or e_eng > tol + ENGINE_GRID_M or ymax - ymax_r > tol + 1e-6 or not _is_subset(r["points"], pts):
				over.append("%s (err %.4f, engine hull %.4f, top -%.4f)" % [m, e, e_eng, ymax - ymax_r])
			if e > worst:
				worst = e
				worst_m = m
			if k > most:
				most = k
				most_m = m
			if m in ["taxi", "bus", "tailgater", "jet", "taco", "pcj", "police", "frogger"]:
				lines.append("%s %d -> %d (%.1f cm, top -%.1f cm)" % [m, pts.size(), k, e * 100.0, (ymax - ymax_r) * 100.0])
		print("     vehicles: %d models in %.1f s, points %d -> %d (mean %.0f -> %.0f a hull), the worst error %.4f m (%s), the most points %d (%s)" % [
			n_models, (Time.get_ticks_usec() - tv) / 1e6, sum_from, sum_to, float(sum_from) / maxi(n_models, 1), float(sum_to) / maxi(n_models, 1),
			worst, worst_m, most, most_m])
		print("     the engine's hull of each result agrees with the reported error within %.6f m" % eng_worst)
		check(eng_worst < ENGINE_GRID_M, "hull: each vehicle's error measured against the engine's hull of its result agrees within %.1f mm (worst %.2f mm)" % [
			ENGINE_GRID_M * 1000.0, eng_worst * 1000.0])
		print("     ", "; ".join(lines))
		check(n_models > 0 and over.is_empty(), "hull: every vehicle of the pack (%d) is within %.0f cm of its full hull, its top included%s" % [
			n_models, tol * 100.0, "" if over.is_empty() else ": NOT " + ", ".join(over)])

	await _blips()
	print("test_main_thread2_1110: %d failures" % fails)
	quit(1 if fails > 0 else 0)

## The blip sets of the scripted run, by frame.
func _blip_script(i: int) -> Variant:
	var wp := ["radar_waypoint", Vector2(230.0, -900.0), "HUD_COLOUR_YELLOW", false, 1.0]
	var lv := ["radar_level", Vector2(800.0, -300.0), "", false, 1.0]
	var ga := ["radar_garage", Vector2(160.0, -960.0), "", true, 0.8]
	var lv2 := ["radar_level", Vector2(-300.0, 500.0), "HUD_COLOUR_RED", false, 1.0]
	match i:
		2: return [wp]
		6: return [wp, lv]                 # one added at the end
		10: return [wp, lv, ga]            # another
		14: return [wp, lv, ga, lv2]       # the same sprite in another colour
		18: return [wp, ga, lv2]           # one removed from the middle
		22: return [lv, wp, ga, lv2]       # one put in before the others
		26: return [wp, lv, ga, lv2]       # two swapped
		30: return [wp, lv, ga, ["radar_level", Vector2(-300.0, 500.0), "HUD_COLOUR_BLUE", false, 1.0]]   # a colour changed
		34: return []                      # all gone
		38: return [ga, wp]                # and back
		42: return [ga, wp, wp.duplicate(), wp.duplicate()]   # three of a kind
		46: return [ga, wp, wp.duplicate()]
	return null

## One run of the script: per frame, the blip sprites in the root's draw order as [kind, colour, matrix, visible, the
## colour transform's multipliers].
func _blip_run(old: bool) -> Array:
	GfxRadar.OLD_BLIP_INCR = old
	var vp := SubViewport.new()
	vp.size = Vector2i(764, 544)
	root.add_child(vp)
	var rd := GfxRadar.new()
	rd.scale = Vector2(4, 4)
	vp.add_child(rd)
	await process_frame
	var out: Array = []
	if rd.fg == null or rd.fg.root_clip() == null or rd.map_clip == null:
		vp.queue_free()
		return [null]
	rd.fg.paused = true
	for i in 50:
		var l: Variant = _blip_script(i)
		if l != null:
			rd.set_blips(l)
		rd.world_pos = Vector2(195.0 + i * 0.37, -934.0 + i * 0.21)
		rd.heading = i * 1.7
		rd._process(1.0 / 72.0)
		var fr: Array = []
		for c in rd.fg.root_clip().children:
			var k := (rd._blip_sprites as Array).find(c)
			if k >= 0:
				var b: Array = rd.blip_list[k]
				var sp: GfxSprite = c
				fr.append([b[0], b[2], sp.matrix, sp.visible, str(sp.cxform.mul) if sp.cxform != null else ""])
		out.append(fr)
	out.append([rd.blip_attaches, rd.blip_full_rebuilds, rd.blip_rebuilds])
	vp.queue_free()
	return out

func _blips() -> void:
	if not DirAccess.dir_exists_absolute("res://gamedata/ui"):
		print("SKIP radar blips: no res://gamedata/ui")
		return
	var a: Array = await _blip_run(true)
	var b: Array = await _blip_run(false)
	GfxRadar.OLD_BLIP_INCR = false
	if a.size() < 2 or a[0] == null or b[0] == null:
		print("SKIP radar blips: the minimap movies did not load")
		return
	var bad := -1
	var shown := 0
	for i in a.size() - 1:
		if a[i] != b[i] and bad < 0:
			bad = i
		shown = maxi(shown, (a[i] as Array).size())
	check(bad < 0 and shown == 4, "radar blips: kept sprites give the same blips in the same draw order, places and colours as making them all again, on each of %d frames (%s)" % [
		a.size() - 1, "up to %d blips" % shown if bad < 0 else "frame %d: %s | %s" % [bad, str(a[bad]), str(b[bad])]])
	var sa: Array = a[-1]
	var sb: Array = b[-1]
	check(int(sb[0]) < int(sa[0]) and int(sb[1]) < int(sa[1]) and int(sa[2]) == int(sb[2]),
		"radar blips: %d changed sets: %d sprites attached and %d sets made whole (before: %d and %d)" % [int(sb[2]), int(sb[0]), int(sb[1]), int(sa[0]), int(sa[1])])
