class_name WeaponData
extends RefCounted
## The game's weapon data as exported by converter/weapons.py (gamedata/weapons/weapons.json): one
## dictionary per weapon (the CWeaponInfo fields the engine uses: clip_size, damage, time_between_shots,
## accuracy_spread, recoil_*, range, damage_falloff, fx names, the model's named bones ...).

const PATH := "res://gamedata/weapons/weapons.json"
static var _doc: Dictionary = {}

static func _ensure() -> void:
	if not _doc.is_empty() or not FileAccess.file_exists(PATH):
		return
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
	if d is Dictionary:
		_doc = d
		_merge_deltas()

## The weapon deltas (WeaponDeltas: the revolver round's DLC weapons): their weapons and components added to the
## main data (never replacing one), their DLC shop items kept as "shop_delta" (AmmuNation).
static func _merge_deltas() -> void:
	if not _doc.has("weapons"):
		return
	for p in WeaponDeltas.files("weapons_delta_"):
		var dd := WeaponDeltas.read(p)
		var n := WeaponDeltas.merge_new(_doc["weapons"], dd.get("weapons", {}))
		if not _doc.has("components"):
			_doc["components"] = {}
		WeaponDeltas.merge_new(_doc["components"], dd.get("components", {}))
		if not _doc.has("shop_delta"):
			_doc["shop_delta"] = {}
		WeaponDeltas.merge_new(_doc["shop_delta"], dd.get("shop", {}))
		# the delta's own text (GfxText falls back to it: Engine meta, no class link to the UI)
		var tx: Dictionary = Engine.get_meta(&"qc_text_extra", {})
		WeaponDeltas.merge_new(tx, dd.get("text", {}))
		Engine.set_meta(&"qc_text_extra", tx)
		print("[weapons] delta %s: %d weapons" % [p.get_file(), n])

## The DLC shop items of the deltas (shop_weapon.meta: weapon -> {price, ammo_price, lock, components}).
static func shop_delta() -> Dictionary:
	_ensure()
	return _doc.get("shop_delta", {})

static func exists(name: String) -> bool:
	_ensure()
	return _doc.get("weapons", {}).has(name)

static func get_info(name: String) -> Dictionary:
	_ensure()
	return _doc.get("weapons", {}).get(name, {})

static func names() -> Array:
	_ensure()
	return _doc.get("weapons", {}).keys()

## A model bone (Godot axes, the weapon model's frame): {"pos": Vector3, "fwd": Vector3}; {} when absent.
static func bone(info: Dictionary, bone_name: String) -> Dictionary:
	var b: Dictionary = info.get("bones", {}).get(bone_name, {})
	if b.is_empty():
		return {}
	var p: Array = b["pos"]
	var f: Array = b["fwd"]
	return {"pos": Vector3(p[0], p[1], p[2]), "fwd": Vector3(f[0], f[1], f[2])}

## A model bone's frame (model space, Godot axes: columns its x, fwd (y) and z), null when the bone or its axes are absent.
static func bone_basis(info: Dictionary, bone_name: String) -> Variant:
	var b: Dictionary = info.get("bones", {}).get(bone_name, {})
	if not (b.has("x") and b.has("fwd") and b.has("z")):
		return null
	return Basis(Vector3(b["x"][0], b["x"][1], b["x"][2]), Vector3(b["fwd"][0], b["fwd"][1], b["fwd"][2]),
		Vector3(b["z"][0], b["z"][1], b["z"][2])).orthonormalized()

## The Godot transform to start an effect with on a weapon bone (PtfxManager.start's `at`): the effect's frame is
## the bone's (the game plays FlashFx on Gun_Muzzle, ShellFx on Gun_VFX_Eject: their +X runs along the barrel,
## resp. out of the ejection port). PtfxInstance reads `at`'s +X / -Z / +Y as the effect's GTA +X / +Y / +Z, so the
## basis is (bone x, bone z, -bone y) in the world. `model_xf`: the weapon model's global transform; `at_pos`
## (model space) replaces the bone's position (a suppressor's muzzle). {} bone: identity frame at the origin.
static func fx_xform(model_xf: Transform3D, info: Dictionary, bone_name: String, at_pos: Variant = null) -> Transform3D:
	var b: Dictionary = info.get("bones", {}).get(bone_name, {})
	var bx := Vector3.RIGHT
	var by := Vector3.UP
	var bz := Vector3.BACK
	var p := Vector3.ZERO
	if not b.is_empty():
		p = Vector3(b["pos"][0], b["pos"][1], b["pos"][2])
		by = Vector3(b["fwd"][0], b["fwd"][1], b["fwd"][2])
		if b.has("x") and b.has("z"):
			bx = Vector3(b["x"][0], b["x"][1], b["x"][2])
			bz = Vector3(b["z"][0], b["z"][1], b["z"][2])
	if at_pos is Vector3:
		p = at_pos
	var m := model_xf.basis.orthonormalized()
	return Transform3D(Basis(m * bx, m * bz, -(m * by)).orthonormalized(), model_xf * p)

## A clip size the game marks with a sentinel (the stun gun's 2104529083): no reload.
static func clip_size(info: Dictionary) -> int:
	var c := int(info.get("clip_size", 0))
	return 0 if c > 100000 else c

## A weaponcomponents.meta record (its fields as in the data, plus glb / bones / bb when it has a model).
static func component(name: String) -> Dictionary:
	_ensure()
	return _doc.get("components", {}).get(name, {})

## The firearms the player can hold, in the weapon wheel's group order: instant / delayed hit weapons with a
## model and a clip (excludes melee, thrown, projectile launchers and the stun gun's sentinel clip).
const FIREARM_GROUPS := ["GROUP_PISTOL", "GROUP_SMG", "GROUP_RIFLE", "GROUP_MG", "GROUP_SHOTGUN", "GROUP_SNIPER", "GROUP_HEAVY"]
static func firearms() -> Array:
	_ensure()
	var out: Array = []
	for g in FIREARM_GROUPS:
		for n in names():
			var i := get_info(n)
			if i.get("group", "") == g and i.has("glb") and clip_size(i) > 0 \
					and i.get("fire_type", "") in ["INSTANT_HIT", "DELAYED_HIT"]:
				out.append(n)
	return out

## The game's reload length (s): the first-person reload_aim clip at AnimReloadRate; -1 without one.
static func reload_seconds(info: Dictionary) -> float:
	var rc: Variant = info.get("reload_clip")
	if rc is Dictionary and float(rc.get("duration", 0.0)) > 0.0:
		return float(rc["duration"]) / maxf(0.1, float(info.get("anim_reload_rate", 1.0)))
	return -1.0

## The weapon wheel's eight segments by the data's WheelSlot, as the movie's slot index (hud.gfx HUD_WEAPON_WHEEL
## places slot 0 at the top and runs clockwise: s0 (0, -170) ... s7 (-116, -112)). The enum order is INFERRED:
## the game's wheel shows pistols at the top, melee at the bottom, heavy weapons on the left (bar captures decide).
const WHEEL_SLOTS := ["WHEEL_PISTOL", "WHEEL_SMG", "WHEEL_RIFLE", "WHEEL_SNIPER", "WHEEL_UNARMED_MELEE",
	"WHEEL_SHOTGUN", "WHEEL_HEAVY", "WHEEL_THROWABLE_SPECIAL"]
const UNARMED := "WEAPON_UNARMED"

## The wheel segment (0..7) of a weapon; unarmed is in the melee segment; -1 when the data has none.
static func wheel_index(name: String) -> int:
	if name == UNARMED:
		return WHEEL_SLOTS.find("WHEEL_UNARMED_MELEE")
	return WHEEL_SLOTS.find(str(get_info(name).get("wheel_slot", "")))

## A weapon's place in weapons.meta SlotNavigateOrder (the on-foot list: the order the game pages through a
## segment's weapons); weapons outside it sort last.
static func navigate_rank(name: String) -> int:
	_ensure()
	var lists: Array = _doc.get("slot_navigate_order", [])
	var slot := "SLOT_UNARMED" if name == UNARMED else str(get_info(name).get("slot", ""))
	var r: int = (lists[0] as Array).find(slot) if not lists.is_empty() else -1
	return r if r >= 0 else 9999

## The weapon's hash as the game's scripts and movies use it (joaat of the name, signed 32-bit: hud.gfx's
## WeaponsLUT holds WEAPON_PISTOL = 453432689, WEAPON_UNARMED = -1569615261).
static func weapon_hash(name: String) -> int:
	var h := PopData.joaat(name)
	return h - 0x100000000 if h >= 0x80000000 else h

## The weapon's display name from the game's text (HumanNameHash, e.g. WT_PIST); unarmed: WT_UNARMED.
static func display_name(name: String) -> String:
	var label := "WT_UNARMED" if name == UNARMED else str(get_info(name).get("human_name", ""))
	return GfxText.raw(label) if label != "" else ""

## The thrown weapons the player can carry (grenades, sticky bombs, smoke grenades, molotovs): a model and a
## CAmmoThrownInfo projectile (converter/weapons.py "thrown").
static func thrown() -> Array:
	_ensure()
	var out: Array = []
	for n in names():
		var i := get_info(n)
		if i.get("group", "") == "GROUP_THROWN" and i.has("glb") and not (i.get("thrown", {}) as Dictionary).is_empty():
			out.append(n)
	return out

## The melee weapons the player can carry (GROUP_MELEE with a model).
static func melee() -> Array:
	_ensure()
	var out: Array = []
	for n in names():
		var i := get_info(n)
		if i.get("group", "") == "GROUP_MELEE" and i.has("glb"):
			out.append(n)
	return out

static func is_thrown(info: Dictionary) -> bool:
	return not (info.get("thrown", {}) as Dictionary).is_empty()

## An explosion tag's data (explosion.ymt fields + its explosionfx.dat row under "vfx"); {} when not exported.
static func explosion(tag: String) -> Dictionary:
	_ensure()
	var e: Dictionary = _doc.get("explosions", {}).get(tag, {})
	if e.is_empty():
		# vehicle weapons round (11-07): the armed vehicles' explosions (TANKSHELL, PLANE_ROCKET ...): vehicle_weapons.json
		e = (VehicleWeapons.data().get("explosions", {}) as Dictionary).get(tag, {})
	return e
