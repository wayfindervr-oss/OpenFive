extends AnimatableBody3D
## Boats round 2 (11-05): a boat's walkable deck, so the player can stand and walk on it while it moves, as in GTA V
## (out of a speedboat the game's get_out ends standing behind the helm; the Dinghy's get_out_to_stand standing in it).
##
## The shape: the boat's own bound composite (converter gta5.boatdecks -> gamedata/physics/boat_decks.json: the hull's
## BVH child, concave, its cockpit floor under the gunwales), one ConcavePolygonShape3D per model, on an
## AnimatableBody3D child of the boat (the boat's RigidBody keeps its convex hull for the water, the map and the
## traffic: a concave shape cannot be a dynamic body's). Moved with the boat (a kinematic body's transform set each
## step: its linear and angular velocity are estimated from the motion), so the player's CharacterBody3D standing on
## it rides along as on any moving floor (move_and_slide's platform velocity: the boat's speed and its turn / roll at
## the feet).
## Collisions: only the player's. The deck sits on its own layer (DECK_LAYER, mask none: it never pushes the traffic,
## the props or its own boat); the player's mask gets that layer, and the player stops colliding with the boat's
## convex hull (a collision exception), whose top would otherwise lift a player out of the cockpit onto the
## windscreen. Rays and the floor guard (QuestWorld) do not see the deck unless they ask for DECK_MASK.
## The swimmer's skirt (SKIRT_LAYER, in the player's mask only while swimming): the hull's plan outline (the convex
## hull of the bound's points seen from above: its widest beam) as upright walls from SKIRT_UNDER under the keel to
## SKIRT_OVER over the rest waterline. Against the bound alone a surface swimmer pushing at a flared hull slid down its
## side and under the bottom (the Dinghy's and the Tropic's, test_boats hull), the 11-04 video's view under / inside the
## hull; the game's swimmer stops at the side (it boards with the climb clips, not over the gunwale).
## QC_OLD_BOAT_DECK=1: no deck (the player collides with the convex hull, as before).

const PATH := "res://gamedata/physics/boat_decks.json"
const DECK_LAYER := 20
const DECK_MASK := 1 << (DECK_LAYER - 1)
const SKIRT_LAYER := 21
const SKIRT_MASK := 1 << (SKIRT_LAYER - 1)
const SKIRT_UNDER := 1.0   ## m under the hull's bottom (INFERRED: a surface swimmer's feet hang 1.5 m under the surface)
const SKIRT_OVER := 0.6    ## m over the rest waterline (the swimmer's capsule top is 0.27 m over the surface)
const GROUP := &"boat_deck"
const NEAR := 40.0   ## m: within this of the player a deck keeps its collision exception with the boat's hull

## The player rig (VehicleDriver sets it; tests too).
static var player: CollisionObject3D = null
static var _doc: Dictionary = {}
static var _shapes: Dictionary = {}   ## model -> ConcavePolygonShape3D (shared)

var boat: GtaVehicle
var _excepted := false

static func off() -> bool:
	return OS.get_environment("QC_OLD_BOAT_DECK") == "1" or OS.get_environment("QC_OLD_BOAT_BOARD") == "1"

static func _load() -> void:
	if _doc.is_empty():
		_doc = {"models": {}}
		if FileAccess.file_exists(PATH):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
			if d is Dictionary:
				_doc = d

static func has_deck(model_name: String) -> bool:
	_load()
	return (_doc.get("models", {}) as Dictionary).has(model_name)

static func shape_of(model_name: String) -> ConcavePolygonShape3D:
	if _shapes.has(model_name):
		return _shapes[model_name]
	_load()
	var rec: Dictionary = (_doc.get("models", {}) as Dictionary).get(model_name, {})
	var t: Array = rec.get("tris", [])
	if t.size() < 9:
		_shapes[model_name] = null
		return null
	var faces := PackedVector3Array()
	faces.resize(t.size() / 3)
	for i in faces.size():
		faces[i] = Vector3(float(t[i * 3]), float(t[i * 3 + 1]), float(t[i * 3 + 2]))
	var s := ConcavePolygonShape3D.new()
	s.set_faces(faces)
	s.backface_collision = true   # (the bound's winding is GTA's; both faces stop the capsule)
	_shapes[model_name] = s
	return s

## The deck's triangles (model frame), for the inside test.
static var _faces: Dictionary = {}

static func faces_of(model_name: String) -> PackedVector3Array:
	if not _faces.has(model_name):
		var s := shape_of(model_name)
		_faces[model_name] = s.get_faces() if s != null else PackedVector3Array()
	return _faces[model_name]

## `p` (world) is inside `b`'s hull (boats round 2, the 11-04 video's 0:05 view inside the hull while swimming beside
## a boat): within its hull box, and a ray from it straight up crosses the bound's triangles an odd number of times
## (the hull BVH is closed: every rail / roof is a closed piece of its own, crossed twice).
static func inside(b: GtaVehicle, p: Vector3) -> bool:
	if b == null or b.model == null:
		return false
	var l := b.global_transform.affine_inverse() * p
	if l.x < b.hull_min.x - 0.1 or l.x > b.hull_max.x + 0.1 or l.z < b.hull_min.z - 0.1 or l.z > b.hull_max.z + 0.1 \
			or l.y < b.hull_min.y - 0.2 or l.y > b.hull_max.y + 0.2:
		return false
	var f := faces_of(b.model_name)
	# (the ray shifted off the keel line and the hull's seams, x = 0: on a shared edge both triangles counted)
	l += Vector3(0.00131, 0.0, 0.00077)
	var n := 0
	var i := 0
	while i + 2 < f.size():
		var a := f[i]
		var c := f[i + 1]
		var d := f[i + 2]
		i += 3
		# (x, z) inside the triangle's plan, the crossing above the point
		var den := (c.z - d.z) * (a.x - d.x) + (d.x - c.x) * (a.z - d.z)
		if absf(den) < 1e-9:
			continue
		var w1 := ((c.z - d.z) * (l.x - d.x) + (d.x - c.x) * (l.z - d.z)) / den
		var w2 := ((d.z - a.z) * (l.x - d.x) + (a.x - d.x) * (l.z - d.z)) / den
		var w3 := 1.0 - w1 - w2
		if w1 < 0.0 or w2 < 0.0 or w3 < 0.0:
			continue
		if w1 * a.y + w2 * c.y + w3 * d.y > l.y:
			n += 1
	return n % 2 == 1

## The deck of `v` (added once), or null (not a boat, no deck exported, off).
static func attach(v: GtaVehicle) -> Node:
	if v == null or v.kind != "boat" or v.model == null or off():
		return null
	var have := v.get_node_or_null("BoatDeck")
	if have != null:
		return have
	var s := shape_of(v.model_name)
	if s == null:
		return null
	var d: AnimatableBody3D = load("res://scripts/vehicles/boat_deck.gd").new()
	d.name = "BoatDeck"
	d.set("boat", v)
	d.sync_to_physics = false   # (moved by its parent: the transform's change gives the kinematic velocity)
	d.collision_layer = DECK_MASK
	d.collision_mask = 0
	var cs := CollisionShape3D.new()
	cs.shape = s
	d.add_child(cs)
	v.add_child(d)
	d.add_collision_exception_with(v)
	d.add_to_group(GROUP)
	# the swimmer's skirt (its own body: layers are a body's, not a shape's)
	var sk := skirt_of(v)
	if sk != null:
		var sb := AnimatableBody3D.new()
		sb.name = "BoatSkirt"
		sb.sync_to_physics = false
		sb.collision_layer = SKIRT_MASK
		sb.collision_mask = 0
		var cs2 := CollisionShape3D.new()
		cs2.shape = sk
		sb.add_child(cs2)
		v.add_child(sb)
		sb.add_collision_exception_with(v)
	return d

static var _skirts: Dictionary = {}

## The skirt's prism (model frame): the deck points' plan at the keel - SKIRT_UNDER and at the rest waterline +
## SKIRT_OVER (VehicleDynamics.float_origin_above_water: the origin's height over the water at rest).
static func skirt_of(v: GtaVehicle) -> ConvexPolygonShape3D:
	if _skirts.has(v.model_name):
		return _skirts[v.model_name]
	var f := faces_of(v.model_name)
	if f.is_empty():
		return null
	var lo := INF
	for p in f:
		lo = minf(lo, p.y)
	var top := -VehicleDynamics.float_origin_above_water(v) + SKIRT_OVER
	var pts := PackedVector3Array()
	for p in f:
		pts.append(Vector3(p.x, lo - SKIRT_UNDER, p.z))
		pts.append(Vector3(p.x, top, p.z))
	var s := ConvexPolygonShape3D.new()
	s.points = pts
	_skirts[v.model_name] = s
	return s

func _ready() -> void:
	process_physics_priority = 10   # (after the boat's own step)

func _physics_process(_dt: float) -> void:
	if player == null or not is_instance_valid(player) or boat == null or not is_instance_valid(boat):
		return
	var near := player.global_position.distance_to(boat.global_position) < NEAR
	if near and player.collision_layer != 0:
		player.collision_mask |= DECK_MASK   # (not while seated: VehicleDriver holds the rig's layers at 0 then)
		var sw: Variant = player.get("swim") if "swim" in player else null
		if sw != null and sw.has_method("active") and bool(sw.call("active")):
			player.collision_mask |= SKIRT_MASK
		else:
			player.collision_mask &= ~SKIRT_MASK
	if near and not _excepted:
		if player is PhysicsBody3D:
			(player as PhysicsBody3D).add_collision_exception_with(boat)
		_excepted = true
	elif not near and _excepted:
		if player is PhysicsBody3D:
			(player as PhysicsBody3D).remove_collision_exception_with(boat)
		_excepted = false

func _exit_tree() -> void:
	if _excepted and player != null and is_instance_valid(player) and boat != null and is_instance_valid(boat) and player is PhysicsBody3D:
		(player as PhysicsBody3D).remove_collision_exception_with(boat)
	_excepted = false

## The boat whose deck `body` stands on now (its last slide collisions), else null.
static func standing_on(body: Node) -> GtaVehicle:
	if not (body is CharacterBody3D):
		return null
	var cb := body as CharacterBody3D
	for i in cb.get_slide_collision_count():
		var c := cb.get_slide_collision(i)
		var o := c.get_collider()
		if o != null and o is Node and (o as Node).is_in_group(GROUP) and c.get_normal().y > 0.5:
			return (o as Node).get("boat") as GtaVehicle
	# (standing still a step may report no slide collision at all: the deck straight under the feet then)
	if not cb.is_inside_tree():
		return null
	var q := PhysicsRayQueryParameters3D.create(cb.global_position + Vector3.UP * 0.3, cb.global_position + Vector3.DOWN * 0.15, DECK_MASK)
	q.hit_back_faces = true
	var hit := cb.get_world_3d().direct_space_state.intersect_ray(q)
	if not hit.is_empty() and hit.get("collider") is Node and (hit["collider"] as Node).is_in_group(GROUP):
		return (hit["collider"] as Node).get("boat") as GtaVehicle
	return null

## A deck within `margin` of the point `p` (its boat's hull box, world): the floor guard leaves the rig alone there.
static func near_deck(tree: SceneTree, p: Vector3, margin := 1.5) -> GtaVehicle:
	if tree == null:
		return null
	for n in tree.get_nodes_in_group(GROUP):
		var b: GtaVehicle = n.get("boat")
		if b == null or not is_instance_valid(b):
			continue
		var l := b.global_transform.affine_inverse() * p
		if l.x > b.hull_min.x - margin and l.x < b.hull_max.x + margin and l.z > b.hull_min.z - margin and l.z < b.hull_max.z + margin \
				and l.y > b.hull_min.y - margin and l.y < b.hull_max.y + 2.5:
			return b
	return null

## The deck's floor height under `p` (world) on `b`'s deck (a ray against DECK_MASK only), NAN none.
static func floor_at(b: GtaVehicle, p: Vector3, up := 0.5, down := 2.0) -> float:
	if b == null or not b.is_inside_tree():
		return NAN
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * up, p + Vector3.DOWN * down, DECK_MASK)
	q.hit_back_faces = true
	var hit := b.get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty() or (hit.get("collider") as Node) == null or (hit["collider"] as Node).get("boat") != b:
		return NAN
	return float((hit["position"] as Vector3).y)
