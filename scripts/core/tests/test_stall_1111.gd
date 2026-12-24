extends SceneTree
## Stall frames (11-11; converter/FORMATS.md "Stall frames (11-11)"). Synthetic, no game files.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_stall_1111.gd
## * ThreadTune.nice_value / here_env (QC_TRAFFIC_NICE): unset or not a number asks for nothing; off Android nothing is set.
## * ScriptHost.slow_tick_line (QC_VM_SLOW_TICK_MS): a tick's profile as one line, the dearest natives and scripts first.
## * The switches of this round are read where the notes say.
## The engine patch (tools/godot_patches/0025) has no test here: it is Android-only C++ (NOT built, NOT run).

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## A stand-in for the population's data / lights: says on which thread it was freed.
class Marker extends RefCounted:
	static var freed := {}
	static var mtx := Mutex.new()
	var tag := ""
	var data: RefCounted
	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE:
			mtx.lock()
			freed[tag] = OS.get_thread_caller_id()
			mtx.unlock()

func _freed_on(tag: String) -> int:
	Marker.mtx.lock()
	var t := int(Marker.freed.get(tag, -1))
	Marker.mtx.unlock()
	return t

func _pair(tag: String) -> Array:
	var d := Marker.new()
	d.tag = tag + ".data"
	var l := Marker.new()
	l.tag = tag + ".lights"
	l.data = d
	return [d, l]

func _wait_tasks(pop: Population) -> void:
	for t in pop._release_tasks:
		WorkerThreadPool.wait_for_task_completion(t)
	pop._release_tasks.clear()

## Population._release_on_worker: the old data is freed on the worker, whoever lets go of it last.
func _pop_release() -> void:
	if Marker.mtx == null:
		Marker.mtx = Mutex.new()
		Marker.freed = {}
	var main_id := OS.get_main_thread_id()
	var pop := Population.new()
	# as before (QC_OLD_POP_RELEASE=1): the worker empties its box while a manager still holds the data; the manager's
	# reference is then the last and the data is freed on the main thread
	Population.OLD_POP_RELEASE = true
	var holder: Array = _pair("old")
	pop._release_on_worker(holder.duplicate())
	_wait_tasks(pop)
	check(_freed_on("old.data") == -1, "old path: the worker's box emptied, the data still held by a manager")
	holder.clear()
	check(_freed_on("old.data") == main_id and _freed_on("old.lights") == main_id, "old path: the data and lights freed on the main thread, where the manager let go")
	# now: the box waits RELEASE_AFTER_FRAMES frames; the managers let go meanwhile; the frees are the worker's
	Population.OLD_POP_RELEASE = false
	holder = _pair("new")
	pop._release_on_worker(holder.duplicate())
	for i in Population.RELEASE_AFTER_FRAMES - 1:
		pop._release_step()
	check(pop._release_wait.size() == 1 and pop._release_tasks.is_empty() and pop.release_handed == 0,
		"new path: the box waits (%d frames) while the managers hold the data" % (Population.RELEASE_AFTER_FRAMES - 1))
	holder.clear()   # (the managers and the frame's freed nodes let go)
	check(_freed_on("new.data") == -1 and _freed_on("new.lights") == -1, "new path: the managers' references gone, nothing freed on the main thread")
	pop._release_step()
	check(pop._release_wait.is_empty() and pop.release_handed == 1, "new path: the box handed over after RELEASE_AFTER_FRAMES frames")
	_wait_tasks(pop)
	var td := _freed_on("new.data")
	var tl := _freed_on("new.lights")
	check(td != -1 and td != main_id and tl != -1 and tl != main_id, "new path: the data and lights freed on a worker thread (%d, %d; main %d)" % [td, tl, main_id])
	# something that keeps the old data past the wait: it lives on, and goes where that lets go (as before)
	holder = _pair("kept")
	pop._release_on_worker(holder.duplicate())
	for i in Population.RELEASE_AFTER_FRAMES:
		pop._release_step()
	_wait_tasks(pop)
	check(pop._release_wait.is_empty() and pop.release_handed == 2 and _freed_on("kept.data") == -1, "kept: the data alive while something else holds it")
	holder.clear()
	check(_freed_on("kept.data") == main_id, "kept: freed where its last holder lets go (the main thread, as before)")
	# an empty slot (no lights) and a box of one
	var one := Marker.new()
	one.tag = "one"
	pop._release_on_worker([one, null])
	one = null
	for i in Population.RELEASE_AFTER_FRAMES:
		pop._release_step()
	_wait_tasks(pop)
	check(_freed_on("one") != -1 and _freed_on("one") != main_id, "a box with an empty slot: freed on a worker")
	pop.free()

## What ScriptCombat.arm / _arm_step ask of the script host.
class FakeHost extends RefCounted:
	var peds := {}     ## handle -> ScriptPed
	var _state := {}   ## handle -> entity state
	func script_ped(h: int) -> Node:
		return peds.get(h)
	func entity(h: int) -> Node3D:
		return peds.get(h)
	func entity_state(h: int) -> Dictionary:
		return _state.get_or_add(h, {})
	func player_handle() -> int:
		return 1

func _fake_ped() -> ScriptPed:
	var p := ScriptPed.new()
	p.set_process(false)
	var sk := Skeleton3D.new()
	sk.add_bone("PH_R_Hand")
	p.add_child(sk)
	p.skeleton = sk
	p.built = true
	return p

func _hash(weapon: String) -> int:
	return YscVm.joaat(weapon.to_lower()) & 0xFFFFFFFF

## ScriptCombat.arm in the game: a model that is not parsed yet does not hold the tick; the gun comes when it is in.
func _arm_staged() -> void:
	if not (WeaponData.exists("WEAPON_ASSAULTRIFLE") and WeaponData.exists("WEAPON_PISTOL") and WeaponData.exists("WEAPON_SMG")
			and WeaponData.get_info("WEAPON_ASSAULTRIFLE").has("glb")):
		print("skip arm: no gamedata/weapons")
		return
	if HeldWeapon._pre_mutex == null:
		HeldWeapon._pre_mutex = Mutex.new()   # (a --script run: the class's static initialisers were skipped)
	var host := FakeHost.new()
	var combat := ScriptCombat.new(host)
	var was_installed := FrameProbe.installed
	FrameProbe.installed = true
	ScriptCombat.OLD_ARM_SYNC = false
	var rifle := str(WeaponData.get_info("WEAPON_ASSAULTRIFLE")["glb"])
	var ped := _fake_ped()
	get_root().add_child(ped)
	host.peds[10] = ped
	host._state[10] = {"weapon": _hash("WEAPON_ASSAULTRIFLE")}
	check(not HeldWeapon.models_ready([rifle]), "arm: the rifle's model is not parsed at the start")
	var t0 := Time.get_ticks_usec()
	combat.arm(10)
	var ask_ms := (Time.get_ticks_usec() - t0) / 1000.0
	check(not host._state[10].has("gun_node") and combat._arm_wait.get(10, "") == "WEAPON_ASSAULTRIFLE" and combat.arm_staged == 1,
		"arm: a model not parsed yet leaves the ped without its gun node and waiting")
	check(not HeldWeapon._models.has(rifle), "arm: nothing parsed in the call (%.2f ms)" % ask_ms)
	# a second ped asks for the same model while it is being parsed; a third changes its mind; a fourth dies
	for h in [11, 12, 13]:
		var q := _fake_ped()
		get_root().add_child(q)
		host.peds[h] = q
		host._state[h] = {"weapon": _hash("WEAPON_ASSAULTRIFLE")}
		combat.arm(h)
	host._state[12]["weapon"] = ScriptCombat.UNARMED
	(host.peds[13] as Node).set_meta("qc_dead", true)
	var frames := 0
	var worst_ms := 0.0
	while combat._arm_wait.has(10) and frames < 2000:
		await process_frame
		var ts := Time.get_ticks_usec()
		combat._arm_step()
		worst_ms = maxf(worst_ms, (Time.get_ticks_usec() - ts) / 1000.0)
		frames += 1
	var gun: Variant = host._state[10].get("gun_node")
	check(gun is BoneAttachment3D and str((gun as Node).get_meta("weapon", "")) == "WEAPON_ASSAULTRIFLE" and (gun as Node).get_child_count() == 1,
		"arm: the gun is on the hand bone once its model is in (%d frames; the dearest step %.2f ms)" % [frames, worst_ms])
	check(host._state[11].get("gun_node") is BoneAttachment3D, "arm: a second ped waiting for the same model gets its gun too")
	check(not host._state[12].has("gun_node") and not host._state[13].has("gun_node") and combat._arm_wait.is_empty(),
		"arm: a ped that holds something else by then, and a dead one, get none; nobody is left waiting")
	# a model that is in: the gun at once, as before
	host._state[11]["weapon"] = _hash("WEAPON_ASSAULTRIFLE")
	var n0 := combat.arm_staged
	var q2 := _fake_ped()
	get_root().add_child(q2)
	host.peds[14] = q2
	host._state[14] = {"weapon": _hash("WEAPON_ASSAULTRIFLE")}
	combat.arm(14)
	check(host._state[14].get("gun_node") is BoneAttachment3D and combat.arm_staged == n0, "arm: a model already parsed gives the gun in the call")
	# QC_OLD_ARM_SYNC=1: parsed in the call, as before; outside the game (no frames to wait in) likewise
	ScriptCombat.OLD_ARM_SYNC = true
	host._state[14]["weapon"] = _hash("WEAPON_PISTOL")
	t0 = Time.get_ticks_usec()
	combat.arm(14)
	var gun2: Variant = host._state[14].get("gun_node")
	check(gun2 is BoneAttachment3D and str((gun2 as Node).get_meta("weapon", "")) == "WEAPON_PISTOL" and combat.arm_staged == n0,
		"arm, old path: the pistol parsed in the call (%.1f ms on the main thread)" % ((Time.get_ticks_usec() - t0) / 1000.0))
	ScriptCombat.OLD_ARM_SYNC = false
	FrameProbe.installed = false
	host._state[14]["weapon"] = _hash("WEAPON_SMG")
	combat.arm(14)
	var gun3: Variant = host._state[14].get("gun_node")
	check(gun3 is BoneAttachment3D and str((gun3 as Node).get_meta("weapon", "")) == "WEAPON_SMG" and combat.arm_staged == n0,
		"arm outside the game (a tool, a test without frames): parsed in the call")
	FrameProbe.installed = was_installed
	for h in host.peds:
		(host.peds[h] as Node).queue_free()
	HeldWeapon.stop_preload()

## BoatWake.warm: the wake's material and the foam map's decode made ahead of the first boat, once.
func _wake_warm() -> void:
	var BW: GDScript = load("res://scripts/vehicles/boat_wake.gd")
	if not FileAccess.file_exists(str(BW.get("TEX"))):
		print("skip wake: no gamedata/env/tex/waterfoam.png")
		return
	BW.set("OLD_WAKE_WARM", true)
	check(not BW.call("warm") and BW.get("_mat") == null and int(BW.get("_tex_task")) < 0, "wake, old path: nothing made ahead of the first boat")
	BW.set("OLD_WAKE_WARM", false)
	check(BW.call("warm") and BW.get("_mat") is ShaderMaterial and int(BW.get("_tex_task")) >= 0, "wake: warm() makes the material and starts the foam map's decode")
	var m: Variant = BW.get("_mat")
	check(not BW.call("warm") and BW.call("material") == m, "wake: once; the first boat's wake takes the same material")
	var tries := 0
	while BW.call("texture") == null and tries < 500:
		await process_frame
		tries += 1
	check(BW.call("texture") is Texture2D, "wake: the foam map decoded on the worker is taken when asked for")

func _run() -> void:
	_nice()
	_slow_tick()
	_pop_release()
	await _arm_staged()
	await _wake_warm()
	_switches()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _nice() -> void:
	check(ThreadTune.nice_value("") == ThreadTune.NICE_UNSET and ThreadTune.nice_value("x") == ThreadTune.NICE_UNSET
		and ThreadTune.nice_value("1.5") == ThreadTune.NICE_UNSET, "QC_TRAFFIC_NICE: unset or not a whole number asks for nothing")
	check(ThreadTune.nice_value("-10") == -10 and ThreadTune.nice_value(" 0 ") == 0, "QC_TRAFFIC_NICE: -10 and 0 are taken as they are")
	check(ThreadTune.nice_value("-50") == -19 and ThreadTune.nice_value("40") == 10, "QC_TRAFFIC_NICE: held to -19 .. 10")
	if ThreadTune._mtx == null:
		ThreadTune._mtx = Mutex.new()   # (a --script run: the class's static initialisers were skipped)
	var before := ThreadTune.changes.size()
	OS.set_environment("QC_TEST_NICE_1111", "-10")
	ThreadTune.here_env("test", "QC_TEST_NICE_1111")
	ThreadTune.here_env("test", "QC_TEST_NICE_1111_UNSET")
	check(ThreadTune.changes.size() == before, "QC_TRAFFIC_NICE: off Android no thread's priority is touched")

func _slow_tick() -> void:
	var p := {"frames": 1,
		"natives": {"REQUEST_MODEL": [2, 400], "CREATE_VEHICLE": [1, 131200], "GET_GAME_TIMER": [900, 2100], "A": [1, 10],
			"B": [1, 9], "C": [1, 8], "D": [1, 7]},
		"scripts": {"vehicle_gen_controller": [133000, 131700, 5000, 12, 1], "main": [4000, 2100, 90000, 950, 1],
			"a": [30, 0, 10, 0, 1], "b": [20, 0, 10, 0, 1], "c": [10, 0, 10, 0, 1]}}
	var line := ScriptHost.slow_tick_line(p)
	check(line.begins_with("natives (calls, ms) CREATE_VEHICLE 1/131.2, GET_GAME_TIMER 900/2.1, REQUEST_MODEL 2/0.4"),
		"slow tick: the natives by their time, with calls and ms (%s)" % line)
	check(line.contains("; scripts (run / natives ms) vehicle_gen_controller 133.0/131.7, main 4.0/2.1, a 0.0/0.0, b 0.0/0.0")
		and not line.contains(", c 0.0"), "slow tick: the four dearest scripts, run and native ms")
	check(not line.contains("D 1/0.0"), "slow tick: six natives at most")
	check(ScriptHost.slow_tick_line({}) == "natives (calls, ms) ; scripts (run / natives ms) ", "slow tick: an empty profile is an empty line")

func _switches() -> void:
	for e in [["res://scripts/core/thread_tune.gd", "QC_TRAFFIC_NICE"], ["res://scripts/population/traffic_population.gd", "QC_TRAFFIC_NICE"],
			["res://scripts/script_vm/script_host.gd", "QC_VM_SLOW_TICK_MS"], ["res://scripts/population/population.gd", "QC_OLD_POP_RELEASE"],
			["res://scripts/script_vm/script_combat.gd", "QC_OLD_ARM_SYNC"], ["res://scripts/vehicles/boat_wake.gd", "QC_OLD_WAKE_WARM"]]:
		var src := FileAccess.get_file_as_string(str(e[0]))
		check(src.contains(str(e[1])), "%s is read in %s" % [e[1], str(e[0]).get_file()])
