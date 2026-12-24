extends SceneTree
## The headset's story start, headless (the device launch as is: the main scene with the device's arguments; on a
## release-like checkout without gamedata/scripts the story comes from build/questcity_story.pck as on the Quest):
##
##     Godot --headless --path . --script res://scripts/script_vm/tests/run_story_start.gd -- --world=quest --scripts
##         --story-start=armenian2 [--timeout=600]
##
## Only the player's part is played here: Simeon's call answered (CELLPHONE_SELECT, the A button) and a straight walk
## from where the story start put Franklin into the showroom door trigger. Passes (exit 0) when the flow launches
## armenian2 and its lead-in cutscene armenian_2_int is requested; fails (exit 1) on the story start's error, a
## missing native VM or story pack, or the timeout.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const SELECT := 176  ## INPUT_CELLPHONE_SELECT
const DOOR := Vector3(-27.5, -1085.1, 26.5)  ## past Simeon's door (the harness's walk, run_scripted_story.gd)
const WALK_MS := 3.0

var main: Node
var host: ScriptHost
var story: StoryStart
var _t := 0.0
var _phone_from := -1.0
var _walk: Vector3 = Vector3.INF
var _launched_t := -1.0
var _timeout := 600.0
var _done := false
var _insns := {}

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

func _initialize() -> void:
	_timeout = float(_arg("timeout", "600"))
	# --extra-pack=<pck>: mounted first (e.g. scripts a story pack built before they were in the story set)
	if _arg("extra-pack", "") != "":
		print("[run_story_start] extra pack %s: %s" % [_arg("extra-pack", ""), ProjectSettings.load_resource_pack(ProjectSettings.globalize_path(_arg("extra-pack", "")))])
	var scene: PackedScene = load(ProjectSettings.get_setting("application/run/main_scene"))
	main = scene.instantiate()
	root.add_child.call_deferred(main)

func _process(delta: float) -> bool:
	if _done:
		return true
	_t += delta
	if host == null:
		host = main.get_node_or_null("ScriptHost") if main.is_inside_tree() else null
		if host == null:
			if _t > 5.0:
				return _end(false, "no ScriptHost (run with --scripts)")
			return false
		story = host.get_node_or_null("StoryStart")
		print("[run_story_start] host: %s VM, story pack %s, story start %s" % ["native" if host.native_vm else "GDScript",
			ScriptHost.story_pack if ScriptHost.story_pack != "" else "none (project gamedata/scripts)", story.status() if story else "none"])
		if not host.native_vm:
			return _end(false, "GDScript VM: the native VM did not load")
		if story == null:
			return _end(false, "no StoryStart (run with --story-start=armenian2)")
		host.read_input = false  # this test is the player's hands
		if _arg("log", "") != "":  # --log=<script>[,...]: that script's native calls (diagnosis)
			host.vm.log_natives = true
			host.vm.set_log_only(PackedStringArray(_arg("log", "").split(",", false)))
	# --trace=<script>@<frame>: that script's pcs on that frame (diagnosis)
	var tr := _arg("trace", "")
	if tr != "" and host.vm.frame == int(tr.get_slice("@", 1)):
		host.vm.trace_name = tr.get_slice("@", 0)
		host.vm.clear_trace()
	elif tr != "" and host.vm.frame == int(tr.get_slice("@", 1)) + 1:
		print("[trace] " + " ".join(Array(host.vm.get_trace()).map(func(pc): return "%X" % pc)))
		host.vm.trace_name = ""
	if host.vm.log_natives:
		for e in host.vm.get_native_log():
			if host.vm.frame >= int(_arg("log-from", "0")) and host.vm.frame < int(_arg("log-from", "0")) + int(_arg("log-frames", "200")):
				print("[log] f %d %s %s %s -> %s" % [host.vm.frame, e[1], e[2], str(e[3]), str(e[4])])
		host.vm.clear_native_log()
	if fmod(_t, 15.0) < delta:
		var w = host.world
		print("[run_story_start] %.0f s: %s; world holding %s; strand1 %d char %d phone %s fade %.1f; %d threads" % [_t, story.status(), str(w.holding()) if w != null and w.has_method("holding") else "-", _strand1(), host.vm.as_int(host.vm.global_raw(114963 + 2370 + 539 + 4321)), _thread("cellphone_flashhand"), host.fade_level, host.thread_rows().size()])
	if fmod(_t, 15.0) < delta and host.ui_responder != null:
		var mv: Dictionary = host.ui_responder.get("movies")
		print("[run_story_start] ui movies %s; requests %s" % [str(mv.keys().map(func(k): return "%d:%s" % [k, mv[k].name])), str(host.ui_calls.filter(func(c): return c.kind in ["movie_request", "movie_release"]).map(func(c): return "%s %s %s" % [c.kind, c.get("handle"), c.get("movie")]))])
	# a slow VM frame: the threads that ran the most instructions in it (diagnosis of long ticks)
	var insns := {}
	for r in host.thread_rows():
		insns[r[1]] = int(r[4])
	if host.tick_ms > 200.0:
		var d := []
		for k in insns:
			d.push_back([int(insns[k]) - int(_insns.get(k, 0)), k])
		d.sort()
		d.reverse()
		print("[run_story_start] slow VM frame %d: %.0f ms; most instructions %s" % [host.vm.frame, host.tick_ms, str(d.slice(0, 4))])
	_insns = insns
	if story.phase == "failed":
		return _end(false, "story start failed: " + story.error)
	# the call: CELLPHONE_SELECT pressed every 45 frames while the phone is up, until Simeon's call is answered
	if _phone_from < 0.0 and _thread("cellphone_flashhand"):
		_phone_from = _t
	var press: bool = _thread("cellphone_flashhand") and host.vm.frame % 45 == 0 and _strand1() <= 173
	host.controls[SELECT] = [press, press, false]
	# the walk: from the start's spot to the door once Simeon's call has been answered (it does not ring within 175 m
	# of the dealership)
	# (on the ground: only x / y move, and only while the world is not holding the rig for collision)
	var w = host.world
	var holding: bool = w != null and w.has_method("holding") and w.holding()
	if story.phase == "ready" and story.mission == "armenian2" and not holding and _strand1() > 173:
		if _walk == Vector3.INF:
			_walk = StoryStart.STARTS.armenian2.at
			print("[run_story_start] %.1f s (frame %d): walking from %s to the door" % [_t, host.vm.frame, str(_walk)])
		_walk = _walk.move_toward(Vector3(DOOR.x, DOOR.y, _walk.z), WALK_MS * delta)
		var pn: Node3D = host.player
		var to := Vector3(_walk.x, pn.global_position.y, -_walk.y)
		var gy: float = w.ground_y(to) if w != null and w.has_method("ground_y") else NAN
		if not is_nan(gy):
			to.y = gy + 0.02  # on the floor (a fixed height sank the rig on the slope to the showroom)
		pn.global_position = to
	if story.phase in ["launched", "ended"] and _launched_t < 0.0:
		_launched_t = _t
		print("[run_story_start] %.1f s (frame %d): the flow launched %s" % [_t, host.vm.frame, story.mission])
	if _launched_t >= 0.0 and host.cutscenes_requested.has("armenian_2_int"):
		return _end(true, "armenian2 launched by the flow, armenian_2_int requested")
	if _launched_t >= 0.0 and _t > _launched_t + 60.0:
		return _end(false, "armenian2 running 60 s without requesting armenian_2_int")
	if _t > _timeout:
		return _end(false, "timeout (%d s) in phase %s; threads %s" % [_timeout, story.phase, str(host.thread_rows().map(func(r): return r[1]))])
	return false

## The Franklin strand's command pointer (flow_controller, FORMATS "Story flow round 1"): 173 is Simeon's call;
## past it the flow makes armenian2 available.
func _strand1() -> int:
	return host.vm.as_int(host.vm.global_raw(114963 + 9094 + 2 + 1 + 1 * 3 + 1))

func _thread(nm: String) -> bool:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == nm:
			return true
	return false

func _end(ok: bool, why: String) -> bool:
	_done = true
	print("[run_story_start] %s: %s (%.1f s, frame %d)" % ["PASS" if ok else "FAIL", why, _t, host.vm.frame if host else -1])
	if host != null:
		print("[run_story_start] %s; %s; gaps %d" % [host.status(), story.status() if story else "-", host.gaps.size()])
	quit(0 if ok else 1)
	return true
