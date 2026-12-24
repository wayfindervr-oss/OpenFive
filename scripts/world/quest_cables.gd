extends Node3D
## The map's power lines and hanging wires (GTA V "cable" shader surfaces),
## which the Quest pack's merged meshes leave out (build_quest_pack.py
## SKIP_SHADERS). Data: converter/build_quest_cables.py, 256 m tiles of
## placements (Godot position, lodDist, ribbon vertices); drawn with
## quest_cable.gdshader.
##
## The game's rule per placement: drawn while the camera is within its
## lodDist. Tiles within the largest lodDist of the camera are read (small
## files, FileAccess on the main thread), placements are checked every
## CHECK_S seconds and their meshes built on first use, freed when their tile
## leaves the range. `QC_CABLES=0` turns the layer off.
##
## Headset presets (normal / high / very_high, step 1 round 10): the same rule, but
## the placements in range are merged into ONE mesh (world-space vertices),
## rebuilt only when the set changes: one draw instead of one per placement
## (9-11 at Forum Drive / Grove Street). Data from the pack copy
## (gamedata/quest/layers/cables, converter/build_quest_layers.py).

const LayerAssets := preload("res://scripts/world/layer_assets.gd")
const ROOTS := ["res://gamedata/quest_cables", "res://gamedata/quest/cables"]
const SHADER := preload("res://scripts/world/shaders/quest_cable.gdshader")
const CHECK_S := 0.25
const KEEP_MARGIN := 64.0

var root := ""
var tile := 256.0
var max_dist := 300.0
var _tiles := {}            ## "tx_ty" -> Array of placement dictionaries
var _present := {}          ## "tx_ty" -> true (tiles that exist)
var _mat: ShaderMaterial
var _t := 0.0
var shown := 0
var merged := false             ## headset: one mesh for every placement in range
var _merged_node: MeshInstance3D
var _merged_key := PackedInt64Array()

func _ready() -> void:
	if OS.get_environment("QC_CABLES") == "0":
		return
	merged = LayerAssets.headset()
	var roots: Array = [LayerAssets.root() + "/cables"] if merged else ROOTS + [LayerAssets.root() + "/cables"]
	for r in roots:
		if FileAccess.file_exists(r + "/index.json"):
			root = r
			break
	if root.is_empty():
		return
	var d = JSON.parse_string(FileAccess.get_file_as_string(root + "/index.json"))
	if not d is Dictionary:
		root = ""
		return
	tile = float(d.get("tile", 256.0))
	max_dist = float(d.get("max_lod_dist", 300.0))
	for k in d.get("tiles", []):
		_present[String(k)] = true
	_mat = ShaderMaterial.new()
	_mat.shader = SHADER
	print("[cables] %d tiles, %d placements, max lodDist %.0f m%s" % [_present.size(), int(d.get("placements", 0)), max_dist,
		" (headset: one merged mesh, %s)" % root if merged else ""])

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("cables", Time.get_ticks_usec() - t0)

func _process_body(delta: float) -> void:
	if root.is_empty():
		return
	_t -= delta
	if _t > 0.0:
		return
	_t = CHECK_S
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var p := cam.global_position
	# the render height in pixels for the shader's minimum width (per eye in XR)
	var h := float(get_viewport().get_visible_rect().size.y)
	var xr := XRServer.primary_interface
	if xr != null and xr.is_initialized():
		h = float(xr.get_render_target_size().y)
	var p11: float = cam.get_camera_projection().y.y
	_mat.set_shader_parameter("px_per_m", 2.0 / (maxf(p11, 0.01) * maxf(h, 1.0)))
	# Godot (x, y, z) -> GTA (x, -z): the tiles are keyed in GTA metres
	var gx := p.x
	var gy := -p.z
	var r := max_dist
	var wanted := {}
	for tx in range(floori((gx - r) / tile), floori((gx + r) / tile) + 1):
		for ty in range(floori((gy - r) / tile), floori((gy + r) / tile) + 1):
			var k := "%d_%d" % [tx, ty]
			if _present.has(k):
				wanted[k] = true
	# drop tiles well out of range
	for k in _tiles.keys():
		if not wanted.has(k):
			var parts: PackedStringArray = String(k).split("_")
			var cx := (float(parts[0]) + 0.5) * tile
			var cy := (float(parts[1]) + 0.5) * tile
			if Vector2(cx - gx, cy - gy).length() > r + tile + KEEP_MARGIN:
				for pl in _tiles[k]:
					if pl["node"] != null:
						(pl["node"] as Node).queue_free()
				_tiles.erase(k)
	if merged:
		_update_merged(p, wanted)
		return
	var n := 0
	for k in wanted:
		if not _tiles.has(k):
			_tiles[k] = _load_tile(k)
		for pl in _tiles[k]:
			var on: bool = p.distance_to(pl["pos"]) <= float(pl["lod"])
			var node: MeshInstance3D = pl["node"]
			if on and node == null:
				node = _build(pl)
				pl["node"] = node
			if node != null:
				node.visible = on
			if on:
				n += 1
	shown = n

## Headset: the placements within their lodDist, as one mesh (rebuilt when
## the set changes; placement ids = tile index << 20 | placement index).
## Perf round 2: the tile reads, the set and the merged mesh are made on a worker (one job at a time; the
## main thread only swaps the node): rebuilt on the main thread every CHECK_S while driving, it cost 35-64 ms
## a time on the desktop proxy.
var _job := -1
var _job_out: Dictionary = {}

func _update_merged(p: Vector3, wanted: Dictionary) -> void:
	if _job >= 0:
		if not WorkerThreadPool.is_task_completed(_job):
			return
		FrameProbe.wait_task(_job, "quest_cables")
		_job = -1
		_commit_merged()
	var have := {}
	var missing: Array = []
	for k in wanted:
		if _tiles.has(k):
			have[k] = _tiles[k]
		else:
			missing.append(k)
	_job = LoaderWatch.add_task(_merged_job.bind(p, wanted.keys(), have, missing, _merged_key.duplicate()), false, "cables merge")

func _exit_tree() -> void:
	if _job >= 0:
		FrameProbe.wait_task(_job, "quest_cables")
		_job = -1

## Worker: reads the missing tiles, picks the placements in range and builds the merged mesh when the set
## changed. Touches only its arguments (the placement dictionaries are worker-only in merged mode).
func _merged_job(p: Vector3, keys: Array, have: Dictionary, missing: Array, cur: PackedInt64Array) -> void:
	var loaded := {}
	for k in missing:
		loaded[k] = _load_tile(k)
		have[k] = loaded[k]
	var on: Array = []
	var key := PackedInt64Array()
	for k in keys:
		var parts: PackedStringArray = String(k).split("_")
		var tid := (int(parts[0]) & 0xFFFF) << 16 | (int(parts[1]) & 0xFFFF)
		var i := 0
		for pl in have[k]:
			if p.distance_to(pl["pos"]) <= float(pl["lod"]):
				on.append(pl)
				key.append(tid << 20 | i)
			i += 1
	key.sort()
	var out := {"tiles": loaded, "key": key, "shown": on.size(), "same": key == cur, "mesh": null}
	if key != cur and not on.is_empty():
		out["mesh"] = _merged_mesh(on)
	_job_out = out

func _commit_merged() -> void:
	var out := _job_out
	_job_out = {}
	if out.is_empty():
		return
	var loaded: Dictionary = out["tiles"]
	for k in loaded:
		if not _tiles.has(k):
			_tiles[k] = loaded[k]
	shown = int(out["shown"])
	if bool(out["same"]):
		return
	_merged_key = out["key"]
	if _merged_node != null:
		_merged_node.queue_free()
		_merged_node = null
	var m: ArrayMesh = out["mesh"]
	if m == null:
		return
	_merged_node = MeshInstance3D.new()
	_merged_node.mesh = m
	_merged_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_merged_node)

func _merged_mesh(on: Array) -> ArrayMesh:
	var pos := PackedVector3Array()
	var nrm := PackedVector3Array()
	var uv := PackedVector2Array()
	var idx := PackedInt32Array()
	var lo := Vector3.INF
	var hi := -Vector3.INF
	for pl in on:
		if not pl.has("w_pos"):
			_world_arrays(pl)
		var base := pos.size()
		pos.append_array(pl["w_pos"])
		nrm.append_array(pl["w_nrm"])
		uv.append_array(pl["w_uv"])
		var ix: PackedInt32Array = (pl["idx"] as PackedInt32Array).duplicate()
		for j in ix.size():
			ix[j] += base
		idx.append_array(ix)
		lo = lo.min(pl["lo"])
		hi = hi.max(pl["hi"])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = pos
	arr[Mesh.ARRAY_NORMAL] = nrm
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	m.surface_set_material(0, _mat)
	m.custom_aabb = AABB(lo - Vector3.ONE * 2.0, hi - lo + Vector3.ONE * 4.0)
	return m

## A placement's vertices in world space (the shader takes the mesh origin
## as the placement's: identity for the merged mesh).
func _world_arrays(pl: Dictionary) -> void:
	var v: PackedFloat32Array = pl["verts"]
	var n := v.size() / 8
	var o: Vector3 = pl["pos"]
	var pos := PackedVector3Array()
	var nrm := PackedVector3Array()
	var uv := PackedVector2Array()
	pos.resize(n)
	nrm.resize(n)
	uv.resize(n)
	var lo := Vector3.INF
	var hi := -Vector3.INF
	for i in n:
		var q := Vector3(v[i * 8], v[i * 8 + 1], v[i * 8 + 2]) + o
		pos[i] = q
		nrm[i] = Vector3(v[i * 8 + 3], v[i * 8 + 4], v[i * 8 + 5])
		uv[i] = Vector2(v[i * 8 + 6], v[i * 8 + 7])
		lo = lo.min(q)
		hi = hi.max(q)
	pl["w_pos"] = pos
	pl["w_nrm"] = nrm
	pl["w_uv"] = uv
	pl["lo"] = lo
	pl["hi"] = hi
	pl["verts"] = PackedFloat32Array()

func _load_tile(k: String) -> Array:
	var out: Array = []
	var f := FileAccess.open("%s/%s.bin" % [root, k], FileAccess.READ)
	if f == null:
		return out
	if f.get_buffer(4).get_string_from_ascii() != "QCB1":
		push_warning("cables: %s is not a cable tile" % k)
		return out
	var count := f.get_32()
	for i in count:
		var x := f.get_float()
		var y := f.get_float()
		var z := f.get_float()
		var lod := f.get_float()
		var nv := f.get_32()
		var ni := f.get_32()
		var verts := f.get_buffer(nv * 32).to_float32_array()
		var idx := f.get_buffer(ni * 4).to_int32_array()
		out.append({"pos": Vector3(x, y, z), "lod": lod, "verts": verts, "idx": idx, "node": null})
	return out

func _build(pl: Dictionary) -> MeshInstance3D:
	var v: PackedFloat32Array = pl["verts"]
	var n := v.size() / 8
	var pos := PackedVector3Array()
	var nrm := PackedVector3Array()
	var uv := PackedVector2Array()
	pos.resize(n)
	nrm.resize(n)
	uv.resize(n)
	var lo := Vector3.INF
	var hi := -Vector3.INF
	for i in n:
		var o := i * 8
		var q := Vector3(v[o], v[o + 1], v[o + 2])
		pos[i] = q
		nrm[i] = Vector3(v[o + 3], v[o + 4], v[o + 5])
		uv[i] = Vector2(v[o + 6], v[o + 7])
		lo = lo.min(q)
		hi = hi.max(q)
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = pos
	arr[Mesh.ARRAY_NORMAL] = nrm
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_INDEX] = pl["idx"]
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	m.surface_set_material(0, _mat)
	# the vertex shader moves vertices by up to a few pixels' width: pad the bounds
	m.custom_aabb = AABB(lo - Vector3.ONE * 2.0, hi - lo + Vector3.ONE * 4.0)
	var mi := MeshInstance3D.new()
	mi.mesh = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.position = pl["pos"]
	add_child(mi)
	# the vertex data now lives in the mesh
	pl["verts"] = PackedFloat32Array()
	return mi
