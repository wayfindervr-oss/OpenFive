class_name QuestUvAnimMarks
extends RefCounted
## Playtest 11-07 evening: "I didn't see the ferris wheel light up" (Del Perro pier at night).
##
## The game's mechanism is in place since headset round 11-02 (FORMATS "The Ferris wheel unlit at night"): the wheel's
## LED surface (p_ferris_wheel_amo_p, shader 2: emissivestrong x12 on the 16 x 16 pattern sheet
## sm_22_dc_ferris_sheet_001) steps through the sheet's cells by its clip p_ferris_wheel_amo_p_uv_2 (gamedata/quest/
## uv_anims.json; QuestUvAnims plays it; the map shaders apply a slot to the vertices marked CUSTOM1.z = -(64 + slot),
## build_quest_pack UVANIM_Z0). But the pack's wheel units were never re-merged with that mark: the HD unit s41865c is the
## 10-26 base pack's (1,736 LED vertices, CUSTOM1.y = -97 the x12 code, z = 0), so the LEDs show the sheet's rest cell
## (0, 0), nearly black (headset and desktop, before and after the lights round: not a regression).
##
## Until the units are re-merged (a pack row: their texture strips are among the sources lost on 11-07), the mark is put
## on here when the streamer hands a unit over: in a unit whose bounds reach FIXES' sphere, the vertices of the archetype's
## LED surface (its emissive code, its UVs inside the sheet's first cell, within the sphere) get the clip's slot in
## CUSTOM1.z, written once into the mesh's attribute buffer (one RenderingServer update per patched surface; the resource
## is shared by every instance). Units already carrying a UV-animation mark are left alone. QC_OLD_UV_MARKS=1: off.
## The LOD / SLOD copies (_l, _l2 in cell units) are not patched: their LED faces do not use the first cell (c2037: code
## -49, UVs 0.2-0.53), so the selection would be a guess; they stay unlit beyond the HD's 70 m (OPEN, the same pack row).

## [archetype, shader index (the clip's), sphere centre (Godot world), radius m, the LED surface's CUSTOM1.y code,
## the sheet cell size]: the HD wheel (its placement in ferris_finale_anim: the hub at GTA -1663.97, -1126.70, 30.70)
const FIXES := [["p_ferris_wheel_amo_p", "2", Vector3(-1663.97, 30.70, 1126.70), 32.0, -97.0, 0.0625]]
const UV_TABLE := "res://gamedata/quest/uv_anims.json"
const Z0 := 64.0   ## build_quest_pack UVANIM_Z0

static var enabled := OS.get_environment("QC_OLD_UV_MARKS") != "1"
static var _slots := {}   ## archetype -> {shader -> slot}
static var _loaded := false
static var patched := 0   ## vertices marked so far (tests, logs)

static func _slot(arch: String, shader: String) -> int:
	if not _loaded:
		_loaded = true
		if FileAccess.file_exists(UV_TABLE):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(UV_TABLE))
			if d is Dictionary:
				_slots = (d as Dictionary).get("surfaces", {})
	var s: Dictionary = _slots.get(arch, {})
	return int(s.get(shader, -1))

## GPU and jet round (11-12): which units are read. The reach test used the mesh's own AABB, and the bake pads every
## surface to its position grid's corners (a 256 m cube for HD units, 512 m and more for the cells' LOD / SLOD units),
## so every unit handed over within a few hundred metres of the pier (up to a kilometre for the far field) had each
## of its surfaces read back from the renderer on the main thread (ArrayMesh.surface_get_arrays: a wait for the render
## thread and a copy of the vertex data) to find no LED vertex in it: the headset's `streamer.node` frames of 20-40 ms
## at the western end of the freeway drive (3-6 in its last 14 s, every 11-12 run) and on the jet's way down the coast.
## Now the streamer hands over the unit's own bounds (the manifest's, tight around what is drawn; BOUNDS_SLACK for
## their rounding): a vertex within the sphere lies in those bounds, so a unit whose bounds grown by the radius do not
## hold the centre has none and is not read (exact). A unit read once with nothing found is not read again when it is
## loaded again in the session (`key`: its resource path; the same file gives the same answer).
## QC_OLD_UV_MARKS_BOX=1: the mesh's padded AABB, every load, as before.
static var tight_box := OS.get_environment("QC_OLD_UV_MARKS_BOX") != "1"
const BOUNDS_SLACK := 2.0
static var scans := 0        ## units whose surfaces were read (tests, logs)
static var _nothing := {}    ## key -> true: read, no LED vertex of any fix

## Marks the LED vertices of a unit `mesh` just loaded (once per mesh resource). `bounds`: the unit's own bounds
## (size zero: unknown, the mesh's AABB is used); `key`: the unit's resource path ("": no memo).
static func apply(mesh: Mesh, bounds := AABB(), key := "") -> void:
	if not enabled or not mesh is ArrayMesh or mesh.has_meta(&"qc_uv_marks"):
		return
	mesh.set_meta(&"qc_uv_marks", true)
	var am := mesh as ArrayMesh
	var use_bounds := tight_box and bounds.size != Vector3.ZERO
	if use_bounds and not key.is_empty() and _nothing.has(key):
		return
	var box := bounds.grow(BOUNDS_SLACK) if use_bounds else am.get_aabb()
	var read := false
	var before := patched
	for fx in FIXES:
		var centre: Vector3 = fx[2]
		var r: float = fx[3]
		if not box.grow(r).has_point(centre):
			continue
		var slot := _slot(str(fx[0]), str(fx[1]))
		if slot < 0:
			continue
		read = true
		for s in am.get_surface_count():
			_patch_surface(am, s, centre, r, float(fx[4]), float(fx[5]), slot)
	if read:
		scans += 1
		if use_bounds and not key.is_empty() and patched == before:
			_nothing[key] = true

static func _patch_surface(am: ArrayMesh, s: int, centre: Vector3, r: float, code_y: float, cell: float, slot: int) -> void:
	var fmt := am.surface_get_format(s)
	if ((fmt >> Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT) & Mesh.ARRAY_FORMAT_CUSTOM_MASK) != Mesh.ARRAY_CUSTOM_RGBA_HALF:
		return
	var arr := am.surface_get_arrays(s)
	var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV] if arr[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
	var c1: PackedByteArray = arr[Mesh.ARRAY_CUSTOM1]
	if uv.size() != v.size() or c1.size() < v.size() * 8:
		return
	var hit := PackedInt32Array()
	var r2 := r * r
	for i in v.size():
		if v[i].distance_squared_to(centre) > r2:
			continue
		if c1.decode_half(i * 8 + 4) <= -Z0 + 0.5:
			return   # (already marked by the pack: nothing to do)
		if absf(c1.decode_half(i * 8 + 2) - code_y) > 0.5:
			continue
		var t := uv[i]
		if t.x < -0.001 or t.x > cell + 0.001 or t.y < -0.001 or t.y > cell + 0.001:
			continue
		hit.append(i)
	if hit.is_empty():
		return
	var n := v.size()
	var rs := RenderingServer
	var stride := rs.mesh_surface_get_format_attribute_stride(fmt, n)
	var off := rs.mesh_surface_get_format_offset(fmt, n, Mesh.ARRAY_CUSTOM1)
	var surf := rs.mesh_get_surface(am.get_rid(), s)
	var attr: PackedByteArray = surf.get("attribute_data", PackedByteArray())
	if attr.size() < n * stride:
		return
	for i in hit:
		attr.encode_half(i * stride + off + 4, -(Z0 + slot))
	rs.mesh_surface_update_attribute_region(am.get_rid(), s, 0, attr)
	patched += hit.size()
	print("[uv_marks] %d LED vertices given UV-animation slot %d (surface %d)" % [hit.size(), slot, s])
