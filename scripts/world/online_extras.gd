class_name OnlineExtras
extends Node3D
## Online map extras, an OPTIONAL MODE (not in GTA V's story mode; user-approved 2026-10-25; FORMATS.md
## "Optional modes (not 1:1)"). Off by default (the pause menu's Display page row "Online map extras",
## QuestPrefs.PREF_ONLINE_EXTRAS, `--online-extras`); excluded from fidelity critic runs.
##
## GTA Online's map files from the player's install (converter/online_extras.py, `build_quest_pack.py --region
## extras` -> build/questcity_online_extras.pck): the 36 player-yacht spots and the other MP yachts with their
## interiors, the two aircraft carriers, the port's stunt-race ramps, the Drug Wars train crash; and two story
## building states the save has off (the sunk cargo ship, the crashed cargo plane). A second Streamer on the pack's
## root draws them and their own static collision beside the island's, per site ("group", extras.json):
##  * a story script's REQUEST_IPL / REMOVE_IPL of one of a group's ymaps (ScriptHost.ipls) decides it, either
##    way, whatever the mode: the mode never fights a mission;
##  * otherwise an Online group shows while the mode is on; a story group (`story`) never shows by the mode alone.
## Off (and no script request): the pack is not even mounted and the second streamer not built (memory round 4,
## 11-01: only the site list is read, out of the pack file); once built, a streamer with nothing on holds nothing
## and does not process; the default game is as before. Only in the island region (the older carrier lies under North
## Yankton's site).

const Streamer := preload("res://scripts/world/streamer.gd")
const PckPeek := preload("res://scripts/core/pck_peek.gd")
const ROOT := "res://gamedata/quest_extras"
const ARG := "--online-extras"
const PACK_CANDIDATES := [
	"user://questcity_online_extras.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_online_extras.pck",
]
const POLL_S := 1.0           ## script IPL state, quality and gates re-read this often
const HOST_LOOKUP_S := 5.0    ## the ScriptHost looked up again this often while there is none
const TEXTURE_BUDGET_MB := 512.0
const MAX_INFLIGHT := 3       ## the island's loads come first

static var enabled := false
static var _args_read := false
static var instance: OnlineExtras = null

var main_streamer: Node3D
var streamer: Node3D
var groups: Array = []                 ## extras.json "groups": {name, story, ipls, box (Godot AABB 6 floats)}
var _boxes: Array[AABB] = []
var _u_groups: Array = []              ## per unit: PackedInt32Array of the groups its bounds touch
var _s_groups: Array = []              ## per sub-chunk (its collision square)
var _on := PackedByteArray()
var _any_on := false
var _host: Node = null
var _t_poll := 0.0
var _t_host := -100.0
var _eager := false          ## QC_EXTRAS_EAGER=1: mounted and built at start (before memory round 4)
var _build_failed := false

## The mode from launch arguments (`--online-extras`) and the pause menu's args file.
static func init_from_args(args: PackedStringArray) -> void:
	_args_read = true
	set_enabled(ARG in args)

## Turns the mode on / off (the pause row's live hook). Script-requested sites keep their state.
static func set_enabled(on: bool) -> void:
	_args_read = true
	if on == enabled:
		return
	enabled = on
	print("[online_extras] mode %s" % ("on" if on else "off"))
	if instance != null and is_instance_valid(instance):
		instance._refresh(true)

## Whether a group shows: a script's state wins (1 requested, 0 removed, -1 never set); else an Online group
## follows the mode and a story group stays off.
static func group_on(story: bool, mode_on: bool, script_state: int) -> bool:
	if script_state >= 0:
		return script_state == 1
	return mode_on and not story

## A group's script state from ScriptHost.ipls (name -> bool): requested if any of its IPL names is on,
## removed if some are set and none on, -1 if a script never named one.
static func script_state(ipls: Dictionary, names: Array) -> int:
	var st := -1
	for n in names:
		var k := String(n).to_lower()
		if ipls.has(k):
			if bool(ipls[k]):
				return 1
			st = 0
	return st

## Whether the extras are readable without mounting (the desktop project holds gamedata/quest_extras, or the pack
## is already mounted).
static func _in_res() -> bool:
	return FileAccess.file_exists(ROOT + "/index.bin") or FileAccess.file_exists(ROOT + "/manifest.json")

## The pack file to mount ("" if none is there).
static func _pack_path() -> String:
	for p in PACK_CANDIDATES:
		if FileAccess.file_exists(p):
			return p
	return ""

## Whether there are extras to show at all: the pack is an optional step of the build (release/packs.json), and without
## it the pause row does nothing, so it is not shown (GfxPauseMenu.row_shown).
static func present() -> bool:
	return _in_res() or not _pack_path().is_empty()

## Mounts the pack (when the project does not hold gamedata/quest_extras itself); whether its index is there.
static func mount() -> bool:
	if not (FileAccess.file_exists(ROOT + "/manifest.json") and not OS.has_feature("template")):
		var p := _pack_path()
		if p != "":
			print("[online_extras] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
	return _in_res()

## QuestWorld's hook: the extras' node beside the island's streamer when the pack is present (else null, nothing done).
## Memory round 4 (11-01): nothing is mounted or built here. The node reads the site list (extras.json, peeked out
## of the pack file) and watches the mode and the scripts' IPL state; the pack is mounted and the second streamer
## built the first time a site is to show (the mode switched on, or a story script's REQUEST_IPL of a site's ymap).
## QC_EXTRAS_EAGER=1: mounted and built at start, as before.
static func attach(parent: Node, island: Node3D) -> OnlineExtras:
	var eager := OS.get_environment("QC_EXTRAS_EAGER") == "1"
	if eager and not mount():
		return null
	if not eager and not _in_res() and _pack_path() == "":
		return null
	var n := OnlineExtras.new()
	n.name = "OnlineExtras"
	n.main_streamer = island
	n._eager = eager
	parent.add_child(n)
	return n

## extras.json from res:// when readable, else out of the pack file without mounting it.
static func _read_groups() -> Array:
	var text := ""
	if FileAccess.file_exists(ROOT + "/extras.json"):
		text = FileAccess.get_file_as_string(ROOT + "/extras.json")
	else:
		var p := _pack_path()
		if p != "":
			text = PckPeek.read_file(p, ROOT + "/extras.json").get_string_from_utf8()
	var doc = JSON.parse_string(text) if text != "" else null
	return (doc.get("groups", []) as Array) if doc is Dictionary else []

func _ready() -> void:
	instance = self
	if not _args_read:
		init_from_args(OS.get_cmdline_user_args() + QuestPrefs.read_args())
	groups = _read_groups()
	if groups.is_empty():
		push_error("[online_extras] %s: no groups (extras.json); the mode has nothing to show" % ROOT)
		return
	for g in groups:
		var b: Array = g.get("box", [0, 0, 0, 0, 0, 0])
		_boxes.append(AABB(Vector3(b[0], b[1], b[2]), Vector3(b[3] - b[0], b[4] - b[1], b[5] - b[2])))
	if _eager or _decide().has(1):
		_build()
	else:
		print("[online_extras] %d sites (%d story-controlled); mode %s: not mounted until a site is to show" % [groups.size(),
			groups.filter(func(g: Dictionary) -> bool: return bool(g.get("story", false))).size(), "on" if enabled else "off"])

## Mounts the pack and builds the second streamer (once).
func _build() -> void:
	if streamer != null or _build_failed:
		return
	_build_failed = true
	var t0 := Time.get_ticks_msec()
	var s0 := OS.get_static_memory_usage()
	if not mount():
		push_error("[online_extras] the pack could not be mounted; the mode has nothing to show")
		return
	streamer = Streamer.new()
	streamer.name = "ExtrasStreamer"
	streamer.drives_globals = false
	if not streamer.load_manifest(ROOT):
		push_error("[online_extras] %s: no index; the mode has nothing to show" % ROOT)
		streamer.free()
		streamer = null
		return
	_build_failed = false
	streamer.texture_budget_mb = TEXTURE_BUDGET_MB
	streamer.max_inflight = MAX_INFLIGHT
	_assign()
	add_child(streamer)
	_sync_quality()
	_on = PackedByteArray()
	_refresh(true)
	print("[online_extras] %d sites (%d story-controlled), %d units; mode %s; built in %d ms, static +%.1f MB" % [groups.size(),
		groups.filter(func(g: Dictionary) -> bool: return bool(g.get("story", false))).size(), _u_groups.size(),
		"on" if enabled else "off", Time.get_ticks_msec() - t0, (OS.get_static_memory_usage() - s0) / 1048576.0])

func _exit_tree() -> void:
	if instance == self:
		instance = null

## Every unit and sub-chunk's groups: the sites whose box its bounds touch (a merged coarse cell may touch two).
func _assign() -> void:
	var nu: int = streamer.u_id.size()
	_u_groups.resize(nu)
	for u in nu:
		_u_groups[u] = _touching(streamer.u_aabb, u)
	var ns: int = streamer.s_col.size()
	_s_groups.resize(ns)
	for si in ns:
		_s_groups[si] = _touching(streamer.s_cbox, si)

func _touching(arr: PackedFloat32Array, i: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	var b := i * 6
	if b + 5 >= arr.size() or is_nan(arr[b]):
		return out
	var box := AABB(Vector3(arr[b], arr[b + 1], arr[b + 2]), Vector3(arr[b + 3] - arr[b], arr[b + 4] - arr[b + 1], arr[b + 5] - arr[b + 2]))
	for k in _boxes.size():
		if _boxes[k].intersects(box):
			out.append(k)
	return out

func _gates(per: Array) -> PackedByteArray:
	var g := PackedByteArray()
	g.resize(per.size())
	for i in per.size():
		var gs: PackedInt32Array = per[i]
		var on := false
		if gs.is_empty():
			on = _any_on   # (outside every site's box: shown while any site is)
		else:
			for k in gs:
				if _on[k] != 0:
					on = true
					break
		g[i] = 0 if on else 1
	return g

func _find_host() -> void:
	if _host != null and is_instance_valid(_host):
		return
	_host = null
	var now := Time.get_ticks_msec() / 1000.0
	if now - _t_host < HOST_LOOKUP_S:
		return
	_t_host = now
	_host = get_tree().root.find_child("ScriptHost", true, false)

## Every group's show state now (1 shown): the mode, the scripts' IPL state, the island region.
func _decide() -> PackedByteArray:
	_find_host()
	var ipls: Dictionary = _host.get("ipls") if _host != null and _host.get("ipls") is Dictionary else {}
	var island: bool = main_streamer == null or String(main_streamer.get("region")) == "island"
	var on := PackedByteArray()
	on.resize(groups.size())
	for k in groups.size():
		var g: Dictionary = groups[k]
		var show := island and group_on(bool(g.get("story", false)), enabled, script_state(ipls, g.get("ipls", [g.get("name", "")])))
		on[k] = 1 if show else 0
	return on

## Re-decides every group; on a change the gates go to the streamer (and with nothing on, everything it holds goes).
## Not built yet: the first site to show mounts the pack and builds the streamer.
func _refresh(force := false) -> void:
	if groups.is_empty():
		return
	var on := _decide()
	if streamer == null:
		if on.has(1):
			_build()
		return
	if not force and on == _on:
		return
	var was := _any_on
	_on = on
	_any_on = on.has(1)
	streamer.u_gate = _gates(_u_groups)
	streamer.s_gate = _gates(_s_groups)
	streamer.set("_dirty", true)
	if _any_on:
		streamer.process_mode = Node.PROCESS_MODE_INHERIT
	else:
		if was or force:
			streamer.drop_all()
		streamer.process_mode = Node.PROCESS_MODE_DISABLED
	var names := []
	for k in groups.size():
		if on[k]:
			names.append(groups[k].get("name", ""))
	print("[online_extras] %d of %d sites shown%s" % [names.size(), groups.size(), (": " + ", ".join(names.slice(0, 8)) + (" ..." if names.size() > 8 else "")) if not names.is_empty() else ""])

## The island streamer's preset (open radii, HD variant scale, far distance, texture size) on the extras' one.
func _sync_quality() -> void:
	if main_streamer == null or streamer == null:
		return
	streamer.open_radius = (main_streamer.open_radius as Dictionary).duplicate()
	streamer.open4_scale = main_streamer.open4_scale
	streamer.hd_scale = main_streamer.hd_scale
	streamer.far_distance = main_streamer.far_distance
	streamer.collision_radius = main_streamer.collision_radius
	streamer.memory_pressure = main_streamer.memory_pressure
	if streamer.lod_by_position != main_streamer.lod_by_position:
		streamer.lod_by_position = main_streamer.lod_by_position
	if streamer.tex_min_size != main_streamer.tex_min_size:
		streamer.tex_min_size = main_streamer.tex_min_size

func _process(delta: float) -> void:
	if streamer == null:
		if groups.is_empty() or _build_failed:
			return
		_t_poll += delta
		if _t_poll >= POLL_S:   # (not built: only whether a site is to show)
			_t_poll = 0.0
			_refresh()
		return
	if main_streamer != null and _any_on:
		streamer.hour = main_streamer.hour
		streamer.weather_name = main_streamer.weather_name
	_t_poll += delta
	if _t_poll >= POLL_S:
		_t_poll = 0.0
		_refresh()
		if _any_on:
			_sync_quality()
