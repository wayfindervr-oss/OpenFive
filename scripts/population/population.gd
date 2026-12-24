class_name Population
extends Node3D
## Ambient peds and traffic (roadmap step 5) on the Quest world.
##   var pop := Population.new(); pop.world = quest_world; pop.player = player; add_child(pop)
## Arguments: `--population` (main.gd patch: scripts/population/proposals/main_population.patch),
## `--no-peds`, `--no-traffic`, `--pop-density=<x>` (scales the schedule's
## numbers), `--pop-area=<legion|grove>` (else the exported area nearest the
## camera; switching areas on fast travel).
##
## Data: gamedata/population (converter/population.py export). The game hour
## comes from the world's weather clock (quest_weather.gd) when present.

var world: Node            ## QuestWorld (optional: hour, holding state)
var player: Node3D         ## the player rig (bumps, cars stop for it)
var camera: Camera3D       ## defaults to the viewport camera
var area := ""
var data: PopData
var lights: TrafficLights
var peds: PedPopulation
var traffic: TrafficPopulation
var airsea: AmbientAirSea     ## ambient boats / aircraft on the scenario routes (scripts/vehicles/ambient_air_sea.gd)
var lamps: TrafficLamps
## draw the traffic-light lamps here (off when the world has its own WorldTrafficLamps)
var create_lamps := true
var enable_peds := true
var enable_traffic := true
var density := 1.0
var hour_override := -1.0
## captures run the population while the world streams (else it waits for the loading screen)
var run_while_loading := false
var _forced_area := ""
var _check_t := 0.0
## vehicles hitting peds (world physics round, scripts/physics/ped_impacts.gd; QC_RUNOVER=0: off)
var impacts: PedImpacts

## the Very Low / Low presets' peds and traffic (scripts/core/quality.gd) when no `--pop-density=` is given
const PRESET_DENSITY := Quality.POP_DENSITY   # (the table: scripts/core/quality.gd)

func _ready() -> void:
	var args := OS.get_cmdline_user_args() + _file_args()
	density = float(PRESET_DENSITY.get(str(Engine.get_meta("quality", "ultra")), density))
	for a in args:
		if a == "--no-peds":
			enable_peds = false
		elif a == "--no-traffic":
			enable_traffic = false
		elif a.begins_with("--pop-density="):
			density = LaunchGuard.num(PackedStringArray([a]), "--pop-density=", 1.0, 0.0, 2.0)
		elif a.begins_with("--pop-area="):
			_forced_area = a.trim_prefix("--pop-area=")
	if enable_traffic and OS.get_environment("QC_AIRSEA") != "0":
		airsea = AmbientAirSea.new()
		airsea.name = "AmbientAirSea"
		add_child(airsea)
	if enable_peds and OS.get_environment("QC_RUNOVER") != "0":
		impacts = PedImpacts.new()
		impacts.name = "PedImpacts"
		add_child(impacts)

## The headset's argument file (as quest_world.gd reads it; not preloaded here
## so the population also runs without the world, e.g. in headless tests).
static func _file_args() -> PackedStringArray:
	return LaunchGuard.file_args()

func _hour() -> float:
	if hour_override >= 0.0:
		return hour_override
	if world and "weather" in world and world.weather != null and world.weather.has_method("hour"):
		return float(world.weather.hour())
	return 14.0

func _cam_pos() -> Vector3:
	var c := camera if camera else get_viewport().get_camera_3d()
	return c.global_position if c else Vector3.ZERO

## Loads an area's data and (re)builds the managers (synchronously: tests and captures; the running game
## goes through _request_area, which reads the area on a worker thread).
func load_area(name: String) -> bool:
	if name == area and data != null:
		return true
	if name.is_empty():
		clear()
		return false
	var d := PopData.new()
	if not d.load_area(name):
		clear()
		return false
	return _use_area(name, d)

## The area's file read and parsed on a worker (the legion area's JSON: 80-130 ms on the desktop proxy, on
## the main thread at every area boundary), then _use_area on the main thread.
var _area_task := -1
var _area_pending := ""
var _area_data: PopData

func _request_area(name: String) -> void:
	if _area_task >= 0:
		return   # one at a time; the next check asks again
	_area_pending = name
	_area_data = PopData.new()
	var d := _area_data
	_area_task = LoaderWatch.add_task(func() -> void: d.load_area(name), false, "population area")

func _poll_area() -> void:
	if _area_task < 0 or not WorkerThreadPool.is_task_completed(_area_task):
		return
	FrameProbe.wait_task(_area_task, "population")
	_area_task = -1
	var d := _area_data
	_area_data = null
	if d != null and not d.area.is_empty() and _area_pending != area:
		_use_area(_area_pending, d)
	elif d != null and d.area.is_empty():
		push_warning("population: area %s did not load" % _area_pending)

func _exit_tree() -> void:
	if _area_task >= 0:
		FrameProbe.wait_task(_area_task, "population")
		_area_task = -1
	if _tile_task >= 0:
		FrameProbe.wait_task(_tile_task, "population")
		_tile_task = -1
	_release_wait.clear()
	for t in _release_tasks:
		FrameProbe.wait_task(t, "population")
	_release_tasks.clear()

## Perf round 10: an island-tile reset keeps the managers (PedPopulation.rebase / TrafficPopulation.rebase):
## QC_POP_REBASE=0 rebuilds them as before.
static var REBASE := OS.get_environment("QC_POP_REBASE") != "0"

func _use_area(name: String, d: PopData, p_lights: TrafficLights = null) -> bool:
	if REBASE and name == "tiles" and area == "tiles" and peds != null and (traffic != null or not enable_traffic):
		return _rebase(d, p_lights)
	var t0 := Time.get_ticks_msec()
	var tu := Time.get_ticks_usec()
	# the cars already built go to the next area's traffic
	var cars := traffic.hand_over_pool() if traffic != null else {}
	tu = _probe("pop.use_area.handover", tu)
	# (the old data and lights released on a worker, as at a tile merge: freed in the frame's flush they were 40-160 ms)
	if data != null:
		_release_on_worker([data, lights])
	clear()
	tu = _probe("pop.use_area.clear", tu)
	data = d
	area = name
	lights = p_lights if p_lights != null else TrafficLights.new().setup(data)
	# in the game world the phases follow the engine clock (WorldTrafficLamps draws
	# the lamps with its own TrafficLights of the same clock); a test drives them
	lights.use_clock = world != null
	if create_lamps:
		lamps = TrafficLamps.new()
		lamps.name = "TrafficLamps"
		lamps.setup(data, lights)
		add_child(lamps)
	tu = _probe("pop.use_area.lamps", tu)
	peds = PedPopulation.new()
	peds.name = "Peds"
	peds.ambient = enable_peds
	peds.setup(data, lights, 11)
	peds.density = density
	peds.stage_on = world != null   # (play-session hitches 11-10 night: new peds built over frames, in the game's world)
	peds.player_node = player
	peds.camera = camera
	add_child(peds)
	tu = _probe("pop.use_area.peds", tu)
	if enable_traffic:
		traffic = TrafficPopulation.new()
		traffic.name = "Traffic"
		var tt := tu
		traffic.setup(data, lights, peds, 23)
		traffic.player_node = player
		traffic.camera = camera
		tu = _probe("pop.use_area.traffic.setup", tu)
		add_child(traffic)
		traffic.adopt_pool(cars)
		tu = _probe("pop.use_area.traffic.adopt", tu)
		traffic.preload_pool()
		tu = _probe("pop.use_area.traffic.preload", tu)
		var cor := TrafficCoronas.new()
		cor.name = "Coronas"
		cor.traffic = traffic
		traffic.add_child(cor)
		# main-thread round 2 (11-10): the cars' drive step runs on the traffic's thread while the frame goes on
		# (TrafficPopulation.update / finish_frame); the TrafficJoin node takes it back late in the frame, after the
		# default-priority nodes and before the ones that place things by the cars (the body at 100, the vehicles'
		# light field at 1000). The coronas, placed in world space from the cars, follow the join. Not with the AI per
		# tick, nor in a run that steps the traffic itself (tests: async_on stays off).
		if async_traffic and not TRAFFIC_PER_TICK and not TrafficPopulation.OLD_ASYNC:
			traffic.async_on = true
			cor.process_priority = TRAFFIC_JOIN_PRIORITY + 1
			if _join == null:
				_join = TrafficJoin.new()
				_join.name = "TrafficJoin"
				_join.pop = self
				_join.process_priority = TRAFFIC_JOIN_PRIORITY
				add_child(_join)
		_probe("pop.use_area.traffic", tt)
	print("[population] area %s (schedule %s): %d lanes, %d lights, %d walk nodes, %d scenario points, loaded in %d ms" % [
		name, data.schedule_name, data.lane_from.size(), data.lights.size(), data.walk_pos.size(), data.scenarios.size(),
		Time.get_ticks_msec() - t0])
	return true

func _rebase(d: PopData, p_lights: TrafficLights) -> bool:
	var t0 := Time.get_ticks_usec()
	var tu := t0
	_release_on_worker([data, lights])
	data = d
	lights = p_lights if p_lights != null else TrafficLights.new().setup(data)
	lights.use_clock = world != null
	if traffic != null:
		traffic.rebase(data, lights, peds)   # (its drivers back to peds first)
	tu = _probe("pop.use_area.traffic", tu)
	peds.rebase(data, lights)
	tu = _probe("pop.use_area.peds", tu)
	if create_lamps:
		if lamps != null:
			lamps.queue_free()
		lamps = TrafficLamps.new()
		lamps.name = "TrafficLamps"
		lamps.setup(data, lights)
		add_child(lamps)
		_probe("pop.use_area.lamps", tu)
	print("[population] tiles rebased (schedule %s): %d lanes, %d lights, %d walk nodes, %d scenario points, %.1f ms; kept %d cars, %d peds" % [
		data.schedule_name, data.lane_from.size(), data.lights.size(), data.walk_pos.size(), data.scenarios.size(),
		(Time.get_ticks_usec() - t0) / 1000.0, traffic.rebase_kept if traffic != null else 0, peds.rebase_kept])
	return true

## Perf round 10: frees a detached / dormant subtree a few nodes at a time (deepest last child first) within
## `budget_us`; true once `n` itself is freed. A pooled car freed whole was 10-20 ms of one frame on the desktop proxy
## (its model's meshes, skeleton, materials and audio nodes in one go).
static func free_piecewise(n: Node, budget_us: int) -> bool:
	var t0 := Time.get_ticks_usec()
	while is_instance_valid(n):
		var leaf := n
		while leaf.get_child_count() > 0:
			leaf = leaf.get_child(leaf.get_child_count() - 1)
		var done := leaf == n
		leaf.free()
		if done:
			return true
		if Time.get_ticks_usec() - t0 > budget_us:
			return false
	return true

## FrameProbe section from `since` (usec) to now; returns now.
static func _probe(section: String, since: int) -> int:
	var now := Time.get_ticks_usec()
	FrameProbe.add(section, now - since)
	return now

func clear() -> void:
	# (their data / lights references dropped now: the last one then is the worker's box, _use_area)
	for n in [lamps, traffic, peds]:
		if n != null:
			n.process_mode = Node.PROCESS_MODE_DISABLED   # (freed at the end of the frame; nothing reads them now)
			for k in ["data", "lights"]:
				if k in n:
					n.set(k, null)
	if lamps:
		lamps.queue_free()
		lamps = null
	if traffic:
		traffic.queue_free()
		traffic = null
	if peds:
		# stability round 7: its peds (40-60, pooled and out) freed one per frame (_free_old_peds), not all in the
		# frame's flush (75-160 ms on the desktop proxy at every island-tile reset; reparenting them to the next
		# PedPopulation cost 100 ms)
		peds.visible = false
		peds.name = "PedsOld%d" % Time.get_ticks_msec()   # (the new one is "Peds": CombatHits / PedReactions find it by name)
		_old_peds.append(peds)
		peds = null
	data = null
	lights = null
	area = ""

var _old_peds: Array = []

func _free_old_peds() -> void:
	while not _old_peds.is_empty():
		var n: Node = _old_peds[0]
		if not is_instance_valid(n):
			_old_peds.pop_front()
			continue
		if n.get_child_count() > 0:
			n.get_child(n.get_child_count() - 1).free()
		else:
			n.free()
			_old_peds.pop_front()
		return

## (main-thread round 2) the traffic's drive step beside the main thread: on in the game, off for a Population a test
## or a capture steps by hand (set before the area is loaded)
var async_traffic := true
const TRAFFIC_JOIN_PRIORITY := 90
var _join: TrafficJoin

## Takes the traffic's step back late in the frame (TrafficPopulation.finish_frame).
class TrafficJoin extends Node:
	var pop: Population
	func _process(_dt: float) -> void:
		if pop != null and pop.traffic != null:
			var t0 := Time.get_ticks_usec()
			# (play-session hitches 11-10 night: asked for, not waited for; TrafficPopulation.join_frame)
			pop.traffic.join_frame()
			FrameProbe.add("population.traffic_join", Time.get_ticks_usec() - t0)

func _process(dt: float) -> void:
	# (play-session hitches 11-10 night) grown tiles that landed while the traffic's step was out are swapped in here,
	# before the frame's step starts (_poll_tiles)
	if _tiles_wait and (traffic == null or traffic.join_frame(0, true)):
		_tiles_wait = false
		_poll_tiles()
	# (counted as "population.physics", as when it ran in the ticks: the perf log's columns stay comparable)
	_traffic_frame()
	_airsea_frame()
	var t0 := Time.get_ticks_usec()
	_free_old_peds()
	if not _release_wait.is_empty():
		_release_step()   # (stall frames 11-11: the old data to a worker once the managers have let go of it)
	_process_body(dt)
	FrameProbe.add("population", Time.get_ticks_usec() - t0)

# -- island tiles (PopData.with_tiles) -------------------------------------------------
## With the island's tiles exported (population.json "tiles"), the population runs everywhere: the tiles
## within TILE_LOAD_R of the camera, and of where the camera will be in TILE_AHEAD_S at its speed, are added
## to the data on a worker thread and swapped in (peds and cars keep going); the schedule follows the
## popzone box under the camera (the game's zone at the player). Past TILE_MAX loaded tiles the data starts
## over from the tiles around the camera (the one place the population is rebuilt).
const TILE_LOAD_R := 350.0
const TILE_AHEAD_S := 8.0
const TILE_MAX := 36
var tile_mode := false
var _tile_task := -1
var _tile_data: PopData
var _tile_lights: TrafficLights
var _tile_fresh := false
var _cam_prev := Vector3.INF
var _cam_vel := Vector3.ZERO

func _tiles_wanted(cam: Vector3) -> Array:
	var want := PopData.tiles_near(cam, TILE_LOAD_R)
	if _cam_vel.length() > 3.0:
		for n in PopData.tiles_near(cam + _cam_vel * TILE_AHEAD_S, TILE_LOAD_R * 0.6):
			if not want.has(n):
				want.append(n)
	return want

func _request_tiles(cam: Vector3) -> void:
	if _tile_task >= 0:
		return
	var want := _tiles_wanted(cam)
	var fresh := data == null or area != "tiles" or data.tiles_loaded.size() + want.size() > TILE_MAX
	var missing: Array = []
	for n in want:
		if fresh or not data.tiles_loaded.has(n):
			missing.append(n)
	if missing.is_empty():
		return
	var base: PopData = PopData.new() if fresh else data
	var old_lights: TrafficLights = null if fresh else lights
	_tile_fresh = fresh
	_tile_data = null
	_tile_lights = null
	var self_ref := self
	_tile_task = LoaderWatch.add_task(func() -> void:
		var d := base.with_tiles(missing)
		var l := old_lights.extended(d) if old_lights != null else TrafficLights.new().setup(d)
		self_ref._tile_data = d
		self_ref._tile_lights = l, false, "population tiles")

var _tiles_wait := false

func _poll_tiles() -> void:
	if _tile_task < 0 or not WorkerThreadPool.is_task_completed(_tile_task):
		return
	# (play-session hitches 11-10 night) the traffic's step reads the data: the swap needs it back. It was waited for
	# here, in the frame's first millisecond after its start (every tile that landed: the whole step's time on the main
	# thread, and a stalled step's stall). Now the swap waits for the next frame's start (_process), where the step is
	# in, unless it has ended already. QC_OLD_TRAFFIC_JOIN_WAIT=1: waited for here, as before.
	if traffic != null and not _tile_fresh and data != null and not TrafficPopulation.OLD_JOIN_WAIT and not traffic.join_frame(0, true):
		_tiles_wait = true
		return
	FrameProbe.wait_task(_tile_task, "population")
	_tile_task = -1
	var d := _tile_data
	var l := _tile_lights
	_tile_data = null
	_tile_lights = null
	if d == null:
		return
	d.schedule_name = d.schedule_at(_cam_pos()) if not d.schedule_at(_cam_pos()).is_empty() else d.schedule_name
	if _tile_fresh or data == null:
		var tu := Time.get_ticks_usec()
		_use_area("tiles", d, l)
		FrameProbe.add("pop.use_area", Time.get_ticks_usec() - tu)
		return
	# the grown data: same indices, more of them
	var t0 := Time.get_ticks_usec()
	# perf round 2: the previous data and lights (their copied arrays and dictionaries) are released on a
	# worker: freed here they were the 30 ms "population.area" frames of the freeway drive
	var old := [data, lights]
	data = d
	lights = l
	lights.use_clock = world != null
	if peds:
		peds.data = d
		peds.lights = l
		peds.refresh_candidates(true)   # (the grown data: the packed scenario positions kept, freeway main thread 11-12)
	if traffic:
		traffic.finish_frame()   # (its step reads the data: taken back before the swap)
		traffic.data = d
		traffic.lights = l
		var te := Time.get_ticks_usec()
		traffic.extend_pool()
		FrameProbe.add("pop.extend", Time.get_ticks_usec() - te)
	_release_on_worker(old)
	FrameProbe.add("population.area", Time.get_ticks_usec() - t0)

var _release_tasks: Array = []

## Stall frames (11-11): the old data and lights are handed to the worker RELEASE_AFTER_FRAMES frames after they
## were replaced. The worker's task starts within a fraction of a millisecond; handed over at once, as before, it
## emptied its box while the managers still held the old data (a tile reset hands it over before
## TrafficPopulation.rebase / PedPopulation.rebase let go of it, an area change before clear() and before the old
## nodes are freed at the frame's end), so the last reference went on the main thread after all and the data was
## freed there: the jet's `pop.use_area.peds` frame (50-53 of an 88-110 ms frame on the desktop when the city's
## tiles come back, 62 of 163 ms on the headset). Now the box waits in _release_wait and _release_step (once a
## frame) hands it over when the managers and the frame's freed nodes have let go: the box then holds the last
## references and the frees are the worker's. Something that keeps the old data longer still frees it where it
## lets go, as before. QC_OLD_POP_RELEASE=1: handed over at once, as before.
static var OLD_POP_RELEASE := OS.get_environment("QC_OLD_POP_RELEASE") == "1"
const RELEASE_AFTER_FRAMES := 3
var _release_wait: Array = []   ## [[box, frames waited]]
var release_handed := 0         ## (tests, measurement) boxes handed to a worker after their wait

## Drops the last references in `box` on a worker thread (the frees happen there); finished tasks are
## collected here.
func _release_on_worker(box: Array) -> void:
	if OLD_POP_RELEASE:
		_release_now(box)
	else:
		_release_wait.append([box, 0])

func _release_now(box: Array) -> void:
	for i in range(_release_tasks.size() - 1, -1, -1):
		if WorkerThreadPool.is_task_completed(_release_tasks[i]):
			FrameProbe.wait_task(_release_tasks[i], "population")
			_release_tasks.remove_at(i)
	_release_tasks.append(LoaderWatch.add_task(func() -> void: box.clear(), false, "population release"))

## Once a frame: the boxes that have waited RELEASE_AFTER_FRAMES go to a worker.
func _release_step() -> void:
	for i in range(_release_wait.size() - 1, -1, -1):
		var e: Array = _release_wait[i]
		e[1] = int(e[1]) + 1
		if int(e[1]) >= RELEASE_AFTER_FRAMES:
			release_handed += 1
			_release_wait.remove_at(i)
			_release_now(e[0])

func _process_body(dt: float) -> void:
	if not PopData.exists():
		return
	var cam := _cam_pos()
	if dt > 0.0:
		if _cam_prev != Vector3.INF and _cam_prev.distance_to(cam) < 200.0:
			_cam_vel = _cam_vel.lerp((cam - _cam_prev) / dt, clampf(dt * 2.0, 0.0, 1.0))
		_cam_prev = cam
	# (QC_POP_AREAS=1: the five named areas only, as before the tiles)
	tile_mode = _forced_area.is_empty() and PopData.tiles_exist() and not OS.has_environment("QC_POP_AREAS")
	if tile_mode:
		_check_t -= dt
		if _check_t <= 0.0:
			_check_t = 1.0
			var ta := Time.get_ticks_usec()
			_request_tiles(cam)
			FrameProbe.add("pop.request", Time.get_ticks_usec() - ta)
			if data != null and area == "tiles":
				var s := data.schedule_at(cam)
				if not s.is_empty() and s != data.schedule_name:
					data.schedule_name = s
					if traffic:
						var te := Time.get_ticks_usec()
						traffic.extend_pool()
						FrameProbe.add("pop.extend", Time.get_ticks_usec() - te)
			FrameProbe.add("population.area", Time.get_ticks_usec() - ta)
		_poll_tiles()
	else:
		_process_areas(dt)
	_process_run(dt)

func _process_areas(dt: float) -> void:
	_check_t -= dt
	if _check_t <= 0.0:
		_check_t = 1.0
		var want := _forced_area if not _forced_area.is_empty() else PopData.area_for(_cam_pos())
		# out of every area's reach: the last area stays (its peds and cars despawn by distance and come back
		# with the player), no unload and reload at each boundary crossing
		if want != area and not want.is_empty():
			var ta := Time.get_ticks_usec()
			_request_area(want)
			FrameProbe.add("population.area", Time.get_ticks_usec() - ta)
	var tpa := Time.get_ticks_usec()
	_poll_area()
	FrameProbe.add("population.area", Time.get_ticks_usec() - tpa)

func _process_run(dt: float) -> void:
	if data == null:
		return
	# nothing moves while the world is still loading under the loading screen; the outfits the preloader
	# finished are committed meanwhile (one per frame), so fewer are left for the first minutes of play
	if world and "loaded" in world and not world.loaded and not run_while_loading:
		if peds and enable_peds:
			peds._commit_preloads()
			peds.prebuild_step()
		return
	var h := _hour()
	if lamps:
		lamps.night = h >= 20.0 or h < 6.0
	if peds and enable_peds:
		peds.hour = h
		peds.camera = camera
		# animals round: the types that keep out of the rain (CScenarioConditionRaining False); INFERRED threshold
		peds.raining = world != null and "weather" in world and world.weather != null and "rain" in world.weather \
			and float(world.weather.rain) > 0.1
		# seated in a vehicle (quest_world.guard_paused, vehicle_driver.gd): no ped
		# capsules (the car would hit immovable bodies); the cars' hits on peds are
		# PedImpacts' (scripts/physics/ped_impacts.gd: run-overs, dives, ragdolls)
		peds.player_on_foot = not (world != null and "guard_paused" in world and world.guard_paused)
		if impacts != null:
			impacts.peds = peds
			impacts.camera = camera
		var tpu := Time.get_ticks_usec()
		peds.update(dt)
		FrameProbe.add("population.peds", Time.get_ticks_usec() - tpu)

func _physics_process(dt: float) -> void:
	var t0 := Time.get_ticks_usec()
	_physics_process_body(dt)
	FrameProbe.add("population.physics", Time.get_ticks_usec() - t0)

## Perf round 72 on High (10), approved 10-30: the traffic AI steps once a frame, as the game's own simulation does,
## instead of once per physics tick (at <= 36 fps two ticks a frame ran the whole AI twice). It steps by the simulated
## time the frame's ticks advanced (`_traffic_dt`, the sum of their dt), not the frame's wall time: below 36 fps the
## physics world runs slower than real time (max_physics_steps), and the rail cars must move with it, not ahead of
## the player's car. A frame with no tick (above 72 fps) steps nothing, as before. It runs in _process, after the
## frame's ticks (Godot runs physics before process), so the rail cars stand where the next tick and the draw read
## them. Physics cars (near the player, struck) keep their bodies' per-tick integration; only their AI inputs
## (throttle / steer / brake) are set once a frame. QC_TRAFFIC_PER_TICK=1: per tick, as before.
static var TRAFFIC_PER_TICK := OS.get_environment("QC_TRAFFIC_PER_TICK") == "1"
var _traffic_dt := 0.0
var traffic_steps := 0    ## (measurement) traffic.update calls
var traffic_ticks := 0    ## (measurement) physics ticks they covered

## (_process, before the population's own frame work) the frame's one traffic step over its ticks' time
func _traffic_frame() -> void:
	if TRAFFIC_PER_TICK or _traffic_dt <= 0.0:
		return
	var sim := _traffic_dt
	_traffic_dt = 0.0
	if data == null or traffic == null or not traffic.can_process():
		return
	var t0 := Time.get_ticks_usec()
	_traffic_step(sim)
	FrameProbe.add("population.physics", Time.get_ticks_usec() - t0)

func _traffic_step(dt: float) -> void:
	traffic.loading = world != null and "loaded" in world and not world.loaded
	traffic.hour = _hour()
	traffic.camera = camera
	var ttu := Time.get_ticks_usec()
	traffic.update(dt)
	traffic_steps += 1
	FrameProbe.add("population.traffic", Time.get_ticks_usec() - ttu)

func _physics_process_body(dt: float) -> void:
	if data == null:
		return
	lights.advance(dt)
	if traffic and traffic.can_process():
		traffic_ticks += 1
		if TRAFFIC_PER_TICK:
			_traffic_step(dt)
		else:
			_traffic_dt += dt
	if airsea and not (world != null and "loaded" in world and not world.loaded):
		if OLD_AIRSEA_TICK:
			_airsea_step(dt)
		else:
			_airsea_dt += dt

## Drive round 2 (user OK 11-08): the ambient aircraft and boats step once a frame over the frame's ticks' time (as the
## traffic AI, perf round 72 (10)), in _process after the ticks, instead of once per physics tick. QC_OLD_AIRSEA_TICK=1:
## per tick, as before.
static var OLD_AIRSEA_TICK := OS.get_environment("QC_OLD_AIRSEA_TICK") == "1"
var _airsea_dt := 0.0

func _airsea_step(dt: float) -> void:
	airsea.hour = _hour()
	airsea.camera = camera
	airsea.player_node = player
	airsea.peds = peds   # (boats round 11-04: the boats' drivers)
	# (taken slots 11-15: each side's spawn spot must be clear of the other's vehicles; a helipad is both a car
	# generator and a scenario point)
	airsea.traffic = traffic
	if traffic:
		traffic.airsea = airsea
	var tau := Time.get_ticks_usec()
	airsea.update(dt)
	FrameProbe.add("population.airsea", Time.get_ticks_usec() - tau)

func _airsea_frame() -> void:
	if OLD_AIRSEA_TICK or _airsea_dt <= 0.0:
		return
	var sim := _airsea_dt
	_airsea_dt = 0.0
	if airsea == null or data == null or (world != null and "loaded" in world and not world.loaded):
		return
	_airsea_step(sim)

func stats() -> Dictionary:
	var s := {"area": area, "hour": _hour()}
	if airsea:
		s["airsea"] = airsea.counts()
	if peds:
		s["peds"] = peds.counts()
		s["peds_spawned"] = peds.spawned_total
		s["bumps"] = peds.bumps
		s["ped_anim_updates_per_frame"] = snappedf(float(peds.advances) / maxi(peds.frames, 1), 0.01)
	if traffic:
		s["traffic"] = traffic.counts()
		s["cars_spawned"] = traffic.spawned_total
		s["to_physics"] = traffic.to_physics
	if lights:
		s["lights"] = lights.states_summary()
	if lamps:
		s["lamps"] = lamps.lamp_count()
	return s

## Shows / hides everything the population draws (frame-cost measurement).
func set_shown(on: bool) -> void:
	if peds:
		peds.visible = on
	if traffic:
		traffic.visible = on
