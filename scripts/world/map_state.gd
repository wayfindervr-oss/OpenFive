class_name MapState
extends RefCounted
## The map's story state (user OK 2026-10-29: "rebuild the map pack so that the world shows correctly from the story
## changes that havent actually occurred"): which script-managed ymaps (IPLs) are on. The game's own scripts decide
## it: building_controller REQUESTs / REMOVEs every building state's IPLs from the save at each boot, the missions
## switch them as they play (FORMATS "Story-state map layers"). The script VM's REQUEST_IPL / REMOVE_IPL / IS_IPL_ACTIVE
## (natives_world.gd) call set_ipl / ipl_active_for; the story layers (story_layers.gd) show what this says.
##
## Before any script has run (a capture, free roam without libysc) the state is a new game's (the story pack's
## story_layers.json "new_game": the IPLs a new game's boot requests, converter/ipl_profiles/new_game.txt).
## Free roam (the boot without the story flow, a new game's building states) holds the player's own story progress:
## the state the last story session reached (user://questcity_story_map.json, written as story scripts change it);
## its building_controller's new-game requests do not move a held IPL. Never a mission's completion: only the map.
##
## Desktop / capture overrides (`--map-state=new_game|story`, `--map-ipls=+name,-name,...`): held like free roam's.

const STATE_FILE := "user://questcity_story_map.json"
const LAYERS_JSON := "res://gamedata/quest_story/story_layers.json"
const WRITE_DELAY_MS := 2000   ## story changes reach the file this long after the last one (a boot sets ~110)

static var layers_json: String = (OS.get_environment("QC_STORY_ROOT") + "/story_layers.json") if (not OS.has_feature("template") and OS.get_environment("QC_STORY_ROOT").begins_with("res://")) else LAYERS_JSON   ## (tests: a synthetic index; QC_STORY_ROOT: a side pack)
static var state_file := STATE_FILE      ## (tests: a scratch file)
static var ipls := {}            ## name -> bool: the state shown (defaults, then the scripts' requests)
static var held := {}            ## name -> bool: free roam's story progress / capture overrides; set_ipl leaves them
static var revision := 0         ## bumped on every change (the layers re-gate when it moves)
static var source := ""          ## "new_game", "scripts", "free_roam", ... (the log)
static var log_changes := true
static var _defaults := {}
static var _defaults_read := false
static var _host_id := 0
static var _dirty_at := -1
static var _args_read := false
## Story-state interiors (10-30): the entity sets of the story layers' interiors (Trevor's trailer's Michael_Stay /
## Trevor_Helmet / Trevor_Briefcase, the showroom's csr_* and shutter_*, the hospital's doors, the sweatshop's props),
## which the same building table sets with the IPLs (ACTIVATE_INTERIOR_ENTITY_SET). Keys "<mlo>:<set joaat hex>"
## (the manifest's). A new game's before any script runs (story_layers.json "new_game_sets"); a session starts with
## none (the boot sets them); free roam holds the story's, as its IPLs.
static var sets := {}            ## key -> bool: the scripts' calls this session (and the defaults before any)
static var held_sets := {}       ## key -> bool: free roam's story progress / capture overrides
static var sets_revision := 0    ## bumped when the shown sets change other than by a call (session start, hold)
static var _free_roam := false
static var _default_sets := {}

## The new-game state: every layer IPL of the story pack's index, on when a new game's boot requests it.
static func defaults() -> Dictionary:
	if not _defaults_read:
		_defaults_read = true
		var t := FileAccess.get_file_as_string(layers_json) if FileAccess.file_exists(layers_json) else ""
		var d = JSON.parse_string(t) if t != "" else null
		if d is Dictionary:
			var ng := {}
			for n in d.get("new_game", []):
				ng[String(n)] = true
			for g in d.get("layers", []):
				for n in g.get("ipls", []):
					_defaults[String(n)] = ng.has(String(n))
			_default_sets = {}
			for k in d.get("new_game_sets", []):
				_default_sets[String(k)] = true
	return _defaults

## A new game's entity sets of the story interiors (on keys only).
static func default_sets() -> Dictionary:
	defaults()
	return _default_sets

## "<mlo>:<set joaat hex>", the manifest's entity-set key (set names or joaats, as Streamer.set_entity_set).
static func set_key(interior: String, set_name) -> String:
	var h: int = (set_name if set_name is int else YscVm.joaat(String(set_name).to_lower())) & 0xFFFFFFFF
	return "%s:%08x" % [interior.to_lower(), h]

## The island streamer's entity-set call for a story interior (Streamer.set_entity_set): records it and returns the
## state to show (a held set keeps its own).
static func entity_set(interior: String, set_name, on: bool) -> bool:
	_ensure()
	var k := set_key(interior, set_name)
	if held_sets.has(k):
		return bool(held_sets[k])
	sets[k] = on
	if not _free_roam and _host_id != 0:
		_dirty_at = Time.get_ticks_msec()
	return on

## Holds these entity sets ("<mlo>:<hex>" -> bool): free roam's story progress, capture overrides.
static func hold_sets(state: Dictionary) -> void:
	for k in state:
		held_sets[String(k)] = bool(state[k])
		sets[String(k)] = bool(state[k])
	sets_revision += 1

## The sets shown now: the session's (or a new game's) with the held ones over them.
static func shown_sets() -> Dictionary:
	_ensure()
	var out := sets.duplicate()
	out.merge(held_sets, true)
	return out

## Tests: forget the defaults and the session (the next call reads `layers_json` again).
static func forget() -> void:
	_defaults = {}
	_defaults_read = false
	_host_id = 0
	_dirty_at = -1
	_args_read = false
	_default_sets = {}
	sets = {}
	held_sets = {}
	_free_roam = false

## Back to a new game's state (and the launch arguments' overrides). A new script session starts here.
static func reset(src := "new_game") -> void:
	ipls = defaults().duplicate()
	held = {}
	sets = default_sets().duplicate()
	held_sets = {}
	sets_revision += 1
	source = src
	_read_args()
	for k in held:
		ipls[k] = held[k]
	revision += 1

static func _read_args() -> void:
	var args := OS.get_cmdline_user_args()
	for a in args:
		if a == "--map-state=story":
			hold(read_story_file())
		elif a.begins_with("--map-ipls="):
			for t in a.trim_prefix("--map-ipls=").split(",", false):
				var on := not t.begins_with("-")
				held[t.trim_prefix("+").trim_prefix("-").to_lower()] = on

static func _ensure() -> void:
	if not _args_read:
		_args_read = true
		reset()

## Holds these IPLs at their given state (free roam's story progress, capture overrides).
static func hold(state: Dictionary) -> void:
	for k in state:
		var n := String(k).to_lower()
		held[n] = bool(state[k])
		ipls[n] = bool(state[k])
	revision += 1

static func is_ipl_active(name: String) -> bool:
	_ensure()
	return bool(ipls.get(name.to_lower(), false))

## The script VM's REQUEST_IPL / REMOVE_IPL. `host`: the calling ScriptHost (a new host starts a session: back to a new
## game's state, and in free roam the story progress is held). A held IPL keeps its state.
static func set_ipl(name: String, on: bool, host: Object = null) -> void:
	_ensure()
	if host != null and host.get_instance_id() != _host_id:
		_begin_session(host)
	var n := name.to_lower()
	if held.has(n):
		return
	if ipls.has(n) and bool(ipls[n]) == on:
		return
	ipls[n] = on
	revision += 1
	if log_changes and _defaults.has(n):
		var vm = host.get("vm") if host != null else null
		print("[map_state] %s %s (%s, frame %s)" % [n, "on" if on else "off", source, str(vm.get("frame")) if vm != null else "-"])
	if host != null and not bool(host.get("free_roam")):
		_dirty_at = Time.get_ticks_msec()

## IS_IPL_ACTIVE: the state shown (a held IPL's, else the scripts' own record, else the default).
static func ipl_active_for(host: Object, name: String) -> bool:
	_ensure()
	var n := name.to_lower()
	if held.has(n):
		return bool(held[n])
	if host != null:
		var hi = host.get("ipls")
		if hi is Dictionary and (hi as Dictionary).has(n):
			return bool(hi[n])
	return bool(ipls.get(n, false))

static func _begin_session(host: Object) -> void:
	_host_id = host.get_instance_id()
	var fr := bool(host.get("free_roam"))
	reset("free_roam" if fr else "scripts")
	# the engine's script-managed ymaps start inactive: the scripts' boot requests every one of the save's states
	# (building_controller, the frame the session starts), so a session starts from nothing on, not a new game's
	# state (family3_end requests des_stilthouse_imapend and never removes the start ymap it never requested)
	for k in ipls:
		if not held.has(k):
			ipls[k] = false
	# (the story interiors' entity sets likewise: the boot sets the save's, right after their IPLs)
	_free_roam = fr
	sets = {}
	sets_revision += 1
	if fr:
		var st := read_story_file()
		hold(st)
		var ss := read_story_sets()
		if not ss.is_empty():
			hold_sets(ss)
		print("[map_state] free roam: the story's map state held (%d IPLs, %d interior sets from %s)" % [st.size(), ss.size(), state_file if not st.is_empty() else "none: a new game's"])

## The story session's last map state (layer IPLs only), {} when none was written.
static func read_story_file() -> Dictionary:
	if not FileAccess.file_exists(state_file):
		return {}
	var d = JSON.parse_string(FileAccess.get_file_as_string(state_file))
	return (d.get("ipls", {}) as Dictionary) if d is Dictionary and d.get("ipls") is Dictionary else {}

## The story session's last entity sets of the story interiors ("<mlo>:<hex>" -> bool), {} when none was written.
static func read_story_sets() -> Dictionary:
	if not FileAccess.file_exists(state_file):
		return {}
	var d = JSON.parse_string(FileAccess.get_file_as_string(state_file))
	return (d.get("entity_sets", {}) as Dictionary) if d is Dictionary and d.get("entity_sets") is Dictionary else {}

## Called each frame (story_layers.gd): writes the story's state a moment after it last changed. Headless runs (the
## harness) leave the player's file alone unless QC_MAP_STATE_PERSIST=1.
static func tick() -> void:
	if _dirty_at < 0 or Time.get_ticks_msec() - _dirty_at < WRITE_DELAY_MS:
		return
	_dirty_at = -1
	if DisplayServer.get_name() == "headless" and OS.get_environment("QC_MAP_STATE_PERSIST") != "1":
		return
	var out := {}
	for k in defaults():
		out[k] = bool(ipls.get(k, false))
	var f := FileAccess.open(state_file, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify({"version": 1, "saved_at": int(Time.get_unix_time_from_system()), "ipls": out,
			"entity_sets": sets}))

## A layer is shown while any of its IPLs is on.
static func layer_on(layer_ipls: Array) -> bool:
	_ensure()
	for n in layer_ipls:
		if bool(ipls.get(String(n), false)):
			return true
	return false
