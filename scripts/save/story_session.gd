class_name StorySession
extends RefCounted
## Loading a save, or starting a new game, from the pause menu while the game runs (GAME > Load Game / New Game), as
## the game does it: the running story session ends (its scripts, the entities they made, their UI and state) and the
## game boots again, from the save (as `--load=<slot>` / the start picker's Continue does) or from a new game, without
## leaving the app. The world and the player rig stay; the scripts put the player where the save (or the new game)
## has him.
##
## main.gd builds a story session in _setup_scripts (ScriptHost "ScriptHost", GtaSpeechPlayer "Speech",
## GfxScriptBridge "ScriptUi"); restart() frees those and calls it again with the slot to load.
##
##   StorySession.load_slot(get_tree(), "3")   # GAME > Load Game, after the game's confirmation
##   StorySession.new_game(get_tree())         # GAME > New Game

## the nodes of one story session under main (main.gd _setup_scripts)
const SESSION_NODES := ["ScriptUi", "Speech", "ScriptHost"]
## launch arguments that pick how the story starts (dropped from the relaunch's arguments)
const START_ARGS := ["--load=", "--continue", "--story-start=", "--scripts"]

## restarts done (tests)
static var restarts := 0
## the last restart's arguments (tests)
static var last_args := PackedStringArray()

static func main_node(tree: SceneTree) -> Node:
	if tree == null:
		return null
	var cs := tree.current_scene
	if cs != null and cs.has_method("_setup_scripts"):
		return cs
	for c in tree.root.get_children():
		if c.has_method("_setup_scripts"):
			return c
	return null

static func host_of(tree: SceneTree) -> Node:
	var m := main_node(tree)
	return m.get_node_or_null("ScriptHost") if m != null else null

## On a mission (the scripts' SET_MISSION_FLAG): the game refuses Load Game / New Game from the pause menu then.
static func on_mission(tree: SceneTree) -> bool:
	var reg := SaveRegistry.of(host_of(tree))
	return reg != null and reg.on_mission()

## GAME > Load Game: the save in `slot` replaces the running session. false when the slot cannot be loaded.
static func load_slot(tree: SceneTree, slot: String) -> bool:
	var s := SaveGame.read(slot)
	if s.is_empty() or s.has("error"):
		push_error("[save] slot %s cannot be loaded (%s)" % [slot, s.get("error", "no such save")])
		return false
	return _restart_deferred(tree, PackedStringArray(["--load=" + slot]))

## GAME > New Game: the story from the start (startup -> prologue1), as a new game from the start picker.
static func new_game(tree: SceneTree) -> bool:
	return _restart_deferred(tree, PackedStringArray())

static func _restart_deferred(tree: SceneTree, extra: PackedStringArray) -> bool:
	var m := main_node(tree)
	if m == null:
		push_error("[save] no game to restart")
		return false
	# after this frame's processing: the menu and the scripts that asked are not freed under their own call
	restart.call_deferred(m, extra)
	return true

## Ends the running story session and boots a new one with `extra` launch arguments (`--load=<slot>` or none).
static func restart(m: Node, extra: PackedStringArray) -> void:
	var host := m.get_node_or_null("ScriptHost")
	print("[save] restarting the story%s" % (" (" + " ".join(extra) + ")" if not extra.is_empty() else ": new game"))
	var ui := m.get_node_or_null("GameUi")
	if ui != null and ui.has_method("show_pause"):
		ui.show_pause(false)
	if host != null:
		teardown(host)
	for n in SESSION_NODES:
		var node := m.get_node_or_null(n)
		if node != null:
			m.remove_child(node)
			node.free()
	var args := PackedStringArray()
	var QuestWorld := load("res://scripts/world/quest_world.gd")
	for a in OS.get_cmdline_user_args() + QuestWorld.extra_args():
		var keep := true
		for p in START_ARGS:
			if a == p or (p.ends_with("=") and a.begins_with(p)):
				keep = false
		if keep:
			args.append(a)
	args.append_array(extra)
	last_args = args
	restarts += 1
	m.set("story_mode", true)
	Engine.set_meta("story_mode", true)
	m.call("_setup_scripts", m.get_node_or_null("QuestWorld"), args)

## What one story session leaves in the world, undone: the scripts' peds, vehicles and objects, the player out of
## any script vehicle, with control, at full health and unfaded, the clock and weather running, no wanted level.
static func teardown(host: Node) -> void:
	if host.get("cutscene_runtime") != null and host.cutscene_runtime.has_method("stop"):
		host.cutscene_runtime.stop(true)
	if host.has_method("player_leave_vehicle"):
		host.player_leave_vehicle()
	var player: Node3D = host.get("player")
	var driver: Variant = host.get("vehicle_driver")
	var ents: Dictionary = host.get("_entities")
	var n := 0
	for h in ents.keys():
		var e: Variant = ents[h]
		if e == null or not is_instance_valid(e) or e == player:
			continue
		if driver != null and e is GtaVehicle and (driver.vehicles as Array).has(e):
			(driver.vehicles as Array).erase(e)
		var node := e as Node
		if node.is_inside_tree():
			node.get_parent().remove_child(node)
		node.free()
		n += 1
	ents.clear()
	if host.has_method("set_wanted_level"):
		host.set_wanted_level(0)
	if host.has_method("pause_clock"):
		host.pause_clock(false)
	host.set("player_control", true)
	host.set("fade_level", 0.0)
	if player != null and is_instance_valid(player):
		player.set_physics_process(true)
		player.visible = true
	print("[save] story session ended: %d script entities removed" % n)
