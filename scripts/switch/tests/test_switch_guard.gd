extends SceneTree
## Headless checks of the switch scenes' safety net (scripts/switch/switch_scene_guard.gd; FORMATS "Trevor switch
## scenes 10-27"). Free roam with the Character switching mode on, assets as the desktop has them (no assume_assets):
##   1. the switch to Trevor lands in a scene that asks for models we have not exported (scene 250, two prop
##      models): without the guard it sits in its loading state (0) for about a minute, the wheel refused, before it
##      gives up by itself; with it, the missing models read as loaded after ASSUME_AFTER_S and the scene ends by its
##      own exit within seconds, control back;
##   2. a scene that can never go on (its clip dictionaries never load, whatever the guard says): the guard ends it
##      after END_AFTER_S, control back, the camera and the fade given back.
## Run: Godot --headless --path . --script res://scripts/switch/tests/test_switch_guard.gd
## Skips without the native VM or the game's scripts.

const DT := 1.0 / 30.0
const PCB_SCENE := 140
const UNSHIPPED := [0x1B9A2388, 0xE213B838]

var fails := 0
var host: ScriptHost
var sw: FreeRoamSwitch
var guard: SwitchSceneGuard
var forced := -1
var _forced_done := false

func _initialize() -> void:
	_run.call_deferred()

func check(ok: bool, what: String) -> void:
	print("[test_switch_guard] %s: %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails += 1

func _row(nm: String) -> Array:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == nm and int(r[2]) != 3:
			return r
	return []

func _setup(with_guard: bool) -> void:
	var player := CharacterBody3D.new()
	player.name = "Player"
	root.add_child(player)
	host = ScriptHost.new(true)
	host.player = player
	host.read_input = false
	host.story_log = false
	host.free_roam = true
	host.refused_scripts = PackedStringArray(FreeRoamScripts.REFUSED)
	root.add_child(host)
	host.set_process(false)
	guard = host.get_node_or_null("SwitchSceneGuard") as SwitchSceneGuard
	guard.set_process(false)
	if not with_guard:
		guard.queue_free()
		guard = null
	sw = FreeRoamSwitch.attach(host)
	sw.set_process(false)
	CharSwitchMode.set_enabled(true)
	host.boot()
	_forced_done = false
	host.vm.register("IS_PLAYER_SWITCH_IN_PROGRESS", func(_v, _t, _a: Array) -> Variant:
		_force()
		return 1 if not host.player_switch.is_empty() else 0)
	_tick(900)
	# two prop models scene 250 asks for, made "not shipped" (they were not exported when the sweep found them;
	# exported since, so the test takes them out of what the host can spawn)
	for h in UNSHIPPED:
		host._model_names.erase(h)
		host._prop_models.erase(h)

func _teardown() -> void:
	host.free()
	root.get_node("Player").free()

## run_scripted_story's --timetable-scene: the scene picked for the switch to Trevor replaced by `forced`.
func _force() -> void:
	if _forced_done:
		return
	var pcb := _row("player_controller_b")
	if pcb.is_empty():
		return
	var st: Array = host.vm.thread_statics(pcb[0])
	var cur := int(st[PCB_SCENE])
	if cur != 318 and cur != 0 and int(st[PCB_SCENE + 1]) == 2:
		host.vm.store_ptr(pcb[0], ((YscVm.STATICS | int(pcb[0])) << YscVm.SHIFT) | (PCB_SCENE * 8), forced)
		_forced_done = true

func _tick(n: int) -> void:
	for i in n:
		host._process(DT)
		sw.tick()
		if guard != null:
			guard.tick(DT)

func _to_trevor() -> void:
	for k in 150:
		if k == 20:
			host.control_axes[13] = 1.0
		host.controls = {19: [true, k == 0, false]}
		_tick(1)
	host.controls = {19: [false, false, true]}
	_tick(1)
	host.controls = {}
	host.control_axes.clear()

## Frames until the scene ends (or `limit`), and whether it ran at all.
func _scene(limit: int) -> Array:
	var ran := false
	for f in limit:
		_tick(1)
		var pts := _row("player_timetable_scene")
		if not pts.is_empty():
			ran = true
			if f % 300 == 0:
				print("[test_switch_guard]   f %d: scene state %d, control %s" % [f, int(host.vm.thread_statics(pts[0])[88]), host.player_control])
		elif ran:
			return [true, true, f]
	return [ran, false, limit]

func _run() -> void:
	if not ClassDB.class_exists("YscVmNative") or not FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/player_timetable_scene.qsc"):
		print("[test_switch_guard] SKIP: no native VM or no game scripts")
		quit(0)
		return
	forced = 250
	# 1a. no guard: the scene waits on its missing models
	_setup(false)
	_to_trevor()
	var r := _scene(int(60.0 / DT))
	print("[test_switch_guard]   no guard: ran %s ended %s after %d frames, control %s" % [r[0], r[1], r[2], host.player_control])
	var gaps := host.gaps.keys().filter(func(k): return String(k).begins_with("model: "))
	check(bool(r[0]) and (not bool(r[1]) or float(r[2]) * DT > 40.0),
		"without the guard: scene 250 waits on its missing models (state 0) for about a minute (missing %s)" % str(gaps))
	_teardown()
	# 1b. the guard: the missing models read as loaded, the scene ends by its own exit
	_setup(true)
	_to_trevor()
	r = _scene(int(60.0 / DT))
	check(bool(r[1]) and float(r[2]) * DT < 15.0 and host.player_control and not guard.assumed.is_empty() and guard.ended.is_empty(),
		"the guard: %s read as loaded, scene 250 ended by itself after %.1f s, control back" % [str(guard.assumed), float(r[2]) * DT])
	_teardown()
	# 2. a scene that cannot go on whatever the guard says (its clip dictionaries never load): ended
	_setup(true)
	host.vm.register("HAS_ANIM_DICT_LOADED", func(_v, _t, _a: Array) -> Variant: return 0)
	_to_trevor()
	r = _scene(int(60.0 / DT))
	check(bool(r[1]) and float(r[2]) * DT < 40.0 and host.player_control and guard.ended.size() == 1 and not host.script_cams_rendering,
		"the guard: a scene stuck on its loads ended after %.1f s (END_AFTER_S %.0f), control back" % [float(r[2]) * DT, SwitchSceneGuard.END_AFTER_S])
	check(host.player_model == "player_two", "still Trevor, where the switch put him")
	_teardown()
	print("[test_switch_guard] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(0 if fails == 0 else 1)
