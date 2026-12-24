extends SceneTree
## Step 1 round 16 preview of the cloth re-export (one copy per fragment, its own
## texture) on an existing pack, without a rebuild (calibration only).
## converter/cloth_twin_preview.py writes, in QC_TWINS:
##   twins.bin   per placement x cloth primitive: world box, today's kind (0 opaque,
##               1 cut-out, 2 blend), texture size and preview id, a 4 x 4 thumbnail
##               of the texture, the new world positions / normals, uvs, triangles
##   tex/<id>.png, tex/list.txt   the cloth textures (RGBA, square)
##   units.txt   the units whose box meets a block
## A block's copies in a unit are runs of consecutive vertices (merge_unit keeps a
## primitive's vertices contiguous and in order) whose uvs equal the block's up to
## one whole-number shift, of which some vertex lies on the new mesh (pins do not
## move) and which triangles reference. Every copy's triangles are cut (vertex
## arrays keep their size, nothing outside a matched run changes) and the new mesh
## is appended once, in a surface of today's kind on a texture array of the cloth
## textures (the pack's copies were drawn with other textures: round 16), with
## the colour / AO / emissive code of the copy whose page layer looks most like the
## texture. Without a texture the best copy keeps its page and takes the new
## positions. Per unit it logs surfaces, vertices and triangles before / after.
##   Godot --headless --path . --script res://converter/godot/preview_cloth_twins.gd
##     QC_TWINS=<dir>  QC_OUT=<dir>  [QC_BASE=<dir>|<dir> (first that has the unit, else the pack)]
##     [QC_UNITS=<file> (instead of units.txt)]

const SLOT_STRIDE := 128.0
const SLOT_PARAMS := [&"albedo_tex", &"albedo_tex1", &"albedo_tex2", &"albedo_tex3", &"albedo_tex4", &"albedo_tex5", &"albedo_tex6", &"albedo_tex7"]
const KINDS := ["opaque", "cutout", "blend"]
const SHADERS := {
	"opaque": "res://scripts/world/shaders/quest_opaque.gdshader",
	"cutout": "res://scripts/world/shaders/quest_cutout.gdshader",
	"blend": "res://scripts/world/shaders/quest_blend.gdshader",
}
const THUMB_OK := 0.05   ## mean abs thumbnail difference of a copy drawn with the right texture

var _blocks: Array = []   ## [box, pos, nrm, uv, tag, kind, size, thumb, tex id, tris]
var _page_re := RegEx.create_from_string("^(?:d(\\d+)_)?.*_([oa])(\\d+)k\\d+$")
var _thumbs := {}
var _strips := {}
var _tex_size := {}      ## tex id -> size
var _tex_layer := {}     ## tex id -> layer in its size's array
var _arrays := {}        ## size -> Texture2DArray (saved under QC_OUT)
var _mats := {}          ## "kind:size" -> ShaderMaterial

func _load_blocks(path: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	var nb := f.get_32()
	for b in nb:
		var lo := Vector3(f.get_float(), f.get_float(), f.get_float())
		var hi := Vector3(f.get_float(), f.get_float(), f.get_float())
		var nv := f.get_32()
		var nt := f.get_32()
		var kind := f.get_32()
		var size := f.get_32()
		var tid := f.get_buffer(4).decode_s32(0)
		var ntri := f.get_32()
		var th := f.get_buffer(48 * 4).to_float32_array()
		var tag := f.get_buffer(nt).get_string_from_utf8()
		var raw := f.get_buffer(nv * 12).to_float32_array()
		var pos := PackedVector3Array()
		for i in nv:
			pos.append(Vector3(raw[i * 3], raw[i * 3 + 1], raw[i * 3 + 2]))
		raw = f.get_buffer(nv * 12).to_float32_array()
		var nrm := PackedVector3Array()
		for i in nv:
			nrm.append(Vector3(raw[i * 3], raw[i * 3 + 1], raw[i * 3 + 2]))
		raw = f.get_buffer(nv * 8).to_float32_array()
		var uv := PackedVector2Array()
		for i in nv:
			uv.append(Vector2(raw[i * 2], raw[i * 2 + 1]))
		var tris := f.get_buffer(ntri * 12).to_int32_array()
		_blocks.append([AABB(lo, hi - lo), pos, nrm, uv, tag, kind, size, th, tid, tris])

## the cloth textures, one Texture2DArray per size (RGBA8 + mipmaps), saved once
func _load_textures(src: String, out_dir: String) -> void:
	var by_size := {}
	for line in FileAccess.get_file_as_string(src.path_join("tex/list.txt")).split("\n", false):
		var c := line.split("\t")
		var tid := int(c[0])
		var size := int(c[2])
		if not by_size.has(size):
			by_size[size] = []
		_tex_size[tid] = size
		_tex_layer[tid] = (by_size[size] as Array).size()
		(by_size[size] as Array).append(tid)
	# a headless run cannot save a texture array (its images live in the dummy
	# rendering server): QC_TEXONLY=1, run once with a window, builds and saves them
	var build := OS.get_environment("QC_TEXONLY") == "1"
	for size in by_size:
		var path := out_dir.path_join("clothtex_%d.res" % size)
		if not build:
			if not FileAccess.file_exists(path):
				push_error("[twins] %s missing: run once with QC_TEXONLY=1 (not headless)" % path)
			_arrays[size] = load(path)
			continue
		var imgs: Array[Image] = []
		for tid in by_size[size]:
			var img := Image.load_from_file(src.path_join("tex/%d.png" % tid))
			img.convert(Image.FORMAT_RGBA8)
			if img.get_width() != size or img.get_height() != size:
				img.resize(size, size, Image.INTERPOLATE_LANCZOS)
			img.generate_mipmaps()
			imgs.append(img)
		var arr := Texture2DArray.new()
		arr.create_from_images(imgs)
		ResourceSaver.save(arr, path)
		_arrays[size] = load(path)
	print("[twins] %d cloth textures in %d arrays" % [_tex_size.size(), _arrays.size()])

func _material(kind: int, size: int) -> ShaderMaterial:
	var key := "%d:%d" % [kind, size]
	if not _mats.has(key):
		var m := ShaderMaterial.new()
		m.shader = load(SHADERS[KINDS[kind]])
		m.set_shader_parameter("albedo_tex", _arrays[size])
		if KINDS[kind] == "blend":
			m.render_priority = 1
		_mats[key] = m
	return _mats[key]

## 4 x 4 RGB block means of one layer of a page (as cloth_twin_preview.thumb),
## from the page's source strip (t/<page>.png: square layers stacked vertically;
## a headless run has no texture data to read back)
func _thumb(t: TextureLayered, layer: int) -> PackedFloat32Array:
	var k := "%s#%d" % [t.resource_path, layer]
	if _thumbs.has(k):
		return _thumbs[k]
	var out := PackedFloat32Array()
	var src := t.resource_path
	if not _strips.has(src):
		_strips[src] = Image.load_from_file(ProjectSettings.globalize_path(src)) if FileAccess.file_exists(src) else null
	var strip: Image = _strips[src]
	if strip != null and layer >= 0 and (layer + 1) * strip.get_width() <= strip.get_height():
		var w := strip.get_width()
		var img := strip.get_region(Rect2i(0, layer * w, w, w))
		img.convert(Image.FORMAT_RGBA8)
		img.resize(16, 16, Image.INTERPOLATE_BILINEAR)
		for r in 4:
			for c in 4:
				var acc := Vector3.ZERO
				for y in 4:
					for x in 4:
						var px := img.get_pixel(c * 4 + x, r * 4 + y)
						acc += Vector3(px.r, px.g, px.b)
				acc /= 16.0
				out.append(acc.x)
				out.append(acc.y)
				out.append(acc.z)
	_thumbs[k] = out
	return out

## [page/layer, thumbnail distance to the block's texture (9: unknown)] of the
## texture a surface vertex is drawn with
func _page_of(mesh: ArrayMesh, s: int, a: Array, i: int, th: PackedFloat32Array) -> Array:
	var slot := 0
	var layer := 0
	if a[Mesh.ARRAY_CUSTOM1] != null:
		var c1: PackedByteArray = a[Mesh.ARRAY_CUSTOM1]
		var stride := c1.size() / maxi((a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size(), 1)
		if stride >= 2:
			var x := c1.decode_half(i * stride)
			slot = int(floorf(x / SLOT_STRIDE))
			layer = roundi(x - slot * SLOT_STRIDE)
	var mat := mesh.surface_get_material(s) as ShaderMaterial
	if mat == null or slot < 0 or slot >= SLOT_PARAMS.size():
		return ["?", 9.0]
	var t: Variant = mat.get_shader_parameter(SLOT_PARAMS[slot])
	if not (t is TextureLayered):
		return ["?", 9.0]
	var dist := 9.0
	if th.size() == 48 and th[0] >= 0.0:
		var mine := _thumb(t as TextureLayered, layer)
		if mine.size() == 48:
			dist = 0.0
			for j in 48:
				dist += absf(mine[j] - th[j])
			dist /= 48.0
	return ["%s/%d" % [(t as Resource).resource_path.get_file().get_basename(), layer], dist]

static func _key(t: Vector2) -> Vector2i:
	var f := t - t.floor()
	return Vector2i(floori(f.x * 256.0) % 256, floori(f.y * 256.0) % 256)

static func _stride(a: Array, k: int) -> int:
	if a[k] == null:
		return 0
	return (a[k] as PackedByteArray).size() / maxi((a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size(), 1)

func _init() -> void:
	var src := OS.get_environment("QC_TWINS")
	var out_dir := OS.get_environment("QC_OUT")
	var bases := OS.get_environment("QC_BASE").split("|", false)
	var ufile := OS.get_environment("QC_UNITS")
	var also := OS.get_environment("QC_ALSO").split("|", false)
	var n_shadow := 0
	DirAccess.make_dir_recursive_absolute(out_dir)
	_load_blocks(src.path_join("twins.bin"))
	_load_textures(src, out_dir)
	if OS.get_environment("QC_TEXONLY") == "1":
		quit()
		return
	print("[twins] %d cloth blocks" % _blocks.size())
	var t0 := Time.get_ticks_msec()
	var report := FileAccess.open(out_dir.path_join("twins_report.tsv"), FileAccess.WRITE)
	report.store_line("unit\tfrom\tsurfaces_before\tsurfaces_after\tverts_before\tverts_in_old_surfaces_after\ttris_before\ttris_in_old_surfaces_after\tcopy_tris_cut\tcopies_cut\tcloth_tris_added\tblocks\tblocks_retextured\tcopies_with_right_texture")
	var blog := FileAccess.open(out_dir.path_join("twins_blocks.tsv"), FileAccess.WRITE)
	blog.store_line("unit\tblock\tcopies\t[surface, first vertex, vertices on the new mesh, page/layer, thumbnail distance]")
	var found := {}
	var units :=FileAccess.get_file_as_string(ufile if ufile != "" else src.path_join("units.txt")).split("\n", false)
	var n_written := 0
	var n_retex := 0
	var n_right := 0
	for u in units:
		u = u.strip_edges()
		var p := "res://gamedata/quest/m/%s.res" % u
		for b in bases:
			if FileAccess.file_exists(b.path_join(u + ".res")):
				p = b.path_join(u + ".res")
				break
		var mesh: ArrayMesh = load(p)
		if mesh == null:
			continue
		var ubox := mesh.get_aabb()
		var cand_blocks: Array = []
		for bi in _blocks.size():
			if (_blocks[bi][0] as AABB).intersects(ubox.grow(0.1)):
				cand_blocks.append(bi)
		if cand_blocks.is_empty():
			continue
		var surf_arrays: Array = []
		var tris_before := 0
		var verts_before := 0
		for s in mesh.get_surface_count():
			var a := mesh.surface_get_arrays(s)
			surf_arrays.append(a)
			verts_before += (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
			tris_before += (a[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
		var refd_of: Array = []
		var tol_of: Array = []
		var keys_of: Array = []
		for s in surf_arrays.size():
			var a: Array = surf_arrays[s]
			var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var refd := PackedByteArray()
			refd.resize(v.size())
			for i in (a[Mesh.ARRAY_INDEX] as PackedInt32Array):
				refd[i] = 1
			refd_of.append(refd)
			var ext := AABB()
			for i in v.size():
				ext = AABB(v[i], Vector3.ZERO) if i == 0 else ext.expand(v[i])
			var uvx := 1.0
			var keys := {}
			if a[Mesh.ARRAY_TEX_UV] != null:
				var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
				var ub := Rect2()
				for i in uv.size():
					ub = Rect2(uv[i], Vector2.ZERO) if i == 0 else ub.expand(uv[i])
					var k := _key(uv[i])
					if not keys.has(k):
						keys[k] = PackedInt32Array()
					var l: PackedInt32Array = keys[k]
					l.append(i)
					keys[k] = l
				uvx = maxf(ub.size.x, ub.size.y)
			keys_of.append(keys)
			# 16-bit positions / uvs over the surface's range: two steps of error
			tol_of.append([maxf(0.02, ext.get_longest_axis_size() / 65535.0 * 2.0), 0.004 + uvx / 65535.0 * 2.0, ext])
		# every block's copies in this unit: [surface, start, vertices on the new mesh, page/layer, thumb distance]
		var runs_of := {}
		for bi in cand_blocks:
			var blk: Array = _blocks[bi]
			var bp: PackedVector3Array = blk[1]
			var bu: PackedVector2Array = blk[3]
			var nv := bp.size()
			var k0 := _key(bu[0])
			for s in surf_arrays.size():
				var a: Array = surf_arrays[s]
				if a[Mesh.ARRAY_TEX_UV] == null:
					continue
				var ext: AABB = tol_of[s][2]
				if not ext.grow(0.1).intersects(blk[0]):
					continue
				var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
				var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
				var ptol: float = tol_of[s][0]
				var utol: float = tol_of[s][1]
				var refd: PackedByteArray = refd_of[s]
				var keys: Dictionary = keys_of[s]
				var starts := {}
				for dx in [-1, 0, 1]:
					for dy in [-1, 0, 1]:
						var kk := Vector2i((k0.x + dx + 256) % 256, (k0.y + dy + 256) % 256)
						if keys.has(kk):
							for i in (keys[kk] as PackedInt32Array):
								starts[i] = true
				for st in starts:
					var i0: int = st
					if i0 + nv > v.size():
						continue
					var shift := (uv[i0] - bu[0]).round()
					var ok := true
					var hits := 0
					var refs := 0
					for j in nv:
						var du := uv[i0 + j] - bu[j] - shift
						if absf(du.x) > utol or absf(du.y) > utol:
							ok = false
							break
						if v[i0 + j].distance_to(bp[j]) <= ptol:
							hits += 1
						refs += refd[i0 + j]
					if not ok or hits == 0 or refs * 2 < nv:
						continue
					if not runs_of.has(bi):
						runs_of[bi] = []
					var pg := _page_of(mesh, s, a, i0, blk[7])
					(runs_of[bi] as Array).append([s, i0, hits, pg[0], snappedf(pg[1], 0.001)])
		if runs_of.is_empty():
			# no cloth here; still written when an earlier preview in the override
			# chain (QC_ALSO) holds the unit, so this clean copy shadows it
			var shadow := false
			for d in also:
				if FileAccess.file_exists(d.path_join(u + ".res")):
					shadow = true
					break
			if shadow:
				ResourceSaver.save(mesh, out_dir.path_join(u + ".res"))
				n_shadow += 1
			continue
		var cut_mask: Array = []
		for s in surf_arrays.size():
			var m := PackedByteArray()
			m.resize((surf_arrays[s][Mesh.ARRAY_VERTEX] as PackedVector3Array).size())
			cut_mask.append(m)
		var copies_cut := 0
		var retex := 0
		var right := 0
		var kept_runs: Array = []
		var aabb := mesh.custom_aabb
		var added := {}   ## "kind:size" -> [pos, nrm, col, uv, c0 bytes, c1 bytes, idx]
		for bi in runs_of:
			var runs: Array = runs_of[bi]
			var blk: Array = _blocks[bi]
			found[bi] = true
			# the copy drawn with the primitive's own texture (closest thumbnail of its
			# page layer), then the one closest to the new mesh: its attributes are kept
			var best := 0
			for r in runs.size():
				var da: float = runs[r][4]
				var db: float = runs[best][4]
				if da < db - 0.005 or (absf(da - db) <= 0.005 and int(runs[r][2]) > int(runs[best][2])):
					best = r
			if float(runs[best][4]) <= THUMB_OK:
				right += 1
			var bp: PackedVector3Array = blk[1]
			var bn: PackedVector3Array = blk[2]
			var nv := bp.size()
			var s0: int = runs[best][0]
			var i0: int = runs[best][1]
			var a0: Array = surf_arrays[s0]
			var tid: int = blk[8]
			var kind: int = blk[5]
			if aabb.has_volume():
				for j in nv:
					aabb = aabb.expand(bp[j])
			if tid >= 0 and _tex_size.has(tid) and kind < KINDS.size():
				# every copy goes; the new mesh is appended with its own texture
				for r in runs.size():
					var m: PackedByteArray = cut_mask[int(runs[r][0])]
					for j in nv:
						m[int(runs[r][1]) + j] = 1
					cut_mask[int(runs[r][0])] = m
					copies_cut += 1
				var size: int = _tex_size[tid]
				var key := "%d:%d" % [kind, size]
				if not added.has(key):
					added[key] = [PackedVector3Array(), PackedVector3Array(), PackedColorArray(), PackedVector2Array(), PackedByteArray(), PackedByteArray(), PackedInt32Array()]
				var acc: Array = added[key]
				# packed arrays are values in GDScript: work on locals, store them back
				var ap: PackedVector3Array = acc[0]
				var an: PackedVector3Array = acc[1]
				var ac: PackedColorArray = acc[2]
				var au: PackedVector2Array = acc[3]
				var a4: PackedByteArray = acc[4]
				var a8: PackedByteArray = acc[5]
				var ai: PackedInt32Array = acc[6]
				var base: int = ap.size()
				var col: PackedColorArray = a0[Mesh.ARRAY_COLOR] if a0[Mesh.ARRAY_COLOR] != null else PackedColorArray()
				var c0: PackedByteArray = a0[Mesh.ARRAY_CUSTOM0] if a0[Mesh.ARRAY_CUSTOM0] != null else PackedByteArray()
				var c1: PackedByteArray = a0[Mesh.ARRAY_CUSTOM1] if a0[Mesh.ARRAY_CUSTOM1] != null else PackedByteArray()
				var s_c0 := _stride(a0, Mesh.ARRAY_CUSTOM0)
				var s_c1 := _stride(a0, Mesh.ARRAY_CUSTOM1)
				var bu: PackedVector2Array = blk[3]
				var layer: int = _tex_layer[tid]
				for j in nv:
					var i := i0 + j
					ap.append(bp[j])
					an.append(bn[j])
					ac.append(col[i] if not col.is_empty() else Color.WHITE)
					au.append(bu[j])
					var e := PackedByteArray([255, 128, 0, 254])
					if s_c0 == 4:
						e = c0.slice(i * 4, i * 4 + 4)
					a4.append_array(e)
					# custom1: layer, the copy's emissive code, no detail map
					var h := PackedByteArray()
					h.resize(8)
					h.encode_half(0, float(layer))
					h.encode_half(2, c1.decode_half(i * s_c1 + 2) if s_c1 >= 4 else 0.0)
					h.encode_half(4, 0.0)
					h.encode_half(6, 0.0)
					a8.append_array(h)
				for t in (blk[9] as PackedInt32Array):
					ai.append(base + t)
				added[key] = [ap, an, ac, au, a4, a8, ai]
				retex += 1
			else:
				# no texture to draw it with: the best copy takes the new positions
				var v: PackedVector3Array = a0[Mesh.ARRAY_VERTEX]
				var n: PackedVector3Array = a0[Mesh.ARRAY_NORMAL]
				for j in nv:
					v[i0 + j] = bp[j]
					n[i0 + j] = bn[j]
				a0[Mesh.ARRAY_VERTEX] = v
				a0[Mesh.ARRAY_NORMAL] = n
				kept_runs.append([s0, i0, nv])
				for r in runs.size():
					if r == best:
						continue
					var m: PackedByteArray = cut_mask[int(runs[r][0])]
					for j in nv:
						m[int(runs[r][1]) + j] = 1
					cut_mask[int(runs[r][0])] = m
					copies_cut += 1
			blog.store_line("%s\t%s\t%d\t%s" % [u, blk[4], runs.size(), str(runs)])
			if runs.size() > 1 or float(runs[best][4]) > THUMB_OK:
				print("[twins] %s %s: %d copies %s -> %s" % [u, blk[4], runs.size(), str(runs), "retextured" if tid >= 0 else "kept #%d" % best])
		# a copy another block keeps is never cut
		for kr in kept_runs:
			var km: PackedByteArray = cut_mask[int(kr[0])]
			for j in int(kr[2]):
				km[int(kr[1]) + j] = 0
			cut_mask[int(kr[0])] = km
		var nm := ArrayMesh.new()
		var tris_after := 0
		var verts_after := 0
		var twin_cut := 0
		for s in surf_arrays.size():
			var a: Array = surf_arrays[s]
			var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX]
			var m: PackedByteArray = cut_mask[s]
			var keep := PackedInt32Array()
			for t in range(0, idx.size(), 3):
				# a copy's triangles reference that copy only
				if m[idx[t]] and m[idx[t + 1]] and m[idx[t + 2]]:
					twin_cut += 1
					continue
				keep.append(idx[t])
				keep.append(idx[t + 1])
				keep.append(idx[t + 2])
			a[Mesh.ARRAY_INDEX] = keep if not keep.is_empty() else PackedInt32Array([0, 0, 0])
			tris_after += keep.size() / 3
			verts_after += (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
			nm.add_surface_from_arrays(mesh.surface_get_primitive_type(s), a, [], {}, mesh.surface_get_format(s))
			nm.surface_set_material(s, mesh.surface_get_material(s))
			nm.surface_set_name(s, mesh.surface_get_name(s))
		# the new cloth surfaces, padded with the unit box like quest_bake._pad (the
		# last two vertices of the unit's first surface), so they quantize alike
		var v_first: PackedVector3Array = surf_arrays[0][Mesh.ARRAY_VERTEX]
		var pad_lo := v_first[v_first.size() - 2]
		var pad_hi := v_first[v_first.size() - 1]
		var added_tris := 0
		for key in added:
			var acc: Array = added[key]
			var kk := (key as String).split(":")
			var kind := int(kk[0])
			var size := int(kk[1])
			var ap: PackedVector3Array = acc[0]
			var an: PackedVector3Array = acc[1]
			var ac: PackedColorArray = acc[2]
			var au: PackedVector2Array = acc[3]
			var a4: PackedByteArray = acc[4]
			var a8: PackedByteArray = acc[5]
			ap.append_array(PackedVector3Array([pad_lo, pad_hi]))
			an.append_array(PackedVector3Array([Vector3.UP, Vector3.UP]))
			ac.append_array(PackedColorArray([Color.WHITE, Color.WHITE]))
			au.append_array(PackedVector2Array([Vector2.ZERO, Vector2.ZERO]))
			var z4 := PackedByteArray()
			z4.resize(8)
			a4.append_array(z4)
			var z8 := PackedByteArray()
			z8.resize(16)
			a8.append_array(z8)
			var arrays := []
			arrays.resize(Mesh.ARRAY_MAX)
			arrays[Mesh.ARRAY_VERTEX] = ap
			arrays[Mesh.ARRAY_NORMAL] = an
			arrays[Mesh.ARRAY_COLOR] = ac
			arrays[Mesh.ARRAY_TEX_UV] = au
			arrays[Mesh.ARRAY_CUSTOM0] = a4
			arrays[Mesh.ARRAY_CUSTOM1] = a8
			arrays[Mesh.ARRAY_INDEX] = acc[6]
			var fmt := (Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) \
				| (Mesh.ARRAY_CUSTOM_RGBA_HALF << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT) | Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES
			nm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, fmt)
			var si := nm.get_surface_count() - 1
			nm.surface_set_material(si, _material(kind, size))
			nm.surface_set_name(si, KINDS[kind])
			added_tris += (acc[6] as PackedInt32Array).size() / 3
		nm.custom_aabb = aabb
		ResourceSaver.save(nm, out_dir.path_join(u + ".res"))
		n_written += 1
		n_retex += retex
		n_right += right
		var from := p.get_file() if p.begins_with("res://") else p.get_base_dir().get_file()
		report.store_line("%s\t%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d" % [u, from, mesh.get_surface_count(), nm.get_surface_count(), verts_before, verts_after, tris_before, tris_after, twin_cut, copies_cut, added_tris, runs_of.size(), retex, right])
	report.close()
	blog.close()
	var missing := FileAccess.open(out_dir.path_join("twins_unmatched.txt"), FileAccess.WRITE)
	var nmiss := 0
	for bi in _blocks.size():
		if not found.has(bi):
			missing.store_line(_blocks[bi][4])
			nmiss += 1
	missing.close()
	print("[twins] %d units written (+%d without cloth, shadowing QC_ALSO), %d of %d blocks matched, %d unit blocks retextured (%d had a copy with the right texture), in %d s" % [n_written, n_shadow, _blocks.size() - nmiss, _blocks.size(), n_retex, n_right, (Time.get_ticks_msec() - t0) / 1000])
	quit()
