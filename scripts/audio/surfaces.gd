class_name GtaSurfaces
extends RefCounted
## What is underfoot / under the tyres: the game's collision material (materials.dat row)
## from gamedata/audio/surfaces (converter/gta5/audio_surfaces.py: the topmost upward-facing
## static collision triangle per 1 m cell, 128 m tiles) and its audio settings from
## world_audio.json "materials" (CollisionMaterialSettings am_base_<name>).
## One layer only: under a bridge or an overhang the deck above is what the grid holds; a
## query whose stored surface is more than 1 m above the point, or a cell without collision,
## takes the nearest cell within 2 m, else the last good answer, else DEFAULT.

const Bank := preload("res://scripts/audio/gta_audio_bank.gd")
const TILE := 128
const NOZ := -32768
const MAX_TILES := 48

static var _tiles: Dictionary = {}       # "tx_ty" -> {mat: PackedByteArray, dz: PackedByteArray, rows: {}} or {}
static var _order: Array = []
static var _materials: Array = []
static var _by_name: Dictionary = {}
static var last_row := 0

static func materials() -> Array:
	if _materials.is_empty():
		var d: Variant = Bank.load_json("world_audio.json")
		_materials = d.get("materials", []) if d is Dictionary else []
		for m in _materials:
			_by_name[str(m["name"])] = m
	return _materials

static func material(row: int) -> Dictionary:
	var ms := materials()
	return ms[row] if row >= 0 and row < ms.size() else (ms[0] if not ms.is_empty() else {})

static func material_named(name: String) -> Dictionary:
	materials()
	return _by_name.get(name, material(0))

## Tiles load on a WorkerThreadPool task (decompressing one costs ~7 ms on the desktop, a frame on
## the Quest): until it is in, the tile reads as unknown (the last good material is used).
## `sync` loads at once (tests, tools).
static var sync := false
static var _lock := Mutex.new()
static var _pending: Dictionary = {}     # key -> task id
static var _ready: Dictionary = {}       # key -> tile dict, filled by the worker

static func _load(key: String) -> Dictionary:
	var path := Bank.ROOT + "/surfaces/" + key + ".bin"
	var t := {}
	if FileAccess.file_exists(path):
		var b := FileAccess.get_file_as_bytes(path)
		var n := b.decode_u32(0)
		t["mat"] = b.slice(4, 4 + n).decompress(TILE * TILE, FileAccess.COMPRESSION_DEFLATE)
		t["dz"] = b.slice(4 + n).decompress(TILE * TILE * 2, FileAccess.COMPRESSION_DEFLATE)
		t["rows"] = {}
	return t

static func _tile(tx: int, ty: int) -> Dictionary:
	var key := "%d_%d" % [tx, ty]
	if _tiles.has(key):
		return _tiles[key]
	var t: Variant = null
	if sync:
		t = _load(key)
	else:
		_lock.lock()
		if _ready.has(key):
			t = _ready[key]
			_ready.erase(key)
		_lock.unlock()
		if t == null:
			if not _pending.has(key):
				_pending[key] = LoaderWatch.add_task(func() -> void:
					var d := _load(key)
					_lock.lock()
					_ready[key] = d
					_lock.unlock())
			return {}
		FrameProbe.wait_task(_pending[key], "surfaces")
		_pending.erase(key)
	_tiles[key] = t
	_order.append(key)
	if _order.size() > MAX_TILES:
		_tiles.erase(_order.pop_front())
	return t

## Height (m) of the stored surface of a cell, NAN for none (prefix sum of the row's steps).
static func _height(t: Dictionary, i: int, j: int) -> float:
	var rows: Dictionary = t["rows"]
	if not rows.has(j):
		var dz: PackedByteArray = t["dz"]
		var row := PackedFloat32Array()
		row.resize(TILE)
		var acc := 0
		for k in TILE:
			var d := dz.decode_s16((j * TILE + k) * 2)
			if d == NOZ:
				row[k] = NAN
				acc = 0
			else:
				acc += d
				row[k] = acc * 0.5
		rows[j] = row
	return (rows[j] as PackedFloat32Array)[i]

static func _cell(x: float, y: float, z: float) -> int:
	var tx := floori(x / TILE)
	var ty := floori(y / TILE)
	var t := _tile(tx, ty)
	if t.is_empty():
		return -1
	var i := clampi(floori(x - tx * TILE), 0, TILE - 1)
	var j := clampi(floori(y - ty * TILE), 0, TILE - 1)
	var m: int = (t["mat"] as PackedByteArray)[j * TILE + i]
	if m == 0:
		return -1
	var h := _height(t, i, j)
	if not is_nan(z) and not is_nan(h) and h > z + 1.0:
		return -1
	return m - 1

## materials.dat row under a GTA-space point (x, y, z = the feet / the wheels' contact).
## row_at without touching the footsteps' last good answer (impacts, casings): -1 when unknown.
static func row_near(p: Vector3) -> int:
	var r := _cell(p.x, p.y, p.z)
	if r < 0:
		for o in [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]:
			r = _cell(p.x + o.x, p.y + o.y, p.z)
			if r >= 0:
				break
	return r

static func row_at(p: Vector3) -> int:
	var r := _cell(p.x, p.y, p.z)
	if r < 0:
		for o in [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1), Vector2(2, 0), Vector2(-2, 0), Vector2(0, 2), Vector2(0, -2)]:
			r = _cell(p.x + o.x, p.y + o.y, p.z)
			if r >= 0:
				break
	if r < 0:
		return last_row
	last_row = r
	return r

static func at(p: Vector3) -> Dictionary:
	return material(row_at(p))

## Height (GTA z, m) of the stored surface under (x, y), NAN when the grid has none.
static func height_at(x: float, y: float) -> float:
	var tx := floori(x / TILE)
	var ty := floori(y / TILE)
	var t := _tile(tx, ty)
	if t.is_empty():
		return NAN
	return _height(t, clampi(floori(x - tx * TILE), 0, TILE - 1), clampi(floori(y - ty * TILE), 0, TILE - 1))
