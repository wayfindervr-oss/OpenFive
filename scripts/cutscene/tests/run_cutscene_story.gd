extends SceneTree
## Runs the story headless (like scripts/script_vm/tests/run_story.gd) with the cutscene runtime and
## reports the cutscenes: what each mission requested, registered and polled, the cutscene clock,
## events fired, subtitles shown, and how far the mission gets afterwards.
##
## Godot --headless --path . --script res://scripts/cutscene/tests/run_cutscene_story.gd -- --frames=3000
##     [--mission=armenian1 --at=300] [--also=flowintrotitle@200] [--script-dir=res://gamedata/scripts_cut]
##     [--teleport=<frame>:x,y,z;...] [--or-global=<frame>:<index>:<mask>;...] [--report=600]
##     [--watch=a,b] [--native-log=<json path>] [--skip-at=<frame>]
## --script-dir: missions exported with the CUTSCENE overlay names (converter: python -m gta5.cutnatives).

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

func _init() -> void:
	var frames := int(_arg("frames", "3000"))
	var mission := _arg("mission", "").to_lower()
	var at := int(_arg("at", "300"))
	var report := int(_arg("report", "600"))
	var skip_at := int(_arg("skip-at", "-1"))
	var watch := {}
	for w in _arg("watch", "").split(",", false):
		watch[w.to_lower()] = []
	if mission != "":
		watch[mission] = []
	var host := ScriptHost.new(true, _arg("script-dir", ScriptHost.SCRIPT_DIR))
	if not host.native_vm:
		print("GDExtension not built; run scripts/script_vm/native/build.ps1")
		quit(1)
		return
	var player := Node3D.new()
	player.name = "HeadlessPlayer"
	get_root().add_child.call_deferred(player)
	host.player = player
	host.read_input = false
	host.player_model = _arg("player-model", host.player_model)
	host.install_natives()
	if _arg("diag-stubs", "0") == "1":  # gta5.cutnatives DIAG_STUBS: unnamed gates forced true (diagnostics)
		for n in ["QC_GATE_FB1E434B", "QC_GATE_F7C1BF3F"]:
			host.vm.register(n, func(_v, _t, _a: Array) -> Variant: return 1)
	host.set_process(false)
	host.vm.log_natives = true
	host.vm.set_log_only(PackedStringArray(watch.keys()))
	host.boot()
	var rt: CutsceneRuntime = host.cutscene_runtime
	var last_state := -1
	var last_name := ""
	var t0 := Time.get_ticks_msec()
	for f in frames:
		if mission != "" and f == at:
			host.vm.load_program(mission)
			print("frame %d: started %s (tid %d)" % [f, mission, host.vm.start_thread(mission)])
		for sp in _arg("also", "").split(",", false):
			if int(sp.get_slice("@", 1)) == f:
				host.vm.load_program(sp.get_slice("@", 0))
				print("frame %d: started %s (tid %d)" % [f, sp.get_slice("@", 0), host.vm.start_thread(sp.get_slice("@", 0))])
		for tp in _arg("teleport", "").split(";", false):
			if int(tp.get_slice(":", 0)) == f:
				var c := tp.get_slice(":", 1).split(",")
				host.move_entity(host.player_handle(), NativesWorld.to_godot(float(c[0]), float(c[1]), float(c[2])))
				print("frame %d: player moved to %s" % [f, tp.get_slice(":", 1)])
		for og in _arg("or-global", "").split(";", false):
			var parts := og.split(":")
			if int(parts[0]) == f and not host.vm.thread_ids().is_empty():
				var tid0: int = host.vm.thread_ids()[0]
				var ptr := (YscVm.GLOBALS << YscVm.SHIFT) | (int(parts[1]) * 8)
				var nv: int = host.vm.as_int(host.vm.load_ptr(tid0, ptr)) | int(parts[2])
				host.vm.store_ptr(tid0, ptr, nv)
				print("frame %d: global %s |= %s -> %d" % [f, parts[1], parts[2], nv])
		if f == skip_at and rt.playing():
			rt.skip()
			print("frame %d: cutscene skipped" % f)
		host._process(1.0 / 30.0)
		var log: Array = host.vm.get_native_log()
		host.vm.clear_native_log()
		var windows := {}
		var tr := _arg("trace", "")  # --trace=<first>-<last>: every watched call with its arguments and result
		if tr != "" and f >= int(tr.get_slice("-", 0)) and f <= int(tr.get_slice("-", 1)):
			for e in log:
				if watch.has(String(e[1]).to_lower()) and (String(e[2]).begins_with("0x") or String(e[2]).contains("CUTSCENE")):
					print("  trace %d %s %s %s -> %s" % [f, e[1], e[2], e[3], e[4]])
		for e in log:
			var sn := String(e[1]).to_lower()
			if watch.has(sn):
				windows.get_or_add(sn, []).push_back(e[2])
		for sn in windows:
			watch[sn] = windows[sn]
		if rt.state != last_state or rt.cut_name != last_name:
			print("frame %d: %s" % [f, rt.status()])
			last_state = rt.state
			last_name = rt.cut_name
			if rt.state == CutsceneRuntime.State.PLAYING:
				print("  registered: %s" % [rt.registered])
				print("  actors: %s" % [rt.actors.keys().map(func(k): return "%d:%s%s" % [k, rt.data.objects[k].get("handle", rt.data.objects[k].get("name", "")), "(script)" if not rt.actors[k]["created"] else ""]) if rt.data != null else []])
			if rt.state == CutsceneRuntime.State.FINISHED:
				print("  events: %s" % [rt.event_counts])
				print("  subtitles: %d shown, first %s" % [rt.subtitles_shown.size(), rt.subtitles_shown.slice(0, 3)])
				print("  playback gaps: %s" % [rt.gaps])
				if rt.view != null:
					print("  view placements: %d (mode %s)" % [rt.view.placements, CutsceneView.Mode.keys()[rt.view.mode]])
		if (f + 1) % report == 0 or f == frames - 1:
			var rows := host.thread_rows()
			var errs := rows.filter(func(r): return r[2] == YscVm.ERRORED)
			print("frame %d: %d threads, %d errored; %s" % [f + 1, rows.size(), errs.size(), rt.status()])
			for e in errs:
				print("  error: ", e[1], " ", e[3])
			for r in rows:
				var sn := String(r[1]).to_lower()
				if watch.has(sn):
					var uniq := {}
					for n in watch[sn]:
						uniq[n] = uniq.get(n, 0) + 1
					print("  %s: state %d pc 0x%X; last active frame's natives %s" % [r[1], r[2], host.vm.thread_pc(r[0]), uniq])
	if mission != "":
		var unb: Dictionary = host.unbound_natives()
		var ks := unb.keys()
		ks.sort_custom(func(x, y): return unb[x] > unb[y])
		print("unbound natives (top): ", ks.slice(0, 25).map(func(k): return "%s x%d" % [k, unb[k]]))
	var gk := host.gaps.keys()
	print("asset gaps: ", gk.slice(0, 20))
	var nl := _arg("native-log", "")
	if nl != "":
		var fh := FileAccess.open(nl, FileAccess.WRITE)
		fh.store_string(JSON.stringify(rt.native_log))
		print("cutscene native log: %d calls -> %s" % [rt.native_log.size(), nl])
	print("wall %.1f s" % ((Time.get_ticks_msec() - t0) / 1000.0))
	host.free()
	quit()
