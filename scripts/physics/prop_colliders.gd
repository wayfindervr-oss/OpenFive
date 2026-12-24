class_name PropColliders
extends Node3D
## Prop collision (user report 2026-11-15: "I'm still going through a lot of objects, including some poles and other
## misc objects"; FORMATS.md "Prop collision (11-15)"). The map props' own bounds (a fragment's physics LOD, a drawable's
## embedded bound) and the map YBNs' sphere / capsule / cylinder polygons, from the pack layer
## res://gamedata/quest/layers/propcol (converter/prop_collision.py), as static collision near the player:
##   * the layer's 64 m tiles within LOAD_R are read on workers into 16 m cells;
##   * the cells within ACTIVE_R of the camera, and along its velocity for AHEAD_S (a car), get one static body each
##     (PhysicsServer3D: no nodes; the archetypes' shapes made once and shared), freed past ACTIVE_R + DROP_PAD;
##   * the placements the props layer breaks for cars (BreakableProps: road-side lampposts, signs, hydrants, bins ...)
##     are on FOOT_LAYER only, which the player's capsule has in its mask and the cars do not: the car meets them through
##     BreakableProps as before (break / knock / an ahead collider), the player on foot is blocked; a broken or moved
##     one (BreakableProps.prop_moved) leaves this layer until it is restored.
## Static bodies never simulate (no sleeping state to keep); the cost is the broadphase of the active cells' shapes.
## QC_OLD_PROP_COLLISION=1: off (the props had no collision of their own). QC_PROPCOL_ROOT: another build (tests).

const ROOT := "res://gamedata/quest/layers/propcol"
const CELL := 16.0
const LOAD_R := 160.0
const ACTIVE_R := 28.0
const AHEAD_S := 1.2
const DROP_PAD := 16.0
const CELLS_PER_FRAME := 4
const SHAPES_PER_FRAME := 400        ## archetype shapes made in one frame at most (the rest the next frames)
const FOOT_LAYER := 1 << 12          ## layer 13: the player's capsule only (nothing else has it in its mask)
const P_FOOT_ONLY := 1
const PROW := 14
const QROW := 9
const MASK_PED := 1
const MASK_VEH := 2

var camera: Camera3D
var player: CollisionObject3D
var root := OS.get_environment("QC_PROPCOL_ROOT") if OS.has_environment("QC_PROPCOL_ROOT") else ROOT
var enabled := OS.get_environment("QC_OLD_PROP_COLLISION") != "1"
var stats := {"tiles": 0, "cells": 0, "bodies": 0, "shapes": 0, "built": 0, "freed": 0, "moved": 0,
	"step_us_max": 0, "step_us_last": 0}

var _index: Dictionary = {}
var _arch: Array = []                ## archetype docs ({"name", "shapes"})
var _arch_shapes: Dictionary = {}    ## archetype index -> Array of [Shape3D, Transform3D, mask]
var _prim_shapes: Dictionary = {}    ## key -> Shape3D
var _tris := PackedByteArray()
var _tiles: Dictionary = {}          ## Vector2i -> true (loaded; its cells are in _cells)
var _tile_tasks: Dictionary = {}     ## Vector2i -> task id
var _tile_out: Dictionary = {}       ## Vector2i -> {cell: {"p": [...], "q": PackedFloat32Array}}
var _mutex := Mutex.new()
var _cells: Dictionary = {}          ## Vector2i cell -> {"p": Array of [ai, flags, Transform3D], "q": PackedFloat32Array}
var _active: Dictionary = {}         ## Vector2i cell -> [world body RID, foot body RID]
var _moved: Dictionary = {}          ## Vector3i (origin x 20) -> true: broken / moved by BreakableProps
var _index_task := -1
var _ready_index := false
var _check_t := 0.0
var _prev_cam := Vector3.INF
var _vel := Vector3.ZERO
var _mask_t := 0.0

## the layer as a pack of its own (converter/godot/pack_dir.gd over the converter's output), until the next layers pack
## carries it: mounted here when the layer is not in the mounted packs yet
const PACK_CANDIDATES := [
	"user://questcity_propcol.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_propcol.pck",
]

func _ready() -> void:
	if enabled and root == ROOT and not FileAccess.file_exists(root + "/index.json"):
		for p in PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				print("[propcol] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p, true)])
				break
	if not enabled or not FileAccess.file_exists(root + "/index.json"):
		set_process(false)
		set_physics_process(false)
		return
	# (the index's JSON and the triangles on a worker: a few MB, parsed under the loading screen)
	var r := root
	_index_task = LoaderWatch.add_task(func() -> void:
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(r + "/index.json"))
		var t := FileAccess.get_file_as_bytes(r + "/tris.bin") if FileAccess.file_exists(r + "/tris.bin") else PackedByteArray()
		_mutex.lock()
		_index = d if d is Dictionary else {}
		_tris = t
		_mutex.unlock(), false, "propcol index")

func _exit_tree() -> void:
	for k in _active.keys():
		_free_cell(k)
	for k in _tile_tasks:
		WorkerThreadPool.wait_for_task_completion(_tile_tasks[k])
	_tile_tasks.clear()
	if _index_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_index_task)
		_index_task = -1

func _cam() -> Vector3:
	var c := camera if camera != null and is_instance_valid(camera) else get_viewport().get_camera_3d()
	return c.global_position if c != null else Vector3.ZERO

func _physics_process(dt: float) -> void:
	var t0 := Time.get_ticks_usec()
	if not _ready_index:
		if _index_task >= 0 and WorkerThreadPool.is_task_completed(_index_task):
			WorkerThreadPool.wait_for_task_completion(_index_task)
			_index_task = -1
			_mutex.lock()
			_arch = _index.get("archetypes", [])
			_mutex.unlock()
			_ready_index = not _arch.is_empty() or _index.has("tile")
		if not _ready_index:
			return
	var cam := _cam()
	if _prev_cam != Vector3.INF and dt > 0.0:
		var v := (cam - _prev_cam) / dt
		# (a teleport is not a velocity)
		_vel = _vel.lerp(v, 0.3) if v.length() < 120.0 else Vector3.ZERO
	_prev_cam = cam
	_check_t -= dt
	if _check_t <= 0.0:
		_check_t = 0.5
		_stream(cam)
	_poll_tiles()
	_activate(cam)
	_mask_t -= dt
	if _mask_t <= 0.0:
		_mask_t = 1.0
		_player_mask()
	var us := Time.get_ticks_usec() - t0
	stats["step_us_last"] = us
	stats["step_us_max"] = maxi(int(stats["step_us_max"]), us)
	FrameProbe.add("propcol", us)

## The player's capsule collides with FOOT_LAYER (re-checked: VehicleDriver clears and restores the mask when seated).
func _player_mask() -> void:
	if player == null or not is_instance_valid(player):
		player = _find_player()
	if player != null and player.collision_mask != 0 and (player.collision_mask & FOOT_LAYER) == 0:
		player.collision_mask |= FOOT_LAYER

func _find_player() -> CollisionObject3D:
	var n: Node = get_parent()
	while n != null:
		var p: Variant = n.get("player")
		if p is CollisionObject3D:
			return p
		n = n.get_parent()
	return null

# -- tiles ------------------------------------------------------------------------------------------------------------

func _stream(cam: Vector3) -> void:
	var tsz := float(_index.get("tile", 64.0))
	var r := int(ceil(LOAD_R / tsz))
	var c := Vector2i(int(floor(cam.x / tsz)), int(floor(cam.z / tsz)))
	for dx in range(-r, r + 1):
		for dz in range(-r, r + 1):
			var k := Vector2i(c.x + dx, c.y + dz)
			if _tiles.has(k) or _tile_tasks.has(k):
				continue
			var path := "%s/t/%d_%d.bin" % [root, k.x, k.y]
			if not FileAccess.file_exists(path):
				_tiles[k] = true
				continue
			var key := k
			_tile_tasks[k] = LoaderWatch.add_task(func() -> void:
				var cells := parse_tile(FileAccess.get_file_as_bytes(path), CELL)
				_mutex.lock()
				_tile_out[key] = cells
				_mutex.unlock(), false, "propcol tile")
	for k in _tiles.keys():
		if absi(k.x - c.x) > r + 1 or absi(k.y - c.y) > r + 1:
			_drop_tile(k, tsz)

func _poll_tiles() -> void:
	for k in _tile_tasks.keys():
		if not WorkerThreadPool.is_task_completed(_tile_tasks[k]):
			continue
		WorkerThreadPool.wait_for_task_completion(_tile_tasks[k])
		_tile_tasks.erase(k)
		_mutex.lock()
		var cells: Dictionary = _tile_out.get(k, {})
		_tile_out.erase(k)
		_mutex.unlock()
		_tiles[k] = true
		stats["tiles"] += 1
		for ck in cells:
			if _cells.has(ck):
				# (a cell on a tile edge: placements from two tiles)
				var a: Dictionary = _cells[ck]
				var b: Dictionary = cells[ck]
				(a["p"] as Array).append_array(b["p"])
				var q: PackedFloat32Array = a["q"]
				q.append_array(b["q"])
				a["q"] = q
				if _active.has(ck):
					_free_cell(ck)
			else:
				_cells[ck] = cells[ck]
		stats["cells"] = _cells.size()

func _drop_tile(k: Vector2i, tsz: float) -> void:
	_tiles.erase(k)
	var n := int(round(tsz / CELL))
	for i in n:
		for j in n:
			var ck := Vector2i(k.x * n + i, k.y * n + j)
			if _active.has(ck):
				_free_cell(ck)
			_cells.erase(ck)
	stats["cells"] = _cells.size()

## A "QPC1" tile -> {16 m cell: {"p": [[archetype, flags, Transform3D] ...], "q": primitives (QROW floats each)}}
## (a placement's cell: its origin's; a primitive's: its centre's).
static func parse_tile(b: PackedByteArray, cell: float) -> Dictionary:
	var out := {}
	if b.size() < 12 or b.slice(0, 4).get_string_from_ascii() != "QPC1":
		return out
	var n := b.decode_u32(4)
	var k := b.decode_u32(8)
	var f := b.slice(12).to_float32_array()
	if f.size() < n * PROW + k * QROW:
		return out
	for i in n:
		var o := i * PROW
		var xf := Transform3D(Vector3(f[o + 2], f[o + 3], f[o + 4]), Vector3(f[o + 5], f[o + 6], f[o + 7]),
			Vector3(f[o + 8], f[o + 9], f[o + 10]), Vector3(f[o + 11], f[o + 12], f[o + 13]))
		var ck := Vector2i(int(floor(xf.origin.x / cell)), int(floor(xf.origin.z / cell)))
		if not out.has(ck):
			out[ck] = {"p": [], "q": PackedFloat32Array()}
		# (the entity's scale: GTA scaleXY on Godot x / z, scaleZ on Godot y; the shapes are scaled, the frame not)
		var sc := Vector2(snappedf(xf.basis.x.length(), SCALE_STEP), snappedf(xf.basis.y.length(), SCALE_STEP))
		(out[ck]["p"] as Array).append([int(f[o]), int(f[o + 1]), xf.orthonormalized(), sc])
	for i in k:
		var o := n * PROW + i * QROW
		var mx := (f[o + 2] + f[o + 5]) * 0.5
		var mz := (f[o + 4] + f[o + 7]) * 0.5
		var ck := Vector2i(int(floor(mx / cell)), int(floor(mz / cell)))
		if not out.has(ck):
			out[ck] = {"p": [], "q": PackedFloat32Array()}
		var q: PackedFloat32Array = out[ck]["q"]
		q.append_array(f.slice(o, o + QROW))
		out[ck]["q"] = q
	return out

# -- cells ------------------------------------------------------------------------------------------------------------

## The cells that want a body: within ACTIVE_R of the camera, and of the points along its velocity for AHEAD_S.
func wanted_cells(cam: Vector3, vel: Vector3) -> Dictionary:
	var want := {}
	var pts: Array[Vector3] = [cam]
	var ahead := Vector3(vel.x, 0.0, vel.z) * AHEAD_S
	var steps := int(ceil(ahead.length() / CELL))
	for i in range(1, steps + 1):
		pts.append(cam + ahead * (float(i) / steps))
	var r := int(ceil(ACTIVE_R / CELL))
	for p in pts:
		var c := Vector2i(int(floor(p.x / CELL)), int(floor(p.z / CELL)))
		for dx in range(-r, r + 1):
			for dz in range(-r, r + 1):
				var k := Vector2i(c.x + dx, c.y + dz)
				var ctr := Vector2((k.x + 0.5) * CELL, (k.y + 0.5) * CELL)
				if ctr.distance_to(Vector2(p.x, p.z)) <= ACTIVE_R + CELL * 0.71:
					want[k] = ctr.distance_squared_to(Vector2(cam.x, cam.z))
	return want

func _activate(cam: Vector3) -> void:
	var want := wanted_cells(cam, _vel)
	var todo: Array = []
	for k in want:
		if not _active.has(k) and _cells.has(k):
			todo.append(k)
	todo.sort_custom(func(a, b): return want[a] < want[b])
	var budget := [SHAPES_PER_FRAME]
	for i in mini(todo.size(), CELLS_PER_FRAME):
		_build_cell(todo[i], budget)
		if budget[0] <= 0:
			break
	var keep_r := ACTIVE_R + DROP_PAD + CELL
	for k in _active.keys():
		if want.has(k):
			continue
		var ctr := Vector2((k.x + 0.5) * CELL, (k.y + 0.5) * CELL)
		if ctr.distance_to(Vector2(cam.x, cam.z)) > keep_r:
			_free_cell(k)

func _space() -> RID:
	return get_world_3d().space

func _body(layer: int) -> RID:
	var b := PhysicsServer3D.body_create()
	PhysicsServer3D.body_set_mode(b, PhysicsServer3D.BODY_MODE_STATIC)
	PhysicsServer3D.body_set_collision_layer(b, layer)
	PhysicsServer3D.body_set_collision_mask(b, 0)
	PhysicsServer3D.body_set_state(b, PhysicsServer3D.BODY_STATE_TRANSFORM, Transform3D.IDENTITY)
	PhysicsServer3D.body_attach_object_instance_id(b, get_instance_id())
	PhysicsServer3D.body_set_space(b, _space())
	return b

func _build_cell(k: Vector2i, budget: Array) -> void:
	var c: Dictionary = _cells[k]
	var world := RID()
	var foot := RID()
	var n := 0
	for pl in c["p"]:
		var ai: int = pl[0]
		var xf: Transform3D = pl[2]
		var foot_only := (int(pl[1]) & P_FOOT_ONLY) != 0
		if foot_only and _moved.has(_okey(xf.origin)):
			continue
		var shapes := _shapes_of(ai, pl[3] if pl.size() > 3 else Vector2.ONE, budget)
		for s in shapes:
			var mk: int = s[2]
			if (mk & (MASK_PED | MASK_VEH)) == 0:
				continue
			var layer := FOOT_LAYER if foot_only or (mk & MASK_VEH) == 0 else 1
			if layer == 1:
				if not world.is_valid():
					world = _body(1)
				PhysicsServer3D.body_add_shape(world, (s[0] as Shape3D).get_rid(), xf * (s[1] as Transform3D))
			else:
				if not foot.is_valid():
					foot = _body(FOOT_LAYER)
				PhysicsServer3D.body_add_shape(foot, (s[0] as Shape3D).get_rid(), xf * (s[1] as Transform3D))
			n += 1
	var q: PackedFloat32Array = c["q"]
	for i in range(0, q.size(), QROW):
		var mk := int(q[i + 1])
		if (mk & (MASK_PED | MASK_VEH)) == 0:
			continue
		var sx := prim_shape(q, i, _prim_shapes)
		var layer := 1 if (mk & MASK_VEH) != 0 else FOOT_LAYER
		if layer == 1:
			if not world.is_valid():
				world = _body(1)
			PhysicsServer3D.body_add_shape(world, (sx[0] as Shape3D).get_rid(), sx[1])
		else:
			if not foot.is_valid():
				foot = _body(FOOT_LAYER)
			PhysicsServer3D.body_add_shape(foot, (sx[0] as Shape3D).get_rid(), sx[1])
		n += 1
	_active[k] = [world, foot, n]
	stats["built"] += 1
	stats["bodies"] += int(world.is_valid()) + int(foot.is_valid())
	stats["shapes"] += n

func _free_cell(k: Vector2i) -> void:
	var a: Array = _active.get(k, [])
	_active.erase(k)
	if a.is_empty():
		return
	for i in 2:
		var b: RID = a[i]
		if b.is_valid():
			PhysicsServer3D.free_rid(b)
			stats["bodies"] -= 1
	stats["shapes"] -= int(a[2])
	stats["freed"] += 1

static func _okey(o: Vector3) -> Vector3i:
	return Vector3i(roundi(o.x * 20.0), roundi(o.y * 20.0), roundi(o.z * 20.0))

## BreakableProps: the placement at `origin` broke or moves as a body (`moved`), or is back on the map.
func prop_moved(origin: Vector3, moved: bool) -> void:
	var key := _okey(origin)
	if moved == _moved.has(key):
		return
	if moved:
		_moved[key] = true
	else:
		_moved.erase(key)
	stats["moved"] = _moved.size()
	var ck := Vector2i(int(floor(origin.x / CELL)), int(floor(origin.z / CELL)))
	if _active.has(ck):
		_free_cell(ck)   # (rebuilt next step without / with it)

# -- shapes -----------------------------------------------------------------------------------------------------------

const SCALE_STEP := 0.02

## The archetype's shapes at an entity scale (x: GTA scaleXY, y: scaleZ) ([Shape3D, Transform3D in its frame, mask]),
## made once per archetype and scale.
func _shapes_of(ai: int, sc: Vector2, budget: Array) -> Array:
	var unit := absf(sc.x - 1.0) < SCALE_STEP and absf(sc.y - 1.0) < SCALE_STEP
	var key: Variant = ai if unit else "%d|%d|%d" % [ai, roundi(sc.x / SCALE_STEP), roundi(sc.y / SCALE_STEP)]
	var s: Variant = _arch_shapes.get(key)
	if s != null:
		return s
	var out: Array = []
	var s3 := Vector3.ONE if unit else Vector3(sc.x, sc.y, sc.x)
	if ai >= 0 and ai < _arch.size():
		for sd in ((_arch[ai] as Dictionary).get("shapes", []) as Array):
			var r := make_shape(sd, _tris, s3)
			if not r.is_empty():
				out.append(r)
	budget[0] -= out.size()
	_arch_shapes[key] = out
	return out

## A shape doc -> [Shape3D, Transform3D, mask] ([] when it has nothing to collide with); `scale` the entity's along
## the archetype frame's axes (the shape's position and size scale with it, its rotation does not).
static func make_shape(sd: Dictionary, tris: PackedByteArray, scale := Vector3.ONE) -> Array:
	var kind := str(sd.get("kind", ""))
	var xf := PedRagdoll.xf12(sd["xf"]) if sd.has("xf") else Transform3D.IDENTITY
	var mk := int(sd.get("m", 3))
	var scaled := not scale.is_equal_approx(Vector3.ONE)
	if kind == "mesh":
		var o := int(sd.get("o", 0))
		var n := int(sd.get("n", 0))
		if n <= 0 or (o + n) * 36 > tris.size():
			return []
		var f := tris.slice(o * 36, (o + n) * 36).to_float32_array()
		var faces := PackedVector3Array()
		faces.resize(n * 3)
		for i in n * 3:
			faces[i] = xf * Vector3(f[i * 3], f[i * 3 + 1], f[i * 3 + 2]) * scale
		var cs := ConcavePolygonShape3D.new()
		cs.backface_collision = true
		cs.set_faces(faces)
		return [cs, Transform3D.IDENTITY, mk]
	if not kind in ["box", "sphere", "capsule", "cylinder"]:
		return []
	if not scaled:
		return [PedRagdoll._make_shape(sd), xf, mk]
	var b := xf.basis.orthonormalized()
	# (the scale along each of the shape's own axes)
	var lx := (b.x * scale).length()
	var ly := (b.y * scale).length()
	var lz := (b.z * scale).length()
	var d := sd.duplicate()
	match kind:
		"box":
			var sz: Array = sd.get("size", [0.1, 0.1, 0.1])
			d["size"] = [float(sz[0]) * lx, float(sz[1]) * ly, float(sz[2]) * lz]
		"sphere":
			d["radius"] = float(sd.get("radius", 0.1)) * maxf(lx, maxf(ly, lz))
		_:
			d["radius"] = float(sd.get("radius", 0.1)) * (lx + lz) * 0.5
			d["half"] = float(sd.get("half", 0.1)) * ly
	return [PedRagdoll._make_shape(d), Transform3D(b, xf.origin * scale), mk]

## A map primitive row (kind 1 sphere / 2 capsule / 4 cylinder, mask, a, b, radius; world) -> [Shape3D, Transform3D]
## (shapes shared by size: `cache`).
static func prim_shape(q: PackedFloat32Array, i: int, cache: Dictionary) -> Array:
	var kind := int(q[i])
	var a := Vector3(q[i + 2], q[i + 3], q[i + 4])
	var b := Vector3(q[i + 5], q[i + 6], q[i + 7])
	var r := maxf(q[i + 8], 0.02)
	var ln := a.distance_to(b)
	var mid := (a + b) * 0.5
	if kind == 1 or ln < 1e-3:
		var key := "s%d" % roundi(r * 100.0)
		if not cache.has(key):
			var s := SphereShape3D.new()
			s.radius = r
			cache[key] = s
		return [cache[key], Transform3D(Basis.IDENTITY, mid)]
	var y := (b - a) / ln
	var side := y.cross(Vector3.UP if absf(y.y) < 0.9 else Vector3.RIGHT).normalized()
	var basis := Basis(side, y, side.cross(y).normalized())
	var key := "%s%d_%d" % ["c" if kind == 2 else "y", roundi(r * 100.0), roundi(ln * 100.0)]
	if not cache.has(key):
		if kind == 2:
			var c := CapsuleShape3D.new()
			c.radius = r
			c.height = ln + 2.0 * r
			cache[key] = c
		else:
			var y3 := CylinderShape3D.new()
			y3.radius = r
			y3.height = maxf(ln, 0.02)
			cache[key] = y3
	return [cache[key], Transform3D(basis, mid)]

func active_cells() -> int:
	return _active.size()
