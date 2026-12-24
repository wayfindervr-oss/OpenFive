extends SceneTree
## The saves' menus, headless, on the game's own movies (skips without gamedata/ui) and synthetic saves:
##  * the pause menu's GAME tab: the game's rows (Load Game, New Game ...), Load Game lists the saves (autosave first,
##    dimmed when they cannot be loaded), a save confirmed -> load_chosen(slot); New Game confirmed -> new_game_chosen;
##    on a mission (the scripts' SET_MISSION_FLAG) both are refused with the game's text;
##  * the save menu (FE_MENU_VERSION_SAVEGAME, savegame_bed / save_anywhere): 15 slots, an empty slot asks "save in a
##    new slot?", a used one the overwrite question with its mission and time, Yes -> save_chosen(slot), Back -> "";
##  * the saving indicator (hud_saving.gfx): SET_SAVING_TEXT_STANDALONE shows the icon and "Saving", HIDE_SAVING hides.
## Run: Godot --headless --path . --script res://scripts/save/tests/test_save_menus.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("PASS " if ok else "FAIL ") + what)
	if not ok:
		fails += 1

func _initialize() -> void:
	_run.call_deferred()

func frames(n: int) -> void:
	for i in n:
		await process_frame
	await create_timer(0.12 * n).timeout

func _save(at: int, title: String) -> Dictionary:
	return {"format": SaveGame.FORMAT, "scripts": SaveGame.fingerprint(), "globals": {}, "stats": {},
		"meta": {"saved_at": at, "title": title, "character": "player_one"}}

func _run() -> void:
	if not PauseMenuXml.available() or not GfxLibrary.has_movie("pause_menu_pages_save"):
		print("SKIP: no gamedata/ui (the player's exported UI)")
		quit(0)
		return
	QuestPrefs.ARGS_OVERRIDE = "user://test_save_menus_args.txt"
	QuestPrefs.CFG_OVERRIDE = "user://test_save_menus_prefs.cfg"
	Engine.set_meta("pause_menu_no_quit", true)
	SaveGame.dir_override = "user://test_save_menus"
	for s in SaveGame.slots():
		SaveGame.delete(s)
	var now := int(Time.get_unix_time_from_system())
	SaveGame.write_file(SaveGame.AUTOSAVE, _save(now - 60, "Franklin and Lamar"))
	SaveGame.write_file("2", _save(now - 7200, "Prologue"))
	var bad := _save(now - 100, "Old")
	bad["format"] = SaveGame.FORMAT + 1
	SaveGame.write_file("5", bad)
	await _game_tab()
	await _save_menu()
	await _saving_hud()
	for s in SaveGame.slots():
		SaveGame.delete(s)
	print("%s (%d failures)" % ["OK" if fails == 0 else "FAILED", fails])
	quit(0 if fails == 0 else 1)

func _game_tab() -> void:
	var m := GfxPauseMenu.new()
	var on_mission := [false]
	m.mission_check = func() -> bool: return on_mission[0]
	var got := {"load": "", "new": 0}
	m.load_chosen.connect(func(slot: String) -> void: got["load"] = slot)
	m.new_game_chosen.connect(func() -> void: got["new"] += 1)
	root.add_child(m)
	await frames(3)
	var gi := m.tab_screens.find("MENU_UNIQUE_ID_GAME")
	check(gi > 0, "the pause menu has the GAME tab (tab %d)" % gi)
	for i in gi:
		m.input("tab_right")
		await frames(2)
	m.input("accept")
	await frames(3)
	var labels: Array = m.game_rows.map(func(it: Dictionary) -> String: return str(it["text"]))
	check(m.level == 1 and "PM_PANE_LOA" in labels and "PM_PANE_NEW" in labels, "GAME rows: %s (level %d)" % [", ".join(labels), m.level])
	var load_row := labels.find("PM_PANE_LOA")
	for i in load_row:
		m.input("down")
		await frames(2)
	check(m.game_saves.size() == 3 and str(m.game_saves[0]["slot"]) == SaveGame.AUTOSAVE, "Load Game lists 3 saves, the autosave first")
	check(m.game_saves.any(func(x: Dictionary) -> bool: return str(x["slot"]) == "5" and x.has("error")), "a save of another format is listed as not loadable")
	m.input("accept")
	await frames(3)
	check(m.level == 2, "into the save list (level %d)" % m.level)
	m.input("down")   # slot 2
	await frames(2)
	m.input("accept")
	await frames(2)
	check(not m.alert.is_empty(), "loading asks the game's question first")
	m.input("back")
	await frames(2)
	check(m.alert.is_empty() and got["load"] == "", "No: nothing loaded")
	m.input("accept")
	await frames(2)
	m.input("accept")
	await frames(2)
	check(got["load"] == "2", "Yes: load_chosen(2) (got %s)" % got["load"])
	# New Game, then the same on a mission
	m.input("back")
	await frames(3)
	var new_row := labels.find("PM_PANE_NEW")
	for i in absi(new_row - load_row):
		m.input("down" if new_row > load_row else "up")
		await frames(2)
	m.input("accept")
	await frames(2)
	check(not m.alert.is_empty() and not bool(m.alert.get("ok", true)), "New Game asks Yes / No")
	m.input("accept")
	await frames(2)
	check(got["new"] == 1, "Yes: new_game_chosen")
	on_mission[0] = true
	m.input("accept")
	await frames(2)
	check(bool(m.alert.get("ok", false)), "on a mission: New Game refused (one OK)")
	m.input("accept")
	await frames(2)
	check(got["new"] == 1 and m.alert.is_empty(), "OK closes it, no new game")
	for i in absi(new_row - load_row):
		m.input("up" if new_row > load_row else "down")
		await frames(2)
	m.input("accept")
	await frames(2)
	check(bool(m.alert.get("ok", false)) and m.level == 1, "on a mission: Load Game refused")
	m.input("accept")
	m.queue_free()
	await frames(2)

func _save_menu() -> void:
	var m := GfxPauseMenu.new()
	m.version = GfxPauseMenu.SAVEGAME
	var got: Array = []
	m.save_chosen.connect(func(slot: String) -> void: got.append(slot))
	root.add_child(m)
	await frames(4)
	check(m.map.tabs.size() == 1 and m.map.tabs[0] == "PM_SCR_SAV" and m.map.title_label == "PM_SG_PAUSE", "header: Save Game, tab SAVE")
	check(m.save_slots.size() == 15 and m.level == 1, "15 slots, the list focused (level %d)" % m.level)
	m.input("accept")   # slot 1: empty
	await frames(2)
	check(not m.alert.is_empty(), "an empty slot asks before saving")
	m.input("accept")
	await frames(2)
	check(got == ["1"], "Yes: save_chosen(1) (%s)" % str(got))
	m.reopen()
	await frames(2)
	m.input("down")
	await frames(2)
	m.input("accept")   # slot 2: Prologue
	await frames(2)
	check(not m.alert.is_empty(), "a used slot asks to overwrite")
	m.input("back")
	await frames(2)
	m.input("back")
	await frames(2)
	check(got == ["1", ""], "Back cancels: save_chosen('') (%s)" % str(got))
	m.queue_free()
	await frames(2)

func _saving_hud() -> void:
	var h := SavingHud.new()
	root.add_child(h)
	await frames(2)
	h.show_saving()
	await frames(3)
	var tf: Variant = h.player.get_value_path("CONTENT.dialogMC.saveTF.htmlText")
	var icon: Variant = h.player.get_value_path("CONTENT.dialogMC.iconMC.SAVING._visible")
	check(str(tf).contains(SavingHud.saving_text()) and SavingHud.saving_text() != "", "the saving text: %s" % str(tf))
	check(icon == true, "the working icon shown (%s)" % str(icon))
	h.hide_saving()
	await frames(2)
	check(float(h.player.get_value_path("CONTENT._alpha")) == 0.0, "HIDE_SAVING hides it")
	h.queue_free()
