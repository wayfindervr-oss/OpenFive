extends SceneTree
## Engine FPS round (11-06) (FORMATS "Engine FPS round (11-06)", idea 2): index-range cluster culling within merged
## units. For each unit, every cut kind surface (opaque, cutout, terrain, shadow: blend surfaces keep their decal order)
## gets its triangles sorted into spatial clusters (a recursive median split of the triangle centroids on the longest
## axis, `--tris` triangles a cluster; the original order kept inside each cluster), and the clusters' mesh-space bounds
## written into the surface's bone AABBs after a header AABB (position (7110, tris per cluster, cluster count), size
## (1, 0, 0)): engine patch 0011 (QC_CLUSTER_CULL=1) then draws one index range per surface, from the first cluster in
## view to the last. Vertices, their order and every other surface field are untouched (the same triangles, in a
## different order). Units with pieces (meta qc_pieces) get the same for each piece mesh.
##   Godot --headless --path <main checkout> --script res://converter/godot/cluster_units.gd -- --units=<file|id,id>
##     --out-dir=<dir> [--tris=256] [--root=res://gamedata/quest]
## Writes <dir>/<unit>.res (packed by build_quest_pack.py --stage pieces-pack --pieces-out <dir> --pieces-pck <pck>).

const CUT_KINDS := ["opaque", "cutout", "terrain", "shadow"]
const MAGIC := 7110.0

static var tris_per_cluster := 256
static var stats := {"units": 0, "surfaces": 0, "tris": 0, "clusters": 0, "skipped": 0}
## (scripts/tests/test_cluster_cull_1106.gd: every triangle surface, whatever its name; it calls the static functions)
static var any_kind := false

func _init() -> void:
	var units: PackedStringArray = []
	var out_dir := ""
	var root_dir := "res://gamedata/quest"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--units="):
			var v := a.trim_prefix("--units=")
			if FileAccess.file_exists(v):
				for l in FileAccess.get_file_as_string(v).split("\n", false):
					if l.strip_edges() != "":
						units.append(l.strip_edges())
			else:
				units = v.split(",", false)
		elif a.begins_with("--out-dir="):
			out_dir = a.trim_prefix("--out-dir=")
		elif a.begins_with("--tris="):
			tris_per_cluster = maxi(16, int(a.trim_prefix("--tris=")))
		elif a.begins_with("--root="):
			root_dir = a.trim_prefix("--root=")
	if out_dir == "" or units.is_empty():
		printerr("[clusters] usage: --units=<file|ids> --out-dir=<dir> [--tris=256]")
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute(out_dir)
	for uid in units:
		var path := "%s/m/%s.res" % [root_dir, uid]
		if not ResourceLoader.exists(path):
			stats["skipped"] = int(stats["skipped"]) + 1
			continue
		var m := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as ArrayMesh
		if m == null:
			stats["skipped"] = int(stats["skipped"]) + 1
			continue
		var changed := cluster_mesh(m)
		if m.has_meta(&"qc_pieces"):
			var pieces: Array = m.get_meta(&"qc_pieces")
			for p in pieces:
				if p is ArrayMesh and cluster_mesh(p):
					changed = true
		if changed:
			var err := ResourceSaver.save(m, out_dir.path_join(uid + ".res"), ResourceSaver.FLAG_COMPRESS)
			if err != OK:
				printerr("[clusters] save failed %s: %d" % [uid, err])
				quit(1)
				return
			stats["units"] = int(stats["units"]) + 1
	print("[clusters] %d units written (%d skipped), %d surfaces, %d triangles in %d clusters of <= %d" % [
		stats["units"], stats["skipped"], stats["surfaces"], stats["tris"], stats["clusters"], tris_per_cluster])
	quit(0)

## the mesh's cut-kind surfaces clustered in place; whether any changed
static func cluster_mesh(m: ArrayMesh) -> bool:
	var surfs: Array = m.call("_get_surfaces")
	var changed := false
	for si in surfs.size():
		var d: Dictionary = surfs[si]
		if not (any_kind or CUT_KINDS.has(str(d.get("name", "")))) or int(d.get("primitive", -1)) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		if d.has("bone_aabbs") or d.has("lods") and (d["lods"] as Array).size() > 0:
			continue   # skinned, already clustered, or with LOD index arrays (their ranges would not match)
		var icount := int(d.get("index_count", 0))
		var tris := icount / 3
		if tris < tris_per_cluster * 2:
			continue
		var arrays := m.surface_get_arrays(si)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		if idx.size() != icount:
			continue
		var order := _cluster_order(verts, idx)   # triangle ids, cluster after cluster
		var raw: PackedByteArray = d["index_data"]
		var width := raw.size() / icount   # 2 or 4 bytes an index
		var out := PackedByteArray()
		out.resize(raw.size())
		var aabbs: Array = [AABB(Vector3(MAGIC, tris_per_cluster, 0), Vector3(1, 0, 0))]
		var nclusters := 0
		var t := 0
		while t < tris:
			var end := mini(t + tris_per_cluster, tris)
			var lo := Vector3(INF, INF, INF)
			var hi := -lo
			for k in range(t, end):
				var src: int = order[k]
				for c in 3:
					var b := (src * 3 + c) * width
					var dst := (k * 3 + c) * width
					for w in width:
						out[dst + w] = raw[b + w]
					var v := verts[idx[src * 3 + c]]
					lo = lo.min(v)
					hi = hi.max(v)
			aabbs.append(AABB(lo, hi - lo).grow(0.01))
			nclusters += 1
			t = end
		aabbs[0] = AABB(Vector3(MAGIC, tris_per_cluster, nclusters), Vector3(1, 0, 0))
		d["index_data"] = out
		d["bone_aabbs"] = aabbs
		surfs[si] = d
		changed = true
		stats["surfaces"] = int(stats["surfaces"]) + 1
		stats["tris"] = int(stats["tris"]) + tris
		stats["clusters"] = int(stats["clusters"]) + nclusters
	if changed:
		m.clear_surfaces()
		m.call("_set_surfaces", surfs)
	return changed

## triangle ids in cluster order: a median split of the centroids on the longest axis down to tris_per_cluster
## leaves (sizes a multiple of tris_per_cluster except the last, so cluster i is triangles [i * n, (i + 1) * n));
## inside a leaf the original order
static func _cluster_order(verts: PackedVector3Array, idx: PackedInt32Array) -> PackedInt32Array:
	var n := idx.size() / 3
	var cen := PackedVector3Array()
	cen.resize(n)
	for i in n:
		cen[i] = (verts[idx[i * 3]] + verts[idx[i * 3 + 1]] + verts[idx[i * 3 + 2]]) / 3.0
	var ids := PackedInt32Array()
	ids.resize(n)
	for i in n:
		ids[i] = i
	var out := PackedInt32Array()
	_split(cen, ids, out)
	return out

static func _split(cen: PackedVector3Array, ids: PackedInt32Array, out: PackedInt32Array) -> void:
	if ids.size() <= tris_per_cluster:
		var s := Array(ids)
		s.sort()
		out.append_array(PackedInt32Array(s))
		return
	var lo := Vector3(INF, INF, INF)
	var hi := -lo
	for i in ids:
		lo = lo.min(cen[i])
		hi = hi.max(cen[i])
	var ext := hi - lo
	var axis := 0 if ext.x >= ext.y and ext.x >= ext.z else (1 if ext.y >= ext.z else 2)
	var keyed: Array = []
	for i in ids:
		keyed.append(Vector2(cen[i][axis], i))
	keyed.sort()
	# the left half a multiple of tris_per_cluster, so every cluster but the last is full
	var half := int(ceil(float(ids.size()) / 2.0 / tris_per_cluster)) * tris_per_cluster
	half = clampi(half, tris_per_cluster, ids.size() - 1)
	var left := PackedInt32Array()
	var right := PackedInt32Array()
	for k in keyed.size():
		if k < half:
			left.append(int(keyed[k].y))
		else:
			right.append(int(keyed[k].y))
	_split(cen, left, out)
	_split(cen, right, out)
