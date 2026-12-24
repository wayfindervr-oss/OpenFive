class_name SkelCensus
extends Node
## Main-thread round 4 (11-10): who updates skeletons, measured from the game itself (`--skel-census` or
## QC_SKEL_CENSUS=1; measurement only, never on in play). Every Skeleton3D in the tree is found again every SCAN_S
## seconds; each one's `skeleton_updated` (the engine emits it once per deferred update that pushes the pose: one
## RenderingServer.skeleton_bone_set_transform command per bind of every skin bound to it, drawn or not) is counted
## with the binds it pushes. One line every REPORT_S:
##   [skel] <s> s: <updates>/s <bone commands>/s | <owner script>: <skeletons> sk, <updates>/s, <commands>/s (binds a
##   skeleton: <n>, modifiers <m>, hidden skins <h>) | ...
## The owner is the nearest ancestor with a script (its file name).

const SCAN_S := 2.0
const REPORT_S := 10.0

var _seen: Dictionary = {}      ## skeleton instance id -> [owner key, binds, hidden binds, modifiers]
var _upd: Dictionary = {}       ## owner key -> [updates, commands, hidden commands]
var _scan_t := 0.0
var _rep_t := 0.0
var total_updates := 0
var total_commands := 0
var total_s := 0.0
var by_owner: Dictionary = {}   ## owner key -> [updates, commands, hidden commands] over the whole run (reset())

static func wanted() -> bool:
	return OS.get_environment("QC_SKEL_CENSUS") == "1" or "--skel-census" in OS.get_cmdline_user_args()

func reset() -> void:
	total_updates = 0
	total_commands = 0
	total_s = 0.0
	by_owner.clear()

func summary() -> String:
	var parts: Array = []
	var keys := by_owner.keys()
	keys.sort_custom(func(a, b) -> bool: return int(by_owner[a][1]) > int(by_owner[b][1]))
	for k in keys:
		var u: Array = by_owner[k]
		parts.append("%s %.0f upd/s %.0f cmd/s (hidden %.0f)" % [k, u[0] / maxf(total_s, 0.001), u[1] / maxf(total_s, 0.001), u[2] / maxf(total_s, 0.001)])
	return "[skel] total %.1f s: %.0f updates/s, %.0f bone commands/s | %s" % [total_s, total_updates / maxf(total_s, 0.001),
		total_commands / maxf(total_s, 0.001), " | ".join(parts)]

func _process(delta: float) -> void:
	_scan_t -= delta
	_rep_t += delta
	total_s += delta
	if _scan_t <= 0.0:
		_scan_t = SCAN_S
		_scan()
	if _rep_t >= REPORT_S:
		var parts: Array = []
		var tu := 0
		var tc := 0
		var keys := _upd.keys()
		keys.sort_custom(func(a, b) -> bool: return int(_upd[a][1]) > int(_upd[b][1]))
		for k in keys:
			var u: Array = _upd[k]
			tu += int(u[0])
			tc += int(u[1])
			if int(u[0]) > 0:
				parts.append("%s: %.0f upd/s, %.0f cmd/s (hidden %.0f)" % [k, u[0] / _rep_t, u[1] / _rep_t, u[2] / _rep_t])
		print("[skel] %.0f s: %d skeletons, %.0f updates/s, %.0f bone commands/s | %s" % [_rep_t, _seen.size(), tu / _rep_t, tc / _rep_t, " | ".join(parts)])
		_upd.clear()
		_rep_t = 0.0

func _scan() -> void:
	var root := get_tree().root
	# binds per skeleton from the meshes bound to it now
	var binds: Dictionary = {}
	var hidden: Dictionary = {}
	for m in root.find_children("*", "MeshInstance3D", true, false):
		var mi := m as MeshInstance3D
		if mi.skeleton.is_empty():
			continue
		var sk := mi.get_node_or_null(mi.skeleton) as Skeleton3D
		if sk == null:
			continue
		var n := mi.skin.get_bind_count() if mi.skin != null else sk.get_bone_count()
		var id := sk.get_instance_id()
		binds[id] = int(binds.get(id, 0)) + n
		if not mi.is_visible_in_tree():
			hidden[id] = int(hidden.get(id, 0)) + n
	for s in root.find_children("*", "Skeleton3D", true, false):
		var sk := s as Skeleton3D
		var id := sk.get_instance_id()
		var mods := 0
		for c in sk.get_children():
			if c is SkeletonModifier3D and (c as SkeletonModifier3D).active:
				mods += 1
		if _seen.has(id):
			var e: Array = _seen[id]
			e[1] = int(binds.get(id, 0))
			e[2] = int(hidden.get(id, 0))
			e[3] = mods
			continue
		var key := _owner_key(sk)
		_seen[id] = [key, int(binds.get(id, 0)), int(hidden.get(id, 0)), mods]
		sk.skeleton_updated.connect(_on_updated.bind(id))
		sk.tree_exited.connect(func() -> void: _seen.erase(id), CONNECT_ONE_SHOT)

func _owner_key(sk: Node) -> String:
	var n: Node = sk
	while n != null:
		var sc: Script = n.get_script()
		if sc != null and n != sk:
			return sc.resource_path.get_file().get_basename()
		n = n.get_parent()
	return "?"

func _on_updated(id: int) -> void:
	var e = _seen.get(id)
	if e == null:
		return
	for d in [_upd, by_owner]:
		var u: Array = d.get_or_add(e[0], [0, 0, 0])
		u[0] += 1
		u[1] += int(e[1])
		u[2] += int(e[2])
	total_updates += 1
	total_commands += int(e[1])
