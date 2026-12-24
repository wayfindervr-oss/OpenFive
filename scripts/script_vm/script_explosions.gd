extends RefCounted
## Missions round 28: the explosions the scripts' explosion queries see (IS_EXPLOSION_IN_SPHERE, IS_EXPLOSION_IN_AREA,
## IS_EXPLOSION_IN_ANGLED_AREA): each CombatExplosion.explode call (tag, place, game time), kept while it is fresh
## (LIVE_MS; a looped one, e.g. smoke or BZ gas, for its looped time). The type is the game's explosion tag number
## (eExplosionTag, by the explosion.ymt tag name: TAGS); -1 asks for any type.

const LIVE_MS := 1000          ## INFERRED: how long a plain explosion stays queryable (a few frames in the game)
const LOOPED_MS := 25000       ## a looped explosion (the smoke grenade's / BZ gas's 25 s, FixedAfterExplosion)

## eExplosionTag (public script headers' order), by explosion.ymt's tag names
const TAGS := ["GRENADE", "GRENADELAUNCHER", "STICKYBOMB", "MOLOTOV", "ROCKET", "TANKSHELL", "HI_OCTANE", "CAR", "PLANE",
	"PETROL_PUMP", "BIKE", "DIR_STEAM", "DIR_FLAME", "DIR_WATER_HYDRANT", "DIR_GAS_CANISTER", "BOAT", "SHIP_DESTROY",
	"TRUCK", "BULLET", "SMOKEGRENADELAUNCHER", "SMOKEGRENADE", "BZGAS", "FLARE", "GAS_CANISTER", "EXTINGUISHER",
	"PROGRAMMABLEAR", "TRAIN", "BARREL", "PROPANE", "BLIMP", "DIR_FLAME_EXPLODE", "TANKER", "PLANE_ROCKET",
	"VEHICLE_BULLET", "GAS_TANK", "BIRD_CRAP"]

static var _items: Array = []   ## [type, GTA Vector3, until ms]
static var clock_ms := -1       ## a timer to stamp the entries with (tests set it); -1: OS ticks

static func _now() -> int:
	return clock_ms if clock_ms >= 0 else Time.get_ticks_msec()

static func type_of(tag: String) -> int:
	var t := tag.to_upper().trim_prefix("EXP_TAG_")
	return TAGS.find(t)

static func record(tag: String, gta_pos: Vector3, looped := false) -> void:
	add(type_of(tag), gta_pos, LOOPED_MS if looped else LIVE_MS)

static func add(type_id: int, gta_pos: Vector3, live_ms: int = LIVE_MS) -> void:
	_items.append([type_id, gta_pos, _now() + live_ms])

static func clear() -> void:
	_items.clear()

static func _live() -> Array:
	var now := _now()
	_items = _items.filter(func(e): return int(e[2]) >= now)
	return _items

static func _ok(e: Array, type_id: int) -> bool:
	return type_id < 0 or int(e[0]) == type_id

static func in_sphere(type_id: int, at: Vector3, r: float) -> bool:
	for e in _live():
		if _ok(e, type_id) and (e[1] as Vector3).distance_to(at) <= r:
			return true
	return false

static func in_box(type_id: int, a: Vector3, b: Vector3) -> bool:
	var lo := Vector3(minf(a.x, b.x), minf(a.y, b.y), minf(a.z, b.z))
	var hi := Vector3(maxf(a.x, b.x), maxf(a.y, b.y), maxf(a.z, b.z))
	for e in _live():
		var p: Vector3 = e[1]
		if _ok(e, type_id) and p.x >= lo.x and p.y >= lo.y and p.z >= lo.z and p.x <= hi.x and p.y <= hi.y and p.z <= hi.z:
			return true
	return false

static func in_angled(type_id: int, a: Vector3, b: Vector3, w: float) -> bool:
	for e in _live():
		if _ok(e, type_id) and preload("res://scripts/script_vm/script_projectiles.gd").point_in_angled(e[1], a, b, w):
			return true
	return false
