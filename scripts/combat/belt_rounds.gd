extends RefCounted
## The machine guns' belt as the box runs out (physical reloading, an optional mode; the 11-07 evening playtest: "when
## the box empties, the visible chain of bullets on the gun stays"). The gun model's own belt: the surface skinned to
## `Gun_Feed` (WEAPON_MG w_mg_mg: 13 rounds, WEAPON_COMBATMG w_mg_combatmg: 10), each round one island of its
## vertices (a cartridge, longest side >= ROUND_MIN_M). The rounds are ordered along the belt's chain from the box's
## end to the receiver's (the end farther from the box's own model; without one, the higher end). With n rounds left
## in the gun and fewer than the belt shows, only the n nearest the receiver are drawn (the belt's tail has come up out
## of the box); none at 0; all again with a new box.
## Drawn: the gun's mesh without its belt surface (built once per model) plus the belt's rounds on a mesh of their own
## on the same skeleton and skin (rebuilt when the count drawn changes: a few hundred vertices), so a full belt draws
## the gun's own mesh untouched. INFERRED (VR): GTA V keeps its belt drawn. QC_OLD_BELT=1: the belt stays.

const FEED_BONE := "Gun_Feed"
const ROUND_MIN_M := 0.03
const OWN_K := 0.9   ## the share of the surface's vertices whose heaviest bone is Gun_Feed

var mi: MeshInstance3D          ## the gun's skinned mesh
var surface := -1               ## its belt surface
var full: Mesh                  ## the gun's own mesh
var rounds: Array = []          ## [PackedInt32Array of triangle indices], box end first .. receiver end last
var keep := PackedInt32Array()  ## the belt surface's triangles that are not rounds (always drawn)
var shown := -1                 ## rounds drawn now (-1: the gun's own mesh, the whole belt)
var _arrays: Array = []
var _flags := 0
var _mat: Material
var _belt_mi: MeshInstance3D
var _overrides: Array = []

static var _no_belt: Dictionary = {}   ## the gun's mesh (resource id) -> the same mesh without its belt surface

static func enabled() -> bool:
	return OS.get_environment("QC_OLD_BELT") != "1"

## The belt of the gun `model` (null: no Gun_Feed belt). `box`: the attached box's node (its end of the belt).
static func create(model: Node3D, box: Node3D = null) -> RefCounted:
	if model == null:
		return null
	for n in model.find_children("*", "MeshInstance3D", true, false):
		var m := n as MeshInstance3D
		if m.mesh == null or m.skin == null or (box != null and box.is_ancestor_of(m)):
			continue
		var sk := m.get_node_or_null(m.skeleton) as Skeleton3D
		if sk == null or sk.find_bone(FEED_BONE) < 0:
			continue
		for s in m.mesh.get_surface_count():
			if _feed_surface(m, sk, s):
				var b = (load("res://scripts/combat/belt_rounds.gd") as GDScript).new()
				b.mi = m
				b.surface = s
				b.full = m.mesh
				b._split(box)
				return b if not b.rounds.is_empty() else null
	return null

## The surface's vertices mostly weighted to Gun_Feed.
static func _feed_surface(m: MeshInstance3D, sk: Skeleton3D, s: int) -> bool:
	var arr := m.mesh.surface_get_arrays(s)
	var bones: Variant = arr[Mesh.ARRAY_BONES]
	var weights: Variant = arr[Mesh.ARRAY_WEIGHTS]
	var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	if bones == null or weights == null or verts.is_empty():
		return false
	var stride: int = (bones as Variant).size() / verts.size()
	var feed := sk.find_bone(FEED_BONE)
	var own := 0
	for i in verts.size():
		var best := 0
		for k in stride:
			if float(weights[i * stride + k]) > float(weights[i * stride + best]):
				best = k
		var bi: int = bones[i * stride + best]
		var bone := -1
		if bi < m.skin.get_bind_count():
			bone = m.skin.get_bind_bone(bi)
			var bn := String(m.skin.get_bind_name(bi))
			if bn != "":
				bone = sk.find_bone(bn)
		if bone == feed:
			own += 1
	return own >= OWN_K * verts.size()

## The rounds: the surface's islands (vertices at one position welded), the cartridge-sized ones ordered along the chain.
func _split(box: Node3D) -> void:
	_arrays = full.surface_get_arrays(surface)
	_flags = full.surface_get_format(surface) & Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS
	_mat = mi.get_active_material(surface)
	var verts: PackedVector3Array = _arrays[Mesh.ARRAY_VERTEX]
	var idx: PackedInt32Array = _arrays[Mesh.ARRAY_INDEX] if _arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
	if idx.is_empty():
		for i in verts.size():
			idx.append(i)
	var par := PackedInt32Array()
	par.resize(verts.size())
	for i in verts.size():
		par[i] = i
	var at := {}
	for i in verts.size():
		var key := Vector3i((verts[i] * 10000.0).round())
		if at.has(key):
			_union(par, i, int(at[key]))
		else:
			at[key] = i
	for t in range(0, idx.size() - 2, 3):
		_union(par, idx[t], idx[t + 1])
		_union(par, idx[t], idx[t + 2])
	var tris := {}   # island root -> triangle indices
	for t in range(0, idx.size() - 2, 3):
		var r := _find(par, idx[t])
		var tr: PackedInt32Array = tris.get(r, PackedInt32Array())   # (a packed array is a value: written back)
		tr.append_array([idx[t], idx[t + 1], idx[t + 2]])
		tris[r] = tr
	var islands: Array = []   # [centre, tris]
	for r in tris:
		var tri: PackedInt32Array = tris[r]
		var box_a := AABB(verts[tri[0]], Vector3.ZERO)
		for i in tri:
			box_a = box_a.expand(verts[i])
		if box_a.get_longest_axis_size() >= ROUND_MIN_M:
			islands.append([box_a.get_center(), tri])
		else:
			keep.append_array(tri)
	if islands.is_empty():
		return
	# the chain: from one end (the island farthest from all the others' mean) by nearest neighbour
	var mean := Vector3.ZERO
	for it in islands:
		mean += it[0]
	mean /= islands.size()
	var start := 0
	for i in islands.size():
		if (islands[i][0] as Vector3).distance_to(mean) > (islands[start][0] as Vector3).distance_to(mean):
			start = i
	var chain: Array = [islands[start]]
	var left := islands.duplicate()
	left.remove_at(start)
	while not left.is_empty():
		var last: Vector3 = chain[-1][0]
		var bi := 0
		for i in left.size():
			if (left[i][0] as Vector3).distance_to(last) < (left[bi][0] as Vector3).distance_to(last):
				bi = i
		chain.append(left[bi])
		left.remove_at(bi)
	# the box's end first
	var a: Vector3 = chain[0][0]
	var z: Vector3 = chain[-1][0]
	var flip := false
	var box_c: Variant = _box_centre(box)
	if box_c is Vector3:
		flip = z.distance_to(box_c) < a.distance_to(box_c)
	else:
		flip = z.y < a.y
	if flip:
		chain.reverse()
	for it in chain:
		rounds.append(it[1])

## The box's own model's centre in the gun mesh's frame (null without one).
func _box_centre(box: Node3D) -> Variant:
	if box == null:
		return null
	var c := Vector3.ZERO
	var n := 0
	var inv := mi.global_transform.affine_inverse()
	var ms: Array = box.find_children("*", "MeshInstance3D", true, false)
	if box is MeshInstance3D:
		ms.append(box)
	for m in ms:
		var gm := m as MeshInstance3D
		if gm.mesh == null:
			continue
		c += inv * (gm.global_transform * gm.mesh.get_aabb().get_center())
		n += 1
	return c / n if n > 0 else null

static func _find(par: PackedInt32Array, a: int) -> int:
	while par[a] != a:
		par[a] = par[par[a]]
		a = par[a]
	return a

static func _union(par: PackedInt32Array, a: int, b: int) -> void:
	var ra := _find(par, a)
	var rb := _find(par, b)
	if ra != rb:
		par[ra] = rb

## Rounds drawn for `n` rounds left in the gun.
func shown_for(n: int) -> int:
	return clampi(n, 0, rounds.size())

## The belt for `n` rounds left (no box in: 0).
func set_rounds(n: int) -> void:
	var k := shown_for(n)
	if k >= rounds.size():
		restore()
		return
	if k == shown or not is_instance_valid(mi):
		return
	shown = k
	if mi.mesh == full:
		_overrides = []
		for s in mi.get_surface_override_material_count():
			_overrides.append(mi.get_surface_override_material(s))
		mi.mesh = _without_belt()   # (the overrides baked into its surfaces: none needed on it)
		for s in mi.get_surface_override_material_count():
			mi.set_surface_override_material(s, null)
	var tri := keep.duplicate()
	for i in range(rounds.size() - k, rounds.size()):
		tri.append_array(rounds[i])
	if _belt_mi == null:
		_belt_mi = MeshInstance3D.new()
		_belt_mi.name = "BeltRounds"
		mi.get_parent().add_child(_belt_mi)
		_belt_mi.transform = mi.transform
		_belt_mi.skin = mi.skin
		_belt_mi.skeleton = _belt_mi.get_path_to(mi.get_node(mi.skeleton))
		_belt_mi.layers = mi.layers
		_belt_mi.cast_shadow = mi.cast_shadow
		var row: Variant = mi.get_instance_shader_parameter(&"pal_row")
		if row != null:
			_belt_mi.set_instance_shader_parameter(&"pal_row", row)
	if tri.is_empty():
		_belt_mi.visible = false
		return
	var arr := _arrays.duplicate()
	arr[Mesh.ARRAY_INDEX] = tri
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, _flags)
	m.surface_set_material(0, _mat)
	_belt_mi.mesh = m
	_belt_mi.visible = true

## The whole belt again (the gun's own mesh).
func restore() -> void:
	if is_instance_valid(mi) and mi.mesh != full:
		mi.mesh = full
		for s in mini(_overrides.size(), mi.get_surface_override_material_count()):
			mi.set_surface_override_material(s, _overrides[s])
	if _belt_mi != null and is_instance_valid(_belt_mi):
		_belt_mi.queue_free()
	_belt_mi = null
	shown = -1

## The rounds drawn now (tests).
func drawn_rounds() -> int:
	return rounds.size() if shown < 0 else shown

## The gun's mesh without the belt surface (its other surfaces' materials as drawn).
func _without_belt() -> Mesh:
	var key := full.get_instance_id()
	if _no_belt.has(key) and is_instance_valid(_no_belt[key]):
		return _no_belt[key]
	var m := ArrayMesh.new()
	for s in full.get_surface_count():
		if s == surface:
			continue
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, full.surface_get_arrays(s), [], {},
			full.surface_get_format(s) & Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS)
		m.surface_set_material(m.get_surface_count() - 1, mi.get_active_material(s))
	_no_belt[key] = m
	return m
