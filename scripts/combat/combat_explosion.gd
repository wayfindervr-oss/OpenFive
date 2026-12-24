class_name CombatExplosion
extends RefCounted
## Explosions (combat c) from the game's data: explosion.ymt per tag (damageAtCentre / damageAtEdge over
## endRadius, forceFactor) and explosionfx.dat (the ground and air effects), the tag's dat151 explosion sound
## (WeaponAudio.play_explosion).
##   effects   the row's FX_NAME / FX_2 / FX_3 within GROUND_PROBE of the ground (oriented on its normal), else
##             the FX_AIR set; at the row's SCALE
##   peds      inside endRadius: damage from damageAtCentre at the centre down to damageAtEdge at endRadius
##             (linear: INFERRED shape); the same health / death rules as bullets (CombatHits)
##   vehicles  a push away from the centre, forceFactor x VEHICLE_IMPULSE_K x (1 - d / r) m/s (FITTED scale)
##   fires     the row's FIRES columns (the molotov's burning ground): CombatFire
##   player    (glass round 11-03) the same damage through PlayerHealth: the player's own grenades kill them
##   occlusion bNoOcclusion false (every tag): peds and the player behind a wall are not reached (`occluded`)
##   glass     the doors' breakable panes in reach shatter (DoorSystem.glass_blast; WorldGlass)
## Not done (FORMATS "Open"): scorch decals, the camera shake (VR: none, forced), the player's knock-back (VR-forced),
## other objects, the map's own glass panes (not in any layer yet: WorldGlass).

const GROUND_PROBE := 1.5        ## m: an explosion this close above ground uses the ground effects (INFERRED)
const VEHICLE_IMPULSE_K := 0.05  ## m/s of velocity change per unit of forceFactor at the centre (FITTED: 3 m/s for a grenade)
const PED_CENTRE_Y := 0.9        ## m above a ped's feet: its centre for the distance (half the 1.75 m capsule)
const OCCLUSION_LIFT := 0.25     ## m: the occlusion ray leaves this far above the blast (a grenade rests on the floor)

## Explodes `tag` at `pos`. Returns the effect handles (a looped effect, e.g. smoke, is the caller's to stop).
static func explode(from: Node3D, tag: String, pos: Vector3, looped := false, exclude: Array = []) -> Array:
	var e := WeaponData.explosion(tag)
	var handles: Array = []
	if e.is_empty() or from == null or not from.is_inside_tree():
		return handles
	# (missions round 28: the scripts' explosion queries see it: ScriptExplosions, GTA axes)
	preload("res://scripts/script_vm/script_explosions.gd").record(tag, Vector3(pos.x, -pos.z, pos.y), looped)
	var vfx: Dictionary = e.get("vfx", {})
	var space := from.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(pos + Vector3.UP * 0.2, pos + Vector3.DOWN * GROUND_PROBE)
	q.exclude = exclude
	var hit := space.intersect_ray(q)
	var ground := not hit.is_empty()
	var names: Array = vfx.get("fx", []) if ground else vfx.get("air", [])
	var at := Transform3D(CombatHits._basis_y(hit["normal"] if ground else Vector3.UP), hit["position"] if ground else pos)
	var mgr := PtfxManager.of(from)
	# (stability round 12: each part a named section, for the device's spike lines)
	var tp := Time.get_ticks_usec()
	for n in names:
		var h := mgr.start("core", str(n), at, float(vfx.get("scale", 1.0)), looped)
		if h != 0:
			handles.append(h)
	tp = Population._probe("explosion.fx", tp)
	# combat round 5: the tag's fires (explosionfx.dat FIRES: the molotov's burning ground)
	if not (vfx.get("fires", {}) as Dictionary).is_empty():
		CombatFire.of(from).start_from(e, at.origin if ground else pos, exclude)
	tp = Population._probe("explosion.fires", tp)
	WeaponAudio.play_explosion(from, tag, pos)
	tp = Population._probe("explosion.audio", tp)
	_damage(from, e, pos)
	tp = Population._probe("explosion.damage", tp)
	if PedReactions.exists():
		PedReactions.of(from).explosion(pos)
	Wanted.report("CRIME_CAUSE_EXPLOSION", pos)
	Population._probe("explosion.react", tp)
	return handles

static func _damage(from: Node3D, e: Dictionary, pos: Vector3) -> void:
	var r := float(e.get("endRadius", 0.0))
	if r <= 0.0:
		return
	var c := float(e.get("damageAtCentre", 0.0))
	var edge := float(e.get("damageAtEdge", 0.0))
	var space := from.get_world_3d().direct_space_state
	var occlude := not bool(e.get("bNoOcclusion", false))
	# glass round 11-03: the player's own damage (their grenades, sticky bombs, rockets and cars blowing up kill them
	# as in the game), and the breakable glass in reach (the doors' panes: DoorSystem.glass_blast)
	_damage_player(from, e, pos, space, occlude)
	if bool(e.get("bDamageObjects", true)) and float(e.get("fragDamage", 1.0)) > 0.0:
		for ds in from.get_tree().get_nodes_in_group(DoorSystem.GROUP):
			(ds as DoorSystem).glass_blast(pos, r)
		# lights round 11-07: the map lamps' glass in reach breaks too (BreakableProps; INFERRED: every lamp group whose
		# centre is within endRadius, as the panes)
		var bp := from.get_tree().get_first_node_in_group(BreakableProps.GROUP) as BreakableProps
		if bp != null and bp.shoot_lamps:
			for l in bp.lamps_near(pos, r):
				if not l["out"]:
					bp.break_lamp({"key": l["key"], "arch": l["arch"], "xf": l["xf"], "lamp": l["lamp"], "position": l["centre"],
						"normal": Vector3.UP}, from)
	for p in CombatHits._peds(from.get_tree()):
		if not is_instance_valid(p) or not (p as Node3D).visible or (p as Node).get_meta("qc_dead", false):
			continue
		var ped := p as Node3D
		var centre := ped.global_position + Vector3.UP * PED_CENTRE_Y
		var d := centre.distance_to(pos)
		if d > r:
			continue
		if occlude and occluded(space, pos, centre, [ped]):
			continue
		var dmg := lerpf(c, edge, d / r)
		var h := float(ped.get_meta("qc_health", CombatHits.PED_HEALTH)) - dmg
		ped.set_meta("qc_health", h)
		if h < CombatHits.PED_DEAD_BELOW:
			CombatDeath.kill(ped, (centre - pos).normalized(), "", "", true)
			if PedReactions.exists():
				PedReactions.of(from).ped_hit(ped, pos, true)
			Wanted.report("CRIME_KILL_COP" if Wanted.is_cop(ped) else "CRIME_KILL_PED", pos, ped)
	var f := float(e.get("forceFactor", 0.0))
	if f <= 0.0 or not bool(e.get("bDamageVehicles", true)):
		return
	_damage_vehicles(from, e, pos, r, c, edge, f)

## Whether the world stands between a blast at `pos` and `to` (explosion.ymt bNoOcclusion false: the game's blasts do
## not reach through walls). The static world and the doors' frames count; glass a bullet passes (shoot-through,
## broken panes), vehicles and peds do not (INFERRED: the game's occlusion probe is code), nor the target's own body
## (`skip`: nodes, their CollisionObjects' RIDs excluded). AnimatableBody3D counts as fixed: a closed door shields.
static func occluded(space: PhysicsDirectSpaceState3D, pos: Vector3, to: Vector3, skip: Array = []) -> bool:
	var from := pos + Vector3.UP * OCCLUSION_LIFT
	var q := PhysicsRayQueryParameters3D.create(from, to, 1)
	var ex: Array[RID] = []
	for n in skip:
		if n is CollisionObject3D:
			ex.append((n as CollisionObject3D).get_rid())
		elif n is Node and (n as Node).get("body") is CollisionObject3D:
			ex.append(((n as Node).get("body") as CollisionObject3D).get_rid())
	q.exclude = ex
	for i in 6:
		var hit := WorldGlass.ray(space, q)
		if hit.is_empty():
			return false
		# the streamed map (server bodies, no node) and fixed bodies (doors, props' static colliders) occlude; moving
		# bodies (vehicles, peds, knocked props, the player) do not
		var co := hit.get("collider") as CollisionObject3D
		if co == null or co is StaticBody3D or co is AnimatableBody3D:
			return true
		ex.append(co.get_rid())
		q.exclude = ex
	return false

## The player inside the blast: damageAtCentre .. damageAtEdge over endRadius (as the peds), through PlayerHealth
## (armour first; dead below 100: DeathFlow's WASTED and the respawn). A seated player is left to the vehicle (its
## own explosion kills its occupants: VehicleDamage.kill_occupants; INFERRED: the cabin shields from a blast outside).
## No knock-back: the player is the VR rig (VR-forced: the game ragdolls the player, fRagdollForceModifier).
static func _damage_player(from: Node3D, e: Dictionary, pos: Vector3, space: PhysicsDirectSpaceState3D, occlude: bool) -> void:
	var r := float(e.get("endRadius", 0.0))
	for w in from.get_tree().get_nodes_in_group("qc_player_weapons"):
		# (PlayerWeapons: its player and PlayerHealth; read by name, tests stand in for it)
		var pl := w.get("player") as Node3D
		var health := w.get("health") as PlayerHealth
		if health == null or pl == null or not pl.is_inside_tree():
			continue
		if pl.get("seated") == true:
			continue
		var centre := pl.global_position + Vector3.UP * PED_CENTRE_Y
		var d := centre.distance_to(pos)
		if d > r:
			continue
		if occlude and occluded(space, pos, centre, [pl]):
			continue
		health.damage(lerpf(float(e.get("damageAtCentre", 0.0)), float(e.get("damageAtEdge", 0.0)), d / r), pos)

static func _damage_vehicles(from: Node3D, e: Dictionary, pos: Vector3, r: float, c: float, edge: float, f: float) -> void:
	var sq := PhysicsShapeQueryParameters3D.new()
	var sph := SphereShape3D.new()
	sph.radius = r
	sq.shape = sph
	sq.transform = Transform3D(Basis(), pos)
	var seen := {}
	var found: Array = []
	for res in from.get_world_3d().direct_space_state.intersect_shape(sq, 32):
		found.append(res["collider"])
	# glass round 11-03: the traffic's cars on rails 30+ m from the player carry no collision (layer 0): the shape query
	# never found them, a grenade under a far car left it untouched; met by distance to their hull here
	for car in from.get_tree().get_nodes_in_group(GtaVehicle.GROUP):
		var gv := car as GtaVehicle
		if gv != null and gv.collision_layer == 0 and gv.visible and gv.is_inside_tree() \
				and gv.global_position.distance_to(pos) < r + (gv.hull_max - gv.hull_min).length() * 0.5:
			found.append(gv)
	for col in found:
		var n: Node = col as Node
		while n != null and not (n is GtaVehicle):
			n = n.get_parent()
		if n == null or seen.has(n) or n.is_queued_for_deletion() or not n.is_inside_tree():
			continue
		seen[n] = true
		# its windows in the blast shatter (fragDamage; INFERRED: every pane within endRadius, the game's blasts blow
		# a car's windows out)
		var gvh := n as GtaVehicle
		if gvh.model != null and float(e.get("fragDamage", 0.0)) > 0.0:
			for b in gvh.model.glass_boxes():
				if (gvh.global_transform * gvh.model.bone_position(b)).distance_to(pos) < r and gvh.model.break_glass(b):
					gvh.glass_broken.emit(gvh.model.bone_position(b))
					VehicleHits.glass_fx(gvh, b)
		var rb := n as RigidBody3D
		var off := rb.global_position - pos
		var k := 1.0 - clampf(off.length() / r, 0.0, 1.0)
		# combat round 4: the vehicle's damage (VehicleDamage: engine / petrol tank, a near one goes up)
		VehicleDamage.of(n as GtaVehicle).explosion_hit(lerpf(c, edge, off.length() / r), off.length() < r * 0.5)
		rb.apply_impulse(off.normalized() * f * VEHICLE_IMPULSE_K * k * rb.mass, pos - rb.global_position)
