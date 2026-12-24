extends SceneTree
## Paleto shop-row hole (10-30, FORMATS "Paleto shop-row hole"): the HD variant units of an existing pack whose LOD
## family model carries a cross-fade code (CUSTOM2.w <= -2, "fades in") while none of that family's children is in
## the unit (no vertex with the matching fade-out code +|w|). build_quest_pack's family_fade gives the model its
## cross-fade code whenever the children could be in the variant, but the children can still be cut afterwards (their
## own lodDist in the 20 / 60 m variants, no drawable LOD at that distance): the model is then alone in the unit with
## a fade-in code. With the distance fades off (the headset presets) the map shaders collapse every fade-in vertex
## (the cross-fade variants' LOD model, so it does not overlap its children), so such a unit draws neither the
## children nor the model: a hole (Paleto's row of shops, s21711d2). The streamer reads this list (Streamer.FADE_SOLO)
## and tells those units' instances which codes are alone (qc_fade_solo): drawn whole, as family_fade means.
##   Godot --headless --path . --script res://converter/godot/fade_solo.gd
##     [QC_PACK=res://gamedata/quest] [QC_OUT=<file>, default <QC_PACK>/fade_solo.json] [QC_SHARD=i/n]
## Output: {"version": 1, "units": {"<unit id>": [|w|, ...]}} (the alone codes, ascending).

const Streamer := preload("res://scripts/world/streamer.gd")

## fade codes (|w| >= 2) in one mesh: code -> vertex count
static func mesh_codes(mesh: Mesh) -> Dictionary:
	var out := {}
	if mesh == null:
		return out
	for i in mesh.get_surface_count():
		var fmt: int = mesh.surface_get_format(i)
		if not (fmt & Mesh.ARRAY_FORMAT_CUSTOM2):
			continue
		var cf: int = (fmt >> Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT) & Mesh.ARRAY_FORMAT_CUSTOM_MASK
		var c2 = mesh.surface_get_arrays(i)[Mesh.ARRAY_CUSTOM2]
		if cf == Mesh.ARRAY_CUSTOM_RGBA_HALF and c2 is PackedByteArray:
			for k in range(6, (c2 as PackedByteArray).size(), 8):
				var w: float = (c2 as PackedByteArray).decode_half(k)
				if absf(w) >= 2.0:
					out[w] = int(out.get(w, 0)) + 1
		elif cf == Mesh.ARRAY_CUSTOM_RGBA_FLOAT and c2 is PackedFloat32Array:
			for k in range(3, (c2 as PackedFloat32Array).size(), 4):
				var w: float = c2[k]
				if absf(w) >= 2.0:
					out[w] = int(out.get(w, 0)) + 1
	return out

## the fade-in codes (as |w|) with no matching fade-out code in the same mesh
static func solo_codes(codes: Dictionary) -> Array:
	var out := []
	for w in codes:
		if w <= -2.0 and not codes.has(-w):
			out.append(-w)
	out.sort()
	return out

## what the instance parameters hold (qc_fade_solo / qc_fade_solo2, two vec4): up to eight alone codes; more, with no
## paired fade-in code in the unit: [-1] (every fade-in vertex alone); more with paired ones: the first eight (logged)
const MAX_CODES := 8

static func instance_codes(codes: Dictionary) -> Array:
	var solo := solo_codes(codes)
	if solo.size() <= MAX_CODES:
		return solo
	for w in codes:
		if w <= -2.0 and codes.has(-w):
			push_warning("fade_solo: %d alone codes beside paired ones: the first %d kept" % [solo.size(), MAX_CODES])
			return solo.slice(0, MAX_CODES)
	return [-1.0]

func _init() -> void:
	var pack := OS.get_environment("QC_PACK") if OS.has_environment("QC_PACK") else "res://gamedata/quest"
	var out_path := OS.get_environment("QC_OUT") if OS.has_environment("QC_OUT") else pack + "/fade_solo.json"
	var shard := OS.get_environment("QC_SHARD").split("/")
	var si0 := int(shard[0]) if shard.size() == 2 else 0
	var sn := int(shard[1]) if shard.size() == 2 else 1
	var s = Streamer.new()
	if not s.load_manifest(pack):
		push_error("fade_solo: no pack at %s" % pack)
		quit(1)
		return
	var units := {}
	var only := OS.get_environment("QC_ONLY").split(",", false)   # (spot checks: these unit ids only)
	for si in s.s_var.size():
		var u: int = s.s_var[si]
		if u >= 0 and u % sn == si0 and (only.is_empty() or only.has(String(s.u_id[u]))):
			units[u] = true
	var res := {}
	var n := 0
	var t0 := Time.get_ticks_msec()
	for u in units:
		var mesh: Mesh = ResourceLoader.load(s._res(u), "", ResourceLoader.CACHE_MODE_IGNORE)
		var solo := instance_codes(mesh_codes(mesh))
		if not solo.is_empty():
			res[String(s.u_id[u])] = solo
		n += 1
		if n % 2000 == 0:
			print("[fade_solo] %d / %d units, %d alone, %.0f s" % [n, units.size(), res.size(), (Time.get_ticks_msec() - t0) / 1000.0])
	var f := FileAccess.open(out_path, FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "units": res}))
	f.close()
	print("[fade_solo] %d units scanned, %d with a model alone -> %s" % [n, res.size(), out_path])
	s.free()
	quit()
