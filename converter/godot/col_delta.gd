extends SceneTree
## The collision delta (converter/hidden_collision.py, FORMATS.md "World physics", hidden collision): bakes the
## listed HD sub-chunks' collision from the converter cache as quest_bake.gd does (s<id>_col.res, then
## s<id>_col1.res ... of at most Streamer.COL_PART_FACES triangles) and packs only those files into
## build/questcity_collision.pck, which quest_world mounts over the world pack and its deltas. A part the pack holds
## beyond the new count (or every part of a sub-chunk left with no collision) is written as one 1 cm triangle 5 km
## under the map, so the pack's old part is replaced and the streamer's part walk (s<id>_col<k>.res while it exists)
## finds the same files.
## Usage: Godot --headless --path . --script res://converter/godot/col_delta.gd -- --subs=build/collision_delta_subs.txt
##   --pack=build/questcity_collision.pck [--src=<converter cache, default _tools/cache/quest_build>] [--root=res://gamedata/quest]

const Streamer := preload("res://scripts/world/streamer.gd")

var _root := "res://gamedata/quest"
var _pk := PCKPacker.new()
var _files := 0
var _bytes := 0

func _init() -> void:
	var subs := ""
	var pack := ""
	var src := ProjectSettings.globalize_path("res://").path_join("_tools/cache/quest_build")
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--subs="):
			subs = a.trim_prefix("--subs=")
		elif a.begins_with("--pack="):
			pack = a.trim_prefix("--pack=")
		elif a.begins_with("--src="):
			src = a.trim_prefix("--src=")
		elif a.begins_with("--root="):
			_root = a.trim_prefix("--root=")
	if not subs.is_absolute_path():
		subs = ProjectSettings.globalize_path("res://").path_join(subs)
	if not pack.is_absolute_path():
		pack = ProjectSettings.globalize_path("res://").path_join(pack)
	var f := FileAccess.open(subs, FileAccess.READ)
	if f == null or _pk.pck_start(pack) != OK:
		push_error("[col_delta] need --subs=<file> and a writable --pack=")
		quit(1)
		return
	var t0 := Time.get_ticks_msec()
	var n := 0
	var failed := 0
	while not f.eof_reached():
		var ln := f.get_line().strip_edges()
		if ln.is_empty():
			continue
		var sid := int(ln.split(" ")[0])
		if not _bake(sid, src.path_join("m/s%d.col" % sid)):
			failed += 1
		n += 1
	_pk.flush()
	print("[col_delta] %d sub-chunks (%d failed), %s: %d files, %.1f MB (%d ms)" % [n, failed, pack, _files, _bytes / 1048576.0,
		Time.get_ticks_msec() - t0])
	quit(0 if failed == 0 else 1)

func _part_path(sid: int, k: int) -> String:
	return _root + ("/m/s%d_col.res" % sid if k == 0 else "/m/s%d_col%d.res" % [sid, k])

static func _shape(faces: PackedVector3Array) -> ConcavePolygonShape3D:
	var s := ConcavePolygonShape3D.new()
	s.backface_collision = true
	s.set_faces(faces)
	return s

## (the faces quest_bake._trimesh reads: "QCLZ", the raw size, a deflated var_to_bytes PackedVector3Array)
static func read_col(path: String) -> PackedVector3Array:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_buffer(4).get_string_from_ascii() != "QCLZ":
		return PackedVector3Array()
	var raw := f.get_32()
	var v = bytes_to_var(f.get_buffer(f.get_length() - 8).decompress(raw, FileAccess.COMPRESSION_DEFLATE))
	return v if v is PackedVector3Array else PackedVector3Array()

## Nothing to collide with: one 1 cm triangle 5 km under the sub-chunk.
static func empty_faces() -> PackedVector3Array:
	return PackedVector3Array([Vector3(0, -5000, 0), Vector3(0.01, -5000, 0), Vector3(0, -5000, 0.01)])

func _bake(sid: int, col: String) -> bool:
	var faces := read_col(col) if FileAccess.file_exists(col) else PackedVector3Array()
	var parts: Array = [faces] if faces.size() / 3 <= Streamer.COL_PART_FACES else Streamer.split_faces(faces, Streamer.COL_PART_FACES)
	if faces.is_empty():
		parts = []
	var k := 0
	var ok := true
	for p in parts:
		ok = _save(_shape(p), _part_path(sid, k)) and ok
		k += 1
	# the pack's parts past the new count: replaced by an empty one (k = 0 too when nothing is left)
	while k == 0 or FileAccess.file_exists(_part_path(sid, k)):
		ok = _save(_shape(empty_faces()), _part_path(sid, k)) and ok
		k += 1
	return ok

func _save(s: Shape3D, path: String) -> bool:
	if ResourceSaver.save(s, path, ResourceSaver.FLAG_COMPRESS) != OK:
		push_error("[col_delta] cannot save " + path)
		return false
	if _pk.add_file(path, path) != OK:
		push_error("[col_delta] cannot pack " + path)
		return false
	_files += 1
	var fa := FileAccess.open(path, FileAccess.READ)
	if fa:
		_bytes += fa.get_length()
	return true
