class_name PedPopulation
extends Node3D
## Ambient peds around the camera, from the area's popcycle schedule:
##   wanderers   up to the slot's #Peds (x density) on the walk network
##               (navmesh footpaths), models drawn from the slot's ped groups
##               by their percentages (renormalised over the exported models);
##   scenario peds  at scenario points in range whose hours are on, up to the
##               slot's #Scenario, playing the type's base clip.
## Spawning is out of view when possible (GTA spawns behind the camera), between
## SPAWN_MIN and SPAWN_MAX; peds beyond DESPAWN are removed. Instances are
## pooled per outfit (the glTF is parsed once; a ped is a duplicate).
##
## LOD: the game's drawable LODs at visualsettings.dat's ped.lod.distance.high /
## medium (25 / 50 m; pedincar.lod.distance.high.x64 15 m for drivers): high =
## full mesh, animation every frame, shadows; med = the med mesh, animation at
## 15 Hz, no shadow; low = the low mesh, animation at 7.5 Hz (the throttling
## and the shadow rule are ours, for the Quest).
## CPU time of the AI and of the animation (AnimationPlayer.advance + skeleton
## modifiers) is accumulated in ai_us / anim_us.

const SPAWN_MIN := 18.0
const SPAWN_MAX := 55.0
## in view, wanderers appear and stay to SPAWN_MAX_SEEN m (the reference street
## frames show peds 60-80 m down the pavements)
const SPAWN_MAX_SEEN := 75.0
## nearest a ped (wanderer or scenario, not animals) may appear in view (FITTED:
## the references never show a fresh ped nearer than ~30 m at the landmark
## poses; walkers come nearer by walking)
const SPAWN_MIN_SEEN := 30.0
## scenario points in view from 15 m (the 23:00 Legion street reference has its
## four-ped hang-out cluster at ~17 m; the landmark pose's 10 m points stay empty)
const SCENARIO_MIN_SEEN := 15.0
const DESPAWN := 85.0
## a wanderer out of view is removed past this (FITTED: the reference street
## frames show the zone's peds in front of the camera, ~10 in view)
const DESPAWN_UNSEEN := 55.0
var LOD0 := 25.0
var LOD1 := 50.0
var LOD_CAR := 15.0
## 10-26: 12 / 8 Hz (was 6 / 3: far walkers read as gliding)
const ANIM_HZ := [0.0, 12.0, 8.0]
## LOD0 animation: every frame within NEAR_FULL m when in view, ANIM_HZ_NEAR
## beyond, ANIM_HZ_UNSEEN outside the view cone (cos VIEW_COS from the camera's
## forward: ~78 deg, wider than the Quest 3's per-eye half field)
const NEAR_FULL := 10.0
const ANIM_HZ_NEAR := 30.0
const ANIM_HZ_UNSEEN := 8.0
const ANIM_HZ_UNSEEN_FAR := 2.0
static var OLD_UNSEEN_RATE := OS.get_environment("QC_OLD_PED_UNSEEN_RATE") == "1"
const VIEW_COS := 0.2
const BUMP_DIST := 0.6
const SCENARIO_RANGE := 60.0
## the share of the slot's #Scenario peds alive at once (FITTED to the eight
## reference frames: 3-5 scenario peds in view at Grove / Legion, never ten;
## like CAR_SHARE for #Cars)
const SCENARIO_SHARE := 0.12
## Quest cap on wanderers / scenario peds alive at once (draw-call budget): the
## schedule's own numbers are used up to these (see FORMATS.md, peds and traffic).
## perf round 8 (measurement only): QC_PED_CAPS=<wanderers>,<scenario peds> overrides the caps (crowd cost
## tests with more peds than the caps allow, e.g. 30,15 with --pop-density=2)
var max_wander := int(OS.get_environment("QC_PED_CAPS").get_slice(",", 0)) if OS.has_environment("QC_PED_CAPS") else 14
var max_scenario := int(OS.get_environment("QC_PED_CAPS").get_slice(",", 1)) if OS.has_environment("QC_PED_CAPS") else 10
var density := 1.0

var data: PopData
var lights: TrafficLights
var hour := 14.0
var camera: Camera3D
var player_node: Node3D
var player_on_foot := true
var traffic: Node   ## TrafficPopulation (cars stop for peds on crossings)
var rng := RandomNumberGenerator.new()
var peds: Array[AmbientPed] = []
var _pool := {}          ## outfit dir -> [AmbientPed]
## Stability round 17: pooled peds of outfits not used for a while are freed (piecewise) and their template and
## textures dropped (AmbientPed.evict_template). The 10-22 headset drive around the island: the pool grew 28 -> 115
## peds (one set per zone's outfits, none ever freed), templates 34 -> 62, textures 499 -> 793.
## POOL_MAX pooled peds kept outside memory pressure (the loading screen's PREBUILD_MAX); idle times below.
const POOL_MAX := 40
const OUTFIT_IDLE_S := 90.0
const OUTFIT_IDLE_PRESSURE_S := 20.0
## No peds after ten minutes (12-24, the headset's long day: pedestrians 26 -> 21 -> 0 at the same spot, then none
## anywhere for the rest of the session; built outfits 53 -> 4). trim_pool drops an outfit idle for 20 s under memory
## pressure (the state of every long session: over the 5.0 GB line from the fourth minute on), and _preload_more built a
## dropped outfit again only ONCE a session (_asked): the second drop was for good, until no outfit of any zone was
## left, for walkers, scenario peds and drivers alike, and the spawn pass drew in vain four times a second. Now:
##   * an outfit is asked for whenever a spawn wants it and it is not built (_preload_more);
##   * the trim does not take what the spawns draw from: the current slot's outfits stay at pressure 1 (at most 32
##     outfits in any zone's slot of the export, 8 in the median one; ~2 MB each on the headset), at pressure 2 the
##     SLOT_KEEP_HARD last used of them, and no more than those are asked for again (_choose_outfit). Elsewhere's
##     outfits go as before; out of pressure they go first. Under pressure an outfit built and never made into a ped
##     goes too (it was held for good; now that outfits come back, they would add up).
## QC_OLD_PED_ASK_ONCE=1: asked for once a session, the trim takes any idle outfit, as before.
static var OLD_ASK_ONCE := OS.get_environment("QC_OLD_PED_ASK_ONCE") == "1"
const SLOT_KEEP_HARD := 12   ## CHOSEN: about one outfit a wanderer (max_wander 14)
const HARD_TOTAL := 24       ## CHOSEN: all lists together (scenario sets and gangs draw from their own)
var _dir_used := {}      ## outfit dir -> msec last acquired or seen walking
var _free_peds: Array = []   ## pooled peds being freed, a few nodes per tick
var _evict_dirs: Array = []  ## outfits whose template goes once their peds are freed
var _trim_t := 5.0
var peds_trimmed := 0
var _scenario_used := {} ## scenario index -> ped
## Ped respawn under gunfire (11-10; the user's 11-10 20:40 session: "peds continuously respawning on top of each other
## in the same location when shooting ... the same ped model just keeps spawning and they run away; several dozen pop
## in, 3-5 at a time"; that session's log: 70 peds, pool 82). A scenario ped that fled (PedReactions._start), fought
## (PedCombat), was shoved, hit or run over had its point freed at once and no longer counted as a scenario ped
## (its state had changed), so the quarter-second spawn pass saw a free point and a free scenario slot and put the
## next ped of the point's model set there, with its cluster (GROUP_MAX more: the "3-5 at a time"), in view beyond
## SCENARIO_MIN_SEEN; that one heard the next shot and fled too. Now:
##   * a ped that left its point any other way than in its own time (_leave_scenario) is "displaced": it keeps its
##     scenario slot (counted against max_scenario, not as a wanderer) until it is released or dies;
##   * its point is in the spawn history: not refilled while that ped lives, nor for POINT_HISTORY_S after, and then
##     only once the point is out of view (INFERRED: the game's scenario spawn history, SpawnHistoryRange in
##     scenarios.meta, whose lifetime is code);
##   * no ambient ped (scenario, dog, wanderer) spawns within a gunshot's reach (GUNFIRE_R of the muzzle, GUNFIRE_HIT_R
##     of the impact, an explosion's GUNFIRE_R) for GUNFIRE_S after the last one (INFERRED: the game's population holds
##     back around shocking events). GUNFIRE_R is PedReactions' hearing range (60 m, where a new ped would flee at
##     once) and the rest of the spawn ring of someone shooting where he stands (SPAWN_MAX_SEEN 75 m, DESPAWN 85 m):
##     with 60 m the wanderers' slots, freed as the fled ones left, refilled in view at 60-75 m, 80 spawns a minute;
##   * no ped is put on a point another ped stands on (ON_TOP_M).
## Nothing here acts, or draws a random number, while nobody has shot and no ped is displaced.
## QC_OLD_PED_GUNFIRE_RESPAWN=1: as before.
static var OLD_GUNFIRE_RESPAWN := OS.get_environment("QC_OLD_PED_GUNFIRE_RESPAWN") == "1"
const GUNFIRE_R := 90.0          ## INFERRED (PedReactions.SHOT_HEAR_M 60 m + the spawn ring beyond it)
const GUNFIRE_HIT_R := 15.0      ## INFERRED (PedReactions.IMPACT_M is 5 m: with room for the next impacts)
const GUNFIRE_S := 30.0          ## INFERRED
const GUNFIRE_MERGE_M := 10.0
const GUNFIRE_MAX := 24
const POINT_HISTORY_S := 120.0   ## INFERRED
const POINT_HISTORY_M := 1.0
const POINT_HISTORY_MAX := 64
const ON_TOP_M := 0.6
var _clock := 0.0                ## seconds of update() time (the history's and the gunfire's clock)
var _gunfire: Array = []         ## [pos, radius, _clock of the last shot there]
var _displaced := {}             ## instance id -> its point's position (peds off their point by an event, still alive)
var _point_history: Array = []   ## [pos, _clock when its displaced ped was released or died]
## (measurement) spawn candidates refused by the rules above, by rule
var held := {"gunfire": 0, "history": 0, "on_top": 0}
## (measurement, tests) with log_spawns: [_clock, "scenario" | "wander", model, pos, scenario type or "", the ped's instance id] per spawn
var log_spawns := false
var spawn_log: Array = []

## A gunshot or an explosion (PedReactions.shot / explosion): no ambient spawn within `radius` for GUNFIRE_S.
func note_gunfire(pos: Vector3, radius: float = GUNFIRE_R) -> void:
	if OLD_GUNFIRE_RESPAWN:
		return
	for g in _gunfire:
		if (g[0] as Vector3).distance_to(pos) < GUNFIRE_MERGE_M and float(g[1]) >= radius:
			g[2] = _clock
			return
	if _gunfire.size() >= GUNFIRE_MAX:
		_gunfire.pop_front()
	_gunfire.append([pos, radius, _clock])

## True where gunfire holds the ambient spawns back.
func _gunfire_near(pos: Vector3) -> bool:
	for g in _gunfire:
		if _clock - float(g[2]) < GUNFIRE_S and (g[0] as Vector3).distance_to(pos) < float(g[1]):
			return true
	return false

## The spawn pass's bookkeeping: the displaced peds (returns [people, animals] of them), the points of those gone
## into the history, the history's and the gunfire's old entries dropped.
func _track_displaced() -> Array:
	var cur := {}
	var n_people := 0
	var n_animals := 0
	for p in peds:
		if not is_instance_valid(p) or p.sc_home == Vector3.INF or p.scenario_index >= 0 or p.state == AmbientPed.DRIVER:
			continue
		cur[p.get_instance_id()] = p.sc_home
		if p.model.begins_with("a_c_"):
			n_animals += 1
		elif not p.get_meta("qc_dead", false):
			n_people += 1   # (a body holds its point, not a slot)
	for id in _displaced:
		if not cur.has(id):
			if _point_history.size() >= POINT_HISTORY_MAX:
				_point_history.pop_front()
			_point_history.append([_displaced[id], _clock])
	_displaced = cur
	for i in range(_point_history.size() - 1, -1, -1):
		if _clock - float(_point_history[i][1]) >= POINT_HISTORY_S and not _in_view_margin(_point_history[i][0]):
			_point_history.remove_at(i)
	for i in range(_gunfire.size() - 1, -1, -1):
		if _clock - float(_gunfire[i][2]) >= GUNFIRE_S:
			_gunfire.remove_at(i)
	return [n_people, n_animals]

## The rule by which the scenario point at `pos` may not take a ped now ("gunfire", its spawn "history"), or "".
func _point_blocked(pos: Vector3) -> String:
	if _gunfire_near(pos):
		return "gunfire"
	for id in _displaced:
		if (_displaced[id] as Vector3).distance_to(pos) < POINT_HISTORY_M:
			return "history"
	for h in _point_history:
		if (h[0] as Vector3).distance_to(pos) < POINT_HISTORY_M:
			return "history"
	return ""

## True when a ped (not a driver) stands on the point.
func _ped_on(pos: Vector3) -> bool:
	for p in peds:
		if is_instance_valid(p) and p.state != AmbientPed.DRIVER and p.global_position.distance_to(pos) < ON_TOP_M:
			return true
	return false
var _respawn_t := 0.0
var _pos: PackedVector3Array = PackedVector3Array()
var _cur := -1
## think every n frames per LOD (0 high, 1 med, 2 low)
const THINK_EVERY := [1, 2, 4]
## 10-26: 3 (was 1: about 24 far peds at 6 / 3 Hz need ~2 per frame at 72 fps, so 1 starved them)
const FAR_UPDATES_PER_FRAME := 3
var _far_due: Array[AmbientPed] = []
var _load0 := 0
var _player_prev := Vector3.INF
var _player_vel := Vector3.ZERO

# measurements
var ai_us := 0
## instancing a new ped (glTF parse of a new outfit, duplicate of a cached one):
## counted apart from the AI (a one-off per instance; pooled after)
var load_us := 0
var advances := 0   ## animation updates (each re-skins the ped's visible meshes)
var anim_us := 0
var frames := 0
var spawned_total := 0
var bumps := 0

## Animals round 10-27: the ambient animals (AmbientAnimals, from gamedata/population/animals.json); null without
## the export. QC_ANIMALS=0: none (measurement).
var animals: AmbientAnimals
## the weather's rain (Population sets it): the animal types that do not spawn in the rain
var raining := false

func setup(p_data: PopData, p_lights: TrafficLights, seed_v: int = 1) -> void:
	data = p_data
	lights = p_lights
	rng.seed = seed_v
	if animals == null and AnimalData.exists() and OS.get_environment("QC_ANIMALS") != "0":
		animals = AmbientAnimals.new()
		animals.name = "Animals"
		animals.pop = self
		add_child(animals)
		AnimalData.warm()
	var pl: Dictionary = data.pop.get("ped_lod", {})
	LOD0 = float(pl.get("ped.lod.distance.high", LOD0))
	LOD1 = float(pl.get("ped.lod.distance.medium", LOD1))
	LOD_CAR = float(pl.get("pedincar.lod.distance.high.x64", LOD_CAR))
	_start_preload()

# -- preloading ----------------------------------------------------------------
# Every outfit the area's schedule can spawn and every exported clip dictionary
# is built on a worker thread (glTF parse, textures, animations: 70-600 ms per
# outfit on the desktop, the hitches of round 1) and handed to the main thread
# one per frame (materials, texture upload). Peds spawn from ready outfits only.

## false with `--no-peds`: the population keeps the manager for the drivers only
var ambient := true
var _pre_specs: Array = []          ## [dir, model] to build
var _pre_dicts: Array = []
var _pre_out: Array = []            ## worker -> main: ["t", dir, template] / ["l", dict, built]
var _pre_mutex := Mutex.new()
var _pre_task := -1
var _pre_dict_i := 0
var _pre_stop := false
var preload_us := 0                 ## main-thread time committing preloads
var _preload_us0 := 0                ## (preload_us when the last preload ended)
var preload_done := false

## Perf round 10 (memory): the preload builds the schedule's outfits only (was every exported ped after them:
## 98 outfits, 1,250 textures, +0.22 GB of video memory on the desktop proxy); a model a spawn picks that is not
## built yet (scenario sets: gangs, animals, bums) is preloaded then on the worker (_want_more) and spawns once in.
## QC_PED_PRELOAD_ALL=1: every exported ped up front, as before.
static var PRELOAD_ALL := OS.get_environment("QC_PED_PRELOAD_ALL") == "1"
var _want_more := {}   ## outfit dir -> model: wanted by a spawn, not built
static var _variants_warm := false
var _asked := {}       ## outfit dirs handed to a preload by _preload_more so far (OLD_ASK_ONCE: never a second time)
var _built := {}       ## outfit dirs whose template a preload here has built and the trim has not dropped
var outfits_asked := 0 ## (measurement, tests) outfits asked for by _preload_more, the repeats included

func _preload_more() -> void:
	if _want_more.is_empty() or not preload_done or _pre_task >= 0:
		return
	_pre_specs.clear()
	for dir in _want_more:
		# (once a session each: OLD_ASK_ONCE. A build that failed is kept as an empty template, so it is not asked again)
		if not (OLD_ASK_ONCE and _asked.has(dir)) and not AmbientPed.has_template(dir):
			_asked[dir] = true
			outfits_asked += 1
			_pre_specs.append([dir, _want_more[dir]])
	_want_more.clear()
	if _pre_specs.is_empty():
		return
	_pre_dicts.clear()
	_pre_dict_i = 0
	preload_done = false
	_pre_task = LoaderWatch.add_task(_preload_worker, false, "ped preload (more)")

func _start_preload() -> void:
	var seen := {}
	var slots: Array = data.pop.get("schedules", {}).get(data.schedule_name, [])
	# the current slot's outfits first
	var order := [data.slot(hour)] + slots
	for sl in order:
		for c in data.ped_choices(sl):
			for o in data.pop["peds"].get(c[0], {}).get("outfits", []):
				var dir: String = o["dir"]
				if not seen.has(dir) and not AmbientPed.has_template(dir):
					seen[dir] = true
					_pre_specs.append([dir, c[0]])
	# then every other exported ped (scenario model sets: gangs, dogs, bums);
	# not with the ambient peds off (`--no-peds`: only drivers, from the slot's
	# groups), so a lamp or traffic capture does not fill VRAM with them
	for m in (data.pop.get("peds", {}) if ambient and PRELOAD_ALL else {}):
		for o in data.pop["peds"][m].get("outfits", []):
			var dir2: String = o["dir"]
			if not seen.has(dir2) and not AmbientPed.has_template(dir2):
				seen[dir2] = true
				_pre_specs.append([dir2, m])
	for dname in data.pop.get("clips", {}):
		if not AmbientPed._libs.has(dname):
			_pre_dicts.append(dname)
	if _pre_specs.is_empty() and _pre_dicts.is_empty():
		preload_done = true
		return
	PedMaterials.prepare_globals()
	_pre_task = LoaderWatch.add_task(_preload_worker, false, "ped preload")

## The worker only parses the outfits' glTF files (FileAccess, no
## ResourceLoader). Textures and clip dictionaries are loaded on the main
## thread in _commit_preloads: a ResourceLoader.load() on this worker can
## deadlock against the main thread (the main thread loading the same path
## waits for the worker's load, which waits for the main thread to create
## its RenderingServer texture): the 85c8ca3 headset hang at load.
func _preload_worker() -> void:
	if not _variants_warm:
		_variants_warm = true   # (once: each call keeps another set of warm materials)
		PedMaterials.warm_variants()   # the shader variants compiled here, not at the first commit (main thread)
	for s in _pre_specs:
		if _pre_stop:
			return
		PedMaterials.worker_crumb = "build_template " + str(s[0]).get_file()
		var t := AmbientPed.build_template(s[0], s[1])
		PedMaterials.worker_crumb = "built " + str(s[0]).get_file()
		_pre_mutex.lock()
		_pre_out.append(["t", s[0], t])
		_pre_mutex.unlock()

## A clip dictionary's animations as polled threaded requests: true once all
## are loaded (build_library's load() then returns the cached resources). On
## the headset every pack read is a JNI call, so main-thread clip loads held
## the frame at ~1 fps with population on (simpleperf, 10-11).
var _clip_wait := {}   ## dict name -> [paths still loading]
var _clip_keep: Array = []   ## loaded clips, held until committed (not freed and reloaded)

func _clips_in(dname: String) -> bool:
	if not _clip_wait.has(dname):
		var paths: Array = []
		var clips: Dictionary = PopData.population_doc().get("clips", {}).get(dname, {})
		for cn in clips:
			var p: String = AmbientPed.clip_path(str(clips[cn]["file"]))
			if ResourceLoader.exists(p) and not paths.has(p):
				LoaderWatch.request(p)
				paths.append(p)
		_clip_wait[dname] = paths
	var left: Array = []
	for p in _clip_wait[dname]:
		var st := LoaderWatch.poll(p)
		if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			left.append(p)
		elif st == ResourceLoader.THREAD_LOAD_LOADED:
			_clip_keep.append(LoaderWatch.got(p))
	_clip_wait[dname] = left
	if left.is_empty():
		_clip_wait.erase(dname)
		return true
	return false

## A template's textures as polled threaded requests (no main-thread decode
## stall): true once all are loaded.
var _tex_wait := {}   ## template dir -> [paths still loading]

func _textures_in(t: Dictionary) -> bool:
	if t.is_empty():
		return true
	var key: String = t.get("base", "")
	if not _tex_wait.has(key):
		var paths: Array = []
		var tex_dir: String = key.path_join("tex")
		for k2 in (t["man"] as Dictionary).get("materials", {}):
			var desc: Dictionary = t["man"]["materials"][k2]
			for k in ["diffuse", "normal", "spec"]:
				if desc.has(k):
					var p := tex_dir.path_join(desc[k])
					if ResourceLoader.exists(p) and not paths.has(p):
						LoaderWatch.request(p)
						paths.append(p)
		_tex_wait[key] = paths
	var left: Array = []
	for p in _tex_wait[key]:
		var st := LoaderWatch.poll(p)
		if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			left.append(p)
		elif st == ResourceLoader.THREAD_LOAD_LOADED:
			# into the material texture cache (a discarded result is freed and
			# would be decoded again on the main thread)
			PedMaterials._textures[p] = LoaderWatch.got(p) as Texture2D
	_tex_wait[key] = left
	if left.is_empty():
		_tex_wait.erase(key)
		return true
	return false

## Main thread, every frame: all finished libraries, at most one template.
func _commit_preloads() -> void:
	if preload_done or _pre_task < 0:
		return
	var t0 := Time.get_ticks_usec()
	# clip dictionaries on the main thread, a few ms per frame (small; a
	# ped's first instance needs its movement set)
	while _pre_dict_i < _pre_dicts.size() and Time.get_ticks_usec() - t0 < 4000:
		var dname: String = _pre_dicts[_pre_dict_i]
		if not _clips_in(dname):
			break
		_pre_dict_i += 1
		var tl := Time.get_ticks_usec()
		AmbientPed.commit_library(dname, AmbientPed.build_library(dname))
		FrameProbe.add("commit.lib", Time.get_ticks_usec() - tl)
	_pre_mutex.lock()
	var items := []
	var took_t := false
	var rest := []
	for it in _pre_out:
		if it[0] == "t":
			if took_t:
				rest.append(it)
				continue
			took_t = true
		items.append(it)
	_pre_out = rest
	_pre_mutex.unlock()
	var defer: Array = []
	for it in items:
		if it[0] == "l":
			AmbientPed.commit_library(it[1], it[2])
		elif not _textures_in(it[2]):
			defer.append(it)   # its textures are still loading: next frame
		else:
			var tw := Time.get_ticks_usec()
			AmbientPed.warm_textures(it[2])   # loads hit the cache now (see _textures_in)
			var tt := Time.get_ticks_usec()
			AmbientPed.commit_template(it[1], it[2])
			_built[it[1]] = true
			FrameProbe.add("commit.warm", tt - tw)
			FrameProbe.add("commit.template", Time.get_ticks_usec() - tt)
	if not defer.is_empty():
		_pre_mutex.lock()
		_pre_out = defer + _pre_out
		_pre_mutex.unlock()
	if WorkerThreadPool.is_task_completed(_pre_task) and rest.is_empty() and defer.is_empty() and _pre_dict_i >= _pre_dicts.size():
		_pre_mutex.lock()
		var left := _pre_out.is_empty()
		_pre_mutex.unlock()
		if left:
			FrameProbe.wait_task(_pre_task, "ped_population")
			_pre_task = -1
			preload_done = true
			_clip_keep.clear()
			# frontload round: this preload's own main-thread time (its commits, over its frames) and the session's;
			# until now the line printed the session's running total, which read as 536-602 ms a preload on the 10-22
			# headset (2 outfits were 3-7 ms)
			print("[peds] preloaded %d outfits and %d clip dictionaries on a worker (%.1f ms on the main thread over its frames, %.0f ms this session)" % [
				_pre_specs.size(), _pre_dicts.size(), (preload_us - _preload_us0 + Time.get_ticks_usec() - t0) / 1000.0,
				(preload_us + Time.get_ticks_usec() - t0) / 1000.0])
			_preload_us0 = preload_us + Time.get_ticks_usec() - t0
	preload_us += Time.get_ticks_usec() - t0

func _exit_tree() -> void:
	_stage_drop()
	_scj_drop()
	if _pre_task >= 0:
		_pre_stop = true
		FrameProbe.wait_task(_pre_task, "ped_population")
		_pre_task = -1
		for it in _pre_out:
			if it[0] == "t" and not (it[2] as Dictionary).is_empty():
				(it[2]["scene"] as Node).free()
		_pre_out.clear()

func _camera_pos() -> Vector3:
	var c := camera if camera else get_viewport().get_camera_3d()
	return c.global_position if c else Vector3.ZERO

## Spawn rules: in view or within VIEW_MARGIN_DEG of its edges (a ped spawned
## just outside the frame walks into it at once: the critics' walker clipped at
## the frame edge a few metres from the camera). A cone around the camera's
## forward, half-angle = the horizontal half field of view + the margin.
const VIEW_MARGIN_DEG := 20.0
func _in_view_margin(p: Vector3) -> bool:
	# (freeway main thread 11-12: inside a spawn pass the camera's place, its forward and the cone's cosine are worked
	# out at the pass's first ask and kept to its end; the camera does not move inside a pass, so every answer is the
	# one below. A pass asks for every scenario point in range and every wanderer try. QC_OLD_VIEW_MEMO=1: each ask.)
	if _vm_state == 2:
		var to2 := p + Vector3.UP - _vm_pos
		if to2.length() < 0.1:
			return true
		return to2.normalized().dot(_vm_fwd) > _vm_cos
	var c := camera if camera else get_viewport().get_camera_3d()
	if c == null:
		return false
	var to := p + Vector3.UP - c.global_position
	if to.length() < 0.1:
		return true
	var vp := c.get_viewport().get_visible_rect().size if c.get_viewport() else Vector2(16, 9)
	var aspect := vp.x / maxf(vp.y, 1.0)
	var half_h := atan(tan(deg_to_rad(c.fov) * 0.5) * aspect)
	var cosv := cos(minf(half_h + deg_to_rad(VIEW_MARGIN_DEG), PI * 0.95))
	if _vm_state == 1:
		_vm_state = 2
		_vm_pos = c.global_position
		_vm_fwd = -c.global_basis.z
		_vm_cos = cosv
	return to.normalized().dot(-c.global_basis.z) > cosv

static var OLD_VIEW_MEMO := OS.get_environment("QC_OLD_VIEW_MEMO") == "1"
var _vm_state := 0   ## 0: no pass; 1: in a pass, nothing kept yet; 2: kept
var _vm_pos := Vector3.ZERO
var _vm_fwd := Vector3.FORWARD
var _vm_cos := 0.0

func _in_view(p: Vector3) -> bool:
	var c := camera if camera else get_viewport().get_camera_3d()
	if c == null:
		return false
	return XrView.in_frustum(c, p + Vector3.UP)

## Per frame (called by Population).
## measurement switches (scripts/capture/pop_perf.gd)
var skip_ai := false
var skip_anim := false
var near_anim_only := false

static var OLD_BUDGET := OS.get_environment("QC_OLD_PEDS_BUDGET") == "1"
var think_holds := 0   ## (measurement) med / far ped frames at the halved think rate

func update(dt: float) -> void:
	if skip_ai:
		return
	_new_left = 1
	_stage_step()   # (play-session hitches 11-10 night: a new ped's build, one step a frame)
	var tcp := Time.get_ticks_usec()
	_commit_preloads()
	_restart_preload_step()
	_preload_more()
	_lib_ready("reaction@shove")   # the player's shove reaction, ready before the first bump
	FrameProbe.add("peds.commit", Time.get_ticks_usec() - tcp)
	var ttr := Time.get_ticks_usec()
	_free_step()
	_trim_t -= dt
	if _trim_t <= 0.0:
		_trim_t = 5.0
		trim_pool(MemBudget.pressure)
	FrameProbe.add("peds.trim", Time.get_ticks_usec() - ttr)
	var t0 := Time.get_ticks_usec()
	frames += 1
	_clock += dt
	var cam := _camera_pos()
	if player_node:
		var pp := player_node.global_position
		if _player_prev != Vector3.INF and dt > 0.0:
			_player_vel = _player_vel.lerp((pp - _player_prev) / dt, clampf(dt * 8.0, 0.0, 1.0))
		_player_prev = pp
	var sl := data.slot(hour)
	# stability round 12: peds freed by someone else (CombatDeath removes a corpse after its linger; the explosion
	# soak's 8th minute: every traffic car's _target_speed and this loop then failed on the freed ped every tick,
	# 21,000 script errors and 1.2 s frames) leave the list first
	prune_freed()
	# despawn
	for i in range(peds.size() - 1, -1, -1):
		var p := peds[i]
		if p.state == AmbientPed.DRIVER or (p.state == AmbientAnimals.ANIMAL and not p.gone):
			continue   # (the animals' own ranges: AmbientAnimals._despawn)
		var dd := p.global_position.distance_to(cam)
		# wanderers out of view leave sooner, so the cap's peds gather in front of the viewer
		if p.gone or dd > DESPAWN or (dd > DESPAWN_UNSEEN and p.state == AmbientPed.WANDER and (frames + i) % 8 == 0 \
				and not _in_view(p.global_position)):
			_release(p)
			peds.remove_at(i)
	# spawn up to the targets (a few per frame)
	_respawn_t -= dt
	# (main-thread round 11-10: the quarter-second spawn pass waits for a frame with room, at most 4 frames;
	# QC_OLD_PEDS_BUDGET=1: on its timer)
	if _respawn_t <= 0.0 and (OLD_BUDGET or FrameBudget.allow(&"peds.spawn", FrameBudget.LOW, 4)):
		_respawn_t = 0.25
		var tsp := Time.get_ticks_usec()
		_vm_state = 0 if OLD_VIEW_MEMO else 1
		var want_w := mini(int(round(float(sl.get("max_peds", 0)) * density)), max_wander)
		var want_s := mini(int(round(float(sl.get("max_scenario_peds", 0)) * density * SCENARIO_SHARE)), max_scenario)
		var n_w := 0
		var n_s := 0
		var n_a := 0
		for p in peds:
			if p.state == AmbientPed.SCENARIO:
				if p.model.begins_with("a_c_"):
					n_a += 1
				else:
					n_s += 1
			elif p.state != AmbientPed.DRIVER and p.state != AmbientAnimals.ANIMAL:
				n_w += 1
		# ped respawn under gunfire (11-10): the peds off their points by an event keep their scenario slots
		if not OLD_GUNFIRE_RESPAWN:
			var disp := _track_displaced()
			n_s += int(disp[0])
			n_w -= int(disp[0])
			n_a += int(disp[1])
		# sea animals live in the water (GTA spawns them there only): none on land; animals round: no animal walks the
		# pavements as a wanderer or takes a people's scenario point (the zone's Birds_* groups are AmbientAnimals')
		var tsp0 := Time.get_ticks_usec()
		# (freeway main thread 11-12: the slot's people kept while the slot and the population document are the same
		# objects; the list is only read. QC_OLD_PED_CHOICES=1: made again at every pass, as before)
		var choices := _pass_choices(sl)
		# (freeway main thread 11-12, measurement: the pass's parts)
		var tsp1 := Time.get_ticks_usec()
		FrameProbe.add("peds.spawn.choices", tsp1 - tsp0)
		if not choices.is_empty():
			if n_s < want_s:
				_spawn_scenario(cam, choices)
			var tsp2 := Time.get_ticks_usec()
			FrameProbe.add("peds.spawn.scenario", tsp2 - tsp1)
			# dogs on their own small budget (the scenario cap filled before a dog's
			# outfit was ready left the plaza retriever out for good)
			if n_a < MAX_ANIMALS and AmbientAnimals.enabled:
				_spawn_animal(cam, choices)
			var tsp3 := Time.get_ticks_usec()
			FrameProbe.add("peds.spawn.animal", tsp3 - tsp2)
			if n_w < want_w:
				_spawn_wanderer(cam, choices, n_w < want_w / 2)
			FrameProbe.add("peds.spawn.wanderer", Time.get_ticks_usec() - tsp3)
		_vm_state = 0
		FrameProbe.add("peds.spawn", Time.get_ticks_usec() - tsp)
	if not OLD_BUDGET:
		FrameBudget.done(&"peds.spawn")   # (when the pass ran)
	# animals round 10-27: the animals (their points, the schedule's bird groups, their behaviour)
	if animals != null and ambient:
		animals.raining = raining
		animals.update(dt, cam)
	# positions once per frame (Node3D.global_position recomputes the transform)
	_pos.resize(peds.size())
	for i in peds.size():
		_pos[i] = peds[i].global_position
	# behaviour: near peds every frame, med every 2nd, far every 4th (staggered)
	# (main-thread round 11-10: under frame-budget pressure the med and far peds think half as often, every 4th / 8th
	# frame, over the time kept as always; near peds every frame)
	var press := not OLD_BUDGET and FrameBudget.pressed()
	for i in peds.size():
		var p := peds[i]
		if p.state == AmbientPed.DRIVER:
			continue
		p.think_dt += dt
		var every: int = THINK_EVERY[p.lod] if p.lod >= 0 and p.lod < THINK_EVERY.size() else 1
		if press and every > 1:
			every *= 2
			think_holds += 1
		if every <= 1 or (frames + i) % every == 0:
			_cur = i
			_think(p, p.think_dt, cam)
			p.think_dt = 0.0
	var t1 := Time.get_ticks_usec()
	var far_updates := 0
	var cnode := camera if camera else get_viewport().get_camera_3d()
	var cam_fwd := -cnode.global_basis.z if cnode else Vector3.FORWARD
	# animation at the LOD's rate
	for i in peds.size():
		var p := peds[i]
		var d := _pos[i].distance_to(cam) if i < _pos.size() else p.global_position.distance_to(cam)
		var l := 0 if d < LOD0 else (1 if d < LOD1 else 2)
		if p.state == AmbientPed.DRIVER:
			l = 0 if d < LOD_CAR else (1 if d < LOD1 else 2)
		p.set_lod(l)
		# (not while a car's hit has it diving or ragdolling: PedImpacts' states 102 / 103)
		p.set_collider(player_node != null and player_on_foot and p.state != AmbientPed.DRIVER and p.state < 102 \
			and p.global_position.distance_to(player_node.global_position) < 8.0)
		if skip_anim or (near_anim_only and l > 0) or p.state == 103:   # (103: PedRagdoll advances its own clip)
			continue
		# LOD0: every frame within NEAR_FULL m and in view, else ANIM_HZ_NEAR;
		# behind the viewer (outside a cone wider than the headset's view) at
		# ANIM_HZ_UNSEEN: nobody sees it, but each update re-skins the ped
		var seen := d < 3.0 or (_pos[i] - cam).normalized().dot(cam_fwd) > VIEW_COS if i < _pos.size() else true
		if l == 0 and seen and d < NEAR_FULL:
			p.advance(p.anim_accum + dt)
			p.anim_accum = 0.0
			advances += 1
		elif l == 0:
			p.anim_accum += dt
			if p.anim_accum >= 1.0 / (ANIM_HZ_NEAR if seen else ANIM_HZ_UNSEEN):
				p.advance(p.anim_accum)
				p.anim_accum = 0.0
				advances += 1
		else:
			# med / low LODs at ANIM_HZ, and at most FAR_UPDATES_PER_FRAME of them in
			# one frame: every animation update re-skins the ped's meshes (engine
			# side, ~0.08 ms per ped on the desktop), the cost that matters
			# (main-thread round 4: a med / low LOD ped outside the view cone is not drawn and casts no shadow (only
			# the high LOD does): ANIM_HZ_UNSEEN_FAR until it is back in the cone, which is 20 deg wider than the
			# headset's view, and then it is due at once with the time it kept. QC_OLD_PED_UNSEEN_RATE=1: ANIM_HZ)
			p.anim_accum += dt
			if p.anim_accum >= 1.0 / (ANIM_HZ[l] if seen or OLD_UNSEEN_RATE else ANIM_HZ_UNSEEN_FAR):
				_far_due.append(p)
	# 10-26: the longest-waiting far peds first. The loop used to take the first FAR_UPDATES_PER_FRAME due in list
	# order, so with many far peds the later ones never advanced and slid along frozen (user's 10-26 video).
	if _far_due.size() > FAR_UPDATES_PER_FRAME:
		_far_due.sort_custom(func(a: AmbientPed, b: AmbientPed) -> bool: return a.anim_accum > b.anim_accum)
	for p in _far_due:
		if far_updates >= FAR_UPDATES_PER_FRAME:
			break
		p.advance(p.anim_accum)
		p.anim_accum = 0.0
		advances += 1
		far_updates += 1
	_far_due.clear()
	var t2 := Time.get_ticks_usec()
	ai_us += t1 - t0 - (load_us - _load0)
	_load0 = load_us
	anim_us += t2 - t1
	_scj_kick(cam)   # (main-thread round 10: the next pass's scenario points gathered on a worker)

# -- spawning -----------------------------------------------------------------

## A ped of a scenario point's model set (ambientpedmodelsets.meta, exported
## models only); "" / Any / UsePopulation: the zone's population. [] when the
## set has no exported (or no ready) model: the point stays empty.
func _outfit_for_set(set_name: String, choices: Array) -> Array:
	if set_name in ["", "Any", "0xDF3407B5", "UsePopulation"]:
		return _choose_outfit(choices)
	var models: Array = data.pop.get("ped_model_sets", {}).get(set_name, [])
	var have := models.filter(func(m): return data.pop["peds"].has(m))
	if have.is_empty():
		return []
	var sub := []
	for m in have:
		sub.append([m, 1.0])
	return _choose_outfit(sub)

## A model by the slot's weights, one of its outfits; while the preloader runs
## only outfits it has finished (never a glTF parse on the main thread).
func _choose_outfit(choices: Array) -> Array:
	# an outfit already walking around is picked again only after 5 tries (the
	# critics read two identical suits in one frame as a clone)
	# by model: two outfits of one model read as clones too (the critics: two
	# yellow-top women, two striped polos)
	var alive := {}
	for q in peds:
		alive[q.model] = true
	var fallback := []
	var hard := MemBudget.pressure > 1 and not OLD_ASK_ONCE
	for _try in 8:
		var m := PopData.pick(choices, rng)
		var info: Dictionary = data.pop["peds"].get(m, {})
		var all: Array = info.get("outfits", [])
		# only outfits already built (never a glTF parse on the main thread); perf round 10: a model the preload
		# left out (not in the schedule: scenario sets, gangs, animals) is preloaded now and spawns later
		var outs := all.filter(func(o): return AmbientPed.has_template(o["dir"]))
		if outs.is_empty():
			if hard and (_ready_outfits(choices) >= SLOT_KEEP_HARD or AmbientPed._templates.size() + _want_more.size() >= HARD_TOTAL):
				continue   # (memory at the hard line: enough built to draw from)
			for o in all:
				if not _want_more.has(o["dir"]):
					_want_more[o["dir"]] = m
			continue
		# gang models: the default variation (outfit 0, the purple set) two times in
		# three (FITTED: all six Ballas in the references wear purple; our second
		# outfit is a random variation, e.g. a white tank top)
		var oi := rng.randi() % outs.size()
		if m.begins_with("g_") and outs.size() > 1 and rng.randf() < 0.67:
			oi = 0
		if m.begins_with("a_c_") and ANIMAL_OUTFIT.has(m):
			# animals: the reference coat (the plaza retriever is brown: our outfit 1;
			# outfit 0 is cream; FITTED per model). The other animals (animals round) pick any outfit: the deer's
			# outfits are the doe and the buck (gta5/animals.outfit_plan)
			oi = mini(int(ANIMAL_OUTFIT[m]), outs.size() - 1)
		var o: Dictionary = outs[oi]
		var spec := [m, o["dir"], bool(info.get("female", false)), str(info.get("movement", "move_m@generic"))]
		if alive.has(m) and _try < 5:
			if fallback.is_empty():
				fallback = spec
			continue
		return spec
	return fallback

## How many outfits of the choices' models are built, being built or asked for.
func _ready_outfits(choices: Array) -> int:
	var n := 0
	var coming := _want_more.duplicate()
	if not preload_done:
		for s in _pre_specs:
			coming[s[0]] = true
	for c in choices:
		for o in data.pop["peds"].get(c[0], {}).get("outfits", []):
			if AmbientPed.has_template(o["dir"]) or coming.has(o["dir"]):
				n += 1
	return n

## The outfits the current slot's walkers and drivers are drawn from: dir -> true.
func _slot_outfits() -> Dictionary:
	var out := {}
	if data == null:
		return out
	for c in _pass_choices(data.slot(hour)):
		for o in data.pop["peds"].get(c[0], {}).get("outfits", []):
			out[o["dir"]] = true
	return out

var _new_left := 1   ## new (unpooled) peds this update may still instance

func _acquire(spec: Array) -> AmbientPed:
	var dir: String = spec[1]
	var pool: Array = _pool.get(dir, [])
	var p: AmbientPed
	# (stability round 12: a pooled ped freed meanwhile, e.g. a corpse CombatDeath removed after its linger, is dropped:
	# "Trying to assign invalid previously freed instance" in the explosion soaks)
	while not pool.is_empty() and not _alive(pool.back()):
		pool.pop_back()
	if not pool.is_empty():
		p = pool.pop_back()
		p.visible = true
		p.process_mode = Node.PROCESS_MODE_INHERIT
	elif not OLD_PED_STAGE and stage_on and AmbientPed.has_template(dir):
		# (play-session hitches 11-10 night: no ped is instanced in the frame that asks for it; one of this outfit is
		# built over the next frames into the pool, and the spawn waits, as it did for the next tick's turn)
		if _lib_ready(spec[3]) and _lib_ready("move_f@generic" if spec[2] else "move_m@generic"):
			_stage_want(spec)
		return null
	else:
		# at most one new ped instanced per frame (the outfit's skinned meshes, skeleton and animation
		# player: 10-50 ms each on the desktop proxy; three spawns in one tick were the "peds loading in"
		# freezes): the spawn waits for the next tick
		if _new_left <= 0:
			return null
		# its movement clips loaded first, off the main thread (perf round 2)
		if not (_lib_ready(spec[3]) and _lib_ready("move_f@generic" if spec[2] else "move_m@generic")):
			return null
		if not FrameProbe.claim_heavy():
			return null   # something else heavy was built this frame
		_new_left -= 1
		var t0 := Time.get_ticks_usec()
		p = AmbientPed.new()
		p.name = "Ped_%s_%d" % [spec[0], spawned_total]
		add_child(p)
		var ok := p.setup(spec[0], dir, spec[2], spec[3])
		load_us += Time.get_ticks_usec() - t0
		FrameProbe.add("peds.new", Time.get_ticks_usec() - t0)
		if not ok:
			p.queue_free()
			return null
	spawned_total += 1
	_dir_used[dir] = Time.get_ticks_msec()
	p.state = AmbientPed.WANDER
	p.gone = false
	p.recent.clear()
	p.loops = 0
	p.state_t = 0.0
	p.clip = ""
	p.anim_accum = 0.0
	p.sc_home = Vector3.INF
	return p

## -- Play-session hitches (11-10 night): a new ped built over frames ---------------------------------------------------
## A pool miss instanced the ped in the frame that asked (peds.new: the model's copy, its skeleton and ~25 skinned
## meshes entering the scene, the animation player; 9-13 ms on the desktop, the play log's ped.dup 71 ms and peds.new
## 76 ms frames on the headset, 1.7-3.0 ms a frame as a five-second mean while driving and flying through new
## zones). Now (the game only: `stage_on`, set by Population; tests and captures that step a PedPopulation themselves
## keep the old path): the miss starts a build and the spawn waits; the model's copy (PackedScene.instantiate: the
## dear part) is made on a worker, from a pack of its own (AmbientPed.stage_clone); then, one step a frame in frames
## where nothing else heavy was built (FrameProbe.claim_heavy) and the budget has room: the ped node and its model into
## the tree, hidden (AmbientPed.setup_model); the animation player and clips (setup_anim), and the ped goes into its
## outfit's pool as a released one does. The next spawn that asks for the outfit takes it from the pool. Which peds
## spawn, where and when they are asked for is untouched; what differs is that the spawn that missed comes some frames
## later (as when the frame's one new ped was already used). At most STAGE_JOBS_MAX builds at a time, one per outfit.
## QC_OLD_PED_STAGE=1: instanced in the asking frame, as before.
static var OLD_PED_STAGE := OS.get_environment("QC_OLD_PED_STAGE") == "1"
const STAGE_JOBS_MAX := 2
var stage_on := false
var staged_built := 0        ## (measurement) peds built over frames
var stage_worst_us := 0      ## (measurement) the dearest main-thread step of a staged build
static var staged_all := 0          ## (measurement, every PedPopulation) peds built over frames
static var stage_worst_all_us := 0  ## (measurement) their dearest main-thread step

## (captures) "N peds built over frames (the dearest main-thread step X ms)" since the last call.
static func stage_report() -> String:
	var s := "%d peds built over frames (the dearest main-thread step %.2f ms)%s" % [staged_all, stage_worst_all_us / 1000.0,
		", OFF (QC_OLD_PED_STAGE)" if OLD_PED_STAGE else ""]
	staged_all = 0
	stage_worst_all_us = 0
	return s
var _stage: Array = []       ## builds in flight: {dir, spec, task, box, ped, step}

func _stage_has(dir: String) -> bool:
	for j in _stage:
		if j["dir"] == dir:
			return true
	return false

func _stage_want(spec: Array) -> void:
	var dir: String = spec[1]
	if _stage.size() >= STAGE_JOBS_MAX or _stage_has(dir):
		return
	var tpl := AmbientPed.template_scene(dir)
	if tpl == null:
		return
	var id := tpl.get_instance_id()
	var ps: PackedScene = AmbientPed._packs_w.get(id)
	if ps == null and not RenderThread.separate:
		# (one thread for the renderer: the pack's renderer questions wait for the main thread, so it is made here)
		ps = AmbientPed.make_pack(tpl)
		if ps != null:
			AmbientPed._packs_w[id] = ps
	var box: Array = []
	var task := LoaderWatch.add_task(func() -> void: box.append(AmbientPed.stage_clone(tpl, ps)), false, "ped clone")
	_stage.append({"dir": dir, "spec": spec.duplicate(), "task": task, "box": box, "ped": null, "step": 0, "tpl": id})

## (update) One step of one staged build.
func _stage_step() -> void:
	if _stage.is_empty():
		return
	for j in _stage:
		if int(j["step"]) == 0 and not WorkerThreadPool.is_task_completed(int(j["task"])):
			continue
		if not FrameProbe.claim_heavy():
			return   # something else heavy was built this frame
		if not FrameBudget.allow(&"peds.stage", FrameBudget.LOW, 4):
			return
		var t0 := Time.get_ticks_usec()
		var done := _stage_run(j)
		var us := Time.get_ticks_usec() - t0
		stage_worst_us = maxi(stage_worst_us, us)
		stage_worst_all_us = maxi(stage_worst_all_us, us)
		FrameProbe.add("peds.stage", us)
		FrameBudget.done(&"peds.stage")
		if done:
			_stage.erase(j)
		return

func _stage_run(j: Dictionary) -> bool:
	var spec: Array = j["spec"]
	if int(j["step"]) == 0:
		FrameProbe.wait_task(int(j["task"]), "ped_clone")
		var r: Array = (j["box"] as Array)[0] if not (j["box"] as Array).is_empty() else [null, null]
		var inst: Node3D = r[1]
		var tpl := AmbientPed.template_scene(j["dir"])
		if tpl == null or tpl.get_instance_id() != int(j["tpl"]) or inst == null:
			if inst != null:
				inst.free()   # (the template went meanwhile)
			return true
		if r[0] != null:
			AmbientPed._packs_w[int(j["tpl"])] = r[0]
		var p := AmbientPed.new()
		p.name = "Ped_%s_s%d" % [spec[0], staged_built]
		p.visible = false
		add_child(p)
		if not p.setup_model(spec[0], j["dir"], spec[2], spec[3], inst):
			p.queue_free()
			return true
		j["ped"] = p
		j["step"] = 1
		return false
	var p2: AmbientPed = j["ped"]
	if not _alive(p2):
		return true
	p2.setup_anim()
	_release(p2)
	staged_built += 1
	staged_all += 1
	return true

## (the node leaving) Builds in flight: the workers' copies freed.
func _stage_drop() -> void:
	for j in _stage:
		if int(j["step"]) == 0:
			FrameProbe.wait_task(int(j["task"]), "ped_clone")
			var b: Array = j["box"]
			if not b.is_empty() and b[0][1] != null:
				(b[0][1] as Node).free()
	_stage.clear()

## Perf round 2: under the loading screen, one pooled ped per preloaded outfit (the current slot's first, up to
## PREBUILD_MAX), one per frame: a new ped's instancing (its meshes and skeleton entering the scene) cost
## 10-15 ms of main thread during play on the desktop proxy. Population calls it while the world loads.
const PREBUILD_MAX := 40
var _prebuilt := 0
var _prebuild_i := 0

func prebuild_step() -> void:
	if not ambient or _prebuilt >= PREBUILD_MAX:
		return
	while _prebuild_i < _pre_specs.size():
		var s: Array = _pre_specs[_prebuild_i]
		var dir: String = s[0]
		if not AmbientPed.has_template(dir):
			return   # not committed yet
		if _pool.has(dir) and not (_pool[dir] as Array).is_empty():
			_prebuild_i += 1
			continue
		if _stage_has(dir):
			return   # (a staged build of this outfit is on a worker: not copied here at the same time)
		var info: Dictionary = data.pop.get("peds", {}).get(s[1], {})
		var female := bool(info.get("female", false))
		var movement := str(info.get("movement", "move_m@generic"))
		if not (_lib_ready(movement) and _lib_ready("move_f@generic" if female else "move_m@generic")):
			return
		_prebuild_i += 1
		var p := AmbientPed.new()
		p.name = "Ped_%s_pre%d" % [s[1], _prebuilt]
		p.visible = false
		add_child(p)
		if not p.setup(s[1], dir, female, movement):
			p.queue_free()
			return
		_release(p)
		_prebuilt += 1
		return
## Frees the pooled peds of outfits idle for OUTFIT_IDLE_S (OUTFIT_IDLE_PRESSURE_S under memory pressure) while the
## pool holds more than POOL_MAX peds or memory is short; returns the peds queued. The current slot's outfits are kept
## under pressure 1, the SLOT_KEEP_HARD last used of them under pressure 2 (see OLD_ASK_ONCE).
func trim_pool(pressure: int) -> int:
	var now := Time.get_ticks_msec()
	for p in peds:
		if _alive(p):
			_dir_used[p.outfit_dir] = now
	var pooled := 0
	for d in _pool:
		pooled += (_pool[d] as Array).size()
	if pressure <= 0 and pooled <= POOL_MAX:
		return 0
	var idle_ms := (OUTFIT_IDLE_PRESSURE_S if pressure > 0 else OUTFIT_IDLE_S) * 1000.0
	var gone: Array = []
	for d in _pool:
		if not _dir_used.has(d):
			_dir_used[d] = now   # (first seen idle now)
		elif now - int(_dir_used[d]) >= idle_ms:
			gone.append(d)
	if pressure > 0 and not OLD_ASK_ONCE:
		# (12-24) built and never made into a ped (a model's second outfit, the schedule's other hours): these were
		# not in the pool, so nothing dropped them; idle from when they are first seen here
		for d in _built.keys():
			if not AmbientPed.has_template(d):
				_built.erase(d)
			elif not _pool.has(d) and not _evict_dirs.has(d):
				if not _dir_used.has(d):
					_dir_used[d] = now
				elif now - int(_dir_used[d]) >= idle_ms:
					gone.append(d)
	# oldest first; outside pressure only down to POOL_MAX
	gone.sort_custom(func(a, b): return int(_dir_used[a]) < int(_dir_used[b]))
	if not OLD_ASK_ONCE and not gone.is_empty():
		# (12-24) the outfits no spawn here draws from first, then the current slot's as far as the pressure asks
		var slot := _slot_outfits()
		var here := gone.filter(func(d): return slot.has(d))
		gone = gone.filter(func(d): return not slot.has(d))
		if pressure <= 0:
			gone.append_array(here)
		elif pressure > 1:
			var built := 0
			for d in slot:
				if AmbientPed.has_template(d):
					built += 1
			gone.append_array(here.slice(0, maxi(built - SLOT_KEEP_HARD, 0)))
	var n := 0
	for d in gone:
		if pressure <= 0 and pooled <= POOL_MAX:
			break
		for p in _pool.get(d, []):
			if _alive(p):
				_free_peds.append(p)
				n += 1
			pooled -= 1
		_pool.erase(d)
		_dir_used.erase(d)
		_evict_dirs.append(d)
	peds_trimmed += n
	return n

## One step of the trim: a pooled ped freed a few nodes at a time (1 ms), then the outfits' templates.
func _free_step() -> void:
	if not _free_peds.is_empty():
		var p = _free_peds.back()
		if not is_instance_valid(p) or Population.free_piecewise(p, 1000):
			_free_peds.pop_back()
		return
	if _evict_dirs.is_empty():
		return
	var d: String = _evict_dirs.pop_front()
	if _pool.has(d):
		return   # pooled again meanwhile
	for p in get_children():
		if is_instance_valid(p) and p is AmbientPed and (p as AmbientPed).outfit_dir == d:
			return   # a ped of the outfit still out (a corpse, a driver): the template stays
	if _stage_has(d):
		_evict_dirs.append(d)   # (a staged build is copying the template: later)
		return
	AmbientPed.evict_template(d)

## A ped that is still usable: not freed, not queued for deletion.
static func _alive(p) -> bool:   # (untyped: a freed instance passed to a typed parameter is itself an error)
	return is_instance_valid(p) and not (p as Node).is_queued_for_deletion()

## Drops freed / dying peds from the walking list and the pools (TrafficPopulation calls it before reading `peds`).
func prune_freed() -> void:
	for i in range(peds.size() - 1, -1, -1):
		if not is_instance_valid(peds[i]):
			peds.remove_at(i)

func _release(p: AmbientPed) -> void:
	if not _alive(p):
		return   # (a corpse being removed: never back into a pool)
	p.detach_prop()
	if p.scenario_index >= 0:
		_scenario_used.erase(p.scenario_index)
		p.scenario_index = -1
	p.set_collider(false)
	p.visible = false
	if ShotTuning.on:
		# (round 3: nothing of a ragdoll, a flight, a writhe or a wound goes into the pool with it: the next one of this outfit
		# bled to death on the street from the last one's writhe)
		RagdollPool.forget(p)
		if PedCombat._instance != null and is_instance_valid(PedCombat._instance):
			PedCombat._instance.fighters.erase(p)
		for k in ["qc_prone", "qc_health", "qc_leg_shot"]:
			if p.has_meta(k):
				p.remove_meta(k)
	# a pooled ped does nothing (its skeleton modifiers would still run)
	p.process_mode = Node.PROCESS_MODE_DISABLED
	if not _pool.has(p.outfit_dir):
		_pool[p.outfit_dir] = []
	_pool[p.outfit_dir].append(p)

## A driver for a traffic car (TrafficPopulation), from the same ped groups.
## dict / clip: the seat's clip (population.json driver_seats), e.g. the bus
## driver's or a bike rider's sit; the library is named after the dictionary.
const AQUATIC := ["a_c_fish", "a_c_shark", "a_c_dolphin", "a_c_humpback", "a_c_killerwhale", "a_c_stingray"]

static func _aquatic(m: String) -> bool:
	for a in AQUATIC:
		if m.begins_with(a):
			return true
	return false

func acquire_driver(dict := "veh@std@ds@base", clip := "sit") -> AmbientPed:
	# drivers are people: the zone's groups can hold animals (a_c_*: the coast's fish, dogs), which
	# sat in traffic cars as drivers (playtest 10-18)
	var choices := data.ped_choices(data.slot(hour)).filter(func(c): return not str(c[0]).begins_with("a_c_"))
	if choices.is_empty():
		return null
	var spec := _choose_outfit(choices)
	if spec.is_empty():
		return null
	if not _lib_ready(dict):
		return null
	var p := _acquire(spec)
	if p == null:
		return null
	p.state = AmbientPed.DRIVER
	p.play(dict.replace("@", "_"), dict, clip, 0.0, true)
	peds.append(p)
	return p

## Perf round 10: a population reset (Population._use_area past TILE_MAX tiles) keeps this node, its pool and its
## built peds: every ped out goes back into the pool (drivers: TrafficPopulation.rebase releases them first), the
## new data and lights in, the walk / scenario candidates gathered again, the new schedule's outfits preloaded.
## Before, the whole node was hidden and freed (a visibility sweep of 40-60 peds in the reset frame) and the next
## one rebuilt its pool ped by ped.
##
## Stability round 14 (the 10-21 playtest: the population emptied around the player at a tile rebase): the peds out
## stay where they are. A walker's nodes are mapped onto the new data by position (the export's walk key), a
## scenario ped keeps its point (same type and spot), the drivers of the cars TrafficPopulation.rebase kept stay in
## them; only a ped whose place is not in the new data goes back to the pool.
func rebase(p_data: PopData, p_lights: TrafficLights) -> void:
	var t0 := Time.get_ticks_usec()
	var old := data
	var keep: Array[AmbientPed] = []
	var used := {}
	for i in range(peds.size() - 1, -1, -1):
		var p := peds[i]
		var car := p.get_parent() as Node3D
		if p.state == AmbientPed.DRIVER and car is GtaVehicle and car.visible:
			keep.append(p)   # (its car is still out: TrafficPopulation.rebase kept it)
			continue
		if p.get_parent() != self:
			p.reparent(self)   # (a driver its car did not hand back)
		elif old != null and _remap_ped(p, old, p_data, used):
			keep.append(p)
			continue
		_release(p)
	keep.reverse()
	peds = keep
	rebase_kept = keep.size()
	t0 = Population._probe("pop.use_area.peds.release", t0)
	_scenario_used = used
	data = p_data
	lights = p_lights
	refresh_candidates()
	_sc_cand = PackedInt32Array()
	_cand = PackedInt32Array()
	_respawn_t = 0.0
	# the new schedule's outfits: preloaded from the next update on (its gathering was 10-40 ms of the reset frame)
	_restart_preload = true

var _restart_preload := false
var rebase_kept := 0   ## peds kept through the last rebase

## A walk node of `old` in `nd` (the export's key: the polygon's GTA position in decimetres), -1 when not there.
static func _remap_walk(i: int, old: PopData, nd: PopData) -> int:
	if i < 0 or i >= old.walk_pos.size():
		return -1
	var p := old.walk_pos[i]
	# (the key is the export's GTA x, y, z; walk_pos is gta(x, y, z) = (x, z, -y))
	var k := Vector3i(roundi(p.x * 10.0), roundi(-p.z * 10.0), roundi(p.y * 10.0))
	var j := int(nd._walk_key.get(k, -1))
	if j < 0:
		# (rounding at a decimetre's edge: the nearest node within 0.2 m)
		for c in nd.walk_near(p, 0.2):
			return c
	return j

func _remap_ped(p: AmbientPed, old: PopData, nd: PopData, used: Dictionary) -> bool:
	if p.gone or p.get_meta("qc_dead", false):
		return false
	if p.scenario_index >= 0:
		if p.scenario_index >= old.scenarios.size():
			return false
		var sc: Dictionary = old.scenarios[p.scenario_index]
		for i in nd.scenarios.size():
			var s2: Dictionary = nd.scenarios[i]
			if s2["type"] == sc["type"] and (s2["pos"] as Vector3).distance_squared_to(sc["pos"]) < 0.04 and not used.has(i):
				p.scenario_index = i
				used[i] = p
				return true
		return false
	if p.node_cur < 0 and p.node_next < 0:
		return true   # off the network (walking away, fleeing straight on): it rejoins as before
	var c := _remap_walk(p.node_cur, old, nd)
	var n := _remap_walk(p.node_next, old, nd)
	if (p.node_cur >= 0 and c < 0) or (p.node_next >= 0 and n < 0):
		return false
	p.node_cur = c
	p.node_next = n
	p.node_prev = _remap_walk(p.node_prev, old, nd)
	p.recent.clear()
	if p.cross_key != Vector2i(-1, -1):
		var a := _remap_walk(p.cross_key.x, old, nd)
		var b := _remap_walk(p.cross_key.y, old, nd)
		if a < 0 or b < 0:
			return false
		p.cross_key = Vector2i(mini(a, b), maxi(a, b))
	return true

func _restart_preload_step() -> void:
	# (a preload still running finishes first)
	if not _restart_preload or not preload_done or _pre_task >= 0:
		return
	_restart_preload = false
	var t0 := Time.get_ticks_usec()
	_pre_specs.clear()
	_pre_dicts.clear()
	_pre_dict_i = 0
	preload_done = false
	_start_preload()
	FrameProbe.add("peds.restart_preload", Time.get_ticks_usec() - t0)

func release_driver(p: AmbientPed) -> void:
	var i := peds.find(p)
	if i >= 0:
		peds.remove_at(i)
	if p.get_parent() != self:
		p.reparent(self)
	_release(p)

var _cand := PackedInt32Array()
var _cand_at := Vector3.INF

## The data grew (Population: island tiles swapped in): spawn candidates are gathered again.
## Perf round 2: a clip dictionary a new ped needs (its movement set, a scenario's or a driver seat's clips) is
## loaded as threaded requests first and the spawn waits for it: AmbientPed.library() loaded it on the main
## thread (55-65 ms a dictionary on the desktop proxy).
func _lib_ready(dname: String) -> bool:
	if dname.is_empty() or AmbientPed._libs.has(dname):
		return true
	if not _clips_in(dname):
		return false
	var tl := Time.get_ticks_usec()
	AmbientPed.commit_library(dname, AmbientPed.build_library(dname))
	FrameProbe.add("commit.lib", Time.get_ticks_usec() - tl)
	return true

## `grown`: the data was swapped for its grown copy (Population's tile load: the same indices, more of them), so the
## packed scenario positions are kept and extended (freeway main thread 11-12: made again whole, the re-gather after a
## tile load was 7-10 ms on the desktop). QC_OLD_SC_SCAN=1 or not grown: made again.
func refresh_candidates(grown := false) -> void:
	_cand_at = Vector3.INF
	_sc_at = Vector3.INF
	_scj_gen += 1   # (main-thread round 10: a gather in flight is for the old data)
	_sc_pos_of = -1 if (grown and not OLD_SC_SCAN and _sc_pos_of != 0) else 0

func _spawn_wanderer(cam: Vector3, choices: Array, anywhere: bool) -> void:
	# spawn candidates around the camera, re-gathered after 8 m of movement
	if _cand_at.distance_to(cam) > 8.0:
		var tg := Time.get_ticks_usec()
		_cand = data.walk_near(cam, SPAWN_MAX_SEEN)
		_cand_at = cam
		FrameProbe.add("peds.spawn.walk_near", Time.get_ticks_usec() - tg)
	var cand := _cand
	if cand.is_empty():
		return
	for _try in 24:
		var i := cand[rng.randi() % cand.size()]
		var pos := data.walk_pos[i]
		var d := pos.distance_to(cam)
		if d < SPAWN_MIN and not anywhere:
			continue
		if not OLD_GUNFIRE_RESPAWN and not _gunfire.is_empty() and _gunfire_near(pos):
			held["gunfire"] += 1
			continue   # (ped respawn under gunfire, 11-10)
		var seen := _in_view_margin(pos)
		if not anywhere and seen and d < SPAWN_MIN_SEEN:
			continue
		# out of view only to SPAWN_MAX; in view to SPAWN_MAX_SEEN, and a spot in
		# view is preferred (an unseen one is kept 40 % of the time)
		if (not seen and d > SPAWN_MAX) or (not seen and rng.randf() > 0.4):
			continue
		if anywhere and seen and d < SPAWN_MIN_SEEN:
			continue   # never pops up in view in front of the viewer
		if data.walk_adj[i].is_empty() or _crowded(pos, 2.0) or _near_count(pos, WANDER_NEAR_R) >= WANDER_NEAR_MAX:
			continue
		if _small_component(i):
			continue   # a few nodes on their own: a wanderer there could only go round them
		# spawn weight: the polygon's ped density (7 = always)
		if rng.randf() * 7.0 > data.walk_weight[i]:
			continue
		var spec := _choose_outfit(choices)
		if spec.is_empty():
			return
		var p := _acquire(spec)
		if p == null:
			return
		p.node_prev = -1
		p.node_cur = i
		p.node_next = _next_node(p, i, -1)
		p.lateral = rng.randf_range(-0.7, 0.7)
		p.global_position = pos
		p.rotation.y = rng.randf() * TAU
		p.play("loco", "", "walk", 0.0)
		p.player.seek(rng.randf() * maxf(p.clip_length(), 0.1), true)
		peds.append(p)
		if log_spawns:
			spawn_log.append([_clock, "wander", p.model, pos, "", p.get_instance_id()])
		return

var _sc_cand := PackedInt32Array()     ## points in range, nearest first
var _sc_at := Vector3.INF
## the chance a free, active point is taken when its turn comes (nearest first;
## FITTED: the references show the hang-outs / dogs within ~30 m occupied, not all)
const SC_TAKE := 0.7
## points within GROUP_R m of a taken point, same model set, fill with it (the
## game's clusters: the Ballas pair at the hydrant, the group of four on the plaza)
const GROUP_R := 3.0
const GROUP_MAX := 3

const MAX_ANIMALS := 2
## dog points ignoring their hours was based only on the plaza retriever (07-15
## point) in an old "23:00" Legion reference captured off-hour. The verified-clock
## recapture (traffic_legion_square_2300_pose / _street, 2026-10-08) has no dog at
## 23:00: the points keep their hours.
const ANIMALS_IGNORE_HOURS := false
const ANIMAL_OUTFIT := {"a_c_retriever": 1, "a_c_rottweiler": 0, "a_c_husky": 0, "a_c_shepherd": 0}

func _spawn_animal(cam: Vector3, choices: Array) -> void:
	_refresh_sc_cand(cam)
	for si in _sc_cand:
		if _scenario_used.has(si) or not str(data.scenarios[si]["type"]).begins_with("WORLD_DOG_"):
			continue
		if _point_ok(si, cam, true) and _spawn_at_point(si, choices):
			return

func _spawn_scenario(cam: Vector3, choices: Array) -> void:
	_refresh_sc_cand(cam)
	for si in _sc_cand:
		var stype := str(data.scenarios[si]["type"])
		# (the animal types are AmbientAnimals' from animal_points.json: the tiles' cat / rat points too)
		if _scenario_used.has(si) or stype.begins_with("WORLD_DOG_") or (animals != null and AnimalData.has_type(stype)) \
				or not _point_ok(si, cam, true):
			continue
		if rng.randf() > SC_TAKE:
			continue
		if not _spawn_at_point(si, choices):
			continue
		_fill_cluster(si, cam, choices)
		return

## Freeway main thread (11-12): QC_OLD_SC_SCAN=1 reads every point's position out of its Dictionary at each re-gather,
## as before (the packed copy follows the data: made again when the data is another object or was swapped
## (refresh_candidates), extended when its list grew; it holds no reference to the data, which is freed on a worker).
static var OLD_SC_SCAN := OS.get_environment("QC_OLD_SC_SCAN") == "1"
static var OLD_PED_CHOICES := OS.get_environment("QC_OLD_PED_CHOICES") == "1"
var _ch_sl: Variant = null
var _ch_pop: Variant = null
var _ch_list: Array = []

## The slot's people (no animals) for a spawn pass.
func _pass_choices(sl: Dictionary) -> Array:
	if not OLD_PED_CHOICES and is_same(_ch_sl, sl) and is_same(_ch_pop, data.pop) and not sl.is_empty():
		return _ch_list
	var choices := data.ped_choices(sl).filter(func(c): return not str(c[0]).begins_with("a_c_"))
	_ch_sl = sl
	_ch_pop = data.pop
	_ch_list = choices
	return choices
var _sc_pos := PackedVector3Array()
var _sc_pos_of := 0               ## the data the packed copy follows (0: none; -1: its grown copy, to be adopted)
var sc_packed_new := 0            ## (tests, measurement) points packed so far

## -- Main-thread round 10 (11-25): the scenario points' gather on a worker -------------------------------------------------
## The gather (every point's distance from the packed copy, the ones in range sorted nearest first: up to ~1 ms on the
## desktop's freeway, every 8 m, so at almost every quarter-second pass while driving) runs as a WorkerThreadPool task
## on a copy of the packed positions (copy on write: the main thread's later appends do not reach it), kicked at the end
## of update in the frame the camera has moved 8 m from the list's centre, and adopted at the next pass (the same code,
## the same sort: the list the old pass would have made at the kick's camera). So a pass may use a list made up to a
## quarter-second earlier (at 30 m/s ~8 m more than before) and spawns may differ from before (user OK 11-25). A list
## more than SCJ_STALE_M from the camera (the first pass, a jump, a task not back) is gathered at the pass as before; a
## task for data since swapped or grown (refresh_candidates) is dropped. QC_OLD_PED_CAND_THREAD=1: at the pass, as before.
static var OLD_PED_CAND_THREAD := OS.get_environment("QC_OLD_PED_CAND_THREAD") == "1"
const SCJ_STALE_M := 20.0   ## INFERRED: 8 m + a quarter-second at 45 m/s
var _scj_task := -1
var _scj_cam := Vector3.INF
var _scj_gen := 0
var _scj_task_gen := 0
var _scj_out := PackedInt32Array()   ## (written by the task, read after it is waited for)
var _scj_us := 0                     ## (written by the task: its time)
var scj_kicks := 0                   ## (measurement, tests) gathers run as tasks / adopted / made at the pass
var scj_adopted := 0
var scj_inline := 0

func _scj_on() -> bool:
	return not OLD_PED_CAND_THREAD and not OLD_SC_SCAN

## (main thread, the end of update) A gather kicked when the camera has moved 8 m from the list (and the task's) centre.
func _scj_kick(cam: Vector3) -> void:
	if not _scj_on() or data == null:
		return
	if _scj_task >= 0:
		if not WorkerThreadPool.is_task_completed(_scj_task):
			return
		_scj_take()
	if _sc_at.distance_to(cam) <= 8.0 or _scj_cam.distance_to(cam) <= 8.0:
		return
	var tg := Time.get_ticks_usec()
	_sc_pack()
	_scj_cam = cam
	_scj_task_gen = _scj_gen
	scj_kicks += 1
	_scj_task = WorkerThreadPool.add_task(_scj_run.bind(_sc_pos, cam), false, "ped scenario gather")
	FrameProbe.add("peds.spawn.sc_kick", Time.get_ticks_usec() - tg)

## (a worker) the old gather's loop and sort on the copy
func _scj_run(pos: PackedVector3Array, cam: Vector3) -> void:
	var t0 := Time.get_ticks_usec()
	var ds := []
	for k in pos.size():
		var d := pos[k].distance_to(cam)
		if d <= SCENARIO_RANGE:
			ds.append([d, k])
	ds.sort_custom(func(a, b): return a[0] < b[0])
	var out := PackedInt32Array()
	for e in ds:
		out.append(e[1])
	_scj_out = out
	_scj_us = Time.get_ticks_usec() - t0

## (main thread) A finished task's list adopted when it is for the data now loaded and nearer than the list held.
func _scj_take() -> void:
	FrameProbe.wait_task(_scj_task, "peds_sc_gather")
	_scj_task = -1
	var cam := _scj_cam
	_scj_cam = Vector3.INF
	FrameProbe.add("w.peds.spawn.sc_cand", _scj_us)   # (the worker's time, not the main thread's)
	if _scj_task_gen != _scj_gen or data == null or _sc_pos_of != data.get_instance_id():
		return
	_sc_cand = _scj_out
	_scj_out = PackedInt32Array()
	_sc_at = cam
	scj_adopted += 1

func _scj_drop() -> void:
	if _scj_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_scj_task)
		_scj_task = -1
		_scj_cam = Vector3.INF

## The packed copy of the points' positions brought up to the data (the old gather's first part).
func _sc_pack() -> void:
	var sc: Array = data.scenarios
	# (-1: the grown copy of the data the packed list was made from: kept, extended below)
	if _sc_pos_of == -1 and _sc_pos.size() <= sc.size():
		_sc_pos_of = data.get_instance_id()
	if _sc_pos_of != data.get_instance_id() or _sc_pos.size() > sc.size():
		_sc_pos_of = data.get_instance_id()
		_sc_pos.clear()
	sc_packed_new += sc.size() - _sc_pos.size()
	for k in range(_sc_pos.size(), sc.size()):
		_sc_pos.append(sc[k]["pos"] as Vector3)

## The points in range nearest first, re-gathered after 8 m of movement.
func _refresh_sc_cand(cam: Vector3) -> void:
	if _scj_on() and _sc_at.distance_to(cam) > 8.0:
		# (main-thread round 10) a finished gather's list taken; within SCJ_STALE_M it is used as it is
		if _scj_task >= 0 and WorkerThreadPool.is_task_completed(_scj_task):
			_scj_take()
		if _sc_at.distance_to(cam) <= SCJ_STALE_M:
			return
		scj_inline += 1
		_scj_gen += 1   # (a gather still in flight is older than this one)
	if _sc_at.distance_to(cam) > 8.0:
		var tg := Time.get_ticks_usec()
		var ds := []
		if OLD_SC_SCAN:
			for k in data.scenarios.size():
				var d := (data.scenarios[k]["pos"] as Vector3).distance_to(cam)
				if d <= SCENARIO_RANGE:
					ds.append([d, k])
		else:
			# (freeway main thread 11-12) the points' positions kept packed: the same distances in the same order
			# without a Dictionary read per point of every loaded tile
			var sc: Array = data.scenarios
			# (-1: the grown copy of the data the packed list was made from: kept, extended below)
			if _sc_pos_of == -1 and _sc_pos.size() <= sc.size():
				_sc_pos_of = data.get_instance_id()
			if _sc_pos_of != data.get_instance_id() or _sc_pos.size() > sc.size():
				_sc_pos_of = data.get_instance_id()
				_sc_pos.clear()
			sc_packed_new += sc.size() - _sc_pos.size()
			for k in range(_sc_pos.size(), sc.size()):
				_sc_pos.append(sc[k]["pos"] as Vector3)
			for k in _sc_pos.size():
				var d := _sc_pos[k].distance_to(cam)
				if d <= SCENARIO_RANGE:
					ds.append([d, k])
		ds.sort_custom(func(a, b): return a[0] < b[0])
		_sc_cand.clear()
		for e in ds:
			_sc_cand.append(e[1])
		_sc_at = cam
		FrameProbe.add("peds.spawn.sc_cand", Time.get_ticks_usec() - tg)

## The taken point's cluster: up to GROUP_MAX more points of its set within GROUP_R.
func _fill_cluster(si: int, cam: Vector3, choices: Array) -> void:
	var s: Dictionary = data.scenarios[si]
	var added := 0
	for sj in _sc_cand:
		if added >= GROUP_MAX:
			break
		if sj == si or _scenario_used.has(sj):
			continue
		var t: Dictionary = data.scenarios[sj]
		if (t["pos"] as Vector3).distance_to(s["pos"]) < GROUP_R and t["model_set"] == s["model_set"] \
				and _point_ok(sj, cam, true):
			if _spawn_at_point(sj, choices):
				added += 1

## A free point that may take a ped now: in range, its hours, its probability,
## not popping up in view between 12 and 40 m (view_check).
func _point_ok(si: int, cam: Vector3, view_check: bool) -> bool:
	var s: Dictionary = data.scenarios[si]
	if s["type"] == "WORLD_HUMAN_JOG":
		return false   # a running scenario (no jog behaviour here)
	var pos: Vector3 = s["pos"]
	var d := pos.distance_to(cam)
	# animal points ignore their hours: the plaza retriever stands at its 07-15
	# point in the 23:00 reference too (our reading of the hours does not hold
	# for them)
	var animal := str(s["type"]).begins_with("WORLD_DOG_")
	# no ped appears in view nearer than SPAWN_MIN_SEEN (the references: the
	# 10 m smoking points at the Legion landmark pose stay empty in both visits,
	# the dog at 11 m is there in both)
	if d > SCENARIO_RANGE or (view_check and not animal and d < SCENARIO_MIN_SEEN and _in_view_margin(pos)):
		return false
	# ped respawn under gunfire (11-10), before the probability's roll: the random sequence is as before when nothing
	# is held back
	if not OLD_GUNFIRE_RESPAWN:
		var why := _point_blocked(pos)
		if why != "":
			held[why] += 1
			return false
	if not (animal and ANIMALS_IGNORE_HOURS) and not PopData.hours_active(int(s["start"]), int(s["end"]), hour):
		return false
	if int(s["prob"]) > 0 and rng.randi() % 100 >= int(s["prob"]):
		return false
	# (last, for the points that would spawn only: every ped is looked at)
	if not OLD_GUNFIRE_RESPAWN and _ped_on(pos):
		held["on_top"] += 1
		return false
	return true

func _spawn_at_point(si: int, choices: Array) -> bool:
	var types: Dictionary = data.pop.get("scenario_types", {})
	var s: Dictionary = data.scenarios[si]
	var pos: Vector3 = s["pos"]
	var st: Dictionary = types.get(s["type"], {})
	# the point's model set (gang members, dogs, bums...) when it names one, else the zone's population
	var spec := _outfit_for_set(str(s.get("model_set", "")), choices)
	if spec.is_empty():
		return false
	# a male-only scenario (e.g. stupor) only takes male models
	var gender := "female" if spec[2] else "male"
	if not st.has(gender):
		return false
	var ref: Dictionary = st[gender]
	# the point's clips and hand prop loaded first, off the main thread (perf round 2: library() and the prop's
	# glTF parse ran on the main thread, the 55-65 ms "population.peds" spikes of the freeway drive)
	if not _lib_ready(str(ref["dict"])):
		return false
	var prop_glb := str(data.pop.get("props", {}).get(str(ref.get("prop", "")), {}).get("glb", "")) if str(ref.get("prop", "")) != "" else ""
	if prop_glb != "" and not AmbientPed.prop_ready(prop_glb):
		return false
	var p := _acquire(spec)
	if p == null:
		return false
	p.state = AmbientPed.SCENARIO
	p.scenario_index = si
	p.sc_home = pos
	if log_spawns:
		spawn_log.append([_clock, "scenario", p.model, pos, str(s["type"]), p.get_instance_id()])
	# how long the ped stays: the point's own iTimeTillPedLeaves when set
	# (units not documented; read as minutes of game time, 30 s per game minute
	# at the game's clock), else 40-160 s (FITTED); then it walks off
	var ttl := int(s.get("ttl", 0))
	p.wait_t = ttl * 30.0 if ttl > 0 and ttl < 255 else rng.randf_range(40.0, 160.0)
	if str(s["type"]).begins_with("WORLD_DOG_"):
		p.wait_t = 900.0   # dogs stay at their point (and only ever leave unseen)
	_scenario_used[si] = p
	# Prop spawn points are the ped's root (SKEL_ROOT, ~1 m above the feet when
	# standing: standing shopping-cart points 1.0 m above the navmesh, bench /
	# chair seats 0.5 m). Region / cluster points of the standing types lie on the
	# navmesh (median 0.00 m above the nearest walk node over both areas): the
	# feet go there; the region wall seats (+1.0 m) are root positions again.
	var on_ground := str(s.get("source", "")) != "prop" and not str(s["type"]).contains("SEAT")
	p.global_position = pos if on_ground else pos - Vector3(0.0, p.root_height, 0.0)
	p.rotation.y = float(s["yaw"])
	# the type's base clip ("base"; some dictionaries name it otherwise, e.g.
	# base_female): without one the ped would stand in its bind pose
	var lib := AmbientPed.library(str(ref["dict"]))
	var cn := "base" if lib.has_animation("base") else (str(lib.get_animation_list()[0]) if not lib.get_animation_list().is_empty() else "base")
	p.play("sc_" + str(ref["dict"]).md5_text().left(8), ref["dict"], cn, 0.0)
	var props: Dictionary = data.pop.get("props", {})
	if str(ref.get("prop", "")) != "" and props.has(ref["prop"]):
		p.attach_prop(props[ref["prop"]]["glb"])
	p.player.seek(rng.randf() * maxf(p.clip_length(), 0.1), true)
	peds.append(p)
	return true

## A new wanderer does not join WANDER_NEAR_MAX others within WANDER_NEAR_R m (the 10-14 headset run: the
## schedule's whole count spawned on the few walk nodes left in range and walked in clumps; the game's own
## spawn spacing is code, not data: OURS, not yet checked against a reference).
const WANDER_NEAR_R := 10.0
const WANDER_NEAR_MAX := 3

func _near_count(pos: Vector3, r: float) -> int:
	var n := 0
	for p in peds:
		if p.state != AmbientPed.DRIVER and p.state != AmbientPed.SCENARIO and p.state != AmbientAnimals.ANIMAL \
				and p.global_position.distance_to(pos) < r:
			n += 1
	return n

func _crowded(pos: Vector3, r: float) -> bool:
	for p in peds:
		if p.global_position.distance_to(pos) < r:
			return true
	return false

# -- behaviour ---------------------------------------------------------------

## Stability round 7 (the 10-19 headset session: "peds still running around in circle clumps"): a wanderer on a
## small closed loop of the walk network (a planter's ring, a plaza's island, a few countryside nodes) went round
## it for as long as it lived, and several spawned on one such loop circled together. GTA's wanderers do not lap a
## loop: a node passed in the last RECENT_N steps is taken only when nothing else is left (the ped turns back
## instead), a ped that comes back to one anyway LOOP_LEAVE times leaves when unseen, and no wanderer spawns on a
## component of fewer than SMALL_COMPONENT nodes.
const RECENT_N := 8
const LOOP_LEAVE := 4
const SMALL_COMPONENT := 12
## QC_WANDER_OLD=1 (measurement): the wander as before (no recent-node avoidance, no small-component check)
var _old_wander := OS.get_environment("QC_WANDER_OLD") == "1"

## True when the walk node's connected component has fewer than SMALL_COMPONENT nodes (bounded search).
func _small_component(i: int) -> bool:
	if _old_wander:
		return false
	var seen := {i: true}
	var queue := [i]
	while not queue.is_empty():
		var n: int = queue.pop_back()
		for m in data.walk_adj[n]:
			if not seen.has(m):
				seen[m] = true
				if seen.size() >= SMALL_COMPONENT:
					return false
				queue.append(m)
	return true

func _next_node(p: AmbientPed, cur: int, prev: int) -> int:
	var adj: Array = data.walk_adj[cur]
	if adj.is_empty():
		return -1
	var here := data.walk_pos[cur]
	var fwd := -p.global_basis.z if prev < 0 else (here - data.walk_pos[prev]).normalized()
	var best := -1
	var bs := -INF
	for n in adj:
		if n == prev and adj.size() > 1:
			continue
		var d := (data.walk_pos[n] - here)
		d.y = 0.0
		var sc := fwd.dot(d.normalized()) + rng.randf_range(0.0, 0.9)
		# a node passed lately: only when nothing else is left
		if p.recent.has(n) and not _old_wander:
			sc -= 3.0
		# crossings are taken less often than staying on the pavement
		if data.crossing_of.has(Vector2i(mini(cur, n), maxi(cur, n))):
			sc -= 0.6
		if sc > bs:
			bs = sc
			best = n
	return best

func _think(p: AmbientPed, dt: float, cam: Vector3) -> void:
	p.state_t += dt
	# the player bumping into the ped (walking into it)
	if player_node and player_on_foot and p.state in [AmbientPed.WANDER, AmbientPed.WAIT, AmbientPed.SCENARIO, AmbientPed.AWAY]:
		var rel := p.global_position - player_node.global_position
		rel.y = 0.0
		var pv := Vector3(_player_vel.x, 0.0, _player_vel.z)
		if rel.length() < BUMP_DIST and pv.length() > 0.6 and pv.normalized().dot(rel.normalized()) > 0.3:
			_shove(p, pv)
			return
	match p.state:
		AmbientPed.WANDER, AmbientPed.CROSS:
			_walk(p, dt)
		AmbientPed.WAIT:
			_wait(p, dt)
		AmbientPed.SHOVED:
			p.global_position += p.shove_motion * dt
			if p.state_t >= p.clip_length() - 0.15:
				p.state = AmbientPed.AWAY
				p.state_t = 0.0
				p.play("loco", "", "walk", 0.3)
		AmbientPed.AWAY:
			# walk away from the player, faster, then back to wandering
			var d := p.away_dir
			p.rotation.y = lerp_angle(p.rotation.y, atan2(-d.x, -d.z), clampf(dt * 4.0, 0.0, 1.0))
			p.global_position += -p.global_basis.z * p.walk_speed * 1.25 * dt
			p.player.speed_scale = 1.25
			_snap_height(p)
			if p.state_t > 5.0:
				p.player.speed_scale = 1.0
				var near := data.walk_near(p.global_position, 10.0)
				if near.is_empty():
					p.state = AmbientPed.WANDER
					return
				var bi := near[0]
				for i in near:
					if data.walk_pos[i].distance_to(p.global_position) < data.walk_pos[bi].distance_to(p.global_position):
						bi = i
				p.node_prev = -1
				p.node_next = bi
				p.node_cur = bi
				p.state = AmbientPed.WANDER
		AmbientPed.SCENARIO:
			if p.state_t > p.wait_t and not _in_view(p.global_position):
				_leave_scenario(p)
			elif p.scenario_index >= 0 and not p.model.begins_with("a_c_") and p.state_t > 2.0:
				# the point's hours are over: the ped gets up and walks off (in view too)
				var sp: Dictionary = data.scenarios[p.scenario_index]
				if not PopData.hours_active(int(sp["start"]), int(sp["end"]), hour):
					_leave_scenario(p)

## A scenario ped gets up and joins the wanderers from the nearest walk node.
func _leave_scenario(p: AmbientPed) -> void:
	if p.model.begins_with("a_c_"):
		# animals only live at their points (no animal locomotion exported): gone when unseen
		p.gone = true   # released by the despawn pass (not mid-iteration)
		return
	# the walk network can be 15-25 m off (Grove's hydrant hang-out): walk there
	var near := data.walk_near(p.global_position, 30.0)
	if near.is_empty():
		if not _in_view(p.global_position):
			p.gone = true   # nowhere to walk to: gone while unseen
		else:
			p.wait_t += 30.0
		return
	# one of the nearest connected nodes, picked at random among the closest four
	# (all the members of a cluster took the same nearest node and stood there
	# side by side, read as a "row of three facing the camera"), with a lateral
	# offset; a node with no edges would leave them standing
	var cand := []
	for i in near:
		if not (data.walk_adj[i] as Array).is_empty():
			cand.append([data.walk_pos[i].distance_to(p.global_position), i])
	if cand.is_empty():
		p.wait_t += 30.0
		return
	cand.sort_custom(func(x, y): return x[0] < y[0])
	var bi: int = cand[rng.randi() % mini(cand.size(), 4)][1]
	p.lateral = rng.randf_range(-0.7, 0.7)
	_scenario_used.erase(p.scenario_index)
	p.scenario_index = -1
	p.sc_home = Vector3.INF   # (left in its own time: a wanderer now, its point free as always)
	p.detach_prop()
	p.state = AmbientPed.WANDER
	p.state_t = 0.0
	p.node_prev = -1
	p.node_cur = bi
	p.node_next = bi
	p.play("loco", "", "walk", 0.5)

func _shove(p: AmbientPed, push: Vector3) -> void:
	bumps += 1
	var fwd := -p.global_basis.z
	var right := p.global_basis.x
	var pn := push.normalized()
	# pushed along the player's walk: from the front -> pushed back, etc.
	var c := "shoved_back"
	var f := fwd.dot(pn)
	var r := right.dot(pn)
	if absf(f) >= absf(r):
		c = "shoved_back" if f < 0.0 else "shoved_front"
	else:
		c = "shoved_right" if r > 0.0 else "shoved_left"
	if p.scenario_index >= 0:
		_scenario_used.erase(p.scenario_index)
		p.scenario_index = -1
	p.detach_prop()
	p.state = AmbientPed.SHOVED
	p.state_t = 0.0
	p.play("shove", "reaction@shove", c, 0.1, true)
	p.shove_motion = pn * AmbientPed._speeds.get("reaction@shove/" + c, 0.5)
	p.away_dir = pn
	p.player.speed_scale = 1.0

func _wait(p: AmbientPed, dt: float) -> void:
	var key := p.cross_key
	if _may_cross(key):
		p.state = AmbientPed.CROSS
		p.play("loco", "", "walk", 0.3)
		return
	p.play("loco", "", "idle", 0.4)
	# face the road
	var d := data.walk_pos[p.node_next] - p.global_position
	p.rotation.y = lerp_angle(p.rotation.y, atan2(-d.x, -d.z), clampf(dt * 3.0, 0.0, 1.0))

func _may_cross(key: Vector2i) -> bool:
	var c: Dictionary = data.crossing_of.get(key, {})
	if c.is_empty() or bool(c.get("nowait", false)):
		return true
	var li := int(c.get("light", -1))
	if li < 0 or lights == null:
		return true
	return lights.peds_may_cross(li, c["axis"])

func _walk(p: AmbientPed, dt: float) -> void:
	if p.node_next < 0:
		p.node_next = _next_node(p, p.node_cur, p.node_prev)
		if p.node_next < 0:
			p.play("loco", "", "idle", 0.3)
			return
	var target := data.walk_pos[p.node_next]
	var seg := target - data.walk_pos[p.node_cur]
	seg.y = 0.0
	var side := Vector3.ZERO
	if seg.length() > 0.1:
		side = seg.normalized().cross(Vector3.UP) * clampf(p.lateral, -data.walk_ext[p.node_next], data.walk_ext[p.node_next])
	var aim := target + side
	var to := aim - p.global_position
	to.y = 0.0
	if to.length() < 1.2:
		# arrived: pick the next node; a crossing ahead waits for its light
		p.node_prev = p.node_cur
		p.node_cur = p.node_next
		if p.recent.has(p.node_cur):
			p.loops += 1
			if p.loops >= LOOP_LEAVE and not _old_wander and not _in_view(p.global_position):
				p.gone = true   # lapping a small loop: it leaves while unseen (released by the despawn pass)
		p.recent.append(p.node_cur)
		if p.recent.size() > RECENT_N:
			p.recent.remove_at(0)
		p.node_next = _next_node(p, p.node_cur, p.node_prev)
		if p.state == AmbientPed.CROSS and not data.crossing_of.has(Vector2i(mini(p.node_prev, p.node_cur), maxi(p.node_prev, p.node_cur))):
			p.state = AmbientPed.WANDER
		if p.node_next >= 0:
			var key := Vector2i(mini(p.node_cur, p.node_next), maxi(p.node_cur, p.node_next))
			if data.crossing_of.has(key):
				p.cross_key = key
				p.state = AmbientPed.WAIT if not _may_cross(key) else AmbientPed.CROSS
		return
	var dir := to.normalized()
	# keep apart from other peds (simple separation; positions cached per frame)
	var here := p.global_position
	for k in _pos.size():
		if k == _cur:
			continue
		var r := here - _pos[k]
		r.y = 0.0
		var l2 := r.length_squared()
		if l2 < 0.81 and l2 > 0.0001 and peds[k].state != AmbientPed.DRIVER:
			var l := sqrt(l2)
			dir += r / l * (0.9 - l) * 1.5
	if player_node:
		var r2 := p.global_position - player_node.global_position
		r2.y = 0.0
		if r2.length() < 1.6 and r2.length() > 0.01:
			dir += r2.normalized() * (1.6 - r2.length()) * 0.8
	dir.y = 0.0
	dir = dir.normalized()
	var yaw := atan2(-dir.x, -dir.z)
	p.rotation.y = lerp_angle(p.rotation.y, yaw, clampf(dt * 5.0, 0.0, 1.0))
	p.global_position += -p.global_basis.z * p.walk_speed * dt
	p.play("loco", "", "walk", 0.3)
	_snap_height(p)

## Height between the current and next walk nodes (navmesh surface). A ped more than OFF_NODE_M off that segment
## (walking away from the player, fleeing, a fighter: their own headings, not the network's) stands on the collision
## floor instead (AmbientPed.snap_to_ground); the segment's height there was another surface's (the 10-20 21:05 video:
## attackers sunk to their chests in a country road). Without a floor under it (beyond the streamed collision) it
## keeps its height rather than taking a far node's.
const OFF_NODE_M := 1.5
const GROUND_STEP_M := 0.35
func _snap_height(p: AmbientPed) -> void:
	if p.node_cur < 0 or p.node_cur >= data.walk_pos.size():
		_ground_off_network(p, NAN)
		return
	var a := data.walk_pos[p.node_cur]
	var b := data.walk_pos[p.node_next] if p.node_next >= 0 and p.node_next < data.walk_pos.size() else a
	var ab := Vector2(b.x - a.x, b.z - a.z)
	var here := Vector2(p.global_position.x, p.global_position.z)
	var t := 0.0
	if ab.length_squared() > 0.01:
		t = clampf((here - Vector2(a.x, a.z)).dot(ab) / ab.length_squared(), 0.0, 1.0)
	var y := lerpf(a.y, b.y, t)
	# (a wanderer's own lane across a wide path, walk_ext, is still on it)
	var ext := data.walk_ext[p.node_next] if p.node_next >= 0 and p.node_next < data.walk_ext.size() else 0.0
	if here.distance_to(Vector2(a.x, a.z) + ab * t) > OFF_NODE_M + absf(ext):
		_ground_off_network(p, y)
		return
	p.global_position.y = y

## One floor ray per GROUND_STEP_M travelled (a crowd fleeing a gunshot is dozens of peds).
func _ground_off_network(p: AmbientPed, hint_y: float) -> void:
	var here := p.global_position
	if Vector2(p.ground_at.x - here.x, p.ground_at.z - here.z).length() > GROUND_STEP_M or absf(p.ground_at.y - here.y) > 0.01:
		p.snap_to_ground(hint_y)
		p.ground_at = p.global_position

## Peds on the road (crossing or standing) within a corridor: cars yield.
func blocking(from: Vector3, dir: Vector3, length: float, half_width: float) -> bool:
	for p in peds:
		if not is_instance_valid(p) or p.state == AmbientPed.DRIVER or not p.visible:
			continue
		var r := p.global_position - from
		var f := r.dot(dir)
		if f < 0.0 or f > length:
			continue
		if absf(r.dot(dir.cross(Vector3.UP))) < half_width and absf(r.y) < 3.0:
			return true
	return false

func counts() -> Dictionary:
	var c := {"wander": 0, "scenario": 0, "driver": 0, "waiting": 0, "crossing": 0, "animal": 0, "lod0": 0, "lod1": 0, "lod2": 0}
	for p in peds:
		if not is_instance_valid(p):
			continue
		match p.state:
			AmbientAnimals.ANIMAL: c["animal"] += 1
			AmbientPed.SCENARIO: c["scenario"] += 1
			AmbientPed.DRIVER: c["driver"] += 1
			AmbientPed.WAIT: c["waiting"] += 1
			AmbientPed.CROSS: c["crossing"] += 1
			_: c["wander"] += 1
		c["lod%d" % p.lod] += 1
	return c
