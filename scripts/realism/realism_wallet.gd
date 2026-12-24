class_name RealismWallet
extends RefCounted
## The money the Realism: Fuel mode spends, in this order:
##  1. the story: the current character's SP<n>_TOTAL_CASH stat in the script host (when the scripts run and
##     the stat is set: ScriptHost.player_stats() reads the same key);
##  2. PlayerWeapons.cash when it is tracked (`--cash=N`; the Ammu-Nation purchases use it);
##  3. otherwise a free-roam wallet of our own (user://questcity_realism.cfg), FREE_ROAM_START to begin with
##     (INFERRED: no game value; part of the optional mode).

const CFG := "user://questcity_realism.cfg"
const FREE_ROAM_START := 5000
static var CFG_OVERRIDE := ""
static var _free := -1

static func _cfg_path() -> String:
	return CFG_OVERRIDE if not CFG_OVERRIDE.is_empty() else CFG

static func _host(tree: SceneTree) -> Node:
	if tree == null:
		return null
	var h := tree.root.find_child("ScriptHost", true, false)
	return h if h != null and "stats" in h and h.has_method("player_stats") else null

## [source, key]: "story" with the stat key, "weapons" with the node, or "free".
static func _source(tree: SceneTree) -> Array:
	var h := _host(tree)
	if h != null:
		var sp := {"player_zero": 0, "player_one": 1, "player_two": 2}.get(str(h.get("player_model")), 0) as int
		var key := YscVm.wrap32(YscVm.joaat("SP%d_TOTAL_CASH" % sp))
		var st: Dictionary = h.get("stats")
		if st.has(key):
			return ["story", st, key]
		if st.has(key & 0xFFFFFFFF):
			return ["story", st, key & 0xFFFFFFFF]
	if tree != null:
		for w in tree.get_nodes_in_group("qc_player_weapons"):
			if "cash" in w and int(w.get("cash")) >= 0:
				return ["weapons", w, null]
	return ["free", null, null]

static func cash(tree: SceneTree) -> int:
	var s := _source(tree)
	match s[0]:
		"story":
			return int((s[1] as Dictionary)[s[2]])
		"weapons":
			return int((s[1] as Object).get("cash"))
	return _free_cash()

static func source_name(tree: SceneTree) -> String:
	return str(_source(tree)[0])

## Takes `amount` dollars; false (nothing taken) when there is not enough.
static func spend(tree: SceneTree, amount: int) -> bool:
	if amount <= 0:
		return true
	var s := _source(tree)
	var have := cash(tree)
	if have < amount:
		return false
	match s[0]:
		"story":
			(s[1] as Dictionary)[s[2]] = have - amount
		"weapons":
			(s[1] as Object).set("cash", have - amount)
		_:
			_free = have - amount
			var c := ConfigFile.new()
			c.load(_cfg_path())
			c.set_value("wallet", "cash", _free)
			c.save(_cfg_path())
	return true

static func _free_cash() -> int:
	if _free < 0:
		var c := ConfigFile.new()
		_free = int(c.get_value("wallet", "cash", FREE_ROAM_START)) if c.load(_cfg_path()) == OK else FREE_ROAM_START
	return _free

## Tests: forget the cached free-roam wallet.
static func reset_cache() -> void:
	_free = -1
