extends SceneTree
## Traffic round (11-01 headset session): "three traffic cars sitting inside each other at a stop light" and "odd turns".
## Headless, the island's road network (the population tiles pck), TrafficPopulation's own spawn / plan / rails drive at
## 72 Hz around a camera at a light-controlled junction (no collision world: the rails cars place themselves on the lane
## heights), with no player near (every car on rails, where nothing but the traffic's logic keeps them apart).
##   overlap   every tick, every pair of cars whose footprints (hull boxes in plan, shrunk OVERLAP_SHRINK m a side)
##             intersect: counted once per pair and contact, with where (GTA x, y), each car's reason, piece (lane /
##             connector) and speed, and how it began (a spawn into it, or the two driving into each other)
##   turns     a car's heading change per metre travelled on rails over TURN_SHARP deg/m (a kink no car drives), and
##             path pieces turning more than 120 deg at one join (a U-turn where the road does not)
##   jams      (11-01 evening) car-ticks stopped by reason, stops over LONG_STOP s with what is ahead, the cars the 30 s
##             stuck rule released with their blocker chains (a CYCLE: a stand-off); QC_TJ_WATCH=x,y,r prints the cars
##             within r m of a GTA point every 0.25 s with their closest path samples to each other
## Run: Godot --headless --path . --script res://scripts/tests/test_traffic_overlap.gd
##   QC_TJ_AT=x,y (GTA; default Legion Square 195,-934)  QC_TJ_S: simulated seconds (default 240)
##   QC_TJ_MODELS=tailgater,benson,...  the traffic's models (default: a car, a van, a box truck, a bus when exported)
## Skips without the tiles pck (QC_POP_TILES_PCK, default <repo>/build/questcity_population_tiles.pck).

const DT := 1.0 / 72.0
const OVERLAP_SHRINK := 0.15
const LEVEL_M := 2.5        ## (11-02 b) cars further apart in height than this are on different levels (a bridge)
const TURN_SHARP := 25.0   ## deg per metre (a 2.3 m radius: tighter than any car's turning circle)
const SNAP_DEG := 10.0     ## deg in one tick: a snap, not a curve
const PER_MODEL := 14

var fails := 0
var tr: TrafficPopulation
var _touch := {}            ## pair key -> true while overlapping
var events: Array[String] = []
var n_overlap := 0
var n_spawn_overlap := 0
var _spawn_thread := OS.get_environment("QC_TJ_SPAWN_THREAD") == "1"
var _spawn_n0 := -1
var n_near := 0
## overlaps judged within this of the camera (TrafficPopulation.RULES_RANGE: past it the rules do not run)
const NEAR_M := 160.0
## regression bounds over the run (the round leaves junction cases in the YND geometry: FORMATS "Traffic round (11-01)"); before the round 324-406 overlaps, 156-195 snaps
const MAX_NEAR := 40
const MAX_SNAPS := 35
## (11-01 evening round: 43 / 39 before it, 31 / 27 after; the cars the 30 s stuck rule released: 34 before, 31 after)
const MAX_STUCK := 36
var n_sharp := 0
var sharp_at: Array[String] = []
var _prev := {}             ## agent -> [pos, yaw]
var drive_us := 0
var _state_h := 0
var _join_ask := OS.get_environment("QC_TJ_JOIN") == "ask"
var n_ask_late := 0
var seg_sum := 0            ## (11-02 c) path pieces per car per tick (the path loops' length)
var seg_n := 0
var n_cars := 40
var ticks := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	TrafficPopulation.ROAD_JOINS = OS.get_environment("QC_TRAFFIC_ROAD_JOINS") != "0"
	TrafficPopulation.OLD_WEAVE = OS.get_environment("QC_OLD_WEAVE") == "1"
	TrafficPopulation.OLD_FAR_PLAN = OS.get_environment("QC_OLD_FAR_PLAN") == "1"   # (drive perf round 11-08)
	TrafficPopulation.OLD_SMOOTH_TAIL = OS.get_environment("QC_OLD_SMOOTH_TAIL") == "1"
	TrafficPopulation.OLD_CHAIN_EXT = OS.get_environment("QC_OLD_CHAIN_EXT") == "1"
	TrafficPopulation.PHYS_PLAN_DT = OS.get_environment("QC_OLD_PHYS_PLAN") != "1"
	TrafficPopulation.OLD_BUDGET = OS.get_environment("QC_OLD_TRAFFIC_BUDGET") == "1"   # (main-thread round 11-10)
	TrafficPopulation.OLD_JOIN_WAIT = OS.get_environment("QC_OLD_TRAFFIC_JOIN_WAIT") == "1"   # (play-session hitches 11-10 night)
	# (Fort Zancudo round 11-07: the parked generators' grid and popGroup switches)
	TrafficPopulation.OLD_PG_CELLS = OS.get_environment("QC_OLD_PG_CELLS") == "1"
	TrafficPopulation.OLD_CG_GROUP = OS.get_environment("QC_OLD_CG_GROUP") == "1"
	TrafficPopulation.OLD_PARKED_GRID = OS.get_environment("QC_OLD_PARKED_GRID") == "1"
	TrafficPopulation.OLD_MOTION = OS.get_environment("QC_OLD_TRAFFIC") == "1"
	TrafficPopulation.OLD_STOPS = OS.get_environment("QC_OLD_STOPS") == "1"
	TrafficPopulation.LAG_YAW = OS.get_environment("QC_TRAFFIC_LAG_YAW") == "1"
	TrafficPopulation.OLD_QUEUE = OS.get_environment("QC_OLD_QUEUE") == "1"
	TrafficPopulation.OLD_HEADON = OS.get_environment("QC_OLD_HEADON") == "1"
	TrafficPopulation.OLD_UNLOCK = OS.get_environment("QC_OLD_UNLOCK") == "1"
	TrafficPopulation.OLD_JUNCTIONS = OS.get_environment("QC_OLD_JUNCTIONS") == "1"
	PopData.OLD_TEMPLATES = OS.get_environment("QC_OLD_TEMPLATES") == "1"
	TrafficPopulation.OLD_STUCK_LIGHT = OS.get_environment("QC_OLD_STUCK_LIGHT") == "1"
	TrafficPopulation.OLD_JCURVE = OS.get_environment("QC_OLD_JCURVE") == "1"
	TrafficPopulation.OLD_JREADY = OS.get_environment("QC_OLD_JREADY") == "1"
	TrafficPopulation.OLD_JENTRY = OS.get_environment("QC_OLD_JENTRY") == "1"
	TrafficPopulation.OLD_AHEAD_W = OS.get_environment("QC_OLD_AHEAD_W") == "1"
	TrafficPopulation.OLD_STOP_T = OS.get_environment("QC_OLD_STOP_T") == "1"
	TrafficPopulation.OLD_EASE = OS.get_environment("QC_OLD_EASE") == "1"
	TrafficPopulation.OLD_STEP_LEN = OS.get_environment("QC_OLD_STEP_LEN") == "1"
	TrafficPopulation.OLD_BODY = OS.get_environment("QC_OLD_BODY") == "1"
	TrafficPopulation.OLD_EXIT = OS.get_environment("QC_OLD_EXIT") == "1"
	TrafficPopulation.OLD_QUEUE_RED = OS.get_environment("QC_OLD_QUEUE_RED") == "1"
	TrafficPopulation.OLD_SWEEP_IN = OS.get_environment("QC_OLD_SWEEP_IN") == "1"
	TrafficPopulation.OLD_BEHIND = OS.get_environment("QC_OLD_BEHIND") == "1"
	TrafficPopulation.OLD_MERGE_ANY = OS.get_environment("QC_OLD_MERGE_ANY") == "1"
	TrafficPopulation.OLD_GRID = OS.get_environment("QC_OLD_GRID") == "1"
	TrafficPopulation.OLD_GAP = OS.get_environment("QC_OLD_GAP") == "1"
	TrafficPopulation.OLD_HEADPAR = OS.get_environment("QC_OLD_HEADPAR") == "1"
	TrafficPopulation.OLD_SPAWN_GAP = OS.get_environment("QC_OLD_SPAWN_GAP") == "1"
	TrafficPopulation.OLD_COMMIT = OS.get_environment("QC_OLD_COMMIT") == "1"
	TrafficPopulation.OLD_EARLY = OS.get_environment("QC_OLD_EARLY") == "1"
	TrafficPopulation.OLD_FORK = OS.get_environment("QC_OLD_FORK") == "1"
	TrafficPopulation.OLD_MERGE_GEO = OS.get_environment("QC_OLD_MERGE_GEO") == "1"
	TrafficPopulation.OLD_JOG = OS.get_environment("QC_OLD_JOG") == "1"
	TrafficPopulation.OLD_BODY_ANTI = OS.get_environment("QC_OLD_BODY_ANTI") == "1"
	TrafficPopulation.OLD_APPROACH_LANE = OS.get_environment("QC_OLD_APPROACH_LANE") == "1"
	TrafficPopulation.OLD_SPAWN_LEVEL = OS.get_environment("QC_OLD_SPAWN_LEVEL") == "1"
	TrafficPopulation.OLD_SPAWN_STEP = OS.get_environment("QC_OLD_SPAWN_STEP") == "1"
	TrafficPopulation.OLD_CONF_W = OS.get_environment("QC_OLD_CONF_W") == "1"
	TrafficPopulation.OLD_TWIN_LINK = OS.get_environment("QC_OLD_TWIN_LINK") == "1"
	TrafficPopulation.OLD_SLIP_LEFT = OS.get_environment("QC_OLD_SLIP_LEFT") == "1"
	TrafficPopulation.OLD_COMMIT_BODY = OS.get_environment("QC_OLD_COMMIT_BODY") == "1"
	TrafficPopulation.OLD_SPAWN_LINE = OS.get_environment("QC_OLD_SPAWN_LINE") == "1"
	TrafficPopulation.OLD_TURN_INTO = OS.get_environment("QC_OLD_TURN_INTO") == "1"
	TrafficPopulation.OLD_BEHIND_LOOK = OS.get_environment("QC_OLD_BEHIND_LOOK") == "1"
	TrafficPopulation.OLD_ROAD_SMOOTH = OS.get_environment("QC_OLD_ROAD_SMOOTH") == "1"
	TrafficPopulation.OLD_COMMIT_SCAN = OS.get_environment("QC_OLD_COMMIT_SCAN") == "1"
	TrafficPopulation.OLD_SPAWN_ENTRY = OS.get_environment("QC_OLD_SPAWN_ENTRY") == "1"
	TrafficPopulation.OLD_NOBOX_EXIT = OS.get_environment("QC_OLD_NOBOX_EXIT") == "1"
	TrafficPopulation.OLD_TURN_GUARD = OS.get_environment("QC_OLD_TURN_GUARD") == "1"
	TrafficPopulation.OLD_SLOW_QUEUE = OS.get_environment("QC_OLD_SLOW_QUEUE") == "1"
	TrafficPopulation.OLD_HELD_BEHIND = OS.get_environment("QC_OLD_HELD_BEHIND") == "1"
	TrafficPopulation.OLD_BODY_SWEEP = OS.get_environment("QC_OLD_BODY_SWEEP") == "1"
	TrafficPopulation.OLD_COMMIT_EXIT = OS.get_environment("QC_OLD_COMMIT_EXIT") == "1"
	TrafficPopulation.OLD_BODY_SIDE = OS.get_environment("QC_OLD_BODY_SIDE") == "1"
	TrafficPopulation.OLD_LIGHT_FAR = OS.get_environment("QC_OLD_LIGHT_FAR") == "1"
	TrafficPopulation.OLD_RED_BEYOND = OS.get_environment("QC_OLD_RED_BEYOND") == "1"
	TrafficPopulation.OLD_SPAWN_ASK = OS.get_environment("QC_OLD_SPAWN_ASK") == "1"
	TrafficPopulation.OLD_HELD_AHEAD = OS.get_environment("QC_OLD_HELD_AHEAD") == "1"
	TrafficPopulation.OLD_EXIT_BODY = OS.get_environment("QC_OLD_EXIT_BODY") == "1"
	TrafficPopulation.OLD_CHAIN = OS.get_environment("QC_OLD_CHAIN") == "1"
	TrafficPopulation.OLD_LIGHT_SOON = OS.get_environment("QC_OLD_LIGHT_SOON") == "1"
	TrafficPopulation.OLD_LIGHT_HOPS = OS.get_environment("QC_OLD_LIGHT_HOPS") == "1"
	TrafficPopulation.OLD_CHAIN_WALK = OS.get_environment("QC_OLD_CHAIN_WALK") == "1"
	TrafficPopulation.OLD_CHAIN_GREEN = OS.get_environment("QC_OLD_CHAIN_GREEN") == "1"
	TrafficPopulation.BATCH_SECTIONS = OS.get_environment("QC_TRAFFIC_BATCH_SECTIONS") != "0"   # (11-05 m: the drive's section totals below)
	TrafficPopulation.EXTEND_CACHED = OS.get_environment("QC_TRAFFIC_EXTEND_LEN") != "0"   # (as the game runs it)
	TrafficPopulation.OLD_EXTEND_KEEP = OS.get_environment("QC_OLD_EXTEND_KEEP") == "1"
	TrafficPopulation.SPAWN_ASK_SKIP = OS.get_environment("QC_SPAWN_ASK_SLOW") != "1"
	# (11-05 n)
	TrafficPopulation.OLD_PATH_CACHE = OS.get_environment("QC_OLD_PATH_CACHE") == "1"
	TrafficPopulation.OLD_PATH_BOX = OS.get_environment("QC_OLD_PATH_BOX") == "1"
	TrafficPopulation.OLD_PLACE_SAME = OS.get_environment("QC_OLD_PLACE_SAME") == "1"
	TrafficPopulation.OLD_POS_CACHE = OS.get_environment("QC_OLD_POS_CACHE") == "1"
	TrafficPopulation.OLD_VIEW_CACHE = OS.get_environment("QC_OLD_VIEW_CACHE") == "1"
	TrafficPopulation.OLD_PARKED_GRID = OS.get_environment("QC_OLD_PARKED_GRID") == "1"
	TrafficPopulation.OLD_SWEEP_CIRCLE = OS.get_environment("QC_OLD_SWEEP_CIRCLE") == "1"
	# (11-05 o)
	TrafficPopulation.OLD_QUEUE_STOP = OS.get_environment("QC_OLD_QUEUE_STOP") == "1"
	# (11-05 p, q)
	TrafficPopulation.OLD_STAND_QUEUE = OS.get_environment("QC_OLD_STAND_QUEUE") == "1"
	TrafficPopulation.OLD_STAND_MERGE = OS.get_environment("QC_OLD_STAND_MERGE") == "1"
	TrafficPopulation.OLD_NEXT_LINE = OS.get_environment("QC_OLD_NEXT_LINE") == "1"
	# (11-05 u)
	TrafficPopulation.OLD_INNER_LINE = OS.get_environment("QC_OLD_INNER_LINE") == "1"
	# (traffic sirens round 11-30)
	TrafficPopulation.OLD_SIREN_YIELD = OS.get_environment("QC_OLD_SIREN_YIELD") == "1"
	TrafficPopulation.rule_us = PackedInt64Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
	var pck := OS.get_environment("QC_POP_TILES_PCK") if OS.has_environment("QC_POP_TILES_PCK") \
		else ProjectSettings.globalize_path("res://build/questcity_population_tiles.pck")
	for p in pck.split("|", false):
		if FileAccess.file_exists(p):
			ProjectSettings.load_resource_pack(p, true)
	if not PopData.tiles_exist() or not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (no population tiles / vehicles)")
		quit(0)
		return
	var at2 := Vector2(195.0, -934.0)
	if OS.has_environment("QC_TJ_AT"):
		var f := OS.get_environment("QC_TJ_AT").split(",")
		at2 = Vector2(float(f[0]), float(f[1]))
	var sim_s := float(OS.get_environment("QC_TJ_S")) if OS.has_environment("QC_TJ_S") else 240.0
	# (11-02 b) QC_TJ_CARS: the cars kept round the camera (default 40, about twice the game's city slot)
	n_cars = int(OS.get_environment("QC_TJ_CARS")) if OS.has_environment("QC_TJ_CARS") else 40
	var at := PopData.gta(at2.x, at2.y, 0.0)
	var base := PopData.new()
	base.pop = PopData.population_doc()
	var data := base.with_tiles(PopData.tiles_near(at, 500.0))
	tr = TrafficPopulation.new()
	root.add_child(tr)
	tr.data = data
	tr.lights = TrafficLights.new().setup(data)
	tr.rng.seed = int(OS.get_environment("QC_TJ_SEED")) if OS.has_environment("QC_TJ_SEED") else 5   # (QC_TJ_SEED: other runs)
	tr.hour = 14.0
	tr.async_on = OS.get_environment("QC_TJ_ASYNC") == "1"
	# the camera at the junction, 30 m up, looking down the busiest way (in-view spawns far down the street)
	var nearest := -1
	var best := INF
	for l in data.lane_from.size():
		var dd := Vector2(data.lane_a[l].x - at.x, data.lane_a[l].z - at.z).length()
		if dd < best:
			best = dd
			nearest = l
	var ground_y := data.lane_a[nearest].y if nearest >= 0 else 0.0
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.global_position = Vector3(at.x, ground_y + 2.0, at.z)
	tr.camera = cam
	var models: Array = []
	var want_m: Array = OS.get_environment("QC_TJ_MODELS").split(",") if OS.has_environment("QC_TJ_MODELS") \
		else ["tailgater", "speedo", "benson", "bus", "asea", "mule"]
	for m in want_m:
		if FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % m):
			models.append(m)
	OS.set_environment("QC_TRAFFIC_ONLY", ",".join(models))
	for m in models:
		tr._pool[m] = []
		for i in PER_MODEL:
			var car := tr._make(m)
			if car:
				tr._pool[m].append(car)
	print("[tj] %d lanes near (%.0f, %.0f), models %s, %d lights (%d with a junctions.xml template)" % [data.lane_from.size(), at2.x, at2.y, models, tr.lights._offset.size(), tr.lights.templates_used])
	if OS.get_environment("QC_TJ_SIREN") == "1":
		_siren_setup(data, nearest)
	var t := 0.0
	var spawn_t := 0.0
	var max_alive := 0
	while t < sim_s:
		tr.lights.advance(DT)
		if _sv != null:
			_siren_step()
		# (as TrafficPopulation.update: release, spawn every 0.15 s up to the want, drive every car)
		for i in range(tr.agents.size() - 1, -1, -1):
			var ag: TrafficPopulation.Agent = tr.agents[i]
			var d := ag.car.global_position.distance_to(cam.global_position)
			var at_end := ag.dead_end and ag.segs.size() == 1 and ag.s >= tr._seg_len(ag.segs[0]) - 0.5
			# (drive perf round 11-08: as update's release test, each car's view for the far and unseen plan interval)
			ag.seen = tr._in_view(ag.car.global_position)
			if d > TrafficPopulation.DESPAWN or ag.stuck_t > 30.0 or at_end:
				if ag.stuck_t > 30.0:
					n_stuck_release += 1
					if _at_hub(ag):
						hub_stuck += 1
					stuck_at.append("t %.1f released stuck 30 s: %s%s" % [t, _desc(ag), _chain(ag)])
				tr._release(ag)
				tr.agents.remove_at(i)
				_prev.erase(ag)
				_sw.erase(ag)
				_bx.erase(ag)
		spawn_t -= DT
		if spawn_t <= 0.0:
			spawn_t = 0.15
			if tr.agents.size() < n_cars:
				var n0 := tr.agents.size()
				if _spawn_thread:
					# (main-thread round 10: QC_TJ_SPAWN_THREAD=1 asks for the pass as update does; it runs after the step,
					# on the traffic's thread with QC_TJ_ASYNC=1, and its car is added at the step's join)
					tr._spawn_request(cam.global_position, data.slot(14.0), tr.agents.size() < n_cars / 2)
					_spawn_n0 = n0
				else:
					tr._spawn(cam.global_position, data.slot(14.0), tr.agents.size() < n_cars / 2)
					if tr.agents.size() > n0:
						_spawn_check(tr.agents[-1], t)
		var td := Time.get_ticks_usec()
		# (main-thread round 2: update's own drive step: the reads, every car's step, the writes; QC_TJ_ASYNC=1 runs the
		# steps on the traffic's thread as the game does: the state hash must be the same either way)
		# (play-session hitches 11-10 night: QC_TJ_JOIN=ask takes the step back through the asking join, with a grace
		# long enough that it always comes back in its tick: the hash must be the waiting join's)
		if _join_ask:
			var back := tr.drive_step_ask(DT, cam.global_position, 60000000)
			if not back:
				n_ask_late += 1
		else:
			tr.drive_step(DT, cam.global_position)
		drive_us += Time.get_ticks_usec() - td
		if _spawn_n0 >= 0:
			if tr.agents.size() > _spawn_n0:
				_spawn_check(tr.agents[-1], t)
			_spawn_n0 = -1
		for ag in tr.agents:
			seg_sum += ag.segs.size()
			# (drive perf round 11-08) every car's state each tick in one running hash: an exact-equality check of a
			# cost change (the same hash = the same positions, speeds, reasons and blockers on every tick)
			_state_h = hash([_state_h, ag.car.global_transform, ag.v, ag.vt, ag.s, ag.reason, ag.j_state,
				tr.agents.find(ag.blocker) if ag.blocker != null else -2])
		seg_n += tr.agents.size()
		if _trace.size() >= 5 and t >= _trace[3] and t <= _trace[4]:
			# (11-02 c) a car new in the trace's circle: its path as it is then
			for ag in tr.agents:
				var gp := ag.car.global_position
				if not _traced.has(ag) and Vector2(gp.x - _trace[0], -gp.z - _trace[1]).length() < _trace[2]:
					_traced[ag] = true
					print("[tj] trace new t %.3f id %d %s at (%.2f, %.2f) s %.2f" % [t, ag.get_instance_id() % 10000, ag.model, gp.x, -gp.z, ag.s])
					for q in ag.segs:
						var qa: Vector3 = q["a"]
						var qb: Vector3 = q["b"]
						print("[tj] trace   seg %s%d (%.2f, %.2f) -> (%.2f, %.2f) len %.2f hdg %.0f end %d r %.1f" % ["conn turn %.2f " % float(q["turn"]) if bool(q["connector"]) else "lane ",
							int(q["lane"]), qa.x, -qa.z, qb.x, -qb.z, qa.distance_to(qb), rad_to_deg(atan2(qb.x - qa.x, -(qb.z - qa.z))), int(q["end_node"]), float(q.get("r", -1.0))])
		ticks += 1
		max_alive = maxi(max_alive, tr.agents.size())
		_overlaps(t)
		_turns(t)
		_stops(t)
		_boxes(t)
		_lane_keep(t)
		if not _watch.is_empty() and ticks % 18 == 0:
			for ag in tr.agents:
				var g := ag.car.global_position
				if Vector2(g.x - _watch[0], -g.z - _watch[1]).length() < _watch[2]:
					print("[tj] watch t %.2f %s j %s; junction %d state %d prog %.1f len %.1f in %.1f stop %d id %d %s" % [t, _desc(ag),
					ag.junction, ag.j_q, ag.j_state, ag.j_prog, ag.j_len, ag.j_in, ag.j_stop, ag.get_instance_id() % 10000, (ag.exit_why if ag.reason == "box" else ("" if ag.j_state != 1 else "ask %.1f cls %d ready %s %s" % [ag.j_ask_t / 72.0, ag.j_class, ag.j_ready, ag.exit_why])) + (" by %s id %d (%.1f, %.1f)" % [ag.blocker.model, ag.blocker.get_instance_id() % 10000, ag.blocker.car.global_position.x, -ag.blocker.car.global_position.z] if ag.blocker != null else "")])
					for o in tr.agents:
						if o == ag or o.get_instance_id() < ag.get_instance_id() or o.car.global_position.distance_to(g) > 40.0:
							continue
						var mine := tr._path_samples(ag)
						var theirs := tr._path_samples(o)
						var bmin := INF
						var bd := 0.0
						var bp := Vector3.ZERO
						var bs := Vector2.ZERO
						for p in mine:
							for q in theirs:
								var dd := Vector2((p[0] as Vector3).x - (q[0] as Vector3).x, (p[0] as Vector3).z - (q[0] as Vector3).z).length()
								if dd < bmin:
									bmin = dd
									bd = (p[2] as Vector3).dot(q[2] as Vector3)
									bp = p[0]
									bs = Vector2(float(p[1]), float(q[1]))
						if bmin < 4.0:
							print("[tj]    pair with %s: closest samples %.2f m, cos %.2f at (%.1f, %.1f), along %.1f / %.1f" % [o.model, bmin, bd, bp.x, -bp.z, bs.x, bs.y])
		await physics_frame
		t += DT
	print("[tj] %.0f s simulated, up to %d cars, %d spawned; the cars' drive (plan + rails) %.3f ms a tick (desktop)" % [
		sim_s, max_alive, tr.spawned_total, float(drive_us) / maxf(ticks, 1) / 1000.0])
	if _sv != null:
		print("[tj] (11-30) a siren through the network (QC_TJ_SIREN=1, police3 on rails at %.0f m/s, %.1f m left of the lanes): %d passes, %d cars gave way, %d junction hold-plans, %d car-ticks moved over (max %.2f m); the siren plans %.3f ms a tick%s" % [
			SV_V, -SV_SIDE, _sv_passes, tr.siren_yields, tr.siren_j_holds, _sv_moved, _sv_off_max, tr.siren_us / 1000.0 / maxf(ticks, 1),
			" [QC_OLD_SIREN_YIELD=1]" if TrafficPopulation.OLD_SIREN_YIELD else ""])
	print("[tj] state hash %d (every car, every tick)%s" % [_state_h, (" | drive step on the traffic's thread: %d steps, %.1f ms waited, %.1f ms on the thread" % [
		tr.async_steps, tr.async_wait_us / 1000.0, tr.async_task_us / 1000.0]) if tr.async_on else ""])
	if _spawn_thread:
		print("[tj] spawn passes after the step (main-thread round 10): %d" % tr.spawn_thread_passes)
	if _join_ask:
		print("[tj] join: asked (QC_TJ_JOIN=ask), %d steps not back within the grace, %d late frames" % [n_ask_late, tr.async_late_frames])
		check(n_ask_late == 0 and tr.async_late_frames == 0, "the asking join: every step back in its tick")
	print("[tj] (11-08) plans at the far and unseen interval: %d; cars in view now %d of %d" % [tr.far_plans, tr.agents.filter(func(x): return x.seen).size(), tr.agents.size()])
	# (Fort Zancudo round 11-07: the parked generators' work)
	var cg_n := {}
	for k in tr._cg_state:
		var key := str(tr._cg_state[k])
		cg_n[key] = int(cg_n.get(key, 0)) + 1
	print("[tj] (11-07) parked vehicles at the end: %d; generator states %s" % [tr.parked_cars.size(), cg_n])
	var su: PackedInt64Array = tr._sec_us
	print("[tj] (11-05 m) the drive's sections, ms a tick: extend %.3f, plan %.3f, place %.3f, lod %.3f, cost %.3f, driver %.3f" % [
		su[0] / 1000.0 / maxf(ticks, 1), su[1] / 1000.0 / maxf(ticks, 1), su[2] / 1000.0 / maxf(ticks, 1), su[3] / 1000.0 / maxf(ticks, 1),
		su[4] / 1000.0 / maxf(ticks, 1), su[5] / 1000.0 / maxf(ticks, 1)])
	var ru := TrafficPopulation.rule_us
	print("[tj] of it, ms a tick: merge %.3f, box %.3f, cross %.3f, car ahead %.3f" % [ru[0] / 1000.0 / maxf(ticks, 1),
		ru[1] / 1000.0 / maxf(ticks, 1), ru[2] / 1000.0 / maxf(ticks, 1), ru[3] / 1000.0 / maxf(ticks, 1)])
	if ru.size() >= 5:
		print("[tj] junction plan (11-02) %.3f ms a tick; %d admitted, %d car-plans held at an entry, %d left turns not taken (cannot go left), %d junction boxes loaded" % [
			ru[4] / 1000.0 / maxf(ticks, 1), tr.j_admits, tr.j_waits, tr.no_left_skips, data.junc_box.size()])
	if ru.size() >= 10:
		print("[tj] (11-05 m) of the plan, ms a tick: lane changes %.3f, the path's turns and lines %.3f" % [ru[7] / 1000.0 / maxf(ticks, 1), ru[8] / 1000.0 / maxf(ticks, 1)])
	if ru.size() >= 7:
		print("[tj] (11-05 m) of the junction plan, ms a tick: asking cars' exit room %.3f, of it the chain rule %.3f" % [
			ru[5] / 1000.0 / maxf(ticks, 1), ru[6] / 1000.0 / maxf(ticks, 1)])
	print("[tj] (11-05 u) asks held by a car of the same junction standing at a line inside the span: %d" % tr.inner_line_holds)
	if ru.size() >= 10:
		print("[tj] (11-05 r) of the exit room, ms a tick: the standing-queue and next-line rules %.3f" % (ru[9] / 1000.0 / maxf(ticks, 1)))
	print("[tj] path pieces per car (11-02 c): %.1f" % (float(seg_sum) / maxf(seg_n, 1)))
	print("[tj] junction curves (11-02 b): %d, of them S-steps spread: %d" % [tr.jc_curves, tr.jc_s_curves])
	print("[tj] (11-02 c) asks held by a standing body in the sweep: %d; long-body plans held by their sweep: %d" % [tr.j_body_holds, tr.sweep_holds])
	print("[tj] (11-02 d) asking car-plans with no room past the exit: %d; admitted cars that gave their place up before the line: %d; asking car-plans held by traffic outside the junction: %d; admitted past the point of stopping: %d; held short of an admitted car's way before the line: %d" % [tr.exit_holds, tr.exit_revokes, tr.gap_holds, tr.j_commits, tr.j_early_holds])
	print("[tj] (11-03 e) forks marked down for a car in the wrong lane: %d; spawns refused for a squeezed step: %d; car-plans held by the geometric merge order: %d" % [tr.fork_skips, tr.spawn_step_skips, tr.merge_geo_holds])
	print("[tj] (11-03 f) turns marked down across an approach beside: %d; junction turns taken as arcs that were jogs: %d; asks held by a standing body in the sweep: %d" % [
		tr.approach_skips, tr.jog_arcs, tr.j_body_holds])
	print("[tj] (11-03 g) twin one-lane links' ways aimed at their own lane: %d; ways marked down for a left-turn bay: %d; spawns refused with the front past the line: %d; commits held for a standing body: %d" % [tr.twin_picks, tr.slip_skips, tr.spawn_line_skips, tr.commit_body_holds])
	print("[tj] (11-03 h) path vertices smoothed along the road: %d; spawns refused past the junction's line: %d; box-less junction spans cut: %d; turn guard holds: %d; junction conflicts left out for a car held behind: %d" % [tr.road_smooths, tr.spawn_entry_skips, tr.nobox_cuts, tr.turn_guard_holds, tr.held_behind_skips])
	print("[tj] (11-04 j) exit checks with the red light past the path's end: %d; spawns slowed to stop at their junction's entry: %d" % [tr.red_beyond_holds, tr.spawn_ask_slows])
	print("[tj] (11-04 k) exit checks held by a body over the path, its centre off it: %d" % tr.exit_body_holds)
	print("[tj] (11-04 l) exit checks through the next junctions to a red light: %d, held: %d" % [tr.chain_checks, tr.chain_holds])
	print("[tj] (11-04 l) exit checks held for a light past the exit turning before the car gets there: %d" % tr.light_soon_holds)
	print("[tj] (11-05 o) exit checks held by the slots laid out at the queue's real stopping gaps: %d" % tr.queue_stop_holds)
	print("[tj] (11-05 p) exit checks held by the cars moving up to a standing car past the exit: %d" % tr.stand_queue_holds)
	print("[tj] (11-05 q) cars counted by the merge order where their way joins the path past the exit: %d" % tr.stand_merges)
	print("[tj] (11-05 q) exit checks with the next junction's line close past the exit: %d, held by the queue to it: %d" % [tr.next_line_checks, tr.next_line_holds])
	var hold_at: Array = tr.chain_hold_at.keys()
	hold_at.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return int(tr.chain_hold_at[a]) > int(tr.chain_hold_at[b]))
	var hs := PackedStringArray()
	for k in hold_at.slice(0, 6):
		hs.append("(%d, %d) %d" % [k.x, k.y, int(tr.chain_hold_at[k])])
	print("[tj] (11-05 m) chain holds by place: %s" % ", ".join(hs))
	print("[tj] (11-05 m) chain walks made: %d; chain checks through a green light's line (no span): %d" % [tr.chain_walks, tr.chain_green_checks])
	print("[tj] overlaps: %d (within %.0f m of the camera: %d; starting at a spawn: %d)" % [n_overlap, NEAR_M, n_near, n_spawn_overlap])
	print("[tj] hub (%.0f, %.0f) within %.0f m: overlaps %d, heading snaps %d, released stuck %d" % [HUB.x, HUB.y, HUB_R,
		hub_overlap, hub_sharp, hub_stuck])
	for e in events.slice(0, 40):
		print("[tj]   ", e)
	_stop_report()
	print("[tj] sharp turns on rails (> %.0f deg/m): %d" % [TURN_SHARP, n_sharp])
	for s in sharp_at.slice(0, 20):
		print("[tj]   ", s)
	print("[tj] swerves (|lat jerk| > %.0f m/s3 or |lat acc| > %.0f m/s2 over %.3f s): %d over %.2f car-km = %.1f per car-km; mean |jerk| %.2f m/s3" % [
		SW_JERK, SW_ACC, SW_N * DT, n_swerve, sw_m / 1000.0, n_swerve / maxf(sw_m / 1000.0, 0.001), sw_jerk_sum / maxf(sw_windows, 1)])
	print("[tj] swerves by piece (11-02 c): %s; eased turns %d, eased steps %d" % [sw_kind, tr.ease_turns, tr.ease_steps])
	for s in sw_at.slice(0, 30):
		print("[tj]   swerve ", s)
	var swp := sw_place.keys()
	swp.sort_custom(func(x, y): return int(sw_place[x]) > int(sw_place[y]))
	print("[tj] swerves by place (11-03 h): %s" % ", ".join(swp.slice(0, 30).map(func(k): return "%s %d" % [k, sw_place[k]])))
	_lane_report()
	print("[tj] path kinks over %.0f deg (places): %d" % [KINK_DEG, kinks.size()])
	for k in kinks.keys().slice(0, 25):
		print("[tj]   ", kinks[k])
	# (11-02 junctions round: 6 contacts / 10 snaps / 28 released on this seed, from 31 / 27 / 31; QC_OLD_JUNCTIONS=1 keeps
	# the 11-01 evening bounds)
	var max_near := MAX_NEAR if TrafficPopulation.OLD_JUNCTIONS else 20
	var max_snaps := MAX_SNAPS if TrafficPopulation.OLD_JUNCTIONS else 25
	var max_stuck := MAX_STUCK
	# (11-02 b: the game's junction plans, junction arcs, the entries and widths; seed 5 at Legion 1 / 1 / 6 and
	# 7.3 swerves a car-km, from 6 / 10 / 28 and 13.7. Any of the round's QC_OLD_* switches keeps the bounds above)
	var round_b := not (TrafficPopulation.OLD_JUNCTIONS or PopData.OLD_TEMPLATES or TrafficPopulation.OLD_JCURVE 		or TrafficPopulation.OLD_JENTRY or TrafficPopulation.OLD_AHEAD_W or TrafficPopulation.OLD_STUCK_LIGHT)
	if round_b:
		max_near = 8
		max_snaps = 8
		max_stuck = 12
		# (11-02 c: eased curves, step lengths, bodies on turns; seed 5 at Legion 1 contact / 0 snaps / 1 released and 5.9
		# swerves a car-km, from 1 / 1 / 6 and 7.3. Any of the round's QC_OLD_EASE / QC_OLD_STEP_LEN / QC_OLD_BODY keeps the
		# 11-02 b bounds)
		var round_c := not (TrafficPopulation.OLD_EASE or TrafficPopulation.OLD_STEP_LEN or TrafficPopulation.OLD_BODY)
		var max_sw := 9.0 if round_c else 11.0
		if round_c:
			max_snaps = 2
		check(n_swerve / maxf(sw_m / 1000.0, 0.001) <= max_sw, "at most %.0f swerves a car-km (%.1f)" % [max_sw, n_swerve / maxf(sw_m / 1000.0, 0.001)])
		# (11-02 d: don't block the box, gap acceptance, commits, early stops, spawn room; 8 runs at 40 cars: 0-4
		# contacts, 0-1 deadlocks and no 3-car cycles per run. Any of the round's QC_OLD_* switches keeps round c's bounds)
		var round_d := round_c and not (TrafficPopulation.OLD_EXIT or TrafficPopulation.OLD_GRID or TrafficPopulation.OLD_GAP 			or TrafficPopulation.OLD_HEADPAR or TrafficPopulation.OLD_SPAWN_GAP or TrafficPopulation.OLD_COMMIT 			or TrafficPopulation.OLD_EARLY or TrafficPopulation.OLD_QUEUE_RED or TrafficPopulation.OLD_SWEEP_IN 			or TrafficPopulation.OLD_BEHIND or TrafficPopulation.OLD_MERGE_ANY)
		if round_d:
			max_near = 5
			check(n_dead <= 2, "at most 2 two-car deadlocks standing over %.0f s (%d)" % [BOX_S, n_dead])
			check(n_gcyc == 0, "no blocker cycles of 3 or more cars standing over %.0f s (%d)" % [BOX_S, n_gcyc])
	check(n_near <= max_near, "at most %d pairs of traffic cars touching within %.0f m of the camera (%d)" % [max_near, NEAR_M, n_near])
	check(n_sharp <= max_snaps, "at most %d heading snaps over %.0f deg in a tick on rails (%d)" % [max_snaps, SNAP_DEG, n_sharp])
	check(n_stuck_release <= max_stuck, "at most %d cars released stuck for 30 s (%d)" % [max_stuck, n_stuck_release])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## The car's footprint corners in plan (x, z), its hull box shrunk OVERLAP_SHRINK a side.
func _corners(car: GtaVehicle) -> PackedVector2Array:
	var mn := car.hull_min
	var mx := car.hull_max
	var s := OVERLAP_SHRINK
	var out := PackedVector2Array()
	for c in [Vector3(mn.x + s, 0, mn.z + s), Vector3(mx.x - s, 0, mn.z + s), Vector3(mx.x - s, 0, mx.z - s), Vector3(mn.x + s, 0, mx.z - s)]:
		var w: Vector3 = car.global_transform * c
		out.append(Vector2(w.x, w.z))
	return out

static func _sep(a: PackedVector2Array, b: PackedVector2Array) -> bool:
	for poly in [a, b]:
		for i in 4:
			var e: Vector2 = poly[(i + 1) % 4] - poly[i]
			var ax := Vector2(-e.y, e.x)
			var amin := INF
			var amax := -INF
			var bmin := INF
			var bmax := -INF
			for p in a:
				var d := p.dot(ax)
				amin = minf(amin, d)
				amax = maxf(amax, d)
			for p in b:
				var d := p.dot(ax)
				bmin = minf(bmin, d)
				bmax = maxf(bmax, d)
			if amax < bmin or bmax < amin:
				return true
	return false

func _desc(ag: TrafficPopulation.Agent) -> String:
	var sg: Dictionary = ag.segs[0]
	var g := ag.car.global_position
	var f := -ag.car.global_basis.z
	return "%s (%.1f, %.1f) hdg %.0f v %.1f %s %s%d s %.1f%s" % [ag.model, g.x, -g.z, rad_to_deg(atan2(f.x, -f.z)), ag.v, ag.reason,
		"conn turn %.2f " % float(sg["turn"]) if bool(sg["connector"]) else "lane ", int(sg["lane"]), ag.s,
		" [%s]" % ag.exit_why if ag.reason == "box" and ag.exit_why != "" else ""]

func _spawn_check(ag: TrafficPopulation.Agent, t: float) -> void:
	var ca := _corners(ag.car)
	for o in tr.agents:
		if o == ag:
			continue
		if o.car.global_position.distance_to(ag.car.global_position) < 15.0 and not _sep(ca, _corners(o.car)) 				and absf(o.car.global_position.y - ag.car.global_position.y) <= LEVEL_M:
			n_spawn_overlap += 1
			n_overlap += 1
			_touch[_key(ag, o)] = true
			events.append("t %.1f SPAWN into: %s  |  %s" % [t, _desc(ag), _desc(o)])

## (11-02) Legion's (172, -818) hub, where the 11-01 evening round's stuck cars gathered: counts within HUB_R m of it
const HUB := Vector2(172.0, -818.0)
const HUB_R := 35.0
var hub_overlap := 0
var hub_sharp := 0
var hub_stuck := 0
func _at_hub(ag: TrafficPopulation.Agent) -> bool:
	var g := ag.car.global_position
	return Vector2(g.x - HUB.x, -g.z - HUB.y).length() < HUB_R

func _key(a: TrafficPopulation.Agent, b: TrafficPopulation.Agent) -> String:
	var ia := a.get_instance_id()
	var ib := b.get_instance_id()
	return "%d_%d" % [mini(ia, ib), maxi(ia, ib)]

func _overlaps(t: float) -> void:
	var n := tr.agents.size()
	var cs: Array = []
	for ag in tr.agents:
		cs.append(_corners(ag.car))
	for i in n:
		for j in range(i + 1, n):
			var a: TrafficPopulation.Agent = tr.agents[i]
			var b: TrafficPopulation.Agent = tr.agents[j]
			var k := _key(a, b)
			# (11-02 b: and a car on a bridge over the other's road is not touching it: downtown's (-120, -715) overpass is
			# 7 m over the avenue, its crossings were counted as contacts)
			if a.car.global_position.distance_to(b.car.global_position) > 16.0 					or absf(a.car.global_position.y - b.car.global_position.y) > LEVEL_M:
				_touch.erase(k)
				continue
			var hit := not _sep(cs[i], cs[j])
			if hit and not _touch.has(k):
				_touch[k] = true
				n_overlap += 1
				if a.car.global_position.distance_to(tr.camera.global_position) < NEAR_M:
					n_near += 1
				if _at_hub(a):
					hub_overlap += 1
				events.append("t %.1f %s  |  %s" % [t, _desc(a), _desc(b)])
			elif not hit:
				_touch.erase(k)

## Path kinks: consecutive pieces of a car's path meeting at more than KINK_DEG (each place once).
const KINK_DEG := 20.0
var kinks := {}
func _kinks() -> void:
	for ag in tr.agents:
		for i in ag.segs.size() - 1:
			var a: Dictionary = ag.segs[i]
			var b: Dictionary = ag.segs[i + 1]
			var da: Vector3 = (a["b"] as Vector3) - (a["a"] as Vector3)
			var db: Vector3 = (b["b"] as Vector3) - (b["a"] as Vector3)
			da.y = 0.0
			db.y = 0.0
			if da.length() < 0.05 or db.length() < 0.05:
				continue
			var ang := rad_to_deg(da.angle_to(db))
			if ang > KINK_DEG:
				var p: Vector3 = a["b"]
				var k := "%d,%d" % [roundi(p.x), roundi(p.z)]
				if not kinks.has(k):
					kinks[k] = "%.0f deg at (%.1f, %.1f): %s%d (%.1f m) -> %s%d (%.1f m)" % [ang, p.x, -p.z,
						"conn " if bool(a["connector"]) else "lane ", int(a["lane"]), da.length(),
						"conn " if bool(b["connector"]) else "lane ", int(b["lane"]), db.length()]

## Jams (11-01 evening round): car-ticks stopped (v < 0.3 m/s) by the reason the car gives; stops over LONG_STOP s by
## reason and place (each car once per stop); cars the 30 s stuck rule released (a jam the traffic never cleared).
const LONG_STOP := 15.0
const STAND_S := 50.0
var n_stand := 0
var stand_at: Array[String] = []
var n_stuck_release := 0
var stuck_at: Array[String] = []
var stopped_ticks := {}     ## reason -> car-ticks stopped
var moving_ticks := 0
var _stop_since := {}       ## agent -> [t start, reason]
var long_stops: Array[String] = []
var long_by_reason := {}

func _stops(t: float) -> void:
	for ag in tr.agents:
		if ag.v < 0.3:
			stopped_ticks[ag.reason] = int(stopped_ticks.get(ag.reason, 0)) + 1
			if not _stop_since.has(ag):
				_stop_since[ag] = [t, ag.reason, false, false]
			else:
				var st: Array = _stop_since[ag]
				# (11-02 b) standing longer than any red of the game's junction plans (5 phases of 10 s + all-reds: 44 s), for
				# whatever reason: the stuck measure that does not depend on the 30 s rule's exceptions
				if not bool(st[3]) and t - float(st[0]) > STAND_S:
					st[3] = true
					n_stand += 1
					# (11-02 d) a gridlock: the chain of blockers passes a car stopped inside a junction it was admitted to
					var gb := ag
					for _i in 10:
						if gb == null or gb.blocker == null:
							break
						if gb.reason == "junction" and _in_box_stopped(gb.blocker):
							n_grid += 1
							# (11-04 j) the box car standing there over GRID_SETTLE_S: not one just admitted and starting off
							var bs0: Variant = _box_since.get(gb.blocker)
							if bs0 != null and t - float(bs0[0]) > GRID_SETTLE_S:
								n_grid_settled += 1
							if grid_at.size() < 30:
								grid_at.append("t %.1f gridlock: %s%s" % [t, _desc(ag), _chain(ag, false)])
							break
						gb = gb.blocker
						if gb == ag:
							break
					if stand_at.size() < 40:
						stand_at.append("t %.1f standing %.0f s: %s%s%s" % [t, t - float(st[0]), _desc(ag), _ahead_desc(ag), _chain(ag)])
				if not bool(st[2]) and t - float(st[0]) > LONG_STOP:
					st[2] = true
					long_by_reason[ag.reason] = int(long_by_reason.get(ag.reason, 0)) + 1
					if long_stops.size() < 40:
						long_stops.append("t %.1f stopped %.0f s: %s%s" % [t, t - float(st[0]), _desc(ag), _ahead_desc(ag)])
		else:
			moving_ticks += 1
			_stop_since.erase(ag)

## (11-02 d) Blocked boxes and deadlocks. A box is blocked when a car admitted to a junction stands with its front past
## the junction's line and its back short of the exit for over BOX_S s (it can only be waiting on the car ahead: an
## admitted car keeps no junction rule). A deadlock is a cycle of blockers (Agent.blocker), every member stopped, lasting
## over BOX_S s: counted once per set of members.
const BOX_S := 10.0
var n_grid := 0
## (11-04 j) gridlocks whose box car has stood in its box over GRID_SETTLE_S. Legion seed 5's one (219, -1016): a speedo
## held ~7 s on its green for the cars admitted before it, then 43 s at the game's red (6671's template), counted at 50 s
## because the bus ahead had just been admitted on its own green and was starting off (v < 0.3) in the box
const GRID_SETTLE_S := 2.0
var n_grid_settled := 0
var grid_at: Array[String] = []
var n_box_block := 0
var box_at: Array[String] = []
var _box_since := {}        ## agent -> [t start, junction, counted]
var n_dead := 0
var n_gcyc := 0
var dead_at: Array[String] = []
var _dead_seen := {}        ## sorted member ids -> true
var _dead_since := {}       ## sorted member ids -> t first seen

func _in_box_stopped(ag: TrafficPopulation.Agent) -> bool:
	return ag.j_state == TrafficPopulation.J_IN and ag.v < 0.3 and ag.j_prog + ag.front > 0.5 and ag.j_prog - ag.rear < ag.j_len

func _boxes(t: float) -> void:
	for ag in tr.agents:
		if _in_box_stopped(ag):
			var st: Variant = _box_since.get(ag)
			if st == null or int(st[1]) != ag.j_q:
				st = [t, ag.j_q, false, false]
				_box_since[ag] = st
			# (only a box someone waits on: the cross street held by the junction's plan for it)
			if not bool(st[3]):
				for o in tr.agents:
					if o.blocker == ag and o.v < 0.3 and o.reason == "junction":
						st[3] = true
						break
			if not bool(st[2]) and bool(st[3]) and t - float(st[0]) > BOX_S:
				st[2] = true
				n_box_block += 1
				if box_at.size() < 30:
					box_at.append("t %.1f box blocked %.0f s: %s%s" % [t, t - float(st[0]), _desc(ag), _chain(ag, false)])
		else:
			_box_since.erase(ag)
	if ticks % 18 != 0:
		return
	var live := {}
	for ag in tr.agents:
		if ag.v > 0.3 or ag.blocker == null:
			continue
		var cyc: Array = [ag]
		var b: TrafficPopulation.Agent = ag.blocker
		while b != null and b != ag and cyc.size() < 8 and b.v <= 0.3 and not (b in cyc):
			cyc.append(b)
			b = b.blocker
		if b != ag:
			continue
		var ids: Array = cyc.map(func(x): return x.get_instance_id())
		ids.sort()
		var key := str(ids)
		live[key] = true
		if not _dead_since.has(key):
			_dead_since[key] = t
		elif not _dead_seen.has(key) and t - float(_dead_since[key]) > BOX_S:
			_dead_seen[key] = true
			# (two cars: bodies in each other's way; three or more: a queue round junctions, a gridlock)
			if cyc.size() <= 2:
				n_dead += 1
			else:
				n_gcyc += 1
			if dead_at.size() < 30:
				dead_at.append("t %.1f %s (%d cars): %s%s" % [t, "deadlock" if cyc.size() <= 2 else "gridlock cycle", cyc.size(), _desc(ag), _chain(ag, false)])
	for k in _dead_since.keys():
		if not live.has(k):
			_dead_since.erase(k)

## What the stopped car has in front of it: the nearest car within 12 m ahead (distance, its speed and reason).
func _ahead_desc(ag: TrafficPopulation.Agent) -> String:
	var fwd := -ag.car.global_basis.z
	var best: TrafficPopulation.Agent = null
	var bd := 12.0
	for o in tr.agents:
		if o == ag:
			continue
		var d := o.car.global_position - ag.car.global_position
		var along := d.dot(fwd)
		if along > 0.0 and absf(d.cross(fwd).y) < 2.5 and d.length() < bd:
			bd = d.length()
			best = o
	if best == null:
		return "  [nothing ahead within 12 m]"
	return "  [ahead %.1f m: v %.1f %s]" % [bd, best.v, best.reason]

## The car-ahead blockers from a car: " -> <desc>" each, until none, a repeat (a cycle: marked) or 6.
func _chain(ag: TrafficPopulation.Agent, count: bool = true) -> String:
	var out := ""
	var seen: Array = [ag]
	var b: TrafficPopulation.Agent = ag.blocker
	for i in 6:
		if b == null:
			break
		if b in seen:
			out += "  -> CYCLE back to #%d" % seen.find(b)
			if count:
				n_cycles += 1
			break
		out += "  -> %s" % _desc(b)
		seen.append(b)
		b = b.blocker
	return out
var n_cycles := 0
var _watch: Array = Array(OS.get_environment("QC_TJ_WATCH").split(",", false)).map(func(x): return float(x))

func _stop_report() -> void:
	var total := moving_ticks
	for r in stopped_ticks:
		total += int(stopped_ticks[r])
	var parts := PackedStringArray()
	for r in stopped_ticks:
		parts.append("%s %.1f%%" % [r, 100.0 * int(stopped_ticks[r]) / maxf(total, 1)])
	print("[tj] stopped car-ticks by reason: %s (moving %.1f%%)" % [", ".join(parts), 100.0 * moving_ticks / maxf(total, 1)])
	print("[tj] stops over %.0f s: %s; released stuck (30 s): %d (in a blocker cycle: %d); stand-offs broken: %d" % [LONG_STOP, long_by_reason, n_stuck_release, n_cycles, tr.unlocks])
	for e in long_stops.slice(0, 30):
		print("[tj]   ", e)
	print("[tj] standing over %.0f s (any reason): %d" % [STAND_S, n_stand])
	for e in stand_at.slice(0, 40):
		print("[tj]   ", e)
	print("[tj] gridlocks (11-02 d: standing over %.0f s, held by a junction for a car stopped in its box): %d; boxes blocked over %.0f s: %d; deadlocks (2-car blocker cycles standing over %.0f s): %d; gridlock cycles (3+ cars): %d" % [
		STAND_S, n_grid, BOX_S, n_box_block, BOX_S, n_dead, n_gcyc])
	print("[tj] (11-04 j) gridlocks whose box car had stood there over %.0f s: %d" % [GRID_SETTLE_S, n_grid_settled])
	for e in grid_at.slice(0, 20):
		print("[tj]   ", e)
	for e in box_at.slice(0, 30):
		print("[tj]   ", e)
	for e in dead_at.slice(0, 30):
		print("[tj]   ", e)
	for e in stuck_at.slice(0, 60):
		print("[tj]   ", e)

func _turns(t: float) -> void:
	_kinks()
	for ag in tr.agents:
		var p := ag.car.global_position
		var yaw := ag.car.global_rotation.y
		if _prev.has(ag):
			var pp: Array = _prev[ag]
			var moved := Vector2(p.x - (pp[0] as Vector3).x, p.z - (pp[0] as Vector3).z).length()
			if moved > 0.05:
				var dy := absf(rad_to_deg(angle_difference(float(pp[1]), yaw)))
				# (a heading snap: over SNAP_DEG in one tick's motion, and a turn tighter than TURN_SHARP deg/m)
				if dy / moved > TURN_SHARP and dy > SNAP_DEG:
					n_sharp += 1
					if _at_hub(ag):
						hub_sharp += 1
					if sharp_at.size() < 60:
						sharp_at.append("t %.1f %.0f deg over %.2f m: %s" % [t, dy, moved, _desc(ag)])
		_prev[ag] = [p, yaw]
		_swerve(ag, t)

## (traffic round 11-02 b) Swerving: over windows of SW_N ticks (0.125 s, a multiple of the far cars' 3-tick placing),
## the body's lateral acceleration v x yaw rate and its change between consecutive windows (lateral jerk). A swerve:
## |jerk| over SW_JERK m/s3 or |lateral acceleration| over SW_ACC m/s2, once per car per SW_GAP s. Per car-km driven
## (cars within NEAR_M of the camera, on rails). Calm city driving stays under ~2-3 m/s2 and ~5 m/s3 (INFERRED from
## driver comfort literature: 0.3 g lateral, jerk under ~1 g/s).
const SW_N := 9
const SW_JERK := 10.0
const SW_ACC := 5.0
const SW_GAP := 1.0
var _sw := {}               ## agent -> {h: Array of [pos, yaw] (SW_N * 2 + 1 kept), a: last window's lateral accel, last: t}
var n_swerve := 0
var sw_m := 0.0             ## metres driven by cars within NEAR_M (rails)
var sw_at: Array[String] = []
var sw_jerk_sum := 0.0      ## sum of |jerk| over windows (mean |jerk| report)
var sw_windows := 0
var sw_kind := {}           ## (11-02 c) swerves by what the car was on: turn / step / lane
var sw_place := {}          ## (11-03 h) swerves by place (10 m), piece and lane
var _traced := {}
var _trace: Array = Array(OS.get_environment("QC_TJ_TRACE").split(",", false)).map(func(x): return float(x))   ## x,y,r,t0,t1 (GTA)
func _swerve(ag: TrafficPopulation.Agent, t: float) -> void:
	if ag.physics:
		_sw.erase(ag)
		return
	var p := ag.car.global_position
	var st: Dictionary = _sw.get(ag, {})
	if st.is_empty():
		st = {"h": [], "a": NAN, "last": -10.0, "k": 0}
		_sw[ag] = st
	var h: Array = st["h"]
	if not h.is_empty():
		var pp: Vector3 = h[-1][0]
		if p.distance_to(tr.camera.global_position) < NEAR_M:
			sw_m += Vector2(p.x - pp.x, p.z - pp.z).length()
	h.append([p, ag.car.global_rotation.y])
	if h.size() > SW_N + 1:
		h.pop_front()
	st["k"] = int(st["k"]) + 1
	if h.size() < SW_N + 1 or int(st["k"]) % SW_N != 0:
		return
	var p0: Vector3 = h[0][0]
	var dist := Vector2(p.x - p0.x, p.z - p0.z).length()
	var tw := SW_N * DT
	var om := angle_difference(float(h[0][1]), float(h[-1][1])) / tw
	var a := dist / tw * om
	var a_prev: float = st["a"]
	st["a"] = a
	if is_nan(a_prev) or p.distance_to(tr.camera.global_position) > NEAR_M:
		return
	var jerk := (a - a_prev) / tw
	if _trace.size() >= 5 and t >= _trace[3] and t <= _trace[4] and Vector2(p.x - _trace[0], -p.z - _trace[1]).length() < _trace[2]:
		var sg: Dictionary = ag.segs[0]
		print("[tj] trace t %.3f id %d %s (%.2f, %.2f) yaw %.1f v %.2f a %.2f jerk %.1f %s%d s %.2f/%.2f reason %s" % [t, ag.get_instance_id() % 10000,
			ag.model, p.x, -p.z, rad_to_deg(float(h[-1][1])), dist / tw, a, jerk, "conn turn %.2f " % float(sg["turn"]) if bool(sg["connector"]) else "lane ",
			int(sg["lane"]), ag.s, tr._seg_len(sg), ag.reason])
		if not _traced.has(ag):
			_traced[ag] = true
			for q in ag.segs:
				var qa: Vector3 = q["a"]
				var qb: Vector3 = q["b"]
				print("[tj] trace   seg %s%d (%.2f, %.2f) -> (%.2f, %.2f) len %.2f hdg %.0f end %d" % ["conn turn %.2f " % float(q["turn"]) if bool(q["connector"]) else "lane ",
					int(q["lane"]), qa.x, -qa.z, qb.x, -qb.z, qa.distance_to(qb), rad_to_deg(atan2(qb.x - qa.x, -(qb.z - qa.z))), int(q["end_node"])])
	sw_jerk_sum += absf(jerk)
	sw_windows += 1
	# (11-03 e) a steering flip: the sideways acceleration reverses (each side over FLIP_A) within FLIP_T s. A lane
	# change is one (its sine step's two lobes); a weave is several
	if absf(a) > FLIP_A:
		var sgn := signf(a)
		if float(st.get("fs", 0.0)) == -sgn and t - float(st.get("ft", -10.0)) < FLIP_T:
			n_flip += 1
			var sgf: Dictionary = ag.segs[0]
			var fk := "(%d, %d) %s" % [roundi(p.x / 10.0) * 10, roundi(-p.z / 10.0) * 10, ("turn" if float(sgf["turn"]) > 0.35 else "step") if bool(sgf["connector"]) else "lane"]
			flip_at[fk] = int(flip_at.get(fk, 0)) + 1
		st["fs"] = sgn
		st["ft"] = t
	if (absf(jerk) > SW_JERK or absf(a) > SW_ACC) and t - float(st["last"]) > SW_GAP:
		st["last"] = t
		n_swerve += 1
		# (11-02 c) by what the car is on: a junction turn's piece (over 0.35 rad), a step's (a lane change, a merge, a lane
		# offset between links), a lane
		var sk: Dictionary = ag.segs[0]
		var kind := "lane"
		if bool(sk["connector"]):
			kind = "turn" if float(sk["turn"]) > 0.35 else "step"
		sw_kind[kind] = int(sw_kind.get(kind, 0)) + 1
		# (11-03 h) and by place (10 m), piece and lane
		var swk := "(%d, %d) %s %d" % [roundi(p.x / 10.0) * 10, roundi(-p.z / 10.0) * 10, kind, int(sk["lane"])]
		sw_place[swk] = int(sw_place.get(swk, 0)) + 1
		if sw_at.size() < 60:
			sw_at.append("t %.1f lat acc %.1f m/s2 jerk %.0f m/s3 (v %.1f): %s" % [t, a, jerk, dist / tw, _desc(ag)])

## (traffic round 11-03 e) Lane keeping, for cars on rails within NEAR_M of the camera:
##   lane dev    every 0.25 s, outside junction boxes and junction turns, the car's distance in plan from the centre line
##               of the nearest lane running its way (lanes within 80 m, heading within ~30 deg): p99 and max, and the
##               samples over LD_OFF m on a plain lane piece (none expected: a lane piece is its lane) or on a step
##   steer flips the sideways acceleration reversing within FLIP_T s (each side over FLIP_A m/s2), per car-km (_swerve)
##   box steps   cars that went straight through a junction box (heading within 0.05 rad from where the front crossed
##               the entry line to where the centre passed the exit) and came out over BOX_STEP_M m to one side of the
##               entry's line: a lane change or jog inside the box
const LD_OFF := 1.6
const FLIP_A := 0.8
const FLIP_T := 2.5
const BOX_STEP_M := 1.5
var ld := PackedFloat32Array()
var ld_lane_off := 0
var ld_step_off := 0
var ld_at: Array[String] = []
var ld_step_at := {}         ## place (10 m) -> samples over LD_OFF on a step
var n_flip := 0
var flip_at := {}            ## place (10 m) and piece -> steering flips
var n_box_step := 0
var box_step_at: Array[String] = []
var _bx := {}               ## agent -> [position, heading] where its front crossed its junction's entry line

func _in_any_box(p: Vector3) -> bool:
	var q := Vector2(p.x, p.z)
	for k in tr.data.junc_box:
		var bx: Rect2 = tr.data.junc_box[k]
		if bx.grow(2.0).has_point(q):
			return true
	return false

func _lane_keep(t: float) -> void:
	var cam := tr.camera.global_position
	for ag in tr.agents:
		if ag.physics:
			continue
		var inb := ag.j_state == TrafficPopulation.J_IN and ag.j_prog + ag.front >= 0.0 and ag.j_prog <= ag.j_len
		if inb and not _bx.has(ag):
			_bx[ag] = [ag.car.global_position, -ag.car.global_basis.z]
		elif not inb and _bx.has(ag):
			var e: Array = _bx[ag]
			_bx.erase(ag)
			var p0: Vector3 = e[0]
			var f0: Vector3 = e[1]
			var f1 := -ag.car.global_basis.z
			f0.y = 0.0
			f1.y = 0.0
			if p0.distance_to(cam) < NEAR_M and f0.length() > 0.1 and f1.length() > 0.1 and absf(f0.signed_angle_to(f1, Vector3.UP)) < 0.05:
				f0 = f0.normalized()
				var rel := ag.car.global_position - p0
				var lat := rel.x * f0.z - rel.z * f0.x
				if absf(lat) > BOX_STEP_M:
					n_box_step += 1
					if box_step_at.size() < 30:
						box_step_at.append("t %.1f box step %.1f m from (%.1f, %.1f): %s" % [t, lat, p0.x, -p0.z, _desc(ag)])
	if ticks % 18 != 0:
		return
	for ag in tr.agents:
		if ag.physics or ag.j_state == TrafficPopulation.J_IN:
			continue
		var sg: Dictionary = ag.segs[0]
		var conn := bool(sg["connector"])
		if conn and float(sg["turn"]) > 0.35:
			continue
		var p := ag.car.global_position
		if p.distance_to(cam) > NEAR_M or _in_any_box(p):
			continue
		var f := -ag.car.global_basis.z
		f.y = 0.0
		if f.length() < 0.1:
			continue
		f = f.normalized()
		var best := INF
		for l in tr.data.lanes_near(p, 80.0):
			var a: Vector3 = tr.data.lane_a[l]
			var b: Vector3 = tr.data.lane_b[l]
			var ab := Vector2(b.x - a.x, b.z - a.z)
			var L2 := ab.length_squared()
			if L2 < 1.0 or absf(a.y - p.y) > 4.0:
				continue
			var L := sqrt(L2)
			if (ab.x * f.x + ab.y * f.z) / L < 0.85:
				continue
			var ap := Vector2(p.x - a.x, p.z - a.z)
			var u := ap.dot(ab) / L2
			if u < -0.02 or u > 1.02:
				continue
			best = minf(best, absf(ap.x * ab.y - ap.y * ab.x) / L)
		if is_inf(best):
			continue
		ld.append(best)
		if best > LD_OFF:
			if conn:
				ld_step_off += 1
				var pk := "(%d, %d)" % [roundi(p.x / 10.0) * 10, roundi(-p.z / 10.0) * 10]
				ld_step_at[pk] = int(ld_step_at.get(pk, 0)) + 1
			else:
				ld_lane_off += 1
				if ld_at.size() < 20:
					ld_at.append("t %.1f %.1f m off its lane on a lane piece: %s" % [t, best, _desc(ag)])

func _lane_report() -> void:
	var srt := ld.duplicate()
	srt.sort()
	var p99 := srt[int(srt.size() * 0.99)] if srt.size() > 0 else 0.0
	var mx := srt[-1] if srt.size() > 0 else 0.0
	var km := maxf(sw_m / 1000.0, 0.001)
	print("[tj] lane dev (11-03 e): peak p99 %.2f m, max %.2f m over %d samples; over %.1f m: %d on lane pieces, %d on steps" % [p99, mx, srt.size(), LD_OFF, ld_lane_off, ld_step_off])
	print("[tj] lane keeping (11-03 e): steer flips %.2f per car-km (%d); straight-through cars stepping over %.1f m inside a junction: %d" % [n_flip / km, n_flip, BOX_STEP_M, n_box_step])
	for e in ld_at.slice(0, 20):
		print("[tj]   ", e)
	var places := ld_step_at.keys()
	places.sort_custom(func(a, b): return int(ld_step_at[a]) > int(ld_step_at[b]))
	print("[tj] lane dev over %.1f m on steps, by place: %s" % [LD_OFF, ", ".join(places.slice(0, 10).map(func(k): return "%s %d" % [k, ld_step_at[k]]))])
	var fps := flip_at.keys()
	fps.sort_custom(func(a, b): return int(flip_at[a]) > int(flip_at[b]))
	print("[tj] steer flips by place: %s" % ", ".join(fps.slice(0, 12).map(func(k): return "%s %d" % [k, flip_at[k]])))
	for e in box_step_at.slice(0, 30):
		print("[tj]   ", e)

## -- traffic sirens round (11-30): QC_TJ_SIREN=1, a siren through the network ------------------------------------------
## police3 (its own SirenLights, PlayerSiren.set_on) on rails at SV_V along the lanes from the one nearest the camera (the
## straightest way on at each node, SV_SIDE m left of the lanes' centres: a driver passing with the siren on), back to
## the start at the route's end. It is not the traffic's player (the cars stay on rails) and does not stop for anything:
## it only gives the traffic a siren to give way to. The run's own bounds hold as they are (traffic against traffic);
## the siren's line in the report: passes, cars that gave way, junction hold-plans, car-ticks moved over.
const SV_V := 18.0
const SV_SIDE := -1.6
var _sv: GtaVehicle = null
var _sv_route := PackedVector3Array()
var _sv_cum := PackedFloat64Array()
var _sv_d := 0.0
var _sv_passes := 0
var _sv_moved := 0
var _sv_off_max := 0.0

func _siren_setup(data: PopData, l0: int) -> void:
	if l0 < 0 or not FileAccess.file_exists("res://gamedata/vehicles/police3/vehicle.json"):
		print("[tj] (11-30) QC_TJ_SIREN: no police3 export or no lane: no siren")
		return
	var pts: Array[Vector3] = [data.lane_a[l0], data.lane_b[l0]]
	var l := l0
	var length := data.lane_length(l0)
	var guard := 0
	while length < 700.0 and guard < 300:
		guard += 1
		var d0 := data.lane_b[l] - data.lane_a[l]
		d0.y = 0.0
		d0 = d0.normalized()
		var best := -1
		var best_sc := -INF
		for o in data.lanes_out[data.lane_to[l]]:
			var d1 := data.lane_b[o] - data.lane_a[o]
			d1.y = 0.0
			if d1.length() < 0.5:
				continue
			var dd := d0.dot(d1.normalized())
			if dd < 0.6:
				continue
			var sc := dd + (0.3 if data.lane_index[o] == data.lane_index[l] else 0.0)
			if sc > best_sc:
				best_sc = sc
				best = o
		if best < 0:
			break
		l = best
		length += pts[pts.size() - 1].distance_to(data.lane_a[l]) + data.lane_length(l)
		pts.append(data.lane_a[l])
		pts.append(data.lane_b[l])
	var acc := 0.0
	for i in pts.size():
		var dn := pts[mini(i + 1, pts.size() - 1)] - pts[maxi(i - 1, 0)]
		dn.y = 0.0
		var q := pts[i] + (dn.normalized().cross(Vector3.UP) * SV_SIDE if dn.length() > 0.01 else Vector3.ZERO)
		if i > 0:
			if q.distance_to(_sv_route[_sv_route.size() - 1]) < 0.05:
				continue
			acc += q.distance_to(_sv_route[_sv_route.size() - 1])
		_sv_route.append(q)
		_sv_cum.append(acc)
	_sv = GtaVehicle.new()
	root.add_child(_sv)
	_sv.spawn("police3")
	_sv.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	_sv.freeze = true
	_sv.set_physics_process(false)
	PlayerSiren.set_on(_sv, "police3", true)
	print("[tj] (11-30) QC_TJ_SIREN: police3 with its siren %s on a %.0f m route from lane %d" % ["on" if PlayerSiren.is_on(_sv) else "NOT on", acc, l0])

func _sv_at(d: float) -> Vector3:
	for i in range(1, _sv_route.size()):
		if _sv_cum[i] >= d:
			return _sv_route[i - 1].lerp(_sv_route[i], (d - _sv_cum[i - 1]) / maxf(_sv_cum[i] - _sv_cum[i - 1], 0.001))
	return _sv_route[_sv_route.size() - 1]

func _siren_step() -> void:
	_sv_d += SV_V * DT
	if _sv_d > _sv_cum[_sv_cum.size() - 1] - 5.0:
		_sv_d = 0.0
		_sv_passes += 1
	var p := _sv_at(_sv_d)
	var ah := _sv_at(_sv_d + 4.0) - _sv_at(maxf(_sv_d - 2.0, 0.0))
	ah.y = 0.0
	_sv.global_transform = Transform3D(Basis(Vector3.UP, atan2(-ah.x, -ah.z)), p + Vector3.UP * tr._ride_height(_sv))
	_sv.speed = SV_V
	for ag in tr.agents:
		if ag.sy_off > 0.05:
			_sv_moved += 1
			_sv_off_max = maxf(_sv_off_max, ag.sy_off)
