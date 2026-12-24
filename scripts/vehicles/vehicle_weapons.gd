class_name VehicleWeapons
extends Node
## Vehicle weapons round (11-07, playtest: "how do I fire the missiles"; FORMATS "Vehicle weapons and the siren
## toggle (11-07)"). An armed vehicle's own weapons for the seat that holds them, from the game's data:
## * which weapons and seats: handling.meta CVehicleWeaponHandlingData (uWeaponHash, WeaponSeats; the turret's
##   fTurretSpeed / pitch limits), carried by the vehicle exports and gathered with each weapon's CWeaponInfo
##   (weapons.meta VEHICLE_WEAPON_*) and its ammo (CAmmoProjectileInfo / CAmmoRocketInfo) into
##   gamedata/weapons/vehicle_weapons.json (converter/weapons.py vehicles);
## * where they fire from: the vehicle's weapon_<slot + 1>a / b bones (the GTA vehicle skeletons' muzzle bones),
##   alternating when both exist (AlternateWaitTime); a turret's turret_1base / turret_1barrel bones turn and pitch
##   towards the player's view (the Rhino) at fTurretSpeed (rad/s x TURRET_RATE_K: INFERRED), within its pitch limits
##   (read as sines: INFERRED); fixed weapons fire along the vehicle's nose;
## * how: INSTANT_HIT weapons as the hand guns (CombatHits.shoot: damage, range, fall-off, forces), each shot
##   scattered within BulletDirectionOffsetInDegrees, an Explosion tag at the hit when the weapon has one (the
##   Lazer's cannon); PROJECTILE weapons launch a VehicleRocket (scripts/vehicles/vehicle_rocket.gd); every shot
##   plays the weapon's FlashFx at the muzzle and its audio item (WeaponAudio);
## * homing: a rocket with homing data (TimeBeforeHoming) takes the vehicle nearest the aim within the weapon's
##   LockOnRange and LOCK_CONE_DEG at launch (INFERRED: the game locks on over time with a reticle; no HUD here).
## Inputs (VehicleDriver._weapon_inputs; FORMATS: VR differences): fire = right B held, next weapon = right stick
## click; desktop: left mouse / X. QC_OLD_VEH_WEAPONS=1: none (B toggles the drive-by gun as before).

const DOC := "res://gamedata/weapons/vehicle_weapons.json"
const FIRE_TYPES := ["INSTANT_HIT", "PROJECTILE"]
const TURRET_RATE_K := 0.2      ## rad/s per unit of fTurretSpeed (INFERRED: the Rhino's 5.0 -> 1 rad/s)
const LOCK_CONE_DEG := 20.0     ## half angle of the homing lock at launch (INFERRED)

static var _doc: Variant = null

static func enabled() -> bool:
	return OS.get_environment("QC_OLD_VEH_WEAPONS") not in ["1"]

static func data() -> Dictionary:
	if _doc == null:
		_doc = {}
		if FileAccess.file_exists(DOC):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(DOC))
			if d is Dictionary:
				_doc = d
	return _doc

## The weapons a model's seat fires (fire types the runtime handles): [{slot, name, rec}], in slot order.
static func usable(model: String, seat := 0) -> Array:
	var out: Array = []
	var weapons: Dictionary = data().get("weapons", {})
	for row in (data().get("vehicles", {}) as Dictionary).get(model.to_lower(), []):
		if not (row is Dictionary) or not row.has("weapon") or int(row.get("seat", 0)) != seat:
			continue
		var rec: Dictionary = weapons.get(str(row["weapon"]), {})
		if rec.is_empty() or str(rec.get("fire_type", "")) not in FIRE_TYPES:
			continue
		out.append({"slot": int(row["slot"]), "name": str(row["weapon"]), "rec": rec})
	return out

static func turret(model: String) -> Dictionary:
	for row in (data().get("vehicles", {}) as Dictionary).get(model.to_lower(), []):
		if row is Dictionary and row.has("turret"):
			return row["turret"]
	return {}

## The interval between two shots of a weapon with `muzzles` muzzle bones (s).
static func shot_interval(rec: Dictionary, muzzles: int) -> float:
	var alt := float(rec.get("alternate_wait", -1.0))
	if muzzles > 1 and alt > 0.0:
		return alt
	return maxf(float(rec.get("time_between_shots", 0.1)), 0.01)

## The fire input's edge: true once per press (the weapon cycle's button).
static func pressed_edge(now: bool, was: bool) -> bool:
	return now and not was

var vehicle: GtaVehicle
var player: Node3D
var weapons: Array = []
var current := 0
var firing := false
var shots := 0                 ## (tests) shots fired so far
var last_hit: Dictionary = {}  ## (tests) the last instant hit
var _t := 0.0
var _next := 0.0
var _alt := 0
var _turret := {}
var _yaw := 0.0
var _pitch := 0.0
var _rng := RandomNumberGenerator.new()

## A weapons node for the player's seat in `v` (child of the vehicle), or null when the seat holds none.
static func attach(v: GtaVehicle, who: Node3D, seat := 0) -> VehicleWeapons:
	if not enabled() or v == null or v.model == null:
		return null
	var list := usable(v.model_name, seat)
	if list.is_empty():
		return null
	var vw := VehicleWeapons.new()
	vw.name = "VehicleWeapons"
	vw.vehicle = v
	vw.player = who
	vw.weapons = list
	vw._turret = turret(v.model_name) if v.model.bone_index("turret_1base") >= 0 else {}
	v.add_child(vw)
	return vw

func weapon_name() -> String:
	return str(weapons[current]["name"]) if not weapons.is_empty() else ""

func cycle() -> void:
	if weapons.size() > 1:
		current = (current + 1) % weapons.size()
		_next = _t   # (the new weapon is ready at once)

func _physics_process(dt: float) -> void:
	if vehicle == null or not is_instance_valid(vehicle) or vehicle.wrecked():
		return
	_t += dt
	if not _turret.is_empty():
		_aim_turret(dt)
	if not firing or weapons.is_empty():
		return
	var rec: Dictionary = weapons[current]["rec"]
	var mz := _muzzles(int(weapons[current]["slot"]))
	var n := 0
	while _t >= _next and n < 4:
		_fire(rec, mz)
		_next = maxf(_next, _t - dt) + shot_interval(rec, mz.size())
		n += 1

## The slot's muzzle bones in the model (weapon_<slot + 1>a, b): their skeleton indices.
func _muzzles(slot: int) -> Array:
	var out: Array = []
	for s in ["a", "b"]:
		var i := vehicle.model.bone_index("weapon_%d%s" % [slot + 1, s])
		if i >= 0:
			out.append(i)
	return out

func _aim_dir() -> Vector3:
	if not _turret.is_empty():
		var b := vehicle.global_basis.orthonormalized()
		return (b * (Basis(Vector3.UP, _yaw) * Basis(Vector3.RIGHT, _pitch) * Vector3.FORWARD)).normalized()
	return (-vehicle.global_basis.z).normalized()

## The turret follows the player's view (its yaw and pitch in the vehicle's frame) at its turning rate.
func _aim_turret(dt: float) -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam == null:
		return
	var local := vehicle.global_basis.orthonormalized().inverse() * (-cam.global_basis.z)
	var want_yaw := atan2(-local.x, -local.z)
	var want_pitch := asin(clampf(local.y, -1.0, 1.0))
	var speeds: Array = _turret.get("fTurretSpeed", [1.0])
	var rate := float(speeds[0] if speeds.size() > 0 else 1.0) * TURRET_RATE_K * dt
	_yaw += clampf(wrapf(want_yaw - _yaw, -PI, PI), -rate, rate)
	var pmin := asin(clampf(float((_turret.get("fTurretPitchMin", [-0.1]) as Array)[0]), -1.0, 1.0))
	var pmax := asin(clampf(float((_turret.get("fTurretPitchMax", [0.5]) as Array)[0]), -1.0, 1.0))
	_pitch = clampf(_pitch + clampf(want_pitch - _pitch, -rate, rate), pmin, pmax)
	var sk := vehicle.model.skeleton
	_turn_bone(sk, vehicle.model.bone_index("turret_1base"), Vector3.UP, _yaw)
	_turn_bone(sk, vehicle.model.bone_index("turret_1barrel"), Vector3.RIGHT, _pitch)

## A bone's pose turned by `angle` about the model-space axis through its rest position.
static func _turn_bone(sk: Skeleton3D, i: int, axis_model: Vector3, angle: float) -> void:
	if sk == null or i < 0:
		return
	var rest_g := sk.get_bone_global_rest(i).basis.orthonormalized()
	var axis_b := (rest_g.inverse() * axis_model).normalized()
	var rest_l := sk.get_bone_rest(i).basis.orthonormalized()
	sk.set_bone_pose_rotation(i, (rest_l * Basis(axis_b, angle)).get_rotation_quaternion())

func _fire(rec: Dictionary, mz: Array) -> void:
	var sk := vehicle.model.skeleton
	var origin := vehicle.global_position
	if not mz.is_empty() and sk != null:
		var bi: int = mz[_alt % mz.size()]
		origin = sk.global_transform * sk.get_bone_global_pose(bi).origin
	_alt += 1
	var dir := _aim_dir()
	var off := deg_to_rad(float(rec.get("bullet_direction_offset", 0.0)))
	if off > 0.0:
		var side := dir.cross(Vector3.UP if absf(dir.y) < 0.95 else Vector3.RIGHT).normalized()
		var up := side.cross(dir).normalized()
		var a := _rng.randf() * TAU
		var r := sqrt(_rng.randf()) * tan(off)
		dir = (dir + (side * cos(a) + up * sin(a)) * r).normalized()
	shots += 1
	var fx := str((rec.get("fx", {}) as Dictionary).get("FlashFx", ""))
	if not fx.is_empty():
		PtfxManager.of(self).start("core", fx, fx_frame(origin, dir), float((rec.get("flash", {}) as Dictionary).get("scale", 1.0)))
	WeaponAudio.play_fire(vehicle, rec, origin, false, true)
	var exclude: Array = [vehicle.get_rid()]
	if player is CollisionObject3D:
		exclude.append((player as CollisionObject3D).get_rid())
	if str(rec.get("fire_type", "")) == "PROJECTILE":
		VehicleRocket.launch(vehicle, rec, origin, dir, _lock_target(rec, origin, dir), exclude)
		return
	last_hit = CombatHits.shoot(vehicle, origin, dir, rec, exclude)
	var tag := str(rec.get("explosion", ""))
	if not tag.is_empty() and str(last_hit.get("kind", "none")) != "none":
		CombatExplosion.explode(vehicle, tag, last_hit.get("position", origin + dir * float(last_hit.get("distance", 0.0))))

## The effect frame for a shot along `dir` (PtfxManager.start's `at`: +X the effect's GTA +X, along the shot).
static func fx_frame(origin: Vector3, dir: Vector3) -> Transform3D:
	var x := dir.normalized()
	var y := (Vector3.UP - x * x.dot(Vector3.UP))
	if y.length_squared() < 1e-4:
		y = Vector3.BACK
	y = y.normalized()
	return Transform3D(Basis(x, y, x.cross(y)), origin)

## The homing rocket's target: the vehicle nearest the aim line within the lock-on range and cone.
func _lock_target(rec: Dictionary, origin: Vector3, dir: Vector3) -> Node3D:
	var proj: Dictionary = rec.get("projectile", {})
	if float(proj.get("time_before_homing", -1.0)) < 0.0:
		return null
	var rng := float(rec.get("lock_on_range", 0.0))
	if rng <= 0.0:
		return null
	var best: Node3D = null
	var best_a := deg_to_rad(LOCK_CONE_DEG)
	for n in get_tree().get_nodes_in_group(GtaVehicle.GROUP):
		var o := n as Node3D
		if o == null or o == vehicle or not o.is_visible_in_tree():
			continue
		var to := o.global_position - origin
		var d := to.length()
		if d < 1.0 or d > rng:
			continue
		var a := dir.angle_to(to / d)
		if a < best_a:
			best_a = a
			best = o
	return best
