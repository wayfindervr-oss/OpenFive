extends RefCounted
## Memory round 4 (11-01): where Godot's CPU memory is held by our scripts (desktop diagnostic: QC_MEMDEEP=1 with
## mem_soak / soak_drive). Every static var of the project's classes and every script variable of every node in the
## tree (and of orphan roots) is sized deeply with Godot 4.7's container layout (64-bit):
##  * Variant 24 B inline; String 16 B header + 4 B a character (UTF-32) + 1 allocation;
##  * Array 64 B + 16 + 24 B an element (2 allocations); Dictionary 96 B + 80 B an entry (an element node each, the
##    hash and pointer tables) (1 allocation an entry);
##  * packed arrays 16 B + their elements (1 allocation); PackedStringArray adds each String;
##  * an Image its data; other Objects are not followed (meshes / textures are the renderer's, MemCensus).
## Shared containers reached twice are counted twice (rare in our tables). The allocation count matters on the
## headset: each one costs the debug template's 16-byte header and the allocator's own header and rounding, which
## Godot's static memory does not count (round 4: the native heap outside Godot).

const MAX_DEPTH := 8

## [bytes, allocations] of one value.
static func size_of(v: Variant, depth: int = 0) -> PackedInt64Array:
	var b := 0
	var a := 0
	match typeof(v):
		TYPE_STRING:
			var s: String = v
			if s.length() > 0:
				b = 16 + (s.length() + 1) * 4
				a = 1
		TYPE_ARRAY:
			var arr: Array = v
			b = 64 + 16 + arr.size() * 24
			a = 2
			if depth < MAX_DEPTH:
				for e in arr:
					var t := typeof(e)
					if t == TYPE_STRING or t >= TYPE_DICTIONARY:
						var r := size_of(e, depth + 1)
						b += r[0]
						a += r[1]
		TYPE_DICTIONARY:
			var d: Dictionary = v
			b = 96 + d.size() * 80
			a = 1 + d.size() + (2 if d.size() > 0 else 0)
			if depth < MAX_DEPTH:
				for k in d:
					var tk := typeof(k)
					if tk == TYPE_STRING or tk >= TYPE_DICTIONARY:
						var rk := size_of(k, depth + 1)
						b += rk[0]
						a += rk[1]
					var e: Variant = d[k]
					var t := typeof(e)
					if t == TYPE_STRING or t >= TYPE_DICTIONARY:
						var r := size_of(e, depth + 1)
						b += r[0]
						a += r[1]
		TYPE_PACKED_BYTE_ARRAY:
			b = 16 + (v as PackedByteArray).size(); a = 1
		TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_FLOAT32_ARRAY:
			b = 16 + v.size() * 4; a = 1
		TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_VECTOR2_ARRAY:
			b = 16 + v.size() * 8; a = 1
		TYPE_PACKED_VECTOR3_ARRAY:
			b = 16 + v.size() * 12; a = 1
		TYPE_PACKED_COLOR_ARRAY, TYPE_PACKED_VECTOR4_ARRAY:
			b = 16 + v.size() * 16; a = 1
		TYPE_PACKED_STRING_ARRAY:
			var ps: PackedStringArray = v
			b = 16 + ps.size() * 8
			a = 1
			for s in ps:
				if s.length() > 0:
					b += 16 + (s.length() + 1) * 4
					a += 1
		TYPE_OBJECT:
			if is_instance_valid(v) and v is Image:
				b = (v as Image).get_data_size()
				a = 1
	return PackedInt64Array([b, a])

## A container already sized under another holder (the same Dictionary / Array object reached twice: a shared
## table) is counted once; `seen` buckets earlier containers by type and size, compared with is_same().
static func _alias(v: Variant, seen: Dictionary, key: String, aliases: Dictionary) -> bool:
	var t := typeof(v)
	if t != TYPE_DICTIONARY and t != TYPE_ARRAY:
		return false
	var bk := "%d:%d" % [t, v.size()]
	var lst: Array = seen.get(bk, [])
	for e in lst:
		if is_same(e[0], v):
			aliases[key] = e[1]
			return true
	lst.append([v, key])
	seen[bk] = lst
	return false

## {"Class.var": [bytes, allocations]} of every static var of the loaded project classes.
static func statics(seen: Dictionary = {}, aliases: Dictionary = {}) -> Dictionary:
	var out := {}
	var re := RegEx.create_from_string("(?m)^static var ([A-Za-z_][A-Za-z0-9_]*)")
	for c: Dictionary in ProjectSettings.get_global_class_list():
		var path: String = c["path"]
		if not path.ends_with(".gd") or not ResourceLoader.has_cached(path):
			continue
		var s := load(path) as GDScript
		if s == null or s.source_code.is_empty():
			continue
		for m in re.search_all(s.source_code):
			var k := "%s.%s" % [c["class"], m.get_string(1)]
			var v: Variant = s.get(m.get_string(1))
			if _alias(v, seen, k, aliases):
				continue
			var r := size_of(v)
			if r[0] > 0:
				out[k] = r
	return out

## {"script.var": [bytes, allocations]} summed over every node in the tree and every orphan root's subtree.
static func instances(root: Node, seen: Dictionary = {}, aliases: Dictionary = {}) -> Dictionary:
	var out := {}
	var nodes: Array = [root]
	for id in Node.get_orphan_node_ids():
		var o := instance_from_id(id) as Node
		if o != null and o.get_parent() == null:
			nodes.append(o)
	while not nodes.is_empty():
		var n: Node = nodes.pop_back()
		nodes.append_array(n.get_children(true))
		var s := n.get_script() as Script
		if s == null:
			continue
		var f := s.resource_path.get_file()
		for p: Dictionary in n.get_property_list():
			if not (int(p["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE):
				continue
			var v: Variant = n.get(p["name"])
			var t := typeof(v)
			if t == TYPE_STRING or t >= TYPE_DICTIONARY:
				var k := "%s.%s" % [f, p["name"]]
				if (t == TYPE_DICTIONARY or t == TYPE_ARRAY) and v.size() > 64 and _alias(v, seen, "@" + k, aliases):
					continue
				var r := size_of(v)
				if r[0] > 0:
					var e: PackedInt64Array = out.get(k, PackedInt64Array([0, 0]))
					e[0] += r[0]
					e[1] += r[1]
					out[k] = e
	return out

## One line: the totals and the `top` largest holders (MB, thousand allocations).
static func report(root: Node, top: int = 40) -> String:
	var t0 := Time.get_ticks_msec()
	var seen := {}
	var aliases := {}
	var all := statics(seen, aliases)
	var inst := instances(root, seen, aliases)
	for k in inst:
		all["@" + k] = inst[k]
	var keys := all.keys()
	keys.sort_custom(func(x, y): return int(all[x][0]) > int(all[y][0]))
	var tb := 0
	var ta := 0
	for k in keys:
		tb += int(all[k][0])
		ta += int(all[k][1])
	var parts := PackedStringArray()
	for k in keys.slice(0, top):
		parts.append("%s %.1f MB / %dk" % [k, all[k][0] / 1048576.0, int(all[k][1]) / 1000])
	var al := PackedStringArray()
	for k in aliases:
		al.append("%s = %s" % [k, aliases[k]])
	return "script-held %.0f MB in %dk allocations (statics and node variables, %d ms); largest: %s; shared (counted once): %s" % [
		tb / 1048576.0, ta / 1000, Time.get_ticks_msec() - t0, ", ".join(parts), ", ".join(al.slice(0, 40))]
