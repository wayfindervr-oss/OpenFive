extends Node3D
## Streams the Quest pack (converter/build_quest_pack.py) around the camera.
##
## The pack is a tree of cells (FORMATS.md, "Quest pack"): a cell at level L
## (1 LOD, 2 SLOD1, 3 SLOD2, 4 SLOD3/4) is drawn either as its own merged mesh
## or, when the camera is within `open_radius[L]` of its bounds, as its
## children (level-1 cells open into HD sub-chunks). The children replace the
## cell only once every one of them is loaded, as GTA hands a LOD over only
## when all its children are streamed in; until then the cell itself stays.
## HD sub-chunks pick one of three prebuilt variants by distance
## (manifest.hd_variants: drawable LODs and entity cut-offs at 0/20/60 m).
##
## Loading: ResourceLoader.load_threaded_request on worker threads (meshes
## bring their materials and texture arrays as dependencies); the main thread
## only polls, creates at most `max_new_per_frame` MeshInstance3D nodes per
## frame and toggles visibility. Unused meshes are freed after `unload_after`.
##
## The manifest is held as a compact index (`index.bin`, typed arrays: see
## build_index) and units are addressed by number: the manifest as a parsed
## JSON Dictionary took ~400 MB of the Quest's native heap.
##
## Regions: the island (res://gamedata/quest) and North Yankton
## (res://gamedata/quest_yankton, the prologue, a separate pack): one is
## streamed at a time; switch_region() drops everything of the other.
## The Online map extras (an optional mode: online_extras.gd) are a second
## instance on res://gamedata/quest_extras beside the island's, its units
## and collision switched per site through u_gate / s_gate.

signal unit_loaded(uid: String, ms: float)

## Online map extras (optional mode, online_extras.gd): per unit / per sub-chunk, non-zero = switched off (never
## requested, counted as loaded-and-empty by the cell tree, never shown; its collision released). Empty = no gates
## (the island's and North Yankton's streamers).
var u_gate := PackedByteArray()
var s_gate := PackedByteArray()
## Story-state map layers (story_layers.gd): u_gate GATE_WARM = loaded like any unit near the camera but never shown,
## so a layer switched on (the stilt house's start / end swap in family3) appears the next frame instead of after
## its load. GATE_OFF (1, and any other non-zero value) = never requested, as for the extras.
const GATE_OFF := 1
const GATE_WARM := 2
## Perf round 72 on High (12): the native tree pass (StreamerTree) wants GATE_WARM units as _want does; until this
## round it dropped every gated unit, so the story layers' warm units were never loaded (QC_STREAMER_DUAL=1: wants
## mismatched on ~30 % of the drive's passes). QC_NATIVE_WARM=0: the native pass as before (read by StreamerTree).
## (Off by default for a while on 10-30 because of the Paleto shop-row hole, which the warm loads made more frequent by
## shifting the load order; the hole was a lone LOD model collapsed by the fades-off shaders, fixed: FORMATS "Paleto
## shop-row hole (10-30)". On again.)
var warm_wants := OS.get_environment("QC_NATIVE_WARM") != "0"
## Story-state map layers: several sub-chunks share a grid square (one per layer) and each carries its own layer's
## collision, so every one is loaded (the island's rule loads one per square: they all carry the same triangles).
## Set before load_manifest.
var collision_every_sub := false
## false for a second streamer (the extras): the global shader parameters stay the island streamer's
var drives_globals := true

const MANIFEST := "res://gamedata/quest/manifest.json"
## stability round 15: the units whose pipelines the loading screen's warm-up missed, learned for the next session
const WarmList := preload("res://scripts/world/pipeline_warm_list.gd")
const UV_MARKS := preload("res://scripts/world/quest_uv_anim_marks.gd")
const INDEX := "res://gamedata/quest/index.bin"
const ROOT := "res://gamedata/quest"
const REGION_ROOTS := {"island": "res://gamedata/quest", "yankton": "res://gamedata/quest_yankton"}
## the streamed region's pack root
var root := ROOT
var region := "island"
const NONE := 0
const LOADING := 1
const READY := 2
const FAILED := 3

## camera-to-bounds distance (m) under which a cell of that level opens
var open_radius := {1: 130.0, 2: 400.0, 3: 750.0, 4: 1500.0}
## the data's level-2 radius that open_radius[2] scales (presets, QC_RADII): a
## level-2 cell with its own radius (manifest cell "r", step 1 round 20: its LOD
## entities' lodDist x 1.5) opens at r x open_radius[2] / OPEN_RADIUS_L2
const OPEN_RADIUS_L2 := 400.0
## perf round 1: a level-4 cell with its own radius (manifest cell "r": its SLOD3 entity's childLodDist, the
## game's hand-over to its SLOD2 children) opens at r x this (the preset's "open4", quest_world)
var open4_scale := 1.0
## nothing beyond this (timecycle fog leaves < 3 % of the scene colour there)
## the whole island stays in view (its SLOD far field), as in the game
var far_distance := 15000.0
var hysteresis := 1.15
var prefetch := 1.35
var max_inflight := 10
const FAST_EXTRA_INFLIGHT := 6
## request order weight of the cells' own (LOD / SLOD) meshes against HD sub-chunks (distance x this)
const COARSE_PRIORITY := 0.35
## travel-speed prefetch: the tree is also evaluated where the camera will be
## in LOOKAHEAD seconds at its current velocity (cars), at lower priority
const LOOKAHEAD := 3.0
var _vel := Vector3.ZERO
var _vel_pos := Vector3.INF
var _vel_t := 0.0
var max_new_per_frame := 4
## perf round 1: frustum-cull a unit by its manifest bounds (+ CULL_MARGIN m: wind sway, cloth),
## not by its padded position grid. QC_CULL_GRID=1 restores the grid boxes (measurement)
var cull_by_bounds := OS.get_environment("QC_CULL_GRID") != "1"
const CULL_MARGIN := 2.0
var unload_after := 5.0
var max_unloads_per_update := int(OS.get_environment("QC_UNLOADS")) if OS.has_environment("QC_UNLOADS") else 12
var collision_radius := 70.0
## update the wanted set at most this often (s) unless something finished loading
var update_interval := 0.1
## Perf round 72 on High (12) (user OK 10-30): in play a landed load no longer brings the next update forward; it is
## picked up by the next regular update (within update_interval: a unit may show up to 0.1 s later). Behind a loading
## screen (FrameProbe.world_is_in false) loads still bring it forward, so the tree opens level by level at once.
## QC_STREAM_LANDED_WAIT=0: as before. =2 (measurement): behind a loading screen too (tools\perf_drive.ps1: the drive's start
## is a fast travel whose loading state never ends while the car moves, so world_is_in stays false for the whole drive).
static var landed_wait := OS.get_environment("QC_STREAM_LANDED_WAIT") != "0"
static var landed_wait_always := OS.get_environment("QC_STREAM_LANDED_WAIT") == "2"
var _landed := false
## Perf round 72 on High (12) (user OK 10-30): at speed (> 12 m/s) the predicted pass runs on every other update
## (its points still in turn), so the road ahead is requested up to one update (0.1 s) later.
## QC_STREAM_PREDICT_EVERY=1: every update, as before.
static var predict_every: int = _predict_every_env()

static func _predict_every_env() -> int:
	var v := OS.get_environment("QC_STREAM_PREDICT_EVERY")
	return 2 if v.is_empty() else maxi(1, int(v))
var _pred_skip := 0
## memory round 3 (10-31): under the squeeze (memory pressure / texture budget) units the look-ahead wanted within one
## round of its points stay (see _update_b's unloads). QC_SQUEEZE_PRED=0: dropped at once, as before.
static var squeeze_keeps_predicted := OS.get_environment("QC_SQUEEZE_PRED") != "0"
## under memory pressure, units nothing wanted for this long go (stability round 7: 1 s; memory round 3: 3 s, see
## _update_b's unloads; QC_PRESSURE_KEEP_S=<s>)
static var pressure_keep_s := float(OS.get_environment("QC_PRESSURE_KEEP_S")) if OS.has_environment("QC_PRESSURE_KEEP_S") else 3.0

## One round of the predicted points at speed (each point's pass comes this often), plus one update of slack.
func _pred_round_s() -> float:
	return update_interval * float(maxi(predict_every, 1) * PREDICT_FAST.size() + 1)

## the index (small entries: version, grids, hd_variants, spawn, landmarks,
## hour; typed arrays for units, pages, cells, sub-chunks)
var man: Dictionary = {}
var version := 2
## world-pack round: the converter's MERGE_VERSION the pack was built with (manifest / index "merge"; 0 = a pack
## before 14, e.g. v13). Packs of both layouts load the same way (grouped blend surfaces, MERGE_VERSION 13, need no
## runtime switch: quest_blend binds every slot).
var merge_version := 0
## game hour (quest_world sets it from the weather clock): time-archetype
## units ("timed": [[unit, 24-bit hour mask]] on cells and sub-chunks, pack v3)
## are shown at the hours of their mask; a missing one never holds anything back
var hour := 14.0
var roots: PackedInt32Array = []
var variants: Array = []
## quality preset (quest_world.gd): the HD variant distances (the game's own
## drawable LODs prebuilt at manifest.hd_variants) scaled, so the coarser
## drawable LODs come in nearer; 1.0 = the data's distances
var hd_scale := 1.0
## quality preset: drawable-LOD and level-1 hand-over distances measured to
## the 64 m grid squares that hold the entities' positions (GTA's lodDist is
## from the entity's position) instead of to the drawn bounds, which large
## pieces (terrain, roads, rails) stretch to hundreds of metres, keeping whole
## areas at distance 0. Off = the bounds (the data's behaviour).
var lod_by_position := false:
	set(v):
		lod_by_position = v
		_build_lod_boxes()
## the boxes those distances use: s_aabb / c_aabb, or the position boxes
var s_lbox: PackedFloat32Array
var c_lbox: PackedFloat32Array
var _nv := 3

# units
var u_id: PackedStringArray
var u_aabb: PackedFloat32Array
var u_tris: PackedInt32Array
var u_gpu: PackedInt32Array
var u_shadow: PackedByteArray
var u_level: PackedByteArray
var u_pg_off: PackedInt32Array
var u_pg: PackedInt32Array
# pages
var pg_vram: PackedInt32Array
# cells
var c_level: PackedByteArray
var c_open: PackedByteArray
var c_self: PackedInt32Array
var c_aabb: PackedFloat32Array
var c_rad: PackedFloat32Array      # levels 2 and 4: open radius from the data (0 = open_radius[level])
var c_ch_off: PackedInt32Array
var c_ch: PackedInt32Array
var c_sub_off: PackedInt32Array
var c_sub: PackedInt32Array
var c_tm_off: PackedInt32Array
var c_tm_u: PackedInt32Array
var c_tm_m: PackedInt32Array
# sub-chunks
var s_aabb: PackedFloat32Array
## the HD variant box (manifest sub "pbox", step 1 round 19): the placements'
## positions (and the LOD entities of the families homed there); NaN = none
var s_pbox: PackedFloat32Array
var s_grid: PackedInt32Array
var s_core: PackedInt32Array
var s_var: PackedInt32Array
var s_col: PackedByteArray
## per sub-chunk: the box its collision is streamed by (s_aabb, or the grid square when nothing is drawn)
var s_cbox: PackedFloat32Array
var s_tm_off: PackedInt32Array
var s_tm_u: PackedInt32Array
var s_tm_m: PackedInt32Array
# interior entity sets (subs "sets": [[unit, "<interior>:<set joaat hex>"]]):
# units shown only while their set is active (story state, set by scripts)
var s_es_off: PackedInt32Array
var s_es_u: PackedInt32Array
var s_es_k: PackedInt32Array      # index into es_keys
var es_keys: PackedStringArray
var es_active := {}               # key -> bool (the manifest's defaults, then scripts)
var water: PackedInt32Array

var _st := {}          # unit -> {state, node, t_req, used, ms} (a group member: node null, "grp" its group unit)
var _want_list := {}   # unit -> priority (distance), this update

## Perf round 72 on High (2): merged LOD cell groups (converter/lod_groups.py, <root>/lod_groups.json). A group unit
## (id "cg<n>", indices from n_base on) holds the own meshes of several cells under one parent, one draw per
## material. The tree pass still wants, checks and shows each member cell's own unit as before; a member is a
## stand-in whose load is its group's (one request, one instance), and the display shows the group with the bit
## mask qc_cell_hide = the members not shown now (the map shaders collapse their vertices). QC_LOD_GROUPS=0: off;
## QC_LOD_GROUPS=<path>: that file (desktop A/B with QC_RES_OVERRIDE at the baked groups).
var n_base := 0                       # the manifest's units (groups are appended after them)
var u_grp := PackedInt32Array()       # unit -> its group unit, -1 (empty: no groups)
var u_slot := PackedByteArray()       # unit -> its member slot in that group
var g_members := {}                   # group unit -> PackedInt32Array, member units by slot
var groups_loaded := 0                # groups in the index (stats)
var _g_refs := {}                     # group unit -> {member unit: true}: the members held in _st
var _g_hide := {}                     # group unit -> the hide mask its instance has
static var lod_groups_env := "" if OS.has_feature("template") else OS.get_environment("QC_LOD_GROUPS")
## `--no-lod-groups` (launch argument or questcity_args.txt): the groups off on the headset, for an A/B in the perf log
static func lod_groups_off() -> bool:
	return lod_groups_env == "0" or "--no-lod-groups" in OS.get_cmdline_user_args() or "--no-lod-groups" in LaunchGuard.file_args()
var _inflight := {}    # unit -> true
## Primitives round (11-04), a measured proposal (visible: not on by default; needs engine patch 0006, the split
## masks): with the far sun-shadow split on, an open level-1 cell's own LOD unit (GTA's LOD models of its entities)
## casts into the far split as a shadow-only instance (layer bit 31), and the cell's HD units cast into the 40 m split
## only (bit 30). The far split then draws a cell's LOD models where it drew every HD triangle of the cells around the
## camera (FORMATS "Primitives round (11-04)"). QC_FAR_LOD_SHADOW=1 / `--far-lod-shadow` (quest_world sets it).
var far_lod_shadow := false
const NEAR_ONLY_BIT := 1 << 30
const FAR_ONLY_BIT := 1 << 31
var _far_cast := {}       # level-1 self unit -> its node, drawn as a far-split-only caster now
var _near_only := {}      # HD unit -> its node, casting into the near split only now
var _fc_want := {}        # this update's far-split selves and their HD units (_far_lod_wants)
var _no_want := {}
## Visibility + headlights round (11-06), a measured option (visible: off by default): the sun's shadow of an HD
## sub-chunk drawn at a variant finer than `near_cast_variant` is cast by that coarser variant instead (GTA's own
## lower drawable LODs, the props the coarser variant leaves out cast nothing): the shown delta unit stops casting
## and the coarser one is drawn as a shadow-only instance. The sub-chunk's core (entities the same at every
## distance) casts as before. -1: off. QC_NEAR_CAST_VARIANT=<k> / `--near-cast-variant=<k>` (quest_world sets it).
var near_cast_variant := -1
var _nc_cast := {}        # coarser delta unit -> its node, drawn shadow-only now
var _nc_off := {}         # shown delta unit -> its node, not casting now (ShadowCull leaves these alone)
var _ready_queue: Array = []
var _open := {}        # cell -> true
var _sub_vi := {}      # sub -> variant shown
var _shown := {}       # unit -> true
var _cols := {}        # sub -> {state, body, path}
var _dirty := true
## what brought updates forward (stats: the drive's report)
var dirty_by := {}
var _last_update := -1.0
var _last_cam := Vector3.INF
var _now := 0.0

## load statistics (for the flythrough report)
var load_ms: Array = []
var load_ms_by_kind := {}
var loads_total := 0
## seconds a cell stayed at its coarser level after it should have opened
## (its finer children still loading): the streaming lag at travel speed
var open_stalls: Array = []
var _open_wait := {}
var unloads_total := 0

var _sub_at := {}
var _subs_by_grid := {}
## main-thread cost of the wanted-set updates (ms), for the reports
var update_ms: Array = []

static func _grid_key(p: Vector3, size: float) -> Vector2i:
	# Godot (x, z) -> GTA grid (x, y = -z)
	return Vector2i(int(floor(p.x / size)), int(floor(-p.z / size)))

## The compact index of a parsed manifest (quest_bake.gd stores it as
## index.bin next to the manifest; built here at run time when it is missing
## or stale). Units, pages, cells and sub-chunks become typed arrays; lists
## per entry are offsets into one flat array.
static func build_index(m: Dictionary, manifest_bytes: int) -> Dictionary:
	var units: Dictionary = m["units"]
	var uidx := {}
	var ids := PackedStringArray()
	for uid in units:
		uidx[uid] = ids.size()
		ids.append(uid)
	var pages: Dictionary = m.get("pages", {})
	var pidx := {}
	var pnames := PackedStringArray()
	var pvram := PackedInt32Array()
	for pg in pages:
		pidx[pg] = pnames.size()
		pnames.append(pg)
		pvram.append(int(pages[pg].get("vram", 0)))
	var n := ids.size()
	var ua := PackedFloat32Array()
	ua.resize(n * 6)
	var ut := PackedInt32Array()
	ut.resize(n)
	var ug := PackedInt32Array()
	ug.resize(n)
	var us := PackedByteArray()
	us.resize(n)
	var ul := PackedByteArray()
	ul.resize(n)
	var upo := PackedInt32Array()
	var upg := PackedInt32Array()
	for i in n:
		var u: Dictionary = units[ids[i]]
		_put_box(ua, i, u.get("aabb"))
		ut[i] = int(u["tris"])
		ug[i] = int(u["gpu_bytes"])
		us[i] = 1 if u["shadow"] else 0
		upo.append(upg.size())
		for pg in u.get("pages", []):
			upg.append(int(pidx.get(pg, -1)))
	upo.append(upg.size())
	var cells: Array = m["cells"]
	var nc := cells.size()
	var cl := PackedByteArray()
	cl.resize(nc)
	var co := PackedByteArray()
	co.resize(nc)
	var cs := PackedInt32Array()
	cs.resize(nc)
	var ca := PackedFloat32Array()
	ca.resize(nc * 6)
	var cr := PackedFloat32Array()
	cr.resize(nc)
	var cho := PackedInt32Array()
	var chl := PackedInt32Array()
	var sbo := PackedInt32Array()
	var sbl := PackedInt32Array()
	var tmo := PackedInt32Array()
	var tmu := PackedInt32Array()
	var tmm := PackedInt32Array()
	var rts := PackedInt32Array()
	for i in nc:
		var c: Dictionary = cells[i]
		cl[i] = int(c["level"])
		co[i] = 1 if c["open"] else 0
		cs[i] = int(uidx.get(c["self"], -1)) if c["self"] != null else -1
		if cs[i] >= 0:
			ul[cs[i]] = int(c["level"])
		_put_box(ca, i, c.get("aabb"))
		cr[i] = float(c.get("r", 0.0))
		cho.append(chl.size())
		for ch in c["children"]:
			chl.append(int(ch))
		sbo.append(sbl.size())
		for si in c["subs"]:
			sbl.append(int(si))
		tmo.append(tmu.size())
		for t in c.get("timed", []):
			if uidx.has(t[0]):
				tmu.append(int(uidx[t[0]]))
				tmm.append(int(t[1]))
				ul[int(uidx[t[0]])] = int(c["level"])
		if int(c["parent"]) < 0:
			rts.append(i)
	cho.append(chl.size())
	sbo.append(sbl.size())
	tmo.append(tmu.size())
	var subs: Array = m["subs"]
	var ns := subs.size()
	var nv: int = m["hd_variants"].size()
	var sa := PackedFloat32Array()
	sa.resize(ns * 6)
	var sp := PackedFloat32Array()
	sp.resize(ns * 6)
	var sg := PackedInt32Array()
	sg.resize(ns * 2)
	var sc := PackedInt32Array()
	sc.resize(ns)
	var sv := PackedInt32Array()
	sv.resize(ns * nv)
	var scol := PackedByteArray()
	scol.resize(ns)
	var sto := PackedInt32Array()
	var stu := PackedInt32Array()
	var stm := PackedInt32Array()
	var eso := PackedInt32Array()
	var esu := PackedInt32Array()
	var esk := PackedInt32Array()
	var keys := PackedStringArray()
	for i in ns:
		var s: Dictionary = subs[i]
		_put_box(sa, i, s.get("aabb"))
		_put_box(sp, i, s.get("pbox"))
		sg[i * 2] = int(s["grid"][0])
		sg[i * 2 + 1] = int(s["grid"][1])
		sc[i] = int(uidx.get(s["core"], -1)) if s.get("core") != null else -1
		for k in nv:
			var v = s["variants"][k]
			sv[i * nv + k] = int(uidx.get(v, -1)) if v != null else -1
		scol[i] = 1 if s.get("collision") != null else 0
		sto.append(stu.size())
		for t in s.get("timed", []):
			if uidx.has(t[0]):
				stu.append(int(uidx[t[0]]))
				stm.append(int(t[1]))
		eso.append(esu.size())
		for e in s.get("sets", []):
			if uidx.has(e[0]):
				var k := String(e[1])
				if not k in keys:
					keys.append(k)
				esu.append(int(uidx[e[0]]))
				esk.append(keys.find(k))
	sto.append(stu.size())
	eso.append(esu.size())
	var wt := PackedInt32Array()
	for w in m.get("water", []):
		if uidx.has(w):
			wt.append(int(uidx[w]))
	return {
		"format": 1, "manifest_bytes": manifest_bytes, "region": String(m.get("region", "island")),
		"version": int(m.get("version", 2)), "merge": int(m.get("merge", 0)), "hour": m.get("hour", 14), "grids": m["grids"],
		"hd_variants": m["hd_variants"], "spawn": m.get("spawn", [0, 0, 0]), "landmarks": m.get("landmarks", []),
		"u_id": ids, "u_aabb": ua, "u_tris": ut, "u_gpu": ug, "u_shadow": us, "u_level": ul,
		"u_pg_off": upo, "u_pg": upg, "pg_name": pnames, "pg_vram": pvram,
		"c_level": cl, "c_open": co, "c_self": cs, "c_aabb": ca, "c_rad": cr, "c_ch_off": cho, "c_ch": chl,
		"c_sub_off": sbo, "c_sub": sbl, "c_tm_off": tmo, "c_tm_u": tmu, "c_tm_m": tmm, "roots": rts,
		"s_aabb": sa, "s_pbox": sp, "s_grid": sg, "s_core": sc, "s_var": sv, "s_col": scol,
		"s_tm_off": sto, "s_tm_u": stu, "s_tm_m": stm, "water": wt,
		"s_es_off": eso, "s_es_u": esu, "s_es_k": esk, "es_keys": keys, "entity_sets": m.get("entity_sets", {}),
		"map_groups": m.get("map_groups", {}),
		"timed_masks": m.get("timed_masks", []),
		# story-state map layers: the island placements left to the story pack (0 / absent: a pack that still bakes
		# the old save's story state, so StoryLayers stays off over it)
		"story_cut": int(m.get("story_cut", 0)),
	}

static func _put_box(arr: PackedFloat32Array, i: int, aabb) -> void:
	if aabb == null:
		arr[i * 6] = NAN
		return
	for k in 3:
		arr[i * 6 + k] = float(aabb[0][k])
		arr[i * 6 + 3 + k] = float(aabb[1][k])

## The index of the pack: index.bin when it matches the manifest, else built
## from the manifest (and the JSON dropped at once).
static func read_index(at: String = ROOT) -> Dictionary:
	var manifest := at + "/manifest.json"
	var index := at + "/index.bin"
	var mbytes := -1
	var mf := FileAccess.open(manifest, FileAccess.READ)
	if mf:
		mbytes = mf.get_length()
		mf.close()
	if FileAccess.file_exists(index):
		var f := FileAccess.open(index, FileAccess.READ)
		var d = f.get_var() if f else null
		if d is Dictionary and int(d.get("format", 0)) == 1 and (mbytes < 0 or int(d.get("manifest_bytes", -1)) == mbytes):
			return d
	if mbytes < 0:
		return {}
	var m = JSON.parse_string(FileAccess.get_file_as_string(manifest))
	if not m is Dictionary:
		return {}
	return build_index(m, mbytes)

## Whether a region's pack is present (mounted or in res://).
static func has_region(name: String) -> bool:
	var at: String = REGION_ROOTS.get(name, "")
	return at != "" and (FileAccess.file_exists(at + "/index.bin") or FileAccess.file_exists(at + "/manifest.json"))

func load_manifest(at: String = ROOT) -> bool:
	# (speed round 11-10: read again here: the headset's `--qc-env=` is applied by the Game autoload, after this
	# script's static initialisers may have run)
	col_reach = OS.get_environment("QC_OLD_COL_REACH") != "1"
	show_budget = OS.get_environment("QC_OLD_STREAM_BUDGET") != "1"
	unload_behind = OS.get_environment("QC_OLD_UNLOAD_ORDER") != "1"
	col_corridor = OS.get_environment("QC_COL_CORRIDOR") == "1"
	speed_radii = OS.get_environment("QC_SPEED_RADII") == "1" and OS.get_environment("QC_OLD_SPEED_RADII") != "1"
	vel_clock = OS.get_environment("QC_OLD_VEL_CLOCK") != "1"
	old_tree_pass = OS.get_environment("QC_OLD_TREE_PASS") == "1"
	var d := read_index(at)
	if d.is_empty():
		push_error("streamer: cannot read %s/manifest.json (run converter/build_quest_pack.py, or push the pack)" % at)
		return false
	root = at
	region = String(d.get("region", "island"))
	man = d
	version = int(d["version"])
	merge_version = int(d.get("merge", 0))
	# tuning runs: QC_RADII="L1,L2,L3,L4" open radii, QC_FAR=far distance
	var rr := OS.get_environment("QC_RADII").split(",", false)
	if rr.size() == 4:
		for i in 4:
			open_radius[i + 1] = float(rr[i])
	if OS.has_environment("QC_FAR"):
		far_distance = float(OS.get_environment("QC_FAR"))
	u_id = d["u_id"]; u_aabb = d["u_aabb"]; u_tris = d["u_tris"]; u_gpu = d["u_gpu"]
	u_shadow = d["u_shadow"]; u_level = d["u_level"]; u_pg_off = d["u_pg_off"]; u_pg = d["u_pg"]
	pg_vram = d["pg_vram"]
	_pg_vram_full = pg_vram
	_pg_name = d.get("pg_name", PackedStringArray())
	_scale_pages()
	c_level = d["c_level"]; c_open = d["c_open"]; c_self = d["c_self"]; c_aabb = d["c_aabb"]
	c_rad = d.get("c_rad", PackedFloat32Array())
	if c_rad.size() != c_level.size():
		c_rad = PackedFloat32Array()
		c_rad.resize(c_level.size())
	if not OS.has_feature("template") and OS.has_environment("QC_CELL_RADII"):
		# desktop calibration (step 1 round 20): "<cell id> <radius>" lines for a pack
		# built before the manifest carried them (converter/cell_radii.py)
		var nr := 0
		for ln in FileAccess.get_file_as_string(OS.get_environment("QC_CELL_RADII")).split("
", false):
			var f := ln.split(" ", false)
			if f.size() == 2 and int(f[0]) >= 0 and int(f[0]) < c_rad.size():
				c_rad[int(f[0])] = float(f[1])
				nr += 1
		print("[streamer] QC_CELL_RADII: %d cell radii" % nr)
	c_ch_off = d["c_ch_off"]; c_ch = d["c_ch"]; c_sub_off = d["c_sub_off"]; c_sub = d["c_sub"]
	c_tm_off = d["c_tm_off"]; c_tm_u = d["c_tm_u"]; c_tm_m = d["c_tm_m"]; roots = d["roots"]
	s_aabb = d["s_aabb"]; s_pbox = d.get("s_pbox", PackedFloat32Array()); s_grid = d["s_grid"]; s_core = d["s_core"]; s_var = d["s_var"]; s_col = d["s_col"]
	s_tm_off = d["s_tm_off"]; s_tm_u = d["s_tm_u"]; s_tm_m = d["s_tm_m"]; water = d["water"]
	s_es_off = d.get("s_es_off", PackedInt32Array()); s_es_u = d.get("s_es_u", PackedInt32Array())
	s_es_k = d.get("s_es_k", PackedInt32Array()); es_keys = d.get("es_keys", PackedStringArray())
	es_active = {}
	var defaults: Dictionary = d.get("entity_sets", {})
	for k in es_keys:
		es_active[k] = bool(defaults.get(k, false))
	# per-room interior units ("@<interior id>:<room>"): the interior id of each key
	_room_iid = {}
	_rooms_full_done = false   # (perf round 72 on High (9): the next update_rooms sets every key again)
	_rooms_grid_of = []
	for k in es_keys:
		if k.begins_with("@"):
			_room_iid[k] = k.substr(1, k.rfind(":") - 1)
	# perf round 3: the units of interior rooms and interior-only entities (ROOM_LAYER, below)
	_room_units = {}
	for i in s_es_u.size():
		var rk: String = es_keys[s_es_k[i]]
		if rk.begins_with("@") or rk.begins_with("^"):
			_room_units[s_es_u[i]] = true
	_room_near = {}
	map_groups = d.get("map_groups", {})
	timed_masks = d.get("timed_masks", [])
	_timed_hour = -1
	variants = d["hd_variants"]
	_nv = variants.size()
	_build_lod_boxes()
	# the collision's own boxes: the drawn box, or for a sub-chunk that has collision but nothing drawn
	# (no units, aabb null: 430 in pack v12, e.g. the Senora Freeway squares at the wind farm, 2048,1344 and
	# 2176,1216) its grid square at any height. With the drawn box only (NaN: "infinitely far") their
	# collision was never requested and collision_ready_at skipped them: the car drove onto the next
	# square's collision and fell through the road there every time (10-14 headset, day video 233 s / 242 s).
	#
	# Every sub-chunk of a grid square carries the same collision (the converter's collision stage takes the
	# YBN triangles overlapping the square, whatever the sub-chunk: 43,050 collision files for 15,371 squares,
	# 2.8 per square, up to 10), so one per square is loaded: the first. Its box is the square at any height
	# (what its triangles cover; a drawn box said nothing about them). Before, each square's triangles were
	# loaded and added to the physics space 2.8 times over (I/O, BVH builds and contact pairs).
	# (QC_COL_DRAWN_ONLY=1: the old behaviour, every sub-chunk by its drawn box, for the before / after drive)
	var gsz := float(man["grids"]["0"])
	s_cbox = s_aabb.duplicate()
	var drawn_only := OS.has_environment("QC_COL_DRAWN_ONLY")
	for i in s_col.size():
		var b := i * 6
		if s_col[i] and not drawn_only:
			s_cbox[b] = s_grid[i * 2] * gsz
			s_cbox[b + 3] = (s_grid[i * 2] + 1) * gsz
			s_cbox[b + 1] = -1000.0
			s_cbox[b + 4] = 3000.0
			s_cbox[b + 2] = -(s_grid[i * 2 + 1] + 1) * gsz
			s_cbox[b + 5] = -s_grid[i * 2 + 1] * gsz
	_build_col_tops(gsz)
	for i in s_col.size():
		if s_col[i]:
			var gk := Vector2i(s_grid[i * 2], s_grid[i * 2 + 1])
			_sub_at[gk] = true
			if not _subs_by_grid.has(gk):
				_subs_by_grid[gk] = []
			if drawn_only or collision_every_sub or (_subs_by_grid[gk] as Array).is_empty():
				_subs_by_grid[gk].append(i)
	_lod_keep = {}
	if not OS.has_feature("template") and OS.has_environment("QC_LOD_KEEP"):
		# desktop calibration (step 1 round 19, converter/lod_switch_preview.py): LOD cell
		# units (cut to the LOD entities past their childLodDist) drawn while their cell is open
		var want := {}
		for n in FileAccess.get_file_as_string(OS.get_environment("QC_LOD_KEEP")).split("\n", false):
			want[n.strip_edges()] = true
		for u in u_id.size():
			if want.has(String(u_id[u])):
				_lod_keep[u] = true
		print("[streamer] QC_LOD_KEEP: %d LOD units drawn beside their open cells" % _lod_keep.size())
	print("[streamer] %d cells, %d sub-chunks, %d units, %d roots" % [c_level.size(), s_col.size(), u_id.size(), roots.size()])
	_load_fade_solo(at)
	_load_groups(at)
	return true

## Paleto shop-row hole (10-30, FORMATS "Paleto shop-row hole"): the HD variant units whose LOD family model is alone
## in the unit with a cross-fade code (its children cut from that variant), from the pack's fade_solo.json
## (converter/godot/fade_solo.gd): unit -> [Vector4, Vector4] of those codes (|w|, up to eight; [-1]: every fade-in
## vertex), set on the unit's instance as qc_fade_solo / qc_fade_solo2 so the map shaders draw that model whole. Without it, the fades-off presets' shaders collapsed the
## model (Paleto's shops vanished whenever s21711 showed its 60 m variant). QC_FADE_SOLO=<file> (desktop): another
## list for the island pack; QC_FADE_SOLO=0: none in any pack (as before).
const FADE_SOLO := "fade_solo.json"
var _fade_solo := {}
static var fade_solo_env := "" if OS.has_feature("template") else OS.get_environment("QC_FADE_SOLO")

func _load_fade_solo(at: String) -> void:
	_fade_solo = {}
	if fade_solo_env == "0":
		return
	var path := fade_solo_env if not fade_solo_env.is_empty() and at == ROOT else at.path_join(FADE_SOLO)
	if not FileAccess.file_exists(path):
		return
	var d = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not d is Dictionary or not (d as Dictionary).get("units") is Dictionary:
		push_warning("streamer: %s unreadable" % path)
		return
	var units: Dictionary = d["units"]
	for k in units:
		# an HD variant unit is named s<sub-chunk>d<variant>: its index from s_var (checked against its id)
		var key := String(k)
		var di := key.rfind("d")
		if not key.begins_with("s") or di < 2:
			continue
		var si := int(key.substr(1, di - 1))
		var vi := int(key.substr(di + 1))
		if si < 0 or vi < 0 or vi >= _nv or (si + 1) * _nv > s_var.size():
			continue
		var u := s_var[si * _nv + vi]
		if u < 0 or u_id[u] != key:
			continue
		var cs: Array = units[k]
		var v := [Vector4.ZERO, Vector4.ZERO]
		for i in mini(cs.size(), 8):
			v[i / 4][i % 4] = float(cs[i])
		_fade_solo[u] = v
	print("[streamer] %s: %d units with a LOD model alone" % [path, _fade_solo.size()])

## Perf round 72 on High (2): the merged LOD cell groups of this pack (see n_base). Checked against the manifest
## (its unit and cell counts, each member's own unit id): a groups file built for another base is ignored.
func _load_groups(at: String) -> void:
	n_base = u_id.size()
	u_grp = PackedInt32Array()
	u_slot = PackedByteArray()
	g_members = {}
	_g_refs = {}
	_g_hide = {}
	groups_loaded = 0
	if lod_groups_off():
		return
	var path := lod_groups_env if lod_groups_env != "" else at + "/lod_groups.json"
	if not FileAccess.file_exists(path):
		return
	var t0 := Time.get_ticks_msec()
	var d = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not d is Dictionary or int(d.get("base_units", -1)) != n_base or int(d.get("base_cells", -1)) != c_level.size():
		push_warning("[streamer] %s: built for another pack (units / cells %s / %s, here %d / %d): not used" % [
			path, d.get("base_units") if d is Dictionary else "?", d.get("base_cells") if d is Dictionary else "?", n_base, c_level.size()])
		return
	var pg_index := {}
	for i in _pg_name.size():
		pg_index[_pg_name[i]] = i
	u_grp.resize(n_base)
	u_grp.fill(-1)
	u_slot.resize(n_base)
	var bad := 0
	for e in d["groups"]:
		var cells: Array = e["members"]
		var names: Array = e["units"]
		var mem := PackedInt32Array()
		var ok := cells.size() >= 2 and cells.size() <= 16 and names.size() == cells.size()
		for k in (cells.size() if ok else 0):
			var ci := int(cells[k])
			var mu := c_self[ci] if ci >= 0 and ci < c_self.size() else -1
			if mu < 0 or u_id[mu] != String(names[k]) or u_grp[mu] >= 0:
				ok = false
				break
			mem.append(mu)
		if not ok:
			bad += 1
			continue
		var g := u_id.size()
		u_id.append(String(e["uid"]))
		var b: Array = e["aabb"]
		for k in 6:
			u_aabb.append(float(b[k]))
		u_tris.append(int(e.get("tris", 0)))
		u_gpu.append(int(e.get("gpu", 0)))
		u_shadow.append(0)   # (the members' rule: _make_group_node)
		u_level.append(int(e.get("level", 1)))
		for p in e.get("pages", []):
			if pg_index.has(p):
				u_pg.append(int(pg_index[p]))
		u_pg_off.append(u_pg.size())
		u_grp.append(-1)
		u_slot.append(0)
		for k in mem.size():
			u_grp[mem[k]] = g
			u_slot[mem[k]] = k
		g_members[g] = mem
	groups_loaded = g_members.size()
	print("[streamer] LOD groups %s: %d groups of %d cells (%d not matching the pack), %d ms" % [path, groups_loaded,
		u_grp.size() - u_grp.count(-1), bad, Time.get_ticks_msec() - t0])

func _is_group(u: int) -> bool:
	return g_members.has(u)

func _group_of(u: int) -> int:
	return u_grp[u] if u < u_grp.size() else -1

func spawn_position() -> Vector3:
	var s: Array = man.get("spawn", [0, 0, 0])
	return Vector3(s[0], s[1], s[2])

## desktop calibration: QC_RES_OVERRIDE=<dir> loads <dir>/<unit>.res where it
## exists (pack fixes previewed without a rebuild, converter/godot/preview_normal_fix.gd;
## several directories separated by "|")
var _res_override := "" if OS.has_feature("template") else OS.get_environment("QC_RES_OVERRIDE")
## QC_LOD_KEEP (desktop calibration, step 1 round 19): unit index -> true
var _lod_keep := {}
## QC_RES_OVERRIDE_LOG=<file>: the units loaded without an override copy (coverage check)
var _res_override_log := "" if _res_override.is_empty() else OS.get_environment("QC_RES_OVERRIDE_LOG")
func _res(u: int) -> String:
	if u < u_grp.size() and u_grp[u] >= 0:
		u = u_grp[u]   # a group member: its group's mesh
	if not _res_override.is_empty():
		# several directories may be given, separated by "|" (first match wins)
		for d in _res_override.split("|", false):
			var o := d.path_join("%s.res" % u_id[u])
			if FileAccess.file_exists(o):
				return o
		if not _res_override_log.is_empty():
			var f := FileAccess.open(_res_override_log, FileAccess.READ_WRITE if FileAccess.file_exists(_res_override_log) else FileAccess.WRITE)
			if f:
				f.seek_end()
				var c := _camera_pos()
				f.store_line("%s %.0f %.0f %.0f level %d dist %.0f" % [u_id[u], c.x, -c.z, c.y, u_level[u], _dist(c, u_aabb, u)])
	return root + "/m/%s.res" % u_id[u]

## Camera position the streamer follows (the current 3D camera).
func _camera_pos() -> Vector3:
	var cam := get_viewport().get_camera_3d()
	return cam.global_position if cam else Vector3.ZERO

static func _dist(p: Vector3, a: PackedFloat32Array, i: int) -> float:
	var b := i * 6
	if is_nan(a[b]):
		return INF
	var dx := maxf(maxf(a[b] - p.x, p.x - a[b + 3]), 0.0)
	var dy := maxf(maxf(a[b + 1] - p.y, p.y - a[b + 4]), 0.0)
	var dz := maxf(maxf(a[b + 2] - p.z, p.z - a[b + 5]), 0.0)
	return sqrt(dx * dx + dy * dy + dz * dz)

func _process(_delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(_delta)
	FrameProbe.add("streamer", Time.get_ticks_usec() - t0)

var _free_q: Array = []
const RenderFree := preload("res://scripts/core/render_free.gd")
const FREE_BUDGET_US := 1500
## release_all's pending release (stability round 19)
var _release_pending := false
var _release_at := Vector3.INF
var _release_t := 0.0
var _release_old := OS.get_environment("QC_RELEASE_OLD") == "1"
## units freed by the last fast travel / kept for the new view (the [streamer] release line)
var released_last := 0
var kept_last := 0

## The fast travel's release (release_all), after the new view's wants are known: every loaded unit it does not want
## goes now, with the free queue.
func _release_unwanted(cam: Vector3) -> void:
	if _release_at != Vector3.INF and Vector2(cam.x - _release_at.x, cam.z - _release_at.z).length() > 150.0 			and _now - _release_t < 3.0:
		return   # (the camera not there yet: its wants would be the old area's)
	_release_pending = false
	var t0 := Time.get_ticks_usec()
	var freed := 0
	var kept := 0
	for u in _st.keys():
		if not _st.has(u) or _st[u]["state"] != READY or g_members.has(u):
			continue   # (a LOD group goes with its last member)
		if _want_list.has(u):
			kept += 1
			continue
		_free_unit(u)
		freed += 1
	var first := true
	while not _free_q.is_empty():
		var n: Node = _free_q.pop_front()
		if is_instance_valid(n):
			RenderFree.free_node(n, first)
			first = false
	released_last = freed
	kept_last = kept
	print("[streamer] fast travel: %d units freed, %d kept for the new view (%.0f ms)" % [freed, kept, (Time.get_ticks_usec() - t0) / 1000.0])

## Perf round 72 on High (9): a queued unit is freed a node at a time (its pieces, the deepest last child first, then
## the unit's own instance), each through RenderFree, so the budget is checked between pieces: a unit baked in pieces
## (UnitPieces: up to dozens of child instances, each with its mesh) went in one call (the 10-29 drive's
## streamer.free 40-72 ms frames). Queued units are hidden and out of every list: the same nodes go, in the same
## order, over more frames. QC_STREAM_FREE_WHOLE=1: whole units, as before.
static var free_whole := OS.get_environment("QC_STREAM_FREE_WHOLE") == "1"

func _free_some() -> void:
	var t0 := Time.get_ticks_usec()
	var first := true
	var limit := FREE_BUDGET_US
	if show_budget and memory_pressure == 0 and _free_q.size() < FREE_Q_LONG and _tex_mb <= texture_budget_mb:
		limit = clampi(_frame_left_us(), FREE_MIN_US, FREE_BUDGET_US)   # (what the frame's budget has left)
	while not _free_q.is_empty() and Time.get_ticks_usec() - t0 < limit:
		if free_whole:
			var n: Node = _free_q.pop_front()
			if is_instance_valid(n):
				RenderFree.free_node(n, first)   # stability round 21 (the 10-26 freeze): scripts/core/render_free.gd
				first = false
			continue
		var u: Node = _free_q[0]
		if not is_instance_valid(u):
			_free_q.pop_front()
			continue
		var leaf := u
		while leaf.get_child_count(true) > 0:
			leaf = leaf.get_child(leaf.get_child_count(true) - 1, true)
		RenderFree.free_node(leaf, first)
		first = false
		if leaf == u:
			_free_q.pop_front()
	FrameProbe.add("streamer.free", Time.get_ticks_usec() - t0)

func _process_body(_delta: float) -> void:
	_now = Time.get_ticks_msec() / 1000.0
	_frame_t0 = Time.get_ticks_usec()
	_in_play = FrameProbe.world_is_in()
	# (a burst from the loader: 0.5 ms more per loaded unit waiting past SHOW_BACKLOG, so detail is not held back)
	_frame_budget_us = (STREAM_BUDGET_US + clampi(_ready_queue.size() - SHOW_BACKLOG, 0, 8) * SHOW_BACKLOG_US) if _in_play else STREAM_BUDGET_LOADING_US
	if show_budget:
		# speed round (11-10): one budget for the three (see show_budget): collision, units, then frees
		_make_bodies()
		var tq := Time.get_ticks_usec()
		_poll()
		FrameProbe.add("streamer.poll", Time.get_ticks_usec() - tq)
		_free_some()
	else:
		_free_some()
		_make_bodies()
		var tp := Time.get_ticks_usec()
		_poll()
		FrameProbe.add("streamer.poll", Time.get_ticks_usec() - tp)
	var cam := _camera_pos()
	# camera velocity, smoothed over ~0.5 s (teleports are ignored)
	if vel_clock:
		_note_velocity(cam, Time.get_ticks_usec())
	else:
		if _vel_pos != Vector3.INF and _now > _vel_t:
			var v := (cam - _vel_pos) / maxf(_now - _vel_t, 0.001)
			_vel = Vector3.ZERO if v.length() > 200.0 else _vel.lerp(v, clampf((_now - _vel_t) * 2.0, 0.0, 1.0))
		_vel_pos = cam
		_vel_t = _now
	_slice_now = not OLD_SLICES and _in_play
	if _a2_pending:
		_a2_pending = false
		_update_display(_b_cam, _a2_show, Time.get_ticks_usec())   # (round 5b: the update's display, a frame after its tree pass)
	elif _b2_pending:
		_b2_pending = false
		_update_b_rest(_b_cam, Time.get_ticks_usec())   # (round 5b: collision, requests, unloads, a frame after the look-ahead)
	elif _b_pending:
		_update_b(_b_cam)   # the second half of the last update (perf round 2)
	elif _update_due(cam):
		if _now - _last_update < update_interval:
			updates_dirty_n += 1
		_update(cam)
	_slice_now = false
	# main-thread round 5 (11-11): the frames this streamer's update halves fall in are told to the frame budget, so
	# the jobs it puts off under pressure pick another frame when they can (FrameBudget.heavy_at; nothing here waits).
	# The second half comes in the next frame; a first half is foreseen when the camera moves and the interval will
	# have passed by then (a wrong guess only costs a job one frame of its wait).
	if _in_play and FrameBudget.active():
		var pf := Engine.get_process_frames()
		if _b_pending or _a2_pending or _b2_pending:
			FrameBudget.heavy_at(pf + 1)
		elif _now + _delta - _last_update >= update_interval and _vel.length_squared() > 1.0:
			FrameBudget.heavy_at(pf + 1)

## An update now: something changed (or the camera moved, or 0.25 s passed), at most every update_interval unless
## _dirty brings it forward (a landed load in play only waits for the interval: _landed, perf round 72 on High (12)).
func _update_due(cam: Vector3) -> bool:
	if not (_dirty or _landed or cam.distance_to(_last_cam) > 0.5 or _now - _last_update > 0.25):
		return false
	return _now - _last_update >= update_interval or _dirty

func _update(cam: Vector3) -> void:
	var t0 := Time.get_ticks_usec()
	_update_inner(cam)
	update_ms.append((Time.get_ticks_usec() - t0) / 1000.0)
	# stability round 7: the statistics arrays grew for the whole session (10 updates a second); the reports
	# read the recent ones
	if update_ms.size() > STATS_MAX:
		update_ms = update_ms.slice(-STATS_MAX / 2)
	if load_ms.size() > STATS_MAX:
		load_ms = load_ms.slice(-STATS_MAX / 2)
		for k in load_ms_by_kind:
			load_ms_by_kind[k] = (load_ms_by_kind[k] as Array).slice(-STATS_MAX / 8)
	if open_stalls.size() > STATS_MAX:
		open_stalls = open_stalls.slice(-STATS_MAX / 2)

const STATS_MAX := 20000
## perf round 72 on High (9): wanted-set updates (tree passes around the camera) and how many of them a landed load
## brought forward of update_interval (stats; the drive's report)
var updates_n := 0
var updates_dirty_n := 0

## Perf round 2: an update runs over two frames: this one the tree around the camera, the water and the
## display (what is shown); the next one (_update_b) the predicted point, collision, requests and unloads.
## In one frame they were 4-7 ms of main thread every 0.1 s at freeway speed on the desktop proxy.
var _b_pending := false
var _b_cam := Vector3.ZERO

## Main-thread round 5b (11-11, user OK 11-11): an update in up to four frames instead of two. In play each update ran
## its tree pass, water and display in one frame and the look-ahead pass, collision, requests and unloads in the next
## (2.5-3 ms each on the headset, two frames of every 4.5 at speed). Now: the tree pass and the water's wants; the next
## frame the display (what is shown and hidden, the shadow casters); then the look-ahead pass; then, when a look-ahead
## pass ran, collision, requests and unloads in a frame of their own. The same work in the same order on the same
## lists (a unit freed between the tree pass and the display is left out of it). Later than before: what is shown or
## hidden by one frame, a request or an unload by one frame more when the look-ahead ran (two in all: 44 ms at 45
## fps). Behind a loading screen, and from the tests' direct calls, the two halves as before.
## QC_OLD_STREAM_SLICES=1: two frames, as before.
static var OLD_SLICES := OS.get_environment("QC_OLD_STREAM_SLICES") == "1"
var _slice_now := false
var _a2_pending := false
var _a2_show: Array = []
var _b2_pending := false
var slices_n := 0   ## (tests, measurement) update parts run in a frame of their own

## Whatever is left of the last update runs now (a caller that wants a whole update at once).
func _flush_slices() -> void:
	var was := _slice_now
	_slice_now = false
	if _a2_pending:
		_a2_pending = false
		_update_display(_b_cam, _a2_show, Time.get_ticks_usec())
	if _b2_pending:
		_b2_pending = false
		_update_b_rest(_b_cam, Time.get_ticks_usec())
	if _b_pending:
		_update_b(_b_cam)
	_slice_now = was

func _update_inner(cam: Vector3) -> void:
	_flush_slices()
	_dirty = false
	_landed = false
	_last_update = _now
	_last_cam = cam
	_want_list.clear()
	var tr := Time.get_ticks_usec()
	if not _room_iid.is_empty():
		update_rooms(cam)
		_room_cell_boxes(cam)
		_room_sub_boxes(cam)
	if not map_groups.is_empty():
		update_map_groups()
	update_timed_on()
	FrameProbe.add("streamer.rooms", Time.get_ticks_usec() - tr)
	updates_n += 1
	var show := []
	var t0 := Time.get_ticks_usec()
	_speed_radii()
	_tree_pass(cam, show)
	if far_lod_shadow:
		_far_lod_wants(cam)
	var t1 := Time.get_ticks_usec()
	FrameProbe.add("streamer.tree", t1 - t0)
	# water.xml surfaces: whenever within the far distance
	_water_depth_count = 0
	_water_far_now = _water_far(cam)
	for u in water:
		var d := _dist(cam, u_aabb, u)
		if d < far_distance:
			_want(u, d + 100.0)
			if _is_ready(u):
				show.append(u)
				_water_depth_lod(u, d, cam)
	water_depth_units = _water_depth_count
	if _slice_now:
		_a2_pending = true
		_a2_show = show
		_b_cam = cam
		slices_n += 1
		return
	_update_display(cam, show, t0)

func _update_display(cam: Vector3, show: Array, t0: int) -> void:
	var t1 := Time.get_ticks_usec()
	_a2_show = []
	# display
	var now_shown := {}
	var gated := not u_gate.is_empty()
	var grouped := not u_grp.is_empty()
	var gvis := {}   # group unit -> the bits of its members shown now
	for u in show:
		if gated and u_gate[u] != 0:
			continue
		now_shown[u] = true
		if grouped and u_grp[u] >= 0:
			var g := u_grp[u]
			gvis[g] = int(gvis.get(g, 0)) | (1 << u_slot[u])
		elif not _shown.has(u):
			if not _st.has(u) or _st[u]["node"] == null:
				now_shown.erase(u)   # (round 5b: freed since the tree pass)
				continue
			_st[u]["node"].visible = true
	for g in gvis:
		var gst = _st.get(g)
		if gst == null or gst["node"] == null:
			continue
		now_shown[g] = true
		var hide: int = ((1 << (g_members[g] as PackedInt32Array).size()) - 1) & ~int(gvis[g])
		if int(_g_hide.get(g, -1)) != hide:
			(gst["node"] as GeometryInstance3D).set_instance_shader_parameter(&"qc_cell_hide", hide)
			_g_hide[g] = hide
		if not _shown.has(g):
			gst["node"].visible = true
	for u in _shown:
		if not now_shown.has(u) and _st.has(u) and _st[u]["node"] != null:
			_st[u]["node"].visible = false
	_shown = now_shown
	if far_lod_shadow or not _far_cast.is_empty() or not _near_only.is_empty():
		_apply_far_lod_shadow()
	if near_cast_variant >= 0 or not _nc_cast.is_empty() or not _nc_off.is_empty():
		_apply_near_cast(cam)
	var t2 := Time.get_ticks_usec()
	FrameProbe.add("streamer.display", t2 - t1)
	_b_pending = true
	_b_cam = cam
	if t2 - t0 > 100000:
		print("[streamer] slow update %.0f ms: tree %.0f, water + display %.0f" % [(t2 - t0) / 1000.0, (t1 - t0) / 1000.0, (t2 - t1) / 1000.0])

## (far_lod_shadow) after the tree pass (GDScript or native: both keep _open and _sub_vi): every open level-1 cell
## whose own unit casts wants that unit; once loaded it is a far-split caster and the cell's shown HD units
## (cores, the shown variants, timed units are left as they are) cast into the near split only.
func _far_lod_wants(cam: Vector3) -> void:
	_fc_want = {}
	_no_want = {}
	for ci in _open:
		if int(c_level[ci]) != 1:
			continue
		var self_u := c_self[ci]
		if self_u < 0 or u_shadow[self_u] == 0:
			continue
		_want(self_u, _dist(cam, c_aabb, ci) + 50.0)
		if not _is_ready(self_u):
			continue
		_fc_want[self_u] = true
		for k in range(c_sub_off[ci], c_sub_off[ci + 1]):
			var si := c_sub[k]
			if s_core[si] >= 0:
				_no_want[s_core[si]] = true
			if _sub_vi.has(si):
				var du := s_var[si * _nv + int(_sub_vi[si])]
				if du >= 0:
					_no_want[du] = true

## (far_lod_shadow) the far-split selves and near-only HD units as this update's tree pass found them
func _apply_far_lod_shadow() -> void:
	for u in _far_cast.keys():
		var cur = _st[u]["node"] if _st.has(u) else null
		if not _fc_want.has(u) or _shown.has(u) or cur != _far_cast[u]:
			var n = _far_cast[u]
			_far_cast.erase(u)
			if n != null and is_instance_valid(n):
				_set_split_bits(n, 0, GeometryInstance3D.SHADOW_CASTING_SETTING_ON if u_shadow[u] else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
				n.visible = _shown.has(u) and cur == n
	for u in _fc_want:
		if _far_cast.has(u) or _shown.has(u) or not _st.has(u) or _st[u]["node"] == null:
			continue
		var n: MeshInstance3D = _st[u]["node"]
		_set_split_bits(n, FAR_ONLY_BIT, GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY)
		n.visible = true
		_far_cast[u] = n
	for u in _near_only.keys():
		var cur = _st[u]["node"] if _st.has(u) else null
		if not _no_want.has(u) or not _shown.has(u) or cur != _near_only[u]:
			var n = _near_only[u]
			_near_only.erase(u)
			if n != null and is_instance_valid(n):
				_set_split_bits(n, 0, -1)
	for u in _no_want:
		if _near_only.has(u) or not _shown.has(u) or not _st.has(u) or _st[u]["node"] == null:
			continue
		_set_split_bits(_st[u]["node"], NEAR_ONLY_BIT, -1)
		_near_only[u] = _st[u]["node"]

## (near_cast_variant) after the display: each shown HD delta finer than the option's variant hands its shadow to the
## sub-chunk's coarser delta (wanted here, shadow-only once loaded); what no longer applies is put back.
func _apply_near_cast(cam: Vector3) -> void:
	var want_cast := {}
	var want_off := {}
	if near_cast_variant >= 0:
		var k := mini(near_cast_variant, _nv - 1)
		for si in _sub_vi:
			var vi := int(_sub_vi[si])
			if vi >= k:
				continue
			var du := s_var[si * _nv + vi]
			var dk := s_var[si * _nv + k]
			if du < 0 or dk < 0 or dk == du or not _shown.has(du) or _shown.has(dk) or u_shadow[du] == 0:
				continue
			_want(dk, _dist(cam, s_aabb, si) + 5.0)
			if not _is_ready(dk) or not _st.has(dk) or _st[dk]["node"] == null or _st[du]["node"] == null:
				continue
			want_cast[dk] = _st[dk]["node"]
			want_off[du] = _st[du]["node"]
	for u in _nc_cast.keys():
		var n = _nc_cast[u]
		var cur = _st[u]["node"] if _st.has(u) else null
		if want_cast.get(u) != n or cur != n:
			_nc_cast.erase(u)
			if n != null and is_instance_valid(n):
				_set_split_bits(n, 0, GeometryInstance3D.SHADOW_CASTING_SETTING_ON if u_shadow[u] else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
				n.visible = _shown.has(u) and cur == n
	for u in _nc_off.keys():
		var n = _nc_off[u]
		var cur = _st[u]["node"] if _st.has(u) else null
		if want_off.get(u) != n or cur != n:
			_nc_off.erase(u)
			if n != null and is_instance_valid(n):
				_set_split_bits(n, 0, GeometryInstance3D.SHADOW_CASTING_SETTING_ON if u_shadow[u] else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
	for u in want_cast:
		if _nc_cast.has(u):
			continue
		var n: GeometryInstance3D = want_cast[u]
		_set_split_bits(n, 0, GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY)
		n.visible = true
		_nc_cast[u] = n
	for u in want_off:
		var n: GeometryInstance3D = want_off[u]
		if not _nc_off.has(u) or n.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			_set_split_bits(n, 0, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
			_nc_off[u] = n

## The split-mask bits (patch 0006) on a unit's instance and its pieces; cast >= 0 sets their cast_shadow too
## (pieces copy the unit's, as _add_pieces does).
static func _set_split_bits(mi: GeometryInstance3D, bits: int, cast: int) -> void:
	var nodes: Array = [mi]
	nodes.append_array(mi.get_children())
	for c in nodes:
		if c is GeometryInstance3D:
			var g := c as GeometryInstance3D
			g.layers = (g.layers & ~(NEAR_ONLY_BIT | FAR_ONLY_BIT)) | bits
			if cast >= 0:
				g.cast_shadow = cast as GeometryInstance3D.ShadowCastingSetting

## Perf round 7: the sea's depth read only where it can show. quest_water reads the depth buffer for the light's
## path through shallow water (ALPHA up to 1 - opacity = 15 % see-through, absorb_m 0.6 m), and one shown
## material that reads the depth texture makes the Mobile renderer split the frame into three render passes
## (opaque | copy, transparent | tonemap: every eye pixel stored and loaded again on the Quest's tiled GPU)
## instead of one. When no water is within WATER_DEPTH_NEAR_M and all of it is seen at a grazing angle (camera
## height over the quad below WATER_DEPTH_GRAZE x the distance) the path through water z deep is at least
## z / WATER_DEPTH_GRAZE, so past the shallowest ~0.4 m trans = exp(-path / absorb_m) is under 1/255 already: the
## water units then take a copy of their material without the depth read (trans 0, the far plane).
## QC_WATER_DEPTH_NEAR=-1: always read (before).
const WATER_DEPTH_NEAR_M := 150.0
const WATER_DEPTH_GRAZE := 0.1
static var water_depth_near := float(OS.get_environment("QC_WATER_DEPTH_NEAR")) if OS.has_environment("QC_WATER_DEPTH_NEAR") else WATER_DEPTH_NEAR_M
## water units drawn with the depth read now (perf log `depth_water`: > 0 = the frame is split when they are in view)
var water_depth_units := 0
var _water_depth_count := 0
static var _nodepth_shaders := {}   # Shader -> Shader (null: not convertible)
var _nodepth_mats := {}   # Material -> ShaderMaterial (null: not convertible)

## The water units' bounds span whole stretches of coast, so the distance is to the nearest water.xml quad
## (water_quads.json: GTA x0, x1, y0, y1, height), looked up in a WATER_CELL grid around the camera.
const WATER_CELL := 250.0
var _wq: Array = []
var _wq_grid := {}
var _wq_loaded := false
var _water_far_now := false

func _water_far(cam: Vector3) -> bool:
	if water_depth_near < 0.0:
		return false
	if not _wq_loaded:
		_wq_loaded = true
		var f := FileAccess.open(root + "/water_quads.json", FileAccess.READ)
		if f != null:
			var parsed: Variant = JSON.parse_string(f.get_as_text())
			_wq = parsed if parsed is Array else []
		for i in _wq.size():
			var q: Array = _wq[i]
			for cx in range(floori(float(q[0]) / WATER_CELL), floori(float(q[1]) / WATER_CELL) + 1):
				for cy in range(floori(float(q[2]) / WATER_CELL), floori(float(q[3]) / WATER_CELL) + 1):
					var k := Vector2i(cx, cy)
					if not _wq_grid.has(k):
						_wq_grid[k] = []
					_wq_grid[k].append(i)
	var gx := cam.x
	var gy := -cam.z
	var ccx := floori(gx / WATER_CELL)
	var ccy := floori(gy / WATER_CELL)
	var r := ceili(water_depth_near / WATER_CELL)
	for cx in range(ccx - r, ccx + r + 1):
		for cy in range(ccy - r, ccy + r + 1):
			for qi in _wq_grid.get(Vector2i(cx, cy), []):
				var q: Array = _wq[qi]
				var dx := maxf(maxf(float(q[0]) - gx, gx - float(q[1])), 0.0)
				var dy := maxf(maxf(float(q[2]) - gy, gy - float(q[3])), 0.0)
				var h := cam.y - float(q[4])
				var d := sqrt(dx * dx + dy * dy + h * h)
				if (d <= water_depth_near or h >= WATER_DEPTH_GRAZE * d) and not _water_quad_hidden(cam, q):
					water_near_info = Vector3(d, h, float(qi))
					return false
	water_near_info = Vector3.INF
	return true

## A near quad still counts as far when the map's collision hides it from the camera: rays to its nearest point
## and a 4 x 4 grid over it (10 cm over the surface) all blocked (Grove Street: the river channel 62 m away
## behind the houses). Beyond WATER_HIDDEN_MIN_M only.
const WATER_HIDDEN_MIN_M := 40.0
func _water_quad_hidden(cam: Vector3, q: Array) -> bool:
	var gx := clampf(cam.x, float(q[0]), float(q[1]))
	var gy := clampf(-cam.z, float(q[2]), float(q[3]))
	var y := float(q[4]) + 0.1
	if cam.distance_to(Vector3(gx, y, -gy)) < WATER_HIDDEN_MIN_M:
		return false
	var w := get_viewport().world_3d if is_inside_tree() and get_viewport() != null else null
	if w == null:
		return false
	var space := w.direct_space_state
	var pts := [Vector3(gx, y, -gy)]
	for i in 4:
		for j in 4:
			pts.append(Vector3(lerpf(float(q[0]), float(q[1]), (i + 0.5) / 4.0), y, -lerpf(float(q[2]), float(q[3]), (j + 0.5) / 4.0)))
	for p in pts:
		var rq := PhysicsRayQueryParameters3D.create(cam, p)
		var hit := space.intersect_ray(rq)
		if hit.is_empty() or (hit["position"] as Vector3).distance_to(p) < 1.0:
			return false
	return true

## (diagnostics) the quad that kept the depth read: distance, camera height over it, quad index
var water_near_info := Vector3.INF

func _water_depth_lod(u: int, _d: float, _cam: Vector3) -> void:
	var mi := _st[u]["node"] as MeshInstance3D
	if mi == null or mi.mesh == null:
		return
	var far := _water_far_now
	var reads := false
	for s in mi.mesh.get_surface_count():
		var m := mi.mesh.surface_get_material(s) as ShaderMaterial
		var nd: Material = _nodepth_material(m) if m != null else null
		if nd == null:
			continue
		var want: Material = nd if far else null
		if mi.get_surface_override_material(s) != want:
			mi.set_surface_override_material(s, want)
		reads = reads or want == null
	if reads:
		_water_depth_count += 1

static func _nodepth_shader(sh: Shader) -> Shader:
	if _nodepth_shaders.has(sh):
		return _nodepth_shaders[sh]
	var out: Shader = null
	var code := sh.code
	if code.contains("hint_depth_texture") and not code.contains("hint_screen_texture"):
		var lines := code.split("\n")
		var keep := PackedStringArray()
		for l in lines:
			if l.contains("hint_depth_texture"):
				continue
			keep.append(l)
		code = "\n".join(keep)
		# quest_water: `float sd = texture(depth_tex, SCREEN_UV).r;` -> 0 (the far plane in Godot's reversed Z: trans 0)
		var rx := RegEx.create_from_string("texture\\(\\s*depth_tex\\s*,[^)]*\\)\\.r")
		code = rx.sub(code, "0.0", true)
		if not code.contains("depth_tex"):
			out = Shader.new()
			out.code = code
	_nodepth_shaders[sh] = out
	return out

func _nodepth_material(m: ShaderMaterial) -> Material:
	if _nodepth_mats.has(m):
		return _nodepth_mats[m]
	var sh := _nodepth_shader(m.shader) if m.shader != null else null
	var out: Material = null
	if sh != null:
		var c := m.duplicate() as ShaderMaterial
		c.shader = sh
		out = c
	_nodepth_mats[m] = out
	return out

func _update_b(cam: Vector3) -> void:
	_b_pending = false
	var t0 := Time.get_ticks_usec()
	# where the camera is heading: request what that view needs, without changing what is shown now (open /
	# variant state saved and restored). Perf round 2: one predicted point per update, in turn (each is a whole
	# tree pass), and at speed further out (PREDICT_FAST: 1.5 / 3 / 4.5 s ahead). A predicted want ranks by
	# time to reach: its distance from the predicted point plus the way there (speed x t), not behind
	# everything the view needs now (+60 m): with loads held 400 ms (QC_LOAD_DELAY_MS, the headset's reads)
	# the freeway drive's cells shown coarse while their HD loaded went from 63 (up to 25 s) to 2 (1 s).
	var spd := _vel.length()
	var run_pred := spd > 3.0
	if run_pred and spd > 12.0 and predict_every > 1:
		_pred_skip = (_pred_skip + 1) % predict_every
		run_pred = _pred_skip == 0   # (perf round 72 on High (12): at speed on every other update)
		if not run_pred:
			pred_skipped_n += 1
	if run_pred:
		var ks: Array = PREDICT_FAST if spd > 12.0 else PREDICT_SLOW
		_pred_slot = (_pred_slot + 1) % ks.size()
		var t_ahead: float = LOOKAHEAD * float(ks[_pred_slot])
		if _fast_tree():
			# (streamer slices 11-16: the native pass leaves the open / waiting cells, variants and stalls untouched)
			_predicting = true
			_pred_extra = spd * t_ahead if time_to_reach else 60.0
			_tree.tree_pass_fast(self, cam + _vel * t_ahead, [], false)
			_predicting = false
			var t1f := Time.get_ticks_usec()
			FrameProbe.add("streamer.predict", t1f - t0)
			if _slice_now:
				_b2_pending = true
				slices_n += 1
				return
			_update_b_rest(cam, t0)
			return
		var open_s := _open.duplicate()
		var vi_s := _sub_vi.duplicate()
		var wait_s := _open_wait.duplicate()
		var stalls_n := open_stalls.size()
		_predicting = true
		_pred_extra = spd * t_ahead if time_to_reach else 60.0
		var ahead: Vector3 = cam + _vel * t_ahead
		_tree_pass(ahead, [])
		_predicting = false
		_open = open_s
		_sub_vi = vi_s
		_open_wait = wait_s
		open_stalls.resize(stalls_n)   # (a predicted view's hand-overs are not stalls)
	var t1 := Time.get_ticks_usec()
	FrameProbe.add("streamer.predict", t1 - t0)
	if _slice_now and run_pred:
		_b2_pending = true
		slices_n += 1
		return
	_update_b_rest(cam, t0)

func _update_b_rest(cam: Vector3, t0: int) -> void:
	var t1 := Time.get_ticks_usec()
	var spd := _vel.length()
	if _release_pending:
		_release_unwanted(cam)
		if _release_pending:
			return   # (nothing requested for the old place meanwhile)
	_collisions(cam)
	var t2 := Time.get_ticks_usec()
	FrameProbe.add("streamer.collision", t2 - t1)
	# requests, nearest first; the cells' own LOD / SLOD meshes at COARSE_PRIORITY of their distance (one
	# coarse mesh covers what dozens of HD sub-chunks do, and is what the distance shows: at speed the near
	# HD requests kept the far LODs waiting, the 10-14 freeway video's late, flat terrain and buildings)
	var todo := []
	for u in _want_list:
		var st = _st.get(u)
		if st == null or st["state"] == NONE:
			todo.append([_want_list[u] * (COARSE_PRIORITY if u_id[u].begins_with("c") else 1.0), u])
			if lag_stats:
				# (a want that lapsed for over a second starts again: a unit asked for, left and asked for again later)
				var wt = _want_t.get(u)
				if wt == null or _now - float(wt[1]) > 1.0:
					_want_t[u] = [_now, _now]
				else:
					wt[1] = _now
	todo.sort_custom(func(a, b): return a[0] < b[0])
	# at speed more loads in flight (perf round 2: the queue starved at 30 m/s with 10)
	var cap := max_inflight + (FAST_EXTRA_INFLIGHT if spd > 12.0 and time_to_reach else 0)
	var asked := 0
	for t in todo:
		if _inflight.size() >= cap:
			break
		_request(t[1])
		asked += 1
	if lag_stats:
		# (speed round 11-10, measurement) wanted units the in-flight cap left unrequested this update
		var left := todo.size() - asked
		backlog_max = maxi(backlog_max, left)
		backlog_sum += left
		backlog_n += 1
	var t3 := Time.get_ticks_usec()
	FrameProbe.add("streamer.requests", t3 - t2)
	# unload what nothing wanted for a while; over the texture budget, also what
	# is merely kept warm (not shown), least recently used first
	var drop := []
	var spare := []
	# stability round 7: under memory pressure (MemBudget) units go soon after nothing wanted them, and what is
	# kept warm but not wanted goes at once, as over the texture budget
	# memory round 3 (10-31): the 10-31 drive at pressure 2 showed ~30 s of coarse ground that filled in once the car
	# stopped. The road's units are wanted in turns, not every update: each predicted point of the look-ahead comes once
	# every predict_every x points updates (0.6 s at speed), and the tree's own wants of a unit near a radius or a
	# variant step come and go for 1-3 s. "Not wanted this update" dropped them at once, "not for 1 s" at the next gap,
	# and the next pass asked for them again: the desktop drive at pressure 2 (QC_LOAD_DELAY_MS 400, the headset's
	# reads) reloaded 1,976-2,358 units within 10 s of their unload against 179 at pressure 0, and its cells waited
	# coarse 1,059-1,296 s in all against 681. Now under memory pressure a unit goes after pressure_keep_s (3 s) with no
	# want, and over the texture budget alone what the look-ahead wanted within its last round stays (_pred_round_s).
	# QC_SQUEEZE_PRED=0 with QC_PRESSURE_KEEP_S=1: as before.
	var keep_s := unload_after if memory_pressure == 0 else minf(unload_after, pressure_keep_s)
	var squeeze := _tex_mb > texture_budget_mb or memory_pressure > 0
	var pred_keep := 0.0
	if squeeze and squeeze_keeps_predicted:
		pred_keep = keep_s if memory_pressure > 0 else _pred_round_s()
	# speed round (11-10): at speed what is behind the camera goes first (see unload_behind)
	var behind_on := unload_behind and spd > BEHIND_SPEED and keep_s > BEHIND_KEEP_S
	for u in _st:
		var st: Dictionary = _st[u]
		if st["state"] != READY or _shown.has(u) or g_members.has(u):
			continue   # (a LOD group goes with its last member: _free_unit)
		var idle: float = _now - float(st["used"])
		if idle > keep_s:
			drop.append(u)
		elif behind_on and idle > BEHIND_KEEP_S and _is_behind(u, cam):
			drop.append(u)
			unloads_behind += 1
		elif not _want_list.has(u) and (pred_keep <= 0.0 or _now - float(st["used"]) > pred_keep):
			spare.append(u)   # loaded but no longer wanted (kept for unload_after)
	if squeeze:
		spare.sort_custom(func(a, b): return _st[a]["used"] < _st[b]["used"])
		drop.append_array(spare)
	var n_drop := max_unloads_per_update * (4 if squeeze else 1)
	for u in drop.slice(0, n_drop):
		_free_unit(u)
	var t4 := Time.get_ticks_usec()
	FrameProbe.add("streamer.unload", t4 - t3)
	if t4 - t0 > 100000:
		print("[streamer] slow update (second half) %.0f ms: predict %.0f, collision %.0f, requests %.0f, unload %.0f" % [
			(t4 - t0) / 1000.0, (t1 - t0) / 1000.0, (t2 - t1) / 1000.0, (t3 - t2) / 1000.0, (t4 - t3) / 1000.0])

## Speed round (11-10): the camera's velocity from the microsecond clock. It was the camera's move over the frame's
## time on the millisecond clock, zeroed above 200 m/s as a teleport: a short frame after a long one (the headset's
## catch-up frames: 2-4 ms measured as 1) read a jet's 85-120 m/s as over 200 and zeroed the estimate, which then took
## ~0.5 s to come back; at 120 m/s it rarely got there (the headset's first jet run: the speed rules below saw under
## 55 m/s for the whole cruise north), so the look-ahead passes, the collision ahead and everything else that follows
## the velocity ran as if the jet stood still. Now: the microsecond clock; samples under VEL_MIN_DT_US apart are
## joined with the next; a teleport is a move of over VEL_JUMP_M in one sample faster than VEL_JUMP_SPEED (the
## estimate is zeroed, as before). QC_OLD_VEL_CLOCK=1: as before.
static var vel_clock := OS.get_environment("QC_OLD_VEL_CLOCK") != "1"
const VEL_MIN_DT_US := 4000
const VEL_JUMP_M := 30.0
const VEL_JUMP_SPEED := 400.0
var _vel_us := 0

func _note_velocity(cam: Vector3, now_us: int) -> void:
	if _vel_pos == Vector3.INF or _vel_us == 0:
		_vel_pos = cam
		_vel_us = now_us
		return
	var dt_us := now_us - _vel_us
	if dt_us < VEL_MIN_DT_US:
		return   # (joined with the next frame's)
	var dt := dt_us / 1e6
	var move := cam - _vel_pos
	if move.length() > VEL_JUMP_M and move.length() / dt > VEL_JUMP_SPEED:
		_vel = Vector3.ZERO   # a teleport
	else:
		_vel = _vel.lerp(move / dt, clampf(dt * 2.0, 0.0, 1.0))
	_vel_pos = cam
	_vel_us = now_us

## Speed round (11-10): the detail radius follows the speed above a car's. The map streams over a swath as wide as
## the open radii at the camera's speed: what the loader has to bring in each second grows with the speed, and past
## what it can bring in everything arrives late (the jet's 85 m/s low pass on the desktop with the headset's read
## times: LOD cells wanted 1.3-1.9 s before they were in at the median, 4.6-5.4 s at p95, cells held coarse up to
## 7 s, i.e. shown after the jet had passed them, then unloaded: 1,343 loads and 1,536 unloads in 62 s). Above
## SPEED_FULL (55 m/s: over the fastest road car, so nothing changes on the ground) the level-1 and level-2 open
## radii (where a LOD cell's HD sub-chunks and a SLOD1 cell's LOD cells come in) are scaled by SPEED_FULL / speed
## (at least SPEED_K_MIN, in steps of 0.05): the swath narrows as the speed grows, so the detail asked for each second
## stays what the fastest car's drive asks for and it is in when it is reached. The far field (levels 3 and 4: SLOD2
## and up) keeps its radii. GTA V does the same kind of thing at speed in the air: its "High Detail Streaming While
## Flying" setting is off by default. VISIBLE (aircraft above 55 m/s only): the LOD models replace their SLOD1 at
## 0.65 x the distance at 85 m/s, 0.46 x at 120 m/s. QC_OLD_SPEED_RADII=1: the radii at any speed, as before.
## Perf integration (11-10): OFF by default (it changes what the player sees from an aircraft and the user has not
## decided): on only with QC_SPEED_RADII=1 (`--qc-env=QC_SPEED_RADII=1`); QC_OLD_SPEED_RADII=1 still wins.
static var speed_radii := OS.get_environment("QC_SPEED_RADII") == "1" and OS.get_environment("QC_OLD_SPEED_RADII") != "1"
const SPEED_FULL := 55.0
const SPEED_K_MIN := 0.4
var _spd_k := 1.0
var _spd_base := {}

## The factor for a speed (m/s).
static func speed_k(spd: float) -> float:
	if spd <= SPEED_FULL:
		return 1.0
	return snappedf(clampf(SPEED_FULL / spd, SPEED_K_MIN, 1.0), 0.05)

## GPU and jet round (11-12): the GPU governor's detail lever (scripts/core/gpu_governor.gd lever 3, off unless its
## arguments name it: visible). The same radii rule with the factor handed in: the level-1 and level-2 open radii x
## `k` (never under SPEED_K_MIN), the smaller of this and the speed's own factor. 1.0: the preset's radii.
var gov_radii_k := 1.0

func set_gov_radii(k: float) -> void:
	k = clampf(k, SPEED_K_MIN, 1.0)
	if is_equal_approx(k, gov_radii_k):
		return
	gov_radii_k = k
	_dirty = true
	dirty_by["gov_radii"] = int(dirty_by.get("gov_radii", 0)) + 1

func _speed_radii() -> void:
	var k := minf(speed_k(_vel.length()) if speed_radii else 1.0, gov_radii_k)
	if is_equal_approx(k, _spd_k):
		return
	if is_equal_approx(_spd_k, 1.0):
		_spd_base = {1: float(open_radius[1]), 2: float(open_radius[2])}   # (the preset's, as they are now)
	for lv in _spd_base:
		open_radius[lv] = float(_spd_base[lv]) * k
	_spd_k = k

## Speed round (11-10): unload ordering at speed. A loaded unit nothing wants stays unload_after (5 s) in case the
## camera comes back; at 45 m/s that is a 225 m trail of units behind the car that it cannot return to in that time
## (the 11-09 play log: 412 units at rest, 598 at 40+ m/s), at a jet's speed 400-600 m. Above BEHIND_SPEED a unit
## nothing wanted for BEHIND_KEEP_S whose bounds lie wholly behind the camera along its velocity goes then. Shown
## units and wanted ones are never touched, so nothing drawn changes. QC_OLD_UNLOAD_ORDER=1: 5 s for all, as before.
static var unload_behind := OS.get_environment("QC_OLD_UNLOAD_ORDER") != "1"
const BEHIND_SPEED := 12.0
const BEHIND_KEEP_S := 1.5
var unloads_behind := 0

## The unit's bounds lie wholly behind the camera along its velocity (no box: not behind).
func _is_behind(u: int, cam: Vector3) -> bool:
	var b := u * 6
	if b + 5 >= u_aabb.size() or is_nan(u_aabb[b]):
		return false
	# the box corner furthest along the velocity
	var far := Vector3(u_aabb[b + 3] if _vel.x > 0.0 else u_aabb[b], u_aabb[b + 4] if _vel.y > 0.0 else u_aabb[b + 1],
		u_aabb[b + 5] if _vel.z > 0.0 else u_aabb[b + 2])
	return (far - cam).dot(_vel) < 0.0

var _predicting := false
var _pred_extra := 60.0
## predicted passes skipped at speed (predict_every; stats)
var pred_skipped_n := 0

## CPU round (10-26): the tree pass (_cell / _sub / _want ...) runs in StreamerTree (the AVM1 GDExtension,
## scripts/ui/as/native/src/streamer_tree.cpp) on this node's own containers, in the same order with the same
## arithmetic: the headset spent ~5 ms of main thread on each pass of an update. QC_NATIVE_STREAMER=0: the GDScript.
static var native_tree := OS.get_environment("QC_NATIVE_STREAMER") != "0" and ClassDB.class_exists("StreamerTree")
var _tree: Object = ClassDB.instantiate("StreamerTree") if native_tree else null

## Streamer slices off the main thread (11-16): the native pass with the streamer's dictionaries read once per key and
## written once per changed key (StreamerTree.tree_pass_fast: flat mirrors for the pass, written back at its end with
## the same keys, values and order), and the look-ahead pass leaving _open, _open_wait, _sub_vi and open_stalls as they
## were instead of being copied and restored. The same wants in the same order, the same "used" stamps, the same cells
## open and waiting, the same variants and stalls, the same shown list. QC_OLD_TREE_PASS=1: the pass before (tree_pass).
static var old_tree_pass := OS.get_environment("QC_OLD_TREE_PASS") == "1"
func _fast_tree() -> bool:
	return _tree != null and not old_tree_pass and not tree_dual and _tree.has_method(&"tree_pass_fast")

func _tree_pass(cam: Vector3, out: Array) -> void:
	if _tree != null:
		if tree_dual:
			_tree_dual(cam, out)
			return
		if _fast_tree():
			_tree.tree_pass_fast(self, cam, out, true)
			return
		_tree.tree_pass(self, cam, out)
		return
	for r in roots:
		_cell(r, cam, out)

## QC_STREAMER_DUAL=1 (checks): each pass runs the GDScript first, then the native one from the same state, and
## compares what they leave (shown units, wants in order, open / waiting cells, variants, stalls, used stamps).
static var tree_dual := OS.get_environment("QC_STREAMER_DUAL") == "1"
static var tree_dual_stats := {"passes": 0, "mismatches": 0}

func _tree_state() -> Array:
	var used := {}
	for u in _st:
		used[u] = _st[u].get("used")
	return [_want_list.duplicate(), _open.duplicate(), _open_wait.duplicate(), _sub_vi.duplicate(), open_stalls.duplicate(), used]

func _tree_restore(s: Array) -> void:
	_want_list = (s[0] as Dictionary).duplicate()
	_open = (s[1] as Dictionary).duplicate()
	_open_wait = (s[2] as Dictionary).duplicate()
	_sub_vi = (s[3] as Dictionary).duplicate()
	open_stalls = (s[4] as Array).duplicate()
	for u in s[5]:
		if _st.has(u):
			_st[u]["used"] = s[5][u]

func _tree_dual(cam: Vector3, out: Array) -> void:
	var s0 := _tree_state()
	var gd_out := []
	for r in roots:
		_cell(r, cam, gd_out)
	var s_gd := _tree_state()
	_tree_restore(s0)
	_tree.tree_pass(self, cam, out)
	var s_nat := _tree_state()
	tree_dual_stats["passes"] += 1
	var bad := ""
	if gd_out != out:
		bad = "shown (%d / %d)" % [gd_out.size(), out.size()]
	else:
		var names := ["wants", "open", "open_wait", "sub_vi", "stalls", "used"]
		for i in names.size():
			var a: Variant = s_gd[i]
			var b: Variant = s_nat[i]
			if a is Dictionary and (a.keys() != b.keys() or a.values() != b.values()):
				bad = names[i]
				break
			elif a is Array and a != b:
				bad = names[i]
				break
	if bad != "":
		tree_dual_stats["mismatches"] += 1
		if tree_dual_stats["mismatches"] <= 10:
			print("[streamer_dual] MISMATCH %s at pass %d (predicting %s)" % [bad, tree_dual_stats["passes"], _predicting])
	if tree_dual_stats["passes"] % 100 == 1:
		print("[streamer_dual] %d passes, %d mismatches" % [tree_dual_stats["passes"], tree_dual_stats["mismatches"]])
var _pred_slot := 0
## the predicted points, in LOOKAHEAD units: fast (> 12 m/s, a car on the road) and slow
const PREDICT_FAST := [0.5, 1.0, 1.5]
const PREDICT_SLOW := [1.0]
## QC_STREAM_OLD=1: the predicted wants at +60 m as before perf round 2 (measurement)
var time_to_reach := OS.get_environment("QC_STREAM_OLD") != "1"

## Quest memory guard: resident texture pages (Quest VRAM estimate, MB). The
## whole app was killed by the system at 4.8 GB (two areas resident during a
## fast travel); pages are freed when no loaded mesh uses them. Over the
## budget, meshes nothing wants any more go at once instead of after
## unload_after (what the view needs is never dropped: the budget is soft).
var texture_budget_mb := 2600.0
## MemBudget's pressure (0 none, 1 soft, 2 hard): see _update_b's unloads
var memory_pressure := 0
## quality preset: texture pages load without their top level(s) at or above
## this size (scripts/world/texture_mip_drop.gd); 0 = full size. Their memory
## estimate (pg_vram) is scaled to match.
var tex_min_size := 0:
	set(v):
		tex_min_size = v
		_scale_pages()
var _pg_name: PackedStringArray
var _pg_vram_full: PackedInt32Array
static var _pg_size_re := RegEx.create_from_string("_[a-z](\\d+)k\\d+$")

func _scale_pages() -> void:
	if _pg_name.size() != _pg_vram_full.size():
		return
	pg_vram = _pg_vram_full.duplicate()
	if tex_min_size <= 0:
		return
	for i in pg_vram.size():
		var m := _pg_size_re.search(_pg_name[i])
		if m == null:
			continue
		var sz := int(m.get_string(1))
		while sz >= tex_min_size:
			pg_vram[i] = pg_vram[i] / 4
			sz >>= 1
var _tex_mb := 0.0
var _page_refs := {}

func _page_mb(pg: int) -> float:
	return float(pg_vram[pg]) / 1048576.0 if pg >= 0 else 0.0

func _free_unit(u: int) -> void:
	if u >= n_base and g_members.has(u):
		return   # a LOD group goes with its last member
	_note_freed(u)
	var st: Dictionary = _st[u]
	var g := _group_of(u)
	if g >= 0:
		# a group member: no instance of its own; its group goes when no member is held
		_st.erase(u)
		unloads_total += 1
		var refs: Dictionary = _g_refs.get(g, {})
		refs.erase(u)
		if refs.is_empty():
			_free_group(g)
		return
	if st.get("node") != null:
		# perf round 2: freed a few per frame under a time budget (_free_some): a queue_free of up to 12 units at
		# once (and their meshes, materials, pages) was the 10-95 ms "flush" after the process step
		(st["node"] as Node3D).visible = false
		_free_q.append(st["node"])
		for k in range(u_pg_off[u], u_pg_off[u + 1]):
			var pg := u_pg[k]
			_page_refs[pg] = int(_page_refs.get(pg, 1)) - 1
			if _page_refs[pg] <= 0:
				_page_refs.erase(pg)
				_tex_mb -= _page_mb(pg)
	_st.erase(u)
	unloads_total += 1

## A LOD group's instance and pages go (no member held). Still loading: it goes when the load lands (_poll).
func _free_group(g: int) -> void:
	_g_refs.erase(g)
	_g_hide.erase(g)
	var st = _st.get(g)
	if st == null or st["state"] == LOADING:
		return
	if st.get("node") != null:
		(st["node"] as Node3D).visible = false
		_free_q.append(st["node"])
		for k in range(u_pg_off[g], u_pg_off[g + 1]):
			var pg := u_pg[k]
			_page_refs[pg] = int(_page_refs.get(pg, 1)) - 1
			if _page_refs[pg] <= 0:
				_page_refs.erase(pg)
				_tex_mb -= _page_mb(pg)
	_st.erase(g)
	_shown.erase(g)

## A group member's request: its group's load (requested once), the member's state following it.
func _request_member(u: int, g: int) -> void:
	if not _g_refs.has(g):
		_g_refs[g] = {}
	_g_refs[g][u] = true
	if not _st.has(g):
		var path := _res(g)
		var err := LoaderWatch.request(path, "", false, ResourceLoader.CACHE_MODE_REUSE)
		if err != OK:
			push_error("streamer: cannot request %s (%d)" % [path, err])
			_st[g] = {"state": FAILED, "node": null, "used": _now}
		else:
			_st[g] = {"state": LOADING, "node": null, "t_req": Time.get_ticks_usec(), "used": _now}
			_inflight[g] = true
	_st[u] = {"state": _st[g]["state"], "node": null, "t_req": Time.get_ticks_usec(), "used": _now, "grp": g}

## The group's load landed (READY or FAILED): its members waiting on it follow.
func _group_landed(g: int) -> void:
	var state: int = _st[g]["state"]
	for m in _g_refs.get(g, {}):
		var ms = _st.get(m)
		if ms != null and ms["state"] == LOADING:
			ms["state"] = state
	if state == READY and _g_refs.get(g, {}).is_empty():
		_free_group(g)   # every member went while it loaded

## The group's instance: casts when a member does (the preset's per-member rule, cast_lod_levels); the members that
## do not are collapsed in the shadow pass (qc_cell_noshadow). All members hidden until the display shows them.
func _setup_group_node(mi: MeshInstance3D, g: int) -> void:
	var mem: PackedInt32Array = g_members[g]
	var noshadow := 0
	for k in mem.size():
		if u_shadow[mem[k]] == 0:
			noshadow |= 1 << k
	var all := (1 << mem.size()) - 1
	u_shadow[g] = 1 if noshadow != all else 0
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if u_shadow[g] else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.set_instance_shader_parameter(&"qc_cell_noshadow", noshadow)
	mi.set_instance_shader_parameter(&"qc_cell_hide", all)
	_g_hide[g] = all

## Another region (fast travel between the island and North Yankton): every
## mesh and collision body of the current one goes, loads in flight are
## finished (their results dropped), and the other region's index is read.
func switch_region(name: String) -> bool:
	var at: String = REGION_ROOTS.get(name, "")
	if at == "" or at == root:
		return at != ""
	drop_all()
	_sub_at.clear()
	_subs_by_grid.clear()
	_interiors = []
	_interiors_root = ""
	var ok := load_manifest(at)
	print("[streamer] region %s (%s): %s" % [name, at, ok])
	return ok

## Everything loaded goes at once: meshes, collision, pages (switch_region; the Online map extras when every
## site is switched off). Loads in flight are waited for (a loading screen covers a region switch; the extras
## have few).
func drop_all() -> void:
	for u in _inflight.keys():
		ResourceLoader.load_threaded_get(_res(u))   # waits; the loading screen covers it
	for si in _cols:
		var c: Dictionary = _cols[si]
		if c["state"] == LOADING:
			for p in c["req"]:
				LoaderWatch.take(p)
			_free_col(c)
		else:
			_free_col(c)
	for u in _st:
		if _st[u].get("node") != null:
			RenderFree.free_node(_st[u]["node"])
	_st.clear()
	_g_refs.clear()
	_g_hide.clear()
	if not _show_rec.is_empty():
		RenderFree.free_node(_show_rec["mi"])   # (the unit whose pieces were being made)
		_show_rec = {}
	_inflight.clear()
	_ready_queue.clear()
	_want_list.clear()
	_shown.clear()
	_open.clear()
	_sub_vi.clear()
	_open_wait.clear()
	_cols.clear()
	_body_q.clear()
	_page_refs.clear()
	_tex_mb = 0.0
	_dirty = true
	dirty_by["drop_all"] = int(dirty_by.get("drop_all", 0)) + 1

## Fast travel: everything of the old area goes at once (the loading screen
## hides the world), so two areas are never resident together.
## Stability round 19 (the 10-24 headset session was killed by the OS 4 s after a respawn's fast travel, at a 5.9 GB
## PSS): the old units went into the budgeted free queue (1.5 ms a frame) while the new area's loads started at once,
## so both areas were resident together for seconds, and a respawn near where the player died (most of them) freed
## and reloaded the same ~600 units. Now nothing is freed here: the next update, once the camera is at `at` (the
## destination; INF: the camera's place now), works out what the new view wants, frees every loaded unit it does
## not want at once (nodes freed directly, the free queue drained) and only then requests the rest. Units both
## places want stay. QC_RELEASE_OLD=1: the old behaviour (everything queued for freeing, all reloaded).
func release_all(at := Vector3.INF) -> void:
	if _release_old:
		for u in _st.keys():
			if _st.has(u) and _st[u]["state"] == READY:
				_free_unit(u)
	else:
		_release_pending = true
		_release_at = at
		_release_t = _now
		for u in _shown:
			if _st.has(u) and _st[u]["node"] != null:
				_st[u]["node"].visible = false
	_shown.clear()
	_open.clear()
	_sub_vi.clear()
	_open_wait.clear()
	_dirty = true
	dirty_by["release_all"] = int(dirty_by.get("release_all", 0)) + 1

func _want(u: int, d: float) -> void:
	if not u_gate.is_empty() and u_gate[u] != 0 and u_gate[u] != GATE_WARM:
		return
	if _predicting:
		d += _pred_extra   # the way there (time to reach x speed, perf round 2)
	if not _want_list.has(u) or _want_list[u] > d:
		_want_list[u] = d
	var st = _st.get(u)
	if st != null:
		st["used"] = _now

func _is_ready(u: int) -> bool:
	if u < 0:
		return true
	if not u_gate.is_empty() and u_gate[u] != 0:
		return true   # switched off (or warm, story layers): an empty unit to the cell tree (the display skips it)
	var st = _st.get(u)
	return st != null and st["state"] == READY

func _cell(ci: int, cam: Vector3, out: Array) -> bool:
	var d := _dist(cam, c_aabb, ci)
	if d > far_distance:
		_open.erase(ci)
		return true
	var lv := int(c_level[ci])
	var r: float = open_radius[lv]
	if lv == 2 and c_rad[ci] > 0.0:
		# step 1 round 20: the level-1 LOD entities' own reach (lodDist x 1.5), scaled
		# as the preset scales level 2; never under the level-1 hand-over below it
		r = maxf(c_rad[ci] * r / OPEN_RADIUS_L2, float(open_radius[1]) * hysteresis)
	elif lv == 4 and c_rad[ci] > 0.0:
		# perf round 1 (packs with one level-4 cell per SLOD3 entity): its childLodDist, the game's
		# hand-over to its SLOD2 children, x the preset's open4_scale; never under level 3's radius
		r = maxf(c_rad[ci] * open4_scale, float(open_radius[3]) * hysteresis)
	var openable := c_open[ci] == 1
	# hand-over distance (level 1: to the HD entities' positions with lod_by_position)
	var dl := _dist(cam, c_lbox, ci) if lv == 1 else d
	var want_open := openable and dl < (r * hysteresis if _open.has(ci) else r)
	var self_u := c_self[ci]
	if want_open:
		var tmp := []
		var ok := true
		if lv == 1:
			for k in range(c_sub_off[ci], c_sub_off[ci + 1]):
				ok = _sub(c_sub[k], cam, tmp) and ok
		else:
			for k in range(c_ch_off[ci], c_ch_off[ci + 1]):
				ok = _cell(c_ch[k], cam, tmp) and ok
		if ok or self_u < 0:
			if _open_wait.has(ci):
				# the cell was held at its coarser level while its children loaded
				open_stalls.append(_now - float(_open_wait[ci]))
				_open_wait.erase(ci)
			_open[ci] = true
			out.append_array(tmp)
			if self_u >= 0 and _lod_keep.has(self_u):
				# step 1 round 19 preview: the cell's LOD entities past their childLodDist
				_want(self_u, d)
				if _is_ready(self_u):
					out.append(self_u)
			# keep warm: it comes back when the camera leaves. Levels 2+ always (post step 1
			# round 26, headset drive 2026-10-13 at 0:44: an open level-2 / 3 cell deep around
			# the camera could drop its own SLOD mesh after unload_after, so where a level-1
			# child had not loaded yet nothing was drawn: the ground missing, sky showing;
			# the coarse fallback must stay resident while its children stream)
			if self_u >= 0 and (lv >= 2 or dl > r * 0.75):
				_want(self_u, d + 50.0)
			return true
		# children still loading: the cell itself stays
		if not _open_wait.has(ci):
			_open_wait[ci] = _now
	else:
		_open.erase(ci)
		_open_wait.erase(ci)
		if openable and dl < r * prefetch:
			_prefetch_children(ci, cam)
	if self_u < 0:
		return true
	_want(self_u, d)
	if _is_ready(self_u):
		out.append(self_u)
		_timed(c_tm_off, c_tm_u, c_tm_m, ci, d, out)
		return true
	return false

func _timed(off: PackedInt32Array, tu: PackedInt32Array, tmask: PackedInt32Array, i: int, d: float, out: Array) -> void:
	var a := off[i]
	var b := off[i + 1]
	if a == b:
		return
	var hb := int(floor(hour)) % 24
	for k in range(a, b):
		if (tmask[k] >> hb) & 1:
			_want(tu[k], d + 5.0)
			if _is_ready(tu[k]):
				out.append(tu[k])

func _prefetch_children(ci: int, cam: Vector3) -> void:
	if int(c_level[ci]) == 1:
		for k in range(c_sub_off[ci], c_sub_off[ci + 1]):
			var si := c_sub[k]
			var d := _dist(cam, s_aabb, si)
			var u := s_var[si * _nv + _variant_for(si, _dist(cam, s_lbox, si))]
			if u >= 0:
				_want(u, d + 25.0)
			if s_core[si] >= 0:
				_want(s_core[si], d + 25.0)
	else:
		for k in range(c_ch_off[ci], c_ch_off[ci + 1]):
			var ch := c_ch[k]
			if c_self[ch] >= 0:
				_want(c_self[ch], _dist(cam, c_aabb, ch) + 25.0)

func _build_lod_boxes() -> void:
	_lbox_base = {}   # (the boxes are built again: none is grown, _room_cell_boxes)
	_key_cells_n = -1
	_sbox_base = {}
	_build_lod_boxes_grid()
	# step 1 round 19 packs: a sub-chunk's variant follows its placements' positions
	# (the pack picks each entity's drawable LOD for that box: build_quest_pack plan)
	if s_pbox.size() != s_aabb.size() or s_aabb.is_empty():
		return
	s_lbox = s_lbox.duplicate()   # (never write into s_aabb)
	for si in s_pbox.size() / 6:
		var b := si * 6
		if not is_nan(s_pbox[b]):
			for k in 6:
				s_lbox[b + k] = s_pbox[b + k]

func _build_lod_boxes_grid() -> void:
	if not lod_by_position or s_aabb.is_empty() or not man.has("grids"):
		s_lbox = s_aabb
		c_lbox = c_aabb
		return
	var g := float(man["grids"]["0"])
	var ns := s_aabb.size() / 6
	s_lbox = PackedFloat32Array()
	s_lbox.resize(ns * 6)
	for si in ns:
		var b := si * 6
		if is_nan(s_aabb[b]):
			s_lbox[b] = NAN
			continue
		# GTA grid (x, y) -> Godot x in [gx, gx + 1] * g, z in [-(gy + 1), -gy] * g;
		# the height range stays the drawn one
		var gx := float(s_grid[si * 2])
		var gy := float(s_grid[si * 2 + 1])
		s_lbox[b] = gx * g
		s_lbox[b + 1] = s_aabb[b + 1]
		s_lbox[b + 2] = -(gy + 1.0) * g
		s_lbox[b + 3] = (gx + 1.0) * g
		s_lbox[b + 4] = s_aabb[b + 4]
		s_lbox[b + 5] = -gy * g
	# level-1 cells: the union of their sub-chunks' position boxes
	c_lbox = c_aabb.duplicate()
	for ci in c_level.size():
		if int(c_level[ci]) != 1 or c_sub_off[ci] == c_sub_off[ci + 1]:
			continue
		var lo := Vector3.INF
		var hi := -Vector3.INF
		for k in range(c_sub_off[ci], c_sub_off[ci + 1]):
			var b := c_sub[k] * 6
			if is_nan(s_lbox[b]):
				continue
			lo = lo.min(Vector3(s_lbox[b], s_lbox[b + 1], s_lbox[b + 2]))
			hi = hi.max(Vector3(s_lbox[b + 3], s_lbox[b + 4], s_lbox[b + 5]))
		if lo.x == INF:
			continue
		var cb := ci * 6
		for i in 3:
			c_lbox[cb + i] = lo[i]
			c_lbox[cb + 3 + i] = hi[i]

func _variant_for(si: int, d: float) -> int:
	var vi := 0
	for k in variants.size():
		if d >= float(variants[k]) * hd_scale:
			vi = k
	# hysteresis: keep the shown variant within 3 m of its boundary
	if _sub_vi.has(si):
		var cur: int = _sub_vi[si]
		if cur != vi:
			var b := float(variants[maxi(cur, vi)]) * hd_scale
			if absf(d - b) < 3.0:
				vi = cur
	return vi

## An HD sub-chunk = its core (entities drawn the same at every distance) +
## the delta of the variant for this distance (what differs: drawable LODs,
## props past their lodDist).
func _sub(si: int, cam: Vector3, out: Array) -> bool:
	var d := _dist(cam, s_aabb, si)
	var core := s_core[si]
	if core >= 0:
		_want(core, d)
		if not _is_ready(core):
			return false
	var vi := _variant_for(si, _dist(cam, s_lbox, si))
	var u := s_var[si * _nv + vi]
	var shown := -1
	var ok := false
	if u < 0 or _is_ready(u):
		shown = u
		_sub_vi[si] = vi
		ok = true
	else:
		_want(u, d)
		# the wanted delta is loading: keep the one shown so far
		if _sub_vi.has(si):
			var cur := s_var[si * _nv + int(_sub_vi[si])]
			if cur < 0 or _is_ready(cur):
				shown = cur
				ok = true
	if u >= 0:
		_want(u, d)
	if not ok:
		return false
	if shown >= 0:
		_want(shown, d)
		out.append(shown)
	if core >= 0:
		out.append(core)
	_timed(s_tm_off, s_tm_u, s_tm_m, si, d, out)
	if s_es_off.size() > si + 1:
		for k in range(s_es_off[si], s_es_off[si + 1]):
			var key: String = es_keys[s_es_k[k]]
			var on: bool = es_active.get(key, false)
			if on or (_room_iid.has(key) and _room_near.has(_room_iid[key])):
				_want(s_es_u[k], d + 2.0)
				if on and _is_ready(s_es_u[k]):
					out.append(s_es_u[k])
	return true

## Speed round (11-10), measurement (quest_bench turns it on): how far behind the streamer falls. `want_lag`: per unit
## that became READY, [seconds from the first update that wanted it while it was not requested yet (the request
## itself when the cap let it through at once) to READY, 1 for a cell's own LOD / SLOD mesh else 0 for HD]; the
## backlog: wanted units the in-flight cap left unrequested at an update (max, sum, updates).
static var lag_stats := false
var want_lag: Array = []
var backlog_max := 0
var backlog_sum := 0
var backlog_n := 0
var _want_t := {}

func _note_lag(u: int) -> void:
	var st: Dictionary = _st[u]
	var t0: float = float(_want_t[u][0]) if _want_t.has(u) else float(st.get("t_req", 0)) / 1e6
	_want_t.erase(u)
	if want_lag.size() < STATS_MAX:
		want_lag.append([_now - t0, 1 if u_id[u].begins_with("c") else 0])
	if _want_t.size() > 20000:
		_want_t.clear()

## Memory round 3 (10-31): units requested again within RELOAD_S of their unload (load churn; the drive's report)
const RELOAD_S := 10.0
var reloads_n := 0
var reloads_by := {}   ## "kind <time since the unload>" -> reloads
var _freed_at := {}

func _note_reload(u: int) -> void:
	var t = _freed_at.get(u)
	if t != null and _now - float(t) < RELOAD_S:
		reloads_n += 1
		var k := "group" if u >= u_id.size() else ("lod cell" if u_id[u].begins_with("c") else "hd")
		var b := "<1s" if _now - float(t) < 1.0 else ("<3s" if _now - float(t) < 3.0 else "<10s")
		reloads_by[k + " " + b] = int(reloads_by.get(k + " " + b, 0)) + 1

func _note_freed(u: int) -> void:
	if _freed_at.size() > 20000:
		_freed_at.clear()
	_freed_at[u] = _now

func _request(u: int) -> void:
	_note_reload(u)
	var g := _group_of(u)
	if g >= 0:
		_request_member(u, g)
		return
	var path := _res(u)
	var err := LoaderWatch.request(path, "", false, ResourceLoader.CACHE_MODE_REUSE)
	if err != OK:
		push_error("streamer: cannot request %s (%d)" % [path, err])
		_st[u] = {"state": FAILED, "node": null, "used": _now}
		return
	_st[u] = {"state": LOADING, "node": null, "t_req": Time.get_ticks_usec(), "used": _now}
	_inflight[u] = true

## Measurement (perf round 2): QC_LOAD_DELAY_MS=<ms> holds every finished unit load that long after its
## request, an emulation of the headset's slower reads on the desktop proxy (how late HD arrives at speed)
var _load_delay_us := int(OS.get_environment("QC_LOAD_DELAY_MS")) * 1000 if OS.has_environment("QC_LOAD_DELAY_MS") else 0

func _poll() -> void:
	var done := []
	for u in _inflight:
		var path := _res(u)
		var s := ResourceLoader.load_threaded_get_status(path)
		if s == ResourceLoader.THREAD_LOAD_LOADED:
			if _load_delay_us > 0 and Time.get_ticks_usec() - int(_st[u]["t_req"]) < _load_delay_us:
				continue
			done.append(u)
		elif s == ResourceLoader.THREAD_LOAD_FAILED or s == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
			push_error("streamer: failed to load " + path)
			_st[u]["state"] = FAILED
			done.append(u)
	for u in done:
		_inflight.erase(u)
		if _st[u]["state"] == LOADING:
			_ready_queue.append(u)
		elif u >= n_base and g_members.has(u):
			_group_landed(u)
	# hand loaded meshes to the scene, a few per frame
	if not show_budget:
		var n := 0
		while not _ready_queue.is_empty() and n < max_new_per_frame:
			var u: int = _ready_queue.pop_front()
			n += 1
			if not _st.has(u):
				continue
			var rec := _show_begin(u, false)
			var tpc := Time.get_ticks_usec()
			_show_pieces(rec, 0)
			var tad := Time.get_ticks_usec()
			FrameProbe.add("streamer.pieces", tad - tpc)
			add_child(rec["mi"])
			FrameProbe.add("streamer.add", Time.get_ticks_usec() - tad)
			_show_end(rec)
		return
	# speed round (11-10): under the frame's budget (_frame_left_us), one step at least; a unit in pieces over frames
	var first := true
	var steps := 0
	while steps < SHOW_STEPS_MAX and (first or _frame_left_us() > 0):
		if _show_rec.is_empty():
			if _ready_queue.is_empty():
				break
			var u: int = _ready_queue.pop_front()
			if not _st.has(u):
				continue
			_show_rec = _show_begin(u, true)
		elif not _st.has(_show_rec["u"]):
			# dropped while its pieces were being made (a fast travel, a region switch)
			RenderFree.free_node(_show_rec["mi"])
			_show_rec = {}
			continue
		first = false
		steps += 1
		var tpc := Time.get_ticks_usec()
		var finished := _show_pieces(_show_rec, tpc + maxi(_frame_left_us(), show_pieces_min_us))
		FrameProbe.add("streamer.pieces", Time.get_ticks_usec() - tpc)
		if finished:
			_show_end(_show_rec)
			_show_rec = {}
	if steps > 0:
		show_steps_n += steps
		show_frames_n += 1
		show_us_max = maxi(show_us_max, Time.get_ticks_usec() - _frame_t0)

## Speed round (11-10): a strict budget for the main thread's part of streaming. Each frame the streamer frees queued
## nodes (_free_some), puts loaded collision parts on their bodies (_make_bodies) and hands loaded units to the scene
## (_poll: the instance, its pieces, the node add), each under a limit of its own until now (1.5 ms, 4 ms / 6 parts,
## 4 units whatever they cost: a unit baked in pieces is up to dozens of instances): at speed the three fell in the
## same frames (the 11-09 play log's streamer 8-10 ms frames). Now they share one budget, STREAM_BUDGET_US a frame:
## collision first (COL_PARTS_FRAME parts at most: each is a BVH build in the next physics step; COL_PARTS_HELD while
## a car or the rig waits on collision), then units (a unit in pieces is made over frames: its instance enters the
## tree hidden, its pieces follow a few a frame, and it counts as loaded with its last piece; the same nodes in the
## same order), then frees with what is left (FREE_MIN_US at least; the old 1.5 ms under memory pressure or with a
## long queue). One step of each always runs, so nothing starves; what does not fit waits a frame.
## QC_OLD_STREAM_BUDGET=1: the three limits of their own, whole units, as before.
static var show_budget := OS.get_environment("QC_OLD_STREAM_BUDGET") != "1"
const STREAM_BUDGET_US := 2000
## behind a loading screen (FrameProbe.world_is_in() false) the frame time does not show: what the old limits allowed
const STREAM_BUDGET_LOADING_US := 8000
var _frame_budget_us := STREAM_BUDGET_US
var _in_play := true
const SHOW_BACKLOG := 4
const SHOW_BACKLOG_US := 500
const SHOW_STEPS_MAX := 16
var show_pieces_min_us := 300   ## a hand-over step makes pieces for this long at least (a test sets 0: one piece)
const COL_PARTS_FRAME := 2
const COL_PARTS_HELD := 6
const COL_REQS_UPDATE := 4
const FREE_MIN_US := 300
const FREE_Q_LONG := 256
var _frame_t0 := 0
var _show_rec := {}    ## the unit being handed over: {u, mi, mesh, meshes, boxes, k, tg}
## (stats) hand-over steps, frames with one, the streamer's worst frame part (free + bodies + hand-over, usec)
var show_steps_n := 0
var show_frames_n := 0
var show_us_max := 0

func _frame_left_us() -> int:
	return _frame_budget_us - (Time.get_ticks_usec() - _frame_t0)

## A loaded unit's instance (hidden), set up as its record; `add_now`: into the tree before its pieces.
func _show_begin(u: int, add_now: bool) -> Dictionary:
	var tg := Time.get_ticks_usec()
	var mesh: Mesh = ResourceLoader.load_threaded_get(_res(u))
	FrameProbe.add("streamer.get", Time.get_ticks_usec() - tg)
	if _decal_bias >= 0.0 and mesh != null:
		_set_decal_bias(mesh)
	# playtest 11-07: the ferris wheel's LED vertices get their UV-animation mark the pack lacks (QuestUvAnimMarks)
	if mesh != null:
		# (GPU and jet round 11-12: with the unit's own bounds, so only the units around the wheel are read back)
		var ub := AABB()
		if u * 6 + 5 < u_aabb.size() and not is_nan(u_aabb[u * 6]):
			var ulo := Vector3(u_aabb[u * 6], u_aabb[u * 6 + 1], u_aabb[u * 6 + 2])
			ub = AABB(ulo, Vector3(u_aabb[u * 6 + 3], u_aabb[u * 6 + 4], u_aabb[u * 6 + 5]) - ulo)
		var tuv := Time.get_ticks_usec()
		UV_MARKS.apply(mesh, ub, _res(u))
		FrameProbe.add("streamer.uv_marks", Time.get_ticks_usec() - tuv)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	_hide_bare_surfaces(mi, u)
	mi.name = u_id[u]
	mi.visible = false
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if u_shadow[u] else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	# perf round 1: cull by the unit's own bounds. The bake pads every surface with two vertices at the
	# corners of its position grid (quest_bake._pad, row 31: 65535 q = a 256 m cube for HD units, 512 m+
	# for LOD units), so Godot's own AABB was that cube: units behind the camera or beside the view were
	# drawn (Legion on Low: 153 units "in view", 0.87 M triangles)
	if cull_by_bounds and not is_nan(u_aabb[u * 6]):
		var lo := Vector3(u_aabb[u * 6], u_aabb[u * 6 + 1], u_aabb[u * 6 + 2])
		var hi := Vector3(u_aabb[u * 6 + 3], u_aabb[u * 6 + 4], u_aabb[u * 6 + 5])
		mi.custom_aabb = AABB(lo, hi - lo).grow(CULL_MARGIN)
	# step 1 round 25: cell selves (LOD / SLOD units) flag their surfaces: quest_cutout lights their
	# tree cards (trees_lod*) with the world's up normal
	_unit_params(mi, u)
	if _room_units.has(u):
		mi.layers = 1 | ROOM_LAYER
	if u >= n_base and g_members.has(u):
		_setup_group_node(mi, u)
	FrameProbe.add("streamer.node", Time.get_ticks_usec() - tg)
	var rec := {"u": u, "mi": mi, "mesh": mesh, "meshes": [], "boxes": [], "k": 0}
	if mesh != null and mesh.has_meta(UnitPieces.META_MESHES):
		rec["meshes"] = mesh.get_meta(UnitPieces.META_MESHES)
		rec["boxes"] = mesh.get_meta(UnitPieces.META_AABBS, [])
	if add_now:
		var tad := Time.get_ticks_usec()
		add_child(mi)
		FrameProbe.add("streamer.add", Time.get_ticks_usec() - tad)
	return rec

## The record's next pieces until `deadline_us` (0: all of them; one at least); true once every piece is in.
func _show_pieces(rec: Dictionary, deadline_us: int) -> bool:
	var meshes: Array = rec["meshes"]
	var k: int = rec["k"]
	var first := true
	while k < meshes.size() and (first or deadline_us <= 0 or Time.get_ticks_usec() < deadline_us):
		_add_piece(rec["mi"], meshes, rec["boxes"], k)
		k += 1
		first = false
	rec["k"] = k
	return k >= meshes.size()

## The unit is in: READY, its pages counted, the next update told.
func _show_end(rec: Dictionary) -> void:
	var u: int = rec["u"]
	var mi: MeshInstance3D = rec["mi"]
	var mesh: Mesh = rec["mesh"]
	# stability round 15: in play, a surface signature the warm-up did not draw names this unit for the next
	# session's warm-up (behind a loading screen: drawn there, so covered)
	var tw := Time.get_ticks_usec()
	if FrameProbe.world_is_in():
		WarmList.note(_res(u), mesh, u_shadow[u] != 0, u_id[u].begins_with("c"))
	else:
		WarmList.covered(mesh, u_shadow[u] != 0)
	FrameProbe.add("streamer.warm_list", Time.get_ticks_usec() - tw)
	var st: Dictionary = _st[u]
	st["node"] = mi
	st["state"] = READY
	for k in range(u_pg_off[u], u_pg_off[u + 1]):
		var pg := u_pg[k]
		if not _page_refs.has(pg):
			_tex_mb += _page_mb(pg)
		_page_refs[pg] = int(_page_refs.get(pg, 0)) + 1
	var ms := (Time.get_ticks_usec() - int(st["t_req"])) / 1000.0
	st["ms"] = ms
	load_ms.append(ms)
	var kind := _kind(u)
	if not load_ms_by_kind.has(kind):
		load_ms_by_kind[kind] = []
	load_ms_by_kind[kind].append(ms)
	loads_total += 1
	if lag_stats:
		_note_lag(u)
	if landed_wait and (landed_wait_always or FrameProbe.world_is_in()):
		_landed = true   # (picked up by the next regular update: perf round 72 on High (12))
		dirty_by["landed (waits)"] = int(dirty_by.get("landed (waits)", 0)) + 1
	else:
		_dirty = true
		dirty_by["_poll"] = int(dirty_by.get("_poll", 0)) + 1
	unit_loaded.emit(u_id[u], ms)
	if u >= n_base and g_members.has(u):
		_group_landed(u)

## Frame-rate round 2: a unit baked in pieces (UnitPieces: a cell's own LOD / SLOD meshes cut on the ground plane)
## gets one child instance per piece, culled by the piece's own bounds; visibility, freeing and the unit's flags
## follow the unit's own instance (which keeps its uncut surfaces: blend).
## A loaded unit's instance shader parameters: step 1 round 25's LOD flag on cell selves; the fade codes of its LOD
## family models alone in the unit (Paleto shop-row hole, _load_fade_solo: drawn whole).
func _unit_params(mi: GeometryInstance3D, u: int) -> void:
	if u_id[u].begins_with("c"):
		mi.set_instance_shader_parameter("gta_lod_unit", 1.0)
	if _fade_solo.has(u):
		mi.set_instance_shader_parameter(&"qc_fade_solo", _fade_solo[u][0])
		if _fade_solo[u][1] != Vector4.ZERO:
			mi.set_instance_shader_parameter(&"qc_fade_solo2", _fade_solo[u][1])

const UnitPieces := preload("res://scripts/world/unit_pieces.gd")
static var pieces_made := 0
## the unit's instance shader parameters its pieces take over (set by _unit_params before the pieces are made)
const PIECE_PARAMS: Array[StringName] = [&"qc_fade_solo", &"qc_fade_solo2"]
## (`--pieces-fade`: the pieces take them; off by default, a visible change for the user to decide)
static var pieces_fade := "--pieces-fade" in OS.get_cmdline_user_args() + LaunchGuard.file_args()

func _add_piece(mi: MeshInstance3D, meshes: Array, boxes: Array, k: int) -> void:
	var p := MeshInstance3D.new()
	p.mesh = meshes[k]
	p.cast_shadow = mi.cast_shadow
	p.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	p.layers = mi.layers
	if cull_by_bounds and k < boxes.size():
		p.custom_aabb = (boxes[k] as AABB).grow(CULL_MARGIN)
	if String(mi.name).begins_with("c"):
		p.set_instance_shader_parameter("gta_lod_unit", 1.0)
	# GPU vertex round (11-04): the unit's family fade codes (_unit_params, fade_solo.json) on its pieces too; the
	# pieces draw those families with the codes off. It changes pixels (High Grove), so it waits for the user:
	# off unless `--pieces-fade` (args file too)
	if pieces_fade:
		for nm: StringName in PIECE_PARAMS:
			var v = mi.get_instance_shader_parameter(nm)
			if v != null:
				p.set_instance_shader_parameter(nm, v)
	_hide_bare_surfaces(p, -1)
	mi.add_child(p)
	pieces_made += 1

## Stability round 7 (the 10-19 headset video's white hillsides on Route 68, 5:54-6:00): some HD variant units of
## the pack carry a surface with no material at all (s4485d7 surface 2 by the Bolingbroke bend: the coarsest
## variant, which the normal / high presets' hd scale 0.4-0.5 show from ~30 m), and Godot draws such a surface with
## its default material: flat white. A surface without a material is drawn with BARE_MAT, which places every
## vertex outside the clip volume (nothing rasterised: the terrain under it shows, as on the high preset where a
## finer variant is in at that distance). The pack's variants should carry the material (converter: lead).
## QC_BARE_SURFACES=1 draws them as before (white).
static var bare_surfaces := 0
static var _bare_mat: ShaderMaterial
var _bare_logged := 0
var _show_bare := OS.get_environment("QC_BARE_SURFACES") == "1"

func _hide_bare_surfaces(mi: MeshInstance3D, u: int) -> void:
	if _show_bare or mi.mesh == null:
		return
	for s in mi.mesh.get_surface_count():
		if mi.mesh.surface_get_material(s) != null:
			continue
		if _bare_mat == null:
			var sh := Shader.new()
			sh.code = "shader_type spatial;\nrender_mode unshaded, depth_draw_never, shadows_disabled;\n" \
				+ "void vertex() { POSITION = vec4(2.0, 2.0, 2.0, 1.0); }\nvoid fragment() { discard; }\n"
			_bare_mat = ShaderMaterial.new()
			_bare_mat.shader = sh
		mi.set_surface_override_material(s, _bare_mat)
		bare_surfaces += 1
		if _bare_logged < 20:
			_bare_logged += 1
			print("[streamer] unit %s surface %d (%s) has no material: not drawn (was white)" % [u_id[u] if u >= 0 and u < u_id.size() else String(mi.name), s, (mi.mesh as ArrayMesh).surface_get_name(s) if mi.mesh is ArrayMesh else ""])

## Desktop calibration (step 1 round 17): QC_DECAL_BIAS=<x> sets quest_blend's
## decal_depth_bias on every loaded blend material (its pull grows with the
## squared distance: 2e-5 at near 0.05 is ~0.4 m at 30 m, ~2 m at 75 m).
var _decal_bias := -1.0 if OS.has_feature("template") or not OS.has_environment("QC_DECAL_BIAS") else float(OS.get_environment("QC_DECAL_BIAS"))
var _decal_mats := {}

func _set_decal_bias(mesh: Mesh) -> void:
	for s in mesh.get_surface_count():
		var m := mesh.surface_get_material(s) as ShaderMaterial
		if m == null or _decal_mats.has(m.get_instance_id()) or m.shader == null or not m.shader.resource_path.ends_with("quest_blend.gdshader"):
			continue
		m.set_shader_parameter("decal_depth_bias", _decal_bias)
		_decal_mats[m.get_instance_id()] = true

## Interior entity sets (ACTIVATE_INTERIOR_ENTITY_SET / DEACTIVATE_...):
## `interior` = the MLO's name (v_carshowroom) or joaat, `set_name` = the
## set's name (csr_beforeMission) or joaat. Returns false when the pack has
## no such set. Takes effect at the next update.
func set_entity_set(interior, set_name, on: bool) -> bool:
	var ih: String = interior.to_lower() if interior is String else ""
	var sh: int = hash_name(set_name)
	var key_tail := "%08x" % sh
	var found := false
	for k in es_keys:
		var parts := k.split(":")
		if parts.size() == 2 and parts[1] == key_tail and (ih == "" or parts[0] == ih or ("%08x" % hash_name(parts[0])) == ("%08x" % hash_name(interior))):
			es_active[k] = on
			found = true
	_dirty = true
	dirty_by["set_entity_set"] = int(dirty_by.get("set_entity_set", 0)) + 1
	# story-state interiors (10-30): the story layers' streamer carries the interiors whose instance ymap is a
	# building state (Trevor's trailer, the showroom ...); every call reaches it too, and it gets the calls made
	# before it was linked (link_story)
	_es_calls["%s|%s" % [str(interior).to_lower(), str(set_name).to_lower()]] = [interior, set_name, on]
	if linked != null and is_instance_valid(linked) and linked.has_entity_set(interior, set_name):
		# (MapState records the story interiors' sets: free roam holds the story's, a held one keeps its state)
		var eff: bool = MapState.entity_set(String(interior), set_name, on) if interior is String else on
		linked.set_entity_set(interior, set_name, eff)
		found = true
	return found

## Whether this pack carries an entity set of that interior (names or joaats, as set_entity_set).
func has_entity_set(interior, set_name) -> bool:
	var ih: String = interior.to_lower() if interior is String else ""
	var key_tail := "%08x" % hash_name(set_name)
	for k in es_keys:
		var parts := k.split(":")
		if parts.size() == 2 and parts[1] == key_tail and (ih == "" or parts[0] == ih or ("%08x" % hash_name(parts[0])) == ("%08x" % hash_name(interior))):
			return true
	return false

func is_entity_set_active(interior, set_name) -> bool:
	var key_tail := "%08x" % hash_name(set_name)
	for k in es_keys:
		var parts := k.split(":")
		if parts.size() == 2 and parts[1] == key_tail and (not interior is String or parts[0] == interior.to_lower()):
			return bool(es_active.get(k, false))
	if linked != null and is_instance_valid(linked):
		return linked.is_entity_set_active(interior, set_name)
	return false

## -- story-state interiors (10-30, user OK; FORMATS "Story-state interiors") -----------------------------------
## The island's streamer answers for the story layers' interiors too: entity-set calls reach `linked` (the story
## layers' streamer, which draws them), and the interior queries (GET_INTERIOR_AT_COORDS, the tracked room, indoor
## occlusion, room lights) see `extra_interiors`: the linked pack's interiors.json entries whose layer is on now.
var linked: Node3D = null
var extra_interiors: Array = []
var _es_calls := {}   # "interior|set" -> [interior, set, on]: every entity-set call, replayed to a streamer linked later

## StoryLayers: links the story layers' streamer (the entity sets set so far are applied to it).
func link_story(st: Node3D) -> void:
	linked = st
	if st == null:
		return
	for k in _es_calls:
		var c: Array = _es_calls[k]
		if st.has_entity_set(c[0], c[1]):
			st.set_entity_set(c[0], c[1], MapState.entity_set(String(c[0]), c[1], c[2]) if c[0] is String else c[2])

## StoryLayers: the story interiors shown now (their layer on). The tracked room is dropped when its entry goes.
func set_extra_interiors(entries: Array) -> void:
	extra_interiors = entries
	if not _trk_e.is_empty() and not interiors().has(_trk_e) and not entries.has(_trk_e):
		# (the camera inside the trailer while it swaps: the next call finds the new state's room by its box, as
		# after a jump, not only once a portal is crossed)
		_trk_e = {}
		_trk_frame = -1
		_trk_prev = Vector3.INF

## This pack's interiors and the story interiors shown now: what every interior query answers from.
func all_interiors() -> Array:
	return interiors() if extra_interiors.is_empty() else interiors() + extra_interiors

## The MLO names this pack and the linked one carry (on or off): quest_interiors loads no prototype copy of them.
func pack_interior_names() -> Dictionary:
	var out := {}
	for e in interiors():
		out[String(e.get("name", "")).to_lower()] = true
	if linked != null and is_instance_valid(linked):
		for e in linked.interiors():
			out[String(e.get("name", "")).to_lower()] = true
	return out

## Interiors built into the region's pack (<root>/interiors.json, written by
## converter/build_quest_pack.py interior_index; FORMATS.md "Interior index"):
## per placed instance name, id, xf (instance transform), aabb, centre,
## radius, rooms (local GTA box, Godot aabb, timecycle names), tc_modifiers,
## entity_sets (keys as set_entity_set), lights. Loaded on first use, per region.
var _interiors: Array = []
var _interiors_root := ""

func interiors() -> Array:
	if _interiors_root != root:
		_interiors_root = root
		_interiors = []
		var f := FileAccess.open(root + "/interiors.json", FileAccess.READ)
		if f:
			var d = JSON.parse_string(f.get_as_text())
			if d is Dictionary:
				_interiors = d.get("interiors", [])
				for e in _interiors:
					var x: Array = e["xf"]
					var t := Transform3D(Basis(Vector3(x[0], x[1], x[2]), Vector3(x[3], x[4], x[5]), Vector3(x[6], x[7], x[8])), Vector3(x[9], x[10], x[11]))
					e["_inv"] = t.affine_inverse()
					var a: Array = e["aabb"]
					e["_aabb"] = AABB(Vector3(a[0][0], a[0][1], a[0][2]), Vector3(a[1][0] - a[0][0], a[1][1] - a[0][1], a[1][2] - a[0][2])).grow(0.5)
				# memory in play (11-11): the lights (88 % of the file, 25.7 MB / 395k allocations parsed) are kept packed
				# and decoded per interior when QuestInteriors asks (QC_OLD_INTERIOR_LIGHTS=1: as parsed)
				preload("res://scripts/world/interior_lights_pack.gd").pack(_interiors)
	return _interiors

## -- clock / weather ymap groups --------------------------------------------
## env round 34: the time archetypes merged into their units (build_quest_pack TIMED_MERGE, manifest "timed_masks"):
## bit i of the gta_timed_on global = mask i on at the game hour (the map shaders collapse the rest)
var timed_masks: Array = []
var _timed_hour := -1

static func timed_on_bits(masks: Array, h: int) -> int:
	var on := 0
	for i in mini(masks.size(), 31):
		if (int(masks[i]) >> (h % 24)) & 1:
			on |= 1 << i
	return on

func update_timed_on() -> void:
	var h := int(floor(hour)) % 24
	if h == _timed_hour:
		return
	_timed_hour = h
	if drives_globals:
		RenderingServer.global_shader_parameter_set("gta_timed_on", timed_on_bits(timed_masks, h))

## Ymaps the game streams only at some hours / in some weathers (the map
## manifests' CMapDataGroup: vb_36_evening 18-23 h in EXTRASUNNY / CLEAR /
## CLOUDS / SMOG ...): their entities are units keyed "%<ymap>", shown while
## `hour` and `weather_name` (set by QuestWorld) match.
var map_groups := {}         # "%<ymap>" -> {"hours": mask, "weathers": [names]}
var weather_name := ""       # the current weather type (QuestWorld: weather.cur)

func update_map_groups() -> void:
	var h := int(floor(hour)) % 24
	for k in map_groups:
		var g: Dictionary = map_groups[k]
		var mask := int(g.get("hours", 0))
		var ws: Array = g.get("weathers", [])
		es_active[k] = (mask == 0 or (mask >> h) & 1 == 1) and (ws.is_empty() or weather_name == "" or ws.has(weather_name))

## -- per-room interiors ------------------------------------------------------
## An interior's rooms are units of their own ("@<id>:<room>" among the
## entity-set keys). They load while the camera is within ROOM_LOAD_M of the
## interior and show while visible: the camera's room, and the rooms reached
## from it through the MLO's portals (CMloPortalDef), each portal within
## PORTAL_M of the camera (LIMBO_PORTAL_M for the exterior's portals: from
## outside, the rooms behind doors and windows close by). Independent of the
## view direction: a turn of the head never waits for a room.
const ROOM_LOAD_M := 60.0
const PORTAL_M := 45.0
const LIMBO_PORTAL_M := 30.0
const ROOM_DEPTH := 6
var _room_iid := {}     # room key -> interior id
## perf round 3: interior room units also carry render layer 17 (quest_interiors: an interior's own lights reach
## only them, the peds and the vehicles while the camera is outside the interior)
const ROOM_LAYER := 1 << 16
var _room_units := {}   # unit -> true
var _room_near := {}    # interior id -> true (its rooms load)
var rooms_visible := 0  # (stats)

## Perf round 72 on High (9): update_rooms visits only the interiors whose box (+ ROOM_LOAD_M) touches the camera's
## ROOMS_CELL square (a grid built once per interior list), and sets only the room keys of the interiors that can have
## one on (seen rooms, inside) plus the keys it set on the last time: every other key is already false (the first call
## sets every key, as before; nothing else writes room keys). The same keys end the update on and off as with the full
## loops over the island's 449 interiors and 950 room keys (~0.8 ms a call on the desktop, every update).
## QC_ROOMS_FAST=0: the full loops, as before.
static var rooms_fast := OS.get_environment("QC_ROOMS_FAST") != "0"
const ROOMS_CELL := 256.0
var _rooms_grid := {}             # Vector2i -> PackedInt32Array of interior indices (ascending)
var _rooms_grid_of: Array = []    # the interiors() list the grid was built for
var _iid_keys := {}               # interior id -> PackedStringArray of its room keys (in _room_iid order)
var _rooms_on := {}               # room keys set on by the last update
var _rooms_full_done := false

func _rooms_candidates(list: Array, cam: Vector3) -> Array:
	if not is_same(list, _rooms_grid_of):
		_rooms_grid_of = list
		_rooms_grid = {}
		for i in list.size():
			var bb: AABB = list[i]["_aabb"]
			for cx in range(floori((bb.position.x - ROOM_LOAD_M) / ROOMS_CELL), floori((bb.end.x + ROOM_LOAD_M) / ROOMS_CELL) + 1):
				for cz in range(floori((bb.position.z - ROOM_LOAD_M) / ROOMS_CELL), floori((bb.end.z + ROOM_LOAD_M) / ROOMS_CELL) + 1):
					var k := Vector2i(cx, cz)
					if not _rooms_grid.has(k):
						_rooms_grid[k] = PackedInt32Array()
					var a: PackedInt32Array = _rooms_grid[k]
					a.append(i)
					_rooms_grid[k] = a
		_iid_keys = {}
		for k in _room_iid:
			var iid: String = _room_iid[k]
			if not _iid_keys.has(iid):
				_iid_keys[iid] = PackedStringArray()
			var ks: PackedStringArray = _iid_keys[iid]
			ks.append(k)
			_iid_keys[iid] = ks
	var out := []
	for i in (_rooms_grid.get(Vector2i(floori(cam.x / ROOMS_CELL), floori(cam.z / ROOMS_CELL)), PackedInt32Array()) as PackedInt32Array):
		out.append(list[i])
	return out

func update_rooms(cam: Vector3) -> void:
	var vis := {}
	var near := {}
	# env round 29: interior-only entities ("^" keys, build_quest_pack.inside_key) show only from inside the interior
	var inside_ids := {}
	var fast := rooms_fast and _rooms_full_done
	for e in (_rooms_candidates(interiors(), cam) if fast else interiors()):
		var bb: AABB = e["_aabb"]
		var q := cam.clamp(bb.position, bb.end)
		if q.distance_to(cam) > ROOM_LOAD_M:
			continue
		var iid: String = e["id"]
		near[iid] = true
		var seen_rooms := _visible_rooms(e, cam)
		for r in seen_rooms:
			vis["@%s:%d" % [iid, r]] = true
		# a room's view backdrop ("!" keys: scenery for its windows) only from inside it
		var inside := interior_room_at(e, cam)
		if inside > 0:
			vis["@%s:%d!" % [iid, inside]] = true
			inside_ids[iid] = true
			if not OLD_ROOM_LINKS:
				# (tunnel see-through 11-11) from inside, the rooms of the interior that goes on behind a shared opening
				for ln in (_room_links().get(iid, []) as Array):
					if seen_rooms.has(ln[0]):
						vis["@%s:%d" % [ln[1], ln[2]]] = true
						near[ln[1]] = true
						room_links_on += 1
	_room_near = near
	# stability round 14 (the 10-21 playtest, video 9:56: the Route 68 discount store, v_clotheslo#4, see-through from
	# the street: its shell v_51_v_clotheslo and nearly every prop carry flag bits 29 + 24, so with round 29's rule only
	# the few props without them showed from outside, and the landscape through its windows). Bits 29 + 24 are on
	# most MLO entities (shops' shells, shelves, doors), which the game draws through the exterior portals: the
	# interior-only units of a room seen through a portal from outside show with the room (the limbo shell with any
	# room). Only the interiors where round 29 found the view-from-inside dressing (STRICT_INSIDE_ONLY: Franklin's
	# window card and frames poking through the exterior walls) keep them for the inside.
	var vis_ids := {}
	for k in vis:
		vis_ids[String(k).substr(1, String(k).rfind(":") - 1)] = true
	if fast:
		# a key is on only through vis (its interior in vis_ids) or as an inside "^" key (inside_ids): the keys of those
		# interiors, with the same rule as below; the keys on last time and not now go off
		var now_on := {}
		for ids in [vis_ids, inside_ids]:
			for iid in ids:
				for k in (_iid_keys.get(iid, PackedStringArray()) as PackedStringArray):
					if now_on.has(k):
						continue
					var on: bool = vis.has(k) or (k.ends_with("^") and inside_ids.has(iid))
					if not on and k.ends_with("^") and not inside_ids.has(iid) and vis_ids.has(iid) and not _strict_inside(iid):
						var rk := k.trim_suffix("^")
						on = vis.has(rk) or rk.ends_with(":0")
					es_active[k] = on
					if on:
						now_on[k] = true
		for k in _rooms_on:
			if not now_on.has(k):
				es_active[k] = false
		_rooms_on = now_on
		rooms_visible = now_on.size()
		return
	var n := 0
	_rooms_on = {}
	for k in _room_iid:
		# env round 33: the limbo ones (":0^") too, as the rooms' (v_franklins' shell v_57_franklin_int: walls, floors,
		# the hall skylight; round 30 kept them off)
		var iid: String = _room_iid[k]
		var on: bool = vis.has(k) or (String(k).ends_with("^") and inside_ids.has(iid))
		if not on and String(k).ends_with("^") and not inside_ids.has(iid) and vis_ids.has(iid) and not _strict_inside(iid):
			var rk := String(k).trim_suffix("^")
			on = vis.has(rk) or rk.ends_with(":0")
		es_active[k] = on
		if on:
			n += 1
			_rooms_on[k] = true
	rooms_visible = n
	_rooms_full_done = true

## -- Tunnel see-through (11-11; the play video of 11-11: driving into the Zancudo road tunnels, ch1_roadsdint_tun2
## then _tun1, the hill and the tube were gone for 1.5 s and the sky, a bridge and trees showed) ------------------------
## (1) A room that is visible has its cells open. A room's entities are entity-set units of HD sub-chunks, and a
## sub-chunk is drawn only while its level-1 cell is open: with lod_by_position (every preset under High) that is
## within open_radius[1] (Normal: 45.5 m) of the 64 m grid squares holding the cell's entity POSITIONS. A road tunnel
## is one entity 175 m long placed at its middle: tun2's cell opened 25 m inside the south mouth (72 m from the
## square), and until then the cell's LOD mesh stood for the hill, which has no inside: from the tube the camera
## looked out through its back faces. Now, while a room key is on (update_rooms: the camera's room, the rooms through
## its portals, the rooms behind an exterior portal within LIMBO_PORTAL_M), the level-1 cells holding that key's units
## have their hand-over box (c_lbox) grown to the camera: they open (their HD loads; the LOD stays until it is in, as
## for every cell) and the room is drawn where update_rooms says it is seen. The boxes go back when the key goes off.
## c_lbox is read by the tree pass each time (GDScript and StreamerTree alike). QC_OLD_ROOM_CELLS=1: as before.
## (2) From inside an interior, the rooms of the interior that goes on behind a shared opening are visible: the two
## tunnels are two MLOs whose exterior portals are the same quad (tun2's north, tun1's south, at GTA (-2591, 3174)),
## and a room of another interior was only seen within LIMBO_PORTAL_M of its portal: from tun2 the far end showed
## the sky until 40 m before tun1 (the video's "hole" at 39 s). INFERRED: the game draws what its portals show at
## any distance. QC_OLD_ROOM_LINKS=1: as before.
static var OLD_ROOM_CELLS := OS.get_environment("QC_OLD_ROOM_CELLS") == "1"
static var OLD_ROOM_LINKS := OS.get_environment("QC_OLD_ROOM_LINKS") == "1"
const ROOM_LINK_M := 3.0      ## two exterior portals' centres this close are one opening
var _key_cells := {}          # room key -> PackedInt32Array of the level-1 cells holding its units
var _key_cells_n := -1
var _lbox_base := {}          # cell -> its c_lbox values while grown
var room_cells_open := 0      ## (stats) cells whose box is grown now
var room_links_on := 0        ## (stats) linked rooms set visible, summed over the updates
var _links := {}              # interior id -> [[its room, the other interior's id, that one's room]]
var _links_of: Array = []

func _room_key_cells() -> Dictionary:
	if _key_cells_n == s_es_k.size():
		return _key_cells
	_key_cells_n = s_es_k.size()
	_key_cells = {}
	for ci in c_level.size():
		if int(c_level[ci]) != 1:
			continue
		for k in range(c_sub_off[ci], c_sub_off[ci + 1]):
			var si := c_sub[k]
			if s_es_off.size() <= si + 1:
				continue
			for j in range(s_es_off[si], s_es_off[si + 1]):
				var key: String = es_keys[s_es_k[j]]
				if not key.begins_with("@"):
					continue
				var a: PackedInt32Array = _key_cells.get(key, PackedInt32Array())
				if not a.has(ci):
					a.append(ci)
					_key_cells[key] = a
	return _key_cells

## (after update_rooms) The hand-over boxes of the cells that hold a visible room's units reach the camera.
func _room_cell_boxes(cam: Vector3) -> void:
	if OLD_ROOM_CELLS:
		return
	var want := {}
	if not _rooms_on.is_empty():
		var kc := _room_key_cells()
		for k in _rooms_on:
			for ci in (kc.get(k, PackedInt32Array()) as PackedInt32Array):
				want[ci] = true
	for ci in _lbox_base.keys():
		var b: PackedFloat32Array = _lbox_base[ci]
		for i in 6:
			c_lbox[ci * 6 + i] = b[i]
		if not want.has(ci):
			_lbox_base.erase(ci)
	for ci in want:
		var cb: int = ci * 6
		if cb + 5 >= c_lbox.size() or is_nan(c_lbox[cb]):
			continue
		if not _lbox_base.has(ci):
			_lbox_base[ci] = c_lbox.slice(cb, cb + 6)
		for i in 3:
			c_lbox[cb + i] = minf(c_lbox[cb + i], cam[i])
			c_lbox[cb + 3 + i] = maxf(c_lbox[cb + 3 + i], cam[i])
	room_cells_open = _lbox_base.size()

## Release 0.1 (12-23): an interior's shell on the presets with hd_scale < 1. The shell (walls, floors, ceilings: a
## limbo entity, no room key) is drawn by the HD variants of its sub-chunk, and each variant leaves out the entities
## past their lodDist, counted from the sub-chunk's position box less the entity's own distance to that box: right at
## the pack's variant distances, but hd_scale brings the far variants nearer while an entity's place in the box stays.
## The prologue's bank stands 69 m from its sub-chunk's box (the LOD entity's place): at x0.30 (Normal) the variant
## for 150 m and beyond, which has no bank walls, was shown to a camera inside the bank (snow and sky for its floor and
## ceiling); v_policehub and v_ranch the same. While a room of an interior is on (update_rooms), the sub-chunks holding
## that interior's units take their variant by the pack's own distances (hd_scale 1): their box becomes a point at
## distance x hd_scale from the camera, which _variant_for and StreamerTree read as the unscaled distance. So do
## the sub-chunks of its shell (interiors.json "shell_subs"): 40 of the island's 648 shell pieces, in up to 55
## interiors, are in one without room units. The boxes go back when the rooms go off.
## QC_OLD_ROOM_SHELLS=1: as before.
static var OLD_ROOM_SHELLS := OS.get_environment("QC_OLD_ROOM_SHELLS") == "1"
var _iid_subs := {}           # interior id -> PackedInt32Array of the sub-chunks holding its room units
var _iid_subs_n := -1
var _sbox_base := {}          # sub-chunk -> its s_lbox values while moved
var room_subs_full := 0       ## (stats) sub-chunks taking their variant unscaled now

func _interior_subs() -> Dictionary:
	if _iid_subs_n == s_es_k.size():
		return _iid_subs
	_iid_subs_n = s_es_k.size()
	_iid_subs = {}
	for si in s_es_off.size() - 1:
		for j in range(s_es_off[si], s_es_off[si + 1]):
			var iid: String = _room_iid.get(es_keys[s_es_k[j]], "")
			if iid == "":
				continue
			var a: PackedInt32Array = _iid_subs.get(iid, PackedInt32Array())
			if not a.has(si):
				a.append(si)
				_iid_subs[iid] = a
	# the shell itself (interiors.json "shell_subs"): its limbo pieces are often in a sub-chunk without room units
	# (v_ranch's floor and ceiling: one 50 m away)
	for e in interiors():
		var id := str((e as Dictionary).get("id", ""))
		for x in (e as Dictionary).get("shell_subs", []):
			var si := int(x)
			var a: PackedInt32Array = _iid_subs.get(id, PackedInt32Array())
			if si >= 0 and si < s_es_off.size() - 1 and not a.has(si):
				a.append(si)
				_iid_subs[id] = a
	return _iid_subs

## (after update_rooms) The variant boxes of the sub-chunks of every interior with a visible room.
func _room_sub_boxes(cam: Vector3) -> void:
	# (without position boxes s_lbox may be s_aabb itself: never written)
	if OLD_ROOM_SHELLS or s_pbox.size() != s_aabb.size() or s_lbox.size() != s_aabb.size():
		return
	var want := {}
	if hd_scale < 1.0 and not _rooms_on.is_empty():
		var by_iid := _interior_subs()
		var done := {}
		for k in _rooms_on:
			var iid: String = _room_iid.get(k, "")
			if done.has(iid):
				continue
			done[iid] = true
			for si in (by_iid.get(iid, PackedInt32Array()) as PackedInt32Array):
				want[si] = true
	for si in _sbox_base.keys():
		var b: PackedFloat32Array = _sbox_base[si]
		for i in 6:
			s_lbox[si * 6 + i] = b[i]
		if not want.has(si):
			_sbox_base.erase(si)
	for si in want:
		var o: int = si * 6
		if is_nan(s_lbox[o]):
			continue
		if not _sbox_base.has(si):
			_sbox_base[si] = s_lbox.slice(o, o + 6)
		var x := cam.x + _dist(cam, s_lbox, si) * hd_scale
		for i in 2:
			s_lbox[o + i * 3] = x
			s_lbox[o + i * 3 + 1] = cam.y
			s_lbox[o + i * 3 + 2] = cam.z
	room_subs_full = _sbox_base.size()

## The interiors that go on behind a shared opening: for each interior id, [its room, the other's id, the other's room]
## for every pair of exterior portals (a room to limbo) of two interiors whose centres are within ROOM_LINK_M.
func _room_links() -> Dictionary:
	var list := interiors()
	if is_same(list, _links_of):
		return _links
	_links_of = list
	_links = {}
	var ext := []   # [interior index, room, world centre]
	for i in list.size():
		var e: Dictionary = list[i]
		var xf: Transform3D = (e["_inv"] as Transform3D).affine_inverse()
		for p in _portals_local(e):
			var room := int(p[1]) if int(p[0]) == 0 else (int(p[0]) if int(p[1]) == 0 else -1)
			if room <= 0:
				continue
			var g: Vector3 = p[2]
			ext.append([i, room, xf * Vector3(g.x, g.z, -g.y)])
	ext.sort_custom(func(a, b): return (a[2] as Vector3).x < (b[2] as Vector3).x)
	for a in ext.size():
		var pa: Vector3 = ext[a][2]
		for b in range(a + 1, ext.size()):
			var pb: Vector3 = ext[b][2]
			if pb.x - pa.x > ROOM_LINK_M:
				break
			if int(ext[a][0]) == int(ext[b][0]) or pa.distance_to(pb) > ROOM_LINK_M:
				continue
			var ia: String = list[int(ext[a][0])]["id"]
			var ib: String = list[int(ext[b][0])]["id"]
			if not _links.has(ia):
				_links[ia] = []
			if not _links.has(ib):
				_links[ib] = []
			(_links[ia] as Array).append([int(ext[a][1]), ib, int(ext[b][1])])
			(_links[ib] as Array).append([int(ext[b][1]), ia, int(ext[a][1])])
	return _links

## Interiors whose interior-only units stay for the inside (see update_rooms; INFERRED list: the one interior round
## 29 compared with the game from the street). QC_INSIDE_ONLY=all: every interior as before round 14.
const STRICT_INSIDE_ONLY := ["v_franklins"]
static var _inside_all := OS.get_environment("QC_INSIDE_ONLY") == "all"

static func _strict_inside(iid: String) -> bool:
	return _inside_all or STRICT_INSIDE_ONLY.has(iid.get_slice("#", 0))

func _portals_local(e: Dictionary) -> Array:
	if e.has("_portals"):
		return e["_portals"]
	var out := []
	for pt in e.get("portal_list", []):
		var c: Array = pt["corners"]
		var ctr := Vector3.ZERO
		for v in c:
			ctr += Vector3(v[0], v[1], v[2])
		ctr /= 4.0
		var rad := 0.0
		for v in c:
			rad = maxf(rad, ctr.distance_to(Vector3(v[0], v[1], v[2])))
		out.append([int(pt["from"]), int(pt["to"]), ctr, rad])
	e["_portals"] = out
	return out

func _visible_rooms(e: Dictionary, cam: Vector3) -> Array:
	var lp: Vector3 = e["_inv"] * cam
	var g := Vector3(lp.x, -lp.z, lp.y)   # camera, interior frame, GTA axes
	var start := interior_room_at(e, cam)
	if start < 0:
		start = 0   # outside: from the exterior (limbo)
	var seen := {start: 0}
	var queue := [start]
	var portals := _portals_local(e)
	while not queue.is_empty():
		var a: int = queue.pop_front()
		var depth: int = seen[a]
		if depth >= ROOM_DEPTH:
			continue
		for p in portals:
			var b := -1
			if p[0] == a:
				b = p[1]
			elif p[1] == a:
				b = p[0]
			if b < 0 or seen.has(b):
				continue
			var lim := LIMBO_PORTAL_M if a == 0 or b == 0 else PORTAL_M
			if (p[2] as Vector3).distance_to(g) - float(p[3]) > lim:
				continue
			seen[b] = depth + 1
			queue.append(b)
	var out := []
	for r in seen:
		if r != 0:
			out.append(r)
	return out

## The room of interior entry `e` that contains `p` (Godot world): its index
## in e["rooms"] (never limbo), or -1. Rooms are the MLO's boxes in the
## interior's frame (GTA axes), tested with `margin` metres of slack.
func interior_room_at(e: Dictionary, p: Vector3, margin := 0.25) -> int:
	var lp: Vector3 = e["_inv"] * p          # Godot axes, interior frame
	var g := Vector3(lp.x, -lp.z, lp.y)       # -> GTA axes
	var rooms: Array = e["rooms"]
	for i in rooms.size():
		var r: Dictionary = rooms[i]
		if r.get("limbo", false):
			continue
		var b: Array = r["box"]
		if g.x >= b[0][0] - margin and g.x <= b[1][0] + margin and g.y >= b[0][1] - margin and g.y <= b[1][1] + margin 				and g.z >= b[0][2] - margin and g.z <= b[1][2] + margin:
			return i
	return -1

## The interior whose rooms contain `p` (Godot world), {} when none: what
## GET_INTERIOR_AT_COORDS answers; quest_interiors.entry_at prefers it.
## The entry gets "room" (index into its rooms) for the caller's convenience.
func interior_entry_at(p: Vector3) -> Dictionary:
	var best := {}
	var best_v := INF
	for e in all_interiors():
		if not (e["_aabb"] as AABB).has_point(p):
			continue
		var ri := interior_room_at(e, p)
		if ri >= 0 and _room_volume(e, ri) < best_v:
			best_v = _room_volume(e, ri)
			e["room"] = ri
			best = e
	return best

## Interior round 1 (10-25): where room boxes of several interiors hold a point, the smallest room is the one
## the point is in. The metro tunnel v_31_tun_04's one room box is 176 x 189 x 21 m and reaches up through the
## dt1_05 car park above it: the car park's camera took the tunnel's new_tunnels_ditch modifier (first match).
func _room_volume(e: Dictionary, ri: int) -> float:
	var b: Array = e["rooms"][ri]["box"]
	return absf((float(b[1][0]) - float(b[0][0])) * (float(b[1][1]) - float(b[0][1])) * (float(b[1][2]) - float(b[0][2])))

## The interior room the camera is in by the game's rule: a room is entered and
## left through its portals, not by its box (post step 1 round 26, headset drive
## 2026-10-13 at 4:13-4:22: the road tunnels cs2_roadsb_tunnel_01-03 run
## diagonally through square room boxes of up to 127 x 127 m, so the road outside
## the tunnel mouths was "inside" and took the rooms' tunnel_orange modifier and
## interior light for seconds: "the colour tones change and then change back").
## While outside, the camera enters a room when its move since the last call
## crosses one of that room's portals (or after a jump of over TRACK_JUMP_M, a
## fast travel or spawn, by the box alone); inside, it follows the room boxes of
## that interior and leaves through a portal to the exterior or out of every box.
## Same answer shape as interior_entry_at; updated at most once per frame.
const TRACK_JUMP_M := 50.0
const TRACK_PORTAL_SLACK := 1.0   # m around a portal's quad
var _trk_e: Dictionary = {}
var _trk_prev := Vector3.INF
var _trk_frame := -1

## Env round 34: whether the pack carries this interior's limbo shell as an inside-only unit ("@<id>:0^", env round 33):
## its rooms are then lit on their real walls (QuestEnvironment INTERIOR_PRE_EXPOSURE_SHELL)
func has_inside_shell(iid: String) -> bool:
	return _room_iid.has("@%s:0^" % iid) or (linked != null and is_instance_valid(linked) and linked.has_inside_shell(iid))

func interior_tracked(p: Vector3) -> Dictionary:
	var f := Engine.get_process_frames()
	if f == _trk_frame:
		return _trk_e
	_trk_frame = f
	var prev := _trk_prev
	_trk_prev = p
	var jump := prev == Vector3.INF or prev.distance_to(p) > TRACK_JUMP_M
	if not _trk_e.is_empty():
		var e := _trk_e
		if (e["_aabb"] as AABB).grow(1.0).has_point(p):
			var ri := interior_room_at(e, p)
			if ri >= 0 and not _crossed_exterior_portal(e, prev, p):
				e["room"] = ri
				return e
		_trk_e = {}
	var best := {}
	var best_v := INF
	for e in all_interiors():
		if not (e["_aabb"] as AABB).grow(1.0).has_point(p):
			continue
		var ri := interior_room_at(e, p)
		if ri < 0:
			continue
		if (jump or _crossed_room_portal(e, ri, prev, p)) and _room_volume(e, ri) < best_v:
			best_v = _room_volume(e, ri)
			e["room"] = ri
			best = e
	_trk_e = best
	return best

## Whether the segment a -> b (Godot world) passes through a portal of room ri
## (interior frame, GTA axes; the quad with TRACK_PORTAL_SLACK m around it).
func _crossed_room_portal(e: Dictionary, ri: int, a: Vector3, b: Vector3) -> bool:
	for pt in e.get("portal_list", []):
		if int(pt["from"]) == ri or int(pt["to"]) == ri:
			if _seg_through_quad(e, pt["corners"], a, b):
				return true
	return false

func _crossed_exterior_portal(e: Dictionary, a: Vector3, b: Vector3) -> bool:
	for pt in e.get("portal_list", []):
		if int(pt["from"]) == 0 or int(pt["to"]) == 0:
			if _seg_through_quad(e, pt["corners"], a, b):
				return true
	return false

func _seg_through_quad(e: Dictionary, c: Array, a: Vector3, b: Vector3) -> bool:
	if a == Vector3.INF:
		return false
	var la: Vector3 = e["_inv"] * a
	var lb: Vector3 = e["_inv"] * b
	var ga := Vector3(la.x, -la.z, la.y)
	var gb := Vector3(lb.x, -lb.z, lb.y)
	var c0 := Vector3(c[0][0], c[0][1], c[0][2])
	var e2 := Vector3(c[1][0], c[1][1], c[1][2]) - c0   # height edge
	var e1 := Vector3(c[3][0], c[3][1], c[3][2]) - c0   # width edge
	var n := e1.cross(e2)
	if n.length_squared() < 1e-8:
		return false
	var d0 := n.dot(ga - c0)
	var d1 := n.dot(gb - c0)
	if (d0 > 0.0) == (d1 > 0.0):
		return false
	var x := ga + (gb - ga) * (d0 / (d0 - d1))
	var u := (x - c0).dot(e1) / e1.length_squared()
	var v := (x - c0).dot(e2) / e2.length_squared()
	var su := TRACK_PORTAL_SLACK / maxf(e1.length(), 0.01)
	var sv := TRACK_PORTAL_SLACK / maxf(e2.length(), 0.01)
	return u >= -su and u <= 1.0 + su and v >= -sv and v <= 1.0 + sv

## Map entities story cutscenes hide: kept by the pack as units of their own,
## keyed "~<archetype hex>@x,y,z" (GTA position) among the entity-set keys and
## shown by default. Hides (hidden = true) or shows again every such entity of
## `model_hash` within `radius` m of `pos` (GTA world); returns how many.
func hide_map_entity(model_hash: int, pos: Vector3, radius: float, hidden: bool) -> int:
	var head := "~%08x@" % (model_hash & 0xFFFFFFFF)
	var n := 0
	for k in es_keys:
		if not k.begins_with(head):
			continue
		var c := k.substr(head.length()).split(",")
		if c.size() == 3 and Vector3(float(c[0]), float(c[1]), float(c[2])).distance_to(pos) <= radius:
			es_active[k] = not hidden
			n += 1
	if n > 0:
		_dirty = true
		dirty_by["hide_map_entity"] = int(dirty_by.get("hide_map_entity", 0)) + 1
	return n

## GTA's joaat (case-insensitive) of a name; ints pass through (unsigned 32 bit).
static func hash_name(v) -> int:
	if v is int:
		return v & 0xFFFFFFFF
	var h := 0
	for c in String(v).to_lower().to_utf8_buffer():
		h = (h + c) & 0xFFFFFFFF
		h = (h + (h << 10)) & 0xFFFFFFFF
		h ^= h >> 6
	h = (h + (h << 3)) & 0xFFFFFFFF
	h ^= h >> 11
	h = (h + (h << 15)) & 0xFFFFFFFF
	return h

## Pending work around the camera (loads in flight or queued).
func busy() -> bool:
	if not _inflight.is_empty() or not _ready_queue.is_empty() or _landed or not _show_rec.is_empty():
		return true   # (_landed: a load landed since the last update; its wants are not known yet)
	for u in _want_list:
		var st = _st.get(u)
		if st == null or st["state"] == LOADING:
			return true
	return false

func memory_report() -> Dictionary:
	var geo := 0
	var tex := {}
	for u in _st:
		if _st[u]["state"] != READY or _st[u].has("grp"):
			continue   # (a group member: its group counts)
		geo += u_gpu[u]
		for k in range(u_pg_off[u], u_pg_off[u + 1]):
			tex[u_pg[k]] = true
	var tb := 0
	for g in tex:
		if g >= 0:
			tb += pg_vram[g]
	var shown_tris := {}
	for u in _shown:
		var k := _kind(u)
		shown_tris[k] = int(shown_tris.get(k, 0)) + u_tris[u]
	return {"units_loaded": _st.size(), "geometry_mb": snappedf(geo / 1048576.0, 0.1),
		"texture_mb_quest": snappedf(tb / 1048576.0, 0.1), "shown": _shown.size(), "shown_tris": shown_tris}

## shadows round 1: the LOD cells' own units up to max_level (1 = LOD, 2 = SLOD1 ..) cast sun shadows too (the pack
## bakes them without: only HD units cast); for the far shadow split. Before the first unit loads. Returns how many.
## GPU round (low preset): units whose bounds are under min_h m tall (flat LOD ground: roads, lots, low terrain
## pieces) are left out; `flat_skipped` counts them.
var flat_skipped := 0

func cast_lod_levels(max_level: int, min_h: float = 0.0) -> int:
	var n := 0
	flat_skipped = 0
	for u in mini(u_id.size(), n_base if n_base > 0 else u_id.size()):   # (a LOD group follows its members)
		if u_shadow[u] == 0 and u_id[u].begins_with("c") and int(u_level[u]) <= max_level:
			if min_h > 0.0 and not is_nan(u_aabb[u * 6]) and u_aabb[u * 6 + 4] - u_aabb[u * 6 + 1] < min_h:
				flat_skipped += 1
				continue
			u_shadow[u] = 1
			n += 1
	return n

func _kind(u: int) -> String:
	var uid := u_id[u]
	if uid.begins_with("c"):
		return "self_L%d" % u_level[u]
	if uid.begins_with("w"):
		return "water"
	return "hd_core" if uid.ends_with("c") else "hd_delta" + uid.right(1)

# -- collision (walkable test) ---------------------------------------------

## Speed round (11-10): collision only where the player can get to in the next seconds. Until now a grid square's
## collision was streamed by its horizontal distance alone (its box is the square at any height) within
## collision_radius of the camera and of two points ahead, at any speed: a jet 900 m up loaded, built (the physics
## server builds each part's BVH on the main thread, in the physics step) and freed the collision of everything it
## flew over, and a car at 45 m/s those of a band 140 m wide (the 11-09 play log: the physics step 6-10 ms a frame
## at 30-42 m/s against 1-2.6 at rest).
##  * Height: a square is wanted only while the camera is within reach of the top of what is drawn over it
##    (s_ctop: the highest top of every sub-chunk box that overlaps the square in x / z, so never under the real top;
##    a square nothing drawn overlaps keeps the any-height rule): the camera's height over that top under
##    max(collision_radius, descent speed x LOOKAHEAD + COL_FALL_M (a free fall's drop in LOOKAHEAD seconds)).
##    A loaded square is released past 1.5 x that. collision_ready_at answers for the same rule (a point high over a
##    square waits for nothing there).
##  * Corridor: above COL_SIDE_V0 m/s the reach to the sides narrows from collision_radius to COL_SIDE_FAST at
##    COL_SIDE_V1 and the squares are those within it of the way ahead (points every reach metres from the camera
##    to where it will be in LOOKAHEAD seconds, instead of two points). Loaded squares stay until 1.5 x
##    collision_radius away, as before.
## QC_OLD_COL_REACH=1: any height, the three discs, as before.
## Perf integration (11-10): the corridor is OFF by default (at over 30 m/s a square 40-70 m beside the car's way had
## no collision: something the player can meet, and the user has not decided): the height rule alone runs, around the
## three discs of before (the camera, LOOKAHEAD ahead and, above 15 m/s, half way), at collision_radius. On only with
## QC_COL_CORRIDOR=1 (`--qc-env=QC_COL_CORRIDOR=1`; needs col_reach).
static var col_reach := OS.get_environment("QC_OLD_COL_REACH") != "1"
static var col_corridor := OS.get_environment("QC_COL_CORRIDOR") == "1"
const COL_SIDE_FAST := 40.0
const COL_SIDE_V0 := 12.0
const COL_SIDE_V1 := 30.0
const COL_FALL_M := 44.0
## per sub-chunk: the top (y) of what is drawn over its grid square; NaN: nothing known (any height)
var s_ctop := PackedFloat32Array()
var _ctop_max := -INF
## collision parts put on bodies (each one a BVH build in the physics step) and squares the height rule left out at
## the last update (stats)
var col_parts_added := 0
var col_high_skipped := 0
## false while no grid square's collision is within the player's reach and none is loaded (a jet at altitude): the
## props layer loads no tiles then (BreakableProps)
var ground_in_reach := true

func _build_col_tops(gsz: float) -> void:
	s_ctop = PackedFloat32Array()
	s_ctop.resize(s_col.size())
	s_ctop.fill(NAN)
	_ctop_max = -INF
	if not col_reach or gsz <= 0.0:
		return
	var tops := {}
	for i in s_aabb.size() / 6:
		var b := i * 6
		if is_nan(s_aabb[b]):
			continue
		var top := s_aabb[b + 4]
		_ctop_max = maxf(_ctop_max, top)
		# Godot (x, z) -> GTA grid (x, y = -z): the squares the box overlaps
		for gx in range(int(floor(s_aabb[b] / gsz)), int(floor(s_aabb[b + 3] / gsz)) + 1):
			for gy in range(int(floor(-s_aabb[b + 5] / gsz)), int(floor(-s_aabb[b + 2] / gsz)) + 1):
				var k := Vector2i(gx, gy)
				if not tops.has(k) or float(tops[k]) < top:
					tops[k] = top
	for i in s_col.size():
		if s_col[i]:
			var k := Vector2i(s_grid[i * 2], s_grid[i * 2 + 1])
			if tops.has(k):
				s_ctop[i] = float(tops[k])

## GPU and jet round (11-12): how far the point is clear of the map (m): its height over the highest top of what is
## drawn over any grid square within `radius` to the sides (s_ctop, never under the real top), and over the sea
## (y = 0); 0 when a square there has map of unknown height (QC_OLD_COL_REACH=1: no tops). Squares with no map (open
## sea) do not count. The GPU governor's flight state reads it (scripts/core/gpu_governor.gd in_flight): a point 60 m
## clear has nothing of the map within 60 m.
func clearance_at(p: Vector3, radius: float) -> float:
	var gsz := float(man["grids"]["0"]) if man.has("grids") else 0.0
	if gsz <= 0.0:
		return 0.0
	var c := maxf(p.y, 0.0)
	var k0 := _grid_key(p - Vector3(radius, 0.0, -radius), gsz)   # (x - r, z + r): the lowest grid x and y
	var k1 := _grid_key(p + Vector3(radius, 0.0, -radius), gsz)
	for gx in range(k0.x, k1.x + 1):
		for gy in range(k0.y, k1.y + 1):
			var subs: Variant = _subs_by_grid.get(Vector2i(gx, gy))
			if subs == null:
				continue
			for si: int in subs:
				var top := s_ctop[si] if si < s_ctop.size() else NAN
				if is_nan(top):
					return 0.0
				c = minf(c, p.y - top)
	return maxf(c, 0.0)

## The vertical reach of collision streaming now (m over a square's top): see col_reach.
func _col_reach_v() -> float:
	return maxf(collision_radius, maxf(-_vel.y, 0.0) * LOOKAHEAD + COL_FALL_M)

## (col_reach) The square's distance for the request / release rules of _collisions: under collision_radius = wanted,
## over 1.5 x it = released, between = kept while loaded. `centres`: the camera and the points ahead of it.
func _col_d(si: int, cam: Vector3, centres: Array, reach_now: float, reach_v: float) -> float:
	var d := INF
	for c in centres:
		d = minf(d, _dist(c, s_cbox, si))
	if d >= reach_now and d < collision_radius:
		d = collision_radius   # (beside the corridor: not requested; kept while loaded)
	var gap := cam.y - s_ctop[si]   # (NaN: unknown top, never over it)
	if gap > reach_v:
		d = INF if gap > reach_v * 1.5 else maxf(d, collision_radius)
	return d

## (col_reach) [the points collision is wanted around, the reach to the sides] at the camera's velocity.
func _col_centres(cam: Vector3) -> Array:
	var spd := _vel.length()
	if not col_corridor:
		# (perf integration 11-10: no corridor: the three discs of before the speed round, the full reach)
		var discs := [cam]
		if spd > 3.0:
			discs.append(cam + _vel * LOOKAHEAD)
			if spd > 15.0:
				discs.append(cam + _vel * (LOOKAHEAD * 0.5))
		return [discs, collision_radius]
	var reach_now := lerpf(collision_radius, minf(COL_SIDE_FAST, collision_radius), clampf((spd - COL_SIDE_V0) / (COL_SIDE_V1 - COL_SIDE_V0), 0.0, 1.0))
	var centres := [cam]
	if spd > 3.0:
		var steps := clampi(int(ceil(spd * LOOKAHEAD / reach_now)), 1, 16)
		for k in range(1, steps + 1):
			centres.append(cam + _vel * (LOOKAHEAD * float(k) / steps))
	return [centres, reach_now]

func _collisions(cam: Vector3) -> void:
	# only the sub-chunks around the camera (grid lookup) and those already in
	if not man.has("grids"):
		return
	var size := float(man["grids"]["0"])
	var cand := {}
	# at travel speed (vehicles) collision is also wanted where the camera will
	# be in LOOKAHEAD seconds, so the road ahead is in before the wheels reach it
	var centres := [cam]
	var spd := _vel.length()
	var moving := spd > 3.0
	var ahead := cam + _vel * LOOKAHEAD
	var reach_now := collision_radius
	var reach_v := INF
	var nothing_below := false
	if col_reach:
		var cc := _col_centres(cam)
		centres = cc[0]
		reach_now = cc[1]
		reach_v = _col_reach_v()
		# (higher than anything drawn on the map by more than the reach: only what is loaded is looked at)
		nothing_below = _ctop_max > -INF and cam.y - _ctop_max > reach_v and not collision_every_sub
	elif moving:
		centres.append(ahead)
		# fast (a car on the freeway: 30+ m/s puts the LOOKAHEAD point 90+ m out): half way too, so the road
		# between the car and that point is never a gap (10-14 headset: fell through the map at speed)
		if spd > 15.0:
			centres.append(cam + _vel * (LOOKAHEAD * 0.5))
	var reach := int(ceil(reach_now * 1.5 / size)) + 1
	if not nothing_below:
		for c in centres:
			var g := _grid_key(c, size)
			for dx in range(-reach, reach + 1):
				for dy in range(-reach, reach + 1):
					for si in _subs_by_grid.get(Vector2i(g.x + dx, g.y + dy), []):
						cand[si] = true
	for si in _cols:
		cand[si] = true
	var want: Array = []   ## [distance, sub-chunk, path]: collision to request
	var topup: Array = []  ## [distance, sub-chunk]: loading sub-chunks with parts not requested yet
	var inflight := 0      ## collision PARTS loading now
	var high := 0
	for si in cand:
		var path = _col_path(si)
		if path == null:
			continue
		var d := INF
		if col_reach:
			d = _col_d(si, cam, centres, reach_now, reach_v)
			if cam.y - s_ctop[si] > reach_v:
				high += 1
		else:
			d = _dist(cam, s_cbox, si)
			if moving:
				d = minf(d, _dist(ahead, s_cbox, si))
				if centres.size() > 2:
					d = minf(d, _dist(centres[2], s_cbox, si))
		if not s_gate.is_empty() and s_gate[si] != 0:
			d = INF   # switched off (Online map extras): never requested, a loaded one released below
		var c = _cols.get(si)
		if d < collision_radius:
			if c == null:
				want.append([d, si, path])
			elif c["state"] == LOADING:
				for p in c["req"]:
					var stt := LoaderWatch.status(p)
					if stt == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
						inflight += 1
					elif stt == ResourceLoader.THREAD_LOAD_LOADED:
						# its shape goes on the body in _make_bodies (a few a frame, nearest first: perf round 2,
						# several big ones in one update were the 18-36 ms streamer.collision spikes)
						if not _body_q.has(p):
							_body_q[p] = [d, si]
					elif stt == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE and not LoaderWatch._old_reap and ResourceLoader.has_cached(p):
						# "world never loaded" round (11-07): a finished part whose loader entry was dropped is still
						# in the cache (LoaderWatch.take loads it from there): onto the body, not FAILED
						if not _body_q.has(p):
							_body_q[p] = [d, si]
					elif stt == ResourceLoader.THREAD_LOAD_FAILED or stt == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
						c["state"] = FAILED
						c["failed_ms"] = Time.get_ticks_msec()
						print("[streamer] collision s%d failed (%s: %s, %.0f m)" % [si, p.get_file(), "invalid" if stt == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE else "failed", d])
						break
				if c["state"] == LOADING and not (c["todo"] as Array).is_empty():
					topup.append([d, si])
			elif c["state"] == FAILED and not LoaderWatch._old_reap and Time.get_ticks_msec() - int(c.get("failed_ms", 0)) > COL_RETRY_MS:
				# (11-07) a FAILED sub-chunk in range is asked for again after COL_RETRY_MS (it was never retried while
				# the camera stayed: a rig held on it waited forever); its finished parts are dropped first
				var busy_r := false
				for p in c["req"]:
					if LoaderWatch.status(p) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
						busy_r = true
				if not busy_r:
					for p in c["req"]:
						if LoaderWatch.status(p) == ResourceLoader.THREAD_LOAD_LOADED:
							LoaderWatch.take(p)
						_body_q.erase(p)
					_free_col(c)
					_cols.erase(si)
					print("[streamer] collision s%d retried after a failure" % si)
					continue
		elif c != null and d > collision_radius * 1.5:
			# memory round 7: a FAILED sub-chunk (one part failed) kept its other parts' finished loads untaken for the
			# session (the 11-02 headset log's untaken s42532_col*.res): those are taken and dropped as a LOADING one's
			if c["state"] == FAILED and not release_failed_old:
				var busy_f := false
				for p in c["req"]:
					if LoaderWatch.status(p) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
						inflight += 1
						busy_f = true
				if busy_f:
					continue
				for p in c["req"]:
					if LoaderWatch.status(p) == ResourceLoader.THREAD_LOAD_LOADED:
						LoaderWatch.take(p)
					_body_q.erase(p)
			if c["state"] == LOADING:
				# a load the camera left behind (fast travel): finish and drop it,
				# or the loader keeps its result (and the entry) forever
				var busy := false
				for p in c["req"]:
					if LoaderWatch.status(p) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
						inflight += 1
						busy = true
				if busy:
					continue
				for p in c["req"]:
					if LoaderWatch.status(p) == ResourceLoader.THREAD_LOAD_LOADED:
						LoaderWatch.take(p)
					_body_q.erase(p)
			_free_col(c)
			_cols.erase(si)
		elif c != null and c["state"] == LOADING:
			for p in c["req"]:
				if LoaderWatch.status(p) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
					inflight += 1
	# stability round 12: a collision .res builds its concave shape's BVH as it loads, and the physics server
	# (PhysicsServer3DWrapMT, not on its own thread) runs that build on the MAIN thread in the next tick's sync:
	# all of a spawn's collision at once was one 1.9 s frame (desktop), a 10.8 s "physics step" (10-20 headset).
	# The bake splits collision into parts of at most COL_PART_FACES triangles, so each build is small, and the
	# cap counts PARTS in flight. 10-21 headset (d54fb80): with the cap on sub-chunks (2) and each sub-chunk's
	# parts (4-64 of them) loaded one after another, the collision under the car took 20-70 s and the car and
	# rig were held that long (the car stopped while the world went on). Now a sub-chunk's parts load together,
	# and while something waits on collision (collision_ready_at said no: a held car or rig) the cap is raised:
	# the player is not moving then, so a short hitch is better than a hold.
	var held := Time.get_ticks_msec() - _col_waited_ms < 1000
	var cap := col_inflight * (COL_HELD_BOOST if held else 1)
	col_held = held
	if inflight < cap:
		# the rest of sub-chunks already loading first (nearest first), then new sub-chunks (nearest first)
		topup.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
		# loader jam 11-01: while moving (a car) or held, collision goes on LoaderWatch's critical lane (a high-priority
		# thread, nearest first, CRITICAL_MAX at once; the rest as before), not behind the low FIFO's bulk loads
		var crit := moving or held
		# speed round (11-10): in play at most COL_REQS_UPDATE part requests an update while nothing waits on collision
		# (each is a loader call, some a thread start: the headset's jet low pass had one 128 ms streamer.collision
		# frame, the desktop's 35 ms, with up to the whole cap requested in one update); the rest at the next update
		var left := cap - inflight
		if show_budget and not held and _in_play:
			left = mini(left, COL_REQS_UPDATE)
		for t in topup:
			if left <= 0:
				break
			var kt := _request_parts(_cols[t[1]], left, crit)
			inflight += kt
			left -= kt
		want.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
		for w in want:
			if left <= 0:
				break
			var nc := {"state": LOADING, "body": RID(), "shapes": [], "req": [], "todo": _col_parts(w[1]), "path": w[2]}
			_cols[w[1]] = nc
			var kw := _request_parts(nc, left, crit)
			inflight += kw
			left -= kw
	col_wanting = want.size()
	col_high_skipped = high
	ground_in_reach = not col_reach or cand.size() > high or not _cols.is_empty()

## Requests up to `n` of the sub-chunk's parts not requested yet; returns how many. `critical`: on LoaderWatch's
## critical lane (polled with LoaderWatch.status / take, as every collision part is).
func _request_parts(c: Dictionary, n: int, critical := false) -> int:
	var k := 0
	var todo: Array = c["todo"]
	while k < n and not todo.is_empty():
		var p: String = todo.pop_front()
		if critical:
			LoaderWatch.request_critical(p)
		else:
			LoaderWatch.request(p, "", false)
		(c["req"] as Array).append(p)
		k += 1
	return k

## The paths of a sub-chunk's collision parts (s<id>_col.res, then s<id>_col1.res ... while they exist).
func _col_parts(si: int) -> Array:
	var out: Array = [_col_part(si, 0)]
	var k := 1
	while ResourceLoader.exists(_col_part(si, k)):
		out.append(_col_part(si, k))
		k += 1
	return out

## The game's static collision of a sub-chunk as a physics-server body (world coordinates, layer and mask 1
## as a StaticBody3D). Not a StaticBody3D + CollisionShape3D node pair: assigning a large concave shape to a
## CollisionShape3D took 11-60 ms on the main thread per sub-chunk (desktop proxy, stability round: the
## freeway drive's 20-120 ms spikes), the body itself is free.
var _body_q: Dictionary = {}   ## part path -> [distance, sub-chunk]: loaded, its shape to add to the body
## collision PARTS in flight at once (QC_COL_INFLIGHT; QuestWorld raises it behind the first loading screen)
var col_inflight := int(OS.get_environment("QC_COL_INFLIGHT")) if OS.has_environment("QC_COL_INFLIGHT") else COL_INFLIGHT
const COL_INFLIGHT := 6
## "world never loaded" round (11-07): a FAILED sub-chunk in range is requested again after this long
## (QC_OLD_CRIT_REAP=1: never, as before)
const COL_RETRY_MS := 5000
## the cap's multiplier while a car or the rig waits on collision
const COL_HELD_BOOST := 4
## shapes added to bodies a frame at most, and the time budget for them
const BODIES_PER_FRAME := 6
const BODIES_BUDGET_US := 4000
## memory round 7: QC_OLD_COL_RELEASE=1: a failed sub-chunk's finished parts left untaken, as before
static var release_failed_old := OS.get_environment("QC_OLD_COL_RELEASE") == "1"
var col_wanting := 0   ## collision in range not requested yet (the cap held it back)
var col_held := false  ## something waited on collision in the last second (the cap is raised)
var _col_waited_ms := -100000

func _make_bodies() -> void:
	var t0 := Time.get_ticks_usec()
	var n := 0
	var per_frame := BODIES_PER_FRAME
	if show_budget:
		per_frame = COL_PARTS_HELD if col_held or not _in_play else COL_PARTS_FRAME
	while not _body_q.is_empty() and n < per_frame and Time.get_ticks_usec() - t0 < BODIES_BUDGET_US:
		n += 1
		_make_body()
	if n > 0:
		var us := Time.get_ticks_usec() - t0
		FrameProbe.add("streamer.body", us)
		if us > 20000:
			print("[streamer] %d collision parts added in %.0f ms" % [n, us / 1000.0])

## The nearest loaded part's shape onto its sub-chunk's body; the sub-chunk is READY with its last part.
func _make_body() -> void:
	var best := ""
	var bd := INF
	for p in _body_q:
		if float(_body_q[p][0]) < bd:
			bd = float(_body_q[p][0])
			best = p
	var si: int = _body_q[best][1]
	_body_q.erase(best)
	var c = _cols.get(si)
	if c == null or c["state"] != LOADING or not (c["req"] as Array).has(best):
		# memory round 7: a finished part whose sub-chunk is gone or failed is taken (dropped), not left to the engine
		if not release_failed_old and (c == null or not (c["req"] as Array).has(best)) \
				and LoaderWatch.status(best) == ResourceLoader.THREAD_LOAD_LOADED:
			LoaderWatch.take(best)
		return
	var tb := Time.get_ticks_usec()
	var shape: Shape3D = LoaderWatch.take(best)
	FrameProbe.add("streamer.body_get", Time.get_ticks_usec() - tb)
	(c["req"] as Array).erase(best)
	if shape != null:
		if not (c["body"] as RID).is_valid():
			c["body"] = _make_static_body(shape)
		else:
			PhysicsServer3D.body_add_shape(c["body"], shape.get_rid())
		(c["shapes"] as Array).append(shape)   # (held: the body uses their RIDs)
		col_parts_added += 1
	if (c["req"] as Array).is_empty() and (c["todo"] as Array).is_empty():
		c["state"] = READY

func _make_static_body(shape: Shape3D) -> RID:
	if shape == null:
		return RID()
	var rid := PhysicsServer3D.body_create()
	PhysicsServer3D.body_set_mode(rid, PhysicsServer3D.BODY_MODE_STATIC)
	PhysicsServer3D.body_add_shape(rid, shape.get_rid())
	PhysicsServer3D.body_set_collision_layer(rid, 1)
	PhysicsServer3D.body_set_collision_mask(rid, 1)
	PhysicsServer3D.body_set_state(rid, PhysicsServer3D.BODY_STATE_TRANSFORM, Transform3D.IDENTITY)
	PhysicsServer3D.body_set_space(rid, get_world_3d().space)
	return rid

func _free_col(c: Dictionary) -> void:
	var rid: RID = c.get("body", RID())
	if rid.is_valid():
		PhysicsServer3D.free_rid(rid)
	c["body"] = RID()
	c["shapes"] = []

func _exit_tree() -> void:
	for si in _cols:
		_free_col(_cols[si])

func _col_path(si: int):
	return root + "/m/s%d_col.res" % si if s_col[si] else null

## Part k of a sub-chunk's collision (0: _col_path; then s<id>_col<k>.res when the pack was baked in parts).
## At most COL_PART_FACES triangles a part (converter/godot/quest_bake.gd).
const COL_PART_FACES := 2048

## Triangles (3 corners each) split into spatially compact groups of at most `max_faces`: median cuts of the
## triangles' centres along the longer horizontal axis of each group (the bake's collision parts).
static func split_faces(faces: PackedVector3Array, max_faces: int) -> Array:
	var idx := PackedInt32Array()
	idx.resize(faces.size() / 3)
	for i in idx.size():
		idx[i] = i
	var out: Array = []
	_split_faces(faces, idx, maxi(max_faces, 1), out)
	return out

static func _split_faces(faces: PackedVector3Array, idx: PackedInt32Array, max_faces: int, out: Array) -> void:
	if idx.size() <= max_faces:
		var f := PackedVector3Array()
		f.resize(idx.size() * 3)
		for j in idx.size():
			var t := idx[j] * 3
			f[j * 3] = faces[t]
			f[j * 3 + 1] = faces[t + 1]
			f[j * 3 + 2] = faces[t + 2]
		out.append(f)
		return
	var mn := Vector2(INF, INF)
	var mx := Vector2(-INF, -INF)
	var keys := PackedVector2Array()
	keys.resize(idx.size())
	for j in idx.size():
		var t := idx[j] * 3
		var c := (faces[t] + faces[t + 1] + faces[t + 2]) / 3.0
		keys[j] = Vector2(c.x, c.z)
		mn = mn.min(keys[j])
		mx = mx.max(keys[j])
	var ax := 0 if (mx.x - mn.x) >= (mx.y - mn.y) else 1
	var order := range(idx.size())
	order.sort_custom(func(a: int, b: int) -> bool: return keys[a][ax] < keys[b][ax])
	var half := idx.size() / 2
	var lo := PackedInt32Array()
	var hi := PackedInt32Array()
	lo.resize(half)
	hi.resize(idx.size() - half)
	for j in order.size():
		if j < half:
			lo[j] = idx[order[j]]
		else:
			hi[j - half] = idx[order[j]]
	_split_faces(faces, lo, max_faces, out)
	_split_faces(faces, hi, max_faces, out)

func _col_part(si: int, k: int) -> String:
	return root + ("/m/s%d_col.res" % si if k == 0 else "/m/s%d_col%d.res" % [si, k])

## Whether an HD sub-chunk with collision covers `p` at all.
func has_collision_cell(p: Vector3) -> bool:
	if not man.has("grids"):
		return false
	return _sub_at.has(_grid_key(p, float(man["grids"]["0"])))

## True once the collision under `p` (Godot coords) is in; also true where no
## HD sub-chunk covers `p` (nothing will stream there: nothing to wait for).
## Every sub-chunk whose collision box spans `p` (x, z) counts, not only one in
## p's grid square: a street slab or a plaza deck can belong to a neighbouring
## square's sub-chunk, and with only the garage below it in, the rig stood on the
## lower level (stability, 10-14: the WASTED respawn at Pillbox Hill stood the rig
## in the car park under the entrance; its "fallen" check then sent it away).
func collision_ready_at(p: Vector3) -> bool:
	if not man.has("grids"):
		return false   # no world manifest yet: nothing is in
	var size := float(man["grids"]["0"])
	var g := _grid_key(p, size)
	if not _sub_at.has(g):
		return true
	var any_ready := false
	var high := 0
	var others := 0
	for dx in range(-1, 2):
		for dy in range(-1, 2):
			for si in _subs_by_grid.get(Vector2i(g.x + dx, g.y + dy), []):
				var b: int = si * 6
				var own := dx == 0 and dy == 0
				if not own and (is_nan(s_cbox[b]) or p.x < s_cbox[b] or p.x > s_cbox[b + 3] or p.z < s_cbox[b + 2] or p.z > s_cbox[b + 5]):
					continue
				if _dist(p, s_cbox, si) >= collision_radius:
					continue   # (never requested from here: a tunnel far below, a roof far above)
				if col_reach and p.y - s_ctop[si] > collision_radius:
					high += 1   # (speed round 11-10: `p` is high over everything drawn there: nothing to wait for)
					continue
				others += 1
				var c = _cols.get(si)
				if c == null or c["state"] == LOADING:
					if _col_debug and Time.get_ticks_msec() - _col_debug_t > 1000:
						_col_debug_t = Time.get_ticks_msec()
						print("[streamer] collision not ready at %s: s%d %s (d %.0f m)" % [p, si, "not requested" if c == null else "loading", _dist(p, s_cbox, si)])
					_col_waited_ms = Time.get_ticks_msec()   # something waits on it: _collisions raises the cap
					return false
				if c["state"] == READY:
					any_ready = true
	return any_ready or (high > 0 and others == 0)

var _col_debug := OS.has_environment("QC_COL_DEBUG")
var _col_debug_t := 0
