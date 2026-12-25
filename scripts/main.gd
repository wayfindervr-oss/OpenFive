extends Node3D
## Root of the game. Assembles world, player and systems, then hands off to
## a capture script if one was requested on the command line.

const SPAWN := Vector3(0, 0.1, 0)

var player: Player
var audio: GtaAudio
## story scripts running (the start picker's STORY MODE or `--scripts`)
var story_mode := false

## Graphics preset, `--quality=very_low|low|normal|high|very_high|ultra` (the pause menu's Graphics Preset
## levels; command line or questcity_args.txt; default normal on the headset, ultra on the desktop; the names
## before 10-28 and their migration: scripts/core/quality.gd OLD_NAMES). "ultra" is the full fidelity
## settings. Peds and traffic counts are the same from Normal up.
##   normal:    no sun shadows, no light volumes, no ambient particle effects, open radii
##              x0.3 (level 1 x0.35), HD drawable-LOD distances x0.4, LOD distances to
##              the entities' positions, far rings to 6 km, world textures from 512 px
##              one level down, XR render target x0.7 (user request 2026-10-09)
##   high:      open radii x0.45, HD drawable-LOD distances x0.5, LOD distances to the
##              entities' positions, far rings to 8 km, world textures from 1024 px one
##              level down, directional shadow atlas 1024, XR render target x0.8
##              perf round 3: foveation 3 dynamic, performance level sustained high
##   high (and the levels below normal) also turn on Application SpaceWarp (scripts/core/space_warp.gd):
##              rendered at 36 Hz, the runtime synthesizes the other 36 frames;
##   normal and high light the opaque, blend and terrain map shaders per vertex
##              (quest_world.gd _apply_quality_shading; `--pixel-lighting` off)
##   very_high: open radii x0.9, far 12 km, shadow atlas 2048, render target x0.9
## (streaming and textures: Quality.STREAM). Every cut uses the
## game's own coarser LOD meshes and texture mip levels.
static var quality := ""

## (the arguments' own `--quality=` is read per source by Quality.launch_preset: old names migrated)
static func quality_of(_args: PackedStringArray) -> String:
	return Quality.launch_preset()

func _apply_quality(args: PackedStringArray) -> void:
	quality = quality_of(args)
	Engine.set_meta("quality", quality)
	match quality:
		"normal", "low", "very_low":
			RenderingServer.directional_shadow_atlas_set_size(1024, true)
		"high":
			RenderingServer.directional_shadow_atlas_set_size(1024, true)
		"very_high":
			RenderingServer.directional_shadow_atlas_set_size(2048, true)
	# pause menu Advanced Graphics > Frame Scaling Mode (QuestPrefs `--render-scale=`)
	var mult := Quality.render_scale(quality, args)
	var xr := XRServer.primary_interface
	if xr and mult < 1.0 and "render_target_size_multiplier" in xr:
		xr.render_target_size_multiplier = mult
	print("[quality] %s: shadow atlas %s, render target x%.2f" % [quality,
		{"very_low": "off", "low": "off", "normal": "off", "high": 1024, "very_high": 2048, "ultra": "project"}[quality], mult])
	# fixed foveated rendering (the Quest's FFR; project default off): the levels up to High (Quality.FOVEATION), or
	# `--foveation=0..3` (pause menu: the Very Low / Low presets)
	var fov_level := Quality.foveation(quality, args)
	if xr and fov_level >= 0 and "foveation_level" in xr:
		xr.foveation_level = fov_level
		# perf round 3: on normal / high the level is the most the runtime may use (Meta's dynamic foveation raises it only
		# while the GPU is short of time); an explicit `--foveation=` is fixed
		var dyn := Quality.foveation_dynamic(quality, args)
		if "foveation_dynamic" in xr:
			xr.foveation_dynamic = dyn
		print("[quality] %s: foveation level %d%s" % [quality, fov_level, " (dynamic)" if dyn else ""])
	# GPU round 11-04: the foveation map is bound only with vrs_mode XR (`--vrs-xr`, off by default: Quality.apply_vrs)
	Quality.apply_vrs(get_viewport(), quality, args)
	Quality.apply_gpu_experiment(args)   # (`--gpu-exp=`: measurements only)
	# perf round 7: `--upscaler=bilinear|fsr` `--upscale-scale=` (off by default; scripts/core/quality.gd)
	Quality.apply_upscaler(get_viewport(), quality, args)
	# Application SpaceWarp (scripts/core/space_warp.gd): Quality.SPACEWARP per preset
	SpaceWarp.apply(quality, args, true)
	# the headset refresh rate (72 / 60 Hz, the pause menu's Refresh Rate row: scripts/core/refresh_rate.gd)
	RefreshRate.apply(args, true)
	# Frame Pacing (off by default; --frame-lock=45 / =36, the Advanced Graphics page's row): scripts/core/frame_lock.gd
	FrameLock.apply(args)
	# perf round 3: the clock levels (XR_EXT_performance_settings). With the runtime's own scaling the 10-18 device
	# log ran the GPU at 456 MHz while GPU-bound; a sustained-high hint keeps the clocks up on the headset presets
	# (`--perf-level=0..3`: power savings, sustained low, sustained high, boost; Quality.perf_level)
	var lvl := Quality.perf_level(quality, args)
	if xr and lvl >= 0 and xr.has_method("set_gpu_level"):
		# main-thread round 3 (11-10): the two levels apart (`--cpu-level=` / `--gpu-level=`; unset: both the preset's).
		# On the Quest 3 the CPU level picks the cores too: the headset's power table gives the game cores 3-5 up to
		# CPU level 5 and only cores 4-5 at levels 6 and 7 (FORMATS "Main-thread round 3").
		var cl := Quality.cpu_level(args, lvl)
		var gl := Quality.gpu_level(args, lvl)
		xr.call("set_cpu_level", cl)
		xr.call("set_gpu_level", gl)
		print("[quality] %s: cpu / gpu performance level %d / %d" % [quality, cl, gl])
	# main-thread round 3 (11-10): the threads' list once the world is up and the main thread's time on a core /
	# runnable without one every 10 s (scripts/core/thread_tune.gd); with QC_THREAD_PRIO=1 (off by default) the main
	# thread's and the pool workers' scheduling priorities
	if ThreadTune.available():
		ThreadTune.configure(args)
		ThreadTune.apply()
		get_tree().create_timer(45.0).timeout.connect(ThreadTune.report)
		var tt := Timer.new()
		tt.name = "ThreadTuneLine"
		tt.wait_time = 10.0
		tt.autostart = true
		tt.timeout.connect(func() -> void:
			var l := ThreadTune.sched_line()
			if l != "":
				print("[threads] " + l))
		add_child(tt)
	# the pause menu's settings that override the preset at run time (scripts/ui/quest_prefs.gd:
	# FXAA, MSAA, shadow atlas and filter, audio volumes): once now, and again once the
	# environment has set its own defaults
	var prefs := QuestPrefs.get_prefs()
	prefs.apply_render(get_viewport())
	get_tree().create_timer(1.0).timeout.connect(func() -> void: prefs.apply_render(get_viewport()))

func _ready() -> void:
	# headset: at most 2 physics catch-up steps per frame (72 Hz ticks). With
	# the default 8, a slow frame runs up to 8 physics ticks the next frame,
	# which makes it slower still: the spiral that held the 10-08 build at 9 fps.
	# 3 since 10-31 (user OK): with 2 the world ran below real time under 36 fps (64 % at 23 fps,
	# test_physics_realtime; the "speed cap" the user felt); 3 keeps real time down to 24 fps. QC_PHYS_STEPS=2: before.
	if OS.has_feature("android"):
		Engine.max_physics_steps_per_frame = int(OS.get_environment("QC_PHYS_STEPS")) if OS.get_environment("QC_PHYS_STEPS") != "" else 3
	# `-- --world=quest`: the streamed Quest pack (scripts/world/quest_world.gd) instead of the placeholder; the shipped
	# app's default (StartPicker.quest_world_wanted).
	# On the headset the same arguments can come from a flag file (QuestWorld.extra_args()).
	var QuestWorld := preload("res://scripts/world/quest_world.gd")
	var args := Quality.cmdline_args() + QuestWorld.extra_args()
	for a in args:
		if a.begins_with("--capture=") and Game.capture_name.is_empty():
			Game.capture_name = a.trim_prefix("--capture=")
	# the capture node is added at the end of this frame whatever happens below (perf round 2: on the headset
	# quest_bench never printed "[bench] start": a runtime error further down this _ready ended it before the
	# capture block at its end)
	if not Game.capture_name.is_empty():
		_add_capture.call_deferred()
	_apply_quality(args)
	# the start picker (scripts/ui/start_picker.gd): free roam or story mode, before the world loads;
	# `--scripts` starts the story, `--no-picker` / captures skip it (free roam)
	var forced := StartPicker.forced_mode(args, Game.capture_name)
	if forced != "":
		_start(args, forced == "story")
		return
	var picker := StartPicker.new()
	picker.name = "StartPicker"
	add_child(picker)
	picker.chosen.connect(_on_picked.bind(picker, args), CONNECT_ONE_SHOT)

func _on_picked(story: bool, story_start: String, picker: Node, args: PackedStringArray) -> void:
	_picked.call_deferred(picker, args, story, story_start)

## The picker's choice: its rig goes before the player's is built, then the game starts (a story
## start row: as `--story-start=<mission>`).
func _picked(picker: Node, args: PackedStringArray, story: bool, story_start: String) -> void:
	if is_instance_valid(picker):
		remove_child(picker)
		picker.free()
	if story_start.begins_with("load:"):  # Continue / Load Game (scripts/save/save_game.gd)
		args = args + PackedStringArray(["--load=" + story_start.trim_prefix("load:")])
	elif story_start != "":
		args = args + PackedStringArray(["--story-start=" + story_start])
	_start(args, story)

## Builds the world, the player and the systems; `story` runs the story scripts (ScriptHost).
func _start(args: PackedStringArray, story: bool) -> void:
	story_mode = story
	Engine.set_meta("story_mode", story)
	print("[main] start: %s" % ("story mode" if story else "free roam"))
	var QuestWorld := preload("res://scripts/world/quest_world.gd")
	var quest_world: Node3D = null
	if StartPicker.quest_world_wanted(args):
		quest_world = QuestWorld.new()
		quest_world.name = "QuestWorld"
		add_child(quest_world)
	else:
		_build_environment()
		_build_placeholder_ground()
	_arm_launch_guard(quest_world)

	player = Player.new()
	player.name = "Player"
	player.position = SPAWN
	add_child(player)
	if quest_world:
		quest_world.attach_player(player)
	# combat round 1: the player's weapons (scripts/combat/player_weapons.gd); --no-weapons leaves them out
	if not ("--no-weapons" in OS.get_cmdline_user_args()):
		PlayerWeapons.attach(player)

	add_child(preload("res://scripts/core/perf_hud.gd").new())
	# audio (scripts/audio/gta_audio.gd): ambience around the listener, --radio=<station>, engines
	audio = GtaAudio.new()
	audio.name = "Audio"
	audio.listener = player.head
	add_child(audio)
	_setup_vehicles(quest_world, args)
	# traffic-light lamps (world content: the props have no lit lenses, the game lights
	# them in code): drawn with or without the population; `--no-traffic-lamps` turns them off
	var world_lamps := quest_world != null and not "--no-traffic-lamps" in args and PopData.exists()
	if world_lamps:
		var wl := WorldTrafficLamps.new()
		wl.name = "TrafficLamps"
		wl.world = quest_world
		quest_world.add_child(wl)
	# ambient peds and traffic (scripts/population/, data: converter/population.py export);
	# `--no-population` turns them off, `--no-peds` / `--no-traffic` one of them
	if quest_world and not "--no-population" in args and PopData.exists():
		var pop := Population.new()
		pop.name = "Population"
		pop.world = quest_world
		pop.player = player
		pop.create_lamps = not world_lamps
		add_child(pop)
	# world physics: breakable / movable map props (scripts/physics/breakable_props.gd); `--no-props-physics` off
	if quest_world and not "--no-props-physics" in args:
		var bp := BreakableProps.new()
		bp.name = "BreakableProps"
		quest_world.add_child(bp)
	# particle effects (scripts/fx/, data: converter/gta5/ptfx_export.py): the map's ambient entity
	# effects (fountains, steam vents, smoke, flies ...); `--no-ptfx` turns them off
	if quest_world and not "--no-ptfx" in args and not Quality.normal_or_lower(quality) and PtfxAmbient.exists():
		var amb := PtfxAmbient.new()
		amb.name = "PtfxAmbient"
		add_child(amb)
	# the game's doors (scripts/doors/): hinged physics doors, sliding / garage doors, barrier arms, locks
	if quest_world:
		var doors := DoorSystem.new()
		doors.name = "DoorSystem"
		add_child(doors)
	_setup_ui(args)
	if story:
		_setup_scripts(quest_world, args)
	else:
		# free roam runs the game's own boot (phone, cheats) with the story flow and saves held off
		FreeRoamScripts.setup(self, quest_world, args, Game.capture_name)
	# the scripts' own menu drawing (shop menus: DRAW_RECT / DRAW_SPRITE / text), story and free roam
	var sdl := ScriptDrawLayer.new()
	sdl.name = "ScriptDrawLayer"
	add_child(sdl)

	# Safety net for captures: never let a stuck capture keep Godot running.
	if not Game.capture_name.is_empty():
		var limit := float(OS.get_environment("QC_CAPTURE_TIMEOUT")) if OS.has_environment("QC_CAPTURE_TIMEOUT") else 300.0
		# (headset runs have no environment: `--capture-timeout=<s>` in questcity_args.txt, e.g. quest_bench)
		limit = LaunchGuard.num(args, "--capture-timeout=", limit, 30.0, 7200.0)
		get_tree().create_timer(limit).timeout.connect(func() -> void:
			push_error("Capture timed out after %d s" % limit)
			get_tree().quit(2))

func _add_capture() -> void:
	var path := "res://scripts/capture/%s.gd" % Game.capture_name
	print("[capture] %s (%s)" % [Game.capture_name, ResourceLoader.exists(path)])
	var script: Script = load(path) if ResourceLoader.exists(path) else null
	# A capture script that fails to parse loads as an invalid Script; quit instead of hanging.
	if script == null or not script.can_instantiate():
		push_error("Capture script missing or failed to compile: " + path)
		get_tree().quit(1)
		return
	var cap: Node = script.new()
	cap.name = "Capture"
	add_child(cap)

## Shutdown: scripts connect lambdas to RenderingServer's frame signals (FrameProbe, the launch guard, the scope).
## RenderingServer is deleted after the script languages are finished, so a lambda still connected then frees its
## GDScript through a freed mutex: SIGSEGV on quit (10-22 18:16, after the settings' restart prompt; the 10-20
## SIGABRTs "HandleUsingDestroyedMutex" were the same: GDScript::cancel_pending_functions from ~RenderingServer).
## Main leaves the tree while the scene tree is deleted, before that: drop every connection there.
## (12-24) The engine's own connections stay: its nodes undo them as they go, after Main (each one dropped here was an
## error line). The worker pool's tasks outlive the language too: LoaderWatch, "pool tasks at the quit".
func _exit_tree() -> void:
	for sig: Signal in [RenderingServer.frame_pre_draw, RenderingServer.frame_post_draw]:
		for c: Dictionary in sig.get_connections():
			var cb: Callable = c.get("callable", Callable())
			if cb.is_valid() and from_script(cb) and sig.is_connected(cb):
				sig.disconnect(cb)
	# (12-24) the OpenXR interface outlives the script language too: SpaceWarp's lambda left on session_focussed (a
	# game closed before the headset's session was focused) locked a destroyed mutex when it went.
	var xr := XRServer.find_interface("OpenXR")
	if xr != null:
		for d: Dictionary in xr.get_signal_list():
			for c: Dictionary in xr.get_signal_connection_list(d["name"]):
				var cb: Callable = c.get("callable", Callable())
				if from_script(cb) and xr.is_connected(d["name"], cb):
					xr.disconnect(d["name"], cb)
	var one_off := LoaderWatch.collect_one_off()
	print("[quit] pool tasks left: %d textures collected, %d with the reaper, jobs %s" % [one_off, TaskReaper.pending(),
		LoaderWatch.jobs_left()])

## A lambda or a script's method, not a C++ method pointer (those have no name in a release build, Class::method in a
## debug one).
static func from_script(cb: Callable) -> bool:
	var m := String(cb.get_method())
	return m != "" and not m.contains("::")

## Crash-loop guard (scripts/core/launch_guard.gd): the launch counts as good once the world has
## loaded (the loading screen fades out) and LaunchGuard.CLEAR_AFTER_FRAMES frames have been drawn.
func _arm_launch_guard(quest_world: Node3D) -> void:
	var drawn := [0]
	var count := func() -> void:
		drawn[0] += 1
		if drawn[0] >= LaunchGuard.CLEAR_AFTER_FRAMES:
			LaunchGuard.clear()
	var start_counting := func(_s: float = 0.0) -> void:
		if not RenderingServer.frame_post_draw.is_connected(count):
			RenderingServer.frame_post_draw.connect(count)
	if quest_world != null and quest_world.has_signal("world_loaded"):
		quest_world.connect("world_loaded", start_counting, CONNECT_ONE_SHOT)
	else:
		start_counting.call()

## UI (scripts/ui/): the phone on the left hand, the radar on the HUD panel, the pause
## menu map; all from the player's Scaleform movies (gamedata/ui, converter/gta5/gfx_export.py).
## Off during captures (the world references are HUD-less) unless `-- --ui`; `-- --no-ui` turns it off.
func _setup_ui(args: PackedStringArray) -> void:
	if "--no-ui" in args or not GfxLibrary.has_movie("cellphone_ifruit"):
		return
	if not Game.capture_name.is_empty() and not ("--ui" in args):
		return
	var ui := GameUi.new()
	ui.name = "GameUi"
	ui.player = player
	add_child(ui)

## Vehicles (scripts/vehicles/): `--vehicles` (or `--vehicles=tailgater,buffalo2,...`)
## parks the exported vehicles (gamedata/vehicles) in a row beside the spawn;
## the VehicleDriver lets the player get in at the driver door (A / E).
func _setup_vehicles(quest_world: Node3D, args: PackedStringArray) -> void:
	var list := PackedStringArray()
	for a in args:
		if a == "--vehicles":
			list = PackedStringArray(["tailgater", "buffalo2", "bagger", "bodhi2", "infernus"])
		elif a.begins_with("--vehicles="):
			list = a.trim_prefix("--vehicles=").split(",", false)
	# ambient trains (scripts/vehicles/train_traffic.gd) on the Quest world, from
	# gamedata/vehicles/trains.json (converter/vehicles.py trains); `--no-trains` turns them off
	if quest_world and not ("--no-trains" in args) and FileAccess.file_exists("res://gamedata/vehicles/trains.json"):
		var tt := TrainTraffic.new()
		tt.name = "TrainTraffic"
		add_child(tt)
		tt.setup(JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/vehicles/trains.json")), player)
	var driver := VehicleDriver.new()
	driver.name = "VehicleDriver"
	driver.player = player
	driver.world = quest_world
	add_child(driver)
	player.recentered.connect(func() -> void: driver.recentre())
	# car radio, station switching (radio wheel) and door sounds: GtaAudio hooks the driver itself
	# side by side (vehicles face along z, so a row along z put them nose into tail: 4 m apart
	# for 4.5-5 m cars), with room to open the doors between them
	var at := player.global_position + Vector3(5.0, 1.0, 0.0)
	for m in list:
		if not GtaVehicleModel.exists(m):
			continue
		var v := GtaVehicle.new()
		v.name = "Vehicle_" + m
		add_child(v)
		if v.spawn(m):
			v.global_position = at
			v.handbrake = true
			audio.attach_engine(v, m)
			driver.add_vehicle(v)
			at += Vector3(4.5, 0.0, 0.0)

## Story scripts (scripts/script_vm/): `--scripts` runs Rockstar's own scripts
## from gamedata/scripts (python -m gta5.ysc_export) in the script VM, booting
## startup -> main like the game. Natives drive the player, clock / weather and
## vehicles; ScriptHost.status() has the VM cost per frame for the perf HUD.
## `--story-start=<mission>|free` (scripts/script_vm/story_start.gd): the flow from a new game with the missions
## before <mission> passed and the player near its trigger.
func _setup_scripts(quest_world: Node3D, args: PackedStringArray) -> void:
	var host := ScriptHost.new()
	host.name = "ScriptHost"
	# the story start sets the player's character before anything registers the player's ped
	# a save to load (`--load=<slot>` / `--continue`: the picker's Continue / Load Game) wins over a story start
	var save := SaveGame.load_requested(args)
	if not save.is_empty():
		SaveGame.begin_load(host, save)
	var story := StoryStart.requested(args) if save.is_empty() else ""
	var start: StoryStart = StoryStart.create(host, story) if story != "" else null
	host.player = player
	host.world = quest_world
	if quest_world != null:
		host.weather = quest_world.get("weather")
	host.vehicle_driver = get_node_or_null("VehicleDriver")
	add_child(host)
	# scripted conversations speak through the game's ss_* speech (scripts/audio/speech_player.gd)
	var speech := GtaSpeechPlayer.new(host)
	speech.name = "Speech"
	add_child(speech)
	host.speech_player = speech
	# the scripts' UI calls on our Scaleform player (scripts/ui/gfx_script_bridge.gd)
	var bridge := GfxScriptBridge.new()
	bridge.name = "ScriptUi"
	bridge.game_ui = get_node_or_null("GameUi")
	add_child(bridge)
	bridge.attach(host)
	if start != null:
		host.add_child(start)
	if not save.is_empty():
		SaveGame.finish_load(host, save)
	host.boot()

func _build_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var mat := ProceduralSkyMaterial.new()
	mat.sky_top_color = Color(0.36, 0.42, 0.5)
	mat.sky_horizon_color = Color(0.62, 0.6, 0.56)
	mat.ground_horizon_color = Color(0.4, 0.38, 0.35)
	sky.sky_material = mat
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.fog_enabled = true
	env.fog_light_color = Color(0.55, 0.55, 0.52)
	env.fog_density = 0.006
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-38, 30, 0)
	sun.light_color = Color(1.0, 0.92, 0.8)
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 40.0
	add_child(sun)

## Temporary until the city generator lands.
func _build_placeholder_ground() -> void:
	var body := StaticBody3D.new()
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(200, 1, 200)
	col.shape = box
	col.position.y = -0.5
	body.add_child(col)
	var mesh := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(200, 200)
	mesh.mesh = plane
	body.add_child(mesh)
	body.name = "PlaceholderGround"
	add_child(body)
