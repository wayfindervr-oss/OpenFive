class_name BreakableProps
extends Node3D
## Breakable and movable map props (world physics round, part C) from the game's own data: the props layer of the
## headset pack (converter/prop_physics.py -> res://gamedata/quest/layers/props: per archetype its fragment groups,
## children, bounds and masses, its meshes by group, its textures; the placements by 128 m tile).
##
## A prop stays a static, merged, cheap part of the streamed world until a car reaches it (no node, no body, no
## shader work while nothing is knocked). Each physics step the moving cars near the camera (the player's car, a
## traffic car in physics mode) look up the props of the 8 m cells their swept box covers:
##   * ahead (PREDICT_S): a prop the car would not break gets its own collision now (a StaticBody of the fragment's
##     bounds, or a resting RigidBody for a heavy loose one, two-way): the car hits it as it hits the map;
##   * reached at a speed that breaks it: it leaves the merged mesh (the map shaders collapse every vertex whose
##     CUSTOM2 pivot is the placement's: gta_knock.gdshaderinc) and becomes bodies: the groups that break (a
##     lamppost's pole and arm, a hydrant's body, a whole bin) one RigidBody with the game's masses and bounds, what
##     stays (the base plate, the pipe) a static mesh with its collision; the struck part takes the impulse at the
##     contact; the car loses the momentum of breaking it (INFERRED) and its dent (GtaVehicle._impact).
## Break rule (INFERRED from fragment.xml and the groups' data; the game's breaking is its code): the impulse the
## car would need to stop against the prop (its mass x the closing speed, against an immovable part) over
## BREAK_K x the struck group's Strength (fragment.xml VehicleScale is 0.55-0.8 for its presets). Root strength
## 0: loose, moved by any push; light (< HEAVY_KG) loose props are knocked at contact, heavy ones collide.
## Bodies sleep and then freeze where they lie (they stay knocked over while their tile is loaded); MAX_DYNAMIC
## simulate at once (the oldest freezes). Respawn (INFERRED: the game restores a broken prop once its map section is
## streamed out): a knocked prop more than RESTORE_M from the camera is put back.

const ROOT := "res://gamedata/quest/layers/props"
const CELL := 8.0
const LOAD_R := 192.0
const PREDICT_S := 0.35
const BREAK_K := 3.0
const HEAVY_KG := 150.0
const MAX_DYNAMIC := 16
const KNOCK_MAX := 32          ## this node's share of the map shaders' list (KnockList: the doors have their own)
const RESTORE_M := 300.0
const CAR_R := 60.0
const SLEEP_FREEZE_S := 1.0
const RESTITUTION := 0.25      ## INFERRED: a knocked prop's bounce off the car
const EXCEPTION_S := 1.5
## one-way layer of light knocked props: the world, the cars and the player in their mask, nothing has it in its
## (a cone never pushes a car); the wheels' rays leave it out too (GtaVehicle.WHEEL_RAY_MASK)
const PROP_LAYER := 1 << 10
const DOOR_FLAG := 1 << 26     ## archetype flag "door" (converter/doors.py): the doors layer moves those

var camera: Camera3D
## the layer (QC_PROPS_ROOT: another build, tests)
var root := OS.get_environment("QC_PROPS_ROOT") if OS.has_environment("QC_PROPS_ROOT") else ROOT
var enabled := OS.get_environment("QC_PROPS_PHYSICS") != "0"
## the car's own dent and crash sound on a break (GtaVehicle._impact; off: measurements of this node alone)
var car_damage := true
var stats := {"tiles": 0, "checks": 0, "colliders": 0, "breaks": 0, "knocks": 0, "frozen": 0, "restored": 0,
	"hit_us_max": 0, "hit_us_last": 0, "step_us_max": 0}

var _index: Dictionary = {}
var _names: PackedStringArray = PackedStringArray()
var _arch: Dictionary = {}          ## archetype id -> doc (+ "_aabb": AABB in the fragment frame)
var _offsets: Dictionary = {}       ## mesh record -> byte offset in meshes.bin
var _meshes: Dictionary = {}        ## mesh record -> ArrayMesh
var _mats: Dictionary = {}          ## archetype id -> Material
var _tiles: Dictionary = {}         ## Vector2i -> {rows: PackedFloat32Array, cells: {Vector2i: PackedInt32Array}}
var _tile_tasks: Dictionary = {}    ## Vector2i -> task id
var _tile_out: Dictionary = {}
var _mutex := Mutex.new()
var _state: Dictionary = {}         ## "tx,tz,i" -> PropState
var _dynamic: Array = []            ## PropState with a live body, oldest first
var _knocked: Array = []            ## PropState hidden from the merged map, oldest first
var _prev := {}                     ## car instance id -> [position, physics frame]
var _check_t := 0.0
var _lights: Node                   ## QuestLights (lamps switched off with their posts), optional
var colliders: PropColliders        ## the props' static collision (prop collision 11-15), told what breaks / moves

func _prop_moved(st: PropState, moved: bool) -> void:
	if colliders != null and is_instance_valid(colliders):
		colliders.prop_moved(st.xf.origin, moved)

class PropState:
	var key := ""
	var arch := -1
	var xf := Transform3D()
	var pivot := Vector3.ZERO
	var collider: Node3D            ## StaticBody / resting RigidBody ahead of a car
	var body: RigidBody3D           ## the broken-off part (or the whole prop)
	var stump: Node3D               ## what stays (anchored props)
	var knocked := false
	var sleep_t := 0.0
	var fx_handle := 0
	var lights_off: Array = []
	var near_t := 0.0               ## seconds since a car was last near the collider
	var lamps_out: Array = []       ## lamp groups shot out (lights round 11-07)
	var held := false               ## in a VR hand (HandPickup): never frozen, evicted or put back meanwhile

func _ready() -> void:
	add_to_group(GROUP)   # (CombatHits finds the lamps a bullet breaks)
	stream_fast = OS.get_environment("QC_OLD_PROPS_STREAM") != "1"   # (again: the headset's --qc-env comes after class load)
	process_physics_priority = 12   # after the vehicles and PedImpacts
	# prop collision (11-15): the props' own bounds near the player (PropColliders; QC_OLD_PROP_COLLISION=1: none)
	if OS.get_environment("QC_OLD_PROP_COLLISION") != "1":
		colliders = PropColliders.new()
		colliders.name = "PropColliders"
		colliders.camera = camera
		add_child(colliders)
	if not enabled or not FileAccess.file_exists(root + "/index.json"):
		set_physics_process(false)
		set_process(false)
		return
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(root + "/index.json"))
	if not d is Dictionary:
		set_physics_process(false)
		set_process(false)
		return
	_index = d
	_names = PackedStringArray(_index.get("archetypes", []))
	lamp_groups({"_kids": [], "groups": []})   # (its regexes made here: the tiles' workers call it, speed round 11-10)
	register_globals(KnockList.texture())
	var t := Time.get_ticks_usec()
	_offsets = LayerAssets.index_meshes(root + "/meshes.bin")   # (headers only)
	FrameProbe.add("props.index", Time.get_ticks_usec() - t)
	_warm_effects.call_deferred()

## The break effects' definitions read once at the start (under the loading screen), not in a break's step (19 ms the
## first time on the desktop proxy).
var _warm_mat: ShaderMaterial
func _warm_effects() -> void:
	# and the pieces' shader (quest_procobj_merged: its first material compiles it, 48 ms on the desktop proxy where
	# the plants do not use it)
	_warm_mat = ShaderMaterial.new()
	_warm_mat.shader = SH_OBJ
	_warm_mat.set_shader_parameter("fade", Vector2(1e5, 1e5 + 10.0))
	RenderingServer.material_get_param(_warm_mat.get_rid(), &"fade")
	for fx in ["ent_dst_gen_water_spray", "ent_dst_mail", "ent_brk_lamppost_base"]:
		var lst := PtfxLibrary.find_list(fx, "core")
		if lst != "":
			PtfxLibrary.effect(lst, fx)

## The map shaders' knock globals (gta_knock.gdshaderinc): QuestEnvironment registers them empty with the world's
## globals; this node then only sets them (RenderingServer lists globals in the editor only: the environment's own
## record, GtaEnvironment._globals_added, says what is registered).
const GtaEnv := preload("res://scripts/world/gta_environment.gd")
static func register_globals(tex: Texture2D = null) -> void:
	_set_global(&"gta_knock_box", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4.ZERO)
	var t := tex
	if t == null:
		t = KnockList.texture()
	_set_global(&"gta_knock_tex", RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, t)

static func _set_global(name: StringName, type: int, value: Variant) -> void:
	if GtaEnv._globals_added.has(String(name)):
		RenderingServer.global_shader_parameter_set(name, value)
	else:
		RenderingServer.global_shader_parameter_add(name, type, value)
	GtaEnv._globals_added[String(name)] = value

func _cam() -> Vector3:
	var c := camera if camera != null else get_viewport().get_camera_3d()
	return c.global_position if c != null else Vector3.ZERO

# -- streaming -------------------------------------------------------------------------------------------------------

## Speed round (11-10): the props layer's streaming at speed (the 11-09 play log's props.stream 51 ms frame at 36 m/s).
## Every tile that landed was handed over in the frame it landed in (a row of five 128 m tiles lands together at
## speed), and for each the main thread walked every placement for its lamp groups (lights round 11-07: the lamps'
## cells), reading each new lamp archetype's import settings and starting its texture and mesh reads.
##  * the lamps' cells are made on the tile's worker with the placements' cells (the same lists: _index_lamps is the
##    check), each archetype's lamp groups with its document (_prepare_doc);
##  * one tile is handed over a frame (TILES_PER_FRAME), and the lamp archetypes' texture / mesh requests are queued
##    and started LAMP_REQS_PER_FRAME a frame: a lamp shot before its request has started waits for its broken model
##    as one shot before the tile's old requests had finished did (LAMP_SWAP_WAIT_S covers both);
##  * no new tiles while the ground is out of the player's reach (the streamer's collision rule, Streamer
##    ground_in_reach: a jet at altitude loaded a 5 x 5 block of tiles under it at any height): props are knocked by
##    cars and their lamps shot from within the weapons' reach of the ground. Tiles already in go by distance as before.
## QC_OLD_PROPS_STREAM=1: as before.
static var stream_fast := OS.get_environment("QC_OLD_PROPS_STREAM") != "1"
const TILES_PER_FRAME := 1
const LAMP_REQS_PER_FRAME := 1
var _lamp_arch: Dictionary = {}     ## archetype id -> true: it has lamp groups (written with _arch, under _mutex)
var _lamp_req_q: Array = []         ## archetype ids whose texture / meshes are to be requested
var _streamer: Node
## (stats) tiles not requested while the ground was out of reach
var tiles_held := 0

func _ground_in_reach() -> bool:
	if not stream_fast:
		return true
	if _streamer == null or not is_instance_valid(_streamer):
		_streamer = get_parent().get_node_or_null("Streamer") if get_parent() != null else null
	return _streamer == null or bool(_streamer.get("ground_in_reach"))

func _process(dt: float) -> void:
	var t0 := Time.get_ticks_usec()
	_check_t -= dt
	if _check_t <= 0.0:
		_check_t = 0.5
		_stream(_cam())
	_poll_tiles()
	if not _lamp_req_q.is_empty():
		for i in LAMP_REQS_PER_FRAME:
			if _lamp_req_q.is_empty():
				break
			var a: int = _lamp_req_q.pop_front()
			var d: Dictionary = _arch.get(a, {})
			if not d.is_empty():
				_request_tex(a)
				_request_arrays(d)
	if not _pending_tex.is_empty():
		_poll_tex()
	if not _lamp_pending.is_empty():
		_poll_lamps(dt)
	_restore_far(_cam())
	FrameProbe.add("props.stream", Time.get_ticks_usec() - t0)

func _stream(cam: Vector3) -> void:
	var r := int(ceil(LOAD_R / float(_index.get("tile", 128.0))))
	var tsz := float(_index.get("tile", 128.0))
	var c := Vector2i(int(floor(cam.x / tsz)), int(floor(cam.z / tsz)))
	var want := {}
	for dx in range(-r, r + 1):
		for dz in range(-r, r + 1):
			want[Vector2i(c.x + dx, c.y + dz)] = true
	var reach := _ground_in_reach()
	for k in want:
		if not _tiles.has(k) and not _tile_tasks.has(k):
			if not reach:
				tiles_held += 1
				continue
			var path := "%s/t/%d_%d.bin" % [root, k.x, k.y]
			if not FileAccess.file_exists(path):
				_tiles[k] = {"rows": PackedFloat32Array(), "cells": {}}
				continue
			var key: Vector2i = k
			_tile_tasks[k] = LoaderWatch.add_task(func() -> void: _load_tile_worker(key, path), false, "props tile")
	# tiles out of reach go (their knocked props first)
	for k in _tiles.keys():
		if not want.has(k) and (absi(k.x - c.x) > r + 1 or absi(k.y - c.y) > r + 1):
			_drop_tile(k)

## Worker: the tile's placements, their 8 m cells, and the docs of archetypes not loaded yet.
func _load_tile_worker(k: Vector2i, path: String) -> void:
	var b := FileAccess.get_file_as_bytes(path)
	var out := {"rows": PackedFloat32Array(), "cells": {}, "docs": {}, "lamps": {}, "lamp_archs": []}
	var index_lamps := stream_fast and shoot_lamps
	var lamp_of := {}   # archetype -> bool, this tile
	if b.size() >= 8 and b.slice(0, 4).get_string_from_ascii() == "QPR1":
		var n := b.decode_u32(4)
		var rows := b.slice(8, 8 + n * 13 * 4).to_float32_array()
		out["rows"] = rows
		var cells := {}
		for i in n:
			var o := i * 13
			var cell := Vector2i(int(floor(rows[o + 10] / CELL)), int(floor(rows[o + 12] / CELL)))
			var ci: PackedInt32Array = cells.get(cell, PackedInt32Array())
			ci.append(i)
			cells[cell] = ci   # (a packed array is a value: stored back)
			var a := int(rows[o])
			_mutex.lock()
			var have := _arch.has(a)
			var lamp_known: bool = _lamp_arch.has(a)
			_mutex.unlock()
			if not have and not (out["docs"] as Dictionary).has(a) and a < _names.size():
				var dp := "%s/a/%s.json" % [root, _names[a]]
				var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(dp)) if FileAccess.file_exists(dp) else null
				if d is Dictionary:
					(out["docs"] as Dictionary)[a] = _prepare_doc(d)
					if index_lamps:
						lamp_of[a] = not lamp_groups(d).is_empty()   # (cached in the document before it is shared)
			if index_lamps:
				if not lamp_of.has(a):
					lamp_of[a] = lamp_known
				if lamp_of[a]:
					# (the lamps' cells: _index_lamps' lists, a cell's placements in the tile's order)
					var lc: PackedInt32Array = (out["lamps"] as Dictionary).get(cell, PackedInt32Array())
					lc.append(i)
					(out["lamps"] as Dictionary)[cell] = lc
		out["cells"] = cells
		for a in lamp_of:
			if lamp_of[a]:
				(out["lamp_archs"] as Array).append(a)
	_mutex.lock()
	_tile_out[k] = out
	_mutex.unlock()

## The doc's bounds as one box (fragment frame) for the cell test.
static func _prepare_doc(d: Dictionary) -> Dictionary:
	var box := AABB()
	var first := true
	for ch in d.get("children", []):
		var sd: Dictionary = (ch as Dictionary).get("shape", {})
		if sd.is_empty():
			continue
		var bb := _shape_aabb(sd)
		box = bb if first else box.merge(bb)
		first = false
	if first:
		box = AABB(Vector3(-0.3, 0.0, -0.3), Vector3(0.6, 1.0, 0.6))
	d["_aabb"] = box
	# the children's own boxes (the contact test: the whole prop's box is only the broad phase; a median lamppost's
	# 5 m arms made its box cover the lane beside it, playtest 2026-10-22)
	var kids: Array = []
	var cl: Array = d.get("children", [])
	for ci in cl.size():
		var sd: Dictionary = (cl[ci] as Dictionary).get("shape", {})
		if not sd.is_empty():
			kids.append(_kid_box(sd) + [int((cl[ci] as Dictionary).get("group", 0)), ci])
	if kids.is_empty():
		kids.append([Transform3D(), box, 0, -1])
	d["_kids"] = kids
	return d

## [the child's frame in the fragment's, its box in that frame]: a box shape as its own oriented box, a hull its points'
## box, the round shapes their axis-aligned bounds.
static func _kid_box(sd: Dictionary) -> Array:
	var kind := str(sd.get("kind", ""))
	if kind == "box":
		var s: Array = sd.get("size", [0.2, 0.2, 0.2])
		var h := Vector3(float(s[0]), float(s[1]), float(s[2])) * 0.5
		return [PedRagdoll.xf12(sd["xf"]), AABB(-h, h * 2.0)]
	return [Transform3D(), _shape_aabb(sd)]

## Oriented box `box` (placed by `xf`) against the axis-aligned `b`: the separating axis test (the 3 + 3 face normals
## and their 9 cross products; `xf` orthonormal).
static func _obb_hits(box: AABB, xf: Transform3D, b: AABB) -> bool:
	var ha := box.size * 0.5
	var hb := b.size * 0.5
	var a0 := xf.basis.x
	var a1 := xf.basis.y
	var a2 := xf.basis.z
	var t := xf * box.get_center() - b.get_center()
	var axes: Array[Vector3] = [Vector3.RIGHT, Vector3.UP, Vector3.BACK, a0, a1, a2]
	for e in [Vector3.RIGHT, Vector3.UP, Vector3.BACK]:
		for a in [a0, a1, a2]:
			var c: Vector3 = (e as Vector3).cross(a)
			if c.length_squared() > 1e-8:
				axes.append(c)
	for l in axes:
		var ra := ha.x * absf(a0.dot(l)) + ha.y * absf(a1.dot(l)) + ha.z * absf(a2.dot(l))
		var rb := hb.x * absf(l.x) + hb.y * absf(l.y) + hb.z * absf(l.z)
		if absf(t.dot(l)) > ra + rb:
			return false
	return true

## The prop's children against the car's boxes (car frame; `rel` the prop's frame in the car's): [touching now, the
## touched (else the ahead) children's bounds, their child indices]; [] when none is in either box.
static func _kids_hit(d: Dictionary, rel: Transform3D, now_box: AABB, ahead_box: AABB) -> Array:
	var now := false
	var bn := AABB()
	var ba := AABB()
	var hit_n: Array = []
	var hit_a: Array = []
	for k in d.get("_kids", []):
		var kx: Transform3D = rel * (k[0] as Transform3D)
		var kb: AABB = k[1]
		if _obb_hits(kb, kx, now_box):
			bn = kx * kb if hit_n.is_empty() else bn.merge(kx * kb)
			hit_n.append(int(k[3]))
			now = true
		elif _obb_hits(kb, kx, ahead_box):
			ba = kx * kb if hit_a.is_empty() else ba.merge(kx * kb)
			hit_a.append(int(k[3]))
	if now:
		return [true, bn, hit_n]
	if not hit_a.is_empty():
		return [false, ba, hit_a]
	return []

static func _shape_aabb(sd: Dictionary) -> AABB:
	var x := PedRagdoll.xf12(sd["xf"])
	var kind := str(sd.get("kind", ""))
	var h := Vector3.ONE * 0.1
	match kind:
		"box", "hull":
			var s: Array = sd.get("size", [0.2, 0.2, 0.2])
			h = Vector3(float(s[0]), float(s[1]), float(s[2])) * 0.5
			if kind == "hull" and sd.has("points"):
				var p: Array = sd["points"]
				var bb := AABB(Vector3(p[0], p[1], p[2]), Vector3.ZERO)
				for i in range(0, p.size(), 3):
					bb = bb.expand(Vector3(p[i], p[i + 1], p[i + 2]))
				return bb
		"capsule", "cylinder":
			var r := float(sd.get("radius", 0.1))
			var hh := float(sd.get("half", 0.1)) + (r if kind == "capsule" else 0.0)
			var ax := Vector3(sd["axis"][0], sd["axis"][1], sd["axis"][2]).abs()
			h = ax * hh + Vector3.ONE * r
			return AABB(x.origin - h, h * 2.0)
		"sphere":
			h = Vector3.ONE * float(sd.get("radius", 0.1))
			return AABB(x.origin - h, h * 2.0)
	return x * AABB(-h, h * 2.0)

func _poll_tiles() -> void:
	var handed := 0
	for k in _tile_tasks.keys():
		if not WorkerThreadPool.is_task_completed(int(_tile_tasks[k])):
			continue
		if stream_fast and handed >= TILES_PER_FRAME:
			break   # (the rest next frame)
		handed += 1
		FrameProbe.wait_task(int(_tile_tasks[k]), "props")
		_tile_tasks.erase(k)
		_mutex.lock()
		var out: Dictionary = _tile_out.get(k, {})
		_tile_out.erase(k)
		var docs: Dictionary = out.get("docs", {})
		for a in docs:
			if not _arch.has(a):
				_arch[a] = docs[a]
				if stream_fast and shoot_lamps and (docs[a] as Dictionary).has("_lamps") and not ((docs[a] as Dictionary)["_lamps"] as Array).is_empty():
					_lamp_arch[a] = true
		_mutex.unlock()
		_tiles[k] = {"rows": out.get("rows", PackedFloat32Array()), "cells": out.get("cells", {})}
		if shoot_lamps and stream_fast:
			_tiles[k]["lamps"] = out.get("lamps", {})
			for a in out.get("lamp_archs", []):
				var d: Dictionary = _arch.get(a, {})
				if not d.is_empty() and not d.has("_tex_req") and not _lamp_req_q.has(a):
					_lamp_req_q.append(a)
		elif shoot_lamps:
			_index_lamps(_tiles[k])
		stats["tiles"] = _tiles.size()

## Stream ahead: an archetype's textures from the moment a car's look-ahead box first reaches one of its props
## (PREDICT_S before a contact; Quest memory: only what cars come near is loaded). The pack's import: a threaded
## load; without it (worktrees, tools) the strip decoded on a worker. A material made before they are in gets them
## when they are (_poll_tex).
func _request_tex(a: int) -> void:
	var d: Dictionary = _arch.get(a, {})
	var tp := str(d.get("tex", ""))
	if tp.is_empty() or d.has("_tex_req"):
		return
	var path := root + "/" + tp
	d["_tex_req"] = path
	if LayerAssets._imported(path):
		LoaderWatch.request(path, "", false)
		return
	var layers := int(d.get("layers", 1))
	var box := {}
	d["_imgs_box"] = box
	d["_imgs_task"] = LoaderWatch.add_task(func() -> void: box["imgs"] = _strip_images(path, layers), false, "props tex")

## The texture of a doc when it is in (null while it loads).
func _tex_ready(d: Dictionary) -> Texture:
	var tp := str(d.get("_tex_req", ""))
	if tp.is_empty():
		return null
	if d.has("_tex"):
		return d["_tex"]
	if d.has("_imgs_task"):
		if not WorkerThreadPool.is_task_completed(int(d["_imgs_task"])):
			return null
		FrameProbe.wait_task(int(d["_imgs_task"]), "props")
		d.erase("_imgs_task")
		var imgs: Array = (d["_imgs_box"] as Dictionary).get("imgs", [])
		d.erase("_imgs_box")
		if imgs.is_empty():
			return null
		var t := Texture2DArray.new()
		t.create_from_images(imgs)
		d["_tex"] = t
		return t
	if LoaderWatch.poll(tp) == ResourceLoader.THREAD_LOAD_LOADED:
		d["_tex"] = LoaderWatch.got(tp)
		return d["_tex"]
	return null

## The archetype's group meshes read on a worker from the moment a car's look-ahead box reaches one of its props
## (the break builds the ArrayMeshes from them: no file read in the break's step).
func _request_arrays(d: Dictionary) -> void:
	if d.has("_arr_task") or d.has("_arrays"):
		return
	var recs: Array = []
	for g in d.get("meshes", {}):
		var rec := str(d["meshes"][g])
		if _offsets.has(rec) and not _meshes.has(rec):
			recs.append([rec, int(_offsets[rec])])
	if recs.is_empty():
		return
	var box := {}
	var path := root + "/meshes.bin"
	d["_arr_box"] = box
	d["_arr_task"] = LoaderWatch.add_task(func() -> void:
		var out := {}
		for r in recs:
			out[r[0]] = LayerAssets.read_mesh(path, r[1])
		box["arrays"] = out, false, "props meshes")

func _take_arrays(d: Dictionary, rec: String) -> Array:
	if d.has("_arr_task"):
		if not WorkerThreadPool.is_task_completed(int(d["_arr_task"])):
			return []
		FrameProbe.wait_task(int(d["_arr_task"]), "props")
		d.erase("_arr_task")
		d["_arrays"] = (d["_arr_box"] as Dictionary).get("arrays", {})
		d.erase("_arr_box")
	return (d.get("_arrays", {}) as Dictionary).get(rec, [])

var _pending_tex: Array = []   ## [doc, material] waiting for their textures

func _poll_tex() -> void:
	for i in range(_pending_tex.size() - 1, -1, -1):
		var e: Array = _pending_tex[i]
		var t := _tex_ready(e[0])
		if t != null:
			(e[1] as ShaderMaterial).set_shader_parameter("diffuse_tex", t)
			_pending_tex.remove_at(i)

func _drop_tile(k: Vector2i) -> void:
	for key in _state.keys():
		if str(key).begins_with("%d,%d," % [k.x, k.y]):
			_restore(_state[key])
	_tiles.erase(k)

# -- the cars --------------------------------------------------------------------------------------------------------

var _later: Array = []   ## Callables, one per physics step

func _physics_process(dt: float) -> void:
	if not _later.is_empty():
		var tl := Time.get_ticks_usec()
		(_later.pop_front() as Callable).call()
		FrameProbe.add("props.later", Time.get_ticks_usec() - tl)
	if dt <= 0.0 or _tiles.is_empty():
		_age(dt)
		return
	var t0 := Time.get_ticks_usec()
	var cam := _cam()
	var frame := Engine.get_physics_frames()
	for n in get_tree().get_nodes_in_group(GtaVehicle.GROUP):
		var car := n as GtaVehicle
		if car == null or not car.is_inside_tree() or not car.visible or car.model == null or car.freeze:
			continue
		var pos := car.global_position
		var id := car.get_instance_id()
		var pv: Array = _prev.get(id, [])
		_prev[id] = [pos, frame]
		if pv.is_empty() or int(pv[1]) != frame - 1 or pos.distance_to(cam) > CAR_R:
			continue
		var vel := (pos - (pv[0] as Vector3)) / dt
		if vel.length_squared() < 0.25 or vel.length() > 90.0:
			continue
		_check_car(car, vel, dt)
	_age(dt)
	if _prev.size() > 256:
		_prev.clear()
	var us := Time.get_ticks_usec() - t0
	stats["step_us_max"] = maxi(int(stats["step_us_max"]), us)
	FrameProbe.add("props.physics", us)

func _check_car(car: GtaVehicle, vel: Vector3, dt: float) -> void:
	var xf := car.global_transform
	var inv := xf.affine_inverse()
	var vl := xf.basis.inverse() * vel
	var mn := car.hull_min
	var mx := car.hull_max
	# the box swept back over this step, and the one ahead (PREDICT_S)
	var now_min := mn.min(mn - vl * dt)
	var now_max := mx.max(mx - vl * dt)
	var ahead_min := mn.min(mn + vl * PREDICT_S) - Vector3(0.3, 0.0, 0.3)
	var ahead_max := mx.max(mx + vl * PREDICT_S) + Vector3(0.3, 0.0, 0.3)
	# the cells the ahead box covers (world x / z)
	var wb := xf * AABB(ahead_min, ahead_max - ahead_min)
	var c0 := Vector2i(int(floor(wb.position.x / CELL)), int(floor(wb.position.z / CELL)))
	var c1 := Vector2i(int(floor(wb.end.x / CELL)), int(floor(wb.end.z / CELL)))
	var tsz := float(_index.get("tile", 128.0))
	for cx in range(c0.x, c1.x + 1):
		for cz in range(c0.y, c1.y + 1):
			var cell := Vector2i(cx, cz)
			var tk := Vector2i(int(floor(cx * CELL / tsz)), int(floor(cz * CELL / tsz)))
			var tile: Dictionary = _tiles.get(tk, {})
			if tile.is_empty():
				continue
			var ids: PackedInt32Array = (tile["cells"] as Dictionary).get(cell, PackedInt32Array())
			if ids.is_empty():
				continue
			var rows: PackedFloat32Array = tile["rows"]
			for i in ids:
				var key := "%d,%d,%d" % [tk.x, tk.y, i]
				var st: PropState = _state.get(key)
				if st != null and (st.knocked or st.body != null):
					continue
				stats["checks"] += 1
				var o := i * 13
				var a := int(rows[o])
				var d: Dictionary = _arch.get(a, {})
				if d.is_empty() or (int(d.get("flags", 0)) & DOOR_FLAG) != 0:
					continue   # (door archetypes are DoorSystem's: scripts/doors/door_system.gd)
				var pxf := Transform3D(Vector3(rows[o + 1], rows[o + 2], rows[o + 3]), Vector3(rows[o + 4], rows[o + 5], rows[o + 6]),
					Vector3(rows[o + 7], rows[o + 8], rows[o + 9]), Vector3(rows[o + 10], rows[o + 11], rows[o + 12]))
				# the prop's box in the car's frame against the car's boxes (broad), then its children's own boxes
				var now_box := AABB(now_min, now_max - now_min)
				var ahead_box := AABB(ahead_min, ahead_max - ahead_min)
				var pb := (inv * pxf) * (d["_aabb"] as AABB)
				if not pb.intersects(now_box) and not pb.intersects(ahead_box):
					continue
				if not d.has("_kids"):
					_prepare_doc(d)
				var hit := _kids_hit(d, inv * pxf.orthonormalized(), now_box, ahead_box)
				if hit.is_empty():
					continue
				var now: bool = hit[0]
				pb = hit[1]
				_request_tex(a)
				_request_arrays(d)
				if st == null:
					st = PropState.new()
					st.key = key
					st.arch = a
					st.xf = pxf
					st.pivot = pxf.origin
					_state[key] = st
				_contact(car, vel, st, d, pb, mn, mx, now, hit[2])

## A car at a prop: ahead, its collision as needed; touching at a speed that breaks it, the break.
func _contact(car: GtaVehicle, vel: Vector3, st: PropState, d: Dictionary, pb: AABB, mn: Vector3, mx: Vector3, now: bool, kids: Array = []) -> void:
	var cls := str(d.get("class", "loose"))
	var mass := float(d.get("mass", 10.0))
	var xf := car.global_transform
	# the contact: the car face nearest the prop's box centre (car frame), its normal out of the car
	var c := pb.get_center()
	var q := c.clamp(mn, mx)
	# the face: where the boxes overlap, the axis with the thinner overlap (the car's front into a fence row: the
	# overlap is the car's width across and a few cm deep); ahead of the car, the face its velocity leads with
	var vl := xf.basis.inverse() * vel
	var nl: Vector3
	var ov := pb.intersection(AABB(mn, mx - mn))
	if now and ov.size.x > 0.0 and ov.size.z > 0.0:
		nl = Vector3(signf(c.x - (mn.x + mx.x) * 0.5), 0, 0) if ov.size.x < ov.size.z else Vector3(0, 0, signf(c.z - (mn.z + mx.z) * 0.5))
	else:
		nl = Vector3(signf(vl.x), 0, 0) if absf(vl.x) > absf(vl.z) else Vector3(0, 0, signf(vl.z))
	nl = nl.normalized()
	var n := (xf.basis * nl)
	n.y = 0.0
	n = n.normalized() if n.length_squared() > 1e-6 else vel.normalized()
	var v_n := maxf(vel.dot(n), 0.0)
	var at := xf * Vector3(q.x, clampf(c.y, mn.y + 0.2, mx.y), q.z)
	if cls == BREAKABLE_LOOSE:
		if mass < HEAVY_KG:
			# light: knocked away at the touch (everything of it moves)
			if now and v_n > 0.3:
				_break(car, vel, st, d, _all_groups(d), at, n, v_n)
		elif st.collider == null:
			_add_collider(st, d, true)   # heavy: a resting body the car pushes, two-way
		st.near_t = 0.0
		return
	var strength := _struck_strength(d, st, at, kids)
	var j := car.mass * v_n
	if strength[0] >= 0 and j > float(strength[1]) * BREAK_K and v_n > 0.5:
		if now:
			_break(car, vel, st, d, _subtree(d, int(strength[0])), at, n, v_n)
		return
	# it holds (or a heavy loose prop): solid ahead of the car
	if st.collider == null:
		_add_collider(st, d, cls == BREAKABLE_LOOSE)
	st.near_t = 0.0

const BREAKABLE_LOOSE := "loose"

## [the group a hit at `at` breaks (-1: none), its strength]: the whole prop for a breakable root, else the non-root
## group with a strength whose children's bounds are nearest the contact (fragment frame).
func _struck_strength(d: Dictionary, st: PropState, at: Vector3, touched: Array = []) -> Array:
	var groups: Array = d.get("groups", [])
	if groups.is_empty():
		return [-1, 0.0]
	var cls := str(d.get("class", ""))
	if cls == "breakable" or cls == "loose":
		return [0, maxf(float(groups[0].get("strength", 0.0)), 0.0)]
	var local := st.xf.affine_inverse() * at
	var best := -1
	var bd := INF
	var kids: Array = d.get("children", [])
	# the touched children's groups first (the car's box against each child's); none of them breakable (the base
	# plate): the nearest group that is
	var only := false
	for ci in touched:
		if int(ci) >= 0 and int(ci) < kids.size():
			var g0 := int((kids[int(ci)] as Dictionary).get("group", 0))
			if g0 > 0 and g0 < groups.size() and float(groups[g0].get("strength", -1.0)) >= 0.0:
				only = true
	for ci in kids.size():
		var ch: Dictionary = kids[ci]
		var g := int(ch.get("group", 0))
		if only and not touched.has(ci):
			continue
		if g <= 0 or g >= groups.size() or float(groups[g].get("strength", -1.0)) < 0.0 or not ch.has("shape"):
			continue
		var dd := _shape_aabb(ch["shape"]).get_center().distance_to(local)
		if dd < bd:
			bd = dd
			best = g
	return [best, float(groups[best].get("strength", 0.0)) if best >= 0 else 0.0]

## The group and every group under it (the break tree: parent indices).
static func _subtree(d: Dictionary, g: int) -> Array:
	var groups: Array = d.get("groups", [])
	var out := [g]
	var grew := true
	while grew:
		grew = false
		for i in groups.size():
			if not out.has(i) and out.has(int(groups[i].get("parent", 255))):
				out.append(i)
				grew = true
	return out

func _add_collider(st: PropState, d: Dictionary, loose_heavy: bool) -> void:
	var body: CollisionObject3D
	if loose_heavy:
		var rb := RigidBody3D.new()
		rb.mass = clampf(float(d.get("mass", 200.0)), 1.0, 5000.0)
		rb.can_sleep = true
		rb.sleeping = true
		rb.collision_layer = 1
		rb.collision_mask = 1
		body = rb
	else:
		body = StaticBody3D.new()
		body.collision_layer = 1
		body.collision_mask = 0
	_add_shapes(body, d, [])
	add_child(body)
	body.global_transform = st.xf.orthonormalized()
	st.collider = body
	stats["colliders"] += 1
	if loose_heavy:
		# (a heavy loose prop that moves is the prop now: hidden from the map, drawn with the body)
		st.body = body as RigidBody3D
		_prop_moved(st, true)
		_attach_meshes(body, d, _all_groups(d))
		_knock(st)
		_dynamic.append(st)

## No contact between `body` and `car` for EXCEPTION_S.
func _except_for(body: PhysicsBody3D, car: GtaVehicle) -> void:
	body.add_collision_exception_with(car)
	var wcar: WeakRef = weakref(car)
	var wb: WeakRef = weakref(body)
	get_tree().create_timer(EXCEPTION_S, false, true).timeout.connect(func() -> void:
		var b = wb.get_ref()
		var c = wcar.get_ref()
		if b != null and c != null:
			(b as PhysicsBody3D).remove_collision_exception_with(c))

## The bounds of `groups`' children as one box (fragment frame).
static func _groups_aabb(d: Dictionary, groups: Array) -> AABB:
	var box := AABB()
	var first := true
	for ch in d.get("children", []):
		var c: Dictionary = ch
		if c.has("shape") and groups.has(int(c.get("group", 0))):
			var b := _shape_aabb(c["shape"])
			box = b if first else box.merge(b)
			first = false
	return d["_aabb"] if first else box

static func _all_groups(d: Dictionary) -> Array:
	var out := []
	for i in (d.get("groups", []) as Array).size():
		out.append(i)
	return out

## The children's bounds of `groups` ([] = every child) as collision shapes of `body` (fragment frame).
func _add_shapes(body: CollisionObject3D, d: Dictionary, groups: Array) -> int:
	var n := 0
	for ch in d.get("children", []):
		var c: Dictionary = ch
		if not c.has("shape") or (not groups.is_empty() and not groups.has(int(c.get("group", 0)))):
			continue
		var sd: Dictionary = c["shape"]
		var cs := CollisionShape3D.new()
		if str(sd.get("kind", "")) == "hull" and sd.has("points"):
			var pts := PackedVector3Array()
			var p: Array = sd["points"]
			for i in range(0, p.size(), 3):
				pts.append(Vector3(p[i], p[i + 1], p[i + 2]))
			var hs := ConvexPolygonShape3D.new()
			hs.points = pts
			cs.shape = hs
		else:
			cs.shape = PedRagdoll._shape(sd)
			cs.transform = PedRagdoll._shape_xf(sd)
		body.add_child(cs)
		n += 1
	return n

## The prop's meshes of `groups` under `parent` (fragment frame), the archetype's material.
func _attach_meshes(parent: Node3D, d: Dictionary, groups: Array) -> void:
	var meshes: Dictionary = d.get("meshes", {})
	for g in groups:
		var rec := str(meshes.get(str(g), ""))
		if rec.is_empty() or not _offsets.has(rec):
			continue
		var m: ArrayMesh = _meshes.get(rec)
		if m == null:
			var arr: Array = _take_arrays(d, rec)
			if arr.is_empty():
				arr = LayerAssets.read_mesh(root + "/meshes.bin", int(_offsets[rec]))
			if arr.is_empty():
				continue
			m = ArrayMesh.new()
			m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, [], {},
				Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
			_meshes[rec] = m
		var tm := Time.get_ticks_usec()
		var mi := MeshInstance3D.new()
		mi.mesh = m
		mi.material_override = _material(d)
		FrameProbe.add("props.break.material", Time.get_ticks_usec() - tm)
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		parent.add_child(mi)

const SH_OBJ := preload("res://scripts/world/shaders/quest_procobj_merged.gdshader")
const LayerAssets := preload("res://scripts/world/layer_assets.gd")
const Voice := preload("res://scripts/audio/sound_voice.gd")
const Surfaces := preload("res://scripts/audio/surfaces.gd")
func _material(d: Dictionary) -> Material:
	var key := str(d.get("name", ""))
	if _mats.has(key):
		return _mats[key]
	var tex := _tex_ready(d)
	var mat := ShaderMaterial.new()
	mat.shader = SH_OBJ
	if tex != null:
		mat.set_shader_parameter("diffuse_tex", tex)
	elif d.has("_tex_req"):
		_pending_tex.append([d, mat])
	mat.set_shader_parameter("fade", Vector2(1e5, 1e5 + 10.0))   # (drawn whole: the prop is within its own lodDist)
	_mats[key] = mat
	return mat

## A texture strip PNG as a Texture2DArray (worktrees and tools without the pack's import).
## A texture strip PNG as layer images (worktrees and tools without the pack's import; on the tile's worker).
static func _strip_images(path: String, layers: int) -> Array[Image]:
	var imgs: Array[Image] = []
	if not FileAccess.file_exists(path):
		return imgs
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
		return imgs
	var n := maxi(layers, 1)
	var h := img.get_height() / n
	for i in n:
		var l := img.get_region(Rect2i(0, i * h, img.get_width(), h))
		l.generate_mipmaps()
		imgs.append(l)
	return imgs

# -- breaking --------------------------------------------------------------------------------------------------------

func _break(car: GtaVehicle, vel: Vector3, st: PropState, d: Dictionary, groups: Array, at: Vector3, n: Vector3, v_n: float) -> void:
	var t0 := Time.get_ticks_usec()
	var all := _all_groups(d)
	var stay: Array = all.filter(func(g): return not groups.has(g))
	if st.collider != null:
		st.collider.queue_free()
		st.collider = null
	var rb := RigidBody3D.new()
	var m := 0.0
	for ch in d.get("children", []):
		if groups.has(int((ch as Dictionary).get("group", 0))):
			m += float((ch as Dictionary).get("mass", 0.0))
	if m <= 0.0:
		m = float(d.get("mass", 10.0))
	rb.mass = clampf(m, 0.5, 5000.0)
	rb.can_sleep = true
	rb.continuous_cd = m < 30.0
	var light := m < HEAVY_KG
	# one-way (PROP_LAYER): a broken piece never drags or lifts the car that broke it (the car hits it as it would
	# hit the map only while it stands; INFERRED for stability: GTA's pieces do knock against cars)
	rb.collision_layer = PROP_LAYER
	rb.collision_mask = 1
	var pm := PhysicsMaterial.new()
	pm.friction = 0.7
	pm.bounce = 0.1
	rb.physics_material_override = pm
	if _add_shapes(rb, d, groups) == 0:
		var cs := CollisionShape3D.new()
		var bx := BoxShape3D.new()
		bx.size = (d["_aabb"] as AABB).size
		cs.shape = bx
		cs.position = (d["_aabb"] as AABB).get_center()
		rb.add_child(cs)
	var tp := _part("body", t0)
	_attach_meshes(rb, d, groups)
	tp = _part("meshes", tp)
	add_child(rb)
	rb.global_transform = st.xf.orthonormalized()
	# (it starts inside the car's box: no contact with that car until they are apart, else the solver's
	# depenetration flings it; EXCEPTION_S later the car collides with it again)
	_except_for(rb, car)
	# the struck part takes the car's push at the contact (a 1-D collision with RESTITUTION: the prop's speed along
	# the normal), with a lift off the bumper
	var mc := maxf(car.mass, 100.0)
	var dv := v_n * (1.0 + RESTITUTION) * mc / (mc + rb.mass)
	# (as velocities: an impulse on a body added this step meets its mass properties before the physics server has
	# computed them, and a 250 kg fence flew off at 1,300 m/s). The push at the contact below or beside the centre
	# turns it: w = r x dv / (r^2 + k^2), k^2 the box's radius of gyration about the centre (INFERRED shape)
	var dvv := n * dv + Vector3.UP * dv * 0.15
	var box: AABB = _groups_aabb(d, groups)
	var com := rb.global_transform * box.get_center()
	var r := at - com
	var k2 := box.size.length_squared() / 12.0
	rb.linear_velocity = dvv
	rb.angular_velocity = r.cross(dvv) / maxf(r.length_squared() + k2, 0.05)
	st.body = rb
	_prop_moved(st, true)
	st.sleep_t = 0.0
	_dynamic.append(st)
	_evict_dynamic()
	# what stays: a static mesh with its collision (a lamppost's base plate, a hydrant's pipe)
	if not stay.is_empty():
		var sb := StaticBody3D.new()
		sb.collision_layer = 1
		sb.collision_mask = 0
		_add_shapes(sb, d, stay)
		_attach_meshes(sb, d, stay)
		add_child(sb)
		sb.global_transform = st.xf.orthonormalized()
		st.stump = sb
		# (made under the car's nose: no contact with that car until EXCEPTION_S, as the broken piece)
		_except_for(sb, car)
	tp = _part("stump", tp)
	_knock(st)
	tp = _part("knock", tp)
	# the car: the momentum of breaking it (INFERRED: what the prop's strength took, at most the prop's share), a dent
	var take := minf(rb.mass * dv, minf(car.mass * v_n * 0.5, float(_struck_strength(d, st, at)[1]) * BREAK_K))
	car.apply_impulse(-n * take, at - car.global_position)
	if v_n > GtaVehicle.IMPACT_MIN_SPEED and not light and car_damage:
		# the dent and the crash sound (GtaVehicle._impact: 5-10 ms of re-skinning on the desktop proxy) a step later
		var p_local := car.global_transform.affine_inverse() * at
		var n_local := (car.global_basis.inverse() * -n).normalized()
		var wc: WeakRef = weakref(car)
		_later.append(func() -> void:
			var cc = wc.get_ref()
			if cc != null:
				(cc as GtaVehicle)._impact(p_local, n_local, minf(v_n * 0.5, 12.0)))
	tp = _part("car", tp)
	_effects(st, d, at, groups)
	_part("effects", tp)
	stats["breaks" if not light else "knocks"] += 1
	var us := Time.get_ticks_usec() - t0
	stats["hit_us_last"] = us
	stats["hit_us_max"] = maxi(int(stats["hit_us_max"]), us)
	FrameProbe.add("props.break", us)

## The break's effects: the archetype's (prop_physics.FX_BY_NAME; the hydrant's water spray stays on, looped, at the
## pipe), its lamps off (QuestLights), the material's impact sound.
func _effects(st: PropState, d: Dictionary, at: Vector3, groups: Array) -> void:
	var fx := str(d.get("fx", ""))
	if not fx.is_empty():
		var looped := fx == "ent_dst_gen_water_spray"
		var top := st.xf.origin + Vector3.UP * (0.45 if looped else 0.1)
		st.fx_handle = PtfxManager.of(self).start("core", fx, Transform3D(Basis(), top), 1.0, looped)
	if groups.size() > 0 and not (d.get("lights", []) as Array).is_empty():
		_lamps_off(st, d)
	var mat := -1
	for ch in d.get("children", []):
		if groups.has(int((ch as Dictionary).get("group", 0))) and (ch as Dictionary).has("shape"):
			mat = int(((ch as Dictionary)["shape"] as Dictionary).get("material", -1))
			break
	if mat >= 0:
		var md := Surfaces.material(mat)
		var snd := str(md.get("impact_hard", ""))
		if not snd.is_empty():
			Voice.play(Voice.table("world_sounds.json"), snd, self, at, false, 0.0, 4.0)

func _lamps_off(st: PropState, d: Dictionary) -> void:
	if _lights == null or not is_instance_valid(_lights):
		_lights = get_tree().get_first_node_in_group(&"quest_lights")
	if _lights == null or not _lights.has_method("lights_near"):
		return
	for lp in d.get("lights", []):
		var w: Vector3 = st.xf * Vector3(lp[0], lp[1], lp[2])
		for i in _lights.call("lights_near", w, 1.0):
			_lights.call("set_light_off", int(i), true)
			st.lights_off.append(int(i))

## Hidden from the merged map (the shaders' knock list).
func _knock(st: PropState) -> void:
	if st.knocked:
		return
	st.knocked = true
	_knocked.append(st)
	while _knocked.size() > KNOCK_MAX:
		# (the oldest goes back: the shaders hold KNOCK_MAX; never one in a hand)
		var old: PropState = null
		for k in _knocked:
			if not (k as PropState).held:
				old = k
				break
		if old == null:
			break
		_restore(old)
	_update_knock_list()

func _update_knock_list() -> void:
	var pts := PackedVector3Array()
	for i in mini(KNOCK_MAX, _knocked.size()):
		pts.append((_knocked[i] as PropState).pivot)
	KnockList.set_points(&"props", pts)

func _freeze(st: PropState) -> void:
	if st.body != null and is_instance_valid(st.body):
		st.body.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
		st.body.freeze = true
		stats["frozen"] += 1
	_dynamic.erase(st)

## Sleep -> freeze; colliders ahead of a car that went away go too.
func _age(dt: float) -> void:
	for i in range(_dynamic.size() - 1, -1, -1):
		var st: PropState = _dynamic[i]
		if st.body == null or not is_instance_valid(st.body):
			_dynamic.remove_at(i)
			continue
		if st.held:
			st.sleep_t = 0.0
			continue
		if st.body.sleeping or st.body.linear_velocity.length_squared() < 0.01 and st.body.angular_velocity.length_squared() < 0.01:
			st.sleep_t += dt
			if st.sleep_t > SLEEP_FREEZE_S:
				_freeze(st)
		else:
			st.sleep_t = 0.0
	for key in _state.keys():
		var st: PropState = _state[key]
		if st.collider != null and st.body == null:
			st.near_t += dt
			if st.near_t > 3.0:
				st.collider.queue_free()
				st.collider = null
		if st.collider == null and st.body == null and not st.knocked and st.lamps_out.is_empty():
			_state.erase(key)

func _restore_far(cam: Vector3) -> void:
	for i in range(_knocked.size() - 1, -1, -1):
		var st: PropState = _knocked[i]
		if st.pivot.distance_to(cam) > RESTORE_M and not st.held:
			_restore(st)

## Back to the merged map: bodies, the stump, the effect and the lamps' state go.
func _restore(st: PropState) -> void:
	for n in [st.body, st.stump, st.collider]:
		if n != null and is_instance_valid(n):
			(n as Node).queue_free()
	if st.body != null:
		_prop_moved(st, false)
	st.body = null
	st.stump = null
	st.collider = null
	if st.fx_handle != 0:
		PtfxManager.of(self).stop(st.fx_handle)
		st.fx_handle = 0
	if _lights != null and is_instance_valid(_lights):
		for i in st.lights_off:
			_lights.call("set_light_off", int(i), false)
	st.lights_off.clear()
	st.lamps_out.clear()
	_dynamic.erase(st)
	if st.knocked:
		st.knocked = false
		_knocked.erase(st)
		_update_knock_list()
		stats["restored"] += 1
	_state.erase(st.key)

# -- shooting out lamps (lights round 11-07) -------------------------------------------------------------------------
# The playtest 11-07: "shoot out lights in the world as in GTA V". The map's light props are fragments whose lamp is a
# group of its own (the game's data: prop_streetlight_01 Bulb_Glass, prop_ind_light_02a indlight2a_glass1..4,
# prop_streetlight_11c light11c_bulb1 / 2, prop_traffic_01a Bulb_glass, prop_worklight_* Bulb ...; 53 of the props
# layer's 67 lit archetypes) with the prop's lights beside it (doc "lights"). A bullet through that group's own bounds
# (its children's boxes, CombatHits.ray_box) breaks it, as the game breaks the glass group:
#   * its lights go out (QuestLights.set_light_off: the real light, pool, volume, the corona / distant sprite and its
#     share of the map's pre-baked light);
#   * the glass breaks with the game's own effects: core ent_dst_glass_bulb (the bulb's break), the bullet's glass
#     impact (bul_glass, VehicleHits' GLASS row) and the glass_smash sound;
#   * the prop leaves the merged map (the knock list) and is drawn without the broken group (and the groups under it)
#     once its meshes and texture are in: the lamp head stays, its glass is gone;
#   * it comes back with the rest of the map's broken props (RESTORE_M, KNOCK_MAX).
# A lamp group is one whose name says glass / bulb / lens (not a bulb head or arm) with one of the prop's lights within
# LAMP_LIGHT_M of its bounds; the lights it switches off are those. The bullet stops at the lamp (INFERRED). No new
# lights, no per-frame work while nothing is shot: the test runs per shot over the 8 m cells along the ray.
# QC_OLD_LAMPS=1: off (bullets pass the lamps as before).
const GROUP := &"breakable_props"
const LAMP_FX := "ent_dst_glass_bulb"   ## core ptfx (the game's bulb break)
const LAMP_LIGHT_M := 1.0
const LIGHTS_F := 17                   ## floats per light in QuestLights.data (lights.bin)
const LAMP_PAD := 0.05                  ## m round a lamp group's boxes (thin glass)
const LAMP_SWAP_WAIT_S := 2.0           ## the broken model's meshes / texture: at most this long, then drawn anyway
var shoot_lamps := OS.get_environment("QC_OLD_LAMPS") != "1"
var _lamp_pending: Array = []   ## [PropState, doc, seconds waited]
static var _lamp_re: RegEx
static var _lamp_not_re: RegEx

## The doc's lamp groups (cached): [{group, boxes: [[Transform3D, AABB]] (fragment frame), centre (fragment frame),
## lights: [their positions in the fragment frame]}].
static func lamp_groups(d: Dictionary) -> Array:
	if d.has("_lamps"):
		return d["_lamps"]
	if _lamp_re == null:
		_lamp_re = RegEx.create_from_string("(?i)glass|bulb|lens")
		_lamp_not_re = RegEx.create_from_string("(?i)head|arm")
	var out: Array = []
	var lights: Array = d.get("lights", [])
	if not lights.is_empty() and not lights[0] is Array:
		lights = [lights]
	var groups: Array = d.get("groups", [])
	if not d.has("_kids"):
		_prepare_doc(d)
	for g in range(1, groups.size()):
		var nm := str((groups[g] as Dictionary).get("name", ""))
		if _lamp_re.search(nm) == null or _lamp_not_re.search(nm) != null:
			continue
		var boxes: Array = []
		var bb := AABB()
		for k in d.get("_kids", []):
			if int(k[2]) == g and int(k[3]) >= 0:
				boxes.append([k[0], k[1]])
				var wb: AABB = (k[0] as Transform3D) * (k[1] as AABB)
				bb = wb if boxes.size() == 1 else bb.merge(wb)
		if boxes.is_empty():
			continue
		out.append({"group": g, "boxes": boxes, "centre": bb.get_center(), "lights": [], "_bb": bb})
	# each light goes with its nearest lamp group (within LAMP_LIGHT_M of its bounds): two bulbs side by side
	# (prop_streetlight_11c) each keep their own lights
	for lp in lights:
		var p := Vector3(float(lp[0]), float(lp[1]), float(lp[2]))
		var best := -1
		var bd := LAMP_LIGHT_M
		for k in out.size():
			var bb2: AABB = out[k]["_bb"]
			var dd := (p.clamp(bb2.position, bb2.end) - p).length()
			if dd <= bd:
				bd = dd
				best = k
		if best >= 0:
			(out[best]["lights"] as Array).append(p)
	out = out.filter(func(e: Dictionary) -> bool: return not (e["lights"] as Array).is_empty())
	d["_lamps"] = out
	return out

## A tile's cells that hold a light prop with lamp groups ("lamps": cell -> its placement ids): the shot test looks at
## those only. Their archetypes' meshes and texture are read now (a few of the 53 lamp archetypes per tile), so a shot
## lamp's broken model is drawn in the frames after the shot, not once they stream in (the glass would glow meanwhile).
func _index_lamps(tile: Dictionary) -> void:
	var rows: PackedFloat32Array = tile["rows"]
	var lc := {}
	for cell in (tile["cells"] as Dictionary):
		var ids := PackedInt32Array()
		for i in (tile["cells"] as Dictionary)[cell]:
			var a := int(rows[i * 13])
			var d: Dictionary = _arch.get(a, {})
			if d.is_empty() or (d.get("lights", []) as Array).is_empty() or lamp_groups(d).is_empty():
				continue
			ids.append(i)
			_request_tex(a)
			_request_arrays(d)
		if not ids.is_empty():
			lc[cell] = ids
	tile["lamps"] = lc

## The nearest lamp group a bullet from `origin` along `dir` (unit) meets within `max_t` m: {t, normal, key, arch, xf,
## lamp} or {} (none, or switched off).
func shoot(origin: Vector3, dir: Vector3, max_t: float) -> Dictionary:
	if not shoot_lamps or _tiles.is_empty() or max_t <= 0.0:
		return {}
	var t0 := Time.get_ticks_usec()
	var tsz := float(_index.get("tile", 128.0))
	var seen := {}
	var best := {}
	var bt := max_t
	var pad := Vector3.ONE * LAMP_PAD
	var steps := int(ceil(max_t / (CELL * 0.5)))
	for s in steps + 1:
		var p := origin + dir * minf(s * CELL * 0.5, max_t)
		var c := Vector2i(int(floor(p.x / CELL)), int(floor(p.z / CELL)))
		# (the cell of a placement is its origin's: a lamp head reaches ~5 m from its post)
		for dx in [-1, 0, 1]:
			for dz in [-1, 0, 1]:
				var cell := Vector2i(c.x + dx, c.y + dz)
				if seen.has(cell):
					continue
				seen[cell] = true
				var tk := Vector2i(int(floor(cell.x * CELL / tsz)), int(floor(cell.y * CELL / tsz)))
				var tile: Dictionary = _tiles.get(tk, {})
				if tile.is_empty():
					continue
				var ids: PackedInt32Array = (tile.get("lamps", {}) as Dictionary).get(cell, PackedInt32Array())
				if ids.is_empty():
					continue
				var rows: PackedFloat32Array = tile["rows"]
				for i in ids:
					var o := i * 13
					var a := int(rows[o])
					var d: Dictionary = _arch.get(a, {})
					if d.is_empty():
						continue
					var lamps := lamp_groups(d)
					if lamps.is_empty():
						continue
					var key := "%d,%d,%d" % [tk.x, tk.y, i]
					var st: PropState = _state.get(key)
					if st != null and st.body != null:
						continue   # (a car broke it: its pieces are bodies)
					var pxf := Transform3D(Vector3(rows[o + 1], rows[o + 2], rows[o + 3]), Vector3(rows[o + 4], rows[o + 5], rows[o + 6]),
						Vector3(rows[o + 7], rows[o + 8], rows[o + 9]), Vector3(rows[o + 10], rows[o + 11], rows[o + 12]))
					for lm in lamps:
						var lamp: Dictionary = lm
						if st != null and st.lamps_out.has(int(lamp["group"])):
							continue
						for bx in lamp["boxes"]:
							var b: AABB = bx[1]
							var r := CombatHits.ray_box(pxf * (bx[0] as Transform3D), b.position - pad, b.end + pad, origin, dir)
							if not r.is_empty() and float(r["t"]) < bt:
								bt = float(r["t"])
								best = {"t": bt, "normal": r["normal"], "key": key, "arch": a, "xf": pxf, "lamp": lamp}
	stats["shoot_us_last"] = Time.get_ticks_usec() - t0
	FrameProbe.add("props.shoot", Time.get_ticks_usec() - t0)
	return best

## The lamp groups of the loaded light props within `r` m of `p` (tests, captures): [{key, arch, name, xf, lamp,
## centre (world), out}], nearest first.
func lamps_near(p: Vector3, r: float) -> Array:
	var out: Array = []
	var tsz := float(_index.get("tile", 128.0))
	var reach := int(ceil(r / CELL))
	var c := Vector2i(int(floor(p.x / CELL)), int(floor(p.z / CELL)))
	for dx in range(-reach, reach + 1):
		for dz in range(-reach, reach + 1):
			var cell := Vector2i(c.x + dx, c.y + dz)
			var tk := Vector2i(int(floor(cell.x * CELL / tsz)), int(floor(cell.y * CELL / tsz)))
			var tile: Dictionary = _tiles.get(tk, {})
			if tile.is_empty():
				continue
			var rows: PackedFloat32Array = tile["rows"]
			for i in (tile["cells"] as Dictionary).get(cell, PackedInt32Array()):
				var o: int = i * 13
				var d: Dictionary = _arch.get(int(rows[o]), {})
				if d.is_empty() or (d.get("lights", []) as Array).is_empty():
					continue
				var pxf := Transform3D(Vector3(rows[o + 1], rows[o + 2], rows[o + 3]), Vector3(rows[o + 4], rows[o + 5], rows[o + 6]),
					Vector3(rows[o + 7], rows[o + 8], rows[o + 9]), Vector3(rows[o + 10], rows[o + 11], rows[o + 12]))
				var key := "%d,%d,%d" % [tk.x, tk.y, i]
				var st: PropState = _state.get(key)
				for lm in lamp_groups(d):
					var w: Vector3 = pxf * (lm["centre"] as Vector3)
					if w.distance_to(p) <= r:
						out.append({"key": key, "arch": int(rows[o]), "name": str(d.get("name", "")), "xf": pxf, "lamp": lm,
							"centre": w, "out": st != null and st.lamps_out.has(int(lm["group"]))})
	out.sort_custom(func(a, b) -> bool: return (a["centre"] as Vector3).distance_to(p) < (b["centre"] as Vector3).distance_to(p))
	return out

## A lamp `hit` (shoot()'s) breaks: its lights out, the glass effects, the prop drawn without the lamp group.
func break_lamp(hit: Dictionary, shooter: Node = null, info: Dictionary = {}) -> void:
	var key := str(hit.get("key", ""))
	var a := int(hit.get("arch", -1))
	var d: Dictionary = _arch.get(a, {})
	if key.is_empty() or d.is_empty():
		return
	var st: PropState = _state.get(key)
	if st == null:
		st = PropState.new()
		st.key = key
		st.arch = a
		st.xf = hit["xf"]
		st.pivot = st.xf.origin
		_state[key] = st
	var lamp: Dictionary = hit["lamp"]
	var g := int(lamp["group"])
	if st.lamps_out.has(g):
		return
	st.lamps_out.append(g)
	if _lights == null or not is_instance_valid(_lights):
		_lights = get_tree().get_first_node_in_group(&"quest_lights")
	if _lights != null and _lights.has_method("lights_near"):
		# each of the lamp's lights: the map light nearest it (and any at the same spot: lights.bin repeats some), not a
		# neighbouring bulb's within the radius
		var ld: PackedFloat32Array = _lights.get("data")
		for lp in lamp["lights"]:
			var w: Vector3 = st.xf * (lp as Vector3)
			var near: PackedInt32Array = _lights.call("lights_near", w, LAMP_LIGHT_M)
			var dmin := INF
			for li in near:
				dmin = minf(dmin, w.distance_to(Vector3(ld[li * LIGHTS_F], ld[li * LIGHTS_F + 1], ld[li * LIGHTS_F + 2])))
			for li in near:
				if w.distance_to(Vector3(ld[li * LIGHTS_F], ld[li * LIGHTS_F + 1], ld[li * LIGHTS_F + 2])) <= dmin + 0.1 and not st.lights_off.has(int(li)):
					_lights.call("set_light_off", int(li), true)
					st.lights_off.append(int(li))
	var at: Vector3 = st.xf * (lamp["centre"] as Vector3)
	var mgr := PtfxManager.of(self)
	mgr.start("core", LAMP_FX, Transform3D(Basis(), at))
	var pos: Vector3 = hit.get("position", at)
	var nrm: Vector3 = hit.get("normal", Vector3.UP)
	var wi: Dictionary = VehicleHits.info_for("GLASS", info) if VehicleHits.exists() else {}
	mgr.start("core", str(wi.get("fx", "bul_glass")), Transform3D(CombatHits._basis_y(nrm), pos), float(wi.get("fx_scale", 1.0)))
	WeaponAudio.play(self, WeaponAudio.named("glass_smash"), at, 0.0, 4.0, 120.0)
	_request_tex(a)
	_request_arrays(d)
	_lamp_pending.append([st, d, 0.0])
	stats["lamps"] = int(stats.get("lamps", 0)) + 1

## The shot lamps' broken models once their meshes and texture are in (or LAMP_SWAP_WAIT_S on).
func _poll_lamps(dt: float) -> void:
	for k in range(_lamp_pending.size() - 1, -1, -1):
		var e: Array = _lamp_pending[k]
		var st: PropState = e[0]
		var d: Dictionary = e[1]
		e[2] = float(e[2]) + dt
		if _state.get(st.key) != st or st.lamps_out.is_empty() or st.body != null:
			_lamp_pending.remove_at(k)   # (put back or broken by a car meanwhile)
			continue
		var arrays_in := not d.has("_arr_task") or WorkerThreadPool.is_task_completed(int(d["_arr_task"]))
		if (_tex_ready(d) == null or not arrays_in) and float(e[2]) < LAMP_SWAP_WAIT_S:
			continue
		_lamp_pending.remove_at(k)
		_swap_lamp(st, d)

## The prop drawn without its shot lamp groups (and the groups under them), hidden from the merged map.
func _swap_lamp(st: PropState, d: Dictionary) -> void:
	var t0 := Time.get_ticks_usec()
	var gone: Array = []
	for g in st.lamps_out:
		for s in _subtree(d, int(g)):
			if not gone.has(s):
				gone.append(s)
	var stay: Array = _all_groups(d).filter(func(g): return not gone.has(g))
	if st.stump != null and is_instance_valid(st.stump):
		st.stump.queue_free()
	var n := Node3D.new()
	n.name = "ShotLamp"
	_attach_meshes(n, d, stay)
	add_child(n)
	n.global_transform = st.xf.orthonormalized()
	st.stump = n
	_knock(st)
	FrameProbe.add("props.lamp_swap", Time.get_ticks_usec() - t0)

## Per-part cost of the last break (stats "last_<part>_us"; FrameProbe "props.break.<part>").
func _part(what: String, since: int) -> int:
	var now := Time.get_ticks_usec()
	stats["last_%s_us" % what] = now - since
	FrameProbe.add("props.break." + what, now - since)
	return now

func knocked_count() -> int:
	return _knocked.size()

func dynamic_count() -> int:
	return _dynamic.size()

## MAX_DYNAMIC: the oldest live bodies freeze where they are (never one in a hand).
func _evict_dynamic() -> void:
	var i := 0
	while _dynamic.size() > MAX_DYNAMIC and i < _dynamic.size():
		var st: PropState = _dynamic[i]
		if st.held:
			i += 1
			continue
		_freeze(st)   # (removes it from _dynamic)

# -- the hands (Hand pickup, an optional mode: scripts/physics/hand_pickup.gd) ----------------------------------------
# Nothing here runs per frame: HandPickup asks on a grip press (the 8 m cells round one hand) and, while a body it threw
# is still fast, along that body's sweep. A prop taken in hand leaves the merged map exactly as a knocked one (the knock
# list, the props' foot collision off) and is one RigidBody of all its groups with the game's masses and bounds; let go,
# it is a knocked prop like any other (sleep -> freeze, MAX_DYNAMIC, put back beyond RESTORE_M).
## a hand-owned body's layer / mask: the knocked props' layer; it meets the world, the other knocked props and the
## standing props' foot collision (PropColliders.FOOT_LAYER: a held cone does not pass through a lamppost)
const HAND_MASK := 1 | PROP_LAYER | (1 << 12)
## the cells a hand looks in: its own and those within this of it (a placement's cell is its origin's)
const HAND_CELL_PAD := 1.5

## The prop a hand at `p` closes on: the nearest within `r` m of its bounds, a live / frozen knocked body first (they
## may lie far from their placement's cell), else a loose placement of the 8 m cells round `p`. {} for none; else
## {key, arch, xf, doc, st (PropState or null), dist, mass}.
func hand_find(p: Vector3, r: float) -> Dictionary:
	if _tiles.is_empty() and _knocked.is_empty():
		return {}
	var t0 := Time.get_ticks_usec()
	var best := {}
	var bd := r
	var seen := {}
	for lst in [_dynamic, _knocked]:
		for s in lst:
			var st: PropState = s
			if seen.has(st) or st.body == null or not is_instance_valid(st.body):
				continue
			seen[st] = true
			var d: Dictionary = _arch.get(st.arch, {})
			if d.is_empty():
				continue
			var dd := _dist_doc(d, st.body.global_transform, p)
			if dd <= bd:
				bd = dd
				best = {"key": st.key, "arch": st.arch, "xf": st.body.global_transform, "doc": d, "st": st, "dist": dd,
					"mass": st.body.mass}
	var tsz := float(_index.get("tile", 128.0))
	var pad := r + HAND_CELL_PAD
	var c0 := Vector2i(int(floor((p.x - pad) / CELL)), int(floor((p.z - pad) / CELL)))
	var c1 := Vector2i(int(floor((p.x + pad) / CELL)), int(floor((p.z + pad) / CELL)))
	for cx in range(c0.x, c1.x + 1):
		for cz in range(c0.y, c1.y + 1):
			var cell := Vector2i(cx, cz)
			var tk := Vector2i(int(floor(cx * CELL / tsz)), int(floor(cz * CELL / tsz)))
			var tile: Dictionary = _tiles.get(tk, {})
			if tile.is_empty():
				continue
			var ids: PackedInt32Array = (tile["cells"] as Dictionary).get(cell, PackedInt32Array())
			var rows: PackedFloat32Array = tile["rows"]
			for i in ids:
				var o := i * 13
				var a := int(rows[o])
				var d: Dictionary = _arch.get(a, {})
				if not _hand_takes(d):
					continue
				var key := "%d,%d,%d" % [tk.x, tk.y, i]
				var st: PropState = _state.get(key)
				if st != null and (st.knocked or st.body != null or not st.lamps_out.is_empty()):
					continue   # (a body: above; a stump or a shot lamp: not loose any more)
				var pxf := Transform3D(Vector3(rows[o + 1], rows[o + 2], rows[o + 3]), Vector3(rows[o + 4], rows[o + 5], rows[o + 6]),
					Vector3(rows[o + 7], rows[o + 8], rows[o + 9]), Vector3(rows[o + 10], rows[o + 11], rows[o + 12]))
				if not d.has("_aabb"):
					_prepare_doc(d)
				if not (pxf * (d["_aabb"] as AABB)).grow(r).has_point(p):
					continue
				var dd := _dist_doc(d, pxf, p)
				if dd <= bd:
					bd = dd
					best = {"key": key, "arch": a, "xf": pxf, "doc": d, "st": st, "dist": dd, "mass": _doc_mass(d)}
	FrameProbe.add("props.hand_find", Time.get_ticks_usec() - t0)
	return best

## What a hand can take: a loose prop (root strength 0: the game moves it with any push), not a door. Fences
## (breakable roots) and anchored props stay where they stand.
static func _hand_takes(d: Dictionary) -> bool:
	return not d.is_empty() and str(d.get("class", "")) == BREAKABLE_LOOSE and (int(d.get("flags", 0)) & DOOR_FLAG) == 0

static func _doc_mass(d: Dictionary) -> float:
	var m := 0.0
	for ch in d.get("children", []):
		m += float((ch as Dictionary).get("mass", 0.0))
	return m if m > 0.0 else float(d.get("mass", 10.0))

## Distance from `p` (world) to the doc's children's boxes placed by `xf` (0 inside).
static func _dist_doc(d: Dictionary, xf: Transform3D, p: Vector3) -> float:
	if not d.has("_kids"):
		_prepare_doc(d)
	var local := xf.affine_inverse() * p
	var best := INF
	for k in d["_kids"]:
		var q: Vector3 = (k[0] as Transform3D).affine_inverse() * local
		var b: AABB = k[1]
		best = minf(best, (q.clamp(b.position, b.end) - q).length())
	return best

## The prop's textures and meshes started (a hand closing on it: the grip's first travel, before the grab).
func hand_prefetch(c: Dictionary) -> void:
	if c.is_empty():
		return
	_request_tex(int(c["arch"]))
	_request_arrays(c["doc"])

## The prop `c` (hand_find's) as a body in a hand: a placement promoted (the whole prop, all its groups: hidden from the
## merged map, its foot collision off), or a knocked body woken. Marked held. null when it cannot be.
func hand_take(c: Dictionary) -> PropState:
	if c.is_empty():
		return null
	var st: PropState = c.get("st")
	var d: Dictionary = c["doc"]
	if st != null and st.body != null and is_instance_valid(st.body):
		st.body.freeze = false
		st.body.sleeping = false
		st.body.collision_layer = PROP_LAYER
		st.body.collision_mask = HAND_MASK
		if not _dynamic.has(st):
			_dynamic.append(st)
		st.held = true
		st.sleep_t = 0.0
		_evict_dynamic()
		return st
	var t0 := Time.get_ticks_usec()
	var key := str(c["key"])
	if st == null:
		st = PropState.new()
		st.key = key
		st.arch = int(c["arch"])
		st.xf = c["xf"]
		st.pivot = st.xf.origin
		_state[key] = st
	if st.collider != null and is_instance_valid(st.collider):
		st.collider.queue_free()
		st.collider = null
	hand_prefetch(c)
	var tb := _hand_part("prefetch", t0)
	var rb := _hand_body(d, _all_groups(d))
	add_child(rb)
	rb.global_transform = st.xf.orthonormalized()
	tb = _hand_part("body", tb)
	st.body = rb
	st.held = true
	st.sleep_t = 0.0
	_prop_moved(st, true)
	_dynamic.append(st)
	_evict_dynamic()
	_knock(st)
	_hand_part("knock", tb)
	stats["hand_takes"] = int(stats.get("hand_takes", 0)) + 1
	var us := Time.get_ticks_usec() - t0
	stats["hand_take_us_max"] = maxi(int(stats.get("hand_take_us_max", 0)), us)
	FrameProbe.add("props.hand_take", us)
	return st

## (stats "hand_<part>_us_max" / FrameProbe "props.hand.<part>": the hands' promotions in parts)
func _hand_part(what: String, since: int) -> int:
	var now := Time.get_ticks_usec()
	var k := "hand_%s_us_max" % what
	stats[k] = maxi(int(stats.get(k, 0)), now - since)
	FrameProbe.add("props.hand." + what, now - since)
	return now

## A body of `groups` (all: the whole prop) for the hands or a prop they knock: the game's masses and bounds.
func _hand_body(d: Dictionary, groups: Array) -> RigidBody3D:
	var rb := RigidBody3D.new()
	var m := 0.0
	for ch in d.get("children", []):
		if groups.has(int((ch as Dictionary).get("group", 0))):
			m += float((ch as Dictionary).get("mass", 0.0))
	if m <= 0.0:
		m = float(d.get("mass", 10.0))
	rb.mass = clampf(m, 0.5, 5000.0)
	rb.can_sleep = true
	rb.continuous_cd = m < 30.0
	rb.collision_layer = PROP_LAYER
	rb.collision_mask = HAND_MASK
	var pm := PhysicsMaterial.new()
	pm.friction = 0.7
	pm.bounce = 0.1
	rb.physics_material_override = pm
	if _add_shapes(rb, d, groups) == 0:
		var cs := CollisionShape3D.new()
		var bx := BoxShape3D.new()
		bx.size = (d["_aabb"] as AABB).size
		cs.shape = bx
		cs.position = (d["_aabb"] as AABB).get_center()
		rb.add_child(cs)
	var tm := Time.get_ticks_usec()
	_attach_meshes(rb, d, groups)
	_hand_part("meshes", tm)
	return rb

## Let go: a knocked prop like any other from here (sleep -> freeze, MAX_DYNAMIC, RESTORE_M).
func hand_release(st: PropState) -> void:
	if st == null:
		return
	st.held = false
	st.sleep_t = 0.0
	if st.body != null and is_instance_valid(st.body) and not _dynamic.has(st):
		_dynamic.append(st)
	_evict_dynamic()

## A body the hands swing or threw, moving at `v`: the light loose props its swept box reaches this step are knocked
## (promoted; the 1-D collision of the two masses with RESTITUTION along the body's travel; the body keeps the rest of
## its momentum). The cells under the sweep only. Returns how many it knocked.
func hand_sweep(body: RigidBody3D, own: PropState, dt: float) -> int:
	if _tiles.is_empty() or body == null or not is_instance_valid(body):
		return 0
	var v := body.linear_velocity
	if v.length_squared() < 1.0:
		return 0
	var t0 := Time.get_ticks_usec()
	var d0: Dictionary = _arch.get(own.arch, {}) if own != null else {}
	var bb: AABB = d0.get("_aabb", AABB(Vector3(-0.2, -0.2, -0.2), Vector3(0.4, 0.4, 0.4)))
	var box := body.global_transform * bb
	box = box.merge(AABB(box.position + v * dt * 2.0, box.size)).grow(0.03)
	var tsz := float(_index.get("tile", 128.0))
	var c0 := Vector2i(int(floor((box.position.x - HAND_CELL_PAD) / CELL)), int(floor((box.position.z - HAND_CELL_PAD) / CELL)))
	var c1 := Vector2i(int(floor((box.end.x + HAND_CELL_PAD) / CELL)), int(floor((box.end.z + HAND_CELL_PAD) / CELL)))
	var n := 0
	for cx in range(c0.x, c1.x + 1):
		for cz in range(c0.y, c1.y + 1):
			var cell := Vector2i(cx, cz)
			var tk := Vector2i(int(floor(cx * CELL / tsz)), int(floor(cz * CELL / tsz)))
			var tile: Dictionary = _tiles.get(tk, {})
			if tile.is_empty():
				continue
			var ids: PackedInt32Array = (tile["cells"] as Dictionary).get(cell, PackedInt32Array())
			var rows: PackedFloat32Array = tile["rows"]
			for i in ids:
				var o := i * 13
				var a := int(rows[o])
				var d: Dictionary = _arch.get(a, {})
				if not _hand_takes(d) or _doc_mass(d) >= HEAVY_KG:
					continue
				var key := "%d,%d,%d" % [tk.x, tk.y, i]
				var st: PropState = _state.get(key)
				if st != null and (st.knocked or st.body != null or not st.lamps_out.is_empty()):
					continue
				var pxf := Transform3D(Vector3(rows[o + 1], rows[o + 2], rows[o + 3]), Vector3(rows[o + 4], rows[o + 5], rows[o + 6]),
					Vector3(rows[o + 7], rows[o + 8], rows[o + 9]), Vector3(rows[o + 10], rows[o + 11], rows[o + 12]))
				if not d.has("_aabb"):
					_prepare_doc(d)
				if not (pxf * (d["_aabb"] as AABB)).intersects(box):
					continue
				if st == null:
					st = PropState.new()
					st.key = key
					st.arch = a
					st.xf = pxf
					st.pivot = pxf.origin
					_state[key] = st
				_request_tex(a)
				var tb := Time.get_ticks_usec()
				var rb := _hand_body(d, _all_groups(d))
				add_child(rb)
				_hand_part("body", tb)
				rb.global_transform = pxf.orthonormalized()
				var m1 := body.mass
				var vn := v.length()
				var dir := v / vn
				var dv := vn * (1.0 + RESTITUTION) * m1 / (m1 + rb.mass)
				rb.linear_velocity = dir * dv + Vector3.UP * dv * 0.15
				var c := rb.global_transform * (d["_aabb"] as AABB).get_center()
				var r := body.global_position - c
				rb.angular_velocity = r.cross(dir * dv) / maxf(r.length_squared() + (d["_aabb"] as AABB).size.length_squared() / 12.0, 0.05)
				body.linear_velocity = v - dir * dv * rb.mass / m1
				v = body.linear_velocity
				st.body = rb
				st.sleep_t = 0.0
				_prop_moved(st, true)
				_dynamic.append(st)
				_evict_dynamic()
				tb = Time.get_ticks_usec()
				_knock(st)
				tb = _hand_part("knock", tb)
				impact_sound(d, c)
				_hand_part("sound", tb)
				stats["knocks"] += 1
				n += 1
				if v.length_squared() < 1.0:
					FrameProbe.add("props.hand_sweep", Time.get_ticks_usec() - t0)
					return n
	FrameProbe.add("props.hand_sweep", Time.get_ticks_usec() - t0)
	return n

## The prop's material impact sound at `at` (the break's: the first child shape's material, impact_hard).
func impact_sound(d: Dictionary, at: Vector3, gain_db := 0.0) -> void:
	for ch in d.get("children", []):
		if (ch as Dictionary).has("shape"):
			var mat := int(((ch as Dictionary)["shape"] as Dictionary).get("material", -1))
			if mat < 0:
				return
			var snd := str(Surfaces.material(mat).get("impact_hard", ""))
			if not snd.is_empty() and is_inside_tree():
				Voice.play(Voice.table("world_sounds.json"), snd, self, at, false, gain_db, 4.0)
			return
