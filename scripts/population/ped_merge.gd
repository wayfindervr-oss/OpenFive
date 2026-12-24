class_name PedMerge
extends RefCounted
## Perf round 7: an ambient ped outfit's high drawable LOD in as few draws as its shaders allow. The game draws
## each component (head, uppr, lowr, feet, hair, ...) with its own material; here the components whose ped
## shader variant is the same (mode x skin x double-sided: the render modes Godot cannot switch per pixel) are
## concatenated into one skinned surface, one draw and one skinning dispatch for all of them. Each vertex
## carries its component's slot in UV2.x; the merged material (PedMaterials.merged) selects that slot's
## textures and parameters per pixel with the same samplers, the same LOD (textureGrad on the surface's own UV
## derivatives x 2^mip_bias) and the same terms as the per-component material, so the image is unchanged.
## Surfaces of hidden layers (PedMaterials.hidden: an invisible alpha draw before) are left out.
## The skins are concatenated (each component's binds, its bone indices offset by the binds before it).
## Built once per outfit template on the ped preloader's worker (AmbientPed.build_template).
## QC_PED_MERGE=0: the per-component meshes (before).
##
## Perf round 8 (QC_PED_MERGE=2, the default; 1 = round 7's grouping): the variants that differ only in what a
## fragment shader can do per pixel share a surface too. Opaque, cut-out and hashed hair (all drawn in the opaque
## pass), single- and double-sided, 4 and 8 bone weights: one "mixed" surface (cull_disabled; a single-sided
## slot discards its back faces, which cull_back did not draw; a cut-out slot discards under its threshold as
## ALPHA_SCISSOR did; an opaque slot writes alpha 1, which the alpha hash never discards; 4-weight vertices are
## padded with zero weights). Only the diffuse model (skin's lambert_wrap vs lambert: a render mode) and blend
## (the transparent pass) still split. A group's slots go MAX_SLOTS to a surface; a chunk whose slots all share
## one variant keeps that variant's own shader (no discard).

##
## Perf round 10 (QC_PED_MERGE=3, the default; 2 = round 8): skin and cloth share a surface. Since characters
## round 12 every ped shader has its own light() (PedMaterials.light_model "gta"): the skin's look comes per pixel
## from the spec map's blue channel and per-slot uniforms, and Godot ignores the diffuse render mode (lambert_wrap
## vs lambert) once a shader has a light() function, so the skin and cloth shaders are the same program. The
## mixed group then takes up to MAX_SLOTS_SHARED components (3 textures each: 24 sampled images, every one with
## Godot's shared samplers): a near ped is one skinned surface (plus blend layers and rigid props).

const MAX_SLOTS := 4   ## components per merged surface (3 samplers each)
const MAX_SLOTS_SHARED := 8   ## perf round 10: skin and cloth in one mixed surface
const META_SLOTS := "merged_slots"   ## per merged surface: Array of the slots' material keys

static var enabled := OS.get_environment("QC_PED_MERGE") != "0"
## perf round 8: mixed variants in one surface (above)
static var mixed := enabled and OS.get_environment("QC_PED_MERGE") != "1"
## perf round 10: skin and cloth in one surface (only with the round-12 light(), which makes them one shader)
static var shared_skin := mixed and OS.get_environment("QC_PED_MERGE") != "2" and PedMaterials.skin_is_uniform()

## Merges `scene`'s LOD-0 meshes (meta "lod" 0, skinned to `skel`) in place. Returns the draws before / after.
static func merge_high(scene: Node3D, skel: Skeleton3D, mats: Dictionary) -> Vector2i:
	var comps: Array[MeshInstance3D] = []
	for n in scene.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		if int(mi.get_meta("lod", 0)) == 0 and mi.mesh != null:
			comps.append(mi)
	if comps.size() < 2:
		return Vector2i(-1, -1)
	var xf := comps[0].transform
	var parent := comps[0].get_parent()
	var before := 0
	# group the surfaces: variant -> [[mi, surface, key]]
	var groups := {}
	var order: Array = []
	var leftover := {}   # mi -> true: a component that keeps its own node (not mergeable)
	for mi in comps:
		var mesh := mi.mesh as ArrayMesh
		var ok := mesh != null and mi.skin != null and mi.get_parent() == parent and mi.transform.is_equal_approx(xf) \
			and mesh.get_blend_shape_count() == 0
		for s in (mesh.get_surface_count() if mesh != null else 0):
			before += 1
			if not ok:
				leftover[mi] = true
				continue
			var src := mesh.surface_get_material(s)
			var key := src.resource_name if src else ""
			if not mats.has(key):
				leftover[mi] = true
				continue
			var desc: Dictionary = mats[key]
			if bool(desc.get("hidden", false)):
				continue   # drawn before (an invisible alpha draw), left out now
			if mesh.surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
				leftover[mi] = true
				continue
			var eight := (mesh.surface_get_format(s) & Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS) != 0
			var mode := str(desc.get("mode", "opaque"))
			var sk := bool(desc.get("skin", false)) and not shared_skin
			var g := "%s/%s/%s/%s" % [mode, sk, bool(desc.get("double_sided", false)), eight]
			if mixed and mixable(mode):
				g = "mixed/%s" % sk
			if not groups.has(g):
				groups[g] = []
				order.append(g)
			groups[g].append([mi, s, key, eight])
	if not leftover.is_empty():
		# a component that cannot be merged keeps all of its surfaces: merge only the others' surfaces
		for g in order:
			groups[g] = (groups[g] as Array).filter(func(e): return not leftover.has(e[0]))
	# the merged skin: every mergeable component's binds, in order
	var skin := Skin.new()
	var bind_off := {}
	for mi in comps:
		if leftover.has(mi) or mi.skin == null:
			continue
		bind_off[mi] = skin.get_bind_count()
		var sk := mi.skin
		for b in sk.get_bind_count():
			var i := skin.get_bind_count()
			skin.add_bind(sk.get_bind_bone(b), sk.get_bind_pose(b))
			if sk.get_bind_name(b) != StringName():
				skin.set_bind_name(i, sk.get_bind_name(b))
	var out := ArrayMesh.new()
	var slots_meta: Array = []
	for g in order:
		var entries: Array = groups[g]
		var per := MAX_SLOTS_SHARED if shared_skin and g.begins_with("mixed/") else MAX_SLOTS
		var at := 0
		while at < entries.size():
			var chunk := entries.slice(at, at + per)
			at += per
			var eight8: bool = g.ends_with("true") if not g.begins_with("mixed/") else chunk.any(func(e): return bool(e[3]))
			_add_surface(out, chunk, bind_off, eight8)
			var keys: Array = []
			for e in chunk:
				if not keys.has(e[2]):
					keys.append(e[2])
			slots_meta.append(keys)
	if out.get_surface_count() == 0:
		return Vector2i(before, before)
	out.set_meta(META_SLOTS, slots_meta)
	var merged := MeshInstance3D.new()
	merged.name = "merged_high"
	merged.mesh = out
	merged.skin = skin
	merged.transform = xf
	merged.set_meta("lod", 0)
	parent.add_child(merged)
	merged.owner = scene
	merged.skeleton = merged.get_path_to(skel)
	var after := out.get_surface_count()
	for mi in comps:
		if leftover.has(mi):
			after += mi.mesh.get_surface_count()
			continue
		mi.get_parent().remove_child(mi)
		mi.free()
	return Vector2i(before, after)

static func continue_indices(I: PackedInt32Array, a: Array, base: int, n: int) -> void:
	var idx: Variant = a[Mesh.ARRAY_INDEX]
	if idx is PackedInt32Array and not (idx as PackedInt32Array).is_empty():
		for i in (idx as PackedInt32Array):
			I.append(i + base)
	else:
		for i in n:
			I.append(base + i)

## the modes that can share a mixed surface (drawn in the opaque pass with per-pixel discards)
static func mixable(mode: String) -> bool:
	return mode == "opaque" or mode == "cutout" or (mode == "hair" and PedMaterials.hair_mode != "blend")

## One merged surface from `chunk` ([mi, surface, key] each); the slot of a vertex = its key's index in the chunk's
## distinct keys (UV2.x).
static func _add_surface(out: ArrayMesh, chunk: Array, bind_off: Dictionary, eight: bool) -> void:
	var keys: Array = []
	for e in chunk:
		if not keys.has(e[2]):
			keys.append(e[2])
	var nb := 8 if eight else 4
	var V := PackedVector3Array()
	var N := PackedVector3Array()
	var T := PackedFloat32Array()
	var C := PackedColorArray()
	var UV := PackedVector2Array()
	var UV2 := PackedVector2Array()
	var B := PackedInt32Array()
	var W := PackedFloat32Array()
	var I := PackedInt32Array()
	for e in chunk:
		var mi := e[0] as MeshInstance3D
		var a := mi.mesh.surface_get_arrays(int(e[1]))
		if a.size() <= Mesh.ARRAY_VERTEX or a[Mesh.ARRAY_VERTEX] == null:
			continue   # (headless: the dummy renderer keeps no mesh arrays)
		var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var n := v.size()
		var base := V.size()
		V.append_array(v)
		var nn: Variant = a[Mesh.ARRAY_NORMAL]
		if nn is PackedVector3Array and (nn as PackedVector3Array).size() == n:
			N.append_array(nn)
		else:
			for i in n:
				N.append(Vector3.UP)
		var tt: Variant = a[Mesh.ARRAY_TANGENT]
		if tt is PackedFloat32Array and (tt as PackedFloat32Array).size() == n * 4:
			T.append_array(tt)
		else:
			for i in n:
				T.append_array([1.0, 0.0, 0.0, 1.0])
		var cc: Variant = a[Mesh.ARRAY_COLOR]
		if cc is PackedColorArray and (cc as PackedColorArray).size() == n:
			C.append_array(cc)
		else:
			for i in n:
				C.append(Color(1, 1, 1, 1))
		var uu: Variant = a[Mesh.ARRAY_TEX_UV]
		if uu is PackedVector2Array and (uu as PackedVector2Array).size() == n:
			UV.append_array(uu)
		else:
			UV.resize(UV.size() + n)
		var slot := float(keys.find(e[2]))
		for i in n:
			UV2.append(Vector2(slot, 0.0))
		var bb: PackedInt32Array = a[Mesh.ARRAY_BONES]
		var ww: PackedFloat32Array = a[Mesh.ARRAY_WEIGHTS]
		var off: int = bind_off.get(mi, 0)
		if eight and bb.size() == n * 4 and ww.size() == n * 4:
			# perf round 8 (mixed): a 4-weight component in an 8-weight surface, padded with zero weights
			for i in n:
				for j in 4:
					B.append(bb[i * 4 + j] + off)
					W.append(ww[i * 4 + j])
				for j in 4:
					B.append(off)
					W.append(0.0)
			continue_indices(I, a, base, n)
			continue
		for i in bb.size():
			# unused influences (weight 0) keep their index in range too
			B.append(bb[i] + off)
		W.append_array(ww)
		if bb.size() != n * nb or ww.size() != n * nb:
			push_warning("PedMerge: unexpected bone arrays in %s" % mi.name)
		continue_indices(I, a, base, n)
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = V
	arr[Mesh.ARRAY_NORMAL] = N
	arr[Mesh.ARRAY_TANGENT] = T
	arr[Mesh.ARRAY_COLOR] = C
	arr[Mesh.ARRAY_TEX_UV] = UV
	arr[Mesh.ARRAY_TEX_UV2] = UV2
	arr[Mesh.ARRAY_BONES] = B
	arr[Mesh.ARRAY_WEIGHTS] = W
	arr[Mesh.ARRAY_INDEX] = I
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS if eight else 0)
