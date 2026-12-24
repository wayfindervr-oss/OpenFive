extends SceneTree
## Headless check of the phone in free roam, end to end with the UI (FreeRoamScripts' session: the game's boot without
## the story flow, GameUi's phone, GfxScriptBridge): the phone button brings out Michael's iFruit; on its home screen
## Contacts is picked (the movie's own highlight, GET_CURRENT_SELECTION) and opened (appcontacts); the keypad soft key
## (INPUT_CELLPHONE_EXTRA_OPTION: the pad's X, VR the left X, desktop Space) opens the dial pad; a cheat's number from
## the game's text tables (CELLC_INVINC: 1-999-724-654-5537) is keyed digit by digit with the stick and select, and
## the call key dials it: appcontacts sets the cheat's bit, cheat_controller turns invincibility on and the feed shows
## "Cheat activated". Then the contact list again: a new game's book (the game's "-No Contacts-" row).
## Run: Godot --headless --path . --script res://scripts/script_vm/tests/test_phone_dial.gd [-- --number=CELLC_BUZZARD]
##      [--model=player_one: Franklin's Badger, player_two: Trevor's Facade]
## Skips without the native VM, the game's scripts or the phone movies.

const DT := 1.0 / 30.0
const PHONE := 27
const UP := 172
const DOWN := 173
const LEFT := 174
const RIGHT := 175
const SELECT := 176
const CANCEL := 177
const OPTION := 178
const EXTRA := 179
## the iFruit's keypad grid: selection index -> its character (appcontacts appends the selected key's digit)
const KEYS := "123456789*0#"

var fails := 0
var host: ScriptHost
var ui: GameUi
var br: GfxScriptBridge

func _check(ok: bool, what: String) -> void:
	print("[test_phone_dial] %s: %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails += 1

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

func _initialize() -> void:
	if not ClassDB.class_exists("YscVmNative") or not FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/appcontacts.qsc") \
			or not GfxLibrary.has_movie("cellphone_ifruit"):
		print("[test_phone_dial] SKIP: no native VM, game scripts or phone movie")
		quit(0)
		return
	_run.call_deferred()

func _tick(n := 1) -> void:
	for i in n:
		host._process(DT)
		await process_frame

func _press(action: int, hold := 2) -> void:
	host.controls = {action: [true, true, false]}
	await _tick(1)
	for i in hold - 1:
		host.controls = {action: [true, false, false]}
		await _tick(1)
	host.controls = {action: [false, false, true]}
	await _tick(1)
	host.controls = {}
	await _tick(6)

func _running(nm: String) -> bool:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == nm and int(r[2]) != 3:
			return true
	return false

## The phone movie's highlighted item (its own GET_CURRENT_SELECTION).
func _selection() -> int:
	var v: Variant = ui.phone.call_method("GET_CURRENT_SELECTION", [])
	return int(v) if v != null else -1

func _run() -> void:
	var player := CharacterBody3D.new()
	player.name = "Player"
	root.add_child(player)
	ui = GameUi.new()
	ui.name = "GameUi"
	ui.player = player
	root.add_child(ui)
	host = ScriptHost.new(true)
	host.name = "ScriptHost"
	host.player = player
	host.read_input = false
	host.story_log = false
	host.assume_assets = true
	host.free_roam = true
	host.refused_scripts = PackedStringArray(FreeRoamScripts.REFUSED)
	host.player_model = _arg("model", "player_zero")
	root.add_child(host)
	host.set_process(false)
	br = GfxScriptBridge.new()
	br.name = "ScriptUi"
	br.game_ui = ui
	root.add_child(br)
	br.attach(host)
	host.boot()
	await _tick(600)
	await _press(PHONE)
	await _tick(20)
	var want_movie: String = {"player_zero": "cellphone_ifruit", "player_one": "cellphone_badger", "player_two": "cellphone_facade"}[host.player_model]
	_check(_running("cellphone_flashhand") and br.phone_movie == want_movie and ui.phone_up,
		"the phone button: the character's phone in the hand (%s, up %s)" % [br.phone_movie, ui.phone_up])
	if host.player_model != "player_zero":
		print("[test_phone_dial] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
		quit(0 if fails == 0 else 1)
		return
	# home screen: Contacts (CELL_0) is slot 4 of the iFruit's grid (cellphone_flashhand's SET_DATA_SLOT order)
	var tries := 0
	while _selection() != 4 and tries < 12:
		await _press(RIGHT if _selection() < 4 else LEFT)
		tries += 1
	_check(_selection() == 4, "home screen: Contacts highlighted (selection %d)" % _selection())
	await _press(SELECT)
	await _tick(30)
	_check(_running("appcontacts"), "Contacts opens: appcontacts runs")
	await _press(EXTRA)
	await _tick(20)
	var label := _arg("number", "CELLC_INVINC")
	var number := GfxText.raw(label)
	_check(number.length() >= 10, "the number from the game's text table: %s = %s" % [label, number])
	for ch in number:
		var want := KEYS.find(ch)
		var n := 0
		while _selection() != want and n < 16:
			var cur := _selection()
			if cur < 0:
				break
			# rows of three: move vertically first, then along the row
			if cur / 3 < want / 3:
				await _press(DOWN)
			elif cur / 3 > want / 3:
				await _press(UP)
			elif cur < want:
				await _press(RIGHT)
			else:
				await _press(LEFT)
			n += 1
		await _press(SELECT)
	await _tick(10)
	var feed_before := br.feed_log.size()
	await _press(EXTRA)   # the dial pad's call key (g21621 = INPUT_CELLPHONE_EXTRA_OPTION)
	await _tick(150)
	var got := br.feed_log.slice(feed_before)
	_check(got.any(func(t): return String(t).begins_with("Cheat activated")),
		"dialled: the feed shows the game's notification (%s)" % str(got))
	if label == "CELLC_INVINC":
		_check(bool(host.entity_state(host.player_handle()).get("invincible", false)), "dialled: invincibility on")
	# the contact list: the dialled cheat put the phone away (the game's "Cheat processing." call ends it); out again,
	# Contacts: a new game's book (free roam has no story save) is the game's own "-No Contacts-" row (CELL_232) for
	# Michael until the story adds people (the story's flow commands; a story save's book in story mode)
	await _tick(60)
	if br.phone_movie == "":
		await _press(PHONE)
		await _tick(20)
	var t2 := 0
	while _selection() != 4 and t2 < 12:
		await _press(RIGHT if _selection() < 4 else LEFT)
		t2 += 1
	var c0 := host.ui_calls.size()
	await _press(SELECT)
	await _tick(30)
	_check(_running("appcontacts"), "Contacts again: the contact list")
	var rows := host.ui_calls.slice(c0).filter(func(c): return str(c.get("method", "")) == "SET_DATA_SLOT" 		and int((c.get("args", [0]) as Array)[0]) == 2)
	var first := str((rows[0].get("args", []) as Array)[3]) if not rows.is_empty() and (rows[0].get("args", []) as Array).size() > 3 else ""
	_check(first.contains("CELL_232"), "a new game's book: the game's '-No Contacts-' row (%s)" % first)
	print("[test_phone_dial] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(0 if fails == 0 else 1)
