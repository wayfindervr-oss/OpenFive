class_name CheatAmmo
extends RefCounted
## The player's shots and punches under the ammo cheats (scripts set them every frame: PlayerAbilities):
##   SET_EXPLOSIVE_AMMO_THIS_FRAME   a bullet explodes where it lands: EXPLOSIVE_TAG (explosion.ymt's EXP_TAG_BULLET,
##                                   the game's bullet-sized explosion; which tag the game's code uses is not public:
##                                   INFERRED)
##   SET_FIRE_AMMO_THIS_FRAME        a bullet starts a fire where it lands (a ped hit is set alight by standing in it:
##                                   CombatFire); one small fire, FIRE_AMMO (INFERRED: the game's fire ammo is code)
##   SET_EXPLOSIVE_MELEE_THIS_FRAME  a punch or melee hit explodes at the hit: EXPLOSIVE_TAG
## The explosion's data is the game's (gamedata/weapons/weapons.json explosions, converter/weapons.py CHEAT_EXPLOSIONS).

const EXPLOSIVE_TAG := "EXP_TAG_BULLET"
## the fire one burning bullet leaves (CombatFire.start_from's record shape; INFERRED: 5-10 s, small)
const FIRE_AMMO := {"endRadius": 0.0, "vfx": {"fires": {"number": [1, 1], "range": [0.0, 0.0], "burn_time": [0.25, 0.5],
	"burn_strength": [0.5, 0.7], "peak_time": [0.3, 0.5], "fuel_level": 1.0, "fuel_burn_rate": 0.5}}}

## A shot's result (CombatHits.shoot: "position" where it landed).
static func shot(from: Node3D, hit: Dictionary) -> void:
	if not hit.has("position") or from == null or not from.is_inside_tree():
		return
	var pos: Vector3 = hit["position"]
	if PlayerAbilities.explosive_ammo():
		CombatExplosion.explode(from, EXPLOSIVE_TAG, pos)
	elif PlayerAbilities.fire_ammo():
		CombatFire.of(from).start_from(FIRE_AMMO, pos)

## A melee strike landed at `at`.
static func melee(from: Node3D, at: Vector3) -> void:
	if PlayerAbilities.explosive_melee() and from != null and from.is_inside_tree():
		CombatExplosion.explode(from, EXPLOSIVE_TAG, at)
