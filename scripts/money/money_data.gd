extends RefCounted
## The game's pickup and money data (converter/money_data.py -> gamedata/weapons/money.json, the weapons pack):
## pickups.meta's CPickupData by name (model, collection radii, glow, flags, actions, rewards), the action audio
## (ACTION_AUDIO_* -> HUD_CUSTOM_PICK_UP_*_MASTER), the money pickups, the ped models whose personality has
## ShouldRewardMoneyOnDeath false, and the pick-up sounds' dat54 graph.

const PATH := "res://gamedata/weapons/money.json"

static var _doc: Dictionary = {}
static var _loaded := false
static var _by_hash: Dictionary = {}   ## joaat(name) (unsigned) -> pickup name
static var _no_money: Dictionary = {}

static func doc() -> Dictionary:
	if not _loaded:
		_loaded = true
		if FileAccess.file_exists(PATH):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
			if d is Dictionary:
				_doc = d
		_index()
	return _doc

static func _index() -> void:
	_by_hash.clear()
	_no_money.clear()
	for n in _doc.get("pickups", {}):
		_by_hash[_joaat(str(n))] = str(n)
	for m in _doc.get("no_money_models", []):
		_no_money[str(m)] = true

static func available() -> bool:
	return not doc().is_empty()

## A pickup type's record (pickups.meta), {} when unknown.
static func pickup(name: String) -> Dictionary:
	return doc().get("pickups", {}).get(name, {})

## The pickup name for a script's pickup hash (CREATE_PICKUP's first argument), "" when unknown.
static func pickup_name(h: int) -> String:
	doc()
	return str(_by_hash.get(h & 0xFFFFFFFF, ""))

## What a pickup type's rewards give (pickups.meta CPickupRewardWeapon / CPickupRewardAmmo, money.json reward_items:
## converter/money_data.py, missions round 31): [{type, weapon, equip}, {type, ammo, amount} ...] in the type's order.
static func reward_items(name: String) -> Array:
	var items: Dictionary = doc().get("reward_items", {})
	var out := []
	for r in pickup(name).get("rewards", []):
		if items.has(str(r)):
			out.append(items[str(r)])
	return out

static func is_money(name: String) -> bool:
	return (doc().get("money_pickups", []) as Array).has(name)

## Whether a ped model's personality rewards money on death (pedpersonality ShouldRewardMoneyOnDeath). Unknown
## models (not in peds.ymt) take the default personality's: true.
static func rewards_money(model: String) -> bool:
	doc()
	return not _no_money.has(model.to_lower())

## The sound (dat54 key) a pickup's on-foot (or in-car) actions play: its ACTION_AUDIO_* item's AudioRef.
static func pickup_sound(name: String, in_car := false) -> String:
	var p := pickup(name)
	var audio: Dictionary = doc().get("audio", {})
	var names: Dictionary = doc().get("sounds", {}).get("names", {})
	for a in p.get("in_car" if in_car else "on_foot", []):
		var ref := str(audio.get(str(a), ""))
		if ref != "" and names.has(ref):
			return str(names[ref])
	return ""

static func sound_graph() -> Dictionary:
	return doc().get("sounds", {}).get("graph", {})

static func _joaat(t: String) -> int:
	var h := 0
	for b in t.to_lower().to_utf8_buffer():
		h = (h + b) & 0xFFFFFFFF
		h = (h + (h << 10)) & 0xFFFFFFFF
		h ^= h >> 6
	h = (h + (h << 3)) & 0xFFFFFFFF
	h ^= h >> 11
	h = (h + (h << 15)) & 0xFFFFFFFF
	return h

## (tests) replaces the data
static func set_doc(d: Dictionary) -> void:
	_doc = d
	_loaded = true
	_index()
