extends SceneTree
## Headless checks of the script VMs (the GDScript reference YscVm and the
## GDExtension YscVmNative).
##  * conformance (synthetic, always): both VMs run the fixtures in
##    tests/fixtures (our own bytecode, `python -m gta5.ysc_export --fixtures`)
##    and must reproduce the Python reference's thread states, statics,
##    globals, text labels and native call sequence (expected.json);
##  * equivalence (gamedata/scripts present): both VMs boot startup -> main on
##    the real story scripts in lockstep with the same natives; every frame's
##    native calls and the final globals, threads and statics must match;
##  * benchmark (gamedata/scripts present): the boot on the GDExtension VM.
## Run: Godot --headless --path . --script res://scripts/script_vm/tests/test_script_vm.gd
##      [-- --frames=1200 --equiv-frames=150 --trace=N]

const FIXTURES := "res://scripts/script_vm/tests/fixtures"
const NativesSystem := preload("res://scripts/script_vm/natives/natives_system.gd")
const NativesMisc := preload("res://scripts/script_vm/natives/natives_misc.gd")
const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

var fails := 0
var _bytes := PackedByteArray()

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _arg(name: String, def: int) -> int:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return int(a.get_slice("=", 1))
	return def

func _init() -> void:
	_bytes.resize(8)
	var have_native := ClassDB.class_exists("YscVmNative")
	check(have_native, "GDExtension YscVmNative loaded (scripts/script_vm/native/build.ps1)")
	conformance(false)
	if have_native:
		conformance(true)
	mission_geometry()
	controls()
	ui_and_interiors()
	conversations()
	core_natives()
	script_cam_view()
	long_switch()
	tow_truck()
	attachments()
	ropes_and_rayfire()
	if DirAccess.dir_exists_absolute("res://gamedata/scripts"):
		if have_native:
			equivalence(_arg("equiv-frames", 150))
			benchmark(_arg("frames", 1200))
	else:
		print("skip boot tests: res://gamedata/scripts not exported (python -m gta5.ysc_export)")
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

# -- value helpers ----------------------------------------------------------------
## A slot as raw 64-bit bits (the GDExtension's representation).
func raw(v: Variant) -> int:
	if v is float:
		_bytes.encode_float(0, v)
		return _bytes.decode_u32(0)
	return v

## An expected.json value as raw bits.
func raw_expected(w: Variant) -> int:
	if w is Dictionary and w.has("i64"):
		return int(w.i64)
	if w is Dictionary and w.has("f"):
		return raw(float(w.f))
	return int(w)

func _fixture_natives(vm) -> void:
	vm.register("GET_VEC", func(v, _t, a: Array) -> Variant: return [v.as_float(a[1]) * 2.0, float(v.as_int(a[0])), float(v.as_int(a[2]))])
	vm.register("SUM3", func(v, _t, a: Array) -> Variant: return v.as_int(a[0]) + v.as_int(a[1]) + v.as_int(a[2]))

# -- conformance ----------------------------------------------------------------------
func conformance(native: bool) -> void:
	var tag := "native" if native else "gdscript"
	var f := FileAccess.open(FIXTURES + "/expected.json", FileAccess.READ)
	check(f != null, "fixtures present")
	if f == null:
		return
	var expected: Dictionary = JSON.parse_string(f.get_as_text())
	var states := {YscVm.RUNNING: "running", YscVm.WAITING: "waiting", YscVm.KILLED: "killed", YscVm.ERRORED: "error"}
	for root in expected.keys():
		var want: Dictionary = expected[root]
		var vm
		if native:
			vm = ClassDB.instantiate("YscVmNative")
			vm.script_dir = FIXTURES
			vm.keep_killed = true
		else:
			vm = YscVm.new()
			vm.loader = func(n: String) -> YscProgram: return YscProgram.load_file("%s/%s.qsc" % [FIXTURES, n])
			vm.set_meta("script_names", {"fx_child": true})
			NativesSystem.install(vm, null)
		NativesMisc.install(vm, null)
		_fixture_natives(vm)
		vm.log_natives = true
		if root == "fx_globals":
			if native:
				vm.load_program("fx_globals_reg")
			else:
				vm.add_program(vm.loader.call("fx_globals_reg"))
		var tid: int = vm.start_thread(root)
		check(tid != 0, "%s %s starts" % [tag, root])
		# thread name -> [state, statics (raw), error]
		var finals := {}
		var refs := {}  # GDScript VM: thread objects survive their removal from vm.threads
		var root_thread = null if native else vm.threads.get(tid)
		for i in 21:
			if native:
				for th in vm.thread_ids():
					finals[vm.thread_name(th)] = [vm.thread_state(th), Array(vm.thread_statics(th)), vm.thread_error(th)]
			else:
				for t in vm.threads.values():
					refs[t.name] = t
			if i < 20:
				vm.tick()
		for tname in refs:
			var t = refs[tname]
			finals[tname] = [t.state, t.statics.map(raw), t.error]
		for tname in want.threads.keys():
			var wt: Dictionary = want.threads[tname]
			var got = finals.get(tname)
			check(got != null, "%s %s: thread %s ran" % [tag, root, tname])
			if got == null:
				continue
			check(states[got[0]] == wt.state, "%s %s/%s state %s (want %s) %s" % [tag, root, tname, states[got[0]], wt.state, got[2]])
			var ws: Array = wt.statics.map(raw_expected)
			var bad := []
			for i in mini(ws.size(), got[1].size()):
				if got[1][i] != ws[i]:
					bad.push_back("[%d] %d != %d" % [i, got[1][i], ws[i]])
			check(bad.is_empty() and ws.size() == got[1].size(), "%s %s/%s statics %s" % [tag, root, tname, ", ".join(bad)])
		var gok := true
		var gcount := 0
		var nglob: int = vm.global_count() if native else vm.globals.size()
		for gi in nglob:
			var g: int = vm.global_raw(gi) if native else raw(vm.globals[gi])
			if g != 0:
				gcount += 1
				if not want.globals.has(str(gi)) or raw_expected(want.globals[str(gi)]) != g:
					gok = false
		check(gok and gcount == want.globals.size(), "%s %s globals (%d set)" % [tag, root, gcount])
		var log: Array = vm.get_native_log() if native else vm.native_log
		var names: Array = log.map(func(e): return e[2])
		check(names == want.natives, "%s %s native sequence %s" % [tag, root, names])
		for lk in want.labels.keys():
			var off: int = {"label1": 8, "label3": 24, "label4": 32}[lk]
			var ptr := ((YscVm.STATICS | tid) << YscVm.SHIFT) | off
			var s: String = vm.read_string(tid if native else root_thread, ptr)
			check(s == want.labels[lk], "%s %s %s = %s" % [tag, root, lk, s])

# -- natives_mission.gd geometry (GTA axes: x east, y north, z up; heading 0 = north, to the left) ---
func mission_geometry() -> void:
	var M := preload("res://scripts/script_vm/natives/natives_mission.gd")
	var a := Vector3(0, 0, 0)
	var b := Vector3(10, 0, 5)
	check(M.in_angled_area(Vector3(5, 0.9, 1), a, b, 2.0, true), "angled area: inside")
	check(not M.in_angled_area(Vector3(5, 1.1, 1), a, b, 2.0, true), "angled area: outside across (half width 1)")
	check(not M.in_angled_area(Vector3(11, 0, 1), a, b, 2.0, true), "angled area: beyond the end")
	check(not M.in_angled_area(Vector3(5, 0, 6), a, b, 2.0, true) and M.in_angled_area(Vector3(5, 0, 6), a, b, 2.0, false),
		"angled area: z only when asked")
	var o: Vector3 = M.offset_from_heading(Vector3(1, 2, 3), 0.0, Vector3(1, 2, 0.5))
	check(o.is_equal_approx(Vector3(2, 4, 3.5)), "offset at heading 0: right = east, forward = north")
	o = M.offset_from_heading(Vector3.ZERO, 90.0, Vector3(1, 2, 0))
	check(o.is_equal_approx(Vector3(-2, 1, 0)), "offset at heading 90 (facing west): forward = west, right = north (%s)" % o)

# -- control actions from the desktop input map (ScriptControls) ----------------------------------
func controls() -> void:
	var host := ScriptHost.new(false, FIXTURES)
	var c := ScriptControls.new(host)
	Input.action_press("move_forward")
	Input.action_press("sprint")
	c.update()
	check(is_equal_approx(host.control_axes[ScriptControls.MOVE_UD], -1.0), "controls: forward = MOVE_UD -1")
	check(host.control_state(ScriptControls.MOVE_UP_ONLY, 0) and host.control_state(ScriptControls.CELLPHONE_UP, 0),
		"controls: forward also MOVE_UP_ONLY / CELLPHONE_UP")
	check(host.control_state(ScriptControls.SPRINT, 0) and host.control_state(ScriptControls.SPRINT, 1), "controls: sprint pressed, just pressed")
	c.update()
	check(host.control_state(ScriptControls.SPRINT, 0) and not host.control_state(ScriptControls.SPRINT, 1), "controls: held sprint is not just pressed")
	Input.action_release("sprint")
	c.update()
	check(not host.control_state(ScriptControls.SPRINT, 0) and host.control_state(ScriptControls.SPRINT, 2), "controls: sprint just released")
	host.disabled_controls[ScriptControls.MOVE_UD] = true
	check(host.control_axis(ScriptControls.MOVE_UD, true) == 0.0 and host.control_axis(ScriptControls.MOVE_UD, false) == -1.0,
		"controls: a disabled action reads 0 unless read as a disabled control")
	Input.action_release("move_forward")
	host.free()

# -- UI answer-back, blip setters, interiors and entity sets ------------------------------
class FakeResponder:
	var asked := []
	func ui_query(n: String, args: Array) -> Variant:
		asked.push_back([n, args])
		match n:
			"IS_HELP_MESSAGE_BEING_DISPLAYED": return true
			"GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_INT": return 7 if args == [1] else null
			"GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_STRING": return "hello"
		return null

class FakeStreamer:
	var sets := {}
	func set_entity_set(interior, set_name, on: bool) -> bool:
		sets["%s/%s" % [interior, String(set_name).to_lower()]] = on
		return true
	func is_entity_set_active(interior, set_name) -> bool:
		return sets.get("%s/%s" % [interior, String(set_name).to_lower()], false)

class FakeInteriors:
	# v_carshowroom's GTA position (-38, -1100, 26): Godot centre (-38, 26, 1100)
	var entries := [{"name": "v_carshowroom", "gta_position": [-38.0, -1100.0, 26.0], "centre": [-38.0, 26.0, 1100.0], "radius": 60.0}]

class FakeWorld:
	var interiors := FakeInteriors.new()
	var streamer := FakeStreamer.new()

func ui_and_interiors() -> void:
	var host := ScriptHost.new(false, FIXTURES)
	host.install_natives()
	var vm = host.vm
	var call := func(n: String, args: Array) -> Variant: return vm.natives[n].call(vm, null, args)
	var events := []
	host.ui_called.connect(func(k: String, d: Dictionary) -> void: events.push_back([k, d]))
	check(call.call("IS_HELP_MESSAGE_BEING_DISPLAYED", []) == 0, "ui: no responder keeps the stub")
	var r := FakeResponder.new()
	host.ui_responder = r
	check(call.call("IS_HELP_MESSAGE_BEING_DISPLAYED", []) == 1, "ui: responder's bool answer becomes 1")
	call.call("BEGIN_SCALEFORM_MOVIE_METHOD", [1, vm.string_ptr("GET_X")])
	var id: int = call.call("END_SCALEFORM_MOVIE_METHOD_RETURN_VALUE", [])
	check(events.back()[0] == "movie_method" and events.back()[1].get("ret_id") == id, "ui: movie_method carries ret_id %d" % id)
	check(call.call("GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_INT", [id]) == 7, "ui: return value from the responder")
	check(call.call("GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_INT", [99]) == 0, "ui: null answer keeps the stub")
	check(vm.read_string(null, call.call("GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_STRING", [id])) == "hello", "ui: string return value")
	call.call("SET_BLIP_COORDS", [5, vm.f32(1.5), vm.f32(2.0), vm.f32(3.0)])
	var ev: Array = events.back()
	check(ev[0] == "blip_set" and ev[1]["handle"] == 5 and ev[1]["call"] == "SET_BLIP_COORDS" and ev[1]["args"] == [1.5, 2.0, 3.0],
		"ui: blip_set with typed args %s" % [ev])
	call.call("SET_MINIMAP_HIDE_FOW", [1])
	check(events.back()[0] == "hud" and events.back()[1]["args"] == [true], "ui: fog of war -> hud event")
	var ps := host.player_stats()
	check(ps.has("health") and ps.has("cash") and ps["character"] == "player_zero", "ui: player_stats %s" % ps)

	host.world = FakeWorld.new()
	var h: int = call.call("GET_INTERIOR_AT_COORDS", [vm.f32(-30.0), vm.f32(-1095.0), vm.f32(27.0)])
	var h2: int = call.call("GET_INTERIOR_AT_COORDS_WITH_TYPE", [vm.f32(-45.0), vm.f32(-1102.0), vm.f32(26.0), vm.string_ptr("v_carshowroom")])
	check(h != 0 and h == h2, "interiors: any point inside gives the same handle (%d, %d)" % [h, h2])
	check(call.call("GET_INTERIOR_AT_COORDS", [vm.f32(500.0), vm.f32(500.0), vm.f32(30.0)]) == 0, "interiors: none outside")
	check(call.call("IS_INTERIOR_ENTITY_SET_ACTIVE", [h, vm.string_ptr("csr_beforeMission")]) == 0, "entity sets: off by default")
	call.call("ACTIVATE_INTERIOR_ENTITY_SET", [h, vm.string_ptr("csr_beforeMission")])
	check(host.world.streamer.sets.get("v_carshowroom/csr_beforemission") == true, "entity sets: streamer told %s" % host.world.streamer.sets)
	check(call.call("IS_INTERIOR_ENTITY_SET_ACTIVE", [h, vm.string_ptr("csr_beforeMission")]) == 1, "entity sets: reads back on")
	call.call("DEACTIVATE_INTERIOR_ENTITY_SET", [h, vm.string_ptr("csr_beforeMission")])
	check(call.call("IS_INTERIOR_ENTITY_SET_ACTIVE", [h, vm.string_ptr("csr_beforeMission")]) == 0, "entity sets: off again")
	host.world = null
	host.free()
	switch_blink_and_vehicle_health()

## The VR switch blink (scripts/player/switch_blink.gd) on a `player_switch` UI call, and the round-8 host bindings
## (engine / tank health, SET_VEHICLE_FIXED, free script stacks).
func switch_blink_and_vehicle_health() -> void:
	var host := ScriptHost.new(false, FIXTURES)
	host.install_natives()
	var vm = host.vm
	var call := func(n: String, args: Array) -> Variant: return vm.natives[n].call(vm, null, args)
	var head := Node3D.new()
	var blink: Node = load("res://scripts/player/switch_blink.gd").attach_to(host, FakeRig.new(head))
	check(blink != null, "switch blink: attached to a rig with a head")
	host.ui_call("player_switch", {"from": 1, "to": 2, "model": "player_one", "type": 3, "far": false, "blink_s": 0.4})
	check(blink.level() == 1.0 and blink.blinks == 1, "switch blink: black at the jump")
	blink._process(0.2)
	var mid: float = blink.level()
	blink._process(0.3)
	check(mid > 0.0 and mid < 1.0 and blink.level() == 0.0, "switch blink: opens over blink_s (%.2f mid)" % mid)
	host.ui_call("player_switch", {"far": true, "blink_s": 0.4})
	check(blink.blinks == 1, "switch blink: a far switch is left to the fast travel's loading view")
	check(is_equal_approx(vm.as_float(call.call("GET_VEHICLE_ENGINE_HEALTH", [77])), 1000.0), "vehicle: engine health 1000 by default")
	call.call("SET_VEHICLE_ENGINE_HEALTH", [77, vm.f32(70.0)])
	check(is_equal_approx(vm.as_float(call.call("GET_VEHICLE_ENGINE_HEALTH", [77])), 70.0), "vehicle: engine health set")
	call.call("SET_VEHICLE_FIXED", [77])
	check(is_equal_approx(vm.as_float(call.call("GET_VEHICLE_ENGINE_HEALTH", [77])), 1000.0), "vehicle: SET_VEHICLE_FIXED repairs the engine")
	# round 10: SET_INPUT_EXCLUSIVE (0x4CC1CF98851922CE, INFERRED) records the menu's control for the frame only
	host.controls[201] = [true, true, false]
	call.call("SET_INPUT_EXCLUSIVE", [2, 201])
	check(host.exclusive_controls.has(201), "pad: SET_INPUT_EXCLUSIVE records the action")
	check(int(call.call("IS_CONTROL_JUST_PRESSED", [2, 201])) == 1, "pad: an exclusive action still reads pressed")
	host.controls.erase(201)
	# round 10: IS_SCREEN_FADING_OUT / _IN answer while a timed fade runs (they answered 0 always)
	call.call("DO_SCREEN_FADE_OUT", [500])
	check(int(call.call("IS_SCREEN_FADING_OUT", [])) == 1 and int(call.call("IS_SCREEN_FADED_OUT", [])) == 0, "fade: fading out under way")
	check(int(call.call("IS_SCREEN_FADED_IN", [])) == 0, "fade: no longer faded in once a fade out has started")
	host.fade_level = 1.0
	check(int(call.call("IS_SCREEN_FADING_OUT", [])) == 0 and int(call.call("IS_SCREEN_FADED_OUT", [])) == 1, "fade: faded out, no longer fading")
	call.call("DO_SCREEN_FADE_IN", [500])
	check(int(call.call("IS_SCREEN_FADING_IN", [])) == 1 and int(call.call("IS_SCREEN_FADING_OUT", [])) == 0, "fade: fading in")
	call.call("DO_SCREEN_FADE_IN", [0])
	check(int(call.call("IS_SCREEN_FADING_IN", [])) == 0 and int(call.call("IS_SCREEN_FADED_IN", [])) == 1, "fade: a 0 ms fade jumps")
	check(int(call.call("GET_NUMBER_OF_FREE_STACKS_OF_THIS_SIZE", [2324])) == 0, "scripts: no free stacks outside the story controllers (online paths stay parked)")
	head.free()
	host.free()

## Missions round 12: the long switch (START_PLAYER_SWITCH types 1 / 2, the VR fade, state 8 held until the swap) and
## the per-character state CHANGE_PLAYER_PED carries (health, armour, the seat of a character in a vehicle).
func long_switch() -> void:
	var host := ScriptHost.new(false, FIXTURES)
	host.player = Node3D.new()
	host.install_natives()
	var vm = host.vm
	var call := func(n: String, args: Array) -> Variant: return vm.natives[n].call(vm, null, args)
	var me := host.player_handle()
	var other_node := Node3D.new()
	other_node.position = Vector3(500.0, 0.0, -500.0)
	var other := host.register_entity(other_node, "ped", YscVm.wrap32(YscVm.joaat("player_one")))
	var car := host.register_entity(Node3D.new(), "vehicle", 0x34B7390F)
	host.entity_state(other)["vehicle"] = car
	host.entity_state(other)["seat"] = 0
	other_node.set_meta("qc_health", 150.0)
	host.combat.set_health(me, 180.0)
	check(int(call.call("0xE4B27F02458924A3", [vm.f32(0), vm.f32(0), vm.f32(0), vm.f32(20), vm.f32(0), vm.f32(0)])) == 3,
		"switch: the ideal type within 50 m is short")
	check(int(call.call("0xE4B27F02458924A3", [vm.f32(0), vm.f32(0), vm.f32(0), vm.f32(3000), vm.f32(0), vm.f32(0)])) == 1,
		"switch: the ideal type over 1 km is long")
	call.call("0x8DD44A3F0D8EBD63", [me, other, 0, 1])  # START_PLAYER_SWITCH (from, to, flags, LONG)
	check(int(call.call("IS_PLAYER_SWITCH_IN_PROGRESS", [])) == 1 and int(call.call("0x1403FEB4554982F8", [])) == 1,
		"switch: a long switch is in progress, type 1")
	check(host.switch_fade_level() == 0.0, "switch: the fade starts open")
	for i in 30:
		host._advance_switch(1.0 / 30.0)
	check(int(call.call("0x6D231A0D52134FC1", [])) == 8 and host.switch_fade_level() == 1.0, "switch: state 8, black, after the fade out")
	for i in 60:
		host._advance_switch(1.0 / 30.0)
	check(int(call.call("0x6D231A0D52134FC1", [])) == 8, "switch: state 8 holds until the scripts swap the characters")
	call.call("0x43892D65E9AE6F1B", [0, other, 0, 0])  # CHANGE_PLAYER_PED
	check(host.player_handle() == other, "switch: the player is the target")
	check(is_equal_approx(host.combat.health(other), 150.0), "switch: the target's health is the player's (%.0f)" % host.combat.health(other))
	check(is_equal_approx(host.combat.health(me), 180.0), "switch: the character left keeps the player's health (%.0f)" % host.combat.health(me))
	check(host.ped_vehicle(other) == car and int(host.entity_state(other).get("seat", -9)) == 0, "switch: the target's seat taken over")
	for i in 8:
		host._advance_switch(1.0 / 30.0)
	var st9 := int(call.call("0x6D231A0D52134FC1", []))
	check(st9 >= 9 and st9 < 12 and host.switch_fade_level() > 0.0 and host.switch_fade_level() < 1.0, "switch: fading back in, state %d" % st9)
	for i in 30:
		host._advance_switch(1.0 / 30.0)
	check(int(call.call("IS_PLAYER_SWITCH_IN_PROGRESS", [])) == 0 and int(call.call("0x6D231A0D52134FC1", [])) == 12, "switch: over, state 12")
	# a short switch keeps round 5's timeline (prologue1)
	call.call("0x8DD44A3F0D8EBD63", [other, me, 0, 3])
	check(int(call.call("0x1F32174C38BEB883", [])) == 0 and host.switch_fade_level() == 0.0, "switch: short, state 0, no fade")
	for i in 20:
		host._advance_switch(1.0 / 30.0)
	check(int(call.call("0x1F32174C38BEB883", [])) == 1, "switch: short, state 1 past half")
	host.free()

## Missions round 11, the shared core (scripts/script_vm/natives/natives_core.gd and the round's INFERRED aliases).
## Missions round 17: the tow truck's hook (natives_tow): the player's truck backed to a car's end hooks it, the car
## follows the truck, INPUT_VEH_HEADLIGHT held with the truck standing lets go; the scripts' queries and detach.
class _Seat:
	extends RefCounted
	var current: Node3D = null

func tow_truck() -> void:
	const NativesTow := preload("res://scripts/script_vm/natives/natives_tow.gd")
	var host := ScriptHost.new(false, FIXTURES)
	host.player = Node3D.new()
	host.install_natives()
	var vm = host.vm
	var call := func(n: String, args: Array) -> Variant: return vm.natives[n].call(vm, null, args)
	var truck_node := Node3D.new()
	var truck := host.register_entity(truck_node, "vehicle", YscVm.wrap32(YscVm.joaat("towtruck")))
	var car_node := Node3D.new()
	var car := host.register_entity(car_node, "vehicle", 0x34B7390F)
	var seat := _Seat.new()
	host.vehicle_driver = seat
	seat.current = truck_node
	# the truck at the origin facing north (GTA +y), the car 10 m south of it facing north: the car's front 7.6 m away
	truck_node.position = NativesWorld.to_godot(0.0, 0.0, 0.0)
	car_node.position = NativesWorld.to_godot(0.0, -10.0, 0.0)
	NativesTow.tick(host, 1.0 / 30.0)
	check(int(call.call("GET_ENTITY_ATTACHED_TO_TOW_TRUCK", [truck])) == 0, "tow: nothing hooked out of reach")
	car_node.position = NativesWorld.to_godot(0.0, -(NativesTow.HOOK_BACK + NativesTow.HALF_LENGTH + 0.5), 0.0)
	NativesTow.tick(host, 1.0 / 30.0)
	check(int(call.call("IS_VEHICLE_ATTACHED_TO_TOW_TRUCK", [truck, car])) == 1 and int(call.call("GET_ENTITY_ATTACHED_TO_TOW_TRUCK", [truck])) == car,
		"tow: the car's front at the hook is hooked")
	truck_node.position = NativesWorld.to_godot(100.0, 50.0, 0.0)
	NativesWorld.set_gyaw(truck_node, PI / 2.0)
	NativesTow.tick(host, 1.0 / 30.0)
	var cg: Array = NativesWorld.to_gta(car_node.position)
	# turned 90 deg left (heading west), the car trails east of the truck
	check(absf(float(cg[0]) - (100.0 + NativesTow.HOOK_BACK + NativesTow.HALF_LENGTH + 0.5)) < 0.01 and absf(float(cg[1]) - 50.0) < 0.01,
		"tow: the car follows the truck (%s)" % str(cg))
	host.entity_state(truck)["speed"] = 5.0
	host.controls[NativesTow.RELEASE_CONTROL] = [true, false, false]
	for i in 45:
		NativesTow.tick(host, 1.0 / 30.0)
	check(NativesTow.towed_by(host, truck) == car, "tow: the hook does not let go while the truck moves")
	host.entity_state(truck)["speed"] = 0.0
	for i in 45:
		NativesTow.tick(host, 1.0 / 30.0)
	check(NativesTow.towed_by(host, truck) == 0 and int(call.call("IS_VEHICLE_ATTACHED_TO_TOW_TRUCK", [truck, car])) == 0,
		"tow: the release held with the truck standing lets go")
	host.controls[NativesTow.RELEASE_CONTROL] = [false, false, false]
	# GET_OFFSET_FROM_ENTITY_GIVEN_WORLD_COORDS undoes GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS (franklin0's boxcar doors)
	var wpt: Array = call.call("GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS", [truck, vm.f32(1.0), vm.f32(-2.0), vm.f32(0.5)])
	var back: Array = call.call("GET_OFFSET_FROM_ENTITY_GIVEN_WORLD_COORDS", [truck, wpt[0], wpt[1], wpt[2]])
	check(absf(vm.as_float(back[0]) - 1.0) < 0.01 and absf(vm.as_float(back[1]) + 2.0) < 0.01 and absf(vm.as_float(back[2]) - 0.5) < 0.01,
		"offsets: a world point back in the entity's frame (%s)" % str(back.map(func(x): return vm.as_float(x))))
	call.call("ATTACH_VEHICLE_TO_TOW_TRUCK", [truck, car, 1, vm.f32(0), vm.f32(0), vm.f32(0)])
	check(int(call.call("DETACH_VEHICLE_FROM_ANY_TOW_TRUCK", [car])) == 1 and NativesTow.towed_by(host, truck) == 0,
		"tow: the scripts' attach and detach")
	host.free()

## Missions round 19: ATTACH_ENTITY_TO_ENTITY / DETACH_ENTITY / IS_ENTITY_ATTACHED, GET_ENTITY_ROTATION, bones (the boat
## trailer tr3's boom bone misc_e and its swing when the vehicle and its clip are exported).
func attachments() -> void:
	const NativesAttach := preload("res://scripts/script_vm/natives/natives_attach.gd")
	const EntityBones := preload("res://scripts/script_vm/entity_bones.gd")
	var host := ScriptHost.new(false, FIXTURES)
	host.player = Node3D.new()
	host.install_natives()
	var vm = host.vm
	var call := func(n: String, args: Array) -> Variant: return vm.natives[n].call(vm, null, args)
	var f := func(x: float) -> Variant: return vm.f32(x)
	var gv := func(r: Array) -> Vector3: return Vector3(vm.as_float(r[0]), vm.as_float(r[1]), vm.as_float(r[2]))
	var box_node := Node3D.new()
	var box := host.register_entity(box_node, "object", 0x12345678)
	var cart_node := Node3D.new()
	var cart := host.register_entity(cart_node, "object", 0x23456789)
	cart_node.position = NativesWorld.to_godot(10.0, 20.0, 1.0)
	NativesWorld.set_gyaw(cart_node, deg_to_rad(90.0))  # heading west: the cart's +x (right) is GTA +y
	# rotation: (pitch, roll, yaw) back as set
	call.call("SET_ENTITY_ROTATION", [cart, f.call(10.0), f.call(-5.0), f.call(90.0), 2, 1])
	var r: Vector3 = gv.call(call.call("GET_ENTITY_ROTATION", [cart, 2]))
	check(r.distance_to(Vector3(10.0, -5.0, 90.0)) < 0.05, "rotation: SET / GET_ENTITY_ROTATION round trip (%s)" % str(r))
	call.call("SET_ENTITY_ROTATION", [cart, f.call(0.0), f.call(0.0), f.call(90.0), 2, 1])
	check(int(call.call("IS_ENTITY_ATTACHED", [box])) == 0, "attach: nothing attached at first")
	# the box 1 m right, 2 m forward, 0.5 m up of the cart, turned 30 deg
	call.call("ATTACH_ENTITY_TO_ENTITY", [box, cart, -1, f.call(1.0), f.call(2.0), f.call(0.5), f.call(0.0), f.call(0.0), f.call(30.0),
		0, 0, 0, 0, 2, 1, 0])
	var bp: Vector3 = gv.call(call.call("GET_ENTITY_COORDS", [box, 1]))
	check(bp.distance_to(Vector3(8.0, 21.0, 1.5)) < 0.01, "attach: the child at once at the parent's offset (%s)" % str(bp))
	check(int(call.call("IS_ENTITY_ATTACHED", [box])) == 1 and int(call.call("GET_ENTITY_ATTACHED_TO", [box])) == cart
		and int(call.call("IS_ENTITY_ATTACHED_TO_ENTITY", [box, cart])) == 1, "attach: IS_ENTITY_ATTACHED / GET_ENTITY_ATTACHED_TO")
	check(absf(vm.as_float(call.call("GET_ENTITY_HEADING", [box])) - 120.0) < 0.05, "attach: the child's heading is the parent's + 30")
	cart_node.position = NativesWorld.to_godot(0.0, 0.0, 0.0)
	NativesAttach.tick(host, 1.0 / 30.0)
	bp = gv.call(call.call("GET_ENTITY_COORDS", [box, 1]))
	check(bp.distance_to(Vector3(-2.0, 1.0, 0.5)) < 0.01, "attach: the child follows its parent (%s)" % str(bp))
	# GET_OFFSET_FROM_ENTITY_GIVEN_WORLD_COORDS (pinned this round) of the child in the parent's frame is the offset
	var off: Vector3 = gv.call(call.call("GET_OFFSET_FROM_ENTITY_GIVEN_WORLD_COORDS", [cart, f.call(bp.x), f.call(bp.y), f.call(bp.z)]))
	check(off.distance_to(Vector3(1.0, 2.0, 0.5)) < 0.01, "attach: the offset back from the world point (%s)" % str(off))
	call.call("DETACH_ENTITY", [box, 1, 1])
	cart_node.position = NativesWorld.to_godot(50.0, 0.0, 0.0)
	NativesAttach.tick(host, 1.0 / 30.0)
	bp = gv.call(call.call("GET_ENTITY_COORDS", [box, 1]))
	check(int(call.call("IS_ENTITY_ATTACHED", [box])) == 0 and bp.distance_to(Vector3(-2.0, 1.0, 0.5)) < 0.01,
		"detach: the child stays where it was")
	# no cycles: the cart cannot hang on the box hanging on the cart
	call.call("ATTACH_ENTITY_TO_ENTITY", [box, cart, -1, f.call(0), f.call(0), f.call(0), f.call(0), f.call(0), f.call(0), 0, 0, 0, 0, 2, 1, 0])
	call.call("ATTACH_ENTITY_TO_ENTITY", [cart, box, -1, f.call(0), f.call(0), f.call(0), f.call(0), f.call(0), f.call(0), 0, 0, 0, 0, 2, 1, 0])
	check(int(call.call("IS_ENTITY_ATTACHED", [cart])) == 0, "attach: no cycle")
	# a parent deleted lets its child go where it is
	host.delete_entity(cart)
	NativesAttach.tick(host, 1.0 / 30.0)
	check(int(call.call("IS_ENTITY_ATTACHED", [box])) == 0 and host.entity(box) != null, "attach: the parent deleted, the child stays")
	# objects have no exported skeleton: no named bone
	check(int(call.call("GET_ENTITY_BONE_INDEX_BY_NAME", [box, vm.string_ptr("misc_e")])) == -1, "bones: an object has no misc_e")
	# the boat trailer tr3 (exported vehicle): misc_e and its swing (onyacht_hitbyboom_boom), when the data is there
	if FileAccess.file_exists("res://gamedata/vehicles/tr3/vehicle.json"):
		var tr_node := Node3D.new()
		var tr3 := host.register_entity(tr_node, "vehicle", YscVm.wrap32(YscVm.joaat("tr3")))
		tr_node.position = NativesWorld.to_godot(100.0, 200.0, 10.0)
		var mi: int = int(call.call("GET_ENTITY_BONE_INDEX_BY_NAME", [tr3, vm.string_ptr("misc_e")]))
		check(mi > 0, "bones: tr3 has misc_e (%d)" % mi)
		var mp: Vector3 = gv.call(call.call("GET_WORLD_POSITION_OF_ENTITY_BONE", [tr3, mi]))
		check(mp.distance_to(Vector3(100.0, 201.039, 13.561)) < 0.01, "bones: misc_e's world position (%s)" % str(mp))
		# a helper object on the bone, 7 m behind it along the boom; the boom swung -89 deg about z by its clip's end
		call.call("ATTACH_ENTITY_TO_ENTITY", [box, tr3, mi, f.call(0.0), f.call(-7.0), f.call(0.0), f.call(0), f.call(0), f.call(0), 0, 0, 0, 0, 2, 1, 0])
		bp = gv.call(call.call("GET_ENTITY_COORDS", [box, 1]))
		check(bp.distance_to(Vector3(100.0, 194.039, 13.561)) < 0.01, "bones: attached on the bone at rest (%s)" % str(bp))
		if ClipDicts.has_clip("missfam1_yachtbattleonyacht02_", "onyacht_hitbyboom_boom"):
			# the script's REQUEST_ANIM_DICT / HAS_ANIM_DICT_LOADED: the clips stream in first (memory round 10-31)
			var t_req := Time.get_ticks_msec()
			while not ClipDicts.ready("missfam1_yachtbattleonyacht02_") and Time.get_ticks_msec() - t_req < 20000:
				ClipFeed.pump()
				OS.delay_msec(2)
			host.play_anim(tr3, "missfam1_yachtbattleonyacht02_", "onyacht_hitbyboom_boom", 1.0, -1, 2)
			host.entity_state(tr3)["anim_t"] = 100.0  # held at its last frame
			NativesAttach.tick(host, 0.0)
			bp = gv.call(call.call("GET_ENTITY_COORDS", [box, 1]))
			var rot: Vector3 = gv.call(call.call("GET_ENTITY_ROTATION", [box, 2]))
			check(bp.distance_to(Vector3(93.0, 200.93, 13.561)) < 0.1 and absf(rot.z + 89.0) < 1.0,
				"bones: the boom's swing carries the helper out to the left (%s, yaw %.1f)" % [str(bp), rot.z])
		else:
			print("skip boom swing: missfam1_yachtbattleonyacht02_ not exported with its vehicle bones")
	else:
		print("skip tr3 bones: gamedata/vehicles/tr3 not exported")
	host.free()

## Missions round 20: ropes (ADD_ROPE, ATTACH_ENTITIES_TO_ROPE, the vertex queries, winding, the taut pull) and the
## rayfire map objects' states (family3's stilt house, when gamedata/map_objects.json has the "rayfire" placements).
func ropes_and_rayfire() -> void:
	const NativesRope := preload("res://scripts/script_vm/natives/natives_rope.gd")
	const NativesRayfire := preload("res://scripts/script_vm/natives/natives_rayfire.gd")
	var host := ScriptHost.new(false, FIXTURES)
	host.player = Node3D.new()
	host.install_natives()
	var vm = host.vm
	var call := func(n: String, args: Array) -> Variant: return vm.natives[n].call(vm, null, args)
	var f := func(x: float) -> Variant: return vm.f32(x)
	var gv := func(r: Array) -> Vector3: return Vector3(vm.as_float(r[0]), vm.as_float(r[1]), vm.as_float(r[2]))
	var deck_node := Node3D.new()
	var deck := host.register_entity(deck_node, "object", 0x12345678)
	var truck_node := Node3D.new()
	var truck := host.register_entity(truck_node, "object", 0x23456789)
	deck_node.position = NativesWorld.to_godot(0.0, 0.0, 10.0)
	truck_node.position = NativesWorld.to_godot(0.0, 20.0, 10.0)
	var rope: int = int(call.call("ADD_ROPE", [f.call(0.0), f.call(0.0), f.call(10.0), f.call(0), f.call(0), f.call(0), f.call(28.0), 1,
		f.call(-1.0), f.call(0.5), f.call(0.5), 0, 1, 1, f.call(1.0), 0, 0]))
	check(rope > 0 and NativesRope.ropes.has(rope), "rope: ADD_ROPE makes a rope (%d)" % rope)
	call.call("ATTACH_ENTITIES_TO_ROPE", [rope, deck, truck, f.call(0.0), f.call(0.0), f.call(10.0), f.call(0.0), f.call(20.0), f.call(10.0),
		f.call(25.0), 0, 0, 0, 0])
	var n: int = int(call.call("GET_ROPE_VERTEX_COUNT", [rope]))
	check(n >= 4, "rope: vertices (%d)" % n)
	var first: Vector3 = gv.call(call.call("GET_ROPE_VERTEX_COORD", [rope, 0]))
	var last: Vector3 = gv.call(call.call("GET_ROPE_LAST_VERTEX_COORD", [rope]))
	check(first.distance_to(Vector3(0, 0, 10)) < 0.01 and last.distance_to(Vector3(0, 20, 10)) < 0.01,
		"rope: the ends on the two entities (%s, %s)" % [str(first), str(last)])
	for _i in 60:
		NativesRope.tick(host, 1.0 / 30.0)
	var mid: Vector3 = gv.call(call.call("GET_ROPE_VERTEX_COORD", [rope, n / 2]))
	check(mid.z < 9.5, "rope: slack (20 m apart, 25 m of rope) sags in the middle (z %.2f)" % mid.z)
	# the truck drives off: its end follows; 30 m apart the rope is taut
	truck_node.position = NativesWorld.to_godot(0.0, 30.0, 10.0)
	NativesRope.tick(host, 1.0 / 30.0)
	last = gv.call(call.call("GET_ROPE_LAST_VERTEX_COORD", [rope]))
	check(last.distance_to(Vector3(0, 30, 10)) < 0.01 and bool(NativesRope.ropes[rope].get("taut", false)),
		"rope: the end follows its entity, and the rope is taut past its length")
	call.call("START_ROPE_WINDING", [rope])
	for _i in 30:
		NativesRope.tick(host, 1.0 / 30.0)
	call.call("STOP_ROPE_WINDING", [rope])
	check(float(NativesRope.ropes[rope].length) < 25.0, "rope: winding shortens it (%.2f)" % float(NativesRope.ropes[rope].length))
	call.call("DETACH_ROPE_FROM_ENTITY", [rope, truck])
	check(int(NativesRope.ropes[rope].ends[1].get("entity", 0)) == 0, "rope: DETACH_ROPE_FROM_ENTITY frees that end")
	NativesRope.delete_rope(rope)
	check(not NativesRope.ropes.has(rope), "rope: deleted")
	call.call("ROPE_LOAD_TEXTURES", [])
	check(int(call.call("ROPE_ARE_TEXTURES_LOADED", [])) == 1, "rope: textures loaded")
	# rayfire: family3's stilt house (its composite's placement from gamedata/map_objects.json)
	if NativesRayfire.available():
		var h: int = int(call.call("GET_RAYFIRE_MAP_OBJECT", [f.call(-1020.5), f.call(663.41), f.call(154.75), f.call(50.0), vm.string_ptr("des_stilthouse")]))
		check(h != 0 and int(call.call("DOES_RAYFIRE_MAP_OBJECT_EXIST", [h])) == 1, "rayfire: des_stilthouse found")
		check(int(call.call("GET_RAYFIRE_MAP_OBJECT", [f.call(0.0), f.call(0.0), f.call(0.0), f.call(50.0), vm.string_ptr("des_stilthouse")])) == 0,
			"rayfire: not found far from its placement")
		check(int(call.call("GET_STATE_OF_RAYFIRE_MAP_OBJECT", [h])) == NativesRayfire.START, "rayfire: starts in the start state (3)")
		call.call("SET_STATE_OF_RAYFIRE_MAP_OBJECT", [h, 4])
		check(int(call.call("GET_STATE_OF_RAYFIRE_MAP_OBJECT", [h])) == 5, "rayfire: SET 4 reads 5 (primed)")
		call.call("SET_STATE_OF_RAYFIRE_MAP_OBJECT", [h, 6])
		NativesRayfire.tick(3.0)
		var ph: float = vm.as_float(call.call("GET_RAYFIRE_MAP_OBJECT_ANIM_PHASE", [h]))
		check(int(call.call("GET_STATE_OF_RAYFIRE_MAP_OBJECT", [h])) == 7 and ph > 0.1 and ph < 0.2,
			"rayfire: SET 6 animates (phase %.3f after 3 s of 19.27)" % ph)
		call.call("SET_STATE_OF_RAYFIRE_MAP_OBJECT", [h, 12])
		NativesRayfire.tick(3.0)
		check(int(call.call("GET_STATE_OF_RAYFIRE_MAP_OBJECT", [h])) == 12 and absf(vm.as_float(call.call("GET_RAYFIRE_MAP_OBJECT_ANIM_PHASE", [h])) - ph) < 1e-4,
			"rayfire: SET 12 pauses")
		call.call("SET_STATE_OF_RAYFIRE_MAP_OBJECT", [h, 13])
		NativesRayfire.tick(30.0)
		check(int(call.call("GET_STATE_OF_RAYFIRE_MAP_OBJECT", [h])) == 10, "rayfire: SET 13 resumes; at the clip's end it ends (10)")
	else:
		print("skip rayfire: gamedata/map_objects.json has no rayfire placements (python -m gta5.mapobjects --rayfire)")
	host.free()

func core_natives() -> void:
	var host := ScriptHost.new(false, FIXTURES)
	host.install_natives()
	var vm = host.vm
	var call := func(n: String, args: Array) -> Variant: return vm.natives[n].call(vm, null, args)
	var car := host.register_entity(Node3D.new(), "vehicle", 0x34B7390F)
	var ped := host.register_entity(Node3D.new(), "ped", 0x1234)
	# decorators: registered types, per-entity values
	call.call("DECOR_REGISTER", [vm.string_ptr("Player_Vehicle"), 3])
	check(int(call.call("DECOR_IS_REGISTERED_AS_TYPE", [vm.string_ptr("Player_Vehicle"), 3])) == 1, "core: DECOR_REGISTER's type reads back")
	check(int(call.call("DECOR_IS_REGISTERED_AS_TYPE", [vm.string_ptr("Player_Vehicle"), 2])) == 0, "core: another type does not")
	check(int(call.call("DECOR_EXIST_ON", [car, vm.string_ptr("Sprayed_Vehicle_Decorator")])) == 0, "core: no decorator by default")
	call.call("DECOR_SET_BOOL", [car, vm.string_ptr("Sprayed_Vehicle_Decorator"), 1])
	check(int(call.call("DECOR_EXIST_ON", [car, vm.string_ptr("Sprayed_Vehicle_Decorator")])) == 1 \
		and int(call.call("DECOR_GET_BOOL", [car, vm.string_ptr("Sprayed_Vehicle_Decorator")])) == 1, "core: DECOR_SET_BOOL / _EXIST_ON / _GET_BOOL")
	call.call("DECOR_SET_INT", [car, vm.string_ptr("PV_Slot"), 7])
	check(int(call.call("DECOR_GET_INT", [car, vm.string_ptr("PV_Slot")])) == 7, "core: DECOR_SET_INT / _GET_INT")
	call.call("DECOR_REMOVE", [car, vm.string_ptr("PV_Slot")])
	check(int(call.call("DECOR_EXIST_ON", [car, vm.string_ptr("PV_Slot")])) == 0, "core: DECOR_REMOVE")
	# profile settings: valid, defaults 0, setting 866 written back by 0xED11291F7127888E
	check(int(call.call("ARE_PROFILE_SETTINGS_VALID", [])) == 1 and int(call.call("GET_PROFILE_SETTING", [866])) == 0, "core: profile valid, 866 at 0")
	call.call("0xED11291F7127888E", [5])
	check(int(call.call("GET_PROFILE_SETTING", [866])) == 5, "core: setting 866 written back")
	# mission entities: script-made yes, ambient no until claimed, released by *_AS_NO_LONGER_NEEDED
	check(int(call.call("IS_ENTITY_A_MISSION_ENTITY", [car])) == 1, "core: a script's vehicle is a mission entity")
	var amb := host.register_entity(Node3D.new(), "vehicle", 0x1)
	host.entity_state(amb)["ambient"] = true
	check(int(call.call("IS_ENTITY_A_MISSION_ENTITY", [amb])) == 0, "core: an ambient vehicle is not")
	call.call("SET_ENTITY_AS_MISSION_ENTITY", [amb, 1, 1])
	check(int(call.call("IS_ENTITY_A_MISSION_ENTITY", [amb])) == 1, "core: claimed with SET_ENTITY_AS_MISSION_ENTITY")
	# models and mods
	check(int(call.call("IS_VEHICLE_MODEL", [car, 0x34B7390F])) == 1 and int(call.call("IS_VEHICLE_MODEL", [car, 0x1])) == 0, "core: IS_VEHICLE_MODEL")
	check(int(call.call("GET_VEHICLE_MOD", [car, 11])) == -1, "core: GET_VEHICLE_MOD -1 (stock), not mod 0")
	check(int(call.call("GET_VEHICLE_XENON_LIGHT_COLOR_INDEX", [car])) == 255, "core: xenon colour index default 255")
	check(int(call.call("SET_VEHICLE_ON_GROUND_PROPERLY", [car, vm.f32(5.0)])) == 1, "core: SET_VEHICLE_ON_GROUND_PROPERLY TRUE")
	# peds: config flags, gadgets, prop / palette tables
	call.call("SET_PED_CONFIG_FLAG", [ped, 427, 1])
	check(int(call.call("GET_PED_CONFIG_FLAG", [ped, 427, 1])) == 1 and int(call.call("GET_PED_CONFIG_FLAG", [ped, 78, 1])) == 0, "core: ped config flags")
	check(int(call.call("GET_IS_PED_GADGET_EQUIPPED", [ped, -72657034])) == 0, "core: no parachute by default")
	call.call("SET_PED_GADGET", [ped, -72657034, 1])
	check(int(call.call("GET_IS_PED_GADGET_EQUIPPED", [ped, -72657034])) == 1, "core: SET_PED_GADGET equips it")
	host.entity_state(ped)["components"] = {8: [3, 1, 2]}
	host.entity_state(ped)["props"] = {0: [4, 2]}
	check(int(call.call("GET_PED_PALETTE_VARIATION", [ped, 8])) == 2 and int(call.call("GET_PED_PROP_INDEX", [ped, 0, 1])) == 4, "core: palette / prop index")
	check(int(call.call("GET_PED_PROP_INDEX", [ped, 1, 1])) == -1, "core: no prop -> -1")
	# misc
	check(int(call.call("HAS_FORCE_CLEANUP_OCCURRED", [3])) == 0 and int(call.call("IS_DLC_PRESENT", [-1762644250])) == 0, "core: no force cleanup, base game")
	call.call("SET_EVERYONE_IGNORE_PLAYER", [0, 1])
	check(host.everyone_ignore, "core: SET_EVERYONE_IGNORE_PLAYER")
	host.free()

## Missions rounds 26-27: a rendering script cam's view answers IS_SPHERE_VISIBLE and the tracked points (the glasses
## camera of jewelry_setup1), and the cam's own state reads back
func script_cam_view() -> void:
	var host := ScriptHost.new(false, FIXTURES)
	host.install_natives()
	var vm = host.vm
	var call := func(n: String, args: Array) -> Variant: return vm.natives[n].call(vm, null, args)
	var cam := 7
	host.cams[cam] = {"active": true}
	call.call("SET_CAM_COORD", [cam, vm.f32(0.0), vm.f32(0.0), vm.f32(1.0)])
	call.call("SET_CAM_ROT", [cam, vm.f32(0.0), vm.f32(0.0), vm.f32(90.0)])   # heading 90: looking down -X
	call.call("SET_CAM_FOV", [cam, vm.f32(50.0)])
	var r: Array = call.call("GET_CAM_ROT", [cam])
	check(absf(vm.as_float(r[2]) - 90.0) < 0.01, "cam: SET_CAM_ROT reads back")
	var pt: int = int(call.call("CREATE_TRACKED_POINT", []))
	call.call("SET_TRACKED_POINT_INFO", [pt, vm.f32(-5.0), vm.f32(0.0), vm.f32(1.0), vm.f32(0.1)])
	var pt2: int = int(call.call("CREATE_TRACKED_POINT", []))
	call.call("SET_TRACKED_POINT_INFO", [pt2, vm.f32(5.0), vm.f32(0.0), vm.f32(1.0), vm.f32(0.1)])
	host.script_cams_rendering = true
	check(pt != 0 and pt2 != pt, "tracked points: distinct handles")
	var ahead := Node3D.new()
	ahead.position = NativesWorld.to_godot(-5.0, 0.2, 1.0)
	var obj := host.register_entity(ahead, "object", 0x1)
	check(int(call.call("IS_ENTITY_ON_SCREEN", [obj])) == 1, "IS_ENTITY_ON_SCREEN through the script cam (host outside the tree)")
	check(int(call.call("IS_TRACKED_POINT_VISIBLE", [pt])) == 1, "tracked point ahead of the script cam: visible")
	check(int(call.call("IS_TRACKED_POINT_VISIBLE", [pt2])) == 0, "tracked point behind it: not visible")
	check(int(call.call("IS_SPHERE_VISIBLE", [vm.f32(-5.0), vm.f32(1.0), vm.f32(1.0), vm.f32(0.1)])) == 1, "IS_SPHERE_VISIBLE through the script cam")
	check(int(call.call("IS_SPHERE_VISIBLE", [vm.f32(-1.0), vm.f32(3.0), vm.f32(1.0), vm.f32(0.1)])) == 0, "IS_SPHERE_VISIBLE: outside the frame")
	check(int(call.call("IS_SPHERE_VISIBLE", [vm.f32(-1.0), vm.f32(3.0), vm.f32(1.0), vm.f32(2.0)])) == 1, "IS_SPHERE_VISIBLE: a large sphere touching the frame")
	call.call("DESTROY_TRACKED_POINT", [pt])
	check(int(call.call("IS_TRACKED_POINT_VISIBLE", [pt])) == 0, "a destroyed tracked point reads invisible")
	host.script_cams_rendering = false
	check(int(call.call("IS_TRACKED_POINT_VISIBLE", [pt2])) == 0, "no script cam, no viewport camera: not visible")
	# round 30: a scope's view is the screen (ScriptHost.screen_view; here the TEST ONLY override): from (0, 0, 1)
	# looking down GTA -X at game fov 10 (the scope camera 6 deg)
	var eye := NativesWorld.to_godot(0.0, 0.0, 1.0)
	host.scope_view_override = {"xform": Transform3D(Basis.looking_at(NativesWorld.to_godot(-5.0, 0.0, 1.0) - eye, Vector3.UP), eye),
		"vfov": 6.0, "aspect": 1.0, "game_fov": 10.0, "scope": true}
	var sp0: Array = ScriptHost.view_project(host.scope_view_override, [-5.0, 0.0, 1.0])
	check(sp0.size() == 2 and absf(sp0[0] - 0.5) < 0.01 and absf(sp0[1] - 0.5) < 0.01, "scope view: the point ahead projects to the middle")
	check(int(call.call("IS_ENTITY_ON_SCREEN", [obj])) == 1, "scope view: an entity 0.2 m off the line at 5 m is in the 6 deg frame")
	check(int(call.call("IS_SPHERE_VISIBLE", [vm.f32(-5.0), vm.f32(2.0), vm.f32(1.0), vm.f32(0.01)])) == 0, "scope view: 2 m off the line at 5 m is outside")
	check(absf(vm.as_float(call.call("GET_GAMEPLAY_CAM_FOV", [])) - 10.0) < 0.01, "scope view: GET_GAMEPLAY_CAM_FOV is the scope's zoom")
	check(int(call.call("IS_PLAYER_FREE_AIMING", [0])) == 1, "scope view: an eye at the scope is aiming")
	host.scope_view_override = {}
	check(absf(vm.as_float(call.call("GET_GAMEPLAY_CAM_FOV", [])) - 50.0) < 0.01, "no scope: the game's normal fov")
	check(int(call.call("IS_PLAYER_FREE_AIMING", [0])) == 0, "no scope, no AIM: not aiming")
	# round 28: thrown projectiles (ScriptProjectiles)
	var SP := preload("res://scripts/script_vm/script_projectiles.gd")
	SP.clear()
	SP.add_entry(2694266206, Vector3(-622.43, -233.65, 58.41), true)
	check(int(call.call("IS_PROJECTILE_TYPE_WITHIN_DISTANCE", [vm.f32(-622.43), vm.f32(-233.65), vm.f32(58.41), 2694266206, vm.f32(1.0), 1])) == 1, "projectiles: BZ gas in the vent")
	check(int(call.call("IS_PROJECTILE_TYPE_WITHIN_DISTANCE", [vm.f32(-622.43), vm.f32(-233.65), vm.f32(58.41), 0x93E220BD, vm.f32(1.0), 1])) == 0, "projectiles: not a grenade")
	check(int(call.call("IS_PROJECTILE_TYPE_IN_ANGLED_AREA", [vm.f32(-620.70), vm.f32(-236.47), vm.f32(58.14), vm.f32(-624.12), vm.f32(-230.83), vm.f32(59.14), vm.f32(3.0), 2694266206, 1])) == 1, "projectiles: in the vent's angled area")
	SP.clear()
	check(int(call.call("IS_PROJECTILE_TYPE_WITHIN_DISTANCE", [vm.f32(-622.43), vm.f32(-233.65), vm.f32(58.41), 2694266206, vm.f32(1.0), 1])) == 0, "projectiles: none once cleared")
	# round 28: explosions (ScriptExplosions; the pinned 0x8764A5B95AE1F967 is IS_EXPLOSION_IN_SPHERE)
	var SE := preload("res://scripts/script_vm/script_explosions.gd")
	SE.clear()
	SE.clock_ms = 1000
	check(SE.type_of("EXP_TAG_BZGAS") == 21 and SE.type_of("GRENADE") == 0, "explosions: tag numbers")
	SE.add(21, Vector3(-622.43, -233.65, 58.41), SE.LOOPED_MS)
	check(int(call.call("IS_EXPLOSION_IN_SPHERE", [21, vm.f32(-622.43), vm.f32(-233.65), vm.f32(58.41), vm.f32(1.5)])) == 1, "explosions: BZ gas in the vent")
	check(int(call.call("IS_EXPLOSION_IN_SPHERE", [0, vm.f32(-622.43), vm.f32(-233.65), vm.f32(58.41), vm.f32(1.5)])) == 0, "explosions: not a grenade")
	check(int(call.call("IS_EXPLOSION_IN_SPHERE", [-1, vm.f32(-622.43), vm.f32(-233.65), vm.f32(58.41), vm.f32(1.5)])) == 1, "explosions: any type")
	check(int(call.call("IS_EXPLOSION_IN_AREA", [21, vm.f32(-625.0), vm.f32(-235.0), vm.f32(57.0), vm.f32(-620.0), vm.f32(-230.0), vm.f32(60.0)])) == 1, "explosions: in the box")
	check(int(call.call("IS_EXPLOSION_IN_ANGLED_AREA", [21, vm.f32(-620.70), vm.f32(-236.47), vm.f32(58.14), vm.f32(-624.12), vm.f32(-230.83), vm.f32(59.14), vm.f32(3.0)])) == 1, "explosions: in the angled area")
	SE.clock_ms = 1000 + SE.LOOPED_MS + 1
	check(int(call.call("IS_EXPLOSION_IN_SPHERE", [21, vm.f32(-622.43), vm.f32(-233.65), vm.f32(58.41), vm.f32(1.5)])) == 0, "explosions: gone once spent")
	SE.clock_ms = -1
	SE.clear()
	# missions round 31: script fires and petrol (natives_fire, PetrolTrail)
	var PT := preload("res://scripts/script_vm/petrol_trail.gd")
	PT.reset()
	var no_fire := int(call.call("GET_NUMBER_OF_FIRES_IN_RANGE", [vm.f32(2450.0), vm.f32(4955.0), vm.f32(44.0), vm.f32(0.6)]))
	check(no_fire == 0, "fires: none burning")
	var sf := int(call.call("START_SCRIPT_FIRE", [vm.f32(2450.0), vm.f32(4955.0), vm.f32(44.0), 25, 1]))
	check(sf != 0 and int(call.call("GET_NUMBER_OF_FIRES_IN_RANGE", [vm.f32(2450.3), vm.f32(4955.0), vm.f32(44.0), vm.f32(0.6)])) == 1,
		"fires: a script fire in range")
	call.call("REMOVE_SCRIPT_FIRE", [sf])
	check(int(call.call("GET_NUMBER_OF_FIRES_IN_RANGE", [vm.f32(2450.3), vm.f32(4955.0), vm.f32(44.0), vm.f32(0.6)])) == 0, "fires: removed")
	for i in 10:
		PT.pour(Vector3(2450.0, 4955.0 + i * 0.31, 44.0))
	check(PT.decals.size() == 10 and PT.in_range(Vector3(2450.0, 4956.0, 44.0), 0.3), "petrol: poured every 0.3 m and more")
	check(int(call.call("GET_NUMBER_OF_FIRES_IN_RANGE", [vm.f32(2450.0), vm.f32(4955.0), vm.f32(44.0), vm.f32(0.6)])) == 0, "petrol: wet petrol is no fire")
	PT.bullet_at_godot(Vector3(2450.0, 44.0, -4955.0))
	check(int(call.call("GET_NUMBER_OF_FIRES_IN_RANGE", [vm.f32(2450.0), vm.f32(4955.0), vm.f32(44.0), vm.f32(0.6)])) > 0, "petrol: a bullet lights it")
	for i in 30:
		PT.tick(1.0 / 30.0, [], [])
	check(int(call.call("GET_NUMBER_OF_FIRES_IN_RANGE", [vm.f32(2450.0), vm.f32(4957.7), vm.f32(44.0), vm.f32(0.6)])) > 0, "petrol: the fire runs along it")
	PT.reset()
	# (the blip alpha pair: 255 until set, then as set)
	var bl := int(call.call("ADD_BLIP_FOR_COORD", [vm.f32(1.0), vm.f32(2.0), vm.f32(3.0)]))
	check(int(call.call("GET_BLIP_ALPHA", [bl])) == 255, "blips: alpha 255 by default")
	call.call("SET_BLIP_ALPHA", [bl, 0])
	check(int(call.call("GET_BLIP_ALPHA", [bl])) == 0, "blips: alpha as set")
	# round 28: spline cams as timing (nodes' lengths, phase from the time since active)
	var t_keep: int = vm.time_ms
	var sc := int(call.call("CREATE_CAMERA", [1665938388, 0]))
	call.call("ADD_CAM_SPLINE_NODE_USING_GAMEPLAY_FRAME", [sc, 0, 2])
	call.call("ADD_CAM_SPLINE_NODE_USING_CAMERA", [sc, 0, 1000, 2])
	call.call("ADD_CAM_SPLINE_NODE_USING_CAMERA", [sc, 0, 1000, 2])
	call.call("SET_CAM_ACTIVE", [sc, 1])
	vm.time_ms = t_keep + 500
	check(absf(vm.as_float(call.call("GET_CAM_SPLINE_PHASE", [sc])) - 0.25) < 0.01, "spline: a quarter in")
	check(int(call.call("GET_CAM_SPLINE_NODE_INDEX", [sc])) == 1, "spline: in the first timed node")
	vm.time_ms = t_keep + 2500
	check(absf(vm.as_float(call.call("GET_CAM_SPLINE_PHASE", [sc])) - 1.0) < 0.001, "spline: done")
	vm.time_ms = t_keep
	# round 28: scenario points (needs gamedata/population/script_scenarios, converter/script_scenarios.py)
	if FileAccess.file_exists("res://gamedata/population/script_scenarios/index.json"):
		check(int(call.call("DOES_SCENARIO_OF_TYPE_EXIST_IN_AREA", [vm.f32(162.69), vm.f32(-3115.67), vm.f32(4.95),
			vm.string_ptr("WORLD_HUMAN_SECURITY_SHINE_TORCH"), vm.f32(1.0), 1])) == 1, "scenarios: the depot's torch post")
		check(int(call.call("DOES_SCENARIO_OF_TYPE_EXIST_IN_AREA", [vm.f32(162.69), vm.f32(-3115.67), vm.f32(4.95),
			vm.string_ptr("WORLD_HUMAN_SMOKING"), vm.f32(1.0), 1])) == 0, "scenarios: not another type there")
		check(int(call.call("DOES_SCENARIO_EXIST_IN_AREA", [vm.f32(155.74), vm.f32(-3098.89), vm.f32(4.93), vm.f32(0.5), 0])) == 1, "scenarios: any type within 0.5 m")
		check(int(call.call("DOES_SCENARIO_EXIST_IN_AREA", [vm.f32(0.0), vm.f32(0.0), vm.f32(500.0), vm.f32(0.5), 0])) == 0, "scenarios: none in the sky")
	else:
		print("skip scenario point checks (no gamedata)")
	host.free()

class FakeRig:
	var head: Node3D
	func _init(h: Node3D) -> void:
		head = h

# -- scripted conversations (dialogue_handler's phone call sequence) ----------------------
class FakeSpeech:
	var played := []
	func play_line(info: Dictionary) -> float:
		played.push_back(info)
		return 0.5 if info.label.ends_with("_1") else -1.0  # the second line has no audio: estimate
	func stop_line() -> void:
		pass

func conversations() -> void:
	var host := ScriptHost.new(false, FIXTURES)
	host.install_natives()
	var vm = host.vm
	var call := func(n: String, args: Array) -> Variant: return vm.natives[n].call(vm, null, args)
	var events := []
	host.ui_called.connect(func(k: String, d: Dictionary) -> void:
		if k == "conversation" or (k == "text" and d.get("conversation", false)):
			events.push_back([k, d]))
	var speech := FakeSpeech.new()
	host.speech_player = speech
	call.call("REQUEST_ADDITIONAL_TEXT_FOR_DLC", [vm.string_ptr("ARM1AUD"), 14])
	call.call("CREATE_NEW_SCRIPTED_CONVERSATION", [])
	call.call("ADD_PED_TO_CONVERSATION", [1, 77, vm.string_ptr("FRANKLIN")])
	for k in 2:
		var lbl := "ARM1_CALL_%d" % (k + 1)
		call.call("ADD_LINE_TO_CONVERSATION", [1, vm.string_ptr("ARM1_CALL_0%d" % (k + 1)), vm.string_ptr(lbl), 0, 0, 0, 0, 1, 1, 0, 1, 0, 0])
	call.call("PRELOAD_SCRIPT_PHONE_CONVERSATION", [1, 1])
	check(call.call("IS_MOBILE_PHONE_CALL_ONGOING", []) == 1 and call.call("GET_IS_PRELOADED_CONVERSATION_READY", []) == 1,
		"conversation: a preloaded phone call counts as ongoing and ready")
	call.call("START_PRELOADED_CONVERSATION", [])
	check(call.call("GET_CURRENT_SCRIPTED_CONVERSATION_LINE", []) == 0 and speech.played.size() == 1, "conversation: first line plays")
	check(speech.played[0].voice == "FRANKLIN" and speech.played[0].awc == "arm1" and speech.played[0].filename == "ARM1_CALL_01",
		"conversation: line info (voice, speech AWC from the block, filename) %s" % [speech.played[0]])
	var frames := 0
	while call.call("IS_MOBILE_PHONE_CALL_ONGOING", []) == 1 and frames < 1000:
		host.conversation.tick(33)
		frames += 1
	var est: int = ScriptConversation.ESTIMATE_MIN_MS
	var want := ceili((500 + est + 2 * ScriptConversation.GAP_BETWEEN_LINES_MS) / 33.0)
	check(absi(frames - want) <= 1, "conversation: the call lasts its lines (%d frames, want ~%d)" % [frames, want])
	check(speech.played.size() == 2 and call.call("IS_SCRIPTED_CONVERSATION_ONGOING", []) == 0, "conversation: both lines played, then over")
	var kinds := events.map(func(e): return e[1].get("call", e[0]))
	check(kinds == ["start", "line", "text", "line", "text", "end"], "conversation: UI events %s" % [kinds])
	check(host.gaps.has("speech: arm1/ARM1_CALL_02") and not host.gaps.has("speech: arm1/ARM1_CALL_01"), "conversation: a line without audio is a speech gap %s" % [host.gaps.keys()])
	# STOP ends it at once
	call.call("CREATE_NEW_SCRIPTED_CONVERSATION", [])
	call.call("ADD_LINE_TO_CONVERSATION", [1, vm.string_ptr("X_01"), vm.string_ptr("X_1"), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
	call.call("START_SCRIPT_CONVERSATION", [1, 1, 0, 1])
	check(call.call("IS_SCRIPTED_CONVERSATION_ONGOING", []) == 1 and call.call("IS_MOBILE_PHONE_CALL_ONGOING", []) == 0,
		"conversation: a face-to-face conversation is not a phone call")
	call.call("STOP_SCRIPTED_CONVERSATION", [0])
	check(call.call("IS_SCRIPTED_CONVERSATION_ONGOING", []) == 0, "conversation: STOP ends it")
	# text tables: labels exist in global or a loaded block; blocks exist when exported
	var old_root: String = GfxLibrary.root
	# an explicitly empty table set (the checkout may hold real exported tables)
	DirAccess.make_dir_recursive_absolute("user://qc_text_empty")
	GfxLibrary.root = "user://qc_text_empty"
	GfxText._tables.clear()
	check(call.call("DOES_TEXT_LABEL_EXIST", [vm.string_ptr("ANY_LABEL")]) == 1, "text: without exported tables every label exists")
	var dir := "user://qc_text_test/text/%s" % GfxText.language
	DirAccess.make_dir_recursive_absolute(dir)
	var write := func(table: String, labels: Array) -> void:
		var d := {}
		for l in labels:
			d["%08x" % GfxText.joaat(l)] = "text of " + l
		var fo := FileAccess.open("%s/%s.json" % [dir, table], FileAccess.WRITE)
		fo.store_string(JSON.stringify(d))
		fo.close()
	write.call("global", ["GLOBAL_A"])
	write.call("tst1aud", ["TST1_CALL_1", "TST1_CALL_2"])
	GfxLibrary.root = "user://qc_text_test"
	GfxText._tables.clear()
	var lbl := func(s: String) -> int: return call.call("DOES_TEXT_LABEL_EXIST", [vm.string_ptr(s)])
	check(lbl.call("GLOBAL_A") == 1 and lbl.call("TST1_CALL_1") == 0, "text: a block's labels exist only once it is loaded")
	check(call.call("DOES_TEXT_BLOCK_EXIST", [vm.string_ptr("TST1AUD")]) == 1 and call.call("DOES_TEXT_BLOCK_EXIST", [vm.string_ptr("NOPEAUD")]) == 0,
		"text: DOES_TEXT_BLOCK_EXIST follows the exported tables")
	call.call("REQUEST_ADDITIONAL_TEXT", [vm.string_ptr("TST1AUD"), 14])
	check(lbl.call("TST1_CALL_1") == 1 and lbl.call("TST1_CALL_2") == 1 and lbl.call("TST1_CALL_3") == 0,
		"text: dialogue_handler's line probe stops at the first missing label")
	check(host.conversation.text_for("TST1_CALL_2") == "text of TST1_CALL_2", "text: subtitle text from the block")
	GfxLibrary.root = old_root
	GfxText._tables.clear()
	host.free()

# -- equivalence on the real boot --------------------------------------------------------
func _host(native: bool) -> ScriptHost:
	var host := ScriptHost.new(native)
	# a logical player and assumed assets: the new-game flow then starts prologue1 (frame 76), so
	# the mission natives are compared too
	host.player = Node3D.new()
	host.assume_assets = true
	host.install_natives()
	host.set_process(false)
	host.vm.log_natives = true
	return host

func _globals_raw(host: ScriptHost) -> PackedInt64Array:
	if host.native_vm:
		return host.vm.globals_range(0, host.vm.global_count())
	var out := PackedInt64Array()
	out.resize(host.vm.globals.size())
	for i in host.vm.globals.size():
		out[i] = raw(host.vm.globals[i])
	return out

func equivalence(frames: int) -> void:
	var a := _host(false)
	var b := _host(true)
	check(b.native_vm and not a.native_vm, "equivalence: one host per VM")
	a.boot()
	b.boot()
	var first_bad := -1
	var calls := 0
	for f in frames:
		a._process(1.0 / 30.0)
		b._process(1.0 / 30.0)
		var la: Array = a.vm.native_log.map(func(e): return "%s|%s|%s->%d" % [e[1], e[2], e[3], e[4]])
		var lb: Array = b.vm.get_native_log().map(func(e): return "%s|%s|%s->%d" % [e[1], e[2], e[3], e[4]])
		calls += la.size()
		if la != lb and first_bad < 0:
			first_bad = f
			for i in maxi(la.size(), lb.size()):
				var x = la[i] if i < la.size() else "-"
				var y = lb[i] if i < lb.size() else "-"
				if x != y:
					print("  frame %d call %d: gdscript %s vs native %s" % [f, i, x, y])
					print("  before: ", la.slice(maxi(0, i - 6), i))
					print("  gdscript after: ", la.slice(i, i + 4), "\n  native after: ", lb.slice(i, i + 4))
					break
		a.vm.native_log.clear()
		b.vm.clear_native_log()
	check(first_bad < 0, "equivalence: identical native calls every frame for %d frames (%d calls)" % [frames, calls])
	var ga := _globals_raw(a)
	var gb := _globals_raw(b)
	var n := maxi(ga.size(), gb.size())
	var diff := 0
	var first := -1
	for i in n:
		var x: int = ga[i] if i < ga.size() else 0
		var y: int = gb[i] if i < gb.size() else 0
		if x != y:
			diff += 1
			if first < 0:
				first = i
	check(diff == 0, "equivalence: globals identical (%d slots; %d differ, first %d)" % [n, diff, first])
	# instruction counts differ by design: the GDExtension executes the NOP / J page padding a CALL may
	# land on, the GDScript VM resolves it at load
	var ra := a.thread_rows().map(func(r): return "%s:%d" % [r[1], r[2]])
	var rb := b.thread_rows().map(func(r): return "%s:%d" % [r[1], r[2]])
	check(ra == rb, "equivalence: same threads and states (%d threads)" % ra.size())
	if ra != rb:
		print("  gdscript ", ra.slice(0, 8), "\n  native   ", rb.slice(0, 8))
	for h in [a, b]:
		h.player.free()
		h.free()

# -- benchmark ------------------------------------------------------------------------------
func benchmark(frames: int) -> void:
	var host := ScriptHost.new(true)
	host.install_natives()
	host.set_process(false)
	host.vm.log_natives = _arg("trace", 0) > 0
	var t_load := Time.get_ticks_usec()
	host.boot()
	print("boot load %.1f ms" % ((Time.get_ticks_usec() - t_load) / 1000.0))
	var times := PackedFloat64Array()
	var half := frames / 2
	var insns_half := 0
	for i in frames:
		host._process(1.0 / 30.0)
		times.push_back(host.tick_ms)
		if i == half - 1:
			insns_half = _insns(host)
	var steady := _insns(host) - insns_half
	var tail := times.slice(half)
	var tail_sum := 0.0
	for x in tail:
		tail_sum += x
	var sorted := times.duplicate()
	sorted.sort()
	var tail_sorted := tail.duplicate()
	tail_sorted.sort()
	var rows := host.thread_rows()
	var errors := rows.filter(func(r): return r[2] == YscVm.ERRORED)
	print("native VM: frames %d  threads %d  errored %d" % [frames, rows.size(), errors.size()])
	for e in errors.slice(0, 10):
		print("  ", e[3])
	print("native VM ms/frame: all median %.3f max %.1f; steady (2nd half) median %.3f p95 %.3f mean %.3f" % [
		sorted[frames / 2], sorted[-1], tail_sorted[tail.size() / 2], tail_sorted[int(tail.size() * 0.95)],
		tail_sum / maxi(tail.size(), 1)])
	print("steady instructions/frame %.0f; GDScript-dispatched natives total %d" % [
		float(steady) / (frames - half), _sum(host.vm.get_script_call_counts())])
	var sc: Dictionary = host.vm.get_script_call_counts()
	var keys := sc.keys()
	keys.sort_custom(func(x, y): return sc[x] > sc[y])
	print("  top GDScript natives: ", ", ".join(keys.slice(0, 10).map(func(k): return "%s x%d" % [k, sc[k]])))
	var unk: Dictionary = host.unbound_natives()
	var uk := unk.keys()
	uk.sort_custom(func(x, y): return unk[x] > unk[y])
	print("unbound natives called: %d; top: %s" % [uk.size(), ", ".join(uk.slice(0, 12).map(func(k): return "%s x%d" % [k, unk[k]]))])
	if _arg("trace", 0) > 0:
		for e in host.vm.get_native_log().slice(0, _arg("trace", 0)):
			print("  ", e)
	check(errors.is_empty(), "story boot runs %d frames without VM errors (native VM)" % frames)
	check(tail_sorted[tail.size() / 2] < 2.0, "steady-state VM time under 2 ms/frame (median %.3f ms)" % tail_sorted[tail.size() / 2])
	host.free()

func _sum(d: Dictionary) -> int:
	var s := 0
	for v in d.values():
		s += v
	return s

func _insns(host: ScriptHost) -> int:
	var n := 0
	for r in host.thread_rows():
		n += r[4]
	return n
