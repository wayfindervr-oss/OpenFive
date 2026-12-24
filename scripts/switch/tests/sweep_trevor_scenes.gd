extends SceneTree
## TEST ONLY: one of Trevor's switch scenes in free roam, and every asset it asks for (the Trevor scene sweep, FORMATS
## "Trevor switch scenes 10-27"). Free roam's boot with the Character switching mode on (the switch scripts' state),
## the wheel to Trevor; player_controller_b's picked scene id (static 138.f_2, run_scripted_story's
## --timetable-scene) is replaced by --scene=N on the switch to Trevor, so the switch lands in scene N. Requests read
## as loaded (assume_assets: the scene goes on to its later requests), and the run writes what was asked for:
##   {"scene", "ran", "ended", "frames", "control", "state", "scripts" (every script seen running after the switch),
##    "peds" / "props" / "vehicles" (exported models asked for), "anims" (clip dictionaries, synchronized scenes'
##    too), "recordings", "gaps" (ScriptHost.gaps: what the engine does not have at all)}
## Run: Godot --headless --path . --script res://scripts/switch/tests/sweep_trevor_scenes.gd -- --scene=N --out=<json>
## (converter/trevor_scenes.py runs the whole range and merges the outputs).

const DT := 1.0 / 30.0
const PCB_SCENE := 140  ## player_controller_b static 138.f_2 (the picked scene id), 141 = .f_3 the character
const TREVOR := 2

var host: ScriptHost
var sw: FreeRoamSwitch
var forced := -1
var _forced_done := false

func _initialize() -> void:
	_run.call_deferred()

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

func _row(nm: String) -> Array:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == nm and int(r[2]) != 3:
			return r
	return []

func _force() -> void:
	if _forced_done:
		return
	var pcb := _row("player_controller_b")
	if pcb.is_empty():
		return
	var st: Array = host.vm.thread_statics(pcb[0])
	var cur := int(st[PCB_SCENE])
	if cur != 318 and cur != 0 and int(st[PCB_SCENE + 1]) == TREVOR:
		if cur != forced:
			host.vm.store_ptr(pcb[0], ((YscVm.STATICS | int(pcb[0])) << YscVm.SHIFT) | (PCB_SCENE * 8), forced)
		print("[sweep] picked %d -> forced %d" % [cur, forced])
		_forced_done = true

func _tick(n: int) -> void:
	for i in n:
		host._process(DT)
		sw.tick()

func _run() -> void:
	forced = int(_arg("scene", "-1"))
	var out_path := _arg("out", "")
	if not ClassDB.class_exists("YscVmNative") or forced < 0 or out_path == "":
		print("[sweep] need the native VM, --scene=N and --out=")
		quit(1)
		return
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 400)
	cs.shape = box
	cs.position.y = -0.5
	ground.add_child(cs)
	root.add_child(ground)
	var player := CharacterBody3D.new()
	player.name = "Player"
	root.add_child(player)
	host = ScriptHost.new(true)
	host.player = player
	host.read_input = false
	host.story_log = false
	host.assume_assets = true
	host.free_roam = true
	host.refused_scripts = PackedStringArray(FreeRoamScripts.REFUSED)
	root.add_child(host)
	host.set_process(false)
	sw = FreeRoamSwitch.attach(host)
	sw.set_process(false)
	CharSwitchMode.set_enabled(true)
	host.boot()
	host.vm.register("IS_PLAYER_SWITCH_IN_PROGRESS", func(_v, _t, _a: Array) -> Variant:
		_force()
		return 1 if not host.player_switch.is_empty() else 0)
	_tick(900)
	# boot-time requests are not the scene's
	var base := {"req": host._requested.duplicate(), "dicts": host.anim_dicts.duplicate(), "gaps": host.gaps.duplicate(),
		"scene_log": host.scene_log.size(), "rec": host._recordings.duplicate()}
	# the wheel to Trevor (right): held, the stick once it is up, released
	for k in 150:
		if k == 20:
			host.control_axes[13] = 1.0
		host.controls = {19: [true, k == 0, false]}
		_tick(1)
	host.controls = {19: [false, false, true]}
	_tick(1)
	host.controls = {}
	host.control_axes.clear()
	var scripts := {}
	var ran := false
	var ended := false
	var frames := 0
	var state := -1
	var after := 0
	for f in 4000:
		_tick(1)
		var pts := _row("player_timetable_scene")
		if not pts.is_empty():
			ran = true
			frames += 1
			state = int(host.vm.thread_statics(pts[0])[88])
		elif ran and not ended:
			ended = true
			after = f + 300   # the ambient scripts the scene left (family_scene_t*) go on asking for a while
		if ended and f >= after:
			break
		if f % 300 == 0:
			print("[sweep]   f %d: scene %s state %d, control %s" % [f, "running" if not pts.is_empty() else "-", state, host.player_control])
		if f % 15 == 0:
			for r in host.thread_rows():
				if int(r[2]) != 3:
					scripts[String(r[1]).to_lower()] = true
	var doc := {"scene": forced, "ran": ran, "ended": ended, "frames": frames, "state": state, "control": host.player_control,
		"model": host.player_model, "scripts": [], "peds": [], "props": [], "vehicles": [], "anims": [], "recordings": [],
		"gaps": {}}
	for s in scripts:
		doc.scripts.push_back(s)
	for mh in host._requested:
		if base.req.has(mh):
			continue
		var nm: String = host.model_name(int(mh))
		var kind: String = host.model_class(int(mh))
		if nm != "" and kind != "":
			doc[{"ped": "peds", "object": "props", "vehicle": "vehicles"}[kind]].push_back(nm)
	for d in host.anim_dicts:
		if not base.dicts.has(d):
			doc.anims.push_back(String(d).to_lower())
	for i in range(int(base.scene_log), host.scene_log.size()):
		var d2 := String(host.scene_log[i][3]).to_lower()
		if not doc.anims.has(d2):
			doc.anims.push_back(d2)
	for k in host._recordings:
		if not base.rec.has(k):
			var parts := String(k).split("|")
			doc.recordings.push_back(VehicleRecording.file_name(parts[0], int(parts[1])))
	for g in host.gaps:
		if not base.gaps.has(g):
			doc.gaps[g] = host.gaps[g]
	var fh := FileAccess.open(out_path, FileAccess.WRITE)
	fh.store_string(JSON.stringify(doc, "\t"))
	fh.close()
	print("[sweep] scene %d: ran %s ended %s (%d frames, state %d), %d peds %d props %d vehicles %d anims, %d gaps" % [forced,
		ran, ended, frames, state, doc.peds.size(), doc.props.size(), doc.vehicles.size(), doc.anims.size(), doc.gaps.size()])
	quit(0)
