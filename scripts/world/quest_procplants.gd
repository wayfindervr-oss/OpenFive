extends Node3D
## GTA V's procedural plants (quality "high", desktop side path): the tall
## grass blades, weeds and tufts the game scatters on collision triangles by
## their procedural tag (procedural.meta plant infos; plantsmgr models and
## textures). Data: converter/build_quest_procplants.py
## (gamedata/quest_procplants: 256 m tiles of tagged triangles, the plant
## infos, models.bin, tex/*.png). The scatter runs here around the camera,
## per 16 m cell, deterministically (gta5/procplants.py is the reference: the
## same hashes, counts and positions; converter/tests/test_procplants.py and
## scripts/tests/test_procplants.gd hold the shared golden values).
## `QC_PLANTS=0` turns the layer off, `QC_PLANTS_DIST` sets the radius.
##
## The game's rules kept here (gta5/procplants.py has the interpretations):
## * plants per m2 = (Density + DensityRange u) x the ground's density weight;
## * scale XY / Z = ScaleXY / Z x (1 + variation (2u - 1)) x the ground scale terms;
## * brightness (Intensity + IntensityVar u) / 255; Color tints the texture;
## * the plant's footprint follows the ground (skewed, not tilted) unless the
##   info has NOGROUNDSKEW_LOD0.
## Not from the data: the yaw (uniform), the draw radius (30 m, faded from
## 22 m), no wind or micro-movement, only LOD0 infos and `high` drawables.
##
## Procedural objects (step 1 round 9): the litter, leaves, cups, cans and
## stones of procedural.meta's procObjInfos, on the same tagged triangles by
## the tag's procObjTag (gta5/procplants.py scatter_objects is the reference:
## 1 / Spacing^2 per m2 x the ground's density weight, rotation / scale / Z
## offset uniform in the rows' ranges, PROCOBJ_ALIGN_OBJ on the triangle
## normal), drawn with the desktop GTA materials within each row's
## MaxDistance (MinDistance, the tint palette range and PlantTag unused).
## `QC_PROCOBJ=0` turns them off; `QC_PLANTS_ROOT=<dir>` reads another build.
##
## Headset presets (normal / high / very_high, step 1 round 10): the pack copy
## (gamedata/quest/layers/plants, converter/build_quest_layers.py), the same
## scatter within HS_RADIUS (10-12 m; the plants' fade from 0.75 of it), the
## objects within min(MaxDistance, HS_RADIUS); every plant in range baked into
## one mesh (quest_procplant_merged.gdshader: the plantsmgr textures as one
## array) and every object into another (quest_procobj_merged.gdshader), so
## two draws in all (desktop: one per plant info and one per object row).
## The meshes are rebuilt when the camera moves HS_REBUILD_M or cells arrive.
## Plants keep their `high` drawables: plantsmgr's `_lod1` drawables are the
## game's LOD1 band (a different plant info set: 7 m patches, `txgrass*_lod1`),
## not a cheaper copy of the same plant (FORMATS.md). Objects take their
## drawable's `med` past its first LOD distance; no object shadows.

const LayerAssets := preload("res://scripts/world/layer_assets.gd")
const SH_HS_PLANT := preload("res://scripts/world/shaders/quest_procplant_merged.gdshader")
const SH_HS_OBJ := preload("res://scripts/world/shaders/quest_procobj_merged.gdshader")
const HS_RADIUS := {"normal": 10.0, "high": 11.0, "very_high": 12.0}
const HS_REBUILD_M := 2.0

const ROOT := "res://gamedata/quest_procplants"
const SH := preload("res://scripts/world/shaders/quest_procplant.gdshader")
const Materials := preload("res://scripts/world/gta_materials.gd")
const OBJ_HASH_BASE := 100000
const ALIGN_OBJ := 1
const CAST_SHADOW := 16
const OBJ_MAX_DIST := 50.0
const CELL := 16.0
## headset: 8 m cells (a cell is scattered in one frame: a quarter of the work)
const HS_CELL := 8.0
## headset: the merged meshes are built over frames, this much per frame (us)
const HS_BUILD_US := 1500
const CHECK_S := 0.2
const REBUILD_M := 3.0
const LOD0 := 1
const NOGROUNDSKEW_LOD0 := 256
const SCALE_Q := 64.0
const M32 := 0xFFFFFFFF

var tile := 256.0
var radius := 30.0
var plants: Array = []              ## plant infos (index.json order)
var tag_plants: Array = []          ## procedural tag -> PackedInt32Array of LOD0 plant indices
var _present := {}
var _tiles := {}                    ## "tx_ty" -> tile dictionary
var _cells := {}                    ## Vector2i -> {plant index: PackedFloat32Array rows} (or null: pending)
var _pending: Array[Vector2i] = []
var _models := {}                   ## model id -> {"mesh": ArrayMesh arrays, "height": float, "alpha": float}
var _textures := {}
var _materials := {}                ## plant index -> ShaderMaterial
var _mesh_cache := {}               ## plant index -> Mesh
var _nodes := {}                    ## plant index -> MultiMeshInstance3D
var _t := 0.0
var _built_at := Vector3.INF
var _dirty := false
var instances_shown := 0
var root := ROOT
var objs: Array = []                ## procedural object rows (index.json "objects")
var tag_objs: Array = []            ## procedural tag -> PackedInt32Array of object indices
var obj_radius := 0.0               ## cells scattered for objects within this (largest MaxDistance used)
var _obj_models := {}               ## model name -> [ArrayMesh, has shadow] (or null)
var _ocells := {}                   ## Vector2i -> {object index: PackedFloat32Array rows of 12} (or null: pending)
var _opending: Array[Vector2i] = []
var _onodes := {}                   ## object index -> MultiMeshInstance3D
var _mats = null
var objects_shown := 0
var headset := false
var _hs_index := {}               ## index.json "headset"
var _hs_meshes := {}              ## meshes.bin record name -> arrays
var _hs_soup := {}                ## "p<plant index>" / "o<model>|<lod>" -> soup arrays (+ per-info constants)
var _hs_plant_node: MeshInstance3D
var _hs_obj_node: MeshInstance3D
var _hs_plant_mat: ShaderMaterial
var _hs_obj_mat: ShaderMaterial
var build_ms := 0.0               ## headset: last rebuild time (ms, summed over its frames)
var cell_m := CELL
var _job := {}                    ## headset: the mesh build in progress

func _ready() -> void:
	if OS.get_environment("QC_PLANTS") == "0":
		return
	headset = LayerAssets.headset()
	if headset:
		root = LayerAssets.root() + "/plants"
		radius = float(LayerAssets.preset(HS_RADIUS, 10.0)) * LayerAssets.grass_scale()
		cell_m = HS_CELL
	elif OS.has_feature("template") or not LayerAssets.is_high():
		return
	if OS.has_environment("QC_PLANTS_ROOT"):
		root = OS.get_environment("QC_PLANTS_ROOT")
	if not load_index(root):
		return
	if OS.has_environment("QC_PLANTS_DIST"):
		radius = maxf(float(OS.get_environment("QC_PLANTS_DIST")), 4.0)
	if OS.get_environment("QC_PROCOBJ") == "0":
		objs = []
		tag_objs = []
		obj_radius = 0.0
	if headset:
		if not _hs_init():
			_present.clear()
			return
		print("[plants] %d tiles, %d plant infos, %d object rows within %.0f m (headset: %s, radius %.0f m, merged)" % [_present.size(), plants.size(), objs.size(), obj_radius, root, radius])
		return
	_load_models(root + "/models.bin")
	print("[plants] %d tiles, %d plant infos, %d models, %d object rows within %.0f m (desktop side path, radius %.0f m)" % [_present.size(), plants.size(), _models.size(), objs.size(), obj_radius, radius])

## index.json -> plant infos and the tag table; false when absent.
func load_index(root: String) -> bool:
	if not FileAccess.file_exists(root + "/index.json"):
		return false
	var d = JSON.parse_string(FileAccess.get_file_as_string(root + "/index.json"))
	if not d is Dictionary:
		return false
	tile = float(d.get("tile", 256.0))
	plants = d.get("plants", [])
	objs = d.get("objects", [])
	var have := {}
	for n in d.get("object_models", []):
		have[String(n)] = true
	tag_plants.clear()
	tag_objs.clear()
	obj_radius = 0.0
	for row in d.get("tags", []):
		var ids := PackedInt32Array()
		for i in row[1]:
			if int(plants[int(i)]["flags"]) & LOD0:
				ids.append(int(i))
		tag_plants.append(ids)
		var oids := PackedInt32Array()
		if (row as Array).size() > 2:
			for i in row[2]:
				if have.has(String(objs[int(i)]["model"])):
					oids.append(int(i))
					obj_radius = maxf(obj_radius, minf(float(objs[int(i)]["dist"][1]), OBJ_MAX_DIST))
		tag_objs.append(oids)
	_present.clear()
	for k in d.get("tiles", []):
		_present[String(k)] = true
	return true

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("plants", Time.get_ticks_usec() - t0)

func _process_body(delta: float) -> void:
	if _present.is_empty():
		return
	if not _job.is_empty():
		_hs_step()
	# one pending cell per frame (a cell is a few thousand plants)
	if not _pending.is_empty():
		var c: Vector2i = _pending.pop_back()
		if _cells.has(c) and _cells[c] == null:
			_cells[c] = scatter_cell(c)
			_dirty = true
	elif not _opending.is_empty():
		var c: Vector2i = _opending.pop_back()
		if _ocells.has(c) and _ocells[c] == null:
			_ocells[c] = scatter_cell_objects(c)
			_dirty = true
	_t -= delta
	if _t > 0.0:
		return
	_t = CHECK_S
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	update_at(cam.global_position)

## Cells around p (Godot world): request the missing ones, rebuild the
## MultiMeshes when the camera moved or cells arrived.
func update_at(p: Vector3, immediate: bool = false) -> void:
	var g := Vector2(p.x, -p.z)
	var want := {}
	for cx in range(floori((g.x - radius) / cell_m), floori((g.x + radius) / cell_m) + 1):
		for cy in range(floori((g.y - radius) / cell_m), floori((g.y + radius) / cell_m) + 1):
			var c := Vector2i(cx, cy)
			var near := Vector2(clampf(g.x, cx * cell_m, (cx + 1) * cell_m), clampf(g.y, cy * cell_m, (cy + 1) * cell_m))
			if near.distance_to(g) <= radius:
				want[c] = true
	for c in _cells.keys():
		if not want.has(c):
			var cc := (Vector2(c) + Vector2(0.5, 0.5)) * cell_m
			if cc.distance_to(g) > radius + cell_m * 2.0:
				_cells.erase(c)
				_dirty = true
	for c in want:
		if not _cells.has(c):
			if immediate:
				_cells[c] = scatter_cell(c)
				_dirty = true
			else:
				_cells[c] = null
				_pending.append(c)
	# nearest pending cell first (pop_back)
	_pending.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		return (Vector2(a) + Vector2(0.5, 0.5)).distance_to(g / cell_m) > (Vector2(b) + Vector2(0.5, 0.5)).distance_to(g / cell_m))
	var owant := _want_cells(g, obj_radius) if obj_radius > 0.0 else {}
	for c in _ocells.keys():
		if not owant.has(c):
			_ocells.erase(c)
			_dirty = true
	for c in owant:
		if not _ocells.has(c):
			if immediate:
				_ocells[c] = scatter_cell_objects(c)
				_dirty = true
			else:
				_ocells[c] = null
				_opending.append(c)
	_opending.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		return (Vector2(a) + Vector2(0.5, 0.5)).distance_to(g / cell_m) > (Vector2(b) + Vector2(0.5, 0.5)).distance_to(g / cell_m))
	if headset:
		if _job.is_empty() and (_dirty or _built_at.distance_to(p) > HS_REBUILD_M):
			_hs_rebuild(want, owant, p)
			_built_at = p
			_dirty = false
		return
	if _dirty or _built_at.distance_to(p) > REBUILD_M:
		_rebuild(want)
		_rebuild_objects(owant, p)
		_built_at = p
		_dirty = false

func _want_cells(g: Vector2, r: float) -> Dictionary:
	var want := {}
	for cx in range(floori((g.x - r) / cell_m), floori((g.x + r) / cell_m) + 1):
		for cy in range(floori((g.y - r) / cell_m), floori((g.y + r) / cell_m) + 1):
			var c := Vector2i(cx, cy)
			var near := Vector2(clampf(g.x, cx * cell_m, (cx + 1) * cell_m), clampf(g.y, cy * cell_m, (cy + 1) * cell_m))
			if near.distance_to(g) <= r:
				want[c] = true
	return want

## The objects within their row's MaxDistance of p, one MultiMesh per row.
func _rebuild_objects(want: Dictionary, p: Vector3) -> void:
	var rows := {}
	for c in want:
		var cell = _ocells.get(c)
		if cell == null:
			continue
		for oi in cell:
			var src: PackedFloat32Array = cell[oi]
			var dmax := minf(float(objs[oi]["dist"][1]), OBJ_MAX_DIST)
			var r: PackedFloat32Array = rows.get(oi, PackedFloat32Array())
			for q in range(0, src.size(), 12):
				if Vector3(src[q + 3], src[q + 7], src[q + 11]).distance_to(p) <= dmax:
					r.append_array(src.slice(q, q + 12))
			rows[oi] = r
	var total := 0
	for oi in _onodes.keys():
		if not rows.has(oi) or (rows[oi] as PackedFloat32Array).is_empty():
			(_onodes[oi] as Node).queue_free()
			_onodes.erase(oi)
	for oi in rows:
		var buf: PackedFloat32Array = rows[oi]
		var n := buf.size() / 12
		if n == 0:
			continue
		var om = _obj_model(String(objs[oi]["model"]))
		if om == null:
			continue
		var mmi: MultiMeshInstance3D = _onodes.get(oi)
		if mmi == null:
			mmi = MultiMeshInstance3D.new()
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if int(objs[oi]["flags"]) & CAST_SHADOW else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(mmi)
			_onodes[oi] = mmi
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = om
		mm.instance_count = n
		mm.buffer = buf
		mmi.multimesh = mm
		total += n
	if total != objects_shown:
		print("[plants] %d procedural objects, %d rows" % [total, _onodes.size()])
	objects_shown = total

func _rebuild(want: Dictionary) -> void:
	var rows := {}
	for c in want:
		var cell = _cells.get(c)
		if cell == null:
			continue
		for pi in cell:
			var r: PackedFloat32Array = rows.get(pi, PackedFloat32Array())
			r.append_array(cell[pi])
			rows[pi] = r
	var total := 0
	for pi in _nodes.keys():
		if not rows.has(pi):
			(_nodes[pi] as Node).queue_free()
			_nodes.erase(pi)
	for pi in rows:
		var buf: PackedFloat32Array = rows[pi]
		var n := buf.size() / 16
		var mesh := _mesh(int(pi))
		if mesh == null or n == 0:
			continue
		var mmi: MultiMeshInstance3D = _nodes.get(pi)
		if mmi == null:
			mmi = MultiMeshInstance3D.new()
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(mmi)
			_nodes[pi] = mmi
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.mesh = mesh
		mm.instance_count = n
		mm.buffer = buf
		mmi.multimesh = mm
		total += n
	if total != instances_shown:
		print("[plants] %d plants, %d infos" % [total, _nodes.size()])
	instances_shown = total

# -- data ---------------------------------------------------------------------

func _tile(k: String) -> Dictionary:
	if _tiles.has(k):
		return _tiles[k]
	var out := {"n": 0, "cells": {}}
	_tiles[k] = out
	if not _present.has(k):
		return out
	var f := FileAccess.open("%s/t/%s.bin" % [root, k], FileAccess.READ)
	if f == null or f.get_buffer(4).get_string_from_ascii() != "QPP1":
		return out
	var n := f.get_32()
	var tris := f.get_buffer(n * 36).to_float32_array()
	var proc := f.get_buffer(n)
	var has := f.get_buffer(n)
	var ground := f.get_buffer(n * 12)
	out = {"n": n, "tris": tris, "proc": proc, "has": has, "ground": ground, "cells": {}}
	# triangles by cell (centroid)
	var cells: Dictionary = out["cells"]
	for i in n:
		var o := i * 9
		var cx := floori((tris[o] + tris[o + 3] + tris[o + 6]) / 3.0 / cell_m)
		var cy := floori((tris[o + 1] + tris[o + 4] + tris[o + 7]) / 3.0 / cell_m)
		var c := Vector2i(cx, cy)
		if not cells.has(c):
			cells[c] = []
		(cells[c] as Array).append(i)
	_tiles[k] = out
	return out

## The plants of one cell: {plant index: rows of 16 floats (Godot transform
## 3x4 row-major, ground RGB / 255, brightness)}.
func scatter_cell(c: Vector2i) -> Dictionary:
	var k := "%d_%d" % [floori(c.x * cell_m / tile), floori(c.y * cell_m / tile)]
	var t := _tile(k)
	var out := {}
	if not (t["cells"] as Dictionary).has(c):
		return out
	var tris: PackedFloat32Array = t["tris"]
	for i: int in (t["cells"][c] as Array):
		var o := i * 9
		var a := Vector3(tris[o], tris[o + 1], tris[o + 2])
		var b := Vector3(tris[o + 3], tris[o + 4], tris[o + 5])
		var d := Vector3(tris[o + 6], tris[o + 7], tris[o + 8])
		var gb: PackedByteArray = t["ground"]
		var g := gb.slice(i * 12, i * 12 + 12)
		scatter_triangle(a, b, d, int(t["proc"][i]), int(t["has"][i]) != 0, g, out)
	return join_rows(out)

## The procedural objects of one cell: {object index: rows of 12 floats
## (Godot transform 3x4 row-major)}.
func scatter_cell_objects(c: Vector2i) -> Dictionary:
	var k := "%d_%d" % [floori(c.x * cell_m / tile), floori(c.y * cell_m / tile)]
	var t := _tile(k)
	var out := {}
	if not (t["cells"] as Dictionary).has(c):
		return out
	var tris: PackedFloat32Array = t["tris"]
	for i: int in (t["cells"][c] as Array):
		var pr := int(t["proc"][i])
		if pr <= 0 or pr >= tag_objs.size() or (tag_objs[pr] as PackedInt32Array).is_empty():
			continue
		var o := i * 9
		var gb: PackedByteArray = t["ground"]
		scatter_triangle_objects(Vector3(tris[o], tris[o + 1], tris[o + 2]), Vector3(tris[o + 3], tris[o + 4], tris[o + 5]),
			Vector3(tris[o + 6], tris[o + 7], tris[o + 8]), pr, int(t["has"][i]) != 0, gb.slice(i * 12, i * 12 + 12), out)
	return join_rows(out)

## {plant index: [row chunks]} -> {plant index: PackedFloat32Array}.
static func join_rows(chunks: Dictionary) -> Dictionary:
	var out := {}
	for pi in chunks:
		var buf := PackedFloat32Array()
		for part in chunks[pi]:
			buf.append_array(part)
		out[pi] = buf
	return out

# -- the scatter (gta5/procplants.py scatter(), one triangle) -------------------

static func h32(x: int) -> int:
	x &= M32
	x ^= x >> 16
	x = (x * 0x7FEB352D) & M32
	x ^= x >> 15
	x = (x * 0x846CA68B) & M32
	x ^= x >> 16
	return x

static func hash01(tk: int, pi: int, j: int, k: int) -> float:
	return float(h32(h32(h32(h32(tk) + pi) + j) + k)) / 4294967296.0

static func tri_key(a: Vector3, b: Vector3, c: Vector3) -> int:
	var cx := int(floor((float(a.x) + float(b.x) + float(c.x)) / 3.0 * 100.0 + 0.5))
	var cy := int(floor((float(a.y) + float(b.y) + float(c.y)) / 3.0 * 100.0 + 0.5))
	var cz := int(floor((float(a.z) + float(b.z) + float(c.z)) / 3.0 * 100.0 + 0.5))
	return h32(h32(h32(cx & M32) + (cy & M32)) + (cz & M32))

## Ground alpha -> [density weight, scale Z weight, scale XYZ weight].
static func ground_weights(alpha: int) -> Vector3:
	return Vector3(float(alpha & 15) / 15.0, float((alpha >> 4) & 3) / 3.0, float((alpha >> 6) & 3) / 3.0)

## Plants of one triangle (GTA axes a, b, c; ground: 3 corners x RGBA) added
## to out as row chunks per plant index (join_rows). Returns the number added.
func scatter_triangle(a: Vector3, b: Vector3, c: Vector3, proc: int, has: bool, ground: PackedByteArray, out: Dictionary) -> int:
	if proc <= 0 or proc >= tag_plants.size():
		return 0
	var ids: PackedInt32Array = tag_plants[proc]
	if ids.is_empty():
		return 0
	var cr := (b - a).cross(c - a)
	var area := 0.5 * cr.length()
	if area <= 1e-4:
		return 0
	var nrm := cr / (2.0 * area)
	if nrm.z <= 0.0:
		return 0
	var tk := tri_key(a, b, c)
	var wc: Array[Vector3] = []
	for q in 3:
		wc.append(ground_weights(ground[q * 4 + 3]))
	var dw_max := maxf(wc[0].x, maxf(wc[1].x, wc[2].x)) if has else 1.0
	# Godot ground normal and the footprint skew (vertical plant, root on the slope)
	var gn := Vector3(nrm.x, nrm.z, -nrm.y)
	var added := 0
	for pi in ids:
		var p: Dictionary = plants[pi]
		var dens := float(p["density"]) + float(p["density_range"]) * hash01(tk, pi, 1, 0)
		var cnt := int(floor(area * dens * dw_max + hash01(tk, pi, 2, 0)))
		if cnt <= 0:
			continue
		var gc: Array = p["ground"]
		var skew := (int(p["flags"]) & NOGROUNDSKEW_LOD0) == 0
		var rows := PackedFloat32Array()
		for k in cnt:
			var ra := hash01(tk, pi, 3, k)
			var rb := hash01(tk, pi, 4, k)
			if ra + rb > 1.0:
				ra = 1.0 - ra
				rb = 1.0 - rb
			var w0 := 1.0 - ra - rb
			var pos := a * w0 + b * ra + c * rb
			var dwp := 1.0
			var zw := 0.0
			var xyzw := 0.0
			var col := Vector3(float(gc[0]), float(gc[1]), float(gc[2]))
			if has:
				dwp = wc[0].x * w0 + wc[1].x * ra + wc[2].x * rb
				zw = wc[0].y * w0 + wc[1].y * ra + wc[2].y * rb
				xyzw = wc[0].z * w0 + wc[1].z * ra + wc[2].z * rb
				col = Vector3(ground[0], ground[1], ground[2]) * w0 + Vector3(ground[4], ground[5], ground[6]) * ra + Vector3(ground[8], ground[9], ground[10]) * rb
			if hash01(tk, pi, 5, k) * maxf(dw_max, 1e-6) >= dwp:
				continue
			var gfac := 1.0 + float(p["range_xyz"]) * xyzw
			var sxy := float(p["scale_xy"]) * (1.0 + float(p["var_xy"]) * (2.0 * hash01(tk, pi, 6, k) - 1.0)) * gfac
			var sz := float(p["scale_z"]) * (1.0 + float(p["var_z"]) * (2.0 * hash01(tk, pi, 7, k) - 1.0)) * (1.0 + float(p["range_z"]) * zw) * gfac
			# quantised as the reference's records (yaw / 256 turns, scales x 64)
			var yaw := float(int(floor(hash01(tk, pi, 8, k) * 256.0)) & 0xFF) / 256.0 * TAU
			sxy = clampf(roundf(sxy * SCALE_Q), 1.0, 255.0) / SCALE_Q
			sz = clampf(roundf(sz * SCALE_Q), 1.0, 255.0) / SCALE_Q
			var br := clampf((float(p["intensity"]) + float(p["intensity_var"]) * hash01(tk, pi, 9, k)) / 255.0, 0.0, 1.0)
			var bs := Basis(Vector3.UP, yaw).scaled(Vector3(sxy, sz, sxy))
			if skew and gn.y > 0.2:
				var sk := Basis(Vector3(1.0, -gn.x / gn.y, 0.0), Vector3(0.0, 1.0, 0.0), Vector3(0.0, -gn.z / gn.y, 1.0))
				bs = sk * bs
			var gp := Vector3(pos.x, pos.z, -pos.y)
			rows.append_array(PackedFloat32Array([bs.x.x, bs.y.x, bs.z.x, gp.x,
				bs.x.y, bs.y.y, bs.z.y, gp.y,
				bs.x.z, bs.y.z, bs.z.z, gp.z,
				col.x / 255.0, col.y / 255.0, col.z / 255.0, br]))
			added += 1
		if not rows.is_empty():
			if not out.has(pi):
				out[pi] = []
			(out[pi] as Array).append(rows)
	return added

## Procedural objects of one triangle (gta5/procplants.py scatter_objects;
## GTA axes in, Godot rows out), added to out as row chunks per object index.
func scatter_triangle_objects(a: Vector3, b: Vector3, c: Vector3, proc: int, has: bool, ground: PackedByteArray, out: Dictionary) -> int:
	if proc <= 0 or proc >= tag_objs.size():
		return 0
	var ids: PackedInt32Array = tag_objs[proc]
	if ids.is_empty():
		return 0
	var cr := (b - a).cross(c - a)
	var area := 0.5 * cr.length()
	if area <= 1e-4:
		return 0
	var nrm := cr / (2.0 * area)
	if nrm.z <= 0.0:
		return 0
	var tk := tri_key(a, b, c)
	var wc: Array[Vector3] = []
	for q in 3:
		wc.append(ground_weights(ground[q * 4 + 3]))
	var dw_max := maxf(wc[0].x, maxf(wc[1].x, wc[2].x)) if has else 1.0
	var added := 0
	for oi in ids:
		var o: Dictionary = objs[oi]
		var hp := OBJ_HASH_BASE + oi
		var sp := float(o["spacing"])
		var cnt := int(floor(area / (sp * sp) * dw_max + hash01(tk, hp, 2, 0)))
		if cnt <= 0:
			continue
		var align := (int(o["flags"]) & ALIGN_OBJ) != 0
		var up := nrm if align else Vector3(0.0, 0.0, 1.0)
		var up_g := Vector3(up.x, up.z, -up.y)
		var tilt := Basis(Quaternion(Vector3.UP, up_g)) if align else Basis.IDENTITY
		var sc: Array = o["scale"]
		var scz: Array = o["scale_z"]
		var zr: Array = o["z"]
		var r0: Array = o["rot_min"]
		var r1: Array = o["rot_max"]
		var rows := PackedFloat32Array()
		for k in cnt:
			var ra := hash01(tk, hp, 3, k)
			var rb := hash01(tk, hp, 4, k)
			if ra + rb > 1.0:
				ra = 1.0 - ra
				rb = 1.0 - rb
			var w0 := 1.0 - ra - rb
			if has:
				var dwp := wc[0].x * w0 + wc[1].x * ra + wc[2].x * rb
				if hash01(tk, hp, 5, k) * maxf(dw_max, 1e-6) >= dwp:
					continue
			var sxy := float(sc[0]) + (float(sc[1]) - float(sc[0])) * hash01(tk, hp, 6, k)
			var sz := sxy if float(scz[0]) < 0.0 else float(scz[0]) + (float(scz[1]) - float(scz[0])) * hash01(tk, hp, 7, k)
			var rx := float(r0[0]) + (float(r1[0]) - float(r0[0])) * hash01(tk, hp, 10, k)
			var ry := float(r0[1]) + (float(r1[1]) - float(r0[1])) * hash01(tk, hp, 11, k)
			var rz := float(r0[2]) + (float(r1[2]) - float(r0[2])) * hash01(tk, hp, 12, k)
			var zo := float(zr[0]) + (float(zr[1]) - float(zr[0])) * hash01(tk, hp, 9, k)
			var pos := a * w0 + b * ra + c * rb + up * zo
			# GTA rotations about x / y / z are Godot's about +X / -Z / +Y
			var bs := tilt * Basis(Vector3.UP, rz) * Basis(Vector3.BACK, -ry) * Basis(Vector3.RIGHT, rx)
			bs = bs.scaled_local(Vector3(sxy, sz, sxy))
			var gp := Vector3(pos.x, pos.z, -pos.y)
			rows.append_array(PackedFloat32Array([bs.x.x, bs.y.x, bs.z.x, gp.x,
				bs.x.y, bs.y.y, bs.z.y, gp.y,
				bs.x.z, bs.y.z, bs.z.z, gp.z]))
			added += 1
		if not rows.is_empty():
			if not out.has(oi):
				out[oi] = []
			(out[oi] as Array).append(rows)
	return added

## A procedural object's `high` drawable with the desktop GTA materials
## (objs/<name>.glb; textures from objs/tex, then gamedata/textures).
func _obj_model(name: String) -> Mesh:
	if _obj_models.has(name):
		return _obj_models[name]
	_obj_models[name] = null
	if _mats == null:
		_mats = Materials.new()
		_mats.extra_tex_dirs = PackedStringArray([root + "/objs/tex/%s.dds"])
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	var path := root + "/objs/" + name + ".glb"
	if doc.append_from_file(ProjectSettings.globalize_path(path) if path.begins_with("res://") else path, st) != OK:
		return null
	var mats: Array = st.json.get("materials", [])
	var jmeshes: Array = st.json.get("meshes", [])
	var gmeshes := st.get_meshes()
	var am := ArrayMesh.new()
	for i in gmeshes.size():
		var lname: String = jmeshes[i].get("name", "high")
		if lname.split(":")[0] != "high" or lname.ends_with(":so"):
			continue
		var im: ImporterMesh = gmeshes[i].mesh
		var prims: Array = jmeshes[i].get("primitives", [])
		for s in im.get_surface_count():
			var ex: Dictionary = {}
			if s < prims.size() and prims[s].has("material"):
				ex = mats[int(prims[s]["material"])].get("extras", {})
			var arrays := im.get_surface_arrays(s)
			for ch in [Mesh.ARRAY_CUSTOM0, Mesh.ARRAY_CUSTOM1, Mesh.ARRAY_CUSTOM2, Mesh.ARRAY_CUSTOM3]:
				arrays[ch] = null
			am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			am.surface_set_material(am.get_surface_count() - 1, _mats.material(ex))
	if am.get_surface_count() > 0:
		_obj_models[name] = am
	return _obj_models[name]

# -- models and materials ------------------------------------------------------

func _load_models(path: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_buffer(4).get_string_from_ascii() != "QPM1":
		return
	var n := f.get_32()
	for i in n:
		var mid := f.get_32()
		var at := f.get_float()
		var nv := f.get_32()
		var ni := f.get_32()
		var pos := f.get_buffer(nv * 12).to_float32_array()
		var nrm := f.get_buffer(nv * 12).to_float32_array()
		var uv := f.get_buffer(nv * 8).to_float32_array()
		var ib := f.get_buffer(ni * 2)
		if (ni * 2) % 4 != 0:
			f.get_buffer(2)
		var verts := PackedVector3Array()
		var norms := PackedVector3Array()
		var uvs := PackedVector2Array()
		var height := 0.01
		for v in nv:
			verts.append(Vector3(pos[v * 3], pos[v * 3 + 2], -pos[v * 3 + 1]))   # GTA -> Godot
			norms.append(Vector3(nrm[v * 3], nrm[v * 3 + 2], -nrm[v * 3 + 1]).normalized())
			uvs.append(Vector2(uv[v * 2], uv[v * 2 + 1]))
			height = maxf(height, pos[v * 3 + 2])
		var idx := PackedInt32Array()
		for q in ni:
			idx.append(ib.decode_u16(q * 2))
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = verts
		arrays[Mesh.ARRAY_NORMAL] = norms
		arrays[Mesh.ARRAY_TEX_UV] = uvs
		arrays[Mesh.ARRAY_INDEX] = idx
		_models[mid] = {"arrays": arrays, "height": height, "alpha": at}

func _texture(tid: int) -> Texture2D:
	if _textures.has(tid):
		return _textures[tid]
	var path := "%s/tex/txgrass%02d.png" % [ROOT, tid]
	var tex: Texture2D = null
	if FileAccess.file_exists(path):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
			img.generate_mipmaps()
			tex = ImageTexture.create_from_image(img)
	_textures[tid] = tex
	return tex

func _mesh(pi: int) -> Mesh:
	if _mesh_cache.has(pi):
		return _mesh_cache[pi]
	var p: Dictionary = plants[pi]
	var m: Dictionary = _models.get(int(p["model"]), {})
	var tex := _texture(int(p["texture"]))
	var am: ArrayMesh = null
	if not m.is_empty() and tex != null:
		am = ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, m["arrays"])
		var mat := ShaderMaterial.new()
		mat.shader = SH
		mat.set_shader_parameter("diffuse_tex", tex)
		mat.set_shader_parameter("alpha_test", float(m["alpha"]))
		var col: Array = p["color"]
		mat.set_shader_parameter("plant_color", Vector3(float(col[0]), float(col[1]), float(col[2])) / 255.0)
		mat.set_shader_parameter("model_height", float(m["height"]))
		mat.set_shader_parameter("fade", Vector2(radius * 0.75, radius))
		am.surface_set_material(0, mat)
		_materials[pi] = mat
	_mesh_cache[pi] = am
	return am

# -- headset (normal / high / very_high) ----------------------------------------------

func _hs_init() -> bool:
	var d = JSON.parse_string(FileAccess.get_file_as_string(root + "/index.json"))
	if not d is Dictionary or not (d as Dictionary).has("headset"):
		return false
	_hs_index = d["headset"]
	_hs_meshes = LayerAssets.load_meshes(root + "/" + String(_hs_index.get("meshes", "meshes.bin")))
	if _hs_meshes.is_empty():
		return false
	obj_radius = minf(obj_radius, radius)
	var pt := LayerAssets.texture_array(root + "/" + String(_hs_index.get("plant_tex", "plants_tex.png")))
	if pt == null:
		return false
	_hs_plant_mat = ShaderMaterial.new()
	_hs_plant_mat.shader = SH_HS_PLANT
	_hs_plant_mat.set_shader_parameter("diffuse_tex", pt)
	_hs_plant_mat.set_shader_parameter("fade", Vector2(radius * 0.75, radius))
	var ot := LayerAssets.texture_array(root + "/" + String(_hs_index.get("obj_tex", "objs_tex.png")))
	if ot != null:
		_hs_obj_mat = ShaderMaterial.new()
		_hs_obj_mat.shader = SH_HS_OBJ
		_hs_obj_mat.set_shader_parameter("diffuse_tex", ot)
		_hs_obj_mat.set_shader_parameter("fade", Vector2(obj_radius * 0.75, obj_radius))
	else:
		objs = []
		tag_objs = []
		obj_radius = 0.0
	return true

## A record's arrays (plant and object records are triangle soups,
## converter/build_quest_layers.py soup(): appended without renumbering).
static func _soup(a: Array) -> Array:
	var out := a.duplicate()
	out[Mesh.ARRAY_INDEX] = null
	return out

## Plant info pi -> [soup arrays, CUSTOM0 bytes (Color, tip), CUSTOM1 bytes (layer, alpha)], or [].
func _hs_plant(pi: int) -> Array:
	var k := "p%d" % pi
	if _hs_soup.has(k):
		return _hs_soup[k]
	var out := []
	var p: Dictionary = plants[pi]
	var mid := str(int(p["model"]))
	var layers: Dictionary = _hs_index.get("plant_layers", {})
	var info: Dictionary = (_hs_index.get("plant_models", {}) as Dictionary).get(mid, {})
	var src: Array = _hs_meshes.get("plant:" + mid, [])
	var tid := str(int(p["texture"]))
	if not src.is_empty() and layers.has(tid) and not info.is_empty():
		var s := _soup(src)
		var verts: PackedVector3Array = s[Mesh.ARRAY_VERTEX]
		var h := maxf(float(info.get("height", 1.0)), 0.01)
		var col: Array = p["color"]
		var c0 := PackedByteArray()
		c0.resize(verts.size() * 4)
		var c1 := PackedByteArray()
		c1.resize(verts.size() * 4)
		var lay := int(layers[tid])
		var at := clampi(int(roundf(float(info.get("alpha", 0.5)) * 255.0)), 0, 255)
		for i in verts.size():
			c0[i * 4] = int(col[0])
			c0[i * 4 + 1] = int(col[1])
			c0[i * 4 + 2] = int(col[2])
			c0[i * 4 + 3] = clampi(int(roundf(clampf(verts[i].y / h, 0.0, 1.0) * 255.0)), 0, 255)
			c1[i * 4] = lay
			c1[i * 4 + 1] = at
		out = [s, c0, c1]
	_hs_soup[k] = out
	return out

## Object model at a LOD -> soup arrays, or [].
func _hs_object(name: String, lod: String) -> Array:
	var k := "o%s|%s" % [name, lod]
	if _hs_soup.has(k):
		return _hs_soup[k]
	var out := []
	var e: Dictionary = (_hs_index.get("objects", {}) as Dictionary).get(name, {})
	var lods: Dictionary = e.get("lods", {})
	if not lods.has(lod):
		lod = "high" if lods.has("high") else "med"
	if lods.has(lod):
		var src: Array = _hs_meshes.get(String(lods[lod]["mesh"]), [])
		if not src.is_empty():
			out = _soup(src)
	_hs_soup[k] = out
	return out

static func _hs_acc(custom0: bool) -> Array:
	var acc := []
	acc.resize(Mesh.ARRAY_MAX)
	acc[Mesh.ARRAY_VERTEX] = PackedVector3Array()
	acc[Mesh.ARRAY_NORMAL] = PackedVector3Array()
	acc[Mesh.ARRAY_TEX_UV] = PackedVector2Array()
	acc[Mesh.ARRAY_TEX_UV2] = PackedVector2Array()
	acc[Mesh.ARRAY_COLOR] = PackedColorArray()
	if custom0:
		acc[Mesh.ARRAY_CUSTOM0] = PackedByteArray()
	acc[Mesh.ARRAY_CUSTOM1] = PackedByteArray()
	return acc

## Starts baking every plant / object within range of p into one mesh each;
## _hs_step does the work over the next frames (HS_BUILD_US per frame) and
## swaps the meshes in when done.
func _hs_rebuild(want: Dictionary, owant: Dictionary, p: Vector3) -> void:
	var tasks: Array = []   # [0 plant / 1 object, rows, index]
	for c in want:
		var cell = _cells.get(c)
		if cell == null:
			continue
		for pi in cell:
			tasks.append([0, cell[pi], int(pi)])
	if _hs_obj_mat != null:
		for c in owant:
			var cell = _ocells.get(c)
			if cell == null:
				continue
			for oi in cell:
				tasks.append([1, cell[oi], int(oi)])
	_job = {"tasks": tasks, "t": 0, "q": 0, "g2": Vector2(p.x, p.z), "acc": _hs_acc(true), "oacc": _hs_acc(false),
		"n": 0, "no": 0, "us": 0}
	_hs_step()

func _hs_step() -> void:
	if _job.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	var tasks: Array = _job["tasks"]
	var g2: Vector2 = _job["g2"]
	var reach := radius + 1.0
	while int(_job["t"]) < tasks.size():
		if Time.get_ticks_usec() - t0 > HS_BUILD_US:
			_job["us"] = int(_job["us"]) + Time.get_ticks_usec() - t0
			return
		var task: Array = tasks[int(_job["t"])]
		var src: PackedFloat32Array = task[1]
		var q: int = _job["q"]
		if task[0] == 0:
			var pd := _hs_plant(int(task[2]))
			if pd.is_empty():
				q = src.size()
			else:
				var s: Array = pd[0]
				var nv: int = (s[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
				var stop := mini(src.size(), q + 16 * 64)
				while q < stop:
					var o := Vector3(src[q + 3], src[q + 7], src[q + 11])
					if Vector2(o.x, o.z).distance_to(g2) <= reach:
						var bs := Basis(Vector3(src[q], src[q + 4], src[q + 8]), Vector3(src[q + 1], src[q + 5], src[q + 9]), Vector3(src[q + 2], src[q + 6], src[q + 10]))
						_hs_append(_job["acc"], s, Transform3D(bs, o), nv, Color(src[q + 12], src[q + 13], src[q + 14], src[q + 15]), pd[1], pd[2])
						_job["n"] = int(_job["n"]) + 1
					q += 16
		else:
			var oi: int = task[2]
			var name := String(objs[oi]["model"])
			var e: Dictionary = (_hs_index.get("objects", {}) as Dictionary).get(name, {})
			if e.is_empty():
				q = src.size()
			else:
				var dmax := minf(float(objs[oi]["dist"][1]), obj_radius) + 1.0
				var lod0 := float(e.get("lod0", 9998.0))
				var stop := mini(src.size(), q + 12 * 32)
				while q < stop:
					var o := Vector3(src[q + 3], src[q + 7], src[q + 11])
					var d := Vector2(o.x, o.z).distance_to(g2)
					if d <= dmax:
						var s := _hs_object(name, "high" if d <= lod0 else "med")
						if not s.is_empty():
							var nv: int = (s[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
							var bs := Basis(Vector3(src[q], src[q + 4], src[q + 8]), Vector3(src[q + 1], src[q + 5], src[q + 9]), Vector3(src[q + 2], src[q + 6], src[q + 10]))
							_hs_append(_job["oacc"], s, Transform3D(bs, o), nv, Color(), PackedByteArray(), s[Mesh.ARRAY_CUSTOM1])
							_job["no"] = int(_job["no"]) + 1
					q += 12
		if q >= src.size():
			_job["t"] = int(_job["t"]) + 1
			q = 0
		_job["q"] = q
	# done: swap the meshes in
	var acc: Array = _job["acc"]
	var oacc: Array = _job["oacc"]
	_hs_plant_node = _hs_set_mesh(_hs_plant_node, acc, _hs_plant_mat, true)
	if _hs_obj_mat != null:
		_hs_obj_node = _hs_set_mesh(_hs_obj_node, oacc, _hs_obj_mat, false)
	build_ms = (int(_job["us"]) + Time.get_ticks_usec() - t0) / 1000.0
	var n: int = _job["n"]
	var no: int = _job["no"]
	if n != instances_shown or no != objects_shown:
		print("[plants] headset: %d plants, %d objects, 2 merged meshes (%d + %d triangles, %.1f ms of building)" % [n, no,
			(acc[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3, (oacc[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3, build_ms])
	instances_shown = n
	objects_shown = no
	_job = {}
## One plant / object appended to acc: its soup transformed, the per-instance
## values filled (COLOR for plants: ground + brightness; objects keep their
## vertex colour), UV2 = its root (x, z).
static func _hs_append(acc: Array, s: Array, xf: Transform3D, nv: int, col: Color, c0: PackedByteArray, c1: PackedByteArray) -> void:
	acc[Mesh.ARRAY_VERTEX].append_array(xf * (s[Mesh.ARRAY_VERTEX] as PackedVector3Array))
	acc[Mesh.ARRAY_NORMAL].append_array(Transform3D(xf.basis.inverse().transposed(), Vector3.ZERO) * (s[Mesh.ARRAY_NORMAL] as PackedVector3Array))
	acc[Mesh.ARRAY_TEX_UV].append_array(s[Mesh.ARRAY_TEX_UV])
	var r := PackedVector2Array()
	r.resize(nv)
	r.fill(Vector2(xf.origin.x, xf.origin.z))
	acc[Mesh.ARRAY_TEX_UV2].append_array(r)
	if acc[Mesh.ARRAY_CUSTOM0] != null:
		var cc := PackedColorArray()
		cc.resize(nv)
		cc.fill(col)
		acc[Mesh.ARRAY_COLOR].append_array(cc)
		acc[Mesh.ARRAY_CUSTOM0].append_array(c0)
	else:
		if s[Mesh.ARRAY_COLOR] != null:
			acc[Mesh.ARRAY_COLOR].append_array(s[Mesh.ARRAY_COLOR])
		else:
			var cc := PackedColorArray()
			cc.resize(nv)
			cc.fill(Color.WHITE)
			acc[Mesh.ARRAY_COLOR].append_array(cc)
	acc[Mesh.ARRAY_CUSTOM1].append_array(c1)

func _hs_set_mesh(node: MeshInstance3D, acc: Array, mat: Material, plants_mesh: bool) -> MeshInstance3D:
	var verts: PackedVector3Array = acc[Mesh.ARRAY_VERTEX]
	if verts.is_empty():
		if node != null:
			node.queue_free()
		return null
	if node == null:
		node = MeshInstance3D.new()
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(node)
	var fmt := Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT
	if plants_mesh:
		fmt |= Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, acc, [], {}, fmt)
	am.surface_set_material(0, mat)
	node.mesh = am
	return node
