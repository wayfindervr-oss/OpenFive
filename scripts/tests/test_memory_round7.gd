extends SceneTree
## Memory round 7 (11-02): vehicle templates without their unmerged CPU meshes (game files; skips without them).
##  * a template no longer holds "unmerged" ImporterMesh metas and its Godot static is lower than with them
##    (GtaVehicleModel.keep_unmerged, QC_VEH_UNMERGED=1, the old behaviour);
##  * the measures that read the hd body before the merges give the same answers as from the kept meta:
##    glass_boxes (window boxes), steering_rim (the VR wheel grip), and the parts' cut (doors, bonnet ...), the last
##    from the glb read again on a worker: byte-identical arrays;
##  * evict() lets the model's cut parts go.
## Run: Godot --headless --path . --script res://scripts/tests/test_memory_round7.gd [-- --models=tailgater,bus]

const MODELS := ["tailgater", "bus", "sultan"]
var fails := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_memory_round7] %s %s" % ["ok  " if ok else "FAIL", what])

func _initialize() -> void:
	# (a --script run may compile these classes before the Game autoload: their static initialisers can be skipped)
	if GtaVehicleModel._tpl_mutex == null:
		GtaVehicleModel._tpl_mutex = Mutex.new()
	if LoaderWatch._mtx == null:
		LoaderWatch._mtx = Mutex.new()
	var models: Array = MODELS
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--models="):
			models = Array(a.substr(9).split(",", false))
	var any := false
	for m: String in models:
		if not GtaVehicleModel.exists(m):
			print("[test_memory_round7] skip %s (no game files)" % m)
			continue
		any = true
		_model(m)
	if not any:
		print("[test_memory_round7] SKIP (no exported vehicles)")
		quit(0)
		return
	print("[test_memory_round7] %s (%d failures)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)

func _parse(m: String, keep: bool) -> Dictionary:
	GtaVehicleModel.keep_unmerged = keep
	GtaVehicleModel._tpl_done.erase(m)
	GtaVehicleModel._parse_template(m)
	var out: Dictionary = GtaVehicleModel._tpl_done.get(m, {})
	GtaVehicleModel._tpl_done.erase(m)
	# (the texture requests the parse made: taken, so nothing is left loaded)
	for p: String in out.get("tex_paths", []):
		while ResourceLoader.load_threaded_get_status(p) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			OS.delay_msec(2)
		ResourceLoader.load_threaded_get(p)
	return out

func _metas(sc: Node) -> int:
	var n := 0
	for mi in sc.find_children("*", "MeshInstance3D", true, false):
		if mi.has_meta("unmerged"):
			n += 1
	return n

## prewarm_parts' inputs from a template scene: the skin's bind -> bone map and each part's bone subtree / rest frame.
func _part_inputs(sk: Skeleton3D, mi: MeshInstance3D) -> Array:
	var bind := PackedInt32Array()
	if mi.skin != null:
		for k in mi.skin.get_bind_count():
			var bb := mi.skin.get_bind_bone(k)
			if bb < 0:
				bb = sk.find_bone(mi.skin.get_bind_name(k))
			bind.append(bb)
	var parts := {}
	for p in GtaVehicleModel.PARTS:
		var bi := sk.find_bone(p)
		if bi < 0:
			continue
		var sub := {bi: true}
		var stack: Array[int] = [bi]
		while not stack.is_empty():
			var b: int = stack.pop_back()
			for c in sk.get_bone_children(b):
				if not sub.has(c):
					sub[c] = true
					stack.append(c)
		parts[p] = {"sub": sub, "inv": sk.get_bone_global_rest(bi).affine_inverse()}
	return [bind, parts]

func _model(m: String) -> void:
	var s0 := OS.get_static_memory_usage()
	var old := _parse(m, true)
	var s1 := OS.get_static_memory_usage()
	var new := _parse(m, false)
	var s2 := OS.get_static_memory_usage()
	var so: Node = old.get("scene")
	var sn: Node = new.get("scene")
	check(so != null and sn != null, "%s: both templates parsed" % m)
	if so == null or sn == null:
		return
	check(_metas(so) > 0 and _metas(sn) == 0, "%s: unmerged metas kept %d (old) / %d (new)" % [m, _metas(so), _metas(sn)])
	var old_mb := (s1 - s0) / 1048576.0
	var new_mb := (s2 - s1) / 1048576.0
	check(new_mb < old_mb - 5.0, "%s: template static %.1f MB -> %.1f MB" % [m, old_mb, new_mb])
	var mi_o := so.find_child("body_hd", true, false) as MeshInstance3D
	var mi_n := sn.find_child("body_hd", true, false) as MeshInstance3D
	var sk_o := so.find_children("*", "Skeleton3D", true, false)[0] as Skeleton3D
	var sk_n := sn.find_children("*", "Skeleton3D", true, false)[0] as Skeleton3D
	var mats: Dictionary = (old["manifest"] as Dictionary).get("materials", {})
	var meta: Variant = mi_o.get_meta("unmerged", null)
	check(meta is ImporterMesh, "%s: the old template's hd body meta is the unmerged ImporterMesh" % m)
	# glass / rim: as the instance methods measured them from the meta, against the new template's values
	var g_old := GtaVehicleModel._glass_of(mi_o, meta, sk_o, mats)
	var r_old := GtaVehicleModel._rim_of(mi_o, meta, sk_o)
	check(not g_old.is_empty() and var_to_bytes(g_old) == var_to_bytes(new.get("glass", {})), "%s: glass boxes equal (%d windows)" % [m, g_old.size()])
	check(var_to_bytes(r_old) == var_to_bytes(new.get("rim", {})), "%s: steering rim equal (%s)" % [m, r_old])
	# the parts' cut: from the meta (before) and from the glb read again on a worker (now)
	var pi := _part_inputs(sk_n, mi_n)
	var c_old := GtaVehicleModel._cut_parts(meta, pi[0], pi[1])
	var glb := ProjectSettings.globalize_path(GtaVehicleModel.VEH_DIR.path_join(m).path_join("%s.glb" % m))
	var holder := {}
	var id := WorkerThreadPool.add_task(func() -> void:
		holder["out"] = GtaVehicleModel._cut_parts(GtaVehicleModel._hd_source_from_glb(glb, new["manifest"]), pi[0], pi[1]))
	WorkerThreadPool.wait_for_task_completion(id)
	var c_new: Dictionary = holder.get("out", {})
	var same := c_old.size() == c_new.size() and not c_old.is_empty()
	var verts := 0
	var why := ""
	for p in c_old:
		if not c_new.has(p) or (c_old[p]["surfaces"] as Array).size() != (c_new[p]["surfaces"] as Array).size():
			same = false
			why += " %s: surfaces %d / %d" % [p, (c_old[p]["surfaces"] as Array).size(), (c_new.get(p, {"surfaces": []})["surfaces"] as Array).size()]
			continue
		if c_old[p]["aabb"] != c_new[p]["aabb"]:
			same = false
			why += " %s: aabb" % p
		for i in (c_old[p]["surfaces"] as Array).size():
			var a: Array = c_old[p]["surfaces"][i]
			var b: Array = c_new[p]["surfaces"][i]
			if a[1] != b[1]:
				same = false
				why += " %s/%d: material %s / %s" % [p, i, a[1], b[1]]
			for k in Mesh.ARRAY_MAX:
				if var_to_bytes(a[0][k]) != var_to_bytes(b[0][k]):
					same = false
					why += " %s/%d: array %d" % [p, i, k]
			verts += (a[0][Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	if why != "":
		print("[test_memory_round7] differences:%s" % why.left(600))
		for p in c_old:
			var to := 0
			var tn := 0
			for sa in c_old[p]["surfaces"]:
				to += (sa[0][Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
			for sa in c_new.get(p, {"surfaces": []})["surfaces"]:
				tn += (sa[0][Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
			print("[test_memory_round7]   %s triangles old %d new %d; keys old %s new %s" % [p, to, tn,
				(c_old[p]["surfaces"] as Array).map(func(x): return x[1]), (c_new.get(p, {"surfaces": []})["surfaces"] as Array).map(func(x): return x[1])])
	check(same, "%s: parts' cut identical from the glb (%d parts, %d vertices; %d parts from the glb)" % [m, c_old.size(), verts, c_new.size()])
	# evict lets the cut go
	GtaVehicleModel.keep_unmerged = false
	GtaVehicleModel._templates[m] = new
	GtaVehicleModel._part_data[m] = c_new
	GtaVehicleModel._part_cache[m + "/bonnet"] = {}
	GtaVehicleModel.EVICT_PIECEWISE = false
	check(GtaVehicleModel.evict(m) and not GtaVehicleModel._part_data.has(m) and not GtaVehicleModel._part_cache.has(m + "/bonnet"),
		"%s: evict() drops the model's cut parts" % m)
	so.free()
