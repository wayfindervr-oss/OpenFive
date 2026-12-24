extends SceneTree
## Step 1 round 26: preview of the per-vertex distance fades on an existing
## pack, without a rebuild (calibration only). converter/fade_preview.py writes,
## in QC_FADE:
##   units.txt      the HD units to rewrite
##   u/<unit>.fade  per vertex of a faded placement: Godot world position, uv,
##                  CUSTOM2 (pivot - vertex xyz, fade code)
## Each unit is read from the first QC_BASE directory that has it ("|"
## separated), else from the pack; every surface gets a CUSTOM2 array (RGBA half
## floats, as quest_bake writes it: zeros where no faded placement's vertex
## matches by position within the 16-bit step and uv mod 1) and goes to QC_OUT;
## QC_RES_OVERRIDE=<QC_OUT> then loads it (streamer.gd, desktop only).
##   Godot --headless --path . --script res://converter/godot/preview_fade_fix.gd
##     QC_FADE=<dir>  QC_OUT=<dir>  [QC_BASE=<dir>|<dir>]

const CELL := 0.1

var pos := PackedVector3Array()
var uvs := PackedVector2Array()
var fades := PackedFloat32Array()
var grid := {}

func _key(p: Vector3) -> Vector3i:
	return Vector3i(floori(p.x / CELL), floori(p.y / CELL), floori(p.z / CELL))

func _load_rows(path: String) -> void:
	pos.clear()
	uvs.clear()
	fades.clear()
	grid.clear()
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return
	var n := f.get_32()
	var r := f.get_buffer(n * 9 * 4).to_float32_array()
	for i in n:
		var o := i * 9
		var p := Vector3(r[o], r[o + 1], r[o + 2])
		pos.append(p)
		uvs.append(Vector2(r[o + 3], r[o + 4]))
		fades.append_array(PackedFloat32Array([r[o + 5], r[o + 6], r[o + 7], r[o + 8]]))
		var k := _key(p)
		if not grid.has(k):
			grid[k] = PackedInt32Array()
		var l: PackedInt32Array = grid[k]
		l.append(i)
		grid[k] = l

func _find(p: Vector3, t: Vector2, has_uv: bool, tol: float) -> int:
	var k0 := _key(p)
	var best := -1
	var bd := tol
	for x in range(-1, 2):
		for y in range(-1, 2):
			for z in range(-1, 2):
				var k := k0 + Vector3i(x, y, z)
				if not grid.has(k):
					continue
				for j in (grid[k] as PackedInt32Array):
					var d := p.distance_to(pos[j])
					if d > bd:
						continue
					var du := t - uvs[j]
					du -= du.round()
					if has_uv and du.length() > 0.01:
						continue
					best = j
					bd = d
	return best

func _init() -> void:
	var src := OS.get_environment("QC_FADE")
	var out_dir := OS.get_environment("QC_OUT")
	var bases := OS.get_environment("QC_BASE").split("|", false)
	DirAccess.make_dir_recursive_absolute(out_dir)
	var t0 := Time.get_ticks_msec()
	var n_units := 0
	var n_match := 0
	var n_rows := 0
	for u in FileAccess.get_file_as_string(src.path_join("units.txt")).split("\n", false):
		u = u.strip_edges()
		var p := "res://gamedata/quest/m/%s.res" % u
		for b in bases:
			if FileAccess.file_exists(b.path_join(u + ".res")):
				p = b.path_join(u + ".res")
				break
		var mesh: ArrayMesh = load(p)
		if mesh == null:
			continue
		_load_rows(src.path_join("u/%s.fade" % u))
		if pos.is_empty():
			continue
		n_rows += pos.size()
		var nm := ArrayMesh.new()
		var matched := 0
		for s in mesh.get_surface_count():
			var a := mesh.surface_get_arrays(s)
			var fmt := mesh.surface_get_format(s)
			var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var has_uv: bool = a[Mesh.ARRAY_TEX_UV] != null
			var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV] if has_uv else PackedVector2Array()
			var ext := AABB()
			for i in v.size():
				ext = AABB(v[i], Vector3.ZERO) if i == 0 else ext.expand(v[i])
			var tol := maxf(0.006, ext.get_longest_axis_size() / 65535.0 * 2.0)
			var c2 := PackedByteArray()
			c2.resize(v.size() * 8)
			var any := false
			for i in v.size():
				var j := _find(v[i], uv[i] if has_uv else Vector2.ZERO, has_uv, tol)
				if j < 0:
					continue
				for c in 4:
					c2.encode_half(i * 8 + c * 2, fades[j * 4 + c])
				matched += 1
				any = true
			# the flags as quest_bake builds them (surface_get_format's own bits passed back
			# stored the surfaces uncompressed and drew them untextured: white units)
			a[Mesh.ARRAY_TANGENT] = null
			var nv := maxi(v.size(), 1)
			var c1b: int = (a[Mesh.ARRAY_CUSTOM1] as PackedByteArray).size() / nv if a[Mesh.ARRAY_CUSTOM1] != null else 4
			fmt = (Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) \
				| ((Mesh.ARRAY_CUSTOM_RGBA_HALF if c1b == 8 else Mesh.ARRAY_CUSTOM_RG_HALF) << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT) \
				| Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES
			if any:
				a[Mesh.ARRAY_CUSTOM2] = c2
				fmt |= Mesh.ARRAY_CUSTOM_RGBA_HALF << Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT
			nm.add_surface_from_arrays(mesh.surface_get_primitive_type(s), a, [], {}, fmt)
			nm.surface_set_material(s, mesh.surface_get_material(s))
			nm.surface_set_name(s, mesh.surface_get_name(s))
		if matched == 0:
			continue
		nm.custom_aabb = mesh.custom_aabb
		ResourceSaver.save(nm, out_dir.path_join(u + ".res"))
		n_units += 1
		n_match += matched
		print("[fadefix] %s: %d of %d fade vertices matched" % [u, matched, pos.size()])
	print("[fadefix] %d units written, %d of %d fade vertices matched in %d s" % [n_units, n_match, n_rows, (Time.get_ticks_msec() - t0) / 1000])
	quit()
