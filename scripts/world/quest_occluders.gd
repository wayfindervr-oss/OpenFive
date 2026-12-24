extends Node3D
## GTA V's own occluders (CMapData boxOccluders / occludeModels, converter/build_quest_occluders.py:
## <pack>/occluders.bin) through Godot's occlusion culling (FORMATS.md "Frame rate: occluders and LOD
## budget"). One OccluderInstance3D + ArrayOccluder3D per 256 m tile within LOAD_M of the camera; the
## viewport's use_occlusion_culling is turned on while any is loaded. Godot rasterises the occluders on
## the CPU (Embree rays, worker threads) into a small depth buffer each frame and skips every instance
## whose AABB is behind it: the streamer's units by their manifest bounds (streamer.cull_by_bounds).
##
## QC_OCCLUSION=0|1 / launch arg `--occlusion=0|1` (default: on when the pack has occluders.bin);
## QC_OCCLUDERS=<path> reads another file (desktop tests).

const TILE_REC := 48   # i32 tx, ty, u32 v0, nv, i0, ni, f32 lo[3], hi[3]
## tiles whose box is within this of the camera are loaded (an occluder only hides what lies behind it,
## so far ones hide only the far field, which is a few coarse units)
const LOAD_M := 600.0
const UNLOAD_M := 750.0
const MOVE_M := 32.0
const MAX_NEW_PER_FRAME := 2

var enabled := true
var tile_size := 256.0
var tiles_loaded := 0
var tris_loaded := 0
var _bytes: PackedByteArray
var _heads: Array = []    # [tx, ty, v0, nv, i0, ni, lo: Vector3, hi: Vector3]
var _v_base := 0
var _i_base := 0
var _nodes := {}          # tile index -> OccluderInstance3D
var _last := Vector3.INF
var _viewports: Array[Viewport] = []

static func wanted(args: PackedStringArray) -> bool:
	if OS.has_environment("QC_OCCLUSION"):
		return OS.get_environment("QC_OCCLUSION") != "0"
	for a in args:
		if a.begins_with("--occlusion="):
			return a.trim_prefix("--occlusion=") != "0"
	return true

## Reads the file; false when there is none (older packs).
func load_file(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return false
	_bytes = FileAccess.get_file_as_bytes(path)
	if _bytes.size() < 16 or _bytes.slice(0, 4).get_string_from_ascii() != "QOCC" or _bytes.decode_u32(4) != 1:
		push_warning("quest_occluders: %s is not an occluders.bin v1" % path)
		_bytes = PackedByteArray()
		return false
	tile_size = _bytes.decode_float(8)
	var n := _bytes.decode_u32(12)
	var o := 16
	var nv := 0
	var ni := 0
	for k in n:
		var h := [_bytes.decode_s32(o), _bytes.decode_s32(o + 4), _bytes.decode_u32(o + 8), _bytes.decode_u32(o + 12),
			_bytes.decode_u32(o + 16), _bytes.decode_u32(o + 20),
			Vector3(_bytes.decode_float(o + 24), _bytes.decode_float(o + 28), _bytes.decode_float(o + 32)),
			Vector3(_bytes.decode_float(o + 36), _bytes.decode_float(o + 40), _bytes.decode_float(o + 44))]
		_heads.append(h)
		nv += int(h[3])
		ni += int(h[5])
		o += TILE_REC
	_v_base = o
	_i_base = o + nv * 12
	print("[occluders] %s: %d tiles, %d vertices, %d triangles" % [path, n, nv, ni / 3])
	return true

## Viewports whose occlusion culling follows this node (the main / XR viewport; the GPU proxy's eyes).
func add_viewport(vp: Viewport) -> void:
	_viewports.append(vp)
	vp.use_occlusion_culling = enabled and not _nodes.is_empty()

func _process(_delta: float) -> void:
	var c := get_viewport().get_camera_3d()
	if c != null:
		update(c.global_position)

func update(cam: Vector3) -> void:
	if not enabled or _heads.is_empty() or cam.distance_to(_last) < MOVE_M:
		return
	var t0 := Time.get_ticks_usec()
	var made := 0
	var pending := false
	for k in _heads.size():
		var h: Array = _heads[k]
		var d := _box_dist(cam, h[6], h[7])
		if d < LOAD_M and not _nodes.has(k):
			# a tile's soup is built here on the main thread (~0.1-0.4 ms each on the desktop): a few per frame
			if made >= MAX_NEW_PER_FRAME:
				pending = true
				continue
			_nodes[k] = _make(k)
			made += 1
		elif d > UNLOAD_M and _nodes.has(k):
			var node: OccluderInstance3D = _nodes[k]
			tris_loaded -= int(h[5]) / 3
			node.queue_free()
			_nodes.erase(k)
	tiles_loaded = _nodes.size()
	if not pending:
		_last = cam
	for vp in _viewports:
		if is_instance_valid(vp):
			vp.use_occlusion_culling = not _nodes.is_empty()
	FrameProbe.add("occluders", Time.get_ticks_usec() - t0)

func _make(k: int) -> OccluderInstance3D:
	var h: Array = _heads[k]
	var nv := int(h[3])
	var ni := int(h[5])
	var vf := _bytes.slice(_v_base + int(h[2]) * 12, _v_base + (int(h[2]) + nv) * 12).to_float32_array()
	var verts := PackedVector3Array()
	verts.resize(nv)
	for i in nv:
		verts[i] = Vector3(vf[i * 3], vf[i * 3 + 1], vf[i * 3 + 2])
	var idx := PackedInt32Array()
	idx.resize(ni)
	var ib := _i_base + int(h[4]) * 2
	for i in ni:
		idx[i] = _bytes.decode_u16(ib + i * 2)
	var occ := ArrayOccluder3D.new()
	occ.set_arrays(verts, idx)
	var node := OccluderInstance3D.new()
	node.occluder = occ
	node.name = "occ_%d_%d" % [h[0], h[1]]
	add_child(node)
	tris_loaded += ni / 3
	return node

static func _box_dist(p: Vector3, lo: Vector3, hi: Vector3) -> float:
	var q := p.clamp(lo, hi)
	return Vector2(p.x - q.x, p.z - q.z).length()

func set_enabled(on: bool) -> void:
	enabled = on
	if not on:
		for k in _nodes:
			(_nodes[k] as Node).queue_free()
		_nodes.clear()
		tiles_loaded = 0
		tris_loaded = 0
		_last = Vector3.INF
	for vp in _viewports:
		if is_instance_valid(vp):
			vp.use_occlusion_culling = on and not _nodes.is_empty()
