class_name FreeRoamScripts
extends RefCounted
## Free roam with the game's own scripts (the cheats round; user 10-27: "Does the phone currently work in free roam?").
## The game has no free roam without its story scripts: the phone (cellphone_controller, cellphone_flashhand and the
## apps they start), the cheats (cheat_controller), the conversations (dialogue_handler), the HUD's script parts and
## the ambient controllers all come from the boot that story mode runs (startup -> main). Free roam runs that same boot
## as a new game, without the story's flow: flow_controller's thread is ended as it starts (no prologue, no strand
## missions, no story calls), and the save scripts with it (free roam keeps no story save). Everything else is the
## scripts' own: the phone is the player character's (Michael's iFruit, Franklin's Badger, Trevor's Facade, by the
## player's ped), its apps and contacts are a new game's, calls to contacts do what the scripts do outside missions.
## The VR phone handling (raise to answer, haptics) is GfxScriptBridge's, as in story mode.
##
## Hook (scripts/main.gd `_start`, the lead's): `if story: _setup_scripts(...) else: FreeRoamScripts.setup(self, ...)`.
## Off with `--no-free-roam-scripts`, during captures unless `--free-roam-scripts` (benchmarks stay as they were),
## and without the libysc GDExtension (the GDScript VM is ~200x too slow to play).

## the scripts free roam refuses (their threads end as they start)
const REFUSED := ["flow_controller", "savegame_bed", "save_anywhere", "autosave_controller"]

static func wanted(args: PackedStringArray, capture_name: String) -> bool:
	if "--no-free-roam-scripts" in args:
		return false
	if capture_name != "" and not "--free-roam-scripts" in args:
		return false
	return true

## Builds the free-roam session beside the player (the nodes story mode's _setup_scripts builds, under the same names
## so StorySession's New Game / Load Game replaces it). Returns the host, or null when free roam runs without scripts.
static func setup(main: Node, quest_world: Node3D, args: PackedStringArray, capture_name := "") -> ScriptHost:
	if not wanted(args, capture_name):
		return null
	if not ClassDB.class_exists("YscVmNative"):
		ScriptHost.slog("[free_roam] no libysc GDExtension: free roam without the game's scripts (no phone apps, no cheats)", 1)
		return null
	var player: Node3D = main.get("player")
	var host := ScriptHost.new()
	host.name = "ScriptHost"
	host.free_roam = true
	host.refused_scripts = PackedStringArray(REFUSED)
	host.player_model = ped_of(args)
	host.player = player
	host.world = quest_world
	if quest_world != null:
		host.weather = quest_world.get("weather")
	host.vehicle_driver = main.get_node_or_null("VehicleDriver")
	main.add_child(host)
	var speech := GtaSpeechPlayer.new(host)
	speech.name = "Speech"
	main.add_child(speech)
	host.speech_player = speech
	var bridge := GfxScriptBridge.new()
	bridge.name = "ScriptUi"
	bridge.game_ui = main.get_node_or_null("GameUi")
	main.add_child(bridge)
	bridge.attach(host)
	# the optional Character switching mode (off by default: scripts/switch/free_roam_switch.gd does nothing then)
	FreeRoamSwitch.attach(host)
	host.boot()
	ScriptHost.slog("[free_roam] the game's boot without the story flow, as %s (refused: %s)" % [host.player_model, ", ".join(REFUSED)])
	# user 10-31: free roam starts with START_CASH for each character (was $0 since 10-27). Set once the boot's
	# threads run (the SP cash library's cache lives in a thread's globals), then the stat and the cache agree.
	host.get_tree().create_timer(3.0).timeout.connect(func() -> void: _start_cash(host))
	return host

const START_CASH := 50000
const Wallet := preload("res://scripts/money/wallet.gd")

static func _start_cash(host: Node) -> void:
	if host == null or not is_instance_valid(host):
		return
	var st: Dictionary = host.get("stats")
	for sp in 3:
		var k := Wallet.cash_key(sp)
		if st.has(k & 0xFFFFFFFF) and not st.has(k):
			k = k & 0xFFFFFFFF
		st[k] = START_CASH
		Wallet._sync_cache(host, sp, START_CASH)
	ScriptHost.slog("[free_roam] start cash $%d for each character" % START_CASH)

## The free-roam player's ped (`--ped=`, player.gd's default Michael): the scripts read the character from it.
static func ped_of(args: PackedStringArray) -> String:
	for a in args:
		if a.begins_with("--ped="):
			return a.trim_prefix("--ped=")
	return "player_zero"
