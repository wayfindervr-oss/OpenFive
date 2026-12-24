extends RefCounted
## A Godot .pck's directory read without mounting it (loader jam 11-01: whether the binary clips pack still stands for
## the text clips of the packs pushed after it). Pack format 2-4, unencrypted directory (core/io/file_access_pack.cpp,
## as converter/pack_lossless.py reads it): header "GDPC", format, engine version, flags, file base, (format 3+) the
## directory's offset; the directory is a count, then per file: path length, path (0-padded), offset, size, the
## file's MD5 (PCKPacker writes the MD5 of the file's bytes), flags. The directory is read in one read (the headset's
## pack reads are JNI calls under one lock) and parsed in memory.

const MAGIC := 0x43504447   ## "GDPC"

## The last read() parsed the whole directory (false: not a pack, encrypted, over the bound or cut short).
static var last_ok := false

## path (res://...) -> [absolute offset, size, md5 hex] of every file in `pck` whose path passes `want` (all when
## invalid); {} if the file is not a readable pack or its directory is over `max_dir_bytes`.
static func read(pck: String, want: Callable = Callable(), max_dir_bytes := 16 << 20) -> Dictionary:
	last_ok = false
	var out := {}
	var f := FileAccess.open(pck, FileAccess.READ)
	if f == null or f.get_length() < 64:
		return out
	if f.get_32() != MAGIC:
		return out
	var ver := f.get_32()
	if ver < 2 or ver > 4:
		return out
	f.get_32()
	f.get_32()
	f.get_32()   # engine version
	var flags := f.get_32()
	if flags & 1:
		return out   # encrypted directory
	var base := f.get_64()
	var dir_off := 0
	var dir_len := 0
	if ver >= 3:
		dir_off = f.get_64()
		dir_len = f.get_length() - dir_off
	else:
		f.seek(f.get_position() + 64)
		dir_off = f.get_position()
		dir_len = f.get_length() - dir_off   # (format 2: the directory is followed by the files; bounded below)
	if dir_len <= 4:
		return out
	if dir_len > max_dir_bytes:
		if ver >= 3:
			return out
		dir_len = max_dir_bytes
	f.seek(dir_off)
	var b := f.get_buffer(dir_len)
	if b.size() < 4:
		return out
	var n := b.decode_u32(0)
	var at := 4
	var filter := want.is_valid()
	for i in n:
		if at + 4 > b.size():
			return {}   # (format 2 directory past the bound: unreadable here)
		var sl := b.decode_u32(at)
		at += 4
		if at + sl + 36 > b.size():
			return {}
		var path := b.slice(at, at + sl).get_string_from_utf8()
		at += sl
		var off := b.decode_u64(at)
		var size := b.decode_u64(at + 8)
		var md5 := b.slice(at + 16, at + 32).hex_encode()
		at += 36
		if not path.begins_with("res://"):
			path = "res://" + path
		if not filter or bool(want.call(path)):
			out[path] = [base + off, size, md5]
	last_ok = true
	return out

## The bytes of one file of an unmounted pack (an entry from read()).
static func file_bytes(pck: String, entry: Array) -> PackedByteArray:
	var f := FileAccess.open(pck, FileAccess.READ)
	if f == null:
		return PackedByteArray()
	f.seek(int(entry[0]))
	return f.get_buffer(int(entry[1]))

## Loader jam 11-01: why the binary clips pack `bin` must not be mounted ("" when it may). The 11-01 15:35 headset
## session ran every clip as text (the 10-29 jam again: 124 loads in flight, a 190 s car entry) because
## tools/build_apk.ps1 repacks questcity_weapons.pck on every build and memory round 5 repacked the population packs:
## newer files than the binary pack, with the same clips. A text-clip pack newer than `bin` is now compared by content:
## the MD5s of its clips (from its pack directory, PckDir) against the sources manifest the binary pack carries
## (converter/godot/anims_bin.gd MANIFEST); it blocks the mount only when a clip the binaries stand for differs. A
## binary pack without the manifest (built before 11-01), or a text pack whose directory is not readable, falls back
## to the file-time rule (QuestWorld.delta_older_than_base's: QC_DELTA_ANY_AGE=1 skips it).
static func anims_bin_stale(bin: String, text_packs: Array) -> String:
	var newer: Array = []
	for t: String in text_packs:
		var base := bin.get_base_dir().path_join(t)
		if FileAccess.file_exists(base) and _older(bin, base):
			newer.append(t)
	if newer.is_empty():
		return ""
	var m := anims_bin_manifest(bin)
	if m.is_empty():
		return "older than %s and without a sources manifest (built before 11-01)" % newer[0]
	# the clip each path loads is the one in the last pack that has it (text_packs in their precedence: a delta after
	# its base), so a base pack's superseded clip is not a difference. A pack older than `bin` was converted from: its
	# clips count as the manifest's.
	var eff := {}   ## res path -> [md5, pack]
	for t: String in text_packs:
		var base := bin.get_base_dir().path_join(t)
		if not FileAccess.file_exists(base):
			continue
		var is_newer := newer.has(t)
		var dir := read(base, func(x: String) -> bool: return m.has(x))
		if not last_ok:
			if is_newer:
				return "older than %s, whose directory is not readable" % t
			continue
		for k in dir:
			eff[k] = [str(dir[k][2]) if is_newer else str(m[k]), t]
	var bad := PackedStringArray()
	var packs := {}
	for k in eff:
		if str(eff[k][0]) != str(m[k]):
			bad.append(str(k).trim_prefix("res://gamedata/"))
			packs[eff[k][1]] = true
	if not bad.is_empty():
		return "%d clips in %s differ from the binaries' sources (%s)" % [bad.size(), ", ".join(packs.keys()), ", ".join(bad.slice(0, 3))]
	print("[quest_world] binary clips: %s newer, the %d clips they hold match the binaries' sources" % [", ".join(newer), eff.size()])
	return ""

## The binary clips pack's sources manifest (anims_bin.gd MANIFEST): res path -> md5, {} without one.
static func anims_bin_manifest(bin: String) -> Dictionary:
	var out := {}
	var ent := read(bin, func(x: String) -> bool: return x == ANIMS_BIN_MANIFEST)
	if not ent.has(ANIMS_BIN_MANIFEST):
		return out
	for line in file_bytes(bin, ent[ANIMS_BIN_MANIFEST]).get_string_from_utf8().split("\n", false):
		var sp := line.rfind(" ")
		if sp > 0:
			out[line.substr(0, sp)] = line.substr(sp + 1).strip_edges()
	return out

const ANIMS_BIN_MANIFEST := "res://gamedata/_anims_bin/sources.txt"

static func _older(a: String, b: String) -> bool:
	if OS.get_environment("QC_DELTA_ANY_AGE") == "1":
		return false
	var ta := FileAccess.get_modified_time(a)
	var tb := FileAccess.get_modified_time(b)
	return ta > 0 and tb > 0 and ta < tb
