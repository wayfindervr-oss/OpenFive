extends RefCounted
## Missions round 31: petrol on the ground and the fires the scripts own.
##
## The jerry can (WEAPON_PETROLCAN, 883325847) pours petrol while its ped fires it: the game lays its petrol trail
## decals (decals.dat 9050-9059: fxdecal_petrol_trail, a 1 x 4 atlas) on the ground in front of the can, and a fire
## that reaches the petrol runs along it. chinese2 (Crystal Maze) tracks its own trail (the pour point near each
## blipped point), starts its spread when GET_CLOSEST_FIRE_POS finds a fire near a poured point (its own script fires
## along the trail then), and counts the burning points with GET_NUMBER_OF_FIRES_IN_RANGE.
##
## What is kept (GTA coordinates, so the headless harness and the VR game answer the same):
##   decals  every POUR_SPACING_M of poured ground, MAX_DECALS at most (the oldest goes: a pool), each wet,
##           burning (BURN_S) or burnt (dropped)
##   fires   script fires (START_SCRIPT_FIRE / REMOVE_SCRIPT_FIRE) and the burning decals
## Ignition: a bullet that hits the ground (CombatHits) within IGNITE_SHOT_M of wet petrol, an explosion
## (ScriptExplosions) within IGNITE_EXPLOSION_M, or a fire (script fire, CombatFire) within IGNITE_FIRE_M. A burning
## decal lights the wet ones within SPREAD_M after SPREAD_S. INFERRED (the game's CFire / petrol code is not public):
## every distance and time here.
##
## Visuals (only with a scene parent: the headset / desktop game): the petrol decal texture from the player's files
## (gamedata/weapons/decals/fxdecal_petrol_trail.png, converter/weapon_impacts.py) on pooled Decal nodes, and the
## game's core fire_map_quick effect on a burning decal (one per FIRE_FX_EVERY decals, at most MAX_FIRE_FX). Nothing
## runs per frame while there is no petrol and no fire (tick returns at once).

const POUR_SPACING_M := 0.3
const POUR_RIGHT_M := 0.35      ## the can's nozzle to the right of the can (chinese2 0x105A5 offsets its pour point 0.35 m on x)
const MAX_DECALS := 400
const DECAL_SIZE_M := 0.6
const BURN_S := 10.0
const SPREAD_M := 0.75
const SPREAD_S := 0.25         ## s for the fire to run SPREAD_M along the petrol (~3 m/s)
const IGNITE_SHOT_M := 0.6
const IGNITE_EXPLOSION_M := 2.0
const IGNITE_FIRE_M := 0.75
const CELL := 2.0
const MAX_FIRE_FX := 12
const FIRE_FX_EVERY := 4
const DECAL_TEX := "res://gamedata/weapons/decals/fxdecal_petrol_trail.png"
const FIRE_HANDLE_BASE := 0x46490000

const WET := 0
const BURNING := 1

static var decals: Array = []      ## [Vector3 GTA, state, burn time left, spread timer, fx handle, Decal node]
static var _grid := {}             ## cell -> PackedInt32Array of decal indices (rebuilt when decals drop)
static var script_fires := {}      ## handle -> {pos (GTA), fx}
static var _next_fire := FIRE_HANDLE_BASE
static var _last_pour := Vector3.INF
static var _burning_n := 0
static var _fx_n := 0
static var parent_ref: WeakRef = weakref(null)   ## the scene parent for visuals (ScriptHost's parent), null headless
static var _tex: Texture2D = null
static var _tex_tried := false
static var _pool: Array = []       ## free Decal nodes

static func reset() -> void:
	for d in decals:
		_free_visual(d)
	decals.clear()
	_grid.clear()
	for h in script_fires:
		_stop_fx(int(script_fires[h].get("fx", 0)))
	script_fires.clear()
	_last_pour = Vector3.INF
	_burning_n = 0

static func active() -> bool:
	return not decals.is_empty() or not script_fires.is_empty()

static func _cell(x: float, y: float) -> int:
	return int(floor(x / CELL)) * 65536 + int(floor(y / CELL))

static func _rebuild_grid() -> void:
	_grid.clear()
	for i in decals.size():
		var p: Vector3 = decals[i][0]
		var k := _cell(p.x, p.y)
		if not _grid.has(k):
			_grid[k] = PackedInt32Array()
		_grid[k].append(i)

## Indices of the decals within r (2D, and within 2 m of height) of a GTA point.
static func _near(p: Vector3, r: float) -> PackedInt32Array:
	var out := PackedInt32Array()
	for cx in range(int(floor((p.x - r) / CELL)), int(floor((p.x + r) / CELL)) + 1):
		for cy in range(int(floor((p.y - r) / CELL)), int(floor((p.y + r) / CELL)) + 1):
			var c = _grid.get(cx * 65536 + cy, null)
			if c == null:
				continue
			for i in c:
				var q: Vector3 = decals[i][0]
				if Vector2(q.x - p.x, q.y - p.y).length() <= r and absf(q.z - p.z) <= 2.0:
					out.append(i)
	return out

## Petrol poured onto the ground at a GTA point (the ground under the can's spout): a decal every POUR_SPACING_M.
static func pour(p: Vector3) -> void:
	if _last_pour != Vector3.INF and _last_pour.distance_to(p) < POUR_SPACING_M:
		return
	if not _near(p, POUR_SPACING_M * 0.5).is_empty():
		_last_pour = p
		return
	_last_pour = p
	if decals.size() >= MAX_DECALS:
		var old: Array = decals.pop_front()
		_free_visual(old)
		if int(old[1]) == BURNING:
			_burning_n -= 1
		decals.append([p, WET, 0.0, 0.0, 0, null])
		_rebuild_grid()
	else:
		decals.append([p, WET, 0.0, 0.0, 0, null])
		var k := _cell(p.x, p.y)
		if not _grid.has(k):
			_grid[k] = PackedInt32Array()
		_grid[k].append(decals.size() - 1)
	_show_decal(decals[decals.size() - 1])

## Any petrol (wet or burning) within r of a GTA point.
static func in_range(p: Vector3, r: float) -> bool:
	return not _near(p, r).is_empty()

## Wet petrol within r of a GTA point catches fire; true when some did.
static func ignite(p: Vector3, r: float) -> bool:
	var lit := false
	for i in _near(p, r):
		if int(decals[i][1]) == WET:
			_light(i)
			lit = true
	return lit

static func _light(i: int) -> void:
	var d: Array = decals[i]
	d[1] = BURNING
	d[2] = BURN_S
	d[3] = SPREAD_S
	_burning_n += 1
	if _fx_n < MAX_FIRE_FX and i % FIRE_FX_EVERY == 0:
		d[4] = _start_fx(d[0])

## A bullet hit the ground at a Godot point (CombatHits, the world branch).
static func bullet_at_godot(pos: Vector3) -> void:
	if decals.is_empty():
		return
	ignite(Vector3(pos.x, -pos.z, pos.y), IGNITE_SHOT_M)

## A script fire (START_SCRIPT_FIRE): a handle; it burns until REMOVE_SCRIPT_FIRE.
static func start_fire(p: Vector3) -> int:
	_next_fire += 1
	script_fires[_next_fire] = {"pos": p, "fx": _start_fx(p) if _fx_n < MAX_FIRE_FX else 0}
	return _next_fire

static func remove_fire(h: int) -> void:
	if script_fires.has(h):
		_stop_fx(int(script_fires[h].get("fx", 0)))
		script_fires.erase(h)

## The fire nearest a GTA point (script fires, burning petrol, the combat fires), Vector3.INF when none burns.
static func closest_fire(p: Vector3, combat_fires: Array = []) -> Vector3:
	var best := Vector3.INF
	var bd := INF
	for h in script_fires:
		var q: Vector3 = script_fires[h]["pos"]
		if q.distance_to(p) < bd:
			bd = q.distance_to(p)
			best = q
	if _burning_n > 0:
		for d in decals:
			if int(d[1]) == BURNING and (d[0] as Vector3).distance_to(p) < bd:
				bd = (d[0] as Vector3).distance_to(p)
				best = d[0]
	for q in combat_fires:
		if (q as Vector3).distance_to(p) < bd:
			bd = (q as Vector3).distance_to(p)
			best = q
	return best

## Burning, spreading and the ignition sources (ScriptHost._process); explosions: [GTA Vector3], fires: [GTA Vector3].
static func tick(delta: float, explosions: Array, combat_fires: Array) -> void:
	if decals.is_empty():
		return
	for e in explosions:
		ignite(e, IGNITE_EXPLOSION_M)
	for q in combat_fires:
		ignite(q, IGNITE_FIRE_M)
	for h in script_fires:
		ignite(script_fires[h]["pos"], IGNITE_FIRE_M)
	if _burning_n <= 0:
		return
	var dropped := false
	var spread: Array = []
	for d in decals:
		if int(d[1]) != BURNING:
			continue
		d[2] = float(d[2]) - delta
		d[3] = float(d[3]) - delta
		if float(d[3]) <= 0.0:
			spread.append(d[0])
			d[3] = INF   # (it has lit its neighbours)
		if float(d[2]) <= 0.0:
			dropped = true
	for p in spread:
		ignite(p, SPREAD_M)
	if dropped:
		var keep: Array = []
		for d in decals:
			if int(d[1]) == BURNING and float(d[2]) <= 0.0:
				_burning_n -= 1
				_free_visual(d)
				continue
			keep.append(d)
		decals = keep
		_rebuild_grid()

# -- visuals (scene only) ---------------------------------------------------------------------------------------------
static func _parent() -> Node:
	var p = parent_ref.get_ref()
	return p if p is Node and (p as Node).is_inside_tree() else null

static func _show_decal(d: Array) -> void:
	var par := _parent()
	if par == null:
		return
	if not _tex_tried:
		_tex_tried = true
		# (read raw, as the delta packs carry it: no editor import needed; the atlas's first cell, decals.dat gives
		# fxdecal_petrol_trail 1 row x 4 columns; cut once)
		var bytes := FileAccess.get_file_as_bytes(DECAL_TEX) if FileAccess.file_exists(DECAL_TEX) else PackedByteArray()
		if not bytes.is_empty():
			var img := Image.new()
			if img.load_png_from_buffer(bytes) == OK:
				if img.is_compressed():
					img.decompress()
				_tex = ImageTexture.create_from_image(img.get_region(Rect2i(0, 0, img.get_width() / 4, img.get_height())))
	if _tex == null:
		return
	var n: Decal = _pool.pop_back() if not _pool.is_empty() else null
	if n == null or not is_instance_valid(n):
		n = Decal.new()
		n.texture_albedo = _tex
		n.size = Vector3(DECAL_SIZE_M, 0.5, DECAL_SIZE_M)
		n.cull_mask = 1
		n.distance_fade_enabled = true
		n.distance_fade_begin = 30.0
		n.distance_fade_length = 10.0
		par.add_child(n)
	n.visible = true
	var p: Vector3 = d[0]
	n.global_position = Vector3(p.x, p.z, -p.y)
	n.rotation = Vector3(0.0, randf() * TAU, 0.0)
	d[5] = n

static func _free_visual(d: Array) -> void:
	_stop_fx(int(d[4]))
	d[4] = 0
	var n = d[5]
	if is_instance_valid(n) and n is Decal:
		(n as Decal).visible = false
		_pool.append(n)
	d[5] = null

## PtfxManager, loaded when first needed (scenes only: the headless harness never compiles the fx scripts, which
## need the Game autoload)
static func _ptfx(par: Node) -> Object:
	return load("res://scripts/fx/ptfx_manager.gd").of(par)

static func _start_fx(p: Vector3) -> int:
	var par := _parent()
	if par == null:
		return 0
	var at := Transform3D(Basis(), Vector3(p.x, p.z, -p.y))
	var h := int(_ptfx(par).start("core", "fire_map_quick", at, 1.0, true))
	if h != 0:
		_fx_n += 1
	return h

static func _stop_fx(h: int) -> void:
	if h == 0:
		return
	var par := _parent()
	if par != null:
		_ptfx(par).stop(h)
	_fx_n = maxi(0, _fx_n - 1)
