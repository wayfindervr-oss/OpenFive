extends SceneTree
## Traffic weave round (10-27; headset video 20261026-195544 at 6:42 / 8:46 / 11:32: "zig-zagging traffic cars" on the
## Senora Freeway (2870, 4210), Route 1 by Paleto (620, 6540) and the Great Ocean Highway (-710, 5540)). Headless, the
## island's road network (the population tiles pck): one car on rails at a time drives TrafficPopulation's own path
## (_extend, _target_speed with no other traffic, the rails integration of _drive and _place at 72 Hz) from lanes
## sampled over the whole map, for SWEEP_M m each. Per km of travel, outside junction turns (a connector turning more
## than 0.35 rad within 25 m) and below / above 15 m/s:
##   flips   yaw-rate reversals: |rate| > FLIP_RATE deg/s one way, then the other within FLIP_WINDOW s
##   weave   sideways reversals of the path: the car's offset from the chord 20 m behind - 20 m ahead (the sagitta)
##           over WEAVE_M one side, then the other within 80 m of travel (an S on a straight road)
##   rate    p95 / max |yaw rate| (deg/s)
## Each row: [weave] <set> cars=.. km=.. flips/km=.. weave/km=.. p95=.. max=..; the worst spots (8 m cells, GTA x, y)
## with their counts. QC_SWEEP_AT=x,y,r (GTA): only lanes starting within r m; QC_SWEEP_N: cars (default 600);
## QC_SWEEP_M: metres each (default 600). QC_TRAFFIC_SMOOTH=0 / QC_TRAFFIC_ROAD_JOINS=0 / QC_OLD_TRAFFIC=1: before.
## Skips without the tiles pck (QC_POP_TILES_PCK, default <repo>/build/questcity_population_tiles.pck).
## Run: Godot --headless --path . --script res://scripts/tests/traffic_weave_sweep.gd

const DT := 1.0 / 72.0
const FLIP_RATE := 4.0
const FLIP_WINDOW := 1.5
const WEAVE_M := 0.25
const CHORD := 20.0
const SHARP_RATE := 20.0   ## deg/s (traffic_motion_check's sharp turns: ticks over this per km)
const BIG_M := 0.6   ## a weave you can see: the sagitta over this on either side
var SWEEP_M := 600.0
var SWEEP_N := 600
var _rates := PackedFloat32Array()
var _wspots := {}   ## 8 m cell (GTA) -> weave reversals there
var _wamp := {}     ## 8 m cell -> the largest sagitta (m)
var _bspots := {}   ## 8 m cell -> weaves over BIG_M there
var _bdesc: Array[String] = []
var _worst_rate := 0.0
var _reversals := 0
var _rev_seen := {}
var _worst_at := ""
var rng_d := RandomNumberGenerator.new()

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	# (the class's static switches, read here: under --script its static initialisers may not have run)
	TrafficPopulation.ROAD_JOINS = OS.get_environment("QC_TRAFFIC_ROAD_JOINS") != "0"
	TrafficPopulation.OLD_WEAVE = OS.get_environment("QC_OLD_WEAVE") == "1"
	TrafficPopulation.OLD_MOTION = OS.get_environment("QC_OLD_TRAFFIC") == "1"
	TrafficPopulation.OLD_STOPS = OS.get_environment("QC_OLD_STOPS") == "1"
	TrafficPopulation.LAG_YAW = OS.get_environment("QC_TRAFFIC_LAG_YAW") == "1"
	var pck := OS.get_environment("QC_POP_TILES_PCK") if OS.has_environment("QC_POP_TILES_PCK") \
		else ProjectSettings.globalize_path("res://build/questcity_population_tiles.pck")
	for p in pck.split("|", false):
		if FileAccess.file_exists(p):
			ProjectSettings.load_resource_pack(p, true)
	if not PopData.tiles_exist():
		print("skip  (no population tiles)")
		quit(0)
		return
	if OS.has_environment("QC_SWEEP_N"):
		SWEEP_N = int(OS.get_environment("QC_SWEEP_N"))
	if OS.has_environment("QC_SWEEP_M"):
		SWEEP_M = float(OS.get_environment("QC_SWEEP_M"))
	var at := Vector3.INF
	var at_r := 0.0
	if OS.has_environment("QC_SWEEP_AT"):
		var f := OS.get_environment("QC_SWEEP_AT").split(",")
		at = PopData.gta(float(f[0]), float(f[1]), 0.0)
		at_r = float(f[2])
	var names: Array = []
	if at != Vector3.INF:
		names = PopData.tiles_near(at, at_r + SWEEP_M + 100.0)
	else:
		names = (PopData.population_doc()["tiles"]["tiles"] as Dictionary).keys()
	var t0 := Time.get_ticks_msec()
	var base := PopData.new()
	base.pop = PopData.population_doc()
	var data := base.with_tiles(names)
	print("[weave] %d tiles, %d nodes, %d lanes (%d ms)" % [names.size(), data.node_pos.size(), data.lane_from.size(),
		Time.get_ticks_msec() - t0])
	var tr := TrafficPopulation.new()
	root.add_child(tr)
	tr.data = data
	tr.rng.seed = 7
	# lanes to start from: every lane (or those near QC_SWEEP_AT) with a way on, drawn at random
	var cand := PackedInt32Array()
	for l in data.lane_from.size():
		if (data.lanes_out[data.lane_to[l]] as Array).is_empty() or data.lane_length(l) < 4.0:
			continue
		if at != Vector3.INF:
			var pa := data.lane_a[l]
			if Vector2(pa.x - at.x, pa.z - at.z).length() > at_r:
				continue
		cand.append(l)
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var tot := {"m": 0.0, "flips": 0, "weave": 0, "m_fast": 0.0, "flips_fast": 0,
		"weave_fast": 0, "cars": 0, "big": 0, "sharp": 0}
	var spots := {}
	var n := mini(SWEEP_N, cand.size())
	var car := GtaVehicle.new()
	tr.add_child(car)
	car.freeze = true
	for i in n:
		var l := cand[rng.randi() % cand.size()] if cand.size() > SWEEP_N else cand[i]
		_drive_one(tr, car, l, tot, spots)
	var km := maxf(float(tot["m"]) / 1000.0, 0.001)
	var km_f := maxf(float(tot["m_fast"]) / 1000.0, 0.001)
	var rates := _rates
	rates.sort()
	var p95 := rates[int(rates.size() * 0.95)] if rates.size() > 0 else 0.0
	var mx := rates[-1] if rates.size() > 0 else 0.0
	print("[weave] ALL cars=%d km=%.1f sharp/km=%.1f flips/km=%.2f weave/km=%.2f big/km=%.3f p95=%.1f max=%.1f deg/s | >15 m/s: km=%.1f flips/km=%.2f weave/km=%.2f" % [
		tot["cars"], km, tot["sharp"] / km, tot["flips"] / km, tot["weave"] / km, tot["big"] / km, p95, mx, km_f, tot["flips_fast"] / km_f,
		tot["weave_fast"] / km_f])
	print("[weave] pieces turned back against the one before (distinct places): %d" % _reversals)
	print("[weave] worst yaw rate %.0f deg/s at %s" % [_worst_rate, _worst_at])
	var keys := spots.keys()
	keys.sort_custom(func(a, b): return int(spots[a]) > int(spots[b]))
	for k in keys.slice(0, 12):
		print("[weave] flip spot (%d, %d): %d" % [k.x * 8 + 4, k.y * 8 + 4, spots[k]])
	var wk := _wspots.keys()
	wk.sort_custom(func(a, b): return int(_wspots[a]) > int(_wspots[b]))
	for k in wk.slice(0, 12):
		print("[weave] weave spot (%d, %d): %d, sagitta up to %.2f m" % [k.x * 8 + 4, k.y * 8 + 4, _wspots[k], _wamp[k]])
	var bkk := _bspots.keys()
	bkk.sort_custom(func(a, b): return int(_bspots[a]) > int(_bspots[b]))
	for k in bkk.slice(0, 20):
		print("[weave] big weave spot (%d, %d): %d, sagitta up to %.2f m" % [k.x * 8 + 4, k.y * 8 + 4, _bspots[k], _wamp.get(k, 0.0)])
	print("[weave] big weave spots: %d cells; joins: one-lane %d, meets %d, merges %d" % [bkk.size(), tr.one_lane_joins, tr.lane_meets, tr.lane_merges])
	if OS.get_environment("QC_SWEEP_DESC") == "1":
		for dsc in _bdesc:
			print("[weave] big: ", dsc)
	quit(0)

## One car on rails from lane l for SWEEP_M m: the path, speed and placement as TrafficPopulation's rails mode.
func _drive_one(tr: TrafficPopulation, car: GtaVehicle, l: int, tot: Dictionary, spots: Dictionary) -> void:
	var data := tr.data
	var ag := TrafficPopulation.Agent.new()
	ag.car = car
	ag.wb = 2.7
	ag.dist = 1000.0   # (no wheel visuals)
	var d0 := data.lane_b[l] - data.lane_a[l]
	ag.yaw = atan2(-d0.x, -d0.z)
	ag.segs = [tr._lane_seg(l)]
	ag.s = data.lane_length(l) * 0.5
	ag.v = data.lane_speed(l) * 0.7
	tr.agents = [ag]
	tr._place(ag, 0.0)
	var travelled := 0.0
	var pts: Array[Vector3] = []     ## positions every ~1 m of travel
	var turn_at: Array[bool] = []    ## (fast there)
	var pts_l := PackedInt32Array()     ## the lane (segs[0]) at each point
	var pts_d := PackedFloat32Array()  ## the distance travelled at each point (a gap: a junction turn left out)
	var last_p := car.global_position
	var prev_yaw := ag.yaw
	var last_flip_sign := 0
	var last_flip_t := -100.0
	var t := 0.0
	var turn_m := -100.0
	while travelled < SWEEP_M and t < SWEEP_M / 3.0:
		tr._extend(ag)
		if int(t / DT) % 8 == 0:
			_check_path(tr, ag)
		if ag.dead_end and ag.segs.size() == 1 and ag.s >= tr._seg_len(ag.segs[0]) - 0.1:
			break
		ag.plan_t -= DT
		if ag.plan_t <= 0.0:
			ag.plan_t = TrafficPopulation.PLAN_DT
			ag.vt = tr._target_speed(ag, TrafficPopulation.PLAN_DT)
		ag.v = move_toward(ag.v, ag.vt, (TrafficPopulation.ACCEL if ag.vt > ag.v else TrafficPopulation.DECEL) * DT)
		ag.s += ag.v * DT
		while ag.segs.size() > 1 and ag.s > tr._seg_len(ag.segs[0]):
			ag.s -= tr._seg_len(ag.segs[0])
			ag.segs.pop_front()
		ag.s = minf(ag.s, tr._seg_len(ag.segs[0]))
		tr._place(ag, DT)
		t += DT
		var p := car.global_position
		var step := Vector2(p.x - last_p.x, p.z - last_p.z).length()
		travelled += step
		last_p = p
		# a junction turn near: any connector turning > 0.35 rad within 25 m ahead or 10 m behind
		var turning := ag.segs.size() > 0 and _turn_near(tr, ag)
		var rate := rad_to_deg(angle_difference(prev_yaw, ag.yaw)) / DT
		prev_yaw = ag.yaw
		if turning:
			turn_m = travelled
		if ag.v < 3.0 or travelled - turn_m < 10.0:
			last_flip_sign = 0
			continue
		var fast := ag.v > 15.0
		tot["m"] += step
		if fast:
			tot["m_fast"] += step
		_rates.append(absf(rate))
		if absf(rate) > SHARP_RATE:
			tot["sharp"] += 1
		if absf(rate) > _worst_rate:
			_worst_rate = absf(rate)
			var segd: Array[String] = []
			for sgx in ag.segs.slice(0, 6):
				segd.append("%d%s %.1fm t%.2f (%.2f,%.2f)->(%.2f,%.2f)" % [sgx["lane"], "c" if sgx["connector"] else "", tr._seg_len(sgx), sgx["turn"],
					sgx["a"].x, -sgx["a"].z, sgx["b"].x, -sgx["b"].z])
			_worst_at = "(%.1f, %.1f) v %.1f s %.2f start lane %d: %s" % [p.x, -p.z, ag.v, ag.s, l, ", ".join(segd)]
		if absf(rate) > FLIP_RATE:
			var sgn := 1 if rate > 0.0 else -1
			if last_flip_sign != 0 and sgn != last_flip_sign and t - last_flip_t < FLIP_WINDOW:
				tot["flips"] += 1
				if fast:
					tot["flips_fast"] += 1
				var k := Vector2i(int(floor(p.x / 8.0)), int(floor(-p.z / 8.0)))   # (GTA x, y)
				spots[k] = int(spots.get(k, 0)) + 1
			last_flip_sign = sgn
			last_flip_t = t
		if pts.is_empty() or Vector2(p.x - pts[-1].x, p.z - pts[-1].z).length() >= 1.0:
			pts.append(p)
			pts_d.append(travelled)
			pts_l.append(int(ag.segs[0]["lane"]))
			turn_at.append(fast)
	tot["cars"] += 1
	# the sagitta's reversals (a weave of the path itself, whatever the yaw does)
	var c := int(CHORD)
	var side := 0
	var side_i := -1000
	var side_sag := 0.0
	for i in range(c, pts.size() - c):
		if pts_d[i + c] - pts_d[i - c] > CHORD * 2.0 + 6.0:
			side = 0
			continue   # (a junction turn in between)
		var a := pts[i - c]
		var b := pts[i + c]
		var ab := Vector2(b.x - a.x, b.z - a.z)
		if ab.length() < CHORD:
			continue
		var ap := Vector2(pts[i].x - a.x, pts[i].z - a.z)
		var sag := ab.normalized().cross(ap)
		if absf(sag) < WEAVE_M:
			continue
		var sg := 1 if sag > 0.0 else -1
		if side != 0 and sg != side and i - side_i < 80:
			tot["weave"] += 1
			if absf(sag) > BIG_M or absf(side_sag) > BIG_M:
				tot["big"] += 1
				var bk := Vector2i(int(floor(pts[i].x / 8.0)), int(floor(-pts[i].z / 8.0)))
				_bspots[bk] = int(_bspots.get(bk, 0)) + 1
				if _bdesc.size() < 40 and rng_d.randf() < 0.3:
					_bdesc.append("(%d, %d) sag %.2f: %s" % [pts[i].x, -pts[i].z, sag, _lanes_desc(data, pts_l, i - c, i + c)])
			if turn_at[i]:
				tot["weave_fast"] += 1
			var wk := Vector2i(int(floor(pts[i].x / 8.0)), int(floor(-pts[i].z / 8.0)))
			_wspots[wk] = int(_wspots.get(wk, 0)) + 1
			_wamp[wk] = maxf(float(_wamp.get(wk, 0.0)), absf(sag))
		side = sg
		side_i = i
		side_sag = sag

## A junction turn near: the road data's own lanes (not the path's pieces: a swerve the path makes is what is measured)
## turning more than KINK_MAX from one to the next within 25 m ahead.
func _turn_near(tr: TrafficPopulation, ag: TrafficPopulation.Agent) -> bool:
	var data := tr.data
	var dist := -ag.s
	var last := -1
	for sg in ag.segs:
		var l := int(sg["lane"])
		if last >= 0 and l != last:
			var d0 := (data.lane_b[last] - data.lane_a[last]).normalized()
			var d1 := (data.lane_b[l] - data.lane_a[l]).normalized()
			if acos(clampf(d0.dot(d1), -1.0, 1.0)) > TrafficPopulation.KINK_MAX:
				return true
		last = l
		dist += tr._seg_len(sg)
		if dist > 25.0:
			break
	return false

## The lanes a stretch of the drive was on: lane id, lane index / count, the lane's offset from its node line (m).
func _lanes_desc(data: PopData, pl: PackedInt32Array, i0: int, i1: int) -> String:
	var out: Array[String] = []
	var last := -1
	for i in range(maxi(i0, 0), mini(i1, pl.size() - 1) + 1):
		var l := pl[i]
		if l == last:
			continue
		last = l
		var na := data.node_pos[data.lane_from[l]]
		var nb := data.node_pos[data.lane_to[l]]
		var d := nb - na
		d.y = 0.0
		var off := (data.lane_a[l] - na).dot(d.normalized().cross(Vector3.UP))
		out.append("%d k%d/%d %+.1f %.0fm fl%d" % [l, data.lane_index[l], data.lane_count[l], off, d.length(), data.node_flags[data.lane_to[l]]])
	return ", ".join(out)

## (diagnostics) a piece of the planned path pointing back against the one before it (not a dead end's turn round)
func _check_path(tr: TrafficPopulation, ag: TrafficPopulation.Agent) -> void:
	var prev := Vector3.ZERO
	for i in ag.segs.size():
		var sg: Dictionary = ag.segs[i]
		var d: Vector3 = (sg["b"] as Vector3) - (sg["a"] as Vector3)
		d.y = 0.0
		if d.length() < 0.05:
			continue
		d = d.normalized()
		if prev != Vector3.ZERO and prev.dot(d) < 0.0 and float(sg["turn"]) < 2.5:
			var key := Vector2i(int(sg["a"].x), int(sg["a"].z))
			if _rev_seen.has(key):
				return
			_rev_seen[key] = true
			_reversals += 1
			if _reversals > 6:
				return
			var segd: Array[String] = []
			for sgx in ag.segs.slice(maxi(i - 3, 0), i + 2):
				var a: Vector3 = sgx["a"]
				var b: Vector3 = sgx["b"]
				segd.append("%d%s (%.2f,%.2f)->(%.2f,%.2f) t%.3f" % [sgx["lane"], "c" if sgx["connector"] else "", a.x, -a.z, b.x, -b.z, sgx["turn"]])
			print("[weave] reversed piece %d (s %.2f): %s" % [i, ag.s, "; ".join(segd)])
			return
		prev = d
