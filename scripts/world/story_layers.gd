class_name StoryLayers
extends Node3D
## Story-state map layers (user OK 2026-10-29; FORMATS "Story-state map layers"). The map's building states (the
## stilt house intact or pulled down, the trailer park before and after Trevor's visit, the old and new billboards,
## the O'Neil farm ...) are script-managed ymaps; the island pack draws none of them, this pack
## (build/questcity_story_layers.pck: converter/story_layers.py, `build_quest_pack.py --region story`) draws each in
## a cell tree of its own, with its own static collision, and a second Streamer shows each layer while MapState has
## one of its IPLs on (the game's own scripts: building_controller at every boot, the missions as they play).
##  * an off layer near the camera stays loaded but hidden (Streamer.GATE_WARM): a swap shows the next frame;
##  * its collision only while it is on (s_gate);
##  * rayfire composites (the stilt house): while the scripts animate one (NativesRayfire: ANIMATING / PAUSED), its
##    start and end layers are both hidden and its animated models play the collapse (StoryComposite); once it has
##    ENDED its end layer shows. A composite not animating follows the IPLs.
## Without the pack nothing is done (the island as before).

const Streamer := preload("res://scripts/world/streamer.gd")
## (desktop checks: QC_STORY_ROOT=res://<dir> streams a side story pack, e.g. a test build with QC_PACK_DIR)
static var ROOT: String = OS.get_environment("QC_STORY_ROOT") if (not OS.has_feature("template") and OS.get_environment("QC_STORY_ROOT").begins_with("res://")) else "res://gamedata/quest_story"
const PACK_CANDIDATES := [
	"user://questcity_story_layers.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_story_layers.pck",
]
const TEXTURE_BUDGET_MB := 256.0
const MAX_INFLIGHT := 2       ## the island's loads come first
const RAYFIRE_SCRIPT := "res://scripts/script_vm/natives/natives_rayfire.gd"
const ANIMATING := 7
const ENDED := 10
const PAUSED := 12

static var instance: StoryLayers = null

var main_streamer: Node3D
var streamer: Node3D
var layers: Array = []              ## story_layers.json "layers": {name, ipls, members, default, units, subs, box}
var composites := {}                ## story_layers.json "composites": name -> {start, end, anims}
var _u_layer := PackedInt32Array()  ## per unit: its layer (-1: none)
var _s_layer := PackedInt32Array()  ## per sub-chunk: its layer
var _on := PackedByteArray()
var _rev := -1
var _rf_sig := ""
var _layer_by_member := {}
var _rayfire: GDScript = null
var composite_nodes := {}           ## composite name -> StoryComposite (its animated models)
var shown_names: PackedStringArray = []

## Mounts the pack (when the project does not hold gamedata/quest_story itself); whether its index is there.
static func mount() -> bool:
	if not (FileAccess.file_exists(ROOT + "/manifest.json") and not OS.has_feature("template")):
		for p in PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				print("[story_layers] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
				break
	return FileAccess.file_exists(ROOT + "/index.bin") or FileAccess.file_exists(ROOT + "/manifest.json")

## QuestWorld's hook: the layers' streamer beside the island's when the pack is present (else null: nothing done).
static func attach(parent: Node, island: Node3D) -> StoryLayers:
	if OS.get_environment("QC_STORY_LAYERS") == "0" or not mount():
		return null
	# an island pack built before the layers still bakes the old save's story state: drawing the layers over it
	# would show both (QC_STORY_LAYERS=1 forces them, desktop checks)
	var cut := int((island.get("man") as Dictionary).get("story_cut", 0)) if island != null and island.get("man") is Dictionary else 0
	if cut <= 0 and OS.get_environment("QC_STORY_LAYERS") != "1":
		print("[story_layers] the island pack bakes the story state itself (no story_cut): the layers stay off")
		return null
	var n := StoryLayers.new()
	n.name = "StoryLayers"
	n.main_streamer = island
	parent.add_child(n)
	return n

func _ready() -> void:
	instance = self
	var doc = JSON.parse_string(FileAccess.get_file_as_string(ROOT + "/story_layers.json")) if FileAccess.file_exists(ROOT + "/story_layers.json") else null
	layers = (doc.get("layers", []) as Array) if doc is Dictionary else []
	composites = (doc.get("composites", {}) as Dictionary) if doc is Dictionary else {}
	for k in layers.size():
		for m in layers[k].get("members", []):
			_layer_by_member[String(m)] = k
	streamer = Streamer.new()
	streamer.name = "StoryStreamer"
	streamer.drives_globals = false
	streamer.collision_every_sub = true
	if layers.is_empty() or not streamer.load_manifest(ROOT):
		push_error("[story_layers] %s: no layers or no index; the story's map changes are not drawn" % ROOT)
		streamer.free()
		streamer = null
		return
	streamer.texture_budget_mb = TEXTURE_BUDGET_MB
	streamer.max_inflight = MAX_INFLIGHT
	_assign()
	add_child(streamer)
	_sync_quality()
	# story-state interiors (10-30): the island's streamer forwards the scripts' entity-set calls here and answers its
	# interior queries with this pack's interiors whose layer is on (_refresh)
	_index_interiors()
	if main_streamer != null and main_streamer.has_method("link_story"):
		main_streamer.link_story(streamer)
	if ResourceLoader.exists(RAYFIRE_SCRIPT):
		_rayfire = load(RAYFIRE_SCRIPT)
	_refresh(true)
	print("[story_layers] %d layers, %d units, %d sub-chunks; %s" % [layers.size(), _u_layer.size(), _s_layer.size(),
		MapState.source])

func _exit_tree() -> void:
	if instance == self:
		instance = null
	if main_streamer != null and is_instance_valid(main_streamer) and main_streamer.has_method("link_story"):
		main_streamer.link_story(null)
		main_streamer.set_extra_interiors([])

## -- story-state interiors (10-30, user OK; FORMATS "Story-state interiors") ---------------------------------
## The building-table ymaps that place an interior (trevorstrailer / _tidy / _trash, farmint, fiblobby, shr_int ...)
## are layers like the others: the interior's entities, rooms, entity sets, collision and baked lights are in the
## layer's units. Each interiors.json entry belongs to the layer of its instance ymap.
var _int_layer := {}       ## interior id -> layer index
var shown_interiors: Array = []   ## the entries of the layers on (the island streamer's extra_interiors)

func _index_interiors() -> void:
	_int_layer = {}
	for k in layers.size():
		for iid in layers[k].get("interiors", []):
			_int_layer[String(iid)] = k
	for e in streamer.interiors():
		var iid := String(e.get("id", ""))
		if not _int_layer.has(iid):
			var k = _layer_by_member.get(String(e.get("ymap", "")).to_lower())
			if k != null:
				_int_layer[iid] = int(k)

var _sets_rev := -1

## The story interiors' entity sets as MapState has them (a new game's before any script, none at a session's
## start, free roam's held ones); the scripts' calls in between arrive through the island streamer (set_entity_set).
func _apply_sets() -> void:
	_sets_rev = MapState.sets_revision
	var st := MapState.shown_sets()
	var es: Dictionary = streamer.es_active
	var n := 0
	for k in streamer.es_keys:
		var key := String(k)
		if key.begins_with("@") or key.begins_with("~") or key.begins_with("%"):
			continue   # (rooms, cutscene-hidden entities, clock groups: the streamer's own)
		es[key] = bool(st.get(key, false))
		n += 1 if es[key] else 0
	streamer.set("_dirty", true)
	if n > 0:
		print("[story_layers] %d interior entity sets on (%s)" % [n, MapState.source])

func _publish_interiors(on: PackedByteArray) -> void:
	shown_interiors = []
	for e in streamer.interiors():
		var k = _int_layer.get(String(e.get("id", "")))
		if k != null and int(k) < on.size() and on[int(k)]:
			shown_interiors.append(e)
	if main_streamer != null and main_streamer.has_method("set_extra_interiors"):
		main_streamer.set_extra_interiors(shown_interiors)

## The script host's interior lookup (GET_INTERIOR_AT_COORDS*, its handles' MLO names): `base` (the island's
## entries, the prototypes') without the placements a story layer owns (a stale bake of one state: the old island's
## v_trailertrash where a new game has v_trailer), plus the story pack's entries whose IPL is on for `host`
## (MapState.ipl_active_for: an interior member is its IPL's own ymap). Without the pack: `base` unchanged.
static var _script_index = null   # [entries, {member ymap: true}]

static func interior_candidates(base: Array, host: Object = null) -> Array:
	script_index()
	var ents: Array = _script_index[0]
	if ents.is_empty():
		return base
	var owned: Dictionary = _script_index[1]
	var out := []
	for e in base:
		if not owned.has(String(e.get("ymap", "")).to_lower()):
			out.append(e)
	for e in ents:
		if MapState.ipl_active_for(host, String(e.get("ymap", ""))):
			out.append(e)
	return out

## The story pack's interior entries and its layers' member ymaps ([entries, {member ymap: true}]), read once.
static func script_index() -> Array:
	if _script_index == null:
		_script_index = [[], {}]
		var ij := ROOT + "/interiors.json"
		var lj := ROOT + "/story_layers.json"
		if FileAccess.file_exists(ij) and FileAccess.file_exists(lj):
			var d = JSON.parse_string(FileAccess.get_file_as_string(ij))
			var l = JSON.parse_string(FileAccess.get_file_as_string(lj))
			if d is Dictionary and l is Dictionary:
				_script_index[0] = d.get("interiors", [])
				for g in l.get("layers", []):
					for m in g.get("members", []):
						_script_index[1][String(m)] = true
	return _script_index

## Tests: read the pack's index again on the next call.
static func forget_script_index() -> void:
	_script_index = null

## Every unit's and sub-chunk's layer, from the index's ids (story_layers.json lists each layer's own).
func _assign() -> void:
	var by_uid := {}
	var ids: PackedStringArray = streamer.u_id
	for i in ids.size():
		by_uid[String(ids[i])] = i
	_u_layer.resize(ids.size())
	_u_layer.fill(-1)
	_s_layer.resize(streamer.s_col.size())
	_s_layer.fill(-1)
	for k in layers.size():
		for uid in layers[k].get("units", []):
			var u = by_uid.get(String(uid))
			if u != null:
				_u_layer[int(u)] = k
		for si in layers[k].get("subs", []):
			if int(si) >= 0 and int(si) < _s_layer.size():
				_s_layer[int(si)] = k

## The rayfire objects' states by composite name ("" when the scripts never asked for one).
func _rayfire_states() -> Dictionary:
	var out := {}
	if _rayfire == null:
		return out
	var objs: Dictionary = _rayfire.get("objects")
	for h in objs:
		var o: Dictionary = objs[h]
		out[String(o.get("name", ""))] = o
	return out

## A composite's entry by the name the scripts use (des_farmhouse), or by its joaat when the install names none
## ("0xd2b20119" in story_layers.json); null when the pack has none.
func composite(cname: String):
	var c = composites.get(cname)
	if c == null:
		c = composites.get("0x%08x" % Streamer.hash_name(cname))
	return c

## A layer's state: its IPLs (MapState), unless a rayfire composite it starts or ends is animating or has ended.
func _layer_states(rf: Dictionary) -> PackedByteArray:
	var on := PackedByteArray()
	on.resize(layers.size())
	for k in layers.size():
		on[k] = 1 if MapState.layer_on(layers[k].get("ipls", [])) else 0
	for cname in rf:
		var c = composite(cname)
		if c == null:
			continue
		var st := int(rf[cname].get("state", 0))
		var ks = _layer_by_member.get(String(c.get("start", "")))
		var ke = _layer_by_member.get(String(c.get("end", "")))
		if st == ANIMATING or st == PAUSED:
			if ks != null:
				on[int(ks)] = 0
			if ke != null:
				on[int(ke)] = 0
		elif st == ENDED:
			if ks != null:
				on[int(ks)] = 0
			if ke != null:
				on[int(ke)] = 1
	return on

func _refresh(force := false) -> void:
	if streamer == null:
		return
	if force or MapState.sets_revision != _sets_rev:
		_apply_sets()
	var rf := _rayfire_states()
	var sig := ""
	for k in rf:
		sig += "%s:%d;" % [k, int(rf[k].get("state", 0))]
	if not force and MapState.revision == _rev and sig == _rf_sig:
		return
	_rev = MapState.revision
	_rf_sig = sig
	var on := _layer_states(rf)
	if not force and on == _on:
		return
	_on = on
	var island: bool = main_streamer == null or String(main_streamer.get("region")) == "island"
	var ug := PackedByteArray()
	ug.resize(_u_layer.size())
	for u in _u_layer.size():
		var k := _u_layer[u]
		ug[u] = Streamer.GATE_OFF if (k < 0 or not island) else (0 if on[k] else Streamer.GATE_WARM)
	var sg := PackedByteArray()
	sg.resize(_s_layer.size())
	for si in _s_layer.size():
		var k := _s_layer[si]
		sg[si] = 1 if (k < 0 or not island or not on[k]) else 0
	streamer.u_gate = ug
	streamer.s_gate = sg
	streamer.set("_dirty", true)
	_publish_interiors(on if island else PackedByteArray())
	shown_names = PackedStringArray()
	for k in layers.size():
		if on[k]:
			shown_names.append(String(layers[k].get("name", "")))
	print("[story_layers] %d of %d layers shown (%s)" % [shown_names.size(), layers.size(), MapState.source])

## The island streamer's preset on the layers' one (open radii, HD variant scale, far distance, texture size).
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

var _t_quality := 0.0

func _process(delta: float) -> void:
	MapState.tick()
	if streamer == null:
		return
	if main_streamer != null:
		streamer.hour = main_streamer.hour
		streamer.weather_name = main_streamer.weather_name
	_refresh()
	_composites_tick()
	_t_quality += delta
	if _t_quality >= 1.0:
		_t_quality = 0.0
		_sync_quality()

## Rayfire composites: their animated models while the scripts animate them (StoryComposite).
func _composites_tick() -> void:
	if _rayfire == null:
		return
	var objs: Dictionary = _rayfire.get("objects")
	for h in objs:
		var o: Dictionary = objs[h]
		var cname := String(o.get("name", ""))
		if composite(cname) == null:
			continue
		var st := int(o.get("state", 0))
		var live := st == ANIMATING or st == PAUSED
		var node: StoryComposite = composite_nodes.get(cname)
		if live and node == null:
			node = StoryComposite.make(cname, composite(cname), o.get("at", Vector3.ZERO))
			if node == null:
				continue
			composite_nodes[cname] = node
			add_child(node)
		if node != null:
			node.visible = live
			if live:
				node.set_phase(float(o.get("phase", 0.0)))
