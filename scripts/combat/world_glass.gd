class_name WorldGlass
extends RefCounted
## Map glass against bullets, explosions and sight (glass round 11-03; the headset report "cops couldn't shoot through
## the glass", "build in breaking glass where it is in game"). FORMATS.md "Glass round 11-03".
##
## What the game marks (the player's files, FORMATS): a bound's material (materials.dat rows, update.rpf
## common/data/materials/materials.dat): 112 GLASS_SHOOT_THROUGH, 113 GLASS_BULLETPROOF, 114 GLASS_OPAQUE. Breakable
## glass is the fragments (.yft) whose fragType has glass windows: the pane is a fragment group (GlassFlags bit 2,
## group +0x53) whose child bound is GLASS_SHOOT_THROUGH, with the group's DamageHealth / MinDamageForce
## (v_ilev_247door's V_ILev_247DrGls: health 1; v_ret_247_win*: 100); glassconfig.xml's types (Pane, Security,
## Pane_Weak) and crack types (Blunt, Pistol, Shotgun, Explosion: Pane_Weak's explosion kill radius 1 clears a pane).
##
## The collision shapes that carry glass are tagged (the CollisionShape3D's META): "through" (GLASS_SHOOT_THROUGH: a
## bullet passes, seen through), "pane" (a breakable pane, also shoot-through: bullets pass and damage it; the owner
## breaks it), "proof" (GLASS_BULLETPROOF: stops bullets, seen through), "opaque" (GLASS_OPAQUE: stops both, a wall).
## `ray` is a ray query that goes on through "through" / "pane" shapes (and "proof" for sight), returning the first
## hit that stops it plus the glass passed on the way ("glass": [{position, normal, collider, shape, kind}]).
##
## Not tagged (OPEN, FORMATS): the static map collision (the pack keeps YBN triangles without materials:
## build_quest_pack._sub_collision), so map glass in a YBN (shop mirrors: GLASS_BULLETPROOF) is a wall to bullets and
## sight as it was; the breakable window fragments of the map (v_ret_247_win1..3, phone boxes, bus stops: ~2,170 panes)
## are merged into the map and not in any layer yet (the converter export they need is in FORMATS).

const MAT_SHOOT_THROUGH := 112
const MAT_BULLETPROOF := 113
const MAT_OPAQUE := 114
const META := &"qc_glass"
## the shape's owner gets glass_hit(shape: CollisionShape3D, damage: float, pos: Vector3, dir: Vector3, explosion: bool)
## through this meta on the shape (a Callable), for "pane" shapes
const OWNER_META := &"qc_glass_owner"
const MAX_PASSES := 6           ## glass shapes passed in one ray at most
const STEP := 0.01              ## m past a glass hit the ray resumes

## The glass kind of a bound material ("" not glass).
static func kind_of_material(m: int) -> String:
	match m:
		MAT_SHOOT_THROUGH:
			return "through"
		MAT_BULLETPROOF:
			return "proof"
		MAT_OPAQUE:
			return "opaque"
	return ""

## The glass kind of a ray hit ("" not glass): the hit shape's tag.
static func kind_at(hit: Dictionary) -> String:
	var cs := shape_of(hit)
	return str(cs.get_meta(META, "")) if cs != null else ""

## The CollisionShape3D a ray / shape hit struck (null: not a node-owned shape, e.g. the streamed map's server bodies).
static func shape_of(hit: Dictionary) -> CollisionShape3D:
	var co := hit.get("collider") as CollisionObject3D
	if co == null or not hit.has("shape"):
		return null
	var owner_id := co.shape_find_owner(int(hit["shape"]))
	if owner_id < 0:
		return null
	return co.shape_owner_get_owner(owner_id) as CollisionShape3D

## Whether glass of `kind` lets the ray through: bullets pass shoot-through and pane glass, sight passes every glass
## but GLASS_OPAQUE.
static func passes(kind: String, sight: bool) -> bool:
	if kind == "through" or kind == "pane":
		return true
	return sight and kind == "proof"

## the glass the last `ray` passed (main thread; also in the stopping hit's "glass" when something stopped it: an empty
## result stays empty, the callers' "clear" test)
static var last_passed: Array = []

## intersect_ray that goes on through glass (see the header). `q` is used as given (its from / to / exclude / mask);
## the result is the stopping hit (empty: nothing stopped it); the glass passed is `last_passed`.
static func ray(space: PhysicsDirectSpaceState3D, q: PhysicsRayQueryParameters3D, sight := false) -> Dictionary:
	var to := q.to
	var dir := (to - q.from).normalized()
	var passed: Array = []
	var hit := space.intersect_ray(q)
	var n := 0
	while not hit.is_empty() and n < MAX_PASSES:
		var kind := kind_at(hit)
		if kind == "" or not passes(kind, sight):
			break
		passed.append({"position": hit["position"], "normal": hit["normal"], "collider": hit["collider"], "shape": shape_of(hit), "kind": kind})
		n += 1
		var from: Vector3 = (hit["position"] as Vector3) + dir * STEP
		if (to - from).dot(dir) <= 0.0:
			hit = {}
			break
		var q2 := PhysicsRayQueryParameters3D.create(from, to, q.collision_mask, q.exclude)
		q2.hit_back_faces = q.hit_back_faces
		q2.collide_with_areas = q.collide_with_areas
		q2.collide_with_bodies = q.collide_with_bodies
		hit = space.intersect_ray(q2)
		if not hit.is_empty() and shape_of(hit) != null and shape_of(hit) == (passed[-1]["shape"] as CollisionShape3D):
			# (the far face of the same pane: resume past it)
			var from2: Vector3 = (hit["position"] as Vector3) + dir * STEP
			q2 = PhysicsRayQueryParameters3D.create(from2, to, q.collision_mask, q.exclude)
			q2.hit_back_faces = q.hit_back_faces
			hit = space.intersect_ray(q2)
	last_passed = passed
	if not passed.is_empty() and not hit.is_empty():
		hit = hit.duplicate()
		hit["glass"] = passed
	return hit

## A bullet's (or a blast's) damage to the glass it passed: each breakable pane's owner is told (glass_hit).
static func damage_passed(passed: Array, damage: float, dir: Vector3, explosion := false) -> void:
	for g in passed:
		var gs: Variant = (g as Dictionary).get("shape")
		var cs := (gs if is_instance_valid(gs) else null) as CollisionShape3D
		if cs == null or str(cs.get_meta(META, "")) != "pane":
			continue
		var cb: Variant = cs.get_meta(OWNER_META, null)
		if cb is Callable and (cb as Callable).is_valid():
			(cb as Callable).call(cs, damage, g["position"], dir, explosion)

## The bullet effects of glass passed (the impact effect and sound on each pane): weaponfx.dat's GLASS row when the
## weapons pack has it, else CAR_GLASS's (INFERRED stand-in: both are bul_glass*).
static func impact_fx(shooter: Node, info: Dictionary, passed: Array) -> void:
	if passed.is_empty() or shooter == null or not shooter.is_inside_tree():
		return
	var mgr := PtfxManager.of(shooter)
	for g in passed:
		var gd: Dictionary = g
		var row := "GLASS_BULLETPROOF" if str(gd["kind"]) == "proof" else "GLASS"
		var wi: Dictionary = VehicleHits.info_for(row, info) if VehicleHits.exists() else {}
		if wi.is_empty() and VehicleHits.exists():
			wi = VehicleHits.info_for("CAR_GLASS", info)
		var fx := str(wi.get("fx", "bul_glass"))
		mgr.start("core", fx, Transform3D(CombatHits._basis_y(gd["normal"]), gd["position"]), float(wi.get("fx_scale", 1.0)))
		WeaponAudio.play_impact(shooter, info, gd["position"], "glass_bulletproof" if str(gd["kind"]) == "proof" else "glass_shoot_through")
