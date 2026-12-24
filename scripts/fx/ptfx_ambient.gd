class_name PtfxAmbient
extends Node
## The map's ambient entity effects (the game's ENTITYFX_AMBIENT_PTFX): archetype 2dfx particle
## effects (CExtensionDefParticleEffect: fountain spray, steam vents, chimney smoke, flies, drips,
## falling leaves ...) placed with their entities, started as looped effects while the camera is near
## and stopped when it leaves. Data: gamedata/ptfx/ambient/<tile>.json (converter/gta5/ptfx_export.py,
## 256 m tiles, GTA space) and the entityfx.dat table in gamedata/ptfx/index.json (asset, effect,
## creation thresholds).
##
## Creation rules from the table: `always` 0 needs the sun / rain / wind thresholds met (-1 = no
## threshold; sun = the weather's sun amount, rain, wind 0..1), timeMin..timeMax hours (0..0 = all
## day; wraps past midnight); the placement's probability (0..100, seeded per placement so a spot is
## stable). Range: the effect rule's own distance cull (cullDist; 60 m when it has none), +10 m to stop.
## Quest budget: at most MAX_ACTIVE ambient effects, nearest first.
## Not applied (gaps): temperature thresholds, the rain / wind evolutions, triggered ambient effects
## (isTrig), interiors' room visibility.

const DIR := "res://gamedata/ptfx/ambient"
const MAX_ACTIVE := 16
const DEFAULT_RANGE := 60.0
const MAX_RANGE := 120.0
const GODOT := PtfxInstance.GODOT

var weather: Node = null           ## QuestWeather (optional)
var enabled := true
var _tile := 256.0
var _tiles := {}                   ## "tx_ty" -> Array (placements) ; loaded around the camera
var _active := {}                  ## placement key -> handle
var _t := 0.0
var stats := {"started": 0, "considered": 0}
var _groups := {}                  ## ymap name -> [HoursOnOff mask, [weather names]] (conditional map data)

static func exists() -> bool:
	return FileAccess.file_exists(DIR + "/index.json")

func _ready() -> void:
	if exists():
		var d = JSON.parse_string(FileAccess.get_file_as_string(DIR + "/index.json"))
		if d is Dictionary:
			_tile = float(d.get("tile", 256.0))
			_groups = d.get("groups", {})

func _tile_rows(tx: int, ty: int) -> Array:
	return _tile_data(tx, ty)["rows"]

## A tile's placements, with what the selection pass needs per row computed
## once on load (positions, keys, the tag's entityfx info and its effect's
## range): the pass every 0.5 s is then a distance test per row (it was 20+ ms
## on desktop at Legion Square re-deriving these for every row).
func _tile_data(tx: int, ty: int) -> Dictionary:
	var k := "%d_%d" % [tx, ty]
	if not _tiles.has(k):
		var p := "%s/%s.json" % [DIR, k]
		var rows = JSON.parse_string(FileAccess.get_file_as_string(p)) if FileAccess.file_exists(p) else []
		if not rows is Array:
			rows = []
		var pos := PackedVector3Array()
		var keys := PackedStringArray()
		var rng := PackedFloat32Array()
		var infos := []
		for r in rows:
			pos.append(Vector3(float(r[1]), float(r[2]), float(r[3])))
			keys.append("%s|%.2f|%.2f|%.2f" % [r[0], r[1], r[2], r[3]])
			var info := _tag_info(String(r[0]))
			infos.append(info)
			rng.append(_tag_range(String(r[0]), info))
		_tiles[k] = {"rows": rows, "pos": pos, "key": keys, "rng": rng, "info": infos}
	return _tiles[k]

var _tag_cache := {}    ## tag -> entityfx info ({} when unknown)
var _range_cache := {}  ## tag -> range (m; < 0 when the tag has no info)

func _tag_info(tag: String) -> Dictionary:
	if not _tag_cache.has(tag):
		_tag_cache[tag] = PtfxLibrary.ambient_tag(tag)
	return _tag_cache[tag]

func _tag_range(tag: String, info: Dictionary) -> float:
	if not _range_cache.has(tag):
		_range_cache[tag] = _range(info) if not info.is_empty() else -1.0
	return _range_cache[tag]

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("ptfx", Time.get_ticks_usec() - t0)

func _process_body(delta: float) -> void:
	_t -= delta
	if _t > 0.0 or not enabled:
		return
	_t = 0.5
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	if weather == null:
		var qw := get_tree().root.find_child("QuestWorld", true, false)
		if qw != null:
			weather = qw.get("weather")
	var c := GODOT.inverse() * cam.global_position   # GTA
	var mgr := PtfxManager.of(self)
	var tx := floori(c.x / _tile)
	var ty := floori(c.y / _tile)
	var want := []   # [dist, key, row, def range]
	for dx in [-1, 0, 1]:
		for dy in [-1, 0, 1]:
			var t := _tile_data(tx + dx, ty + dy)
			var pos: PackedVector3Array = t["pos"]
			var rngs: PackedFloat32Array = t["rng"]
			for i in pos.size():
				var rng := rngs[i]
				if rng < 0.0:
					continue   # tag without entityfx info
				var d := pos[i].distance_to(c)
				if d > MAX_RANGE or d > rng + 10.0:
					continue
				var key: String = t["key"][i]
				if d > rng and not _active.has(key):
					continue
				var r: Array = t["rows"][i]
				var info: Dictionary = t["info"][i]
				if not _allowed(info, r, key):
					continue
				want.append([d, key, r, info])
	want.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	var keep := {}
	for i in mini(want.size(), MAX_ACTIVE):
		keep[want[i][1]] = want[i]
	for key in _active.keys():
		if not keep.has(key) or not mgr.exists(_active[key]):
			mgr.stop(_active[key])
			_active.erase(key)
	for key in keep:
		if _active.has(key):
			continue
		var w: Array = keep[key]
		var r: Array = w[2]
		var info: Dictionary = w[3]
		var q: Array = r[4]
		var g := Transform3D(Basis(Quaternion(float(q[0]), float(q[1]), float(q[2]), float(q[3])).normalized()),
			Vector3(float(r[1]), float(r[2]), float(r[3])))
		var h := mgr.start(String(info.get("asset", "core")), String(info.get("fx", "")), PtfxInstance.to_godot_xform(g),
			float(r[5]), true)
		stats["started"] += 1
		if h != 0:
			_active[key] = h
	stats["considered"] = want.size()

## The effect's own distance cull (or DEFAULT_RANGE).
func _range(info: Dictionary) -> float:
	var lst := PtfxLibrary.find_list(String(info.get("fx", "")), String(info.get("asset", "core")))
	var def := PtfxLibrary.effect(lst, String(info.get("fx", ""))) if lst != "" else null
	if def == null:
		return 0.0
	var cd := float(def.cull.get("cullDist", 0.0))
	return clampf(cd, 10.0, MAX_RANGE) if cd > 0.0 else DEFAULT_RANGE

## Placements whose entity lives in a conditional ymap follow its map data group (the manifests'
## CMapDataGroup, exported in ambient/index.json "groups"): streamed only while the hour's bit of
## HoursOnOff is set and the weather is one of its WeatherTypes (an empty list: any weather).
## vb_36_evening: 18-23 h in EXTRASUNNY / CLEAR / CLOUDS / SMOG (fx_beach_campfires_1100: no beach-fire
## smoke at 11:00). 14 such ymaps hold ambient effects (36 placements).
func _group_on(ymap: String) -> bool:
	var g = _groups.get(ymap)
	if g == null:
		return true
	var h := int(floor(float(weather.hour()))) % 24 if weather != null and weather.has_method("hour") else 12
	if not ((int(g[0]) >> h) & 1):
		return false
	var ws: Array = g[1]
	if ws.is_empty() or weather == null or weather.get("cur") == null:
		return true
	return String(weather.get("cur")).to_upper() in ws

func _allowed(info: Dictionary, r: Array, key: String) -> bool:
	if r.size() > 10 and not _group_on(String(r[10])):
		return false
	var prob := int(r[6])
	if prob < 100 and (absi(key.hash()) % 100) >= prob:
		return false
	var h := float(weather.hour()) if weather != null and weather.has_method("hour") else 12.0
	var t0 := float(info.get("timeMin", 0))
	var t1 := float(info.get("timeMax", 0))
	if not (t0 == 0.0 and t1 == 0.0):
		var inside := (h >= t0 and h < t1) if t0 <= t1 else (h >= t0 or h < t1)
		if not inside:
			return false
	if float(info.get("always", 1)) == 0.0 and weather != null:
		var sun := float(info.get("sunThresh", -1.0))
		var rain := float(info.get("rainThresh", -1.0))
		var wind := float(info.get("windThresh", -1.0))
		if sun >= 0.0 and float(weather.get("sun_amount")) < sun:
			return false
		if rain >= 0.0 and float(weather.get("rain")) < rain:
			return false
		if wind >= 0.0 and float(weather.get("wind")) < wind:
			return false
	return true
