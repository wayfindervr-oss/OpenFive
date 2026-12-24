extends RefCounted
## Missions round 28: the projectiles the scripts' projectile queries see (IS_PROJECTILE_TYPE_WITHIN_DISTANCE,
## IS_PROJECTILE_TYPE_IN_ANGLED_AREA, GET_COORDS_OF_PROJECTILE_TYPE_WITHIN_DISTANCE, IS_PROJECTILE_IN_AREA): every
## thrown weapon in flight or lying (ThrownProjectile registers itself; the player is the only thrower of those), by its
## weapon's hash and its position, until it is freed. An entry may also be a plain {weapon, pos (GTA), by_player}
## dictionary (tests).

static var _items: Array = []   ## WeakRef to a ThrownProjectile, or a Dictionary

static func track(p: Object) -> void:
	_items.append(weakref(p))

static func add_entry(weapon_hash: int, gta_pos: Vector3, by_player := true) -> void:
	_items.append({"weapon": weapon_hash & 0xFFFFFFFF, "pos": gta_pos, "by_player": by_player})

static func clear() -> void:
	_items.clear()

## [weapon hash (u32), GTA position, by player] of each live projectile
static func live() -> Array:
	var out: Array = []
	var keep: Array = []
	for it in _items:
		if it is Dictionary:
			out.append([int(it["weapon"]), it["pos"], bool(it["by_player"])])
			keep.append(it)
			continue
		var o = (it as WeakRef).get_ref()
		if o == null or not is_instance_valid(o) or not (o is Node3D):
			continue
		keep.append(it)
		var gp: Vector3 = (o as Node3D).global_position if (o as Node3D).is_inside_tree() else (o as Node3D).position
		# (Godot -> GTA axes as NativesWorld.to_gta; no preload of it: ThrownProjectile loads this file)
		out.append([YscVm.joaat(String(o.get("weapon_name")).to_lower()) & 0xFFFFFFFF, Vector3(gp.x, -gp.z, gp.y), true])
	_items = keep
	return out

static func _type_ok(e: Array, weapon_hash: int, owned_by_player: bool) -> bool:
	return (weapon_hash == 0 or int(e[0]) == (weapon_hash & 0xFFFFFFFF)) and (not owned_by_player or bool(e[2]))

static func within(at: Vector3, weapon_hash: int, radius: float, owned_by_player: bool) -> bool:
	for e in live():
		if _type_ok(e, weapon_hash, owned_by_player) and (e[1] as Vector3).distance_to(at) <= radius:
			return true
	return false

static func nearest(at: Vector3, weapon_hash: int, radius: float) -> Vector3:
	var best := Vector3.INF
	for e in live():
		if _type_ok(e, weapon_hash, false) and (e[1] as Vector3).distance_to(at) <= radius and (best == Vector3.INF or (e[1] as Vector3).distance_to(at) < best.distance_to(at)):
			best = e[1]
	return best

## An angled area (the line a-b at its ends' heights, width w), as IS_ENTITY_IN_ANGLED_AREA
static func in_angled(a: Vector3, b: Vector3, w: float, weapon_hash: int, owned_by_player: bool) -> bool:
	for e in live():
		if _type_ok(e, weapon_hash, owned_by_player) and point_in_angled(e[1], a, b, w):
			return true
	return false

static func point_in_angled(p: Vector3, a: Vector3, b: Vector3, w: float) -> bool:
	if p.z < minf(a.z, b.z) or p.z > maxf(a.z, b.z):
		return false
	var d := Vector2(b.x - a.x, b.y - a.y)
	var l := d.length()
	if l < 1e-4:
		return Vector2(p.x - a.x, p.y - a.y).length() <= w * 0.5
	var u := d / l
	var r := Vector2(p.x - a.x, p.y - a.y)
	var along := r.dot(u)
	return along >= 0.0 and along <= l and absf(r.dot(Vector2(-u.y, u.x))) <= w * 0.5

static func in_box(a: Vector3, b: Vector3, owned_by_player: bool) -> bool:
	var lo := Vector3(minf(a.x, b.x), minf(a.y, b.y), minf(a.z, b.z))
	var hi := Vector3(maxf(a.x, b.x), maxf(a.y, b.y), maxf(a.z, b.z))
	for e in live():
		var p: Vector3 = e[1]
		if (not owned_by_player or bool(e[2])) and p.x >= lo.x and p.y >= lo.y and p.z >= lo.z and p.x <= hi.x and p.y <= hi.y and p.z <= hi.z:
			return true
	return false
