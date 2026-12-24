extends RefCounted
## Memory in play (11-11): an interior entry's lights kept packed.
##
## interiors.json's "lights" are 88 % of the file (3.4 of 3.8 MB of JSON for 449 placed interiors): parsed, the
## streamer held them as 25.7 MB of dictionaries in 395k allocations for the session, and they are read only when an
## interior comes into range (QuestInteriors: its real lights and light volumes) or its light hour changes. pack()
## replaces each entry's "lights" array by `_lights_z` = [count, byte size, zstd of var_to_bytes(lights)] (the same
## values and types back: bytes_to_var); lights() decodes one entry's when asked, count() needs no decode. An entry
## that still has "lights" (the prototype index, a linked pack's entries, the tests' synthetic ones) is read as before.
## QC_OLD_INTERIOR_LIGHTS=1: nothing is packed.

const KEY := "_lights_z"
static var old := OS.get_environment("QC_OLD_INTERIOR_LIGHTS") == "1"
static var decodes := 0        ## (stats) entries decoded
static var packed_bytes := 0   ## (stats) bytes held packed

## Packs every entry's lights in place. Returns how many entries were packed.
static func pack(entries: Array) -> int:
	if old:
		return 0
	var n := 0
	for e in entries:
		if not (e is Dictionary) or not (e as Dictionary).get("lights") is Array:
			continue
		var ls: Array = e["lights"]
		if ls.is_empty():
			continue   # (an empty list stays: nothing to save)
		var raw := var_to_bytes(ls)
		var z := raw.compress(FileAccess.COMPRESSION_ZSTD)
		e[KEY] = [ls.size(), raw.size(), z]
		e.erase("lights")
		packed_bytes += z.size()
		n += 1
	return n

## The entry's lights (a fresh array when they were packed: the caller may filter or sort it).
static func lights(e: Dictionary) -> Array:
	var ls = e.get("lights")
	if ls is Array:
		return ls
	var z = e.get(KEY)
	if z is Array and (z as Array).size() == 3:
		decodes += 1
		var v = bytes_to_var((z[2] as PackedByteArray).decompress(int(z[1]), FileAccess.COMPRESSION_ZSTD))
		if v is Array:
			return v
	return []

## How many lights the entry has, without decoding them.
static func count(e: Dictionary) -> int:
	var ls = e.get("lights")
	if ls is Array:
		return (ls as Array).size()
	var z = e.get(KEY)
	return int(z[0]) if z is Array and (z as Array).size() == 3 else 0
