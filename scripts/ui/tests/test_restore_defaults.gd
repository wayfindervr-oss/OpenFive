extends SceneTree
## Restore Defaults on every Settings page, driven through the menu as the player does it
## (GfxPauseMenu.input: rb x3 to SETTINGS, accept, down to the page, accept into its rows, down
## to the Restore Defaults row, accept). Each page gets one of its prefs off its default first;
## after the accept the pref must be back at its default (Graphics pages: through the game's
## restart prompt when a row needs a restart). Scratch prefs (user://), nothing of the player's.
## Skips when the game's UI data (pausemenu.xml, the content movie) is not exported.
## Run: Godot --headless --path . --script res://scripts/ui/tests/test_restore_defaults.gd

var menu: GfxPauseMenu
var fails := 0
var _queue: Array = []   # Callables / step strings
var _until := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _initialize() -> void:
	QuestPrefs.ARGS_OVERRIDE = "user://restore_test_args.txt"
	QuestPrefs.CFG_OVERRIDE = "user://restore_test_prefs.cfg"
	for p in [QuestPrefs.ARGS_OVERRIDE, QuestPrefs.CFG_OVERRIDE]:
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(p))
	Engine.set_meta("pause_menu_no_quit", true)
	if not GfxLibrary.has_movie("pause_menu_sp_content") or PauseMenuXml.get_data().screens.is_empty():
		print("skip  test_restore_defaults (the game's UI data is not exported)")
		quit(0)
		return
	menu = GfxPauseMenu.new()
	root.add_child(menu)
	_run.call_deferred()

## Real-time waits: the movies' tweens and frame-delay clip run on getTimer.
func _wait(ms: int) -> void:
	var t := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < t:
		await process_frame

func _step(a: String) -> void:
	menu.input(a)
	await _wait(350)

func _sel(col: float) -> int:
	var v: Variant = menu.content.call_method("GET_COLUMN_SELECTION", [col])
	return int(Avm1.to_number(v)) if v != null else -1

func _run() -> void:
	await _wait(800)
	for i in 3:
		await _step("tab_right")
	check(menu.tab_screens[menu.tab] == "MENU_UNIQUE_ID_SETTINGS", "SETTINGS tab")
	await _step("accept")
	await _wait(800)
	var pages := menu._settings_pages()
	for pi in pages.size():
		var scr: String = pages[pi]["unique"]
		# the left column: down to the page
		var guard := 0
		while menu.page != scr and guard < 20:
			await _step("down")
			guard += 1
		if menu.page != scr:
			check(false, "%s: reached the page (at %s)" % [scr, menu.page])
			continue
		var rows := menu.page_rows(scr)
		var rd := -1
		for i in rows.size():
			if str(rows[i]["item"].get("unique_hash", "")).begins_with("RESTORE_DEFAULTS"):
				rd = i
		if rd < 0:
			print("     %s: no Restore Defaults row" % scr)
			continue
		# a pref off its default: a list row, set straight in the prefs (as an earlier session)
		# (an engine row where the page has one: its default comes from the launch arguments)
		var pref := ""
		var dflt := 0
		for pass_i in 2:
			for r in rows:
				var p: String = r["pref"]
				if p.is_empty() or (r["values"] as Array).size() < 2 or p in ["PREF_RADIO_STATION", "PREF_CONTROLS_CONTEXT"]:
					continue
				if pass_i == 0 and not QuestPrefs.ENGINE.has(p):
					continue
				pref = p
				break
			if not pref.is_empty():
				break
		if not pref.is_empty():
			dflt = menu.prefs.get_value(pref)
			menu.prefs.set_value(pref, 1 if dflt == 0 else 0)
		menu._fill_page(scr)
		await _step("accept")
		check(menu.level == 2, "%s: into the rows (level %d)" % [scr, menu.level])
		guard = 0
		while _sel(1.0) != rd and guard < rows.size() + 4:
			await _step("down")
			guard += 1
		check(_sel(1.0) == rd, "%s: Restore Defaults highlighted (selection %d, row %d of %d)" % [scr, _sel(1.0), rd, rows.size()])
		await _step("accept")
		if menu._on_gfx_page():
			# the Graphics pages: the defaults are the page's changes until Apply Changes
			check(menu.pending.has(pref) and int(menu.pending[pref]) == dflt and menu.prefs.get_value(pref) != dflt,
				"%s: Restore Defaults marks %s changed (pending %s)" % [scr, pref, menu.pending])
			if pi % 2 == 0:
				# Back first: the game's unapplied-changes prompt, No keeps the page; Yes applies
				await _step("back")
				check(not menu.alert.is_empty(), "%s: Back with changes asks (unapplied changes prompt)" % scr)
				await _step("accept")
				await _wait(500)
				if not menu.warning:
					await _step("accept")   # (left the page: back into the rows)
			else:
				await _step("apply")
			var needs_restart := false
			for p in [pref]:
				needs_restart = str(QuestPrefs.ENGINE.get(p, "")) in QuestPrefs.RESTART
			if needs_restart:
				check(menu.warning, "%s: the restart prompt for %s" % [scr, pref])
			if menu.warning:
				# Yes applies (the test does not quit)
				await _step("accept")
				check(menu.restart_requested, "%s: restart requested" % scr)
				menu.restart_requested = false
		if not pref.is_empty():
			check(menu.prefs.get_value(pref) == dflt, "%s: Restore Defaults put %s back (%d, default %d)" % [scr, pref, menu.prefs.get_value(pref), dflt])
		check(menu.pending.is_empty() and not menu.warning, "%s: nothing left pending" % scr)
		await _step("back")
		await _wait(500)
	print("test_restore_defaults: ", "PASS" if fails == 0 else "FAIL (%d)" % fails)
	quit(1 if fails > 0 else 0)
