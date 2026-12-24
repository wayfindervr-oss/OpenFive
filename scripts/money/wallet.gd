extends RefCounted
## The current character's cash: the stat SP<n>_TOTAL_CASH (n = 0 Michael, 1 Franklin, 2 Trevor) in the ScriptHost's
## stats, which the game's scripts read and write (the shops' "cannot afford", their purchases) and save. Pickups
## add to it (pickups.meta REWARD_MONEY_VARIABLE: the pickup's amount). Without a ScriptHost (captures and benches in
## the old free roam) the cash is kept here per character, so the HUD and the pickups still work.

const SP_OF := {"player_zero": 0, "player_one": 1, "player_two": 2}

static var _fallback := {}     ## sp -> cash (no ScriptHost)
static var _host: WeakRef = null

## The ScriptHost of the running game (a node named "ScriptHost"), or null.
static func host_of(tree: SceneTree) -> Node:
	var h: Node = _host.get_ref() if _host != null else null
	if h != null and is_instance_valid(h) and h.is_inside_tree():
		return h
	if tree == null:
		return null
	# perf round 72 on High (2): with no ScriptHost (free roam without the scripts) the tree search ran every frame
	# from MoneyHud._process: ~0.9 ms of main thread on the desktop drive (the whole tree, ~5,000 nodes). A miss is
	# searched again at most every HOST_RETRY_MS.
	var now := Time.get_ticks_msec()
	if _host == null and _miss_ms >= 0 and now - _miss_ms < HOST_RETRY_MS:
		return null
	h = tree.root.find_child("ScriptHost", true, false)
	_host = weakref(h) if h != null else null
	_miss_ms = -1 if h != null else now
	return h

const HOST_RETRY_MS := 1000
static var _miss_ms := -1

## (tests, tools) the host to use
static func set_host(h: Node) -> void:
	_host = weakref(h) if h != null else null

static func sp_of(host: Node) -> int:
	if host == null:
		return 0
	return int(SP_OF.get(str(host.get("player_model")), 0))

static func cash_key(sp: int) -> int:
	return YscVm.wrap32(YscVm.joaat("SP%d_TOTAL_CASH" % sp))

static func cash(tree: SceneTree) -> int:
	var h := host_of(tree)
	if h == null:
		return int(_fallback.get(0, 0))
	var st: Dictionary = h.get("stats")
	var k := cash_key(sp_of(h))
	return int(st.get(k, st.get(k & 0xFFFFFFFF, 0)))

## Adds `amount` (negative spends) to the current character's cash; returns the new total.
static func add(tree: SceneTree, amount: int) -> int:
	var h := host_of(tree)
	if h == null:
		_fallback[0] = int(_fallback.get(0, 0)) + amount
		return int(_fallback[0])
	var st: Dictionary = h.get("stats")
	var k := cash_key(sp_of(h))
	if not st.has(k) and st.has(k & 0xFFFFFFFF):
		k = k & 0xFFFFFFFF
	st[k] = int(st.get(k, 0)) + amount
	_sync_cache(h, sp_of(h), int(st[k]))
	return int(st[k])

## The game's SP cash library keeps each character's cash in a cache, g62237[sp] (main 0xAB8BE credits and debits
## it, then 0xAC140 writes it to the SPn_TOTAL_CASH stat; it reloads the cache from the stats only while
## 0x5F9F81C08516558E answers TRUE, main 0x71AD5, which free roam answers FALSE: natives_cheats). A pickup credited to
## the stat alone was lost at the next script payout or purchase (the library wrote cache + amount over it), and a
## purchase debited a cache of 0 (main's property purchase found "not enough" and charged nothing). So the cache gets
## the same total (money round 2).
const CASH_CACHE := 62237 + 1   ## g62237[0] (the array's size slot first)

static func _sync_cache(h: Node, sp: int, total: int) -> void:
	var vm: Variant = h.get("vm")
	if vm == null or not h.has_method("thread_rows"):
		return
	for r in h.call("thread_rows"):
		vm.store_ptr(r[0], (YscVm.GLOBALS << YscVm.SHIFT) | ((CASH_CACHE + sp) * 8), total)
		return

static func reset_fallback() -> void:
	_fallback.clear()
