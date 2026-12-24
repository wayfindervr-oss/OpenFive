extends RefCounted
## Drive-bys (combat round 10-27: "the user wants to aim a gun while driving, as in GTA V"), from the vehicle layouts
## (converter/driveby_data.py -> gamedata/weapons/driveby.json: vehiclelayouts.meta DrivebyWeaponGroups,
## VehicleDriveByAnimInfos, VehicleDriveByInfos and each layout seat's DriveByInfo; the model's layout from
## gamedata/ai/seat_clips.json).
##   which weapons   the seat's drive-by info lists anim infos, each for one CDrivebyWeaponGroup: its WeaponGroupNames
##                   (GROUP_PISTOL ...) and WeaponTypeNames (WEAPON_MICROSMG ...). A car's driver
##                   (DRIVEBY_STANDARD_FRONT_LEFT): DRIVEBY_DEFAULT_ONE_HANDED (the pistols, the stun gun, the micro
##                   SMG, the machine pistol, the mini SMG); a sport bike's rider (DRIVEBY_BIKE_SPORT):
##                   DRIVEBY_BIKE_ONE_HANDED (adds the sawn-off, the compact rifle ...); unarmed / throw groups are
##                   not guns. A seat without a drive-by info (a bus driver, a plane) allows none.
##   where           FirstPersonMin / MaxAimSweepHeadingAngleDegs (the player is in first person): the barrel's heading
##                   from the vehicle's forward (deg, + to the left: INFERRED sign) must lie between them to fire
##                   (the standard seats: -180..180, everywhere).
## Used by PlayerWeapons (the player, the driver's seat) and open to the peds (PoliceDispatch / PedCombat).

const PATH := "res://gamedata/weapons/driveby.json"
static var _doc: Dictionary = {}

static func exists() -> bool:
	return FileAccess.file_exists(PATH)

static func doc() -> Dictionary:
	if _doc.is_empty() and exists():
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
		if d is Dictionary:
			_doc = d
	return _doc

## The drive-by info name of a vehicle model's seat ("" none).
static func seat_info(model: String, seat := 0) -> String:
	var lay := str((doc().get("models", {}) as Dictionary).get(model.to_lower(), ""))
	var seats: Array = (doc().get("layouts", {}) as Dictionary).get(lay, [])
	return str(seats[seat]) if seat >= 0 and seat < seats.size() else ""

static func info(name: String) -> Dictionary:
	return (doc().get("infos", {}) as Dictionary).get(name, {})

## Whether the drive-by info allows `weapon` (a gun of one of its anim infos' weapon groups).
static func allows(info_name: String, weapon: String) -> bool:
	if info_name == "" or weapon == "" or weapon == WeaponData.UNARMED:
		return false
	var wi := WeaponData.get_info(weapon)
	if not "Gun" in wi.get("flags", []):
		return false
	var group := str(wi.get("group", ""))
	for an in info(info_name).get("anim_infos", []):
		var ai: Dictionary = (doc().get("anim_infos", {}) as Dictionary).get(str(an), {})
		var g: Dictionary = (doc().get("weapon_groups", {}) as Dictionary).get(str(ai.get("group", "")), {})
		if weapon in g.get("weapons", []) or group in g.get("groups", []):
			return true
	return false

## The first of `carried` the seat allows, preferring `current`; "" when none.
static func pick(info_name: String, carried: Array, current := "") -> String:
	if allows(info_name, current):
		return current
	for w in carried:
		if allows(info_name, str(w)):
			return str(w)
	return ""

## The seat's first-person aim sweep (deg): [min, max].
static func sweep(info_name: String) -> Vector2:
	var d := info(info_name)
	return Vector2(float(d.get("FirstPersonMinAimSweepHeadingAngleDegs", -180.0)), float(d.get("FirstPersonMaxAimSweepHeadingAngleDegs", 180.0)))

## Whether a barrel along `dir` (world) may fire from a vehicle with basis `vb` (forward -Z): its heading from the
## vehicle's forward within the seat's sweep.
static func in_sweep(info_name: String, vb: Basis, dir: Vector3) -> bool:
	var l := vb.inverse() * dir
	var h := rad_to_deg(atan2(-l.x, -l.z))   # (+ left)
	var s := sweep(info_name)
	return h >= s.x - 0.001 and h <= s.y + 0.001
