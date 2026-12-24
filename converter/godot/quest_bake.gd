extends SceneTree
## Bake step of converter/build_quest_pack.py (headless). Reads the
## converter's intermediates (--src, under _tools/cache/quest_build) and
## writes the shippable resources under res://gamedata/quest:
##   * texture arrays: imported by the editor beforehand from the converter's
##     strips (t/<group>_<o|a><size>k<n>.png: one layer per texture at the
##     game's resolution; ETC2 for the Quest, S3TC for the desktop, mipmaps);
##   * t/<group>_<kind>_<array>.tres: ShaderMaterial (Quest shader + the array);
##   * m/<unit>.res: ArrayMesh in Godot's compressed vertex format (16-bit
##     positions and UVs, octahedral normals), 16-bit indices, custom channels
##     (AO/roughness/specular/decal RGBA8, array layers as half floats),
##     materials referenced, so a threaded load brings its materials and arrays;
##   * m/s<sub>_col.res: ConcavePolygonShape3D, the game's own static (YBN)
##     collision that peds use, per HD sub-chunk;
##   * the pack: every resource above, the manifest and the timecycle
##     snapshot -> build/questcity_gamedata.pck (ProjectSettings.load_resource_pack).
## Usage: Godot --headless --path . --script res://converter/godot/quest_bake.gd -- --src=<dir> --pack=<path> [--force]
##   [--since=<unix time>]: a delta pack, only files written after that time
##   (and the manifest), mounted over the full pack written then.
##   [--shard=<i>/<n>]: step 1 round 26, a parallel mesh bake: this process bakes
##   only every n-th unit (from the i-th), writes no index, collision or pack;
##   build_quest_pack.godot_stage runs n of them, then the normal bake (which
##   finds those meshes unchanged) for collision and the pack.

## the region's pack root (`--root=`): res://gamedata/quest (the island) or
## res://gamedata/quest_yankton (North Yankton)
var ROOT := "res://gamedata/quest"
const Streamer := preload("res://scripts/world/streamer.gd")
const UnitPieces := preload("res://scripts/world/unit_pieces.gd")
const SHADERS := {
	"opaque": "res://scripts/world/shaders/quest_opaque.gdshader",
	"cutout": "res://scripts/world/shaders/quest_cutout.gdshader",
	"blend": "res://scripts/world/shaders/quest_blend.gdshader",
	"terrain": "res://scripts/world/shaders/quest_terrain.gdshader",
	"water": "res://scripts/world/shaders/quest_water.gdshader",
	# pack v8: water_fountain / water_poolenv / water_shallow (parameters per vertex)
	"water_prop": "res://scripts/world/shaders/quest_water_fountain.gdshader",
	# row 15: shadow-only models (trees_shadow_proxy crowns), drawn in the sun's shadow pass only
	"shadow": "res://scripts/world/shaders/quest_shadow_proxy.gdshader",
}

var _src := ""
var _mats := {}
var _arrays := {}
var _force := false
var _pack_only := false
var _consume := false
var _tex_bytes := 0
var _since := 0
var _shard := 0
var _shards := 1
## pack v11 fix: the unix time the (sharded) bake started; a shard reuses a material
## file only when another shard wrote it after that (an older one is a previous
## build's: its normal page binding can be stale)
var _bake_start := 0
var _refresh := false
## frame-rate round 2 (`--pieces-only`, with --units): bake a listed unit only when UnitPieces cuts it (the others keep
## their .res untouched, so a delta pack carries only the units that changed)
var _pieces_only := false
var _pieces_cut := 0
## `--units=<file>`: bake only the units listed (one id per line), always (a repair of
## units whose embedded materials went stale; no collision / pack unless --pack)
var _only := {}
## row 17: the manifest's normal pages ("n<...>" beside the HD page "g<...>")
var _normal_pages := {}
## `--out-dir=<dir>`: with --units, write <dir>/<unit>.res instead of the manifest's path (desktop A/B through the
## streamer's QC_RES_OVERRIDE; pre-baked night lighting test region)
var _out_dir := ""
## `--extra-units=<json>`: units not in the manifest ({uid: {"res": path}}), baked like its own (perf round 72 on
## High (2): the merged LOD cell groups of converter/lod_groups.py, with --units and --out-dir)
var _extra := {}

func _init() -> void:
	var pack_path := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--pack="):
			pack_path = a.trim_prefix("--pack=")
		elif a.begins_with("--src="):
			_src = a.trim_prefix("--src=")
		elif a.begins_with("--root="):
			ROOT = a.trim_prefix("--root=")
		elif a == "--force":
			_force = true
		elif a == "--pack-only":
			_pack_only = true
		elif a.begins_with("--since="):
			_since = int(a.trim_prefix("--since="))
		elif a.begins_with("--bake-start="):
			_bake_start = int(a.trim_prefix("--bake-start="))
		elif a.begins_with("--units="):
			for ln in FileAccess.get_file_as_string(a.trim_prefix("--units=")).split("\n", false):
				_only[ln.strip_edges()] = true
		elif a.begins_with("--out-dir="):
			_out_dir = a.trim_prefix("--out-dir=")
		elif a.begins_with("--extra-units="):
			var ex = JSON.parse_string(FileAccess.get_file_as_string(a.trim_prefix("--extra-units=")))
			if ex is Dictionary:
				_extra = ex
		elif a == "--refresh-materials":
			_refresh = true
		elif a == "--pieces-only":
			_pieces_only = true
		elif a.begins_with("--shard="):
			var sp := a.trim_prefix("--shard=").split("/")
			_shard = int(sp[0])
			_shards = maxi(1, int(sp[1]))
	# `<src>/CONSUME` present (low disk): delete each qmesh once baked
	_consume = FileAccess.file_exists(_src + "/CONSUME") and _out_dir == ""   # (a test bake never drops intermediates)
	var man = JSON.parse_string(FileAccess.get_file_as_string(ROOT + "/manifest.json"))
	if not man is Dictionary or _src == "":
		push_error("[quest_bake] no manifest or --src")
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(ROOT + "/m"))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(ROOT + "/t"))
	if _shards == 1 and _out_dir == "":
		_write_index(man)
	_normal_pages = man.get("normal_pages", {})
	if _refresh:
		_refresh_materials()
		quit(0)
		return
	if _pack_only:
		_pack(man, pack_path)
		quit(0)
		return
	var t0 := Time.get_ticks_msec()
	var baked := 0
	var skipped := 0
	var failed := 0
	var units: Dictionary = man["units"]
	if not _extra.is_empty():
		units = _extra if not _only.is_empty() else units.merged(_extra)
	# crash guard: `<src>/BAKING` names the mesh being baked; a run that finds it
	# (the previous one died on that mesh) quarantines it: skipped and listed in
	# `<src>/QUARANTINE`, so one bad mesh cannot block the pack
	var quarantine := {}
	# (--out-dir: the markers live there, so a test bake never writes into the shared converter cache)
	var mark_dir := _src if _out_dir == "" else ProjectSettings.globalize_path(_out_dir)
	if _out_dir != "":
		DirAccess.make_dir_recursive_absolute(mark_dir)
	var qpath := mark_dir + "/QUARANTINE"
	var sfx := "" if _shards == 1 else ".%d" % _shard   # each shard its own crash marker
	if FileAccess.file_exists(_src + "/QUARANTINE"):
		for ln in FileAccess.get_file_as_string(_src + "/QUARANTINE").split("\n", false):
			quarantine[ln.strip_edges()] = true
	if FileAccess.file_exists(qpath):
		for ln in FileAccess.get_file_as_string(qpath).split("\n", false):
			quarantine[ln.strip_edges()] = true
	var bpath := mark_dir + "/BAKING" + sfx
	if FileAccess.file_exists(bpath):
		var died := FileAccess.get_file_as_string(bpath).strip_edges()
		if died != "" and not quarantine.has(died):
			quarantine[died] = true
			var qf := FileAccess.open(qpath, FileAccess.READ_WRITE if FileAccess.file_exists(qpath) else FileAccess.WRITE)
			qf.seek_end()
			qf.store_line(died)
			qf.close()
			print("[quest_bake] QUARANTINED %s (the previous bake died on it)" % died)
	if not quarantine.is_empty():
		print("[quest_bake] quarantined meshes (skipped): %s" % [quarantine.keys()])
	var seen := 0
	for uid in units:
		seen += 1
		if seen % 2000 == 0:
			# progress (a stall shows in the converter's log within minutes)
			print("[quest_bake] meshes %d / %d: %d baked, %d unchanged, %d failed (%d s)" % [
				seen, units.size(), baked, skipped, failed, (Time.get_ticks_msec() - t0) / 1000])
		if _shards > 1 and (seen - 1) % _shards != _shard:
			continue
		var u: Dictionary = units[uid]
		var src: String = _src + "/m/%s.qmesh" % uid
		if not _only.is_empty() and not _only.has(uid):
			skipped += 1
			continue
		if not _force and _only.is_empty() and FileAccess.file_exists(u["res"]) and FileAccess.get_modified_time(u["res"]) >= FileAccess.get_modified_time(src):
			skipped += 1
			continue
		if quarantine.has(uid):
			continue
		var bf := FileAccess.open(bpath, FileAccess.WRITE)
		bf.store_string(uid)
		bf.close()
		var mesh := _mesh(src, "")
		if mesh == null:
			failed += 1
			continue
		if _pieces_only and not mesh.has_meta(UnitPieces.META_MESHES):
			skipped += 1
			continue
		if mesh.has_meta(UnitPieces.META_MESHES):
			_pieces_cut += 1
		var dst: String = u["res"] if _out_dir == "" else _out_dir.path_join("%s.res" % uid)
		if ResourceSaver.save(mesh, dst, ResourceSaver.FLAG_COMPRESS) != OK:
			push_error("[quest_bake] cannot save " + dst)
			failed += 1
			continue
		baked += 1
		# memory: the cached materials hold their texture arrays; let them go
		# now and then (the first full v8 bake died at ~45k meshes holding them all)
		if _mats.size() > 300:
			_mats.clear()
			_arrays.clear()
		if _consume:
			# low disk: the intermediate goes once its .res exists (the merge cache
			# then rebuilds this unit next time)
			DirAccess.remove_absolute(src)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(bpath) if bpath.begins_with("res://") else bpath)
	if _out_dir != "":
		print("[quest_bake] --out-dir %s: %d meshes baked (%d cut in pieces), %d skipped, %d failed (%d ms)" % [_out_dir, baked, _pieces_cut, skipped, failed, Time.get_ticks_msec() - t0])
		quit(0 if failed == 0 else 1)
		return
	if _shards > 1:
		print("[quest_bake] shard %d/%d: %d meshes baked (%d cut in pieces), %d unchanged, %d failed (%d ms)" % [
			_shard, _shards, baked, _pieces_cut, skipped, failed, Time.get_ticks_msec() - t0])
		quit(0 if failed == 0 else 1)
		return
	var cols := 0
	for s in man["subs"]:
		if s.get("collision") == null:
			continue
		var csrc: String = _src + "/m/s%d.col" % int(s["id"])
		# (a whole-sub-chunk shape from before the parts, over COL_SPLIT_BYTES: re-baked into parts once)
		var legacy_big := FileAccess.file_exists(s["collision"]) and not FileAccess.file_exists(_col_part_path(str(s["collision"]), 1)) \
			and _file_len(str(s["collision"])) > COL_SPLIT_BYTES
		if not _force and not legacy_big and FileAccess.file_exists(s["collision"]) and FileAccess.get_modified_time(s["collision"]) >= FileAccess.get_modified_time(csrc):
			cols += 1
			continue
		# stability round 12: in parts of at most COL_PART_FACES triangles (s<id>_col.res, then s<id>_col1.res,
		# _col2 ...; streamer.gd loads them one at a time): the BVH of a part is built on the main thread as it loads
		# (a 128,884-triangle sub-chunk was 212 ms on the desktop in one frame, ~1.5 s on the headset)
		var parts := _trimesh_parts(csrc)
		var ok := not parts.is_empty()
		for k in parts.size():
			ok = ok and ResourceSaver.save(parts[k], _col_part_path(str(s["collision"]), k), ResourceSaver.FLAG_COMPRESS) == OK
		# (fewer parts than an earlier bake: the stale ones go, or the streamer would load them)
		var k2 := maxi(parts.size(), 1)
		while FileAccess.file_exists(_col_part_path(str(s["collision"]), k2)):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(_col_part_path(str(s["collision"]), k2)))
			k2 += 1
		if ok:
			cols += 1
	print("[quest_bake] meshes %d baked, %d unchanged (failed %d), texture arrays %d, materials %d, collision %d (%d ms)" % [
		baked, skipped, failed, _arrays.size(), _mats.size(), cols, Time.get_ticks_msec() - t0])
	if pack_path != "":
		_pack(man, pack_path)
	quit(0 if failed == 0 else 1)

## The group's texture array (from the converter's strip of square layers).
## A texture page (global: each texture is in exactly one page of the pack).
func _array(group: String, which: String) -> TextureLayered:
	var key := which if group == "" else group + "_" + which
	if not _arrays.has(key):
		# imported by the editor from the converter's strip (ETC2 / S3TC variants)
		var t = load(ROOT + "/t/%s.png" % key)
		if t == null:
			push_error("[quest_bake] missing texture array " + key)
		_arrays[key] = t
	return _arrays[key]

func _material(group: String, kind: String, array: String) -> Material:
	var key := (kind + "_" + array) if group == "" else (group + "_" + kind + "_" + array)
	if _mats.has(key):
		return _mats[key]
	var path := ROOT + "/t/%s.tres" % key
	if _out_dir != "" and FileAccess.file_exists(path):
		# --out-dir: the pack's own material file, read only (nothing under ROOT is written)
		var have: Material = load(path)
		if have != null:
			_mats[key] = have
			return have
	# step 1 round 26 (sharded bake): a material another shard saved is reused (the same
	# key always builds the same material); a new one is written under a name of this
	# process and renamed into place, so no process reads a half-written file
	var m := ShaderMaterial.new()
	m.shader = load(SHADERS[kind])
	if kind == "water_prop":
		m.set_shader_parameter("use_vertex_params", true)
	elif kind != "water":
		m.set_shader_parameter("albedo_tex", _array(group, array))
		_bind_normals(m, group, kind, [array])
	if kind == "blend":
		m.render_priority = 1
	if _out_dir != "":
		# --out-dir (also sharded): nothing under ROOT is written; a material the pack lacks stays in memory
		push_warning("[quest_bake] --out-dir: material %s missing in the pack: kept in memory" % path)
		m.take_over_path(path)
		_mats[key] = m
		return m
	if _shards > 1:
		# pack v12 fix: a shard never reads a material file. Every shard builds the same material from the same
		# manifest and pages, writes it under its own name, renames it into place (a rename onto a file another
		# shard holds open may fail: the content is identical, so the other copy stands) and keeps its own
		# in-memory copy, with the shared path, for the meshes it saves (they reference the path). v12's 1,031
		# "Cannot open file" pairs were shards loading a file another shard was renaming over.
		var tmp := ROOT + "/t/%s.shard%d.tres" % [key, _shard]
		ResourceSaver.save(m, tmp)
		if DirAccess.rename_absolute(ProjectSettings.globalize_path(tmp), ProjectSettings.globalize_path(path)) != OK:
			DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp))
			# world-pack round: the rename failed and no other shard's copy stands at the path either (a
			# mesh would reference a missing file: no material at run time): write it in place
			if not FileAccess.file_exists(path):
				ResourceSaver.save(m, path)
		m.take_over_path(path)
		_mats[key] = m
		return m
	else:
		ResourceSaver.save(m, path)
	# world-pack round (stability round 7's white hillsides): a material that cannot be read back (a file another
	# process held or was replacing) was cached as null and every later surface of that page was baked with no
	# material (s4485d7's blend surface, drawn flat white). The in-memory copy, with the shared path, stands in.
	var saved: Material = load(path)
	if saved == null:
		push_warning("[quest_bake] material %s not readable after save: kept in memory" % path)
		m.take_over_path(path)
		saved = m
	_mats[key] = saved
	return saved

## Pack v11 fix (`--refresh-materials`): rebuilds every single-page material file
## t/<kind>_<page>.tres from the current manifest (normal pages) and page arrays.
## The units reference these files by path, so this repairs units baked against a
## stale material without re-baking them (then re-pack, or --delta).
func _refresh_materials() -> void:
	var t0 := Time.get_ticks_msec()
	var re := RegEx.create_from_string("^(opaque|cutout|blend|terrain)_(.+)\\.tres$")
	var n := 0
	var bad := 0
	for f in DirAccess.get_files_at(ProjectSettings.globalize_path(ROOT + "/t")):
		var m := re.search(f)
		if m == null or m.get_string(2).contains(".shard"):
			continue
		var page := m.get_string(2)
		if not FileAccess.file_exists(ROOT + "/t/%s.png" % page):
			continue   # a page of an earlier layout: no unit of this manifest uses it
		_mats.clear()
		var mat := _material("", m.get_string(1), page)
		if mat == null or (mat is ShaderMaterial and (mat as ShaderMaterial).get_shader_parameter("albedo_tex") == null):
			bad += 1
			push_error("[quest_bake] refresh: no albedo array for " + f)
		n += 1
		if n % 1000 == 0:
			_arrays.clear()
	print("[quest_bake] refreshed %d materials, %d without an albedo array (%d ms)" % [n, bad, Time.get_ticks_msec() - t0])

## Pack v9 grouped surface (build_quest_pack.group_pages): one material for
## its pages, slot i -> albedo_tex / albedo_tex<i>. Built into the unit's own
## .res (no extra file per unit to read on the headset); the page arrays stay
## shared external resources.
const SLOT_PARAMS := [&"albedo_tex", &"albedo_tex1", &"albedo_tex2", &"albedo_tex3", &"albedo_tex4", &"albedo_tex5", &"albedo_tex6", &"albedo_tex7"]

func _group_material(group: String, kind: String, pages: Array) -> Material:
	if pages.size() > SLOT_PARAMS.size():
		push_error("[quest_bake] %d pages in one surface (max %d)" % [pages.size(), SLOT_PARAMS.size()])
	var m := ShaderMaterial.new()
	m.shader = load(SHADERS[kind])
	for i in mini(pages.size(), SLOT_PARAMS.size()):
		m.set_shader_parameter(SLOT_PARAMS[i], _array(group, String(pages[i])))
	_bind_normals(m, group, kind, pages)
	if kind == "blend":
		m.render_priority = 1
	return m

## Row 17: the normal page of each slot's HD page (build_quest_pack NORMAL_SHIFT)
## as normal_tex / normal_tex<i>, bit i of normal_mask set; the high / medium
## presets sample them (quest_opaque / cutout / blend GTA_NORMAL_MAPS), fast /
## low load a stub instead (scripts/world/normal_page_stub.gd).
const NORMAL_PARAMS := [&"normal_tex", &"normal_tex1", &"normal_tex2", &"normal_tex3", &"normal_tex4", &"normal_tex5", &"normal_tex6", &"normal_tex7"]

func _bind_normals(m: ShaderMaterial, group: String, kind: String, pages: Array) -> void:
	if not kind in ["opaque", "cutout", "blend"]:
		return
	var mask := 0
	for i in mini(pages.size(), NORMAL_PARAMS.size()):
		var p := String(pages[i])
		if not p.begins_with("g"):
			continue
		var np := "n" + p.substr(1)
		if _normal_pages.has(np):
			m.set_shader_parameter(NORMAL_PARAMS[i], _array(group, np))
			mask |= 1 << i
	if mask != 0:
		m.set_shader_parameter(&"normal_mask", mask)

## Pack v9: two unreferenced vertices at the unit box's corners (row 31: the
## converter's world-grid box "qbox", see build_quest_pack.pos_grid), so Godot's
## compressed positions (16-bit, relative to the surface's box) use the same
## grid in every surface of the unit: coplanar layers in different surfaces
## (the ground and its blend decals) quantize alike. Grouped surfaces on boxes
## of their own lost the planter decals at Forum Drive (desktop check,
## quest_lod_probe QC_DIAG=regroup); on one grid the view matched the v8 pack.
static func _pad(arrays: Array, box: AABB) -> void:
	var nv := (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	for t in Mesh.ARRAY_MAX:
		var arr = arrays[t]
		if arr == null or t == Mesh.ARRAY_INDEX:
			continue
		if t == Mesh.ARRAY_VERTEX:
			arr.append(box.position)
			arr.append(box.end)
		elif arr is PackedByteArray:
			var z := PackedByteArray()
			z.resize(2 * (arr.size() / maxi(1, nv)))
			arr.append_array(z)
		elif arr is PackedVector3Array:
			arr.append(Vector3.UP)
			arr.append(Vector3.UP)
		elif arr is PackedVector2Array:
			arr.append(Vector2.ZERO)
			arr.append(Vector2.ZERO)
		elif arr is PackedColorArray:
			arr.append(Color.WHITE)
			arr.append(Color.WHITE)
		arrays[t] = arr

func _blob(buf: PackedByteArray, ent: Array) -> Variant:
	return bytes_to_var(buf.slice(int(ent[0]), int(ent[0]) + int(ent[1])))

func _mesh(path: String, group: String) -> ArrayMesh:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_error("[quest_bake] cannot open " + path)
		return null
	if f.get_buffer(4).get_string_from_ascii() != "QMSZ":
		push_error("[quest_bake] bad qmesh " + path)
		return null
	var hl := f.get_32()
	var head = JSON.parse_string(f.get_buffer(hl).get_string_from_utf8())
	var buf := f.get_buffer(f.get_length() - 8 - hl).decompress(int(head["raw"]), FileAccess.COMPRESSION_DEFLATE)
	if buf.size() != int(head["raw"]):
		push_error("[quest_bake] cannot inflate " + path)
		return null
	var mesh := ArrayMesh.new()
	# pack v9: every surface compressed on the unit's box (see _pad)
	var box := AABB()
	var first := true
	# row 31 (MERGE_VERSION 12): the world-aligned grid box of the converter
	# (build_quest_pack.pos_grid: origin a multiple of q, size 65535 q), so
	# adjacent units quantize shared vertices alike
	var qb = head.get("qbox")
	var surf_boxes: Array = head["surfaces"]
	# perf round 72 on High (2), converter/lod_groups.py: a merged LOD cell group is stored uncompressed (float
	# positions and UVs: its members' vertices where their own 16-bit grids put them, UVs not re-quantised over the
	# group's extent), CUSTOM2 = RGBA8 member slot codes; no box, no pad, no pieces
	var uncompressed: bool = head.get("uncompressed", false)
	var c2_rgba8: bool = head.get("c2", "") == "rgba8"
	if uncompressed:
		surf_boxes = []
	if qb is Array and qb.size() == 4 and not uncompressed:
		var qs := 65535.0 * float(qb[3])
		box = AABB(Vector3(qb[0], qb[1], qb[2]), Vector3(qs, qs, qs))
		first = false
		surf_boxes = []
	for s in surf_boxes:
		var ab = s.get("aabb")
		if ab == null:
			continue
		var sb := AABB(Vector3(ab[0][0], ab[0][1], ab[0][2]), Vector3(ab[1][0] - ab[0][0], ab[1][1] - ab[0][1], ab[1][2] - ab[0][2]))
		box = sb if first else box.merge(sb)
		first = false
	var surfs := []   # [arrays, format, material, kind]
	for s in head["surfaces"]:
		var arr: Dictionary = s["arrays"]
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = _blob(buf, arr["vertex"])
		arrays[Mesh.ARRAY_NORMAL] = _blob(buf, arr["normal"])
		arrays[Mesh.ARRAY_COLOR] = _blob(buf, arr["color"])
		arrays[Mesh.ARRAY_TEX_UV] = _blob(buf, arr["uv"])
		arrays[Mesh.ARRAY_CUSTOM0] = _blob(buf, arr["custom0"])
		arrays[Mesh.ARRAY_CUSTOM1] = _blob(buf, arr["custom1"])
		arrays[Mesh.ARRAY_INDEX] = _blob(buf, arr["index"])
		if arr.has("uv2"):
			arrays[Mesh.ARRAY_TEX_UV2] = _blob(buf, arr["uv2"])   # pack v8: detail UV scale
		# step 1 round 26: the distance fade (entity position - vertex, fade code), RGBA half
		# floats; only surfaces holding a faded placement have it (build_quest_pack FADE_*)
		var has_fade: bool = arr.has("custom2")
		if has_fade:
			arrays[Mesh.ARRAY_CUSTOM2] = _blob(buf, arr["custom2"])
		# pre-baked night lighting (gta5/bakedlights.py): the fixed map lights' light per vertex, RGBA8; only surfaces
		# within a light's reach have it (quest_* gta_baked_vertex reads 0 without it)
		var has_baked: bool = arr.has("custom3")
		if has_baked:
			arrays[Mesh.ARRAY_CUSTOM3] = _blob(buf, arr["custom3"])
		var c1 := Mesh.ARRAY_CUSTOM_RGBA_HALF if int(s["layers"]) == 4 else Mesh.ARRAY_CUSTOM_RG_HALF
		var fmt := (Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) \
			| (c1 << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
		if not uncompressed:
			fmt |= Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES
		if has_fade:
			fmt |= (Mesh.ARRAY_CUSTOM_RGBA8_UNORM if c2_rgba8 else Mesh.ARRAY_CUSTOM_RGBA_HALF) << Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT
		if has_baked:
			fmt |= Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM3_SHIFT
		var kind: String = s["kind"]
		var pages: Array = s.get("pages", [])
		var mat := _group_material(group, kind, pages) if pages.size() > 1 else _material(group, kind, String(s["array"]))
		if mat == null:
			# never bake a surface without a material (Godot draws it with its default one: flat white)
			push_error("[quest_bake] %s: %s surface %d has no material (page %s)" % [path, kind, surfs.size(), s.get("array")])
			return null
		surfs.append([arrays, fmt, mat, kind])
	# frame-rate round 2: a cell's own (LOD / SLOD) unit is cut into pieces culled on their own (UnitPieces); every
	# piece stays on the unit's quantisation box, so each vertex lands where it did
	var tree := PackedFloat32Array()
	if not first and not c2_rgba8 and UnitPieces.wants(path.get_file().get_basename()):
		var cut := []
		for e in surfs:
			if e[3] in UnitPieces.CUT_KINDS:
				cut.append(e[0])
		var cx := PackedFloat32Array()
		var cz := PackedFloat32Array()
		var sid := PackedInt32Array()
		UnitPieces.centroids(cut, cx, cz, sid)
		var ps := UnitPieces.settings_for(path.get_file().get_basename())   # GPU vertex round: the HD units' own cut
		tree = UnitPieces.build_tree(cx, cz, sid, int(ps[1]), int(ps[0]), float(ps[2]), int(ps[3]))
	var nl := UnitPieces.leaf_count(tree)
	if nl <= 1:
		for e in surfs:
			_add_surface(mesh, e[0], e[1], e[2], e[3], box, not first)
		return mesh
	var pieces: Array[ArrayMesh] = []
	var boxes: Array[AABB] = []
	for l in nl:
		pieces.append(ArrayMesh.new())
		boxes.append(AABB())
	for e in surfs:
		if not e[3] in UnitPieces.CUT_KINDS:
			_add_surface(mesh, e[0], e[1], e[2], e[3], box, true)
			continue
		var lv := UnitPieces.triangle_leaves(tree, e[0])
		var ext := UnitPieces.uv_extent(e[0])
		for l in nl:
			var sub := UnitPieces.sub_arrays(e[0], lv, l)
			if sub.is_empty():
				continue
			var sb := UnitPieces.arrays_aabb(sub)
			boxes[l] = sb if pieces[l].get_surface_count() == 0 else boxes[l].merge(sb)
			_add_surface(pieces[l], sub, e[1], e[2], e[3], box, true, ext)
	var keep: Array[ArrayMesh] = []
	var keep_boxes: Array[AABB] = []
	for l in nl:
		if pieces[l].get_surface_count() > 0:
			keep.append(pieces[l])
			keep_boxes.append(boxes[l])
	mesh.set_meta(UnitPieces.META_MESHES, keep)
	mesh.set_meta(UnitPieces.META_AABBS, keep_boxes)
	return mesh

## One baked surface, padded to the unit's quantisation box when it has one (_pad).
func _add_surface(mesh: ArrayMesh, arrays: Array, fmt: int, mat: Material, kind: String, box: AABB, pad: bool,
		uv_extent: Array = []) -> void:
	if pad:
		_pad(arrays, box)
		if not uv_extent.is_empty():
			UnitPieces.keep_uv_extent(arrays, uv_extent)   # a piece: the whole surface's UV grid
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, fmt)
	mesh.surface_set_material(mesh.get_surface_count() - 1, mat)
	mesh.surface_set_name(mesh.get_surface_count() - 1, kind)

## The game's static collision of a sub-chunk (triangles, Godot axes).
## Back faces collide too: the rig can never pass through a surface from
## either side.
func _trimesh(path: String) -> ConcavePolygonShape3D:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	if f.get_buffer(4).get_string_from_ascii() != "QCLZ":
		return null
	var raw := f.get_32()
	var faces: PackedVector3Array = bytes_to_var(f.get_buffer(f.get_length() - 8).decompress(raw, FileAccess.COMPRESSION_DEFLATE))
	var s := ConcavePolygonShape3D.new()
	s.backface_collision = true
	s.set_faces(faces)
	return s

const COL_PART_FACES := Streamer.COL_PART_FACES
## a compressed collision .res this large holds well over COL_PART_FACES triangles (~9 bytes a triangle)
const COL_SPLIT_BYTES := 40000

static func _file_len(p: String) -> int:
	var f := FileAccess.open(p, FileAccess.READ)
	return f.get_length() if f else 0

## The sub-chunk's collision in parts of at most COL_PART_FACES triangles (Streamer.split_faces: median cuts of the
## triangles' centres along the longer horizontal axis; one part when it is small enough).
func _trimesh_parts(path: String) -> Array:
	var whole := _trimesh(path)
	if whole == null:
		return []
	var faces := whole.get_faces()
	if faces.size() / 3 <= COL_PART_FACES:
		return [whole]
	var out: Array = []
	for f in Streamer.split_faces(faces, COL_PART_FACES):
		var s := ConcavePolygonShape3D.new()
		s.backface_collision = true
		s.set_faces(f)
		out.append(s)
	return out

static func _col_part_path(first: String, k: int) -> String:
	return first if k == 0 else first.trim_suffix("_col.res") + "_col%d.res" % k

## The streamer's compact index of the manifest (typed arrays, see
## streamer.gd build_index): what the device reads instead of the JSON.
func _write_index(man: Dictionary) -> void:
	var mf := FileAccess.open(ROOT + "/manifest.json", FileAccess.READ)
	var idx := Streamer.build_index(man, mf.get_length())
	mf.close()
	var f := FileAccess.open(ROOT + "/index.bin", FileAccess.WRITE)
	f.store_var(idx)
	f.close()
	print("[quest_bake] index.bin: %d units, %d cells, %d sub-chunks" % [idx["u_id"].size(), idx["c_level"].size(), idx["s_col"].size()])

var _pk: PCKPacker
var _pk_files := 0
var _pk_bytes := 0
var _pk_t0 := 0

func _add(res_path: String) -> void:
	if not FileAccess.file_exists(res_path):
		return
	if _since > 0 and not res_path.ends_with("/manifest.json") and not res_path.ends_with("/index.bin") and FileAccess.get_modified_time(res_path) < _since:
		return  # delta pack: unchanged since the full pack
	if _pk.add_file(res_path, res_path) == OK:
		_pk_files += 1
		var fa := FileAccess.open(res_path, FileAccess.READ)
		if fa:
			_pk_bytes += fa.get_length()
			fa.close()
		if _pk_files % 5000 == 0:
			print("[quest_bake] packed %d files, %.2f GB (%d s)" % [_pk_files, _pk_bytes / 1073741824.0, (Time.get_ticks_msec() - _pk_t0) / 1000])
	else:
		push_error("[quest_bake] cannot pack " + res_path)

func _pack(man: Dictionary, pack_path: String) -> void:
	var t0 := Time.get_ticks_msec()
	_pk_t0 = t0
	_pk = PCKPacker.new()
	if _pk.pck_start(pack_path) != OK:
		push_error("[quest_bake] cannot start pack " + pack_path)
		return
	_add(ROOT + "/manifest.json")
	_add(ROOT + "/index.bin")
	# pack v8: the shared detail-normal array (lossless import: one "path")
	_add(ROOT + "/detail.json")
	_add(ROOT + "/water_quads.json")   # QuestWorld.water_height_at (vehicles round 12)
	_add(ROOT + "/interiors.json")     # Streamer.interior_entry_at (GET_INTERIOR_AT_COORDS, indoor env)
	_add(ROOT + "/extras.json")        # the Online map extras' groups (optional mode: online_extras.py / .gd)
	_add(ROOT + "/story_layers.json")  # the story-state map layers (story_layers.py / scripts/world/story_layers.gd)
	_add(ROOT + "/fade_solo.json")     # Streamer._load_fade_solo: units whose LOD model is alone with its fade code (build_quest_pack.fade_solo_pass)
	if FileAccess.file_exists(ROOT + "/story_layers.json"):
		# their rayfire composites' animated models (raw glb, read with GLTFDocument: story_composite.gd)
		var sd = JSON.parse_string(FileAccess.get_file_as_string(ROOT + "/story_layers.json"))
		if sd is Dictionary:
			var glbs := {}
			for c in (sd.get("composites", {}) as Dictionary).values():
				for an in c.get("anims", []):
					for k in ["glb", "tres"]:
						if an.has(k):
							glbs[String(an[k])] = true
			for p in glbs:
				_add(p)
	_add(ROOT + "/occluders.bin")      # frame-rate round: GTA's occluders (quest_occluders.gd, build_quest_occluders.py)
	_add(ROOT + "/baked_lights.bin")   # pre-baked night lighting: the lights baked into the map (quest_lights BAKED_BIN)
	if FileAccess.file_exists(ROOT + "/baked_interiors.json"):
		_add(ROOT + "/baked_interiors.json")   # interiors round 2: the sealed interiors whose units carry their own lights
	if FileAccess.file_exists(ROOT + "/uv_anims.json"):
		_add(ROOT + "/uv_anims.json")   # headset round 11-02: the map's UV animations (converter/uv_anims.py, quest_uv_anims.gd)
	if FileAccess.file_exists(ROOT + "/detail.png.import"):
		var dimp := ConfigFile.new()
		dimp.load(ROOT + "/detail.png.import")
		_add(ROOT + "/detail.png.import")
		_add(String(dimp.get_value("remap", "path", "")))
	_add(ROOT + "/timecycle_clear_1400.json")
	for uid in man["units"]:
		_add(man["units"][uid]["res"])
	for s in man["subs"]:
		if s.get("collision") != null:
			_add(s["collision"])
			var k := 1   # (its further parts, stability round 12)
			while FileAccess.file_exists(_col_part_path(str(s["collision"]), k)):
				_add(_col_part_path(str(s["collision"]), k))
				k += 1
	# only this manifest's pages and their materials (stale files of earlier runs stay out)
	var pages: Dictionary = man.get("pages", {})
	for fn in DirAccess.get_files_at(ROOT + "/t"):
		if fn.ends_with(".tres"):
			# <kind>_<page>.tres; a kind may contain "_" (water_prop: the
			# water_prop_.tres of every pack since v8 was left out)
			var base := fn.get_basename()
			var page := base.substr(base.find("_") + 1)
			for kind in SHADERS:
				if base.begins_with(String(kind) + "_"):
					page = base.substr(String(kind).length() + 1)
			if pages.has(page) or page == "":
				_add(ROOT + "/t/" + fn)
		elif fn.ends_with(".png.import") and (pages.has(fn.trim_suffix(".png.import")) or _normal_pages.has(fn.trim_suffix(".png.import"))):
			# the import remap and only the Quest's (ETC2) variant of the array
			var imp := ConfigFile.new()
			imp.load(ROOT + "/t/" + fn)
			var etc2: String = imp.get_value("remap", "path.etc2", "")
			if etc2 == "":
				push_error("[quest_bake] no ETC2 variant for " + fn)
				continue
			_add(ROOT + "/t/" + fn)
			_add(etc2)
	# the game's loading screen (gamedata/quest/loading, see build_quest_pack.loading_assets)
	_add(ROOT + "/loading/loading.json")
	for fn in (DirAccess.get_files_at(ROOT + "/loading") if DirAccess.dir_exists_absolute(ROOT + "/loading") else PackedStringArray()):
		if fn.ends_with(".png.import"):
			var imp := ConfigFile.new()
			imp.load(ROOT + "/loading/" + fn)
			_add(ROOT + "/loading/" + fn)
			for k in ["path", "path.etc2"]:
				var v: String = imp.get_value("remap", k, "")
				if v != "":
					_add(v)
	# the detail layers' headset copies (converter/build_quest_layers.py:
	# cables, grass + fur, procedural plants + objects)
	_add_layers(ROOT + "/layers")
	_pk.flush()
	print("[quest_bake] pack %s: %d files, %.2f GB (%d ms)" % [pack_path, _pk_files, _pk_bytes / 1073741824.0, Time.get_ticks_msec() - t0])

## Every file under dir: data as is; a texture as its .import and the Quest's
## imported variants (ETC2 / ASTC; not the desktop's S3TC / BPTC), never the
## source PNG.
func _add_layers(dir: String) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	var n0 := _pk_files
	for fn in DirAccess.get_files_at(dir):
		var p := dir + "/" + fn
		if fn.ends_with(".png"):
			continue
		if fn.ends_with(".png.import"):
			var imp := ConfigFile.new()
			imp.load(p)
			var mobile := 0
			for k in imp.get_section_keys("remap") if imp.has_section("remap") else PackedStringArray():
				if k in ["path.etc2", "path.astc"]:
					_add(String(imp.get_value("remap", k)))
					mobile += 1
			if mobile == 0:
				if imp.has_section_key("remap", "path"):
					_add(String(imp.get_value("remap", "path")))
				else:
					push_error("[quest_bake] no Quest variant for " + p)
					continue
			_add(p)
			continue
		_add(p)
	for d in DirAccess.get_directories_at(dir):
		_add_layers(dir + "/" + d)
	if _pk_files > n0:
		print("[quest_bake] layers %s: %d files" % [dir, _pk_files - n0])
