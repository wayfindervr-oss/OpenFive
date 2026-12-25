extends SceneTree
## TEST ONLY: a new game played headless with a scripted player (ScriptedPlayer), to push story
## missions past the moments that wait on player input.
##
## Godot --headless --path . --script res://scripts/script_vm/tests/run_scripted_story.gd -- --plan=armenian2
##     [--frames=N] [--script-dir=res://gamedata/scripts] [--log=<script>[,...]] [--out=res://build/plan_<plan>.txt]
##
## Plans (the player's part, in order; missions before the planned one are passed as their pass routine
## would, after their intro cutscenes):
##   prologue1  hostage stage: aim at the hostages (stage 4), then walk the depot route
##   armenian2  prologue1 and armenian1 passed, Simeon's call answered, walk into the dealership door
##              trigger, enter the car the mission gives Franklin, drive to the gates (first stage)
## Every 150 frames: the watched mission's state, pc and the player position; scripted-player notes;
## at the end the asset gaps.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const NativesWaypoints := preload("res://scripts/script_vm/natives/natives_waypoints.gd")
const NativesTow := preload("res://scripts/script_vm/natives/natives_tow.gd")
const PhoneResponderScript := preload("res://scripts/script_vm/tests/phone_responder.gd")
const SELECT := 176  # INPUT_CELLPHONE_SELECT (answers a call)

var host: ScriptHost
var _save := {}
var sp: ScriptedPlayer
var out: FileAccess
var gv: Callable
var phone
var _last_text := ""

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

func _init() -> void:
	var plan := _arg("plan", "armenian2")
	if plan == "prologue1" and _arg("wheel-axis", "") == "":
		pass
	var frames := int(_arg("frames", "20000"))
	_live = _arg("live", "") != ""
	_live_from = _arg("live-from", "")
	host = (LiveHost if _live or _live_from != "" else ScriptHost).new(true, _arg("script-dir", ScriptHost.SCRIPT_DIR))
	# --load=<slot> [--save-dir=res://build/saves]: boot from one of our saves (SaveGame, as main.gd does) instead of a
	# new game; --chain-done=<mission>[,...] marks the chain's missions the save has passed (round 13: start from
	# family1's autosave instead of replaying 117,000 frames)
	_save = SaveGame.load_requested(OS.get_cmdline_user_args())
	if not _save.is_empty():
		SaveGame.begin_load(host, _save)
	var player := ScriptedPlayer.AimingPlayer.new()
	player.name = "ScriptedPlayer"
	get_root().add_child.call_deferred(player)
	get_root().add_child.call_deferred(host)
	var fx := PtfxManager.new()  # until fx-round2 lands: no main loop yet in _init
	get_root().add_child.call_deferred(fx)
	PtfxManager._instance = fx
	host.player = player
	if _save.is_empty():
		host.player_model = "player_zero" if plan in ["prologue1", "chain"] else "player_one"
	host.install_natives()
	# --unbind=NAME,...: natives answered 0 again (diagnostics: which binding changed a mission)
	for nm in _arg("unbind", "").split(",", false):
		host.vm.register(nm, func(_v, _t, _a: Array) -> Variant: return 0)
	# --movies=1 (missions round 23): the scripts' Scaleform movies run headless on our player (GfxScriptBridge), so a
	# movie's method return values are the movie's own (lester1's desktop_pc: which icon or button is under the
	# cursor). Only the movie queries are answered by it; the other UI queries keep the VM's stubs as before.
	if _arg("movies", "") != "":
		_bridge = GfxScriptBridge.new()
		get_root().add_child.call_deferred(_bridge)
		_bridge.attach(host)
		host.ui_responder = MovieOnlyResponder.new(_bridge)
		host.ui_called.connect(func(kind: String, data: Dictionary) -> void:
			if kind == "movie_method" and str(data.get("movie", "")).to_lower() == "desktop_pc":
				_pc_methods.append([host.vm.frame, data.get("handle"), data.get("method"), data.get("ret_id", -1)]))
	if _arg("ui", "") == "phone":  # a stand-in phone movie answers the phone's selection queries
		phone = PhoneResponderScript.new()
		phone.attach(host)
		phone.selection = int(_arg("sel", "0"))
	if _bridge != null and phone != null:   # both: the bridge's movies answer their own return values, the phone stand-in the phone's
		var mr := MovieOnlyResponder.new(_bridge, phone)
		host.ui_responder = mr
		host.ui_called.connect(func(kind: String, data: Dictionary) -> void:
			if kind == "movie_method" and data.has("ret_id") and str(data.get("movie", "")).to_lower().begins_with("cellphone"):
				mr.cell_rets[int(data["ret_id"])] = true)
	# the phone's lists as the phone scripts fill them (SET_DATA_SLOT on the cellphone movie: view, slot, ... the
	# entry's label): which slot a contact is in (missions round 23: lester1's detonator contact)
	host.ui_called.connect(func(kind: String, data: Dictionary) -> void:
		if kind == "movie_method" and str(data.get("movie", "")).to_lower().begins_with("cellphone") \
				and str(data.get("method", "")) == "SET_DATA_SLOT":
			var args: Array = data.get("args", [])
			if args.size() >= 2:
				var parts := PackedStringArray()
				for x in args:
					parts.append(_txt(str(x.get("gxt", ""))) + str(x.get("gxt", "")) if x is Dictionary else str(x))
				_phone_slots["%d|%d" % [int(args[0]), int(args[1])]] = " ".join(parts))

	host.set_process(false)
	host.story_log = _arg("story-log", "") != ""  # the plan writes its own log (--story-log=1: the host's thread log on stdout)
	sp = ScriptedPlayer.new(host)
	gv = func(i: int) -> int: return host.vm.as_int(host.vm.global_raw(i))
	out = FileAccess.open(_arg("out", "res://build/plan_%s.txt" % plan), FileAccess.WRITE)
	var logged := PackedStringArray(_arg("log", "").split(",", false))
	if not logged.is_empty():
		host.vm.log_natives = true
		if logged[0] != "all":
			host.vm.set_log_only(logged)
	var ui_from := int(_arg("ui-from", "-1"))
	host.ui_called.connect(func(kind: String, data: Dictionary) -> void:
		if ui_from >= 0 and host.vm.frame >= ui_from and host.vm.frame < ui_from + int(_arg("ui-frames", "900")):
			out.store_line("f %d ui %s %s" % [host.vm.frame, kind, str(data).left(240)]))
	# --ui-json=<path>: every UI call in full, one JSON object a line (the UI step's replay input,
	# scripts/ui/tools/ui_replay.gd); sounds and doors (the world's) are left out
	var ui_json_path := _arg("ui-json", "")
	if ui_json_path != "":
		var uj := FileAccess.open(ui_json_path, FileAccess.WRITE)
		host.ui_called.connect(func(kind: String, data: Dictionary) -> void:
			if kind != "sound" and kind != "door" and kind != "music":
				uj.store_line(JSON.stringify(data))
				uj.flush())
	host.ui_called.connect(func(kind: String, data: Dictionary) -> void:
		# round 28: every entity blip by its script (The Jewel Store Job's crew on their bikes)
		if kind == "blip_add" and data.has("entity"):
			_entity_blips[int(data.handle)] = [str(data.get("script", "")).to_lower(), int(data.entity)]
		elif kind == "blip_remove":
			_entity_blips.erase(int(data.get("handle", 0)))
		if kind == "blip_add" and data.has("entity") and host.is_ped(int(data.entity)):
			_entity_blip = int(data.entity)
			_ped_blips[int(data.handle)] = int(data.entity)
			_ped_blip_frame = host.vm.frame
		elif kind == "blip_remove" and _ped_blips.has(int(data.get("handle", 0))):
			_ped_blips.erase(int(data.get("handle", 0)))
		elif kind == "blip_add" and data.has("entity") and host.entity_kind(int(data.entity)) == "vehicle":
			_vehicle_blip = int(data.entity)
			_vehicle_blip_frame = host.vm.frame
		elif kind == "blip_add" and data.has("entity") and host.entity_kind(int(data.entity)) == "object" and data.has("pos") \
				and str(data.get("script", "")).to_lower() == "jewelry_setup1":
			# round 27: an object's blip (jewelry_setup1's roof vent) is followed as a point at the object
			_coord_blip = Vector3(float(data.pos[0]), float(data.pos[1]), float(data.pos[2]))
			_coord_blip_frame = host.vm.frame
			_coord_blips[int(data.handle)] = _coord_blip
			_script_blips[int(data.handle)] = [str(data.get("script", "")).to_lower(), _coord_blip, host.vm.frame]
		elif kind == "blip_add" and str(data.get("call", "")) == "ADD_BLIP_FOR_COORD" and data.has("pos"):
			_coord_blip = Vector3(float(data.pos[0]), float(data.pos[1]), float(data.pos[2]))
			_coord_blip_frame = host.vm.frame
			_coord_blips[int(data.handle)] = _coord_blip
			_script_blips[int(data.handle)] = [str(data.get("script", "")).to_lower(), _coord_blip, host.vm.frame]
		elif kind == "blip_set" and str(data.get("call", "")) == "SET_BLIP_COORDS" and _coord_blips.has(int(data.get("handle", 0))):
			# round 28: a blip a trigger moves along (jewelry_prep2a's BZ gas truck on its waypoint route)
			var bh2 := int(data.get("handle", 0))
			var a2: Array = data.get("args", [])
			if a2.size() >= 3:
				var np := Vector3(float(a2[0]), float(a2[1]), float(a2[2]))
				_coord_blips[bh2] = np
				if _script_blips.has(bh2):
					_script_blips[bh2][1] = np
				_moving_blips[bh2] = [np, host.vm.frame]
		elif kind == "blip_remove":
			_moving_blips.erase(int(data.get("handle", 0)))
			_coord_blips.erase(int(data.get("handle", 0)))
			_script_blips.erase(int(data.get("handle", 0)))
		elif kind == "text" and (str(data.get("kind", "")) == "help" or str(data.get("type", "")) == "help"):   # (round 28: the help calls carry type "help")
			_help_label = str(data.get("label", ""))
			_help_frame = host.vm.frame)
	if _arg("blips", "") != "":  # every blip made (where the flow puts its mission triggers)
		host.ui_called.connect(func(kind: String, data: Dictionary) -> void:
			if kind == "blip_add" or (kind == "blip_set" and str(data.get("call")) == "SET_BLIP_SPRITE"):
				out.store_line("f %d %s %s" % [host.vm.frame, kind, str(data).left(200)]))
	host.ui_called.connect(func(kind: String, data: Dictionary) -> void:
		if kind == "text" and str(data.get("label", "")).left(3) in ["ARM", "PRO", "AR1", "AR2", "AR3", "CMN", "FAM", "FM1", "FA1", "CHO", "FRA", "FC", "FKN", "CMO", "SHO", "MOD", "VEM", "TOW", "TON", "AM_", "FM2", "FC_", "LES", "DRF", "SHR", "JH1", "JHS", "JSH", "JH_", "JHP", "JP1", "JP2", "GOT", "ENT", "BB_", "T1M", "TRV", "TR1", "CH1", "CHN", "CHI", "MET", "TR2", "T2_", "RON", "NRV", "SJC"]:
			_seen_text[str(data.get("label"))] = host.vm.frame
			if str(data.get("label")) != _last_text:
				_last_text = str(data.get("label"))
				out.store_line("f %d text %s %s %s" % [host.vm.frame, data.get("kind"), _last_text, _txt(_last_text)]))
	# the run's verdict (RESULT line, exit code): a mission's fail texts while it runs (the "Mission Failed" screen's
	# PRO_FAIL, a fail reason such as franklin0's FC_FAIL2 "D got away.", METH_FAIL_7, TRV_FAIL13)
	host.ui_called.connect(func(kind: String, data: Dictionary) -> void:
		if kind != "text":
			return
		var lb := str(data.get("label", ""))
		if lb == "" or not (lb.to_upper().contains("FAIL") or _txt(lb).to_lower().contains("mission failed")):
			return
		for c in CHAIN:
			if not _row(c[0]).is_empty() and not _fail_text.has(c[0]):
				_fail_text[c[0]] = "%s %s at frame %d" % [lb, _txt(lb), host.vm.frame])
	if not _save.is_empty():
		SaveGame.finish_load(host, _save)
		out.store_line("loaded save %s (%s)" % [_save.get("slot", "?"), str(_save.get("meta", {}))])
		out.store_line("loaded player weapons %s" % str(host.entity_state(host.player_handle()).get("weapons", {})))
	# --timer=MS: the game timer to start from (TEST ONLY: our saves do not keep GET_GAME_TIMER, and the saved queues
	# hold absolute times, e.g. comms_controller's next call: family1's autosave rings Lamar at 3,864,459 ms)
	if _arg("timer", "") != "":
		host.vm.time_ms = int(_arg("timer", "0"))
	# --assume-assets=1 (TEST ONLY): a requested model / clip dictionary we did not export reads as loaded (a gap)
	if _arg("assume-assets", "") != "":
		host.assume_assets = true
	host.boot()
	# --timetable-scene=N (TEST ONLY): player_controller_b's main (func 0x100) picks the scene (0x289) and asks
	# IS_PLAYER_SWITCH_IN_PROGRESS (0x50B) before it starts the switch with it (0x595 -> 0x9658), so the forced id goes
	# in there, the same frame, before the switch reads it
	if _arg("timetable-scene", "") != "":
		host.vm.register("IS_PLAYER_SWITCH_IN_PROGRESS", func(_v, _t, _a: Array) -> Variant:
			_force_timetable_scene(host.vm.frame)
			return 1 if not host.player_switch.is_empty() else 0)
	# --held-pins=1 (round 17, TEST ONLY): bind natives_pins.HELD by hash too (empty since missions round 19: the offset pin it
	# held is an alias now)
	if _arg("held-pins", "") != "" and host.vm.has_method("register_alias"):
		var held: Dictionary = preload("res://scripts/script_vm/natives/natives_pins.gd").HELD
		for k in held:
			host.vm.register_alias(k, held[k])
	# --flat-ground=1 (round 17, TEST ONLY): headless there is no collision world, so GET_GROUND_Z_FOR_3D_COORD finds no
	# ground and leaves its out unwritten; franklin0's "let D out" spot test (0x671) then never passes. The ground answers
	# flat at the asked height instead (the device's collision answers the real ground)
	if _arg("flat-ground", "") != "":
		host.vm.register("GET_GROUND_Z_FOR_3D_COORD", func(v, t, a: Array) -> Variant:
			var z = host.ground_z(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])))
			v.store_ptr(t, a[3], v.f32(float(z) if z != null else v.as_float(a[2])))
			return 1)
	# round 31 (TEST ONLY): headless there is no world interior index, so GET_INTERIOR_FROM_ENTITY answers a stand-in
	# interior everywhere a script interior is not near (ScriptHost.interior_at). chinese2's stage 7 fails FRMSOON
	# (0x19119: goal 40, the player in an interior, as the house goes up) with the player out on the trail's end. While
	# chinese2 runs its stage 7 on, the answer is the device's: the streamed and story-pack interiors' rooms' extent
	# (ScriptHost._interior_entry's test on InteriorIndexScan.entry_candidates); every other mission keeps the headless rule
	host.vm.register("GET_INTERIOR_FROM_ENTITY", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null:
			return 0
		var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
		var at := Vector3(g[0], g[1], g[2])
		if _stage("chinese2", 2528) < 7:
			return host.interior_at(at)
		var gp := Vector3(at.x, at.z, -at.y)
		for e in preload("res://scripts/script_vm/interior_index.gd").entry_candidates([], gp, host):
			var c: Array = e.get("centre", [0, 0, 0])
			if gp.distance_to(Vector3(c[0], c[1], c[2])) < float(e.get("radius", 60.0)) - 25.0:
				return host.interior_handle(String(e.get("name", "")).to_lower(), at)
		return 0)
	# --view=near (round 27, TEST ONLY): headless there is no camera, so no entity is ever on screen without a script
	# cam; a player looks round for what the mission names (jewelry_setup1 stage 5: the roof's vents, 0x78ECE, both in
	# view before the next one is blipped). Off a script cam, an entity within 35 m of the player reads on screen
	if _arg("view", "") == "near":
		host.vm.register("IS_ENTITY_ON_SCREEN", func(v, _t, a: Array) -> Variant:
			var h: int = v.as_int(a[0])
			if host.script_cams_rendering:
				return 1 if host.on_screen(h) else 0
			var n: Node3D = host.entity(h)
			if n == null:
				return 0
			return 1 if NativesWorld.gpos(n).distance_to(NativesWorld.gpos(host.player)) < 35.0 else 0)
	# round 28 (TEST ONLY, read only): The Jewel Store Job's case locates seen: jewelry_heist's IS_ENTITY_AT_COORD on the
	# player with the cases' 0.75 m box (0x997AB: the smash clip's start point), for the stage 7 driver below
	# (the same test as natives_world's, which the native VM does not hand back)
	host.vm.register("IS_ENTITY_AT_COORD", func(v, t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null:
			return 0
		if v.as_int(a[0]) == host.player_handle() and absf(v.as_float(a[4]) - 0.75) < 0.001 and absf(v.as_float(a[5]) - 0.75) < 0.001 \
				and t != null and String(v.thread_name(t) if t is int else t.name).to_lower() == "jewelry_heist":
			_jh_case_at = Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))
			_jh_case_frame = host.vm.frame
		var p := NativesWorld.gpos(n)
		if host.is_ped(v.as_int(a[0])):
			p.y += NativesWorld.PED_ROOT_HEIGHT
		var g := NativesWorld.to_gta(p)
		return 1 if absf(g[0] - v.as_float(a[1])) <= v.as_float(a[4]) and absf(g[1] - v.as_float(a[2])) <= v.as_float(a[5]) \
			and absf(g[2] - v.as_float(a[3])) <= v.as_float(a[6]) else 0)
	# --watch-globals=from-to[,...] (round 15, TEST ONLY): every script write that changes a global in [from, to) is
	# logged with its script, pc and call stack (YscVmNative.set_global_watch)
	if _arg("watch-globals", "") != "" and host.native_vm and _arg("watch-from", "") == "":
		var ranges := PackedInt64Array()
		for r in _arg("watch-globals", "").split(","):
			ranges.append(int(r.get_slice("-", 0)))
			ranges.append(int(r.get_slice("-", 1)) if r.contains("-") else int(r) + 1)
		host.vm.set_global_watch(ranges)
	if _live:
		_play.call_deferred(plan, frames)
	else:
		_play(plan, frames)

## --live=1 (shot reactions for missions 12-24, TEST ONLY; --plan=chain): the plan runs in the engine's main loop, one
## host frame a process frame (run with --fixed-fps 30), the script peds in the tree and built, so what physics does to
## them is in the run. Without it the whole plan runs before the first frame and no ped is ever in the tree. Vehicles stay
## logical as they are then (there is no world to stand on); a ped whose body reacts gets a floor of its own at its feet.
## --live-from=<mission>:<stage>: as without it up to that stage, live from there on (armenian2 loses Lamar on the way to
## the lockups when all of it is live, with or without bodies: "Lamar was abandoned").
var _live := false
var _live_from := ""

## From here on in the main loop: what the scripts made so far goes into the tree.
func _go_live(f: int) -> void:
	_live = true
	_live_from = ""
	for i in 3:
		await process_frame
	host.set_process(false)   # (a node's _process is switched on as it enters the tree: _step runs the host)
	load("res://scripts/script_vm/script_shot.gd").set("any_floor", true)
	var n := 0
	for h in host.entity_handles():
		var e: Node3D = host.entity(h)
		if e != null and h != host.player_handle() and e.get_parent() == null:
			get_root().add_child(e)
			n += 1
	out.store_line("f %d live from here: %d entities into the tree" % [f, n])

class LiveHost extends ScriptHost:
	func create_vehicle(model_hash: int, at: Vector3, heading: float) -> int:
		var nm: String = _vehicle_models.get(model_hash & 0xFFFFFFFF, "")
		if not (_asked_before(model_hash) if nm != "" else model_loaded(model_hash)):
			return 0
		var n := Node3D.new()
		n.name = "ScriptVehicle_%08X" % (model_hash & 0xFFFFFFFF)
		n.position = at
		n.rotation.y = deg_to_rad(heading)
		if is_inside_tree():
			get_parent().add_child(n)
		return register_entity(n, "vehicle", model_hash)

var _slabs := {}          ## ped handle -> its floor
var _bodies := {}         ## ped handle -> [frame, dead then]
var _bodies_most := 0
var _dead_seen := {}      ## ped handle -> why its death has no body ("": it has one)
var _was := {}            ## ped handle -> script_shot.gd's refusal while it lived (a lethal round's, the frame before)

var _bodies_n := 0
var _bodies_clip := 0

## (a body that is no StaticBody3D: PedGround passes through it, so nobody else is stood on it)
func _slab() -> RigidBody3D:
	var b := RigidBody3D.new()
	b.freeze = true
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(8.0, 0.5, 8.0)
	cs.shape = box
	b.add_child(cs)
	get_root().add_child(b)
	return b

func _live_tick(f: int) -> void:
	var n := 0
	var rules: GDScript = load("res://scripts/script_vm/script_shot.gd")
	for h in host.active_handles():
		var st: Dictionary = host._state.get(h, {})
		if host.is_ped(h) and h != host.player_handle() and host.entity(h) != null and not _dead_seen.has(h):
			if not host.combat.is_dead(h):
				_was[h] = rules.call("refusal", host, h, st, true)
			else:
				_dead_seen[h] = "" if st.has("body") else str(_was.get(h, "never seen alive")) + "; by %s" % str(st.get("death", {}))
				out.store_line("f %d death of %d (%s): %s" % [f, h, host.model_name(host.entity_model(h)), "a body" if st.has("body") else "the clip: " + str(_dead_seen[h])])
		if not st.has("body"):
			# (who fights stands on a floor of its own before the shot: whether it dies by the clip asks for open ground)
			if st.has("combat") and int(st.get("vehicle", 0)) == 0 and host.entity(h) is ScriptPed and not host.combat.is_dead(h) and not _bodies.has(h):
				if not _slabs.has(h):
					_slabs[h] = _slab()
				(_slabs[h] as Node3D).global_position = NativesWorld.gpos(host.entity(h)) - Vector3(0.0, 0.25, 0.0)
			elif _slabs.has(h) and not _bodies.has(h):
				(_slabs[h] as Node).queue_free()
				_slabs.erase(h)
			if _slabs.has(h) and _bodies.has(h):
				var done: Array = _bodies[h]
				out.store_line("f %d body of %d (%s) let go after %d frames, dead %s, at %s" % [f, h, host.model_name(host.entity_model(h)), f - int(done[0]), host.combat.is_dead(h), str(_gta_of(h))])
				(_slabs[h] as Node).queue_free()
				_slabs.erase(h)
				_bodies.erase(h)
			continue
		n += 1
		if not _bodies.has(h) and host.entity(h) != null:
			if not _slabs.has(h):
				_slabs[h] = _slab()
				(_slabs[h] as Node3D).global_position = NativesWorld.gpos(host.entity(h)) - Vector3(0.0, 0.25, 0.0)
			_bodies[h] = [f, host.combat.is_dead(h)]
			var clip: bool = host.entity(h).has_node("ShotBody/DeathDriver")
			_bodies_n += 1
			_bodies_clip += 1 if clip else 0
			out.store_line("f %d body of %d (%s) reacts, dead %s, %s, at %s" % [f, h, host.model_name(host.entity_model(h)), host.combat.is_dead(h),
				"by the clip" if clip else "by its bodies", str(_gta_of(h))])
	for h in _slabs.keys():
		if not host._state.has(h):
			out.store_line("f %d body of %d: the ped is deleted" % [f, h])
			(_slabs[h] as Node).queue_free()
			_slabs.erase(h)
	_bodies_most = maxi(_bodies_most, n)

func _play(plan: String, frames: int) -> void:
	if _live:
		await _go_live(0)
	match plan:
		"prologue1":
			_plan_prologue1(frames)
		"armenian1":
			_plan_armenian1(frames)
		"chain":
			await _plan_chain(frames)
		_:
			_plan_armenian2(frames)
	# --save-at-end=<slot> (round 28, TEST ONLY): a manual save of the state the run ends in (the phone's quick save a
	# player can make in free roam; jewelry_setup1's pass is followed by no autosave)
	if _arg("save-at-end", "") != "":
		var se: Error = SaveGame.save(host, _arg("save-at-end", ""), "manual")
		out.store_line("save-at-end %s: %s" % [_arg("save-at-end", ""), error_string(se)])
	if _live:
		out.store_line("bodies: %d reactions (%d by the dying clip), at most %d at once, kills %d, deaths seen %d of them bodies %d" % [_bodies_n, _bodies_clip, _bodies_most,
			host.combat.stats.kills, _dead_seen.size(), _dead_seen.values().count("")])
	_timetable_summary()
	out.store_line("player stats %s" % str(host.player_stats()))
	out.store_line("player weapons %s" % str(host.entity_state(host.player_handle()).get("weapons", {})))
	# --assets-out=<path> (round 23): the run's own asset list (parallel chain runs all wrote story_assets_chain.json)
	_write_assets(_arg("assets-out", "res://build/story_assets_%s.json" % plan))
	for e in host.scene_log:
		out.store_line("scene f %d id %d %s %s/%s origin %s rot %s attached %s" % e)
	out.store_line("gaps: %s" % str(host.gaps))
	var unb: Dictionary = host.unbound_natives()
	var names := unb.keys()
	names.sort_custom(func(a, b): return int(unb[a]) > int(unb[b]))
	out.store_line("unbound natives (%d): %s" % [names.size(), ", ".join(names.map(func(n): return "%s %d" % [n, unb[n]]))])
	# the planned mission's own unbound natives (names or hashes in its native table)
	for mission in (CHAIN.map(func(m): return m[0]) if plan == "chain" else [plan]):
		var prog := YscProgram.load_file("%s/%s.qsc" % [host.script_dir, mission])
		if prog == null:
			continue
		var mine := {}
		for i in prog.native_names.size():
			var nm: String = prog.native_names[i]
			mine[nm if nm != "" else YscVm.hex64(prog.native_hashes[i])] = true
		var own := names.filter(func(n): return mine.has(n))
		out.store_line("unbound in %s (%d): %s" % [mission, own.size(), ", ".join(own.map(func(n): return "%s %d" % [n, unb[n]]))])
	_mark_test_cash_saves()
	for n in sp.notes:
		out.store_line("note " + n)
	var verdict := _verdict(plan)
	if verdict != "":
		out.store_line(verdict)
		print(verdict)
	out.flush()
	FrameProbe.stop_pipe_sampler()   # (12-25: the game's own closing does; a thread left behind crashed right after the verdict)
	quit(1 if verdict.begins_with("RESULT FAIL") else 0)

## The run's verdict on its target mission (--upto for the chain, else the plan's own mission): "RESULT PASS <mission>"
## when its thread ended and flow_controller booked the pass and no fail text was shown while it ran, else
## "RESULT FAIL <mission> <reason>" (the run exits 1). "" for plans without a tracked mission (armenian2's old plan).
func _verdict(plan: String) -> String:
	var target := plan
	if plan == "chain":
		target = _arg("upto", CHAIN[CHAIN.size() - 1][0])
	if not _trk.has(target):
		return "" if plan not in ["chain", "prologue1", "armenian1"] else "RESULT FAIL %s it never ran" % target
	var why := PackedStringArray()
	if _fail_text.has(target):
		why.push_back("fail text " + str(_fail_text[target]))
	if not _ended.has(target):
		why.push_back("did not end in %s frames (stage %d)" % [_arg("frames", "20000"), int(_trk[target].get("last", -2))])
	elif not bool(_booked.get(target, false)):
		why.push_back("ended at frame %d but the flow did not book a pass" % int(_ended[target]))
	return "RESULT PASS %s" % target if why.is_empty() else "RESULT FAIL %s %s" % [target, "; ".join(why)]

## --draw-log=1 (shops round 10-27): the scripts' immediate-mode frames (ScriptDraw: DRAW_RECT / DRAW_SPRITE / the
## display-text command) logged whenever their command count changes, each command once per new layout
var _draw_n := -1
var _draw_max := 0
func _draw_log(f: int) -> void:
	var sd := ScriptDraw.of(host)
	if sd == null:
		return
	var cur: Array = sd.current(int(host.vm.frame))
	if cur.size() == _draw_n:
		return
	_draw_n = cur.size()
	out.store_line("f %d draw %d commands" % [f, cur.size()])
	# the busiest frame so far kept for scripts/shops/tests/render_draw_frame.gd (build/draw_frame.txt, var_to_str)
	if cur.size() > _draw_max:
		_draw_max = cur.size()
		var df := FileAccess.open("res://build/draw_frame.txt", FileAccess.WRITE)
		if df:
			df.store_string(var_to_str({"frame": f, "cmds": cur, "blocks": host.conversation.text_blocks.duplicate()}))
	var stage := ScriptDrawStage.new()
	stage.host = host
	for c in cur.slice(0, 60):
		var d: Dictionary = c
		var extra := ""
		if d["k"] == "text":
			extra = "'%s' scale %.2f font %d just %d" % [stage.text_of(d), float(d.get("scale", 0)), int(d.get("font", 0)), int(d.get("just", 1))]
		elif d["k"] == "sprite":
			extra = "%s/%s %.3fx%.3f" % [d["dict"], d["tex"], float(d["w"]), float(d["h"])]
		else:
			extra = "%.3fx%.3f" % [float(d["w"]), float(d["h"])]
		out.store_line("f %d   %s (%.3f, %.3f) %s %s" % [f, d["k"], float(d["x"]), float(d["y"]), extra, str(d.get("c", ""))])
	stage.free()
	out.flush()

func _row(name: String) -> Array:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == name:
			return r
	return []

## --movies=1: the bridge answers only the Scaleform movie queries (TEST ONLY wrapper; see _init).
class MovieOnlyResponder:
	var br
	var phone   ## the phone stand-in (--ui=phone): it answers the phone movie's return values and any the bridge did not give
	var cell_rets := {}   ## return ids asked of a cellphone movie
	func _init(b, p = null) -> void:
		br = b
		phone = p
	func ui_query(name: String, args: Array) -> Variant:
		if not name.contains("SCALEFORM"):
			return null
		if phone != null and name.contains("RETURN_VALUE") and not args.is_empty() \
				and (cell_rets.has(int(args[0])) or not br.returns.has(int(args[0]))):
			return phone.ui_query(name, args)
		return br.ui_query(name, args)

var _phone_slots := {}  ## "view|slot" -> the slot's arguments as text (labels resolved)
var _trace_while_n := 0  ## frames traced by --trace-while (round 25)
var _press_trace_until := -1  ## --trace-on-press: the last frame traced

var _bridge: GfxScriptBridge = null

## The headless movies advance a frame (their onEnterFrame, timers and tweens) with the game.
func _tick_movies() -> void:
	if _bridge == null:
		return
	for m in _bridge.movies.values():
		var p = m.get("player")
		if p is GfxPlayer and is_instance_valid(p):
			(p as GfxPlayer).tick(1.0 / 30.0)

func _step(f: int, watch: String) -> void:
	_tick_movies()
	for c in _held:  # controls held by _hold() (pressed, not "just" pressed after the first frame; released: one frame)
		if _held[c] and host.controls.get(c, [false])[0]:
			host.controls[c] = [true, false, false]
		elif not _held[c] and host.controls.get(c, [false, false, false])[2]:
			host.controls[c] = [false, false, false]
	sp.tick(1.0 / 30.0)
	var lf := int(_arg("log-from", "0"))
	if lf > 0 and _arg("log", "") != "":
		host.vm.log_natives = f >= lf and f < lf + int(_arg("log-frames", "600"))
	# --trace-at=F[,F...]: the traced script's pcs in each of those frames ("trace F" heads each frame's list)
	var traced: bool = Array(_arg("trace-at", "").split(",", false)).has(str(f))
	# --trace-while=<script>[:N] (round 25): that script traced every frame it runs, for its first N frames (default 60):
	# a short-lived thread whose start frame varies run to run (streaming is real time) is caught whole
	var tw := _arg("trace-while", "")
	var tw_max: int = int(tw.get_slice(":", 1)) if tw.contains(":") else 60
	if not traced and tw != "" and _trace_while_n < tw_max and f >= int(_arg("trace-after", "0")) and not _row(tw.get_slice(":", 0).to_lower()).is_empty():
		traced = true
		_trace_while_n += 1
	# --trace-on-press=<script>:N (round 25): that script traced for N frames from the frame the lester1 phone driver
	# presses INPUT_PHONE (the frame varies run to run)
	if not traced and _press_trace_until >= f:
		traced = true
		tw = _arg("trace-on-press", "").get_slice(":", 0)
	if traced:
		out.store_line("trace %d" % f)
		var r0 := _row(_arg("trace-script", watch).to_lower() if tw == "" else tw.get_slice(":", 0).to_lower())
		host.vm.trace_name = String(r0[1]) if not r0.is_empty() else watch
		host.vm.clear_trace()
	# the game's loader tick (LoaderWatch.tick, once a frame): the streamed anim dicts and ped models of the memory
	# round arrive through ClipFeed; without it no HAS_ANIM_DICT_LOADED / HAS_MODEL_LOADED ever turned TRUE headless
	# (round 24: lester1's knock lead-in waited on misslester1aleadinout and ig_lestercrest forever)
	ClipFeed.pump()
	host._process(1.0 / 30.0)
	if _arg("draw-log", "") != "":
		_draw_log(f)
	# --dump-at=F[,F...] --dump-globals=A-B[,C-D]: those globals' values at those frames (one line each range)
	if Array(_arg("dump-at", "").split(",", false)).has(str(f)):
		for r in _arg("dump-globals", "").split(",", false):
			var a0 := int(r.get_slice("-", 0))
			var a1 := int(r.get_slice("-", 1)) if r.contains("-") else a0 + 1
			var vals := PackedStringArray()
			for g in range(a0, a1):
				vals.append(str(gv.call(g)))
			out.store_line("f %d globals %d-%d: %s" % [f, a0, a1, " ".join(vals)])
		out.flush()
	if traced:
		for pc in host.vm.get_trace():
			out.store_line("pc %X" % pc)
		host.vm.trace_name = ""
	# --track=<handle>: a ped's jumps (over 1 m in a frame), with the natives of that frame naming it
	var tr := int(_arg("track", "0"))
	if tr != 0 and host.entity(tr) != null:
		var tp: Vector3 = NativesWorld.gpos(host.entity(tr))
		if _track_last != Vector3.INF and tp.distance_to(_track_last) > 1.0:
			out.store_line("f %d track %d jumped %s -> %s (wp %s anim %s)" % [f, tr, _track_last, tp, str(host.entity_state(tr).get("waypoint", {}).get("dist", -1)), str(host.entity_state(tr).get("anim", []))])
		_track_last = tp
	var lgrep := _arg("grep", "")
	var lscripts := _arg("log-scripts", "").to_lower()   # round 25: only these threads' natives (a|b|c)
	for e in host.vm.get_native_log():
		if lgrep != "" and not Array(lgrep.split("|")).any(func(g): return String(e[2]).contains(g)):
			continue
		if lscripts != "" and not Array(lscripts.split("|")).has(String(e[1]).to_lower()):
			continue
		out.store_line("f %d %s %s %s -> %s" % [f, e[1], e[2], str(e[3]), str(e[4])])
	host.vm.clear_native_log()
	# --setg-at=F --setg=g:value,...: globals set at a frame (diagnostics: which state a script waits on)
	if f == int(_arg("setg-at", "-1")):
		for spec in _arg("setg", "").split(",", false):
			_set_global(int(spec.get_slice(":", 0)), int(spec.get_slice(":", 1)))
			out.store_line("f %d set g%s" % [f, spec])
	if Array(_arg("dump-at", "").split(",", false)).has(str(f)):  # --dump-at=F[,F...]
		out.store_line("f %d threads %s" % [f, str(host.thread_rows().map(func(x): return "%s:%d@%X" % [x[1], x[2], host.vm.thread_pc(x[0])]))])
		# --garr=base:count:stride: a global array's first fields (e.g. the mission stats 77159:16:9)
		for spec in _arg("garr", "").split(",", false):
			var pz := spec.split(":")
			var vals := []
			for i in int(pz[1]):
				vals.push_back(gv.call(int(pz[0]) + 1 + i * int(pz[2])))
			out.store_line("f %d g%s[%s] = %s (len %d)" % [f, pz[0], pz[1], str(vals), gv.call(int(pz[0]))])
		for g in _arg("globals", "").split(",", false):
			out.store_line("f %d g%s = %d" % [f, g, gv.call(int(g))])
		# --gdump=start:count,...: every global of a range, one per line (diff two runs)
		for spec in _arg("gdump", "").split(",", false):
			var gz := spec.split(":")
			for gi in range(int(gz[0]), int(gz[0]) + int(gz[1])):
				out.store_line("gdump g%d = %d" % [gi, gv.call(gi)])
	if f % 150 == 0 and _arg("veh", "") != "":
		var pv: int = host.ped_vehicle(host.player_handle())
		out.store_line("f %d clock %.0f min; player vehicle %d at %s playback %s wanted %d" % [f, host.clock_minutes(), pv, str(NativesWorld.to_gta(NativesWorld.gpos(host.entity(pv))) if pv != 0 else []),
			str(host.playback_going_on(pv)) if pv != 0 else "-", host.wanted_level()])
		var keep_d := _f0_d  # (logging only: the chase picks D itself; picked here, an early blipped vehicle's rider was D)
		var qv := _f0_quarry() if not _row("franklin0").is_empty() else 0
		_f0_d = keep_d
		if qv != 0:  # franklin0's chase: the quarry (round 17)
			out.store_line("f %d quarry %d at %s playback %s" % [f, qv, str(NativesWorld.to_gta(NativesWorld.gpos(host.entity(qv)))), str(host.playback_going_on(qv))])
	if f % 150 == 0 and _arg("scenes", "") != "":
		for id in host.scenes:
			var sc: Dictionary = host.scenes[id]
			out.store_line("f %d scene %d phase %.3f dur %.2f rate %.2f looped %s hold %s peds %s clips %s" % [f, id, float(sc.phase),
				float(sc.duration), float(sc.rate), str(sc.looped), str(sc.hold), str(sc.peds), str(sc.clips.values()).left(160)])
	if f % 150 == 0:
		out.flush()  # a run that dies mid-way keeps its log up to here
		var r := _row(_arg("statics-script", watch))  # --statics-script=<script>: --statics / --range of another script
		var sts := []
		for x in _arg("statics", "").split(",", false):
			var all_st: Array = host.vm.thread_statics(r[0]) if not r.is_empty() else []
			sts.push_back(int(all_st[int(x)]) if int(x) < all_st.size() else 0)
		for ph in _arg("peds", "").split(",", false):
			var pn: Node3D = host.entity(int(ph))
			var es: Dictionary = host.entity_state(int(ph))
			var gp: Array = NativesWorld.to_gta(NativesWorld.gpos(pn) + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0)) if pn != null else [0, 0, 0]
			out.store_line("f %d ped %s at (%.1f, %.1f, %.1f) veh %d move %s anim %s group %s" % [f, ph, gp[0], gp[1], gp[2], host.ped_vehicle(int(ph)), str(es.get("move", {})), str(es.get("anim", [])), str(es.get("group", "-"))] + " wp " + str(es.get("waypoint", {}).get("dist", -1.0)) + "/" + str(es.get("waypoint", {}).get("end", -1.0)) + " react " + str(es.get("reaction", {})))
			out.store_line("f %d ped %s flags block=%s cool=%s react=%s" % [f, ph, str(es.get("SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "-")), str(es.get("event_cool", {})), str(es.get("reaction", {}))])
			if es.has("tasks"):
				out.store_line("f %d ped %s tasks %s seq %s step %s" % [f, ph, str(es.tasks).left(300), str(es.get("seq_id", 0)), str(es.get("sequence_step", -1))])
		var rg := _arg("range", "").split(":", false)
		if rg.size() == 2 and not r.is_empty() and f % 1500 == 0:
			var all: Array = host.vm.thread_statics(r[0])
			var nz := []
			for i in range(int(rg[0]), int(rg[1])):
				if int(all[i]) != 0:
					nz.push_back("%d=%d" % [i, int(all[i])])
			out.store_line("f %d %s range %s: %s" % [f, watch, _arg("range", ""), " ".join(nz)])
		if not sts.is_empty():
			out.store_line("f %d %s statics %s = %s" % [f, watch, _arg("statics", ""), str(sts)])
		if _arg("conds", "") != "" and not r.is_empty():
			# armenian2's condition table (static 705: count, then 7 fields: id, active, set, ...) and action
			# table (static 342: count, then 10 fields: id, active, ?, done, ...)
			var all2: Array = host.vm.thread_statics(r[0])
			var cs := []
			for i in int(all2[705]):
				var b := 706 + 7 * i
				cs.push_back("%d%s" % [int(all2[b]), "+" if int(all2[b + 2]) != 0 else ""])
			var acts := []
			for i in int(all2[342]):
				var b2 := 343 + 10 * i
				acts.push_back("%d:%d%s" % [i, int(all2[b2]), "+" if int(all2[b2 + 3]) != 0 else ((".%d" % int(all2[b2 + 6])) if int(all2[b2 + 1]) != 0 else "")])
			out.store_line("f %d conds %s" % [f, " ".join(cs)])
			out.store_line("f %d acts %s" % [f, " ".join(acts)])
		if not r.is_empty() and int(r[2]) == 3:
			out.store_line("f %d %s VM ERROR %s callstack %s" % [f, watch, str(r[3]), str(host.vm.thread_callstack(r[0]) if host.native_vm else [])])
		out.store_line("f %d %s %s pc %s player %s" % [f, watch, "state %d" % r[2] if not r.is_empty() else "not running",
			("%X" % host.vm.thread_pc(r[0])) if not r.is_empty() else "-", str(sp.player_pos().snapped(Vector3.ONE * 0.1))])

## A mission passes as its own pass routine ends it (StoryStart.pass_mission, also the player's --story-start).
func _pass(target: String) -> void:
	if not _row(target).is_empty():
		StoryStart.pass_mission(host, target)
		out.store_line("f %d %s passed" % [host.vm.frame, target])

## The scripted player's shot at a ped (as fight() shoots: ScriptCombat.damage with the pistol's data, here the
## carbine Trevor holds, at the head); true once the ped is dead.
func _shoot(h: int, weapon := "WEAPON_CARBINERIFLE") -> bool:
	if host.entity(h) == null:
		return false
	var info := WeaponData.get_info(weapon)
	host.combat.damage(h, 1000.0 if info.is_empty() else ScriptCombat.damage_at(info, 5.0) * 4.0, host.player_handle(), YscVm.joaat(weapon))
	return host.combat.is_dead(h)

## Holds (or lets go of) a control until changed (a plan step; true).
func _hold(c: int, on: bool) -> bool:
	host.controls[c] = [on, on, not on]
	_held[c] = on
	return true

var _held := {}
var _seen_text := {}  ## label -> the last frame the scripts showed it (round 17)
var _call_done := false
var _phone_from := -1

## Simeon's call (after armenian1): CELLPHONE_SELECT once the phone has been up 40 frames; _call_done once it is over.
func _answer_call(f: int) -> void:
	if _phone_from < 0 and not _row("cellphone_flashhand").is_empty():
		_phone_from = f
	var answering: bool = _phone_from >= 0 and f > _phone_from + 40 and f % 45 == 0 and gv.call(114963 + 7697 + 911) != 1611093726
	host.controls[SELECT] = [answering, answering, false]
	if _phone_from >= 0 and not _call_done and _row("cellphone_flashhand").is_empty() and f > _phone_from + 90:
		_call_done = true
		out.store_line("f %d Simeon's call over (phone up at f %d)" % [f, _phone_from])
var _drive_set := false

## Sets a control axis (the character wheel's stick) and returns true (a plan step).
func _axis(a: int, v: float) -> bool:
	host.control_axes[a] = v
	return true

func _set_global(i: int, value: int) -> void:
	for row in host.thread_rows():  # any live thread's pointer space reaches the globals
		host.vm.store_ptr(row[0], (YscVm.GLOBALS << YscVm.SHIFT) | (i * 8), value)
		return

func _prologue1_queue() -> void:
	# the scripted player switches characters with the keyboard keys (INPUT_SELECT_CHARACTER_TREVOR 168, released): the
	# selector reads them only when 0xAE231F549813BBDF(2) says keyboard and mouse (likely IS_USING_KEYBOARD_AND_MOUSE;
	# unbound it answers 0, the pad / VR wheel path). Test only.
	host.vm.register("0xAE231F549813BBDF", func(_v, _t, _a: Array) -> Variant: return 1)
	var st := _p1
	sp.wait_until(func(): return st.call(1270) >= 2) \
		.walk_to(Vector3(5309.5, -5207.7, 83.5)) \
		.wait_until(func(): return st.call(1270) >= 4) \
		.aim_at_by(func(): return _nth_ped("a_m_m_prolhost_01", 0), 8.0).wait_frames(240) \
		.aim_at_by(func(): return _nth_ped("a_m_m_prolhost_01", 1), 8.0).wait_frames(240) \
		.aim_at_by(func(): return _nth_ped("ig_prolsec_02", 0), 8.0).wait_frames(240) \
		.walk_to(Vector3(5311.4, -5212.5, 83.5)) \
		.wait_until(func(): return st.call(1270) >= 5) \
		.wait_frames(150).press(27, 3).wait_frames(90) \
		.wait_until(func(): return _phone_select(4)).press(176, 3).wait_frames(90) \
		.wait_until(func(): return _phone_select(int(_arg("contact", "0")))).press(176, 3).wait_frames(240) \
		.wait_until(func(): return st.call(1270) >= 6) \
		.walk_to(Vector3(5307.0, -5190.0, 83.5), 4.0) \
		.walk_to(Vector3(5304.0, -5188.0, 83.5), 4.0) \
		.wait_frames(90) \
		.walk_to(Vector3(5307.5, -5188.0, 83.5)) \
		.wait_until(func(): return st.call(1270) >= 7) \
		.walk_to(Vector3(5300.5, -5189.1, 83.5), 4.0) \
		.wait_until(func(): return st.call(1270) >= 8) \
		.wait_frames(30).wait_until(func(): return host.cutscene_runtime == null or not host.cutscene_runtime.playing()) \
		.wait_until(func(): return _seen_text.has("PROHLP_SWITCH2") and (host.cutscene_runtime == null or not host.cutscene_runtime.playing())) \
		.wait_frames(150).wait_until(func(): return _axis(int(_arg("wheel-axis", "12")), float(_arg("wheel-dir", "1.0")))) \
		.press(19, 150).wait_until(func(): return _axis(int(_arg("wheel-axis", "12")), 0.0)) \
		.wait_until(func(): return host.model_name(host.entity_model(host.player_handle())) == "player_two").wait_frames(60) \
		.wait_until(func(): _guard = _p1_guard(); return _guard != 0) \
		.aim_at_by(func(): return _guard, 1.5).wait_until(func(): return _shoot(_guard)) \
		.fight(func(): return st.call(1270) >= 9, 30.0) \
		.wait_until(func(): return st.call(1270) >= 9) \
		.walk_to(Vector3(5313.0, -5178.0, 83.5), 4.0) \
		.walk_to(Vector3(5306.9, -5176.0, 83.5), 4.0).wait_until(func(): return _hold(44, true)).wait_frames(120) \
		.walk_to(Vector3(5313.55, -5177.2, 83.5), 2.0).wait_frames(60).walk_to(Vector3(5314.7, -5175.75, 83.5), 2.0).wait_frames(60) \
		.walk_to(Vector3(5317.7, -5176.0, 83.5), 2.0).wait_frames(120) \
		.walk_to(Vector3(5317.8, -5181.0, 83.5), 2.0).wait_frames(120) \
		.wait_until(func(): return st.call(1270) >= 10) \
		.wait_until(func(): return _hold(44, false)) \
		.walk_to(Vector3(5318.2, -5186.9, 83.5), 2.0) \
		.wait_until(func(): return st.call(1270) >= 11) \
		.walk_to(Vector3(5332.17, -5185.25, 83.8), 3.0).wait_until(func(): return _hold(44, true)) \
		.wait_until(func(): return st.call(46) >= 3).wait_frames(30).wait_until(func(): return _hold(44, false)) \
		.fight(func(): return st.call(1270) >= 12 or not _hostile_near(60.0), 60.0)
	# the shoot-out down the street to the getaway car (stage 11): east along the road, clearing the cops on the way
	_advance_fighting([Vector3(5360.0, -5178.0, 82.0), Vector3(5395.0, -5160.0, 81.0), Vector3(5430.0, -5145.0, 80.5),
		Vector3(5460.0, -5132.0, 80.0), Vector3(5473.0, -5128.8, 80.0)], 60.0, func(): return st.call(1270) >= 12)
	sp.fight(func(): return st.call(1270) >= 12, 60.0).wait_until(func(): return st.call(1270) >= 12) \
		.fight(func(): return not _hostile_near(150.0), 150.0).wait_frames(240) \
		.fight(func(): return not _hostile_near(150.0), 150.0) \
		.follow_static("prologue1", 1068, func(): return _near_static("prologue1", 1068, 4.0), 2.0) \
		.wait_frames(60).press(23, 3).wait_frames(60) \
		.wait_until(func(): return st.call(1270) >= 13)

## The live peds of a model, by handle (the order the mission made them in): the harness finds a mission's peds by
## model, as the handles depend on how many entities the world made before them (a map prop the export lacks is one
## handle fewer).
func _peds_of(model: String) -> Array:
	var out := []
	for h in host._models:
		if host.entity_kind(h) == "ped" and host.entity(h) != null and h != host.player_handle() \
				and host.model_name(host._models[h]) == model and not host.combat.is_dead(h):
			out.append(h)
	out.sort()
	return out

## The n-th live ped of a model (0 when there is none).
func _nth_ped(model: String, n: int) -> int:
	var hs := _peds_of(model)
	return int(hs[n]) if n < hs.size() else 0

var _guard := 0  ## prologue1 stage 8's guard, once found
## prologue1 stage 8: the guard holding Michael (csb_prolsec, the nearest live one to Michael) whom Trevor shoots.
func _p1_guard() -> int:
	var best := 0
	var bd := INF
	var michael := _nth_ped("player_zero", 0)
	var at: Vector3 = NativesWorld.gpos(host.entity(michael)) if michael != 0 else NativesWorld.gpos(host.entity(host.player_handle()))
	for h in _peds_of("csb_prolsec"):
		var d := at.distance_to(NativesWorld.gpos(host.entity(h)))
		if d < bd:
			bd = d
			best = h
	return best

## A prologue1 static (-1 while it is not running).
func _p1(i: int) -> int:
	var r := _row("prologue1")
	return int(host.vm.thread_statics(r[0])[i]) if not r.is_empty() else -1

## Per frame while prologue1 runs: the drive's route once stage 13 has filled it, and the plan's logging.
func _prologue1_tick(f: int) -> void:
	var st := _p1
	# stage 13 (the drive): along the route the mission keeps as angled areas (off it the mission fails), into
	# the end area (3629, -4750)-(3435, -4728)
	if not _drive_set and st.call(1270) == 13 and not sp.busy() and int(host.vm.thread_statics(_row("prologue1")[0])[452]) > 0:
		_drive_set = true
		var pts := _area_route("prologue1", 452, 495)
		pts.resize(pts.size() - 2)  # the last area runs back along the one before it (the end area lies north of both)
		var pv: int = host.ped_vehicle(host.player_handle())
		out.store_line("f %d player vehicle %d at %s" % [f, pv, str(NativesWorld.to_gta(NativesWorld.gpos(host.entity(pv))) if pv != 0 else [])])
		# start from the area the car stands in (the cutscene leaves it part-way along the route)
		if pv != 0:
			var g: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(pv)))
			var here := Vector2(g[0], g[1])
			var best := 0
			var bd := INF
			for i in pts.size() / 2:
				var a2 := Vector2(pts[2 * i].x, pts[2 * i].y)
				var b2 := Vector2(pts[2 * i + 1].x, pts[2 * i + 1].y)
				var d := here.distance_to(Geometry2D.get_closest_point_to_segment(here, a2, b2))
				if d < bd:
					bd = d
					best = i
			pts = pts.slice(2 * best + 1)
		out.store_line("f %d drive route %s" % [f, str(pts.map(func(q): return q.snapped(Vector3.ONE * 0.1)))])
		sp.wait_frames(60)
		for q in pts:
			sp.drive_to(q, 15.0)
		sp.drive_to(Vector3(3515.0, -4790.0, 111.5), 10.0).wait_until(func(): return st.call(1270) >= 15)
		sp.fight(func(): return st.call(1270) >= 16, 80.0).wait_until(func(): return st.call(1270) >= 16 or st.call(1270) < 0)
	if f % 300 == 0:
		var traced: Array = [host.player_handle()]
		for mn in ["player_zero", "player_two", "ig_brad", "a_m_m_prolhost_01", "a_f_m_prolhost_01", "ig_prolsec_02", "csb_prolsec"]:
			traced.append_array(_peds_of(mn))
		for hh in traced:
			var es: Dictionary = host.entity_state(hh)
			var pn: Node3D = host.entity(hh)
			var gp: Array = NativesWorld.to_gta(NativesWorld.gpos(pn) + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0)) if pn != null else [0, 0, 0]
			var an: Array = es.get("anim", [])
			var scn: Dictionary = host.scenes.get(an[2], {}) if an.size() >= 3 else {}
			if host.model_name(host.entity_model(hh)) in ["player_two", "ig_prolsec_02"]:
				var sid: int = es.get("seq_id", 0)
				out.store_line("f %d seq %d running %s tasks %s" % [f, sid, str(es.get("seq_running")), str(host.sequences.get(sid, {}))])
			if not scn.is_empty():
				out.store_line("f %d scene %d phase %.3f rate %.2f dur %.2f looped %s hold %s" % [f, an[2], float(scn.get("phase", 0)), float(scn.get("rate", 0)), float(scn.get("duration", 0)), str(scn.get("looped")), str(scn.get("hold"))])
			out.store_line("f %d ped %d at (%.2f, %.2f, %.2f) anim %s seq %s step %s tasks %s" % [f, hh, gp[0], gp[1], gp[2], str(es.get("anim", [])), str(es.get("seq_id", 0)), str(es.get("sequence_step", -1)), str(es.get("tasks", []))])
	if f % 600 == 0:
		out.store_line("f %d threads %s" % [f, str(host.thread_rows().map(func(r): return r[1]))])
	if f % 150 == 0:
		out.store_line("f %d prologue1 stage %d/%d/%d phone g8817=%d g21650=%d sel=%d ctl=%s" % [f, st.call(1270), st.call(1271), st.call(1272), gv.call(8817), gv.call(21650), gv.call(21629), str(range(10050, 10061).map(func(i): return gv.call(i)))])


func _plan_prologue1(frames: int) -> void:
	_prologue1_queue()
	for f in frames:
		_step(f, "prologue1")
		_track_stage(f, "prologue1", 1270)
		_prologue1_tick(f)

## armenian1 (Franklin and Lamar): prologue1 passed by the shortcut, then the game's flow launches armenian1;
## its stage static is 3152 (2630 is the intro overlay's).
func _plan_armenian1(frames: int) -> void:
	var queued := false
	for f in frames:
		if f == 400:
			_pass("prologue1")
		if not queued and _stage("armenian1", 3152) >= 0:
			queued = true
			_armenian1_steps()
		_step(f, "armenian1")
		_track_stage(f, "armenian1", 3152)

## armenian1 from its trigger on (the player's part; the stage static is 3152): stage 1, choose one of the two cars at
## the gate and get in.
func _armenian1_steps() -> void:
	var a1 := func() -> int: return _stage("armenian1", 3152)
	# Lamar's car: the gate car the player did not take (static 2632 indexes the car array 3065, 7 fields a car);
	# the player's own is 2631's
	var lamar_car := func() -> int: return _stage("armenian1", 3066 + 7 * maxi(_stage("armenian1", 2632), 0))
	var my_car := func() -> int: return _stage("armenian1", 3066 + 7 * maxi(_stage("armenian1", 2631), 0))
	# stage 1: choose one of the two cars at the gate; 3: the race behind Lamar (his car plays its recording)
	sp.wait_until(func(): return a1.call() >= 1).wait_frames(90).enter_vehicle(-1) \
		.wait_until(func(): return a1.call() >= 3 or a1.call() < 0) \
		.chase(lamar_car, func(): return a1.call() >= 5 or a1.call() < 0, 12.0) \
		.wait_until(func(): return a1.call() >= 6 or a1.call() < 0)
	# stage 6: lose the cops, then the drive to Simeon's dealership (into its forecourt area). The headless host has no
	# police to escape: the scripted player's evasion is the wanted level cleared after the first leg (test only)
	sp.drive_to(Vector3(20.0, -850.0, 30.0), 15.0).wait_frames(150) \
		.wait_until(func(): return _clear_wanted()) \
		.drive_to(Vector3(-20.0, -1060.0, 27.0), 12.0).drive_to(Vector3(-26.3, -1083.75, 25.9), 6.0) \
		.wait_until(func(): return a1.call() >= 7 or a1.call() < 0)
	# stage 10: Lamar rides home with Franklin in the car the mission keeps in static 2792 (left over 300 m behind, the
	# mission fails); out of the dealership forecourt to the east first (a vehicle in the showroom fails it too), then to
	# Franklin's house on Forum Drive, into the area by the door; stage 11 at home
	sp.wait_until(func(): return a1.call() >= 10 or a1.call() < 0).wait_frames(60).enter_static("armenian1", 2792) \
		.wait_until(func(): return _buddy_seated("armenian1", 2954) or a1.call() != 10) \
		.drive_to(Vector3(8.0, -1082.0, 28.5), 8.0).drive_to(Vector3(8.0, -1300.0, 28.5), 12.0) \
		.drive_to(Vector3(-22.0, -1445.0, 29.6), 8.0).drive_to(Vector3(-25.4, -1426.4, 29.7), 3.0) \
		.wait_until(func(): return a1.call() >= 11 or a1.call() < 0)

## The story from a clean boot with no shortcut: prologue1 played, the flow launches armenian1, played, then Simeon's
## call, the walk to the dealership and armenian2, played to MISSION PASSED. Each mission's own pass routine ends it.
func _plan_chain(frames: int) -> void:
	host.vm.register("0xAE231F549813BBDF", func(_v, _t, _a: Array) -> Variant: return 1)  # keyboard selector (see prologue1)
	# --fast=<mission>[,...]: those missions are passed by the story start's pass routine once launched (prologue1 at
	# once, armenian1 after its intro, armenian2 at its first stage) instead of played: a quick way to a later mission
	var fast := PackedStringArray(_arg("fast", "").split(",", false))
	var done_by_save := PackedStringArray(_arg("chain-done", "").split(",", false))
	for m in done_by_save:
		_ended[m] = 0
	if not fast.has("prologue1") and not done_by_save.has("prologue1"):
		_prologue1_queue()
	# the chain's missions in the order played, with each one's stage static; --upto=<mission> stops after that one
	# --skip=<mission>[,...]: left out of the chain (the flow offers franklin0 and armenian3 in either order)
	var skip := PackedStringArray(_arg("skip", "").split(",", false))
	var chain := CHAIN.filter(func(m): return not skip.has(m[0]))
	var upto := _arg("upto", chain[chain.size() - 1][0])
	var queued := {}
	for m in done_by_save:
		queued[m] = true
	var fast_done := {}
	var fast_seen := {}  # mission -> the frame its thread was first seen
	for f in frames:
		for m in fast:
			if fast_done.has(m) or _row(m).is_empty():
				continue
			var since: int = fast_seen.get_or_add(m, f)
			var cut_on: bool = host.cutscene_runtime != null and host.cutscene_runtime.playing()
			var ready: bool = (m == "prologue1" and f >= 400) or (m == "armenian1" and _stage("armenian1", 3152) >= 1) \
				or (m not in ["prologue1", "armenian1"] and f - since >= 300 and not cut_on and _stage(m, _chain_static(m)) >= 0)
			if ready:
				fast_done[m] = true
				_fast_passed_at = f
				_pass(m)
				if m != "armenian1":  # armenian1's queued steps are skipped below; the others' cleared here
					sp.steps.clear()
		# TEST ONLY (round 12): a --fast pass cuts the mission's pass routine short and leaves mission_stat_watcher busy
		# (g65068, its results up: flow_controller 0x8CAFF), so the next launch (0x302D2, once g65063 is back to 0) waits
		# for that watcher forever; lowered here for a while after each fast pass, as the results screen's end would
		if _fast_passed_at >= 0 and f > _fast_passed_at + 300 and f < _fast_passed_at + 6000 and f % 30 == 0 \
				and gv.call(65068) != 0 and not _row("mission_stat_watcher").is_empty() \
				and CHAIN.all(func(c): return _row(c[0]).is_empty()):
			_set_global(65068, 0)
			out.store_line("f %d g65068 lowered (the fast pass's mission_stat_watcher)" % f)
		if _arg("code-trace", "") != "":
			_code_trace(f)
		_watch_dump()
		if not queued.has("armenian1") and not _row("armenian1").is_empty():
			queued["armenian1"] = true
			sp.steps.clear()
			if not fast.has("armenian1"):
				_armenian1_steps()
		# each mission after armenian1 is queued once the one before it in the chain has ended
		for i in range(2, chain.size()):
			var m: String = chain[i][0]
			if not queued.has(m) and _ended.has(chain[i - 1][0]):
				queued[m] = true
				sp.steps.clear()
				match m:
					"armenian2": _armenian2_queue(fast.has("armenian1"))  # --fast: from where armenian1 was passed, by teleport
					"franklin0": _franklin0_queue()
					"armenian3": _armenian3_queue()
					"family1": _family1_queue()
					"tonya1": _tonya1_queue()
					"family3": _family3_queue()
					"family2": _family2_queue()
					"lester1": _lester1_queue()
					"drf1": _drf1_queue()
					"jewelry_setup1": _js1_queue()
					"jewelry_prep1a": _jp1a_queue()
					"jewelry_prep2a": _jp2a_queue()
					"jewelry_heist": _jh_queue()
					"trevor1": _t1_queue()
					"chinese1": _ch1_queue()
					"trevor2": _t2_queue()
					"chinese2": _ch2_queue()
					"trevor3": _t3_queue()
		# Simeon's call (after armenian1): CELLPHONE_SELECT once the phone has been up 40 frames
		if _ended.has("armenian1") and not _ended.has("armenian2"):
			_answer_call(f)
		# Lamar's call after armenian2 (code 24: flow flag 74, franklin0's strand): answered the same way
		elif queued.has("franklin0") and gv.call(FLOW_FLAG_74) == 0:  # only once franklin0 is next (not missions' own calls)
			if _row("cellphone_flashhand").is_empty():
				_lamar_phone = -1
			elif _lamar_phone < 0:
				_lamar_phone = f
				out.store_line("f %d the phone rings (after armenian2)" % f)
			var ans: bool = _lamar_phone >= 0 and f > _lamar_phone + 40 and f % 45 == 0
			host.controls[SELECT] = [ans, ans, false]
		var watch: String = chain[0][0]
		for m in chain:
			if not _ended.has(m[0]):
				watch = m[0]
				break
		_board_tick(f)   # round 28: the heist planning board, when its prompts are up
		_step(f, watch)
		if _live_from != "" and _stage(_live_from.get_slice(":", 0), _chain_static(_live_from.get_slice(":", 0))) >= int(_live_from.get_slice(":", 1)):
			await _go_live(f)
		if _live:
			_live_tick(f)
			await process_frame
		for m in CHAIN:
			_track_stage(f, m[0], m[1])
		if not _ended.has("prologue1"):
			_prologue1_tick(f)
		# missions round 19: Chop in franklin0's van (ATTACH_ENTITY_TO_ENTITY on the van's chassis): logged every 300 frames
		if f % 300 == 0 and not _row("franklin0").is_empty() and _f0_chop() != 0:
			var ch := _f0_chop()
			var vn := _f0_van if _f0_van != 0 else host.ped_vehicle(host.player_handle())
			out.store_line("f %d chop at %s attached to %d (van %d at %s)" % [f, str(_gta_of(ch)),
				int(host.entity_state(ch).get("attached_to", 0)), vn, str(_gta_of(vn))])
		if _stage("family1", 5918) >= 5 and _stage("family1", 5918) <= 7:
			_family1_tick(f)
			_family1_catch_log(f)
		# family1 stage 10 at Los Santos Customs: the shop's prompt (INPUT_ENTER, 18) and its menu (FRONTEND_ACCEPT, 201),
		# as the player answers them (TEST ONLY)
		if _stage("family1", 5918) == 10 and sp.player_pos().distance_to(Vector3(-1145.9, -1991.1, 13.6)) < 40.0:  # at the entry and inside the shop (its menu)
			var ph := f % 90
			# the menu opens on Repair: FRONTEND_ACCEPT buys it (carmod_shop 0x11AF4F: SET_VEHICLE_FIXED, engine 1000).
			# Once family1's car reads repaired the player leaves: FRONTEND_CANCEL (202) at the top level asks "exit the
			# shop?" (carmod_shop static 2145 set, 0x1AB95F) and FRONTEND_ACCEPT answers yes (0x15DEC3); the shop then
			# fades out and drives the car out to the street
			var car: int = _stage("family1", 3044)
			var fixed: bool = car > 0 and float(host.entity_state(car).get("engine_health", 1000.0)) >= 1000.0 \
				and host.combat.health(car) >= 1000.0
			var asked: bool = _stage("carmod_shop", 2145) > 0
			var accept: bool = not fixed or asked
			host.controls[18] = [ph < 3 and not fixed, ph == 0 and not fixed, ph == 3 and not fixed]
			host.controls[201] = [ph >= 45 and ph < 48 and accept, ph == 45 and accept, ph == 48 and accept]
			host.controls[202] = [ph >= 45 and ph < 48 and not accept, ph == 45 and not accept, ph == 48 and not accept]
		_test_cash_tick(f)
		if _arg("trigger-watch", "") != "":
			_trigger_watch(f)
		# --gwatch=G[,G...] (round 26): those globals logged whenever they change
		for gs in _arg("gwatch", "").split(",", false):
			var gval: int = gv.call(int(gs))
			if int(_gw_prev.get(gs, -999999)) != gval:
				_gw_prev[gs] = gval
				out.store_line("f %d g%s = %d" % [f, gs, gval])
		# round 24: what the scripts asked for that has not streamed in yet (the memory round streams anim dicts and ped
		# models; a mission that waits forever on one shows here)
		if f % 30 == 15:
			_model_wait_tick(f)
		if f % 600 == 300:
			var dicts: Array = host.anim_dicts.keys().filter(func(d): return (ClipDicts.has_dict(d) or ClipDicts.has_pop_dict(d)) and not ClipDicts.ready(d))
			var models: Array = host._requested.keys().filter(func(m): return host.model_known(m) and not host.model_loaded(m)).map(func(m): return "%s (requested f %d)" % [host.model_name(m), int(host._requested[m])])
			if not dicts.is_empty() or not models.is_empty():
				out.store_line("f %d streaming: dicts not ready %s, models not ready %s" % [f, str(dicts).left(600), str(models).left(400)])
				# round 25: why a model is not in (each texture's feed state, the parts' worker task, the feed's backlog)
				for mr in models:
					var mn := String(mr).get_slice(" ", 0)
					var why := []
					for p in ScriptPed.outfit_textures(mn):
						if not PedMaterials._textures.has(p) and not ScriptPed._tex_absent.has(p):
							why.append("%s:%d" % [p.get_file(), ClipFeed.state(p)])
					out.store_line("f %d   %s: textures out %s, parts task %s, feed backlog %d" % [f, mn, str(why).left(300),
						ScriptPed._part_tasks.has(String(mn).to_lower()), ClipFeed.backlog()])
		if f % 600 == 0 and _ended.has("armenian2"):
			out.store_line("f %d clock %.0f min threads %s" % [f, host.clock_minutes(), str(host.thread_rows().map(func(r): return r[1]))])
			# the flow's mission trigger table (g99393 count, g99394 entries of 17: f_0 in use, f_5 the mission)
			out.store_line("f %d triggers %d %s" % [f, gv.call(99393), str(range(8).map(func(i): return [gv.call(99394 + 1 + i * 17), gv.call(99394 + 1 + i * 17 + 5)]))])
			if _arg("strands", "") != "":  # --strands=1: each flow strand's command (flow_controller 0x27D / 0x371)
				var st_base := 114963 + 9094 + 2
				var rows := []
				for s in gv.call(st_base):
					var cmd: int = gv.call(st_base + 1 + s * 3 + 1)
					var ty: int = gv.call(80608 + 6825 + 1 + cmd * 3) & 0xFFFFFFFF if cmd >= 0 else 0
					var ai: int = gv.call(80608 + 6825 + 1 + cmd * 3 + 2) if cmd >= 0 else -1
					var args := _flow_args(cmd) if cmd >= 0 else []
					rows.push_back("s%d cmd %d type %08x arg %d %s bits %d" % [s, cmd, ty, ai, str(args), gv.call(st_base + 1 + s * 3)])
				out.store_line("f %d strands %s" % [f, "; ".join(rows)])
				# code_controller's queued codes (g114963.f_8622[235]: the game time each fires at, 0 = none)
				var codes := []
				for ci in 235:
					var cv: int = gv.call(114963 + 8622 + 1 + ci)
					if cv != 0:
						codes.push_back("%d@%d" % [ci, cv])
				out.store_line("f %d codes %s (timer %d)" % [f, str(codes), host.vm.time_ms if "time_ms" in host.vm else -1])
				if _arg("strands", "") == "all" and not _flow_dumped:  # every flow command once: type, args
					_flow_dumped = true
					for cmd in gv.call(80608 + 6825):
						var ai2: int = gv.call(80608 + 6825 + 1 + cmd * 3 + 2)
						out.store_line("flowcmd %d type %08x arg %d %s" % [cmd, gv.call(80608 + 6825 + 1 + cmd * 3) & 0xFFFFFFFF, ai2,
							str(_flow_args(cmd))])
		if _ended.has(upto):
			out.store_line("chain: " + ", ".join(CHAIN.filter(func(m): return _ended.has(m[0])).map(func(m): return "%s ended f %d" % [m[0], _ended[m[0]]])))
			var after := int(_arg("after", "120"))
			# --switch-after=WAIT:CONTROL[,...]: free-roam character switches once the chain is over, each the keyboard
			# selection key released after WAIT frames (INPUT_SELECT_CHARACTER_MICHAEL 166 / FRANKLIN 167 / TREVOR 168;
			# the chain answers 0xAE231F549813BBDF "keyboard"). TEST ONLY: the player's wheel choice.
			if _arg("switch-after", "") != "":
				sp.steps.clear()
			# WAIT:wheel:AXIS:DIR holds INPUT_CHARACTER_WHEEL (19) 150 frames with the wheel stick axis (12 / 13) at DIR
			# (the free-roam selector reads only the wheel: the keys are read in prologue1's own switch)
			for spec in _arg("switch-after", "").split(",", false):
				var pz := spec.split(":")
				if pz.size() >= 4 and pz[1] == "wheel":
					var ax := int(pz[2])
					var dir := float(pz[3])
					# the stick moves once the wheel is up (round 16): the selector ignores a stick already deflected when
					# the wheel opens until it changes direction (g24430.f_15 with static 183, selector 0x157E), so a stick
					# set before INPUT_CHARACTER_WHEEL selected nothing from the second switch on
					var k := [0]
					sp.wait_frames(int(pz[0])).wait_until(func():
						k[0] += 1
						if k[0] == 20:
							_axis(ax, dir)
						if k[0] <= 150:
							host.controls[19] = [true, k[0] == 1, false]
							return false
						host.controls[19] = [false, false, true]
						return true).wait_frames(1).wait_until(func():
							host.controls[19] = [false, false, false]
							return _axis(ax, 0.0))
				elif pz.size() >= 3 and pz[1] == "clock":  # WAIT:clock:H: H hours on the clock (as savegame_bed's sleep)
					var hrs := int(pz[2])
					sp.wait_frames(int(pz[0])).wait_until(func():
						host.add_clock(hrs * 3600)
						out.store_line("f %d clock +%d h -> %.0f min" % [host.vm.frame, hrs, host.clock_minutes()])
						return true)
				elif pz.size() >= 5 and pz[1] == "walk":  # WAIT:walk:X:Y:Z: on foot to that GTA point
					sp.wait_frames(int(pz[0])).walk_to(Vector3(float(pz[2]), float(pz[3]), float(pz[4])), 4.0)
				else:
					sp.wait_frames(int(pz[0])).press(int(pz[1]), 3)
			var sw_last := ""
			for g in after:
				_timetable_watch(f + 1 + g)
				_board_tick(f + 1 + g)
				# --answer-calls=1 (round 28, TEST ONLY): an incoming call (cellphone_flashhand up) is answered, as after
				# armenian1 (Lester's call after the board: flow command 1226)
				if _arg("answer-calls", "") != "":
					var ring: bool = not _row("cellphone_flashhand").is_empty() and (f + 1 + g) % 45 == 0
					host.controls[SELECT] = [ring, ring, false]
					if ring:
						out.store_line("f %d phone up: select" % (f + 1 + g))
				_step(f + 1 + g, watch)
				if _live:
					_live_tick(f + 1 + g)
					await process_frame
				if _arg("code-trace", "") != "":
					_code_trace(f + 1 + g)
				_watch_dump()
				for m in CHAIN:
					_track_stage(f + 1 + g, m[0], m[1])
				if _arg("switch-after", "") != "":  # the switch as the scripts see it, on every change
					var sw_now := "player %d %s switch %s type %d state %d short %d" % [host.player_handle(), host.player_model,
						str(not host.player_switch.is_empty()), int(host.player_switch.get("type", -1)), host.switch_state(), host.short_switch_state()]
					if sw_now != sw_last:
						sw_last = sw_now
						out.store_line("f %d %s at %s" % [f + 1 + g, sw_now, str(sp.player_pos())])
				if (f + 1 + g) % 600 == 0:   # round 28: the flow after the chain (free roam between missions)
					out.store_line("f %d triggers %d %s" % [f + 1 + g, gv.call(99393), str(range(8).map(func(i): return [gv.call(99394 + 1 + i * 17), gv.call(99394 + 1 + i * 17 + 5)]))])
					if _arg("strands", "") != "":
						var sb := 114963 + 9094 + 2
						var act := []
						for s in gv.call(sb):
							if gv.call(sb + 1 + s * 3) & 2:
								act.push_back("s%d cmd %d" % [s, gv.call(sb + 1 + s * 3 + 1)])
						out.store_line("f %d active strands %s" % [f + 1 + g, ", ".join(act)])
				if (f + 1 + g) % 300 == 0:
					out.store_line("f %d clock %.0f min threads %s" % [f + 1 + g, host.clock_minutes(), str(host.thread_rows().map(func(r): return r[1]))])
					# --show-statics=<script>:i[,j...]: those statics of a running script (diagnostics)
					if _arg("show-statics", "") != "":
						var ss := _arg("show-statics", "").split(":")
						out.store_line("f %d %s statics %s" % [f + 1 + g, ss[0], str(Array(ss[1].split(",")).map(func(i): return _stage(ss[0], int(i))))])
			break

## Missions round 28 (TEST ONLY): the heist planning board (heist_ctrl_jewel, HEIST_JEWELLERY on the board's render
## target): its prompts (PB_H_*: choose, confirm; BRD_H_*) answered with FRONTEND_ACCEPT (201, and INPUT_ATTACK 24, the
## keyboard's) as a player picks what the board highlights. --board-pick=<n> first moves the highlight n steps right
## (SCRIPT_RIGHT_AXIS_X / the left stick 218) before each choice
var _board_last := -1000
var _board_moves := 0
var _board_label := ""
var _board_release := 0
var _board_accepts := 0
var _board_stick := 0.0
var _board_axis := 218
var _board_stick_until := 0
func _board_tick(f: int) -> void:
	# (it touches the controls only while the board's prompts are up: family1's LSC menu presses FRONTEND_ACCEPT itself)
	if _row("heist_ctrl_jewel").is_empty() or not (_help_label.begins_with("PB_H_") or _help_label.begins_with("BRD_H_")):
		return
	if _board_release != 0:
		host.controls[_board_release] = [false, false, true]
		_board_release = 0
	host.controls[201] = [false, false, host.controls.get(201, [false])[0]]
	host.controls[24] = [false, false, host.controls.get(24, [false])[0]]
	_axis(_board_axis, _board_stick if f < _board_stick_until else 0.0)
	if _help_label != _board_label:
		_board_label = _help_label
		_board_moves = 0
		out.store_line("f %d board: help %s %s" % [f, _help_label, _txt(_help_label)])
	if f - _board_last < 45:
		return
	_board_last = f
	# a choice is made on the highlighted item, and nothing is highlighted until the player moves (heist_ctrl_jewel
	# 0x4389: FRONTEND_UP / LEFT 188 / 189 send the movie SET_INPUT_EVENT 8, DOWN / RIGHT 9, then GET_CURRENT_SELECTION)
	var moves := int(_arg("board-moves", "1"))
	if _board_moves < moves:
		_board_moves += 1
		# (the approach choice reads FRONTEND_UP / DOWN 188 / 187, 0x4521; the stick sweep is the crew lists')
		var c: int = {"left": 189, "right": 190, "up": 188, "down": 187}.get(_arg("board-dir", "down"), 187)
		host.controls[c] = [true, true, false]
		_board_release = c
		# (and the left stick: the board reads GET_CONTROL_UNBOUND_NORMAL(2, 218) * 127 past -85 / 85 while the
		# frontend controls are disabled)
		_board_stick = (1.0 if c in [190, 187] else -1.0)
		_board_axis = 218 if c in [189, 190] else 219
		_board_stick_until = f + 6
		out.store_line("f %d board: frontend %d on %s" % [f, c, _help_label])
		return
	host.controls[201] = [true, true, false]
	host.controls[24] = [true, true, false]
	_board_accepts += 1
	if _board_accepts % 3 == 0:
		_board_moves = 0   # still the same prompt: move again
	out.store_line("f %d board: accept on %s" % [f, _help_label])

## The switch's timetable scenes (missions round 16). player_controller_b keeps the scene it picked for the switch in
## static 138 (.f_2 the scene id, .f_3 the character: func 0x9615E, the timetable pickers 0x989A1 Michael / 0x927DE
## Franklin / 0x97A2D Trevor); its switch callback 0x911B8 hands the struct to player_timetable_scene
## (START_NEW_SCRIPT_WITH_ARGS; 0xED49 fills the scene's data from the id). Each frame: a start / end line for
## player_timetable_scene (its static 89.f_2 = 91 the scene, 88 the state) with the player's control; with
## --timetable-scene=N[:C] (TEST ONLY) the picked id is replaced by N (on a switch to character C only) until the scene
## script starts, so one run plays scene N.
const PCB_SCENE := 140  ## player_controller_b static 138.f_2
var _tt_running := false
var _tt_started := 0
var _tt_scene := -1
var _tt_state := -1
var _tt_log: Array = []  ## [scene, start frame, end frame or -1, control at the end]

func _force_timetable_scene(f: int) -> void:
	var spec := _arg("timetable-scene", "-1").split(":")
	var forced := int(spec[0])
	if forced < 0 or _tt_running or _tt_log.any(func(e): return int(e[0]) == forced):
		return
	var pcb := _row("player_controller_b")
	if pcb.is_empty():
		return
	var cur := int(host.vm.thread_statics(pcb[0])[PCB_SCENE])
	var who := int(host.vm.thread_statics(pcb[0])[PCB_SCENE + 1])  # .f_3 the character (0 Michael, 1 Franklin, 2 Trevor)
	if cur != 318 and cur != 0 and cur != forced and (spec.size() < 2 or who == int(spec[1])):
		host.vm.store_ptr(pcb[0], ((YscVm.STATICS | int(pcb[0])) << YscVm.SHIFT) | (PCB_SCENE * 8), forced)
		out.store_line("f %d timetable: picked scene %d -> forced %d" % [f, cur, forced])

func _timetable_watch(f: int) -> void:
	_force_timetable_scene(f)
	var pts := _row("player_timetable_scene")
	if not pts.is_empty() and not _tt_running:
		_tt_running = true
		_tt_started = f
		_tt_state = -1
		_tt_scene = _stage("player_timetable_scene", 91)
		out.store_line("f %d timetable scene %d start (%s, player %s at %s)" % [f, _tt_scene, host.player_model,
			host.player_handle(), str(sp.player_pos())])
	elif not pts.is_empty():
		if _tt_scene <= 0:
			_tt_scene = _stage("player_timetable_scene", 91)
		var state := _stage("player_timetable_scene", 88)
		if state != _tt_state:
			_tt_state = state
			out.store_line("f %d timetable scene %d state %d type %d" % [f, _tt_scene, state, _stage("player_timetable_scene", 199)])
	elif pts.is_empty() and _tt_running:
		_tt_running = false
		_tt_log.push_back([_tt_scene, _tt_started, f, host.player_control])
		out.store_line("f %d timetable scene %d end after %d frames, control %s, %s at %s" % [f, _tt_scene, f - _tt_started,
			str(host.player_control), host.player_model, str(sp.player_pos())])

## The timetable scenes of the run, one line (missions round 16)
func _timetable_summary() -> void:
	if _tt_running:
		_tt_log.push_back([_tt_scene, _tt_started, -1, host.player_control])
	if not _tt_log.is_empty() or _arg("timetable-scene", "") != "":
		out.store_line("timetable: %s" % str(_tt_log.map(func(e): return "scene %d f %d..%s control %s" % [int(e[0]), int(e[1]),
			"STUCK (state %d)" % _stage("player_timetable_scene", 88) if int(e[2]) < 0 else str(e[2]), str(e[3])])))

## --watch-globals: the VM's logged writes since the last call, one line each (frame, global, old -> new, script, pc,
## call stack: the pc then the return addresses)
var _watch_on := false
func _watch_dump() -> void:
	if _arg("watch-globals", "") == "" or not host.native_vm:
		return
	# --watch-from=F (round 25): the watch set from that frame on (a whole chain's writes of a busy global were too many)
	if _arg("watch-from", "") != "" and not _watch_on and host.vm.frame >= int(_arg("watch-from", "0")):
		_watch_on = true
		var ranges := PackedInt64Array()
		for r in _arg("watch-globals", "").split(","):
			ranges.append(int(r.get_slice("-", 0)))
			ranges.append(int(r.get_slice("-", 1)) if r.contains("-") else int(r) + 1)
		host.vm.set_global_watch(ranges)
		out.store_line("f %d global watch on %s" % [host.vm.frame, _arg("watch-globals", "")])
	for w in host.vm.take_global_watch():
		out.store_line("f %d watch g%d %d -> %d by %s pc %X stack %s" % [int(w[0]), int(w[4]), int(w[5]), int(w[6]), str(w[1]),
			int(w[2]), str(Array(w[3]).map(func(x): return "%X" % int(x)))])

## round 17: Tonya1 (Pulling Favors) between family1 and franklin0: its pass queues code_controller code 24 (flow flag 74,
## franklin0's gate on strand 19)
const CHAIN := [["prologue1", 1270], ["armenian1", 3152], ["armenian2", 1084], ["armenian3", 354], ["family1", 5918], ["tonya1", 3334],
	["franklin0", 1124], ["family3", 3119], ["family2", 92], ["lester1", 2940], ["drf1", 77], ["jewelry_setup1", 80], ["jewelry_prep1a", 669], ["jewelry_prep2a", 111], ["jewelry_heist", 2402], ["trevor1", 6264], ["chinese1", 307], ["trevor2", 5892], ["chinese2", 2528], ["trevor3", 1052]]

var _flow_dumped := false
var _fast_passed_at := -1

## --code-trace=1 (round 12, the hunt for flow flag 74's code 24): every code_controller code queued (g114963.f_8622,
## 235 flags then their fire times at f_236), every change of the comms queues' counts (g114963.f_7697: .f_136, .f_198,
## .f_650, .f_764 the calls, 14 slots from .f_651; .f_866 the 10-slot entries from .f_765) with the newest entry, and
## flow flag 74 / sync 9 when they change.
var _ct_prev := {}
func _code_trace(f: int) -> void:
	var q := 114963 + 8622
	for c in 235:
		var v: int = gv.call(q + 1 + c)
		if v != int(_ct_prev.get(c, 0)):
			_ct_prev[c] = v
			if v != 0:
				out.store_line("f %d code %d queued (fires at %d, timer %d)" % [f, c, gv.call(q + 236 + 1 + c), host.vm.time_ms])
			else:
				out.store_line("f %d code %d done" % [f, c])
	var cq := 114963 + 7697
	for spec in [[136, -1, 0], [198, -1, 0], [650, -1, 0], [764, 651, 14], [866, 765, 10]]:
		var n: int = gv.call(cq + int(spec[0]))
		var key := "n%d" % int(spec[0])
		if n != int(_ct_prev.get(key, 0)):
			var entry := []
			if int(spec[1]) >= 0 and n > 0:
				for k in int(spec[2]):
					entry.push_back(gv.call(cq + int(spec[1]) + 1 + (n - 1) * int(spec[2]) + k))
			out.store_line("f %d comms f_%d count %d -> %d newest %s" % [f, int(spec[0]), int(_ct_prev.get(key, 0)), n, str(entry)])
			_ct_prev[key] = n
	for g in [[FLOW_FLAG_74, "flag74"], [114963 + 9094 + 99 + 1 + 9, "sync9"]]:
		var v2: int = gv.call(int(g[0]))
		if v2 != int(_ct_prev.get(g[1], 0)):
			out.store_line("f %d %s %d -> %d" % [f, g[1], int(_ct_prev.get(g[1], 0)), v2])
			_ct_prev[g[1]] = v2

## A flow command's arguments (round 12). Each command is [type, table, arg] in g80608.f_6825; the second slot names
## the argument table its handler reads (flow_controller's dispatch, funcs 0x371 / 0x774): 1 f_109 (4 slots an entry),
## 2 f_3590 (2), 4 f_4160 (12: a 16-char label, then fields), 7 f_4824 (11: the phone calls), 8 f_6684 (14: emails);
## 0 / 12 carry the value itself in the arg slot (a sync id, a strand, a hash). Round 11 read every type from f_109.
const FLOW_TABLES := {1: [109, 4], 2: [3590, 2], 4: [4160, 12], 7: [4824, 11], 8: [6684, 14]}

func _flow_args(cmd: int) -> Array:
	var cls: int = gv.call(80608 + 6825 + 1 + cmd * 3 + 1)
	var ai: int = gv.call(80608 + 6825 + 1 + cmd * 3 + 2)
	if not FLOW_TABLES.has(cls) or ai < 0:
		return [ai]
	var off: int = FLOW_TABLES[cls][0]
	var w: int = FLOW_TABLES[cls][1]
	var a := ai % 1000000
	return range(w).map(func(k): return gv.call(80608 + off + 1 + a * w + k))

## In a mission's hour window; with --fast the clock jumps to its start (TEST ONLY: the player sleeping it off).
func _in_hours(lo: float, hi: float) -> bool:
	var m := host.clock_minutes()
	if m >= lo and m < hi:
		return true
	if _arg("fast", "") != "":
		host.set_clock(int(lo / 60.0), int(fmod(lo, 60.0)), 0)
		out.store_line("f %d clock set to %.0f min (--fast)" % [host.vm.frame, lo])
	return false
var _lamar_phone := -1

func _chain_static(m: String) -> int:
	for c in CHAIN:
		if c[0] == m:
			return c[1]
	return -1

## franklin0 (Chop) from armenian2's drop-off: the flow blips Lamar's (-14.4, -1472.7) for Franklin once armenian2 has
## passed (sprite 66); walking into it launches the mission (stage static 1124: 0 to the van with Lamar and Chop, 1 the
## chase, 2 on foot, 3 Chop's search of the boxcars, 4 Lamar home).
## The flow's strand for it (strand 19) waits at its command 1130 on flow flag 74, which code_controller's code 24 sets:
## the code of Lamar's call, which comms_controller holds while the player is within 175 m of Franklin's house or the
## dealership (round 8: the harness waited at Lamar's door, inside the hold, and the call never came). So: out to
## (350, -1150), where Simeon's call is taken too, answer Lamar, then to the trigger (franklin0's hours 09-20).
const FLOW_FLAG_74 := 114963 + 9094 + 99 + 58 + 1 + 74

func _franklin0_queue() -> void:
	if sp.player_pos().distance_to(Vector3(-14.4, -1472.7, 30.5)) > 600.0:  # from Michael's house (family1's end)
		sp.walk_to(Vector3(-700.0, -200.0, 37.0), 8.0).walk_to(Vector3(-250.0, -1000.0, 30.0), 8.0)
	if gv.call(FLOW_FLAG_74) == 0:  # round 17: after Tonya1 the flag is already set (no wait for a call)
		sp.walk_to(Vector3(350.0, -1150.0, 29.0), 6.0)
	sp.wait_until(func(): return gv.call(FLOW_FLAG_74) != 0 or not _row("franklin0").is_empty()) \
		.wait_until(func(): return _row("cellphone_flashhand").is_empty()) \
		.walk_to(Vector3(-14.4, -1460.0, 30.5), 6.0) \
		.wait_until(func(): return _in_hours(540.0, 1200.0)) \
		.walk_to(Vector3(-14.4, -1472.7, 30.5), 3.0) \
		.wait_until(func(): return not _row("franklin0").is_empty() or _ended.has("armenian2") and host.vm.frame > _ended["armenian2"] + 2500) \
		.walk_to(Vector3(-15.0, -1440.0, 30.5), 3.0) \
		.wait_until(func(): return not _row("franklin0").is_empty()) \
		.wait_until(func(): return host.cutscene_runtime == null or not host.cutscene_runtime.playing()) \
		.follow_by(func(): return _entity_blip, func(): return _ended.has("franklin0") or _stage("franklin0", 1124) >= 1 \
			or _last_text == "FKN0_DRIVE", 4.0) \
		.enter_vehicle(-1).wait_frames(60) \
		.wait_until(func():
			_f0_van = host.ped_vehicle(host.player_handle())
			return true) \
		.drive_to_by(func(): return _coord_blip, 14.0)
	# round 12: stage 0 after fra_0_int ("FKN0_LFOL1", "FKN0_LFOL2") has the player follow the ped the mission blips
	# (ADD_BLIP_FOR_ENTITY); at "FKN0_DRIVE" into the nearest vehicle and on to the last coordinate blip
	_franklin0_steps()

var _f0_van := 0  ## the van Franklin drives Lamar and Chop in (franklin0)

## franklin0 from stage 1 (round 17): after fra_0_mcs_1 at Vinewood Boulevard, "Get back in the van" (FC_GOVAN2), then
## the chase behind D (the Ballas OG) on his bike: the van kept behind the vehicle of the ped the mission blips.
func _franklin0_steps() -> void:
	var f0 := func() -> int: return _stage("franklin0", 1124)
	sp.wait_until(func(): return f0.call() >= 1 or f0.call() < 0) \
		.wait_until(func(): return host.cutscene_runtime == null or not host.cutscene_runtime.playing()) \
		.enter_vehicle(func(): return _f0_van) \
		.chase(func(): return _f0_quarry(), func(): return f0.call() >= 2 or f0.call() < 0 \
			or (_f0_quarry() != 0 and not host.playback_going_on(_f0_quarry()) and _seen_text.has("FKN0_GOGET_1")), 10.0) \
		.exit_vehicle() \
		.wait_until(func(): return _run_after(_f0_d, 3.0) and (f0.call() >= 3 or f0.call() < 0))
	# stage 2 (from the end of the van get-out scene): the foot chase behind D (the mission lets him escape when the player
	# is not within 15-30 m of him as he reaches his route's end, 0x8D7D3), sprinting; stage 3 (D lost in the rail yard,
	# "Follow Chop", FC_GOCHOP): after Chop, who waits for Franklin at each stop of his search
	# stage 3 also asks for INPUT_CONTEXT: "Press ~INPUT_CONTEXT~ to call Chop back" (FC_CALLHLP, when he runs off to a
	# dog) and "Open boxcars to see if D is hiding inside" (FC_GOBOX): tapped every 2 s (TEST ONLY: the player's presses)
	# (round 25: nothing while the mission holds the player's control: its own sequence walks him to a boxcar door to 0.25 m;
	# running him after Chop then kept him 0.66 m short until the task's 20 s warp, +600 frames)
	sp.wait_until(func(): return (f0.call() >= 4 or f0.call() < 0) if not host.player_control \
		else _run_after(_f0_chop(), 1.2) and _f0_at_door() and _tap(51, 60) and (f0.call() >= 4 or f0.call() < 0))
	# stage 4: D taken down (fra_0_mcs_4_p2_t3), back into the van and Lamar home (the coordinate blip), fra_0_mcs_5_p1
	sp.wait_until(func(): return host.cutscene_runtime == null or not host.cutscene_runtime.playing()) \
		.walk_to_by(func(): return _gta_of(_f0_van), 7.0) \
		.enter_vehicle(func(): return _f0_van) \
		.wait_frames(30) \
		.wait_until(func():  # toward Lamar's until "Stop the van to let D out" (FC_LETOUT), then stand
			if _seen_text.has("FC_LETOUT") or f0.call() < 0:
				host.entity_state(_f0_van)["speed"] = 0.0
				return true
			var dest := _coord_blip if _coord_blip_frame >= int(_trk["franklin0"].from) else Vector3.INF
			if dest != Vector3.INF:
				sp._drive_step(dest, 14.0, 1.0 / 30.0)
			return false) \
		.wait_frames(450) \
		.wait_until(func(): return _clear_wanted()) \
		.drive_to_by(func(): return _coord_blip if _coord_blip_frame >= int(_trk["franklin0"].from) else Vector3.INF, 14.0) \
		.wait_until(func(): return _clear_wanted() and f0.call() < 0)
	# "Take D to Lamar's house" (FC_GOHOUSE1); Lamar's call is traced: "Stop the van to let D out" (FC_LETOUT; the
	# mission tests the ground behind the van, 0x671: --flat-ground=1 headless), then the police (FC_WANTED, FC_LOSECOP):
	# the headless host has no police to escape, so the wanted level is cleared, as armenian1's (TEST ONLY)

## An entity's GTA position (Vector3.INF when it does not exist).
func _gta_of(h: int) -> Vector3:
	var n: Node3D = host.entity(h)
	if n == null:
		return Vector3.INF
	var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
	return Vector3(g[0], g[1], g[2])

## TEST ONLY: a control tapped (pressed 3 frames) every `every` frames; true (a plan step's per-frame helper).
func _tap(c: int, every: int) -> bool:
	var ph: int = int(host.vm.frame) % every
	host.controls[c] = [ph < 3, ph == 0, ph == 3]
	return true

## TEST ONLY, the player stepping up to a boxcar door: franklin0's doors (static 1253: five boxcars of 12 slots, f_3 two
## door entities) open on INPUT_CONTEXT from within 3.7 m and outside the door (its frame's y < 0, 0x8BFB6); with Chop
## waiting by one, the player is put 1 m outside the nearest door within 4 m. True (a per-frame helper).
func _f0_at_door() -> bool:
	if _stage("franklin0", 1597) != 0:
		return true  # D found (static 1597, 0x2530E): Chop runs him down outside; the player follows Chop, no door (round 18)
	var me := sp.player_pos()
	var best: Node3D = null
	var bd := 4.0
	for i in 5:
		for j in 2:
			var dn: Node3D = host.entity(_stage("franklin0", 1253 + 1 + i * 12 + 3 + 1 + j))
			if dn == null:
				continue
			var g: Array = NativesWorld.to_gta(NativesWorld.gpos(dn))
			var d := Vector2(float(g[0]) - me.x, float(g[1]) - me.y).length()
			if d < bd:
				bd = d
				best = dn
	if best != null:
		var w := NativesWorld.gxform(best) * NativesWorld.to_godot(0.0, -1.0, 0.0)
		var g2: Array = NativesWorld.to_gta(w)
		_set_player_now(Vector3(g2[0], g2[1], me.z))
	return true

## Chop (a_c_chop), 0 when not found.
func _f0_chop() -> int:
	for h in host.entity_handles():
		if host.is_ped(h) and host.model_name(host.entity_model(h)) == "a_c_chop":
			return h
	return 0

## TEST ONLY, the player's sprint after a ped: toward it at 7 m/s (Franklin sprinting), stopping `near` m short; always
## false-safe (returns true: the step's own condition decides when it is over).
func _run_after(h: int, near: float) -> bool:
	var n: Node3D = host.entity(h)
	if n == null:
		return true
	var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n) + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0))
	var at := sp.player_pos()
	var d := Vector2(float(g[0]) - at.x, float(g[1]) - at.y)
	if d.length() > near:
		var step := d.normalized() * minf(7.0 / 30.0, d.length() - near)
		_set_player_now(Vector3(at.x + step.x, at.y + step.y, float(g[2])))
	return true

## The vehicle franklin0's chase follows: the last vehicle the mission blips that is not the van (D's bike, which plays
## its recording from the start of stage 1).
func _f0_quarry() -> int:
	var q := _vehicle_blip if _vehicle_blip != 0 and _vehicle_blip != _f0_van and host.entity(_vehicle_blip) != null else 0
	if q != 0 and _f0_d == 0:  # D: the ped riding the quarry
		for h in host.entity_handles():
			if host.is_ped(h) and h != host.player_handle() and host.ped_vehicle(h) == q:
				_f0_d = h
	return q

var _f0_d := 0  ## D, the Ballas OG franklin0's chases follow

## Tonya1 (Pulling Favors, round 17) from family1's end: Franklin at Michael's house. randomchar_controller offers it
## from family1's pass until flow flag 74 (func 0x2CB: the Strangers and Freaks help AM_H_RCFS on RC 58's blip);
## launcher_Tonya's world point is Lamar's (-14.4, -1472.7) (ambient_leeds.ipl), where it makes Tonya and plays
## tonya_mcs_1 before tonya1 starts (stage static 3334: stage 3 is the shared towing core, 0x277EC).
func _tonya1_queue() -> void:
	if sp.player_pos().distance_to(Vector3(-14.4, -1472.7, 30.5)) > 600.0:  # from Michael's house (family1's end)
		sp.walk_to(Vector3(-700.0, -200.0, 37.0), 8.0).walk_to(Vector3(-250.0, -1000.0, 30.0), 8.0)
	sp.walk_to(Vector3(-14.4, -1455.0, 30.5), 6.0) \
		.wait_until(func(): return not _row("launcher_tonya").is_empty() or not _row("tonya1").is_empty()) \
		.walk_to(Vector3(-15.0, -1469.5, 30.5), 2.0) \
		.wait_until(func(): return not _row("tonya1").is_empty()) \
		.wait_until(func(): return host.cutscene_runtime == null or not host.cutscene_runtime.playing())
	_tonya1_steps()

func _tonya1_steps() -> void:
	var t1 := func() -> int: return _stage("tonya1", 3334)
	# stage 2: to the tow truck at the Davis impound (the blipped vehicle at (401.6, -1633.3)), Tonya in tow
	sp.wait_until(func(): return t1.call() >= 2 or t1.call() < 0) \
		.walk_to(Vector3(150.0, -1560.0, 29.3)).walk_to(Vector3(395.0, -1628.0, 29.3)) \
		.enter_vehicle(func(): return _vehicle_blip) \
		.wait_until(func(): return t1.call() >= 3 or t1.call() < 0)
	# stage 3, the towing core (0x277EC): dispatch's call, then "Go to the abandoned car" (a coordinate blip on San
	# Andreas Avenue, (220.6, -852.1)); the car is blipped once near: the truck is driven to 9 m behind its rear
	var truck := [0]
	sp.wait_until(func():
			truck[0] = host.ped_vehicle(host.player_handle())
			_coord_blip = Vector3.INF
			return truck[0] != 0) \
		.drive_to_by(func(): return _coord_blip if _vehicle_blip == truck[0] else _behind(_vehicle_blip, 9.0), 14.0) \
		.wait_until(func(): return _tow_target() != 0) \
		.drive_to_by(func(): return _behind(_tow_target(), 9.0), 6.0) \
		.wait_until(func(): return _back_up_to(truck[0], _tow_target()))
	# hooked (natives_tow): "tow it to the impound" (the next coordinate blip), then "Release the vehicle in the drop-off
	# zone" (TOW_TUT_04A; the zone's blip): the towed car into it, and "Hold ~INPUT_VEH_HEADLIGHT~ to drop off the vehicle"
	sp.wait_until(func():
			_coord_blip = Vector3.INF
			return true) \
		.drive_to_by(func(): return _coord_blip, 10.0) \
		.wait_until(func(): return _seen_text.has("TOW_TUT_04A") or t1.call() >= 4 or t1.call() < 0) \
		.wait_frames(5) \
		.wait_until(func(): return _slide_towed_to(truck[0], _coord_blip)) \
		.wait_until(func(): return _release_tow(truck[0])) \
		.wait_until(func(): return t1.call() >= 4 or t1.call() < 0)

## family3 (Marriage Counseling, missions round 19) from franklin0's end: the flow offers it with franklin0 after Tonya1
## (flow mission 19, Michael's house; stage static 3119: 0 the intro, then 1..6, 7 the pass). Franklin -> Michael on the
## character wheel (INPUT_CHARACTER_WHEEL held with the wheel stick left, round 16's selector: the stick moves once the
## wheel is up), his timetable arrival scene let end, then to Michael's house (family1's trigger point, the drive's).
func _family3_queue() -> void:
	if host.player_model != "player_zero":
		var k := [0]
		sp.wait_frames(150).wait_until(func():
			k[0] += 1
			if k[0] == 20:
				_axis(13, -1.0)
			if k[0] <= 150:
				host.controls[19] = [true, k[0] == 1, false]
				return false
			host.controls[19] = [false, false, true]
			return true).wait_frames(1).wait_until(func():
				host.controls[19] = [false, false, false]
				return _axis(13, 0.0)) \
			.wait_until(func(): return host.player_model == "player_zero" and host.player_switch.is_empty()) \
			.wait_until(func(): return _row("player_timetable_scene").is_empty() or not _row("family3").is_empty()) \
			.wait_until(func():
				out.store_line("f %d family3: Michael at %s, control %s" % [host.vm.frame, str(sp.player_pos()), str(host.player_control)])
				return true)
	sp.wait_until(func(): return host.player_control or not _row("family3").is_empty())
	if sp.player_pos().distance_to(Vector3(-821.6, 177.0, 71.4)) > 400.0:
		sp.walk_to(Vector3(-835.0, 150.0, 60.0), 8.0)
	# mission_triggerer_A's family3 trigger (0x7FE5C on): the front hall (the angled area (-818.5, 181.3, 70.5)-(-816.1,
	# 175.1, 75.2) width 6 makes the coach's lead-in scene, 0x7FF22), then upstairs to Amanda's bedroom door
	# (-809.7, 177.3, 76.9), where Michael hears them (FAM3_INTLID) and the lead-in plays
	sp.walk_to(Vector3(-821.6, 177.0, 71.4), 3.0).walk_to(Vector3(-816.8, 178.2, 71.4), 2.0).wait_frames(60) \
		.walk_to(Vector3(-812.0, 177.6, 76.9), 2.0).walk_to(Vector3(-809.74, 177.31, 76.94), 1.5) \
		.wait_until(func(): return not _row("family3").is_empty())
	_family3_steps()

## family2 (Daddy's Little Girl) from family3's autosave (missions round 21): the flow's trigger table holds family2
## (mission 18), lester1 (44) and drf1 (54) after family3. family2's trigger shares family1's case in mission_triggerer_A
## (0x4428: 17 / 18): Michael into his front hall; its trigger test (0x81349) is the player within 3.5 m of the mission's
## blip point (g34195[181], the front door inside) with Jimmy made upstairs (0x814CC). Stage static 92 (the main switch at
## 0x36F, stages 0-11).
const F2_TRIGGER := Vector3(-823.21, 180.62, 71.0)
func _family2_queue() -> void:
	sp.wait_frames(120)
	if sp.player_pos().distance_to(Vector3(-821.6, 177.0, 71.4)) > 400.0:
		sp.walk_to(Vector3(-300.0, -300.0, 40.0), 8.0).walk_to(Vector3(-700.0, 0.0, 38.0), 8.0)
	sp.walk_to(Vector3(-835.0, 150.0, 60.0), 8.0).wait_until(func():
			out.store_line("f %d family2: Michael at the house %s, clock %.0f" % [host.vm.frame, str(sp.player_pos()), host.clock_minutes()])
			return true) \
		.walk_to(Vector3(-821.6, 177.0, 71.4), 3.0).walk_to(F2_TRIGGER, 1.5) \
		.wait_until(func(): return not _row("family2").is_empty())
	_family2_steps()

## family2 stage by stage (TEST ONLY: the player's part; filled in as the runs get further).
func _family2_steps() -> void:
	var f2 := func() -> int: return _stage("family2", 92)
	# stage 0: family_2_int (and the time lapse); stage 1 "Go to the bike rental stand" (FM2_BK2BIKE): down to the
	# driveway, into the nearest car with Jimmy, to the stand's blip
	sp.wait_until(func(): return f2.call() >= 1 and host.player_control) \
		.walk_to(Vector3(-812.0, 177.6, 76.9), 2.0).walk_to(Vector3(-816.8, 178.2, 71.4), 2.0) \
		.walk_to(Vector3(-823.0, 178.0, 71.0), 3.0).enter_vehicle(-1).wait_frames(1) \
		.wait_until(func():
			var v: int = host.ped_vehicle(host.player_handle())
			if host.vm.frame % 150 == 0:
				out.store_line("f %d family2: in vehicle %d %s, buddy %s" % [host.vm.frame, v, host.model_name(host.entity_model(v)), str(_buddy_in(v))])
			return _buddy_in(v) or f2.call() != 1) \
		.drive_to_by(func(): return _coord_blip if _coord_blip_frame >= int(_trk.get("family2", {}).get("from", 0)) else Vector3.INF, 14.0)
	# stage 2 (FAM2_HIRE): on foot into the rental stand's angled area (0x299B1: (-1099.8, -1700.7)-(-1111.5, -1684.0),
	# 7.25 wide), then onto one of the stand's bikes (static 137's array; Jimmy takes element static 297)
	sp.wait_until(func(): return f2.call() >= 2 or _row("family2").is_empty()).exit_vehicle().wait_frames(30) \
		.walk_to(Vector3(-1105.6, -1692.3, 4.3), 3.0) \
		.wait_until(func(): return _stage("family2", 292) >= 6 or f2.call() != 2) \
		.walk_to_by(func(): return _gta_of(_f2_bike()) if _f2_bike() != 0 else Vector3.INF, 3.0) \
		.enter_vehicle(func(): return _f2_bike()).wait_frames(30)
	# stage 3 "Race Jimmy to the pier" (FM2_GOTOL): the player rides the cycle path (the stage's angled areas) on Jimmy's
	# line: toward where Jimmy's recording (START_PLAYBACK_RECORDED_VEHICLE_USING_AI) is 2 s ahead of him, or his bike
	# before it starts (TEST ONLY: the player's riding)
	sp.wait_until(func(): return f2.call() >= 3 or _row("family2").is_empty()) \
		.wait_until(func():
			if f2.call() != 3:
				return true
			var jb := _stage("family2", 135)
			var mine: int = host.ped_vehicle(host.player_handle())
			if jb <= 0 or host.entity(jb) == null or mine == 0:
				return false
			var pb: Dictionary = host.entity_state(jb).get("playback", {})
			var to := _gta_of(jb)
			if not pb.is_empty() and pb.get("data") != null:
				var s: Dictionary = (pb.data as VehicleRecording).sample(float(pb.time) / 1000.0 + 2.0)
				to = s["pos"]
			sp._drive_step(to, 9.0, 1.0 / 30.0)
			var r2 := _row("family2")
			if not r2.is_empty() and (host.vm.frame % 300 == 0 or _f2_race_key != "%d %d %d" % [int(host.vm.thread_statics(r2[0])[292]), int(host.vm.thread_statics(r2[0])[291]), int(host.vm.thread_statics(r2[0])[967])]):
				var s2: Array = host.vm.thread_statics(r2[0])
				_f2_race_key = "%d %d %d" % [int(s2[292]), int(s2[291]), int(s2[967])]
				out.store_line("f %d family2 race statics: sub %d, 352 n %d [%s, %s, %s] [%s ...], 948 %s, 971 %s, 291 %d, 967 %d" % [host.vm.frame,
					int(s2[292]), int(s2[352]), str(host.vm.as_float(s2[353])), str(host.vm.as_float(s2[354])), str(host.vm.as_float(s2[355])),
					str(host.vm.as_float(s2[356])), str(host.vm.as_float(s2[948])), str(host.vm.as_float(s2[971])), int(s2[291]), int(s2[967])])
			if host.vm.frame % 150 == 0:
				out.store_line("f %d family2 race: me %s, jimmy %s, playback %s" % [host.vm.frame, str(sp.player_pos()), str(_gta_of(jb)),
					str(pb.get("time", -1))])
			return false)
	# stage 4: the pier's scene; stage 5 "Swim to the yacht" (FM2_YACHT): off the pier's end into the sea (sub 1 waits for
	# IS_ENTITY_IN_WATER, 0x26954), then toward the blipped yacht (TEST ONLY: the swim is a straight walk at sea level)
	sp.wait_until(func(): return f2.call() >= 5 or _row("family2").is_empty()) \
		.wait_until(func(): return host.player_control) \
		.walk_to(Vector3(-1880.0, -1208.0, 13.0), 3.0).walk_to(Vector3(-1895.0, -1212.0, 0.0), 3.0) \
		.wait_until(func(): return _stage("family2", 292) >= 2 or f2.call() != 5) \
		.walk_to_by(func(): return Vector3(_coord_blip.x, _coord_blip.y, 0.0) if f2.call() == 5 else sp.player_pos(), 2.0) 		.walk_to(Vector3(-2020.6, -1034.4, 1.0), 2.0).walk_to(Vector3(-2020.6, -1034.4, 5.9), 1.0) 		.walk_to(Vector3(-2027.0, -1037.5, 5.9), 1.5)
	# sub 3 (0x26A38): aboard (the ladder at the stern, (-2018.0, -1035.1)-(-2023.2, -1033.7), or the deck's angled area)
	# and out of the water; the ladder climb is TEST ONLY (a straight walk up it)
	# stage 6: the yacht's scene; stage 7: the scene leaves Michael on a jet ski by the yacht (static 145's array), after the blipped
	# jet ski (Tracey's) through the canals: to each coordinate blip the stage puts up ("Head for the outlet" ...), on
	# the water (TEST ONLY: a straight run at 14 m/s)
	sp.wait_until(func(): return f2.call() >= 7 or _row("family2").is_empty()) \
		.wait_until(func(): return host.player_control and host.ped_vehicle(host.player_handle()) != 0) \
		.wait_until(func():
			if f2.call() != 7:
				return true
			# sub 1 (0x21BF4): past the outlet the stage puts up no more blips; the chase runs through the canals'
			# sections (0x25538's polygons) on the riders' route. TEST ONLY: the player rides that route (famtwo101,
			# 201, canalsalt001, 301, 401: the riders' recordings end to end) ahead of where he is
			var me2 := Vector2(sp.player_pos().x, sp.player_pos().y)
			if _f2_outlet or (_coord_blip != Vector3.INF and me2.distance_to(Vector2(_coord_blip.x, _coord_blip.y)) < 15.0 \
					and absf(_coord_blip.x + 1797.9) < 5.0 and absf(_coord_blip.y + 982.6) < 5.0):
				_f2_outlet = true
				sp._drive_step(_f2_route_target(sp.player_pos()), 18.0, 1.0 / 30.0)
			elif _coord_blip_frame >= int(_trk.get("family2", {}).get("from", 0)) and _coord_blip != Vector3.INF:
				sp._drive_step(Vector3(_coord_blip.x, _coord_blip.y, 0.3), 14.0, 1.0 / 30.0)
			if host.vm.frame % 150 == 0:
				out.store_line("f %d family2 jet ski: me %s, to %s, sub %d" % [host.vm.frame, str(sp.player_pos()), str(_coord_blip),
					_stage("family2", 292)])
				_f2_chase_log()
			return false)
	# stage 8, to the shore (FM2_DRIVE, func 0x1FA89: the jet ski with Tracey to the blip at static 218) and the
	# stages after it: to each coordinate blip the stage puts up, on the jet ski or in a vehicle at 14 m/s, on foot
	# at a walk (TEST ONLY)
	sp.wait_until(func():
		var st: int = f2.call()
		if st < 8 or _row("family2").is_empty():
			return true
		if host.player_control and _coord_blip_frame >= int(_trk.get("family2", {}).get("from", 0)) and _coord_blip != Vector3.INF:
			var me := sp.player_pos()
			if Vector2(me.x, me.y).distance_to(Vector2(_coord_blip.x, _coord_blip.y)) > 2.0:
				if host.ped_vehicle(host.player_handle()) != 0:
					sp._drive_step(Vector3(_coord_blip.x, _coord_blip.y, maxf(_coord_blip.z, 0.3)), 14.0, 1.0 / 30.0)
				else:
					var d2 := Vector2(_coord_blip.x - me.x, _coord_blip.y - me.y)
					var stp := d2.normalized() * minf(1.6 / 30.0, d2.length())
					sp._set_player(Vector3(me.x + stp.x, me.y + stp.y, me.z))
		if host.vm.frame % 150 == 0:
			out.store_line("f %d family2 stage %d sub %d: me %s in %d, to %s" % [host.vm.frame, st, _stage("family2", 292),
				str(sp.player_pos()), host.ped_vehicle(host.player_handle()), str(_coord_blip)])
		return false)
	sp.wait_until(func():
		if host.vm.frame % 300 == 0:
			out.store_line("f %d family2: stage %d sub %d at %s, control %s, cutscene %s" % [host.vm.frame, f2.call(),
				_stage("family2", 292), str(sp.player_pos()), str(host.player_control),
				str(host.cutscene_runtime != null and host.cutscene_runtime.playing())])
			var r := _row("family2")
			if not r.is_empty():
				var st: Array = host.vm.thread_statics(r[0])
				var bikes := []
				for i in int(st[137]):
					var h := int(st[138 + i])
					bikes.push_back("%d %s" % [h, host.model_name(host.entity_model(h)) if host.entity(h) != null else "-"])
				out.store_line("f %d family2: bikes %s jimmy's %d, 134 %d, 135 %d, player in %d, jimmy (126) in %d at %s" % [host.vm.frame,
					str(bikes), int(st[297]), int(st[134]), int(st[135]), host.ped_vehicle(host.player_handle()),
					host.ped_vehicle(int(st[126])), str(_gta_of(int(st[126])))])
		return _row("family2").is_empty())

## lester1 (Friend Request) from family2's autosave (missions round 22): the flow's trigger table holds lester1 (44)
## and drf1 (54) after family2. mission_triggerer_A's lester1 test (0x7B13F) is the player within 2.375 m of Lester's
## front door (1274.50, -1720.74, 53.68) or inside his house's interior; the lead-in (LESTER_1A_ENTER_LESTERS_HOUSE)
## then launches the mission. Stage static 2940 (main switch 0x341, stages 0-10). TEST ONLY: the trip across town is a
## straight walk at 20 m/s (no car); the stages follow each coordinate blip the mission puts up.
const L1_DOOR := Vector3(1274.50, -1720.74, 54.68)  # a ped's origin, 1 m over the step (the at-coord box is 1 m tall)
## then, once Lester has answered the knock (LES1A_INTL1), in through the door: the lead-in's angled area
## (1273.80, -1717.00, 53.77)-(1272.21, -1713.68, 56.39), 6.75 wide, launches lester1
const L1_HALL := Vector3(1273.0, -1715.4, 54.8)
func _lester1_queue() -> void:
	sp.wait_frames(120).walk_to(Vector3(L1_DOOR.x - 30.0, L1_DOOR.y - 25.0, 54.0), 20.0) \
		.wait_until(func():
			out.store_line("f %d lester1: Michael by Lester's house %s, clock %.0f" % [host.vm.frame, str(sp.player_pos()), host.clock_minutes()])
			return true) \
		.walk_to(L1_DOOR, 2.0).wait_frames(450) \
		.walk_to(L1_HALL, 1.5) \
		.wait_until(func(): return not _row("lester1").is_empty())
	_follow_blips("lester1", 2940, 2941)

## drf1 (Dr Friedlander's first session) after lester1: the trigger by the therapist's office (TEST ONLY as above).
var _drf1_wait := 0
var _fdec_k := 0
func _drf1_queue() -> void:
	# round 23: Dr Friedlander's office, the coordinate blip the flow puts up (-1877.82, -440.65, 45.05) once the feed
	# offers the session (the harness's latest blip was other: Michael's house). TEST ONLY: a straight walk at 20 m/s,
	# then the blip's point on foot
	# round 25: that blip (sprite 66, blip_controller at f ~6150) is not the session's. The therapist's is blip_controller's
	# sprite 205 at (-1904.34, -559.38, 10.80), put up at f ~320, and it is mission_triggerer_A's drf1 point (0x843B:
	# g34195[93] through 0x7413, within 2.75 m): standing on the old point the trigger's VDIST2 failed every frame
	sp.wait_until(func(): return _coord_blips.values().any(func(p): return Vector2(p.x + 1904.34, p.y + 559.38).length() < 3.0)) \
		.walk_to(Vector3(-1895.0, -552.0, 11.8), 20.0).walk_to(Vector3(-1904.34, -559.38, 11.8), 1.5) \
		.wait_until(func():  # on the point until the session starts (at most 9000 frames: a trigger not yet active)
			_drf1_wait += 1
			# round 25: after lester1 a family member's call asks for a choice (comms_controller's AM_H_FDEC: "help or
			# not", CELLPHONE_SELECT / CELLPHONE_CANCEL); answered "no" as a player may (TEST ONLY), then on to the session
			if _seen_text.has("AM_H_FDEC") and _fdec_k < 3:
				host.controls[177] = [[true, true, false], [false, false, true], [false, false, false]][_fdec_k]
				if _fdec_k == 0:
					out.store_line("f %d drf1: AM_H_FDEC answered with CELLPHONE_CANCEL" % host.vm.frame)
				_fdec_k += 1
			# round 26: the session's trigger skips while the flow's leave-the-area flag g96446[54] is set (set when the
			# family call held the triggers with Michael in its 20 m; --drf1-stay=1 keeps the round-25 behaviour)
			return not _row("drf1").is_empty() or _drf1_wait > 9000 or (_arg("drf1-stay", "") == "" and _trigger_blocked(54) != 0 and _row("cellphone_flashhand").is_empty()))
	_leave_and_return(54, Vector3(-1904.34, -559.38, 10.80), func(): return not _row("drf1").is_empty())
	_follow_blips("drf1", 77)

## Missions round 28: the jewel heist's planning board, then its preps. After jewelry_setup1 the flow waits on the board
## (strand 20, command 1208, type da19fb1f: heist 0's board display): heist_ctrl_jewel plays the planning cutscene
## (jh_1_mcs_4) once Michael is on foot by the board in the factory ((705.30, -963.59, 30.56), VDIST2 0xDF97), then
## the board (HEIST_JEWELLERY): the approach and the crew, driven by _board_tick. Then Lester's call and the preps'
## triggers (flow 1237: AM_H_PREP1A, prep 87 jewelry_prep1a; prep 88 jewelry_prep2a, the BZ gas). TEST ONLY: out of
## the car, a straight walk to the board.
const JEWEL_BOARD := Vector3(705.63, -965.70, 31.39)
const JP1A_POINT := Vector3(139.64, -3093.05, 5.90)   # blip_controller's prep blip (Bugstars' depot, Elysian Island)

func _trigger_offered(mission: int) -> bool:
	for i in 8:
		if gv.call(99394 + 1 + i * 17) == 1 and gv.call(99394 + 1 + i * 17 + 5) == mission:
			return true
	return false

func _jp1a_queue() -> void:
	sp.wait_until(func():
		if host.ped_vehicle(host.player_handle()) != 0 and host.player_control:
			sp._driver.current = null
			_left_vehicle_frame = host.vm.frame
			out.store_line("f %d jewel board: out of the car" % host.vm.frame)
		return host.ped_vehicle(host.player_handle()) == 0) \
		.walk_to(JEWEL_BOARD, 1.5) \
		.wait_until(func():   # the board (its cutscene, the choices: _board_tick), then Lester's call
			if host.vm.frame % 600 == 0:
				out.store_line("f %d jewel board: waiting for the preps (triggers 87 %s 88 %s)" % [host.vm.frame, str(_trigger_offered(87)), str(_trigger_offered(88))])
			if not _row("cellphone_flashhand").is_empty() and host.vm.frame % 45 == 0:
				host.controls[SELECT] = [true, true, false]
			return _trigger_offered(87) or not _row("jewelry_prep1a").is_empty()) \
		.walk_to(Vector3(JP1A_POINT.x - 20.0, JP1A_POINT.y + 10.0, JP1A_POINT.z), 20.0) \
		.walk_to(JP1A_POINT, 1.5) \
		.wait_until(func(): return not _row("jewelry_prep1a").is_empty() or _ended.has("jewelry_prep1a"))
	_follow_blips("jewelry_prep1a", 669)

## jewelry_prep2a (the BZ gas): mission_triggerer_A drives the gas truck along a waypoint recording and moves the
## trigger's blip with it (SET_BLIP_COORDS each frame); the mission starts when Michael intercepts it. TEST ONLY: a
## straight move after the moving blip (20 m/s far off, on foot near), as a player drives up to the truck
var _moving_blips := {}   ## blip handle -> [GTA position, frame of its last move]
func _jp2a_queue() -> void:
	sp.wait_until(func():
		var f: int = host.vm.frame
		var best := -1
		var bf := -1
		for h in _moving_blips:
			if int(_moving_blips[h][1]) > bf:
				bf = int(_moving_blips[h][1])
				best = h
		if best >= 0 and host.player_control and _trigger_offered(88):
			var tp: Vector3 = _moving_blips[best][0]
			var me := sp.player_pos()
			var d := Vector2(tp.x - me.x, tp.y - me.y)
			if d.length() > 6.0:
				var stp := d.normalized() * minf((20.0 if d.length() > 40.0 else 4.0) / 30.0, d.length() - 5.0)
				sp._set_player(Vector3(me.x + stp.x, me.y + stp.y, tp.z + 1.0))
		if f % 600 == 0:
			out.store_line("f %d jewelry_prep2a: waiting for its trigger (88 %s), moving blips %s, me %s" % [f, str(_trigger_offered(88)),
				str(_moving_blips.values()).left(160), str(sp.player_pos())])
		return not _row("jewelry_prep2a").is_empty())
	_follow_blips("jewelry_prep2a", 111)

## The Jewel Store Job (jewelry_heist): after the preps the flow launches it at the factory itself (no trigger to
## walk to; from jp2a_end it starts within the first frames). Its stages (static 2402) are followed as the others'
var _jh_gas_thrown := false
var _jh_gas_cleared := false
var _entity_blips := {}   # blip handle -> [script, entity]
var _t1_leg := 0
var _t1_buddies: Array = []
var _t2_door := -1
var _t2_clock_set := false
var _ch2_last_events := ""
var _ch2_pour_i := -1

var _ch2_pour_started := false
var _ch2_trail: Array = []
var _ch2_shot_fire := 0
var _ch2_pour_dir := 1
var _ch2_poured_at := -1
const PETROL_TRAIL := preload("res://scripts/script_vm/petrol_trail.gd")
const SCRIPT_PROJECTILES := preload("res://scripts/script_vm/script_projectiles.gd")
var _t3_planted: Array = []   ## trevor3: the bomb spots (static 1669) the harness has put a bomb on (TEST ONLY)
var _t3_spot := -1
var _t3_car := 0   ## trevor3: the car Trevor and Wade came in (TEST ONLY)
var _t3_bombs: Array = []   ## trevor3: the harness's bombs not yet detonated (GTA positions, TEST ONLY)
const SCRIPT_EXPLOSIONS := preload("res://scripts/script_vm/script_explosions.gd")
var _c1_companions: Array = []
var _jh_case_at := Vector3.INF   # the last case start point jewelry_heist asked about (IS_ENTITY_AT_COORD, 0.75 m)
var _jh_case_frame := -1
var _jh_case_log := -1
func _jh_queue() -> void:
	sp.wait_until(func(): return not _row("jewelry_heist").is_empty() or _ended.has("jewelry_heist"))
	_follow_blips("jewelry_heist", 2402)

## Trevor Philips Industries (chinese1, round 29): after trevor1 the flow offers mission 12 (strand 4, Trevor's); its
## trigger is mission_triggerer_B's point at the Yellow Jack (1985.31, 3052.95, 46.22) (the VDIST2 test seen from the
## trailer). Stage static 307. TEST ONLY: a straight walk there as Trevor, a car's pace far out, then the blips
func _ch1_queue() -> void:
	sp.wait_until(func():
		if not _row("chinese1").is_empty() or _ended.has("chinese1"):
			return true
		if not host.player_control:
			return false
		var me := sp.player_pos()
		var to := Vector3(1989.27, 3052.86, 47.4)   # (through the door: the lead-in starts in the angled area (1988.71, 3051.99)-(1989.82, 3053.72), 3.5 wide, 0x914AC, past the door locate at (1990.9, 3054.3, 47.5))
		var d := Vector2(to.x - me.x, to.y - me.y)
		if d.length() < 0.15:
			if host.vm.frame % 600 == 0:
				out.store_line("f %d chinese1 wait at the Yellow Jack: %s at %s" % [host.vm.frame, host.player_model, str(me)])
			return false
		var stp := d.normalized() * minf((14.0 if d.length() > 60.0 else 1.6) / 30.0, d.length())
		sp._set_player(Vector3(me.x + stp.x, me.y + stp.y, to.z))
		return false)
	_follow_blips("chinese1", 307)

## Nervous Ron (trevor2, round 29): after chinese1 the flow's strand 31 offers mission 63; its trigger is
## mission_triggerer_B's point at Trevor's trailer (1973.54, 3815.58, 32.44) (the VDIST2 test; it then needs the waypoint
## route t2leadin and safe@trevor@ig_8, both exported in round 29). Stage static 5892.
## TEST ONLY: a straight walk there as Trevor, a car's pace far out, then the blips
func _t2_queue() -> void:
	sp.wait_until(func():
		if not _row("trevor2").is_empty() or _ended.has("trevor2"):
			return true
		if not host.player_control:
			return false
		var me := sp.player_pos()
		var to := Vector3(1974.4, 3814.2, 33.4)   # (in the lead-in's angled area (1971.32, 3812.47)-(1977.03, 3815.69), 3.0 wide, by Ron)
		var d := Vector2(to.x - me.x, to.y - me.y)
		# --clock-min=N (TEST ONLY): 40 m from the trailer the clock goes to N minutes after midnight, as a player who
		# waits for the mission's hours (its window is 00:00-02:00 and its stage 3 fails after 04:59, SJC_F_TOOLATE; the
		# triggerer's time-lapse is not reached on the lead-in launch headless; set at load, the player was never placed;
		# round 30: before the lead-in's area, which launches the mission before the walk ends)
		if d.length() < 40.0 and _arg("clock-min", "") != "" and not _t2_clock_set:
			_t2_clock_set = true
			host.set_clock(int(_arg("clock-min", "0")) / 60, int(_arg("clock-min", "0")) % 60, 0)
			out.store_line("f %d trevor2: the clock to %s min (TEST ONLY)" % [host.vm.frame, _arg("clock-min", "0")])
		if d.length() < 0.15:
			if host.vm.frame % 600 == 0:
				out.store_line("f %d trevor2 wait at the trailer: %s at %s" % [host.vm.frame, host.player_model, str(me)])
			return false
		var stp := d.normalized() * minf((14.0 if d.length() > 60.0 else 1.6) / 30.0, d.length())
		sp._set_player(Vector3(me.x + stp.x, me.y + stp.y, to.z))
		return false)
	_follow_blips("trevor2", 5892)

## Crystal Maze (chinese2, round 31): after trevor2 the flow offers mission 13 (strand 4, Trevor's); its trigger is
## mission_triggerer_B's point at the Yellow Jack (1989.18, 3053.0, 46.22), as chinese1's. Its stage is static 2528
## (func 0x1F242 sets it, 0x18712 steps it); its events run from the per-index array static 2532 (6 words each: id,
## active, sub-state), logged by _ch2_events. TEST ONLY: a straight walk there as Trevor, a car's pace far out, then the blips
func _ch2_queue() -> void:
	sp.wait_until(func():
		if not _row("chinese2").is_empty() or _ended.has("chinese2"):
			return true
		if not host.player_control:
			return false
		var me := sp.player_pos()
		var to := Vector3(1989.27, 3052.86, 47.4)
		var d := Vector2(to.x - me.x, to.y - me.y)
		if d.length() < 0.15:
			if host.vm.frame % 600 == 0:
				out.store_line("f %d chinese2 wait at the Yellow Jack: %s at %s" % [host.vm.frame, host.player_model, str(me)])
			return false
		var stp := d.normalized() * minf((14.0 if d.length() > 60.0 else 1.6) / 30.0, d.length())
		sp._set_player(Vector3(me.x + stp.x, me.y + stp.y, to.z))
		return false)
	_follow_blips("chinese2", 2528)

## Friends Reunited (trevor3, round 32): after chinese2 the flow offers mission 64; its trigger is mission_triggerer_B's
## point at Trevor's trailer ((1972.96, 3812.08, 32.84), the lead-in's at (1972.98, 3814.10, 33.90)). Its stage is
## static 1052 (the switch at func 0xCD0B; 0x4AE62 sets it). TEST ONLY: a straight walk there as Trevor, a car's pace
## far out, then the blips
func _t3_queue() -> void:
	sp.wait_until(func():
		if not _row("trevor3").is_empty() or _ended.has("trevor3"):
			return true
		if not host.player_control:
			return false
		var me := sp.player_pos()
		var to := Vector3(1972.98, 3814.1, 33.9)
		var d := Vector2(to.x - me.x, to.y - me.y)
		if d.length() < 0.15:
			if host.vm.frame % 600 == 0:
				out.store_line("f %d trevor3 wait at the trailer: %s at %s" % [host.vm.frame, host.player_model, str(me)])
			return false
		var stp := d.normalized() * minf((14.0 if d.length() > 60.0 else 1.6) / 30.0, d.length())
		sp._set_player(Vector3(me.x + stp.x, me.y + stp.y, to.z))
		return false)
	_follow_blips("trevor3", 1052)

## chinese2's active events (static 2532: count, then 6 words each, [0] id, [1] active, [2] sub-state), as "id:sub" pairs
func _ch2_events() -> String:
	var r := _row("chinese2")
	if r.is_empty():
		return ""
	var st: Array = host.vm.thread_statics(r[0])
	var parts: PackedStringArray = []
	for i in int(st[2532]):
		var b := 2533 + i * 6
		if int(st[b + 1]) == 1:
			parts.append("%d:%d" % [int(st[b]), int(st[b + 2])])
	return " ".join(parts)

## trevor2's scope focus (TEST ONLY): the nearest live ped the stage has blipped other than Ron ("Take out the biker":
## the enemies' red blips), else Ron (static 5564)
func _t2_scope_target() -> int:
	var ron := _stage("trevor2", 5564)
	var me := sp.player_pos()
	var best := 0
	var bd := 500.0
	for bh in _entity_blips:
		var eb: Array = _entity_blips[bh]
		var h := int(eb[1])
		# (a blipped vehicle with a live driver other than Ron, the player's own excepted: its driver; the chase cars
		# after the plane, stage 6)
		if eb[0] == "trevor2" and host.entity_kind(h) == "vehicle" and h != host.ped_vehicle(host.player_handle()):
			for hs in host._state:
				var es: Dictionary = host._state[hs]
				if int(es.get("vehicle", 0)) == h and int(es.get("seat", -2)) == -1 and int(hs) != ron and host.is_ped(int(hs)):
					h = int(hs)
		if eb[0] != "trevor2" or h == ron or not host.is_ped(h) or host.combat.is_dead(h) or host.entity(h) == null:
			continue
		var g: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(h)))
		var d := Vector3(g[0], g[1], g[2]).distance_to(me)
		if d < bd:
			bd = d
			best = h
	# ("Take out the biker", SJC_ENEM*: the biker trevor2 creates near Ron, 290 in the logged run, carries no entity
	# blip of ours: the nearest live script ped within 150 m of Ron while such a text is up)
	if best == 0 and ron != 0 and host.entity(ron) != null:
		var recent := false
		for lb in _seen_text:
			if String(lb).begins_with("SJC_ENEM") and host.vm.frame - int(_seen_text[lb]) < 3000:
				recent = true
		if recent:
			var rp := NativesWorld.gpos(host.entity(ron))
			var bd2 := 150.0
			for hs in host._state:
				var h2 := int(hs)
				if h2 == ron or h2 == host.player_handle() or not host.is_ped(h2) or host.combat.is_dead(h2) or host.entity(h2) == null:
					continue
				var d2 := NativesWorld.gpos(host.entity(h2)).distance_to(rp)
				if d2 < bd2:
					bd2 = d2
					best = h2
	return best if best != 0 else ron

## Ortega's trailer (trevor1 static 6582, a vehicle: 0x862C3 tests it in the river's area)
func _t1_trailer() -> int:
	var h := _stage("trevor1", 6582)
	return h if h > 0 and host.entity(h) != null else 0

## Mr. Philips (trevor1, round 28): after The Jewel Store Job the flow offers Trevor (stage static 6264, sub 6554); the
## trigger's blips are followed as for the others (a first pass: what it waits on is read from the run)
func _t1_queue() -> void:
	# (Trevor is not on the wheel yet: strand 31 makes him available only after trevor1, flow commands 1726-1728 /
	# 1737-1740. mission_triggerer_A's point for 62 is Michael's house (-817.86, 177.65, 71.23) unless the player is
	# Trevor (his trailer), 0x5877.) TEST ONLY: a straight walk there, a car's pace far out
	sp.wait_until(func():
		if host.vm.frame % 600 == 0:
			out.store_line("f %d trevor1 wait: %s at %s, control %s" % [host.vm.frame, host.player_model, str(sp.player_pos()), str(host.player_control)])
		return host.player_control or not _row("trevor1").is_empty())
	# (as Michael: the wheel to the left, as family3's switch; TEST ONLY)
	if _row("trevor1").is_empty() and host.player_model != "player_zero":
		var k := [0]
		sp.wait_frames(150).wait_until(func():
			k[0] += 1
			if k[0] == 20:
				_axis(13, -1.0)
			if k[0] <= 150:
				host.controls[19] = [true, k[0] == 1, false]
				return false
			host.controls[19] = [false, false, true]
			return true).wait_frames(1).wait_until(func():
				host.controls[19] = [false, false, false]
				return _axis(13, 0.0)) \
			.wait_until(func(): return (host.player_model == "player_zero" and host.player_switch.is_empty()) or not _row("trevor1").is_empty()) \
			.wait_until(func(): return _row("player_timetable_scene").is_empty() or not _row("trevor1").is_empty()) \
			.wait_until(func():
				out.store_line("f %d trevor1: Michael at %s, control %s" % [host.vm.frame, str(sp.player_pos()), str(host.player_control)])
				return host.player_control or not _row("trevor1").is_empty())
	# (stepped only while trevor1 has not started: its trigger can fire during the switch's own scene)
	sp.wait_until(func():
		if not _row("trevor1").is_empty() or _ended.has("trevor1"):
			return true
		if not host.player_control:
			return false
		var me := sp.player_pos()
		# (up the drive from (-835, 150) to the door, as the run that set it off walked: it fired at about (-821, 172))
		var to := Vector3(-835.0, 150.0, 71.23) if _t1_leg == 0 else Vector3(-817.86, 177.65, 71.23)
		var d := Vector2(to.x - me.x, to.y - me.y)
		if d.length() < 1.0:
			_t1_leg = 1 - _t1_leg   # (to and fro until it starts)
			return false
		var stp := d.normalized() * minf((14.0 if d.length() > 60.0 else 1.6) / 30.0, d.length())
		sp._set_player(Vector3(me.x + stp.x, me.y + stp.y, to.z))
		return false)
	sp.wait_until(func():
		if host.vm.frame % 600 == 0:
			out.store_line("f %d trevor1 wait at the house: %s at %s" % [host.vm.frame, host.player_model, str(sp.player_pos())])
		return not _row("trevor1").is_empty() or _ended.has("trevor1"))
	_follow_blips("trevor1", 6264, 6554)

## Missions round 26: jewelry_setup1 (Casing the Jewel Store) after lester1. The flow's blip for it is blip_controller's
## sprite 77 (Lester) at Lester's garment factory (710.13, -964.12, 29.40), up ~1500 frames after lester1_end loads;
## the mission is Michael's, 09:00-17:00 (flow table). TEST ONLY: a straight walk at 20 m/s, then the point on foot.
const JS1_POINT := Vector3(710.13, -964.12, 29.40)
const JS1_DOOR := Vector3(717.50, -964.70, 30.40)
const JS1_LAUNCH := Vector3(710.62, -964.28, 30.40)
var _js1_door := 0
var _js1_in_store := 0
const JS1_STORE_IN := Vector3(-625.15, -231.1, 38.06)   # round 27: the counter, inside the angled area (-625.78, -230.24)-(-624.56, -231.98), 2.75 wide, that starts the scene with the saleswoman (0x7D0B7: static 570)
var _js1_wait := 0
var _own_last_blip := {}   # script -> [its last own coordinate blip, frame] (round 27)
const MICHAEL_WARDROBE := Vector3(-811.90, 175.22, 76.73)   # main 0xC1AB5 case 0: wardrobe_sp within 20 m
func _js1_queue() -> void:
	if _arg("wardrobe-probe", "") != "":   # diagnostics: Michael's wardrobe first, the context control when asked
		var k := [0]
		sp.wait_frames(int(_arg("wardrobe-wait", "60"))).walk_to(MICHAEL_WARDROBE, 4.0).wait_until(func():
			k[0] += 1
			for c in [51, 201, 187, 202]:
				host.controls[c] = [false, false, host.controls.get(c, [false])[0]]
			var f_now: int = host.vm.frame
			if f_now % 30 == 0 and f_now - _help_frame < 5:
				host.controls[51] = [true, true, false]
				out.store_line("f %d wardrobe: context for %s (%s)" % [f_now, _help_label, _txt(_help_label)])
			var seq: Array = Array(_arg("wardrobe-probe", "").split(",", false))
			for s in seq:   # F:CTL taps, F frames after the arrival (TEST ONLY)
				if s.contains(":") and k[0] == int(s.get_slice(":", 0)):
					host.controls[int(s.get_slice(":", 1))] = [true, true, false]
					out.store_line("f %d wardrobe: tap %s" % [f_now, s])
			if f_now % 150 == 0:
				out.store_line("f %d wardrobe: threads wardrobe_sp %s, items %s, me %s, components %s" % [f_now, str(not _row("wardrobe_sp").is_empty()), str([3, 4, 6].map(func(c): return _item_of(c))),
					str(sp.player_pos()), str(host.entity_state(host.player_handle()).get("components", {}))])
			return k[0] > 1500)
	sp.wait_until(func():
		_fdec_answer()
		return _coord_blips.values().any(func(p): return Vector2(p.x - JS1_POINT.x, p.y - JS1_POINT.y).length() < 3.0)) \
		.walk_to(Vector3(JS1_POINT.x - 8.0, JS1_POINT.y - 6.0, JS1_POINT.z + 1.0), 20.0) \
		.walk_to(Vector3(JS1_POINT.x, JS1_POINT.y, JS1_POINT.z + 1.0), 1.5) \
		.wait_until(func():
			_fdec_answer()
			_js1_wait += 1
			if _js1_wait % 300 == 0:
				out.store_line("f %d jewelry_setup1: on the point %s, clock %.0f, left-area flag %d radius %.1f, suited %s" % [host.vm.frame,
					str(sp.player_pos()), host.clock_minutes(), _trigger_blocked(86), _trigger_block_radius(86), str(_js1_suited())])
			return _js1_trigger_tick())
	_follow_blips("jewelry_setup1", 80)

## TEST ONLY: on jewelry_setup1's trigger until the mission runs, doing what the trigger asks as a player would:
## out of the area and back when the flow's leave-the-area flag is set (_leave_and_return), and to Michael's wardrobe
## for a suit when the lead-in says JH1_SUIT ("Get changed into a smart outfit at your wardrobe or a high-end clothes
## shop"): wardrobe_sp's own menu, Suits > Full Suits > the first suit, accepted, the menu left; then back.
var _js1_state := "on_point"
var _js1_at := 0
func _js1_trigger_tick() -> bool:
	if not _row("jewelry_setup1").is_empty():
		return true
	var f: int = host.vm.frame
	var me := sp.player_pos()
	match _js1_state:
		"on_point":
			if _trigger_blocked(86) != 0:
				_js1_state = "leave"
				out.store_line("f %d jewelry_setup1: the leave-the-area flag is set (radius %.1f)" % [f, _trigger_block_radius(86)])
			elif _seen_text.has("JH1_SUIT") and not _js1_suited() and host.player_control:
				_js1_state = "to_wardrobe"
				out.store_line("f %d jewelry_setup1: JH1_SUIT, items %s: to the wardrobe" % [f, str([3, 4, 6].map(func(c): return _item_of(c)))])
			elif _js1_suited() and host.player_control and _js1_door < 2:
				# suited: in by the factory's door. mission_triggerer_A 0x7810C sets static 1503 once the suited player
				# stands at (717.5, -964.7, 29.4) (+-4 m) in the door's angled area ((719.32, -964.72)-(715.99, -964.72),
				# 2.75 wide); the launch callback 0x792A4 then wants 1508 (suited), 1503 and 1500 (Lester's lead-in
				# scene) and the player in the angled area (710.60, -965.16)-(710.63, -963.39), 2 wide, by the blip.
				# TEST ONLY: a walk through the door, then onto the blip
				if _js1_door == 0 and _step_toward(JS1_DOOR, 1.6):
					_js1_door = 1
					out.store_line("f %d jewelry_setup1: at the door, static 1503 %d 1500 %d" % [f, _stage("mission_triggerer_a", 1503), _stage("mission_triggerer_a", 1500)])
				elif _js1_door == 1 and _stage("mission_triggerer_a", 1503) == 1 and _step_toward(JS1_LAUNCH, 1.6):
					_js1_door = 2
		"leave":
			var r: float = maxf(_trigger_block_radius(86), 5.0) + 10.0
			var away := Vector2(me.x - JS1_POINT.x, me.y - JS1_POINT.y)
			if away.length() < 0.5:
				away = Vector2(1, 0)
			if _trigger_blocked(86) == 0 and away.length() >= r:
				_js1_state = "back"
			else:
				var stp := away.normalized() * 14.0 / 30.0
				sp._set_player(Vector3(me.x + stp.x, me.y + stp.y, JS1_POINT.z + 1.0))
		"to_wardrobe":
			if _step_toward(MICHAEL_WARDROBE, 40.0):
				_js1_state = "wardrobe"
				_js1_at = f
		"wardrobe":
			if _wardrobe_suit_tick(f - _js1_at):
				_js1_state = "back"
				out.store_line("f %d jewelry_setup1: dressed, items %s" % [f, str([3, 4, 6].map(func(c): return _item_of(c)))])
		"back":
			if _step_toward(Vector3(JS1_POINT.x, JS1_POINT.y, JS1_POINT.z + 1.0), 40.0):
				_js1_state = "on_point"
	return false

## One frame's straight move toward p (GTA) at speed m/s (TEST ONLY); true once there
func _step_toward(p: Vector3, speed: float) -> bool:
	var me := sp.player_pos()
	var d := Vector2(p.x - me.x, p.y - me.y)
	if d.length() < 0.3:
		return true
	var v := speed if d.length() > 30.0 else 1.6   # (a car's pace far away: the wardrobe trip crosses town before 17:00)
	var stp := d.normalized() * minf(v / 30.0, d.length())
	sp._set_player(Vector3(me.x + stp.x, me.y + stp.y, p.z))
	return false

## TEST ONLY: wardrobe_sp's menu to a full suit, as a player presses it. The menu is the script's own (ScriptDraw: the
## title text CLOTHING / SUITS / FULL SUITS, the highlighted row in dark text). Context (51) opens it once the phone is
## away (the wardrobe refuses while cellphone_flashhand runs, 0x66349); FRONTEND_DOWN (187) / ACCEPT (201) / CANCEL (202).
func _wardrobe_suit_tick(k: int) -> bool:
	for c in [51, 201, 187, 202]:
		host.controls[c] = [false, false, host.controls.get(c, [false])[0]]
	var f: int = host.vm.frame
	var sd := ScriptDraw.of(host)
	var cmds: Array = sd.current(f) if sd != null else []
	var stage := ScriptDrawStage.new()
	stage.host = host
	var title := ""
	var hl := ""
	for cmd in cmds:
		if cmd["k"] != "text":
			continue
		var t := String(stage.text_of(cmd))
		if t in ["CLOTHING", "SUITS", "FULL SUITS"]:
			title = t
		var col: Color = cmd.get("c", Color.WHITE)
		if col.r < 0.2 and col.a > 0.5:
			hl = t
	stage.free()
	if k % 150 == 0:
		out.store_line("f %d wardrobe: menu '%s' highlighted '%s', items %s, wardrobe_sp %s, phone %s" % [f, title, hl,
			str([3, 4, 6].map(func(c): return _item_of(c))), str(not _row("wardrobe_sp").is_empty()), str(not _row("cellphone_flashhand").is_empty())])
	if k % 20 != 0:
		return false
	if title == "":
		if _js1_suited():
			return true   # dressed and the menu closed
		if _row("cellphone_flashhand").is_empty() and not _row("wardrobe_sp").is_empty():
			host.controls[51] = [true, true, false]
		return false
	var press := 202
	if not _js1_suited():
		if title == "CLOTHING":
			press = 201 if hl == "Suits" else 187
		elif title == "SUITS":
			press = 201 if hl == "Full Suits" else 187
		elif title == "FULL SUITS":
			press = 201
	elif title == "FULL SUITS" and not _wardrobe_accepted:
		press = 201   # the previewed suit kept
		_wardrobe_accepted = true
	host.controls[press] = [true, true, false]
	out.store_line("f %d wardrobe: '%s' at '%s': %d" % [f, title, hl, press])
	return false
var _wardrobe_accepted := false

## The flow's "leave the area" flag (missions round 26): g96446[mission] (2 a mission: the flag, the radius).
## mission_triggerer_A sets it (0x1433-0x147F) for a mission with flag bit 13 (g93249[m].f_15) when the player stands
## within a quarter of the trigger's radius (slot f_10.f_2) while triggers are held (the triggerer's own timer
## f_109 ahead of the game timer, or the character's comms state 5: a call in progress); a flagged mission skips its
## trigger (0x14BB -> 0x1F8E) until flow_controller (0xA6B3F) sees the player farther than the stored radius and clears it.
func _trigger_blocked(m: int) -> int:
	return gv.call(96446 + 1 + m * 2)

func _trigger_block_radius(m: int) -> float:
	return host.vm.as_float(host.vm.global_raw(96446 + 1 + m * 2 + 1))

## TEST ONLY: the player walks out past the flag's radius and back onto the point, as a player who arrived while the
## call held the triggers would have to (the flow clears the flag once the player is out of the radius)
func _leave_and_return(m: int, point: Vector3, done: Callable) -> void:
	sp.wait_until(func():
		if done.call() or _trigger_blocked(m) == 0:
			return true
		var r: float = maxf(_trigger_block_radius(m), 5.0) + 10.0
		var me := sp.player_pos()
		var away := Vector2(me.x - point.x, me.y - point.y)
		if away.length() < 0.5:
			away = Vector2(1, 0)
		if away.length() < r:
			var stp := away.normalized() * 14.0 / 30.0
			sp._set_player(Vector3(me.x + stp.x, me.y + stp.y, point.z + 1.0))
		if host.vm.frame % 60 == 0:
			out.store_line("f %d leaving the trigger area of mission %d (radius %.1f): at %.1f m" % [host.vm.frame, m, r - 10.0, away.length()])
		return false) \
		.walk_to(Vector3(point.x, point.y, point.z + 1.0), 14.0) \
		.wait_until(func():
			if host.vm.frame % 300 == 0:
				out.store_line("f %d back on the trigger of mission %d, flag %d" % [host.vm.frame, m, _trigger_blocked(m)])
			return done.call())

## The story scripts' item number of the player's current drawable / texture of component c (ClothesItems)
func _item_of(c: int) -> int:
	var ph := host.player_handle()
	var cur: Array = host.entity_state(ph).get("components", {}).get(c, [0, 0, 0])
	return ClothesItems.item_index(host, ph, c, int(cur[0]), int(cur[1]))

## jewelry_setup1's "smart outfit" (mission_triggerer_A 0x5E41, Michael's item numbers): torso 0-15, 135-168 or 174;
## legs 0-15 or 93; feet as the function lists them (the first ranges: 0-7, 18, 39-70 ...; the harness only reads it)
## Missions round 27: jewelry_setup1's glasses targets (0x7F734: invisible prop_bowling_ball objects, one tracked point
## each), by the static that a photo of any one of the group sets (0x7E2E7): 462 the store's cameras? (4), 463 (3), 468 (2)
const JS1_TARGETS := {
	462: [Vector3(-627.55, -229.44, 40.12), Vector3(-627.45, -240.00, 40.13), Vector3(-622.47, -236.34, 40.14), Vector3(-620.29, -224.16, 40.13)],
	463: [Vector3(-625.02, -237.87, 40.85), Vector3(-616.78, -233.16, 40.95), Vector3(-622.70, -224.99, 40.96)],
	468: [Vector3(-629.40, -230.44, 38.41), Vector3(-620.20, -223.78, 38.41)],
}
var _js1_sign := Vector2(1.0, 1.0)   # stick -> cam turn signs, learned from the cam's own response
var _js1_last := {}                  # the last step: {err, stick, f}
var _js1_shot_f := 0
var _js1_off_f := 0

## TEST ONLY: jewelry_setup1 stage 3 through the glasses (HELP1: FRONTEND_ACCEPT takes a photo, the right stick looks,
## INPUT_CONTEXT puts them away). As a player would: look at a target of each group still missing, take the photo once
## it is centred, and put the glasses away once the mission has all three (its 477 line done). The script cam's
## response to the stick decides the stick's sign (flipped when the error grows while pushing)
func _js1_glasses_tick(f: int, st: int) -> bool:
	var s := "jewelry_setup1"
	host.controls[201] = [false, false, host.controls.get(201, [false])[0]]
	host.controls[24] = [false, false, host.controls.get(24, [false])[0]]
	host.controls[51] = [false, false, host.controls.get(51, [false])[0]]
	var gc := host._rendering_cam()
	if gc.is_empty():
		return false
	var cp := Vector3(float(gc.pos[0]), float(gc.pos[1]), float(gc.pos[2]))
	var target := Vector3.INF
	var group := 0
	# stage 5 (the roof): the vent the mission blipped, its first object (static array 211), until 607 says it is in
	if st == 5:
		var vent: Node3D = host.entity(_stage(s, 212))
		if vent != null and _stage(s, 607) == 0:
			var vg: Array = NativesWorld.to_gta(NativesWorld.gpos(vent))
			target = Vector3(vg[0], vg[1], vg[2])
			group = 607
		elif _stage(s, 465) == 1 and f - _js1_off_f > 45:
			host.controls[51] = [true, true, false]
			_js1_off_f = f
			out.store_line("f %d jewelry_setup1 stage 5 glasses: the vent is in, context to take them off" % f)
			return true
		if target == Vector3.INF:
			return true
	for g in ([] if st == 5 else [462, 463, 468]):
		if _stage(s, g) == 1:
			continue
		var best := INF
		for p in JS1_TARGETS[g]:
			if cp.distance_to(p) < best:
				best = cp.distance_to(p)
				target = p
		group = g
		break
	if target == Vector3.INF:
		_axis(220, 0.0)
		_axis(221, 0.0)
		# all three photographed: once the mission's comment (477) is in, the glasses come off (context)
		if _stage(s, 477) == 1 and _stage(s, 465) == 1 and f - _js1_off_f > 45:
			host.controls[51] = [true, true, false]
			_js1_off_f = f
			out.store_line("f %d jewelry_setup1 stage %d glasses: all targets in, context to take them off" % [f, st])
		return true
	var d := target - cp
	var want_h := rad_to_deg(atan2(-d.x, d.y))
	var want_p := rad_to_deg(atan2(d.z, Vector2(d.x, d.y).length()))
	var eh := wrapf(want_h - float(gc.rot[2]), -180.0, 180.0)
	var ep := want_p - float(gc.rot[0])
	var err := Vector2(eh, ep)
	# every 10 frames: the error against the last check's, while that stick was held
	if _js1_last.is_empty() or f - int(_js1_last.f) >= 10 or f < int(_js1_last.f):
		if not _js1_last.is_empty() and f - int(_js1_last.f) < 30:
			var le: Vector2 = _js1_last.err
			var ls: Vector2 = _js1_last.stick
			# no improvement while pushing (also at the pitch clamp, -50 / 50): the other way
			if absf(ls.x) > 0.05 and absf(err.x) >= absf(le.x) - 0.05:
				_js1_sign.x = -_js1_sign.x
			if absf(ls.y) > 0.05 and absf(err.y) >= absf(le.y) - 0.05:
				_js1_sign.y = -_js1_sign.y
		var stick := Vector2(clampf(eh / 60.0, -0.5, 0.5) * _js1_sign.x, clampf(ep / 60.0, -0.5, 0.5) * _js1_sign.y)
		if absf(eh) < 1.5:
			stick.x = 0.0
		if absf(ep) < 1.5:
			stick.y = 0.0
		_axis(220, stick.x)
		_axis(221, stick.y)
		_js1_last = {"err": err, "stick": stick, "f": f}
	if absf(eh) < 3.0 and absf(ep) < 3.0 and f - _js1_shot_f > 40:
		host.controls[201] = [true, true, false]
		host.controls[24] = [true, true, false]   # the photo control is INPUT_ATTACK when 0xAE231F549813BBDF (the keyboard selector, answered 1 by the chain plan) reads true (0x7B074)
		_js1_shot_f = f
		out.store_line("f %d jewelry_setup1 stage %d glasses: photo of %d's target %s, cam %s rot %s fov %s" % [f, st, group, str(target), str(cp), str(gc.rot), str(gc.get("fov", -1))])
	if f % 150 == 0:
		var t0: Node3D = host.entity(_stage(s, 165))   # the first target object (static array 164)
		out.store_line("f %d jewelry_setup1 glasses: target object %d at %s, on screen %s, cams %s" % [f, _stage(s, 165),
			str(NativesWorld.to_gta(NativesWorld.gpos(t0)) if t0 != null else []), str(host.on_screen(_stage(s, 165))), str(host.cams).left(400)])
		out.store_line("f %d jewelry_setup1 stage %d glasses: cam %s rot %s to %d %s, err %s, signs %s, statics 462 %d 463 %d 468 %d 477 %d 465 %d 470 %d" % [f, st, str(cp), str(gc.rot), group, str(target), str(err), str(_js1_sign),
			_stage(s, 462), _stage(s, 463), _stage(s, 468), _stage(s, 477), _stage(s, 465), _stage(s, 470)])
	return true

func _js1_suited() -> bool:
	var t := _item_of(3)
	var l := _item_of(4)
	return (t >= 0 and t <= 15 or t >= 135 and t <= 168 or t == 174) and (l >= 0 and l <= 15 or l == 93)

## --trigger-watch=1 (missions round 26): the flow's mission trigger slots (g99394: count, entries of 17; f_5 the
## mission, f_8 the characters, f_10.f_1 the state bits) logged on every change, with the clock
var _tw_prev := {}
var _gw_prev := {}
func _trigger_watch(f: int) -> void:
	for i in 8:
		var row := []
		for j in 17:
			row.append(gv.call(99394 + 1 + i * 17 + j))
		if row[5] >= 0:   # the mission's leave-the-area flag and radius (g96446)
			row.append(_trigger_blocked(row[5]))
			row.append(snappedf(_trigger_block_radius(row[5]), 0.1))
		var key := str(row)
		if _tw_prev.get(i, "") != key:
			_tw_prev[i] = key
			out.store_line("f %d trigger slot %d (clock %.0f, timer %d): %s" % [f, i, host.clock_minutes(), host.vm.time_ms, key])

## After lester1 a family member's call asks for a choice (comms_controller's AM_H_FDEC); answered "no" once, as a
## player may (TEST ONLY; round 25 did this in the drf1 queue only)
func _fdec_answer() -> void:
	if _seen_text.has("AM_H_FDEC") and _fdec_k < 3:
		host.controls[177] = [[true, true, false], [false, false, true], [false, false, false]][_fdec_k]
		if _fdec_k == 0:
			out.store_line("f %d AM_H_FDEC answered with CELLPHONE_CANCEL" % host.vm.frame)
		_fdec_k += 1

## A mission's stages by its coordinate blips (TEST ONLY): to each one the mission puts up, in a vehicle at 14 m/s or
## on foot at a walk, logging the stage every 150 frames; ends with the thread.
func _follow_blips(script: String, idx: int, sub_idx := -1) -> void:
	sp.wait_until(func():
		if _row(script).is_empty() and _ended.has(script):
			return true
		var st := _stage(script, idx)
		# lester1 stage 1 sub 7: the outfit, bought in the clothes store's own menu (TEST ONLY driver below)
		if script == "lester1" and st == 1 and _stage(script, 2941) == 7:
			_clothes_shop_tick({3: range(70, 76), 4: range(41, 45)})
			return false
		# lester1 stage 4: the Lifeinvader computer (desktop_pc, run by the bridge with --movies=1)
		if script == "lester1" and st == 4 and _desktop_tick():
			return false
		# lester1 stage 8 (Michael on his sofa watching the launch on TV, the detonator in his phone): the sofa's state
		# machine (0xDC9F, the anim state in static 3059) takes the phone out when the stick is pushed sideways
		# (SCRIPT_LEFT_AXIS_X 218 past 64 of 127, 0xEEC1: stage 8 sub 1) and the detonation is a context prompt
		# (0xEB8C(129): context_controller's intention 129). TEST ONLY: the stick sideways, then the context control
		if script == "lester1" and st == 8 and _stage(script, 2941) >= 1:
			var f8: int = host.vm.frame
			var ph8 := f8 % 90
			_axis(218, 1.0 if ph8 < 15 and _stage(script, 2941) == 1 else 0.0)
			# then the detonator: a call to the "Detonate bomb" contact (the sofa's 0xEB8C(129): g8817, the contact being
			# called): the phone up (INPUT_PHONE), the contacts app (the home screen's slot 4, as prologue1's call), the
			# contact's slot as the phone scripts listed it, select (TEST ONLY, the phone stand-in answers the selections)
			if _stage(script, 2941) >= 4 and _stage(script, 3063) == 0:
				_l1_phone_tick(f8)
			if f8 % 150 == 0:
				out.store_line("f %d lester1 stage 8 sub %d: sofa state %d, player anim %s, last help %s at %d, 3062 %d 3063 %d, 584 %d 588 %d 589 %d 625 %d" % [f8,
					_stage(script, 2941), _stage(script, 3059), str(host.entity_state(host.player_handle()).get("anim", [])),
					_help_label, _help_frame, _stage(script, 3062), _stage(script, 3063), _stage(script, 584), _stage(script, 588),
					_stage(script, 589), _stage(script, 625)])
		# lester1 stage 10 (Michael on his sofa after the detonation, in his looping wait idle): the player gets up by
		# moving the stick (the mission reads INPUT_MOVE_LR / _UD, 30 / 31, 0x50B) - TEST ONLY, as a player would
		if script == "lester1" and st == 10:
			_axis(31, -1.0 if host.vm.frame % 60 < 30 else 0.0)
			if host.vm.frame % 150 == 0:
				out.store_line("f %d lester1 stage 10 sub %d: player anim %s phase %s, statics 3056 %d 627 %d" % [host.vm.frame,
					_stage(script, 2941), str(host.entity_state(host.player_handle()).get("anim", [])),
					str(host.entity_state(host.player_handle()).get("anim_t", -1)), _stage(script, 3056), _stage(script, 627)])
		# lester1 stage 5 ("Rig the prototype", the case blipped on the desk): the rigging cutscene starts once the player
		# stands in the angled area in front of the desk ((-1053.83, -234.70)-(-1057.15, -234.35), 1 m wide, 0x1E22E)
		if script == "lester1" and st == 5 and host.player_control:
			var me5 := sp.player_pos()
			var d5 := Vector2(-1055.49 - me5.x, -234.53 - me5.y)
			if d5.length() > 0.2:
				var s5 := d5.normalized() * minf(1.6 / 30.0, d5.length())
				sp._set_player(Vector3(me5.x + s5.x, me5.y + s5.y, 44.6))
			return false
		# a help text asking for the context control (~INPUT_CONTEXT~: "Press E to ..."): answered, as a player would (TEST ONLY)
		var f_now: int = host.vm.frame
		host.controls[51] = [false, false, host.controls.get(51, [false])[0]]
		# round 32: trevor3 stage 2 ("Go to the trailer park", TRV3_1), with Wade (static 1088's ped 10, 10 words each): the mission fails
		# TRV3_F05 once Wade is 100 m from Trevor (0x40795). TEST ONLY: the nearest vehicle walked to and entered (within
		# 2.5 m, as chinese1's car), then held until Wade sits in it; the general drive follows
		if script == "trevor3" and st >= 5 and f_now % 30 == 0 and _arg("t3-debug", "") != "":
			var wd := _stage(script, 1088 + 1 + 100)
			var wst: Dictionary = host.entity_state(wd)
			out.store_line("f %d trevor3 debug: Wade move %s group %s react %s seq %s tasks %s" % [f_now, str(wst.get("move", {}).get("target", "-")),
				str(wst.get("group", "-")), str(wst.get("react", wst.get("event", "-"))).left(120), str(wst.get("sequence", "-")).left(80), str(wst.get("tasks", "-")).left(200)])
			out.store_line("f %d trevor3 debug stage %d: me %s in %d, Wade %d at %s in %d dead %s, car %d at %s" % [f_now, st, str(sp.player_pos()),
				host.ped_vehicle(host.player_handle()), wd, str(NativesWorld.to_gta(NativesWorld.gpos(host.entity(wd)))) if host.entity(wd) != null else "-",
				host.ped_vehicle(wd), str(host.combat.is_dead(wd)), _t3_car, str(NativesWorld.to_gta(NativesWorld.gpos(host.entity(_t3_car)))) if host.entity(_t3_car) != null else "-"])
		# (stages 7-9, "Go to Los Santos" (TRV3_9) after the bombs: the same, back to the car with Wade, who follows the
		# player on foot; the general follow went on foot at a car's pace and left him, TRV3_F05)
		# (stage 9 at Floyd's building, "Follow Wade" (TRV3_20): Wade runs ahead once Trevor is out of the car. TEST
		# ONLY: off the car, the player walks after Wade, to 0.8 m of him)
		if script == "trevor3" and st == 9 and host.player_control and _seen_text.has("TRV3_20"):
			var wade9 := _stage(script, 1088 + 1 + 100)
			var mine9: int = host.ped_vehicle(host.player_handle())
			if mine9 != 0:
				host.entity_state(mine9)["speed"] = 0.0
				sp._driver.current = null
				out.store_line("f %d trevor3 stage 9: off the vehicle %d, after Wade (TEST ONLY)" % [f_now, mine9])
				return false
			if host.entity(wade9) != null:
				var gw9: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(wade9)))
				var me9t := sp.player_pos()
				var d9t := Vector2(float(gw9[0]) - me9t.x, float(gw9[1]) - me9t.y)
				# (up to his side at the door: the stage ends once Trevor stands in the door's angled area, event 44,
				# (-1150.03, -1521.47)-(-1148.17, -1524.17), 2.44 m wide, 0x4A155, or after the landing's conversation)
				if d9t.length() > 0.8:
					var s9t := d9t.normalized() * minf(3.0 / 30.0, d9t.length() - 0.8)
					NativesWorld.set_gyaw(host.player, atan2(-d9t.x, d9t.y))
					sp._set_player(Vector3(me9t.x + s9t.x, me9t.y + s9t.y, float(gw9[2]) + 1.0))
				if f_now % 150 == 0:
					out.store_line("f %d trevor3 stage 9: after Wade at %s, me %s; Wade move %s tasks %s anim %s, 1052 sub %d" % [f_now, str(gw9), str(me9t),
						str(host.entity_state(wade9).get("move", "-")).left(300), str(host.entity_state(wade9).get("tasks", "-")).left(300),
						str(host.entity_state(wade9).get("anim", "-")).left(200), _stage(script, 1053)])
			return false
		# (not on foot at Floyd's building, where the mission itself takes Trevor out of the car, 0x13EF7)
		var at_floyds := script == "trevor3" and st == 9 and host.ped_vehicle(host.player_handle()) == 0 \
			and Vector2(sp.player_pos().x + 1154.89, sp.player_pos().y + 1521.29).length() < 40.0
		if script == "trevor3" and (st == 2 or (st >= 7 and st <= 9)) and host.player_control and not at_floyds:
			var wade2 := _stage(script, 1088 + 1 + 10 * 10)   # (static 1088: count, then 10 words per ped, the handle first)
			var me2t := sp.player_pos()
			var mine2t: int = host.ped_vehicle(host.player_handle())
			if mine2t == 0:
				var vb2 := 0
				var vd2 := INF
				for hv2 in host._state:
					if host.entity_kind(int(hv2)) == "vehicle" and host.entity(int(hv2)) != null:
						var gv2: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(int(hv2))))
						var dv2 := Vector2(gv2[0] - me2t.x, gv2[1] - me2t.y).length()
						if (dv2 < vd2 and dv2 < 80.0 and _t3_car == 0) or int(hv2) == _t3_car:   # (the car he came in, once he has one)
							vd2 = dv2
							vb2 = int(hv2)
							if int(hv2) == _t3_car:
								break
				if vb2 != 0:
					var gb2: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(vb2)))
					if vd2 > 2.5:
						var dd2 := Vector2(gb2[0] - me2t.x, gb2[1] - me2t.y)
						var ss2 := dd2.normalized() * minf(1.6 / 30.0, dd2.length())
						sp._set_player(Vector3(me2t.x + ss2.x, me2t.y + ss2.y, float(gb2[2]) + 1.0))
					else:
						sp._driver.current = host.entity(vb2)
						out.store_line("f %d trevor3 stage 2: into the vehicle %d (TEST ONLY)" % [f_now, vb2])
				if f_now % 150 == 0:
					out.store_line("f %d trevor3 stage 2: on foot, the nearest vehicle %d at %.1f m, Wade %d in %d" % [f_now, vb2, vd2, wade2,
						host.ped_vehicle(wade2) if wade2 != 0 else -1])
				return false
			_t3_car = mine2t
			if wade2 != 0 and host.entity(wade2) != null and host.ped_vehicle(wade2) != mine2t:
				host.entity_state(mine2t)["speed"] = 0.0
				if f_now % 150 == 0:
					out.store_line("f %d trevor3 stage 2: in %d, waiting for Wade %d (in %d)" % [f_now, mine2t, wade2, host.ped_vehicle(wade2)])
				return false
		# round 32: trevor3 stage 4 ("Plant the sticky bombs on the trailers", TRV3_3): the bomb spots are static 1669
		# (count, then 17 words each: [0] state, [7] an array of the area's two ends (count, then x y z each), [14] its
		# width, [16] the spot's blip). A spot counts once a player-owned WEAPON_STICKYBOMB lies in its angled area
		# (0x11B42: IS_PROJECTILE_TYPE_IN_ANGLED_AREA), and its blip goes. TEST ONLY: off the car, the player walks to the
		# nearest blipped spot's middle and his bomb is put there (ScriptProjectiles, as a bomb thrown onto the trailer)
		if script == "trevor3" and st == 4 and host.player_control:
			var mine4t: int = host.ped_vehicle(host.player_handle())
			if mine4t != 0:
				host.entity_state(mine4t)["speed"] = 0.0
				sp._driver.current = null
				out.store_line("f %d trevor3 stage 4: off the vehicle %d (TEST ONLY)" % [f_now, mine4t])
				return false
			var s4t: Array = host.vm.thread_statics(_row(script)[0])
			var me4t := sp.player_pos()
			var best4t := Vector3.INF
			var states4t := []
			for si in int(s4t[1669]):
				var b4t := 1670 + si * 17
				states4t.append("%d%s" % [int(s4t[b4t]), "b" if host.blips.has(int(s4t[b4t + 16])) else ""])
				if not host.blips.has(int(s4t[b4t + 16])):
					continue
				var a4t := Vector3(host.vm.as_float(s4t[b4t + 8]), host.vm.as_float(s4t[b4t + 9]), host.vm.as_float(s4t[b4t + 10]))
				var c4t := Vector3(host.vm.as_float(s4t[b4t + 11]), host.vm.as_float(s4t[b4t + 12]), host.vm.as_float(s4t[b4t + 13]))
				var m4t := (a4t + c4t) * 0.5
				if _t3_planted.has(si):
					continue
				if best4t == Vector3.INF or m4t.distance_to(me4t) < best4t.distance_to(me4t):
					best4t = m4t
					_t3_spot = si
			if f_now % 150 == 0:
				var wade4t := int(s4t[1088 + 1 + 100])
				out.store_line("f %d trevor3 stage 4: spots %s, planted %s, me %s, Wade %d at %s in %d" % [f_now, str(states4t), str(_t3_planted), str(me4t),
					wade4t, str(NativesWorld.to_gta(NativesWorld.gpos(host.entity(wade4t)))) if host.entity(wade4t) != null else "-", host.ped_vehicle(wade4t)])
			if best4t != Vector3.INF:
				var d4t := Vector2(best4t.x - me4t.x, best4t.y - me4t.y)
				if d4t.length() > 1.5:
					var st4t := d4t.normalized() * minf(1.6 / 30.0, d4t.length())
					sp._set_player(Vector3(me4t.x + st4t.x, me4t.y + st4t.y, best4t.z))
				else:
					SCRIPT_PROJECTILES.add_entry(YscVm.joaat("weapon_stickybomb"), best4t, true)
					_t3_planted.append(_t3_spot)
					_t3_bombs.append(best4t)
					out.store_line("f %d trevor3 stage 4: a sticky bomb on spot %d at %s (TEST ONLY)" % [f_now, _t3_spot, str(best4t)])
			elif _seen_text.has("TRV3_4"):
				# ("Trigger the sticky bombs with INPUT_DETONATE": 0x499C7 waits on its just-press, without the weapon
				# wheel. TEST ONLY: the detonate pressed, as the rig's detonate does (ScriptControls.detonate_pulse), and the
				# harness's bombs go off as the rig's would: an explosion each (ScriptExplosions), the bombs gone)
				_tap(47, 90)
				if f_now % 90 == 0 and not _t3_bombs.is_empty():
					for bp in _t3_bombs:
						SCRIPT_EXPLOSIONS.add(SCRIPT_EXPLOSIONS.type_of("STICKYBOMB"), bp)
					out.store_line("f %d trevor3 stage 4: detonated, %d bombs (TEST ONLY)" % [f_now, _t3_bombs.size()])
					_t3_bombs.clear()
					SCRIPT_PROJECTILES.clear()
			return false
		# round 31: chinese2's events (static 2532) logged as they change
		if script == "chinese2":
			var ev2 := _ch2_events() + " sub %d" % _stage(script, 2529)
			if f_now % 150 == 0 and _arg("ch2-debug", "") != "" and st >= 7:
				var sg: Array = host.vm.thread_statics(_row(script)[0])
				var met := []
				for gi in int(sg[3137]):
					if int(sg[3138 + gi * 8 + 1]) == 1 and int(sg[3138 + gi * 8 + 2]) == 1:
						met.append(int(sg[3138 + gi * 8]))
				var poured := 0
				for ti in int(sg[461]):
					poured += 1 if int(sg[462 + ti * 5 + 4]) != 0 else 0
				out.store_line("f %d chinese2 debug: goals met %s, trail poured %d, 454 %d 297 %d 2663 %d 2665 %d, scene 13 id %d state %d (of %d)" % [f_now, str(met),
					poured, int(sg[454]), int(sg[297]), int(sg[2663]), int(sg[2665]), int(sg[2935 + 13 * 10]), int(sg[2935 + 13 * 10 + 6]), int(sg[2934])])
				out.store_line("f %d chinese2 debug: dialogue g23023 %d, conversation %s line %d of %d, last text %s at %d" % [f_now, gv.call(23023),
					host.conversation.state, host.conversation.line, host.conversation.lines.size(), _help_label, _help_frame])
				var blipped := 0
				for ti in int(sg[461]):
					blipped += 1 if host.blips.has(int(sg[462 + ti * 5 + 3])) else 0
				out.store_line("f %d chinese2 debug: pour 282 %d 278 %d 280 %d 284 %d 285 %d 286 %d 288 %d at (%.2f, %.2f, %.2f), %d points blipped, attack %s disabled %s, shooting %s, weapon %d, wobj %d" % [f_now,
					int(sg[282]), int(sg[278]), int(sg[280]), int(sg[284]), int(sg[285]), int(sg[286]), int(sg[288]), host.vm.as_float(sg[291]),
					host.vm.as_float(sg[292]), host.vm.as_float(sg[293]), blipped, str(host.control_state(24, 0)), str(host.disabled_controls.has(24)),
					str(preload("res://scripts/script_vm/natives/natives_fire.gd").shooting(host, host.player_handle())),
					int(host.entity_state(host.player_handle()).get("weapon", 0)), int(host.entity_state(host.player_handle()).get("weapon_object", 0))])
			if f_now % 150 == 0 and _arg("ch2-debug", "") != "":
				out.store_line("f %d chinese2 debug: sub %d 2657 %d 2896 %d 2899 %d 2658 %d" % [f_now, _stage(script, 2529), _stage(script, 2657),
					_stage(script, 2896), _stage(script, 2899), _stage(script, 2658)])
			if ev2 != _ch2_last_events:
				_ch2_last_events = ev2
				out.store_line("f %d chinese2 stage %d events %s" % [f_now, st, ev2])
		# round 26: jewelry_setup1's glasses camera (HELP1: take a photo FRONTEND_ACCEPT, look, exit with context): the
		# camera turned with the right stick (SCRIPT_RIGHT_AXIS_X 220) a sweep at a time and a photo taken every second
		# (TEST ONLY: a player looking round the store and snapping what the glasses show)
		if script == "jewelry_setup1" and st in [3, 5] and (_help_label in ["HELP1", "HELP1_KM"] or _stage(script, 465) == 1) and host.script_cams_rendering:
			if _js1_glasses_tick(f_now, st):
				return false
		# (round 28: help texts are seen by their type now; jewelry_setup1's glasses prompt in the store, HELP2, waits until
		# the counter scene, 464, as round 27 played it: put on at the door, the photos came before the saleswoman)
		var js1_wait := script == "jewelry_setup1" and st == 3 and _stage(script, 464) == 0
		if not js1_wait and f_now - _help_frame < 5 and f_now % 30 == 0 and _txt(_help_label).contains("INPUT_CONTEXT"):
			host.controls[51] = [true, true, false]
			out.store_line("f %d context pressed for %s" % [f_now, _help_label])
		# round 26: jewelry_setup1 stage 3 (GOTO_STORE: the car parked by the store, (-659.0, -270.9, 35.0), then on foot to
		# Vangelico's door): out of the car once parked, as the player would (TEST ONLY)
		if script == "jewelry_setup1" and st == 3 and host.ped_vehicle(host.player_handle()) != 0:
			var mp := sp.player_pos()
			# the parking locate is IS_ENTITY_AT_COORD(player, (-659.0, -270.9, 34.97), 2.5 x 2.5 x 2, in a vehicle) (0x7C5E7):
			# out only once the mission has blipped the store's door (GOTO_STORE; leaving the car before that brings
			# GOTO_CAR3 back, 0x7C888)
			var store_blipped := _script_blips.values().any(func(e): return e[0] == "jewelry_setup1" and Vector2(e[1].x + 631.4, e[1].y + 237.4).length() < 3.0)
			if Vector2(mp.x + 659.0, mp.y + 270.9).length() < 3.0 and store_blipped:
				sp._driver.current = null
				_left_vehicle_frame = f_now
				out.store_line("f %d jewelry_setup1 stage 3: out of the car by the store" % f_now)
				return false
		# round 27: jewelry_setup1 stage 5 (the construction site behind the store, then its scaffold and the roofs to the
		# store's vents): on foot from the site's gate (-593.59, -292.35, 40.69) (0x78AC2: within 4.5 m, the car left);
		# the scaffold's top (0x78CC7) must be reached above z 49 on foot (TEST ONLY: the walk is a straight move)
		if script == "jewelry_setup1" and st == 5 and host.ped_vehicle(host.player_handle()) != 0:
			var m5 := sp.player_pos()
			if Vector2(m5.x + 593.59, m5.y + 292.35).length() < 20.0:
				sp._driver.current = null
				_left_vehicle_frame = f_now
				out.store_line("f %d jewelry_setup1 stage 5: out of the car at the construction site" % f_now)
				return false
		# round 28: The Jewel Store Job stage 3 (smart approach, 0xA378D) sub 0 (static 2490): the crew gets into its
		# vehicles once the player's buddy (crew ped 0) has come out to the factory's yard point (static 1685, (717.17,
		# -965.04, 29.43), 4 x 4 x 3 m, 0xA3C44); the player walks there with him first, as the game's lead-out (TEST ONLY)
		if script == "jewelry_heist" and st == 3 and _stage(script, 2490) == 0 and host.player_control:
			if host.ped_vehicle(host.player_handle()) != 0:
				sp._driver.current = null
				_left_vehicle_frame = f_now
			_step_toward(Vector3(717.17, -965.04, 30.43), 1.6)
			if f_now % 150 == 0:
				out.store_line("f %d jewelry_heist stage 3 sub 0: to the yard point with the crew, me %s" % [f_now, str(sp.player_pos())])
			return false
		# round 28: The Jewel Store Job stage 4 on the roof: the BZ gas into the vent (0xA1838: WEAPON_BZGAS within 1 m of
		# (-622.43, -233.65, 58.41)). TEST ONLY: the player's throw is a projectile put at the vent (ScriptProjectiles), as
		# a player selects the gas on the wheel and throws it in, once the mission has asked for it (JH_GRENHELP1)
		if script == "jewelry_heist" and f_now % (15 if st == 7 else 150) == 0:
			var sj: Array = host.vm.thread_statics(_row(script)[0])
			out.store_line("f %d jewelry_heist fail reason (static 1545) %d, cases smashed %d, smash state 2491 %d (2434 %d), scene 2636 %d, phases 2671 %.3f 2672 %.3f 2673 %.3f, prop 2619 %d model 2668 %d; sub 2490 %d, 2575 %d, 2542 %d, player %d in %d" % [
				f_now, int(sj[1545]), int(sj[2488]), int(sj[2491]), int(sj[2434]), int(sj[2636]), host.vm.as_float(sj[2671]),
				host.vm.as_float(sj[2672]), host.vm.as_float(sj[2673]), int(sj[2619]), int(sj[2668]), int(sj[2490]), int(sj[2575]),
				int(sj[2542]), host.player_handle(), host.ped_vehicle(host.player_handle())])
		# round 28: stage 7, the cases (static 2483: the next of static array 1781's cases, 30 slots each, its origin
		# first): a smash starts from the smash clip's start point (GET_ANIM_INITIAL_OFFSET_POSITION from the case's
		# origin and rotation, within 0.75 m, 0x997AB), on foot, heading towards the case (135 degrees) on INPUT_CONTEXT
		# without INPUT_AIM (the keyboard's prompt, 0x99909). TEST ONLY: the player stepped onto the point the mission
		# itself tests, turned to the case, and the context tap
		if script == "jewelry_heist" and st == 7 and host.player_control and _jh_case_at != Vector3.INF \
				and host.vm.frame - _jh_case_frame < 3 and host.ped_vehicle(host.player_handle()) == 0:
			var stt: Array = host.vm.thread_statics(_row(script)[0])
			var ci := int(stt[2483])
			var cbase := 1781 + 1 + ci * 30
			var cpos := Vector3(host.vm.as_float(stt[cbase]), host.vm.as_float(stt[cbase + 1]), host.vm.as_float(stt[cbase + 2]))
			var me7 := sp.player_pos()
			var d7 := Vector2(_jh_case_at.x - me7.x, _jh_case_at.y - me7.y)
			# (a smashed case, slot 24, stays the mission's pick until another unsmashed one is nearer, 0x9A4CA: the
			# player walks on towards the nearest unsmashed one)
			if int(stt[cbase + 24]) != 0:
				var best := Vector3.INF
				for i in 20:
					var b := 1781 + 1 + i * 30
					var o := Vector3(host.vm.as_float(stt[b]), host.vm.as_float(stt[b + 1]), host.vm.as_float(stt[b + 2]))
					if int(stt[b + 24]) == 0 and (best == Vector3.INF or o.distance_to(me7) < best.distance_to(me7)):
						best = o
				# (every case smashed, or the take at its 3,300,000 (static 2486): out by the door, the angled area
				# (-630.15, -238.30)-(-631.64, -236.04), 1 m wide, 0x99F24; past 30 s on TIMERA the cops come: stage 16)
				if best == Vector3.INF or int(stt[2486]) >= 3300000:
					best = Vector3(-630.90, -237.17, 38.1)
					if Vector2(best.x - me7.x, best.y - me7.y).length() < 0.2:
						return false
				d7 = Vector2(best.x - me7.x, best.y - me7.y)
				var sb := d7.normalized() * minf(1.6 / 30.0, d7.length())
				sp._set_player(Vector3(me7.x + sb.x, me7.y + sb.y, me7.z))   # (the root, as player_pos reads it)
			elif d7.length() > 0.3:
				var s7 := d7.normalized() * minf(1.6 / 30.0, d7.length())
				sp._set_player(Vector3(me7.x + s7.x, me7.y + s7.y, _jh_case_at.z))  # (the clip's start: the ped root)
			else:
				var dc := Vector2(cpos.x - me7.x, cpos.y - me7.y)
				NativesWorld.set_gyaw(host.player, atan2(-dc.x, dc.y))
				_tap(51, 20)
			if f_now - _jh_case_log >= 150:
				_jh_case_log = f_now
				out.store_line("f %d jewelry_heist stage 7: case %d (smashed %d) at %s, start point %s, me %s, smashed by the player %d" % [f_now,
					ci, int(stt[cbase + 24]), str(cpos), str(_jh_case_at), str(me7), int(stt[2488])])
			return false
		# round 28: stages 9-11, the getaway on the bikes (Franklin behind the crew, "You are losing the crew" past the
		# mission's distance): TEST ONLY, the player's bike driven straight after the nearest blipped crew member, 8 m back
		# round 28 (TEST ONLY): the seated player rides along with a vehicle on a recording (headless, the host out of the
		# tree, nothing carries the player node with it; The Jewel Store Job's storm-drain jump plays the player's bike on
		# jhuber722 and waits for the player in the channel)
		var pveh: int = host.ped_vehicle(host.player_handle())
		if pveh != 0 and host.entity_state(pveh).has("playback") and host.entity(pveh) != null:
			var vg: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(pveh)))
			sp._set_player(Vector3(vg[0], vg[1], float(vg[2]) + 0.5))
		# round 29: trevor2 stage 2 ("Go to Ammu-Nation"): gunclub_shop bars the player who is still in a vehicle once he
		# is near the shop (bit 1 of the shop's flags, SJC_FAILSHOP2, the mission's fail 15: seen at 28 m); the general
		# drive took the ATV to the blip at the door. The mission then fails a player more than 20 m from the door
		# (1699.38, 3752.18) when it asks for the scope (fail 20, SJC_FAILSHOP3). TEST ONLY: 32 m out the car stops and the
		# player gets off, then runs (5 m/s) to the door's locate (1698.34, 3753.31, 33.71), 0.1 m
		if script == "trevor2" and st == 2 and host.player_control and (_t2_door < 0 or f_now - _t2_door <= 300):   # (then the general follow: back onto the ATV)
			var me2t := sp.player_pos()
			var door := Vector3(1698.34, 3753.31, 33.71)
			var d2t := Vector2(door.x - me2t.x, door.y - me2t.y)
			if d2t.length() < 32.0:
				var mine2t: int = host.ped_vehicle(host.player_handle())
				if mine2t != 0:
					host.entity_state(mine2t)["speed"] = 0.0
					sp._driver.current = null
					out.store_line("f %d trevor2 stage 2: off the vehicle %d at %.1f m from Ammu-Nation" % [f_now, mine2t, d2t.length()])
				elif d2t.length() > 0.03:
					var s2t := d2t.normalized() * minf(5.0 / 30.0, d2t.length())
					sp._set_player(Vector3(me2t.x + s2t.x, me2t.y + s2t.y, door.z))
				else:
					# (the shop itself is our Ammu-Nation, scripts/combat, not driven headless: TEST ONLY, 10 s at the door,
					# the purchase as the stage asks for it, the sniper rifle with its advanced scope and suppressor, given
					# straight into the player's script weapons; Melvin's "take whatever you want": free)
					if _t2_door < 0:
						_t2_door = f_now
					elif f_now - _t2_door == 300:
						var pst: Dictionary = host.entity_state(host.player_handle())
						var sniper := YscVm.wrap32(YscVm.joaat("weapon_sniperrifle"))
						pst.get_or_add("weapons", {})[sniper] = int(pst.get("weapons", {}).get(sniper, 0)) + 30
						pst.get_or_add("weapon_components", {})[sniper] = [YscVm.wrap32(-1135289737), YscVm.wrap32(-1489156508)]
						pst["weapon"] = sniper   # (in hand: the tower's stage 3 waits for the sniper rifle as the current weapon)
						out.store_line("f %d trevor2 stage 2: the sniper rifle, scope and suppressor (Ammu-Nation, TEST ONLY)" % f_now)
				return false
		# round 29: trevor2 stage 2 after the shop, "Climb to the top of the water tower": the stage waits for the player on
		# foot at the locate (1574.84, 3363.78, 47.63), 0.1 m (the tower's top; the climb area (1572.10, 3363.19)-
		# (1577.56, 3363.07), IS_PLAYER_CLIMBING). The general drive took the ATV up to the point. TEST ONLY: within 8 m
		# the player gets off and goes straight (ladder not modelled) to the locate
		if script == "trevor2" and (st == 2 or st == 3) and host.player_control and _t2_door >= 0 and f_now - _t2_door > 300:   # (stage 3: held there, nothing under him headless)
			var me2w := sp.player_pos()
			var top := Vector3(1574.84, 3363.78, 47.63)
			if Vector2(top.x - me2w.x, top.y - me2w.y).length() < 8.0:
				var mine2w: int = host.ped_vehicle(host.player_handle())
				if mine2w != 0:
					host.entity_state(mine2w)["speed"] = 0.0
					sp._driver.current = null
					out.store_line("f %d trevor2 stage 2: off the vehicle %d at the water tower" % [f_now, mine2w])
				elif me2w.distance_to(top) > 0.03:
					var dw := top - me2w
					var sw := dw.normalized() * minf(1.6 / 30.0, dw.length())
					sp._set_player(me2w + sw)
				elif st == 3:
					# round 30 (TEST ONLY): the eye at the sniper scope, zoomed in (game fov 10, the scope camera's
					# 30 x 10 / 50 deg), on the stage's focus: _t2_scope_target(), Ron (static 5564) unless set; the
					# headless host has no scope camera, so the scripts' screen is this view (ScriptHost.scope_view_override)
					var tgt := _t2_scope_target()
					if tgt != 0 and host.entity(tgt) != null:
						var eye := NativesWorld.to_godot(me2w.x, me2w.y, me2w.z + 0.7)
						var at := NativesWorld.gpos(host.entity(tgt)) + Vector3(0, NativesWorld.PED_ROOT_HEIGHT + 0.3 if host.is_ped(tgt) else 0.5, 0)
						if eye.distance_to(at) > 0.5:
							host.scope_view_override = {"xform": Transform3D(Basis.looking_at(at - eye, Vector3.UP), eye),
								"vfov": 6.0, "aspect": 1.0, "game_fov": 10.0, "scope": true}
							if f_now % 300 == 0:
								out.store_line("f %d trevor2 stage 3: the scope on %d (TEST ONLY)" % [f_now, tgt])
							# (an enemy in the scope: the sniper's shot, every 30 frames)
							if tgt != _stage("trevor2", 5564) and f_now % 30 == 0:
								_shoot(tgt, "WEAPON_SNIPERRIFLE")
								out.store_line("f %d trevor2 stage 3: shot %d through the scope (TEST ONLY)" % [f_now, tgt])
				return false
		# round 30: trevor2 from stage 4 ("Help Ron secure the airstrip", SJC_ENEM2G: the bikers round the strip, who never
		# fire headless). TEST ONLY: the stage's enemy (_t2_scope_target: a blipped ped other than Ron, else a live script
		# ped within 150 m of Ron while an SJC_ENEM text is up) shot every 30 frames with the sniper rifle; the general
		# follow drives on
		if script == "trevor2" and st >= 4 and st <= 6 and f_now % 30 == 0 and host.player_control and not _seen_text.has("SJC_FLWPLNG"):   # (from "Follow the plane" the cargo plane is blipped: not an enemy)
			var t4 := _t2_scope_target()
			if t4 != 0 and t4 != _stage("trevor2", 5564):
				_shoot(t4, "WEAPON_SNIPERRIFLE")
				out.store_line("f %d trevor2 stage %d: shot %d (TEST ONLY)" % [f_now, st, t4])
		# round 30: trevor2 stage 5 "Get to the plane" (SJC_GETPLNG1): the general follow kept the tower's coord blip.
		# TEST ONLY: the newest trevor2 entity blip on a vehicle, walked to off the ATV (a car's pace far out) and entered
		# within 3 m, as the other missions' cars
		if script == "trevor2" and st == 5 and host.player_control and _seen_text.has("SJC_GETPLNG1"):
			var plane := 0
			for bh5 in _entity_blips:
				var eb5: Array = _entity_blips[bh5]
				if eb5[0] == "trevor2" and host.entity_kind(int(eb5[1])) == "vehicle" and host.entity(int(eb5[1])) != null:
					plane = int(eb5[1])
			var mine5: int = host.ped_vehicle(host.player_handle())
			if plane != 0 and mine5 != plane:
				var me5 := sp.player_pos()
				var gp5: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(plane)))
				var d5 := Vector2(float(gp5[0]) - me5.x, float(gp5[1]) - me5.y)
				if mine5 != 0:
					host.entity_state(mine5)["speed"] = 0.0
					sp._driver.current = null
				elif d5.length() > 3.0:
					var s5 := d5.normalized() * minf(25.0 / 30.0, d5.length())   # (faster than the plane taxis away: on board before it passes the stage 6 checkpoint (1658.6, 3243.5))
					sp._set_player(Vector3(me5.x + s5.x, me5.y + s5.y, float(gp5[2]) + 1.0))
				else:
					sp._driver.current = host.entity(plane)
					out.store_line("f %d trevor2 stage 5: into the plane %d (TEST ONLY)" % [f_now, plane])
				if f_now % 300 == 0:
					out.store_line("f %d trevor2 stage 5: to the plane %d at %.0f m" % [f_now, plane, d5.length()])
				return false
		# round 30: trevor2 stage 7 "Follow the plane" (SJC_FLWPLNG): Trevor flies after the cargo plane; nothing flies
		# a player's plane headless. TEST ONLY: the player's plane kept 30 m behind and 5 m above the newest blipped
		# vehicle that is not his own, on its heading, the player carried in it
		if script == "trevor2" and st == 7 and host.player_control:
			var mine7: int = host.ped_vehicle(host.player_handle())
			var lead7 := 0
			for bh7 in _entity_blips:
				var eb7: Array = _entity_blips[bh7]
				if eb7[0] == "trevor2" and host.entity_kind(int(eb7[1])) == "vehicle" and int(eb7[1]) != mine7 and host.entity(int(eb7[1])) != null:
					lead7 = int(eb7[1])
			# (from "Press INPUT_VEH_FLY_ATTACK to drop the cargo in the dropzone", SJC_DROPH: the stage tests the player at
			# the drop zone, (-3345.17, 3001.28) within 175 m (800 m up), and IS_CONTROL_JUST_PRESSED(114,
			# INPUT_VEH_FLY_ATTACK); behind the cargo plane the player gets there with it: the drop pressed every 20 frames
			# while within 170 m)
			if mine7 != 0 and _seen_text.has("SJC_DROPH") and host.entity(mine7) != null:
				var me7: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(mine7)))
				var near7 := Vector2(float(me7[0]) + 3345.17, float(me7[1]) - 3001.28).length() < 170.0
				_hold(114, near7 and f_now % 20 == 0)
				if near7 and f_now % 60 == 0:
					out.store_line("f %d trevor2 stage 7: the drop pressed over the drop zone (TEST ONLY)" % f_now)
			if mine7 != 0 and lead7 != 0 and host.entity(mine7) != null:
				var ln: Node3D = host.entity(lead7)
				var yaw := NativesWorld.gyaw(ln)
				var fwd := Vector3(-sin(yaw), 0, -cos(yaw))
				var at7 := NativesWorld.gpos(ln) - fwd * 30.0 + Vector3(0, 5.0, 0)
				host.move_entity(mine7, at7)
				NativesWorld.set_gyaw(host.entity(mine7), yaw)
				var g7: Array = NativesWorld.to_gta(at7)
				sp._set_player(Vector3(g7[0], g7[1], float(g7[2]) + 0.5))
				if f_now % 300 == 0:
					out.store_line("f %d trevor2 stage 7: behind the plane %d (TEST ONLY)" % [f_now, lead7])
				return false
		# round 31: chinese2 stages 4-6 (the O'Neil farm: stealth, alerted, in the house; func 0x19278): the stage moves on
		# to 7 once goal 11 (the player's room key is V_8_BasementRm) and goal 29 (HAS_PED_GOT_WEAPON WEAPON_PETROLCAN)
		# are met (0x19531). The jerry can is the mission's pickup PICKUP_WEAPON_PETROLCAN at (2436.77, 4967.49, 41.40),
		# put in the room V_8_BasementRm (0x15868). TEST ONLY: the nearest live chinese2-blipped ped within 60 m shot every
		# 30 frames; the player walks (1.6 m/s, a car's pace past 60 m) to the can; there the can's weapon is given, as its
		# pickup would on collection (headless there are no pickups: the host is out of the tree), and the player's room is
		# the basement (FORCE_ROOM_FOR_ENTITY's state: v_farmhouse's room boxes in the story pack's index do not place the
		# basement, so no room key comes from the boxes)
		if script == "chinese2" and st >= 4 and st <= 6 and host.player_control:
			if f_now % 30 == 0:
				var me4h := sp.player_pos()
				var best4h := 0
				var bd4h := 60.0
				for bh4h in _entity_blips:
					var eb4h: Array = _entity_blips[bh4h]
					var h4h := int(eb4h[1])
					if eb4h[0] != "chinese2" or not host.is_ped(h4h) or host.combat.is_dead(h4h) or host.entity(h4h) == null:
						continue
					var g4h: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(h4h)))
					var dd4h := Vector3(g4h[0], g4h[1], g4h[2]).distance_to(me4h)
					if dd4h < bd4h:
						bd4h = dd4h
						best4h = h4h
				if best4h != 0:
					_shoot(best4h)
					out.store_line("f %d chinese2 stage %d: shot %d at %.0f m (TEST ONLY)" % [f_now, st, best4h, bd4h])
			var can := Vector3(2436.77, 4967.49, 41.4)
			var me4c2 := sp.player_pos()
			var d4c2 := Vector2(can.x - me4c2.x, can.y - me4c2.y)
			if d4c2.length() > 0.5:
				var s4c2 := d4c2.normalized() * minf((14.0 if d4c2.length() > 60.0 else 1.6) / 30.0, d4c2.length())
				sp._set_player(Vector3(me4c2.x + s4c2.x, me4c2.y + s4c2.y, can.z + 1.0 if d4c2.length() < 12.0 else me4c2.z))
			else:
				var pst4: Dictionary = host.entity_state(host.player_handle())
				var petrol := YscVm.wrap32(883325847)
				if not pst4.get("weapons", {}).has(petrol):
					pst4.get_or_add("weapons", {})[petrol] = 4500
					pst4["room"] = [0, YscVm.wrap32(YscVm.joaat("V_8_BasementRm"))]
					out.store_line("f %d chinese2 stage %d: at the jerry can, WEAPON_PETROLCAN and the basement room (TEST ONLY)" % [f_now, st])
			if f_now % 150 == 0:
				out.store_line("f %d chinese2 stage %d: to the jerry can, me %s" % [f_now, st, str(me4c2)])
			return false
		# round 31: chinese2 stage 9 (0x11796, the house burning): the mission passes (0x11824) once its scene 49 is done
		# (0x149A6: the house's 20 m sphere (2448.25, 4974.92, 55.11) out of view, or the player 500 m from it, or goal
		# 49). Headless the sphere always reads visible (no camera). TEST ONLY: the player walks away from the house (a
		# car's pace), as a player leaving the farm
		if script == "chinese2" and st == 9 and host.player_control:
			var me9 := sp.player_pos()
			var away9 := Vector2(me9.x - 2448.25, me9.y - 4974.92)
			if away9.length() < 520.0:
				var s9 := away9.normalized() * (14.0 / 30.0)
				sp._set_player(Vector3(me9.x + s9.x, me9.y + s9.y, me9.z))
				if f_now % 150 == 0:
					out.store_line("f %d chinese2 stage 9: away from the house, %.0f m (TEST ONLY)" % [f_now, away9.length()])
			return false
		# round 31: chinese2 stage 7, the petrol trail (0x18EED): the script blips its trail (static 461: count, then 5
		# words each, x y z, blip, poured) and marks a point poured once its pour point (the can's Gun_Nuzzle 0.35 m
		# ahead, on the ground, 0x105A5) passes within 2 m with WEAPON_PETROLCAN in hand, INPUT_ATTACK held and
		# IS_PED_SHOOTING (0x10292); each poured point is then tested for petrol (GET_IS_PETROL_DECAL_IN_RANGE, 0.6 m).
		# The pour itself is the engine's (natives_fire: the player shooting the can lays the petrol). TEST ONLY: the can
		# in hand (the weapon wheel), the attack held while the player walks the trail point to point (1.2 m/s, facing
		# the next point) from the end nearest him; at the far end the attack is let go and, 2 s on, the trail's end is
		# shot (PetrolTrail.ignite there, as CombatHits does for a bullet into petrol)
		if script == "chinese2" and st == 7 and host.player_control:
			var st7: Array = host.vm.thread_statics(_row(script)[0])
			var n7 := int(st7[461])
			var pst7: Dictionary = host.entity_state(host.player_handle())
			var petrol7 := YscVm.wrap32(883325847)
			if n7 > 0 and pst7.get("weapons", {}).has(petrol7):
				var me7c := sp.player_pos()
				# (the points as the stage set them: the script moves a point onto the pour point that passes within 2 m of
				# it, 0x10370, so the live statics run ahead of the walk)
				if _ch2_trail.size() != n7:
					_ch2_trail.clear()
					for ti7 in n7:
						var b7 := 462 + ti7 * 5
						_ch2_trail.append(Vector3(host.vm.as_float(st7[b7]), host.vm.as_float(st7[b7 + 1]), host.vm.as_float(st7[b7 + 2])))
				var pt7 := func(i: int) -> Vector3:
					return _ch2_trail[i]
				if not _ch2_pour_started:
					_ch2_pour_started = true
					var d0: float = (pt7.call(0) as Vector3).distance_to(me7c)
					var d1: float = (pt7.call(n7 - 1) as Vector3).distance_to(me7c)
					_ch2_pour_dir = 1 if d0 <= d1 else -1
					_ch2_pour_i = 0 if d0 <= d1 else n7 - 1
					pst7["weapon"] = petrol7
					out.store_line("f %d chinese2 stage 7: the can in hand, pouring from point %d of %d (TEST ONLY)" % [f_now, _ch2_pour_i, n7])
				if _ch2_pour_i >= 0 and _ch2_pour_i < n7:
					var tgt7: Vector3 = pt7.call(_ch2_pour_i)
					var d7c := Vector2(tgt7.x - me7c.x, tgt7.y - me7c.y)
					host.controls[24] = [true, false, false]
					if d7c.length() < 0.3:
						_ch2_pour_i += _ch2_pour_dir
					else:
						var s7c := d7c.normalized() * minf(1.2 / 30.0, d7c.length())
						NativesWorld.set_gyaw(host.player, atan2(-d7c.x, d7c.y))
						sp._set_player(Vector3(me7c.x + s7c.x, me7c.y + s7c.y, tgt7.z + 1.0))
					if f_now % 150 == 0:
						out.store_line("f %d chinese2 stage 7: pouring to point %d, %d decals, me %s" % [f_now, _ch2_pour_i, PETROL_TRAIL.decals.size(), str(me7c)])
				else:
					# (held on 1 s at the end: the script checks the pour every 250 ms, 0x10292, so the last points count)
					if _ch2_poured_at < 0:
						_ch2_poured_at = f_now
						out.store_line("f %d chinese2 stage 7: the trail poured, %d decals (TEST ONLY)" % [f_now, PETROL_TRAIL.decals.size()])
					if f_now - _ch2_poured_at < 30:
						host.controls[24] = [true, false, false]
					elif f_now - _ch2_poured_at == 30:
						host.controls[24] = [false, false, true]
					else:
						host.controls[24] = [false, false, false]
					if f_now - _ch2_poured_at == 90:
						# (the poured point at the trail's outer end: the script counts a point once its pour point passed it,
						# the poured flag, 461[i].f_4; its spread starts from a fire within 0.5 m of a poured point, 0xFF36)
						var ends7: Array = range(n7) if _ch2_pour_dir < 0 else range(n7 - 1, -1, -1)
						var end7: Vector3 = pt7.call(0 if _ch2_pour_dir < 0 else n7 - 1)
						for ei7 in ends7:
							if int(st7[462 + int(ei7) * 5 + 4]) != 0:
								end7 = pt7.call(int(ei7))
								break
						var lit7: bool = PETROL_TRAIL.ignite(end7, 0.6)
						# (headless --flat-ground answers GET_GROUND_Z at the asked height: the script's pour points sit at
						# the can's height, the petrol 1 m under them on the ground, so the burning petrol is never within
						# its 0.5 m (0xFF36, 3D) of a poured point. The shot's fire is also put at the live trail end, the
						# point the script moved onto its pour point, for 3 s: where the device's ground puts both)
						var live7 := Vector3(host.vm.as_float(st7[462]), host.vm.as_float(st7[463]), host.vm.as_float(st7[464])) \
							if _ch2_pour_dir < 0 else Vector3(host.vm.as_float(st7[462 + (n7 - 1) * 5]), host.vm.as_float(st7[463 + (n7 - 1) * 5]),
							host.vm.as_float(st7[464 + (n7 - 1) * 5]))
						_ch2_shot_fire = PETROL_TRAIL.start_fire(live7)
						out.store_line("f %d chinese2 stage 7: the trail's end %s shot, lit %s, its fire at %s (TEST ONLY)" % [f_now, str(end7), str(lit7), str(live7)])
					if f_now - _ch2_poured_at == 180 and _ch2_shot_fire != 0:
						PETROL_TRAIL.remove_fire(_ch2_shot_fire)
						_ch2_shot_fire = 0
			return false
		# round 29: chinese1 from stage 4 (the O'Neils downstairs and round the lab): the blipped attackers (370-373 in the
		# logged run, re-tasked every frame, never firing headless) must die. TEST ONLY: the nearest blipped attacker within
		# 60 m shot every 30 frames while the general follow walks on; Chef and the companions are left alone
		if script == "chinese1" and st >= 4 and f_now % 30 == 0 and host.player_control:
			var me4c := sp.player_pos()
			var best4c := 0
			var bd4c := 60.0
			for bh4c in _entity_blips:
				var eb4c: Array = _entity_blips[bh4c]
				var h4c := int(eb4c[1])
				if eb4c[0] != "chinese1" or not host.is_ped(h4c) or host.combat.is_dead(h4c) or _c1_companions.has(h4c) or host.entity(h4c) == null \
						or host.entity_model(h4c) & 0xFFFFFFFF == YscVm.joaat("ig_chef") & 0xFFFFFFFF or host.entity_state(h4c).has("group"):
					continue
				var g4c: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(h4c)))
				var dd4c := Vector3(g4c[0], g4c[1], g4c[2]).distance_to(me4c)
				if dd4c < bd4c:
					bd4c = dd4c
					best4c = h4c
			if best4c != 0:
				_shoot(best4c)
				out.store_line("f %d chinese1 stage %d: shot %d at %.0f m" % [f_now, st, best4c, bd4c])
		# round 29: chinese1 stage 3 ("Follow Chef" / "Return to Chef"): the mission waits for the player in the lab's room
		# with Chef (the angled area (1398.83, 3625.61, 38.05)-(1407.57, 3602.47, 43.14), 14.75 wide, and the lab's
		# interior); the general ped-follow took the newest blipped ped, an O'Neil biker outside. TEST ONLY: a walk to the
		# room's middle, root at its floor
		if script == "chinese1" and st == 3 and host.player_control and host.ped_vehicle(host.player_handle()) == 0:
			var me3c := sp.player_pos()
			var room := Vector3(1403.2, 3614.0, 39.3)
			var d3c := Vector2(room.x - me3c.x, room.y - me3c.y)
			if d3c.length() > 0.3:
				var s3c := d3c.normalized() * minf((14.0 if d3c.length() > 60.0 else 1.6) / 30.0, d3c.length())
				sp._set_player(Vector3(me3c.x + s3c.x, me3c.y + s3c.y, room.z))
			# (the O'Neils' attack on the lab: TEST ONLY, the blipped attackers shot one at a time from the room, the
			# harness's shot as the other fights; Chef, beside the player in the room, and the companions are left alone)
			if f_now % 30 == 0 and d3c.length() <= 0.3:
				var best3c := 0
				var bd3c := INF
				# (the blipped attackers, and the script's peds still sitting in their cars round the lab: the next
				# wave's drivers, whose cars do not drive up headless)
				var cand3c: Array = []
				for bh3c in _entity_blips:
					var eb0: Array = _entity_blips[bh3c]
					if eb0[0] == "chinese1":
						cand3c.append(["chinese1", int(eb0[1])])
				for hs in host._state:
					if host.is_ped(int(hs)) and int(hs) != host.player_handle() and host.ped_vehicle(int(hs)) != 0:
						cand3c.append(["chinese1", int(hs)])
				for eb3c in cand3c:
					var hh := int(eb3c[1])
					if eb3c[0] != "chinese1" or not host.is_ped(hh) or host.combat.is_dead(hh) or _c1_companions.has(hh) or host.entity(hh) == null \
							or host.entity_model(hh) & 0xFFFFFFFF == YscVm.joaat("ig_chef") & 0xFFFFFFFF or host.entity_state(hh).has("group"):
						continue
					var g3c: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(hh)))
					var dd3c := Vector3(g3c[0], g3c[1], g3c[2]).distance_to(me3c)
					if dd3c > 6.0 and dd3c < bd3c:
						bd3c = dd3c
						best3c = hh
				if best3c != 0:
					_shoot(best3c)
					out.store_line("f %d chinese1 stage 3: shot %d at %.0f m" % [f_now, best3c, bd3c])
			if f_now % 300 == 0:
				out.store_line("f %d chinese1 stage 3: to Chef's room, me %s" % [f_now, str(me3c)])
			return false
		# round 29: chinese1 stage 1, to the meth lab with Tao and his translator (METH_FAIL_7 "The translator was abandoned"
		# once Trevor is far ahead of them). The mission waits for the player in its car (vehicle 301 in the logged run,
		# IS_PED_SITTING_IN_VEHICLE) and the two get in with him. TEST ONLY: the nearest script vehicle walked to and entered
		# (within 2.5 m, as the other missions' cars), then held until both companions sit in it; the general drive follows
		if script == "chinese1" and st == 1:
			for bh1 in _entity_blips:   # (the companions: every ped the stage has blipped)
				var eb1: Array = _entity_blips[bh1]
				if eb1[0] == "chinese1" and host.is_ped(int(eb1[1])) and not _c1_companions.has(int(eb1[1])):
					_c1_companions.append(int(eb1[1]))
		if script == "chinese1" and st == 1 and host.player_control:
			var me1 := sp.player_pos()
			var mine1: int = host.ped_vehicle(host.player_handle())
			if mine1 == 0:
				var vbest := 0
				var vd := INF
				for hv in host._state:
					if host.entity_kind(int(hv)) == "vehicle" and host.entity(int(hv)) != null:
						var gv1: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(int(hv))))
						var dv := Vector2(gv1[0] - me1.x, gv1[1] - me1.y).length()
						if dv < vd and dv < 80.0:
							vd = dv
							vbest = int(hv)
				if vbest != 0:
					var gb: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(vbest)))
					if vd > 2.5:
						var dd1 := Vector2(gb[0] - me1.x, gb[1] - me1.y)
						var ss1 := dd1.normalized() * minf(1.6 / 30.0, dd1.length())
						sp._set_player(Vector3(me1.x + ss1.x, me1.y + ss1.y, float(gb[2]) + 1.0))
					else:
						sp._driver.current = host.entity(vbest)
						# (and the script peds standing round the player then: Tao and the translator, who are blipped
						# only while the player is on foot)
						for hp in host._state:
							if int(hp) != host.player_handle() and host.is_ped(int(hp)) and host.entity(int(hp)) != null 									and not _c1_companions.has(int(hp)):
								var gp1: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(int(hp))))
								if Vector2(gp1[0] - me1.x, gp1[1] - me1.y).length() < 25.0:
									_c1_companions.append(int(hp))
						out.store_line("f %d chinese1 stage 1: into the car %d, companions %s" % [f_now, vbest, str(_c1_companions)])
				if f_now % 300 == 0:
					out.store_line("f %d chinese1 stage 1: on foot, the nearest car %d at %.1f m" % [f_now, vbest, vd])
				return false
			var seated1 := 0
			var comp1 := 0
			for c1 in _c1_companions:
				if host.entity(int(c1)) != null and not host.combat.is_dead(int(c1)):
					comp1 += 1
					if host.ped_vehicle(int(c1)) == mine1:
						seated1 += 1
			if f_now % 300 == 0:
				out.store_line("f %d chinese1 stage 1: in %d, companions seated %d of %d blipped" % [f_now, mine1, seated1, comp1])
			if seated1 < mini(2, comp1):   # (Tao and the translator: the two who get in; the bar's other peds stay)
				host.entity_state(mine1)["speed"] = 0.0
				return false
		# round 28: trevor1 stage 3 ("Follow the van": the Lost on their recordings, TRV_FAIL13 "The bikers escaped" once
		# they are far). TEST ONLY: the player's vehicle driven straight after the nearest red-blipped entity, 10 m back
		if script == "trevor1" and st == 3 and host.player_control and host.ped_vehicle(host.player_handle()) != 0:
			# (Ron and Wade, riding with Trevor: remembered as the buddies stage 4's shots leave alone)
			for hb in host._state:
				if hb != host.player_handle() and host.ped_vehicle(int(hb)) == host.ped_vehicle(host.player_handle()) and not _t1_buddies.has(int(hb)):
					_t1_buddies.append(int(hb))
			var me3 := sp.player_pos()
			var tgt3 := Vector3.INF
			for bh3 in _entity_blips:
				var eb3: Array = _entity_blips[bh3]
				if eb3[0] != "trevor1" or int(eb3[1]) == host.ped_vehicle(host.player_handle()) or int(eb3[1]) == host.player_handle():
					continue
				if host.entity_kind(int(eb3[1])) != "vehicle":
					continue   # (the van itself: the blipped bikers sit on bikes that do not move headless)
				var n3: Node3D = host.entity(int(eb3[1]))
				if n3 == null:
					continue
				var g3: Array = NativesWorld.to_gta(NativesWorld.gpos(n3))
				var p3 := Vector3(g3[0], g3[1], g3[2])
				if tgt3 == Vector3.INF or p3.distance_to(me3) < tgt3.distance_to(me3):
					tgt3 = p3
			if tgt3 != Vector3.INF and Vector2(tgt3.x - me3.x, tgt3.y - me3.y).length() > 10.0:
				sp._drive_step(tgt3, 30.0 if Vector2(tgt3.x - me3.x, tgt3.y - me3.y).length() > 40.0 else 18.0, 1.0 / 30.0)
			if f_now % 150 == 0:
				var w3: Node3D = host.entity(302)
				out.store_line("f %d trevor1 stage 3: after %s, me %s (entity blips %s); 302 at %s in %d, state %s" % [f_now, str(tgt3), str(me3),
					str(_entity_blips.values()), str(NativesWorld.to_gta(NativesWorld.gpos(w3))) if w3 != null else "-", host.ped_vehicle(302),
					str(host.entity_state(302).get("move", "-")) + " tasks " + str(host.entity_state(302).get("tasks", "-"))])
			return false
		# round 28: trevor1 stage 7, "Threaten Ortega": the player aims at him (IS_PLAYER_FREE_AIMING_AT_ENTITY). TEST ONLY:
		# the harness's aim (ScriptedPlayer: INPUT_AIM held, the aim ray on him), kept up while the stage lasts
		if script == "trevor1" and st == 7 and host.player_control:
			var ort := 0
			for bh7 in _entity_blips:
				var eb7: Array = _entity_blips[bh7]
				if eb7[0] == "trevor1" and host.is_ped(int(eb7[1])) and not _t1_buddies.has(int(eb7[1])) and int(eb7[1]) != host.player_handle():
					ort = int(eb7[1])
			if ort != 0 and sp._aim_left <= 0.2:
				sp._aim_target = ort
				sp._aim_left = 3.0
				if f_now % 150 == 0:
					out.store_line("f %d trevor1 stage 7: aiming at %d" % [f_now, ort])
		# round 28: trevor1 stage 6, Ortega's trailer (static 6582) rammed into the river: the mission sets its friction by
		# the bank's areas and tests it in the river's areas north of the bank (0x871E4: (-101.27, 3104.85)-(-16.64,
		# 3122.31), 28.25 wide, and the like) while INPUT_VEH_ACCELERATE is held. Headless there is no physics push.
		# TEST ONLY: the throttle held and the trailer moved ahead of the truck into the river, a straight push at 3 m/s
		if script == "trevor1" and st == 6 and host.player_control and host.ped_vehicle(host.player_handle()) != 0:
			host.controls[71] = [true, false, false]
			var tr6 := _t1_trailer()
			if tr6 != 0:
				var tn: Node3D = host.entity(tr6)
				var tg: Array = NativesWorld.to_gta(NativesWorld.gpos(tn))
				var tp6 := Vector3(tg[0], tg[1], tg[2])
				var goal := Vector3(-36.3, 3104.7, 28.0)   # (the river: the angled area (-59.44, 3101.39)-(-13.13, 3108.06), 35.25 wide, 0x871E4 and after)
				var dv6 := goal - tp6
				if dv6.length() > 0.5:
					var np6 := tp6 + dv6.normalized() * minf(3.0 / 30.0, dv6.length())
					host.move_entity(tr6, NativesWorld.to_godot(np6.x, np6.y, np6.z))
					var back := Vector2(dv6.x, dv6.y).normalized()
					sp._drive_step(Vector3(np6.x - back.x * 7.0, np6.y - back.y * 7.0, np6.z), 3.0, 1.0 / 30.0)
			if f_now % 150 == 0:
				out.store_line("f %d trevor1 stage 6: trailer %d at %s, sub 6579 %d, truck at %s" % [f_now, tr6,
					str(NativesWorld.to_gta(NativesWorld.gpos(host.entity(tr6)))) if tr6 != 0 else "-", _stage(script, 6579), str(sp.player_pos())])
			return false
		# round 28: trevor1 stage 4, the Lost's trailer park: TEST ONLY, the blipped bikers shot one at a time (the harness's
		# shot, _shoot: the damage a carbine would do, as the other missions' fights), the nearest first, every 20 frames
		if script == "trevor1" and st == 4 and host.player_control and f_now % 20 == 0:
			var me4 := sp.player_pos()
			var best4 := 0
			var bd4 := INF
			for bh4 in _entity_blips:
				var eb4: Array = _entity_blips[bh4]
				if eb4[0] != "trevor1" or not host.is_ped(int(eb4[1])) or host.combat.is_dead(int(eb4[1])):
					continue
				# (not Ron or Wade: the player's group, the player's vehicle's passengers)
				var rg4 = host.entity_state(int(eb4[1])).get("rel_group", null)
				var buddy_rg := false
				for bd in _t1_buddies:
					if rg4 != null and rg4 == host.entity_state(int(bd)).get("rel_group", null):
						buddy_rg = true
				if host.entity_state(int(eb4[1])).has("group") or _t1_buddies.has(int(eb4[1])) or buddy_rg:
					continue
				var n4: Node3D = host.entity(int(eb4[1]))
				if n4 == null or int(eb4[1]) == host.player_handle():
					continue
				var g4: Array = NativesWorld.to_gta(NativesWorld.gpos(n4))
				var d4 := Vector3(g4[0], g4[1], g4[2]).distance_to(me4)
				if d4 < bd4:
					bd4 = d4
					best4 = int(eb4[1])
			if best4 != 0:
				_shoot(best4)
				out.store_line("f %d trevor1 stage 4: shot %d at %.0f m" % [f_now, best4, bd4])
		# round 28: stage 15, the heist's results screen (mission_stat_watcher, its hold on g80598 kept up until it goes):
		# it waits on INPUT_FRONTEND_ENDSCREEN_ACCEPT (215, 0x14F3; the mission screens before timed out by themselves),
		# and the strip club's switch scene waits for that hold to drop (0x1CFFA). TEST ONLY: the accept tapped
		if script == "jewelry_heist" and st == 15:
			_tap(215, 45)
		# round 28: stage 14, the truck parked: the mission's own test is the truck inside the angled area
		# (209.61, -2005.64)-(212.18, -2012.64), 11 m wide (0x7902B's helper), past the blipped corona at (204.23, -2003.66).
		# TEST ONLY: from the corona the truck is driven on to the area's middle and stopped there
		if script == "jewelry_heist" and st == 14 and host.player_control and host.ped_vehicle(host.player_handle()) != 0:
			var me14 := sp.player_pos()
			var park := Vector3(210.9, -2009.14, 18.5)
			if Vector2(me14.x - 204.23, me14.y + 2003.66).length() < 12.0 or Vector2(me14.x - park.x, me14.y - park.y).length() < 12.0:
				if Vector2(me14.x - park.x, me14.y - park.y).length() > 0.8:
					sp._drive_step(park, 3.0, 1.0 / 30.0)
				else:
					host.entity_state(host.ped_vehicle(host.player_handle()))["speed"] = 0.0
				return false
		# round 28: stage 12, landed in the storm drain: control comes back once the player moves the stick or presses
		# INPUT_VEH_ACCELERATE / _BRAKE (71 / 72, 0x89F84; else after static 4918's time). TEST ONLY: the throttle tapped
		if script == "jewelry_heist" and st == 12 and not host.player_control:
			_tap(71, 20)
		if script == "jewelry_heist" and st >= 9 and st <= 12 and not host.player_control and f_now % 30 == 0:
			var pv9: Node3D = host.entity(host.ped_vehicle(host.player_handle()))
			out.store_line("f %d jewelry_heist stage %d, no control: my vehicle %d at %s, playback %s" % [f_now, st,
				host.ped_vehicle(host.player_handle()), str(NativesWorld.to_gta(NativesWorld.gpos(pv9))) if pv9 != null else "-",
				str(host.entity_state(host.ped_vehicle(host.player_handle())).get("playback", {}).get("time", -1))])
		if script == "jewelry_heist" and st >= 9 and st <= 13 and host.player_control and host.ped_vehicle(host.player_handle()) != 0:
			var me9 := sp.player_pos()
			var tgt9 := Vector3.INF
			var myveh9: int = host.ped_vehicle(host.player_handle())
			for bh9 in _entity_blips:
				var eb9: Array = _entity_blips[bh9]
				if eb9[0] != "jewelry_heist" or int(eb9[1]) == myveh9 or int(eb9[1]) == host.player_handle():
					continue
				var pn9: Node3D = host.entity(int(eb9[1]))
				if pn9 == null:
					continue
				var g9: Array = NativesWorld.to_gta(NativesWorld.gpos(pn9))
				var p9 := Vector3(g9[0], g9[1], g9[2])
				if tgt9 == Vector3.INF or p9.distance_to(me9) < tgt9.distance_to(me9):
					tgt9 = p9
			# (the crew member the mission measures the player against: static array 2555's first, 0xAB7AD: farther than
			# 200 m and off screen fails it, reason 13)
			var lead9: Node3D = host.entity(int(host.vm.thread_statics(_row(script)[0])[2556]))
			if lead9 != null:
				var gl9: Array = NativesWorld.to_gta(NativesWorld.gpos(lead9))
				tgt9 = Vector3(gl9[0], gl9[1], gl9[2])
			# (stage 12's end: the truck's locate, static vector 1739, 12 x 8 x 2 m, 0x8838F; once the crew's recording has
			# run out, the player rides on to it)
			var sj12: Array = host.vm.thread_statics(_row(script)[0])
			var truck12 := Vector3(host.vm.as_float(sj12[1739]), host.vm.as_float(sj12[1740]), host.vm.as_float(sj12[1741]))
			if st == 12 and truck12 != Vector3.ZERO and (lead9 == null or not host.entity_state(int(sj12[2556])).has("playback")):
				tgt9 = truck12
				var s12 := Vector2(tgt9.x - me9.x, tgt9.y - me9.y).length()
				if s12 <= 8.0 and s12 > 1.0:
					sp._drive_step(tgt9, 4.0, 1.0 / 30.0)
			if tgt9 != Vector3.INF and Vector2(tgt9.x - me9.x, tgt9.y - me9.y).length() > 8.0:
				var d9 := Vector2(tgt9.x - me9.x, tgt9.y - me9.y).length()
				sp._drive_step(tgt9, 30.0 if d9 > 40.0 else 18.0, 1.0 / 30.0)
			if f_now % 150 == 0:
				out.store_line("f %d jewelry_heist stage %d: after the crew, nearest blipped %s, me %s (entity blips %s)" % [f_now, st, str(tgt9),
					str(me9), str(_entity_blips.values())])
			return false
		if script == "jewelry_heist" and st != 4 and _jh_gas_thrown and not _jh_gas_cleared:
			_jh_gas_cleared = true   # (the canister is used up once the stage is over)
			preload("res://scripts/script_vm/script_projectiles.gd").clear()
			preload("res://scripts/script_vm/script_explosions.gd").clear()
		# (the gas picked on the weapon wheel first, 0xA16A8 sub 6: the wheel up with WEAPON_BZGAS highlighted, then in hand)
		if script == "jewelry_heist" and st == 4 and _stage(script, 2490) == 6:
			host.set_meta("qc_wheel", {"open": true, "hash": 2694266206})
		elif host.has_meta("qc_wheel"):
			host.remove_meta("qc_wheel")
			host.entity_state(host.player_handle())["weapon"] = YscVm.wrap32(2694266206)
			out.store_line("f %d jewelry_heist stage 4: BZ gas picked on the wheel (test)" % f_now)
		if script == "jewelry_heist" and st == 4 and _seen_text.has("JH_GRENHELP1") and not _jh_gas_thrown:
			_jh_gas_thrown = true
			preload("res://scripts/script_vm/script_projectiles.gd").add_entry(2694266206, Vector3(-622.43, -233.65, 58.41), true)
			preload("res://scripts/script_vm/script_explosions.gd").add(21, Vector3(-622.43, -233.65, 58.41), 25000)  # (its gas)
			out.store_line("f %d jewelry_heist stage 4: BZ gas into the vent (test throw)" % f_now)
		# stage 5 sub 1: through the site's gate at its own height first (0x78B4B: 2.5 x 2.5 x 2 m round (-593.59, -292.35,
		# 40.69)); the scaffold's blip stays up from stage 4, and the straight walk at its height passed 9 m over the gate
		if script == "jewelry_setup1" and st == 5 and _stage(script, 95) == 1 and host.ped_vehicle(host.player_handle()) == 0 \
				and host.player_control:
			_step_toward(Vector3(-593.59, -292.35, 40.69), 1.6)
			return false
		# stage 5 sub 3 at the roof's blip: into the angled area (-624.36, -215.62)-(-627.71, -217.35), 2.75 wide (0x78E2A),
		# the general walk stops 1.5 m short of a blip, outside it
		if script == "jewelry_setup1" and st == 5 and _stage(script, 95) == 3 and host.ped_vehicle(host.player_handle()) == 0 \
				and host.player_control and _stage(script, 607) == 0 and Vector2(sp.player_pos().x + 626.03, sp.player_pos().y + 216.49).length() < 6.0:
			_step_toward(Vector3(-626.03, -216.49, 59.43), 1.6)
		# stage 5 on the roof: once both vents were seen (626) the glasses go on for the photo of the blipped one (607)
		if script == "jewelry_setup1" and st == 5 and host.ped_vehicle(host.player_handle()) == 0 and _stage(script, 626) == 1 \
				and _stage(script, 607) == 0 and _stage(script, 465) == 0 and f_now % 45 == 0 and host.entity(_stage(script, 212)) != null \
				and NativesWorld.gpos(host.entity(_stage(script, 212))).distance_to(NativesWorld.gpos(host.player)) < 25.0:   # (from the roof strip: leaving it drops the vent's blip, 0x78FA6)
			host.controls[51] = [true, true, false]
			out.store_line("f %d jewelry_setup1 stage 5: context for the glasses at the vent" % f_now)
		# (kept on the roof strip until the vent's photo: the general walk would follow the vent's blip off it)
		if script == "jewelry_setup1" and st == 5 and _stage(script, 95) == 3 and _stage(script, 607) == 0 and host.player_control \
				and Vector2(sp.player_pos().x + 626.03, sp.player_pos().y + 216.49).length() < 6.0:
			return false
		if script == "jewelry_setup1" and f_now % 300 == 0 and st >= 5:
			out.store_line("f %d jewelry_setup1 stage %d: statics 95 %d 511 %d 625 %d 626 %d 607 %d 465 %d 627 %d 577 %d" % [f_now, st,
				_stage(script, 95), _stage(script, 511), _stage(script, 625), _stage(script, 626), _stage(script, 607), _stage(script, 465),
				_stage(script, 627), _stage(script, 577)])
		# jewelry_setup1 stage 3 on foot at Vangelico's door: inside the store is the angled area (-631.13, -237.37, 36.56)-
		# (-617.12, -227.00, 39.92), 17.75 wide (0x7C618; the door blip sits on its edge): in, as the player walks in
		# round 27: then held at the counter until the scene with the saleswoman starts (570: 0x7D0B7 waits for the
		# conversation in progress to end, so a walk-through can miss it), and kept in the store afterwards
		if script == "jewelry_setup1" and st == 3 and host.ped_vehicle(host.player_handle()) == 0 and host.player_control \
				and _js1_in_store >= 1 and _stage(script, 95) <= 1:
			if _stage(script, 570) == 0 and _stage(script, 464) == 0:
				_step_toward(JS1_STORE_IN, 1.6)
			# after the scene ("can you take the photographs?"): the glasses on with the context control (0x7B0D7:
			# INPUT_CONTEXT toggles 465 once 1 s has passed since the last toggle)
			if _stage(script, 464) == 1 and _stage(script, 465) == 0 and _stage(script, 477) == 0 and f_now % 45 == 0:
				host.controls[51] = [true, true, false]
				out.store_line("f %d jewelry_setup1 stage 3: context for the glasses" % f_now)
			if f_now % 150 == 0:
				out.store_line("f %d jewelry_setup1 stage 3 in the store: me %s, 570 %d 464 %d 465 %d, help %s" % [f_now, str(sp.player_pos()),
					_stage(script, 570), _stage(script, 464), _stage(script, 465), _help_label])
			return false
		if script == "jewelry_setup1" and st == 3 and host.ped_vehicle(host.player_handle()) == 0 and host.player_control \
				and _js1_in_store < 1:
			var ms := sp.player_pos()
			if Vector2(ms.x + 631.4, ms.y + 237.4).length() < 4.0 or _js1_in_store == 0 and Vector2(ms.x + 625.0, ms.y + 232.7).length() < 7.0:
				if _step_toward(JS1_STORE_IN, 1.6):
					_js1_in_store = 1
					out.store_line("f %d jewelry_setup1 stage 3: in the store" % f_now)
				return false
		# a ped blipped after the last coordinate blip ("Follow the programmer"): walked after, 1.5 m behind (TEST ONLY)
		var bped := 0
		for bh in _ped_blips:
			if host.entity(int(_ped_blips[bh])) != null:
				bped = int(_ped_blips[bh])
		if bped != 0 and _ped_blip_frame > _coord_blip_frame and host.player_control and host.ped_vehicle(host.player_handle()) == 0:
			var me0 := sp.player_pos()
			var tp: Vector3 = _gta_of(bped)
			var dd := Vector2(tp.x - me0.x, tp.y - me0.y)
			if dd.length() > 1.5:
				var st2 := dd.normalized() * minf((3.0 if dd.length() > 4.0 else 1.6) / 30.0, dd.length() - 1.5)
				sp._set_player(Vector3(me0.x + st2.x, me0.y + st2.y, tp.z + 1.0))
			if f_now % 150 == 0:
				out.store_line("f %d %s stage %d: following ped %d at %s, me %s" % [f_now, script, st, bped, str(tp), str(me0)])
			return false
		# round 26: a vehicle blipped after the last coordinate blip ("Get in the car"): walked to and entered, as the player
		# would (TEST ONLY: entered within 2.5 m, without the entry animation)
		if _vehicle_blip_frame > _coord_blip_frame and _vehicle_blip_frame > _left_vehicle_frame and host.entity(_vehicle_blip) != null and host.player_control \
				and host.ped_vehicle(host.player_handle()) == 0:
			var vp: Vector3 = _gta_of(_vehicle_blip)
			var me1 := sp.player_pos()
			var dv := Vector2(vp.x - me1.x, vp.y - me1.y)
			if dv.length() > 2.5:
				var sv := dv.normalized() * minf((14.0 if dv.length() > 60.0 else 1.6) / 30.0, dv.length() - 2.0)
				sp._set_player(Vector3(me1.x + sv.x, me1.y + sv.y, vp.z + 1.0))
			else:
				sp._driver.current = host.entity(_vehicle_blip)
				out.store_line("f %d %s stage %d: into the blipped vehicle %d" % [f_now, script, st, _vehicle_blip])
			return false
		# round 26: the mission's own newest coordinate blip first (blip_controller re-adds every shop's blip when a
		# mission's state changes; the latest blip of any script led jewelry_setup1's drive to Sandy Shores)
		var cb := _coord_blip
		var cbf := _coord_blip_frame
		var own_f := -1
		for bh in _script_blips:
			var e: Array = _script_blips[bh]
			if e[0] == script and int(e[2]) > own_f:
				own_f = int(e[2])
				cb = e[1]
				cbf = own_f
		# round 27: while the mission shows none of its own (jewelry_setup1 drops the store's blip for a conversation
		# on the way and the drive followed LS Customs' Harmony blip to the desert, 16,000 frames), its last one
		if own_f >= 0:
			_own_last_blip[script] = [cb, cbf]
		elif script == "jewelry_setup1" and _own_last_blip.has(script) and host.ped_vehicle(host.player_handle()) != 0:
			cb = _own_last_blip[script][0]
			cbf = int(_own_last_blip[script][1])
		if host.player_control and cbf >= int(_trk.get(script, {}).get("from", 0)) and cb != Vector3.INF:
			var me := sp.player_pos()
			# round 28: at the blip the car stands (GET_ENTITY_SPEED kept the last drive step's 14 m/s, and The Jewel Store
			# Job's van waited at Little Portola for the stop)
			if Vector2(me.x, me.y).distance_to(Vector2(cb.x, cb.y)) <= 1.5 and host.ped_vehicle(host.player_handle()) != 0:
				host.entity_state(host.ped_vehicle(host.player_handle()))["speed"] = 0.0
			if Vector2(me.x, me.y).distance_to(Vector2(cb.x, cb.y)) > 1.5:
				if host.ped_vehicle(host.player_handle()) != 0:
					sp._drive_step(cb, 14.0, 1.0 / 30.0)
				else:
					# on foot: a walk near the blip, a car's pace (14 m/s) farther than 60 m (TEST ONLY: no car is taken)
					var d2 := Vector2(cb.x - me.x, cb.y - me.y)
					var pace := 14.0 if d2.length() > 60.0 else 1.6
					var stp := d2.normalized() * minf(pace / 30.0, d2.length())
					sp._set_player(Vector3(me.x + stp.x, me.y + stp.y, cb.z + 1.0))   # round 23: at the blip's height (kept at the shop's, Michael crossed town 15 m up into Lifeinvader's upper floor: lester1 failed, 0x9AB0A)
		if host.vm.frame % 150 == 0:
			out.store_line("f %d %s stage %d sub %d: me %s in %d, control %s, to %s, cutscene %s" % [host.vm.frame, script, st,
				_stage(script, sub_idx) if sub_idx >= 0 else -1,
				str(sp.player_pos()), host.ped_vehicle(host.player_handle()), str(host.player_control), str(_coord_blip),
				str(host.cutscene_runtime != null and host.cutscene_runtime.playing())])
		return false)

## TEST ONLY (missions round 23): the player's part in a clothes store, as a player at the store would do it, through
## the store's own script (clothes_shop_sp) and menu. `wants`: component -> the story scripts' item numbers that
## satisfy the mission (ClothesItems: lester1 wants torso 70-75, legs 41-44). The mission blips the racks; for each
## blip not tried yet the player stands 1 m from it facing it (other sides in turn if the store offers no browse there)
## and taps the context control (51). In the menu (the script draws it: a CSHOP_TITLE* title, the highlighted row in
## dark text) the player steps down (187) until a wanted item is highlighted and buys it (201), then leaves (202);
## a rack without a wanted item is left after a full pass.
const ClothesItems := preload("res://scripts/shops/clothes_items.gd")
const SHOP_LABEL_PREFIX := {3: "TORSO", 4: "LEGS", 6: "FEET", 11: "JBIB", 8: "SPECIAL"}
var _cs := {"tried": {}, "blip": -1, "side": 0, "since": 0, "downs": 0, "last": 0, "from": Vector3.INF}

func _clothes_shop_tick(wants: Dictionary) -> void:
	var f: int = host.vm.frame
	var ph := host.player_handle()
	var pn := {"player_zero": 0, "player_one": 1, "player_two": 2}.get(host.player_model, 0) as int
	var comps: Dictionary = host.entity_state(ph).get("components", {})
	var want_labels := {}   # label -> component
	var need: Array = []
	for c in wants:
		var cur: Array = comps.get(c, [0, 0, 0])
		if not Array(wants[c]).has(ClothesItems.item_index(host, ph, c, int(cur[0]), int(cur[1]))):
			need.append(c)
		for item in wants[c]:
			var dt: Array = ClothesItems.item_variation(host, ph, c, item)
			if not dt.is_empty():
				want_labels["%s_P%d_%d_%d" % [SHOP_LABEL_PREFIX.get(c, "?"), pn, dt[0], dt[1]]] = c
	for c in [201, 202, 187, 51]:
		host.controls[c] = [false, false, host.controls.get(c, [false])[0]]
	var sd := ScriptDraw.of(host)
	var cmds: Array = sd.current(f) if sd != null else []
	var title := ""
	var hl := ""
	for cmd in cmds:
		if cmd["k"] != "text":
			continue
		var lb := String(cmd.get("label", ""))
		if lb.begins_with("CSHOP_TITLE"):
			title = lb
		var col: Color = cmd.get("c", Color.WHITE)
		if col.r < 0.2 and col.a > 0.5 and "_P%d_" % pn in lb:
			hl = lb
	for h in _coord_blips:
		_cs_racks[h] = _coord_blips[h]   # the racks blipped since the objective (a blip the mission drops stays a rack)
	if f % 150 == 0:
		var labels := cmds.filter(func(c): return c["k"] == "text").map(func(c): return String(c.get("label", "")))
		out.store_line("f %d clothes: need %s, menu %s, highlighted %s, racks %s, me %s heading %.0f, cash %d, shop state %d locate %d, draws %s" % [f,
			str(need), title, hl, str(_cs_racks.values()), str(sp.player_pos()), rad_to_deg(NativesWorld.gyaw(host.player)),
			int(host.player_stats().get("cash", 0)), _stage("clothes_shop_sp", 180), _stage("clothes_shop_sp", 288), str(labels)])
	if title != "":
		_cs["since"] = f
		if f - int(_cs["last"]) < 15:
			return
		_cs["last"] = f
		var press := 187
		var rack_has_need := cmds.any(func(c): return c["k"] == "text" and want_labels.has(String(c.get("label", ""))) \
			and need.has(want_labels[String(c.get("label", ""))]))
		if not rack_has_need:
			_cs["downs"] = 99   # nothing this rack shows is still needed: leave it
		if hl != "" and want_labels.has(hl) and need.has(want_labels[hl]):
			press = 201   # a wanted item, not worn yet: buy it
			out.store_line("f %d clothes: buying %s (%s)" % [f, hl, title])
		elif need.is_empty() or int(_cs["downs"]) > 40:
			press = 202   # done here (or no wanted item on this rack): leave the menu
			if int(_cs["downs"]) > 40:
				_cs["tried"][int(_cs["blip"])] = true
			_cs["downs"] = 0
		else:
			_cs["downs"] = int(_cs["downs"]) + 1
		host.controls[press] = [true, true, false]
		return
	_cs["downs"] = 0
	# the store's browse starting (clothes_shop_sp state 4: its camera, the player's clone): the player stands still
	if need.is_empty() or not host.player_control or _stage("clothes_shop_sp", 180) == 4:
		_cs["since"] = f
		return
	if _cs["from"] == Vector3.INF:
		_cs["from"] = sp.player_pos()   # where the player stood when the objective came: the store's floor side
	# the nearest blipped rack not tried yet
	var me := sp.player_pos()
	var best := -1
	for h in _cs_racks:
		var p: Vector3 = _cs_racks[h]
		if _cs["tried"].has(h) or Vector2(p.x - me.x, p.y - me.y).length() > 40.0:
			continue
		if best < 0 or Vector2(p.x - me.x, p.y - me.y).length() < Vector2(_cs_racks[best].x - me.x, _cs_racks[best].y - me.y).length():
			best = h
	if best < 0:
		_cs["tried"] = {}
		return
	if best != int(_cs["blip"]):
		_cs["blip"] = best
		_cs["side"] = 0
		_cs["since"] = f
	elif f - int(_cs["since"]) > 120:   # no browse offered from this side: the next one (8 around the rack, then the next rack)
		_cs["side"] = int(_cs["side"]) + 1
		_cs["since"] = f
		if int(_cs["side"]) >= 8:
			_cs["tried"][best] = true
			return
	var bp: Vector3 = _cs_racks[best]
	var from: Vector3 = _cs["from"]
	var base := Vector2(from.x - bp.x, from.y - bp.y).normalized()
	var dir := base.rotated(deg_to_rad(45.0 * float((int(_cs["side"]) + 1) / 2) * (1.0 if int(_cs["side"]) % 2 == 1 else -1.0)))
	var stand := Vector2(bp.x, bp.y) + dir * 1.0
	var wig := 0.01 * float(f % 2)   # the store re-tests its racks only while the player moves
	sp._set_player(Vector3(stand.x + wig, stand.y, me.z))
	NativesWorld.set_gyaw(host.player, atan2(dir.x, -dir.y))   # facing the rack (GTA heading: atan2(-dx, dy) of rack - me)
	if f % 45 == 0:
		host.controls[51] = [true, true, false]

## TEST ONLY (missions round 23): the player at lester1's computer. The mission moves desktop_pc's cursor from the
## stick (MOVE_CURSOR) and on FRONTEND_ACCEPT asks the movie what is under it (SET_INPUT_EVENT(16): the button's type
## from com.rockstargames.gtav.constants.PCAppLUT: 2 the antivirus icon, 60 a popup's close button, 50 / 51 the
## antivirus' start / clean). The player's hand on the mouse: the cursor is put on a button the movie lists
## (buttonsList, desktopIconsList: popups' close buttons first, then the antivirus' buttons, then its icon) with the
## movie's own SET_CURSOR, then FRONTEND_ACCEPT is pressed.
const PC_TYPES_ORDER := [60, 51, 50, 2]
var _pc_last := 0
var _pc_tries := {}   ## a clip's rect -> the clicks tried on it
var _pc_methods: Array = []   ## (diagnostics) desktop_pc's method calls: [frame, handle, method, ret id]
var _pc_click_at := -1

func _desktop_tick() -> bool:
	if _bridge == null or not _bridge.by_name.has("desktop_pc"):
		return false
	var m: Dictionary = _bridge.movies.get(int(_bridge.by_name["desktop_pc"]), {})
	var p = m.get("player")
	if not p is GfxPlayer:
		return false
	var gp := p as GfxPlayer
	var f: int = host.vm.frame
	for c in [201, 237]:   # FRONTEND_ACCEPT, CURSOR_ACCEPT (the mission takes either)
		host.controls[c] = [false, false, host.controls.get(c, [false])[0]]
	if f == _pc_click_at:
		for c in [201, 237]:
			host.controls[c] = [true, true, false]
		return true
	if f == _pc_click_at + 3:
		var ks: Array = _bridge.returns.keys()
		ks.sort()
		out.store_line("f %d desktop: the movie's last answers %s; lester1 statics 376 %d 377 %d 3032 %d 3034 %d 3036 %d; bridge movies %s by name %s; methods seen %s" % [f,
			str(ks.slice(-3).map(func(k): return [k, _bridge.returns[k]])), _stage("lester1", 376), _stage("lester1", 377),
			_stage("lester1", 3032), _stage("lester1", 3034), _stage("lester1", 3036), str(_bridge.movies.keys()), str(_bridge.by_name),
			str(_pc_methods.slice(-4))])
	if f - _pc_last < 45:
		return true
	_pc_last = f
	var best := []  # [priority, x, y, type]
	for list_name in ["buttonsList", "desktopIconsList"]:
		var lst = gp.get_value_path(list_name)
		if not lst is AsArray:
			lst = gp.get_value_path("TIMELINE." + list_name)   # (the DESKTOP_PC instance)
		if not lst is AsArray:
			continue
		for b in (lst as AsArray).items:
			if not b is AsObject:
				continue
			var ty := int(Avm1.to_number(gp.vm.get_member(b, "type")))
			var active = gp.vm.get_member(b, "active")
			var mc = gp.vm.get_member(b, "mc")
			var hit = gp.vm.get_member(b, "hitMC")   # the clip the movie hit-tests (checkUnderCursor > testList)
			if hit is AsObject:
				mc = hit
			if not ty in PC_TYPES_ORDER or not mc is AsObject or (active is bool and not active):
				continue
			var d = (mc as AsObject).display()
			if not d is GfxDisplayObject or not (d as GfxDisplayObject).visible:
				continue
			var dob := d as GfxDisplayObject
			var r: Rect2 = dob.bounds_in(dob.parent.world_matrix() if dob.parent != null else Transform2D.IDENTITY)
			# a point inside the clip: its centre, then (when a click there answered something else) points across it
			var k := int(_pc_tries.get(str(r), 0))
			_pc_tries[str(r)] = k + 1
			var fr: Vector2 = [Vector2(0.5, 0.5), Vector2(0.25, 0.25), Vector2(0.75, 0.25), Vector2(0.25, 0.75), Vector2(0.75, 0.75),
				Vector2(0.5, 0.15), Vector2(0.85, 0.5), Vector2(0.5, 0.85), Vector2(0.15, 0.5)][k % 9]
			var c := r.position + r.size * fr
			best.append([PC_TYPES_ORDER.find(ty), c.x, c.y, ty])
	best.sort_custom(func(a, b): return int(a[0]) < int(b[0]))
	if best.is_empty():
		if f % 300 == 0:
			out.store_line("f %d desktop: no button to click" % f)
		return true
	var sz: Vector2 = gp.stage_size()
	# the movie decides what is under its cursor (checkUnderCursor: the button clip that overlaps the cursor's hit
	# clip, the deepest first): the cursor is tried near the button, then across the screen, until the movie's own
	# buttonUnderCursor is a button of that type
	var want := -1
	var found := Vector2(-1, -1)
	for cand in best:   # by priority; a button no cursor place reaches (covered, still opening) gives way to the next
		var cands: Array = []
		for dy in range(-60, 61, 6):
			for dx in range(-60, 61, 6):
				cands.append(Vector2(float(cand[1]) + dx, float(cand[2]) + dy))
		for c in cands:
			gp.call_method("SET_CURSOR", [clampf(c.x / sz.x, 0.0, 1.0), clampf(c.y / sz.y, 0.0, 1.0)])
			var u = gp.get_value_path("TIMELINE.buttonUnderCursor")
			if u is AsObject and int(Avm1.to_number(gp.vm.get_member(u, "type"))) == int(cand[3]):
				found = c
				want = int(cand[3])
				break
		if want >= 0:
			break
	if found.x < 0.0:
		out.store_line("f %d desktop: no cursor place puts a listed button under it (%s)" % [f, str(best.map(func(b): return b[3]))])
		return true
	_pc_click_at = f + 2
	out.store_line("f %d desktop: cursor on type %d at (%.0f, %.0f), clicking" % [f, want, found.x, found.y])
	return true

var _f2_race_key := ""
var _f2_outlet := false
var _f2_route := PackedVector3Array()
var _f2_ri := 0
## The canal chase's route (TEST ONLY): the riders' recordings end to end, GTA coordinates on the water; the next
## point more than 12 m ahead of the player along it.
func _f2_route_target(me: Vector3) -> Vector3:
	if _f2_route.is_empty():
		for n in ["famtwo101", "famtwo201", "famtwocanalsalt001", "famtwo301", "famtwo401"]:
			var d = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/recordings/%s.json" % n))
			if d == null:
				continue
			var f: Array = d["fields"]
			var ix := f.find("px")
			for row in d["rows"]:
				_f2_route.push_back(Vector3(float(row[ix]), float(row[ix + 1]), 0.3))
		# start from the point nearest the player
		var best := INF
		for i in _f2_route.size():
			var dd := Vector2(_f2_route[i].x, _f2_route[i].y).distance_to(Vector2(me.x, me.y))
			if dd < best:
				best = dd
				_f2_ri = i
	while _f2_ri < _f2_route.size() - 1 and Vector2(_f2_route[_f2_ri].x, _f2_route[_f2_ri].y).distance_to(Vector2(me.x, me.y)) < 12.0:
		_f2_ri += 1
	return _f2_route[_f2_ri] if not _f2_route.is_empty() else me
## family2's canal chase (stage 7, func 0x217CE): 106 the canal section (0x25538), 323 the chase's state (100: both
## riders down), 1407 / 1410 the riders' flags, 148 the two riders, 145 their jet skis, 125 Tracey, 133 the player's.
func _f2_chase_log() -> void:
	var r := _row("family2")
	if r.is_empty():
		return
	var st: Array = host.vm.thread_statics(r[0])
	var riders := []
	for i in 2:
		var p := int(st[149 + i])
		var v := int(st[146 + i])
		var pb: Dictionary = host.entity_state(v).get("playback", {}) if host.entity(v) != null else {}
		riders.push_back("%d hp %s at %s in %d, ski %d playback %s" % [p, str(host.entity_state(p).get("health", "-")) if host.entity(p) != null else "-",
			str(_gta_of(p)), host.ped_vehicle(p) if host.entity(p) != null else 0, v, str(pb.get("time", -1))])
	out.store_line("f %d family2 chase: 106 %d 107 %d 108 %d 323 %d 1407 [%d %d] 1410 [%d %d] 1427 %d 1428 %d 1430 %s 863 %d 864 %d; tracey %d at %s in %d; riders %s" % [
		host.vm.frame, int(st[106]), int(st[107]), int(st[108]), int(st[323]), int(st[1408]), int(st[1409]), int(st[1411]), int(st[1412]),
		int(st[1427]), int(st[1428]), str(host.vm.as_float(st[1430])), int(st[863]), int(st[864]), int(st[125]), str(_gta_of(int(st[125]))),
		host.ped_vehicle(int(st[125])) if host.entity(int(st[125])) != null else 0, str(riders)])
## family2's jet skis by the yacht (static 145: count, then the handles): the first that exists and is free.
func _f2_jetski() -> int:
	var r := _row("family2")
	if r.is_empty():
		return 0
	var st: Array = host.vm.thread_statics(r[0])
	for i in int(st[145]):
		var h := int(st[146 + i])
		if h != 0 and host.entity(h) != null:
			return h
	return 0

## family2's rental bikes (static 137: count, then the handles) less Jimmy's (element static 297): the first that exists.
func _f2_bike() -> int:
	var r := _row("family2")
	if r.is_empty():
		return 0
	var st: Array = host.vm.thread_statics(r[0])
	var jim := int(st[297])
	for i in int(st[137]):
		var h := int(st[138 + i])
		if i != jim and h != 0 and host.entity(h) != null:
			return h
	return 0

## family3 stage by stage (filled in as the runs get further; TEST ONLY: the player's part).
func _family3_steps() -> void:
	var f3 := func() -> int: return _stage("family3", 3119)
	# stage 0: family_3_int; stage 1 "Follow the tennis coach" (FAM3_FTC): into the truck by the house (the nearest script
	# vehicle), then behind the coach's car (the vehicle the mission blips, playing famthree053)
	sp.wait_until(func(): return host.cutscene_runtime == null or not host.cutscene_runtime.playing()) \
		.wait_until(func(): return f3.call() >= 1 or f3.call() < 0) \
		.wait_until(func(): return host.cutscene_runtime == null or not host.cutscene_runtime.playing()) \
		.enter_vehicle(-1).wait_frames(1) \
		.wait_until(func():
			var v: int = host.ped_vehicle(host.player_handle())
			if host.vm.frame % 150 == 0:
				print("f %d family3: in vehicle %d %s, buddy %s" % [host.vm.frame, v, host.model_name(host.entity_model(v)), str(_buddy_in(v))])
			return _buddy_in(v) or f3.call() != 1) \
		.chase(func(): return _f3_quarry(), func(): return f3.call() >= 2 or f3.call() < 0 or _seen_text.has("FAM3_DCAN"), 12.0)
	# the coach lost (FAM3_LOST), still stage 1: "Drive to the canyon" (FAM3_DCAN): to the coordinate blip
	sp.wait_until(func(): return _seen_text.has("FAM3_DCAN") or f3.call() >= 2 or f3.call() < 0) \
		.drive_to_by(func(): return _coord_blip if _coord_blip_frame >= int(_trk.get("family3", {}).get("from", 0)) else Vector3.INF, 14.0) \
		.wait_until(func(): return f3.call() >= 3 or f3.call() < 0)
	# stage 3 (the winch hooked to the stilt house's deck, FAM3_HKD): "Get in the truck" (FAM3_GIT), then the pull: the
	# truck driven away from the house with the throttle held (INPUT_VEH_ACCELERATE 71) along its heading (TEST ONLY)
	var truck := [0]
	sp.wait_until(func(): return _seen_text.has("FAM3_GIT") or f3.call() >= 4 or f3.call() < 0) \
		.wait_until(func():
			truck[0] = host.players_last_vehicle()
			return true) \
		.walk_to_by(func(): return _gta_of(truck[0]), 4.0) \
		.enter_vehicle(func(): return truck[0]).wait_frames(30) \
		.wait_until(func():
			var v: Node3D = host.entity(truck[0])
			if v == null or f3.call() >= 4 or f3.call() < 0:
				host.controls[71] = [false, false, true]
				host.control_axes[71] = 0.0
				return true
			# the trigger held fully: the pull (0x22ED5) reads GET_CONTROL_NORMAL(71) x 255 >= 250 as well as the press
			host.controls[71] = [true, false, false]
			host.control_axes[71] = 1.0
			var y := NativesWorld.gyaw(v)
			var g := _gta_of(truck[0])
			sp._drive_step(g + Vector3(-sin(y), cos(y), 0.0) * 3.0, 3.0, 1.0 / 30.0)
			if host.vm.frame % 150 == 0:
				out.store_line("f %d family3 pull: truck at %s" % [host.vm.frame, str(g)])
			return false)
	# stage 4 (missions round 20, the house down): "Go back to Michael's house" (FAM3_DHOUSE): to the coordinate blip made
	# after the pull, then the stages after it (logged as they come)
	var s4 := [0]
	sp.wait_until(func():
			s4[0] = host.vm.frame
			return true) 		.drive_to_by(func(): return _coord_blip if _coord_blip_frame >= s4[0] - 600 else Vector3.INF, 14.0) 		.drive_to_by(func(): return F3_HOME_STOP, 4.0) 		.wait_until(func():
			if host.vm.frame % 300 == 0:
				var pv: int = host.ped_vehicle(host.player_handle())
				out.store_line("f %d family3 after the drive home: stage %d at %s, vehicle %d, buddy in it %s" % [host.vm.frame,
					f3.call(), str(sp.player_pos()), pv, str(_buddy_in(pv))])
			return f3.call() >= 5 or f3.call() < 0)

## family3's stop at Michael's house: the middle of the angled area the drive home ends in (0x133E8: (-824.81, 185.38) to
## (-820.61, 179.79), 8.5 m wide)
const F3_HOME_STOP := Vector3(-822.71, 182.59, 71.0)

## family3's truck (Franklin's bison2 by Michael's house), 0 when not made yet.
func _f3_truck() -> int:
	for h in host.entity_handles():
		if host.entity_kind(h) == "vehicle" and host.model_name(host.entity_model(h)) == "bison2":
			return h
	if host.vm.frame % 300 == 0:
		var vs := []
		for h in host.entity_handles():
			if host.entity_kind(h) == "vehicle":
				vs.push_back("%d %s 0x%08X %s" % [h, host.model_name(host.entity_model(h)), host.entity_model(h) & 0xFFFFFFFF, str(_gta_of(h))])
		print("f %d family3: no bison2; vehicles %s" % [host.vm.frame, str(vs)])
	return 0

## A ped other than the player sits in the vehicle (the buddy got in).
func _buddy_in(veh: int) -> bool:
	if veh == 0:
		return false
	for h in host.entity_handles():
		if host.is_ped(h) and h != host.player_handle() and host.ped_vehicle(h) == veh:
			return true
	return false

## The vehicle family3's chase follows: the blipped vehicle that is not the player's, else the nearest recorded one.
func _f3_quarry() -> int:
	var mine: int = host.ped_vehicle(host.player_handle())
	if _vehicle_blip != 0 and _vehicle_blip != mine and host.entity(_vehicle_blip) != null:
		return _vehicle_blip
	return _recorded_vehicle(1500.0)

## TEST ONLY, the player's release: INPUT_VEH_HEADLIGHT held until the truck has let go of its vehicle (natives_tow).
func _release_tow(truck: int) -> bool:
	var done := NativesTow.towed_by(host, truck) == 0
	host.controls[NativesTow.RELEASE_CONTROL] = [false, false, true] if done else [true, false, false]
	return done

## TEST ONLY, the player's parking: the truck eased (its heading kept) until the vehicle it tows stands on `p` (the
## drop-off zone's blip: tonya1 checks the towed car, not the truck, in the zone's angled area). True once there.
func _slide_towed_to(truck: int, p: Vector3) -> bool:
	var car := NativesTow.towed_by(host, truck)
	if car == 0 or p == Vector3.INF:
		return car == 0
	var cg: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(car)))
	var d := Vector2(p.x - float(cg[0]), p.y - float(cg[1]))
	host.entity_state(truck)["speed"] = 0.0
	if d.length() < 0.5:
		return true
	var tn: Node3D = host.entity(truck)
	var tg: Array = NativesWorld.to_gta(NativesWorld.gpos(tn))
	var step := d.limit_length(2.0 / 30.0)
	var np := Vector3(float(tg[0]) + step.x, float(tg[1]) + step.y, float(tg[2]))
	NativesWorld.set_gpos(tn, NativesWorld.to_godot(np.x, np.y, np.z))
	host.move_entity(host.player_handle(), NativesWorld.to_godot(np.x, np.y, np.z + 0.5))
	return false

## The car tonya1's towing core is after (static 2796[0].f_6), 0 while it does not exist.
func _tow_target() -> int:
	var h := _stage("tonya1", 2796 + 1 + 6)
	return h if h > 0 and host.entity(h) != null else 0

## TEST ONLY, the player's reversing: the tow truck turned away from the car's rear and backed toward it at walking pace
## until its hook (natives_tow) has the car. True once hooked.
func _back_up_to(truck: int, car: int) -> bool:
	if NativesTow.towed_by(host, truck) != 0:
		return true
	var tn: Node3D = host.entity(truck)
	var cn: Node3D = host.entity(car)
	if tn == null or cn == null:
		return false
	var cg: Array = NativesWorld.to_gta(NativesWorld.gpos(cn))
	var cy := NativesWorld.gyaw(cn)
	var cf := Vector2(-sin(cy), cos(cy))
	var goal := Vector2(cg[0], cg[1]) - cf * (NativesTow.HALF_LENGTH + NativesTow.HOOK_BACK)
	var tg: Array = NativesWorld.to_gta(NativesWorld.gpos(tn))
	var at := Vector2(tg[0], tg[1])
	var step := (goal - at).limit_length(1.5 / 30.0)
	var np := at + step
	NativesWorld.set_gpos(tn, NativesWorld.to_godot(np.x, np.y, float(tg[2])))
	NativesWorld.set_gyaw(tn, cy + PI)
	host.entity_state(truck)["speed"] = 1.5
	host.move_entity(host.player_handle(), NativesWorld.to_godot(np.x, np.y, float(tg[2]) + 0.5))
	return false

## A point `d` m behind a vehicle along its own axis (GTA coordinates), Vector3.INF when it does not exist.
func _behind(h: int, d: float) -> Vector3:
	var n: Node3D = host.entity(h)
	if n == null:
		return Vector3.INF
	var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
	var yaw := NativesWorld.gyaw(n)
	return Vector3(g[0] + sin(yaw) * d, g[1] - cos(yaw) * d, g[2])

## The last ADD_BLIP_FOR_COORD (GTA coordinates): a mission's destination.
var _coord_blips := {}  ## every coordinate blip up now: handle -> GTA point (missions round 23)
var _ped_blips := {}  ## the ped blips up now: blip handle -> ped (missions round 23: "Follow the programmer")
var _ped_blip_frame := -1
var _help_label := ""  ## the help text shown last and the frame (missions round 23)
var _help_frame := -1
var _cs_racks := {}  ## the clothes store racks the mission has blipped (missions round 23)
var _coord_blip := Vector3.INF
var _coord_blip_frame := -1  ## the frame it was added

## The entity of the last ADD_BLIP_FOR_ENTITY (the ped a mission blips for the player to follow).
var _entity_blip := 0
## The last vehicle a mission blips (ADD_BLIP_FOR_ENTITY on a vehicle: the one to get into or to tow).
var _vehicle_blip := 0
var _vehicle_blip_frame := -1
var _left_vehicle_frame := -1  ## round 26: a vehicle blipped before the player left it is not entered again
var _script_blips := {}  ## blip handle -> [script, pos, frame] (round 26)

## armenian3 (Complications) from armenian2's drop-off: the flow blips Simeon's dealership (-42.3, -1110.6) once
## armenian2 has passed; mission_triggerer launches it between 08:00 and 18:00 (the flow table's hour window).
func _armenian3_queue() -> void:
	sp.walk_to(Vector3(-20.0, -1300.0, 29.3), 5.0).walk_to(Vector3(-30.0, -1180.0, 26.5), 5.0) 		.wait_until(func(): return _in_hours(480.0, 1060.0)) 		.walk_to(Vector3(-60.4, -1109.5, 26.4), 3.0) 		.wait_until(func(): return not _row("armenian3").is_empty())
	_armenian3_steps()

## family1 (Father/Son) from armenian3's end: the player is Michael at the dealership; the flow blips Michael's house
## (-821.6, 177.0) and mission_triggerer launches it between 09:00 and 17:00.
func _family1_queue() -> void:
	sp.wait_frames(120).walk_to(Vector3(-300.0, -700.0, 33.0), 8.0).walk_to(Vector3(-700.0, 0.0, 38.0), 8.0) 		.walk_to(Vector3(-835.0, 150.0, 60.0), 8.0) 		.wait_until(func(): return host.clock_minutes() >= 540.0 and host.clock_minutes() < 1020.0) 		.walk_to(Vector3(-821.6, 177.0, 71.4), 3.0) 		.wait_until(func(): return not _row("family1").is_empty())
	var f1 := func() -> int: return _stage("family1", 5918)
	# stage 3: into the car in the driveway (the blipped one), Franklin beside Michael
	sp.wait_until(func(): return f1.call() >= 3 or f1.call() < 0).wait_frames(30) \
		.walk_to(Vector3(-823.0, 178.0, 71.0), 3.0).enter_vehicle(-1) \
		.wait_until(func(): return f1.call() >= 4 or f1.call() < 0)
	# stage 4: west to the Western Highway (the blip at (-2151.3, -268.0)), where the boat is towed
	# the hijacked boat's truck starts its recording as Michael nears the highway; from then on the scripted driver
	# follows it (stage 5 on: the chase)
	sp.drive_to(Vector3(-845.0, 120.0, 55.0), 10.0).drive_to(Vector3(-1350.0, -50.0, 50.0), 18.0) \
		.wait_until(func(): return _drive_until([Vector3(-1900.0, -220.0, 30.0), Vector3(-2151.3, -268.0, 14.4)], 18.0,
			func(): return _recorded_vehicle(800.0) != 0 or f1.call() >= 5 or f1.call() < 0)) \
		.chase(func(): return _stage("family1", 3048) if _stage("family1", 3048) > 0 else _recorded_vehicle(1500.0),
			func(): return f1.call() >= 8 or f1.call() < 0 or _stage("family1", 5919) == 26, 12.0) \
		.wait_until(func(): return _hold_at_boat("family1", 3048, 3267) or f1.call() >= 8 or f1.call() < 0) \
		.chase(func(): return _stage("family1", 3048), func(): return f1.call() >= 8 or f1.call() < 0, 12.0) \
		.wait_until(func(): return f1.call() >= 8 or f1.call() < 0)
	# stage 8: the engine is wrecked; to Los Santos Customs by the airport (the blip at (-1104.3, -1975.7))
	sp.wait_frames(90).drive_to(Vector3(-700.0, -2150.0, 15.0), 10.0).drive_to(Vector3(-1060.0, -2000.0, 13.5), 10.0) \
		.drive_to(Vector3(-1104.3, -1975.7, 13.6), 5.0) \
		.wait_until(func(): return f1.call() >= 9 or f1.call() < 0)
	# stage 10 (as Franklin): Los Santos Customs repairs the car (carmod_shop, launched by shop_controller); stage 11:
	# Jimmy home to Michael's house ((-828.6, 172.4), the mission's drop-off), FAM_1_EXT_2 there
	# carmod_shop waits for the car inside: its entry point (-1145.9, -1991.1) (the GET_DISTANCE_BETWEEN_COORDS it polls)
	# the drive in ends where the shop takes the car (player control off); stage 10's substate 6 (static 3015, family1
	# 0x43B8) is set once the car is repaired and out of the shop: from there Jimmy is driven home
	var f1_sub := func() -> int: return _stage("family1", 3015)
	sp.wait_until(func(): return f1.call() >= 10 or f1.call() < 0).wait_frames(240) \
		.drive_to(Vector3(-1138.0, -1987.0, 13.2), 3.0) \
		.wait_until(func(): return _drive_until([Vector3(-1145.9, -1991.1, 13.2)], 2.0,
			func(): return not host.player_control or f1_sub.call() >= 6 or f1.call() != 10)) \
		.wait_until(func(): return (f1_sub.call() >= 6 and host.player_control) or f1.call() != 10).wait_frames(60) \
		.drive_to(Vector3(-1060.0, -2000.0, 13.5), 8.0).drive_to(Vector3(-700.0, -1500.0, 20.0), 15.0) \
		.drive_to(Vector3(-650.0, -300.0, 35.0), 15.0).drive_to(Vector3(-845.0, 120.0, 55.0), 12.0) \
		.drive_to(Vector3(-828.6, 172.4, 69.4), 5.0) \
		.wait_until(func(): return f1.call() >= 12 or f1.call() < 0)

var _drive_leg := 0
## A drive through points that stops as soon as `cond` holds (a plan step's per-frame callable; true when done).
func _drive_until(points: Array, speed: float, cond: Callable) -> bool:
	if cond.call() or _drive_leg >= points.size():
		_drive_leg = 0
		return true
	if sp._drive_step(points[_drive_leg], speed, 1.0 / 30.0):
		_drive_leg += 1
	return false

## family1's highway chase, per frame: Michael shoots from the car at the men fighting Franklin on the boat (statics
## 3224 / 3225: the first one's wound ends the first fight at 0x1D5EE, the second must be down before the fight
## timer runs out at 0x1DC81 or Franklin is thrown off), then at any other man on the boat (within 10 m of the
## boat, static 3048) or hostile within 45 m; one pistol round every 0.6 s, as fight() does (TEST ONLY).
func _family1_tick(f: int) -> void:
	if f % 18 != 0:
		return
	var boat: Node3D = host.entity(_stage("family1", 3048))
	var me := sp.player_pos()
	var target := 0
	var bd := 45.0
	for k in host.entity_handles():
		if not host.is_ped(k) or k == host.player_handle() or host.combat.is_dead(k):
			continue
		var nm: String = host.model_name(host.entity_model(k))
		if nm.begins_with("player_") or nm.begins_with("ig_") or nm.begins_with("cs_"):
			continue
		var g: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(k)))
		var p := Vector3(g[0], g[1], g[2])
		var on_boat: bool = boat != null and NativesWorld.gpos(host.entity(k)).distance_to(NativesWorld.gpos(boat)) < 10.0
		if k == _stage("family1", 3224) and host.combat.health(k) < 200.0:
			continue  # one wound is what the first fight waits for
		if not on_boat and not host.combat.hates(k, host.player_handle()):
			continue
		var d := p.distance_to(me)
		if d < bd:
			bd = d
			target = k
	if target != 0:
		var info := WeaponData.get_info("WEAPON_PISTOL")
		host.combat.damage(target, ScriptCombat.damage_at(info, 15.0) if not info.is_empty() else 26.0, host.player_handle(), YscVm.joaat("WEAPON_PISTOL"))
		sp.notes.push_back("f %d family1: shot %d (%s)%s" % [f, target, host.model_name(host.entity_model(target)), " dead" if host.combat.is_dead(target) else ""])

## family1's boom catch as the mission sees it (missions round 19, diagnostics): every 15 frames from substage 24 to 30
## (static 5919), the catch scene's origin offset (static 3311, decaying to under 1.15 m by phase 0.024, 0x21B93), the
## scene 3248's phase, Jimmy (3228), the car's rear seat (3044's seat_pside_r) and the boom bone (3048's misc_e).
var _f1_sub_last := -1
func _family1_catch_log(f: int) -> void:
	var sub := _stage("family1", 5919)
	if sub != _f1_sub_last:
		out.store_line("f %d family1 substage %d -> %d" % [f, _f1_sub_last, sub])
		_f1_sub_last = sub
	if sub < 24 or sub > 30 or f % 15 != 0:
		return
	var r := _row("family1")
	if r.is_empty():
		return
	var st: Array = host.vm.thread_statics(r[0])
	var fl := func(i: int) -> float: return host.vm.as_float(st[i])
	const EB := preload("res://scripts/script_vm/entity_bones.gd")
	var car := int(st[3044])
	var boat := int(st[3048])
	var seat := EB.bone_world(host, car, EB.bone_index(host, car, "seat_pside_r")).origin if host.entity(car) != null else Vector3.ZERO
	var boom := EB.bone_world(host, boat, EB.bone_index(host, boat, "misc_e")) if host.entity(boat) != null else Transform3D.IDENTITY
	var sc := int(st[3248])
	out.store_line("f %d family1 catch sub %d off3311 (%.2f, %.2f, %.2f) scene %d phase %.3f jimmy %s seat %s boom %s yaw %.1f 3296 %s 3298 %s" % [f, sub,
		fl.call(3311), fl.call(3312), fl.call(3313), sc, float(host.scenes.get(sc, {}).get("phase", -1.0)), str(_gta_of(int(st[3228]))),
		str(NativesWorld.to_gta(seat)), str(NativesWorld.to_gta(boom.origin)), rad_to_deg(boom.basis.get_euler(EULER_ORDER_YXZ).y),
		str(_gta_of(int(st[3296]))), str(_gta_of(int(st[3298])))])

## family1 substage 26 (Jimmy hanging off the boom): the car has to sit under him, at the point the mission keeps as an
## offset in the boat's frame (static vector `offset_static`, 0x21D2F), matching the boat's speed; the scripted driver
## holds it there each frame (TEST ONLY: the player's driving). True once the substage has moved on.
func _hold_at_boat(script: String, boat_static: int, offset_static: int) -> bool:
	var r := _row(script)
	# 26 the wait under Jimmy, 27 the drop, 28 the catch (missions round 19: the player keeps the car under him until he lands)
	if r.is_empty() or _stage(script, 5919) < 26 or _stage(script, 5919) > 28:
		return true
	var boat: Node3D = host.entity(_stage(script, boat_static))
	var mine: int = host.ped_vehicle(host.player_handle())
	var car: Node3D = host.entity(mine)
	if boat == null or car == null:
		return false
	var st: Array = host.vm.thread_statics(r[0])
	var off := Vector3(host.vm.as_float(st[offset_static]), host.vm.as_float(st[offset_static + 1]), 0.2)
	var yaw := NativesWorld.gyaw(boat)
	var bp: Array = NativesWorld.to_gta(NativesWorld.gpos(boat))
	var at := Vector3(bp[0] + off.x * cos(yaw) - off.y * sin(yaw), bp[1] + off.x * sin(yaw) + off.y * cos(yaw), bp[2] + off.z)
	# 27 (the drop) and 28: the player steers under the falling Jimmy (missions round 19, TEST ONLY): the car moved
	# sideways so its rear seat's frame meets where onBoom_dropToCar_J ends (the helper object 3298 on the boom's misc_e,
	# as the mission computes it at 0x1EF00), i.e. the catch scene's origin offset (static 3311) starts near 0
	if _stage(script, 5919) >= 27:
		const EB := preload("res://scripts/script_vm/entity_bones.gd")
		var helper: Node3D = host.entity(int(st[3298]))
		var carh := mine
		if helper != null:
			var drop := host.anim_initial_offset("missfam1_yachtbattleonyacht02_", "onboom_droptocar_j",
				Vector3(NativesWorld.to_gta(NativesWorld.gpos(helper))[0], NativesWorld.to_gta(NativesWorld.gpos(helper))[1], NativesWorld.to_gta(NativesWorld.gpos(helper))[2]),
				EB.gta_rotation(NativesWorld.gxform(helper).basis), 1.0).origin
			var seat0 := EB.bone_world(host, carh, EB.bone_index(host, carh, "seat_pside_r"))
			var intro := seat0 * host.scene_mover("missfam1_yachtbattleincar02_", "jimmyincar_intro", 0.0).origin
			var d: Vector3 = drop - intro
			# no further than the drop start's own tolerance: the car within 2 m of the target in the boat's frame (0x21D08)
			var base := NativesWorld.to_godot(at.x, at.y, at.z)
			var want: Vector3 = NativesWorld.gpos(car) + Vector3(d.x, 0.0, d.z) - base
			var bl: Vector3 = NativesWorld.gxform(boat).basis.inverse() * Vector3(want.x, 0.0, want.z)
			bl = Vector3(clampf(bl.x, -1.9, 1.9), 0.0, clampf(bl.z, -1.9, 1.9))
			var w2: Vector3 = NativesWorld.gxform(boat).basis * bl
			var dg: Array = NativesWorld.to_gta(base + Vector3(w2.x, 0.0, w2.z))
			at = Vector3(dg[0], dg[1], at.z)
	NativesWorld.set_gpos(car, NativesWorld.to_godot(at.x, at.y, at.z))
	NativesWorld.set_gyaw(car, yaw)
	host.move_entity(host.player_handle(), NativesWorld.to_godot(at.x, at.y, at.z + 0.5))
	host.entity_state(mine)["speed"] = float(host.entity_state(_stage(script, boat_static)).get("speed", 0.0))
	return false

## The nearest vehicle (not the player's) playing a vehicle recording within r m of the player, 0 if none.
func _recorded_vehicle(r: float) -> int:
	var me := sp.player_pos()
	var mine: int = host.ped_vehicle(host.player_handle())
	var best := 0
	var bd := r
	for h in host.entity_handles():
		if h == mine or host.entity_kind(h) != "vehicle" or not host.playback_going_on(h):
			continue
		var g: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(h)))
		var d := Vector3(g[0], g[1], g[2]).distance_to(me)
		if d < bd:
			bd = d
			best = h
	return best

## armenian3 from its intro on (stage static 354).
func _armenian3_steps() -> void:
	var a3 := func() -> int: return _stage("armenian3", 354)
	# stage 2: to Michael's house in Rockford Hills (the blip at (-853.3, 178.8)), on foot
	sp.wait_until(func(): return a3.call() >= 2) \
		.walk_to(Vector3(-200.0, -1000.0, 30.0), 8.0).walk_to(Vector3(-600.0, -300.0, 36.0), 8.0) \
		.walk_to(Vector3(-853.3, 160.0, 66.0), 8.0).walk_to(Vector3(-853.3, 178.8, 69.6), 3.0) \
		.wait_until(func(): return a3.call() >= 3 or a3.call() < 0)
	# stage 3: the front door is locked; round the side and up onto the roof by the open bathroom window (the
	# angled area (-803.0, 169.5, 75.7)-(-802.3, 167.6, 79.1)); the mission walks the player to the climb-in clip's start
	# (TASK_GO_STRAIGHT_TO_COORD) and stage 4 plays climb_in_window_v2
	sp.walk_to(Vector3(-835.0, 160.0, 70.0), 3.0).walk_to(Vector3(-805.0, 165.0, 72.0), 3.0) \
		.walk_to(Vector3(-802.1, 167.0, 76.4), 2.0) \
		.wait_until(func(): return a3.call() >= 5 or a3.call() < 0)
	# stage 5: through the house to the garage, into the car the mission keeps in static 197
	sp.walk_to(Vector3(-806.0, 175.0, 76.4), 2.0).walk_to(Vector3(-808.0, 182.0, 72.0), 2.0) \
		.follow_static("armenian3", 197, func(): return _near_static("armenian3", 197, 3.0), 2.0) \
		.enter_static("armenian3", 197) \
		.wait_until(func(): return a3.call() >= 6 or a3.call() < 0)
	# stage 6: out of the garage and the gate, toward the dealership
	sp.wait_frames(60).drive_to(Vector3(-815.0, 175.0, 71.5), 4.0).drive_to(Vector3(-845.0, 158.0, 66.5), 6.0) \
		.drive_to(Vector3(-845.0, 120.0, 55.0), 10.0) \
		.drive_to(Vector3(-700.0, 0.0, 38.0), 15.0).drive_to(Vector3(-300.0, -700.0, 33.0), 15.0) \
		.drive_to(Vector3(-300.0, -1100.0, 24.0), 15.0) \
		.drive_to(Vector3(-200.0, -1141.0, 24.0), 12.0) \
		.drive_to(Vector3(-148.8, -1149.9, 23.7), 6.0) \
		.wait_until(func(): return a3.call() >= 9 or a3.call() < 0)
	# stage 9: ramming speed, through the showroom window (the angled area (-54.0, -1098.5)-(-57.8, -1092.0))
	sp.wait_frames(60).drive_to(Vector3(-110.0, -1130.0, 25.5), 15.0).drive_to(Vector3(-70.0, -1108.0, 25.5), 15.0) \
		.drive_to(Vector3(-56.0, -1095.3, 26.4), 12.0) \
		.wait_until(func(): return a3.call() >= 11 or a3.call() < 0)
	# stage 11, as Michael: beat up Simeon (static 192) until he is injured or below 170 health (0x2D4B), then
	# Armenian_3_mcs_9_concat and the mission's pass
	sp.wait_frames(30).follow_static("armenian3", 192, func(): return _near_static("armenian3", 192, 1.6), 1.2) \
		.wait_until(func(): return _punch("armenian3", 192) or a3.call() >= 12 or a3.call() < 0) \
		.wait_until(func(): return a3.call() >= 12 or a3.call() < 0)

## armenian2 from Simeon's call on: to the dealership's door trigger (on foot from where the player is when
## `teleport` is false; the harness's old shortcut put the player 200 m south first), the drive, the alley, the fight.
func _armenian2_queue(teleport: bool) -> void:
	if teleport:
		_set_player_now(Vector3(350.0, -1150.0, 29.0))
		sp.wait_until(func(): return _call_done).walk_to(Vector3(-27.5, -1235.0, 26.5), 5.0)
	else:
		# from Franklin's house: north to 215 m short of the dealership (comms_controller holds Simeon's call while the
		# player is within 175 m of it), wait there until the call has been answered and has ended, then on
		sp.walk_to(Vector3(350.0, -1150.0, 29.0), 5.0).wait_until(func(): return _call_done).walk_to(Vector3(-27.5, -1235.0, 26.5), 5.0)
	sp.walk_to(Vector3(-27.5, -1085.1, 26.5), 3.0) 		.wait_until(func(): return not _row("armenian2").is_empty()) 		.wait_until(func(): return _cut_finished("armenian_2_int")) 		.wait_frames(30).enter_vehicle(-1) 		.wait_until(func(): return _buddy_seated("armenian2", 1117)) 		.drive_to(Vector3(-1141.1, -1576.8, 3.3), 15.0) 		.wait_until(func(): return _stage("armenian2", 1084) >= 2) 		.wait_frames(60).exit_vehicle() 		.stand_ahead("armenian2", 1470, 10.0, func(): return _stage("armenian2", 455) == 1 or _stage("armenian2", 1470) == 0) 		.follow_static("armenian2", 1117, func(): return _stage("armenian2", 1131) != 0) 		.follow_static("armenian2", 1131, func(): return host.entity_state(_stage("armenian2", 1131)).has("event_cool"), 0.3) 		.wait_frames(300) 		.follow_static("armenian2", 1117, func(): return _cond("armenian2", 73) or _stage("armenian2", 1084) >= 3, 3.0) 		.walk_to(Vector3(-1073.8, -1675.3, 3.5)) 		.wait_until(func(): return _stage("armenian2", 1084) >= 7)
	_armenian2_fight_to_end()

func _plan_armenian2(frames: int) -> void:
	if _arg("nomc", "") != "":  # diagnostics
		host.vm.register("IS_MISSION_COMPLETE_READY_FOR_UI", func(_v, _t, _a: Array) -> Variant: return 0)
	var arm1_pass := -1
	for f in frames:
		if f == 400:
			_pass("prologue1")
		# armenian1 passes after its intro cutscene (armenian_1_int ends ~frame 7945; passed mid-cutscene, the cutscene keeps playing)
		if arm1_pass < 0 and f == 8200:
			arm1_pass = f
			_pass("armenian1")
		# answer Simeon's call: CELLPHONE_SELECT once the phone has been up 40 frames
		_answer_call(f)
		if f == arm1_pass + 900 and arm1_pass > 0:
			# to Simeon's dealership on foot (from the south), into the door trigger
			_armenian2_queue(true)
		# --die-at-stage=N: the player is killed once the mission reaches stage N (the fail / retry path)
		var die := int(_arg("die-at-stage", "-1"))
		if die >= 0 and not _died and _stage("armenian2", 1084) == die:
			_died = true
			_died_frame = f
			sp.steps.clear()
			host.combat.damage(host.player_handle(), 1000.0, 0, 0)
			out.store_line("f %d player killed at stage %d" % [f, die])
		if _died and f % 30 == 0:
			out.store_line("f %d fail: replay g102486=%d armenian2 %s" % [f, gv.call(102486), "running" if not _row("armenian2").is_empty() else "-"])
		# --retry: accept the replay screen's retry (INPUT_FRONTEND_ACCEPT) every second while armenian2 is not running
		# after the retry the mission restarts at its stage-7 checkpoint: the player fights again from there
		if _died and not _retried and _arg("retry", "") != "" and _stage("armenian2", 1084) == 7 and gv.call(102486) != 13 and f > _died_frame + 300 and _relaunched:
			_retried = true
			out.store_line("f %d retried from the checkpoint (stage 7)" % f)
			_armenian2_fight_to_end()
		if _died and _stage("armenian2", 1084) < 0:
			_relaunched = true
		if _died and not _retried and _arg("retry", "") != "" and f % 30 == 15:
			host.controls[201] = [true, true, false]
		elif _died and not _retried and f % 30 == 17:
			host.controls[201] = [false, false, true]
		_step(f, "armenian2")
		_track_stage(f, "armenian2", 1084)

var _end_frame := -1
var _track_last := Vector3.INF
var _died := false
var _died_frame := 0
var _retried := false
var _relaunched := false

## armenian2 from its stage 7 on: the Vagos fight, the biker's bike (stage 9), the ride to the drop-off (stage 10).
func _armenian2_fight_to_end() -> void:
	sp.fight(func(): return _stage("armenian2", 1084) >= 8 or _stage("armenian2", 1084) < 0 or _cond("armenian2", 121)) \
		.wait_until(func(): return _stage("armenian2", 1084) >= 9 or _stage("armenian2", 1084) < 0) \
		.follow_static("armenian2", 1476, func(): return _near_static("armenian2", 1476, 3.0), 2.0) \
		.enter_static("armenian2", 1476) \
		.wait_until(func(): return _buddy_seated("armenian2", 1117) or _stage("armenian2", 1084) >= 10) \
		.wait_until(func(): return _stage("armenian2", 1084) >= 10) \
		.drive_to(Vector3(-6.62, -1393.36, 28.32), 18.0) \
		.wait_until(func(): return _stage("armenian2", 1084) >= 11 or _stage("armenian2", 1084) < 0)
var _trk := {}  # script -> {"last", "from", "ran", "end", "stat0"}
## Logs each stage change of the watched mission (static stage index) with its frame and duration, and the end.
func _track_stage(f: int, script: String, idx: int) -> void:
	var k: Dictionary = _trk.get_or_add(script, {"last": -2, "from": 0, "ran": false, "end": -1, "stat0": -1})
	var st := _stage(script, idx)
	# a stage static may hold a negative stage while the thread runs (family2's static 92: -1, its setup case); only a
	# missing thread is the end
	var running := not _row(script).is_empty()
	if not running:
		st = -9
	if st >= 0 and not k.ran:
		k.ran = true
		k.stat0 = int(host.stats.get(1759708442, 0))
		k.all0 = _stat_any(ALL_PASSED_STAT)
	if k.end >= 0 and f == k.end + 90:  # flow_controller books the pass a few frames after the thread ends
		var now := int(host.stats.get(1759708442, 0))
		# flow_controller 0x30501 books a pass into the stats its mission's flags (g93249[m].f_11) name: family2 raises
		# the all-missions counter (ALL_PASSED_STAT) and Michael's, not SP1_MISSIONS_PASSED (missions round 22)
		var all_now := _stat_any(ALL_PASSED_STAT)
		out.store_line("%s ended at frame %d: %s (SP1_MISSIONS_PASSED %d -> %d, missions passed %d -> %d)" % [script, k.end,
			"MISSION PASSED" if now > k.stat0 or all_now > int(k.get("all0", 0)) else "not booked", k.stat0, now,
			int(k.get("all0", 0)), all_now])
		_ended[script] = k.end
		_booked[script] = now > k.stat0 or all_now > int(k.get("all0", 0))
		k.end = -1
	if st == k.last:
		return
	if k.last >= 0 or (k.ran and k.last > -9 and k.last != -2):
		out.store_line("%s stage %d took %.1f s (frames %d-%d)" % [script, k.last, (f - k.from) / 30.0, k.from, f])
	if st >= 0 or (running and k.ran):
		out.store_line("%s stage %d at frame %d" % [script, st, f])
	elif k.ran:
		k.end = f
	k.last = st
	k.from = f

var _ended := {}  # script -> the frame its thread ended
var _booked := {}  # script -> whether flow_controller booked its end as a pass (the "ended at frame" line)
var _fail_text := {}  # script -> the first fail text shown while it ran (the run's verdict)
## The stat flow_controller raises on every story pass so far (the saves: arm3 4, fam1 5, franklin0 6, family3 7,
## family2 8); tonya1 (Strangers and Freaks) leaves it.
const ALL_PASSED_STAT := -1055525200
func _stat_any(h: int) -> int:
	return int(host.stats.get(h, host.stats.get(h & 0xFFFFFFFF, 0)))

## The flow saw the mission pass: flow_controller's SP1_MISSIONS_PASSED stat (joaat 1759708442) reached 2.
func _passed_flag() -> bool:
	return int(host.stats.get(1759708442, 0)) >= 2

func _set_player_now(p: Vector3) -> void:
	host.move_entity(host.player_handle(), NativesWorld.to_godot(p.x, p.y, p.z))

## Round 25: how long each requested script ped model took to stream in (REQUEST_MODEL -> HAS_MODEL_LOADED), and
## models let go before they were in. One line per model when it settles; the 600-frame line lists those still out.
var _model_wait := {}   ## model hash -> the frame it was first seen requested and not in
func _model_wait_tick(f: int) -> void:
	for m in host._requested.keys():
		if not host.model_known(m) or not host.is_ped_model(m):
			continue
		if host.model_loaded(m):
			if _model_wait.has(m):
				out.store_line("f %d model %s in, %d frames after its REQUEST_MODEL" % [f, host.model_name(m), f - int(_model_wait[m])])
				_model_wait.erase(m)
		elif not _model_wait.has(m):
			_model_wait[m] = int(host._requested[m])
	for m in _model_wait.keys():
		if not host._requested.has(m):
			out.store_line("f %d model %s released before it was in (%d frames)" % [f, host.model_name(m), f - int(_model_wait[m])])
			_model_wait.erase(m)

## Whether the cutscene runtime has played the named cutscene to its end.
## --test-cash=N (missions round 24, TEST ONLY; user OK 10-31 "if you need money you can always give it like 50000
## for testing purposes"): the current character's cash set to N once the scripts run, through the game's own cash
## path (the SPn_TOTAL_CASH stat and the SP cash library's cache g62237[sp], as Wallet does), so money gates (drf1's
## $500 session, mission_triggerer_A 0x843B) can be passed headless. Never in the game: free roam starts at $0 and no
## game code gives money. The real payout before drf1 is not found yet. Saves this run writes are renamed
## <slot>_test_cash and carry meta.test_cash (_mark_test_cash_saves), so they are never taken for a real chain's.
const Wallet := preload("res://scripts/money/wallet.gd")
var _test_cash_done := false
var _run_started_unix := Time.get_unix_time_from_system()
func _test_cash_tick(f: int) -> void:
	if _test_cash_done or _arg("test-cash", "") == "" or f < 60 or host.thread_rows().is_empty():
		return
	_test_cash_done = true
	var sp_i := Wallet.sp_of(host)
	var amount := int(_arg("test-cash", "0"))
	var before := int(host.stats.get(Wallet.cash_key(sp_i), 0))
	host.stats[Wallet.cash_key(sp_i)] = amount
	Wallet._sync_cache(host, sp_i, amount)
	out.store_line("f %d TEST CASH INJECTION: SP%d_TOTAL_CASH and cash cache g62237[%d] %d -> %d (--test-cash, not the game's)" % [f, sp_i, sp_i, before, amount])

func _mark_test_cash_saves() -> void:
	if _arg("test-cash", "") == "":
		return
	var d := SaveGame.dir()
	for fn in DirAccess.get_files_at(d):
		if not fn.ends_with(SaveGame.EXT) or fn.contains("_test_cash"):
			continue
		var path := "%s/%s" % [d, fn]
		if FileAccess.get_modified_time(path) < int(_run_started_unix):
			continue
		var data = JSON.parse_string(FileAccess.get_file_as_string(path))
		if not data is Dictionary:
			continue
		var meta: Dictionary = data.get("meta", {})
		meta["test_cash"] = int(_arg("test-cash", "0"))
		data["meta"] = meta
		var slot := fn.trim_suffix(SaveGame.EXT) + "_test_cash"
		SaveGame.write_file(slot, data)
		DirAccess.remove_absolute(path)
		out.store_line("save %s written in a --test-cash run: kept as %s (meta.test_cash)" % [fn, slot])

## TEST ONLY (missions round 24): lester1's detonator, pressed as a player would. The sofa (0xDC9F) wants the phone up
## (g21649.f_1 > 3: 1 disabled, 3 away, 4 coming up, 6+ apps; round 25: g9502 bit 14 is cellphone_flashhand's
## "phone in water" bit (0x16D5), not "raised"; the driver now waits for f_1 > 3 with the phone script running) and the contact called
## (g8817, set by appContacts 0xC183 from its own sorted list g21655 at the movie's highlighted row) to be 129.
## Each step waits for the phone scripts' own state before the next press: up (INPUT_PHONE 27), then the home screen's
## Contacts (slot 4, CELLPHONE_SELECT 176) once raised, then the list's "Detonate" row once appContacts has filled it.
var _l1_ph := 0
var _l1_ph_at := 0
func _l1_phone_tick(f: int) -> void:
	for c in [27, 176, 177]:
		host.controls[c] = [false, false, host.controls.get(c, [false])[0]]
	var f1: int = gv.call(21650)
	var raised: bool = (gv.call(9502) >> 14) & 1 == 1
	var fh: bool = not _row("cellphone_flashhand").is_empty()
	var ac: bool = not _row("appcontacts").is_empty()
	if f % 30 == 0:
		var v2 := _phone_slots.keys().filter(func(k): return String(k).begins_with("2|"))
		out.store_line("f %d lester1 phone: step %d f_1 %d raised %s flashhand %s appContacts %s g8817 %d sofa %d list %d rows" % [f,
			_l1_ph, f1, raised, fh, ac, gv.call(8817), _stage("lester1", 3059), v2.size()])
	var since := f - _l1_ph_at
	match _l1_ph:
		0:  # phone away: take it out
			if not fh and since > 30:
				host.controls[27] = [true, true, false]
				if _arg("trace-on-press", "") != "" and _press_trace_until < 0:
					_press_trace_until = f + int(_arg("trace-on-press", "").get_slice(":", 1))
				_l1_ph = 1
				_l1_ph_at = f
		1:  # wait until it is fully raised and the home screen is up
			if fh and f1 > 3 and since > 20:
				for k in _phone_slots.keys():
					if String(k).begins_with("2|"):
						_phone_slots.erase(k)
				_phone_select(4)
				host.controls[176] = [true, true, false]
				_l1_ph = 2
				_l1_ph_at = f
			elif since > 300:
				_l1_ph = 0
				_l1_ph_at = f
		2:  # the contacts app fills its list (SET_DATA_SLOT view 2)
			var slot := -1
			for k in _phone_slots:
				if String(k).begins_with("2|") and String(_phone_slots[k]).to_upper().contains("DETONAT"):
					slot = int(String(k).get_slice("|", 1))
			if slot >= 0 and since > 20:
				_phone_select(slot)
				host.controls[176] = [true, true, false]
				out.store_line("f %d lester1: calling list row %d (%s)" % [f, slot, _phone_slots["2|%d" % slot]])
				_l1_ph = 3
				_l1_ph_at = f
			elif since > 240:
				out.store_line("f %d lester1: no Detonate row; list %s" % [f, str(_phone_slots.keys().filter(func(k): return String(k).begins_with("2|")).map(func(k): return _phone_slots[k])).left(1500)])
				host.controls[177] = [true, true, false]
				_l1_ph = 0
				_l1_ph_at = f
		3:
			if since == 60:
				out.store_line("f %d lester1: g8817 after the call %d" % [f, gv.call(8817)])
			if since > 400:
				_l1_ph = 0
				_l1_ph_at = f

## Headless phone (--ui=phone): the item the phone movie reports highlighted on the next select.
func _phone_select(i: int) -> bool:
	if phone != null:
		phone.selection = i
	return true

## armenian2's condition table (static 705: id, active, set, ...): the condition's set flag.
func _cond(script: String, id: int) -> bool:
	var r := _row(script)
	if r.is_empty():
		return false
	var st: Array = host.vm.thread_statics(r[0])
	for i in int(st[705]):
		if int(st[706 + 7 * i]) == id:
			return int(st[708 + 7 * i]) != 0
	return false

## A mission's stage static, -1 while it is not running.
func _stage(script: String, static_index: int) -> int:
	var r := _row(script)
	return int(host.vm.thread_statics(r[0])[static_index]) if not r.is_empty() else -1

## The buddy a mission keeps in a static (its ped handle) sits in the player's vehicle.
func _buddy_seated(script: String, static_index: int) -> bool:
	var r := _row(script)
	if r.is_empty():
		return false
	var b := int(host.vm.thread_statics(r[0])[static_index])
	var pv: int = host.ped_vehicle(host.player_handle())
	return b != 0 and pv != 0 and host.ped_vehicle(b) == pv

## What the run loaded (converter/godot/pack_story.gd packs it for the headset): exported model names by kind, clip
## dictionaries, cutscenes, vehicle recordings, waypoint routes.
func _write_assets(path: String) -> void:
	var doc := {"peds": [], "props": [], "vehicles": [], "anims": [], "cutscenes": [], "recordings": [], "waypoints": []}
	for mh in host._requested:
		var nm: String = host.model_name(int(mh))
		var kind: String = host.model_class(int(mh))
		if nm != "" and kind != "":
			doc[{"ped": "peds", "object": "props", "vehicle": "vehicles"}[kind]].push_back(nm)
	var dicts := {}
	for d in host.anim_dicts:
		dicts[String(d).to_lower()] = true
	for e in host.scene_log:  # synchronized-scene clips
		dicts[String(e[3])] = true
	var plan := String(_arg("plan", "armenian2"))
	var missions: Array = CHAIN.map(func(m): return m[0]) if plan == "chain" else [plan]
	for d in DirAccess.get_directories_at(ClipDicts.ANIMS_DIR):
		for mission in missions:
			# the mission's own dictionaries (missprologue*, missarmenian1*: prologue1's are named without the 1,
			# family1's and franklin0's by their short names, missfam1* / missfra0*)
			var short := {"prologue1": "missprologue", "family1": "missfam1", "franklin0": "missfra0"}
			if d.begins_with("miss" + String(mission)) or (short.has(mission) and d.begins_with(short[mission])):
				dicts[d] = true
	for d in dicts:
		if ClipDicts.has_dict(d):
			doc.anims.push_back(d)
	for c in host.cutscenes_requested:
		doc.cutscenes.push_back(c)
	for k in host._recordings:
		var parts := String(k).split("|")
		doc.recordings.push_back(VehicleRecording.file_name(parts[0], int(parts[1])))
	for r in NativesWaypoints.ever_requested:
		doc.waypoints.push_back(r)
	doc["player_model"] = host.player_model
	# + the switch scenes' assets (converter/timetable_assets.py, round 16): any free-roam switch can play one, and no
	# mission run requests them, so every story list carries them; Trevor's (converter/trevor_scenes.py, 10-27) too
	for tt_path in ["res://build/story_assets_timetable.json", "res://build/story_assets_trevor_scenes.json"]:
		var tt = JSON.parse_string(FileAccess.get_file_as_string(tt_path)) if FileAccess.file_exists(tt_path) else null
		if tt is Dictionary:
			for k in tt:
				if doc.get(k) is Array and tt[k] is Array:
					for n in tt[k]:
						if not (doc[k] as Array).has(n):
							doc[k].push_back(n)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(doc, "\t"))
		out.store_line("assets -> %s: %s" % [path, str(doc.keys().map(func(k): return "%s %d" % [k, (doc[k] as Array).size() if doc[k] is Array else 1]))])

## The bike a script keeps in static 1476 has no living rider.
func _bike_free() -> bool:
	var bike := _stage("armenian2", 1476)
	if bike <= 0:
		return false
	for h in host.entity_handles():
		if host.is_ped(h) and h != host.player_handle() and host.ped_vehicle(h) == bike and not host.combat.is_dead(h):
			return false
	return true

## The player stands within `r` m of the entity a script keeps in a static.
func _near_static(script: String, static_index: int, r: float) -> bool:
	var n: Node3D = host.entity(_stage(script, static_index))
	if n == null:
		return false
	var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
	return Vector3(g[0], g[1], g[2]).distance_to(sp.player_pos()) < r

func _cut_finished(nm: String) -> bool:
	var rt = host.cutscene_runtime
	return rt != null and String(rt.cut_name) == nm and int(rt.state) == 3
## The scripted player has lost the police (test only: no police AI runs headless).
func _clear_wanted() -> bool:
	if host.wanted_level() > 0:
		sp.notes.push_back("f %d wanted %d cleared (scripted evasion)" % [host.vm.frame, host.wanted_level()])
		host.set_wanted_level(0)
	return true

## A living ped that hates the player stands within r m of the player.
func _hostile_near(r: float) -> bool:
	var me := sp.player_pos()
	for k in host.entity_handles():
		if not host.is_ped(k) or k == host.player_handle() or host.combat.is_dead(k):
			continue
		if not host.combat.hates(k, host.player_handle()):
			continue
		var g: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(k)))
		if Vector3(g[0], g[1], g[2]).distance_to(me) < r:
			return true
	return false

## Advances on foot through points, clearing hostiles within r m before each leg (a shoot-out on the move).
## prologue1's street (stage 11) checks that its two crew characters (statics 674 / 675) stay within 75 m of each other
## (0x9A453, "PRO_TEAM", then the fail "PRO_FLEFT"). The AI crew member advances on his own: the mission moves his
## defensive sphere along the street as the cops fall (0x88630 / 0x88B1B, scripts round 8); --bring-crew=1 brings him
## 8 m behind the player after each leg as round 7's harness did (TEST ONLY, diagnostics).
func _advance_fighting(points: Array, r: float, done: Callable) -> void:
	for p in points:
		sp.fight(func(): return done.call() or not _hostile_near(r), r).walk_to(p, 3.0) \
			.wait_until(func(): return _arg("bring-crew", "") == "" or _bring_crew("prologue1", [674, 675], 8.0))

var _punch_t := 0
## The scripted player's fists (TEST ONLY, as fight() is its gun): every 0.6 s while within 1.6 m of the ped a mission
## keeps in a static, INPUT_MELEE_ATTACK_LIGHT and the unarmed weapon's damage (ScriptCombat.damage, WEAPON_UNARMED
## from weapons.meta); true once the ped is injured.
func _punch(script: String, static_index: int) -> bool:
	var h := _stage(script, static_index)
	if h <= 0 or host.entity(h) == null:
		return false
	if host.combat.is_dead(h) or int(host.entity_state(h).get("injured", 0)) != 0:
		return true
	_punch_t += 1
	if _punch_t % 18 == 0 and _near_static(script, static_index, 1.6):
		host.controls[140] = [true, true, false]
		var info := WeaponData.get_info("WEAPON_UNARMED")
		host.combat.damage(h, ScriptCombat.damage_at(info, 1.0) if not info.is_empty() else 10.0, host.player_handle(), YscVm.joaat("WEAPON_UNARMED"))
	elif _punch_t % 18 == 2:
		host.controls[140] = [false, false, true]
	return false

func _bring_crew(script: String, statics: Array, behind: float) -> bool:
	var me := sp.player_pos()
	for s in statics:
		var h := _stage(script, int(s))
		if h > 0 and h != host.player_handle() and host.entity(h) != null and not host.combat.is_dead(h):
			var g: Array = NativesWorld.to_gta(NativesWorld.gpos(host.entity(h)))
			var d := Vector2(me.x - float(g[0]), me.y - float(g[1]))
			if d.length() > behind:
				var at := me - Vector3(d.normalized().x, d.normalized().y, 0.0) * behind
				host.move_entity(h, NativesWorld.to_godot(at.x, at.y, me.z))
				sp.notes.push_back("f %d brought crew %d to %s (test only)" % [host.vm.frame, h, str(at.snapped(Vector3.ONE * 0.1))])
	return true

## A text label's words from the exported tables (the run log only; empty without them).
func _txt(label: String) -> String:
	var gt = host._gfx_text()
	if gt == null or not host.text_tables_available():
		return ""
	var tables := PackedStringArray(["global"])
	for slot in host.conversation.text_blocks:
		tables.push_back(String(host.conversation.text_blocks[slot]))
	return "\"%s\"" % String(gt.raw(label, tables)).left(120)

## A route a mission keeps as angled areas (three static arrays: start points, end points, widths; prologue1's drive:
## 452 / 495 / 538), as points to drive through: each area's centre line, start then end.
func _area_route(script: String, starts: int, ends: int) -> Array:
	var r := _row(script)
	if r.is_empty():
		return []
	var s: Array = host.vm.thread_statics(r[0])
	var pts := []
	for i in int(s[starts]):
		var a := Vector3(host.vm.as_float(s[starts + 1 + 3 * i]), host.vm.as_float(s[starts + 2 + 3 * i]), host.vm.as_float(s[starts + 3 + 3 * i]))
		var b := Vector3(host.vm.as_float(s[ends + 1 + 3 * i]), host.vm.as_float(s[ends + 2 + 3 * i]), host.vm.as_float(s[ends + 3 + 3 * i]))
		pts.push_back(a)
		pts.push_back(Vector3(b.x, b.y, a.z))  # the second point's z is the area's top
	return pts
