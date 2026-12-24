extends SceneTree
## Preview of the MERGE_VERSION 9 normal fix on an existing pack, without a
## rebuild (calibration only). Packs <= 8 turned each placed entity's normals
## by -theta instead of +theta (yaw theta), i.e. 2 theta off. Per connected
## piece of each unit surface, the offset is read from its vertical faces
## (vertex normal heading - face heading, area-weighted mode) and undone by a
## yaw about +Y. Pieces without a clear offset (foliage cards, flat ground)
## are left as they are. The real fix is the rebuilt pack; this is for
## measuring its effect (step 2 round 7: renders with the units around the 8
## main poses previewed).
##   Godot --headless --path . --script res://converter/godot/preview_normal_fix.gd
##     QC_UNITS=a,b,c (or QC_UNIT_FILE=<one unit id per line>)  QC_OUT=<dir>  -> <dir>/<unit>.res
##   then any run with QC_RES_OVERRIDE=<dir> loads those (streamer.gd, desktop only)

func _find(p: PackedInt32Array, i: int) -> int:
	while p[i] != i:
		p[i] = p[p[i]]
		i = p[i]
	return i

func _fix_surface(v: PackedVector3Array, n: PackedVector3Array, idx: PackedInt32Array) -> Array:
	var nv := v.size()
	var par := PackedInt32Array()
	par.resize(nv)
	for i in nv:
		par[i] = i
	for t in range(0, idx.size(), 3):
		var a := _find(par, idx[t])
		var b := _find(par, idx[t + 1])
		var c := _find(par, idx[t + 2])
		if a != b:
			par[b] = a
		if a != c:
			par[_find(par, c)] = a
	# per component: 72 heading bins (5 deg) of (vertex - face) heading offset
	var hist := {}
	for t in range(0, idx.size(), 3):
		var p0 := v[idx[t]]
		var g := (v[idx[t + 2]] - p0).cross(v[idx[t + 1]] - p0)
		var ar := g.length()
		if ar < 1e-6:
			continue
		g /= ar
		if absf(g.y) > 0.5:
			continue
		var vn := n[idx[t]] + n[idx[t + 1]] + n[idx[t + 2]]
		if Vector2(vn.x, vn.z).length() < 0.5 * vn.length():
			continue
		var d := wrapf(atan2(vn.x, vn.z) - atan2(g.x, g.z), -PI, PI)
		var r := _find(par, idx[t])
		if not hist.has(r):
			var h := PackedFloat64Array()
			h.resize(73)   # 72 bins + the total
			hist[r] = h
		var hh: PackedFloat64Array = hist[r]
		var bi := int(floor((d + PI) / TAU * 72.0)) % 72
		hh[bi] += ar
		hh[72] += ar
		hist[r] = hh
		# keep the raw offsets for the mean around the mode
		if not hist.has(-1 - r):
			hist[-1 - r] = PackedFloat64Array()
		var raw: PackedFloat64Array = hist[-1 - r]
		raw.append(d)
		raw.append(ar)
		hist[-1 - r] = raw
	var rot := {}
	var fixed := 0
	for r in hist:
		if r < 0:
			continue
		var hh: PackedFloat64Array = hist[r]
		var best := 0
		var bw := -1.0
		for b in 72:
			var w3: float = hh[b] + hh[(b + 1) % 72] + hh[(b + 71) % 72]
			if w3 > bw:
				bw = w3
				best = b
		if bw < 0.6 * hh[72]:
			continue   # no clear offset (cards, mixed normals): left alone
		var centre := (best + 0.5) / 72.0 * TAU - PI
		var raw: PackedFloat64Array = hist[-1 - r]
		var sx := 0.0
		var sy := 0.0
		for k in range(0, raw.size(), 2):
			if absf(wrapf(raw[k] - centre, -PI, PI)) < deg_to_rad(10.0):
				sx += cos(raw[k]) * raw[k + 1]
				sy += sin(raw[k]) * raw[k + 1]
		var off := atan2(sy, sx)
		if absf(off) > deg_to_rad(2.0):
			rot[r] = off
	if rot.is_empty():
		return [n, 0]
	var out := n.duplicate()
	for i in nv:
		var r := _find(par, i)
		if rot.has(r):
			out[i] = n[i].rotated(Vector3.UP, -float(rot[r]))
			fixed += 1
	return [out, fixed]

func _init() -> void:
	var names: PackedStringArray
	if OS.has_environment("QC_UNIT_FILE"):
		names = FileAccess.get_file_as_string(OS.get_environment("QC_UNIT_FILE")).split("\n", false)
	else:
		names = OS.get_environment("QC_UNITS").split(",", false)
	var out_dir := OS.get_environment("QC_OUT")
	DirAccess.make_dir_recursive_absolute(out_dir)
	var t0 := Time.get_ticks_msec()
	var done := 0
	for u in names:
		u = u.strip_edges()
		var dst := out_dir.path_join(u + ".res")
		if FileAccess.file_exists(dst):
			continue
		var mesh: ArrayMesh = load("res://gamedata/quest/m/%s.res" % u)
		if mesh == null:
			continue
		var nm := ArrayMesh.new()
		var tot := 0
		var fx := 0
		for s in mesh.get_surface_count():
			var a := mesh.surface_get_arrays(s)
			var fmt := mesh.surface_get_format(s)
			var res := _fix_surface(a[Mesh.ARRAY_VERTEX], a[Mesh.ARRAY_NORMAL], a[Mesh.ARRAY_INDEX])
			a[Mesh.ARRAY_NORMAL] = res[0]
			fx += int(res[1])
			tot += (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
			nm.add_surface_from_arrays(mesh.surface_get_primitive_type(s), a, [], {}, fmt)
			nm.surface_set_material(s, mesh.surface_get_material(s))
			nm.surface_set_name(s, mesh.surface_get_name(s))
		nm.custom_aabb = mesh.custom_aabb
		ResourceSaver.save(nm, dst)
		done += 1
		print("[fixnormals] %s: %d of %d vertices turned (%d ms)" % [u, fx, tot, Time.get_ticks_msec() - t0])
	print("[fixnormals] %d units in %d s" % [done, (Time.get_ticks_msec() - t0) / 1000])
	quit()
