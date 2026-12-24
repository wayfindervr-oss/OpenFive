extends SceneTree
## Headless checks of main-thread round 5 (11-11; converter/FORMATS.md "Main-thread round 5 (11-11)"): each cut against
## its switch on synthetic data (no game files needed).
##  * the frame budget's lighter frame (QC_OLD_BUDGET_SPREAD): under lasting pressure the jobs leave the announced heavy
##    frames and each other alone, never wait longer than before, run as often;
##  * a weapon's parts at rest (QC_OLD_WEAPON_PARTS_HOLD): two skeletons stepped together, one posed every frame, one
##    held: the same bone poses, attached parts and last_pose_change every frame of a script of shots, locks, trigger
##    pulls, the magazine out, the action held, an outside move of an attached part;
##  * the held weapon's model transform written whole against the three writes.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_main_thread5_1111.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _process(_delta: float) -> bool:
	_budget_spread()
	_weapon_parts()
	_held_model()
	print("main-thread round 5 tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)
	return true

# -- the frame budget's lighter frame ---------------------------------------------------------------------------------

## A drive on a synthetic clock: every frame over the 14.5 ms budget (15.2 ms of fixed work with one physics tick, 16.6
## with two, in the 2-2-1 pattern of 80 Hz ticks in 45 fps frames), a streamer-like update of 3.0 + 2.5 ms in two
## following frames every fifth frame (announced a frame ahead), and three periodic jobs asked when due.
## Returns {busy: PackedInt32Array, runs: {job: n}, worst_wait: {job: frames}, meet: frames a job ran in an update frame
## or beside another job}.
func _drive(frames_n: int) -> Dictionary:
	FrameBudget.reset()
	FrameBudget.enabled = true
	FrameBudget.budget_us = 14500
	var jobs := [[&"spawn", FrameBudget.LOW, 4, 2900, 7], [&"weather", FrameBudget.LOW, 2, 1500, 9], [&"ambient", FrameBudget.LOW, 4, 2100, 11]]
	var due := [0, 3, 5]
	var waited := [0, 0, 0]
	var out := {"busy": PackedInt32Array(), "runs": {}, "worst_wait": {}, "meet": 0, "early": 0}
	for j in jobs:
		out["runs"][j[0]] = 0
		out["worst_wait"][j[0]] = 0
	var t := 0
	for n in frames_n:
		var t0 := t
		var now := t0
		FrameBudget.frame_start_at(now, n)
		var ticks := 1 if n % 3 == 2 else 2
		now += 1400 * ticks            # the physics ticks, before every job's ask
		var upd := 0
		if n % 5 == 0:
			upd = 3000                 # the update's first half ...
			FrameBudget.heavy_at(n + 1)
		elif n % 5 == 1:
			upd = 2500                 # ... and its second, in the next frame
		elif n % 5 == 4:
			FrameBudget.heavy_at(n + 1)   # (foreseen: the interval will have passed)
		var ran_here := 0
		for k in jobs.size():
			var j: Array = jobs[k]
			now += 3000
			if n < due[k]:
				continue
			if FrameBudget.allow_at(j[0], j[1], j[2], now, n):
				now += int(j[3])
				FrameBudget.done_at(j[0], now)
				out["runs"][j[0]] += 1
				out["worst_wait"][j[0]] = maxi(int(out["worst_wait"][j[0]]), waited[k])
				waited[k] = 0
				due[k] = n + int(j[4])
				ran_here += 1
			else:
				waited[k] += 1
		now += 12400 - 9000 + upd        # the rest of the frame (the update after the asks)
		FrameBudget.frame_end_at(now)
		out["busy"].append(now - t0)
		if ran_here > 1 or (ran_here > 0 and upd > 0):
			out["meet"] += 1
		t += 22222
	out["early"] = FrameBudget.early_total
	return out

static func _p(v: PackedInt32Array, q: float) -> int:
	var s := v.duplicate()
	s.sort()
	return s[mini(int(s.size() * q), s.size() - 1)]

func _budget_spread() -> void:
	var was := FrameBudget.OLD_SPREAD
	FrameBudget.OLD_SPREAD = true
	var a := _drive(900)
	FrameBudget.OLD_SPREAD = false
	var b := _drive(900)
	FrameBudget.OLD_SPREAD = was
	print("     budget spread: frames a job met the update or another job %d -> %d; busy p95 %.1f -> %.1f ms, p99 %.1f -> %.1f, worst %.1f -> %.1f; runs %s -> %s; longest waits %s -> %s; lighter-frame runs %d" % [
		a["meet"], b["meet"], _p(a["busy"], 0.95) / 1000.0, _p(b["busy"], 0.95) / 1000.0, _p(a["busy"], 0.99) / 1000.0, _p(b["busy"], 0.99) / 1000.0,
		_p(a["busy"], 1.0) / 1000.0, _p(b["busy"], 1.0) / 1000.0, a["runs"], b["runs"], a["worst_wait"], b["worst_wait"], b["early"]])
	check(int(a["early"]) == 0, "QC_OLD_BUDGET_SPREAD: no job runs early (as before)")
	check(int(b["early"]) > 0, "under lasting pressure jobs run in lighter frames (%d)" % int(b["early"]))
	check(int(b["meet"]) * 2 <= int(a["meet"]), "jobs meet the update or each other in at most half the frames they did (%d -> %d)" % [a["meet"], b["meet"]])
	check(_p(b["busy"], 0.95) <= _p(a["busy"], 0.95) and _p(b["busy"], 0.99) < _p(a["busy"], 0.99), "the frames' p95 is no higher and the p99 lower")
	var ok_wait := true
	var ok_runs := true
	for k in [[&"spawn", 4], [&"weather", 2], [&"ambient", 4]]:
		ok_wait = ok_wait and int(b["worst_wait"][k[0]]) <= int(k[1]) and int(b["worst_wait"][k[0]]) <= int(a["worst_wait"][k[0]])
		ok_runs = ok_runs and int(b["runs"][k[0]]) >= int(a["runs"][k[0]])
	check(ok_wait, "no job waits longer than its bound, nor longer than before")
	check(ok_runs, "every job runs at least as often as before")
	# with room in the frames the new rule changes nothing: the same answers frame by frame
	var same := true
	for side in 2:
		FrameBudget.OLD_SPREAD = side == 0
		FrameBudget.reset()
		FrameBudget.enabled = true
		FrameBudget.budget_us = 14500
		var seq := PackedByteArray()
		for n in 300:
			var now := n * 22222
			FrameBudget.frame_start_at(now, n)
			now += 6000 + (3000 if n % 7 == 0 else 0)
			var ok := FrameBudget.allow_at(&"x", FrameBudget.LOW, 3, now, n)
			if ok:
				now += 1500
				FrameBudget.done_at(&"x", now)
			seq.append(1 if ok else 0)
			now += 4000
			FrameBudget.frame_end_at(now)
		if side == 0:
			set_meta("seq0", seq)
		else:
			same = seq == (get_meta("seq0") as PackedByteArray)
	FrameBudget.OLD_SPREAD = was
	check(same and FrameBudget.early_total == 0, "with room in the frames: the same answers as before, none early")
	# a job that asks every frame (put off to run less often) keeps its rhythm under lasting pressure
	var every := [0, 0]
	for side in 2:
		FrameBudget.OLD_SPREAD = side == 0
		FrameBudget.reset()
		FrameBudget.enabled = true
		FrameBudget.budget_us = 14500
		for n in 600:
			var now := n * 22222
			FrameBudget.frame_start_at(now, n)
			now += 9000 + (1400 if n % 3 != 2 else 0)
			if FrameBudget.allow_at(&"each", FrameBudget.LOW, 4, now, n):
				now += 800
				FrameBudget.done_at(&"each", now)
				every[side] += 1
			now += 9000
			FrameBudget.frame_end_at(now)
	FrameBudget.OLD_SPREAD = was
	check(every[0] == every[1] and absi(every[0] - 120) <= 2, "a job that asks every frame runs one frame in five under pressure, as before (%d / %d of 600)" % [every[0], every[1]])
	FrameBudget.reset()
	FrameBudget.budget_us = 0

# -- a weapon's parts at rest -----------------------------------------------------------------------------------------

func _gun() -> Array:
	var sk := Skeleton3D.new()
	for nm in ["Gun_Root", "Gun_Cock1", "Gun_Trigger", "WAPClip", "Gun_Hammer"]:
		var i := sk.add_bone(nm)
		if i > 0:
			sk.set_bone_parent(i, 0)
		sk.set_bone_rest(i, Transform3D(Basis(Vector3.RIGHT, 0.1 * i), Vector3(0.01 * i, 0.02 * i, -0.03 * i)))
		sk.reset_bone_pose(i)
	var model := Node3D.new()
	model.add_child(sk)
	var mag := Node3D.new()
	mag.transform = Transform3D(Basis(Vector3.UP, 0.3), Vector3(0.0, -0.05, 0.02))
	model.add_child(mag)
	var light := Node3D.new()
	model.add_child(light)
	root.add_child(model)
	var q0 := Quaternion(Vector3.RIGHT, 0.3)
	var q1 := Quaternion(Vector3.RIGHT, 0.7)
	var info := {"parts": {
		"idle": {"duration": 0.1, "fps": 30.0, "bones": {"Gun_Hammer": {"rot": [q0.x, q0.y, q0.z, q0.w]}}},
		"fire": {"duration": 0.2, "fps": 30.0, "bones": {
			"Gun_Cock1": {"pos": [0.01, 0.02, -0.03, 0.01, 0.02, 0.03, 0.01, 0.02, 0.06, 0.01, 0.02, 0.0, 0.01, 0.02, -0.03, 0.01, 0.02, -0.03]},
			"Gun_Trigger": {"rot": [q0.x, q0.y, q0.z, q0.w, q1.x, q1.y, q1.z, q1.w, q0.x, q0.y, q0.z, q0.w]}}},
		"reload_empty": {"duration": 0.3, "fps": 30.0, "bones": {
			"Gun_Cock1": {"pos": [0.01, 0.02, 0.06, 0.01, 0.02, 0.06, 0.01, 0.02, -0.03]},
			"WAPClip": {"pos": [0.03, 0.06, -0.09, 0.03, -0.4, -0.09, 0.03, 0.06, -0.09]}}},
		"reload": {"duration": 0.3, "fps": 30.0, "bones": {"WAPClip": {"pos": [0.03, 0.06, -0.09, 0.03, -0.4, -0.09, 0.03, 0.06, -0.09]}}},
	}}
	var parts := WeaponParts.create(model, info)
	parts.attach(mag, "WAPClip")
	parts.attach(light, "Gun_Cock1")
	return [parts, sk, mag, light, model]

func _gun_state(g: Array) -> Array:
	var sk: Skeleton3D = g[1]
	var out: Array = [(g[0] as WeaponParts).last_pose_change, (g[2] as Node3D).transform, (g[2] as Node3D).visible, (g[3] as Node3D).transform,
		(g[3] as Node3D).visible]
	for i in sk.get_bone_count():
		out.append(sk.get_bone_pose_position(i))
		out.append(sk.get_bone_pose_rotation(i))
	return out

func _weapon_parts() -> void:
	var was := WeaponParts.OLD_PARTS_HOLD
	var a := _gun()   # posed every frame
	var b := _gun()   # held at rest
	var pa: WeaponParts = a[0]
	var pb: WeaponParts = b[0]
	check(pa != null and pb != null and pa.handle_bone >= 0 and not pa._lock_pose.is_empty(), "the synthetic weapon has its parts (rack, lock pose)")
	WeaponParts.holds = 0
	var diffs := 0
	var first := ""
	var held_at_rest := 0
	for f in 420:
		for p: WeaponParts in [pa, pb]:
			var g: Array = a if p == pa else b
			match f:
				20: p.trigger_input = 0.4
				21: p.trigger_input = 0.8
				40: p.trigger_input = 0.0
				60: p.fire(false)
				100: p.fire(true)          # the last round: the slide locks back
				150: p.mag_out = true
				170: p.mag_out = false
				190: p.reload(0.25, true)
				230: p.rack = 0.0
				231, 232, 233: p.rack = (f - 230) * 0.3
				240: p.rack = -1.0
				260: p.set_locked(true)
				280: p.set_locked(false)
				300: (g[3] as Node3D).position += Vector3(0.0, 0.01, 0.0)   # an attached part moved from outside
				320: p.reset()
				340: p.dryfire()
				380: p.detach(g[3])
				400: p.attach(g[3], "Gun_Cock1")
		WeaponParts.OLD_PARTS_HOLD = true
		pa.process(1.0 / 45.0)
		WeaponParts.OLD_PARTS_HOLD = false
		var h0 := WeaponParts.holds
		pb.process(1.0 / 45.0)
		if WeaponParts.holds > h0:
			held_at_rest += 1
		var sa := _gun_state(a)
		var sb := _gun_state(b)
		if sa != sb:
			diffs += 1
			if first == "":
				first = "frame %d: %s | %s" % [f, sa, sb]
	WeaponParts.OLD_PARTS_HOLD = was
	check(diffs == 0, "a weapon held at rest: the same bone poses, attached parts and last_pose_change on all 420 frames%s" % (
		"" if diffs == 0 else " (%d differ; first %s)" % [diffs, first.left(400)]))
	check(held_at_rest >= 200 and held_at_rest <= 400, "the update is left out at rest (%d of 420 frames) and runs while a clip plays, the action is held or anything changes" % held_at_rest)
	(a[4] as Node).queue_free()
	(b[4] as Node).queue_free()

# -- the held weapon's model in the hand -------------------------------------------------------------------------------

func _held_model() -> void:
	var m0 := Node3D.new()
	var m1 := Node3D.new()
	var same := true
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	for i in 200:
		var grip_turn := Basis(Vector3(rng.randf() - 0.5, rng.randf() - 0.5, rng.randf() + 0.1).normalized(), rng.randf() * TAU)
		var grip := Vector3(rng.randf() - 0.5, rng.randf() - 0.5, rng.randf() - 0.5) * 0.2
		var kick := rng.randf() * 0.3 if i % 3 != 0 else 0.0
		m0.transform = Transform3D(Basis(Vector3(1, 2, 3).normalized(), rng.randf()), Vector3(rng.randf(), 0, 0))
		m1.transform = m0.transform
		var base := Basis(Vector3.UP, PI * 0.5) * grip_turn
		# as before: three writes
		m0.rotation.x = 0.0
		m0.basis = Basis(Vector3.RIGHT, kick) * base
		m0.position = -(m0.basis * grip)
		# now: one, when it differs
		var mb := Basis(Vector3.RIGHT, kick) * base
		var mt := Transform3D(mb, -(mb * grip))
		if m1.transform != mt:
			m1.transform = mt
		same = same and m0.transform == m1.transform and m0.rotation == m1.rotation and m0.scale == m1.scale
		# and the frame after, at rest: nothing to write
		same = same and m1.transform == Transform3D(Basis(Vector3.RIGHT, kick) * base, -((Basis(Vector3.RIGHT, kick) * base) * grip))
	check(same, "the model's transform written whole equals the three writes (200 grips and kicks), and compares equal the frame after")
	m0.free()
	m1.free()
