class_name MemCensus
extends RefCounted
## Stability round 19: where the renderer's texture memory sits. One `[census]` line: every distinct Texture2D reachable
## from the scene tree (mesh surface materials, overrides, multimeshes, sprites, controls, viewports) and from the static
## caches (vehicle / ped / ptfx / GFX texture caches, vehicle and ped templates, weapon models), each counted once under
## the first group that reaches it, with its estimated GPU bytes (size x format x mip chain). Diagnostic only: it walks the
## whole tree (tens of ms) and is called by captures (soak_drive) and `--mem-census` (MemBudget, every 5 min).

const MIP := 4.0 / 3.0
const TOP_N := 16
static var _top: Array = []   ## [bytes, group, "<path or name> WxH fmt"] of every counted texture (cleared after the dump)
## memory round 10-31: distinct texture objects of one file (a file loaded twice outside the resource cache: an
## ImageTexture made per user, a CACHE_MODE_IGNORE read); path -> [count, bytes of one]
static var _by_path: Dictionary = {}
static var _lossless: Dictionary = {}   ## group -> [count, bytes] (memory round 4)

## {group: [count, bytes]} and the line printed.
static func dump(root: Node, label := "") -> Dictionary:
	var t0 := Time.get_ticks_usec()
	var seen := {}
	var groups := {}
	_walk(root, "", seen, groups, 0)
	# (the vehicle and ptfx caches are written by workers: copied under their locks, never iterated live)
	VehicleMaterials._cache_lock.lock()
	var vt := VehicleMaterials._textures.duplicate()
	VehicleMaterials._cache_lock.unlock()
	PtfxLibrary._lock.lock()
	var pt := PtfxLibrary._textures.duplicate()
	PtfxLibrary._lock.unlock()
	_cache(vt, "cache/vehicle_tex", seen, groups)
	_cache(PedMaterials._textures.duplicate(), "cache/ped_tex", seen, groups)
	_cache(pt, "cache/ptfx_tex", seen, groups)
	_cache(GfxLibrary._textures.duplicate(), "cache/gfx_tex", seen, groups)
	for k in GtaVehicleModel._templates:
		var v: Variant = GtaVehicleModel._templates[k]
		var n: Variant = (v as Dictionary).get("scene") if v is Dictionary else v
		if n is Node:
			_walk(n, "tpl/vehicle", seen, groups, 99)
	for k in AmbientPed._templates:
		var v: Variant = AmbientPed._templates[k]
		var n: Variant = (v as Dictionary).get("scene") if v is Dictionary else v
		if n is Node:
			_walk(n, "tpl/ped", seen, groups, 99)
	for k in HeldWeapon._models:
		if HeldWeapon._models[k] is Node:
			_walk(HeldWeapon._models[k], "tpl/weapon", seen, groups, 99)
	var keys := groups.keys()
	keys.sort_custom(func(a: String, b: String) -> bool: return groups[a][1] > groups[b][1])
	var parts := PackedStringArray()
	var total := 0.0
	for k in keys:
		total += groups[k][1]
	for k in keys.slice(0, 24):
		parts.append("%s %d/%.0f" % [k, groups[k][0], groups[k][1] / 1048576.0])
	_top.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var tops := PackedStringArray()
	for e in _top.slice(0, TOP_N):
		tops.append("%s %s %.1f" % [e[1], e[2], e[0] / 1048576.0])
	_top.clear()
	print("[census] %s textures %d, %.0f MB est. (renderer tex %.0f MB) in %.0f ms: %s" % [label, seen.size(), total / 1048576.0,
		Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) / 1048576.0, (Time.get_ticks_usec() - t0) / 1000.0,
		", ".join(parts)])
	print("[census] %s largest: %s" % [label, ", ".join(tops)])
	var dup_n := 0
	var dup_b := 0.0
	var dups: Array = []
	for p in _by_path:
		var e: Array = _by_path[p]
		if int(e[0]) > 1:
			dup_n += int(e[0]) - 1
			dup_b += (int(e[0]) - 1) * float(e[1])
			dups.append([(int(e[0]) - 1) * float(e[1]), "%s x%d" % [str(p).get_file(), int(e[0])]])
	dups.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	print("[census] %s duplicates: %d extra copies of %d files, %.1f MB: %s" % [label, dup_n, dups.size(), dup_b / 1048576.0,
		", ".join(dups.slice(0, 12).map(func(d: Array) -> String: return "%s %.1f" % [d[1], d[0] / 1048576.0]))])
	_by_path.clear()
	var lk := _lossless.keys()
	lk.sort_custom(func(a: String, b: String) -> bool: return _lossless[a][1] > _lossless[b][1])
	var ln := 0
	var lb := 0.0
	for k in lk:
		ln += int(_lossless[k][0])
		lb += float(_lossless[k][1])
	print("[census] %s uncompressed imports (Lossless, no mips; MB as RGBA8): %d textures, %.0f MB: %s" % [label, ln, lb / 1048576.0,
		", ".join(lk.slice(0, 12).map(func(k: String) -> String: return "%s %d/%.0f" % [k, _lossless[k][0], _lossless[k][1] / 1048576.0]))])
	_lossless.clear()
	return groups

## The group of a node: its first two levels under Main (three under QuestWorld / Player / Population), per-object names
## (Vehicle_<model>, @...@) collapsed into their class.
static func _group(n: Node) -> String:
	var segs := String(n.get_path()).split("/", false)   # root, Main, ...
	var k := 3
	if segs.size() > 2 and segs[2] in ["QuestWorld", "Player", "Population"]:
		k = 4
	var out := PackedStringArray()
	for i in range(1, mini(segs.size(), k)):
		var s := segs[i]
		if s.begins_with("Vehicle_") or s.begins_with("@"):
			s = "<%s>" % n.get_class() if i == segs.size() - 1 else s.get_slice("_", 0)
		out.append(s)
	return "/".join(out)

static func _walk(n: Node, group: String, seen: Dictionary, groups: Dictionary, depth: int) -> void:
	var g := group
	if depth < 99 and depth <= 3:
		g = _group(n) if n.is_inside_tree() else group
	if n is GeometryInstance3D:
		_res((n as GeometryInstance3D).material_override, g, seen, groups)
		_res((n as GeometryInstance3D).material_overlay, g, seen, groups)
	if n is MeshInstance3D:
		var mi := n as MeshInstance3D
		for i in mi.get_surface_override_material_count():
			_res(mi.get_surface_override_material(i), g, seen, groups)
		_mesh(mi.mesh, g, seen, groups)
	elif n is MultiMeshInstance3D:
		var mm := (n as MultiMeshInstance3D).multimesh
		if mm != null:
			_mesh(mm.mesh, g, seen, groups)
	elif n is GPUParticles3D:
		var gp := n as GPUParticles3D
		_res(gp.process_material, g, seen, groups)
		for i in gp.draw_passes:
			_mesh(gp.get_draw_pass_mesh(i), g, seen, groups)
	elif n is SpriteBase3D:
		_tex((n as SpriteBase3D).get("texture"), g, seen, groups)
	elif n is TextureRect:
		_tex((n as TextureRect).texture, g, seen, groups)
	elif n is CanvasItem:
		_res((n as CanvasItem).material, g, seen, groups)
	elif n is SubViewport:
		var sv := n as SubViewport
		var b := float(sv.size.x * sv.size.y * 4)
		if not seen.has(sv.get_instance_id()):
			seen[sv.get_instance_id()] = true
			_add(groups, g + " (vp)", b)
	for c in n.get_children(true):
		_walk(c, g, seen, groups, depth + 1 if depth < 99 else 99)

static func _mesh(m: Mesh, g: String, seen: Dictionary, groups: Dictionary) -> void:
	if m == null:
		return
	for i in m.get_surface_count():
		_res(m.surface_get_material(i), g, seen, groups)

static func _res(r: Resource, g: String, seen: Dictionary, groups: Dictionary) -> void:
	if r == null:
		return
	if r is Texture2D:
		_tex(r, g, seen, groups)
		return
	if not r is Material:
		return
	var id := r.get_instance_id()
	if seen.has(id):
		return
	seen[id] = true
	if r is ShaderMaterial:
		var sm := r as ShaderMaterial
		if sm.shader != null:
			for u in _samplers(sm.shader):
				var v: Variant = sm.get_shader_parameter(u)
				if v is Texture:
					_tex(v, g, seen, groups)
		_res(sm.next_pass, g, seen, groups)
	elif r is BaseMaterial3D:
		var bm := r as BaseMaterial3D
		for p in BaseMaterial3D.TEXTURE_MAX:
			_tex(bm.get_texture(p), g, seen, groups)
		_res(bm.next_pass, g, seen, groups)

## A shader's sampler uniforms, read from its code (Shader.get_shader_uniform_list asks the rendering server and, in
## the soak, a census that used it left the game hanging some seconds later: shaders compiled on workers meanwhile).
static var _sampler_names: Dictionary = {}   ## shader instance id -> PackedStringArray
static var _sampler_re: RegEx

static func _samplers(sh: Shader) -> PackedStringArray:
	var id := sh.get_instance_id()
	if _sampler_names.has(id):
		return _sampler_names[id]
	if _sampler_re == null:
		_sampler_re = RegEx.create_from_string(r"uniform\s+sampler\w*\s+(\w+)")
	var out := PackedStringArray()
	for m in _sampler_re.search_all(sh.code):
		out.append(m.get_string(1))
	_sampler_names[id] = out
	return out

static func _cache(d: Dictionary, g: String, seen: Dictionary, groups: Dictionary) -> void:
	for k in d:
		var v: Variant = d[k]
		if v is Texture:
			_tex(v, g, seen, groups)
		elif v is Array:
			for e in v:
				if e is Texture:
					_tex(e, g, seen, groups)

static func _tex(t: Variant, g: String, seen: Dictionary, groups: Dictionary) -> void:
	if not t is Texture:
		return
	var id := (t as Object).get_instance_id()
	if seen.has(id):
		return
	seen[id] = true
	var b := bytes_of(t)
	_add(groups, g, b)
	# memory round 4 (11-01): imported textures the import left uncompressed ("Lossless": RGBA8 / RGB8 on the GPU,
	# no mip chain), by group; the headset gets these same files (pack_dir.gd packs the import's only variant)
	if t is CompressedTexture2D and (t as Resource).resource_path != "" and _bpp((t as CompressedTexture2D).get_format()) >= 2.0:
		var tw := t as Texture2D
		_add(_lossless, g, tw.get_width() * tw.get_height() * 4.0)
	var nm := (t as Resource).resource_path.get_file() if (t as Resource).resource_path != "" else (t as Resource).resource_name
	var wh := Vector2i((t as Texture2D).get_width(), (t as Texture2D).get_height()) if t is Texture2D else Vector2i.ZERO
	_top.append([b, g, "%s %dx%d" % [nm, wh.x, wh.y]])
	var key := (t as Resource).resource_path
	if key != "":
		var e: Array = _by_path.get(key, [0, b])
		e[0] = int(e[0]) + 1
		_by_path[key] = e

static func _add(groups: Dictionary, g: String, b: float) -> void:
	if not groups.has(g):
		groups[g] = [0, 0.0]
	groups[g][0] += 1
	groups[g][1] += b

## Estimated GPU bytes of a texture.
static func bytes_of(t: Texture) -> float:
	var fmt := -1
	var mips := true
	var layers := 1
	if t is ImageTexture:
		fmt = (t as ImageTexture).get_format()
	elif t is CompressedTexture2D:
		fmt = (t as CompressedTexture2D).get_format()
	elif t is PortableCompressedTexture2D:
		fmt = (t as PortableCompressedTexture2D).get_format()
	elif t is ImageTextureLayered:
		fmt = (t as ImageTextureLayered).get_format()
		layers = (t as ImageTextureLayered).get_layers()
		mips = (t as ImageTextureLayered).has_mipmaps()
	elif t is ViewportTexture:
		fmt = Image.FORMAT_RGBA8
		mips = false
	var w := 0
	var h := 0
	if t is Texture2D:
		w = (t as Texture2D).get_width()
		h = (t as Texture2D).get_height()
	elif t is TextureLayered:
		w = (t as TextureLayered).get_width()
		h = (t as TextureLayered).get_height()
	return w * h * layers * _bpp(fmt) * (MIP if mips else 1.0)

static func _bpp(fmt: int) -> float:
	match fmt:
		Image.FORMAT_L8, Image.FORMAT_R8:
			return 1.0
		Image.FORMAT_LA8, Image.FORMAT_RG8:
			return 2.0
		Image.FORMAT_RGB8:
			return 4.0   # (padded to RGBA on the GPU)
		Image.FORMAT_RGBAH:
			return 8.0
		Image.FORMAT_RGBAF:
			return 16.0
		Image.FORMAT_DXT1, Image.FORMAT_RGTC_R, Image.FORMAT_ETC, Image.FORMAT_ETC2_RGB8, Image.FORMAT_ETC2_R11:
			return 0.5
		Image.FORMAT_DXT3, Image.FORMAT_DXT5, Image.FORMAT_RGTC_RG, Image.FORMAT_BPTC_RGBA, Image.FORMAT_ETC2_RGBA8, \
				Image.FORMAT_ASTC_4x4, Image.FORMAT_ETC2_RG11, Image.FORMAT_DXT5_RA_AS_RG:
			return 1.0
		Image.FORMAT_ASTC_8x8:
			return 0.25
	return 4.0
