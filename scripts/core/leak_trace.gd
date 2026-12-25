class_name LeakTrace
extends RefCounted
## Memory round 2 (10-31): what the orphan nodes are (diagnostic). Node.get_orphan_node_ids() lists every node out of the
## tree and not freed; a root orphan (no parent) holds its subtree. `orphans_report()` groups the roots by kind (class,
## script file, name with the digits taken out) with their subtree's node count, largest first; the soaks print it
## (QC_LEAKTRACE=1) so two reports a few minutes apart name what grows. Diagnostic only: nothing calls it in play.

static func _kind(n: Node) -> String:
	var s: Script = n.get_script() as Script
	var sp := s.resource_path.get_file() if s != null else ""
	var nm := String(n.name)
	var re := RegEx.create_from_string("[0-9]+")
	nm = re.sub(nm, "#", true)
	return "%s%s:%s" % [n.get_class(), ("(" + sp + ")") if sp != "" else "", nm.left(40)]

## {kind: [roots, nodes]} of the orphan nodes now.
static func orphan_groups() -> Dictionary:
	var out := {}
	for id in Node.get_orphan_node_ids():
		var n := instance_from_id(id) as Node
		if n == null or n.get_parent() != null:
			continue
		var k := _kind(n)
		var e: Array = out.get(k, [0, 0])
		e[0] = int(e[0]) + 1
		e[1] = int(e[1]) + _count(n)
		out[k] = e
	return out

static func _count(n: Node) -> int:
	var c := 1
	for ch in n.get_children(true):
		c += _count(ch)
	return c

## One line: the `top` largest groups by nodes, and against `prev` (an earlier orphan_groups()) the ones that grew most.
static func orphans_report(top: int = 25, prev: Dictionary = {}, now: Dictionary = {}) -> String:
	var g := now if not now.is_empty() else orphan_groups()
	var keys := g.keys()
	keys.sort_custom(func(a, b): return int(g[a][1]) > int(g[b][1]))
	var parts := PackedStringArray()
	var roots := 0
	var nodes := 0
	for k in g:
		roots += int(g[k][0])
		nodes += int(g[k][1])
	for k in keys.slice(0, top):
		parts.append("%s %d/%d" % [k, int(g[k][0]), int(g[k][1])])
	var s := "roots %d, nodes %d; largest (roots/nodes): %s" % [roots, nodes, ", ".join(parts)]
	if not prev.is_empty():
		var grew: Array = []
		for k in g:
			var d := int(g[k][1]) - int((prev.get(k, [0, 0]) as Array)[1])
			if d != 0:
				grew.append([k, d, int(g[k][0]) - int((prev.get(k, [0, 0]) as Array)[0])])
		for k in prev:
			if not g.has(k):
				grew.append([k, -int(prev[k][1]), -int(prev[k][0])])
		grew.sort_custom(func(a, b): return int(a[1]) > int(b[1]))
		var gp := PackedStringArray()
		for e in grew.slice(0, top):
			gp.append("%s %+d roots %+d nodes" % [e[0], int(e[2]), int(e[1])])
		s += "; since the last report: %s" % (", ".join(gp) if not gp.is_empty() else "none")
	return s

## The native libraries' own containers (YscVmNative.mem_stats, Avm1Native.mem_stats), the GFX players torn down, the
## audio cache, the script threads.
static func native_report(main: Node) -> String:
	var parts := PackedStringArray()
	var host: Node = main.get_node_or_null("ScriptHost") if main != null else null
	var vm: Variant = host.get("vm") if host != null else null
	if vm is Object and (vm as Object).has_method("mem_stats"):
		var d: Dictionary = (vm as Object).call("mem_stats")
		parts.append("ysc programs %d (%.1f MB) threads %d (errored %d, %.1f MB) globals %.1f MB strings %.2f MB entities %d requested %d" % [
			int(d["programs"]), float(d["program_bytes"]) / 1048576.0, int(d["threads"]), int(d["threads_errored"]),
			float(d["thread_bytes"]) / 1048576.0, float(d["globals_bytes"]) / 1048576.0, float(d["string_pool_bytes"]) / 1048576.0,
			int(d["entities"]), int(d["requested"])])
	if ClassDB.class_has_method("Avm1Native", "mem_stats"):
		var a: Dictionary = ClassDB.class_call_static("Avm1Native", "mem_stats")
		parts.append("avm1 vms %d scopes %d functions %d blocks %d (%.1f MB)" % [int(a["vms"]), int(a["scopes"]), int(a["functions"]),
			int(a["blocks"]), float(a["block_bytes"]) / 1048576.0])
	var movies := {}
	var out_of_tree := 0
	for id: int in GfxPlayer.live_ids:
		var gp := instance_from_id(id) as GfxPlayer
		if gp == null:
			continue
		var nm := gp.movie_def.name if gp.movie_def != null else "-"
		movies[nm] = int(movies.get(nm, 0)) + 1
		if not gp.is_inside_tree():
			out_of_tree += 1
	var mp := PackedStringArray()
	for k in movies:
		mp.append("%s %d" % [k, movies[k]])
	parts.append("gfx players %d (out of the tree %d: %s), torn down %d, at-rest dials released %d" % [GfxPlayer.live_ids.size(),
		out_of_tree, " ".join(mp), GfxPlayer.torn_down, VehicleDials.released_movies])
	parts.append("audio cache %d (%.1f MB, held %d, re-read %d)" % [GtaAudioBank.cache_size(), GtaAudioBank.cached_bytes() / 1048576.0,
		GtaAudioBank.held_now, GtaAudioBank.refetched])
	# the pipelines compiled so far (the drivers' compiled shaders live in the process's own heap, untracked by Godot)
	var pc := PackedStringArray()
	for k in [["canvas", RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_CANVAS], ["mesh", RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_MESH],
			["surface", RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SURFACE], ["draw", RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_DRAW],
			["specialization", RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SPECIALIZATION]]:
		pc.append("%s %d" % [k[0], RenderingServer.get_rendering_info(k[1])])
	parts.append("pipelines compiled: " + " ".join(pc))
	return "; ".join(parts)

## Every static Dictionary / Array of the project's named classes and its size ({"Class.var": n}): two censuses a few
## minutes apart name the caches that grow (desktop diagnostic: reads each loaded class's source for its `static var`s).
static func static_census() -> Dictionary:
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
			var v: Variant = s.get(m.get_string(1))
			if v is Dictionary or v is Array:
				out["%s.%s" % [c["class"], m.get_string(1)]] = v.size()
	return out

## The script variables of every node in the tree and every orphan that hold a container, summed by "script.var"
## (Dictionary / Array / packed array sizes): the instance-level caches (a node's own dictionaries), which
## static_census() does not see. Compare two with static_growth().
static func instance_census(root: Node) -> Dictionary:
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
			if t == TYPE_DICTIONARY or t == TYPE_ARRAY or (t >= TYPE_PACKED_BYTE_ARRAY and t <= TYPE_PACKED_VECTOR4_ARRAY):
				var k := "%s.%s" % [f, p["name"]]
				var sz: int = v.size()
				if t == TYPE_PACKED_BYTE_ARRAY:
					sz = sz / 1024   # (KB)
				out[k] = int(out.get(k, 0)) + sz
	return out

## The `top` static containers that grew most since `prev` (a static_census()), and the largest.
static func static_growth(prev: Dictionary, now: Dictionary, top: int = 20) -> String:
	var g: Array = []
	for k in now:
		var d := int(now[k]) - int(prev.get(k, 0))
		if d != 0:
			g.append([k, d, int(now[k])])
	g.sort_custom(func(a, b): return int(a[1]) > int(b[1]))
	var parts := PackedStringArray()
	for e in g.slice(0, top):
		parts.append("%s %+d (%d)" % e)
	var big: Array = now.keys()
	big.sort_custom(func(a, b): return int(now[a]) > int(now[b]))
	var bp := PackedStringArray()
	for k in big.slice(0, top):
		bp.append("%s %d" % [k, int(now[k])])
	return "grew: %s; largest: %s" % [", ".join(parts) if not parts.is_empty() else "none", ", ".join(bp)]

## Long play round (12-24): what the tree under `root` is made of: {kind: nodes}, a node with a script by its file, any
## other by its class and the nearest scripted ancestor's file ("AudioStreamPlayer3D<engine_granular.gd"), so the parts
## one thing leaves behind add up under its name; "+physics" / "+process" count the nodes stepped every tick / frame
## (the engine's own internal steps too: a playing AudioStreamPlayer3D pans itself every physics tick).
## `ticked` (optional) is filled with the kinds behind "+physics".
static func tree_counts(root: Node, ticked := {}) -> Dictionary:
	var out := {"+physics": 0, "+process": 0, "+voices": 0}
	var todo: Array = [[root, "-"]]
	while not todo.is_empty():
		var e: Array = todo.pop_back()
		var n: Node = e[0]
		var owner_file: String = e[1]
		var s: Script = n.get_script() as Script
		var k := ""
		if s != null:
			owner_file = s.resource_path.get_file() if s.resource_path != "" else "(inner class of %s)" % owner_file
			k = owner_file
		else:
			k = "%s<%s" % [n.get_class(), owner_file]
		out[k] = int(out.get(k, 0)) + 1
		if n.can_process():
			if n.is_physics_processing() or n.is_physics_processing_internal():
				out["+physics"] += 1
				ticked[k] = int(ticked.get(k, 0)) + 1
			if n.is_processing() or n.is_processing_internal():
				out["+process"] += 1
		if (n is AudioStreamPlayer3D and (n as AudioStreamPlayer3D).playing) or (n is AudioStreamPlayer and (n as AudioStreamPlayer).playing):
			out["+voices"] += 1
		for c in n.get_children(true):
			todo.append([c, owner_file])
	return out

## The `top` kinds that grew most from `prev` to `now` (tree_counts), "kind +n (now)", largest first; "none" if nothing.
static func growth(prev: Dictionary, now: Dictionary, top := 15) -> String:
	var grew: Array = []
	for k in now:
		var d := int(now[k]) - int(prev.get(k, 0))
		if d > 0 and not String(k).begins_with("+"):
			grew.append([d, k])
	grew.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0] or (a[0] == b[0] and String(a[1]) < String(b[1])))
	var parts := PackedStringArray()
	for e in grew.slice(0, top):
		parts.append("%s +%d (%d)" % [e[1], e[0], int(now[e[1]])])
	return ", ".join(parts) if not parts.is_empty() else "none"

static func largest(now: Dictionary, top := 15) -> String:
	var keys := now.keys().filter(func(k: Variant) -> bool: return not String(k).begins_with("+"))
	keys.sort_custom(func(a: Variant, b: Variant) -> bool: return int(now[a]) > int(now[b]))
	var parts := PackedStringArray()
	for k in keys.slice(0, top):
		parts.append("%s %d" % [k, int(now[k])])
	return ", ".join(parts)

## Connections of the signals that outlive what connects to them (SceneTree's, the root window's, `more`'s nodes'):
## {"tree.process_frame": n, ...}; one that rises each round is a listener nobody disconnects.
static func connection_counts(tree: SceneTree, more: Array = []) -> Dictionary:
	var out := {}
	var objs: Array = [["tree", tree], ["root", tree.root]]
	for n in more:
		if n is Node and is_instance_valid(n):
			objs.append([String((n as Node).name), n])
	for o in objs:
		var ob: Object = o[1]
		for sg in ob.get_signal_list():
			var c := ob.get_signal_connection_list(sg["name"]).size()
			if c > 0:
				out["%s.%s" % [o[0], sg["name"]]] = c
	return out
