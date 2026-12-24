extends SceneTree
## Saves on the story chain, headless (native VM, the game's own scripts):
##
##     Godot --headless --path . --script res://scripts/save/tests/test_save_chain.gd -- [--after=prologue1|armenian1]
##         [--frames=6000] [--load-frames=1500] [--keep]
##
## 1. A new game: the missions before the next one are passed as their own pass routines would (StoryStart's
##    shortcut, as the device's story start does); the flow books the passes; the test waits for autosave_controller's
##    DO_AUTO_SAVE (the autosave slot written by SaveGame) and for the flow to launch the next mission.
## 2. "Quit": that host is freed. A new host loads the autosave as the picker's Continue does (SaveGame.begin_load /
##    finish_load, then the same boot startup -> main): the registry puts the saved globals back at STOP_SAVE_DATA,
##    and the flow must launch the same next mission by itself, with no prologue1, the player the saved character in
##    Los Santos.
## Exit 0 on PASS. Saves go to user://test_saves (removed at the start; --keep leaves them after).

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const DT := 1.0 / 30.0
## the mission the flow launches next after each start's passes
const NEXT := {"prologue1": "armenian1", "armenian1": ""}  # after armenian1 the flow waits on Simeon's call: no launch to wait for

var failures: PackedStringArray = []

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

func _check(ok: bool, what: String) -> void:
	print("[test_save_chain] %s: %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		failures.append(what)

func _initialize() -> void:
	if not ClassDB.class_exists("YscVmNative"):
		print("[test_save_chain] SKIP: no native VM (scripts/script_vm/bin)")
		quit(0)
		return
	if not FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/startup.qsc"):
		print("[test_save_chain] SKIP: no story scripts (gamedata/scripts)")
		quit(0)
		return
	_run.call_deferred()

func _make_host() -> ScriptHost:
	var h := ScriptHost.new(true)
	var player := ScriptedPlayer.AimingPlayer.new()
	player.name = "Player%d" % Time.get_ticks_usec()
	root.add_child(player)
	h.player = player
	h.read_input = false
	h.story_log = false
	return h

func _row(h: ScriptHost, nm: String) -> Array:
	for r in h.thread_rows():
		if String(r[1]).to_lower() == nm and int(r[2]) != 3:
			return r
	return []

func _run() -> void:
	var after := _arg("after", "armenian1")  # (no autosave after prologue1: autosave_controller starts after armenian1)
	var next: String = NEXT.get(after, "")
	SaveGame.dir_override = "user://test_saves"
	for s in SaveGame.slots():
		SaveGame.delete(s)
	# -- 1. new game ------------------------------------------------------------------------------------------------
	var h := _make_host()
	var start := StoryStart.create(h, "armenian1" if after == "prologue1" else "free")
	root.add_child(h)
	h.set_process(false)
	h.boot()
	var reg := SaveRegistry.of(h)
	var frames := int(_arg("frames", "6000"))
	var saved_f := -1
	var next_f := -1
	var started: Dictionary = {}
	for f in frames:
		start.step(DT)
		h._process(DT)
		for r in h.thread_rows():
			started[String(r[1]).to_lower()] = true
		if saved_f < 0 and reg.auto_saves > 0 and FileAccess.file_exists(SaveGame.slot_path(SaveGame.AUTOSAVE)):
			saved_f = f
			print("[test_save_chain] autosave at frame %d (passed %s)" % [f, ", ".join(start.passed)])
		if next != "" and next_f < 0 and not _row(h, next).is_empty():
			next_f = f
			print("[test_save_chain] the flow launched %s at frame %d" % [next, f])
		if saved_f >= 0 and (next == "" or next_f >= 0) and f > maxi(saved_f, next_f) + 30:
			break
	print("[test_save_chain] registry: %d blocks, %d registered slots %s" % [reg.blocks.size(), reg.registered_slots(), str(reg.blocks.keys())])
	_check(reg.blocks.has(114963) and int(reg.blocks[114963]["size"]) == 38594, "standard_global_reg registered g_114963 (38594 slots)")
	_check(reg.registered_slots() > 10000, "the scripts registered their saved fields (%d slots)" % reg.registered_slots())
	_check(saved_f >= 0, "autosave_controller's DO_AUTO_SAVE wrote the autosave after %s" % after)
	if next != "":
		_check(next_f >= 0, "the flow launched %s on the new game" % next)
	var g_strands_new: PackedInt64Array = h.vm.globals_range(114963 + 9094, 100)
	var model_new := h.player_model
	var pos_new: Array = NativesWorld.to_gta(NativesWorld.gpos(h.player))
	var unbound: Dictionary = h.unbound_natives()
	var save_hashes := []
	for k in preload("res://scripts/script_vm/natives/natives_save.gd").HASHES:
		if unbound.has(k):
			save_hashes.append(k)
	_check(save_hashes.is_empty(), "no save native left unbound (%s)" % str(save_hashes))
	# -- 2. quit -------------------------------------------------------------------------------------------------------
	var s := SaveGame.read(SaveGame.AUTOSAVE)
	_check(not s.is_empty() and not s.has("error"), "the autosave reads back (%s)" % str(s.get("error", s.get("meta", {}))))
	h.player.queue_free()
	h.queue_free()
	await process_frame
	await process_frame
	if s.is_empty() or s.has("error"):
		_end()
		return
	# -- 3. load (Continue) -------------------------------------------------------------------------------------------
	_check(SaveGame.latest() == SaveGame.AUTOSAVE, "Continue picks the autosave")
	var h2 := _make_host()
	SaveGame.begin_load(h2, s)
	root.add_child(h2)
	h2.set_process(false)
	SaveGame.finish_load(h2, s)
	h2.boot()
	var reg2 := SaveRegistry.of(h2)
	var started2: Dictionary = {}
	var next2_f := -1
	if _arg("log", "") != "":  # --log=<script>,...: their native calls after the load (diagnosis)
		h2.vm.log_natives = true
		if _arg("log", "") != "all":
			h2.vm.set_log_only(PackedStringArray(_arg("log", "").split(",", false)))
	for f in int(_arg("load-frames", "1500")):
		h2._process(DT)
		if h2.vm.log_natives:
			for e in h2.vm.get_native_log():
				if f < int(_arg("log-frames", "200")) and str(_arg("grep", "")) in str(e):
					print("[log] f %d %s" % [f, str(e).left(200)])
			h2.vm.clear_native_log()
		for r in h2.thread_rows():
			started2[String(r[1]).to_lower()] = true
		if next != "" and next2_f < 0 and not _row(h2, next).is_empty():
			next2_f = f
			print("[test_save_chain] loaded: the flow launched %s at frame %d" % [next, f])
		if next2_f >= 0 and f > next2_f + 30:
			break
	_check(reg2.restored.has(114963) and reg2.restored_slots > 10000, "the saved globals went back at STOP_SAVE_DATA (%d slots, blocks %s)" % [reg2.restored_slots, str(reg2.restored)])
	if next != "":
		_check(next2_f >= 0, "after the load the flow launched %s by itself" % next)
	for m in ["prologue1", "armenian1"] if after == "armenian1" else ["prologue1"]:
		_check(not started2.has(m), "%s did not start again" % m)
	_check(started2.has("flow_controller") and started2.has("autosave_controller"), "the flow and autosave_controller run after the load")
	var strands_ok := true
	var g_strands_load: PackedInt64Array = h2.vm.globals_range(114963 + 9094, 100)
	for i in 100:
		if g_strands_load[i] != g_strands_new[i]:
			strands_ok = false
	_check(strands_ok, "the flow's strands are as saved")
	_check(h2.player_model == model_new, "the player is the saved character (%s)" % h2.player_model)
	var p: Array = NativesWorld.to_gta(NativesWorld.gpos(h2.player))
	var in_ls: bool = float(p[0]) < 2500.0 or float(p[1]) > -4300.0
	_check(in_ls and Vector2(float(p[0]), float(p[1])).distance_to(Vector2(float(pos_new[0]), float(pos_new[1]))) < 300.0,
		"the player is in Los Santos at the save point (%s, saved %s)" % [str(p.map(func(x): return snappedf(x, 0.1))), str(pos_new.map(func(x): return snappedf(x, 0.1)))])
	print("[test_save_chain] slot title '%s', character %s, %d global slots, file %d bytes" % [s.get("meta", {}).get("title", ""),
		s.get("meta", {}).get("character", ""), int(s.get("meta", {}).get("global_slots", 0)),
		FileAccess.get_file_as_bytes(SaveGame.slot_path(SaveGame.AUTOSAVE)).size()])
	_end()

func _end() -> void:
	if not "--keep" in OS.get_cmdline_user_args():
		for s in SaveGame.slots():
			SaveGame.delete(s)
	print("[test_save_chain] %s" % ("PASS" if failures.is_empty() else "FAIL: " + "; ".join(failures)))
	quit(0 if failures.is_empty() else 1)
