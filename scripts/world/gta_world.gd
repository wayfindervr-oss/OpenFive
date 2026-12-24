extends Node3D
## Loads a scene description written by converter/build_scene.py
## (res://gamedata/scenes/<name>.json) and instances the map:
##   * one ArrayMesh per archetype and drawable LOD, loaded from the .glb at
##     runtime (GLTFDocument; the map files are .gdignore'd, never imported);
##   * the drawable LOD (high/med/low/vlow) is picked per instance from its
##     distance to the scene camera and the drawable's own switch distances;
##   * repeats of one mesh share a MultiMesh, single uses a MeshInstance3D;
##   * materials follow the GTA shader recorded in the material extras
##     (gta_materials.gd); grass batches become MultiMeshes; water.xml quads
##     become flat water surfaces.

const Materials := preload("res://scripts/world/gta_materials.gd")
const LOD_ORDER := ["high", "med", "low", "vlow"]
## Mesh variants per drawable LOD, from the models' render mask (see converter/gta5/worldexport.py):
## "" visible + shadow caster, ":ns" visible only, ":so" shadow caster only.
## ":cable" holds cable (power line) surfaces split off at load: their
## camera-facing extrusion must not run in the shadow pass.
## ":fur" holds grass_fur surfaces (their shells must not shadow each other).
const VARIANTS := ["", ":ns", ":so", ":cable", ":fur"]

var scene: Dictionary = {}
var materials = Materials.new()
var stats := {}
var lod_scale := 1.0

var _meshes := {}   # archetype -> {lod: ArrayMesh}
var _failed := {}

func load_scene(path: String) -> bool:
	var txt := FileAccess.get_file_as_string(path)
	if txt.is_empty():
		push_error("gta_world: cannot read " + path)
		return false
	var d = JSON.parse_string(txt)
	if not d is Dictionary:
		push_error("gta_world: bad scene json " + path)
		return false
	scene = d
	var t0 := Time.get_ticks_msec()
	var groups := {}  # "arch|lod|variant" -> Array[Transform3D]
	var n := 0
	for inst in scene["instances"]:
		var arch: String = inst[0]
		var dist: float = inst[2]
		var m: Array = inst[3]
		var xf := Transform3D(Basis(Vector3(m[0], m[1], m[2]), Vector3(m[3], m[4], m[5]), Vector3(m[6], m[7], m[8])), Vector3(m[9], m[10], m[11]))
		var lod := _pick_lod(arch, dist)
		if lod == "":
			continue
		# entity render-pass flags: 0 normal, 1 never casts shadows, 2 shadow caster only
		var emode: int = int(inst[4]) if inst.size() > 4 else 0
		var meshes := _meshes_of(arch)
		for variant in VARIANTS:
			if not meshes.has(lod + variant):
				continue
			if emode == 1 and variant == ":so":
				continue
			var k: String = arch + "|" + lod + variant + "|" + str(emode)
			if not groups.has(k):
				groups[k] = []
			groups[k].append(xf)
		n += 1
	var mesh_nodes := 0
	for k in groups:
		var parts: PackedStringArray = k.split("|")
		var mesh: ArrayMesh = _mesh(parts[0], parts[1])
		if mesh == null:
			continue
		var shadow := GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		if parts[1].ends_with(":ns") or parts[1].ends_with(":cable") or parts[1].ends_with(":fur"):
			shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		elif parts[1].ends_with(":so"):
			shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		match int(parts[2]):
			1:
				shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			2:
				if parts[1].ends_with(":ns") or parts[1].ends_with(":cable") or parts[1].ends_with(":fur"):
					continue
				shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		var xfs: Array = groups[k]
		var gi: GeometryInstance3D
		if xfs.size() == 1:
			var mi := MeshInstance3D.new()
			mi.mesh = mesh
			mi.transform = xfs[0]
			gi = mi
		else:
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = mesh
			mm.instance_count = xfs.size()
			for i in xfs.size():
				mm.set_instance_transform(i, xfs[i])
			var mmi := MultiMeshInstance3D.new()
			mmi.multimesh = mm
			gi = mmi
		gi.name = parts[0] + "_" + parts[1].replace(":", "_") + "_" + parts[2]
		gi.cast_shadow = shadow
		add_child(gi)
		mesh_nodes += 1
	_build_grass()
	_build_water()
	stats = {"instances": n, "mesh_nodes": mesh_nodes, "archetypes_failed": _failed.size(),
		"textures": materials.loaded_textures, "textures_missing": materials.missing_textures,
		"load_ms": Time.get_ticks_msec() - t0}
	print("[gta_world] ", scene.get("name", ""), " ", stats)
	if _failed.size() > 0:
		print("[gta_world] failed meshes: ", _failed.keys().slice(0, 20))
	return true

func _pick_lod(arch: String, dist: float) -> String:
	var a: Dictionary = scene["archetypes"].get(arch, {})
	var lods: Array = []
	for l in a.get("lods", []):
		var base: String = String(l).split(":")[0]
		if not base in lods:
			lods.append(base)
	if lods.is_empty():
		return ""
	var dists = a.get("lod_dists")
	var want := "high"
	if dists is Array and dists.size() >= 4:
		want = "vlow"
		for i in 4:
			if dist <= float(dists[i]) * lod_scale:
				want = LOD_ORDER[i]
				break
	# the nearest-to-wanted LOD that exists (fall back to finer, then coarser)
	var wi := LOD_ORDER.find(want)
	for j in range(wi, -1, -1):
		if LOD_ORDER[j] in lods:
			return LOD_ORDER[j]
	for j in range(wi, 4):
		if LOD_ORDER[j] in lods:
			return LOD_ORDER[j]
	return ""

func _meshes_of(arch: String) -> Dictionary:
	if not _meshes.has(arch):
		_meshes[arch] = _load_glb(arch)
	return _meshes[arch]

func _mesh(arch: String, lod: String) -> ArrayMesh:
	return _meshes_of(arch).get(lod)

func _load_glb(arch: String) -> Dictionary:
	var out := {}
	var a: Dictionary = scene["archetypes"].get(arch, {})
	var path: String = a.get("glb", "")
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if path == "" or doc.append_from_file(ProjectSettings.globalize_path(path), st) != OK:
		_failed[arch] = true
		return out
	var js: Dictionary = st.json
	var mats: Array = js.get("materials", [])
	var gmeshes := st.get_meshes()
	var jmeshes: Array = js.get("meshes", [])
	for i in gmeshes.size():
		var im: ImporterMesh = gmeshes[i].mesh
		var lod_name: String = jmeshes[i].get("name", "high")
		var shadow_only := lod_name.ends_with(":so")
		var prims: Array = jmeshes[i].get("primitives", [])
		var am := ArrayMesh.new()
		var cable := ArrayMesh.new()
		var fur := ArrayMesh.new()
		for s in im.get_surface_count():
			var mat: Material = null
			if s < prims.size() and prims[s].has("material"):
				var mj: Dictionary = mats[int(prims[s]["material"])]
				mat = materials.material(mj.get("extras", {}))
				if mat == null and shadow_only:
					mat = materials.shadow_material()
				if mat == null:
					continue  # not drawn in the colour pass
			var arrays := im.get_surface_arrays(s)
			if arrays[Mesh.ARRAY_TANGENT] == null and materials.uses_normal_map(mat) and arrays[Mesh.ARRAY_TEX_UV] != null and arrays[Mesh.ARRAY_NORMAL] != null:
				arrays = _with_tangents(arrays)
			var fmt := im.get_surface_format(s) & (Mesh.ARRAY_FORMAT_CUSTOM_MASK << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)
			var target := cable if materials.is_cable(mat) else (fur if materials.is_fur(mat) else am)
			target.add_surface_from_arrays(im.get_surface_primitive_type(s), arrays, [], {}, fmt)
			target.surface_set_material(target.get_surface_count() - 1, mat)
		if am.get_surface_count() > 0:
			out[lod_name] = am
		if cable.get_surface_count() > 0:
			out[lod_name.split(":")[0] + ":cable"] = cable
		if fur.get_surface_count() > 0:
			out[lod_name.split(":")[0] + ":fur"] = fur
	return out

## Some normal-mapped GTA geometry carries no tangents; build them from UVs.
func _with_tangents(arrays: Array) -> Array:
	var custom = arrays[Mesh.ARRAY_CUSTOM0]
	var st := SurfaceTool.new()
	var plain := arrays.duplicate()
	plain[Mesh.ARRAY_CUSTOM0] = null
	st.create_from_arrays(plain)
	st.generate_tangents()
	var out := st.commit_to_arrays()
	if out[Mesh.ARRAY_VERTEX].size() != arrays[Mesh.ARRAY_VERTEX].size():
		return arrays  # SurfaceTool re-indexed; keep the original
	out[Mesh.ARRAY_CUSTOM0] = custom
	return out

# -- grass ------------------------------------------------------------------

func _build_grass() -> void:
	var gf = scene.get("grass_file")
	if gf == null or scene.get("grass", []).is_empty():
		return
	var blob := FileAccess.get_file_as_bytes(gf)
	if blob.is_empty():
		return
	var cam: Array = scene["camera"]["position"]
	var cam_pos := Vector3(cam[0], cam[1], cam[2])
	for b in scene["grass"]:
		var arch: String = b["archetype"]
		var mesh := _mesh(arch, "high")
		if mesh == null:
			mesh = _mesh(arch, "high:ns")
		if mesh == null:
			continue
		var f := blob.slice(int(b["offset"]), int(b["offset"]) + int(b["count"]) * 44).to_float32_array()
		var cnt := int(b["count"])
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.mesh = mesh
		mm.instance_count = cnt
		var orient: float = b.get("orient_to_terrain", 0.0)
		for i in cnt:
			var o := i * 11
			var pos := Vector3(f[o], f[o + 1], f[o + 2])
			var sc: float = f[o + 3]
			var nrm := Vector3(f[o + 8], f[o + 9], f[o + 10])
			var up := Vector3.UP.lerp(nrm, clampf(orient, 0.0, 1.0)).normalized()
			# deterministic yaw from the instance position
			var yaw := fposmod(pos.x * 12.9898 + pos.z * 78.233, TAU)
			var basis := Basis(Vector3.UP, yaw)
			if up.dot(Vector3.UP) < 0.9999:
				var axis := Vector3.UP.cross(up).normalized()
				basis = Basis(axis, Vector3.UP.angle_to(up)) * basis
			mm.set_instance_transform(i, Transform3D(basis.scaled(Vector3(sc, sc, sc)), pos))
			mm.set_instance_color(i, Color(f[o + 4], f[o + 5], f[o + 6], f[o + 7]))
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.name = "grass_" + arch
		add_child(mmi)

# -- water ------------------------------------------------------------------

func _build_water() -> void:
	var quads: Array = scene.get("water", [])
	if quads.is_empty():
		return
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_normal(Vector3.UP)
	for q in quads:
		var x0: float = q[0]
		var x1: float = q[1]
		var y0: float = q[2]
		var y1: float = q[3]
		var z: float = q[4]
		# GTA (x, y, z) -> Godot (x, z, -y)
		var a := Vector3(x0, z, -y0)
		var b := Vector3(x1, z, -y0)
		var c := Vector3(x1, z, -y1)
		var d := Vector3(x0, z, -y1)
		st.add_vertex(a); st.add_vertex(c); st.add_vertex(b)
		st.add_vertex(a); st.add_vertex(d); st.add_vertex(c)
	var mesh := st.commit()
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = materials.water_material if materials.water_material else materials._default_water()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.name = "Water"
	add_child(mi)
