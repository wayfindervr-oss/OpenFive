class_name StoryStart
extends Node
## A story start for the player (`-- --scripts --story-start=<mission>`, scripts/main.gd): the game's own scripts boot
## (startup -> main -> flow_controller) as on a new game; the missions the flow plays before <mission> are passed as
## their own pass routines end them (the moment the flow launches each one, before its intro cutscene); the player
## becomes the character the mission wants and is put near its trigger. From there it is Rockstar's flow: it phones,
## arms the trigger and launches the mission itself (nothing here starts a mission script).
##
##   --story-start=armenian2   Repossession: prologue1 and armenian1 passed, Franklin on Strawberry Ave 400 m east of
##                             Simeon's showroom (comms_controller holds Simeon's call while the player is within 175 m of
##                             the dealership, comms location 74, (-45.3, -1097.5), and of Franklin's house: the old start
##                             200 m south was inside the second and the call never came, headset 10-20). Simeon's call comes
##                             (answer: A / Enter), then walk west into the showroom door to start it.
##   --story-start=free        the story flow running with prologue1 and armenian1 passed: Franklin in free roam, where
##                             the player spawned; the flow's calls and triggers come as in the game.
##
## Every step is logged ([story_start]) and a step the flow does not reach in its time limit is logged as an error
## (with the running threads) instead of waiting silently.

## Missions known to play to MISSION PASSED (the pause menu offers only these; FORMATS "Scripts round 4").
const MENU_MISSIONS := ["armenian2"]
## per start: the missions the flow plays first (in flow order), the player's model, where the player goes (GTA
## coordinates, null = stays) and how long the flow may take to launch the mission once the player can reach it
const STARTS := {
	"armenian2": {"pass": ["prologue1", "armenian1"], "model": "player_one", "at": Vector3(350.0, -1150.0, 29.0)},
	"free": {"pass": ["prologue1", "armenian1"], "model": "player_one", "at": null},
	"armenian1": {"pass": ["prologue1"], "model": "player_one", "at": null},
}
const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
## a mission is passed once its thread has run this long (its launch bookkeeping done, its intro cutscene not yet
## playing: prologue1's pro_mcs_1 starts ~19 s after its launch)
const PASS_AFTER_S := 0.5
## missions passed only after their intro cutscene (skipped, as the player would skip it): armenian1 passed before
## armenian_1_int leaves Simeon's showroom trigger (armenian2) inert: walked into, it disables the controls but never
## launches the mission. Passed after it, as the harness does, the trigger works.
const AFTER_INTRO := {"armenian1": "armenian_1_int"}
## the most an intro may take to start before the mission is passed anyway (logged)
const INTRO_TIMEOUT_S := 60.0
## the flow launches each mission well within this after the boot / the previous pass
const LAUNCH_TIMEOUT_S := 120.0
## flow_controller books a pass a few frames after the thread ends
const SETTLE_S := 1.0

## the arguments' value, "" without the flag
static func requested(args: PackedStringArray) -> String:
	for a in args:
		if a.begins_with("--story-start="):
			return a.trim_prefix("--story-start=").strip_edges().to_lower()
	return ""

var host: ScriptHost
var mission := ""
var phase := "boot"  ## boot | passing | settling | ready | launched | ended | failed
var passed: PackedStringArray = []
var error := ""
var _queue: Array = []
var _t := 0.0  ## seconds in the current phase
var _seen := {}  ## mission -> seconds its thread has been running
var _log_t := 0.0

## Before host.boot(): the start's player model (the player ped is registered with it).
static func create(h: ScriptHost, m: String) -> StoryStart:
	var s := StoryStart.new()
	s.name = "StoryStart"
	s.host = h
	s.mission = m
	if not STARTS.has(m):
		s._fail("unknown story start '%s' (known: %s)" % [m, ", ".join(STARTS.keys())])
		return s
	h.player_model = STARTS[m].model
	s._queue = (STARTS[m].pass as Array).duplicate()
	s.phase = "passing"
	ScriptHost.slog("[story_start] %s: the flow from a new game, passing %s, player %s" % [m, ", ".join(s._queue), h.player_model])
	return s

func _fail(msg: String) -> void:
	error = msg
	phase = "failed"
	ScriptHost.slog("[story_start] " + msg, 2)
	if host != null and host.vm != null:
		ScriptHost.slog("[story_start] threads: %s" % ", ".join(host.thread_rows().map(func(r): return "%s:%d" % [r[1], r[2]])), 2)
	set_process(false)

func _process(delta: float) -> void:
	step(delta)

## One frame (headless tests call it beside host._process).
func step(delta: float) -> void:
	if phase in ["failed", "ended"] or host == null:
		return
	_t += delta
	_log_t += delta
	match phase:
		"passing":
			var m: String = _queue[0]
			var row := _row(m)
			if row.is_empty():
				if _t > LAUNCH_TIMEOUT_S:
					_fail("the flow did not launch %s within %d s of %s" % [m, LAUNCH_TIMEOUT_S, "the boot" if passed.is_empty() else passed[-1] + "'s pass"])
				elif _log_t > 15.0:
					_log_t = 0.0
					ScriptHost.slog("[story_start] waiting for the flow to launch %s (%.0f s)" % [m, _t])
				return
			_seen[m] = float(_seen.get(m, 0.0)) + delta
			if _seen[m] < PASS_AFTER_S:
				return
			if AFTER_INTRO.has(m) and not _intro_done(m, String(AFTER_INTRO[m]), delta):
				return
			if not pass_mission(host, m):
				_fail("%s has no flow launch slot (global 93213): cannot pass it" % m)
				return
			passed.append(m)
			_queue.pop_front()
			ScriptHost.slog("[story_start] %s passed at frame %d (%.1f s after %s)" % [m, host.vm.frame, _t, "the boot" if passed.size() == 1 else passed[-2] + "'s pass"])
			_t = 0.0
			if _queue.is_empty():
				phase = "settling"
		"settling":
			if _t < SETTLE_S:
				return
			_stop_cutscene()
			# prologue1 opens faded out and fades in itself once its intro has played: passed before that, the
			# screen would stay black, and the flow's phone calls (and the scripts waiting on IS_SCREEN_FADED_IN)
			# never come
			if host.fade_level > 0.0:
				host.fade_to(0.0, 500)
			var at = STARTS[mission].at
			if at != null:
				# the Quest world's fast travel (loading screen, standing on the floor that streams in); a bare
				# position set while it loads would be undone by its hold (it puts the rig back at its target)
				var w = host.world
				if w != null and w.has_method("teleport_to"):
					w.teleport_to(NativesWorld.to_godot(at.x, at.y, at.z))
				else:
					host.move_entity(host.player_handle(), NativesWorld.to_godot(at.x, at.y, at.z))
				ScriptHost.slog("[story_start] %s at %s (GTA)" % [host.player_model, str(at)])
			phase = "ready"
			_t = 0.0
			ScriptHost.slog("[story_start] ready: %s" % ("free roam with the story flow" if mission == "free" else "the flow arms %s's trigger" % mission))
		"ready":
			if mission == "free":
				phase = "ended"
				return
			if not _row(mission).is_empty():
				phase = "launched"
				ScriptHost.slog("[story_start] the flow launched %s at frame %d (%.0f s after the start)" % [mission, host.vm.frame, _t])
			elif _log_t > 30.0:
				_log_t = 0.0
				ScriptHost.slog("[story_start] waiting for %s's trigger (%.0f s): answer the call, walk to the trigger" % [mission, _t])
		"launched":
			if _row(mission).is_empty():
				phase = "ended"
				ScriptHost.slog("[story_start] %s ended at frame %d" % [mission, host.vm.frame])

var _intro_t := {}  ## mission -> seconds since its intro finished (-1 while not)

## The mission's intro cutscene: skipped while it plays, done one second after it has finished (the mission's own
## post-intro set-up has run); a cutscene that never starts is given up after INTRO_TIMEOUT_S.
func _intro_done(m: String, cut: String, delta: float) -> bool:
	var rt = host.cutscene_runtime
	var named: bool = rt != null and String(rt.cut_name) == cut
	if named and rt.playing():
		if not _intro_t.has(m):
			_intro_t[m] = -1.0
			ScriptHost.slog("[story_start] skipping %s (%s)" % [cut, m])
			rt.can_skip = true  # the start skips it whatever the script allows
			rt.skip()
		return false
	if named and int(rt.state) == CutsceneRuntime.State.FINISHED:
		_intro_t[m] = maxf(float(_intro_t.get(m, -1.0)), 0.0) + delta
		return _intro_t[m] >= 1.0
	if float(_seen[m]) > INTRO_TIMEOUT_S:
		ScriptHost.slog("[story_start] %s: %s never played; passing it anyway" % [m, cut], 1)
		return true
	return false

func _row(m: String) -> Array:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == m and int(r[2]) != 3:
			return r
	return []

## A cutscene a passed mission left playing (passed before it starts, normally none).
func _stop_cutscene() -> void:
	var rt = host.cutscene_runtime
	if rt != null and rt.active():
		ScriptHost.slog("[story_start] stopping %s left by a passed mission" % str(rt.cut_name))
		rt.stop(true)

const G_PASS_FLAG := 65063  ## raised by a mission's pass routine, lowered when the flow has booked the pass (flow_controller
## 0x3D8AC); mission_stat_watcher waits while it is up
const G_LAUNCH_SLOTS := 93213  ## the flow's launch slots: count, then 7 x (mission id, flags, ?, ?, thread id)
const G_FLOW_BITS := 80586
const G_LAST_PASSED := 80602
const G_PASS_TIME := 80603
const G_MISSION_TABLE := 80608  ## .f_109: per mission id (4 fields), its flow index
const G_STAT_REGISTRY := 77158  ## mission_stat_watcher's registry: count, then entries of 9
const G_WATCHER_HOLD := 80598  ## mission_stat_watcher's hold on calls (80598, 80599: up while it follows a mission)
## globals a mission's own cleanup resets that the flow after it reads (its cleanup does not run when it is passed
## here): prologue1's cleanup (func 0x9AAA2, 0x9B74D) clears g21592, the prologue phone: left set, every later
## cellphone_flashhand opens cellphone_prologue instead of the character's own phone, and no call can be answered
const CLEANUP_GLOBALS := {"prologue1": {21592: 0}}

## What a mission's own pass routine does (the same library code in every mission; prologue1 0x1946..0x19D8):
## g65063 = 1; its launch slot's flags bit 4 ("passed"); g80586 bit 1; g80602 = its flow index; g80603 = the game
## timer; its stats leave mission_stat_watcher's registry; then its thread ends and flow_controller books the pass.
## False when the thread has no launch slot. Build 1.0.3889.0's globals (FORMATS "Story flow", "Scripts round 4").
static func pass_mission(h: ScriptHost, m: String) -> bool:
	var tid := -1
	for r in h.thread_rows():
		if String(r[1]).to_lower() == m:
			tid = r[0]
	if tid < 0:
		return false
	var gp := func(i: int) -> int: return (YscVm.GLOBALS << YscVm.SHIFT) | (i * 8)
	var gv := func(i: int) -> int: return h.vm.as_int(h.vm.global_raw(i))
	var found := false
	for slot in 7:
		var base := G_LAUNCH_SLOTS + 1 + slot * 5
		if gv.call(base + 4) != tid:
			continue
		found = true
		var mid: int = gv.call(base)
		h.vm.store_ptr(tid, gp.call(G_PASS_FLAG), 1)
		h.vm.store_ptr(tid, gp.call(base + 1), gv.call(base + 1) | 16)
		h.vm.store_ptr(tid, gp.call(G_FLOW_BITS), gv.call(G_FLOW_BITS) | 2)
		if mid >= 0:
			h.vm.store_ptr(tid, gp.call(G_LAST_PASSED), gv.call(G_MISSION_TABLE + 109 + 1 + mid * 4))
		h.vm.store_ptr(tid, gp.call(G_PASS_TIME), h.vm.time_ms)
	# the mission's stats leave the registry when its own pass routine ends it; with the thread killed here the next
	# mission's stats would be appended to a full registry (armenian2 then indexes past it at its first kill)
	h.vm.store_ptr(tid, gp.call(G_STAT_REGISTRY), 0)
	# mission_stat_watcher raises g80598 / g80599 while it follows a mission (its 0xEDF(1)) and lowers them when the
	# results screen is over; with the routine cut short here it waits on g65063 for good, so lower them as its end
	# would (left up, comms_controller never puts a call through: no Simeon's call after armenian1)
	h.vm.store_ptr(tid, gp.call(G_WATCHER_HOLD), 0)
	h.vm.store_ptr(tid, gp.call(G_WATCHER_HOLD + 1), 0)
	var cg: Dictionary = CLEANUP_GLOBALS.get(m, {})
	for g in cg:
		h.vm.store_ptr(tid, gp.call(int(g)), int(cg[g]))
	h.vm.kill(tid)
	return found

## One line for the perf HUD / logs.
func status() -> String:
	return "story %s: %s%s" % [mission, phase, (" (" + error + ")") if error != "" else ""]
