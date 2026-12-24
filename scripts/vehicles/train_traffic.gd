class_name TrainTraffic
extends Node3D
## Ambient trains in the world (gamedata/vehicles/trains.json, converter/vehicles.py trains).
##
## What the data gives: per track its config group (traintracks.xml), running
## speed, braking distance, ping-pong and station stops; per train config its
## carriages and whether it may spawn at random (trains.xml no_random_spawn: 14
## of the 29 configs are script-only, e.g. freight_config0). The data gives no
## spawn rate. GTA keeps random trains running on the tracks near the player,
## so the rules here are engine-side, and these constants are ASSUMED (no
## reference yet):
##   one train per track at a time (MAX_PER_TRACK); a track is active while the
##   focus (the player) is within ACTIVE_RADIUS of it; a new train starts
##   SPAWN_BEHIND m behind the focus's nearest track point (so it approaches,
##   out of sight), on a random spawnable config of the track's group; a train
##   whose carriages are all farther than DESPAWN_RADIUS from the focus is
##   removed. Tracks shorter than MIN_TRACK (yard spurs) get no random trains.
##
##   var tt := TrainTraffic.new(); add_child(tt); tt.setup(trains_json, player)

const ACTIVE_RADIUS := 1200.0
const SPAWN_BEHIND := 700.0
const DESPAWN_RADIUS := 1600.0
const MAX_PER_TRACK := 1
const MIN_TRACK := 2000.0   # the main lines only: freight trains1 / 12, the metro (yard spurs are script-run)
const CHECK_INTERVAL := 1.0

var data: Dictionary = {}
var focus: Node3D
var trains := {}           ## track index -> Array[TrainSet]
var rng := RandomNumberGenerator.new()
var _t := 0.0
var _gta_tracks: Array = []   ## per track: PackedVector3Array of Godot points (for nearest queries)

func setup(trains_json: Dictionary, focus_node: Node3D, seed_value := -1) -> void:
	data = trains_json
	focus = focus_node
	if seed_value >= 0:
		rng.seed = seed_value
	for t in data.get("tracks", []):
		var pts := PackedVector3Array()
		for p in t["points"]:
			pts.append(Vector3(float(p[0]), float(p[2]), -float(p[1])))
		_gta_tracks.append(pts)

## The spawnable configs of a group (no_random_spawn false); cached (the
## model checks do not change during a session).
var _cfg_cache := {}

func random_configs(group: String) -> Array:
	if _cfg_cache.has(group):
		return _cfg_cache[group]
	var out: Array = []
	for n in data["groups"].get(group, []):
		var c: Dictionary = data["configs"].get(n, {})
		if not c.is_empty() and not bool(c.get("no_random_spawn", false)) and _models_ok(c):
			out.append(n)
	_cfg_cache[group] = out
	return out

func _models_ok(c: Dictionary) -> bool:
	for k in c["carriages"]:
		if not GtaVehicleModel.exists(str(k["model"])):
			return false
	return true

## Nearest point of track i to p: [distance, along-track s].
func _nearest_on(i: int, p: Vector3) -> Array:
	var pts: PackedVector3Array = _gta_tracks[i]
	var best := INF
	var best_s := 0.0
	var s := 0.0
	for k in range(1, pts.size()):
		var a := pts[k - 1]
		var ab := pts[k] - a
		var l := ab.length()
		var f := clampf((p - a).dot(ab) / maxf(l * l, 1e-9), 0.0, 1.0)
		var d := p.distance_to(a + ab * f)
		if d < best:
			best = d
			best_s = s + f * l
		s += l
	return [best, best_s]

func _physics_process(dt: float) -> void:
	var t0 := Time.get_ticks_usec()
	_physics_process_body(dt)
	FrameProbe.add("trains.physics", Time.get_ticks_usec() - t0)

func _physics_process_body(dt: float) -> void:
	if focus == null or data.is_empty():
		return
	_build_step()
	_t += dt
	if _t < CHECK_INTERVAL:
		return
	_t = 0.0
	update_now(true)

## One check: despawn far trains, spawn on active tracks without one. spread (the running game): a new
## train's carriages are built over the next physics ticks (_build_step); else at once (tests).
func update_now(spread := false) -> void:
	var p := focus.global_position
	for i in trains.keys():
		var keep: Array = []
		for ts in trains[i]:
			if not is_instance_valid(ts):
				continue
			var near := false
			for c in ts.carriages:
				if (c["vehicle"] as Node3D).global_position.distance_to(p) < DESPAWN_RADIUS:
					near = true
					break
			if near:
				keep.append(ts)
			else:
				_retire(ts)
		trains[i] = keep
	_pool_trim()
	var tracks: Array = data.get("tracks", [])
	for i in tracks.size():
		var t: Dictionary = tracks[i]
		if float(t["length"]) < MIN_TRACK or trains.get(i, []).size() >= MAX_PER_TRACK:
			continue
		var cfgs := random_configs(str(t["config_group"]))
		if cfgs.is_empty():
			continue
		var n := _nearest_on(i, p)
		if float(n[0]) > ACTIVE_RADIUS:
			continue
		# carriage templates prepared off the main thread first (GtaVehicleModel.
		# request_template): the train spawns at a later check once they are in
		var ready := true
		for cn in cfgs:
			for k in (data["configs"].get(cn, {}) as Dictionary).get("carriages", []):
				var cm := str(k["model"])
				GtaVehicleModel.request_template(cm)
				if not GtaVehicleModel.template_ready(cm):
					ready = false
		if not ready:
			continue
		# perf round 2: the carriages are built one per physics tick (_build_step), hidden, and the train
		# appears once all are in (all in one tick: 170-230 ms on the desktop proxy)
		if not _building.is_empty():
			continue
		var cfg_name := str(cfgs[rng.randi() % cfgs.size()])
		var models: Array = []
		for k in (data["configs"].get(cfg_name, {}) as Dictionary).get("carriages", []):
			for r in int(k.get("repeat", 1)):
				models.append(str(k["model"]))
		_building = {"track": i, "cfg": cfg_name, "models": models, "built": [], "s": float(n[1]) - SPAWN_BEHIND,
			"label": cfgs[0] if cfgs.size() == 1 else "random config"}
		if not spread:
			while not _building.is_empty():
				_build_step(true)

## The train being built: {track, cfg, models (left to build), built (GtaVehicle), s (start), label}
var _building := {}
var _holder: Node3D
## the waiting carriages' spacing while a train is built (see _build_step)
static var build_apart := OS.get_environment("QC_OLD_TRAIN_BUILD_SPOT") != "1"
const BUILD_GAP_M := 150.0

func _build_step(now := false) -> void:
	if _building.is_empty():
		return
	var models: Array = _building["models"]
	if not models.is_empty():
		_ensure_holder()
		# the carriage's scene copy and materials from a worker; one heavy build per frame (FrameProbe)
		var cm := str(models[0])
		if _stage != null:
			_stage_run(now)
			return
		if not OLD_POOL:
			var pv := _pool_take(cm)
			if pv != null:
				models.pop_front()
				_carriage_ready(pv)
				stats["reused"] += 1
				return
		var parts: Dictionary = _building.get("parts", {"failed": true} if now else {})
		if parts.is_empty():
			GtaVehicleModel.request_parts(cm)
			parts = GtaVehicleModel.take_parts(cm)
			if parts.is_empty():
				return
		var tpl: Dictionary = GtaVehicleModel._templates.get(cm, {})
		if not now and not FrameProbe.claim_heavy() or (not now and not tpl.is_empty() and not VehicleDials.ensure_shared(cm, tpl["manifest"])):
			_building["parts"] = parts
			return
		_building.erase("parts")
		var v := GtaVehicle.new()
		if not OLD_BUILD and not now:
			# Simulation LOD (11-15): built in the vehicle's own steps over frames (as the traffic pool and the air /
			# sea craft), hidden and out of play until its last step
			v.name = "Carriage_%s_%d" % [cm, stats["built"] + stats["reused"]]
			v.visible = false
			v.process_mode = Node.PROCESS_MODE_DISABLED
			v.position = _build_spot()
			_holder.add_child(v)
			v.spawn_begin(cm, {} if parts.has("failed") else parts)
			_stage = v
			_stage_run(false, true)
			return
		models.pop_front()
		_holder.add_child(v)
		var t_sp := Time.get_ticks_usec()
		var sp_ok := v.spawn(cm, {} if parts.has("failed") else parts)
		stats["stage_worst_us"] = maxi(int(stats["stage_worst_us"]), Time.get_ticks_usec() - t_sp)   # (one go: the whole build)
		if not sp_ok:
			v.queue_free()
			_abort_build()
			return
		stats["built"] += 1
		_carriage_ready(v)
		return
	var i: int = _building["track"]
	var ts := TrainSet.new()
	ts.name = "Train_%d" % i
	ts.prebuilt = (_building["built"] as Array).duplicate()
	add_child(ts)
	var ok := ts.setup(data, i, str(_building["cfg"]), float(_building["s"]))
	var label := str(_building["label"])
	_building = {}
	if not ok:
		ts.queue_free()
		return
	ts.speed = ts.target_speed   # already running when it appears
	if not trains.has(i):
		trains[i] = []
	trains[i].append(ts)
	print("[trains] track %d: %s, %d carriages, %.0f m behind the player, %.0f m/s" % [i, label,
		ts.carriages.size(), SPAWN_BEHIND, ts.target_speed])

## GPU and jet round (11-12): each waiting carriage in a spot of its own. They all waited at one point, and a
## GtaVehicle reports contacts (contact_monitor, 8 contacts), so the physics server ran the full collision test
## of every pair of the carriages built so far, hull against hull at zero distance, in every tick until the
## train was placed: the headset's jet flight (11-12, jet_low_out) has 20 of its 27 frames of 50 ms and over in
## these builds (twelve ticks in a row with `physics step` 27-71 ms, bodies and pairs one more a tick), three
## or four trains a low pass. BUILD_GAP_M apart nothing overlaps; the train is placed on its track as before
## (TrainSet._place). QC_OLD_TRAIN_BUILD_SPOT=1: all at one point.
func _build_spot() -> Vector3:
	return Vector3(BUILD_GAP_M * float((_building["built"] as Array).size()), -1000, 0) if build_apart else Vector3(0, -1000, 0)

func _ensure_holder() -> void:
	if _holder == null:
		_holder = Node3D.new()
		_holder.name = "TrainBuild"
		_holder.visible = false
		add_child(_holder)

## A carriage built (or taken from the pool) waits, kinematic, in its build spot until the train is placed.
func _carriage_ready(v: GtaVehicle) -> void:
	v.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	v.freeze = true
	v.wait_for_ground = false
	TrainSet.quiet_contacts(v)
	if not v.is_in_group(GtaVehicle.GROUP):
		v.add_to_group(GtaVehicle.GROUP)
	v.global_position = _build_spot()
	v.process_mode = Node.PROCESS_MODE_INHERIT
	(_building["built"] as Array).append(v)

func _abort_build() -> void:
	for b in _building.get("built", []):
		if is_instance_valid(b):
			(b as Node).queue_free()
	_building = {}

# -- Simulation LOD (11-15): the carriages' build in steps, the carriage pool ---------------------------------------
## The headset's trains spikes (sZ, build 93f0578b: d_jet 16, n_jet 11, the night drives 3-7 frames of 50-145 ms
## with `trains.physics` = `veh.step` 20-54 ms): each carriage was GtaVehicle.spawn() in one physics tick (the model's
## copy into the tree, its materials, wheels, body). Now spawn_begin / spawn_step, STAGE_BUDGET_US of steps a frame
## under the one heavy build a frame (FrameProbe.claim_heavy), as the traffic pool's cars and the air / sea craft;
## the same carriage (spawn() is these steps in a loop). QC_OLD_TRAIN_BUILD=1: one carriage a tick in one go.
static var OLD_BUILD := OS.get_environment("QC_OLD_TRAIN_BUILD") == "1"
const STAGE_BUDGET_US := 1000
var _stage: GtaVehicle = null
## (measurement) carriages built / taken from the pool / put in it / freed; the staged builds' frames and worst frame
var stats := {"built": 0, "reused": 0, "pooled": 0, "freed": 0, "stage_frames": 0, "stage_worst_us": 0}

func _stage_run(now: bool, claimed := false) -> void:
	if not is_instance_valid(_stage):
		_stage = null
		return
	if not now and not claimed and not FrameProbe.claim_heavy():
		return
	var t0 := Time.get_ticks_usec()
	var r := GtaVehicle.STEP_MORE
	while r == GtaVehicle.STEP_MORE:
		r = _stage.spawn_step()
		if not now and Time.get_ticks_usec() - t0 >= STAGE_BUDGET_US:
			break
	var us := Time.get_ticks_usec() - t0
	stats["stage_frames"] += 1
	stats["stage_worst_us"] = maxi(int(stats["stage_worst_us"]), us)
	if r == GtaVehicle.STEP_MORE:
		return
	var v := _stage
	_stage = null
	(_building["models"] as Array).pop_front()
	if r == GtaVehicle.STEP_FAILED:
		v.queue_free()
		_abort_build()
		return
	stats["built"] += 1
	v.visible = true   # (the holder stays hidden; TrainSet.setup shows the train)
	_carriage_ready(v)

## The trains of a jet's flight come and go: a train starts SPAWN_BEHIND m behind the focus and is gone once the
## focus is DESPAWN_RADIUS from all of it, so at 100-150 m/s each lives 7-10 s (sZ d_jet: 18 trains in 260 s, 7-10
## carriages each) and every one was built from nothing and freed. A train's undamaged carriages now wait in a pool,
## hidden and out of the physics space and the vehicle group, and the next train's carriages of the same model are
## taken from it (placed by TrainSet.setup as a fresh one: transform, bogies, wheels, LOD each frame). A carriage
## with a dent, a broken part or lost health is freed as before. POOL_MAX carriages at most; one unused for
## POOL_IDLE_S is freed. QC_OLD_TRAIN_POOL=1: every carriage freed with its train.
static var OLD_POOL := OS.get_environment("QC_OLD_TRAIN_POOL") == "1"
const POOL_MAX := 14
const POOL_IDLE_S := 120.0
var _pool: Array = []   ## [GtaVehicle, model, the time it went in (ms)]

func _retire(ts: TrainSet) -> void:
	if not OLD_POOL:
		for c in ts.carriages:
			var v: GtaVehicle = c["vehicle"]
			if is_instance_valid(v) and _poolable(v) and _pool.size() < POOL_MAX:
				_ensure_holder()
				v.process_mode = Node.PROCESS_MODE_DISABLED   # (disable_mode REMOVE: out of the physics space)
				v.disable_mode = CollisionObject3D.DISABLE_MODE_REMOVE
				v.visible = false
				v.remove_from_group(GtaVehicle.GROUP)
				v.reparent(_holder, false)
				v.position = Vector3(0, -1000, -BUILD_GAP_M * float(_pool.size() + 1))
				_pool.append([v, v.model_name, Time.get_ticks_msec()])
				stats["pooled"] += 1
			else:
				stats["freed"] += 1
		ts.carriages.clear()
	ts.queue_free()

static func _poolable(v: GtaVehicle) -> bool:
	if v.model == null or v.hd == null or v.is_queued_for_deletion():
		return false
	if v.model.dent_count() > 0 or not v.model._broken.is_empty():
		return false
	return v.body_health >= float(v.model.manifest.get("vehicle", {}).get("defaultBodyHealth", 1000.0)) and v.engine_health >= 1000.0

func _pool_take(m: String) -> GtaVehicle:
	for i in _pool.size():
		var e: Array = _pool[i]
		if str(e[1]) == m and is_instance_valid(e[0]):
			_pool.remove_at(i)
			var v: GtaVehicle = e[0]
			v.visible = true
			return v
	return null

func _pool_trim() -> void:
	var now := Time.get_ticks_msec()
	for i in range(_pool.size() - 1, -1, -1):
		var e: Array = _pool[i]
		if not is_instance_valid(e[0]):
			_pool.remove_at(i)
		elif now - int(e[2]) > int(POOL_IDLE_S * 1000.0):
			(e[0] as Node).queue_free()
			_pool.remove_at(i)
			stats["freed"] += 1
			return   # (one a check)

func pool_size() -> int:
	return _pool.size()

func train_count() -> int:
	var n := 0
	for i in trains:
		n += trains[i].size()
	return n
