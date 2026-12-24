extends SceneTree
## TEST ONLY (odd jobs round 1, 11-09): an odd job played headless from one of our story saves, the game's own job
## scripts running in the VM as they do in the game. The scripted player (ScriptedPlayer) does only what a player
## would: sits in a vehicle, presses the horn, drives to the blips the job's script puts up, stops. Never used by
## the game.
##
## Godot --headless --path . --script res://scripts/script_vm/tests/run_odd_job.gd -- --job=taxi --load=t2_end
##     [--save-dir=res://build/saves] [--frames=12000] [--boot=300] [--at=x,y,z] [--heading=deg]
##     [--out=res://build/odd_job_<job>.txt] [--timer=MS] [--log=NATIVE,...] [--trace-script=S --trace-at=F,...]
##     [--statics-script=S --statics=I,J,...] [--fares=N]
##
## Jobs:
##   taxi   the player is put at --at in a taxi (driver); the horn (INPUT_VEH_HORN) asks controller_taxi's dispatch
##          for a fare; the taxi is driven to the fare's blip and stopped beside the fare, then to the destination's
##          blip and stopped there; repeated --fares times (default 1). The cash (SPn_TOTAL_CASH) before / after.
## Every 150 frames: the job's threads, the player, the cash. At the end: the texts seen and the unbound natives the
## job's scripts called.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const PhoneResponderScript := preload("res://scripts/script_vm/tests/phone_responder.gd")
const Wallet := preload("res://scripts/money/wallet.gd")
const DT := 1.0 / 30.0
const HORN := 86              ## INPUT_VEH_HORN
const HELP_FRAMES := 240      ## a help text counts as on screen this long (as run_money_probe's HelpState)

var host: ScriptHost
var sp: ScriptedPlayer
var out: FileAccess
var _save := {}
var _texts: Array = []         ## [frame, label] in the order shown (each change)
var _last_text := ""
var _help_at := -100000
var _help_label := ""
var _blips := {}               ## blip handle -> {script, entity, pos, frame}
var _job_scripts := PackedStringArray()
var _events: Array = []        ## [frame, what] the job's milestones

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

## Headless stand-in for the UI: the phone movie's answers (PhoneResponder) and the help text's "being displayed"
## (a help shown within HELP_FRAMES; the job controllers re-print their prompts while it reads FALSE).
class JobUi:
	var phone
	var run
	func ui_query(name: String, args: Array) -> Variant:
		if name == "IS_HELP_MESSAGE_BEING_DISPLAYED" or name == "IS_HELP_MESSAGE_ON_SCREEN":
			return int(run.host.vm.frame) - int(run._help_at) < HELP_FRAMES
		if phone != null:
			return phone.ui_query(name, args)
		return null

func _init() -> void:
	var job := _arg("job", "taxi")
	var frames := int(_arg("frames", "12000"))
	if not ClassDB.class_exists("YscVmNative"):
		print("[odd_job] SKIP: no native VM")
		quit(0)
		return
	host = ScriptHost.new(true, _arg("script-dir", ScriptHost.SCRIPT_DIR))
	_save = SaveGame.load_requested(OS.get_cmdline_user_args())
	if not _save.is_empty():
		SaveGame.begin_load(host, _save)
	var player := ScriptedPlayer.AimingPlayer.new()
	player.name = "ScriptedPlayer"
	get_root().add_child.call_deferred(player)
	get_root().add_child.call_deferred(host)
	var fx := PtfxManager.new()
	get_root().add_child.call_deferred(fx)
	PtfxManager._instance = fx
	host.player = player
	if _save.is_empty():
		host.player_model = _arg("ped", "player_one")
	host.install_natives()
	var ui := JobUi.new()
	ui.run = self
	ui.phone = PhoneResponderScript.new()
	ui.phone.attach(host)
	host.ui_responder = ui
	host.set_process(false)
	host.story_log = false
	sp = ScriptedPlayer.new(host)
	out = FileAccess.open(_arg("out", "res://build/odd_job_%s.txt" % job), FileAccess.WRITE)
	var logged := PackedStringArray(_arg("log", "").split(",", false))
	if not logged.is_empty():
		host.vm.log_natives = true
		host.vm.set_log_only(logged)
	host.ui_called.connect(_on_ui)
	if not _save.is_empty():
		SaveGame.finish_load(host, _save)
		out.store_line("loaded save %s (%s)" % [_save.get("slot", "?"), str(_save.get("meta", {}))])
	if _arg("timer", "") != "":
		host.vm.time_ms = int(_arg("timer", "0"))
	host.boot()
	# --watch-globals=from-to[,...]: every script write that changes a global in [from, to) (run_scripted_story's)
	if _arg("watch-globals", "") != "" and host.native_vm:
		var ranges := PackedInt64Array()
		for r in _arg("watch-globals", "").split(","):
			ranges.append(int(r.get_slice("-", 0)))
			ranges.append(int(r.get_slice("-", 1)) if r.contains("-") else int(r) + 1)
		host.vm.set_global_watch(ranges)
	# headless there is no collision world: the ground answers flat at the asked height (run_scripted_story's
	# --flat-ground, TEST ONLY)
	host.vm.register("GET_GROUND_Z_FOR_3D_COORD", func(v, t, a: Array) -> Variant:
		var z = host.ground_z(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])))
		v.store_ptr(t, a[3], v.f32(float(z) if z != null else v.as_float(a[2])))
		return 1)
	match job:
		"taxi":
			_job_scripts = PackedStringArray(["controller_taxi", "taxilauncher", "taxi_procedural"])
			_plan_taxi(frames)
		"props":
			_job_scripts = PackedStringArray(["main"])
			_plan_props()
		"trafficking":
			_job_scripts = PackedStringArray(["controller_trafficking", "traffick_ground", "traffick_air"])
			_plan_trafficking(frames)
		_:
			out.store_line("unknown job %s" % job)
	_report()
	if _arg("assets-out", "") != "":
		_write_assets(_arg("assets-out", ""))
	out.close()
	quit(0)

## --assets-out=<path>: what the run's scripts asked for (models by class, clip dictionaries, recordings, waypoint
## routes, cutscenes), as run_scripted_story's list (pack_story.gd --assets): the job's pack candidates.
func _write_assets(path: String) -> void:
	var doc := {"peds": [], "props": [], "vehicles": [], "anims": [], "cutscenes": [], "recordings": [], "waypoints": []}
	for mh in host._requested:
		var nm: String = host.model_name(int(mh))
		var kind: String = host.model_class(int(mh))
		if nm != "" and kind != "" and not (doc[{"ped": "peds", "object": "props", "vehicle": "vehicles"}[kind]] as Array).has(nm):
			doc[{"ped": "peds", "object": "props", "vehicle": "vehicles"}[kind]].push_back(nm)
	var dicts := {}
	for d in host.anim_dicts:
		dicts[String(d).to_lower()] = true
	for e in host.scene_log:
		dicts[String(e[3])] = true
	for d in dicts:
		if ClipDicts.has_dict(d):
			doc.anims.push_back(d)
	for c in host.cutscenes_requested:
		doc.cutscenes.push_back(c)
	for k in host._recordings:
		var parts := String(k).split("|")
		doc.recordings.push_back(VehicleRecording.file_name(parts[0], int(parts[1])))
	for r in preload("res://scripts/script_vm/natives/natives_waypoints.gd").ever_requested:
		doc.waypoints.push_back(r)
	doc["player_model"] = host.player_model
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(doc, "\t"))
		out.store_line("assets -> %s: %s" % [path, str(doc.keys().map(func(k): return "%s %d" % [k, (doc[k] as Array).size() if doc[k] is Array else 1]))])

func _on_ui(kind: String, data: Dictionary) -> void:
	var f: int = host.vm.frame
	if kind == "text":
		var lbl := str(data.get("label", ""))
		if str(data.get("type", data.get("kind", ""))) == "help":
			_help_at = f
			_help_label = lbl
		if lbl != "" and lbl != _last_text:
			_last_text = lbl
			_texts.push_back([f, lbl])
			out.store_line("f %d text %s %s %s" % [f, str(data.get("type", "")), lbl, _txt(lbl)])
	elif str(data.get("call", "")) == "CLEAR_HELP":
		_help_at = -100000
	if kind == "blip_add":
		_blips[int(data.get("handle", 0))] = {"script": str(data.get("script", "")).to_lower(), "entity": int(data.get("entity", 0)),
			"pos": data.get("pos", []), "frame": f, "call": str(data.get("call", ""))}
		out.store_line("f %d blip_add %s" % [f, str(data).left(220)])
	elif kind == "blip_remove":
		_blips.erase(int(data.get("handle", 0)))
	elif kind == "blip_set" and str(data.get("call", "")) == "SET_BLIP_COORDS" and _blips.has(int(data.get("handle", 0))):
		var a: Array = data.get("args", [])
		if a.size() >= 3:
			_blips[int(data.get("handle", 0))]["pos"] = [a[0], a[1], a[2]]

func _txt(label: String) -> String:
	var gt = host._gfx_text()
	if gt == null or not host.text_tables_available():
		return ""
	var tables := PackedStringArray(["global"])
	for slot in host.conversation.text_blocks:
		tables.push_back(String(host.conversation.text_blocks[slot]))
	return "\"%s\"" % String(gt.raw(label, tables)).left(120)

func _row(name: String) -> Array:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == name and int(r[2]) != 3:
			return r
	return []

func _statics(name: String) -> Array:
	var r := _row(name)
	return host.vm.thread_statics(r[0]) if not r.is_empty() else []

func _gta(h: int, ped := false) -> Vector3:
	var n: Node3D = host.entity(h)
	if n == null:
		return Vector3.INF
	var a: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
	return Vector3(a[0], a[1], a[2] + (NativesWorld.PED_ROOT_HEIGHT if ped else 0.0))

func _cash() -> int:
	return int(host.player_stats().get("cash", 0))

func _event(what: String) -> void:
	_events.push_back([host.vm.frame, what])
	out.store_line("f %d EVENT %s (cash %d)" % [host.vm.frame, what, _cash()])
	out.flush()

## One frame: the loader, the scripted player, the host.
func _step(f: int) -> void:
	ClipFeed.pump()
	sp.tick(DT)
	var traced: bool = Array(_arg("trace-at", "").split(",", false)).has(str(f))
	if traced:
		var r0 := _row(_arg("trace-script", "taxi_procedural").to_lower())
		host.vm.trace_name = String(r0[1]) if not r0.is_empty() else ""
		host.vm.clear_trace()
	host._process(DT)
	if traced:
		out.store_line("trace %d: %s" % [f, " ".join(Array(host.vm.get_trace()).map(func(pc): return "%X" % pc))])
		host.vm.trace_name = ""
	for e in host.vm.get_native_log():
		out.store_line("f %d %s %s %s -> %s" % [f, e[1], e[2], str(e[3]), str(e[4])])
	host.vm.clear_native_log()
	if _arg("watch-globals", "") != "" and host.native_vm:
		for w in host.vm.take_global_watch():
			out.store_line("f %d watch g%d %d -> %d by %s pc %X stack %s" % [int(w[0]), int(w[4]), int(w[5]), int(w[6]), str(w[1]),
				int(w[2]), str(Array(w[3]).map(func(x): return "%X" % int(x)))])
	if f % 150 == 0:
		var rows := []
		for nm in _job_scripts:
			var r := _row(nm)
			rows.push_back("%s %s" % [nm, ("pc %X" % host.vm.thread_pc(r[0])) if not r.is_empty() else "-"])
		var pv: int = host.ped_vehicle(host.player_handle())
		out.store_line("f %d %s | player %s veh %d | cash %d | clock %.0f" % [f, ", ".join(rows), str(sp.player_pos().snapped(Vector3.ONE * 0.1)),
			pv, _cash(), host.clock_minutes()])
		var ss := _arg("statics-script", "")
		if ss != "":
			var st := _statics(ss)
			if not st.is_empty():
				out.store_line("f %d %s statics %s" % [f, ss, str(Array(_arg("statics", "").split(",", false)).map(func(i): return int(st[int(i)]) if int(i) < st.size() else 0))])
		out.flush()

func _vec(s: String) -> Vector3:
	var p := s.split(",")
	return Vector3(float(p[0]), float(p[1]), float(p[2]))

## The newest blip a script put on a ped / a coordinate (Vector3.INF / 0: none).
func _blip_of(script: String, want_ped: bool) -> Dictionary:
	var best := {}
	for h in _blips:
		var b: Dictionary = _blips[h]
		if b.script != script:
			continue
		var is_ped: bool = int(b.entity) != 0 and host.is_ped(int(b.entity))
		if want_ped != is_ped:
			continue
		if want_ped or (b.pos is Array and (b.pos as Array).size() >= 3):
			if best.is_empty() or int(b.frame) >= int(best.frame):
				best = b
	return best

func _blip_pos(b: Dictionary) -> Vector3:
	if b.is_empty():
		return Vector3.INF
	if int(b.entity) != 0:
		return _gta(int(b.entity), host.is_ped(int(b.entity)))
	var p: Array = b.pos
	return Vector3(float(p[0]), float(p[1]), float(p[2]))

# -- taxi -----------------------------------------------------------------------------------------------------------

var _taxi := 0
var _fare := 0

## The taxi job (controller_taxi -> Taxi_Procedural): see the header.
func _plan_taxi(frames: int) -> void:
	var boot := int(_arg("boot", "300"))
	var at := _vec(_arg("at", "895.0,-179.0,73.8"))
	var fares := int(_arg("fares", "1"))
	var cash0 := -1
	var phase := "boot"
	var phase_at := 0
	var done_fares := 0
	for f in frames:
		if f == boot:
			cash0 = _cash()
			# TEST ONLY: the player put at a road in the city in a taxi (a player takes one off the street)
			var vh: int = YscVm.wrap32(YscVm.joaat("taxi"))
			host._requested[vh] = -1
			host._requested[vh & 0xFFFFFFFF] = -1
			host.move_entity(host.player_handle(), NativesWorld.to_godot(at.x, at.y, at.z + 1.0))
			_taxi = host.create_vehicle(vh, NativesWorld.to_godot(at.x, at.y, at.z), float(_arg("heading", "90")))
			if _taxi != 0:
				host.seat_player(_taxi, -1)
				sp.enter_vehicle(_taxi)
			_event("in taxi %d at %s (player vehicle %d)" % [_taxi, str(at), host.ped_vehicle(host.player_handle())])
			phase = "offer"
			phase_at = f
		match phase:
			"offer":
				# controller_taxi's prompt (TC_HOWTOSTART), then the horn asks dispatch
				if f - phase_at > 60 and (f - phase_at) % 240 == 61 and _row("taxi_procedural").is_empty():
					sp.press(HORN, 3)
					_event("horn")
				if not _row("taxi_procedural").is_empty():
					_event("Taxi_Procedural running")
					phase = "to_fare"
					phase_at = f
			"to_fare":
				var b := _blip_of("taxi_procedural", true)
				if not b.is_empty() and not sp.busy():
					_fare = int(b.entity)
					var fp := _gta(_fare, true)
					_event("fare %d blipped at %s" % [_fare, str(fp)])
					# up the road to the fare, stopping 4 m short of it and 3 m to its side (the kerb)
					sp.drive_to_by(func() -> Vector3:
						var p := _gta(_fare, true)
						if p == Vector3.INF:
							return Vector3.INF
						var me := _gta(_taxi)
						var d := Vector2(p.x - me.x, p.y - me.y)
						if d.length() < 6.0:
							return me
						var n := d.normalized()
						return Vector3(p.x - n.x * 5.0 + n.y * 2.5, p.y - n.y * 5.0 - n.x * 2.5, p.z - 1.0), 14.0)
					phase = "pickup"
					phase_at = f
			"pickup":
				if not sp.busy() and host.ped_vehicle(_fare) == _taxi:
					_event("fare %d in the taxi (seat %d)" % [_fare, int(host.entity_state(_fare).get("seat", -9))])
					phase = "to_dest"
					phase_at = f
				elif f - phase_at > 3000 and f % 300 == 0:
					out.store_line("f %d waiting for the fare: %s state %s" % [f, str(_gta(_fare, true)), str(host.entity_state(_fare)).left(300)])
			"to_dest":
				var d := _blip_of("taxi_procedural", false)
				if not d.is_empty() and not sp.busy() and int(d.frame) > phase_at - 30:
					var dp := _blip_pos(d)
					_event("destination blipped at %s" % str(dp))
					sp.drive_to_by(func() -> Vector3: return _blip_pos(_blip_of("taxi_procedural", false)), float(_arg("speed", "20")))
					phase = "drop"
					phase_at = f
			"drop":
				if not sp.busy() and host.ped_vehicle(_fare) != _taxi:
					done_fares += 1
					_event("fare %d out (fare %d of %d)" % [_fare, done_fares, fares])
					phase = "paid"
					phase_at = f
			"paid":
				if f - phase_at > 300:
					_event("cash %d -> %d" % [cash0, _cash()])
					if done_fares >= fares:
						phase = "end"
					else:
						phase = "offer"
						phase_at = f
			"end":
				if f - phase_at > 600:
					break
		_step(f)

func _report() -> void:
	out.store_line("events:")
	for e in _events:
		out.store_line("  f %d %s" % e)
	out.store_line("texts: %s" % ", ".join(_texts.map(func(t): return "%d:%s" % t)))
	out.store_line("player stats %s" % str(host.player_stats()))
	var unb: Dictionary = host.unbound_natives()
	for s in _job_scripts:
		var prog := YscProgram.load_file("%s/%s.qsc" % [host.script_dir, s])
		if prog == null:
			continue
		var mine := {}
		for i in prog.native_names.size():
			var nm: String = prog.native_names[i]
			mine[nm if nm != "" else YscVm.hex64(prog.native_hashes[i])] = true
		var own := unb.keys().filter(func(n): return mine.has(n))
		own.sort_custom(func(a, b): return int(unb[a]) > int(unb[b]))
		out.store_line("unbound in %s (%d): %s" % [s, own.size(), ", ".join(own.map(func(n): return "%s %d" % [n, unb[n]]))])

# -- trafficking ----------------------------------------------------------------------------------------------------

const CONTEXT := 51           ## INPUT_CONTEXT (main's property purchase: the prompt, then the confirm)
const BITSET0 := 124376       ## g114963.f_9094.f_99.f_219[0] (controller_Trafficking 0xD30E: bit 15)
const HANGAR_SIGN := Vector3(2147.32, 4795.21, 40.09)

## TEST ONLY: Trevor at the McKenzie Field Hangar's sign with --test-cash (default 500000: an injection, not the
## game's money) buys it through main's own purchase (INPUT_CONTEXT on PROPR_PUR_TRAF, again on PROPR_PUR_CONF); then
## controller_Trafficking's vehicle blips are taken (the player seated in the newest blipped vehicle, --kind=ground:
## the dune, air: the plane) and Traffick_* is followed: the player drives to the newest blip of the job's script.
func _plan_trafficking(frames: int) -> void:
	var boot := int(_arg("boot", "300"))
	var phase := "boot"
	var phase_at := 0
	var job := "traffick_ground" if _arg("kind", "ground") == "ground" else "traffick_air"
	var veh := 0
	var cash0 := 0
	for f in frames:
		match phase:
			"boot":
				if f >= boot:
					cash0 = _cash()
					# the stat and the cash library's cache together (as Wallet / run_scripted_story's --test-cash; the
					# host is not in the tree in this loop, so Wallet.add would not find it)
					var spi := Wallet.sp_of(host)
					host.stats[Wallet.cash_key(spi)] = int(_arg("test-cash", "500000"))
					Wallet._sync_cache(host, spi, int(_arg("test-cash", "500000")))
					_event("TEST CASH INJECTION %d -> %d (not the game's money)" % [cash0, _cash()])
					cash0 = _cash()
					phase = "sign"
					phase_at = f
			"sign":
				host.move_entity(host.player_handle(), NativesWorld.to_godot(HANGAR_SIGN.x + 1.0, HANGAR_SIGN.y, HANGAR_SIGN.z + 1.0))
				var want := _help_label in ["PROPR_PUR_TRAF", "PROPR_PUR_CONF"] and f - int(_help_at) < HELP_FRAMES
				if want and (f - phase_at) % 45 == 0:
					sp.press(CONTEXT, 3)
					_event("context on %s" % _help_label)
				if _gv(BITSET0) & (1 << 15) != 0:
					_event("bitset 0 bit 15 set (code 19): cash %d -> %d" % [cash0, _cash()])
					phase = "offer"
					phase_at = f
				elif f - phase_at > 4000:
					_event("no purchase")
					break
			"offer":
				# the job's vehicle: controller_Trafficking's plane or buggy by the hangar (blip_controller's static
				# blips mark them: BLIP_ARMS_DEALING_AIR / BLIP_ARMS_DEALING), nearest the sign
				var vb := 0
				var best_d := 80.0
				for h in host.entity_handles():
					if host.entity_kind(h) != "vehicle":
						continue
					var vt: String = host.vehicle_type(host.entity_model(h))
					if (job == "traffick_air") != (vt == "PLANE"):
						continue
					var dd := _gta(h).distance_to(HANGAR_SIGN)
					if dd < best_d:
						best_d = dd
						vb = h
				if vb != 0 and f - phase_at > 60:
					veh = vb
					var vp := _gta(veh)
					host.move_entity(host.player_handle(), NativesWorld.to_godot(vp.x, vp.y, vp.z + 1.0))
					host.seat_player(veh, -1)
					sp.enter_vehicle(veh)
					_event("in %s %d (%s) at %s" % [host.model_name(host.entity_model(veh)), veh, host.vehicle_type(host.entity_model(veh)), str(vp)])
					phase = "job"
					phase_at = f
				elif f - phase_at > 3000:
					_event("no job vehicle blipped")
					break
			"job":
				if not _row(job).is_empty() and phase_at >= 0:
					_event("%s running" % job)
					phase_at = -f
				if phase_at < 0 and not sp.busy():
					var best := {}
					for h in _blips:
						var b: Dictionary = _blips[h]
						if b.script == job and (best.is_empty() or int(b.frame) > int(best.frame)):
							best = b
					if not best.is_empty() and _blip_pos(best) != Vector3.INF:
						var key := "%s" % str(_blip_pos(best).snapped(Vector3.ONE))
						if key != str(get_meta("last_goal", "")):
							set_meta("last_goal", key)
							_event("to %s's blip at %s (%s)" % [job, key, best.call])
						var target := best
						sp.drive_to_by(func() -> Vector3: return _blip_pos(target), float(_arg("speed", "20")))
				if phase_at < 0 and _row(job).is_empty() and f + phase_at > 120:
					_event("%s ended: cash %d -> %d" % [job, cash0, _cash()])
					phase = "end"
					phase_at = f
			"end":
				if f - phase_at > 300:
					break
		_step(f)

func _gv(i: int) -> int:
	return int(host.vm.as_int(host.vm.global_raw(i)))

# -- props ----------------------------------------------------------------------------------------------------------

## main's property signs (func 0xB4103: the for-sale sign of each property index, GTA coordinates), with the label
## suffix 0xB705D gives each (PROPR_PUR_<x>)
const PROP_SIGNS := [[0, "TOWI", Vector3(408.34, -1623.84, 28.29)], [1, "TAXI", Vector3(898.37, -177.08, 72.68)],
	[2, "TRAF", Vector3(2147.32, 4795.21, 40.09)], [3, "SOCO", Vector3(-1584.33, 5193.49, 2.96)],
	[4, "CMSH", Vector3(1191.30, 2672.06, 36.73)], [5, "CINV", Vector3(336.21, 172.43, 102.21)],
	[6, "CIND", Vector3(394.55, -703.38, 28.27)], [7, "CINM", Vector3(-1413.18, -206.06, 46.29)],
	[8, "GOLF", Vector3(-1339.49, -21.19, 50.35)], [9, "CSCR", Vector3(1524.33, -2108.27, 75.72)],
	[10, "WEED", Vector3(-1172.19, -1577.43, 3.38)], [11, "BARTE", Vector3(-560.38, 274.55, 82.02)],
	[12, "BARPI", Vector3(221.08, 340.78, 104.59)], [13, "BARHE", Vector3(-296.72, 6259.73, 30.49)],
	[14, "BARHO", Vector3(-2201.40, 4291.00, 47.32)]]

## TEST ONLY: the player stands at each property's sign in turn (--dwell frames, default 240) after the boot; the help
## main shows there is the property's state for this character (PROPR_PUR_<x>: on sale to him; PROPR_PUR_O<who>: on
## sale to another character; nothing: not on sale).
func _plan_props() -> void:
	var boot := int(_arg("boot", "300"))
	var dwell := int(_arg("dwell", "240"))
	var f := 0
	while f < boot:
		_step(f)
		f += 1
	var res := []
	for p in PROP_SIGNS:
		var at: Vector3 = p[2]
		var seen := []
		var from := _texts.size()
		for k in dwell:
			host.move_entity(host.player_handle(), NativesWorld.to_godot(at.x + 1.0, at.y, at.z + 1.0))
			_step(f)
			f += 1
		for t in _texts.slice(from):
			if String(t[1]).begins_with("PROPR"):
				seen.append(t[1])
		res.append("%d %s: %s" % [p[0], p[1], ", ".join(seen) if not seen.is_empty() else "-"])
		out.store_line("f %d prop %d %s: %s" % [f, p[0], p[1], str(seen)])
		host.move_entity(host.player_handle(), NativesWorld.to_godot(at.x + 200.0, at.y + 200.0, at.z + 1.0))
		for k in 60:   # away from the sign, so the next one's prompt is fresh
			_step(f)
			f += 1
	_event("props: " + "; ".join(res))
