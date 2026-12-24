extends SceneTree

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
## Runs the story scripts headless on the GDExtension VM and reports how far
## they get: boot (startup -> main), then optionally a mission script started
## the way the flow starts it (`--mission=prologue1 --at=300`).
## `--watch=initial,flow_controller` reports, per watched script, its state,
## pc and the natives it called in its last active frame (what it polls).
## `--assume=1`: ScriptHost.assume_assets (diagnostics).
## Run: Godot --headless --path . --script res://scripts/script_vm/tests/run_story.gd
##      -- --frames=3000 [--mission=prologue1 --at=300] [--watch=a,b] [--report=600]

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
	var watch := {}
	for w in _arg("watch", "").split(",", false):
		watch[w.to_lower()] = []
	if mission != "":
		watch[mission] = []
	var host := ScriptHost.new(true)
	if not host.native_vm:
		print("GDExtension not built; run scripts/script_vm/native/build.ps1")
		quit(1)
		return
	host.assume_assets = _arg("assume", "0") == "1"
	# --player-model=player_one: who the player is (the flow switches characters between missions)
	host.player_model = _arg("player-model", host.player_model)
	# --assume=cutscene[,kind]: only those kinds count as loaded (cutscenes are not converted)
	for k in _arg("assume", "").split(",", false):
		if k != "1" and k != "0":
			host.assume_kinds[k] = true
	# the player ped always exists in the game: a logical stand-in for the VR rig
	var player := Node3D.new()
	player.name = "HeadlessPlayer"
	get_root().add_child.call_deferred(player)
	host.player = player
	host.install_natives()
	host.set_process(false)
	host.vm.log_natives = _arg("log", "1") == "1"
	if _arg("log-all", "0") != "1" and not watch.is_empty():
		host.vm.set_log_only(PackedStringArray(watch.keys()))  # logging every thread is costly
	host.boot()
	var calls := {}  # mission natives -> count
	var started := {}
	var first_seen := {}
	var first_calls: Array = []
	# --profile=<path>: runtime argument kinds per native and position (entity kinds from the host)
	var profile_path := _arg("profile", "")
	var profile := {}
	var t0 := Time.get_ticks_msec()
	var times := PackedFloat64Array()
	for f in frames:
		if mission != "" and f == at and not started.has(mission):
			host.vm.load_program(mission)
			var tid: int = host.vm.start_thread(mission)
			print("frame %d: started %s (tid %d)" % [f, mission, tid])
		# --also=<script>@<frame>[,...]: more scripts started by hand (e.g. flowintrotitle, which the flow
		# runs after the prologue and which sets the flag armenian1 waits for)
		for sp in _arg("also", "").split(",", false):
			if int(sp.get_slice("@", 1)) == f:
				host.vm.load_program(sp.get_slice("@", 0))
				print("frame %d: started %s (tid %d)" % [f, sp.get_slice("@", 0), host.vm.start_thread(sp.get_slice("@", 0))])
		# --teleport=<frame>:<x>,<y>,<z>[;<frame>:...]: moves the logical player (GTA coordinates), to
		# follow a mission past the steps where the player has to walk somewhere
		for tp in _arg("teleport", "").split(";", false):
			if int(tp.get_slice(":", 0)) == f:
				var c := tp.get_slice(":", 1).split(",")
				host.move_entity(host.player_handle(), NativesWorld.to_godot(float(c[0]), float(c[1]), float(c[2])))
				print("frame %d: player moved to %s" % [f, tp.get_slice(":", 1)])
		# --or-global=<frame>:<index>:<mask>[;...]: ORs a mask into a global slot (a stand-in flow state, e.g.
		# the mission-trigger flag the flow sets when the player walks into a mission's trigger)
		for og in _arg("or-global", "").split(";", false):
			var parts := og.split(":")
			if int(parts[0]) == f and not host.vm.thread_ids().is_empty():
				var tid0: int = host.vm.thread_ids()[0]
				var ptr := (YscVm.GLOBALS << YscVm.SHIFT) | (int(parts[1]) * 8)  # byte address of the slot
				var nv: int = host.vm.as_int(host.vm.load_ptr(tid0, ptr)) | int(parts[2])
				host.vm.store_ptr(tid0, ptr, nv)
				print("frame %d: global %s |= %s -> %d" % [f, parts[1], parts[2], nv])
		# --pass=<script>@<frame>[,...]: the mission passes there, as its own pass routine ends it: bit 4
		# ("passed") on its flow launch slot (global 93213: 7 slots of 5, f_4 = its thread id), then the
		# thread ends. The flow controller sees the thread gone and runs its mission-passed handling.
		for ps in _arg("pass", "").split(",", false):
			if int(ps.get_slice("@", 1)) != f:
				continue
			var target := ps.get_slice("@", 0).to_lower()
			for r in host.thread_rows():
				if String(r[1]).to_lower() != target:
					continue
				var tid0: int = r[0]
				# what the missions' own pass routine does (prologue1 0x1946..0x19D8, the same library code in
				# every mission): g65063 = 1; slot f_1 bit 4; g80586 bit 1; g80602 = g80608.f_109[slot f_0];
				# g80603 = game timer
				var gp := func(i: int) -> int: return (YscVm.GLOBALS << YscVm.SHIFT) | (i * 8)
				var gv := func(i: int) -> int: return host.vm.as_int(host.vm.global_raw(i))
				for slot in 7:
					var f4 := 93213 + 1 + slot * 5 + 4
					if gv.call(f4) == tid0:
						var mid: int = gv.call(93213 + 1 + slot * 5)
						host.vm.store_ptr(tid0, gp.call(65063), 1)
						host.vm.store_ptr(tid0, gp.call(93213 + 1 + slot * 5 + 1), gv.call(93213 + 1 + slot * 5 + 1) | 16)
						host.vm.store_ptr(tid0, gp.call(80586), gv.call(80586) | 2)
						if mid >= 0:
							host.vm.store_ptr(tid0, gp.call(80602), gv.call(80608 + 109 + 1 + mid * 4))
						host.vm.store_ptr(tid0, gp.call(80603), host.vm.time_ms)
						print("frame %d: %s passed (slot %d, mission id %d)" % [f, target, slot, mid])
				host.vm.kill(tid0)
		host._process(1.0 / 30.0)
		times.push_back(host.tick_ms)
		var log: Array = host.vm.get_native_log()
		host.vm.clear_native_log()
		var windows := {}
		if profile_path != "":
			for e in log:
				var per: Array = profile.get_or_add(e[2], [])
				var args: Array = e[3]
				while per.size() < args.size():
					per.push_back({})
				for k in args.size():
					var kind := _kind(host, args[k])
					per[k][kind] = per[k].get(kind, 0) + 1
				var rk := "ret:" + _kind(host, e[4])
				var rd: Dictionary = profile.get_or_add(e[2] + "|ret", {})
				rd[rk] = rd.get(rk, 0) + 1
		for e in log:
			var sn := String(e[1]).to_lower()
			if not started.has(sn):
				started[sn] = true
				first_seen[sn] = f
			if sn == mission:
				calls[e[2]] = calls.get(e[2], 0) + 1
				if first_calls.size() < int(_arg("first", "0")):
					first_calls.push_back("%d %s %s" % [f, e[2], e[3]])
			if watch.has(sn):
				windows.get_or_add(sn, []).push_back(e[2] if e[3].is_empty() or _arg("args", "0") != "1" else "%s%s" % [e[2], e[3]])
		for sn in windows:
			watch[sn] = windows[sn]
		if (f + 1) % report == 0 or f == frames - 1:
			var rows := host.thread_rows()
			var errs := rows.filter(func(r): return r[2] == YscVm.ERRORED)
			print("frame %d: %d threads, %d errored, vm %.2f ms (max %.1f); this window median %.3f p95 %.3f ms" % [f + 1, rows.size(), errs.size(), host.tick_ms, host.tick_ms_max, _pct(times, 0.5), _pct(times, 0.95)])
			times.clear()
			for e in errs:
				print("  error: ", e[3])
			# --globals=<first>:<count>[;...]: raw global slots (low 32 bits, signed) at each report
			for gr in _arg("globals", "").split(";", false):
				var g0 := int(gr.get_slice(":", 0))
				var vals := []
				for k in int(gr.get_slice(":", 1)):
					vals.push_back(host.vm.as_int(host.vm.global_raw(g0 + k)))
				print("  globals %d: %s" % [g0, vals])
			for r in rows:
				var sn := String(r[1]).to_lower()
				if watch.has(sn):
					var uniq := {}
					for n in watch[sn]:
						uniq[n] = uniq.get(n, 0) + 1
					print("  %s: state %d pc 0x%X insns %d; call stack %s; last active frame's natives %s" % [r[1], r[2],
						host.vm.thread_pc(r[0]), r[4], Array(host.vm.thread_callstack(r[0])).map(func(x): return "%X" % x), uniq])
	var want_statics := _arg("statics", "")
	if want_statics != "" and mission != "":
		for r in host.thread_rows():
			if String(r[1]).to_lower() == mission:
				var st: PackedInt64Array = host.vm.thread_statics(r[0])
				print("  %s statics: %s" % [mission, ", ".join(Array(want_statics.split(",")).map(func(s): return "%s=%d" % [s, st[int(s)]]))])
	print("scripts that ran (first frame): ")
	var names := started.keys()
	names.sort_custom(func(x, y): return first_seen[x] < first_seen[y])
	print("  ", ", ".join(names.map(func(n): return "%s@%d" % [n, first_seen[n]])))
	if mission != "":
		var unb: Dictionary = host.unbound_natives()
		var keys := calls.keys().filter(func(k): return unb.has(k))
		keys.sort_custom(func(x, y): return calls[x] > calls[y])
		print("%s: %d distinct natives called, %d unbound; unbound by calls:" % [mission, calls.size(), keys.size()])
		for k in keys.slice(0, 40):
			print("  %6d  %s" % [calls[k], k])
	for c in first_calls:
		print("  first: ", c)
	var gk := host.gaps.keys()
	gk.sort_custom(func(x, y): return host.gaps[x] > host.gaps[y])
	print("asset gaps: %d; top: %s" % [gk.size(), ", ".join(gk.slice(0, 15).map(func(k): return "%s x%d" % [k, host.gaps[k]]))])
	# --dump=<path>: what the run streamed (gaps, ped component variations per model, clip
	# dictionaries, scenes, recordings), e.g. for converter/export_mission.py --variations
	var dump_path := _arg("dump", "")
	if dump_path != "":
		var sc := {}
		for id in host.scenes:
			var s: Dictionary = host.scenes[id]
			var ents := []
			for h in s.clips:
				var n: Node3D = host.entity(h)
				var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n)) if n != null else []
				ents.push_back([host.model_name(host.entity_model(h)), s.clips[h][0], s.clips[h][1], g])
			sc[str(id)] = {"phase": s.phase, "duration": s.duration, "looped": s.looped, "entities": ents,
				"origin": NativesWorld.to_gta(s.pos), "rot": [s.rot.x, s.rot.y, s.rot.z]}
		var objs := []
		for h in host._entities:
			if host.entity_kind(h) == "object" and host.entity(h) != null:
				var on: Node3D = host.entity(h)
				objs.push_back([h, host.model_name(host.entity_model(h)), "0x%08X" % (host.entity_model(h) & 0xFFFFFFFF),
					NativesWorld.to_gta(NativesWorld.gpos(on)), rad_to_deg(on.rotation.x), rad_to_deg(on.rotation.y), rad_to_deg(on.rotation.z)])
		var df := FileAccess.open(dump_path, FileAccess.WRITE)
		df.store_string(JSON.stringify({"gaps": host.gaps, "variations": host.variation_log, "anim_dicts": host.anim_dicts.keys(),
			"scenes": sc, "scene_log": host.scene_log, "objects": objs,
			"blips": host.ui_calls.filter(func(u): return String(u.get("kind", "")).begins_with("blip"))}, " "))
		print("run state -> ", dump_path)
	if profile_path != "":
		var f := FileAccess.open(profile_path, FileAccess.WRITE)
		f.store_string(JSON.stringify(profile))
		print("runtime argument profile: %d natives -> %s" % [profile.size(), profile_path])
	print("wall %.1f s" % ((Time.get_ticks_msec() - t0) / 1000.0))
	host.free()
	quit()

## What a raw slot value is at run time: an entity the host knows (ped / vehicle / object), the
## player index, a pointer, a string, a float, a boolean, a small int, or a large int (hash-like).
func _kind(host: ScriptHost, v: int) -> String:
	if v >= (1 << 32):
		return "str" if ((v >> 32) & 0xF000) == YscVm.STRINGS else "ptr"
	var k := host.entity_kind(v)
	if k != "":
		return k
	if v == 0 or v == 1:
		return "0/1"
	if v < 0 and v >= -1:
		return "-1"
	if absi(v) < 4096:
		return "small"
	# float32 bits of an ordinary magnitude?
	var b := PackedByteArray()
	b.resize(4)
	b.encode_u32(0, v & 0xFFFFFFFF)
	var f := b.decode_float(0)
	if is_finite(f) and absf(f) > 1e-4 and absf(f) < 1e6:
		return "float"
	return "hash"

func _pct(x: PackedFloat64Array, q: float) -> float:
	if x.is_empty():
		return 0.0
	var s := x.duplicate()
	s.sort()
	return s[mini(int(s.size() * q), s.size() - 1)]
