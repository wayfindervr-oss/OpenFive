extends SceneTree
## Headless checks of the optional Online map extras mode (scripts/world/online_extras.gd; user-approved 2026-10-25,
## off by default):
##  * who decides a site: a story script's REQUEST_IPL / REMOVE_IPL wins both ways; else Online sites follow the
##    mode and story sites stay off;
##  * the gates: a unit touching any shown site is drawn, one touching none is off; the streamer never requests a
##    gated unit, counts it as loaded-and-empty for the cell tree;
##  * the pause row: default Off, On written as --online-extras and applied live;
##  * the Display page carries the row (when the game's pausemenu.xml is exported);
##  * with the pack built (gamedata/quest_extras): every site's box holds some unit, Off holds nothing.
## Run: Godot --headless --path . --script res://scripts/tests/test_online_extras.gd

const Streamer := preload("res://scripts/world/streamer.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var tmp := OS.get_user_data_dir().path_join("test_online_extras")
	DirAccess.make_dir_recursive_absolute(tmp)
	QuestPrefs.CFG_OVERRIDE = tmp.path_join("prefs.cfg")
	QuestPrefs.ARGS_OVERRIDE = tmp.path_join("args.txt")
	for f in [QuestPrefs.CFG_OVERRIDE, QuestPrefs.ARGS_OVERRIDE]:
		DirAccess.remove_absolute(f)

	# --- who decides
	check(not OnlineExtras.group_on(false, false, -1), "Online site, mode Off, no script: off")
	check(OnlineExtras.group_on(false, true, -1), "Online site, mode On: on")
	check(not OnlineExtras.group_on(true, true, -1), "story site, mode On, no script: off (the mode never shows it)")
	check(OnlineExtras.group_on(true, false, 1), "story site requested by a script: on, mode Off")
	check(not OnlineExtras.group_on(false, true, 0), "Online site removed by a script: off, mode On")
	check(OnlineExtras.group_on(false, false, 1), "Online site requested by a script: on, mode Off")
	var ipls := {"sunkcargoship": true, "cargoship": false, "hei_carrier": false}
	check(OnlineExtras.script_state(ipls, ["sunkcargoship", "sunk_ship_fire"]) == 1, "script state: one requested = 1")
	check(OnlineExtras.script_state(ipls, ["hei_carrier"]) == 0, "script state: removed = 0")
	check(OnlineExtras.script_state(ipls, ["po1_01_race"]) == -1, "script state: never named = -1")
	check(OnlineExtras.script_state({"sunkcargoship": true}, ["SunkCargoShip"]) == 1, "script state: names compared in lower case")

	# --- the gates
	var ox := OnlineExtras.new()
	ox._on = PackedByteArray([1, 0])
	ox._any_on = true
	var g := ox._gates([PackedInt32Array([0]), PackedInt32Array([1]), PackedInt32Array([0, 1]), PackedInt32Array()])
	check(g == PackedByteArray([0, 1, 0, 0]), "gates: site 0 shown, site 1 off, a unit touching both shown, none -> any (%s)" % g)
	ox._on = PackedByteArray([0, 0])
	ox._any_on = false
	g = ox._gates([PackedInt32Array([0]), PackedInt32Array()])
	check(g == PackedByteArray([1, 1]), "gates: nothing shown -> all off")
	ox.free()
	var st = Streamer.new()
	st.u_gate = PackedByteArray([1, 0])
	st._want(0, 10.0)
	st._want(1, 10.0)
	check(not st._want_list.has(0) and st._want_list.has(1), "streamer: a gated unit is never wanted")
	check(st._is_ready(0) and not st._is_ready(1), "streamer: a gated unit counts as ready (empty), a wanted one waits")
	st.free()

	# --- pause row
	OnlineExtras.enabled = false
	var prefs := QuestPrefs.get_prefs()
	check(prefs.get_value(QuestPrefs.PREF_ONLINE_EXTRAS) == 0, "pause row default Off")
	prefs.set_value(QuestPrefs.PREF_ONLINE_EXTRAS, 1)
	check(OnlineExtras.enabled and prefs.has_arg("--online-extras"), "row On: written as --online-extras, live")
	prefs.set_value(QuestPrefs.PREF_ONLINE_EXTRAS, 0)
	check(not OnlineExtras.enabled and not prefs.has_arg("--online-extras"), "row Off: mode off")
	if PauseMenuXml.available():
		var pm := GfxPauseMenu.new()
		var row: Dictionary = {}
		for r in pm.page_rows("MENU_UNIQUE_ID_SETTINGS_DISPLAY"):
			if str(r["pref"]) == QuestPrefs.PREF_ONLINE_EXTRAS:
				row = r
		if OnlineExtras.present():
			check(not row.is_empty() and row["label"] == "Online map extras" and (row["values"] as Array).size() == 2,
				"Display page: 'Online map extras' Off / On (%s)" % str(row.get("values", [])))
		else:
			check(row.is_empty(), "Display page: no row without the extras' pack (it would do nothing)")
		pm.free()
	else:
		print("skip  pause row (pausemenu.xml not exported)")

	# --- the pack file read without mounting (memory round 4)
	var pck := ""
	for p in [ProjectSettings.globalize_path("res://build/questcity_online_extras.pck")] + OnlineExtras.PACK_CANDIDATES:
		if FileAccess.file_exists(p):
			pck = p
			break
	if pck != "":
		var PckPeek := load("res://scripts/core/pck_peek.gd")
		var raw: PackedByteArray = PckPeek.read_file(pck, OnlineExtras.ROOT + "/extras.json")
		var doc = JSON.parse_string(raw.get_string_from_utf8())
		check(doc is Dictionary and (doc.get("groups", []) as Array).size() > 0, "peek: extras.json read out of %s (%d bytes)" % [pck, raw.size()])
		check(PckPeek.file_count(pck) > 0 and PckPeek.read_file(pck, "gamedata/none.json").is_empty(), "peek: file count, a missing file is empty")
	else:
		print("skip  pack peek (questcity_online_extras.pck not present)")

	# --- the built pack (skipped without it)
	if OnlineExtras.mount():
		var island := Node3D.new()
		island.set_script(Streamer)
		root.add_child(island)
		OnlineExtras.set_enabled(false)
		var n := OnlineExtras.attach(root, island)
		await process_frame
		check(n != null and n.streamer == null and n.groups.size() > 0, "lazy: mode off, no script: the site list only, no streamer built")
		var hs := GDScript.new()
		hs.source_code = "extends Node\nvar ipls := {}\n"
		hs.reload()
		var host := Node.new()
		host.set_script(hs)
		host.name = "ScriptHost"
		root.add_child(host)
		n._host = host
		host.ipls["po1_01_race_nothing"] = true
		n._refresh()
		check(n.streamer == null, "lazy: an IPL no site holds builds nothing")
		var story_ipl := ""
		for grp in n.groups:
			if bool(grp.get("story", false)):
				story_ipl = String((grp.get("ipls", [grp.get("name", "")]) as Array)[0]).to_lower()
				break
		if story_ipl != "":
			host.ipls[story_ipl] = true
			n._refresh()
			check(n.streamer != null and n._on.count(1) == 1, "lazy: a script's REQUEST_IPL of %s builds the streamer and shows that site" % story_ipl)
			host.ipls[story_ipl] = false
			n._refresh()
			check(n._on.count(1) == 0, "lazy: REMOVE_IPL hides it again")
		host.queue_free()
		n._host = null
		OnlineExtras.set_enabled(true)
		check(n != null and n.streamer != null, "pack: the extras' streamer loaded its index")
		if n != null and n.streamer != null:
			var empty := 0
			for k in n.groups.size():
				var hit := false
				for gs in n._u_groups:
					if (gs as PackedInt32Array).has(k):
						hit = true
						break
				if not hit:
					empty += 1
			check(empty == 0, "pack: every site's box holds units (%d of %d empty)" % [empty, n.groups.size()])
			OnlineExtras.set_enabled(false)
			check(n.streamer.process_mode == Node.PROCESS_MODE_DISABLED and n.streamer.u_gate.count(0) == 0, "pack: Off holds nothing")
			OnlineExtras.set_enabled(true)
			check(n.streamer.process_mode != Node.PROCESS_MODE_DISABLED and n.streamer.u_gate.count(0) > 0, "pack: On streams the Online sites")
			OnlineExtras.set_enabled(false)
	else:
		print("skip  pack checks (questcity_online_extras.pck / gamedata/quest_extras not present)")
	for i in 3:
		await process_frame
	quit(1 if fails > 0 else 0)
