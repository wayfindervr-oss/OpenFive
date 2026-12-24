class_name CombatHits
extends RefCounted
## Bullet traces (combat round 1): one ray per bullet from the muzzle, WeaponRange long, against the world /
## vehicles (physics) and the peds (an analytic capsule per ped: ambient peds carry a collider only near the
## player). The nearest hit wins.
##   world     impact ptfx bul_concrete (oriented on the surface normal)
##   vehicle   impact ptfx bul_carmetal; a small impulse (ForceHitVehicle, scaled)
##   ped       blood_entry ptfx; damage = Damage x the fall-off (DamageFallOffRangeMin/Max/Modifier) x
##             HeadShotDamageModifierPlayer above the neck; health 200, dead below 100 (the game's ped health
##             convention as its scripts read it: GET_ENTITY_HEALTH 200 at spawn, death under 100 -- INFERRED);
##             death: CombatDeath (a fall approximation)
## Round 2 (PedCombat, when ped_combat.json is exported): the struck body part (the skeleton's nearest bone
## segment) picks the bloodfx.dat effect for the weapon's EffectGroup, limbs take HitLimbsDamageModifier and the
## head the headshot modifier; survivors may writhe, and a writhing ped dies with the writhe death clip.

const PED_RADIUS := 0.3
const PED_HEIGHT := 1.75
const HEAD_FROM := 1.5       ## m above the feet: head / neck (headshot modifier)
const PED_HEALTH := 200.0
const PED_DEAD_BELOW := 100.0
## vehicle impulse = ForceHitVehicle x this (INFERRED scale: the data's force is in the game's units)
const VEHICLE_IMPULSE_K := 0.01
const PETROL := preload("res://scripts/script_vm/petrol_trail.gd")

static var _pop: WeakRef = weakref(null)

static func _peds(tree: SceneTree) -> Array:
	var out: Array = []
	var pop = _pop.get_ref()
	if pop == null:
		var n := tree.root.find_child("Peds", true, false)
		if n is PedPopulation:
			_pop = weakref(n)
			pop = n
	if pop != null:
		out.append_array((pop as PedPopulation).peds)
	out.append_array(tree.get_nodes_in_group("qc_shootable_peds"))
	return out

## Ray vs a vertical capsule standing at `feet`: the entry distance along the ray, or -1.
static func _ray_capsule(o: Vector3, d: Vector3, feet: Vector3, r: float, h: float) -> float:
	var a := feet + Vector3(0, r, 0)
	var b := feet + Vector3(0, h - r, 0)
	var best := -1.0
	# the cylinder part (vertical axis): solve in xz
	var ox := o.x - a.x
	var oz := o.z - a.z
	var A := d.x * d.x + d.z * d.z
	var B := 2.0 * (ox * d.x + oz * d.z)
	var C := ox * ox + oz * oz - r * r
	if A > 1e-8:
		var disc := B * B - 4.0 * A * C
		if disc >= 0.0:
			var t := (-B - sqrt(disc)) / (2.0 * A)
			var y := o.y + d.y * t
			if t > 0.0 and y >= a.y and y <= b.y:
				best = t
	for c in [a, b]:
		var oc: Vector3 = o - c
		var bb := oc.dot(d)
		var cc := oc.dot(oc) - r * r
		var disc2 := bb * bb - cc
		if disc2 >= 0.0:
			var t2 := -bb - sqrt(disc2)
			if t2 > 0.0 and (best < 0.0 or t2 < best):
				best = t2
	return best

static func shoot(shooter: Node3D, origin: Vector3, dir: Vector3, info: Dictionary, exclude: Array = []) -> Dictionary:
	var rng := float(info.get("range", 100.0))
	var space := shooter.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(origin, origin + dir * rng)
	q.exclude = exclude
	q.hit_back_faces = false
	var ts := Time.get_ticks_usec()
	# glass round 11-03: on through shoot-through / broken glass (WorldGlass: the doors' panes), the panes passed
	# kept for their effects and damage
	var hit := WorldGlass.ray(space, q)
	var passed: Array = WorldGlass.last_passed
	ts = HeldWeapon.prof("shoot.ray", ts)
	var dist := origin.distance_to(hit["position"]) if not hit.is_empty() else rng
	# glass round 11-03 (item 6, "car windows don't shatter"): the traffic's cars on rails past COLLIDE_NEAR (30 m) of
	# the player carry no collision (TrafficPopulation._car_cost: layer 0), so every bullet at a car 30+ m away flew
	# through it: no glass, tyre, body or driver hit. Those cars are met here by their hull box (GtaVehicle.hull_min /
	# hull_max: the body's own box); VehicleHits then finds the window / tyre / body zone as for a colliding car.
	var far_car := _ray_cars_without_collision(shooter.get_tree(), origin, dir, dist)
	if not far_car.is_empty():
		hit = far_car
		dist = float(far_car["t"])
	var ped: Node3D = null
	for p in _peds(shooter.get_tree()):
		if not is_instance_valid(p) or not (p as Node3D).visible or (p as Node).get_meta("qc_dead", false):
			continue
		var t := -1.0
		var body: Dictionary = (p as Node).get_meta("qc_body", {})
		if not body.is_empty():
			# an animal (animals round 10-27): a capsule between its rear and head bones, the export's radius
			# (gta5/animals.body_capsule), as it stands, walks or flies
			t = _ray_segment_capsule(origin, dir, _bone(p, str(body.get("a", ""))), _bone(p, str(body.get("b", ""))),
				float(body.get("radius", PED_RADIUS)))
		else:
			t = _ray_capsule(origin, dir, (p as Node3D).global_position, PED_RADIUS, PED_HEIGHT)
		if (p as Node).has_meta("qc_prone"):
			# a ped down on the ground (writhing): a capsule along its skeleton, pelvis to head
			t = _ray_segment_capsule(origin, dir, _bone(p, "SKEL_Pelvis"), _bone(p, "SKEL_Head"), PED_RADIUS)
		if t > 0.0 and t < dist:
			dist = t
			ped = p
	ts = HeldWeapon.prof("shoot.peds", ts)
	# lights round 11-07: a map lamp's glass (BreakableProps.shoot: the lamp groups of the light props near the ray) in
	# front of everything else stops the bullet and breaks; QC_OLD_LAMPS=1: none
	var lamp := {}
	var bp := shooter.get_tree().get_first_node_in_group(BreakableProps.GROUP) as BreakableProps
	if bp != null:
		lamp = bp.shoot(origin, dir, dist)
		if not lamp.is_empty():
			dist = float(lamp["t"])
			ped = null
			hit = {}
		ts = HeldWeapon.prof("shoot.lamps", ts)
	var res := {"distance": dist, "kind": "none"}
	var mgr := PtfxManager.of(shooter)
	HeldWeapon.prof("shoot.mgr", ts)
	var glass: Array = passed.filter(func(g: Dictionary) -> bool:
		return origin.distance_to(g["position"]) < dist)
	if not glass.is_empty():
		res["glass"] = glass.size()
		WorldGlass.impact_fx(shooter, info, glass)
		WorldGlass.damage_passed(glass, damage_at(info, origin.distance_to(glass[0]["position"])), dir)
	if ped != null:
		return _hit_ped(shooter, origin, dir, info, ped, dist, res)
	var tr := Time.get_ticks_usec()
	_react(shooter, info, origin, dir, origin + dir * dist, null, false)
	HeldWeapon.prof("miss.react", tr)
	if not lamp.is_empty():
		lamp["position"] = origin + dir * dist
		res["kind"] = "lamp"
		res["position"] = lamp["position"]
		res["normal"] = lamp["normal"]
		bp.break_lamp(lamp, shooter, info)
		return res
	if hit.is_empty():
		return res
	var col: Object = hit["collider"]
	var pos2: Vector3 = hit["position"]
	var nrm: Vector3 = hit["normal"]
	res["position"] = pos2
	res["normal"] = nrm
	var veh: Node = col as Node
	while veh != null and not (veh is GtaVehicle):
		veh = veh.get_parent()
	if veh is GtaVehicle:
		res["kind"] = "vehicle"
		var rb := veh as RigidBody3D
		if not rb.freeze:
			rb.apply_impulse(dir * float(info.get("force_hit_vehicle", 0.0)) * VEHICLE_IMPULSE_K, pos2 - rb.global_position)
		if VehicleHits.exists():
			# combat round 4: the game's vehicle hit (tyres, glass, body: decals, damage, fires; VehicleHits)
			var vh := VehicleHits.hit(shooter, veh as GtaVehicle, origin, dir, pos2, nrm, dist, info)
			res["zone"] = vh.get("zone", "body")
			res["position"] = vh.get("position", pos2)
			if bool(vh.get("through", false)):
				# through the glass into the cabin: its occupants (peds riding in it)
				var occ := _occupant(veh as GtaVehicle, origin, dir, dist + 3.5)
				if not occ.is_empty():
					return _hit_ped(shooter, origin, dir, info, occ["ped"], float(occ["t"]), res)
		else:
			mgr.start("core", "bul_carmetal", Transform3D(_basis_y(nrm), pos2))
			WeaponAudio.play_impact(shooter, info, pos2, "car_metal")
	elif WorldGlass.kind_at(hit) != "":
		# bulletproof / opaque glass stops it: the glass effect and sound (WorldGlass)
		res["kind"] = "glass"
		WorldGlass.impact_fx(shooter, info, [{"position": pos2, "normal": nrm, "kind": WorldGlass.kind_at(hit)}])
	else:
		res["kind"] = "world"
		mgr.start("core", "bul_concrete", Transform3D(_basis_y(nrm), pos2))
		WeaponAudio.play_impact(shooter, info, pos2)
		# (missions round 31: a bullet into poured petrol lights it; scripts/script_vm/petrol_trail.gd. The jerry can's
		# own "shots" are its pour: damage type NONE lights nothing)
		if str(info.get("damage_type", "")) != "NONE":
			PETROL.bullet_at_godot(pos2)
	return res

## The nearest vehicle without collision (collision_layer 0: the traffic's far cars on rails) whose hull box the ray
## enters within `max_t`: a ray hit's fields ({collider, position, normal, t}) or {}.
static func _ray_cars_without_collision(tree: SceneTree, o: Vector3, d: Vector3, max_t: float) -> Dictionary:
	var best := {}
	var bt := max_t
	for n in tree.get_nodes_in_group(GtaVehicle.GROUP):
		var car := n as GtaVehicle
		if car == null or car.collision_layer != 0 or not car.visible or not car.is_inside_tree() or car.model == null:
			continue
		var c := car.global_position
		var rad := (car.hull_max - car.hull_min).length() * 0.5 + 0.5
		# (a sphere first: most cars are nowhere near the ray)
		var tc := (c - o).dot(d)
		if tc < -rad or tc > bt + rad or (o + d * tc).distance_to(c) > rad:
			continue
		var r := ray_box(car.global_transform, car.hull_min, car.hull_max, o, d)
		if not r.is_empty() and float(r["t"]) < bt:
			bt = float(r["t"])
			best = {"collider": car, "position": o + d * bt, "normal": r["normal"], "t": bt}
	return best

## Ray vs the box mn..mx in frame `xf`: {"t", "normal" (world)} of the entry, or {} (a ray starting inside: {}).
static func ray_box(xf: Transform3D, mn: Vector3, mx: Vector3, o: Vector3, d: Vector3) -> Dictionary:
	var inv := xf.affine_inverse()
	var lo := inv * o
	var ld := inv.basis * d
	var t0 := -INF
	var t1 := INF
	var axis := -1
	var sgn := 1.0
	for i in 3:
		if absf(ld[i]) < 1e-9:
			if lo[i] < mn[i] or lo[i] > mx[i]:
				return {}
			continue
		var ta := (mn[i] - lo[i]) / ld[i]
		var tb := (mx[i] - lo[i]) / ld[i]
		var s := -1.0
		if ta > tb:
			var tmp := ta
			ta = tb
			tb = tmp
			s = 1.0
		if ta > t0:
			t0 = ta
			axis = i
			sgn = s
		t1 = minf(t1, tb)
		if t0 > t1:
			return {}
	if axis < 0 or t0 <= 0.0:
		return {}
	var nl := Vector3.ZERO
	nl[axis] = sgn
	return {"t": t0, "normal": (xf.basis * nl).normalized()}

## The nearest ped riding in `v` (a descendant of it: the traffic's seated drivers) on the ray within `max_t`:
## {"ped", "t"} or {}.
static func _occupant(v: GtaVehicle, origin: Vector3, dir: Vector3, max_t: float) -> Dictionary:
	var best := {}
	for p in _peds(v.get_tree()):
		if not is_instance_valid(p) or (p as Node).get_meta("qc_dead", false) or not v.is_ancestor_of(p as Node):
			continue
		var t := _ray_capsule(origin, dir, (p as Node3D).global_position, PED_RADIUS, PED_HEIGHT * 0.75)
		if t > 0.0 and t < max_t and (best.is_empty() or t < float(best["t"])):
			best = {"ped": p, "t": t}
	return best

## A bullet hitting `ped` at `dist` along the ray: damage, blood, death or survival, reactions, the crime.
static func _hit_ped(shooter: Node3D, origin: Vector3, dir: Vector3, info: Dictionary, ped: Node3D, dist: float, res: Dictionary) -> Dictionary:
	var mgr := PtfxManager.of(shooter)
	var pos := origin + dir * dist
	res["kind"] = "ped"
	res["position"] = pos
	var dmg := damage_at(info, dist)
	var pc: PedCombat = PedCombat.of(shooter) if PedCombat.exists() else null
	var part := PedCombat.body_part(ped, pos, dir) if pc != null else ""
	res["part"] = part
	if part == "HEAD" or (part == "" and pos.y - ped.global_position.y > HEAD_FROM):
		dmg *= float(info.get("headshot_modifier_player", 1.0))
		res["headshot"] = true
	elif PedCombat.is_limb(part):
		dmg *= float(info.get("hit_limbs_modifier", 1.0))
	if ped.get_meta("qc_invincible", false):  # SET_ENTITY_INVINCIBLE on a mission ped (ScriptCombat)
		dmg = 0.0
	var h := float(ped.get_meta("qc_health", PED_HEALTH)) - dmg
	ped.set_meta("qc_health", h)
	res["damage"] = dmg
	var group := str((info.get("fx", {}) as Dictionary).get("EffectGroup", ""))
	var tp := Time.get_ticks_usec()
	if pc == null or pc.blood(part, group, pos, dir, false) == 0 and part == "":
		mgr.start("core", "blood_entry", Transform3D(_basis_y(-dir), pos))
	tp = HeldWeapon.prof("hit.blood", tp)
	var writhing := false
	var animal := AmbientAnimals.of_ped(ped)
	if h < PED_DEAD_BELOW:
		if animal or pc == null or not pc.die_writhing(ped):
			CombatDeath.kill(ped, dir, "HEAD" if bool(res.get("headshot", false)) and part == "" else part, group)
		res["killed"] = true
		tp = HeldWeapon.prof("hit.kill", tp)
	elif animal:
		pass   # (animals round: no writhe or human stagger; its EVENT_DAMAGE response comes through PedReactions.ped_hit)
	elif pc != null:
		writhing = pc.survived(ped, part, h)
		tp = HeldWeapon.prof("hit.survived", tp)
		# world physics round: a near ped that keeps standing staggers as an active ragdoll first (RagdollPool)
		if not writhing and not pc.is_fighting(ped) and RagdollPool.wants(ped):
			RagdollPool.of(shooter).shot_stagger(ped as AmbientPed, dir, pos, origin)
	_react(shooter, info, origin, dir, pos, ped, bool(res.get("killed", false)))   # writhing peds: PedReactions leaves them
	tp = HeldWeapon.prof("hit.react", tp)
	# (animals round: shooting an animal is not one of crimeinformation.meta's crimes against peds -- INFERRED from
	# the game, where hunting carries no wanted level)
	if not animal:
		_crime(info, ped, bool(res.get("killed", false)), origin)
	HeldWeapon.prof("hit.crime", tp)
	# a driver hit in its seat: the vehicle's flee (or, killed, it rolls to a stop: TrafficPopulation)
	var pv: Node = ped.get_parent()
	while pv != null and not (pv is GtaVehicle):
		pv = pv.get_parent()
	if pv is GtaVehicle:
		(pv as GtaVehicle).last_shot_ms = Time.get_ticks_msec()
		(pv as GtaVehicle).flee_until_ms = (pv as GtaVehicle).last_shot_ms + VehicleHits.FLEE_MS
	return res

static func _bone(p: Node3D, bone: String) -> Vector3:
	var sk: Skeleton3D = p.get("skeleton") if "skeleton" in p else null
	var i := sk.find_bone(bone) if sk != null else -1
	return sk.global_transform * sk.get_bone_global_pose(i).origin if i >= 0 else p.global_position

## Ray vs a capsule around the segment a..b: the entry distance along the ray (approximate: the closest approach,
## stepped back along the ray by the chord), or -1.
static func _ray_segment_capsule(o: Vector3, d: Vector3, a: Vector3, b: Vector3, r: float) -> float:
	var pts := Geometry3D.get_closest_points_between_segments(o, o + d * 1000.0, a, b)
	var gap := (pts[0] as Vector3).distance_to(pts[1])
	if gap > r:
		return -1.0
	var t := (pts[0] as Vector3).distance_to(o) - sqrt(r * r - gap * gap)
	return t if t > 0.0 else -1.0

## The ambient peds' reactions (PedReactions): the shot's events, and the hit ped's (damage / killed).
static func _react(shooter: Node3D, info: Dictionary, origin: Vector3, dir: Vector3, end: Vector3, ped: Node3D, killed: bool) -> void:
	if not PedReactions.exists():
		return
	var r := PedReactions.of(shooter)
	r.shot(origin, dir, end, "Silenced" in info.get("flags", []), ped)
	if ped != null:
		r.ped_hit(ped, origin, killed)

## The crime the hit is (crimeinformation.meta names): shooting / killing a ped or an officer.
static func _crime(info: Dictionary, ped: Node3D, killed: bool, origin: Vector3) -> void:
	var cop := Wanted.is_cop(ped)
	var name := ""
	if killed:
		name = "CRIME_KILL_COP" if cop else "CRIME_KILL_PED"
	elif cop:
		name = "CRIME_SHOOT_COP"
	else:
		name = "CRIME_SHOOT_PED_SUPPRESSED" if "Silenced" in info.get("flags", []) else "CRIME_SHOOT_PED"
	Wanted.report(name, origin, ped)

## Damage after the fall-off: full to DamageFallOffRangeMin, then linearly down to x DamageFallOffModifier
## at DamageFallOffRangeMax (INFERRED shape: the data gives the two ranges and the end factor).
static func damage_at(info: Dictionary, dist: float) -> float:
	var d := float(info.get("damage", 0.0))
	var fo: Array = info.get("damage_falloff", [0.0, 0.0, 1.0])
	var r0 := float(fo[0])
	var r1 := float(fo[1])
	if r1 <= r0 or dist <= r0:
		return d
	return d * lerpf(1.0, float(fo[2]), clampf((dist - r0) / (r1 - r0), 0.0, 1.0))

## A basis whose +Y is `up` (GTA effects point along their local +Y).
static func _basis_y(up: Vector3) -> Basis:
	var y := up.normalized()
	var x := y.cross(Vector3.FORWARD if absf(y.z) < 0.95 else Vector3.RIGHT).normalized()
	var z := x.cross(y)
	return Basis(x, y, z)
