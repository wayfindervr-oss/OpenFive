class_name ScriptHost
extends Node
## Runs Rockstar's story scripts in the engine: owns the YscVm, ticks it
## once per frame, binds natives to the engine (player, clock/weather,
## vehicles, streamer) and keeps the per-script state natives need
## (entity handles, requested models, IPL toggles, blips, UI call log).
##
## Programs come from `res://gamedata/scripts/*.qsc` (converter:
## `python -m gta5.ysc_export`). Boot sequence like the game: "startup",
## then "main" once startup's thread has ended.
##
## The VM is the GDExtension (YscVmNative, scripts/script_vm/native) when it is
## built for the platform, else the GDScript reference VM (ysc_vm.gd), which is
## ~200x slower. `ScriptHost.new(false)` forces the GDScript VM (tests).
##
## Usage (scripts/main.gd `--scripts`):
##     var host := ScriptHost.new()
##     host.player = player; host.weather = quest_world.weather (optional)
##     add_child(host); host.boot()

const SCRIPT_DIR := "res://gamedata/scripts"
const GltfImported := preload("res://scripts/core/gltf_imported.gd")
const NativesSystem := preload("res://scripts/script_vm/natives/natives_system.gd")
const NativesMisc := preload("res://scripts/script_vm/natives/natives_misc.gd")
const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const NativesUi := preload("res://scripts/script_vm/natives/natives_ui.gd")
const NativesMission := preload("res://scripts/script_vm/natives/natives_mission.gd")
const NativesWaypoints := preload("res://scripts/script_vm/natives/natives_waypoints.gd")
const NativesAim := preload("res://scripts/script_vm/natives/natives_aim.gd")
const NativesCombat := preload("res://scripts/script_vm/natives/natives_combat.gd")
const NativesTow := preload("res://scripts/script_vm/natives/natives_tow.gd")
const NativesAttach := preload("res://scripts/script_vm/natives/natives_attach.gd")
const NativesRope := preload("res://scripts/script_vm/natives/natives_rope.gd")
const NativesRayfire := preload("res://scripts/script_vm/natives/natives_rayfire.gd")
const NativesFire := preload("res://scripts/script_vm/natives/natives_fire.gd")
const EntityBones := preload("res://scripts/script_vm/entity_bones.gd")
const MissionInteriors := preload("res://scripts/script_vm/mission_interiors.gd")
const PedGround := preload("res://scripts/script_vm/ped_ground.gd")

signal ui_called(kind: String, data: Dictionary)

var vm  # YscVmNative or YscVm (same API for the natives)
var native_vm := false
var script_dir := SCRIPT_DIR
var seed := 0
var player: Node3D
## the player ped's model: a new game starts as Michael (player_zero); character switches change it
var player_model := "player_zero"
var weather  # scripts/world/quest_weather.gd (optional)
var vehicle_driver  # scripts/vehicles/vehicle_driver.gd (optional)
var world  # scripts/world/quest_world.gd (optional)
var player_control := true
var fade_level := 0.0
var ipls := {}
var blips := {}
var ui_calls: Array = []
var ui_log_limit := 5000
var clock_date := [1, 0, 2013]  # day of month, month (0-based, as GET_CLOCK_MONTH), year
var clock_day := 0
var _last_day_minutes := -1.0
var unknown_counts := {}  # "name or hash" -> calls
var tick_ms := 0.0  # last frame's VM time
var tick_ms_max := 0.0
var boot_queue: PackedStringArray = []
var _boot_tid := 0
var _clock_minutes := 12.0 * 60.0
var _clock_paused := false
var _entities := {}  # handle -> Node3D
var _kinds := {}  # handle -> "ped" | "vehicle" | "object"
var _models := {}  # handle -> model hash
var _next_handle := 0x100
var _player_handle := 0
var _requested := {}  # model hash -> frame requested
var _model_names := {}  # hash -> model name we can spawn
var _vehicle_models := {}
var _fade_target := 0.0
var _fade_rate := 0.0
var _installed := false
## Diagnostics only: requested assets the engine cannot provide yet (story
## ped models, vehicle recordings, cutscenes) count as loaded, and entities
## are logical placeholders, so the script logic can be followed further.
var assume_assets := false
## Diagnostics: asset kinds taken as loaded although not converted (e.g. {"cutscene": true} to follow a
## mission past its cutscenes while every other asset must be real)
var assume_kinds := {}
## gap keys ("model: 0x...", "clip dictionary: ...") read as loaded anyway: the switch scenes' safety net
## (scripts/switch/switch_scene_guard.gd) sets them for a scene that holds the player on an asset we do not ship
var assumed_assets := {}
var player_deletes := 0  ## DELETE_* calls on the player's ped (refused, as the game does)
var gaps := {}  # "kind: what" -> calls (asset data the engine is missing)
## The story log (device and desktop runs): every script thread started / ended / errored, each missing asset the
## first time, and every 10 s the mission threads and the player's place. The test harnesses turn it off.
var story_log := true
var _log_threads := {}  # tid -> name
var _log_next := 0.0
var _log_t := 0.0
var _state := {}  # entity handle -> Dictionary (components, weapons, tasks, anim, ...)
var sequences := {}  # task sequence id -> {"open": bool}
var _next_sequence := 1
var scenes := {}  # sync scene id -> {phase, rate, looped, duration, peds, ...}
var cams := {}
var next_cam := 1
var script_cams_rendering := false
var audio_scenes := {}
var audio_flags := {}  ## SET_AUDIO_FLAG name -> on
var sounds := {}
var next_sound := 1
var post_fx := {}
var ptfx := {}
var stats := {}
var game_paused := false
var max_wanted_level := 5
var police_ignore := false  ## SET_POLICE_IGNORE_PLAYER
var everyone_ignore := false  ## SET_EVERYONE_IGNORE_PLAYER
var fade_in_after_death_arrest := true  ## SET_FADE_IN_AFTER_DEATH_ARREST
var decor_types := {}  ## DECOR_REGISTER: decorator name -> type
var profile_settings := {}  ## the frontend's profile settings the scripts read and write (GET_PROFILE_SETTING)
var dlc_present := {}  ## IS_DLC_PRESENT: the install's DLC pack name hashes the engine knows (none yet)
var doors := {}  ## the door system: door hash -> {model, pos (GTA), state, ratio} (natives_world)
## START_PLAYER_SWITCH: {from, to, type, t, swapped, held}; empty when no switch runs. A short switch (type 3) runs
## SWITCH_SHORT_S seconds: state 0 (the camera leaves the old character) for its first half, then 1 (arriving at the
## new one). A long or medium switch (types 1, 2; 0 = auto, resolved by distance) is the game's sky camera, which VR
## replaces with a fade (VR-FORCED): GET_PLAYER_SWITCH_STATE climbs 0..8 while the view fades out (SWITCH_OUT_S), stays
## at 8 (the scripts swap the peds at >= 8: player_controller_b 0x18A29, the missions' switch routines) until the
## player is the target ped and the world has streamed in, then climbs 9..12 while the view fades back in (SWITCH_IN_S).
var player_switch := {}
const SWITCH_SHORT_S := 1.2
const SWITCH_BLINK_S := 0.4  ## the VR blink (fade out and in) that stands in for the switch camera
const SWITCH_OUT_S := 0.6  ## a long switch: fade out (states 0..8)
const SWITCH_HOLD_S := 0.4  ## at least this long black at state 8
const SWITCH_IN_S := 0.6  ## fade in (states 9..12)
const SWITCH_SWAP_WAIT_S := 10.0  ## a script that never swaps: the switch goes on after this long at state 8
const SWITCH_TYPE_AUTO := 0
const SWITCH_TYPE_LONG := 1
const SWITCH_TYPE_MEDIUM := 2
const SWITCH_TYPE_SHORT := 3
var _wanted_level := 0  ## headless: the wanted level without the combat stack
## health, damage, deaths and the fighting of script entities (script_combat.gd)
var combat: ScriptCombat
## the script brains: scripts started by world points and map objects near the player (script_brains.gd)
var brains = preload("res://scripts/script_vm/script_brains.gd").new(self)
var controls := {}  # control action id -> [pressed, just_pressed, just_released] (ScriptControls)
var control_axes := {}  # control action id -> -1..1 (sticks, triggers, mouse)
var control_source: ScriptControls  # null: controls stay as set (tests)
var read_input := true  # false: leave controls / control_axes to the caller (headless tests)
## the pad's buttons held this frame (ScriptControls: the Quest controllers or a gamepad), for the button cheats
var pad := {}
## cheat entry for the scripts' cheat natives (pad sequences, the PC cheat console's text: cheat_input.gd)
var cheat_input := CheatInput.new()
## Free roam (FreeRoamScripts): the game's own boot without the story flow; threads of these scripts are ended as
## they start (flow_controller: no story missions; the save scripts: free roam keeps no story save)
var free_roam := false
var refused_scripts: PackedStringArray = []
var refused_log := {}  ## script -> times refused
## the cheats round (natives_cheats.gd): what the cheat natives recorded, the cheating stat, the special ability's
## meter (the abilities themselves are not modelled), the weather cheat's hold, the shape tests in flight
var cheat_log: Array = []
var cheats_used := false
var special_locked := {}  ## player model hash -> true (SPECIAL_ABILITY_LOCK)
var special_enabled := true
var special_meter := 0.0
var weather_release_at := -1.0
var shape_tests := {}  ## handle -> {hit, pos, normal, entity}
var _next_shape_test := 1
var _recordings := {}  # "set|n" -> frame requested
var assisted_routes := {}  # waypoint route -> [p2, p3] (USE_WAYPOINT_RECORDING_AS_ASSISTED_MOVEMENT_ROUTE)
var audio_banks := {}  # script audio banks requested (upper-case names)
var disabled_controls := {}  # control actions disabled this frame (DISABLE_CONTROL_ACTION; cleared every frame)
## control actions a script made exclusive this frame (SET_INPUT_EXCLUSIVE: a menu's accept / back; cleared every
## frame): the VR input mapping may read it to keep one button from firing two actions
var exclusive_controls := {}
var relationships := {}  # "group1|group2" -> relationship; "groups" -> {hash: name}
var _interiors := {}  # "type|x|y|z" -> handle
var _interior_names := {}  # handle -> MLO name
var entity_sets := {}  # "mlo|set" -> bool, as scripts set them
var _ped_models := {}  # model hash -> exported ped model name (gamedata/peds, ScriptPed)
var _prop_models := {}  # model hash -> exported prop model name (gamedata/props)
const PROPS_DIR := "res://gamedata/props"
static var _prop_scenes := {}  # prop model -> glTF template (null when unreadable)
var anim_dicts := {}  # requested clip dictionary (lower case) -> frame requested
## per ped model, the component variations scripts set: model -> {component: {"drawable|texture": calls}}
## (converter/export_mission.py --variations exports the players' drawables from it)
var variation_log := {}
## entities tasked into synchronized scenes: [frame, scene, model, dict, clip, origin (GTA), rotation, attached]
var scene_log: Array = []

## The story data on the headset (converter/godot/pack_story.gd: the story set's scripts and a mission run's assets),
## pushed beside the other packs; the project's own gamedata/ wins on the desktop.
const STORY_PACK_CANDIDATES := [
	"user://questcity_story.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_story.pck",
]

## the desktop's release-like runs (no gamedata/scripts in the project): the pack as built
const DESKTOP_STORY_PACK := "res://build/questcity_story.pck"
static var story_pack := ""  ## the mounted story pack ("" = the project's own gamedata/scripts, or none)

## The story log on the device: release builds send nothing of print / push_error to logcat, so every story line also
## goes to a file the user can pull (`adb pull /sdcard/Android/data/com.questcity.game/files/logs/`), through the
## game's file log when one is installed (an autoload named GameLog with a `write(line)` method), else its own file.
const DEVICE_LOG_DIR := "/sdcard/Android/data/com.questcity.game/files/logs"
static var _log_file: FileAccess
static var _log_tried := false

static func slog(msg: String, level := 0) -> void:
	match level:
		2:
			push_error(msg)
		1:
			push_warning(msg)
		_:
			print(msg)
	var ml := Engine.get_main_loop() as SceneTree
	var gl: Node = ml.root.get_node_or_null("GameLog") if ml != null and ml.root != null else null
	if gl != null and gl.has_method("write"):
		gl.call("write", msg)
		return
	if not OS.has_feature("android"):
		return
	if not _log_tried:
		_log_tried = true
		var dir := DEVICE_LOG_DIR if DirAccess.make_dir_recursive_absolute(DEVICE_LOG_DIR) == OK else "user://logs"
		DirAccess.make_dir_recursive_absolute(dir)
		_log_file = FileAccess.open("%s/story_%s.log" % [dir, Time.get_datetime_string_from_system().replace(":", "")], FileAccess.WRITE)
	if _log_file != null:
		_log_file.store_line("%s %s%s" % [Time.get_time_string_from_system(), ["", "WARNING: ", "ERROR: "][clampi(level, 0, 2)], msg])
		_log_file.flush()

static func mount_story_pack() -> void:
	if story_pack != "" or (FileAccess.file_exists(SCRIPT_DIR + "/startup.qsc") and not OS.has_feature("template")):
		return
	var cands: Array = STORY_PACK_CANDIDATES.duplicate()
	if not OS.has_feature("template"):
		cands.push_front(ProjectSettings.globalize_path(DESKTOP_STORY_PACK))
	for p in cands:
		if FileAccess.file_exists(p):
			var ok := ProjectSettings.load_resource_pack(p)
			slog("[scripts] mounted %s: %s" % [p, ok])
			if ok:
				story_pack = p
				mount_missions_packs()
				return
	if FileAccess.file_exists(SCRIPT_DIR + "/startup.qsc"):
		return
	slog("[scripts] no story scripts: %s/startup.qsc is not in the build and no story pack was found (tried %s; build it with converter/godot/pack_story.gd and push it beside the other packs)" % [
		SCRIPT_DIR, ", ".join(cands)], 2)

## Missions round 28: the missions delta packs (converter/missions_delta.py + converter/godot/pack_files.gd: what the
## story's later missions need that the story pack and the other packs lack, e.g. questcity_missions_r28.pck), mounted
## over the story pack in name order (r28, r29, ... : a later round's files win), each folder once, replacing files.
## The folders are the story pack's own (user:// and the app's files folder). QC_NO_MISSIONS_PACKS=1: none mounted.
const MISSIONS_PACK_DIRS := ["user://", "/sdcard/Android/data/com.questcity.game/files/"]
static var missions_packs: PackedStringArray = []

static func mount_missions_packs(again := false) -> void:
	if OS.get_environment("QC_NO_MISSIONS_PACKS") == "1":
		return
	if not missions_packs.is_empty():
		if again:   # (QuestWorld: over the packs it mounted after the story pack, the delta2 re-mount among them)
			for p in missions_packs:
				slog("[scripts] re-mounted the missions pack %s: %s" % [p, ProjectSettings.load_resource_pack(p, true)])
		return
	var seen := {}
	var dirs: Array = MISSIONS_PACK_DIRS
	if OS.get_environment("QC_MISSIONS_PACK_DIR") != "":   # (a check's own folder, e.g. <repo>/build/)
		dirs = [OS.get_environment("QC_MISSIONS_PACK_DIR").replace("\\", "/").trim_suffix("/") + "/"]
	for d in dirs:
		var names: Array = []
		for f in DirAccess.get_files_at(d):
			if f.begins_with("questcity_missions_") and f.ends_with(".pck") and not seen.has(f):
				names.append(f)
		names.sort()
		for f in names:
			seen[f] = true
			var p: String = str(d) + str(f)   # (each folder ends with /)
			var ok := ProjectSettings.load_resource_pack(p, true)
			slog("[scripts] mounted the missions pack %s: %s" % [p, ok])
			if ok:
				missions_packs.push_back(p)

func _init(use_native := true, dir := SCRIPT_DIR) -> void:
	mount_story_pack()
	script_dir = dir
	combat = ScriptCombat.new(self)
	if use_native and ClassDB.class_exists("YscVmNative"):
		vm = ClassDB.instantiate("YscVmNative")
		vm.script_dir = script_dir  # also indexes the script names (DOES_SCRIPT_EXIST, name hashes)
		native_vm = true
		slog("[script_vm] native (YscVmNative, %s)" % OS.get_name())
	else:
		if use_native:  # the game path wanted the GDExtension: ~200x slower, not playable on the headset
			slog("[script_vm] GDScript fallback: the ysc GDExtension is not loaded for %s (scripts/script_vm/bin: native/build.ps1 -All)" % OS.get_name(), 1)
		vm = YscVm.new()
		vm.loader = _load_program
		vm.unknown_native = _unknown
		vm.set_meta("script_names", _scan_scripts())
		var hashes := {}
		for n in vm.get_meta("script_names"):
			hashes[YscVm.joaat(n)] = n
		vm.set_meta("script_hashes", hashes)
	_index_models()

## Binds the natives; call after setting player / weather / driver / world
## (add_child does it through _ready).
func install_natives() -> void:
	if _installed:
		return
	_installed = true
	if not native_vm:  # the GDExtension implements these itself
		NativesSystem.install(vm, self)
	NativesMisc.install(vm, self)
	NativesWorld.install(vm, self)
	NativesUi.install(vm, self)
	NativesMission.install(vm, self)
	NativesWaypoints.install(vm, self)
	NativesAim.install(vm, self)
	NativesCombat.install(vm, self)  # after natives_world: health-aware IS_PED_INJURED / IS_ENTITY_DEAD
	NativesPtfx.install(vm, self)  # scripts/fx: the GRAPHICS particle-effect natives (replace the stubs above)
	preload("res://scripts/script_vm/natives/natives_core.gd").install(vm, self)  # the shared core (missions round 11)
	preload("res://scripts/script_vm/natives/natives_save.gd").install(vm, self)  # saves (scripts/save)
	preload("res://scripts/script_vm/natives/natives_cheats.gd").install(vm, self)  # cheat entry and effects
	preload("res://scripts/switch/natives_switch.gd").install(vm, self)  # the character switch round
	preload("res://scripts/shops/natives_shops.gd").install(vm, self)  # the scripts' menus (ScriptDraw), vehicle mods
	preload("res://scripts/money/natives_money.gd").install(vm, self)  # pickups, the peds' money (money round)
	NativesTow.install(vm, self)  # tow trucks (missions round 17: Tonya1, the towing odd job)
	NativesAttach.install(vm, self)  # entity attachments, bones, rotation (missions round 19)
	NativesRope.install(vm, self)  # ropes (missions round 20: family3's winch)
	NativesRayfire.install(vm, self)  # rayfire map objects (missions round 20: the stilt house)
	NativesFire.install(vm, self)  # script fires and petrol (missions round 31: chinese2's trail)
	brains.install(vm)  # the world-point and object script brains (script_brains.gd)
	preload("res://scripts/script_vm/natives/natives_pins.gd").install(vm, self)  # unnamed hashes -> pinned names

func _ready() -> void:
	install_natives()
	# the PC cheat console (the tilde key; desktop only: the headset has no keyboard)
	if DisplayServer.get_name() != "headless" and get_viewport() != null and not get_viewport().use_xr \
			and get_node_or_null("CheatConsole") == null:
		var con := CheatConsole.new()
		con.name = "CheatConsole"
		con.host = self
		add_child(con)
	# the character switch's VR blink, drawn before the rig's eyes (scripts/player/switch_blink.gd)
	if player != null and get_node_or_null("SwitchBlink") == null:
		preload("res://scripts/player/switch_blink.gd").attach_to(self, player)
	# the switch scenes' safety net: a scene that holds the player on an asset we do not ship ends cleanly
	if get_node_or_null("SwitchSceneGuard") == null:
		SwitchSceneGuard.attach(self)

const STORY_MISSIONS := ["prologue1", "armenian1", "armenian2", "armenian3", "franklin0", "family1"]

## Starts the game's boot sequence.
## missions round 30: the host that booted last (the running story), for the game systems that follow the scripts'
## state without a reference to the host (AmmuNation's mission gifts); null before any boot
static var live: ScriptHost = null

## Whether a thread runs the named script (lower case, as the threads' names)
func script_running(script_name: String) -> bool:
	for r in thread_rows():
		if String(r[1]).to_lower() == script_name:
			return true
	return false

func boot(sequence: PackedStringArray = PackedStringArray(["startup", "main"])) -> void:
	live = self
	for nm in sequence:
		if not FileAccess.file_exists("%s/%s.qsc" % [script_dir, nm]):
			slog("[scripts] not booting: %s/%s.qsc is missing (story pack: %s)" % [script_dir, nm, story_pack if story_pack != "" else "none"], 2)
			return
	slog("[scripts] boot %s from %s (%s VM)" % [" -> ".join(sequence), story_pack if story_pack != "" else script_dir, "native" if native_vm else "GDScript"])
	# the story's character from the start (a story start as Franklin): the rig's body is that ped's own
	if player != null and player.has_method("rebuild_body") and player_model != "":
		player.call("rebuild_body", player_model)
	boot_queue = sequence.duplicate()
	_boot_tid = vm.start_thread(boot_queue[0])
	boot_queue.remove_at(0)

const EntityCull := preload("res://scripts/script_vm/entity_cull.gd")
var _cull_state := {}
func _process(delta: float) -> void:
	vm.frame_ms = clampi(int(round(delta * 1000.0)), 1, 100)
	# (behind the world's loading screen the clock holds: QuestWorld sets qc_world_loading, as quest_weather.load_hold)
	if not _clock_paused and weather == null and not bool(Engine.get_meta(&"qc_world_loading", false)):
		_clock_minutes = fposmod(_clock_minutes + delta * 1000.0 / NativesWorld.MS_PER_GAME_MINUTE, 24.0 * 60.0)
	# the running clock passing midnight moves the date on (bail bonds and other scripts wait on later days)
	var day_m := fposmod(clock_minutes(), 24.0 * 60.0)
	if day_m < _last_day_minutes - 12.0 * 60.0:
		advance_date(1)
	_last_day_minutes = day_m
	if _fade_rate != 0.0:
		fade_level = move_toward(fade_level, _fade_target, absf(_fade_rate) * delta)
		if fade_level == _fade_target:
			_fade_rate = 0.0
	if not boot_queue.is_empty() and not thread_exists(_boot_tid):
		_boot_tid = vm.start_thread(boot_queue[0])
		boot_queue.remove_at(0)
	var tq := Time.get_ticks_usec()
	if not player_switch.is_empty():
		_advance_switch(delta)
	sweep_handles(delta)
	_advance_scenes(delta)
	_advance_anims(delta)
	_advance_playbacks(delta)
	NativesWaypoints.advance(self, delta)
	NativesTow.tick(self, delta)
	preload("res://scripts/money/driving_stats.gd").tick(self)  # odd jobs round 1: SPn_DIST_DRIVING_* (the taxi meter)
	NativesAttach.tick(self, delta)  # after everything that moves a parent: attached entities follow their bone
	tq = _sec("scripts.move", tq)
	# after the tasks and attachments have placed them: free script peds stand on the collision under them (11-02)
	if is_inside_tree() and get_viewport() != null and get_viewport().find_world_3d() != null:
		PedGround.settle(self, delta, get_viewport().find_world_3d().direct_space_state)
	tq = _sec("scripts.ground", tq)
	NativesRope.tick(self, delta)  # after the attachments: rope ends on their entities
	NativesRayfire.tick(delta)
	NativesFire.tick(self, delta)  # the jerry can's pour, petrol catching fire (nothing to do without petrol)
	EntityCull.tick(self, delta, _cull_state)   # released entities out of range and view go (memory round 10-31)
	_check_jacks()
	tq = _sec("scripts.cull", tq)
	combat.tick(delta)
	tq = _sec("scripts.combat", tq)
	conversation.tick(vm.frame_ms)
	if not _prop_lights.is_empty():
		_update_prop_lights()
	if cutscene_runtime != null:
		cutscene_runtime.advance(delta)
	disabled_controls.clear()
	exclusive_controls.clear()
	if read_input:
		if control_source == null:
			control_source = ScriptControls.new(self)
		control_source.update()
	cheat_input.update(pad)
	_weather_release()
	tq = _sec("scripts.misc", tq)
	_refuse_threads()
	var t0 := Time.get_ticks_usec()
	FrameProbe.add("scripts.refuse", t0 - tq)
	_ia_memo.clear()   # (main-thread round 4: the interior answers of one tick)
	_poll_vehicle_models()
	_in_vm_tick = true
	vm.tick()
	_in_vm_tick = false
	if _outfit_dirty:
		_player_outfit(true)   # (12-24) the tick's clothing calls, once
	var t1 := Time.get_ticks_usec()
	tick_ms = (t1 - t0) / 1000.0
	FrameProbe.add("scripts.vm", t1 - t0)
	_refuse_threads()
	tq = _sec("scripts.refuse", t1)
	tick_ms_max = maxf(tick_ms_max, tick_ms)
	if NATIVE_COUNTS:
		_native_counts_note()
	if SLOW_TICK_MS > 0.0 and native_vm:
		_slow_tick_note()
	elif VM_PROFILE and native_vm:
		_vm_profile_note()
	brains.tick()
	tq = _sec("scripts.brains", tq)   # (main-thread round 7: scripts.post's parts)
	players_last_vehicle()  # keeps the player's last vehicle as he leaves it
	if story_log:
		_story_log(delta)
	_follow_player_jump()
	_sec("scripts.post", tq)

## Drive perf round (11-08): ScriptHost's frame by part (the perf log's sections; the subtree mark is the whole); returns now.
static func _sec(k: String, t0: int) -> int:
	var t := Time.get_ticks_usec()
	FrameProbe.add(k, t - t0)
	return t

## Drive perf round (11-08) diagnostic, QC_NATIVE_COUNTS=1: every 10 s the script-side natives the game's scripts called
## (YscVmNative.get_script_call_counts, kept by the VM always), per frame, the largest first, with vm.tick's mean ms.
static var NATIVE_COUNTS := OS.get_environment("QC_NATIVE_COUNTS") == "1"
var _nc_prev := {}
var _nc_frames := 0
var _nc_tick_us := 0.0
var _nc_t := 0

func _native_counts_note() -> void:
	_nc_frames += 1
	_nc_tick_us += tick_ms * 1000.0
	var now := Time.get_ticks_msec()
	if _nc_t == 0:
		_nc_t = now
		if native_vm:
			_nc_prev = vm.get_script_call_counts()
		return
	if now - _nc_t < 10000 or not native_vm:
		return
	var cur: Dictionary = vm.get_script_call_counts()
	var rows: Array = []
	var total := 0
	for k in cur:
		var d := int(cur[k]) - int(_nc_prev.get(k, 0))
		if d > 0:
			rows.append([k, d])
			total += d
	rows.sort_custom(func(a, b): return a[1] > b[1])
	var parts: PackedStringArray = []
	for r in rows.slice(0, 30):
		parts.append("%s %.1f" % [r[0], float(r[1]) / _nc_frames])
	print("[native_counts] %d frames, vm.tick %.2f ms, %.0f script natives a frame: %s" % [_nc_frames, _nc_tick_us / 1000.0 / _nc_frames,
		float(total) / _nc_frames, ", ".join(parts)])
	_nc_prev = cur
	_nc_frames = 0
	_nc_tick_us = 0.0
	_nc_t = now

## VM perf round (11-09) diagnostic, QC_VM_PROFILE=1: every 10 s per script the ms a frame in the VM's run() (bytecode and
## the natives it called) and in the GDScript natives alone, its instructions a frame; the costliest natives.
static var VM_PROFILE := OS.get_environment("QC_VM_PROFILE") == "1"
var _vp_t := 0

func _vm_profile_note() -> void:
	var now := Time.get_ticks_msec()
	if _vp_t == 0:
		vm.profile = true
		vm.take_profile()
		_vp_t = now
		return
	if now - _vp_t < 10000:
		return
	_vp_t = now
	var p: Dictionary = vm.take_profile()
	var fr := maxf(1.0, float(p["frames"]))
	var rows: Array = []
	var tot := [0.0, 0.0, 0.0, 0.0]
	for k in p["scripts"]:
		var r: Array = p["scripts"][k]
		rows.append([k, r])
		for i in 4:
			tot[i] += float(r[i])
	rows.sort_custom(func(a, b): return a[1][0] > b[1][0])
	var parts: PackedStringArray = []
	for r in rows.slice(0, 25):
		parts.append("%s %.3f/%.3f/%d" % [r[0], r[1][0] / 1000.0 / fr, r[1][1] / 1000.0 / fr, int(r[1][2] / fr)])
	var nat: Array = []
	for k in p["natives"]:
		nat.append([k, p["natives"][k]])
	nat.sort_custom(func(a, b): return a[1][1] > b[1][1])
	var np: PackedStringArray = []
	for r in nat.slice(0, 25):
		np.append("%s %.1f/%.3f" % [r[0], r[1][0] / fr, r[1][1] / 1000.0 / fr])
	print("[vm_profile] %d frames, run %.3f ms, natives %.3f ms (%.0f calls), bytecode %.3f ms, %.0f insns a frame; scripts (run/natives ms, insns): %s; natives (calls, ms): %s" % [
		int(fr), tot[0] / 1000.0 / fr, tot[1] / 1000.0 / fr, tot[3] / fr, (tot[0] - tot[1]) / 1000.0 / fr, tot[2] / fr, ", ".join(parts), ", ".join(np)])

## Stall frames (11-11) diagnostic, QC_VM_SLOW_TICK_MS=<ms> (instead of QC_VM_PROFILE): the VM's profile is taken every
## frame, and a tick of that many ms or more prints what it was: `[vm_slow] 141.2 ms tick: natives (calls, ms) ...;
## scripts (run / natives ms) ...`. A measurement run's switch (a dictionary per frame); off in play.
static var SLOW_TICK_MS := float(OS.get_environment("QC_VM_SLOW_TICK_MS")) if OS.has_environment("QC_VM_SLOW_TICK_MS") else 0.0

func _slow_tick_note() -> void:
	if not vm.profile:
		vm.profile = true
		vm.take_profile()
		return
	var p: Dictionary = vm.take_profile()
	if tick_ms < SLOW_TICK_MS:
		return
	print("[vm_slow] %.1f ms tick: %s" % [tick_ms, slow_tick_line(p)])

## The profile of one tick as "natives (calls, ms) a 3/120.1, ...; scripts (run / natives ms) s 130.2/128.0, ...".
static func slow_tick_line(p: Dictionary, n: int = 6) -> String:
	var nat: Array = []
	for k in p.get("natives", {}):
		nat.append([k, p["natives"][k]])
	nat.sort_custom(func(a, b): return a[1][1] > b[1][1])
	var np: PackedStringArray = []
	for r in nat.slice(0, n):
		np.append("%s %d/%.1f" % [r[0], int(r[1][0]), float(r[1][1]) / 1000.0])
	var rows: Array = []
	for k in p.get("scripts", {}):
		rows.append([k, p["scripts"][k]])
	rows.sort_custom(func(a, b): return a[1][0] > b[1][0])
	var sp: PackedStringArray = []
	for r in rows.slice(0, 4):
		sp.append("%s %.1f/%.1f" % [r[0], float(r[1][0]) / 1000.0, float(r[1][1]) / 1000.0])
	return "natives (calls, ms) %s; scripts (run / natives ms) %s" % [", ".join(np), ", ".join(sp)]

## A script put the player far away in one frame by any path (SET_ENTITY_COORDS, a switch, a cutscene hand-off): the
## world's fast travel at the new place, so its region and map stream in under him (a new game's prologue1 starts in
## North Yankton; without this the island stayed streamed and he fell through nothing).
var _player_last := Vector3.INF
func _follow_player_jump() -> void:
	if player == null or not player.is_inside_tree():
		return
	var p: Vector3 = player.global_position
	if _player_last != Vector3.INF and p.distance_to(_player_last) > TELEPORT_M and world != null \
			and world.has_method("teleport_to") and ped_vehicle(_player_handle) == 0 and world.get("loaded") != false:
		slog("[scripts] the player moved %.0f m in a frame: fast travel to %s" % [p.distance_to(_player_last), str(NativesWorld.to_gta(p))])
		world.teleport_to(p, rad_to_deg(player.rotation.y))
	_player_last = player.global_position

## The device's story log: startup -> main -> flow_controller -> the missions, as they start and end.
func _story_log(delta: float) -> void:
	if native_vm and not OLD_STORY_LOG:
		_story_log_ids(delta)
		return
	_log_t += delta
	var rows := thread_rows()
	var now := {}
	for r in rows:
		now[r[0]] = r[1]
		if not _log_threads.has(r[0]):
			slog("[scripts] %.1f s f %d: %s started" % [_log_t, vm.frame, r[1]])
		if int(r[2]) == 3 and not _log_threads.get(-int(r[0]) - 1, false):
			_log_threads[-int(r[0]) - 1] = true
			slog("[scripts] %s errored: %s" % [r[1], str(r[3])], 2)
	for tid in _log_threads.keys():
		if tid >= 0 and not now.has(tid):
			slog("[scripts] %.1f s f %d: %s ended" % [_log_t, vm.frame, _log_threads[tid]])
			_log_threads.erase(tid)
	for tid in now:
		_log_threads[tid] = now[tid]
	if _log_t >= _log_next:
		_log_next = _log_t + 10.0
		var missions := rows.filter(func(r): return String(r[1]).to_lower() in STORY_MISSIONS).map(func(r): return "%s@%X" % [r[1], vm.thread_pc(r[0]) if native_vm else 0])
		var pp := NativesWorld.to_gta(NativesWorld.gpos(player)) if player != null else []
		slog("[scripts] %.0f s: %d threads, missions %s, player at %s, cutscene %s" % [_log_t, rows.size(), str(missions),
			str(pp.map(func(x): return snappedf(x, 0.1))), cutscene_runtime.status() if cutscene_runtime != null and cutscene_runtime.active() else "-"])

## Main-thread round 7 (11-16): the story log above read every thread's row every frame (thread_rows: the name, state,
## error text and instruction count of each of the ~45 free-roam threads, five calls into the VM and two strings each)
## to find the threads that started, errored or ended since the last frame. Now each frame reads the thread ids and
## states only; a name is read when a thread is new, an error text when a thread is newly errored, and the whole rows
## for the 10 s status line. The same lines in the same order on the same frames. QC_OLD_STORY_LOG=1: as before.
static var OLD_STORY_LOG := OS.get_environment("QC_OLD_STORY_LOG") == "1"

func _story_log_ids(delta: float) -> void:
	_log_t += delta
	var ids: PackedInt64Array = vm.thread_ids()
	var now := {}
	for tid in ids:
		var nm: Variant = _log_threads.get(tid)
		if nm == null:
			nm = vm.thread_name(tid)
			slog("[scripts] %.1f s f %d: %s started" % [_log_t, vm.frame, nm])
		now[tid] = nm
		if int(vm.thread_state(tid)) == 3 and not _log_threads.get(-int(tid) - 1, false):
			_log_threads[-int(tid) - 1] = true
			slog("[scripts] %s errored: %s" % [nm, str(vm.thread_error(tid))], 2)
	for tid in _log_threads.keys():
		if tid >= 0 and not now.has(tid):
			slog("[scripts] %.1f s f %d: %s ended" % [_log_t, vm.frame, _log_threads[tid]])
			_log_threads.erase(tid)
	for tid in now:
		_log_threads[tid] = now[tid]
	if _log_t >= _log_next:
		_log_next = _log_t + 10.0
		var rows := thread_rows()
		var missions := rows.filter(func(r): return String(r[1]).to_lower() in STORY_MISSIONS).map(func(r): return "%s@%X" % [r[1], vm.thread_pc(r[0]) if native_vm else 0])
		var pp := NativesWorld.to_gta(NativesWorld.gpos(player)) if player != null else []
		slog("[scripts] %.0f s: %d threads, missions %s, player at %s, cutscene %s" % [_log_t, rows.size(), str(missions),
			str(pp.map(func(x): return snappedf(x, 0.1))), cutscene_runtime.status() if cutscene_runtime != null and cutscene_runtime.active() else "-"])

## A session ends (StorySession's New Game / Load Game, the quit): what the scripts switched on the player goes with it
## (the cheats' time scale, gravity, multipliers: PlayerAbilities).
func _exit_tree() -> void:
	PlayerAbilities.reset(get_viewport().world_3d if get_viewport() != null else null)
	ClipDicts.release_all(get_instance_id())   # (the clip dictionaries its scripts requested: memory round 10-31)
	_drop_vehicle_parts(0)

## The weather cheat sets a weather and lets go of it (cheat_controller 0x2168: the type, then 0xA21EFB60FCA3D0F6): the
## game's weather goes on from it with its cycle. Ours is the cycle of the game clock, so the cheat's weather holds
## one cycle step (WEATHER_HOLD_MIN game minutes, INFERRED: the game's own step) and then blends back into the cycle.
const WEATHER_HOLD_MIN := 120.0
func _weather_release() -> void:
	if weather_release_at < 0.0 or weather == null:
		return
	if fposmod(clock_minutes() - weather_release_at, 24.0 * 60.0) >= WEATHER_HOLD_MIN:
		weather_release_at = -1.0
		if weather.has_method("use_cycle"):
			weather.use_cycle()

## A line-of-sight test through the physics world (START_SHAPE_TEST_LOS_PROBE): its handle, the result kept for
## GET_SHAPE_TEST_RESULT. `ignore` is an entity handle the ray passes through. Headless: nothing is hit.
func shape_test(from: Vector3, to: Vector3, ignore: int) -> int:
	var h := _next_shape_test
	_next_shape_test += 1
	var r := {"hit": false, "pos": to, "normal": Vector3.UP, "entity": 0}
	if is_inside_tree() and get_viewport() != null and get_viewport().world_3d != null:
		var q := PhysicsRayQueryParameters3D.create(from, to)
		var ex: Array[RID] = []
		var n := entity(ignore)
		if n is CollisionObject3D:
			ex.push_back((n as CollisionObject3D).get_rid())
		if player is CollisionObject3D:
			ex.push_back((player as CollisionObject3D).get_rid())
		# a body a script deleted this frame is gone for the game at once (ours leaves the tree at the frame's end):
		# the cheat's vehicle spawn deletes the last one and tests the space right after
		for i in 4:
			q.exclude = ex
			var hit := get_viewport().world_3d.direct_space_state.intersect_ray(q)
			if hit.is_empty():
				break
			var col: Object = hit.collider
			var gone := false
			var o: Node = col as Node
			while o != null and not gone:
				gone = o.is_queued_for_deletion()
				o = o.get_parent()
			if gone and col is CollisionObject3D:
				ex.push_back((col as CollisionObject3D).get_rid())
				continue
			r = {"hit": true, "pos": hit.position, "normal": hit.normal, "entity": _handle_of(col)}
			break
	shape_tests[h] = r
	return h

func _handle_of(o: Object) -> int:
	for h in _entities:
		if _entities[h] == o:
			return h
	return 0

## A model's bounding box size (GTA axes: width x, length y, height z): an exported vehicle's from its data, else a
## mid-size car's (INFERRED fallback).
var _extents := {}
func model_extent(model_hash: int) -> Vector3:
	var nm: String = _vehicle_models.get(model_hash & 0xFFFFFFFF, "")
	if nm == "":
		return Vector3(2.0, 5.0, 1.5)
	if not _extents.has(nm):
		_extents[nm] = Vector3(2.0, 5.0, 1.5)
		var path := "res://gamedata/vehicles/%s/vehicle.json" % nm
		var doc: Variant = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
		var bb: Array = (doc as Dictionary).get("bbox", []) if doc is Dictionary else []
		if bb.size() == 2:
			var s := (Vector3(bb[1][0], bb[1][1], bb[1][2]) - Vector3(bb[0][0], bb[0][1], bb[0][2])).abs()
			_extents[nm] = Vector3(s.x, s.z, s.y)  # Godot (x, y up, z) -> GTA (x, y forward, z up)
	return _extents[nm]

## Free roam: a thread of a refused script ends the moment it is seen (before and after each tick; a script started
## during a tick runs its first slice, flow_controller's only sets its own state and waits).
## Drive perf round (11-08): _refuse_threads ran twice a frame over thread_rows() (four VM calls a thread: name, state,
## error, instructions; ~60 threads in free roam) to find a refused script's thread as it starts. A thread's name never
## changes and the native VM never gives a thread id twice (next_tid++), so a thread checked once is skipped after
## (`_refuse_seen`); a refused one is not kept and is killed again while it is there, as before. The same threads killed
## in the same order. QC_OLD_REFUSE=1: every thread every time, as before.
static var OLD_REFUSE := OS.get_environment("QC_OLD_REFUSE") == "1"
var _refuse_seen := {}

func _refuse_threads() -> void:
	if refused_scripts.is_empty():
		return
	if native_vm and not OLD_REFUSE:
		var ids: PackedInt64Array = vm.thread_ids()
		if _refuse_seen.size() > ids.size() * 2 + 64:
			var keep := {}
			for tid in ids:
				if _refuse_seen.has(tid):
					keep[tid] = true
			_refuse_seen = keep
		for tid in ids:
			if _refuse_seen.has(tid):
				continue
			var nm := String(vm.thread_name(tid)).to_lower()
			if nm in refused_scripts:
				vm.kill(tid)
				refused_log[nm] = int(refused_log.get(nm, 0)) + 1
				if int(refused_log[nm]) == 1:
					slog("[scripts] free roam: %s refused (no story flow)" % nm)
			else:
				_refuse_seen[tid] = true
		return
	for r in thread_rows():
		var nm := String(r[1]).to_lower()
		if nm in refused_scripts:
			vm.kill(r[0])
			refused_log[nm] = int(refused_log.get(nm, 0)) + 1
			if int(refused_log[nm]) == 1:
				slog("[scripts] free roam: %s refused (no story flow)" % nm)

## Whether a thread is still in the VM (running, waiting or errored).
func thread_exists(tid: int) -> bool:
	if native_vm:
		return tid in vm.thread_ids()
	return vm.threads.has(tid)

## [tid, name, state, error, instructions] for every thread.
func thread_rows() -> Array:
	var out := []
	if native_vm:
		for tid in vm.thread_ids():
			out.push_back([tid, vm.thread_name(tid), vm.thread_state(tid), vm.thread_error(tid), vm.thread_insns(tid)])
	else:
		for t in vm.threads.values():
			out.push_back([t.tid, t.name, t.state, t.error, t.insns])
	return out

func unbound_natives() -> Dictionary:
	return vm.get_unknown_counts() if native_vm else unknown_counts

# -- programs ------------------------------------------------------------------
func _scan_scripts() -> Dictionary:
	var out := {}
	var d := DirAccess.open(script_dir)
	if d == null:
		return out
	for f in d.get_files():
		if f.ends_with(".qsc"):
			out[f.trim_suffix(".qsc").to_lower()] = true
	return out

func _load_program(script_name: String) -> YscProgram:
	var path := "%s/%s.qsc" % [script_dir, script_name]
	if not FileAccess.file_exists(path):
		return null
	return YscProgram.load_file(path)

func _unknown(v: YscVm, t, idx: int, _args: Array) -> Variant:
	var nm: String = t.prog.native_names[idx]
	if nm == "":
		nm = YscVm.hex64(t.prog.native_hashes[idx])
	unknown_counts[nm] = unknown_counts.get(nm, 0) + 1
	return null

# -- clock -----------------------------------------------------------------------
func clock_minutes() -> float:
	return weather.game_minutes if weather != null else _clock_minutes

func set_clock(h: int, m: int, s: int) -> void:
	var minutes := fposmod(h * 60.0 + m + s / 60.0, 24.0 * 60.0)
	if weather != null:
		weather.set_time(h, m)
		weather.game_minutes = minutes
	else:
		_clock_minutes = minutes
	_last_day_minutes = minutes  # setting the time never moves the date

func add_clock(seconds: int) -> void:
	var before := clock_minutes()
	var after := before + seconds / 60.0
	advance_date(int(floor(after / (24.0 * 60.0))))
	set_clock(0, 0, 0)
	if weather != null:
		weather.game_minutes = fposmod(after, 24.0 * 60.0)
	else:
		_clock_minutes = fposmod(after, 24.0 * 60.0)
	_last_day_minutes = fposmod(after, 24.0 * 60.0)

## Moves the calendar on by whole days: the weekday counter and the day / month / year (SET_CLOCK_TIME does not).
func advance_date(days: int) -> void:
	for i in maxi(days, 0):
		clock_day += 1
		var dim: int = [31, 29 if clock_date[2] % 4 == 0 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][clock_date[1]]
		clock_date[0] += 1
		if clock_date[0] > dim:
			clock_date[0] = 1
			clock_date[1] += 1
			if clock_date[1] > 11:
				clock_date[1] = 0
				clock_date[2] += 1

func pause_clock(on: bool) -> void:
	_clock_paused = on
	if weather != null:
		weather.frozen = on

# -- entities ----------------------------------------------------------------------
func register_entity(n: Node3D, kind: String, model_hash: int) -> int:
	var h := _next_handle
	_next_handle += 1
	_entities[h] = n
	_kinds[h] = kind
	_models[h] = model_hash
	if native_vm:
		vm.set_entity(h, {"ped": 1, "vehicle": 2}.get(kind, 3))
	if kind == "ped" and n != player:
		combat.adopt_ped(h)  # health, shootable by the player's gun
	return h

## The GDExtension's entity table keeps a dead flag (16) beside the kind: its built-in IS_PED_INJURED /
## IS_ENTITY_DEAD answer from it (ScriptCombat sets it on deaths and revivals).
func mark_dead(h: int, dead: bool) -> void:
	if native_vm and _entities.has(h):
		vm.set_entity(h, {"ped": 1, "vehicle": 2}.get(_kinds.get(h, ""), 3) | (16 if dead else 0))

var _player_last_vehicle := 0

## GET_PLAYERS_LAST_VEHICLE: the vehicle the player ped is in, else the last one it was in while that still exists.
func players_last_vehicle() -> int:
	var now := ped_vehicle(player_handle())
	if now != 0:
		_player_last_vehicle = now
	elif _player_last_vehicle != 0 and entity(_player_last_vehicle) == null:
		_player_last_vehicle = 0
	return _player_last_vehicle

## GET_GROUND_Z_FOR_3D_COORD: the height (GTA z) of the first collision below a GTA-space point, or null while
## none is loaded there (the world's streamed collision; headless runs without the world have none).
func ground_z(gta: Vector3) -> Variant:
	var vp := get_viewport() if is_inside_tree() else null
	var w3: World3D = vp.find_world_3d() if vp != null else null
	if w3 == null or w3.direct_space_state == null:
		return null
	var from := NativesWorld.to_godot(gta.x, gta.y, gta.z + 0.5)
	var q := PhysicsRayQueryParameters3D.create(from, from + Vector3(0, -(gta.z + 300.0), 0))
	var hit := w3.direct_space_state.intersect_ray(q)
	return null if hit.is_empty() else float((hit.position as Vector3).y)

func player_handle() -> int:
	if _player_handle == 0 and player != null:
		_player_handle = register_entity(player, "ped", YscVm.wrap32(YscVm.joaat(player_model)))
	return _player_handle

func entity(h: int) -> Node3D:
	# untyped first: a freed node (a cutscene actor, a ped the population or a memory trim let go) assigned to a typed
	# variable is a call into freed memory in a release build (the 10-20 headset crash: debug only logs it)
	var v: Variant = _entities.get(h)
	if v == null:
		return null
	if not is_instance_valid(v):
		_entities.erase(h)
		if native_vm:
			vm.set_entity(h, 0)
		return null
	return v as Node3D

## (12-24) A handle whose node was freed by others (the population, the map streaming out) kept its state for good, and
## the task loops went over every state every frame: main thread 12 -> 30 ms over a 19 min headset session was partly
## this. DEAD_KEEP_S after its node went, the handle goes as DELETE_ENTITY would (the grace is for scripts that still
## read a dead ped's state); active_handles() is what the task loops go over. QC_OLD_HANDLES=1: as before.
static var OLD_HANDLES := OS.get_environment("QC_OLD_HANDLES") == "1"
const SWEEP_S := 2.0
const DEAD_KEEP_S := 30.0
var _sweep_t := 0.0
var _gone := {}            # handle -> seconds since its node was found gone
var _map_handles := {}     # handles of map_object(): placements, never moved or tasked by themselves
var _active := []
var _active_n := -1        # _state.size() when _active was made; -1: make it again
var handles_swept := 0

## (12-24) The script that made or claimed an entity: when its thread ends, the entity goes to the population as
## SET_ENTITY_AS_NO_LONGER_NEEDED would (the game's clean-up of an ended script; EntityCull removes it out of range and
## view). Without it every random event's peds stayed, still running their tasks. QC_OLD_HANDLES=1: they stay.
var _owners := {}   # handle -> thread id
var released_by_end := 0

func own(h: int, t: Variant) -> int:
	var tid := int(t) if typeof(t) == TYPE_INT else (int(t.tid) if t != null else 0)
	if h != 0 and tid != 0:
		_owners[h] = tid
	return h

func _release_orphans() -> void:
	var gone := {}
	for h in _owners.keys():
		var tid: int = _owners[h]
		if not gone.has(tid):
			gone[tid] = not thread_exists(tid)
		if gone[tid]:
			_owners.erase(h)
			if h != _player_handle and entity(h) != null and bool(entity_state(h).get("mission", true)):
				entity_state(h)["mission"] = false
				released_by_end += 1

## Once a minute: what the task loops and the vehicle steps are made of (a slowdown over a long session names itself).
var _count_t := 60.0

func _say_counts(delta: float) -> void:
	_count_t -= delta
	if _count_t > 0.0:
		return
	_count_t = 60.0
	var longest := 0
	var kinds := {}
	for h in active_handles():
		if _state.has(h):
			longest = maxi(longest, (_state[h].get("tasks", []) as Array).size())
		var k: String = _kinds.get(h, "?")
		kinds[k] = int(kinds.get(k, 0)) + 1
	print("[scripts] handles %d (in the task loops %s, map placements %d, let go %d, left by ended scripts %d), longest task list %d, vehicle steps %d in the last minute" % [
		_state.size(), kinds, _map_handles.size(), handles_swept, released_by_end, longest, GtaVehicle.stepped])
	GtaVehicle.stepped = 0

func sweep_handles(delta: float) -> void:
	_say_counts(delta)
	_sweep_t -= delta
	if OLD_HANDLES or _sweep_t > 0.0:
		return
	_sweep_t = SWEEP_S
	_release_orphans()
	for h in _entities.keys():
		if not is_instance_valid(_entities[h]):
			_gone[h] = float(_gone.get(h, 0.0))
	for h in _state.keys():
		if _kinds.has(h) and not _entities.has(h):
			_gone[h] = float(_gone.get(h, 0.0))
	for h in _gone.keys():
		if h == _player_handle or (_entities.has(h) and is_instance_valid(_entities[h])):
			_gone.erase(h)   # (a switch gave the handle a new node)
			continue
		_gone[h] = float(_gone[h]) + SWEEP_S
		if float(_gone[h]) > DEAD_KEEP_S:
			_gone.erase(h)
			delete_entity(h)
			handles_swept += 1

## The handles the per-frame task loops go over: every state's, less the map placements that hold no task (they stand
## still: no speed, no events, no route). A fresh Array when it changes, so a loop over it is safe while handles go.
func active_handles() -> Array:
	if OLD_HANDLES:
		return _state.keys()
	if _active_n != _state.size():
		_active_n = _state.size()
		_active = _state.keys().filter(func(h: int) -> bool: return not _map_handles.has(h))
	return _active

func is_ped(h: int) -> bool:
	return _kinds.get(h, "") == "ped"

func entity_model(h: int) -> int:
	return _models.get(h, 0)

func move_entity(h: int, p: Vector3) -> void:
	var n := entity(h)
	if n == null:
		return
	if is_ped(h):
		p.y -= NativesWorld.PED_ROOT_HEIGHT
	# the player moved far by a script (SET_ENTITY_COORDS: prologue1 starts him in North Yankton): the world's fast
	# travel, so the map (and the region) streams in under him behind its loading screen and he does not fall
	if h == _player_handle and world != null and world.has_method("teleport_to") and n.is_inside_tree() \
			and NativesWorld.gpos(n).distance_to(p) > TELEPORT_M and ped_vehicle(h) == 0:
		slog("[scripts] the player moved %.0f m by a script: fast travel to %s" % [NativesWorld.gpos(n).distance_to(p), str(NativesWorld.to_gta(p))])
		world.teleport_to(p, rad_to_deg(NativesWorld.gyaw(n)))
		_player_last = player.global_position
		return
	NativesWorld.set_gpos(n, p)

const TELEPORT_M := 150.0  ## a script move of the player farther than this goes through the world's fast travel

func freeze_entity(h: int, on: bool) -> void:
	entity_state(h)["frozen"] = on  # a frozen ped stays where it was put (PedGround)
	var n := entity(h)
	if n is RigidBody3D:
		(n as RigidBody3D).freeze = on

func delete_entity(h: int) -> void:
	if h == _player_handle and h != 0:
		player_deletes += 1
		return  # the game never deletes the player's ped: DELETE_PED / DELETE_ENTITY on it do nothing
	var n := entity(h)
	if n != null and n != player:
		if n.is_inside_tree():
			n.queue_free()
		else:
			n.free()
	if _state.has(h):
		scene_remove_entity(h)
	_entities.erase(h)
	_state.erase(h)
	_active_n = -1
	_map_handles.erase(h)
	_owners.erase(h)
	if native_vm:
		vm.set_entity(h, 0)

func ped_vehicle(h: int) -> int:
	if h != _player_handle:
		# a script ped seated by SET_PED_INTO_VEHICLE, CREATE_PED_INSIDE_VEHICLE or TASK_ENTER_VEHICLE
		var veh: int = _state.get(h, {}).get("vehicle", 0)
		return veh if veh != 0 and entity(veh) != null else 0
	var cur: Variant = vehicle_driver.get("current") if vehicle_driver != null and is_instance_valid(vehicle_driver) else null
	if cur == null or not is_instance_valid(cur):
		# a passenger seat the script put the player in (seat_player): the game's seat, ridden by the host
		var pveh: int = _state.get(h, {}).get("vehicle", 0)
		return pveh if pveh != 0 and entity(pveh) != null else 0
	var veh: Node3D = cur
	for k in _entities:
		if is_same(_entities[k], veh):
			return k
	var mn = veh.get("model_name")
	var vh := register_entity(veh, "vehicle", YscVm.wrap32(YscVm.joaat(str(mn) if mn != null else veh.name)))
	entity_state(vh)["ambient"] = true  # a world vehicle the player took: no script's (IS_ENTITY_A_MISSION_ENTITY)
	return vh

## (12-24) VehicleUpkeep: is `veh` a script's (created or claimed and not let go, attached, or with a script ped in it)?
## A world vehicle the player took is not (its handle says "ambient") until a script claims it.
func vehicle_claimed(veh: Node) -> bool:
	for h in _entities:
		if not is_same(_entities[h], veh):
			continue
		var st: Dictionary = _state.get(h, {})
		if bool(st.get("mission", not st.get("ambient", false))) or st.has("attached_to") or st.has("attach"):
			return true
		for o in _state:
			if o != _player_handle and int(_state[o].get("vehicle", 0)) == h and entity(o) != null:
				return true
		return false
	return false

## ... and its handle goes as DELETE_ENTITY's, without freeing the node (VehicleUpkeep frees it over frames).
func forget_vehicle(veh: Node) -> void:
	for h in _entities.keys():
		if is_same(_entities[h], veh):
			_entities.erase(h)
			delete_entity(h)

## SET_PED_INTO_VEHICLE / TASK_ENTER_VEHICLE on the player: the game seats the player (prologue1: Michael into the
## getaway car's driver seat after the switch). The driver's seat goes through VehicleDriver (instant: the script
## fades or cuts around it); another seat is recorded and ridden (natives_waypoints._ride), the VR view in the seat.
func seat_player(veh: int, seat: int) -> void:
	var vn := entity(veh)
	if vn == null:
		return
	var st := entity_state(_player_handle)
	st.erase("move")
	if seat == -1 and vehicle_driver != null:
		st.erase("vehicle")
		st.erase("seat")
		if vehicle_driver.current != vn:
			if vehicle_driver.has_method("enter_vehicle") and vn is GtaVehicle:
				vehicle_driver.enter_vehicle(vn, true)
			else:
				vehicle_driver.current = vn
		return
	if vehicle_driver != null and vehicle_driver.current != null and vehicle_driver.has_method("exit_vehicle"):
		vehicle_driver.exit_vehicle(true)
	elif vehicle_driver != null and not vehicle_driver.has_method("exit_vehicle"):
		vehicle_driver.current = null
	st["vehicle"] = veh
	st["last_vehicle"] = veh
	st["seat"] = seat

## The player out of whatever seat they are in, at once (a cutscene's hand-off, a script's warp out).
func player_leave_vehicle() -> void:
	var st := entity_state(_player_handle)
	st.erase("vehicle")
	st.erase("seat")
	if vehicle_driver != null and vehicle_driver.current != null:
		if vehicle_driver.has_method("exit_vehicle"):
			vehicle_driver.exit_vehicle(true)
		else:
			vehicle_driver.current = null

## The player took the driver's seat of a vehicle a script ped drives (VehicleDriver's jack, scripts/vehicles): the ped is
## out of it, beside the driver's door, as the game's jack leaves it (armenian2's biker: stage 9 waits for him off the bike).
func _check_jacks() -> void:
	var cur: Variant = vehicle_driver.get("current") if vehicle_driver != null and is_instance_valid(vehicle_driver) else null
	if cur == null or not is_instance_valid(cur):
		return
	var pv := ped_vehicle(_player_handle)
	if pv == 0:
		return
	# the player drives it now: a synchronized scene holding it (its last frame) lets go
	if not (_state.get(pv, {}) as Dictionary).get("anim", []).is_empty():
		scene_remove_entity(pv)
	for h in _state:
		var st: Dictionary = _state[h]
		if h != _player_handle and int(st.get("vehicle", 0)) == pv and int(st.get("seat", -2)) == -1:
			st.erase("vehicle")
			st.erase("seat")
			st["jacked"] = vm.frame
			var n := entity(h)
			var vn := entity(pv)
			if n != null and vn != null:
				var x := NativesWorld.gxform(vn)
				NativesWorld.set_gpos(n, x.origin - x.basis.x.normalized() * 1.2)

func create_vehicle(model_hash: int, at: Vector3, heading: float) -> int:
	var nm: String = _vehicle_models.get(model_hash & 0xFFFFFFFF, "")
	# (12-24: an exported vehicle asked for a frame ago is made whether its template is in or not: a script that never
	# asked HAS_MODEL_LOADED, or creates long after, must not get 0)
	if not (_asked_before(model_hash) if nm != "" else model_loaded(model_hash)):
		return 0
	if nm == "" or not is_inside_tree():  # assume_assets, or headless: a logical vehicle
		var n := Node3D.new()
		n.name = "ScriptVehicle_%08X" % (model_hash & 0xFFFFFFFF)
		n.position = at
		n.rotation.y = deg_to_rad(heading)
		return register_entity(n, "vehicle", model_hash)
	var v := GtaVehicle.new()
	v.name = "ScriptVehicle_" + nm
	get_parent().add_child(v)
	var made: Array = _veh_parts.get(nm, [{}])
	_veh_parts.erase(nm)
	_veh_wait.erase(nm)
	if not v.spawn(nm, made[0]):
		v.queue_free()
		return 0
	NativesWorld.set_gpos(v, at)
	NativesWorld.set_gyaw(v, deg_to_rad(heading))
	if vehicle_driver != null:
		vehicle_driver.add_vehicle(v)
	return register_entity(v, "vehicle", model_hash)

## The player's Wanted (scripts/combat, under the player's weapons) when the combat stack runs.
func wanted_node() -> Node:  # Wanted (untyped: scripts/combat needs the autoloads headless runs lack)
	if player == null or not player.is_inside_tree():
		return null
	return player.get_node_or_null("Weapons/Wanted")

func wanted_level() -> int:
	var w := wanted_node()
	return int(w.get("level")) if w != null else _wanted_level

func set_wanted_level(level: int) -> void:
	_wanted_level = clampi(level, 0, 5)
	var w := wanted_node()
	if w != null:
		w.call("set_level", _wanted_level)
	var g := get_node_or_null("/root/Game") if is_inside_tree() else null
	if g != null:
		g.wanted_level = _wanted_level

# -- streaming -----------------------------------------------------------------------
func _index_models() -> void:
	# peds exported by the converter (any model by name: gamedata/peds/<model>/ped.json)
	for s in ScriptPed.exported_models():
		_ped_models[YscVm.joaat(s)] = s
		_model_names[YscVm.joaat(s)] = s
	# prop models a mission creates (gamedata/props/index.json -> <model>.glb)
	var pt := FileAccess.get_file_as_string(PROPS_DIR.path_join("index.json"))
	var pdoc = JSON.parse_string(pt) if not pt.is_empty() else null
	if pdoc is Dictionary:
		for s in pdoc:
			_prop_models[YscVm.joaat(s)] = s
			_model_names[YscVm.joaat(s)] = s
	# missions round 29: the weapons' own models (gamedata/weapons: each weapon's "model", w_ar_carbinerifle...), which
	# the scripts request by GET_WEAPONTYPE_MODEL before CREATE_WEAPON_OBJECT / a cutscene's prop (chinese1's carbine)
	for wn in WeaponData.names():
		var wm := str(WeaponData.get_info(wn).get("model", ""))
		if wm != "":
			_model_names[YscVm.joaat(wm)] = wm
			_weapon_models[YscVm.joaat(str(wn)) & 0xFFFFFFFF] = YscVm.joaat(wm) & 0xFFFFFFFF
	# vehicles exported by the converter: gamedata/vehicles/<model>/vehicle.json
	var d := DirAccess.open(GtaVehicleModel.VEH_DIR)
	if d == null:
		return
	for s in d.get_directories():
		if GtaVehicleModel.exists(s):
			_vehicle_models[YscVm.joaat(s)] = s
			_model_names[YscVm.joaat(s)] = s

var _weapon_models := {}  ## weapon hash -> its model's hash (unsigned), from gamedata/weapons

## GET_WEAPONTYPE_MODEL: the model of a weapon (0 when the weapon is not exported).
func weapon_model(weapon_hash: int) -> int:
	return YscVm.wrap32(int(_weapon_models.get(weapon_hash & 0xFFFFFFFF, 0)))

func model_known(model_hash: int) -> bool:
	return _model_names.has(model_hash & 0xFFFFFFFF)

func is_ped_model(model_hash: int) -> bool:
	return _ped_models.has(model_hash & 0xFFFFFFFF)

## The exported model name of a hash ("" when unknown).
func model_name(model_hash: int) -> String:
	return _model_names.get(model_hash & 0xFFFFFFFF, "")

func is_vehicle_model(model_hash: int) -> bool:
	return _vehicle_models.has(model_hash & 0xFFFFFFFF)

var _vehicle_types: Dictionary = {}  # hash -> vehicles.meta type without "VEHICLE_TYPE_" (every model, exported or not)

## The vehicles.meta type of a model ("CAR", "BIKE", "QUADBIKE", "HELI"...; "" for no vehicle), from the
## converter's vehicle index (gamedata/vehicles/index.json: every model of the install, exported or not).
func vehicle_type(model_hash: int) -> String:
	if _vehicle_types.is_empty():
		_vehicle_types[0] = ""
		var t := FileAccess.get_file_as_string(GtaVehicleModel.VEH_DIR.path_join("index.json"))
		var doc = JSON.parse_string(t) if not t.is_empty() else null
		if doc is Dictionary:
			for s in doc:
				var e = doc[s]
				if e is Dictionary:
					_vehicle_types[YscVm.joaat(s)] = str(e.get("type", "")).trim_prefix("VEHICLE_TYPE_")
	return _vehicle_types.get(model_hash & 0xFFFFFFFF, "")

func request_model(model_hash: int) -> void:
	if not _requested.has(model_hash):
		_requested[model_hash] = vm.frame
	var nm: String = _vehicle_models.get(model_hash & 0xFFFFFFFF, "")
	if nm != "" and stream_vehicles and not assume_assets and not OLD_VEHICLE_MODEL and is_inside_tree():
		GtaVehicleModel._tpl_seen[nm] = Time.get_ticks_msec()   # (asked for: MemBudget's trim_idle leaves it)
		if not _veh_wait.has(nm) and not GtaVehicleModel.has_template(nm):
			_veh_wait[nm] = Time.get_ticks_msec()
			GtaVehicleModel.request_template(nm)

## (12-24) HAS_MODEL_LOADED said yes to a vehicle the frame after its REQUEST_MODEL, and CREATE_VEHICLE then parsed its
## glb, read its textures and made its materials in that frame: 227-415 ms each on the headset. It says yes once
## GtaVehicleModel's workers have the template and a set of parts (as the police's and the air traffic's cars), or
## after VEHICLE_WAIT_MS. Headless and assume_assets runs: the next frame, as before. QC_OLD_VEHICLE_MODEL=1: as before.
static var OLD_VEHICLE_MODEL := OS.get_environment("QC_OLD_VEHICLE_MODEL") == "1"
const VEHICLE_WAIT_MS := 8000
const VEHICLE_PARTS_KEEP_MS := 60000   ## parts no CREATE_VEHICLE took are freed after this
var stream_vehicles := DisplayServer.get_name() != "headless"   ## (tests turn it on)
var _veh_wait := {}    ## vehicle model -> msec it was asked for (until its template and parts are in)
var _veh_parts := {}   ## vehicle model -> [parts (GtaVehicleModel.take_parts), msec], for its next CREATE_VEHICLE

## Each frame before the scripts: takes in what the workers finished, also while no script asks (at most ~2 ms).
func _poll_vehicle_models() -> void:
	if not _veh_parts.is_empty():
		_drop_vehicle_parts(VEHICLE_PARTS_KEEP_MS)
	if _veh_wait.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	for nm: String in _veh_wait.keys():
		if Time.get_ticks_usec() - t0 > 2000:
			break
		if not GtaVehicleModel.template_ready(nm):
			continue
		GtaVehicleModel.request_parts(nm)
		var parts := GtaVehicleModel.take_parts(nm)
		if parts.is_empty():
			continue   # the parts job runs ({"failed": true}: made at the create, as before)
		_veh_wait.erase(nm)
		if parts.has("root"):
			_drop_vehicle_parts(0, nm)
			_veh_parts[nm] = [parts, Time.get_ticks_msec()]

func _drop_vehicle_parts(older_ms: int, only := "") -> void:
	for nm: String in _veh_parts.keys():
		if (only == "" or nm == only) and Time.get_ticks_msec() - int(_veh_parts[nm][1]) >= older_ms:
			GtaVehicleModel.RenderFree.free_node(_veh_parts[nm][0].get("root"))
			_veh_parts.erase(nm)

func _asked_before(model_hash: int) -> bool:
	return _requested.has(model_hash) and _requested[model_hash] < vm.frame

func model_loaded(model_hash: int) -> bool:
	if not _asked_before(model_hash):
		return false
	var vm_name: String = _vehicle_models.get(model_hash & 0xFFFFFFFF, "")
	if _veh_wait.has(vm_name) and Time.get_ticks_msec() - int(_veh_wait[vm_name]) < VEHICLE_WAIT_MS:
		return false
	if model_known(model_hash):
		# a ped model is in once its default outfit's textures have streamed in (memory round 10-31: CREATE_PED read
		# them on the main thread)
		var pm: String = _ped_models.get(model_hash & 0xFFFFFFFF, "")
		return pm == "" or ScriptPed.prefetch(pm)
	gap("model", "0x%08X" % (model_hash & 0xFFFFFFFF))
	return assume_assets or assumed_assets.has("model: 0x%08X" % (model_hash & 0xFFFFFFFF))

## Records an asset the engine cannot provide (reported as a blocker).
func gap(kind: String, what: String) -> void:
	var k := "%s: %s" % [kind, what]
	if story_log and not gaps.has(k) and kind != "speech":
		slog("[scripts] missing %s (f %d)" % [k, vm.frame])  # the device log: what a stalled mission waits on
	gaps[k] = gaps.get(k, 0) + 1

func model_class(model_hash: int) -> String:
	if is_vehicle_model(model_hash):
		return "vehicle"
	if _prop_models.has(model_hash & 0xFFFFFFFF):
		return "object"
	return "ped" if is_ped_model(model_hash) else ""

# -- mission state (natives_mission.gd) ---------------------------------------------
func entity_state(h: int) -> Dictionary:
	return _state.get_or_add(h, {})

func entity_kind(h: int) -> String:
	return _kinds.get(h, "")

## A script ped at `at` (the ped's root: NativesWorld.to_godot of the script's
## coordinates; the node's origin is PED_ROOT_HEIGHT below it): a ScriptPed
## streamed from gamedata/peds/<model> when exported (its visuals are built
## once it is in the scene tree), else, with assume_assets only, a logical
## placeholder (a gap).
func create_ped(model_hash: int, at: Vector3, heading: float) -> int:
	if not model_loaded(model_hash):
		return 0
	var n: Node3D
	var nm := _ped_models.get(model_hash & 0xFFFFFFFF, "") as String
	if nm != "":
		var p := ScriptPed.new()
		p.setup(nm)
		n = p
	else:
		n = Node3D.new()
		n.name = "ScriptPed_%08X" % (model_hash & 0xFFFFFFFF)
		gap("ped model (logical placeholder)", "0x%08X" % (model_hash & 0xFFFFFFFF))
	n.position = at - Vector3(0.0, NativesWorld.PED_ROOT_HEIGHT, 0.0)
	n.rotation.y = deg_to_rad(heading)
	if is_inside_tree():
		get_parent().add_child(n)
	return register_entity(n, "ped", model_hash)

## CREATE_OBJECT: a prop at the script's coordinates (Godot space). Exported props
## (gamedata/props) get their model when the host is in the scene tree.
## CREATE_OBJECT places the model with the bottom of its bounding box at the given height
## (the offset); CREATE_OBJECT_NO_OFFSET puts its origin there. prologue1's light rig
## (prop_1st_prologue_scene, bb z -3.0..4.19) then hangs 4 of its spot lights 2.0 m above the
## PRO_IG_1 floor, angled down at the peds; at the origin they were 1 m under the floor.
func create_object(model_hash: int, at: Vector3, offset := false) -> int:
	# an object whose model the script never requested is still created when the model exists: prologue1 creates
	# the vault's cash pile (prop_ping_pong, 0xEBE23EBB) with no REQUEST_MODEL and blips it; a map model resident
	# with the area it stands in (INFERRED: the game's CREATE_OBJECT then succeeds; peds and vehicles still need
	# their request)
	if not model_loaded(model_hash) and not (not _requested.has(model_hash) and _prop_models.has(model_hash & 0xFFFFFFFF)):
		return 0
	var nm: String = _prop_models.get(model_hash & 0xFFFFFFFF, "")
	var n := Node3D.new()
	n.name = "ScriptObject_" + (nm if nm != "" else "%08X" % (model_hash & 0xFFFFFFFF))
	if offset and nm != "":
		var bb = _prop_info(nm).get("bb_min")
		if bb is Array and bb.size() == 3:
			at.y -= float(bb[2])
	n.position = at
	if nm != "" and is_inside_tree():
		if not _prop_scenes.has(nm):
			var doc := GLTFDocument.new()
			var st := GLTFState.new()
			var rp := PROPS_DIR.path_join(nm + ".glb")
			var gp := ProjectSettings.globalize_path(rp)  # the project's own file; in an export (the story pack) the res:// path
			var ok := doc.append_from_file(rp if OS.has_feature("template") or not FileAccess.file_exists(gp) else gp, st) == OK
			if ok:
				GltfImported.use_imported(st, rp)   # memory round 5: the imported textures, not the decoded RGBA8
			_prop_scenes[nm] = doc.generate_scene(st) if ok else null
		if _prop_scenes[nm] != null:
			n.add_child((_prop_scenes[nm] as Node).duplicate())
		_add_prop_lights(n, _prop_info(nm).get("lights", []))
	if is_inside_tree():
		get_parent().add_child(n)
	return register_entity(n, "object", model_hash)

## GTA light intensity -> Godot energy, as the map's real lights (scripts/world/quest_lights.gd
## ENERGY_SCALE: the environment's HDR scale / 4, x0.6 fitted on the Del Perro pier lamp).
const PROP_LIGHT_ENERGY := 0.028 * PI / 4.0 * 0.6
var _prop_lights: Array = []  # [Light3D, time flags]: switched by the hour flags each frame

## A prop's own lights (CLightAttr, exported in props/index.json, the prop's frame): spot and
## point lights as children of the object, no shadows (the Quest budget's one shadowed light is
## the sun), on in the hours their time flags allow (bits 0-23). prologue1's light rig
## (prop_1st_prologue_scene) brings 5 spots: 4 hung 2.0 m above the PRO_IG_1 floor, angled down at the
## peds, and a low side fill (0.4 m up); on 21:00-06:59 by their time flags (0xE0007F).
func _add_prop_lights(n: Node3D, lights: Array) -> void:
	for li in lights:
		var l: Light3D
		if li.get("type", "") == "spot":
			var s := SpotLight3D.new()
			s.spot_range = maxf(float(li["falloff"]), 0.5)
			s.spot_angle = clampf(float(li["cone_outer"]), 1.0, 89.0)
			s.spot_angle_attenuation = clampf(1.0 - float(li["cone_inner"]) / maxf(float(li["cone_outer"]), 1.0), 0.05, 1.0)
			s.spot_attenuation = 2.0
			l = s
		else:
			var o := OmniLight3D.new()
			o.omni_range = maxf(float(li["falloff"]), 0.5)
			o.omni_attenuation = 2.0
			l = o
		var c: Array = li["colour"]
		l.light_color = Color(c[0], c[1], c[2])
		l.light_energy = float(li["intensity"]) * PROP_LIGHT_ENERGY
		l.light_specular = 0.5
		l.shadow_enabled = false
		n.add_child(l)
		var p: Array = li["pos"]
		var d: Array = li["dir"]
		var pos := Vector3(p[0], p[1], p[2])
		var dir := Vector3(d[0], d[1], d[2])
		if dir.length() < 0.1:
			dir = Vector3.DOWN
		var up := Vector3.UP if absf(dir.normalized().y) < 0.99 else Vector3.FORWARD
		l.transform = Transform3D(Basis.looking_at(dir, up), pos)
		_prop_lights.append([l, int(li.get("time_flags", 0xFFFFFF))])
	_update_prop_lights()

func _update_prop_lights() -> void:
	var hour := int(clock_minutes() / 60.0) % 24
	for e in _prop_lights.duplicate():
		if not is_instance_valid(e[0]):   # (tested before it is typed: a freed one cannot be assigned)
			_prop_lights.erase(e)
			continue
		var l: Light3D = e[0]
		l.visible = (e[1] >> hour) & 1 == 1 or e[1] & 0xFFFFFF == 0

static var _prop_index := {}

## gamedata/props/index.json entry of a prop (bounds, LOD distance).
func _prop_info(nm: String) -> Dictionary:
	if _prop_index.is_empty():
		var t := FileAccess.get_file_as_string(PROPS_DIR.path_join("index.json"))
		var doc = JSON.parse_string(t) if not t.is_empty() else null
		_prop_index = doc if doc is Dictionary else {"": {}}
	return _prop_index.get(nm, {})

func script_ped(h: int) -> ScriptPed:
	return entity(h) as ScriptPed

## GET_NUMBER_OF_PED_DRAWABLE_VARIATIONS (drawable < 0) / _TEXTURE_VARIATIONS, from the model's YMT.
func ped_variation_count(ped: int, component: int, drawable: int) -> int:
	var p := script_ped(ped)
	if p == null and ped == _player_handle and ScriptPed.exists(player_model):
		var m := ScriptPed.model_manifest(player_model)
		var ds: Array = m.get("components", {}).get(str(component), {}).get("drawables", [])
		if drawable < 0:
			return ds.size()
		return (ds[drawable]["textures"] as Array).size() if drawable < ds.size() else 0
	if p == null:
		return 1  # placeholder (assume_assets): one of each
	return p.drawable_count(component) if drawable < 0 else p.texture_count(component, drawable)

## SET_PED_COMPONENT_VARIATION: kept as script state, applied to the ped's
## outfit, logged per model (the players' outfits are exported from that log).
func set_ped_component(h: int, c: int, d: int, t: int, palette: int) -> void:
	entity_state(h).get_or_add("components", {})[c] = [d, t, palette]
	var mn := model_name(entity_model(h))
	if h == _player_handle:
		mn = player_model
	if mn != "":
		var per: Dictionary = variation_log.get_or_add(mn, {}).get_or_add(str(c), {})
		var k := "%d|%d" % [d, t]
		per[k] = per.get(k, 0) + 1
	var p := script_ped(h)
	if p != null and not p.set_component(c, d, t, palette) and d < p.drawable_count(c):
		gap("ped component", "%s %d/%d" % [p.model_name, c, d])  # a drawable the model has, not exported
	if h == _player_handle:
		_player_outfit()

## The VR body (player.body, scripts/chars/vr_body.gd) when the player rig has one.
func player_body() -> VrBody:
	return player.get("body") as VrBody if player != null else null

## 12-24: the scripts dress the player one component a call (a respawn: 12, prologue1: 8), each a whole outfit rebuilt
## (~0.2 s on the headset: the 1.6-2.8 s frames of 12-24). In a VM tick the calls only mark it; it is applied once, right
## after the tick, before anything is drawn. QC_OLD_OUTFIT_EACH=1 (VrBody): at every call.
var _in_vm_tick := false
var _outfit_dirty := false

## The player's outfit as the scripts set it (default drawables elsewhere), onto the VR body. now: in a VM tick too.
func _player_outfit(now := false) -> void:
	# the body as the player's character itself (its own skeleton), not another character's body in its outfit
	if player != null and player.has_method("rebuild_body"):
		player.call("rebuild_body", player_model)
	if _in_vm_tick and not now and not VrBody.OLD_OUTFIT_EACH:
		_outfit_dirty = true   # (the body itself is the character's at once: natives later in the tick may place it)
		return
	_outfit_dirty = false
	var body := player_body()
	if body == null or not ScriptPed.exists(player_model):
		return
	var outfit := {}
	for c in ScriptPed.model_manifest(player_model).get("default_outfit", {}):
		outfit[int(c)] = [0, 0, 0]
	var comps: Dictionary = entity_state(_player_handle).get("components", {})
	for c in comps:
		outfit[int(c)] = comps[c]
	if not body.apply_script_outfit(player_model, outfit):
		gap("player outfit", player_model)

## CHANGE_PLAYER_PED (0x43892D65E9AE6F1B in this build: prologue1's switch routine 0x1C8F calls it with PLAYER_ID()
## and the target character's ped): the player takes over that ped and the ped it leaves stays in the world as a
## script ped. Handles keep naming the same characters (scripts hold them in statics): the old player handle now
## names a ScriptPed of the old model where the player stood, the new one the player rig, moved to where that ped
## stood; PLAYER_PED_ID answers the new handle. VR: the view moves to the new character's place (the game's switch
## camera is not reproduced; FORCED by VR).
## IS_PED_IN_COVER for the player: the cover control held, or the VR head low (crouched: under 1.2 m above the rig).
func player_in_cover() -> bool:
	if control_state(44, 0):
		return true
	var head: Node3D = player.get("head") if player != null else null
	return head != null and player.is_inside_tree() and head.global_position.y - player.global_position.y < 1.2

## GET_PLAYER_SHORT_SWITCH_STATE: 0 then 1 (player_switch), 0 without a switch.
func short_switch_state() -> int:
	if player_switch.is_empty() or not is_short_switch():
		return 0
	return 0 if float(player_switch.t) < SWITCH_SHORT_S * 0.5 else 1

func is_short_switch() -> bool:
	return int(player_switch.get("type", SWITCH_TYPE_SHORT)) == SWITCH_TYPE_SHORT

## START_PLAYER_SWITCH (from, to, flags, type): AUTO picks the type by distance (ideal_switch_type).
func start_player_switch(from: int, to: int, flags: int, type: int) -> void:
	if type == SWITCH_TYPE_AUTO:
		var a := entity(from)
		var b := entity(to)
		type = ideal_switch_type(NativesWorld.gpos(a), NativesWorld.gpos(b)) if a != null and b != null else SWITCH_TYPE_LONG
	player_switch = {"from": from, "to": to, "flags": flags, "type": type, "t": 0.0, "held": 0.0, "swapped": false}
	slog("[scripts] player switch started at frame %d: type %d, %d -> %d" % [vm.frame, type, from, to])
	if type != SWITCH_TYPE_SHORT:
		ui_call("player_switch_fade", {"from": from, "to": to, "type": type, "out_s": SWITCH_OUT_S, "in_s": SWITCH_IN_S})

## GET_IDEAL_PLAYER_SWITCH_TYPE (0xE4B27F02458924A3, INFERRED: (x1, y1, z1, x2, y2, z2) -> int, the two characters'
## places in player_controller_b's switch (0x1880E: compared with 3, SWITCH_TYPE_SHORT, before the switch's sound).
## The thresholds are ours (INFERRED): a short switch within 50 m, medium within 1 km, long beyond.
static func ideal_switch_type(a: Vector3, b: Vector3) -> int:
	var d := a.distance_to(b)
	if d < 50.0:
		return SWITCH_TYPE_SHORT
	return SWITCH_TYPE_MEDIUM if d < 1000.0 else SWITCH_TYPE_LONG

func _advance_switch(delta: float) -> void:
	if player_switch.is_empty():
		return
	if is_short_switch():
		player_switch.t += delta
		if player_switch.t >= SWITCH_SHORT_S:
			player_switch = {}
		return
	var t: float = player_switch.t
	if t < SWITCH_OUT_S:
		player_switch.t = minf(t + delta, SWITCH_OUT_S)
		return
	if t == SWITCH_OUT_S:  # state 8, black: the scripts swap the characters; then the world must be in
		player_switch.held += delta
		var swapped: bool = bool(player_switch.swapped) or _player_handle == int(player_switch.to)
		var w_loaded: Variant = world.get("loaded") if world != null else true
		var ready := swapped and (w_loaded == null or bool(w_loaded))
		if (ready and float(player_switch.held) >= SWITCH_HOLD_S) or float(player_switch.held) >= SWITCH_SWAP_WAIT_S:
			player_switch.t = SWITCH_OUT_S + 0.0001
		return
	player_switch.t = t + delta
	if player_switch.t >= SWITCH_OUT_S + SWITCH_IN_S:
		slog("[scripts] player switch over at frame %d" % vm.frame)
		player_switch = {}

## GET_PLAYER_SWITCH_STATE: 0..12 across the switch (12 = done, also without one); a long switch holds 8 (above).
func switch_state() -> int:
	if player_switch.is_empty():
		return 12
	var t := float(player_switch.t)
	if is_short_switch():
		return mini(12, int(t / SWITCH_SHORT_S * 13.0))
	if t <= SWITCH_OUT_S:
		return mini(8, int(t / SWITCH_OUT_S * 8.0)) if t < SWITCH_OUT_S else 8
	return mini(12, 9 + int((t - SWITCH_OUT_S) / SWITCH_IN_S * 4.0))

## The VR fade of a long switch: 0 open .. 1 black (the rig's SwitchBlink draws it; a short switch blinks instead).
func switch_fade_level() -> float:
	if player_switch.is_empty() or is_short_switch():
		return 0.0
	var t := float(player_switch.t)
	if t <= SWITCH_OUT_S:
		return clampf(t / SWITCH_OUT_S, 0.0, 1.0)
	return clampf(1.0 - (t - SWITCH_OUT_S) / SWITCH_IN_S, 0.0, 1.0)

func change_player_ped(new_h: int) -> bool:
	var old := player_handle()
	var target := entity(new_h)
	if new_h == old or target == null or not is_ped(new_h) or player == null:
		return false
	var at := NativesWorld.gpos(target)
	var yaw := NativesWorld.gyaw(target)
	var new_model := model_name(entity_model(new_h))
	# per-character state the engine holds (round 12; the scripts keep the rest: outfits, weapons by handle, cash by
	# the character's stats, the selector's own records): the player's health and armour (the rig's PlayerHealth) stay
	# with the character left behind, the target's come to the rig; a character sitting in a vehicle is taken over in
	# its seat, and the one left behind stays in the seat the player had
	var old_health := combat.health(old)
	var old_armour := combat.armour(old)
	var new_health := combat.health(new_h)
	var new_armour := combat.armour(new_h)
	var old_veh := ped_vehicle(old)
	var old_seat := -1
	if old_veh != 0:
		var cur: Variant = vehicle_driver.get("current") if vehicle_driver != null and is_instance_valid(vehicle_driver) else null
		old_seat = -1 if cur != null and is_instance_valid(cur) else int(entity_state(old).get("seat", -1))
		player_leave_vehicle()
	var nst0 := entity_state(new_h)
	if nst0.has("body"):
		nst0["body"].call("script_takes")   # (it was staggering from a shot: script_ped_body.gd)
	var new_veh := int(nst0.get("vehicle", 0)) if entity(int(nst0.get("vehicle", 0))) != null else 0
	var new_seat := int(nst0.get("seat", -1))
	if not player_switch.is_empty() and int(player_switch.get("to", 0)) == new_h:
		player_switch.swapped = true
	# the character the player leaves: a script ped of its model, where the player stands, with its outfit
	var left: Node3D
	if ScriptPed.exists(player_model):
		var sp := ScriptPed.new()
		sp.setup(player_model)
		left = sp
	else:
		left = Node3D.new()
		left.name = "ScriptPed_" + player_model
	left.position = NativesWorld.gpos(player)
	left.rotation.y = NativesWorld.gyaw(player)
	if is_inside_tree():
		get_parent().add_child(left)
	var comps: Dictionary = entity_state(old).get("components", {})
	if left is ScriptPed:
		for c in comps:
			(left as ScriptPed).set_component(int(c), comps[c][0], comps[c][1], comps[c][2])
	_entities[old] = left
	left.set_meta("qc_health", old_health)
	var ost := entity_state(old)
	ost["health"] = old_health
	ost["armour"] = old_armour
	if old_veh != 0:
		ost["vehicle"] = old_veh
		ost["last_vehicle"] = old_veh
		ost["seat"] = old_seat
	combat.arm(old)   # (12-24: he holds his gun; the one of his last body went with it)
	# the player takes the target's place
	target.queue_free()
	nst0.erase("gun_node")   # (it goes with the target's body)
	_entities[new_h] = player
	_player_handle = new_h
	if new_model != "":
		player_model = new_model
	# a far switch (the new game's first one: to Michael inside the North Yankton bank) goes through the world's fast
	# travel, so the region and map stream in under the player
	var far: bool = player.is_inside_tree() and NativesWorld.gpos(player).distance_to(at) > TELEPORT_M
	if world != null and world.has_method("teleport_to") and far:
		slog("[scripts] player switch over %.0f m: fast travel to %s" % [NativesWorld.gpos(player).distance_to(at), str(NativesWorld.to_gta(at))])
		world.teleport_to(at, rad_to_deg(yaw))
		_player_last = player.global_position
	else:
		NativesWorld.set_gpos(player, at)
	NativesWorld.set_gyaw(player, yaw)
	if new_health >= ScriptCombat.DEAD_BELOW:
		combat.set_health(new_h, new_health)
	combat.set_armour(new_h, new_armour)
	if new_veh != 0:
		nst0.erase("vehicle")
		nst0.erase("seat")
		seat_player(new_veh, new_seat)
	# VR: the game's switch camera (the sky cam of a long switch, the whip pan of a short one) is replaced by a blink:
	# the view fades out and in around the jump (VR-FORCED: a moving camera the head does not drive causes sickness).
	# The rig / UI side draws it from this call; a far jump is the world's fast travel, which shows its own loading view.
	ui_call("player_switch", {"from": old, "to": new_h, "model": player_model, "type": int(player_switch.get("type", 3)),
		"far": far, "blink_s": SWITCH_BLINK_S})
	# the player's last vehicle is the new character's (carmod_shop asks GET_PLAYERS_LAST_VEHICLE after family1's switch)
	var nst := entity_state(new_h)
	var nveh := int(nst.get("vehicle", nst.get("last_vehicle", 0)))
	if nveh != 0:  # else the player's own last vehicle stays (family1: Franklin takes over at LSC by Michael's car)
		_player_last_vehicle = nveh
	NativesMisc._const(vm, "PLAYER_PED_ID", new_h)
	NativesMisc._const(vm, "GET_PLAYER_PED", new_h)
	_player_outfit(true)
	slog("[scripts] player switch at frame %d: %s (handle %d) -> %s (handle %d)" % [vm.frame, model_name(entity_model(old)), old, player_model, new_h])
	return true

func set_ped_default_components(h: int) -> void:
	entity_state(h)["components"] = {}
	var p := script_ped(h)
	if p != null:
		p.set_default_components()
	if h == _player_handle:
		_player_outfit()

func clear_tasks(h: int) -> void:
	var st := entity_state(h)
	st.erase("tasks")
	st.erase("move")
	scene_remove_entity(h)

## A new primary task given to a ped replaces the sequence it was performing, as in the game (prologue1's
## stage 4 puts the hostages on the floor with TASK_PLAY_ANIM_ADVANCED while their stage-3 sequence runs).
func cancel_sequence(h: int) -> void:
	if h == 0 or not _state.has(h):
		return
	var st: Dictionary = _state[h]
	var keep := []
	for task in st.get("tasks", []):
		if not (task is Array and task[0] == "sequence"):
			keep.push_back(task)
	st["tasks"] = keep
	st.erase("seq_id")
	st.erase("sequence_step")
	st.erase("seq_running")

const TASKS_MAX := 8

func give_task(h: int, task: Array) -> void:
	if h != _player_handle and (_state.get(h, {}) as Dictionary).has("death"):
		return   # (12-24: a dead ped takes no task: NativesWaypoints.advance)
	var tasks: Array = entity_state(h).get_or_add("tasks", [])
	tasks.push_back(task)
	if h == 0 or OLD_HANDLES or tasks.size() <= TASKS_MAX:
		return
	# (12-24) a ped re-tasked for minutes kept every task it was ever given, and its list is walked each frame: only the
	# newest and the latest sequence are ever read
	var seq := -1
	for i in tasks.size():
		if tasks[i] is Array and tasks[i][0] == "sequence":
			seq = i
	entity_state(h)["tasks"] = [task] if seq < 0 or seq == tasks.size() - 1 else [tasks[seq], task]

func open_sequence() -> int:
	var id := _next_sequence
	_next_sequence += 1
	sequences[id] = {"open": true}
	return id

func close_sequence(id: int) -> void:
	if sequences.has(id):
		sequences[id]["open"] = false

## A synchronized scene at a GTA position / rotation (degrees, rotation order 2:
## z yaw, then x pitch, then y roll). Entities tasked into it (peds:
## TASK_SYNCHRONIZED_SCENE, objects and vehicles: PLAY_SYNCHRONIZED_ENTITY_ANIM)
## play their clip at the scene's phase and stand at the scene origin times
## their clip's mover, as the game places them.
func create_scene(at: Vector3, rot: Vector3, owner := 0, internal := false) -> int:
	# the game's scene ids are pool slots: the lowest free one from 0 (a scene is free once it has stopped running;
	# INFERRED: armenian1 stage 2 reads scene 0, an uninitialised static, as Lamar's walk-to-car scene, which is the
	# only scene alive when the stage creates it). The host's own scenes (a TASK_PLAY_ANIM_ADVANCED clip placed at an
	# origin, the initial-offset probe) are no synchronized scenes in the game and take no script slot: prologue1's male
	# hostages play their stage-1 clips that way, and the slot they held read as a running scene at stage 3's start
	# (scene 0, the unset kick-down static), which resumed the wrong scenes and left Brad's paused (0x9310C)
	var id := INTERNAL_SCENE_BASE if internal else 0
	while scenes.has(id) and _scene_slot_busy(id):
		id += 1
	if scenes.has(id):
		_free_scene(id)
	scenes[id] = {"pos": at, "rot": rot, "phase": 0.0, "rate": 1.0, "looped": false, "hold": false, "duration": 0.0,
		"peds": [], "clips": {}, "attached": 0, "frame": vm.frame, "owner": owner}
	return id

const INTERNAL_SCENE_BASE := 0x40000000  # ids of the host's own scenes (above any script pool slot)

## A scene keeps its slot while it runs with entities (or a camera) in it; one nobody was tasked into is let go after a
## second (the game deletes a scene its entities have left).
func _scene_slot_busy(id: int) -> bool:
	var sc: Dictionary = scenes[id]
	if int(sc.get("frame", -1)) >= vm.frame - 30:
		return true
	var held := false
	for h in sc.peds:
		if entity(h) != null:
			held = true
	if not held and not sc.has("cam"):
		return false
	if int(sc.get("owner", 0)) != 0 and not thread_exists(int(sc.owner)):
		return false  # the script that made it has ended (prologue1's door scenes, still posing its props)
	return scene_running(id)

## A finished scene's slot reused: entities still pointing at it (holding its last pose) let go.
func _free_scene(id: int) -> void:
	for h in _state:
		var a: Array = _state[h].get("anim", [])
		if a.size() >= 3 and a[2] == id:
			_state[h].erase("anim")
	scenes.erase(id)

## Scene origin in Godot space (the attached entity's transform when attached:
## the scene's position / rotation are then offsets from it).
func scene_origin(id: int) -> Transform3D:
	var sc: Dictionary = scenes.get(id, {})
	if sc.is_empty():
		return Transform3D.IDENTITY
	var r: Vector3 = sc.rot
	# GTA axes -> Godot: z (up) -> y, x -> x, y -> -z
	var b := Basis(Vector3.UP, deg_to_rad(r.z)) * Basis(Vector3.RIGHT, deg_to_rad(r.x)) * Basis(Vector3.BACK, -deg_to_rad(r.y))
	var local := Transform3D(b, sc.pos)
	var att: int = sc.get("attached", 0)
	if att != 0:
		var n := entity(att)
		if n != null:
			# pos / rot are offsets in the frame of the entity's bone (ATTACH_SYNCHRONIZED_SCENE_TO_ENTITY's bone index;
			# missions round 19: entity_bones.gd), its root for -1 (same axis mapping)
			return EntityBones.bone_world(self, att, int(sc.get("attached_bone", -1))) * local
	return local

## GET_ANIM_INITIAL_OFFSET_POSITION / _ROTATION: where a clip played in a scene at (pos, rot) (GTA position,
## degrees) puts its entity's root at the clip's phase (0 = start, 1 = end), in GTA space (the ped root, as
## GET_ENTITY_COORDS reads it). The phase is the native's p8 (missions round 18, INFERRED from use: family1 asks
## onBoom_dropToCar_J at 1.0 for where Jimmy lands after the drop, then blends the catch scene's origin from there;
## read as the start, the offset began ~2 m off and Jimmy never landed).
func anim_initial_offset(dict: String, anim: String, pos: Vector3, rot: Vector3, phase := 0.0) -> Transform3D:
	var id := create_scene(NativesWorld.to_godot(pos.x, pos.y, pos.z), rot, 0, true)
	var w := scene_origin(id)
	scenes.erase(id)
	if ClipDicts.has_clip(dict.to_lower(), anim.to_lower()):
		var t := clampf(phase, 0.0, 1.0) * ClipDicts.clip_length(dict.to_lower(), anim.to_lower())
		w = w * scene_mover(dict.to_lower(), anim.to_lower(), t)
	else:
		gap("anim", "%s/%s" % [dict, anim])
	return w

## A map-placed object of a model near a GTA position (MapObjects: gamedata/map_objects.json), as an
## entity handle: registered the first time a script asks (a logical node at the placement; the same
## handle afterwards). 0 when the map places no such object there, recorded as a gap.
var _map_objects := {}  # "model@x,y,z" -> handle

func map_object(model_hash: int, at: Vector3, radius: float) -> int:
	var p := MapObjects.nearest(model_hash, at, radius)
	if p.is_empty():
		gap("map object", "%08x" % (model_hash & 0xFFFFFFFF))
		return 0
	var key := "%08x@%.2f,%.2f,%.2f" % [model_hash & 0xFFFFFFFF, p[0], p[1], p[2]]
	var h: int = _map_objects.get(key, 0)
	if h != 0 and entity(h) != null:
		return h
	var n := Node3D.new()
	n.name = "MapObject_%s" % MapObjects.model_name(model_hash)
	n.position = NativesWorld.to_godot(p[0], p[1], p[2])
	n.rotation.y = deg_to_rad(float(p[3]))
	h = register_entity(n, "object", YscVm.wrap32(model_hash))
	entity_state(h)["ambient"] = true  # a map placement, no script's
	_map_handles[h] = true
	_active_n = -1
	_map_objects[key] = h
	return h

## PLAY_SYNCHRONIZED_CAM_ANIM: a script camera plays a camera clip in the scene. That starts the scene
## clock like a tasked entity does (a scene can hold only a camera: prologue1's blend-out after pro_mcs_1),
## and the clip's length is the scene's duration when no entity clip set one. The view itself stays the
## headset's (VR); the camera keeps the clip for the script's queries.
func scene_add_cam(id: int, cam: int, dict: String, anim: String) -> bool:
	var sc: Dictionary = scenes.get(id, {})
	if sc.is_empty():
		return false
	sc["cam"] = [cam, dict.to_lower(), anim.to_lower()]
	sc.duration = maxf(sc.duration, anim_length(dict, anim))
	if cams.has(cam):
		cams[cam]["scene"] = id
		cams[cam]["anim"] = [dict.to_lower(), anim.to_lower()]
	return true

func scene_add_ped(id: int, ped: int, dict: String, anim: String) -> void:
	scene_add_entity(id, ped, dict, anim)

func scene_add_entity(id: int, h: int, dict: String, anim: String) -> void:
	var sc: Dictionary = scenes.get(id, {})
	entity_state(h).erase("scene_flags")   # (TASK_SYNCHRONIZED_SCENE sets them after this)
	if sc.is_empty() or entity(h) == null:
		return  # no such entity (e.g. the male hostages, which come from the pro_mcs_1 cutscene's entities)
	# a ped is in one scene at a time: left in its previous one, that scene went on posing it once a later task
	# (a waypoint route) ended, and put it back at its old clip's end (prologue1: Trevor never reached the vault)
	for other in scenes:
		if other != id and h in scenes[other].peds:
			scenes[other].peds.erase(h)
			scenes[other].clips.erase(h)
	if not h in sc.peds:
		sc.peds.push_back(h)
	sc["had_entities"] = true
	sc.clips[h] = [dict.to_lower(), anim.to_lower()]
	entity_state(h)["anim"] = [dict.to_lower(), anim.to_lower(), id]
	if scene_log.size() < 1000:
		var mn := model_name(entity_model(h))
		scene_log.push_back([vm.frame, id, mn if mn != "" else "handle %d model 0x%08X" % [h, entity_model(h) & 0xFFFFFFFF],
			dict.to_lower(), anim.to_lower(), NativesWorld.to_gta(sc.pos), [sc.rot.x, sc.rot.y, sc.rot.z], sc.get("attached", 0)])
	# one scene clock for every entity: the scene lasts as long as its longest clip and each
	# entity's clip plays at the scene's time (PRO_IG_1: Michael's body clip and the camera end at
	# 16.03 s, the others, Michael's facial clip included, at 28.97 s)
	sc.duration = maxf(sc.duration, anim_length(dict, anim))
	_pose_scene_entity(id, h)

func scene_remove_entity(h: int) -> void:
	var st := entity_state(h)
	var a: Array = st.get("anim", [])
	if a.size() >= 3 and a[2] >= 0 and scenes.has(a[2]):
		scenes[a[2]].peds.erase(h)
		scenes[a[2]].clips.erase(h)
	st.erase("anim")
	if h == _player_handle and player_body() != null:
		player_body().end_scripted()

## A scene runs until its phase reaches 1, and still reads as running in the frame it gets there (the game
## keeps a finished scene for that frame: prologue1 ends its blend-out stage on running AND phase >= 1).
## A finished scene that still holds a ped (one not given another task since) stays running at phase 1:
## prologue1's stage 4 moves the female hostage on to her cupboard idle on running AND phase == 1, long
## after her scene (started at phase 0.883) has finished.
func scene_running(id: int) -> bool:
	var sc: Dictionary = scenes.get(id, {})
	if sc.is_empty():
		return false
	# every entity tasked into it has left (re-tasked or cleared) and no camera plays it: the game deletes such a
	# scene, so it no longer runs, looped or not (prologue1: Trevor's looped idle scene, left at stage 1's start, read as
	# running at stage 3's first frame, scene 0 being the unset kick-down static there; INFERRED)
	if sc.get("had_entities", false) and sc.peds.is_empty() and not sc.has("cam"):
		return false
	if sc.looped or sc.hold or sc.phase < 1.0 or int(sc.get("ended_frame", -1)) >= vm.frame - 1:
		return true
	for h in sc.peds:
		var a: Array = _state.get(h, {}).get("anim", [])
		if a.size() >= 3 and a[2] == id and entity(h) != null:
			return true
	return false

## The scene's own clock is still running (its tasked entities are playing, not holding its end).
func scene_playing(id: int) -> bool:
	var sc: Dictionary = scenes.get(id, {})
	return not sc.is_empty() and (sc.looped or sc.hold or sc.phase < 1.0)

func _advance_scenes(delta: float) -> void:
	for id in scenes:
		var sc: Dictionary = scenes[id]
		if sc.peds.is_empty() and not sc.has("cam"):
			continue  # a scene starts when an entity (or a camera) is tasked into it
		# the frame an entity is tasked it stands at the scene's phase (0, or what the script set);
		# from the next frame the scene clock runs
		var d: float = sc.duration if sc.duration > 0.0 else NativesMission.DEFAULT_SCENE_SECONDS
		sc.phase += delta * sc.rate / d
		if sc.phase >= 1.0:
			if not sc.looped and not sc.has("ended_frame"):
				sc["ended_frame"] = vm.frame
			sc.phase = fmod(sc.phase, 1.0) if sc.looped else 1.0
		for h in sc.peds.duplicate():
			# a ped the scene has let go of (its end, below) is no longer posed by it: it keeps that pose until its next task
			# moves it (franklin0's Chop, sent on after his hump-exit scene, stayed pinned at its last frame)
			if sc.get("released", {}).has(h):
				continue
			_pose_scene_entity(id, h)
		# a scene that has played to its end, neither looped nor holding its last frame, ends its peds' scene tasks (they
		# stay in its last pose until re-tasked), so it no longer runs (missions round 17: franklin0 goes on to the foot
		# chase once D's fence-climb scene has ended, 0x92BF8; INFERRED: one frame after the end, the old grace)
		if not sc.looped and not sc.hold and sc.has("ended_frame") and vm.frame > int(sc.ended_frame) + 1:
			for h in sc.peds:
				var pa: Array = _state.get(h, {}).get("anim", [])
				if pa.size() >= 3 and pa[2] == id:
					_state[h].erase("anim")
				sc.get_or_add("released", {})[h] = true
		# the player's body returns to the player when its clip (or the scene) has ended
		var body := player_body()
		if body != null and body.scripted and sc.clips.has(_player_handle):
			var pc: Array = sc.clips[_player_handle]
			var plen := ClipDicts.clip_length(pc[0], pc[1])
			if not scene_running(id) or sc.phase * sc.duration >= plen:
				var root := scene_origin(id) * scene_mover(pc[0], pc[1], plen)
				body.end_scripted(Transform3D(Basis(Vector3.UP, root.basis.get_euler().y),
					root.origin - Vector3(0.0, NativesWorld.PED_ROOT_HEIGHT, 0.0)))

## A scene clip's mover at 	 in the scene's frame. Most mission clips put their entity near the scene origin (PRO_IG_1:
## within a few metres, the ped root at z 1.0). Some were authored in another frame: armenian2's missarmenian2_mcs_5 starts
## its bike and rider 112.9 m from the scene origin the script gives (by the gates), and only the clip's path taken from
## its first frame ends where the script waits for the bike (the gate area, 0x4905C); placed absolutely it never does.
## So a clip whose first mover lies beyond SCENE_FRAME_M from the origin runs from the origin: its horizontal start is
## subtracted, rotation and height kept (INFERRED rule). The threshold lies between the largest offset seen placed
## absolutely and the smallest seen needing the shift: prologue1 walks the player 8.3 m to duck_shutter_player0's start
## (9.2 m from its origin) and checks him there within 0.2 m; armenian3's climb_in_window_v2 starts 15.8 m away
## horizontally although its origin (-802.4, 166.3, 70.6) lies right under the bathroom window and its height (+5.85 m,
## the roof) is right, and the stage cancels the walk to the start once the player leaves the 2 m strip by the window
## (0x82FCD): only the shifted start lies in that strip. armenian1's arm1_int_leadout_gatewalk_lam (24.3 m) moved
## to the shifted side with it; nothing on the chain checks Lamar's place during that walk.
const SCENE_FRAME_M := 12.0
func scene_mover(dict: String, clip: String, t: float) -> Transform3D:
	var m := ClipDicts.mover(dict, clip, t)
	var m0 := ClipDicts.mover(dict, clip, 0.0)
	if Vector2(m0.origin.x, m0.origin.z).length() > SCENE_FRAME_M:
		m.origin -= Vector3(m0.origin.x, 0.0, m0.origin.z)
	return m

## Places and poses one scene entity at the scene's phase: clip time = phase x the
## entity's own clip length; root = scene origin x the clip's mover at that time.
func _pose_scene_entity(id: int, h: int) -> void:
	var sc: Dictionary = scenes[id]
	var n := entity(h)
	var c: Array = sc.clips.get(h, [])
	if n == null or c.is_empty() or not ClipDicts.has_clip(c[0], c[1]):
		return
	var length := ClipDicts.clip_length(c[0], c[1])
	var t: float = minf(sc.phase * sc.duration, length) if sc.duration > 0.0 else sc.phase * length
	if sc.looped and sc.duration > 0.0 and length > 0.0:
		t = fmod(sc.phase * sc.duration, length)
	var info := ClipDicts.clip_info(c[0], c[1])
	if bool(info.get("mover", false)):
		var w := scene_origin(id) * scene_mover(c[0], c[1], t)
		var body := player_body() if h == _player_handle else null
		if body != null:
			# the VR player: the body plays the clip where the scene puts it; the view is never animated
			# (VrBody places it behind fades at the clip's start, on drift and at its end)
			if t < ClipDicts.clip_length(c[0], c[1]) or not body.scripted:
				body.pose_scripted(c[0], c[1], t, sc.phase * sc.duration if sc.duration > 0.0 else t, w)
			return
		if h == _player_handle and t >= length:
			return  # without a body (headless, desktop rig) the player follows its clip and is free at its end
		if is_ped(h):
			w.origin.y -= NativesWorld.PED_ROOT_HEIGHT
			w.basis = Basis(Vector3.UP, w.basis.get_euler().y)  # peds stay upright
		if n.is_inside_tree():
			n.global_transform = w
		else:
			n.transform = w
	if n is ScriptPed:
		# the face runs on the scene clock: Michael's facial clip lasts the whole 28.97 s scene
		# while his body clip ends at 16.03 s
		(n as ScriptPed).pose_clip(c[0], c[1], t, sc.phase * sc.duration if sc.duration > 0.0 else t)

# -- clip dictionaries and TASK_PLAY_ANIM ------------------------------------------------
func request_anim_dict(dict: String) -> void:
	anim_dicts.get_or_add(dict.to_lower(), vm.frame)
	ClipDicts.request(dict, get_instance_id())   # (its clips stream in: memory round 10-31)

## A requested dictionary is loaded once every exported clip of it has streamed in (gamedata/anims or the
## population's clips; ClipDicts.ready, at the earliest the next frame); missing ones are gaps (loaded only with
## assume_assets).
func anim_dict_loaded(dict: String) -> bool:
	var d := dict.to_lower()
	if not anim_dicts.has(d) or anim_dicts[d] >= vm.frame:
		return false
	if ClipDicts.has_dict(d) or ClipDicts.has_pop_dict(d):
		return ClipDicts.ready(d)
	gap("clip dictionary", d)
	return assume_assets or assumed_assets.has("clip dictionary: " + d)

## TASK_PLAY_ANIM / _ADVANCED. flags: 1 loop, 2 hold the last frame; duration_ms
## -1 = the clip's length; start_phase 0..1; origin (ADVANCED): the clip's mover
## is applied from that GTA position / rotation, like a one-entity scene.
func play_anim(h: int, dict: String, clip: String, rate: float, duration_ms: int, flags: int, start_phase := 0.0,
		origin = null) -> void:
	if h == 0:  # inside OPEN_SEQUENCE_TASK: the clip becomes a step of the sequence being built
		for id in sequences:
			if sequences[id].get("open", false):
				sequences[id].get_or_add("tasks", []).push_back(["anim", dict, clip, rate, duration_ms, flags, start_phase, origin])
				return
		return
	var st := entity_state(h)
	scene_remove_entity(h)
	var length := anim_length(dict, clip)
	st["anim"] = [dict.to_lower(), clip.to_lower(), -1]  # -1: a clip task, not a scene
	st["anim_t"] = start_phase * length
	st["anim_rate"] = rate if rate > 0.0 else 1.0
	st["anim_flags"] = flags
	st["anim_left"] = duration_ms / 1000.0 if duration_ms > 0 else -1.0
	st["anim_len"] = length
	if origin != null:
		var sid := create_scene(origin[0], origin[1], 0, true)
		scenes[sid]["phase"] = start_phase
		scenes[sid]["rate"] = st["anim_rate"]
		scenes[sid]["looped"] = flags & 1 != 0
		scenes[sid]["hold"] = flags & 2 != 0
		scene_add_entity(sid, h, dict, clip)
		return
	_pose_anim(h, dict, clip, st["anim_t"])

## A TASK_PLAY_ANIM clip (no scene) on a script ped, or on the VR body where the player stands.
func _pose_anim(h: int, dict: String, clip: String, t: float) -> void:
	var p := script_ped(h)
	if p != null:
		p.pose_clip(dict, clip, t)
	elif h == _player_handle and player_body() != null and player.is_inside_tree():
		var w := player.global_transform
		w.origin.y += NativesWorld.PED_ROOT_HEIGHT
		player_body().pose_scripted(dict, clip, t, t, w)

func stop_anim(h: int, dict: String, clip: String) -> void:
	var a: Array = entity_state(h).get("anim", [])
	if a.size() >= 2 and (dict == "" or (a[0] == dict.to_lower() and a[1] == clip.to_lower())):
		scene_remove_entity(h)

func _advance_anims(delta: float) -> void:
	for h in _state:
		var st: Dictionary = _state[h]
		if not st.has("anim_t"):
			continue
		var a: Array = st.get("anim", [])
		if a.size() < 3 or a[2] >= 0:
			continue
		var length: float = st.get("anim_len", 0.0)
		var t: float = st.anim_t + delta * st.anim_rate
		if st.anim_left >= 0.0:  # an explicit duration ends the task (looped or not)
			st.anim_left -= delta
			if st.anim_left <= 0.0:
				scene_remove_entity(h)
				continue
		if length > 0.0 and t >= length:
			if st.anim_flags & 1 != 0:
				t = fmod(t, length)
			elif st.anim_flags & 2 != 0:
				t = length
			else:
				scene_remove_entity(h)
				continue
		st.anim_t = t
		_pose_anim(h, a[0], a[1], t)

## GET_ENTITY_ANIM_CURRENT_TIME: the anim's phase (0..1), -1 when the entity is not playing it.
func anim_phase(h: int, dict: String, clip: String) -> float:
	var a: Array = entity_state(h).get("anim", [])
	if a.size() < 3 or a[0] != dict.to_lower() or a[1] != clip.to_lower():
		return -1.0
	if a[2] >= 0:
		return scenes.get(a[2], {}).get("phase", 0.0)
	var st := entity_state(h)
	var length: float = st.get("anim_len", 0.0)
	return clampf(st.get("anim_t", 0.0) / length, 0.0, 1.0) if length > 0.0 else 0.0

func set_anim_phase(h: int, dict: String, clip: String, phase: float) -> void:
	var a: Array = entity_state(h).get("anim", [])
	if a.size() < 3 or a[0] != dict.to_lower() or a[1] != clip.to_lower():
		return
	if a[2] >= 0 and scenes.has(a[2]):
		scenes[a[2]]["phase"] = clampf(phase, 0.0, 1.0)
	else:
		entity_state(h)["anim_t"] = clampf(phase, 0.0, 1.0) * float(entity_state(h).get("anim_len", 0.0))

## Clip length (seconds) from the exported clip dictionaries (gamedata/anims, then the
## population's clips); 0 and a gap when not exported.
func anim_length(dict: String, anim: String) -> float:
	var l := ClipDicts.clip_length(dict, anim)
	if l > 0.0:
		return l
	var lib: AnimationLibrary = AmbientPed.library(dict.to_lower())
	if lib != null and lib.has_animation(anim.to_lower()):
		return lib.get_animation(anim.to_lower()).length
	gap("anim clip", "%s/%s" % [dict, anim])
	return 0.0

# -- vehicle recordings ----------------------------------------------------------------
func request_recording(n: int, set_name: String) -> void:
	_recordings.get_or_add("%s|%d" % [set_name.to_lower(), n], vm.frame)

## Loaded from the next frame once requested, when exported (gamedata/recordings).
func recording_loaded(n: int, set_name: String) -> bool:
	var k := "%s|%d" % [set_name.to_lower(), n]
	if not _recordings.has(k) or _recordings[k] >= vm.frame:
		return false
	if VehicleRecording.exists(set_name, n):
		return true
	gap("vehicle recording", VehicleRecording.file_name(set_name, n))
	return assume_assets or assumed_assets.has("vehicle recording: " + VehicleRecording.file_name(set_name, n))

func recording(n: int, set_name: String) -> VehicleRecording:
	var r := VehicleRecording.get_recording(set_name, n)
	if r == null:
		gap("vehicle recording data", VehicleRecording.file_name(set_name, n))
	return r

## START_PLAYBACK_RECORDED_VEHICLE: the vehicle follows the recording from its start.
func start_playback(veh: int, n: int, set_name: String, skip_ms := 0.0) -> void:
	var r := recording(n, set_name)
	var pb := {"rec": n, "set": set_name.to_lower(), "time": skip_ms, "speed": 1.0, "paused": false, "data": r}
	var en := entity(veh)
	if en != null:
		var gp := NativesWorld.gpos(en)
		pb["from"] = Vector3(gp.x, -gp.z, gp.y)   # (GTA axes: where it stood, for playback_ai_revert)
		pb["frame"] = vm.frame
	entity_state(veh)["playback"] = pb
	_apply_playback(veh)

## SET_PLAYBACK_TO_USE_AI_TRY_TO_REVERT_BACK_LATER (missions round 28, INFERRED): the vehicle drives on from where it is
## and rejoins its recording later. A playback started this frame resumes at the recording's sample nearest the place
## the vehicle was started from (The Jewel Store Job restarts a fallen crew bike's getaway recording, jhuber650, with
## it, 0x94DF5; read from the recording's start, the bike was put back at the store, 600 m behind, and the mission
## failed on the crew lost). QC_OLD_PLAYBACK_AI=1: the call does nothing (the recording's start, as before).
func playback_ai_revert(veh: int) -> void:
	if OS.get_environment("QC_OLD_PLAYBACK_AI") == "1":
		return
	var pb: Dictionary = entity_state(veh).get("playback", {})
	var r: VehicleRecording = pb.get("data")
	# (a playback the script skipped into itself, SKIP_TIME_IN_PLAYBACK_RECORDED_VEHICLE, keeps its time: the storm
	# drain's jump, 0x95357)
	if r == null or not pb.has("from") or int(pb.get("frame", -1)) != vm.frame or float(pb.get("time", 0.0)) > 0.0:
		return
	var from: Vector3 = pb["from"]
	var best := 0.0
	var bd := INF
	for row in r.rows:
		var d := Vector3(float(row[1]), float(row[2]), float(row[3])).distance_squared_to(from)
		if d < bd:
			bd = d
			best = float(row[0])
	pb["time"] = best * 1000.0
	_apply_playback(veh)

func stop_playback(veh: int) -> void:
	var st := entity_state(veh)
	var pb: Dictionary = st.get("playback", {})
	st.erase("playback")
	var n := entity(veh)
	if n is RigidBody3D and not pb.is_empty():
		var rb := n as RigidBody3D
		rb.freeze = false
		var r: VehicleRecording = pb.get("data")
		if r != null:
			var s := r.sample(pb.time / 1000.0)
			var v: Vector3 = s["vel"]
			rb.linear_velocity = Vector3(v.x, v.z, -v.y)

func playback_going_on(veh: int) -> bool:
	return entity_state(veh).has("playback")

func _apply_playback(veh: int) -> void:
	var pb: Dictionary = entity_state(veh).get("playback", {})
	var r: VehicleRecording = pb.get("data")
	var n := entity(veh)
	if r == null or n == null:
		return
	var xf := VehicleRecording.to_godot(r.sample(pb.time / 1000.0))
	if n is RigidBody3D:
		(n as RigidBody3D).freeze = true
	if n.is_inside_tree():
		n.global_transform = xf
	else:
		n.transform = xf

func _advance_playbacks(delta: float) -> void:
	for h in _state.keys():
		if not _state[h].has("playback"):
			continue
		var pb: Dictionary = _state[h].get("playback", {})
		if pb.is_empty() or pb.paused:
			continue
		pb.time += delta * 1000.0 * pb.speed
		var r: VehicleRecording = pb.get("data")
		if r != null and pb.time >= r.duration * 1000.0:
			pb.time = r.duration * 1000.0
			_apply_playback(h)
			stop_playback(h)
			continue
		_apply_playback(h)

var cutscene := {}  # the requested mocap cutscene: name, frame, loaded, playing, components
## the cutscene runtime (scripts/cutscene/cutscene_runtime.gd), installed with the CUTSCENE natives
var cutscene_runtime: CutsceneRuntime

var cutscenes_requested := {}  ## every cutscene a script asked for (the story pack's list)

func request_cutscene(cut_name: String) -> void:
	cutscenes_requested[cut_name.to_lower()] = true
	cutscene = {"name": cut_name.to_lower(), "frame": vm.frame, "loaded": false, "playing": false}

## A requested cutscene is loaded from the next frame once its data exists (.cut + anims: not
## converted yet, so only with assume_assets; recorded as a gap).
func cutscene_loaded(cut_name: String) -> bool:
	if cutscene.is_empty() or (cut_name != "" and cut_name.to_lower() != cutscene.name) or cutscene.frame >= vm.frame:
		return false
	gap("cutscene", cutscene.name)
	var ok := assume_assets or assume_kinds.has("cutscene")
	cutscene["loaded"] = ok
	return ok

## A stable interior handle per interior type and (rounded) position; 0 is "none". When the world's
## interior index knows the MLO, the handle is that instance's (any point inside gives the same one).
func interior_handle(type_name: String, at: Vector3) -> int:
	var e := _interior_entry(at, type_name)
	if not e.is_empty():
		type_name = e["name"]
		# the instance's own position (else its rooms' centre, Godot axes): one handle for any point inside
		var c: Array = e.get("centre", [at.x, at.z, -at.y])
		var gp: Array = e.get("gta_position", [c[0], -float(c[2]), c[1]])
		at = Vector3(gp[0], gp[1], gp[2])
	elif MissionInteriors.has(type_name):
		# an interior the pack does not carry, from the missions' room index: its placement's position names it
		var pp := MissionInteriors.placement_near(type_name, at)
		if pp != Vector3.INF:
			at = pp
	var k := "%s|%d|%d|%d" % [type_name.to_lower(), roundi(at.x), roundi(at.y), roundi(at.z)]
	if not _interiors.has(k) and not e.is_empty():
		# the same instance described by two sources (the pack's index and the streamed interiors place it a few
		# metres apart): one handle within 15 m
		for k2 in _interiors:
			var pz: PackedStringArray = String(k2).split("|")
			if pz.size() == 4 and pz[0] == type_name.to_lower() and at.distance_to(Vector3(float(pz[1]), float(pz[2]), float(pz[3]))) < 15.0:
				return _interiors[k2]
	if not _interiors.has(k):
		_interiors[k] = _interiors.size() + 1
		_interior_names[_interiors[k]] = type_name.to_lower()
	return _interiors[k]

## The interior (handle) at a GTA position, from the world's interior index; 0 when none is known.
## `type_hash` (joaat of the MLO name) narrows it, as GET_INTERIOR_AT_COORDS_WITH_TYPEHASH does.
## Without a world index (headless) every point gets a stable handle, as GET_INTERIOR_AT_COORDS_WITH_TYPE
## does, so scripts waiting on IS_INTERIOR_READY go on.
##
## Main-thread round 4 (11-10): the answer is kept for the tick. shop_controller and main ask GET_INTERIOR_FROM_ENTITY
## of the player ~2.5 times a frame, the same point each time. The memo is keyed by the point and the type hash (not
## the entity: a moved entity is another point), emptied at every VM tick, and emptied inside a tick when what the
## lookup reads has changed: MapState.revision (every IPL request / removal and story-state change bumps it) and the
## handle table's size (a new interior handle; the table only grows). Nothing else the lookup reads can change inside
## a tick (the world's index and the streamed list change in the streamer's own frame step, never under a native).
## QC_OLD_INTERIOR_MEMO=1: every ask computed.
static var OLD_INTERIOR_MEMO := OS.get_environment("QC_OLD_INTERIOR_MEMO") == "1"
var _ia_memo := {}
var _ia_rev = null
var _ia_n := -1
var interior_asks := 0
var interior_memo_hits := 0

func interior_at(at: Vector3, type_hash: int = 0) -> int:
	if OLD_INTERIOR_MEMO:
		return _interior_at(at, type_hash)
	interior_asks += 1
	if _ia_n != _interiors.size() or _ia_rev != MapState.revision:
		_ia_memo.clear()
		_ia_n = _interiors.size()
		_ia_rev = MapState.revision
	var key = at if type_hash == 0 else [at, type_hash]
	var got = _ia_memo.get(key)
	if got != null:
		interior_memo_hits += 1
		return got
	var r := _interior_at(at, type_hash)
	# (the lookup itself can make a handle or begin MapState's session: the other answers go, this one is the new state's)
	if _ia_n != _interiors.size() or _ia_rev != MapState.revision:
		_ia_memo.clear()
		_ia_n = _interiors.size()
		_ia_rev = MapState.revision
	_ia_memo[key] = r
	return r

## The handle table's keys parsed once ("type|x|y|z" -> [type, position, handle, a named non-mission MLO]): the headless
## lookups below split every key at every ask (0.9 ms an ask in the VM bench with ~40 handles). Same order, same tests.
var _interiors_parsed: Array = []
var _interiors_parsed_n := -1

func _interior_keys() -> Array:
	if _interiors_parsed_n != _interiors.size():
		_interiors_parsed = []
		for k in _interiors:
			var pz: PackedStringArray = String(k).split("|")
			if pz.size() == 4:
				_interiors_parsed.append([pz[0], Vector3(float(pz[1]), float(pz[2]), float(pz[3])), _interiors[k],
					pz[0] != "interior" and not MissionInteriors.has(pz[0])])
		_interiors_parsed_n = _interiors.size()
	return _interiors_parsed

func _interior_at(at: Vector3, type_hash: int = 0) -> int:
	# missions round 23: the interiors the pack does not carry but missions test (MissionInteriors, their rooms' boxes)
	var mi := MissionInteriors.at(at)
	if not mi.is_empty() and (type_hash == 0 or (YscVm.joaat(String(mi[0])) & 0xFFFFFFFF) == (type_hash & 0xFFFFFFFF)):
		return interior_handle(String(mi[0]), mi[1])
	var idx = world.get("interiors") if world != null else null
	if idx == null or not "entries" in idx:
		# headless (no interior index): a point within 30 m of an interior a script already named by its MLO
		# (GET_INTERIOR_AT_COORDS_WITH_TYPE) is in that one, so GET_INTERIOR_FROM_ENTITY can match it (shop_controller
		# compares the two before it launches a shop's script)
		if type_hash == 0:
			var best := 0
			var bd := 30.0
			if OLD_INTERIOR_MEMO:
				for k in _interiors:
					var pz: PackedStringArray = String(k).split("|")
					# (a mission interior's rooms decide above: being near it is not being in it)
					if pz.size() == 4 and pz[0] != "interior" and not MissionInteriors.has(pz[0]):
						var d := at.distance_to(Vector3(float(pz[1]), float(pz[2]), float(pz[3])))
						if d < bd:
							bd = d
							best = _interiors[k]
			else:
				for pk in _interior_keys():
					if pk[3]:
						var d2 := at.distance_to(pk[1])
						if d2 < bd:
							bd = d2
							best = pk[2]
			if best != 0:
				return best
		return interior_handle("%08x" % (type_hash & 0xFFFFFFFF) if type_hash != 0 else "interior", at)
	var e := _interior_entry(at, "", type_hash)
	return 0 if e.is_empty() else interior_handle(e["name"], at)

## The nearest script entity of a kind ("vehicle" / "object" / "ped") and model (0 = any) within
## `radius` of a GTA position; 0 when none. Map objects (not script entities) are not searched yet.
## The handles of every live entity of a kind ("ped", "vehicle", "object").
func entity_handles_of(kind: String) -> Array:
	var out := []
	for h in _entities:
		if _kinds.get(h, "") == kind:
			out.push_back(h)
	return out

func closest_entity(kind: String, at: Vector3, radius: float, model_hash: int) -> int:
	var best := 0
	var best_d := radius
	for h in _entities:
		if _kinds.get(h, "") != kind or (model_hash != 0 and (int(_models.get(h, 0)) & 0xFFFFFFFF) != (model_hash & 0xFFFFFFFF)):
			continue
		var n: Node3D = entity(h)
		if n == null:
			continue
		var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
		var d := at.distance_to(Vector3(g[0], g[1], g[2]))
		if d <= best_d:
			best = h
			best_d = d
	return best

func interior_name(h: int) -> String:
	return _interior_names.get(h, "")

## The index entry (scripts/world/quest_interiors.gd) whose rooms contain `at` (GTA coordinates),
## optionally of one type; {} without a world or when none matches.
## The Quest pack's streamed interiors (gamedata/quest_interiors/interiors.json, 452 MLOs): QuestInteriors.entries holds
## only its prototype index (1 entry on the headset pack), so GET_INTERIOR_AT_COORDS at Simeon's showroom answered 0,
## IS_INTERIOR_READY(0) stayed false and armenian2's trigger scene never started with the world loaded.
const InteriorIndexScan := preload("res://scripts/script_vm/interior_index.gd")
const STREAMED_INTERIORS := "res://gamedata/quest_interiors/interiors.json"
static var _streamed_interiors = null

## (missions round 28: the file is regenerated by converter/streamed_interiors.py, 452 placements; it was lost on 11-07,
## when every room key read 0 and lester1's clothes store never offered its browse. Round 27's fallback to the island
## pack's index is gone: that index leaves out the story-state interiors, v_carshowroom among them)
static func streamed_interiors() -> Array:
	if _streamed_interiors == null:
		_streamed_interiors = []
		if not FileAccess.file_exists(STREAMED_INTERIORS):
			push_warning("ScriptHost: %s is missing (converter/streamed_interiors.py): no room keys" % STREAMED_INTERIORS)
		else:
			var d = JSON.parse_string(FileAccess.get_file_as_string(STREAMED_INTERIORS))
			if d is Dictionary:
				_streamed_interiors = d.get("interiors", [])
				# memory in play (11-11): the scripts' index reads names, boxes, rooms and portals; each entry's "lights"
				# (88 % of the file: 30 MB / 480k allocations parsed, a second copy of what the streamer holds) are never
				# read from here (QuestInteriors takes them from the streamer's entries). QC_OLD_INTERIOR_LIGHTS=1: kept.
				if OS.get_environment("QC_OLD_INTERIOR_LIGHTS") != "1":
					for e in _streamed_interiors:
						if e is Dictionary:
							(e as Dictionary).erase("lights")
	return _streamed_interiors

func _interior_entry(at: Vector3, type_name: String = "", type_hash: int = 0) -> Dictionary:
	var idx = world.get("interiors") if world != null else null
	if idx == null or not "entries" in idx:
		return {}
	var g := Vector3(at.x, at.z, -at.y)  # Godot axes, as the index's centres
	var best := {}
	var best_d := INF
	# (story-state interiors: the story layers' own entries while their IPL is on, scripts/world/story_layers.gd)
	# (VM perf round: the cell's candidates only, same order and filters; QC_OLD_INTERIOR_SCAN=1 every entry)
	for e in InteriorIndexScan.entry_candidates(idx.entries, g, self):
		var nm: String = String(e.get("name", "")).to_lower()
		if type_name != "" and nm != type_name.to_lower():
			continue
		if type_hash != 0 and (YscVm.joaat(nm) & 0xFFFFFFFF) != (type_hash & 0xFFFFFFFF):
			continue
		var c: Array = e.get("centre", [0, 0, 0])
		var d := g.distance_to(Vector3(c[0], c[1], c[2]))
		if d < float(e.get("radius", 60.0)) - 25.0 and d < best_d:  # within the rooms' extent
			best = e
			best_d = d
	return best

## Interior entity sets: the streamer shows / hides the set's entities; the state is kept here too so
## scripts read back what they set even without a world (headless).
func set_entity_set(h: int, set_name: String, on: bool) -> void:
	var nm := interior_name(h)
	entity_sets["%s|%s" % [nm, set_name.to_lower()]] = on
	var st = world.get("streamer") if world != null else null
	if st != null and st.has_method("set_entity_set") and nm != "":
		if not st.set_entity_set(nm, set_name, on):
			gap("entity set", "%s/%s" % [nm, set_name])

func is_entity_set_active(h: int, set_name: String) -> bool:
	var nm := interior_name(h)
	var k := "%s|%s" % [nm, set_name.to_lower()]
	if entity_sets.has(k):
		return entity_sets[k]
	var st = world.get("streamer") if world != null else null
	if st != null and st.has_method("is_entity_set_active") and nm != "":
		return st.is_entity_set_active(nm, set_name)
	return false

func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and control_source != null:
		control_source.on_mouse_motion(event.relative)

## -1..1 value of a control action's axis (0 when the action is disabled this frame and `respect_disable`).
func xr_input() -> bool:
	var lh = player.get("left_hand") if player != null else null
	return lh != null and lh is XRController3D and lh.get_is_active()

func control_axis(action: int, respect_disable: bool) -> float:
	if respect_disable and disabled_controls.has(action):
		return 0.0
	return control_axes.get(action, 0.0)

## PAD state of a control action: which 0 pressed, 1 just pressed, 2 just released.
## Handles of every registered entity.
func entity_handles() -> Array:
	return _entities.keys()

## The player's aim ray in Godot space, [origin, direction]: the player node's aim_ray() when it has
## one (the VR rig: the weapon hand), else the active camera's forward axis; [] when neither exists.
func aim_ray() -> Array:
	if player != null and player.has_method("aim_ray"):
		return player.aim_ray()
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam == null:
		return []
	return [cam.global_position, -cam.global_basis.z]

func control_state(action: int, which: int) -> bool:
	var c: Array = controls.get(action, [false, false, false])
	return c[which]

func on_screen(h: int) -> bool:
	var n := entity(h)
	if n == null:
		return false
	# missions round 26: while the scripts render their own camera (RENDER_SCRIPT_CAMS) the screen is that camera's
	# view: its frustum (the cam's coordinates, rotation and vertical field of view, 16:9) answers, as the game's
	# renderer would (jewelry_setup1's glasses camera: the store's alarm, cameras and vents photographed only in view).
	# VR-forced: the headset never shows a script cam, so this is the scripts' own view, not the player's eyes.
	# (round 27: before the tree test, a script cam needs no viewport; the headless harness's host is never in the tree)
	if script_cams_rendering:
		var sc := _rendering_cam()
		if not sc.is_empty():
			return _in_cam_view(sc, NativesWorld.to_gta(NativesWorld.gpos(n)))
	# missions round 30: through a scope (or the harness's TEST ONLY view) the screen is the scope's view: in its frame
	var sv := screen_view()
	if sv.get("scope", false):
		var sp := view_project(sv, NativesWorld.to_gta(NativesWorld.gpos(n)))
		return sp.size() == 2 and sp[0] >= 0.0 and sp[0] <= 1.0 and sp[1] >= 0.0 and sp[1] <= 1.0
	if not is_inside_tree():
		return false
	var cam := get_viewport().get_camera_3d()
	return cam != null and not cam.is_position_behind(NativesWorld.gpos(n))

## missions round 27: a sphere (GTA world centre p, radius r) in the rendering script cam's view while the scripts render
## their own camera: 1 in view, 0 out of it, -1 when no script cam renders (the caller then asks the viewport's camera).
## No occlusion test (VR-forced, as IS_ENTITY_OCCLUDED): a sphere behind a wall inside the frustum reads in view
## (round 30: also through a scope, or the harness's TEST ONLY view: the sphere's centre in the frame or its rim within
## the frame's edge, by its angular size)
func sphere_in_script_view(p: Array, r: float) -> int:
	if script_cams_rendering:
		var sc := _rendering_cam()
		if not sc.is_empty():
			return 1 if _in_cam_view(sc, p, r) else 0
	var sv := screen_view()
	if not sv.get("scope", false):
		return -1
	var sp := view_project(sv, p)
	if sp.is_empty():
		return 0
	var dist := (NativesWorld.to_godot(float(p[0]), float(p[1]), float(p[2])) - (sv["xform"] as Transform3D).origin).length()
	var m := r / maxf(dist * tan(deg_to_rad(float(sv["vfov"])) * 0.5) * 2.0, 1e-4)   # the radius in screen heights
	return 1 if sp[0] >= -m and sp[0] <= 1.0 + m and sp[1] >= -m and sp[1] <= 1.0 + m else 0

## missions round 30: the "screen" the story scripts' screen-space queries (IS_ENTITY_ON_SCREEN, IS_SPHERE_VISIBLE,
## GET_SCREEN_COORD_FROM_WORLD_COORD, GET_GAMEPLAY_CAM_FOV) see when no script cam renders:
##   * an eye at a scope's eyepiece (the WeaponScope in group qc_sighted_scope, the LENS / MAGNIFIED scopes): the scope's render camera,
##     its transform and fov, its square viewport as the screen. The game zooms its whole screen to the scope camera
##     (trevor2's "Focus the sniper scope on Ron" tests Ron in the middle of that zoomed screen); in VR only the
##     eyepiece zooms, so its picture is the screen (VR-forced).
##   * else the viewport's camera (VR: the HMD's centre eye), its fov and the viewport's aspect.
##   * TEST ONLY: scope_view_override (the headless harness has no camera), set as a scope view.
## {"xform": Transform3D (Godot; the camera looks down -Z), "vfov": deg, "aspect": w / h, "game_fov": the game camera's
## fov (the scope's zoom, MinFov..MaxFov), "scope": bool}; {} when there is none. QC_OLD_SCOPE_SCREEN=1: no scope view.
var scope_view_override := {}
func screen_view() -> Dictionary:
	if not scope_view_override.is_empty():
		return scope_view_override
	if not is_inside_tree():
		return {}
	var ss: Node = get_tree().get_first_node_in_group("qc_sighted_scope") if OS.get_environment("QC_OLD_SCOPE_SCREEN") != "1" else null
	if ss != null and ss.has_method("view_camera"):
		var sc: Camera3D = ss.call("view_camera")
		if sc != null and sc.is_inside_tree():
			return {"xform": sc.global_transform, "vfov": sc.fov, "aspect": 1.0, "game_fov": float(ss.get("fov")), "scope": true}
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return {}
	var vs := get_viewport().get_visible_rect().size
	return {"xform": cam.global_transform, "vfov": cam.fov, "aspect": vs.x / maxf(vs.y, 1.0), "game_fov": cam.fov, "scope": false}

## A GTA world point through a screen_view(): [x, y] with (0, 0) the top left and (1, 1) the bottom right (outside
## 0..1 off the frame), [] behind the camera
static func view_project(v: Dictionary, p: Array) -> Array:
	var x: Transform3D = v["xform"]
	var l := x.affine_inverse() * NativesWorld.to_godot(float(p[0]), float(p[1]), float(p[2]))
	if l.z > -0.05:
		return []
	var t := tan(deg_to_rad(float(v["vfov"])) * 0.5)
	var th := t * float(v["aspect"])
	return [0.5 + 0.5 * l.x / (-l.z * th), 0.5 - 0.5 * l.y / (-l.z * t)]

## The same through the rendering script cam (16:9, its vertical fov), [] behind it or when none renders
func script_cam_project(p: Array) -> Array:
	if not script_cams_rendering:
		return []
	var c := _rendering_cam()
	if c.is_empty():
		return []
	var cp: Array = c["pos"]
	var r: Array = c["rot"]
	var pitch := deg_to_rad(float(r[0]))
	var head := deg_to_rad(float(r[2]))
	var fwd := Vector3(-sin(head) * cos(pitch), cos(head) * cos(pitch), sin(pitch))
	var right := Vector3(cos(head), sin(head), 0.0)
	var up := right.cross(fwd)
	var d := Vector3(float(p[0]) - float(cp[0]), float(p[1]) - float(cp[1]), float(p[2]) - float(cp[2]))
	var z := d.dot(fwd)
	if z <= 0.05:
		return []
	var t := tan(deg_to_rad(float(c.get("fov", 50.0))) * 0.5)
	return [0.5 + 0.5 * d.dot(right) / (z * t * 16.0 / 9.0), 0.5 - 0.5 * d.dot(up) / (z * t)]

## The newest active script cam with a position and rotation (the one RENDER_SCRIPT_CAMS shows), or {}
func _rendering_cam() -> Dictionary:
	var best := {}
	var best_h := -1
	for ch in cams:
		var c: Dictionary = cams[ch]
		if c.get("active", false) and c.has("pos") and c.has("rot") and int(ch) > best_h:
			best_h = int(ch)
			best = c
	return best

## p (GTA world) inside a script cam's view: GTA rotation (x pitch, z heading, degrees), vertical fov, a 16:9 frame;
## with rad > 0 a sphere touching the frustum counts (each side plane moved out by the radius)
static func _in_cam_view(c: Dictionary, p: Array, rad: float = 0.0) -> bool:
	var cp: Array = c["pos"]
	var r: Array = c["rot"]
	var pitch := deg_to_rad(float(r[0]))
	var head := deg_to_rad(float(r[2]))
	var fwd := Vector3(-sin(head) * cos(pitch), cos(head) * cos(pitch), sin(pitch))
	var right := Vector3(cos(head), sin(head), 0.0)
	var up := right.cross(fwd)
	var d := Vector3(float(p[0]) - float(cp[0]), float(p[1]) - float(cp[1]), float(p[2]) - float(cp[2]))
	var z := d.dot(fwd)
	if z <= 0.05 - rad:
		return false
	var t := tan(deg_to_rad(float(c.get("fov", 50.0))) * 0.5)
	var th := t * 16.0 / 9.0
	if rad <= 0.0:
		return absf(d.dot(up)) <= z * t and absf(d.dot(right)) <= z * th
	return absf(d.dot(up)) <= z * t + rad * sqrt(1.0 + t * t) and absf(d.dot(right)) <= z * th + rad * sqrt(1.0 + th * th)

func world_ready() -> bool:
	return world == null or not world.has_method("holding") or not world.holding()

# -- UI -------------------------------------------------------------------------------
## The UI's answer-back (scripts/ui/gfx_script_bridge.gd): `ui_query(name: String, args: Array) -> Variant`
## for the natives scripts poll (movie loaded, method return values, help / message on screen, text
## labels, pause menu). A null answer keeps the stub's value.
var ui_responder: Object = null
## Control actions the UI holds down (ScriptControls merges them): VR gestures such as raising the ringing phone.
var ui_held: Dictionary = {}

## Scripted conversations (script_conversation.gd) and the speech audio behind them: an object with
## `play_line(info: Dictionary) -> float` (seconds; <= 0 when it has no audio for the line) and
## `stop_line()`, set by the audio side (scripts/audio decodes the ss_* speech AWCs).
var conversation := ScriptConversation.new(self)
var speech_player: Object = null

func ui_query(native_name: String, args: Array) -> Variant:
	if ui_responder == null or not ui_responder.has_method("ui_query"):
		return null
	return ui_responder.ui_query(native_name, args)

## Player state for the HUD (radar bars, pause header): health / armour as scripts set them on the
## player ped, cash from the current character's SP<n>_TOTAL_CASH stat.
func player_stats() -> Dictionary:
	var st: Dictionary = _state.get(_player_handle, {})
	var sp := {"player_zero": 0, "player_one": 1, "player_two": 2}.get(player_model, 0) as int
	var cash_key := YscVm.wrap32(YscVm.joaat("SP%d_TOTAL_CASH" % sp))
	return {"health": int(st.get("health", 200)), "max_health": int(st.get("max_health", 200)),
		"armour": int(st.get("armour", 0)), "cash": int(stats.get(cash_key, stats.get(cash_key & 0xFFFFFFFF, 0))),
		"character": player_model}

func ui_call(kind: String, data: Dictionary) -> void:
	# a call's own sub-kind (text: help / subtitle / ...) moves to "type": the call kind used to overwrite it
	if data.has("kind") and str(data["kind"]) != kind:
		data["type"] = data["kind"]
	data["kind"] = kind
	data["frame"] = vm.frame
	if ui_calls.size() < ui_log_limit:
		ui_calls.push_back(data)
	ui_called.emit(kind, data)

## The game's text tables (GXT2, exported to gamedata/ui/text/<language>/<block>.json by
## converter/gta5/gfx_text.py, read through scripts/ui/gfx_text.gd). A label exists when it is in
## global or in a block a script has loaded (REQUEST_ADDITIONAL_TEXT*): dialogue_handler counts a
## call's lines by probing labels until one is missing. Without exported tables (headless test
## checkouts) every label and block is taken to exist, which is what scripts expect of their own.
func text_tables_available() -> bool:
	var gt = _gfx_text()
	return gt != null and FileAccess.file_exists("%s/text/%s/global.json" % [_gfx_root(), gt.language])

func has_text_label(label: String) -> bool:
	if not text_tables_available():
		return true
	var tables := PackedStringArray(["global"])
	for slot in conversation.text_blocks:
		tables.push_back(String(conversation.text_blocks[slot]))
	return _gfx_text().raw(label, tables) != ""

func text_block_exists(block: String) -> bool:
	if not text_tables_available():
		return true
	return FileAccess.file_exists("%s/text/%s/%s.json" % [_gfx_root(), _gfx_text().language, block.to_lower()])

func _gfx_text():
	return load("res://scripts/ui/gfx_text.gd") if ResourceLoader.exists("res://scripts/ui/gfx_text.gd") else null

func _gfx_root() -> String:
	var lib = load("res://scripts/ui/gfx_library.gd") if ResourceLoader.exists("res://scripts/ui/gfx_library.gd") else null
	return lib.root if lib != null else "res://gamedata/ui"

func fade_to(level: float, ms: int) -> void:
	_fade_target = level
	if ms <= 0:
		fade_level = level
		_fade_rate = 0.0
	else:
		_fade_rate = 1000.0 / ms

## The fade under way: 1 fading out, -1 fading in, 0 none (IS_SCREEN_FADING_OUT / _IN).
func fading() -> int:
	if _fade_rate == 0.0 or fade_level == _fade_target:
		return 0
	return 1 if _fade_target > fade_level else -1

## One-line status for the perf HUD / logs.
func status() -> String:
	var running := 0
	for row in thread_rows():
		if row[2] in [YscVm.RUNNING, YscVm.WAITING]:
			running += 1
	return "scripts %d  vm %.2f ms (max %.2f)  unbound natives %d%s" % [running, tick_ms, tick_ms_max,
		unbound_natives().size(), "" if native_vm else "  (GDScript VM)"]
