extends SceneTree
## 12-01 ("wasted displayed twice while dying"): the player's death / arrest shows the WASTED / BUSTED shard once.
## The game's respawn_controller.ysc (run on our script VM) requests MP_BIG_MESSAGE_FREEMODE and draws its shard every
## frame on the script screen while DeathFlow shows its own on the weapon HUD stage: here a fake script host plays the
## script's calls (request, SHOW_SHARD_WASTED_MP_MESSAGE, DRAW_SCALEFORM_MOVIE_FULLSCREEN each frame, on through the
## respawn) into a GfxScriptBridge, and every frame counts the shard copies on screen. Then QC_OLD_WASTED=1 (both copies:
## the bug reproduced). Needs the exported movie (gamedata/ui/movies) and respawn.json: skipped without them.
## Run: Godot --headless --path . --script res://scripts/tests/test_wasted_once.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

class FakeHost extends Node:
	signal ui_called(kind: String, data: Dictionary)

class FakeHud extends Node2D:
	var overlay_showing := false
	var character := "trevor"

class FakeWeapons extends Node:
	var hud: Node
	var health = null
	var wanted = null
	var held = null

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	if not DeathFlow.exists() or not GfxLibrary.has_movie("mp_big_message_freemode"):
		print("skip  test_wasted_once (no respawn.json / mp_big_message_freemode in gamedata)")
		print("test_wasted_once: PASS (skipped)")
		quit(0)
		return
	for kind in ["wasted", "busted"]:
		OS.set_environment("QC_OLD_WASTED", "")
		var r := await _death(kind)
		check(r["max_on"] == 1, "%s: one shard on screen at a time (max %d)" % [kind, r["max_on"]])
		check(r["shows"] == 1, "%s: the shard shown once (%d shows: from nothing to on screen)" % [kind, r["shows"]])
		check(r["flow_shows"] == 1, "%s: DeathFlow's SHOW_SHARD call made once (%d), the second trigger ignored" % [kind, r["flow_shows"]])
		check(r["script_seen"] == 0, "%s: the script's copy never on screen (%d frames)" % [kind, r["script_seen"]])
		check(r["respawned"], "%s: the respawn came" % kind)
		check(r["after"] == 0, "%s: nothing shown after the respawn while the script still draws (%d frames)" % [kind, r["after"]])
		check(r["released"], "%s: the script movie let go after the hold" % kind)
	OS.set_environment("QC_OLD_WASTED", "1")
	var old := await _death("wasted")
	check(old["max_on"] == 2, "QC_OLD_WASTED=1: both copies on screen (max %d: the 12-01 report reproduced)" % old["max_on"])
	OS.set_environment("QC_OLD_WASTED", "")
	Engine.time_scale = 1.0
	print("test_wasted_once: ", "PASS" if fails == 0 else "FAIL (%d)" % fails)
	quit(0 if fails == 0 else 1)

## One death (or arrest) with the script's shard drawn alongside; per-frame counts of the shard copies on screen.
func _death(kind: String) -> Dictionary:
	var top := Node.new()
	root.add_child(top)
	var host := FakeHost.new()
	top.add_child(host)
	var bridge := GfxScriptBridge.new()
	top.add_child(bridge)
	bridge.attach(host)
	var layer := CanvasLayer.new()
	layer.layer = 40
	top.add_child(layer)
	var hud := FakeHud.new()
	layer.add_child(hud)
	var weapons := FakeWeapons.new()
	weapons.hud = hud
	top.add_child(weapons)
	var player := Node3D.new()
	top.add_child(player)
	var df := DeathFlow.new()
	df.weapons = weapons
	df.player = player
	top.add_child(df)
	await process_frame
	var res := {"max_on": 0, "shows": 0, "flow_shows": 0, "script_seen": 0, "respawned": false, "after": 0, "released": false}
	df.respawned.connect(func(_k: String, _s: Dictionary) -> void: res["respawned"] = true)
	if kind == "wasted":
		df.wasted()
	else:
		df.busted()
	# respawn_controller: the movie requested at the death
	var handle := 7
	host.ui_called.emit("movie_request", {"movie": "MP_BIG_MESSAGE_FREEMODE", "handle": handle})
	var label := "RESPAWN_W" if kind == "wasted" else "RESPAWN_B"
	var t0 := Time.get_ticks_msec()
	var shown := false
	var was_on := 0
	var after_t := -1
	while Time.get_ticks_msec() - t0 < 15000:
		var ms := Time.get_ticks_msec() - t0
		# its shard method once (about when the flow's goes up), then drawn every frame until 2 s after the respawn
		if not shown and ms >= 100:
			shown = true
			host.ui_called.emit("movie_method", {"handle": handle, "method": "SHOW_SHARD_WASTED_MP_MESSAGE",
				"args": [{"gxt": label}]})
			# a second trigger while the flow runs: ignored
			if kind == "wasted":
				df.wasted()
			else:
				df.busted()
		if shown and (after_t < 0 or Time.get_ticks_msec() - after_t < 2000):
			host.ui_called.emit("movie_draw", {"handle": handle, "how": "fullscreen"})
		if res["respawned"] and after_t < 0:
			after_t = Time.get_ticks_msec()
		await process_frame
		var m: Dictionary = bridge.movies.get(handle, {})
		var script_on := not m.is_empty() and m["player"] != null and (m["player"] as GfxPlayer).visible
		var flow_on := df._shard != null and df._shard.visible and df._shard.is_visible_in_tree()
		var on := int(script_on) + int(flow_on)
		res["max_on"] = maxi(res["max_on"], on)
		if script_on:
			res["script_seen"] += 1
		if on > 0 and was_on == 0:
			res["shows"] += 1
		was_on = on
		if after_t >= 0 and on > 0:
			res["after"] += 1
		if after_t >= 0 and df._script_hold == "" and Time.get_ticks_msec() - after_t > 2500:
			res["released"] = not GfxScriptBridge.held.has("mp_big_message_freemode")
			break
	if OS.get_environment("QC_OLD_WASTED") == "1":
		res["released"] = true
	res["flow_shows"] = df.shard_shows
	Engine.time_scale = 1.0
	top.queue_free()
	await process_frame
	return res
