extends RefCounted
## Memory round 4 (11-01): reads one file out of a Godot .pck without mounting it. Mounting adds every file of the
## pack to the engine's index for the rest of the session (PackedData, ~316 bytes a file), and a pack cannot be
## unmounted; an optional pack whose content may never be used is peeked at instead (OnlineExtras: its site list).
## Pack format versions 2-4 (core/io/file_access_pack.cpp), unencrypted directory and files only.

const MAGIC := 0x43504447   # "GDPC"

## {"count": N, "entries": {path: [offset, size]}} for the paths wanted ([] = none, only the count); {} if unreadable.
static func _directory(pck: String, wanted: PackedStringArray) -> Dictionary:
	var f := FileAccess.open(pck, FileAccess.READ)
	if f == null or f.get_length() < 100 or f.get_32() != MAGIC:
		return {}
	var version := f.get_32()
	f.get_32(); f.get_32(); f.get_32()   # engine version
	var flags := f.get_32()
	if version < 2 or version > 4 or (flags & 1) != 0:   # (an encrypted directory: not read)
		return {}
	var file_base := f.get_64()   # (relative to the pack's start: 0 for a standalone pack)
	if version >= 3:
		var dir_off := f.get_64()
		if (flags & 4) != 0 and version == 4:
			return {}   # (a sparse bundle: not read)
		f.seek(dir_off)
	else:
		for i in 16:
			f.get_32()
	var count := f.get_32()
	var out := {}
	if not wanted.is_empty():
		for i in count:
			var sl := f.get_32()
			var raw := f.get_buffer(sl)
			var z := raw.find(0)
			var path := (raw.slice(0, z) if z >= 0 else raw).get_string_from_utf8()
			var ofs := f.get_64()
			var size := f.get_64()
			f.get_buffer(16)
			var fl := f.get_32()
			if (fl & 3) == 0 and (path in wanted or ("res://" + path) in wanted):
				out[path.trim_prefix("res://")] = [file_base + ofs, size]
				if out.size() == wanted.size():
					break
	return {"count": count, "entries": out}

## The number of files in a pack's directory (-1 if unreadable).
static func file_count(pck: String) -> int:
	var d := _directory(pck, PackedStringArray())
	return int(d.get("count", -1))

## One file's bytes ("gamedata/..." or "res://gamedata/..."); empty if the pack does not hold it.
static func read_file(pck: String, inner: String) -> PackedByteArray:
	var key := inner.trim_prefix("res://")
	var d := _directory(pck, PackedStringArray([key]))
	var e = (d.get("entries", {}) as Dictionary).get(key) if not d.is_empty() else null
	if e == null:
		return PackedByteArray()
	var f := FileAccess.open(pck, FileAccess.READ)
	if f == null:
		return PackedByteArray()
	f.seek(int(e[0]))
	return f.get_buffer(int(e[1]))
