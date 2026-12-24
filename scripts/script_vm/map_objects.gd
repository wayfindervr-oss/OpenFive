class_name MapObjects
extends RefCounted
## Map-placed objects that scripts look up by model (converter: python -m gta5.mapobjects ->
## gamedata/map_objects.json): every placement of the models story scripts pass to
## GET_CLOSEST_OBJECT_OF_TYPE / DOES_OBJECT_OF_TYPE_EXIST_AT_COORDS / the door natives, outside
## entities and interior (MLO) entities alike, in GTA world coordinates with their heading.
## ScriptHost registers a placement as an entity the first time a script asks for it (a logical
## node, or the streamer's node when the world is loaded), so the script gets a stable handle.

const PATH := "res://gamedata/map_objects.json"

static var _doc := {}
static var _loaded := false

static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	var t := FileAccess.get_file_as_string(PATH)
	if t.is_empty():
		return
	var d = JSON.parse_string(t)
	if d is Dictionary:
		_doc = d.get("models", {})

static func available() -> bool:
	_ensure()
	return not _doc.is_empty()

## The nearest placement of a model within radius of a GTA position: [x, y, z, heading], or [] when none.
## Slack on a query's radius for the map's placements (INFERRED, missions round 23): lester1 looks for its prototype
## case within 0.5 m of (-1053.66, -231.77, 43.99) (0x1E176) and our placement of it inside Lifeinvader's office
## (an MLO child: the instance's transform applied to the archetype's entity) lies 0.507 m away.
const PLACEMENT_SLACK := 0.1

static func nearest(model_hash: int, at: Vector3, radius: float) -> Array:
	_ensure()
	var e: Dictionary = _doc.get("%08x" % (model_hash & 0xFFFFFFFF), {})
	var best := []
	var bd := (radius + PLACEMENT_SLACK) * (radius + PLACEMENT_SLACK)
	var list: Array = e.get("at", [])
	if not OLD_SCAN and list.size() >= GRID_MIN:
		# (main-thread round 6: the grid below; the same order, so the same placement on a tie)
		for i in _near_idx("%08x" % (model_hash & 0xFFFFFFFF), list, at, radius + PLACEMENT_SLACK):
			var q: Array = list[i]
			var dq := Vector3(q[0], q[1], q[2]).distance_squared_to(at)
			if dq <= bd:
				bd = dq
				best = q
		return best
	for p in list:
		var d := Vector3(p[0], p[1], p[2]).distance_squared_to(at)
		if d <= bd:
			bd = d
			best = p
	return best

## Every placement of a model within radius of a GTA position ([[x, y, z, heading], ...]).
static func all_near(model_hash: int, at: Vector3, radius: float) -> Array:
	_ensure()
	var key := "%08x" % (model_hash & 0xFFFFFFFF)
	var e: Dictionary = _doc.get(key, {})
	var out := []
	var r2 := radius * radius
	var list: Array = e.get("at", [])
	if OLD_SCAN or list.size() < GRID_MIN:
		for p in list:
			if Vector3(p[0], p[1], p[2]).distance_squared_to(at) <= r2:
				out.push_back(p)
		return out
	# main-thread round 6 (11-15): the model's placements in GRID_CELL cells (GTA x, y), made once per model. ScriptBrains
	# asks every object brain's model around the player every 10 frames (the wall lights' 3,787 placements, the barrels'
	# 1,816 ...): only the cells the query's square reaches are tested, in the list's order (the indices sorted), with
	# the same exact distance test: the same placements in the same order. QC_OLD_MAPOBJ_SCAN=1: the whole list.
	for i in _near_idx(key, list, at, radius):
		var p: Array = list[i]
		if Vector3(p[0], p[1], p[2]).distance_squared_to(at) <= r2:
			out.push_back(p)
	return out

## The indices (ascending: the list's order) of the placements in the cells the square at +- radius reaches.
static func _near_idx(key: String, list: Array, at: Vector3, radius: float) -> PackedInt32Array:
	var g: Dictionary = _grid_of(key, list)
	var c0 := Vector2i(floori((at.x - radius) / GRID_CELL), floori((at.y - radius) / GRID_CELL))
	var c1 := Vector2i(floori((at.x + radius) / GRID_CELL), floori((at.y + radius) / GRID_CELL))
	var idx := PackedInt32Array()
	if c1.x - c0.x > 64 or c1.y - c0.y > 64:
		# (a huge radius: every placement)
		idx.resize(list.size())
		for i in list.size():
			idx[i] = i
		return idx
	for cx in range(c0.x, c1.x + 1):
		for cy in range(c0.y, c1.y + 1):
			var cell: Variant = g.get(Vector2i(cx, cy))
			if cell != null:
				idx.append_array(cell)
	idx.sort()
	return idx

static var OLD_SCAN := OS.get_environment("QC_OLD_MAPOBJ_SCAN") == "1"
const GRID_CELL := 64.0
const GRID_MIN := 32            ## shorter lists are scanned whole
static var _grids := {}         ## model key -> [the list it was made from, {Vector2i: PackedInt32Array}]

static func _grid_of(key: String, list: Array) -> Dictionary:
	var gg: Variant = _grids.get(key)
	if gg != null and is_same(gg[0], list) and int(gg[2]) == list.size():
		return gg[1]
	var g := {}
	for i in list.size():
		var p: Array = list[i]
		var c := Vector2i(floori(float(p[0]) / GRID_CELL), floori(float(p[1]) / GRID_CELL))
		var a: Variant = g.get(c)
		if a == null:
			g[c] = PackedInt32Array([i])
		else:
			var pa: PackedInt32Array = a   # (a packed array is a value: appended and stored back)
			pa.append(i)
			g[c] = pa
	_grids[key] = [list, g, list.size()]
	return g

## Model name of a hash ("" when not indexed).
static func model_name(model_hash: int) -> String:
	_ensure()
	return str(_doc.get("%08x" % (model_hash & 0xFFFFFFFF), {}).get("name", ""))
