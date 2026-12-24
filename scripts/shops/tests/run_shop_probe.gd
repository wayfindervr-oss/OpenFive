extends SceneTree
## Shops round 10-27: the game's shop scripts in free roam, headless (no world: a scripted player node). Boots the
## free-roam session as FreeRoamScripts does (startup -> main as a new game, flow_controller and the saves refused),
## puts the player inside a shop and reports what the shop's script does: whether it starts, its help texts, the UI
## calls it makes by kind, the natives it calls that are not bound (its own table), and every call of the natives
## given with --watch (hash or name: their arguments, strings read). The context / accept controls are tapped on a
## cadence (--tap=51,201) so a menu can open.
##
##     Godot --headless --path . --script res://scripts/shops/tests/run_shop_probe.gd -- --shop=clothes_lo
##         [--frames=1800] [--boot=900] [--watch=0xFFA2B456A81EA1EB,DRAW_RECT] [--tap=51,201] [--at=x,y,z (GTA)]
##         [--car=sentinel2] (the player seated in that car, the car held at the point: LS Customs) [--heading=deg]
## Skips without the native VM or the story scripts.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const ClothesItems := preload("res://scripts/shops/clothes_items.gd")
const DT := 1.0 / 30.0
## points on the shops' main room floors (GTA, 1 m up; gamedata/quest_interiors/interiors.json, the room boxes) and their scripts
const SHOPS := {
	"clothes_lo": [Vector3(73.46, -1393.79, 29.35), "clothes_shop_sp"],      ## Binco, Strawberry (v_clotheslo#1)
	"clothes_mid": [Vector3(122.02, -226.55, 54.52), "clothes_shop_sp"],     ## Suburban, Hawick (v_clothesmid#2)
	"clothes_hi": [Vector3(-168.33, -303.48, 38.94), "clothes_shop_sp"],     ## Ponsonbys, Burton (v_clotheshi#0)
	"barber": [Vector3(137.9, -1710.8, 28.6), "hairdo_shop_sp"],          ## Davis (v_barbers#2)
	"tattoo": [Vector3(324.95, 181.76, 103.56), "tattoo_shop"],              ## Vinewood (v_tattoo#2)
	"gun": [Vector3(10.45, -1109.68, 29.79), "gunclub_shop"],                ## Pillbox Hill (v_gun#1)
	"carmod": [Vector3(-341.0, -132.9, 39.0), "carmod_shop"],             ## Burton LSC (v_carmod#1)
	"carmod_air": [Vector3(-1142.3, -1987.5, 13.2), "carmod_shop"],       ## LSC by the airport (shop 39): its entry area
}

var host: ScriptHost
var player: Node3D
var watch := {}
var calls: Array = []
var ui_kinds := {}
var texts: Array = []
var draw_max: Array = []
var draw_frame := -1
var control_log: Array = []
var last_statics: Array = []
var last_tid := -1
var _menu_last := ""

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

func _initialize() -> void:
	if not ClassDB.class_exists("YscVmNative") or not FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/shop_controller.qsc"):
		print("[shop_probe] SKIP: no native VM or story scripts")
		quit(0)
		return
	_run.call_deferred()

func _running(nm: String) -> bool:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == nm and int(r[2]) != 3:
			return true
	return false

static func _joaat(t: String) -> int:
	var h := 0
	for b in t.to_lower().to_utf8_buffer():
		h = (h + b) & 0xFFFFFFFF
		h = (h + (h << 10)) & 0xFFFFFFFF
		h ^= h >> 6
	h = (h + (h << 3)) & 0xFFFFFFFF
	h ^= h >> 11
	h = (h + (h << 15)) & 0xFFFFFFFF
	return h

func _tap(c: int) -> void:
	host.controls[c] = [true, true, false]

func _release(c: int) -> void:
	host.controls[c] = [false, false, true]

func _run() -> void:
	var shop := _arg("shop", "clothes_lo")
	var spec: Array = SHOPS.get(shop, SHOPS["clothes_lo"])
	var at: Vector3 = spec[0]
	if _arg("at", "") != "":
		var p := _arg("at", "").split(",")
		at = Vector3(float(p[0]), float(p[1]), float(p[2]))
	var script_name: String = _arg("script", spec[1])
	# --script-dir=PATH: the scripts from another folder (headset round 11-02: a copy of the story pack's script list, to
	# run the shops without a script the pack lacked)
	host = ScriptHost.new(true, _arg("script-dir", ScriptHost.SCRIPT_DIR))
	player = ScriptedPlayer.AimingPlayer.new()
	player.name = "Player"
	root.add_child(player)
	host.player = player
	host.read_input = false
	host.story_log = false
	host.assume_assets = true
	host.free_roam = true
	host.refused_scripts = PackedStringArray(FreeRoamScripts.REFUSED)
	# --refuse=NAME[,NAME]: also refuse those scripts (headset round 11-02: the story pack had no gunclub_shop)
	for rn in _arg("refuse", "").split(",", false):
		host.refused_scripts.push_back(rn.to_lower())
	host.player_model = _arg("ped", "player_zero")
	root.add_child(host)
	host.set_process(false)
	host.ui_called.connect(func(kind: String, d: Dictionary) -> void:
		ui_kinds[kind] = int(ui_kinds.get(kind, 0)) + 1
		if kind == "text" and texts.size() < 60:
			var s := "%s %s" % [d.get("kind", ""), d.get("label", "")]
			if not texts.has(s):   # each distinct text once (help texts are re-posted every frame)
				texts.push_back(s))
	host.boot()
	# watched natives: their calls logged with the arguments (strings read where they look like pointers)
	for w in _arg("watch", "").split(",", false):
		var nm: String = w
		watch[nm] = 0
		host.vm.register(nm, func(v, t, a: Array) -> Variant:
			watch[nm] = int(watch[nm]) + 1
			if calls.size() < 80:   # each distinct call once
				var shown: Array = []
				for x in a:
					var s := ""
					if x is int and int(x) >= YscVm.PTR_MIN:
						s = str(v.read_string(t, x))
					shown.append(s if s != "" else (snappedf(v.as_float(x), 0.0001) if x is float or (x is int and absi(int(x)) > 100000000) else x))
				var line := "%s %s" % [nm, str(shown)]
				if not calls.has(line):
					calls.append(line)
			return 0)
	# the free-roam shop state (FreeRoamShops; its node is added deferred, this loop runs inside one call)
	var frs: FreeRoamShops = host.get_meta("free_roam_shops") if host.has_meta("free_roam_shops") and _arg("unlock", "1") == "1" else null
	# --log-boot=1: the --log-native natives logged during the boot frames too (frame numbers negative: -boot..-1)
	var log_boot := _arg("log-boot", "") != "" and _arg("log-native", "") != "" and host.vm.get("log_natives") != null
	if log_boot:
		host.vm.log_natives = true
		host.vm.clear_native_log()
	var nboot := int(_arg("boot", "900"))
	for f in nboot:
		NativesWorld.set_gpos(player, NativesWorld.to_godot(at.x + 400.0, at.y + 400.0, at.z))
		host._process(DT)
		if frs != null:
			frs.tick()
		if log_boot:
			var want := Array(_arg("log-native", "").to_upper().split(",", false))
			for e in host.vm.get_native_log():
				var nn := String(e[2]).get_slice("::", String(e[2]).get_slice_count("::") - 1).to_upper()
				if nn in want and control_log.size() < int(_arg("log-max", "60")):
					control_log.append("f %d %s %s %s -> %s" % [f - nboot, e[1], e[2], str(e[3]), str(e[4])])
			host.vm.clear_native_log()
	print("[shop_probe] booted: %d threads" % host.thread_rows().size())
	var car := 0
	if _arg("car", "") != "":
		var mh := _joaat(_arg("car", ""))
		host._requested[mh] = -1   # (REQUEST_MODEL, a frame ago)
		car = host.create_vehicle(mh, NativesWorld.to_godot(at.x, at.y, at.z), float(_arg("heading", "0")))
		host.seat_player(car, -1)
		print("[shop_probe] car %s handle %d" % [_arg("car", ""), car])
	# --cash=N: the character's SP<n>_TOTAL_CASH (a new game's is 0: every purchase is "cannot afford")
	if _arg("cash", "") != "":
		var sp := {"player_zero": 0, "player_one": 1, "player_two": 2}.get(host.player_model, 0) as int
		host.stats[YscVm.wrap32(YscVm.joaat("SP%d_TOTAL_CASH" % sp))] = int(_arg("cash", "0"))
		preload("res://scripts/money/wallet.gd")._sync_cache(host, sp, int(_arg("cash", "0")))   # the cash library's cache (g62237[sp]) with it
	if _arg("log-native", "") != "" and host.vm.get("log_natives") != null:
		host.vm.log_natives = true
		host.vm.clear_native_log()
	var taps: Array = Array(_arg("tap", "51,201").split(",", false)).map(func(s): return int(s))
	var started := -1
	for f in int(_arg("frames", "1800")):
		# the player is held at the point (--hold=F: for F frames; -1: until the shop script has run a second), then left to the
		# scripts (their intros seat the player with synchronized scenes)
		var hold := int(_arg("hold", "1000000"))
		# --scan=X,Y,R,STEP: from frame 100 the player visits a grid of points within R m of (X, Y) (GTA), 8 headings at
		# each, 6 frames apiece; the shop's browse prompts (CSHOP_TRY*) seen at each are printed (where the racks are)
		var scanning := false
		if _arg("scan", "") != "" and f >= 100:
			var sc := _arg("scan", "").split(",")
			var r := float(sc[2])
			var stp := float(sc[3])
			var n := int(floor(2.0 * r / stp)) + 1
			var k := (f - 100) / 6
			var pi_ := k / 8
			if pi_ < n * n:
				at = Vector3(float(sc[0]) - r + stp * float(pi_ % n), float(sc[1]) - r + stp * float(pi_ / n), at.z)
				var hd := 45.0 * float(k % 8)
				NativesWorld.set_gpos(player, NativesWorld.to_godot(at.x + 0.01 * float(f % 2), at.y, at.z))
				NativesWorld.set_gyaw(player, deg_to_rad(hd))
				var sdx := ScriptDraw.of(host)
				for c in (sdx.current(int(host.vm.frame)) if sdx != null else []):
					var lb := String(c.get("label", ""))
					if lb.begins_with("CSHOP_TRY") and (f - 100) % 6 == 5:
						var key := "%s%s at (%.1f, %.1f) heading %d" % [lb, str(c.get("parts", [])), at.x, at.y, int(hd)]
						if not texts.has(key):
							texts.append(key)
				scanning = true
		if not scanning and (car == 0 and (f < hold or (hold < 0 and (started < 0 or f < started + 30)))) or f < 60:
			# --wiggle=1: 2 cm back and forth each frame (the shop re-tests its browse locates only when the player moves)
			var wig := 0.02 * float(f % 2) if _arg("wiggle", "") != "" else 0.0
			NativesWorld.set_gpos(player, NativesWorld.to_godot(at.x + wig, at.y, at.z))
			NativesWorld.set_gyaw(player, deg_to_rad(float(_arg("heading", "0"))))
			if car != 0 and host.entity(car) != null:
				NativesWorld.set_gpos(host.entity(car), NativesWorld.to_godot(at.x, at.y, at.z))
				NativesWorld.set_gyaw(host.entity(car), deg_to_rad(float(_arg("heading", "0"))))
		for c in taps:
			if f % 90 == 45:
				_tap(c)
			elif f % 90 == 47:
				_release(c)
			elif host.controls.has(c) and f % 90 == 48:
				host.controls[c] = [false, false, false]
		# --seq=F:CTL[,F:CTL]: one tap of a control at a frame (menus: 187 down, 188 up, 201 accept, 202 back)
		for s in _arg("seq", "").split(",", false):
			var sf := int(s.get_slice(":", 0))
			var sc := int(s.get_slice(":", 1))
			if f == sf:
				_tap(sc)
			elif f == sf + 2:
				_release(sc)
			elif f == sf + 3:
				host.controls[sc] = [false, false, false]
		var traced: bool = Array(_arg("trace-at", "").split(",", false)).has(str(f))
		if traced:
			host.vm.trace_name = script_name
			host.vm.clear_trace()
		var had_control: bool = host.player_control
		host._process(DT)
		if frs != null:
			frs.tick()
		# --log-native=NAME[,NAME]: every call of those natives by any script (the VM's native log: frame, script,
		# native, arguments, result), without replacing them as --watch does
		if host.vm.get("log_natives") != null and _arg("log-native", "") != "":
			var want := Array(_arg("log-native", "").to_upper().split(",", false))
			for e in host.vm.get_native_log():
				var nn := String(e[2]).get_slice("::", String(e[2]).get_slice_count("::") - 1).to_upper()
				# --log-script=1: only the shop script's calls; arguments that read as floats are shown as floats
				if _arg("log-script", "") != "" and String(e[1]).to_lower() != script_name:
					continue
				if f >= int(_arg("log-from", "0")) and (nn in want or ("*" in want and String(e[1]).to_lower() == script_name)) and control_log.size() < int(_arg("log-max", "60")):
					var shown: Array = []
					for x in Array(e[3]):
						var xi := int(x)
						var fl: float = host.vm.as_float(xi)
						shown.append(snappedf(fl, 0.001) if absi(xi) > 0x30000000 and absf(fl) < 100000.0 and absf(fl) > 0.0001 else xi)
					control_log.append("f %d %s %s %s -> %s" % [f, e[1], e[2], str(shown), str(e[4])])
			host.vm.clear_native_log()
		# --statics=I[,J]: the shop script's statics at those indices, logged when they change (its state machine)
		if _arg("statics", "") != "" and control_log.size() < 60:
			for r in host.thread_rows():
				if String(r[1]).to_lower() == script_name:
					var stv: PackedInt64Array = host.vm.thread_statics(int(r[0]))
					var now: Array = []
					for si in _arg("statics", "").split(",", false):
						now.append(stv[int(si)] if int(si) < stv.size() else 0)
					if now != last_statics:
						control_log.append("f %d statics %s = %s (player at %s)" % [f, _arg("statics", ""), str(now), str(NativesWorld.to_gta(NativesWorld.gpos(player)))])
						last_statics = now
		if host.player_control != had_control and control_log.size() < 20:
			control_log.append("f %d player control %s" % [f, "on" if host.player_control else "off"])
		if traced:
			var pcs: Array = Array(host.vm.get_trace())
			var uniq := {}
			for pc in pcs:
				uniq[pc] = true
			print("[shop_probe] trace f %d: %d pcs, %d distinct" % [f, pcs.size(), uniq.size()])
			# the frame's pcs in order (scratch analysis: map onto a disassembly)
			var tf := FileAccess.open("res://build/shop_trace_%s_%d.txt" % [script_name, f], FileAccess.WRITE)
			if tf:
				tf.store_string("\n".join(pcs.map(func(x): return "%X" % x)))
			host.vm.trace_name = ""
		if started < 0 and _running(script_name):
			started = f
		# the shop script's thread: logged when it ends or a new one starts (shop_controller relaunches it)
		var tid := -1
		for r in host.thread_rows():
			if String(r[1]).to_lower() == script_name and int(r[2]) != 3:
				tid = int(r[0])
		if tid != last_tid and control_log.size() < 60:
			control_log.append("f %d %s thread %s" % [f, script_name, ("ended (error: %s, state %s)" % [str(host.vm.thread_error(last_tid)), str(host.vm.thread_state(last_tid))]) if tid < 0 else "%d" % tid])
			last_tid = tid
		var sd := ScriptDraw.of(host)
		if sd != null:
			var cur: Array = sd.current(int(host.vm.frame))
			# --menu-log=1: the menu's text labels whenever they change (* marks the highlighted row: dark text)
			if _arg("menu-log", "") != "" and control_log.size() < int(_arg("log-max", "60")):
				var labels: Array = []
				for c in cur:
					if c["k"] == "text" and String(c.get("label", "")) != "":
						var col: Color = c.get("c", Color.WHITE)
						var pts: Array = c.get("parts", [])
						labels.append(("*" if col.r < 0.2 and col.a > 0.5 else "") + String(c["label"]) + (str(pts) if not pts.is_empty() else ""))
				var ls := " ".join(labels)
				if ls != _menu_last:
					_menu_last = ls
					control_log.append("f %d menu: %s | torso %s legs %s cash %d" % [f, ls, str(host.entity_state(host.player_handle()).get("components", {}).get(3, [])),
						str(host.entity_state(host.player_handle()).get("components", {}).get(4, [])), int(host.player_stats().get("cash", 0))])
			# the frame kept (render_draw_frame.gd input, build/draw_frame_<shop>.txt): --draw-at=F, else the busiest
			var at_f := int(_arg("draw-at", "-1"))
			if (at_f < 0 and cur.size() > draw_max.size()) or (at_f >= 0 and f == at_f):
				draw_max = cur.duplicate(true)
				draw_frame = f
				var df := FileAccess.open("res://build/draw_frame_%s.txt" % shop, FileAccess.WRITE)
				if df:
					df.store_string(var_to_str({"frame": f, "cmds": draw_max, "blocks": host.conversation.text_blocks.duplicate()}))
	print("[shop_probe] %s at %s: %s %s" % [shop, at, script_name, ("started at frame %d, running now: %s" % [started, _running(script_name)]) if started >= 0 else "never started"])
	var shops: Array = []
	for r in host.thread_rows():
		var n := String(r[1]).to_lower()
		if "shop" in n or "carmod" in n or "gunclub" in n or "hairdo" in n or "tattoo" in n:
			shops.append("%s(%d)" % [n, int(r[2])])
	print("[shop_probe] shop threads: %s" % ", ".join(shops))
	print("[shop_probe] ui calls by kind: %s" % str(ui_kinds))
	var pst: Dictionary = host.entity_state(host.player_handle())
	print("[shop_probe] player components %s props %s decorations %s overlays %s cash %d" % [str(pst.get("components", {})), str(pst.get("props", {})), str(pst.get("decorations", [])), str(pst.get("overlays", {})), int(host.player_stats().get("cash", 0))])
	for eh in [259, 260, 261, 262, 263, 264, 265]:
		if host.entity(eh) != null:
			print("[shop_probe] entity %d %s at %s" % [eh, host.model_name(host.entity_model(eh)), str(NativesWorld.to_gta(NativesWorld.gpos(host.entity(eh))))])
	for sl in host.scene_log.slice(0, 12):
		var sa: Array = sl
		print("[shop_probe] scene f %d id %d %s %s/%s (clip %.2f s) at %s" % [sa[0], sa[1], sa[2], sa[3], sa[4], host.anim_length(sa[3], sa[4]), str(sa[5])])
	for c in control_log:
		print("[shop_probe] ", c)
	# --items=C:I-J[,C:...]: the scripts' clothing item numbers of a component (the drawables' texture counts summed in
	# order, lester1 0x382B9) as drawable / texture of the player's model
	for ispec in _arg("items", "").split(",", false):
		var comp := int(ispec.get_slice(":", 0))
		var rng := ispec.get_slice(":", 1)
		for item in range(int(rng.get_slice("-", 0)), int(rng.get_slice("-", 1)) + 1):
			print("[shop_probe] item %d comp %d = %s" % [item, comp, str(ClothesItems.item_variation(host, host.player_handle(), comp, item))])
	var gt = host._gfx_text()
	for t in texts:
		var lbl := String(t).get_slice(" ", 1)
		var raw := ""
		if gt != null and host.text_tables_available():
			var tables := PackedStringArray(["global"])
			for slot in host.conversation.text_blocks:
				tables.push_back(String(host.conversation.text_blocks[slot]))
			raw = String(gt.raw(lbl, tables)).left(120)
		print("[shop_probe] text ", t, " \"", raw, "\"")
	for c in calls:
		print("[shop_probe] call ", c)
	# --doors-near=R: the door system's entries within R m of the point (state 0 unlocked, 1 locked; ratio)
	var dr := float(_arg("doors-near", "0"))
	if dr > 0.0:
		for dk in host.doors:
			var de: Dictionary = host.doors[dk]
			var dp: Array = de.get("pos", [0, 0, 0])
			if Vector3(float(dp[0]), float(dp[1]), float(dp[2])).distance_to(at) <= dr:
				print("[shop_probe] door 0x%08X model 0x%08X at %s: state %s ratio %s" % [int(dk) & 0xFFFFFFFF, int(de.get("model", 0)) & 0xFFFFFFFF, str(dp), str(de.get("state", "-")), str(de.get("ratio", "-"))])
	print("[shop_probe] script draws: the busiest frame %d had %d commands" % [draw_frame, draw_max.size()])
	var stage := ScriptDrawStage.new()
	stage.host = host
	for c in draw_max.slice(0, 40):
		var d: Dictionary = c
		var extra := ""
		if d["k"] == "text":
			extra = "'%s' scale %.2f font %d just %d" % [stage.text_of(d), float(d.get("scale", 0)), int(d.get("font", 0)), int(d.get("just", 1))]
		elif d["k"] == "sprite":
			extra = "%s/%s" % [d["dict"], d["tex"]]
		print("[shop_probe] draw %s at (%.3f, %.3f) %s %s" % [d["k"], float(d["x"]), float(d["y"]), extra, str(d.get("c", ""))])
	stage.free()
	for w in watch:
		print("[shop_probe] watched %s: %d calls" % [w, int(watch[w])])
	# --globals=A-B[,C-D]: those globals at the end (the shops' save state 115632+shop, runtime 103981+shop)
	for r in _arg("globals", "").split(",", false):
		var a0 := int(r.get_slice("-", 0))
		var a1 := int(r.get_slice("-", 1)) if "-" in r else a0
		var vals: Array = []
		for i in range(a0, a1 + 1):
			vals.append(str(host.vm.as_int(host.vm.global_raw(i))))
		print("[shop_probe] globals %d-%d: %s" % [a0, a1, " ".join(vals)])
	# the shop script's own unbound natives
	var prog := YscProgram.load_file("%s/%s.qsc" % [host.script_dir, script_name])
	var unb: Dictionary = host.unbound_natives()
	if prog != null:
		var mine := {}
		for i in prog.native_names.size():
			var nm: String = prog.native_names[i]
			mine[nm if nm != "" else YscVm.hex64(prog.native_hashes[i])] = true
		var own: Array = unb.keys().filter(func(n): return mine.has(n))
		own.sort_custom(func(a, b): return int(unb[a]) > int(unb[b]))
		print("[shop_probe] unbound in %s (%d): %s" % [script_name, own.size(), ", ".join(own.map(func(n): return "%s %d" % [n, unb[n]]))])
	quit(0)
