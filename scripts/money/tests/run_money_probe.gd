extends SceneTree
## Money round (10-27): a money script in a headless free roam (FreeRoamScripts' boot, FreeRoamShops and
## FreeRoamUnlocks applied), the player held at a point. Reports the script's thread, its help texts, the pickups the
## scripts make and collect, the cash, the wanted level, its unbound natives. With --aim-from=F the player aims a
## pistol (held AIM, the aim ray) at the nearest script ped from frame F (the clerk); --walk-to-pickup walks the player
## onto every pickup a script makes (so it is collected).
##
##     Godot --headless --path . --script res://scripts/money/tests/run_money_probe.gd -- --script=shoprobberies
##         --at=x,y,z (GTA) [--frames=1800] [--boot=900] [--aim-from=F] [--aim-model=mp_m_shopkeep_01]
##         [--walk-to-pickup] [--log-native=NAME|*] [--log-from=F] [--log-max=N] [--trace-at=F] [--globals=A-B]
##         [--statics=I,J] [--ped=player_one] [--heading=deg] [--unlock=0]
## Skips without the native VM or the story scripts.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const Pickups := preload("res://scripts/money/pickups.gd")
const Wallet := preload("res://scripts/money/wallet.gd")
const DT := 1.0 / 30.0

var host: ScriptHost
var player: Node3D
var log: Array = []
var texts: Array = []
var last_tid := -1
var last_statics: Array = []
var log_seen := {}
var help_state := HelpState.new()

## Headless stand-in for the UI's help answer (GfxScriptBridge in the game): a help text shown in the last
## HELP_FRAMES frames is "being displayed" (the launchers re-register their context prompt while it is not).
class HelpState:
	const HELP_FRAMES := 240
	var shown_at := -100000
	var frame := 0
	var host: Object = null
	func seen(kind: String, d: Dictionary, f: int) -> void:
		frame = f
		if kind == "text" and str(d.get("type", d.get("kind", ""))) == "help":
			shown_at = f
		elif str(d.get("call", "")) == "CLEAR_HELP":
			shown_at = -100000
	func ui_query(name: String, _args: Array) -> Variant:
		if name == "IS_HELP_MESSAGE_BEING_DISPLAYED" or name == "IS_HELP_MESSAGE_ON_SCREEN":
			var now: int = int(host.vm.frame) if host != null and host.get("vm") != null else frame
			return now - shown_at < HELP_FRAMES
		return null

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
		if a == "--" + name:
			return "1"
	return def

func _initialize() -> void:
	if not ClassDB.class_exists("YscVmNative") or not FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/main.qsc"):
		print("[money_probe] SKIP: no native VM or story scripts")
		quit(0)
		return
	_run.call_deferred()

func _tid_of(nm: String) -> int:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == nm and int(r[2]) != 3:
			return int(r[0])
	return -1

func _vec(s: String) -> Vector3:
	var p := s.split(",")
	return Vector3(float(p[0]), float(p[1]), float(p[2]))

func _run() -> void:
	var script_name := _arg("script", "shoprobberies").to_lower()
	var at := _vec(_arg("at", "29.07,-1345.5,29.5"))
	host = ScriptHost.new(true)
	player = ScriptedPlayer.AimingPlayer.new()
	player.name = "Player"
	root.add_child(player)
	var cam := Camera3D.new()
	player.add_child(cam)
	cam.position = Vector3(0, 0.7, 0)
	host.player = player
	host.read_input = false
	host.story_log = false
	host.assume_assets = true
	host.free_roam = true
	host.refused_scripts = PackedStringArray(FreeRoamScripts.REFUSED)
	host.player_model = _arg("ped", "player_one")
	root.add_child(host)
	host.set_process(false)
	Wallet.set_host(host)
	host.ui_responder = help_state
	help_state.host = host
	host.ui_called.connect(func(kind: String, d: Dictionary) -> void:
		help_state.seen(kind, d, host.vm.frame if host.vm != null else 0)
		# --blips: the radar blips the scripts add (call, its arguments / position)
		if kind == "blip_add" and _arg("blips", "") != "" and log.size() < 200:
			log.append("blip %s %s %s" % [str(d.get("call", "")), str(d.get("handle", "")), str(d.get("pos", d.get("args", [])))])
		if kind == "text" and texts.size() < 60:
			var s := "%s %s" % [d.get("type", d.get("kind", "")), d.get("label", "")]
			if not texts.has(s):
				texts.push_back(s))
	host.boot()
	var frs: Node = host.get_meta("free_roam_shops") if host.has_meta("free_roam_shops") and _arg("unlock", "1") == "1" else null
	var fru: Node = host.get_meta("free_roam_unlocks") if host.has_meta("free_roam_unlocks") and _arg("unlock", "1") == "1" else null
	var foj: Node = host.get_meta("free_roam_odd_jobs") if host.has_meta("free_roam_odd_jobs") and _arg("unlock", "1") == "1" else null
	for f in int(_arg("boot", "900")):
		NativesWorld.set_gpos(player, NativesWorld.to_godot(at.x + float(_arg("boot-off", "400")), at.y + float(_arg("boot-off", "400")), at.z))
		host._process(DT)
		if frs != null:
			frs.tick()
		if fru != null:
			fru.tick()
		if foj != null:
			foj.tick()
	print("[money_probe] booted: %d threads, unlocks applied %s" % [host.thread_rows().size(), str(fru.get("applied")) if fru != null else "off"])
	# --cash=N: the character's cash (SPn_TOTAL_CASH) after the boot (purchases)
	if _arg("cash", "") != "":
		Wallet.add(self, int(_arg("cash", "0")) - Wallet.cash(self))
	# --start=a,b: start these scripts after the boot (stack 1424, as main / the flow start the controllers)
	for nm in _arg("start", "").split(",", false):
		print("[money_probe] started %s: tid %d" % [nm, host.vm.start_thread(nm, [])])
	# --vehicle=MODEL: the player sits in a vehicle of that model (driver) at --at; the vehicle is held there instead
	# (--vehicle-from=F: from frame F instead, e.g. after an on-foot purchase)
	var veh_h := 0
	var vehicle_from := int(_arg("vehicle-from", "0"))
	var make_vehicle := func() -> int:
		var vm_hash: int = YscVm.wrap32(YscVm.joaat(_arg("vehicle", "")))
		host._requested[vm_hash] = -1
		host._requested[vm_hash & 0xFFFFFFFF] = -1
		var vh: int = host.create_vehicle(vm_hash, NativesWorld.to_godot(at.x, at.y, at.z), float(_arg("heading", "0")))
		if vh != 0:
			host.seat_player(vh, -1)
		print("[money_probe] vehicle %s: %d (player in it: %d)" % [_arg("vehicle", ""), vh, host.ped_vehicle(host.player_handle())])
		return vh
	if _arg("vehicle", "") != "" and vehicle_from <= 0:
		veh_h = make_vehicle.call()
	# --set-global=G:V[,G:V]: global writes after the boot (experiments; G|bit for one bit)
	for gv in _arg("set-global", "").split(",", false):
		var g := gv.get_slice(":", 0)
		var v := int(gv.get_slice(":", 1))
		var gi := int(g.get_slice("|", 0))
		if "|" in g:
			v = int(host.vm.as_int(host.vm.global_raw(gi))) | (1 << int(g.get_slice("|", 1)))
		for r in host.thread_rows():
			host.vm.store_ptr(r[0], (YscVm.GLOBALS << YscVm.SHIFT) | (gi * 8), v)
			break
	if _arg("log-native", "") != "" and host.vm.get("log_natives") != null:
		host.vm.set("log_natives", true)
		host.vm.clear_native_log()
	# --watch-global=A-B: every write that changes those globals (the VM's global watch: frame, script, pc)
	if _arg("watch-global", "") != "" and host.vm.has_method("set_global_watch"):
		var wg := _arg("watch-global", "")
		host.vm.set_global_watch(PackedInt64Array([int(wg.get_slice("-", 0)), int(wg.get_slice("-", 1)) if "-" in wg else int(wg)]))
	var pk: Node = Pickups.of(self)
	if pk != null:
		pk.collected.connect(func(h: int, t: String, amount: int) -> void:
			log.append("pickup %d %s collected: $%d (cash now %d)" % [h, t, amount, Wallet.cash(self)]))
	var aim_from := int(_arg("aim-from", "-1"))
	var seen_pickups := {}
	var wanted_last := 0
	var started := -1
	# --start-off=M --start-frames=N: the player waits M m east of the point for N frames first (the random events set
	# up only while the player is still far: re_atmrobbery 0xA418 aborts within 75 m during its loads), then walks in
	# at WALK m/s (--walk=1.4)
	var start_off := float(_arg("start-off", "0"))
	var start_frames := int(_arg("start-frames", "0"))
	var walk := float(_arg("walk", "1.4"))
	for f in int(_arg("frames", "1800")):
		var hold: Vector3 = at
		if start_off > 0.0:
			var left := start_off - maxf(0.0, float(f - start_frames)) * walk * DT
			if left > 0.0:
				hold = at + Vector3(left, 0, 0)
		# --walk-to-pickup: onto the newest script pickup
		if _arg("walk-to-pickup", "") != "" and pk != null:
			for h in pk.pickups:
				if bool(pk.pickups[h]["script"]) and f - int(seen_pickups.get(h, f)) > 30:
					var gp: Vector3 = pk.position_of(h)
					hold = Vector3(NativesWorld.to_gta(gp)[0], NativesWorld.to_gta(gp)[1], NativesWorld.to_gta(gp)[2] + 1.0)
			for e in pk.portables:
				var pr: Dictionary = pk.portables[e]
				if not bool(pr["prevent"]) and int(pr["carried_by"]) == 0 and is_instance_valid(pr["node"]):
					var gq := NativesWorld.to_gta((pr["node"] as Node3D).global_position)
					hold = Vector3(gq[0], gq[1], gq[2] + 0.2)
		NativesWorld.set_gpos(player, NativesWorld.to_godot(hold.x, hold.y, hold.z))
		NativesWorld.set_gyaw(player, deg_to_rad(float(_arg("heading", "0"))))
		if veh_h != 0 and host.entity(veh_h) != null:
			NativesWorld.set_gpos(host.entity(veh_h), NativesWorld.to_godot(hold.x, hold.y, hold.z))
		if aim_from >= 0 and f >= aim_from:
			var target := _aim_target()
			if target != 0:
				var c: Vector3 = NativesWorld.gpos(host.entity(target)) + Vector3(0, NativesWorld.PED_ROOT_HEIGHT + 0.3, 0)
				var o: Vector3 = NativesWorld.gpos(player) + Vector3(0, 1.5, 0)
				player.set("ray", [o, (c - o).normalized()])
				# face the target (GTA heading: forward (-sin, cos))
				var g0 := NativesWorld.to_gta(o)
				var g1 := NativesWorld.to_gta(c)
				NativesWorld.set_gyaw(player, atan2(-(float(g1[0]) - float(g0[0])), float(g1[1]) - float(g0[1])))
				host.controls[25] = [true, f == aim_from, false]
				var st: Dictionary = host.entity_state(host.player_handle())
				st["weapon"] = YscVm.wrap32(YscVm.joaat("weapon_pistol"))
				if f == aim_from:
					log.append("f %d aiming a pistol at %d (%s)" % [f, target, host.model_name(host.entity_model(target))])
		if _arg("vehicle", "") != "" and vehicle_from > 0 and f == vehicle_from:
			veh_h = make_vehicle.call()
		# --seat-in=F:MODEL: from frame F the player sits in the script's vehicle of that model (held where it is)
		# --goto=F:x,y,z[;F:x,y,z]: from frame F the player (or the vehicle) is held at that point instead
		for gt in _arg("goto", "").split(";", false):
			if f == int(gt.get_slice(":", 0)):
				at = _vec(gt.get_slice(":", 1))
				start_off = 0.0
				log.append("f %d going to %s" % [f, str(at)])
		var seat_arg := _arg("seat-in", "")
		if seat_arg != "" and f == int(seat_arg.get_slice(":", 0)):
			for h in host.entity_handles():
				if host.entity(h) != null and not host.is_ped(h) and host.model_name(host.entity_model(h)).to_lower() == seat_arg.get_slice(":", 1):
					host.seat_player(h, -1)
					veh_h = h
					var gq := NativesWorld.to_gta(NativesWorld.gpos(host.entity(h)))
					at = Vector3(gq[0], gq[1], gq[2])
					log.append("f %d seated in %d (%s)" % [f, h, seat_arg.get_slice(":", 1)])
					break
		# --press=F:CTL[,F:CTL]: control CTL held from frame F for 6 frames (just pressed on F, released on F+6)
		for pc in _arg("press", "").split(",", false):
			var pf := int(pc.get_slice(":", 0))
			var ctl := int(pc.get_slice(":", 1))
			if f >= pf and f <= pf + 6:
				host.controls[ctl] = [f < pf + 6, f == pf, f == pf + 6]
				if f == pf:
					log.append("f %d pressing control %d" % [f, ctl])
		# --add-clock=F:H[,F:H]: H game hours added to the clock at frame F (waits on the game date)
		for ac in _arg("add-clock", "").split(",", false):
			if f == int(ac.get_slice(":", 0)):
				host.add_clock(int(float(ac.get_slice(":", 1)) * 3600.0))
				log.append("f %d clock +%s h: day %s %02d:%02d" % [f, ac.get_slice(":", 1), str(host.clock_date), int(host.clock_minutes() / 60.0) % 24, int(host.clock_minutes()) % 60])
		# --kill-at=F[:model]: the player shoots every script ped (of that model) dead at frame F
		var ka := _arg("kill-at", "")
		if ka != "" and f == int(ka.get_slice(":", 0)):
			var want_m := ka.get_slice(":", 1) if ":" in ka else ""
			for h in host.entity_handles():
				if h == host.player_handle() or not host.is_ped(h) or host.entity(h) == null:
					continue
				var mn := host.model_name(host.entity_model(h)).to_lower()
				if want_m != "" and mn != want_m:
					continue
				var hn: Node3D = host.entity(h)
				log.append("f %d killing %d (%s) at %s" % [f, h, mn, str(NativesWorld.to_gta(NativesWorld.gpos(hn)))])
				CombatDeath.kill(hn, Vector3(0, 0, 1), "", "")
		var traced: bool = Array(_arg("trace-at", "").split(",", false)).has(str(f))
		if traced:
			host.vm.trace_name = _arg("trace-name", script_name)
			host.vm.clear_trace()
		# --pace=MS: each frame takes at least MS of real time (the ped models stream on worker threads in real time;
		# an event's model wait times out on the game timer first when the frames run flat out)
		# (and the tree runs a frame: the loader's feed hands its finished loads over in its own process step)
		if int(_arg("pace", "0")) > 0:
			OS.delay_msec(int(_arg("pace", "0")))
			await process_frame
		host._process(DT)
		if pk != null:
			pk._process(DT)
		if frs != null:
			frs.tick()
		if fru != null:
			fru.tick()
		if foj != null:
			foj.tick()
		if traced:
			var tf := FileAccess.open("res://build/money_trace_%s_%d.txt" % [script_name, f], FileAccess.WRITE)
			if tf:
				tf.store_string("\n".join(Array(host.vm.get_trace()).map(func(x): return "%X" % x)))
			host.vm.trace_name = ""
		if host.vm.get("log_natives") != null and _arg("log-native", "") != "":
			var want := Array(_arg("log-native", "").to_upper().split(",", false))
			for e in host.vm.get_native_log():
				var nn := String(e[2]).get_slice("::", String(e[2]).get_slice_count("::") - 1).to_upper()
				if (nn in want or ("*" in want and String(e[1]).to_lower() == script_name)) and f >= int(_arg("log-from", "0")) and log.size() < int(_arg("log-max", "80")):
					# --log-first=N: only the first N calls of each native (a script's whole surface in one run)
					var lf := int(_arg("log-first", "0"))
					if lf > 0:
						log_seen[nn] = int(log_seen.get(nn, 0)) + 1
						if int(log_seen[nn]) > lf:
							continue
					log.append("f %d %s %s %s -> %s" % [f, e[1], e[2], str(e[3]), str(e[4])])
			host.vm.clear_native_log()
		var tid := _tid_of(script_name)
		if tid >= 0 and started < 0:
			started = f
		if tid != last_tid:
			log.append("f %d %s thread %s" % [f, script_name, ("ended (error: %s, state %s)" % [str(host.vm.thread_error(last_tid)), str(host.vm.thread_state(last_tid))]) if tid < 0 else "%d" % tid])
			last_tid = tid
		if _arg("statics", "") != "" and tid >= 0:
			var stv: PackedInt64Array = host.vm.thread_statics(tid)
			var now: Array = []
			for si in _arg("statics", "").split(",", false):
				now.append(stv[int(si)] if int(si) < stv.size() else 0)
			if now != last_statics and log.size() < 200:
				log.append("f %d statics %s = %s" % [f, _arg("statics", ""), str(now)])
				last_statics = now
		if pk != null:
			for h in pk.pickups:
				if not seen_pickups.has(h):
					seen_pickups[h] = f
					var p: Dictionary = pk.pickups[h]
					log.append("f %d pickup %d %s $%d at %s (script %s)" % [f, h, p["type"], int(p["amount"]), str(NativesWorld.to_gta(pk.position_of(h))), str(p["script"])])
		var wl: int = host.wanted_level()
		if wl != wanted_last:
			log.append("f %d wanted level %d" % [f, wl])
			wanted_last = wl
	print("[money_probe] %s at %s: %s" % [script_name, at, ("started at frame %d, running now: %s" % [started, _tid_of(script_name) >= 0]) if started >= 0 else "never started"])
	for l in log:
		print("[money_probe] ", l)
	for t in texts:
		print("[money_probe] text ", t)
	for sl in host.scene_log.slice(0, 16):
		var sa: Array = sl
		print("[money_probe] scene f %d id %d %s %s/%s (clip %.2f s) at %s" % [sa[0], sa[1], sa[2], sa[3], sa[4], host.anim_length(sa[3], sa[4]), str(sa[5])])
	if _arg("watch-global", "") != "" and host.vm.has_method("take_global_watch"):
		for w in host.vm.take_global_watch():
			print("[money_probe] global write ", w)
	if _arg("threads", "") != "":
		var names: Array = []
		for r in host.thread_rows():
			if int(r[2]) != 3:
				names.append(str(r[1]))
		names.sort()
		print("[money_probe] threads (%d): %s" % [names.size(), ", ".join(names)])
	var br: Variant = host.get("brains")
	if br != null:
		for l in (br.get("launched") as Array).slice(0, 30):
			print("[money_probe] brain launched ", l)
	print("[money_probe] cash %d" % Wallet.cash(self))
	for h in host.entity_handles():
		if host.entity(h) != null and h != host.player_handle():
			print("[money_probe] entity %d %s %s at %s%s" % [h, "ped" if host.is_ped(h) else "obj", host.model_name(host.entity_model(h)),
				str(NativesWorld.to_gta(NativesWorld.gpos(host.entity(h)))), " dead" if host.entity(h).get_meta("qc_dead", false) else ""])
	for r in _arg("globals", "").split(",", false):
		var a0 := int(r.get_slice("-", 0))
		var a1 := int(r.get_slice("-", 1)) if "-" in r else a0
		var vals: Array = []
		for i in range(a0, a1 + 1):
			vals.append(str(host.vm.as_int(host.vm.global_raw(i))))
		print("[money_probe] globals %d-%d: %s" % [a0, a1, " ".join(vals)])
	var prog := YscProgram.load_file("%s/%s.qsc" % [host.script_dir, script_name])
	var unb: Dictionary = host.unbound_natives()
	if prog != null:
		var mine := {}
		for i in prog.native_names.size():
			var nm: String = prog.native_names[i]
			mine[nm if nm != "" else YscVm.hex64(prog.native_hashes[i])] = true
		var own: Array = unb.keys().filter(func(n): return mine.has(n))
		own.sort_custom(func(a, b): return int(unb[a]) > int(unb[b]))
		print("[money_probe] unbound in %s (%d): %s" % [script_name, own.size(), ", ".join(own.map(func(n): return "%s %d" % [n, unb[n]]))])
	quit(0)

## The script ped to aim at: --aim-model's nearest, else the nearest script-made ped.
func _aim_target() -> int:
	var want := _arg("aim-model", "")
	var best := 0
	var bd := INF
	var pp := NativesWorld.gpos(player)
	for h in host.entity_handles():
		if h == host.player_handle() or not host.is_ped(h) or host.entity(h) == null:
			continue
		if want != "" and host.model_name(host.entity_model(h)).to_lower() != want:
			continue
		var d := NativesWorld.gpos(host.entity(h)).distance_to(pp)
		if d < bd:
			bd = d
			best = h
	return best
