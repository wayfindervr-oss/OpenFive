extends RefCounted
## Frame-rate round 2 (FORMATS "Frame rate round 2: unit pieces"): a merged unit (a cell's own LOD / SLOD meshes, up
## to 2 km across, or a heavy HD sub-chunk core / variant: up to 260 k triangles in 64 m) is drawn and culled as one
## instance, so a unit half outside the view still submits all its triangles. The bake (converter/godot/
## quest_bake.gd) cuts such a unit's surfaces into spatial *pieces*: a k-d split of its triangles' centroids on the
## ground plane (median cuts on the longer side) while each half keeps max(MIN_TRIS, TRIS_PER_SURFACE x the surfaces
## it holds) triangles and the side is at least MIN_SIZE m. Every triangle keeps its vertices exactly (the unit's
## position grid, the whole surface's UV grid, its order within the piece), so the image is the same; each piece is
## its own instance (streamer.gd `_add_pieces`) culled by its own bounds (frustum and occluders). A piece costs a
## draw per surface it holds when in view (the device model: ~0.065 ms a draw against ~10-16 ms per million
## primitives, ~5 k triangles a draw), hence the per-surface floor. Blend surfaces are never cut: Godot sorts
## transparent instances by their centre, and one instance keeps the decals' order as the merge wrote it.

## triangles a piece must keep per surface of the unit (a split adds up to that many draws when both halves show)
static var TRIS_PER_SURFACE := int(_env("QC_PIECE_TPS", 6000))
## and at least this many in all
static var MIN_TRIS := int(_env("QC_PIECE_MIN", 8000))
## no cut across a side shorter than this (m)
static var MIN_SIZE := _env("QC_PIECE_SIZE", 48.0)
## at most 2^MAX_DEPTH pieces
static var MAX_DEPTH := int(_env("QC_PIECE_DEPTH", 4))

## (tuning bakes only: QC_PIECE_* override the settings above)
static func _env(name: String, default: float) -> float:
	return float(OS.get_environment(name)) if OS.has_environment(name) else default
## the meta keys of a baked unit with pieces: qc_pieces = Array[ArrayMesh], qc_piece_aabbs = Array[AABB]
const META_MESHES := &"qc_pieces"
const META_AABBS := &"qc_piece_aabbs"
## surface kinds (the bake's surface names) that are cut; blend (decal order), water and anything else stay whole
const CUT_KINDS := ["opaque", "cutout", "terrain", "shadow"]

## whether the HD sub-chunks' core / delta units (s<id>c, s<id>d<k>) are cut too
static var HD := _env("QC_PIECE_HD", 1.0) != 0.0
static var _hd_re := RegEx.create_from_string("^s[0-9]+(c|d[0-9]+)$")

## GPU vertex round (11-04): the HD units' own cut (QC_PIECE_HD_TPS / _MIN / _SIZE / _DEPTH; each defaults to the
## setting above). The headset's frame is vertex-bound (FORMATS "GPU round (11-04)"): an HD sub-chunk unit holds
## 5-16 surfaces, so the per-surface floor kept ~87 % of them whole and 38-50 % of the submitted triangles fell
## outside the view. The cell selves keep the settings above (their finer cut changed Grove's road on Normal: FORMATS
## "GPU vertex round (11-04)").
static var HD_TPS := int(_env("QC_PIECE_HD_TPS", TRIS_PER_SURFACE))
static var HD_MIN := int(_env("QC_PIECE_HD_MIN", MIN_TRIS))
static var HD_SIZE := _env("QC_PIECE_HD_SIZE", MIN_SIZE)
static var HD_DEPTH := int(_env("QC_PIECE_HD_DEPTH", MAX_DEPTH))

## Whether units of this id are cut: cell selves (c<id>), and with HD the sub-chunks' core and variant units.
static func wants(uid: String) -> bool:
	return uid.begins_with("c") or (HD and _hd_re.search(uid) != null)

## The cut's settings for a unit [triangles per surface, min triangles, min side m, depth] (build_tree's arguments).
static func settings_for(uid: String) -> Array:
	if _hd_re.search(uid) != null:
		return [HD_TPS, HD_MIN, HD_SIZE, HD_DEPTH]
	return [TRIS_PER_SURFACE, MIN_TRIS, MIN_SIZE, MAX_DEPTH]

## The split tree over triangle centroids (cx, cz) with their surface index `sid` (empty: one surface): a flat
## PackedFloat32Array of nodes [axis, value, left, right] (axis -1 = leaf, value = leaf index). A cut is kept only when
## each half holds at least max(min_tris, tps x the surfaces it holds) triangles (every surface in a piece is a draw).
## An empty tree or a single leaf = no cut. Negative arguments take the settings above.
static func build_tree(cx: PackedFloat32Array, cz: PackedFloat32Array, sid: PackedInt32Array = PackedInt32Array(),
		min_tris: int = -1, tps: int = -1, min_size: float = -1.0, max_depth: int = -1) -> PackedFloat32Array:
	var o := {"min": MIN_TRIS if min_tris < 0 else min_tris, "tps": TRIS_PER_SURFACE if tps < 0 else tps,
		"size": MIN_SIZE if min_size < 0.0 else min_size, "depth": MAX_DEPTH if max_depth < 0 else max_depth,
		"leaves": 0, "nsurf": 1}
	if sid.size() != cx.size():
		sid = PackedInt32Array()
		sid.resize(cx.size())
		sid.fill(0)
	for v in sid:
		o["nsurf"] = maxi(int(o["nsurf"]), v + 1)
	var tree := PackedFloat32Array()
	var idx := PackedInt32Array()
	idx.resize(cx.size())
	for i in cx.size():
		idx[i] = i
	_node(tree, cx, cz, sid, idx, 0, o)
	return tree

static func _need(sid: PackedInt32Array, idx: PackedInt32Array, o: Dictionary) -> int:
	var seen := PackedByteArray()
	seen.resize(int(o["nsurf"]))
	var n := 0
	for i in idx:
		if seen[sid[i]] == 0:
			seen[sid[i]] = 1
			n += 1
	return maxi(int(o["min"]), int(o["tps"]) * n)

static func _node(tree: PackedFloat32Array, cx: PackedFloat32Array, cz: PackedFloat32Array, sid: PackedInt32Array,
		idx: PackedInt32Array, depth: int, o: Dictionary) -> int:
	var at := tree.size()
	tree.append_array(PackedFloat32Array([-1.0, 0.0, -1.0, -1.0]))
	var n := idx.size()
	if depth < int(o["depth"]) and n >= 2 * int(o["min"]):
		var lo := Vector2(INF, INF)
		var hi := Vector2(-INF, -INF)
		for i in idx:
			lo.x = minf(lo.x, cx[i]); hi.x = maxf(hi.x, cx[i])
			lo.y = minf(lo.y, cz[i]); hi.y = maxf(hi.y, cz[i])
		var axis := 0 if hi.x - lo.x >= hi.y - lo.y else 1
		if maxf(hi.x - lo.x, hi.y - lo.y) >= float(o["size"]):
			var src := cx if axis == 0 else cz
			var vals := PackedFloat32Array()
			vals.resize(n)
			for k in n:
				vals[k] = src[idx[k]]
			vals.sort()
			var cut := vals[n / 2]
			var a := PackedInt32Array()
			var b := PackedInt32Array()
			for i in idx:
				if src[i] < cut:
					a.append(i)
				else:
					b.append(i)
			if a.size() >= _need(sid, a, o) and b.size() >= _need(sid, b, o):
				var l := _node(tree, cx, cz, sid, a, depth + 1, o)
				var r := _node(tree, cx, cz, sid, b, depth + 1, o)
				tree[at] = float(axis)
				tree[at + 1] = cut
				tree[at + 2] = float(l)
				tree[at + 3] = float(r)
				return at
	tree[at + 1] = float(o["leaves"])
	o["leaves"] = int(o["leaves"]) + 1
	return at

static func leaf_count(tree: PackedFloat32Array) -> int:
	var n := 0
	for k in range(0, tree.size(), 4):
		if tree[k] < 0.0:
			n += 1
	return n

static func leaf_of(tree: PackedFloat32Array, x: float, z: float) -> int:
	var at := 0
	while tree[at] >= 0.0:
		var v := x if tree[at] == 0.0 else z
		at = int(tree[at + 2]) if v < tree[at + 1] else int(tree[at + 3])
	return int(tree[at + 1])

## Triangle centroids (x, z) of the cut surfaces of `arrays_list` (Mesh arrays, world positions) appended to cx / cz,
## and each triangle's surface (its index in `arrays_list`) to `sid` when given.
static func centroids(arrays_list: Array, cx: PackedFloat32Array, cz: PackedFloat32Array,
		sid: PackedInt32Array = PackedInt32Array()) -> void:
	for si in arrays_list.size():
		var arrays: Array = arrays_list[si]
		var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var ix: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		for t in range(0, ix.size(), 3):
			var a := v[ix[t]]
			var b := v[ix[t + 1]]
			var c := v[ix[t + 2]]
			cx.append((a.x + b.x + c.x) / 3.0)
			cz.append((a.z + b.z + c.z) / 3.0)
			sid.append(si)

## Leaf of every triangle of one surface's arrays.
static func triangle_leaves(tree: PackedFloat32Array, arrays: Array) -> PackedInt32Array:
	var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var ix: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var out := PackedInt32Array()
	out.resize(ix.size() / 3)
	for t in out.size():
		var a := v[ix[t * 3]]
		var b := v[ix[t * 3 + 1]]
		var c := v[ix[t * 3 + 2]]
		out[t] = leaf_of(tree, (a.x + b.x + c.x) / 3.0, (a.z + b.z + c.z) / 3.0)
	return out

## The arrays of one surface restricted to the triangles of `leaf` (in their order), vertices compacted in first-use
## order. Byte arrays (the custom channels) keep their per-vertex stride. Returns [] when the leaf has none.
static func sub_arrays(arrays: Array, leaves: PackedInt32Array, leaf: int) -> Array:
	var ix: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var nv := v.size()
	var remap := PackedInt32Array()
	remap.resize(nv)
	remap.fill(-1)
	var order := PackedInt32Array()
	var nix := PackedInt32Array()
	for t in leaves.size():
		if leaves[t] != leaf:
			continue
		for k in 3:
			var o := ix[t * 3 + k]
			if remap[o] < 0:
				remap[o] = order.size()
				order.append(o)
			nix.append(remap[o])
	if nix.is_empty():
		return []
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	for ch in Mesh.ARRAY_MAX:
		var arr = arrays[ch]
		if arr == null:
			continue
		if ch == Mesh.ARRAY_INDEX:
			out[ch] = nix
		elif arr is PackedByteArray:
			var stride: int = (arr as PackedByteArray).size() / maxi(1, nv)
			var b := PackedByteArray()
			b.resize(order.size() * stride)
			for k in order.size():
				var s0 := order[k] * stride
				for j in stride:
					b[k * stride + j] = arr[s0 + j]
			out[ch] = b
		else:
			var c = arr.duplicate()
			c.resize(order.size())
			for k in order.size():
				c[k] = arr[order[k]]
			out[ch] = c
	return out

## Bounds of a surface's arrays (its real vertices only: call before the bake pads them).
static func arrays_aabb(arrays: Array) -> AABB:
	var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	if v.is_empty():
		return AABB()
	var box := AABB(v[0], Vector3.ZERO)
	for p in v:
		box = box.expand(p)
	return box

## Godot's compressed vertex format stores UVs as 16-bit values over the surface's largest |u| / |v|: a piece with a
## smaller UV range would quantise its UVs on a finer grid than the whole surface did (a 1-level texture shift).
## The largest |u|, |v| of a surface's UV channels ([uv, uv2]; Vector2.ZERO where absent).
static func uv_extent(arrays: Array) -> Array:
	var out := []
	for ch in [Mesh.ARRAY_TEX_UV, Mesh.ARRAY_TEX_UV2]:
		var m := Vector2.ZERO
		if arrays[ch] is PackedVector2Array:
			for t in arrays[ch] as PackedVector2Array:
				m = m.max(t.abs())
		out.append(m)
	return out

## After the bake's pad (two vertices appended at the end): the last pad vertex carries the whole surface's UV extent,
## so a piece's UVs quantise exactly as the uncut surface's did (the pad vertices are never indexed).
static func keep_uv_extent(arrays: Array, extent: Array) -> void:
	var k := 0
	for ch in [Mesh.ARRAY_TEX_UV, Mesh.ARRAY_TEX_UV2]:
		if arrays[ch] is PackedVector2Array and (arrays[ch] as PackedVector2Array).size() > 0:
			var a: PackedVector2Array = arrays[ch]
			a[a.size() - 1] = extent[k]
			arrays[ch] = a
		k += 1
