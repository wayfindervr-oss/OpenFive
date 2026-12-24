class_name SwitchSceneGuard
extends Node
## The switch scenes' safety net (FORMATS "Trevor switch scenes 10-27"; story mode and free roam alike). After a
## character switch, player_controller_b hands the player to player_timetable_scene, which takes the player's control,
## requests its models / clip dictionaries / recordings and waits until they are loaded; it never asks whether an
## asset exists (round 16), and the selector refuses the wheel while it runs. An asset we do not ship (not exported,
## or not in the headset's story pack) therefore left the player stuck without control. The game always has the
## asset, so nothing in its scripts covers this: this is ours. A scene "holds" the player while it is still loading
## (its state, static 88, is 0) or while the player has no control; seen headless (scene 250 without two prop models)
## the scene sits in state 0 for 57 s, then gives up by itself, and meanwhile the wheel is refused. Then:
##   1. held ASSUME_AFTER_S with assets the engine reported missing since the scene began (ScriptHost.gaps): those read
##      as loaded (ScriptHost.assumed_assets), and the scene goes on with an invisible stand-in or no clip and ends
##      by its own exit, as it would with the asset;
##   2. held END_AFTER_S in the same state: the scene is ended, its thread stopped and what it held given back (the
##      player's control and tasks, the script camera, a faded screen).
## Every action is logged ("[switch_guard] ...") so the device log names the asset to ship.

const SCENE := "player_timetable_scene"
const ASSUME_AFTER_S := 4.0
const END_AFTER_S := 30.0
const CHECK_EVERY_S := 0.25
const GAP_KINDS := ["model", "clip dictionary", "vehicle recording"]

const STATE_STATIC := 88   ## player_timetable_scene's state (run_scripted_story reads the same)
## off with `--no-switch-guard` (diagnostic runs that want to see a scene stuck, e.g. run_scripted_story's sweeps)
static var enabled := not ("--no-switch-guard" in OS.get_cmdline_user_args())

var host: ScriptHost

var _tid := -1
var _no_control := 0.0   ## seconds held in the same state
var _state := -1
var _check := 0.0
var _gaps_at_start := {}
var assumed: Array = []   ## gap keys this guard made read as loaded (tests, the log)
var ended: Array = []     ## scene threads this guard ended (tests, the log)

static func attach(h: ScriptHost) -> SwitchSceneGuard:
	var g := SwitchSceneGuard.new()
	g.name = "SwitchSceneGuard"
	g.host = h
	h.add_child(g)
	return g

func _process(delta: float) -> void:
	tick(delta)

func tick(delta: float) -> void:
	if not enabled or host == null or host.vm == null:
		return
	_check += delta
	if _check < CHECK_EVERY_S:
		return
	var step := _check
	_check = 0.0
	var tid := _scene_thread()
	if tid != _tid:
		_tid = tid
		_no_control = 0.0
		_state = -1
		_gaps_at_start = host.gaps.duplicate()
	if _tid < 0:
		return
	var st: Array = host.vm.thread_statics(_tid)
	var state := int(st[STATE_STATIC]) if st.size() > STATE_STATIC else -1
	if state != _state:
		_state = state
		_no_control = 0.0
	if host.player_control and state != 0:
		_no_control = 0.0
		return
	_no_control += step
	if _no_control >= ASSUME_AFTER_S:
		for k in host.gaps:
			if int(host.gaps[k]) > int(_gaps_at_start.get(k, 0)) and not host.assumed_assets.has(k) and String(k).get_slice(": ", 0) in GAP_KINDS:
				host.assumed_assets[k] = true
				assumed.push_back(k)
				ScriptHost.slog("[switch_guard] %s holds the player on a missing %s: read as loaded (ship it in the story pack)" % [SCENE, k], 1)
	if _no_control >= END_AFTER_S:
		end_scene()

func _scene_thread() -> int:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == SCENE and int(r[2]) != 3:
			return int(r[0])
	return -1

## Stops the scene and gives back what it held.
func end_scene() -> void:
	if _tid < 0:
		return
	ScriptHost.slog("[switch_guard] %s held the player %.0f s in state %d: ended, control back" % [SCENE, _no_control, _state], 1)
	host.vm.kill(_tid)
	ended.push_back(_tid)
	var ph := host.player_handle()
	host.clear_tasks(ph)
	host.player_control = true
	if host.script_cams_rendering:
		host.script_cams_rendering = false
		host.ui_call("camera", {"call": "RENDER_SCRIPT_CAMS", "on": false})
	if host.fade_level > 0.0:
		host.fade_to(0.0, 500)
	_tid = -1
	_no_control = 0.0
