extends RefCounted
## Missions round 28: the map's scenario points for the scripts' scenario queries (DOES_SCENARIO_EXIST_IN_AREA,
## DOES_SCENARIO_OF_TYPE_EXIST_IN_AREA). Every story region's point (converter/script_scenarios.py:
## gamedata/population/script_scenarios/t<i>_<j>.json, [type, x, y, z] in GTA coordinates, tiles of index.json's "tile"
## m); a tile is read once, when a query first reaches it. Without that index the population tiles' own points (the
## types the ambient peds play) answer. A point exists whatever its hours (the hours gate the ambient spawns) and
## none is taken by a ped here, so a point is always free.

const PopData := preload("res://scripts/population/pop_data.gd")
const DIR := "res://gamedata/population/script_scenarios"

static var _index = null
static var _tiles := {}   ## tile name -> Array of [type upper, Vector3 GTA]

static func _idx() -> Dictionary:
	if _index == null:
		_index = {}
		var p := DIR.path_join("index.json")
		if FileAccess.file_exists(p):
			var d = JSON.parse_string(FileAccess.get_file_as_string(p))
			if d is Dictionary:
				_index = d
	return _index

static func _rows(path: String, key: String) -> Array:
	var out: Array = []
	if FileAccess.file_exists(path):
		var d = JSON.parse_string(FileAccess.get_file_as_string(path))
		if d is Dictionary:
			for s in d.get(key, []):
				if s is Array and s.size() >= 4:
					out.append([String(s[0]).to_upper(), Vector3(float(s[1]), float(s[2]), float(s[3]))])
	return out

static func _names_near(at: Vector3, r: float) -> Array:
	var ix := _idx()
	if ix.has("tile"):
		var s := float(ix["tile"])
		var have := {}
		for n in ix.get("tiles", []):
			have[n] = true
		var out := []
		for i in range(int(floor((at.x - r) / s)), int(floor((at.x + r) / s)) + 1):
			for j in range(int(floor((at.y - r) / s)), int(floor((at.y + r) / s)) + 1):
				var n := "t%d_%d" % [i, j]
				if have.has(n):
					out.append(n)
		return out
	if PopData.exists() and PopData.tiles_exist():
		return PopData.tiles_near(PopData.gta(at.x, at.y, at.z), r + 1.0)
	return []

static func _tile(n: String) -> Array:
	if not _tiles.has(n):
		if _idx().has("tile"):
			_tiles[n] = _rows(DIR.path_join("%s.json" % n), "points")
		else:
			_tiles[n] = _rows("res://gamedata/population/areas/%s.json" % n, "scenarios")
	return _tiles[n]

## Points of the type (any type when "") within r of the GTA point at.
static func count(at: Vector3, r: float, type_name := "") -> int:
	var t := type_name.to_upper()
	var n := 0
	for tn in _names_near(at, r):
		for e in _tile(String(tn)):
			if (t == "" or e[0] == t) and (e[1] as Vector3).distance_to(at) <= r:
				n += 1
	return n
