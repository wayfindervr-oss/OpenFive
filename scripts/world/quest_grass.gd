extends Node3D
## The map's grass (quality "high", desktop side path): the grass instance
## batches (GTA V `GrassInstanceList`: tufts, weeds, dry grass) and the layers
## of the grass_fur lawns, neither of which the Quest pack draws (it keeps
## only the lawns' base surface, lit as a flat texture: round-4 critic).
## Data: converter/build_quest_grass.py (gamedata/quest_grass, 256 m tiles);
## the models from gamedata/models/map/<name>.glb and their textures from
## gamedata/textures (DDS), like the other desktop side paths
## (quest_water_props.gd). Not in exported builds until the pack carries the
## grass models; `QC_GRASS=0` turns the layer off.
##
## The game's rules kept here:
## * a batch draws while the camera is within its lodDist of the batch AABB,
##   each instance within lodDist of the camera; an instance takes the
##   model's `high` drawable within its first LOD distance, `med` beyond;
##   position, normal (OrientToTerrain), scale (ScaleRange), ground colour and
##   AO are the instance record's.
## * a fur lawn (grass_fur*) draws its 8 layers (quest_fur.gdshader): layer 0
##   is the surface (drawn over the pack's base), 1-7 shells faded out over
##   furAlphaDistance; within the entity's lodDist, capped at FUR_MAX_DIST
##   (past the streamer's level-1 open radius the pack draws the lawn's LOD
##   parent, not this mesh).
## Not from the data: each instance's yaw (a hash of its position: the
## record has no heading) and wind movement (none).
##
## Headset presets (normal / high / very_high, step 1 round 10): the pack copy
## (gamedata/quest/layers/grass, converter/build_quest_layers.py: meshes.bin
## and tex/*.png instead of the glTF models and DDS files), the same rules,
## drawn in few draws:
## * batches: one MultiMesh per (archetype, drawable LOD) over every batch in
##   range (desktop: one per batch and LOD), lodDist capped at GRASS_DIST and
##   the farthest instances cut past GRASS_TRIS triangles;
## * fur: every lawn in range merged into one mesh per fur material (world
##   space), each kept layer a copy of the surface with its layer number in
##   CUSTOM0 (quest_fur_shells.gdshader picks that layer's clip, shading and
##   height map), FUR_LAYERS of the 8 (the shells' heights stay the game's);
##   rebuilt when the set of lawns in range changes.

const LayerAssets := preload("res://scripts/world/layer_assets.gd")
const SH_FUR_SHELLS := preload("res://scripts/world/shaders/quest_fur_shells.gdshader")
## headset: the fur layers drawn (0 = the lawn surface), the batches' and the
## fur's distance caps (m), the batches' triangle budget
const FUR_LAYERS_HS := {"normal": [0, 2, 4, 6], "high": [0, 2, 4, 6], "very_high": [0, 1, 2, 3, 4, 5, 6, 7]}
const GRASS_DIST := {"normal": 50.0, "high": 60.0, "very_high": 80.0}
const FUR_DIST := {"normal": 60.0, "high": 80.0, "very_high": 120.0}
const GRASS_TRIS := {"normal": 25000, "high": 30000, "very_high": 35000}
const HS_REBUILD_M := 3.0

const ROOT := "res://gamedata/quest_grass"
const MODELS := "res://gamedata/models/map/"
const Materials := preload("res://scripts/world/gta_materials.gd")
const SH_GRASS := preload("res://scripts/world/shaders/quest_grass.gdshader")
const SH_FUR := preload("res://scripts/world/shaders/quest_fur.gdshader")
const CHECK_S := 0.25
## a batch's instances are re-split (lodDist cut, high / med drawable) after
## the camera moves this far
const REBUILD_M := 2.0
const FUR_MAX_DIST := 120.0
const FUR_LAYERS := 8
const FUR_DEPTH_BIAS := 0.00002   # as quest_blend's decal bias
## grass_fur parameters by joaat of their public names
const P_FUR_CLIP := ["0x114D742C", "0xFF245382"]        # furAlphaClip03, furAlphaClip47
const P_FUR_SHADOW := ["0x41D91335", "0x2A670F69"]      # furShadow03, furShadow47
const P_FUR_LAYER := "0x42EBBDCF"                       # furLayerParams
const P_FUR_DIST := "0xF6DFE913"                        # furAlphaDistance
const P_FUR_UV := "0x3582987D"                          # furUvScales
const P_ALPHA_TEST := "0x8409A33A"                      # gAlphaTest
const FUR_HEIGHT_TEX := ["ComboHeightSamplerFur01", "ComboHeightSamplerFur23", "0x958EB755", "0x533D9FB8"]   # ...Fur45, Fur67

var tile := 256.0
var max_dist := 150.0
var names: PackedStringArray = []
var _present := {}
var _tiles := {}            ## "tx_ty" -> {"fur": [...], "batches": [...]}
var _models := {}           ## name -> {"lods": {lod: [[arrays, extras], ...]}, "lod0": float}
var _fur_mesh := {}         ## name -> {"near": ArrayMesh, "far": ArrayMesh} or null
var _grass_mat := {}        ## texture key -> ShaderMaterial
var _mats = Materials.new()
var _t := 0.0
var batches_shown := 0
var instances_shown := 0
var fur_shown := 0
var headset := false
var root := ROOT
var _hs_models := {}          ## headset: archetype -> index.json "headset" model entry
var _hs_offsets := {}         ## headset: meshes.bin record name -> offset
var _hs_arrays := {}          ## headset: record name -> arrays
var _hs_tex := {}             ## headset: texture path -> Texture2D
var _hs_batch_nodes := {}     ## headset: "name|lod" -> MultiMeshInstance3D
var _hs_fur_nodes := {}       ## headset: material key -> MeshInstance3D
var _hs_fur_key := PackedStringArray()
var _hs_fur_mats := {}        ## headset: material key -> ShaderMaterial
var _hs_at := Vector3.INF
var _hs_batch_key := ""
## perf round 3 (device perf log 10-18: grass was the top main-thread section, 27-34 ms frames on foot): on the
## headset the selection, tile reads, instance rows and fur merge run on a worker (_hs_compute); the main thread
## only swaps the finished buffers / meshes in (_hs_apply). `QC_GRASS_SYNC=1` keeps it all on the main thread.
var _task := -1
var _result := {}
var _arr_lock := Mutex.new()
var _sync := OS.get_environment("QC_GRASS_SYNC") == "1"

func _ready() -> void:
	if OS.get_environment("QC_GRASS") == "0":
		return
	headset = LayerAssets.headset()
	if headset:
		root = LayerAssets.root() + "/grass"
		if not FileAccess.file_exists(root + "/index.json"):
			return
	else:
		if OS.has_feature("template") or not LayerAssets.is_high():
			return
		if not FileAccess.file_exists(ROOT + "/index.json") or not DirAccess.dir_exists_absolute(MODELS):
			return
	var d = JSON.parse_string(FileAccess.get_file_as_string(root + "/index.json"))
	if not d is Dictionary:
		return
	tile = float(d.get("tile", 256.0))
	max_dist = minf(float(d.get("max_lod_dist", 150.0)), 250.0)
	names = PackedStringArray(d.get("names", []))
	for k in d.get("tiles", []):
		_present[String(k)] = true
	if headset:
		var hs: Dictionary = d.get("headset", {})
		_hs_models = hs.get("models", {})
		_hs_offsets = LayerAssets.index_meshes(root + "/" + String(hs.get("meshes", "meshes.bin")))
		max_dist = maxf(float(LayerAssets.preset(GRASS_DIST, 50.0)), float(LayerAssets.preset(FUR_DIST, 80.0))) * LayerAssets.grass_scale()
		if _hs_offsets.is_empty():
			_present.clear()
			return
	print("[grass] %d tiles, %d fur placements, %d batches, %d instances (%s)" % [_present.size(),
		int(d.get("fur", 0)), int(d.get("batches", 0)), int(d.get("instances", 0)),
		"headset: %s, fur layers %s, batches to %.0f m" % [root, LayerAssets.preset(FUR_LAYERS_HS, []), LayerAssets.preset(GRASS_DIST, 0.0)] if headset else "desktop side path"])

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("grass", Time.get_ticks_usec() - t0)

func _process_body(delta: float) -> void:
	if _present.is_empty():
		return
	if _task >= 0:
		if not WorkerThreadPool.is_task_completed(_task):
			return
		FrameProbe.wait_task(_task, "quest_grass")
		_task = -1
		_hs_apply(_result)
		_result = {}
	_t -= delta
	if _t > 0.0:
		return
	_t = CHECK_S
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	if headset and not _sync:
		_task = LoaderWatch.add_task(_hs_compute.bind(cam.global_position), false, "grass")
		return
	update_at(cam.global_position)

func _exit_tree() -> void:
	if _task >= 0:
		FrameProbe.wait_task(_task, "quest_grass")
		_task = -1

## One visibility pass for a camera at p (Godot world).
func update_at(p: Vector3) -> void:
	if _task >= 0:
		FrameProbe.wait_task(_task, "quest_grass")
		_task = -1
		_hs_apply(_result)
		_result = {}
	if headset:
		_hs_compute(p)
		_hs_apply(_result)
		_result = {}
		return
	_tile_pass(p)
	var gx := p.x
	var gy := -p.z
	var wanted: Dictionary = _wanted
	var nb := 0
	var ni := 0
	var nf := 0
	for k in wanted:
		if not _tiles.has(k):
			_tiles[k] = _load_tile(k)
		var t: Dictionary = _tiles[k]
		for f in t["fur"]:
			var dd: float = p.distance_to(f["xf"].origin)
			var on: bool = dd <= minf(float(f["lod"]), FUR_MAX_DIST)
			var want := ""
			if on:
				want = "near" if dd <= f["near"] else "far"
			if want != f["mode"]:
				if f["node"] != null:
					(f["node"] as Node).queue_free()
					f["node"] = null
				f["mode"] = want
				if want != "":
					f["node"] = _fur_node(f, want)
			if f["node"] != null:
				nf += 1
		for b in t["batches"]:
			var gp := Vector3(gx, gy, p.y)
			var near := Vector3(clampf(gx, b["mn"].x, b["mx"].x), clampf(gy, b["mn"].y, b["mx"].y), clampf(p.y, b["mn"].z, b["mx"].z))
			var on: bool = gp.distance_to(near) <= float(b["lod"])
			if not on:
				if b["node"] != null:
					(b["node"] as Node).queue_free()
					b["node"] = null
				continue
			if b["node"] == null or (b["at"] as Vector3).distance_to(p) > REBUILD_M:
				if b["node"] != null:
					(b["node"] as Node).queue_free()
				b["node"] = _batch_node(b, p)
				b["at"] = p
			if b["node"] != null:
				nb += 1
				ni += int((b["node"] as Node).get_meta("count", 0))
	if nb != batches_shown or nf != fur_shown:
		print("[grass] shown: %d batches, %d instances, %d fur lawns" % [nb, ni, nf])
	batches_shown = nb
	instances_shown = ni
	fur_shown = nf

var _wanted := {}

## The tiles within max_dist (into _wanted); tiles beyond it + a tile are dropped.
func _tile_pass(p: Vector3) -> void:
	var gx := p.x
	var gy := -p.z
	var r := max_dist
	var wanted := {}
	for tx in range(floori((gx - r) / tile), floori((gx + r) / tile) + 1):
		for ty in range(floori((gy - r) / tile), floori((gy + r) / tile) + 1):
			var k := "%d_%d" % [tx, ty]
			if _present.has(k):
				wanted[k] = true
	for k in _tiles.keys():
		if not wanted.has(k):
			var parts: PackedStringArray = String(k).split("_")
			var c := Vector2((float(parts[0]) + 0.5) * tile, (float(parts[1]) + 0.5) * tile)
			if c.distance_to(Vector2(gx, gy)) > r + tile:
				_free_tile(_tiles[k])
				_tiles.erase(k)
	_wanted = wanted

func _free_tile(t: Dictionary) -> void:
	for f in t["fur"]:
		if f["node"] != null:
			(f["node"] as Node).queue_free()
	for b in t["batches"]:
		if b["node"] != null:
			(b["node"] as Node).queue_free()

func _load_tile(k: String) -> Dictionary:
	var out := {"fur": [], "batches": []}
	var f := FileAccess.open("%s/%s.bin" % [root, k], FileAccess.READ)
	if f == null:
		return out
	if f.get_buffer(4).get_string_from_ascii() != "QGR1":
		push_warning("grass: %s is not a grass tile" % k)
		return out
	var nf := f.get_32()
	var nb := f.get_32()
	for i in nf:
		var name := names[f.get_32()]
		var lod := f.get_float()
		var m := f.get_buffer(48).to_float32_array()
		var xf := Transform3D(Basis(Vector3(m[0], m[1], m[2]), Vector3(m[3], m[4], m[5]), Vector3(m[6], m[7], m[8])), Vector3(m[9], m[10], m[11]))
		out["fur"].append({"name": name, "lod": lod, "xf": xf, "node": null, "mode": "", "near": 0.0 if headset else _fur_near(name)})
	for i in nb:
		var name := names[f.get_32()]
		var v := f.get_buffer(52).to_float32_array()
		var n := f.get_32()
		out["batches"].append({"name": name, "lod": v[0], "fade_start": v[1], "fade_range": v[2], "orient": v[3],
			"smin": v[4], "smax": v[5], "mn": Vector3(v[7], v[8], v[9]), "mx": Vector3(v[10], v[11], v[12]),
			"count": n, "data": f.get_buffer(n * 13), "node": null, "at": Vector3.INF})
	return out

## Distance within which a fur archetype's shells can show (its
## furAlphaDistance end plus the lawn's own extent).
func _fur_near(name: String) -> float:
	var m := _model(name)
	return float(m.get("fur_far", 30.0)) + float(m.get("radius", 0.0))

# -- models -------------------------------------------------------------------

func _model(name: String) -> Dictionary:
	if _models.has(name):
		return _models[name]
	var out := {"lods": {}, "lod0": 9998.0}
	_models[name] = out
	var js = JSON.parse_string(FileAccess.get_file_as_string(MODELS + name + ".json"))
	if js is Dictionary and js.get("lod_dists") is Array and (js["lod_dists"] as Array).size() > 0:
		out["lod0"] = float(js["lod_dists"][0])
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(ProjectSettings.globalize_path(MODELS + name + ".glb"), st) != OK:
		return out
	var mats: Array = st.json.get("materials", [])
	var jmeshes: Array = st.json.get("meshes", [])
	var gmeshes := st.get_meshes()
	var radius := 0.0
	for i in gmeshes.size():
		var lname: String = jmeshes[i].get("name", "high")
		if lname.ends_with(":so"):
			continue
		var lod := lname.split(":")[0]
		var im: ImporterMesh = gmeshes[i].mesh
		var prims: Array = jmeshes[i].get("primitives", [])
		var surfs: Array = out["lods"].get(lod, [])
		for s in im.get_surface_count():
			var ex: Dictionary = {}
			if s < prims.size() and prims[s].has("material"):
				ex = mats[int(prims[s]["material"])].get("extras", {})
			var arrays := im.get_surface_arrays(s)
			# extra UV sets (TEXCOORD_2 / 3) come in as custom channels: not used here
			for c in [Mesh.ARRAY_CUSTOM0, Mesh.ARRAY_CUSTOM1, Mesh.ARRAY_CUSTOM2, Mesh.ARRAY_CUSTOM3]:
				arrays[c] = null
			surfs.append([arrays, ex])
			if lod == "high":
				for q: Vector3 in arrays[Mesh.ARRAY_VERTEX]:
					radius = maxf(radius, q.length())
			if str(ex.get("shader", "")).begins_with("grass_fur"):
				out["fur_far"] = maxf(float(out.get("fur_far", 0.0)), _pf(ex.get("params", {}), P_FUR_DIST, 1, 30.0))
		out["lods"][lod] = surfs
	out["radius"] = radius
	return out

static func _pf(params: Dictionary, key: String, i: int, def: float) -> float:
	var v = params.get(key)
	if v == null:
		v = params.get(key.to_lower())
	if v is Array and (v as Array).size() > i:
		return float(v[i])
	return def

# -- fur ----------------------------------------------------------------------

func _fur_node(f: Dictionary, mode: String) -> MeshInstance3D:
	var name: String = f["name"]
	if not _fur_mesh.has(name):
		_fur_mesh[name] = _build_fur_meshes(name)
	var meshes = _fur_mesh[name]
	if meshes == null:
		return null
	var mi := MeshInstance3D.new()
	mi.mesh = meshes[mode]
	mi.transform = f["xf"]
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	return mi

func _build_fur_meshes(name: String) -> Variant:
	var surfs: Array = _model(name)["lods"].get("high", [])
	var near := ArrayMesh.new()
	var far := ArrayMesh.new()
	for s in surfs:
		var ex: Dictionary = s[1]
		if not str(ex.get("shader", "")).begins_with("grass_fur"):
			continue
		var arrays: Array = s[0]
		var chain := _fur_materials(ex)
		if chain.is_empty():
			continue
		near.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		near.surface_set_material(near.get_surface_count() - 1, chain[0])
		# past the shells' fade only layer 0 is drawn
		var base := (chain[0] as ShaderMaterial).duplicate() as ShaderMaterial
		base.next_pass = null
		far.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		far.surface_set_material(far.get_surface_count() - 1, base)
	if near.get_surface_count() == 0:
		return null
	return {"near": near, "far": far}

## Layer 0 .. 7 materials, chained (next_pass) from layer 0.
func _fur_materials(ex: Dictionary) -> Array:
	var texs: Dictionary = ex.get("textures", {})
	var params: Dictionary = ex.get("params", {})
	var diff: Texture2D = _mats.texture(texs["DiffuseSampler"]) if texs.has("DiffuseSampler") else null
	if diff == null:
		return []
	var hf: Texture2D = _mats.texture(texs["DiffuseHfSampler"]) if texs.has("DiffuseHfSampler") else null
	var mask: Texture2D = _mats.texture(texs["FurMaskSampler"]) if texs.has("FurMaskSampler") else null
	# furLayerParams.x: the layer spacing (m), times the vertex colour's blue
	# (the fur length per vertex: 0 on Vespucci's short lawn, ~0.9 on the
	# Grove Street kerb strips whose blades stand up in the reference)
	var step := _pf(params, P_FUR_LAYER, 0, 0.004)
	# furShadow is the layer's shading as is (strength 1): furLayerParams.w (0.6)
	# read as a blend towards it left Vespucci's lawn 1.35x the reference
	# against the paving beside it, full strength 0.8x
	var strength := 1.0
	var dist := Vector2(_pf(params, P_FUR_DIST, 0, 20.0), _pf(params, P_FUR_DIST, 1, 30.0))
	var uvs := _pf(params, P_FUR_UV, 0, 1.0)
	var out: Array = []
	for layer in FUR_LAYERS:
		var ht_key: String = FUR_HEIGHT_TEX[layer / 2]
		var ht: Texture2D = _mats.texture(texs[ht_key]) if texs.has(ht_key) else null
		if layer > 0 and ht == null:
			continue
		var m := ShaderMaterial.new()
		m.shader = SH_FUR
		m.set_shader_parameter("diffuse_tex", diff)
		if hf:
			m.set_shader_parameter("hf_tex", hf)
			m.set_shader_parameter("has_hf", true)
		if mask:
			m.set_shader_parameter("mask_tex", mask)
			m.set_shader_parameter("has_mask", true)
		if ht:
			m.set_shader_parameter("height_tex", ht)
		m.set_shader_parameter("layer", layer)
		m.set_shader_parameter("alpha_channel", layer % 2 == 1)
		m.set_shader_parameter("clip", _pf(params, P_FUR_CLIP[layer / 4], layer % 4, 0.0))
		m.set_shader_parameter("shadow", _pf(params, P_FUR_SHADOW[layer / 4], layer % 4, 1.0))
		m.set_shader_parameter("shadow_strength", strength)
		m.set_shader_parameter("height", step * float(layer))
		m.set_shader_parameter("alpha_distance", dist)
		m.set_shader_parameter("uv_scale", uvs)
		m.set_shader_parameter("depth_bias", FUR_DEPTH_BIAS if layer == 0 else 0.0)
		m.set_shader_parameter("debug_view", int(OS.get_environment("QC_GRASS_DEBUG")) if OS.has_environment("QC_GRASS_DEBUG") else 0)
		m.render_priority = layer
		if not out.is_empty():
			(out[-1] as ShaderMaterial).next_pass = m
		out.append(m)
	return out

# -- batches ------------------------------------------------------------------

func _grass_material(ex: Dictionary) -> ShaderMaterial:
	var texs: Dictionary = ex.get("textures", {})
	var key: String = texs.get("DiffuseSampler", "")
	if key.is_empty():
		return null
	if _grass_mat.has(key):
		return _grass_mat[key]
	var t := _mats.texture(key)
	var m: ShaderMaterial = null
	if t != null:
		m = ShaderMaterial.new()
		m.shader = SH_GRASS
		m.set_shader_parameter("diffuse_tex", t)
		m.set_shader_parameter("alpha_test", _pf(ex.get("params", {}), P_ALPHA_TEST, 0, 0.25))
	_grass_mat[key] = m
	return m

func _lod_mesh(name: String, lod: String) -> ArrayMesh:
	var key := name + "|" + lod
	if _models.has(key):
		return _models[key]
	var m := _model(name)
	var surfs: Array = m["lods"].get(lod, [])
	var am := ArrayMesh.new()
	for s in surfs:
		var mat := _grass_material(s[1])
		if mat == null:
			continue
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, s[0])
		am.surface_set_material(am.get_surface_count() - 1, mat)
	var r: ArrayMesh = am if am.get_surface_count() > 0 else null
	_models[key] = r
	return r

## The batch's instances within lodDist of p, as one MultiMesh per drawable LOD.
func _batch_node(b: Dictionary, p: Vector3) -> Node3D:
	var name: String = b["name"]
	var m := _model(name)
	var lod0: float = m["lod0"]
	var hi := _lod_mesh(name, "high")
	var med := _lod_mesh(name, "med")
	if hi == null and med == null:
		return null
	if hi == null:
		hi = med
	if med == null:
		med = hi
	var data: PackedByteArray = b["data"]
	var n: int = b["count"]
	var mn: Vector3 = b["mn"]
	var ext: Vector3 = (b["mx"] as Vector3) - mn
	var lod: float = b["lod"]
	var fade_start := minf(float(b["fade_start"]), lod) if float(b["fade_start"]) > 0.0 else lod
	var fade_span := maxf((lod - fade_start) * (1.0 - clampf(float(b["fade_range"]), 0.0, 0.99)), 0.01)
	var orient := clampf(float(b["orient"]), 0.0, 1.0)
	var smin: float = b["smin"]
	var srange: float = float(b["smax"]) - smin
	var buf_hi := PackedFloat32Array()
	var buf_med := PackedFloat32Array()
	for i in n:
		var o := i * 13
		var gpos := mn + ext * Vector3(data.decode_u16(o), data.decode_u16(o + 2), data.decode_u16(o + 4)) / 65536.0
		var pos := Vector3(gpos.x, gpos.z, -gpos.y)
		var d := pos.distance_to(p)
		if d > lod:
			continue
		# instance fade: past LodFadeStartDist the batch thins out, gone after
		# (1 - LodInstFadeRange) of the span to lodDist (a stable hash per instance)
		var fade := _inst_fade(d, fade_start, fade_span, gpos)
		if fade <= 0.0:
			continue
		var nx := float(data[o + 6]) / 255.0 * 2.0 - 1.0
		var ny := float(data[o + 7]) / 255.0 * 2.0 - 1.0
		var nz := sqrt(clampf(1.0 - nx * nx - ny * ny, 0.0, 1.0))
		var up := Vector3.UP.lerp(Vector3(nx, nz, -ny), orient).normalized()
		var yaw := fposmod(gpos.x * 12.9898 + gpos.y * 78.233, TAU)
		var basis := Basis(Vector3.UP, yaw)
		if up.dot(Vector3.UP) < 0.9999:
			basis = Basis(Vector3.UP.cross(up).normalized(), Vector3.UP.angle_to(up)) * basis
		var sc := smin + srange * float(data[o + 11]) / 255.0
		basis = basis.scaled(Vector3(sc, sc, sc))
		var row := PackedFloat32Array([basis.x.x, basis.y.x, basis.z.x, pos.x,
			basis.x.y, basis.y.y, basis.z.y, pos.y,
			basis.x.z, basis.y.z, basis.z.z, pos.z,
			float(data[o + 8]) / 255.0, float(data[o + 9]) / 255.0, float(data[o + 10]) / 255.0, _pack_ao_fade(float(data[o + 12]) / 255.0, fade)])
		if d <= lod0:
			buf_hi.append_array(row)
		else:
			buf_med.append_array(row)
	var counts := [buf_hi.size() / 16, buf_med.size() / 16]
	if counts[0] + counts[1] == 0:
		return null
	var root := Node3D.new()
	root.set_meta("count", counts[0] + counts[1])
	for w in 2:
		if counts[w] == 0:
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.mesh = hi if w == 0 else med
		mm.instance_count = counts[w]
		mm.buffer = buf_hi if w == 0 else buf_med
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(mmi)
	add_child(root)
	return root

# -- headset (normal / high / very_high) ----------------------------------------------

## Worker side (or main with QC_GRASS_SYNC / update_at): selection and buffers into _result.
func _hs_compute(p: Vector3) -> void:
	_tile_pass(p)
	var wanted := _wanted
	var res := {}
	var fur_cap: float = float(LayerAssets.preset(FUR_DIST, 80.0)) * LayerAssets.grass_scale()
	var grass_cap: float = float(LayerAssets.preset(GRASS_DIST, 50.0)) * LayerAssets.grass_scale()
	# fur: the lawns within min(lodDist, cap)
	var lawns: Array = []
	var fkey := PackedStringArray()
	var gp := Vector3(p.x, -p.z, p.y)
	var batches: Array = []
	var bkey := ""
	for k in wanted:
		if not _tiles.has(k):
			_tiles[k] = _load_tile(k)
		var t: Dictionary = _tiles[k]
		var i := 0
		for f in t["fur"]:
			if p.distance_to(f["xf"].origin) <= minf(float(f["lod"]), fur_cap) and _hs_models.has(f["name"]):
				lawns.append(f)
				fkey.append("%s/%d" % [k, i])
			i += 1
		i = 0
		for b in t["batches"]:
			var near := Vector3(clampf(gp.x, b["mn"].x, b["mx"].x), clampf(gp.y, b["mn"].y, b["mx"].y), clampf(gp.z, b["mn"].z, b["mx"].z))
			if gp.distance_to(near) <= minf(float(b["lod"]), grass_cap) and _hs_models.has(b["name"]):
				batches.append(b)
				bkey += "%s/%d," % [k, i]
			i += 1
	fkey.sort()
	if fkey != _hs_fur_key:
		_hs_fur_key = fkey
		res["fur"] = _hs_fur_meshes(_hs_fur_groups(lawns))
		res["lawns"] = lawns.size()
	if bkey != _hs_batch_key or _hs_at.distance_to(p) > HS_REBUILD_M:
		_hs_batch_key = bkey
		_hs_at = p
		res["bufs"] = _hs_batch_bufs(batches, p, grass_cap)
		# the MultiMeshes and the archetypes' meshes, materials and textures (cached) made here too, not on the
		# main thread (rows -> one MultiMesh per key, null without a mesh)
		var bufs: Dictionary = res["bufs"]
		for key: String in bufs:
			var mesh := _hs_lod_mesh(key)
			var mm: MultiMesh = null
			if mesh != null:
				mm = MultiMesh.new()
				mm.transform_format = MultiMesh.TRANSFORM_3D
				mm.use_custom_data = true
				mm.mesh = mesh
				var buf: PackedFloat32Array = bufs[key]
				mm.instance_count = buf.size() / 16
				mm.buffer = buf
			bufs[key] = mm
		res["batches"] = batches.size()
	_result = res

## Main thread: the finished buffers into the MultiMeshes, the merged fur into its meshes.
func _hs_apply(res: Dictionary) -> void:
	var t0 := Time.get_ticks_usec()
	if res.has("fur"):
		_hs_build_fur(res["fur"], int(res["lawns"]))
	var t1 := Time.get_ticks_usec()
	if res.has("bufs"):
		_hs_build_batches(res["bufs"], int(res["batches"]))
	FrameProbe.add("grass.fur", t1 - t0)
	FrameProbe.add("grass.batches", Time.get_ticks_usec() - t1)

func _hs_arr(name: String) -> Array:
	_arr_lock.lock()
	if not _hs_arrays.has(name):
		_hs_arrays[name] = LayerAssets.read_mesh(root + "/meshes.bin", int(_hs_offsets.get(name, -1))) if _hs_offsets.has(name) else []
	var a: Array = _hs_arrays[name]
	_arr_lock.unlock()
	return a

func _hs_texture(rel: String) -> Texture2D:
	if rel.is_empty():
		return null
	if not _hs_tex.has(rel):
		_hs_tex[rel] = LayerAssets.texture(root + "/" + rel)
	return _hs_tex[rel]

## The batch instances in range as instance rows per (archetype, LOD) (worker-safe).
func _hs_batch_bufs(batches: Array, p: Vector3, cap: float) -> Dictionary:
	var budget: int = int(float(LayerAssets.preset(GRASS_TRIS, 30000)) * LayerAssets.grass_scale() * LayerAssets.grass_scale())
	# pass 1: triangles in range; past the budget, the farthest are cut
	var dists := PackedFloat32Array()
	var tris := 0
	for b in batches:
		var m: Dictionary = _hs_models[b["name"]]
		var th := _hs_tris(b["name"], "high")
		var tm := _hs_tris(b["name"], "med")
		var lod := minf(float(b["lod"]), cap)
		var data: PackedByteArray = b["data"]
		var mn: Vector3 = b["mn"]
		var ext: Vector3 = (b["mx"] as Vector3) - mn
		for i in int(b["count"]):
			var o := i * 13
			var g := mn + ext * Vector3(data.decode_u16(o), data.decode_u16(o + 2), data.decode_u16(o + 4)) / 65536.0
			var d := Vector3(g.x, g.z, -g.y).distance_to(p)
			if d <= lod:
				dists.append(d)
				tris += th if d <= float(m.get("lod0", 9998.0)) else tm
	var cut := INF
	if tris > budget and dists.size() > 0:
		var s := dists.duplicate()
		s.sort()
		cut = s[clampi(int(float(s.size()) * float(budget) / float(tris)), 0, s.size() - 1)]
	var bufs := {}
	var count := 0
	for b in batches:
		var m: Dictionary = _hs_models[b["name"]]
		var rows := _batch_rows(b, p, minf(minf(float(b["lod"]), cap), cut), float(m.get("lod0", 9998.0)))
		for w in 2:
			var lodn := "high" if w == 0 else "med"
			if (rows[w] as PackedFloat32Array).is_empty():
				continue
			if not (m.get("lods", {}) as Dictionary).has(lodn):
				lodn = "med" if lodn == "high" else "high"
			var key: String = String(b["name"]) + "|" + lodn
			var acc: PackedFloat32Array = bufs.get(key, PackedFloat32Array())
			acc.append_array(rows[w])
			bufs[key] = acc
	return bufs

## One MultiMesh per (archetype, LOD) from the rows (main thread).
static var LOG_APPLY := OS.get_environment("QC_GRASS_LOG") == "1"

func _hs_build_batches(bufs: Dictionary, nbatches: int) -> void:
	var count := 0
	var t0 := Time.get_ticks_usec()
	for key in _hs_batch_nodes.keys():
		if not bufs.has(key):
			(_hs_batch_nodes[key] as Node).queue_free()
			_hs_batch_nodes.erase(key)
	var t_add := 0
	var t_set := 0
	for key: String in bufs:
		var mm: MultiMesh = bufs[key]
		if mm == null:
			continue
		var mmi: MultiMeshInstance3D = _hs_batch_nodes.get(key)
		var ta := Time.get_ticks_usec()
		if mmi == null:
			mmi = MultiMeshInstance3D.new()
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(mmi)
			_hs_batch_nodes[key] = mmi
		var tb := Time.get_ticks_usec()
		mmi.multimesh = mm
		t_add += tb - ta
		t_set += Time.get_ticks_usec() - tb
		count += mm.instance_count
	FrameProbe.add("grass.batches.add", t_add)
	FrameProbe.add("grass.batches.set", t_set)
	FrameProbe.add("grass.batches.loop", Time.get_ticks_usec() - t0 - t_add - t_set)
	# (perf round 10: once every apply was a print, 10 ms of the frame each on the desktop harness's redirected stdout)
	if (count != instances_shown or bufs.size() != batches_shown) and (LOG_APPLY or batches_shown == 0):
		print("[grass] headset: %d instances in %d draws (%d batches), %d fur lawns" % [count, bufs.size(), nbatches, fur_shown])
	instances_shown = count
	batches_shown = bufs.size()

func _hs_tris(name: String, lod: String) -> int:
	var n := 0
	for s in (_hs_models[name].get("lods", {}) as Dictionary).get(lod, []):
		var a := _hs_arr(String(s["mesh"]))
		if not a.is_empty():
			n += (a[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
	return n

func _hs_lod_mesh(key: String) -> ArrayMesh:
	if _models.has(key):
		return _models[key]
	var parts := key.split("|")
	var am := ArrayMesh.new()
	for s in (_hs_models[parts[0]].get("lods", {}) as Dictionary).get(parts[1], []):
		var a := _hs_arr(String(s["mesh"]))
		var tex := _hs_texture(String((s["tex"] as Dictionary).get("DiffuseSampler", "")))
		if a.is_empty() or tex == null:
			continue
		var mk := String((s["tex"] as Dictionary).get("DiffuseSampler", ""))
		var mat: ShaderMaterial = _grass_mat.get(mk)
		if mat == null:
			mat = ShaderMaterial.new()
			mat.shader = SH_GRASS
			mat.set_shader_parameter("diffuse_tex", tex)
			mat.set_shader_parameter("alpha_test", _pf(s.get("params", {}), P_ALPHA_TEST, 0, 0.25))
			_grass_mat[mk] = mat
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
		am.surface_set_material(am.get_surface_count() - 1, mat)
	var r: ArrayMesh = am if am.get_surface_count() > 0 else null
	_models[key] = r
	return r

## Every lawn in range, merged per fur material: one copy of its surface per
## drawn layer (layer number in CUSTOM0.x), world space (worker-safe: arrays only).
func _hs_fur_groups(lawns: Array) -> Dictionary:
	var keep: Array = LayerAssets.preset(FUR_LAYERS_HS, [0, 2, 4, 6])
	var groups := {}   # material key -> [arrays acc, entry]
	for f in lawns:
		var m: Dictionary = _hs_models[f["name"]]
		var xf: Transform3D = f["xf"]
		var nx := Transform3D(xf.basis.inverse().transposed(), Vector3.ZERO)
		for e in m.get("fur", []):
			var a := _hs_arr(String(e["mesh"]))
			if a.is_empty():
				continue
			var gk := JSON.stringify([e["tex"], e["params"]])
			if not groups.has(gk):
				var acc := []
				acc.resize(Mesh.ARRAY_MAX)
				acc[Mesh.ARRAY_VERTEX] = PackedVector3Array()
				acc[Mesh.ARRAY_NORMAL] = PackedVector3Array()
				acc[Mesh.ARRAY_TEX_UV] = PackedVector2Array()
				acc[Mesh.ARRAY_TEX_UV2] = PackedVector2Array()
				acc[Mesh.ARRAY_COLOR] = PackedColorArray()
				acc[Mesh.ARRAY_CUSTOM0] = PackedFloat32Array()
				acc[Mesh.ARRAY_INDEX] = PackedInt32Array()
				groups[gk] = [acc, e]
			var acc: Array = groups[gk][0]
			var wv: PackedVector3Array = xf * (a[Mesh.ARRAY_VERTEX] as PackedVector3Array)
			var wn: PackedVector3Array = nx * (a[Mesh.ARRAY_NORMAL] as PackedVector3Array)
			var nv := wv.size()
			# env round 33: the surface's bounding sphere goes with every vertex (CUSTOM0 = centre, layer + 8 x
			# ceil(radius)), so the shader collapses a far shell for the whole surface at once; collapsing by
			# each vertex's own distance left triangles straddling the cut stretched to the origin (the 10-20
			# headset video's "green bars" at 9:03, a lawn at GTA (-1890, -375))
			var c := fur_centre(wv)
			var rq := fur_radius_code(wv, c)
			var src_idx: PackedInt32Array = a[Mesh.ARRAY_INDEX]
			for l in keep:
				var base: int = (acc[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
				acc[Mesh.ARRAY_VERTEX].append_array(wv)
				acc[Mesh.ARRAY_NORMAL].append_array(wn)
				acc[Mesh.ARRAY_TEX_UV].append_array(a[Mesh.ARRAY_TEX_UV])
				acc[Mesh.ARRAY_TEX_UV2].append_array(a[Mesh.ARRAY_TEX_UV2])
				acc[Mesh.ARRAY_COLOR].append_array(a[Mesh.ARRAY_COLOR])
				acc[Mesh.ARRAY_CUSTOM0].append_array(fur_custom0(c, float(l) + rq, nv))
				var ix := src_idx.duplicate()
				for j in ix.size():
					ix[j] += base
				acc[Mesh.ARRAY_INDEX].append_array(ix)
	return groups

## The centre of a fur surface's bounding box (world space).
static func fur_centre(wv: PackedVector3Array) -> Vector3:
	if wv.is_empty():
		return Vector3.ZERO
	var mn := wv[0]
	var mx := wv[0]
	for q in wv:
		mn = mn.min(q)
		mx = mx.max(q)
	return (mn + mx) * 0.5

## 8 x the surface's radius about c, rounded up to whole metres (added to the layer number in CUSTOM0.w).
static func fur_radius_code(wv: PackedVector3Array, c: Vector3) -> float:
	var r := 0.0
	for q in wv:
		r = maxf(r, q.distance_to(c))
	return 8.0 * ceilf(r)

## n vertices' CUSTOM0 (RGBA float): the surface centre and the packed layer / radius word.
static func fur_custom0(c: Vector3, w: float, n: int) -> PackedFloat32Array:
	var one := PackedFloat32Array([c.x, c.y, c.z, w])
	var out := PackedFloat32Array()
	out.resize(n * 4)
	for i in n:
		out[i * 4] = one[0]
		out[i * 4 + 1] = one[1]
		out[i * 4 + 2] = one[2]
		out[i * 4 + 3] = one[3]
	return out

## The merged fur meshes (main thread).
## The merged fur meshes with their materials (worker-safe: resources, no nodes).
func _hs_fur_meshes(groups: Dictionary) -> Dictionary:
	var out := {}
	var fmt := Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	for gk in groups:
		var mat := _hs_fur_material(gk, groups[gk][1])
		if mat == null:
			continue
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, groups[gk][0], [], {}, fmt)
		am.surface_set_material(0, mat)
		out[gk] = am
	return out

## The fur meshes into their nodes (main thread; a node per material kept across rebuilds).
func _hs_build_fur(meshes: Dictionary, nlawns: int) -> void:
	fur_shown = nlawns
	for gk in _hs_fur_nodes.keys():
		if not meshes.has(gk):
			(_hs_fur_nodes[gk] as Node).queue_free()
			_hs_fur_nodes.erase(gk)
	for gk in meshes:
		var mi: MeshInstance3D = _hs_fur_nodes.get(gk)
		if mi == null:
			mi = MeshInstance3D.new()
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(mi)
			_hs_fur_nodes[gk] = mi
		mi.mesh = meshes[gk]
	if LOG_APPLY:
		print("[grass] headset fur: %d lawns in %d draws, layers %s" % [nlawns, _hs_fur_nodes.size(), LayerAssets.preset(FUR_LAYERS_HS, [0, 2, 4, 6])])

func _hs_fur_material(gk: String, e: Dictionary) -> ShaderMaterial:
	if _hs_fur_mats.has(gk):
		return _hs_fur_mats[gk]
	var texs: Dictionary = e.get("tex", {})
	var params: Dictionary = e.get("params", {})
	var diff := _hs_texture(String(texs.get("DiffuseSampler", "")))
	var m: ShaderMaterial = null
	if diff != null:
		m = ShaderMaterial.new()
		m.shader = SH_FUR_SHELLS
		m.set_shader_parameter("diffuse_tex", diff)
		var hf := _hs_texture(String(texs.get("DiffuseHfSampler", "")))
		if hf:
			m.set_shader_parameter("hf_tex", hf)
			m.set_shader_parameter("has_hf", true)
		var mask := _hs_texture(String(texs.get("FurMaskSampler", "")))
		if mask:
			m.set_shader_parameter("mask_tex", mask)
			m.set_shader_parameter("has_mask", true)
		var hp := ["height01", "height23", "height45", "height67"]
		for i in 4:
			var ht := _hs_texture(String(texs.get(FUR_HEIGHT_TEX[i], "")))
			if ht:
				m.set_shader_parameter(hp[i], ht)
		var clips := PackedFloat32Array()
		var shadows := PackedFloat32Array()
		for l in FUR_LAYERS:
			clips.append(_pf(params, P_FUR_CLIP[l / 4], l % 4, 0.0))
			shadows.append(_pf(params, P_FUR_SHADOW[l / 4], l % 4, 1.0))
		m.set_shader_parameter("clips", clips)
		m.set_shader_parameter("shadows", shadows)
		m.set_shader_parameter("layer_step", _pf(params, P_FUR_LAYER, 0, 0.004))
		m.set_shader_parameter("alpha_distance", Vector2(_pf(params, P_FUR_DIST, 0, 20.0), _pf(params, P_FUR_DIST, 1, 30.0)))
		# env round 33 repro: the old per-vertex shell cut (the headset's "green bars")
		if OS.get_environment("QC_FUR_VERTEX_CUT") == "1":
			m.set_shader_parameter("vertex_cut", true)
		m.set_shader_parameter("uv_scale", _pf(params, P_FUR_UV, 0, 1.0))
		m.set_shader_parameter("depth_bias", FUR_DEPTH_BIAS)
	_hs_fur_mats[gk] = m
	return m

## Step 1 round 25b: the game fades grass instances with a screen-door dither (the
## references: a half-dithered clump at Sandy, checkered verges at Grove) where
## round 25 dropped whole instances. Each instance fades over INST_FADE_W of the
## span (its start staggered by a stable hash; every instance gone at the span's
## end, as before), its alpha passed to quest_grass.gdshader packed with the AO.
const INST_FADE_W := 0.35

func _inst_fade(d: float, fade_start: float, fade_span: float, gpos: Vector3) -> float:
	if d <= fade_start:
		return 1.0
	var t := (d - fade_start) / fade_span * (1.0 + INST_FADE_W)
	var hsh := fposmod(sin(gpos.x * 12.9898 + gpos.y * 78.233 + gpos.z * 37.719) * 43758.5453, 1.0)
	return clampf((hsh + INST_FADE_W - t) / INST_FADE_W, 0.0, 1.0)

## INSTANCE_CUSTOM.a: AO (5 bits) + 32 x fade (5 bits), / 1024 (quest_grass.gdshader decodes)
static func _pack_ao_fade(ao: float, fade: float) -> float:
	return (roundf(clampf(ao, 0.0, 1.0) * 31.0) + 32.0 * roundf(clampf(fade, 0.0, 1.0) * 31.0)) / 1024.0

## The instance rows of one batch ([high rows, med rows], 16 floats each) as
## _batch_node builds them (the game's lodDist, fade and LOD split), cut at
## `cut` m (headset caps).
func _batch_rows(b: Dictionary, p: Vector3, cut: float, lod0: float) -> Array:
	var data: PackedByteArray = b["data"]
	var mn: Vector3 = b["mn"]
	var ext: Vector3 = (b["mx"] as Vector3) - mn
	var lod: float = b["lod"]
	var fade_start := minf(float(b["fade_start"]), lod) if float(b["fade_start"]) > 0.0 else lod
	var fade_span := maxf((lod - fade_start) * (1.0 - clampf(float(b["fade_range"]), 0.0, 0.99)), 0.01)
	var orient := clampf(float(b["orient"]), 0.0, 1.0)
	var smin: float = b["smin"]
	var srange: float = float(b["smax"]) - smin
	var buf_hi := PackedFloat32Array()
	var buf_med := PackedFloat32Array()
	for i in int(b["count"]):
		var o := i * 13
		var gpos := mn + ext * Vector3(data.decode_u16(o), data.decode_u16(o + 2), data.decode_u16(o + 4)) / 65536.0
		var pos := Vector3(gpos.x, gpos.z, -gpos.y)
		var d := pos.distance_to(p)
		if d > lod or d > cut:
			continue
		var fade := _inst_fade(d, fade_start, fade_span, gpos)
		if fade <= 0.0:
			continue
		var nx := float(data[o + 6]) / 255.0 * 2.0 - 1.0
		var ny := float(data[o + 7]) / 255.0 * 2.0 - 1.0
		var nz := sqrt(clampf(1.0 - nx * nx - ny * ny, 0.0, 1.0))
		var up := Vector3.UP.lerp(Vector3(nx, nz, -ny), orient).normalized()
		var yaw := fposmod(gpos.x * 12.9898 + gpos.y * 78.233, TAU)
		var basis := Basis(Vector3.UP, yaw)
		if up.dot(Vector3.UP) < 0.9999:
			basis = Basis(Vector3.UP.cross(up).normalized(), Vector3.UP.angle_to(up)) * basis
		var sc := smin + srange * float(data[o + 11]) / 255.0
		basis = basis.scaled(Vector3(sc, sc, sc))
		var row := PackedFloat32Array([basis.x.x, basis.y.x, basis.z.x, pos.x,
			basis.x.y, basis.y.y, basis.z.y, pos.y,
			basis.x.z, basis.y.z, basis.z.z, pos.z,
			float(data[o + 8]) / 255.0, float(data[o + 9]) / 255.0, float(data[o + 10]) / 255.0, _pack_ao_fade(float(data[o + 12]) / 255.0, fade)])
		if d <= lod0:
			buf_hi.append_array(row)
		else:
			buf_med.append_array(row)
	return [buf_hi, buf_med]
