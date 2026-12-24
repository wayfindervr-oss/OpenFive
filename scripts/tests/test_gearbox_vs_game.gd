extends SceneTree
## The gearbox and the launch against the game's own logs (bar/audio_ref/
## aud_veh_<model>_drive_log.csv, written by the lead's real-game audio
## capture: speed, rpm, gear, throttle at 20 Hz). Full throttle from rest on a
## flat floor for the log's full-throttle segment; prints ours vs the game's
## speed / gear / rpm every 0.5 s, RMS errors and the shift points.
## Skips when the logs or the exported vehicles are missing.
## Run: Godot --headless --path . --script res://scripts/tests/test_gearbox_vs_game.gd
## QC_TEST_ONLY=tailgater,infernus,bagger; QC_REF_DIR overrides the log folder.

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _load_log(path: String) -> Array:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return []
	var rows: Array = []
	var head: PackedStringArray
	while not f.eof_reached():
		var line := f.get_line()
		if line.is_empty() or line.begins_with("#"):
			continue
		var c := line.split(",")
		if head.is_empty():
			head = c
			continue
		var d := {}
		for i in mini(c.size(), head.size()):
			d[head[i]] = c[i]
		rows.append(d)
	return rows

## The first full-throttle run from rest: [[t from its start, speed, rpm, gear], ...];
## coast = true: the throttle-off, brake-off stretch right after it.
func _segment(rows: Array, coast := false) -> Array:
	var out: Array = []
	var t0 := -1.0
	var phase := 0
	for r in rows:
		var thr := float(r["throttle"])
		var brk := float(r["brake"])
		var t := float(r["t_ms"]) / 1000.0
		if phase == 0:
			if thr > 0.99 and float(r["speed"]) < 0.5:
				phase = 1
				t0 = t
			else:
				continue
		if phase == 1 and thr < 0.99:
			if not coast:
				break
			phase = 2
			t0 = t
		if phase == 2 and (thr > 0.01 or brk > 0.01):
			break
		if (phase == 1 and not coast) or phase == 2:
			out.append([t - t0, float(r["speed"]), float(r["rpm"]), int(r["gear"])])
	return out

func _init() -> void:
	var dir := OS.get_environment("QC_REF_DIR") if OS.has_environment("QC_REF_DIR") else ProjectSettings.globalize_path("res://bar/audio_ref")
	var models := ["tailgater", "infernus", "bagger"]
	if OS.has_environment("QC_TEST_ONLY"):
		models = Array(OS.get_environment("QC_TEST_ONLY").split(","))
	var fb := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	fb.add_child(cs)
	root.add_child(fb)
	var x := -150.0
	for m in models:
		var rows := _load_log("%s/aud_veh_%s_drive_log.csv" % [dir, m])
		var seg := _segment(rows)
		if seg.is_empty() or not GtaVehicleModel.exists(m):
			print("skip  %s (no log or not exported)" % m)
			continue
		var car := GtaVehicle.new()
		root.add_child(car)
		car.spawn(m)
		car.rider = true
		car.global_position = Vector3(x, 1.0, 1800)
		x += 60.0
		for i in 150:
			await physics_frame
		car.throttle = 1.0
		var t := 0.0
		var k := 0
		var ev := 0.0
		var er := 0.0
		var n := 0
		var gear_match := 0
		var our_shifts: Array = []
		var game_shifts: Array = []
		var last_g := 1
		var last_ours := 1
		var dt := 1.0 / float(Engine.physics_ticks_per_second)
		var t_end: float = seg[seg.size() - 1][0]
		while t <= t_end:
			await physics_frame
			t += dt
			while k < seg.size() - 1 and seg[k + 1][0] <= t:
				k += 1
				var gg: int = seg[k][3]
				if gg != last_g:
					game_shifts.append("%d->%d at %.1f m/s, rpm %.2f" % [last_g, gg, seg[k - 1][1], seg[k - 1][2]])
					last_g = gg
			var og := car.gear + 1
			if og != last_ours:
				our_shifts.append("%d->%d at %.1f m/s, rpm %.2f" % [last_ours, og, car.speed, car.rev_frac])
				last_ours = og
			var r: Array = seg[k]
			if absf(r[0] - t) < dt:
				var gr: float = r[2]
				ev += pow(car.speed - float(r[1]), 2.0)
				er += pow(maxf(car.rev_frac, 0.2) - gr, 2.0)
				n += 1
				if og == int(r[3]):
					gear_match += 1
				if int(round(t * 20.0)) % 10 == 0:
					print("  %s t %4.1f  game v %5.1f g %d rpm %.2f | ours v %5.1f g %d rpm %.2f" % [m, t, r[1], r[3], gr, car.speed, og, car.rev_frac])
		var rms_v := sqrt(ev / maxf(n, 1))
		var rms_r := sqrt(er / maxf(n, 1))
		print("  %s: game shifts %s" % [m, game_shifts])
		print("  %s: our shifts  %s" % [m, our_shifts])
		print("  %s: %.1f s full throttle: speed RMS %.2f m/s, rpm RMS %.3f, same gear %.0f %% of samples" % [
			m, t_end, rms_v, rms_r, 100.0 * gear_match / maxf(n, 1)])
		check(gear_match >= 0.7 * n, "%s: in the game's gear >= 70 %% of the full-throttle run" % m)
		# lifting off: the coast right after, from the game's speed at the lift
		var cseg := _segment(rows, true)
		if cseg.size() > 4:
			var dur: float = cseg[cseg.size() - 1][0]
			var g_dec: float = (float(cseg[0][1]) - float(cseg[cseg.size() - 1][1])) / dur
			car.throttle = 0.0
			car.linear_velocity = -car.global_basis.z * float(cseg[0][1])
			var v0 := float(cseg[0][1])
			var tt := 0.0
			while tt < dur:
				await physics_frame
				tt += dt
			var o_dec := (v0 - car.speed) / dur
			print("  %s: coast %.1f s from %.1f m/s: game %.2f m/s2 (to %.1f m/s, gear %d), ours %.2f m/s2 (to %.1f m/s, gear %d)" % [
				m, dur, v0, g_dec, cseg[cseg.size() - 1][1], cseg[cseg.size() - 1][3], o_dec, car.speed, car.gear + 1])
		car.queue_free()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
