extends SceneTree
## The safehouse bed's save, headless (native VM, the game's own scripts):
##
##     Godot --headless --path . --script res://scripts/save/tests/test_bed_save.gd -- [--frames=6000] [--log=1]
##
## 1. A new game with prologue1 and armenian1 passed (StoryStart "free", as test_save_chain), until the autosave after
##    armenian1. Franklin is the player.
## 2. savegame_bed is started as the world's script brain would start it at Franklin's bed (the engine has no script
##    brains yet: this harness launches it), Franklin stands at the bed and presses the context button.
## 3. The script fades out, sleeps (ADD_TO_CLOCK_TIME: Franklin 8 h) and opens the save menu (SET_SAVE_MENU_ACTIVE).
##    The game's save menu (SaveUi, GfxPauseMenu SAVEGAME) is driven like the player: slot 3, Yes. The slot is written,
##    GET_STATUS_OF_MANUAL_SAVE drops from 1 and the bed's script carries on (wakes up, fades in, ends or idles).
## Exit 0 on PASS. Saves go to user://test_bed_saves.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const DT := 1.0 / 30.0
const INPUT_CONTEXT := 51
## Franklin's bed in his aunt's house on Forum Drive (GTA metres; savegame_bed's own angled area decides)
## (the feet: the ped's root, GET_ENTITY_COORDS, is PED_ROOT_HEIGHT above; savegame_bed's angled area is z 30.1 .. 31.85)
const BED := Vector3(-18.1, -1441.5, 30.2)
const BED_ARG := 0

var failures: PackedStringArray = []

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

func _check(ok: bool, what: String) -> void:
	print("[test_bed_save] %s: %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		failures.append(what)

func _initialize() -> void:
	if not ClassDB.class_exists("YscVmNative") or not FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/savegame_bed.qsc"):
		print("[test_bed_save] SKIP: no native VM or no story scripts")
		quit(0)
		return
	if not GfxLibrary.has_movie("pause_menu_pages_save"):
		print("[test_bed_save] SKIP: no gamedata/ui")
		quit(0)
		return
	_run.call_deferred()

func _row(h: ScriptHost, nm: String) -> Array:
	for r in h.thread_rows():
		if String(r[1]).to_lower() == nm and int(r[2]) != 3:
			return r
	return []

func _run() -> void:
	SaveGame.dir_override = "user://test_bed_saves"
	for s in SaveGame.slots():
		SaveGame.delete(s)
	QuestPrefs.ARGS_OVERRIDE = "user://test_bed_args.txt"
	QuestPrefs.CFG_OVERRIDE = "user://test_bed_prefs.cfg"
	SaveUi.bare_menu = true
	var h := ScriptHost.new(true)
	var player := ScriptedPlayer.AimingPlayer.new()
	player.name = "Player"
	root.add_child(player)
	h.player = player
	h.read_input = false
	h.story_log = false
	var start := StoryStart.create(h, "free")
	root.add_child(h)
	h.set_process(false)
	h.boot()
	var reg := SaveRegistry.of(h)
	var f := 0
	while f < 4000 and reg.auto_saves == 0:
		start.step(DT)
		h._process(DT)
		f += 1
	_check(reg.auto_saves > 0, "the autosave after armenian1 (frame %d, player %s)" % [f, h.player_model])
	for i in 60:
		h._process(DT)
	await process_frame
	var ui := SaveUi.of(h)
	_check(ui != null and ui.is_inside_tree(), "SaveUi in the session")
	# -- the bed -----------------------------------------------------------------------------------------------------
	NativesWorld.set_gpos(player, NativesWorld.to_godot(BED.x, BED.y, BED.z))
	var clock0 := h.clock_minutes()
	var day0 := int(h.clock_day)
	if _arg("log", "") != "":
		h.vm.log_natives = true
		h.vm.set_log_only(PackedStringArray(_arg("log-scripts", "savegame_bed").split(",")))
	# savegame_bed is a world-point script brain (ScriptBrains: standard_global_init registers it at 40 m; the
	# ambient IPL's world point at Franklin's bed starts it with the point as its arguments); it ends itself once
	# IS_WORLD_POINT_WITHIN_BRAIN_ACTIVATION_RANGE reads false. The context prompt is gated on IS_CONTROL_ENABLED.
	# the bed's clip dictionaries are not exported yet (a gap the run lists): taken as loaded
	h.assume_assets = true
	var tid := 0
	for i in 60:
		h._process(DT)
		var r := _row(h, "savegame_bed")
		if not r.is_empty():
			tid = int(r[0])
			break
	_check(tid > 0, "savegame_bed started by its world-point brain (thread %d; brains launched %s)" % [tid, str(h.brains.launched.map(func(x): return x[1]))])
	var menu_f := -1
	var saved := false
	var control_back := -1
	var frames := int(_arg("frames", "3000"))
	var clock_at_menu := -1.0
	for i in frames:
		# the player presses the context button (the bed's prompt) until the menu has come and gone
		var press := menu_f < 0 and (i % 40) < 2
		h.controls[INPUT_CONTEXT] = [press, press and (i % 40) == 0, menu_f < 0 and (i % 40) == 2]
		h._process(DT)
		if h.vm.log_natives:
			for e in h.vm.get_native_log():
				var want := _arg("grep", "")
				var hit := want == ""
				for g in want.split(",", false):
					hit = hit or str(e).contains(g)
				if hit and i < int(_arg("log-frames", "400")):
					print("[log] f %d %s" % [i, str(e).left(220)])
			h.vm.clear_native_log()
		if menu_f < 0 and ui.menu != null:
			menu_f = i
			clock_at_menu = h.clock_minutes()
			print("[test_bed_save] save menu open at frame %d (status %d)" % [i, reg.manual_save_status()])
			_check(reg.manual_save_status() == 1, "GET_STATUS_OF_MANUAL_SAVE is 1 while the menu is up")
			var m := ui.menu
			await create_timer(0.5).timeout
			for k in 2:
				m.input("down")
				await create_timer(0.2).timeout
			m.input("accept")
			await create_timer(0.2).timeout
			_check(not m.alert.is_empty(), "the game's question before saving into the empty slot")
			m.input("accept")   # Yes
			await create_timer(0.2).timeout
			saved = ui.saves > 0
		if menu_f >= 0 and control_back < 0 and h.player_control:
			control_back = i
			print("[test_bed_save] the player has control again at frame %d" % i)
			break
		if i % 50 == 0:
			await process_frame
	_check(menu_f >= 0, "the bed opened the game's save menu (SET_SAVE_MENU_ACTIVE)")
	_check(saved and FileAccess.file_exists(SaveGame.slot_path("3")), "slot 3 written from the menu")
	var s := SaveGame.read("3")
	_check(not s.is_empty() and not s.has("error") and str(s.get("meta", {}).get("character", "")) == "player_one",
		"slot 3 is Franklin's save (%s)" % str(s.get("meta", {})))
	var slept := fposmod(clock_at_menu - clock0, 24.0 * 60.0)
	_check(absf(slept - 8.0 * 60.0) < 30.0, "Franklin slept 8 h (ADD_TO_CLOCK_TIME before the menu: %.0f min)" % slept)
	_check(reg.manual_save_status() != 1 and control_back > menu_f, "the bed's sequence carried on after the save (control back at frame %d)" % control_back)
	if not "--keep" in OS.get_cmdline_user_args():
		for sl in SaveGame.slots():
			SaveGame.delete(sl)
	print("[test_bed_save] %s" % ("PASS" if failures.is_empty() else "FAIL: " + "; ".join(failures)))
	quit(0 if failures.is_empty() else 1)
